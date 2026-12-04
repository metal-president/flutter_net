// Partial bodies are kept by DiskStore, which needs dart:io.
@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:net_cache/io.dart';
import 'package:net_cache/net_cache.dart';
import 'package:net_cache/testing.dart';
import 'package:test/test.dart';

import 'helpers.dart';

/// 1 MB with a pattern, so that misplaced bytes show.
final whole = Uint8List.fromList([
  for (var i = 0; i < 1024 * 1024; i++) (i * 7 + i ~/ 256) & 255,
]);

const kept = 600 * 1024;

void main() {
  late Directory root;
  late Harness h;

  DiskStore open({int maxBytes = 8 << 20}) =>
      DiskStore(root, maxBytes: maxBytes, flushDelay: Duration.zero);

  setUp(() async {
    root = await Directory.systemTemp.createTemp('net_cache_resume');
    h = Harness(store: open());
  });

  tearDown(() async {
    await h.close();
    await root.delete(recursive: true);
  });

  Map<String, String> headersOf({
    String? etag = '"v1"',
    String? acceptRanges = 'bytes',
    String? lastModified,
    Map<String, String> extra = const {},
  }) => {
    'date': httpDate(h.clock.now()),
    'cache-control': 'max-age=600',
    'etag': ?etag,
    'accept-ranges': ?acceptRanges,
    'last-modified': ?lastModified,
    ...extra,
  };

  /// A 200 whose body stops with an error after [after] bytes.
  FakeResponse interrupted200({
    int after = kept,
    Map<String, String>? headers,
    int? contentLength,
  }) {
    final body = StreamController<List<int>>();
    scheduleMicrotask(() async {
      for (var at = 0; at < after; at += 64 * 1024) {
        body.add(whole.sublist(at, (at + 64 * 1024).clamp(0, after)));
        await Future<void>.delayed(Duration.zero);
      }
      body.addError(http.ClientException('Connection reset'));
      await body.close();
    });
    return FakeResponse(
      200,
      body: body.stream,
      headers: headers ?? headersOf(),
      contentLength: contentLength ?? whole.length,
    );
  }

  /// The rest of [whole] from [from], as a 206, or a 200 for a request
  /// without Range.
  FakeResponse rangeAnswer(http.BaseRequest r, {String etag = '"v1"'}) {
    final range = r.headers['range'];
    if (range == null) {
      return FakeResponse(
        200,
        body: whole,
        headers: headersOf(etag: etag),
      );
    }
    final from = int.parse(RegExp(r'bytes=(\d+)-').firstMatch(range)![1]!);
    return FakeResponse(
      206,
      body: whole.sublist(from),
      headers: {
        ...headersOf(etag: etag),
        'content-range': 'bytes $from-${whole.length - 1}/${whole.length}',
      },
    );
  }

  /// Waits for the store to keep a partial body of [size] bytes (or any
  /// size), or, with [kept] false, for a while.
  Future<void> partialKept({bool kept = true, int? size}) async {
    for (var i = 0; i < (kept ? 200 : 10); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
      if (!kept) continue;
      final partial = await h.cache.store.partialBody(NetCache.keyOf(url));
      if (partial != null && (size == null || partial.size == size)) return;
    }
  }

  Future<void> interruptOnce({
    FakeResponse Function()? first,
    bool kept = true,
  }) async {
    h.serve((_) => first?.call() ?? interrupted200());
    final response = await h.cache.send(http.Request('GET', uri));
    await expectLater(
      response.stream.drain<void>(),
      throwsA(isA<NetCacheNetworkException>()),
    );
    await partialKept(kept: kept);
  }

  group('an interrupted download', () {
    test('is kept and continued with Range and If-Range', () async {
      await interruptOnce();
      final partial = await h.cache.store.partialBody(NetCache.keyOf(url));
      expect(partial, isNotNull);
      expect(partial!.size, kept);
      expect(await h.cache.contains(url), isFalse);
      expect(await h.cache.store.totalBytes(), kept);

      h.serve(rangeAnswer);
      final r = await h.get();
      expect(r.statusCode, 200);
      expect(r.bodyBytes, whole);
      expect(r.contentLength, whole.length);
      expect(r.cacheInfo.source, CacheSource.network);
      expect(r.cacheInfo.resumedFrom, kept);
      expect(r.cacheInfo.isStored, isTrue);
      final sent = h.network.last()!;
      expect(sent.headers['range'], 'bytes=$kept-');
      expect(sent.headers['if-range'], '"v1"');
      await settle();

      expect(await h.cache.store.partialBody(NetCache.keyOf(url)), isNull);
      final again = await h.get();
      expect(again.cacheInfo.source, CacheSource.cache);
      expect(again.bodyBytes, whole);
      // The digest is of the whole body.
      final entry = (await h.cache.entries()).single;
      expect(entry.size, whole.length);
      expect(entry.headers.containsKey('content-range'), isFalse);
      expect(await h.cache.store.totalBytes(), whole.length);
      expect(h.cache.stats.networkBytes, kept + whole.length - kept);
    });

    test('with a strong Last-Modified is continued with it', () async {
      final modified = httpDate(
        h.clock.now().subtract(const Duration(hours: 1)),
      );
      await interruptOnce(
        first: () => interrupted200(
          headers: headersOf(etag: null, lastModified: modified),
        ),
      );
      h.serve((r) {
        expect(r.headers['if-range'], modified);
        return FakeResponse(
          206,
          body: whole.sublist(kept),
          headers: {
            ...headersOf(etag: null, lastModified: modified),
            'content-range': 'bytes $kept-${whole.length - 1}/${whole.length}',
          },
        );
      });
      expect((await h.get()).bodyBytes, whole);
    });

    test('is continued after the store opens again', () async {
      await interruptOnce();
      await h.close();
      h = Harness(store: open());
      h.serve(rangeAnswer);
      final r = await h.get();
      expect(r.bodyBytes, whole);
      expect(r.cacheInfo.resumedFrom, kept);
    });

    test('that stops again keeps a longer partial body', () async {
      await interruptOnce();
      final body = StreamController<List<int>>();
      addTearDown(body.close);
      h.serve(
        (_) => FakeResponse(
          206,
          body: body.stream,
          headers: {
            ...headersOf(),
            'content-range': 'bytes $kept-${whole.length - 1}/${whole.length}',
          },
          contentLength: whole.length - kept,
        ),
      );
      final response = await h.cache.send(http.Request('GET', uri));
      final drained = response.stream.drain<void>();
      body.add(whole.sublist(kept, kept + 100 * 1024));
      await settle();
      body.addError(http.ClientException('reset'));
      await expectLater(drained, throwsA(isA<NetCacheNetworkException>()));
      await partialKept(size: kept + 100 * 1024);
      final partial = await h.cache.store.partialBody(NetCache.keyOf(url));
      expect(partial!.size, kept + 100 * 1024);
      h.serve(rangeAnswer);
      expect((await h.get()).bodyBytes, whole);
    });

    test('that is cancelled is kept', () async {
      final body = StreamController<List<int>>();
      addTearDown(body.close);
      h.serve(
        (_) => FakeResponse(
          200,
          body: body.stream,
          headers: headersOf(),
          contentLength: whole.length,
        ),
      );
      final cancel = Completer<void>();
      final response = await h.cache.send(
        http.Request('GET', uri),
        abortTrigger: cancel.future,
      );
      final drained = response.stream.drain<void>();
      body.add(whole.sublist(0, kept));
      await settle();
      cancel.complete();
      await expectLater(drained, throwsA(isA<NetCacheCancelledException>()));
      await partialKept();
      expect(
        (await h.cache.store.partialBody(NetCache.keyOf(url)))?.size,
        kept,
      );
    });

    test('cancelled while the kept bytes are passed on stays kept', () async {
      await interruptOnce();
      final body = StreamController<List<int>>();
      // Never listened to: the download stops before its bytes.
      addTearDown(() => unawaited(body.close()));
      h.serve(
        (_) => FakeResponse(
          206,
          body: body.stream,
          headers: {
            ...headersOf(),
            'content-range': 'bytes $kept-${whole.length - 1}/${whole.length}',
          },
          contentLength: whole.length - kept,
        ),
      );
      final cancel = Completer<void>();
      final response = await h.cache.send(
        http.Request('GET', uri),
        abortTrigger: cancel.future,
      );
      final first = Completer<void>();
      final subscription = response.stream.listen((_) {
        if (!first.isCompleted) first.complete();
      }, onError: (Object _) {});
      await first.future;
      cancel.complete();
      await settle();
      await subscription.cancel();
      await partialKept(size: kept);
      expect(
        (await h.cache.store.partialBody(NetCache.keyOf(url)))?.size,
        kept,
      );
    });

    test('is not continued by an authorized request kept in memory', () async {
      await h.close();
      h = Harness(
        store: open(),
        storeAuthorizedResponses: AuthorizedStorage.memoryOnly,
      );
      await interruptOnce();
      h.serve(rangeAnswer);
      final r = await h.get(headers: {'authorization': 'Bearer a'});
      expect(r.bodyBytes, whole);
      expect(r.cacheInfo.resumedFrom, isNull);
      expect(h.network.last()!.headers.containsKey('range'), isFalse);
    });

    test('is not returned from the cache, also offline', () async {
      await interruptOnce();
      final cached = await h.get(policy: CachePolicy.cacheOnly);
      expect(cached.statusCode, 504);
      h.network.offline = true;
      await expectLater(h.get(), throwsA(isA<NetCacheNetworkException>()));
    });

    test('progress of getFile starts at the kept bytes', () async {
      await interruptOnce();
      h.serve(rangeAnswer);
      final progress = <DownloadProgress>[];
      final file = await h.cache.getFile(uri, onProgress: progress.add);
      expect(await file.file.readAsBytes(), whole);
      expect(progress.first.receivedBytes, greaterThanOrEqualTo(kept));
      expect(progress.last.receivedBytes, whole.length);
      expect(progress.first.totalBytes, whole.length);
      file.release();
    });
  });

  group('is not kept', () {
    Future<void> expectNotKept(FakeResponse Function() first) async {
      await interruptOnce(first: first, kept: false);
      expect(await h.cache.store.partialBody(NetCache.keyOf(url)), isNull);
      expect(await h.cache.store.totalBytes(), 0);
    }

    test('below minBytes', () async {
      await expectNotKept(() => interrupted200(after: 256 * 1024));
    });

    test('without Accept-Ranges: bytes', () async {
      await expectNotKept(
        () => interrupted200(headers: headersOf(acceptRanges: null)),
      );
      await expectNotKept(
        () => interrupted200(headers: headersOf(acceptRanges: 'none')),
      );
    });

    test('without a strong validator', () async {
      await expectNotKept(() => interrupted200(headers: headersOf(etag: null)));
      await expectNotKept(
        () => interrupted200(headers: headersOf(etag: 'W/"v1"')),
      );
      // Last-Modified less than a second before Date is weak.
      await expectNotKept(
        () => interrupted200(
          headers: headersOf(etag: null, lastModified: httpDate(h.clock.now())),
        ),
      );
    });

    test('with Content-Encoding or without Content-Length', () async {
      await expectNotKept(
        () => interrupted200(
          headers: headersOf(extra: {'content-encoding': 'gzip'}),
        ),
      );
      final body = StreamController<List<int>>();
      addTearDown(body.close);
      h.serve((_) {
        scheduleMicrotask(() async {
          body.add(whole.sublist(0, kept));
          await Future<void>.delayed(Duration.zero);
          body.addError(http.ClientException('reset'));
          await body.close();
        });
        return FakeResponse(200, body: body.stream, headers: headersOf());
      });
      final response = await h.cache.send(http.Request('GET', uri));
      await expectLater(
        response.stream.drain<void>(),
        throwsA(isA<NetCacheNetworkException>()),
      );
      await partialKept(kept: false);
      expect(await h.cache.store.partialBody(NetCache.keyOf(url)), isNull);
    });

    test('for a Range request of the caller', () async {
      h.serve((_) => interrupted200());
      final response = await h.cache.send(
        http.Request('GET', uri)..headers['range'] = 'bytes=0-',
      );
      await expectLater(response.stream.drain<void>(), throwsA(anything));
      await partialKept(kept: false);
      expect(await h.cache.store.partialBody(NetCache.keyOf(url)), isNull);
    });

    test('with ResumeOptions.none or a MemoryStore', () async {
      await h.close();
      h = Harness(store: open(), resume: ResumeOptions.none);
      await expectNotKept(interrupted200);
      await h.close();
      h = Harness(store: MemoryStore(maxBytes: 8 << 20));
      await expectNotKept(interrupted200);
    });
  });

  group('when continuing', () {
    test('a 200 replaces the partial body', () async {
      await interruptOnce();
      h.serve((_) => FakeResponse(200, body: whole, headers: headersOf()));
      final r = await h.get();
      expect(r.bodyBytes, whole);
      expect(r.cacheInfo.resumedFrom, isNull);
      await partialKept(kept: false);
      expect(await h.cache.store.partialBody(NetCache.keyOf(url)), isNull);
      expect((await h.cache.entries()).single.size, whole.length);
    });

    test('a 416 downloads it all again without Range', () async {
      await interruptOnce();
      h.serve(
        (r) => r.headers.containsKey('range')
            ? FakeResponse(416, headers: {'content-range': 'bytes */10'})
            : rangeAnswer(r),
      );
      final r = await h.get();
      expect(r.bodyBytes, whole);
      expect(h.network.requests.last.headers.containsKey('range'), isFalse);
      expect(h.network.requests.last.headers.containsKey('if-range'), isFalse);
    });

    test('another range or validator downloads it all again', () async {
      for (final contentRange in [
        'bytes 0-${whole.length - 1}/${whole.length}',
        'bytes $kept-${whole.length - 1}/${whole.length + 1}',
        'bytes $kept-1000/${whole.length}',
        'nonsense',
      ]) {
        await interruptOnce();
        h.serve(
          (r) => r.headers.containsKey('range')
              ? FakeResponse(
                  206,
                  body: whole.sublist(kept),
                  headers: {...headersOf(), 'content-range': contentRange},
                )
              : rangeAnswer(r),
        );
        final r = await h.get(policy: CachePolicy.reload);
        expect(r.bodyBytes, whole, reason: contentRange);
        expect(r.cacheInfo.resumedFrom, isNull, reason: contentRange);
        await h.cache.remove(url);
      }
      await interruptOnce();
      h.serve((r) => rangeAnswer(r, etag: '"v2"'));
      final r = await h.get();
      expect(r.bodyBytes, whole);
      expect(r.cacheInfo.resumedFrom, isNull);
      expect(r.cacheInfo.etag, '"v2"');
    });

    test('a server error leaves the partial body', () async {
      await interruptOnce();
      h.respond(503);
      expect((await h.get()).statusCode, 503);
      expect(await h.cache.store.partialBody(NetCache.keyOf(url)), isNotNull);
    });
  });

  group('a partial body', () {
    test('is removed 24 hours after its last bytes', () async {
      await interruptOnce();
      h.clock.advance(const Duration(hours: 24));
      h.serve(rangeAnswer);
      final r = await h.get();
      expect(r.cacheInfo.resumedFrom, isNull);
      expect(h.network.last()!.headers.containsKey('range'), isFalse);
    });

    test('is removed by trim when old', () async {
      await interruptOnce();
      h.clock.advance(const Duration(hours: 23));
      await h.cache.trim();
      expect(await h.cache.store.partialBody(NetCache.keyOf(url)), isNotNull);
      h.clock.advance(const Duration(hours: 1));
      await h.cache.trim();
      expect(await h.cache.store.partialBody(NetCache.keyOf(url)), isNull);
      expect(await h.cache.store.totalBytes(), 0);
    });

    test('is removed with its key, by clear and by clearAuthorized', () async {
      await interruptOnce();
      await h.cache.remove(url);
      expect(await h.cache.store.partialBody(NetCache.keyOf(url)), isNull);
      await interruptOnce();
      await h.cache.clear();
      expect(await h.cache.store.partialBodies(), isEmpty);
      h.serve((_) => interrupted200());
      final response = await h.cache.send(
        http.Request('GET', uri)..headers['authorization'] = 'Bearer a',
      );
      await expectLater(response.stream.drain<void>(), throwsA(anything));
      await partialKept();
      expect(await h.cache.store.partialBody(NetCache.keyOf(url)), isNotNull);
      await h.cache.clearAuthorized();
      expect(await h.cache.store.partialBodies(), isEmpty);
    });

    test('whose files are damaged is removed when the store opens', () async {
      await interruptOnce();
      await h.close();
      final dir = Directory('${root.path}${Platform.pathSeparator}partial');
      final files = await dir.list().toList();
      final body = files.whereType<File>().firstWhere(
        (f) => f.path.endsWith('.body'),
      );
      await body.writeAsBytes([1, 2, 3]);
      await File('${dir.path}${Platform.pathSeparator}stray.body')
          .writeAsBytes([1]);
      await File('${dir.path}${Platform.pathSeparator}bad.json')
          .writeAsString('{');
      h = Harness(store: open());
      expect(await h.cache.store.partialBodies(), isEmpty);
      expect(await h.cache.store.totalBytes(), 0);
      await h.cache.store.flush();
      expect(await dir.list().toList(), isEmpty);
    });

    test('is evicted after expired entries and before used ones', () async {
      await h.close();
      // 1.5 MB, evicting down to 1.35 MB.
      h = Harness(store: open(maxBytes: 1536 * 1024));
      const old = 'https://example.com/old';
      const used = 'https://example.com/used';
      // An entry without validators that has expired: evicted first.
      h.respond(
        200,
        body: Uint8List(300 * 1024),
        headers: {'cache-control': 'max-age=1'},
        path: old,
      );
      await h.get(path: old);
      h.respond(
        200,
        body: Uint8List(300 * 1024),
        headers: {'cache-control': 'max-age=600', 'etag': '"u"'},
        path: used,
      );
      await h.get(path: used);
      h.clock.advance(const Duration(seconds: 2));
      await interruptOnce();
      expect(await h.cache.store.totalBytes(), 1200 * 1024);
      // 400 KB more: over the limit by 64 KB, so only the expired entry
      // goes.
      h.respond(
        200,
        body: Uint8List(400 * 1024),
        headers: {'cache-control': 'max-age=600', 'etag': '"n"'},
        path: 'https://example.com/new1',
      );
      await h.get(path: 'https://example.com/new1');
      await settle();
      expect(await h.cache.contains(old), isFalse);
      expect(await h.cache.store.partialBodies(), hasLength(1));
      // Another 400 KB: the partial body goes before the used entry.
      h.respond(
        200,
        body: Uint8List(400 * 1024),
        headers: {'cache-control': 'max-age=600', 'etag': '"n"'},
        path: 'https://example.com/new2',
      );
      await h.get(path: 'https://example.com/new2');
      await settle();
      expect(await h.cache.store.partialBodies(), isEmpty);
      expect(await h.cache.contains(used), isTrue);
    });
  });
}
