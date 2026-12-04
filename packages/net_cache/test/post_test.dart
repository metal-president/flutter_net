import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:net_cache/io.dart';
import 'package:net_cache/net_cache.dart';
import 'package:net_cache/testing.dart';
import 'package:test/test.dart';

import 'helpers.dart';

void main() {
  late Harness h;
  const fiveMinutes = CachePost(freshFor: Duration(minutes: 5));

  setUp(() => h = Harness());
  tearDown(() => h.close());

  /// Answers POST requests to [url] with the request body, so that each
  /// response tells which request it answers.
  void echo({
    int status = 200,
    Map<String, String> headers = const {},
    String path = url,
  }) {
    h.serve(
      (r) => FakeResponse(
        status,
        body: r is http.Request ? 'answer to ${r.body}' : 'streamed',
        headers: {'date': httpDate(h.clock.now()), ...headers},
      ),
      path,
    );
  }

  Future<CachedResponse> post(
    String body, {
    CachePost? cachePost = fiveMinutes,
    Map<String, String>? headers,
    CachePolicy policy = CachePolicy.standard,
    String? cacheKey,
    String path = url,
  }) => h.cache.post(
    Uri.parse(path),
    body: body,
    headers: headers,
    cachePost: cachePost,
    policy: policy,
    cacheKey: cacheKey,
  );

  group('a POST with CachePost', () {
    test('is stored and answered from the cache', () async {
      echo();
      final first = await post('q1');
      expect(first.body, 'answer to q1');
      expect(first.cacheInfo.isStored, isTrue);
      final second = await post('q1');
      expect(second.body, 'answer to q1');
      expect(second.cacheInfo.source, CacheSource.cache);
      expect(h.requests, 1);
      final entry = (await h.cache.entries()).single;
      expect(entry.method, 'POST');
      expect(entry.url, uri);
    });

    test('sends the body and the headers', () async {
      echo();
      await post('{"query":"{ a }"}', headers: {'x-test': '1'});
      final sent = h.network.requests.single as http.Request;
      expect(sent.method, 'POST');
      expect(sent.body, '{"query":"{ a }"}');
      expect(sent.headers['x-test'], '1');
      expect(sent.headers['content-type'], startsWith('text/plain'));
    });

    test('keys requests by body', () async {
      echo();
      await post('q1');
      expect((await post('q2')).body, 'answer to q2');
      expect((await post('q1')).body, 'answer to q1');
      expect((await post('q2')).body, 'answer to q2');
      expect(h.requests, 2);
      expect(await h.cache.count(), 2);
    });

    test('keys requests by Content-Type', () async {
      echo();
      await post('q', headers: {'content-type': 'application/json'});
      await post('q', headers: {'content-type': 'application/graphql'});
      await post('q', headers: {'content-type': 'application/json'});
      expect(h.requests, 2);
    });

    test('keys requests by keyHeaders only', () async {
      echo();
      const byLanguage = CachePost(
        freshFor: Duration(minutes: 5),
        keyHeaders: ['Accept-Language'],
      );
      await post(
        'q',
        cachePost: byLanguage,
        headers: {'accept-language': 'en'},
      );
      await post(
        'q',
        cachePost: byLanguage,
        headers: {'accept-language': 'ja'},
      );
      expect(h.requests, 2);
      final hit = await post(
        'q',
        cachePost: byLanguage,
        headers: {'accept-language': 'ja', 'x-trace': '1'},
      );
      expect(hit.cacheInfo.source, CacheSource.cache);
      expect(h.requests, 2);
    });

    test('keys requests by headers from headersBuilder', () async {
      echo();
      var language = 'en';
      Future<CachedResponse> localized() => h.cache.post(
        uri,
        body: 'q',
        cachePost: const CachePost(
          freshFor: Duration(minutes: 5),
          keyHeaders: ['accept-language'],
        ),
        headersBuilder: () async => {'accept-language': language},
      );
      await localized();
      language = 'ja';
      expect((await localized()).cacheInfo.source, CacheSource.network);
      expect(h.network.requests.last.headers['accept-language'], 'ja');
      expect((await localized()).cacheInfo.source, CacheSource.cache);
    });

    test('with a conditional header, is sent without being stored', () async {
      echo();
      final r = await post('q', headers: {'if-none-match': '"1"'});
      expect(r.cacheInfo.notStoredReason, NotStoredReason.notCacheable);
      expect(await h.cache.count(), 0);
    });

    test('with validators, is evicted like one without them', () async {
      echo(headers: {'etag': '"1"'});
      await post('q');
      final entry = (await h.cache.entries()).single;
      expect(entry.evictFirstAfter, isNotNull);
    });

    test('is found by URL only when no GET response is stored', () async {
      echo();
      await post('q');
      expect((await h.cache.peek(url))?.isStored, isTrue);
      expect(await h.cache.peek(http.Request('GET', uri)), isNull);
    });

    test(
      'with a cacheKey, is stored under the key whatever the body',
      () async {
        echo();
        await post('q1', cacheKey: 'search');
        final r = await post('q2', cacheKey: 'search');
        expect(r.body, 'answer to q1');
        expect(r.cacheInfo.cacheKey, 'search');
        expect(h.requests, 1);
      },
    );

    test('is not mixed with GET responses of the URL', () async {
      h.respond(200, body: 'get', headers: {'cache-control': 'max-age=60'});
      await h.get();
      echo();
      expect((await post('q')).body, 'answer to q');
      expect((await h.get()).body, 'get');
      expect((await post('q')).body, 'answer to q');
      expect(h.requests, 2);
      expect(await h.cache.contains(url), isTrue);
      expect((await h.cache.peek(url))?.etag, isNull);
    });

    test('does not invalidate the GET response of the URL', () async {
      h.respond(200, body: 'get', headers: {'cache-control': 'max-age=60'});
      await h.get();
      echo();
      await post('q');
      expect((await h.get()).cacheInfo.source, CacheSource.cache);
    });

    test('stays fresh for freshFor', () async {
      echo();
      await post('q');
      h.clock.advance(const Duration(minutes: 4));
      expect((await post('q')).cacheInfo.source, CacheSource.cache);
      h.clock.advance(const Duration(minutes: 2));
      expect((await post('q')).cacheInfo.source, CacheSource.network);
      expect(h.requests, 2);
    });

    test('uses a shorter max-age of the response', () async {
      echo(headers: {'cache-control': 'max-age=60'});
      final r = await post('q');
      expect(r.cacheInfo.freshUntil, h.clock.now().add(Duration(minutes: 1)));
      h.clock.advance(const Duration(seconds: 90));
      await post('q');
      expect(h.requests, 2);
    });

    test('ignores a longer max-age of the response', () async {
      echo(headers: {'cache-control': 'max-age=3600'});
      await post('q');
      h.clock.advance(const Duration(minutes: 6));
      await post('q');
      expect(h.requests, 2);
    });

    for (final (status, cc, reason) in [
      (200, 'no-store', NotStoredReason.noStore),
      (200, 'no-cache', NotStoredReason.notCacheable),
      (404, 'max-age=60', NotStoredReason.notCacheable),
      (500, 'max-age=60', NotStoredReason.notCacheable),
      (302, 'max-age=60', NotStoredReason.notCacheable),
    ]) {
      test('is not stored for $status with $cc', () async {
        echo(status: status, headers: {'cache-control': cc});
        final r = await post('q');
        expect(r.cacheInfo.notStoredReason, reason);
        await post('q');
        expect(h.requests, 2);
        expect(await h.cache.count(), 0);
      });
    }

    test('a 404 is not remembered for GET', () async {
      echo(status: 404);
      await post('q');
      h.respond(200, body: 'get', headers: {'cache-control': 'max-age=60'});
      expect((await h.get()).body, 'get');
    });

    test(
      'a 404 removes the stored response to the same request only',
      () async {
        echo();
        await post('q1');
        await post('q2');
        h.respond(200, body: 'get', headers: {'cache-control': 'max-age=60'});
        await h.get();
        h.clock.advance(const Duration(minutes: 6));
        echo(status: 404);
        await post('q1');
        final kinds = [for (final e in await h.cache.entries()) e.method]
          ..sort();
        expect(kinds, ['GET', 'POST']);
      },
    );

    test('is not revalidated', () async {
      echo(headers: {'etag': '"1"', 'last-modified': httpDate(h.clock.now())});
      await post('q');
      h.clock.advance(const Duration(minutes: 6));
      await post('q');
      final second = h.network.requests.last;
      expect(second.headers.containsKey('if-none-match'), isFalse);
      expect(second.headers.containsKey('if-modified-since'), isFalse);
    });

    test('ignores stale-while-revalidate', () async {
      echo(headers: {'cache-control': 'stale-while-revalidate=600'});
      await post('q');
      h.clock.advance(const Duration(minutes: 6));
      final r = await post('q');
      expect(r.cacheInfo.source, CacheSource.network);
    });

    test('returns the stale response offline', () async {
      echo();
      await post('q');
      h.clock.advance(const Duration(minutes: 6));
      h.network.offline = true;
      final r = await post('q');
      expect(r.body, 'answer to q');
      expect(r.cacheInfo.staleReason, StaleReason.offline);
    });

    test('returns the stale response after a server error', () async {
      echo(headers: {'cache-control': 'stale-if-error=600'});
      await post('q');
      h.clock.advance(const Duration(minutes: 6));
      echo(status: 503);
      final r = await post('q');
      expect(r.statusCode, 200);
      expect(r.cacheInfo.staleReason, StaleReason.staleIfError);
    });

    test('cacheOnly returns the stored response or a miss', () async {
      echo();
      await post('q');
      h.clock.advance(const Duration(minutes: 6));
      final stale = await post('q', policy: CachePolicy.cacheOnly);
      expect(stale.body, 'answer to q');
      expect(stale.cacheInfo.staleReason, StaleReason.cacheOnly);
      final miss = await post('other', policy: CachePolicy.cacheOnly);
      expect(miss.statusCode, 504);
      expect(h.requests, 1);
    });

    test('reload sends the request and replaces the response', () async {
      echo();
      await post('q');
      final r = await post('q', policy: CachePolicy.reload);
      expect(r.cacheInfo.source, CacheSource.network);
      expect(await h.cache.count(), 1);
      expect(h.requests, 2);
    });

    test('concurrent identical requests share one fetch', () async {
      final gate = Completer<void>();
      h.serve((r) async {
        await gate.future;
        return FakeResponse(
          200,
          body: 'answer to ${(r as http.Request).body}',
          headers: {'date': httpDate(h.clock.now())},
        );
      });
      final a = post('q1');
      final b = post('q1');
      final c = post('q2');
      await settle();
      gate.complete();
      expect((await a).body, 'answer to q1');
      expect((await b).body, 'answer to q1');
      expect((await c).body, 'answer to q2');
      expect(h.requests, 2);
    });

    test('emits updates and counts in stats', () async {
      final changes = <CacheChange>[];
      final sub = h.cache.updates.listen(changes.add);
      addTearDown(sub.cancel);
      echo();
      await post('q');
      await post('q');
      await settle();
      expect(changes.single.type, CacheChangeType.stored);
      expect(h.cache.stats.hits, 1);
      expect(h.cache.stats.misses, 1);
    });

    test('with a streamed body, is sent without being stored', () async {
      h.respond(200, body: 'get', headers: {'cache-control': 'max-age=60'});
      await h.get();
      echo();
      final request = http.StreamedRequest('POST', uri);
      unawaited(request.sink.close());
      final r = await h.cache.send(request, cachePost: fiveMinutes);
      await r.stream.drain<void>();
      expect(r.cacheInfo.notStoredReason, NotStoredReason.streamedBody);
      expect(await h.cache.count(), 1);
      expect((await h.get()).cacheInfo.source, CacheSource.cache);
    });

    test('is only for POST', () async {
      expect(
        () => h.cache.send(http.Request('PUT', uri), cachePost: fiveMinutes),
        throwsArgumentError,
      );
    });
  });

  group('a write to the same URL', () {
    for (final method in ['POST', 'PUT', 'PATCH', 'DELETE']) {
      test(
        '$method without CachePost removes the stored POST responses',
        () async {
          echo();
          echo(path: 'https://example.com/other');
          await post('q1');
          await post('q2');
          await post('q3', path: 'https://example.com/other');
          h.respond(204);
          final write = await h.cache.send(http.Request(method, uri));
          await write.stream.drain<void>();
          expect(await h.cache.count(), 1);
          echo();
          await post('q1');
          expect(h.requests, 5);
        },
      );
    }

    test('keeps a response stored under a cacheKey', () async {
      echo();
      await post('q1', cacheKey: 'search');
      h.respond(204);
      final write = await h.cache.send(http.Request('POST', uri));
      await write.stream.drain<void>();
      expect(await h.cache.contains('search'), isTrue);
    });

    test('that fails keeps them', () async {
      echo();
      await post('q');
      h.respond(500);
      await h.cache.post(uri, body: 'write');
      expect(await h.cache.count(), 1);
    });
  });

  test('a stored POST response survives reopening a DiskStore', () async {
    final root = await Directory.systemTemp.createTemp('net_cache_post');
    // The store closes before its directory goes: Windows refuses to delete
    // files that are open.
    addTearDown(() async {
      await h.close();
      await root.delete(recursive: true);
    });
    DiskStore open() =>
        DiskStore(root, maxBytes: 1 << 20, flushDelay: Duration.zero);
    await h.close();
    h = Harness(store: open());
    echo();
    await post('q');
    await h.close();
    h = Harness(store: open());
    final r = await post('q');
    expect(r.body, 'answer to q');
    expect(r.cacheInfo.source, CacheSource.cache);
    expect((await h.cache.entries()).single.method, 'POST');
  }, testOn: 'vm');

  group('post', () {
    test('sends form fields and bytes', () async {
      echo();
      await h.cache.post(uri, body: {'a': '1'}, cachePost: fiveMinutes);
      await h.cache.post(uri, body: [1, 2, 3]);
      final first = h.network.requests[0] as http.Request;
      expect(first.bodyFields, {'a': '1'});
      final second = h.network.requests[1] as http.Request;
      expect(second.bodyBytes, [1, 2, 3]);
    });

    test('rejects other body types', () async {
      expect(() => h.cache.post(uri, body: 1), throwsArgumentError);
    });
  });
}
