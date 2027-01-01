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
import 'package:net_cache/src/body_digest.dart';

import 'continue_downloads.dart';
import 'helpers.dart';

/// 1 MB with a pattern, so that misplaced bytes show.
final whole = Uint8List.fromList([
  for (var i = 0; i < 1024 * 1024; i++) (i * 7 + i ~/ 256) & 255,
]);

const kept = 600 * 1024;

void main() {
  setUp(continueDownloads);

  late Directory root;
  late Harness h;

  DiskStore open({int maxBytes = 8 << 20}) =>
      DiskStore(root, maxBytes: maxBytes, flushDelay: Duration.zero);

  setUp(() async {
    // Resolved, as a DiskStore takes it for the paths of its files (on
    // macOS the temporary directory is behind a link).
    root = Directory(
      (await Directory.systemTemp.createTemp('net_cache_resume'))
          .resolveSymbolicLinksSync(),
    );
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
  /// size), or, with [kept] false, for a while. It is kept a moment after
  /// the download ended; the disk of a Windows runner has taken 9 seconds
  /// for one of its files.
  Future<void> partialKept({bool kept = true, int? size}) async {
    if (!kept) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
      return;
    }
    final waited = Stopwatch()..start();
    while (waited.elapsed < const Duration(seconds: 25)) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
      final partial = await h.cache.store.partialBody(NetCache.keyOf(url));
      if (partial != null && (size == null || partial.size == size)) return;
    }
    fail('The store kept no such partial body');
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

  test('a large chunk followed at once by an error is kept whole, although '
      'it was not written yet', () async {
    h.serve((_) {
      final body = StreamController<List<int>>();
      body
        ..add(Uint8List.fromList(whole.sublist(0, kept)))
        ..addError(http.ClientException('Connection reset'));
      unawaited(body.close());
      return FakeResponse(
        200,
        body: body.stream,
        headers: headersOf(),
        contentLength: whole.length,
      );
    });
    final response = await h.cache.send(http.Request('GET', uri));
    await expectLater(
      response.stream.drain<void>(),
      throwsA(isA<NetCacheNetworkException>()),
    );
    // Kept once the download ended.
    await partialKept();
    final partial = await h.cache.store.partialBody(NetCache.keyOf(url));
    expect(partial?.size, kept);
    h.serve((r) {
      final from = int.parse(
        RegExp(r'bytes=(\d+)-').firstMatch(r.headers['range']!)![1]!,
      );
      return FakeResponse(
        206,
        body: whole.sublist(from),
        headers: {
          ...headersOf(),
          'content-range': 'bytes $from-${whole.length - 1}/${whole.length}',
        },
      );
    });
    final resumed = await h.get();
    expect(resumed.cacheInfo.resumedFrom, kept);
    expect(resumed.bodyBytes, whole);
  });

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
      expect(entry.digest, bodyDigest(whole));
      expect(entry.headers.containsKey('content-range'), isFalse);
      expect(await h.cache.store.totalBytes(), whole.length);
      expect(h.cache.stats.networkBytes, kept + whole.length - kept);
    });

    test(
      'is continued by a request that comes right after it failed',
      () async {
        h.serve((_) => interrupted200());
        final response = await h.cache.send(http.Request('GET', uri));
        await expectLater(
          response.stream.drain<void>(),
          throwsA(isA<NetCacheNetworkException>()),
        );
        // At once, while the part to keep is still being stored.
        h.serve(rangeAnswer);
        final r = await h.get();
        expect(r.bodyBytes, whole);
        expect(h.network.last()!.headers['range'], 'bytes=$kept-');
        expect(r.cacheInfo.resumedFrom, kept);
        await h.cache.flush();
        // No partial body is left beside the entry.
        expect(await h.cache.store.partialBody(NetCache.keyOf(url)), isNull);
        expect(await h.cache.store.totalBytes(), whole.length);
      },
    );

    test(
      'is not kept when the cache is cleared right after it failed',
      () async {
        h.serve((_) => interrupted200());
        final response = await h.cache.send(http.Request('GET', uri));
        await expectLater(
          response.stream.drain<void>(),
          throwsA(isA<NetCacheNetworkException>()),
        );
        // At once, while the part to keep is still being stored.
        await h.cache.clear();
        await h.cache.flush();
        await partialKept(kept: false);
        expect(await h.cache.store.partialBodies(), isEmpty);
        expect(await h.cache.store.totalBytes(), 0);
      },
    );

    test('whose files went with the cache directory is downloaded again, '
        'without an error for the reader', () async {
      // Not on Windows, which does not delete the files that a store has
      // open.
      if (Platform.isWindows) {
        markTestSkipped('Not run on Windows.');
        return;
      }
      await interruptOnce();
      await h.cache.flush();
      // As the system may do with a cache directory, while the app runs.
      await root.delete(recursive: true);
      final ranges = <String?>[];
      h.serve((request) {
        ranges.add(request.headers['range']);
        return rangeAnswer(request);
      });
      final r = await h.get();
      expect(r.statusCode, 200);
      expect(r.bodyBytes, whole);
      // Asked for the rest, then for everything.
      expect(ranges, ['bytes=$kept-', null]);
      await h.cache.flush();
      expect(await h.cache.store.partialBody(NetCache.keyOf(url)), isNull);
      final again = await h.get();
      expect(again.bodyBytes, whole);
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

    test('is continued when the store keeps one file open', () async {
      await h.close();
      h = Harness(
        store: DiskStore(
          root,
          maxBytes: 8 << 20,
          flushDelay: Duration.zero,
          maxOpenFiles: 1,
        ),
      );
      await interruptOnce();
      h.serve(rangeAnswer);
      // The kept bytes are read before the writer opens the file.
      final r = await h.get().timeout(const Duration(seconds: 10));
      expect(r.bodyBytes, whole);
      expect(r.cacheInfo.resumedFrom, kept);
      await settle();
      expect(await h.cache.contains(url), isTrue);
    });

    test('whose partial body is removed before it is continued is passed on '
        'whole, without an error', () async {
      await h.close();
      final store = _LosingPartialStore(open());
      h = Harness(store: store);
      await interruptOnce();
      // Removed (cleared, for example) just before the writer continues it.
      store.losePartial = true;
      h.serve(rangeAnswer);
      final r = await h.get();
      expect(r.bodyBytes, whole);
      expect(r.cacheInfo.resumedFrom, kept);
      expect(r.cacheInfo.isStored, isFalse);
      await settle();
      expect(h.errors, isEmpty);
    });

    test('replaced while a resume waits for its 206 is not mixed with the '
        'other one', () async {
      final other = Uint8List.fromList(List.filled(whole.length, 0xab));
      final bGo = Completer<void>();
      final release = Completer<void>();
      final rangeSent = Completer<void>();
      var n = 0;
      h.serve((r) async {
        n++;
        // The first download stops after the kept bytes.
        if (n == 1) return interrupted200();
        if (n == 2) {
          // Another version, slow, stopping after 800 KiB.
          final body = StreamController<List<int>>();
          scheduleMicrotask(() async {
            await bGo.future;
            for (var at = 0; at < 800 * 1024; at += 64 * 1024) {
              body.add(other.sublist(at, at + 64 * 1024));
              await Future<void>.delayed(Duration.zero);
            }
            body.addError(http.ClientException('Connection reset'));
            await body.close();
          });
          return FakeResponse(
            200,
            body: body.stream,
            headers: headersOf(etag: '"v2"'),
            contentLength: other.length,
          );
        }
        // The rest of the first version, late; then the whole of it.
        if (r.headers['range'] != null) {
          if (!rangeSent.isCompleted) rangeSent.complete();
          await release.future;
        }
        return rangeAnswer(r);
      });
      final first = await h.cache.send(http.Request('GET', uri));
      final reload = await h.cache.send(
        http.Request('GET', uri),
        policy: CachePolicy.reload,
      );
      final reloading = reload.stream.drain<void>().catchError((Object _) {});
      await expectLater(first.stream.drain<void>(), throwsA(anything));
      await partialKept(size: kept);
      final resumed = h.get();
      // The first partial body was read, and its rest asked for.
      await rangeSent.future.timeout(const Duration(seconds: 10));
      // The other version replaces the partial body meanwhile.
      bGo.complete();
      await reloading;
      await partialKept(size: 832 * 1024);
      final replaced = await h.cache.store.partialBody(NetCache.keyOf(url));
      expect(replaced?.etag, '"v2"');
      release.complete();
      final r = await resumed;
      expect(r.bodyBytes, whole);
      await settle();
      final stored = await h.get(policy: CachePolicy.cacheOnly);
      if (stored.statusCode == 200) expect(stored.bodyBytes, whole);
      // The other download's partial body is kept for it.
      final left = await h.cache.store.partialBody(NetCache.keyOf(url));
      expect(left?.etag, '"v2"');
    });

    test(
      'not continued is removed, and not another one kept meanwhile',
      () async {
        await h.close();
        final store = _LosingPartialStore(open());
        h = Harness(store: store);
        await interruptOnce();
        final other = Uint8List.fromList(List.filled(whole.length, 0xab));
        h.serve((r) {
          // The rest of the partial body is not available: 416.
          if (r.headers['range'] != null) {
            return FakeResponse(
              416,
              headers: {
                ...headersOf(),
                'content-range': 'bytes */${whole.length}',
              },
            );
          }
          if (r.headers['x-other'] != null) {
            // Another version, cut off after 800 KiB.
            final body = StreamController<List<int>>();
            scheduleMicrotask(() async {
              for (var at = 0; at < 800 * 1024; at += 64 * 1024) {
                body.add(other.sublist(at, at + 64 * 1024));
                await Future<void>.delayed(Duration.zero);
              }
              body.addError(http.ClientException('Connection reset'));
              await body.close();
            });
            return FakeResponse(
              200,
              body: body.stream,
              headers: headersOf(etag: '"v2"'),
              contentLength: other.length,
            );
          }
          return rangeAnswer(r);
        });
        // The removal of the partial body that is not continued takes a
        // while, during which the other download stops and keeps its part.
        var removals = 0;
        final removing = Completer<void>();
        store.beforeRemovePartial = () async {
          if (removals++ == 0) {
            removing.complete();
            await Future<void>.delayed(const Duration(seconds: 2));
          }
        };
        final resumed = h.get();
        // The resume removes the partial body it could not continue.
        await removing.future.timeout(const Duration(seconds: 10));
        final otherResponse = await h.cache.send(
          http.Request('GET', uri)..headers['x-other'] = '1',
          policy: CachePolicy.reload,
        );
        await otherResponse.stream.drain<void>().catchError((Object _) {});
        expect((await resumed).bodyBytes, whole);
        // The slow removal ended too (removals are not waited for).
        for (var i = 0; i < 500 && store.removedPartials < removals; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        store.beforeRemovePartial = null;
        await partialKept(size: 832 * 1024);
        final left = await h.cache.store.partialBody(NetCache.keyOf(url));
        expect(left?.etag, '"v2"');
      },
    );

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

    /// Continues the partial body with a request that is given up while
    /// the store opens the writer of the rest: for the cache, in the moment
    /// the 206 arrives. [leave] is what gives it up (the caller's abort by
    /// default).
    Future<void> leaveAsTheRestArrives({
      Map<String, String> headers = const {},
      void Function()? leave,
    }) async {
      final abort = Completer<void>();
      var armed = false;
      h.serve((r) {
        armed = true;
        return rangeAnswer(r);
      });
      DiskStore.debugBeforeFileOperation = (operation, path) async {
        if (!armed) return;
        armed = false;
        (leave ?? abort.complete)();
        // The caller has left before the store goes on.
        await Future<void>.delayed(const Duration(milliseconds: 5));
      };
      addTearDown(() => DiskStore.debugBeforeFileOperation = null);
      await expectLater(
        h.cache
            .send(
              http.Request('GET', uri)..headers.addAll(headers),
              abortTrigger: abort.future,
            )
            .then((response) => response.stream.drain<void>()),
        throwsA(isA<NetCacheCancelledException>()),
      );
      DiskStore.debugBeforeFileOperation = null;
    }

    /// The files of the partial bodies that are on the disk.
    List<String> partialFiles() {
      final directory = Directory(
        '${root.path}${Platform.pathSeparator}partial',
      );
      if (!directory.existsSync()) return const [];
      return [for (final item in directory.listSync()) item.path];
    }

    /// Waits a moment for [done] (what is given up ends after a few turns
    /// of the event loop).
    Future<void> soon(bool Function() done) async {
      for (var i = 0; i < 50 && !done(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    }

    test('whose continuation is given up in the moment its response '
        'arrives has the read of its partial body ended: no file is left '
        'in use, the partial body stays, and the next request continues '
        'it', () async {
      final disk = h.cache.store as DiskStore;
      await interruptOnce();
      await leaveAsTheRestArrives();
      await soon(() => disk.debugFilesInUse == 0);
      expect(disk.debugFilesInUse, 0, reason: disk.debugState);
      // Kept again a moment later (see "that is cancelled is kept").
      await partialKept(size: kept);
      expect((await disk.partialBody(NetCache.keyOf(url)))?.size, kept);
      h.serve(rangeAnswer);
      final response = await h.cache.send(http.Request('GET', uri));
      expect(await response.stream.toBytes(), whole);
      expect(h.network.requests.last.headers['range'], 'bytes=$kept-');
    });

    test('of an authorized request, whose continuation is given up in the '
        'moment its response arrives, leaves no file on the disk after a '
        'sign-out', () async {
      const credentials = {'authorization': 'Bearer A'};
      h.serve((_) => interrupted200());
      final first = await h.cache.send(
        http.Request('GET', uri)..headers.addAll(credentials),
      );
      await expectLater(
        first.stream.drain<void>(),
        throwsA(isA<NetCacheNetworkException>()),
      );
      await partialKept();
      expect(partialFiles(), isNotEmpty);
      await leaveAsTheRestArrives(headers: credentials);
      await h.cache.clearAuthorized();
      await soon(() => partialFiles().isEmpty);
      expect(await h.cache.store.partialBody(NetCache.keyOf(url)), isNull);
      expect(partialFiles(), isEmpty);
    });

    test('whose continuation arrives in the moment the cache closes leaves '
        'no file of the partial body when the close has returned', () async {
      await interruptOnce();
      Future<void>? closed;
      await leaveAsTheRestArrives(leave: () => closed = h.cache.close());
      await closed;
      expect(partialFiles(), isEmpty);
    });

    for (var microtasks = 0; microtasks <= 8; microtasks++) {
      test('whose continuation is given up $microtasks microtask(s) before '
          'the cache has the writer of the rest leaves no file in use '
          '(among these moments: the body is listened to, and given up '
          'before it comes to the read of the partial body)', () async {
        await h.close();
        final disk = open();
        final store = _LosingPartialStore(disk);
        h = Harness(store: store);
        await interruptOnce();
        h.serve(rangeAnswer);
        final abort = Completer<void>();
        store
          ..writerDelay = microtasks
          ..onWriterOpen = abort.complete;
        // The caller gets the response or not, by the moment.
        try {
          final response = await h.cache.send(
            http.Request('GET', uri),
            abortTrigger: abort.future,
          );
          await response.stream.drain<void>();
        } on NetCacheCancelledException {
          // Given up.
        }
        await soon(() => disk.debugFilesInUse == 0);
        expect(disk.debugFilesInUse, 0, reason: disk.debugState);
      });
    }

    test('whose kept bytes cannot be read when it is continued gives the '
        'connection of the request back: the next request to the host is '
        'answered', () async {
      await h.close();
      final store = _LosingPartialStore(open());
      // One connection for the host: one that is not given back shows.
      h = Harness(store: store, maxConnectionsPerHost: 1);
      await interruptOnce();
      h.serve(rangeAnswer);
      // The file goes between the store's check and its read.
      store.onPartialOpen = () {
        for (final path in partialFiles()) {
          if (path.endsWith('.body')) File(path).deleteSync();
        }
      };
      final response = await h.cache.send(http.Request('GET', uri));
      await expectLater(
        response.stream.drain<void>(),
        throwsA(isA<FileSystemException>()),
      );
      store.onPartialOpen = null;
      const other = 'https://example.com/other';
      h.serve(
        (_) => FakeResponse(200, body: 'other', headers: headersOf()),
        other,
      );
      final next = await h.get(path: other).timeout(const Duration(seconds: 5));
      expect(next.statusCode, 200);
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

    test('of an authorized request is marked, and so is the entry it '
        'becomes when continued', () async {
      h.serve((_) => interrupted200());
      final response = await h.cache.send(
        http.Request('GET', uri)..headers['authorization'] = 'Bearer a',
      );
      await expectLater(response.stream.drain<void>(), throwsA(anything));
      await partialKept();
      final partial = await h.cache.store.partialBody(NetCache.keyOf(url));
      expect(partial!.authorized, isTrue);
      // Continued by a request without authorization.
      h.serve(rangeAnswer);
      final r = await h.get();
      expect(r.cacheInfo.resumedFrom, kept);
      await settle();
      expect((await h.cache.entries()).single.authorized, isTrue);
      expect(await h.cache.clearAuthorized(), 1);
      expect(await h.cache.contains(url), isFalse);
    });

    for (final storage in [
      AuthorizedStorage.memoryOnly,
      AuthorizedStorage.none,
    ]) {
      test(
        'of an authorized request is not kept with ${storage.name}',
        () async {
          await h.close();
          h = Harness(store: open(), storeAuthorizedResponses: storage);
          h.serve((_) => interrupted200());
          final response = await h.cache.send(
            http.Request('GET', uri)..headers['authorization'] = 'Bearer a',
          );
          await expectLater(response.stream.drain<void>(), throwsA(anything));
          await partialKept(kept: false);
          expect(await h.cache.store.partialBodies(), isEmpty);
          expect(
            Directory('${root.path}/partial').existsSync()
                ? Directory('${root.path}/partial').listSync()
                : const <FileSystemEntity>[],
            isEmpty,
          );
        },
      );
    }

    test('of an authorized request kept with AuthorizedStorage.store is not '
        'continued once the setting changes', () async {
      h.serve((_) => interrupted200());
      final response = await h.cache.send(
        http.Request('GET', uri)..headers['authorization'] = 'Bearer a',
      );
      await expectLater(response.stream.drain<void>(), throwsA(anything));
      await partialKept();
      await h.close();
      h = Harness(
        store: open(),
        storeAuthorizedResponses: AuthorizedStorage.memoryOnly,
      );
      h.serve(rangeAnswer);
      final r = await h.get();
      expect(r.bodyBytes, whole);
      expect(r.cacheInfo.resumedFrom, isNull);
      expect(h.network.last()!.headers.containsKey('range'), isFalse);
      expect(await h.cache.store.partialBodies(), isEmpty);
    });

    test('of an authorized request kept with AuthorizedStorage.store is '
        'removed by trim once the setting changes', () async {
      h.serve((_) => interrupted200());
      final response = await h.cache.send(
        http.Request('GET', uri)..headers['authorization'] = 'Bearer a',
      );
      await expectLater(response.stream.drain<void>(), throwsA(anything));
      await partialKept();
      await h.close();
      h = Harness(
        store: open(),
        storeAuthorizedResponses: AuthorizedStorage.memoryOnly,
      );
      expect(await h.cache.store.partialBodies(), hasLength(1));
      await h.cache.trim();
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
      expect(await h.cache.totalBytes(), 1200 * 1024);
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
      await h.cache.flush();
      expect(await h.cache.store.partialBodies(), isEmpty);
      expect(await h.cache.contains(used), isTrue);
    });
  });
}

/// A disk store whose partial body is removed when a download continues
/// it, while it is read, as when the cache is cleared at that moment
/// ([losePartial]); or that tells when the writer of the rest is open and
/// gives it to the cache some microtasks later ([onWriterOpen]).
final class _LosingPartialStore extends CacheStore {
  _LosingPartialStore(this.inner);

  final DiskStore inner;
  bool losePartial = false;

  /// Called once the writer that continues a partial body is open; the
  /// cache gets the writer [writerDelay] microtasks later.
  void Function()? onWriterOpen;
  int writerDelay = 0;

  /// Called once the read of a partial body is open, before the cache
  /// gets it.
  void Function()? onPartialOpen;

  /// Called before a partial body is removed.
  Future<void> Function()? beforeRemovePartial;

  /// How many removals of partial bodies ended.
  int removedPartials = 0;

  @override
  int get maxBytes => inner.maxBytes;

  @override
  int? get maxEntries => inner.maxEntries;

  @override
  Duration? get maxUnusedAge => inner.maxUnusedAge;

  @override
  bool get keepsPartialBodies => inner.keepsPartialBodies;

  @override
  Future<List<CacheEntry>> variants(String key) => inner.variants(key);

  @override
  Future<CacheEntry?> get(String id) => inner.get(id);

  @override
  Future<List<CacheEntry>> entries() => inner.entries();

  @override
  Future<StoredResponse?> openRead(CacheEntry entry) => inner.openRead(entry);

  @override
  Future<CacheWriter> openWrite(CacheEntry entry) => inner.openWrite(entry);

  @override
  Future<void> update(CacheEntry entry) => inner.update(entry);

  @override
  Future<void> touch(String id, DateTime time) => inner.touch(id, time);

  @override
  Future<void> remove(String id) => inner.remove(id);

  @override
  Future<void> clear() => inner.clear();

  @override
  Future<int> totalBytes() => inner.totalBytes();

  @override
  Future<void> flush() => inner.flush();

  @override
  Future<void> close() => inner.close();

  @override
  Future<bool> keepPartial(CacheWriter writer, CacheEntry partial) =>
      inner.keepPartial(writer, partial);

  @override
  Future<CacheEntry?> partialBody(String key) => inner.partialBody(key);

  @override
  Future<List<CacheEntry>> partialBodies() => inner.partialBodies();

  @override
  Future<Stream<List<int>>?> openReadPartial(CacheEntry partial) async {
    final stream = await inner.openReadPartial(partial);
    onPartialOpen?.call();
    return stream;
  }

  @override
  Future<CacheWriter> openWriteAfterPartial(
    CacheEntry entry,
    CacheEntry partial,
  ) async {
    if (losePartial) await inner.removePartial(partial.key);
    final opened = onWriterOpen;
    if (opened == null) return inner.openWriteAfterPartial(entry, partial);
    final writer = await inner.openWriteAfterPartial(entry, partial);
    opened();
    for (var i = 0; i < writerDelay; i++) {
      await null;
    }
    return writer;
  }

  @override
  Future<void> removePartial(String key) async {
    await beforeRemovePartial?.call();
    await inner.removePartial(key);
    removedPartials++;
  }
}
