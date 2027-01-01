import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:net_cache/net_cache.dart';
import 'package:net_cache/testing.dart';
import 'package:test/test.dart';

import 'helpers.dart';

void main() {
  late Harness h;

  setUp(() => h = Harness());
  tearDown(() => h.close());

  group('storing', () {
    final storableWithoutFreshness = [200, 203, 204, 300, 301, 308];
    for (final status in storableWithoutFreshness) {
      test('$status without explicit freshness is stored', () async {
        h.respond(status, headers: {'etag': '"1"'});
        await h.get();
        expect(await h.cache.contains(url), isTrue);
      });
    }

    for (final status in [201, 302, 307, 400, 403, 500, 503]) {
      test('$status without explicit freshness is not stored', () async {
        h.respond(status);
        final r = await h.get();
        expect(r.statusCode, status);
        expect(r.cacheInfo.isStored, isFalse);
        expect(await h.cache.contains(url), isFalse);
      });
    }

    for (final status in [302, 403, 500]) {
      test('$status with max-age is stored', () async {
        h.respond(status, headers: {'cache-control': 'max-age=60'});
        await h.get();
        final second = await h.get();
        expect(second.statusCode, status);
        expect(second.cacheInfo.source, CacheSource.cache);
        expect(h.requests, 1);
      });
    }

    test('204 is stored and returned with an empty body', () async {
      h.respond(204, body: '', headers: {'cache-control': 'max-age=60'});
      await h.get();
      final r = await h.get();
      expect(r.statusCode, 204);
      expect(r.body, isEmpty);
      expect(r.cacheInfo.source, CacheSource.cache);
    });

    test('404 with max-age is stored', () async {
      h.respond(404, body: 'missing', headers: {'cache-control': 'max-age=60'});
      await h.get();
      final r = await h.get();
      expect(r.statusCode, 404);
      expect(r.body, 'missing');
      expect(h.requests, 1);
      expect(await h.cache.contains(url), isTrue);
    });

    test(
      '404 without freshness is remembered in memory for a minute',
      () async {
        h.respond(404, body: 'missing');
        await h.get();
        expect(await h.cache.contains(url), isFalse);
        final again = await h.get();
        expect(again.statusCode, 404);
        expect(again.body, 'missing');
        expect(h.requests, 1);
        h.clock.advance(const Duration(seconds: 61));
        await h.get();
        expect(h.requests, 2);
      },
    );

    test(
      'a 404 with a body over 64 KB is remembered with an empty body',
      () async {
        h.respond(404, body: 'x' * (64 * 1024 + 1));
        final first = await h.get();
        expect(first.body.length, 64 * 1024 + 1);
        final again = await h.get();
        expect(again.statusCode, 404);
        expect(again.body, isEmpty);
        expect(again.headers['content-length'], '0');
        expect(h.requests, 1);
      },
    );

    test('a successful POST forgets a remembered 404', () async {
      h.respond(404, body: 'missing');
      await h.get();
      h.serve(
        (request) => request.method == 'POST'
            ? FakeResponse(201)
            : FakeResponse(200, body: 'created'),
      );
      await h.cache.client.post(uri, body: 'new');
      final r = await h.get();
      expect(r.body, 'created');
      expect(h.requests, 3);
    });

    test('network responses tell why they were not stored', () async {
      h.respond(200, headers: {'cache-control': 'max-age=60'});
      final stored = await h.get();
      expect(stored.cacheInfo.isStored, isTrue);
      expect(stored.cacheInfo.notStoredReason, isNull);
      await h.cache.remove(url);
      for (final (headers, policy, reason) in [
        (
          {'cache-control': 'no-store'},
          CachePolicy.standard,
          NotStoredReason.noStore,
        ),
        (<String, String>{}, CachePolicy.networkOnly, NotStoredReason.policy),
        ({'vary': '*'}, CachePolicy.standard, NotStoredReason.notCacheable),
      ]) {
        h.respond(200, headers: headers);
        final r = await h.get(policy: policy);
        expect(r.cacheInfo.isStored, isFalse);
        expect(r.cacheInfo.notStoredReason, reason, reason: '$headers');
      }
      h.respond(500);
      expect(
        (await h.get()).cacheInfo.notStoredReason,
        NotStoredReason.notCacheable,
      );
    });

    test('revalidate and reload do not use a remembered 404', () async {
      h.respond(404, body: 'missing');
      await h.get();
      h.respond(200, body: 'back', headers: {'cache-control': 'max-age=60'});
      final revalidated = await h.get(policy: CachePolicy.revalidate);
      expect(revalidated.body, 'back');
      expect(h.requests, 2);

      await h.cache.remove(url);
      h.respond(404, body: 'missing');
      await h.get();
      expect(await h.cache.contains(url), isFalse);
      h.respond(200, body: 'back');
      expect((await h.get(policy: CachePolicy.reload)).body, 'back');
      expect(h.requests, 4);
    });

    test('a response stored after a remembered 404 takes its place', () async {
      h.respond(404, body: 'missing');
      await h.get();
      // The resource appears: a reload stores it.
      h.respond(200, body: 'here', headers: {'cache-control': 'max-age=60'});
      expect((await h.get(policy: CachePolicy.reload)).body, 'here');
      await h.cache.flush();
      final next = await h.get();
      expect(next.statusCode, 200);
      expect(next.body, 'here');
      expect(next.cacheInfo.source, CacheSource.cache);
      expect(h.requests, 2);
    });

    test('a response that is not stored also takes the place of a '
        'remembered 404', () async {
      h.respond(404, body: 'missing');
      await h.get();
      h.respond(200, body: 'here', headers: {'cache-control': 'no-store'});
      expect((await h.get(policy: CachePolicy.reload)).body, 'here');
      // Not the remembered 404: the origin is asked.
      final next = await h.get();
      expect(next.statusCode, 200);
      expect(next.cacheInfo.source, CacheSource.network);
      expect(h.requests, 3);
    });

    test('a server error or a request that may not write keeps a '
        'remembered 404', () async {
      h.respond(404, body: 'missing');
      await h.get();
      h.respond(503);
      expect((await h.get(policy: CachePolicy.reload)).statusCode, 503);
      h.respond(200, body: 'here');
      expect((await h.get(policy: CachePolicy.networkOnly)).statusCode, 200);
      final next = await h.get();
      expect(next.statusCode, 404);
      expect(next.cacheInfo.source, CacheSource.cache);
      expect(h.requests, 3);
    });

    test('a HEAD that finds the resource forgets a remembered 404', () async {
      h.respond(404, body: 'missing');
      await h.get();
      h.respond(200, body: 'here');
      await h.cache.client.head(uri);
      final next = await h.get();
      expect(next.statusCode, 200);
      expect(h.requests, 3);
    });

    for (final status in [405, 414, 501]) {
      test('$status is stored only with explicit freshness', () async {
        h.respond(status);
        await h.get();
        expect(await h.cache.contains(url), isFalse);
        h.respond(status, headers: {'cache-control': 'max-age=60'});
        await h.get();
        expect(await h.cache.contains(url), isTrue);
      });
    }

    test('no-store in the response is not stored', () async {
      h.respond(200, headers: {'cache-control': 'no-store, max-age=60'});
      await h.get();
      await h.get();
      expect(h.requests, 2);
      expect(await h.cache.contains(url), isFalse);
    });

    test('no-store in the request neither reads nor writes', () async {
      h.respond(200, headers: {'cache-control': 'max-age=60'});
      await h.get();
      final r = await h.get(headers: {'cache-control': 'no-store'});
      expect(r.cacheInfo.source, CacheSource.network);
      expect(h.requests, 2);
      h.respond(200, body: 'new', headers: {'cache-control': 'max-age=60'});
      await h.get(headers: {'cache-control': 'no-store'});
      expect((await h.get()).body, 'body');
    });

    test(
      'private is stored; s-maxage and proxy-revalidate are ignored',
      () async {
        h.respond(
          200,
          headers: {
            'cache-control':
                'private, max-age=60, s-maxage=0, proxy-revalidate',
          },
        );
        await h.get();
        h.clock.advance(const Duration(seconds: 30));
        expect((await h.get()).cacheInfo.source, CacheSource.cache);
        expect(h.requests, 1);
      },
    );

    test('responses to requests with Authorization are stored', () async {
      h.respond(200, headers: {'cache-control': 'max-age=60'});
      await h.get(headers: {'authorization': 'Bearer t'});
      expect(await h.cache.contains(url), isTrue);
    });

    test('AuthorizedStorage.none does not store them', () async {
      final strict = Harness(storeAuthorizedResponses: AuthorizedStorage.none);
      addTearDown(strict.close);
      strict.respond(200, headers: {'cache-control': 'max-age=60'});
      await strict.get(headers: {'authorization': 'Bearer t'});
      expect(await strict.cache.contains(url), isFalse);
      strict.respond(404);
      await strict.get(headers: {'authorization': 'Bearer t'});
      await strict.get(headers: {'authorization': 'Bearer t'});
      expect(strict.requests, 3, reason: 'a 404 is not remembered either');
    });

    test('206 and Range requests pass through', () async {
      h.serve((r) {
        expect(r.headers['range'], 'bytes=0-1');
        return FakeResponse(
          206,
          body: 'bo',
          headers: {
            'cache-control': 'max-age=60',
            'content-range': 'bytes 0-1/4',
          },
        );
      });
      final r = await h.get(headers: {'range': 'bytes=0-1'});
      expect(r.statusCode, 206);
      expect(await h.cache.contains(url), isFalse);
      h.respond(206, headers: {'cache-control': 'max-age=60'});
      await h.get();
      expect(await h.cache.contains(url), isFalse);
    });

    test('a truncated body is not stored', () async {
      h.serve(
        (_) => FakeResponse(
          200,
          body: 'short',
          contentLength: 100,
          headers: {'cache-control': 'max-age=60'},
        ),
      );
      final response = await h.cache.send(http.Request('GET', uri));
      await response.stream.drain<void>().catchError((Object _) {});
      expect(await h.cache.contains(url), isFalse);
    });

    test('a body that fails midway is not stored', () async {
      final body = StreamController<List<int>>();
      h.serve(
        (_) => FakeResponse(
          200,
          body: body.stream,
          headers: {'cache-control': 'max-age=60'},
        ),
      );
      final response = await h.cache.send(http.Request('GET', uri));
      final done = response.stream.toBytes();
      body.add([1, 2, 3]);
      body.addError(http.ClientException('reset'));
      await body.close();
      await expectLater(done, throwsA(isA<NetCacheNetworkException>()));
      expect(await h.cache.contains(url), isFalse);
    });

    test('a body with Content-Encoding is not checked against '
        'Content-Length, and the header is not stored', () async {
      h.serve(
        (_) => FakeResponse(
          200,
          body: 'decoded body',
          contentLength: 5,
          headers: {'cache-control': 'max-age=60', 'content-encoding': 'gzip'},
        ),
      );
      await h.get();
      final r = await h.get();
      expect(r.cacheInfo.source, CacheSource.cache);
      expect(r.body, 'decoded body');
      expect(r.headers['content-encoding'], isNull);
      expect(r.headers['content-length'], '12');
    });

    test(
      'Content-Length is not stored, and served from the body size',
      () async {
        h.respond(
          200,
          body: 'twelve bytes',
          headers: {'cache-control': 'max-age=60'},
        );
        await h.get();
        final entry = (await h.cache.entries()).single;
        expect(entry.headers.containsKey('content-length'), isFalse);
        expect(entry.size, 12);
        final r = await h.get();
        expect(r.cacheInfo.source, CacheSource.cache);
        expect(r.headers['content-length'], '12');
        await h.cache.put(
          Uri.parse('https://example.com/put'),
          utf8.encode('abc'),
          freshFor: const Duration(minutes: 1),
        );
        final put = (await h.cache.entries()).firstWhere(
          (e) => e.url.path == '/put',
        );
        expect(put.headers.containsKey('content-length'), isFalse);
      },
    );

    test('hop-by-hop headers and Set-Cookie are not stored', () async {
      h.respond(
        200,
        headers: {
          'cache-control': 'max-age=60',
          'connection': 'keep-alive, x-private',
          'keep-alive': 'timeout=5',
          'x-private': '1',
          'transfer-encoding': 'chunked',
          'set-cookie': 'a=b',
          'x-kept': 'yes',
        },
      );
      await h.get();
      final r = await h.get();
      expect(r.headers['keep-alive'], isNull);
      expect(r.headers['x-private'], isNull);
      expect(r.headers['transfer-encoding'], isNull);
      expect(r.headers['set-cookie'], isNull);
      expect(r.headers['x-kept'], 'yes');
    });

    test('storeSetCookie keeps Set-Cookie', () async {
      final cookies = Harness(storeSetCookie: true);
      addTearDown(cookies.close);
      cookies.respond(
        200,
        headers: {'cache-control': 'max-age=60', 'set-cookie': 'a=b'},
      );
      await cookies.get();
      expect((await cookies.get()).headers['set-cookie'], 'a=b');
    });

    test('a stored response returns all its headers', () async {
      h.respond(
        200,
        headers: {
          'cache-control': 'max-age=60',
          'content-type': 'application/json',
          'x-custom': 'v',
        },
      );
      await h.get();
      final r = await h.get();
      expect(r.headers['content-type'], 'application/json');
      expect(r.headers['x-custom'], 'v');
    });
  });

  group('freshness', () {
    test('a fresh response is used without the network', () async {
      h.respond(200, headers: {'cache-control': 'max-age=60'});
      await h.get();
      h.clock.advance(const Duration(seconds: 59));
      expect((await h.get()).cacheInfo.source, CacheSource.cache);
      expect(h.requests, 1);
    });

    test('max-age=0 revalidates on every use', () async {
      h.respond(200, headers: {'cache-control': 'max-age=0', 'etag': '"1"'});
      await h.get();
      h.respond(304, headers: {'etag': '"1"'});
      final r = await h.get();
      expect(r.cacheInfo.source, CacheSource.revalidated);
      expect(h.requests, 2);
    });

    test('an invalid Expires is stale at once', () async {
      h.respond(200, headers: {'expires': '0', 'etag': '"1"'});
      await h.get();
      h.respond(304, headers: {'etag': '"1"'});
      expect((await h.get()).cacheInfo.source, CacheSource.revalidated);
    });

    test('heuristic freshness is reported', () async {
      final lastModified = h.clock.now().subtract(const Duration(hours: 10));
      h.respond(200, headers: {'last-modified': httpDate(lastModified)});
      final first = await h.get();
      expect(first.cacheInfo.isHeuristicFreshness, isTrue);
      expect(
        first.cacheInfo.freshUntil,
        h.clock.now().add(const Duration(hours: 1)),
      );
      h.clock.advance(const Duration(minutes: 59));
      expect((await h.get()).cacheInfo.source, CacheSource.cache);
    });

    test('no freshness without Last-Modified by default', () async {
      h.respond(200, headers: {'etag': '"1"'});
      await h.get();
      h.respond(304, headers: {'etag': '"1"'});
      expect((await h.get()).cacheInfo.source, CacheSource.revalidated);
    });

    test('minimumFreshness overrides the server', () async {
      final o = Harness(
        freshness: const FreshnessOptions(
          minimumFreshness: Duration(minutes: 10),
        ),
      );
      addTearDown(o.close);
      o.respond(200, headers: {'cache-control': 'max-age=0'});
      await o.get();
      o.clock.advance(const Duration(minutes: 5));
      expect((await o.get()).cacheInfo.source, CacheSource.cache);
    });

    test('ignoreNoCache overrides no-cache but never no-store', () async {
      final o = Harness(
        freshness: const FreshnessOptions(
          ignoreNoCache: true,
          minimumFreshness: Duration(minutes: 10),
        ),
      );
      addTearDown(o.close);
      o.respond(200, headers: {'cache-control': 'no-cache'});
      await o.get();
      expect((await o.get()).cacheInfo.source, CacheSource.cache);
      o.respond(
        200,
        headers: {'cache-control': 'no-store'},
        path: '$url/no-store',
      );
      await o.get(path: '$url/no-store');
      expect(await o.cache.contains('$url/no-store'), isFalse);
    });

    test('immutable skips revalidation while fresh, not when forced', () async {
      h.respond(
        200,
        headers: {'cache-control': 'max-age=3600, immutable', 'etag': '"1"'},
      );
      await h.get();
      expect((await h.get()).cacheInfo.source, CacheSource.cache);
      h.respond(304, headers: {'etag': '"1"'});
      final forced = await h.get(policy: CachePolicy.revalidate);
      expect(forced.cacheInfo.source, CacheSource.revalidated);
      expect(h.requests, 2);
    });
  });

  group('request directives', () {
    setUp(() {
      h.respond(200, headers: {'cache-control': 'max-age=600', 'etag': '"1"'});
    });

    test('no-cache forces revalidation', () async {
      await h.get();
      h.respond(304, headers: {'etag': '"1"'});
      final r = await h.get(headers: {'cache-control': 'no-cache'});
      expect(r.cacheInfo.source, CacheSource.revalidated);
    });

    test(
      'Pragma: no-cache without Cache-Control forces revalidation',
      () async {
        await h.get();
        h.respond(304, headers: {'etag': '"1"'});
        final r = await h.get(headers: {'pragma': 'no-cache'});
        expect(r.cacheInfo.source, CacheSource.revalidated);
      },
    );

    test('max-age limits the age accepted', () async {
      await h.get();
      h.clock.advance(const Duration(seconds: 100));
      h.respond(304, headers: {'etag': '"1"'});
      final r = await h.get(headers: {'cache-control': 'max-age=50'});
      expect(r.cacheInfo.source, CacheSource.revalidated);
    });

    test('min-fresh requires remaining freshness', () async {
      await h.get();
      h.clock.advance(const Duration(seconds: 500));
      h.respond(304, headers: {'etag': '"1"'});
      final r = await h.get(headers: {'cache-control': 'min-fresh=200'});
      expect(r.cacheInfo.source, CacheSource.revalidated);
    });

    test('max-stale accepts stale responses', () async {
      await h.get();
      h.clock.advance(const Duration(seconds: 700));
      final r = await h.get(headers: {'cache-control': 'max-stale=200'});
      expect(r.cacheInfo.source, CacheSource.cache);
      expect(r.cacheInfo.isStale, isTrue);
      expect(r.cacheInfo.staleReason, StaleReason.maxStale);
      final unlimited = await h.get(headers: {'cache-control': 'max-stale'});
      expect(unlimited.cacheInfo.isStale, isTrue);
      expect(h.requests, 1);
    });

    test('max-stale does not override must-revalidate', () async {
      h.respond(
        200,
        headers: {'cache-control': 'max-age=1, must-revalidate'},
        path: '$url/mr',
      );
      await h.get(path: '$url/mr');
      h.clock.advance(const Duration(seconds: 10));
      final r = await h.get(
        path: '$url/mr',
        headers: {'cache-control': 'max-stale'},
      );
      expect(r.cacheInfo.source, CacheSource.network);
    });

    test('only-if-cached returns 504 without a usable response', () async {
      final miss = await h.get(headers: {'cache-control': 'only-if-cached'});
      expect(miss.statusCode, 504);
      expect(miss.cacheInfo.source, CacheSource.cacheMiss);
      expect(h.requests, 0);
      await h.get();
      final hit = await h.get(headers: {'cache-control': 'only-if-cached'});
      expect(hit.statusCode, 200);
      h.clock.advance(const Duration(hours: 1));
      final stale = await h.get(headers: {'cache-control': 'only-if-cached'});
      expect(stale.statusCode, 504);
      expect(h.requests, 1);
    });

    test('caller conditional headers pass through, 304 included', () async {
      await h.get();
      h.serve((r) {
        expect(r.headers['if-none-match'], '"mine"');
        return FakeResponse(304, headers: {'etag': '"mine"'});
      });
      final r = await h.get(headers: {'if-none-match': '"mine"'});
      expect(r.statusCode, 304);
      expect(r.cacheInfo.source, CacheSource.notModifiedPassthrough);
      expect(h.requests, 2);
    });
  });

  group('revalidation', () {
    test('sends If-None-Match and If-Modified-Since', () async {
      final lastModified = httpDate(DateTime.utc(2026, 1, 1));
      h.respond(
        200,
        headers: {
          'cache-control': 'max-age=0',
          'etag': 'W/"weak"',
          'last-modified': lastModified,
        },
      );
      await h.get();
      h.serve((r) {
        expect(r.headers['if-none-match'], 'W/"weak"');
        expect(r.headers['if-modified-since'], lastModified);
        return FakeResponse(304);
      });
      expect((await h.get()).cacheInfo.source, CacheSource.revalidated);
    });

    test('does not use Date as If-Modified-Since', () async {
      h.respond(200, headers: {'cache-control': 'max-age=0'});
      await h.get();
      h.serve((r) {
        expect(r.headers.containsKey('if-modified-since'), isFalse);
        expect(r.headers.containsKey('if-none-match'), isFalse);
        return FakeResponse(200, body: 'again');
      });
      expect((await h.get()).body, 'again');
    });

    test('304 updates the stored headers and freshness', () async {
      h.respond(
        200,
        body: 'original',
        headers: {
          'cache-control': 'max-age=10',
          'etag': '"1"',
          'x-version': 'a',
          'content-type': 'text/plain',
        },
      );
      await h.get();
      h.clock.advance(const Duration(seconds: 20));
      h.respond(
        304,
        body: '',
        headers: {
          'cache-control': 'max-age=100',
          'etag': '"1"',
          'x-version': 'b',
          'content-length': '0',
        },
      );
      final r = await h.get();
      expect(r.statusCode, 200);
      expect(r.body, 'original');
      expect(r.headers['x-version'], 'b');
      expect(r.headers['content-type'], 'text/plain');
      expect(r.headers['content-length'], '8');
      h.clock.advance(const Duration(seconds: 50));
      expect((await h.get()).cacheInfo.source, CacheSource.cache);
      expect(h.cache.stats.revalidations, 1);
    });

    test(
      'a 304 with another ETag downloads again without conditions',
      () async {
        h.respond(
          200,
          body: 'v1',
          headers: {'cache-control': 'max-age=0', 'etag': '"1"'},
        );
        await h.get();
        var calls = 0;
        h.serve((r) {
          calls++;
          if (r.headers.containsKey('if-none-match')) {
            return FakeResponse(304, headers: {'etag': '"2"'});
          }
          return FakeResponse(200, body: 'v2', headers: {'etag': '"2"'});
        });
        final r = await h.get();
        expect(r.body, 'v2');
        expect(r.cacheInfo.source, CacheSource.network);
        expect(calls, 2);
      },
    );

    test('200 on revalidation replaces the entry and notifies', () async {
      h.respond(
        200,
        body: 'v1',
        headers: {'cache-control': 'max-age=0', 'etag': '"1"'},
      );
      await h.get();
      await h.cache.flush();
      final changes = <CacheChange>[];
      final sub = h.cache.updates.listen(changes.add);
      addTearDown(sub.cancel);
      h.respond(
        200,
        body: 'v2',
        headers: {'cache-control': 'max-age=60', 'etag': '"2"'},
      );
      expect((await h.get()).body, 'v2');
      expect((await h.get()).body, 'v2');
      await settle();
      expect(changes.map((c) => c.type), [CacheChangeType.updated]);
    });

    test(
      '404 on revalidation removes the entry and does not return it',
      () async {
        h.respond(200, headers: {'cache-control': 'max-age=0', 'etag': '"1"'});
        await h.get();
        h.respond(404, body: 'gone');
        final r = await h.get();
        expect(r.statusCode, 404);
        expect(r.body, 'gone');
        expect(await h.cache.contains(url), isFalse);
      },
    );

    test('410 on revalidation removes the entry', () async {
      h.respond(200, headers: {'cache-control': 'max-age=0', 'etag': '"1"'});
      await h.get();
      h.respond(410);
      expect((await h.get()).statusCode, 410);
      expect(await h.cache.contains(url), isFalse);
    });

    test('500 on revalidation is returned and the entry is kept', () async {
      h.respond(200, headers: {'cache-control': 'max-age=0', 'etag': '"1"'});
      await h.get();
      h.respond(500, body: 'oops');
      final r = await h.get();
      expect(r.statusCode, 500);
      expect(await h.cache.contains(url), isTrue);
    });

    test('no-cache with a field list is treated as no-cache', () async {
      h.respond(
        200,
        headers: {
          'cache-control': 'max-age=600, no-cache="set-cookie"',
          'etag': '"1"',
        },
      );
      await h.get();
      h.respond(304, headers: {'etag': '"1"'});
      expect((await h.get()).cacheInfo.source, CacheSource.revalidated);
    });

    test('conditionalRequests: false downloads again', () async {
      final web = Harness(conditionalRequests: false);
      addTearDown(web.close);
      web.respond(200, headers: {'cache-control': 'max-age=0', 'etag': '"1"'});
      await web.get();
      web.serve((r) {
        expect(r.headers.containsKey('if-none-match'), isFalse);
        return FakeResponse(200, body: 'again');
      });
      expect((await web.get()).body, 'again');
    });
  });

  group('stale responses', () {
    test('stale-while-revalidate returns stale and revalidates once', () async {
      h.respond(
        200,
        body: 'v1',
        headers: {
          'cache-control': 'max-age=10, stale-while-revalidate=60',
          'etag': '"1"',
        },
      );
      await h.get();
      h.clock.advance(const Duration(seconds: 20));
      final gate = Completer<void>();
      var revalidations = 0;
      h.serve((r) async {
        revalidations++;
        await gate.future;
        return FakeResponse(
          200,
          body: 'v2',
          headers: {
            'cache-control': 'max-age=10, stale-while-revalidate=60',
            'etag': '"2"',
          },
        );
      });
      final changes = <CacheChange>[];
      final sub = h.cache.updates.listen(changes.add);
      addTearDown(sub.cancel);
      final results = await Future.wait([h.get(), h.get(), h.get()]);
      for (final r in results) {
        expect(r.body, 'v1');
        expect(r.cacheInfo.source, CacheSource.staleWhileRevalidate);
        expect(r.cacheInfo.staleReason, StaleReason.staleWhileRevalidate);
      }
      await settle();
      expect(revalidations, 1);
      gate.complete();
      await settle();
      expect(changes.map((c) => c.type), contains(CacheChangeType.updated));
      expect((await h.get()).body, 'v2');
    });

    test('a failed background revalidation goes to onError and keeps the '
        'entry', () async {
      const swr = {'cache-control': 'max-age=10, stale-while-revalidate=60'};
      h.respond(200, body: 'v1', headers: swr);
      await h.get();
      h.clock.advance(const Duration(seconds: 20));
      h.serve((r) => throw http.ClientException('down', r.url));
      expect((await h.get()).body, 'v1');
      await settle();
      expect(h.errors.single, isA<NetCacheNetworkException>());
      h.respond(503);
      h.clock.advance(const Duration(seconds: 1));
      expect((await h.get()).body, 'v1');
      await settle();
      expect(
        h.errors.last,
        isA<NetCacheHttpStatusException>().having(
          (e) => e.statusCode,
          'statusCode',
          503,
        ),
      );
      expect(await h.cache.contains(url), isTrue);
    });

    test(
      'a background revalidation continues after the caller cancels',
      () async {
        const swr = {'cache-control': 'max-age=10, stale-while-revalidate=60'};
        h.respond(200, body: 'v1', headers: swr);
        await h.get();
        h.clock.advance(const Duration(seconds: 20));
        final gate = Completer<void>();
        h.serve((r) async {
          await gate.future;
          return FakeResponse(200, body: 'v2', headers: swr);
        });
        final abort = Completer<void>();
        final response = await h.cache.send(
          http.Request('GET', uri),
          abortTrigger: abort.future,
        );
        expect(response.cacheInfo.source, CacheSource.staleWhileRevalidate);
        abort.complete();
        await response.stream.drain<void>().catchError((Object _) {});
        gate.complete();
        await settle();
        expect((await h.get()).body, 'v2');
      },
    );

    test('stale-while-revalidate does not apply past its window', () async {
      h.respond(
        200,
        headers: {'cache-control': 'max-age=10, stale-while-revalidate=5'},
      );
      await h.get();
      h.clock.advance(const Duration(seconds: 30));
      expect((await h.get()).cacheInfo.source, CacheSource.network);
    });

    test('stale-if-error returns stale on 5xx', () async {
      h.respond(
        200,
        body: 'v1',
        headers: {'cache-control': 'max-age=10, stale-if-error=60'},
      );
      await h.get();
      h.clock.advance(const Duration(seconds: 30));
      for (final status in [500, 502, 503, 504]) {
        h.respond(status);
        final r = await h.get();
        expect(r.body, 'v1', reason: '$status');
        expect(r.cacheInfo.source, CacheSource.staleIfError);
        expect(r.cacheInfo.staleReason, StaleReason.staleIfError);
      }
      h.clock.advance(const Duration(seconds: 60));
      h.respond(500);
      expect((await h.get()).statusCode, 500);
    });

    test('stale-if-error in the request', () async {
      h.respond(200, body: 'v1', headers: {'cache-control': 'max-age=10'});
      await h.get();
      h.clock.advance(const Duration(seconds: 30));
      h.respond(503);
      final r = await h.get(headers: {'cache-control': 'stale-if-error=60'});
      expect(r.body, 'v1');
      expect(r.cacheInfo.source, CacheSource.staleIfError);
    });

    test('offline returns stale by default, with the reason', () async {
      h.respond(200, body: 'v1', headers: {'cache-control': 'max-age=10'});
      await h.get();
      h.clock.advance(const Duration(days: 20));
      h.network.offline = true;
      final r = await h.get();
      expect(r.body, 'v1');
      expect(r.cacheInfo.isStale, isTrue);
      expect(r.cacheInfo.staleReason, StaleReason.offline);
      expect(h.cache.stats.staleServed, 1);
    });

    test(
      'offline without a stored response throws NetCacheNetworkException',
      () async {
        h.network.offline = true;
        await expectLater(h.get(), throwsA(isA<NetCacheNetworkException>()));
        await expectLater(h.get(), throwsA(isA<http.ClientException>()));
      },
    );

    test('serveStaleWhenOffline: false throws', () async {
      final strict = Harness(serveStaleWhenOffline: false);
      addTearDown(strict.close);
      strict.respond(200, headers: {'cache-control': 'max-age=10'});
      await strict.get();
      strict.clock.advance(const Duration(minutes: 1));
      strict.network.offline = true;
      await expectLater(strict.get(), throwsA(isA<NetCacheNetworkException>()));
    });

    test('maxOfflineStaleness limits offline responses', () async {
      final limited = Harness(maxOfflineStaleness: const Duration(hours: 1));
      addTearDown(limited.close);
      limited.respond(200, headers: {'cache-control': 'max-age=10'});
      await limited.get();
      limited.network.offline = true;
      limited.clock.advance(const Duration(minutes: 30));
      expect((await limited.get()).cacheInfo.isStale, isTrue);
      limited.clock.advance(const Duration(hours: 1));
      await expectLater(
        limited.get(),
        throwsA(isA<NetCacheNetworkException>()),
      );
    });

    for (final directive in ['must-revalidate', 'no-cache']) {
      test('$directive is never returned stale, even offline', () async {
        h.respond(
          200,
          headers: {
            'cache-control':
                'max-age=10, $directive, stale-if-error=600, '
                'stale-while-revalidate=600',
          },
        );
        await h.get();
        h.clock.advance(const Duration(seconds: 30));
        h.network.offline = true;
        await expectLater(h.get(), throwsA(isA<NetCacheNetworkException>()));
        h.network.offline = false;
        h.respond(503);
        expect((await h.get()).statusCode, 503);
      });
    }

    // revalidate and reload never hide a failure behind a stored response,
    // and keep the stored response unless the server says it is gone.
    // (policy, failure, error thrown or status returned, entry kept)
    final failures = <(CachePolicy, String, Object, bool)>[
      for (final policy in [CachePolicy.revalidate, CachePolicy.reload]) ...[
        (policy, 'offline', isA<NetCacheNetworkException>(), true),
        (policy, 'timeout', isA<NetCacheTimeoutException>(), true),
        (policy, '503', 503, true),
        (policy, '404', 404, false),
        (policy, '410', 410, false),
      ],
    ];
    for (final (policy, failure, outcome, kept) in failures) {
      test('${policy.name} with $failure: no stale fallback, entry '
          '${kept ? 'kept' : 'removed'}', () async {
        if (failure == 'timeout') {
          await h.close();
          h = Harness(responseTimeout: const Duration(milliseconds: 50));
        }
        h.respond(
          200,
          body: 'stored',
          headers: {
            'cache-control': 'max-age=10, stale-if-error=86400',
            'etag': '"a"',
          },
        );
        await h.get();
        h.clock.advance(const Duration(minutes: 1));
        switch (failure) {
          case 'offline':
            h.network.offline = true;
          case 'timeout':
            h.serve((_) => Completer<FakeResponse>().future);
          default:
            h.respond(int.parse(failure));
        }
        if (outcome is int) {
          final r = await h.get(policy: policy);
          expect(r.statusCode, outcome);
          expect(r.cacheInfo.source, CacheSource.network);
        } else {
          await expectLater(
            h.get(policy: policy).timeout(const Duration(seconds: 5)),
            throwsA(outcome),
          );
        }
        expect(await h.cache.contains(url), kept);
        if (kept) {
          // The caller can still show the stored response.
          final stored = await h.get(policy: CachePolicy.cacheOnly);
          expect(stored.body, 'stored');
          expect(stored.cacheInfo.isStale, isTrue);
        }
      });
    }
  });

  group('Vary', () {
    Future<CachedResponse> getLang(String lang) =>
        h.get(headers: {'accept-language': lang});

    setUp(() {
      h.serve(
        (r) => FakeResponse(
          200,
          body: 'lang=${r.headers['accept-language']}',
          headers: {'cache-control': 'max-age=60', 'vary': 'Accept-Language'},
        ),
      );
    });

    test('keeps one variant per header value', () async {
      expect((await getLang('en')).body, 'lang=en');
      expect((await getLang('ja')).body, 'lang=ja');
      expect((await getLang('en')).cacheInfo.source, CacheSource.cache);
      expect((await getLang('ja')).body, 'lang=ja');
      expect(h.requests, 2);
    });

    test('compares names case-insensitively and trims values', () async {
      await h.get(headers: {'Accept-Language': 'en'});
      final r = await h.get(headers: {'accept-language': '  en  '});
      expect(r.cacheInfo.source, CacheSource.cache);
    });

    test('a missing header is its own variant', () async {
      await h.get();
      expect((await h.get()).cacheInfo.source, CacheSource.cache);
      expect((await getLang('en')).cacheInfo.source, CacheSource.network);
    });

    test('Vary: * never matches', () async {
      h.serve(
        (_) => FakeResponse(
          200,
          headers: {'cache-control': 'max-age=60', 'vary': '*'},
        ),
      );
      await h.get();
      await h.get();
      expect(h.requests, 2);
    });

    test(
      'Accept-Encoding added by the client does not split variants',
      () async {
        h.serve(
          (_) => FakeResponse(
            200,
            headers: {'cache-control': 'max-age=60', 'vary': 'Accept-Encoding'},
          ),
        );
        await h.get();
        expect((await h.get()).cacheInfo.source, CacheSource.cache);
      },
    );

    test('headers from headersBuilder take part in Vary', () async {
      h.serve(
        (r) => FakeResponse(
          200,
          body: 'for ${r.headers['authorization']}',
          headers: {'cache-control': 'max-age=60', 'vary': 'Authorization'},
        ),
      );
      var built = 0;
      Future<Map<String, String>> builder() async {
        built++;
        return {'authorization': 'Bearer 1'};
      }

      final first = await h.cache.get(uri, headersBuilder: builder);
      expect(first.body, 'for Bearer 1');
      final second = await h.cache.get(uri, headersBuilder: builder);
      expect(second.cacheInfo.source, CacheSource.cache);
      expect(h.requests, 1);
      expect(built, 2);
    });
  });

  group('invalidation', () {
    for (final method in ['POST', 'PUT', 'PATCH', 'DELETE']) {
      test('a successful $method invalidates the URL', () async {
        h.respond(200, headers: {'cache-control': 'max-age=60'});
        await h.get();
        h.network.on(url, (r) {
          if (r.method == method) return FakeResponse(204);
          return FakeResponse(
            200,
            body: 'new',
            headers: {'cache-control': 'max-age=60'},
          );
        });
        final response = await h.cache.client.send(http.Request(method, uri));
        await response.stream.drain<void>();
        expect(await h.cache.contains(url), isFalse);
        expect((await h.get()).body, 'new');
      });
    }

    test('an unsafe request that fails does not invalidate', () async {
      h.respond(200, headers: {'cache-control': 'max-age=60'});
      await h.get();
      h.network.on(url, (r) => FakeResponse(r.method == 'POST' ? 500 : 200));
      await h.cache.client.post(uri);
      expect(await h.cache.contains(url), isTrue);
    });

    test('Location and Content-Location of the same origin are '
        'invalidated', () async {
      for (final path in ['$url/1', '$url/2', 'https://other.com/x']) {
        h.respond(200, headers: {'cache-control': 'max-age=60'}, path: path);
        await h.get(path: path);
      }
      h.network.on(
        'https://example.com/post',
        (_) => FakeResponse(
          201,
          headers: {
            'location': '/a/1',
            'content-location': 'https://other.com/x',
          },
        ),
      );
      await h.cache.client.post(Uri.parse('https://example.com/post'));
      expect(await h.cache.contains('$url/1'), isFalse);
      expect(await h.cache.contains('$url/2'), isTrue);
      expect(await h.cache.contains('https://other.com/x'), isTrue);
    });

    test('HEAD refreshes the headers of a matching entry', () async {
      h.respond(
        200,
        headers: {'cache-control': 'max-age=0', 'etag': '"1"', 'x-v': 'a'},
      );
      await h.get();
      h.network.on(
        url,
        (r) => FakeResponse(
          200,
          headers: {'etag': '"1"', 'x-v': 'b', 'cache-control': 'max-age=60'},
        ),
      );
      await h.cache.client.head(uri);
      final r = await h.get();
      expect(r.cacheInfo.source, CacheSource.cache);
      expect(r.headers['x-v'], 'b');
    });

    test('HEAD with another ETag invalidates the entry', () async {
      h.respond(200, headers: {'cache-control': 'max-age=60', 'etag': '"1"'});
      await h.get();
      h.network.on(url, (_) => FakeResponse(200, headers: {'etag': '"2"'}));
      await h.cache.client.head(uri);
      expect(await h.cache.contains(url), isFalse);
    });
  });

  group('policies', () {
    setUp(() {
      h.respond(200, headers: {'cache-control': 'max-age=600', 'etag': '"1"'});
    });

    test('revalidate sends a conditional request even when fresh', () async {
      await h.get();
      h.respond(304, headers: {'etag': '"1"'});
      final r = await h.get(policy: CachePolicy.revalidate);
      expect(r.cacheInfo.source, CacheSource.revalidated);
    });

    test('revalidate without validators downloads again', () async {
      h.respond(200, body: 'v1', headers: {'cache-control': 'max-age=600'});
      await h.get();
      h.serve((r) {
        expect(r.headers.containsKey('if-none-match'), isFalse);
        return FakeResponse(200, body: 'v2');
      });
      expect((await h.get(policy: CachePolicy.revalidate)).body, 'v2');
    });

    test('reload ignores the cache and stores the result', () async {
      await h.get();
      h.respond(200, body: 'v2', headers: {'cache-control': 'max-age=600'});
      final r = await h.get(policy: CachePolicy.reload);
      expect(r.body, 'v2');
      expect(r.cacheInfo.source, CacheSource.network);
      expect((await h.get()).body, 'v2');
    });

    test('cacheOnly never uses the network', () async {
      final miss = await h.get(policy: CachePolicy.cacheOnly);
      expect(miss.statusCode, 504);
      expect(miss.cacheInfo.source, CacheSource.cacheMiss);
      await h.get();
      h.clock.advance(const Duration(days: 1));
      final stale = await h.get(policy: CachePolicy.cacheOnly);
      expect(stale.statusCode, 200);
      expect(stale.cacheInfo.isStale, isTrue);
      expect(stale.cacheInfo.staleReason, StaleReason.cacheOnly);
      expect(h.requests, 1);
    });

    // (Cache-Control of the stored response, age when read, served)
    final cacheOnlyCases = <(String, Duration, CacheMissReason?)>[
      ('max-age=60', Duration.zero, null),
      ('max-age=60', Duration(hours: 1), null),
      ('max-age=60, must-revalidate', Duration.zero, null),
      (
        'max-age=60, must-revalidate',
        Duration(hours: 1),
        CacheMissReason.revalidationRequired,
      ),
      ('no-cache', Duration.zero, CacheMissReason.revalidationRequired),
    ];
    for (final (cc, age, miss) in cacheOnlyCases) {
      test('cacheOnly with "$cc" after ${age.inMinutes} min: '
          '${miss == null ? 'served' : 'cacheMiss ($miss)'}', () async {
        h.respond(200, body: 'stored', headers: {'cache-control': cc});
        await h.get();
        h.clock.advance(age);
        final r = await h.get(policy: CachePolicy.cacheOnly);
        expect(h.requests, 1);
        if (miss == null) {
          expect(r.statusCode, 200);
          expect(r.body, 'stored');
          expect(r.cacheInfo.source, CacheSource.cache);
          expect(r.cacheInfo.missReason, isNull);
        } else {
          expect(r.statusCode, 504);
          expect(r.cacheInfo.source, CacheSource.cacheMiss);
          expect(r.cacheInfo.missReason, miss);
          // The management API still reads it.
          expect(await h.cache.contains(url), isTrue);
        }
      });
    }

    test(
      'cacheOnly and only-if-cached tell why nothing was returned',
      () async {
        final none = await h.get(policy: CachePolicy.cacheOnly);
        expect(none.cacheInfo.missReason, CacheMissReason.notStored);
        h.respond(200, headers: {'cache-control': 'max-age=60'});
        await h.get();
        h.clock.advance(const Duration(hours: 1));
        final stale = await h.get(headers: {'cache-control': 'only-if-cached'});
        expect(stale.statusCode, 504);
        expect(stale.cacheInfo.source, CacheSource.cacheMiss);
        expect(stale.cacheInfo.missReason, CacheMissReason.stale);
        final accepted = await h.get(
          headers: {'cache-control': 'only-if-cached, max-stale'},
        );
        expect(accepted.statusCode, 200);
        expect(h.requests, 1);
      },
    );

    test('networkOnly neither reads nor writes', () async {
      await h.get(policy: CachePolicy.networkOnly);
      expect(await h.cache.contains(url), isFalse);
      await h.get();
      h.respond(200, body: 'v2', headers: {'cache-control': 'max-age=600'});
      expect((await h.get(policy: CachePolicy.networkOnly)).body, 'v2');
      expect((await h.get()).body, 'body');
    });
  });

  group('keys', () {
    test('the default key ignores the fragment and default port', () async {
      h.respond(200, headers: {'cache-control': 'max-age=60'});
      await h.get();
      final r = await h.cache.get(Uri.parse('HTTPS://EXAMPLE.com:443/a#x'));
      expect(r.cacheInfo.source, CacheSource.cache);
    });

    test('the query is part of the key', () async {
      h.network.on(
        '$url?v=1',
        (_) => FakeResponse(
          200,
          body: '1',
          headers: {'cache-control': 'max-age=60'},
        ),
      );
      h.network.on(
        '$url?v=2',
        (_) => FakeResponse(
          200,
          body: '2',
          headers: {'cache-control': 'max-age=60'},
        ),
      );
      expect((await h.get(path: '$url?v=1')).body, '1');
      expect((await h.get(path: '$url?v=2')).body, '2');
    });

    test('cacheKey shares an entry between signed URLs', () async {
      h.network.on(
        '$url?sig=1',
        (_) => FakeResponse(
          200,
          body: 'image',
          headers: {'cache-control': 'max-age=60'},
        ),
      );
      await h.get(path: '$url?sig=1', cacheKey: 'images/1');
      final r = await h.get(path: '$url?sig=2', cacheKey: 'images/1');
      expect(r.body, 'image');
      expect(r.cacheInfo.cacheKey, 'images/1');
      expect(h.requests, 1);
    });

    test('resolveUrl is called only when the network is needed', () async {
      var resolved = 0;
      Future<Uri> resolve() async {
        resolved++;
        return Uri.parse('$url?token=$resolved');
      }

      h.network.on(
        '$url?token=1',
        (_) => FakeResponse(
          200,
          body: 'file',
          headers: {'cache-control': 'max-age=60'},
        ),
      );
      final placeholder = Uri.parse('https://example.com/placeholder');
      final first = await h.cache.get(
        placeholder,
        cacheKey: 'files/1',
        resolveUrl: resolve,
      );
      expect(first.body, 'file');
      final second = await h.cache.get(
        placeholder,
        cacheKey: 'files/1',
        resolveUrl: resolve,
      );
      expect(second.cacheInfo.source, CacheSource.cache);
      expect(resolved, 1);
    });

    test('requests with other built headers do not share a fetch', () async {
      final gate = Completer<void>();
      h.serve((r) async {
        await gate.future;
        return FakeResponse(
          200,
          body: r.headers['authorization']!,
          headers: {'cache-control': 'no-store'},
        );
      });
      final a = h.cache.get(
        uri,
        headersBuilder: () async => {'authorization': 'A'},
      );
      final b = h.cache.get(
        uri,
        headersBuilder: () async => {'authorization': 'B'},
      );
      await settle();
      gate.complete();
      expect((await a).body, 'A');
      expect((await b).body, 'B');
      expect(h.requests, 2);
    });

    test('a stored response is served when resolveUrl fails offline', () async {
      var fail = false;
      Future<Uri> resolve() async {
        if (fail) throw const SocketException('Failed host lookup');
        return Uri.parse('$url?token=1');
      }

      h.network.on(
        '$url?token=1',
        (_) => FakeResponse(
          200,
          body: 'file',
          headers: {'cache-control': 'max-age=60'},
        ),
      );
      final placeholder = Uri.parse('https://example.com/placeholder');
      await h.cache.get(placeholder, cacheKey: 'files/1', resolveUrl: resolve);
      h.clock.advance(const Duration(minutes: 5));
      fail = true;
      final r = await h.cache.get(
        placeholder,
        cacheKey: 'files/1',
        resolveUrl: resolve,
      );
      expect(r.body, 'file');
      expect(r.cacheInfo.source, CacheSource.staleIfError);
    });

    test('resolveUrl without cacheKey is an ArgumentError', () async {
      var called = false;
      await expectLater(
        h.cache.get(
          uri,
          resolveUrl: () async {
            called = true;
            return uri;
          },
        ),
        throwsArgumentError,
      );
      expect(called, isFalse);
      expect(h.requests, 0);
    });

    test('headersBuilder is called only when the network is needed', () async {
      var built = 0;
      h.serve((r) {
        expect(r.headers['authorization'], 'Bearer x');
        return FakeResponse(200, headers: {'cache-control': 'max-age=60'});
      });
      Future<Map<String, String>> builder() async {
        built++;
        return {'authorization': 'Bearer x'};
      }

      await h.cache.get(uri, headersBuilder: builder);
      await h.cache.get(uri, headersBuilder: builder);
      expect(built, 1);
    });
  });

  test('a response body that is JSON can be decoded from the cache', () async {
    h.respond(
      200,
      body: jsonEncode({'a': 1}),
      headers: {'cache-control': 'max-age=60'},
    );
    await h.get();
    expect(jsonDecode((await h.get()).body), {'a': 1});
  });

  test('stats count hits, misses, revalidations and bytes', () async {
    h.respond(
      200,
      body: '12345',
      headers: {'cache-control': 'max-age=10', 'etag': '"1"'},
    );
    await h.get();
    await h.get();
    h.clock.advance(const Duration(seconds: 20));
    h.respond(304, headers: {'etag': '"1"'});
    await h.get();
    final stats = h.cache.stats;
    expect(stats.misses, 1);
    expect(stats.hits, 1);
    expect(stats.revalidations, 1);
    expect(stats.networkBytes, 5);
    expect(stats.cacheBytes, 10);
    h.cache.resetStats();
    expect(h.cache.stats.hits, 0);
  });

  group('Age', () {
    test('a response served from the cache states its age', () async {
      h.respond(200, body: 'v1', headers: {'cache-control': 'max-age=60'});
      final first = await h.get();
      expect(first.headers.containsKey('age'), isFalse);
      h.clock.advance(const Duration(seconds: 25));
      final r = await h.get();
      expect(r.cacheInfo.source, CacheSource.cache);
      expect(r.headers['age'], '25');
    });

    test('the age replaces the Age the server sent', () async {
      h.respond(
        200,
        body: 'v1',
        headers: {'cache-control': 'max-age=60', 'age': '10'},
      );
      final first = await h.get();
      // A network response keeps the server's Age as it is.
      expect(first.headers['age'], '10');
      h.clock.advance(const Duration(seconds: 5));
      final r = await h.get();
      expect(r.cacheInfo.source, CacheSource.cache);
      // The current age includes the age the response had when it arrived.
      expect(r.headers['age'], '15');
    });

    test('stale entries returned by cacheOnly state their age', () async {
      h.respond(200, body: 'v1', headers: {'cache-control': 'max-age=10'});
      await h.get();
      h.clock.advance(const Duration(seconds: 90));
      final r = await h.get(policy: CachePolicy.cacheOnly);
      expect(r.cacheInfo.staleReason, StaleReason.cacheOnly);
      expect(r.headers['age'], '90');
    });

    test('stale-if-error and stale-while-revalidate state the age', () async {
      h.respond(
        200,
        body: 'v1',
        headers: {
          'cache-control':
              'max-age=10, stale-if-error=60, stale-while-revalidate=60',
        },
      );
      await h.get();
      h.clock.advance(const Duration(seconds: 20));
      final swr = await h.get();
      expect(swr.cacheInfo.source, CacheSource.staleWhileRevalidate);
      expect(swr.headers['age'], '20');
      await settle();

      h.respond(
        200,
        body: 'v1',
        headers: {'cache-control': 'max-age=10, stale-if-error=60'},
      );
      await h.cache.remove(url);
      await h.get();
      h.clock.advance(const Duration(seconds: 30));
      h.respond(503);
      final sie = await h.get();
      expect(sie.cacheInfo.source, CacheSource.staleIfError);
      expect(sie.headers['age'], '30');
    });

    test('a remembered 404 states its age', () async {
      h.respond(404, body: 'missing');
      await h.get();
      h.clock.advance(const Duration(seconds: 7));
      final r = await h.get();
      expect(h.requests, 1);
      expect(r.headers['age'], '7');
    });

    test('a revalidated response has only the Age of the 304', () async {
      h.respond(
        200,
        body: 'v1',
        headers: {'cache-control': 'max-age=10', 'etag': '"1"', 'age': '8'},
      );
      await h.get();
      h.clock.advance(const Duration(seconds: 30));
      h.respond(304, headers: {'etag': '"1"'});
      final plain = await h.get();
      expect(plain.cacheInfo.source, CacheSource.revalidated);
      expect(plain.headers.containsKey('age'), isFalse);

      h.clock.advance(const Duration(seconds: 30));
      h.respond(304, headers: {'etag': '"1"', 'age': '3'});
      final proxied = await h.get();
      expect(proxied.cacheInfo.source, CacheSource.revalidated);
      expect(proxied.headers['age'], '3');
    });

    test('the old Age does not shorten freshness after a 304', () async {
      h.respond(
        200,
        body: 'v1',
        headers: {'cache-control': 'max-age=60', 'etag': '"1"', 'age': '50'},
      );
      await h.get();
      h.clock.advance(const Duration(seconds: 20));
      h.respond(304, headers: {'etag': '"1"'});
      expect((await h.get()).cacheInfo.source, CacheSource.revalidated);
      // Without the stored Age of 50, the entry is fresh for another minute.
      h.clock.advance(const Duration(seconds: 30));
      final r = await h.get();
      expect(r.cacheInfo.source, CacheSource.cache);
      expect(h.requests, 2);
      expect(r.headers['age'], '30');
    });
  });

  group('authorized responses', () {
    const auth = {'authorization': 'Bearer t'};
    const other = 'https://example.com/other';

    Future<CacheEntry?> entryOf(String u) async {
      for (final e in await h.cache.entries()) {
        if (e.url.toString() == u) return e;
      }
      return null;
    }

    test('are marked, and clearAuthorized removes only them', () async {
      h.respond(200, body: 'mine', headers: {'cache-control': 'max-age=60'});
      final r = await h.get(headers: auth);
      expect(r.cacheInfo.isStored, isTrue);
      h.respond(
        200,
        body: 'public',
        headers: {'cache-control': 'max-age=60'},
        path: other,
      );
      await h.get(path: other);
      expect((await entryOf(url))?.authorized, isTrue);
      expect((await entryOf(other))?.authorized, isFalse);

      final changes = <CacheChange>[];
      final sub = h.cache.updates.listen(changes.add);
      addTearDown(sub.cancel);
      expect(await h.cache.clearAuthorized(), 1);
      await settle();
      expect(await h.cache.contains(url), isFalse);
      expect(await h.cache.contains(other), isTrue);
      expect(changes.single.type, CacheChangeType.cleared);
      expect(changes.single.scope, CacheClearScope.authorized);
      expect(changes.single.key, isNull);
    });

    test('CacheInfo tells whether a response was stored with '
        'authorization', () async {
      h.respond(200, body: 'mine', headers: {'cache-control': 'max-age=60'});
      final first = await h.get(headers: auth);
      expect(first.cacheInfo.storedWithAuthorization, isTrue);
      final second = await h.get(headers: auth);
      expect(second.cacheInfo.source, CacheSource.cache);
      expect(second.cacheInfo.storedWithAuthorization, isTrue);
      h.respond(
        200,
        body: 'public',
        headers: {'cache-control': 'max-age=60'},
        path: other,
      );
      final public = await h.get(path: other);
      expect(public.cacheInfo.storedWithAuthorization, isFalse);
    });

    test('a Cookie header marks the response too', () async {
      h.respond(200, body: 'mine', headers: {'cache-control': 'max-age=60'});
      await h.get(headers: {'Cookie': 'session=1'});
      expect((await entryOf(url))?.authorized, isTrue);
    });

    test('isAuthorized replaces the default test', () async {
      await h.close();
      h = Harness(
        isAuthorized: (headers) =>
            headers.keys.any((name) => name.toLowerCase() == 'x-api-key'),
      );
      h.respond(200, body: 'key', headers: {'cache-control': 'max-age=60'});
      await h.get(headers: {'X-Api-Key': 'k'});
      expect((await entryOf(url))?.authorized, isTrue);
      h.respond(
        200,
        body: 'cookie',
        headers: {'cache-control': 'max-age=60'},
        path: other,
      );
      await h.get(path: other, headers: {'cookie': 'session=1'});
      expect((await entryOf(other))?.authorized, isFalse);
    });

    // How an app may look for the names in the headers that its test is
    // given, whichever way it writes them in its requests.
    void namesTest(String what, String name, AuthorizedRequestTest test_) {
      test('isAuthorized: $what', () async {
        await h.close();
        h = Harness(isAuthorized: test_);
        var user = 'A';
        final arrives = Completer<void>();
        h.serve((request) async {
          final asker = user;
          if (asker == 'A') await arrives.future;
          return FakeResponse(
            200,
            body: 'for $asker',
            headers: {
              'date': httpDate(h.clock.now()),
              'cache-control': 'max-age=60',
            },
          );
        });
        // The HTTP client tells the users apart.
        final ofA = h.get(headers: {name: 'k'});
        await settle();
        await h.cache.clearAuthorized();
        user = 'B';
        final ofB = h.get(headers: {name: 'k'});
        await settle();
        arrives.complete();
        expect((await ofA).body, 'for A');
        expect((await ofB).body, 'for B');
        await h.cache.flush();
        expect((await h.get(headers: {name: 'k'})).body, 'for B');
        expect((await entryOf(url))?.authorized, isTrue);
        expect(await h.cache.clearAuthorized(), 1);
        await h.get(headers: {'accept': 'text/plain'});
        expect((await entryOf(url))?.authorized, isFalse);
      });
    }

    for (final (written, lower, capitals) in [
      (
        ['authorization', 'Authorization', 'AUTHORIZATION'],
        'authorization',
        'Authorization',
      ),
      (['x-api-key', 'X-Api-Key', 'X-API-KEY'], 'x-api-key', 'X-Api-Key'),
    ]) {
      final tests = <String, AuthorizedRequestTest>{
        "== '$lower'": (headers) =>
            headers.entries.any((header) => header.key == lower),
        "== '$capitals'": (headers) =>
            headers.entries.any((header) => header.key == capitals),
        'toLowerCase()': (headers) =>
            headers.keys.any((name) => name.toLowerCase() == lower),
        'containsKey': (headers) => headers.containsKey(capitals),
      };
      for (final name in written) {
        for (final MapEntry(key: how, value: test) in tests.entries) {
          namesTest('$name given, looked for with $how', name, test);
        }
      }
      namesTest(
        '${written.last} given, looked for as given',
        written.last,
        (headers) =>
            headers.entries.any((header) => header.key == written.last),
      );
    }

    test('isAuthorized is asked once for each spelling of the names', () async {
      final asked = <String>[];
      await h.close();
      h = Harness(
        isAuthorized: (headers) {
          asked.add(headers.keys.join(','));
          return false;
        },
      );
      h.respond(200, body: 'key', headers: {'cache-control': 'max-age=60'});
      Future<List<String>> askedFor(Map<String, String> headers) async {
        await h.get(headers: headers);
        await h.cache.flush();
        asked.clear();
        await h.get(headers: headers);
        return [...asked];
      }

      expect(await askedFor({'X-API-KEY': 'k', 'accept': 'a'}), [
        'X-API-KEY,accept',
        'x-api-key,accept',
        'X-Api-Key,Accept',
      ]);
      expect(await askedFor({'x-api-key': 'k'}), ['x-api-key', 'X-Api-Key']);
      expect(await askedFor({'X-Api-Key': 'k'}), ['X-Api-Key', 'x-api-key']);
      expect(await askedFor({}), ['']);
    });

    test('hasCredentialHeaders ignores the case of header names', () {
      expect(hasCredentialHeaders({'AUTHORIZATION': 'x'}), isTrue);
      expect(hasCredentialHeaders({'Cookie': 'x'}), isTrue);
      expect(hasCredentialHeaders({'x-api-key': 'x'}), isFalse);
    });

    test('clearAuthorized forgets a remembered 404', () async {
      h.respond(404);
      await h.get(headers: auth);
      await h.cache.clearAuthorized();
      await h.get(headers: auth);
      expect(h.requests, 2);
    });

    test('a request sent before clearAuthorized does not store', () async {
      final gate = Completer<void>();
      h.serve((r) async {
        await gate.future;
        return FakeResponse(
          200,
          body: 'old user',
          headers: {'cache-control': 'max-age=60'},
        );
      });
      final pending = h.get(headers: auth);
      await settle();
      await h.cache.clearAuthorized();
      gate.complete();
      expect((await pending).body, 'old user');
      await settle();
      expect(await h.cache.contains(url), isFalse);
    });

    test('a request sent before clear does not store', () async {
      final gate = Completer<void>();
      h.serve((r) async {
        await gate.future;
        return FakeResponse(
          200,
          body: 'old user',
          headers: {'cache-control': 'max-age=60'},
        );
      });
      final pending = h.get(headers: auth);
      await settle();
      await h.cache.clear();
      gate.complete();
      expect((await pending).body, 'old user');
      await settle();
      expect(await h.cache.contains(url), isFalse);
    });

    test('a 304 to an authorized request marks the entry', () async {
      h.respond(
        200,
        body: 'v1',
        headers: {'cache-control': 'max-age=10', 'etag': '"1"'},
      );
      await h.get();
      h.clock.advance(const Duration(seconds: 30));
      h.respond(304, headers: {'etag': '"1"'});
      await h.get(headers: auth);
      expect((await entryOf(url))?.authorized, isTrue);
      expect(await h.cache.clearAuthorized(), 1);
    });

    test('the mark is kept in JSON', () async {
      h.respond(200, headers: {'cache-control': 'max-age=60'});
      await h.get(headers: auth);
      final entry = (await entryOf(url))!;
      expect(entry.toJson()['auth'], isTrue);
      expect(CacheEntry.fromJson(entry.toJson()).authorized, isTrue);
      expect(entry.copyWith(size: 1).authorized, isTrue);
    });
  });

  group('shared cache', () {
    const auth = {'authorization': 'Bearer t'};

    setUp(() async {
      await h.close();
      h = Harness(shared: true);
    });

    test('s-maxage takes precedence over max-age and Expires', () async {
      h.respond(
        200,
        headers: {
          'cache-control': 'max-age=10, s-maxage=100',
          'expires': httpDate(h.clock.now().add(const Duration(hours: 1))),
        },
      );
      await h.get();
      h.clock.advance(const Duration(seconds: 50));
      expect((await h.get()).cacheInfo.source, CacheSource.cache);
      h.clock.advance(const Duration(seconds: 60));
      await h.get();
      expect(h.requests, 2);
    });

    test('public does not make other statuses storable', () async {
      await h.close();
      h = Harness();
      h.respond(404, headers: {'cache-control': 'public'});
      final r = await h.get();
      expect(r.cacheInfo.isStored, isFalse);
      await h.get();
      expect(h.requests, 1);
    });

    test('a private cache ignores s-maxage', () async {
      await h.close();
      h = Harness();
      h.respond(200, headers: {'cache-control': 'max-age=10, s-maxage=100'});
      await h.get();
      h.clock.advance(const Duration(seconds: 50));
      await h.get();
      expect(h.requests, 2);
    });

    test('s-maxage alone makes a response storable', () async {
      h.respond(201, headers: {'cache-control': 's-maxage=60'});
      expect((await h.get()).cacheInfo.isStored, isTrue);
    });

    for (final directive in ['s-maxage=10', 'max-age=10, proxy-revalidate']) {
      test('$directive is never returned stale, even offline', () async {
        h.respond(
          200,
          headers: {'cache-control': '$directive, stale-if-error=600'},
        );
        await h.get();
        h.clock.advance(const Duration(seconds: 30));
        h.network.offline = true;
        await expectLater(h.get(), throwsA(isA<NetCacheNetworkException>()));
      });
    }

    test('proxy-revalidate does not apply to a private cache', () async {
      await h.close();
      h = Harness();
      h.respond(
        200,
        headers: {'cache-control': 'max-age=10, proxy-revalidate'},
      );
      await h.get();
      h.clock.advance(const Duration(seconds: 30));
      h.network.offline = true;
      expect((await h.get()).cacheInfo.staleReason, StaleReason.offline);
    });

    test('private responses are not stored', () async {
      h.respond(200, headers: {'cache-control': 'private, max-age=60'});
      final r = await h.get();
      expect(r.cacheInfo.notStoredReason, NotStoredReason.private);
      expect(await h.cache.contains(url), isFalse);
    });

    test('a private 404 is not remembered', () async {
      h.respond(404, headers: {'cache-control': 'private'});
      await h.get();
      await h.get();
      expect(h.requests, 2);
    });

    for (final headers in [
      auth,
      const {'cookie': 'session=1'},
    ]) {
      test('a response to a request with ${headers.keys.single} is not '
          'stored without public, s-maxage or must-revalidate', () async {
        h.respond(200, headers: {'cache-control': 'max-age=60'});
        final r = await h.get(headers: headers);
        expect(r.cacheInfo.notStoredReason, NotStoredReason.authorized);
        h.respond(404);
        await h.get(headers: headers);
        await h.get(headers: headers);
        expect(h.requests, 3);
      });
    }

    for (final cc in [
      'public, max-age=60',
      's-maxage=60',
      'max-age=60, '
          'must-revalidate',
    ]) {
      test('a response to an authorized request is stored with $cc', () async {
        h.respond(200, headers: {'cache-control': cc});
        expect((await h.get(headers: auth)).cacheInfo.isStored, isTrue);
        expect((await h.get()).cacheInfo.source, CacheSource.cache);
      });
    }

    test('storeAuthorizedResponses and clearAuthorized do not apply', () async {
      await h.close();
      h = Harness(
        shared: true,
        storeAuthorizedResponses: AuthorizedStorage.none,
      );
      h.respond(200, headers: {'cache-control': 'public, max-age=60'});
      expect((await h.get(headers: auth)).cacheInfo.isStored, isTrue);
      expect(await h.cache.clearAuthorized(), 0);
      expect(await h.cache.contains(url), isTrue);
    });

    test('responses to authorized requests are not marked', () async {
      h.respond(200, headers: {'cache-control': 'public, max-age=60'});
      final r = await h.get(headers: auth);
      expect(r.cacheInfo.storedWithAuthorization, isFalse);
      expect((await h.cache.entries()).single.authorized, isFalse);
    });

    test('Set-Cookie is never stored', () async {
      await h.close();
      h = Harness(shared: true, storeSetCookie: true);
      h.respond(
        200,
        headers: {'cache-control': 'max-age=60', 'set-cookie': 'session=1'},
      );
      expect((await h.get()).headers['set-cookie'], 'session=1');
      final r = await h.get();
      expect(r.cacheInfo.source, CacheSource.cache);
      expect(r.headers.containsKey('set-cookie'), isFalse);
    });

    test(
      'a 304 that makes the response private stops it being returned',
      () async {
        h.respond(200, headers: {'cache-control': 'max-age=10', 'etag': '"1"'});
        await h.get();
        h.clock.advance(const Duration(seconds: 30));
        h.respond(
          304,
          headers: {'cache-control': 'private, max-age=60', 'etag': '"1"'},
        );
        expect((await h.get()).statusCode, 200);
        h.respond(200, body: 'new', headers: {'cache-control': 'max-age=60'});
        expect((await h.get()).body, 'new');
        expect(h.requests, 3);
      },
    );

    test('a 304 to an authorized request without public stops the response '
        'being returned', () async {
      h.respond(200, headers: {'cache-control': 'max-age=10', 'etag': '"1"'});
      await h.get();
      h.clock.advance(const Duration(seconds: 30));
      h.respond(304, headers: {'cache-control': 'max-age=60', 'etag': '"1"'});
      await h.get(headers: auth);
      h.respond(200, body: 'new', headers: {'cache-control': 'max-age=60'});
      expect((await h.get()).body, 'new');
    });

    test('responses a private cache stored are returned only when a shared '
        'cache could have stored them', () async {
      final store = MemoryStore();
      final private = Harness(store: store);
      private.respond(200, headers: {'cache-control': 'private, max-age=60'});
      await private.get();
      private.respond(
        200,
        headers: {'cache-control': 'max-age=60'},
        path: 'https://example.com/auth',
      );
      await private.get(path: 'https://example.com/auth', headers: auth);
      private.respond(
        200,
        headers: {'cache-control': 'max-age=60'},
        path: 'https://example.com/public',
      );
      await private.get(path: 'https://example.com/public');
      await private.cache.flush();

      await h.close();
      h = Harness(shared: true, store: store);
      expect(await h.cache.contains(url), isFalse);
      expect(await h.cache.contains('https://example.com/auth'), isFalse);
      expect(await h.cache.contains('https://example.com/public'), isTrue);
      await private.close();
    });

    test('CacheInfo has no stale windows when stale is forbidden', () async {
      h.respond(
        200,
        headers: {
          'cache-control':
              's-maxage=10, stale-while-revalidate=60, stale-if-error=60',
        },
      );
      final r = await h.get();
      expect(r.cacheInfo.isStored, isTrue);
      expect(r.cacheInfo.staleWhileRevalidateUntil, isNull);
      expect(r.cacheInfo.staleIfErrorUntil, isNull);
    });

    test('memoryOnly does not keep authorized responses apart', () async {
      final store = MemoryStore();
      await h.close();
      h = Harness(
        shared: true,
        store: store,
        storeAuthorizedResponses: AuthorizedStorage.memoryOnly,
      );
      h.respond(200, headers: {'cache-control': 'public, max-age=60'});
      await h.get(headers: auth);
      await h.cache.flush();
      expect(await store.entries(), hasLength(1));
    });
  });
}
