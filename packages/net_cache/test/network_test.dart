import 'dart:async';
import 'dart:io';

import 'package:fake_async/fake_async.dart';
import 'package:http/http.dart' as http;
import 'package:net_cache/net_cache.dart';
import 'package:net_cache/testing.dart';
import 'package:test/test.dart';

import 'helpers.dart';

void main() {
  group('coalescing', () {
    late Harness h;
    setUp(() => h = Harness());
    tearDown(() => h.close());

    test('identical requests share one network request', () async {
      final gate = Completer<void>();
      h.serve((_) async {
        await gate.future;
        return FakeResponse(
          200,
          body: 'shared',
          headers: {'cache-control': 'max-age=60'},
        );
      });
      final futures = [for (var i = 0; i < 5; i++) h.get()];
      await settle();
      gate.complete();
      final results = await Future.wait(futures);
      expect(results.map((r) => r.body), everyElement('shared'));
      expect(
        results.map((r) => r.cacheInfo.source),
        everyElement(CacheSource.network),
      );
      expect(h.requests, 1);
    });

    test('requests with different headers are not shared', () async {
      final gate = Completer<void>();
      h.serve((_) async {
        await gate.future;
        return FakeResponse(200);
      });
      final a = h.get(headers: {'x-a': '1'});
      final b = h.get(headers: {'x-a': '2'});
      await settle();
      gate.complete();
      await Future.wait([a, b]);
      expect(h.requests, 2);
    });

    test('requests with other retries are not shared', () {
      fakeAsync((async) {
        final h = Harness();
        var calls = 0;
        h.serve((_) async {
          await Future<void>.delayed(const Duration(milliseconds: 10));
          return FakeResponse(++calls == 1 ? 503 : 200);
        });
        final statuses = <int>[];
        h.cache.get(uri).then((r) => statuses.add(r.statusCode));
        h.cache.get(uri, maxRetries: 1).then((r) => statuses.add(r.statusCode));
        async.elapse(const Duration(seconds: 10));
        expect(statuses, unorderedEquals([503, 200]));
        h.close();
        async.flushMicrotasks();
      });
    });

    test('requests with a body are not shared', () async {
      h.serve((_) => FakeResponse(200));
      await Future.wait([
        h.cache.client.post(uri, body: 'a'),
        h.cache.client.post(uri, body: 'a'),
      ]);
      expect(h.requests, 2);
    });

    test('a request arriving while the body streams waits and reads the '
        'store', () async {
      final body = StreamController<List<int>>();
      addTearDown(body.close);
      h.serve(
        (_) => FakeResponse(
          200,
          body: body.stream,
          headers: {'cache-control': 'max-age=60'},
        ),
      );
      final first = await h.cache.send(http.Request('GET', uri));
      final firstBody = first.stream.toBytes();
      body.add([1, 2]);
      await settle();
      final second = h.get();
      body.add([3]);
      await body.close();
      expect(await firstBody, [1, 2, 3]);
      final r = await second;
      expect(r.bodyBytes, [1, 2, 3]);
      expect(r.cacheInfo.source, CacheSource.cache);
      expect(h.requests, 1);
    });

    test('one cancelled waiter does not affect the others', () async {
      final gate = Completer<void>();
      h.serve((_) async {
        await gate.future;
        return FakeResponse(200, body: 'ok');
      });
      final abort = Completer<void>();
      final cancelled = h.cache.send(
        http.Request('GET', uri),
        abortTrigger: abort.future,
      );
      final other = h.get();
      await settle();
      abort.complete();
      await expectLater(cancelled, throwsA(isA<NetCacheCancelledException>()));
      gate.complete();
      expect((await other).body, 'ok');
    });

    test('the last waiter cancelling aborts the request', () async {
      final started = Completer<http.BaseRequest>();
      h.serve((r) {
        started.complete(r);
        return Completer<FakeResponse>().future;
      });
      final a = Completer<void>();
      final b = Completer<void>();
      final first = h.cache.send(
        http.Request('GET', uri),
        abortTrigger: a.future,
      );
      final second = h.cache.send(
        http.Request('GET', uri),
        abortTrigger: b.future,
      );
      final request = await started.future as http.Abortable;
      var aborted = false;
      unawaited(request.abortTrigger!.then((_) => aborted = true));
      a.complete();
      await expectLater(first, throwsA(isA<NetCacheCancelledException>()));
      await settle();
      expect(aborted, isFalse);
      b.complete();
      await expectLater(second, throwsA(isA<NetCacheCancelledException>()));
      await settle();
      expect(aborted, isTrue);
    });

    test(
      'cancelling while the body streams stops it and stores nothing',
      () async {
        final body = StreamController<List<int>>();
        addTearDown(body.close);
        h.serve(
          (_) => FakeResponse(
            200,
            body: body.stream,
            headers: {'cache-control': 'max-age=60'},
          ),
        );
        final abort = Completer<void>();
        final response = await h.cache.send(
          http.Request('GET', uri),
          abortTrigger: abort.future,
        );
        final bytes = response.stream.toBytes();
        body.add([1]);
        await settle();
        abort.complete();
        await expectLater(bytes, throwsA(isA<NetCacheCancelledException>()));
        await settle();
        expect(body.hasListener, isFalse);
        expect(await h.cache.contains(url), isFalse);
      },
    );

    test('an http.Abortable request trigger cancels too', () async {
      h.serve((_) => Completer<FakeResponse>().future);
      final abort = Completer<void>();
      final request = http.AbortableRequest(
        'GET',
        uri,
        abortTrigger: abort.future,
      );
      final future = h.cache.send(request);
      await settle();
      abort.complete();
      await expectLater(future, throwsA(isA<http.RequestAbortedException>()));
    });

    test('a response read from the cache can be cancelled', () async {
      h.respond(200, headers: {'cache-control': 'max-age=60'});
      await h.get();
      // Stored after the response ended: before that, the request would
      // wait for it, and be cancelled as a request that has no response
      // yet is (see "a request that waits for the body to be stored can be
      // cancelled" in commit_after_body_test.dart).
      await h.cache.flush();
      final abort = Completer<void>()..complete();
      final response = await h.cache.send(
        http.Request('GET', uri),
        abortTrigger: abort.future,
      );
      await expectLater(
        response.stream.toBytes(),
        throwsA(isA<NetCacheCancelledException>()),
      );
    });
  });

  group('concurrency limits', () {
    test('per host and in total, in order', () async {
      final h = Harness(maxConnectionsPerHost: 2, maxConnections: 3);
      addTearDown(h.close);
      final gates = <String, Completer<void>>{};
      var active = 0;
      var peak = 0;
      final perHost = <String, int>{};
      final peakPerHost = <String, int>{};
      FutureOr<FakeResponse> handler(http.BaseRequest r) async {
        active++;
        peak = active > peak ? active : peak;
        perHost[r.url.host] = (perHost[r.url.host] ?? 0) + 1;
        peakPerHost[r.url.host] = [
          peakPerHost[r.url.host] ?? 0,
          perHost[r.url.host]!,
        ].reduce((a, b) => a > b ? a : b);
        await (gates[r.url.toString()] = Completer<void>()).future;
        active--;
        perHost[r.url.host] = perHost[r.url.host]! - 1;
        return FakeResponse(200);
      }

      final urls = [
        for (var i = 0; i < 4; i++) 'https://a.com/$i',
        for (var i = 0; i < 4; i++) 'https://b.com/$i',
      ];
      for (final u in urls) {
        h.network.on(u, handler);
      }
      final futures = [for (final u in urls) h.get(path: u)];
      for (var round = 0; round < 10; round++) {
        await settle();
        for (final gate in gates.values.toList()) {
          if (!gate.isCompleted) gate.complete();
        }
      }
      await Future.wait(futures);
      expect(peak, lessThanOrEqualTo(3));
      expect(peakPerHost.values, everyElement(lessThanOrEqualTo(2)));
    });

    test(
      'a host with room is not held up by waiters for a busy host',
      () async {
        final h = Harness(maxConnectionsPerHost: 1, maxConnections: 3);
        addTearDown(h.close);
        final gate = Completer<void>();
        for (final u in ['https://a.com/1', 'https://a.com/2']) {
          h.network.on(u, (_) async {
            await gate.future;
            return FakeResponse(200);
          });
        }
        h.network.on('https://b.com/1', (_) => FakeResponse(200, body: 'b'));
        final a1 = h.get(path: 'https://a.com/1');
        final a2 = h.get(path: 'https://a.com/2');
        await settle();
        final b = await h.get(path: 'https://b.com/1');
        expect(b.body, 'b');
        gate.complete();
        await Future.wait([a1, a2]);
      },
    );

    test('a cancelled waiting request is never sent', () async {
      final h = Harness(maxConnectionsPerHost: 1, maxConnections: 1);
      addTearDown(h.close);
      final gate = Completer<void>();
      h.network.on('https://a.com/1', (_) async {
        await gate.future;
        return FakeResponse(200);
      });
      h.network.on('https://a.com/2', (_) => FakeResponse(200));
      final first = h.get(path: 'https://a.com/1');
      final abort = Completer<void>();
      final queued = h.cache.send(
        http.Request('GET', Uri.parse('https://a.com/2')),
        abortTrigger: abort.future,
      );
      await settle();
      abort.complete();
      await expectLater(queued, throwsA(isA<NetCacheCancelledException>()));
      gate.complete();
      await first;
      await settle();
      expect(h.network.count('https://a.com/2'), 0);
    });
  });

  group('priority', () {
    test('prefetch waits behind normal requests', () async {
      final h = Harness(maxConnectionsPerHost: 1, maxConnections: 1);
      addTearDown(h.close);
      final gate = Completer<void>();
      final order = <String>[];
      h.network.on('https://a.com/busy', (_) async {
        await gate.future;
        return FakeResponse(200);
      });
      for (final path in ['pre', 'normal']) {
        h.network.on('https://a.com/$path', (r) {
          order.add(path);
          return FakeResponse(200, headers: {'cache-control': 'max-age=60'});
        });
      }
      final busy = h.get(path: 'https://a.com/busy');
      await settle();
      final pre = h.cache.prefetch(Uri.parse('https://a.com/pre'));
      await settle();
      final normal = h.get(path: 'https://a.com/normal');
      await settle();
      gate.complete();
      await Future.wait([busy, pre, normal]);
      expect(order, ['normal', 'pre']);
    });

    test('a normal request joining a prefetch stops it waiting', () async {
      final h = Harness(maxConnectionsPerHost: 1, maxConnections: 1);
      addTearDown(h.close);
      final gate = Completer<void>();
      final order = <String>[];
      h.network.on('https://a.com/busy', (_) async {
        await gate.future;
        return FakeResponse(200);
      });
      for (final path in ['pre', 'other']) {
        h.network.on('https://a.com/$path', (r) {
          order.add(path);
          return FakeResponse(200, headers: {'cache-control': 'max-age=60'});
        });
      }
      final busy = h.get(path: 'https://a.com/busy');
      await settle();
      final pre = h.cache.prefetch(Uri.parse('https://a.com/pre'));
      await settle();
      final joined = h.get(path: 'https://a.com/pre');
      await settle();
      final other = h.get(path: 'https://a.com/other');
      await settle();
      gate.complete();
      await Future.wait([busy, pre, other, joined]);
      expect(order, ['pre', 'other']);
      expect(h.network.count('https://a.com/pre'), 1);
    });
  });

  group('timeouts', () {
    test('no response headers within the timeout', () {
      fakeAsync((async) {
        final h = Harness(responseTimeout: const Duration(seconds: 5));
        h.serve((_) => Completer<FakeResponse>().future);
        Object? error;
        h.get().catchError((Object e) {
          error = e;
          return Future<CachedResponse>.error(e);
        }).ignore();
        async.elapse(const Duration(seconds: 4));
        expect(error, isNull);
        async.elapse(const Duration(seconds: 2));
        expect(error, isA<NetCacheTimeoutException>());
        expect(
          (error! as NetCacheTimeoutException).phase,
          TimeoutPhase.response,
        );
        expect(error, isA<http.ClientException>());
        h.close();
        async.flushMicrotasks();
      });
    });

    test('a stalled body', () {
      fakeAsync((async) {
        final h = Harness(idleTimeout: const Duration(seconds: 5));
        // Never closed: the body stalls.
        // ignore: close_sinks
        final body = StreamController<List<int>>();
        h.serve((_) => FakeResponse(200, body: body.stream));
        Object? error;
        h.get().then(
          (_) {},
          onError: (Object e) {
            error = e;
          },
        );
        async.flushMicrotasks();
        body.add([1]);
        async.elapse(const Duration(seconds: 4));
        body.add([2]);
        async.elapse(const Duration(seconds: 4));
        expect(error, isNull);
        async.elapse(const Duration(seconds: 2));
        expect(error, isA<NetCacheTimeoutException>());
        expect((error! as NetCacheTimeoutException).phase, TimeoutPhase.idle);
        h.close();
        async.flushMicrotasks();
      });
    });

    test('a timeout returns a stale response like offline', () {
      fakeAsync((async) {
        final h = Harness(responseTimeout: const Duration(seconds: 5));
        h.respond(200, headers: {'cache-control': 'max-age=1'});
        h.get().ignore();
        async.flushMicrotasks();
        h.clock.advance(const Duration(minutes: 1));
        h.serve((_) => Completer<FakeResponse>().future);
        CachedResponse? response;
        h.get().then((r) => response = r);
        async.elapse(const Duration(seconds: 6));
        expect(response?.cacheInfo.staleReason, StaleReason.offline);
        h.close();
        async.flushMicrotasks();
      });
    });
  });

  group('retries', () {
    test('none by default', () async {
      final h = Harness();
      addTearDown(h.close);
      h.respond(503);
      expect((await h.get()).statusCode, 503);
      expect(h.requests, 1);
    });

    test('retries retryable statuses with backoff, then succeeds', () {
      fakeAsync((async) {
        final h = Harness(retry: const RetryOptions(maxRetries: 2));
        var calls = 0;
        h.serve((_) {
          calls++;
          return FakeResponse(calls < 3 ? 503 : 200, body: 'ok');
        });
        CachedResponse? response;
        h.get().then((r) => response = r);
        async.elapse(const Duration(seconds: 10));
        expect(response?.statusCode, 200);
        expect(calls, 3);
        h.close();
        async.flushMicrotasks();
      });
    });

    test('gives up after maxRetries', () {
      fakeAsync((async) {
        final h = Harness(retry: const RetryOptions(maxRetries: 2));
        h.respond(500);
        CachedResponse? response;
        h.get().then((r) => response = r);
        async.elapse(const Duration(seconds: 30));
        expect(response?.statusCode, 500);
        expect(h.requests, 3);
        h.close();
        async.flushMicrotasks();
      });
    });

    test('returns a stale response at once instead of retrying', () {
      fakeAsync((async) {
        final h = Harness(retry: const RetryOptions(maxRetries: 2));
        h.respond(200, body: 'v1', headers: {'cache-control': 'max-age=10'});
        h.get().ignore();
        async.flushMicrotasks();
        h.clock.advance(const Duration(seconds: 20));
        h.serve((r) => throw http.ClientException('down', r.url));
        CachedResponse? response;
        h.get().then((r) => response = r);
        async.elapse(const Duration(milliseconds: 1));
        expect(response?.body, 'v1');
        expect(response?.cacheInfo.staleReason, StaleReason.offline);
        expect(h.requests, 2);
        h.close();
        async.flushMicrotasks();
      });
    });

    test('retries a server error that cannot return the stale response', () {
      fakeAsync((async) {
        final h = Harness(retry: const RetryOptions(maxRetries: 2));
        h.respond(200, body: 'v1', headers: {'cache-control': 'max-age=10'});
        h.get().ignore();
        async.flushMicrotasks();
        h.clock.advance(const Duration(seconds: 20));
        var calls = 0;
        h.serve((_) => FakeResponse(++calls == 1 ? 503 : 200, body: 'v2'));
        CachedResponse? response;
        h.get().then((r) => response = r);
        async.elapse(const Duration(seconds: 10));
        expect(response?.statusCode, 200);
        expect(response?.body, 'v2');
        expect(calls, 2);
        h.close();
        async.flushMicrotasks();
      });
    });

    test('returns the stale response for a server error within '
        'stale-if-error without retrying', () {
      fakeAsync((async) {
        final h = Harness(retry: const RetryOptions(maxRetries: 2));
        h.respond(
          200,
          body: 'v1',
          headers: {'cache-control': 'max-age=10, stale-if-error=600'},
        );
        h.get().ignore();
        async.flushMicrotasks();
        h.clock.advance(const Duration(seconds: 20));
        h.respond(503);
        CachedResponse? response;
        h.get().then((r) => response = r);
        async.elapse(const Duration(milliseconds: 1));
        expect(response?.body, 'v1');
        expect(response?.cacheInfo.staleReason, StaleReason.staleIfError);
        expect(h.requests, 2);
        h.close();
        async.flushMicrotasks();
      });
    });

    test('revalidate retries, then fails without the stale response', () {
      fakeAsync((async) {
        final h = Harness(retry: const RetryOptions(maxRetries: 2));
        h.respond(200, body: 'v1', headers: {'cache-control': 'max-age=10'});
        h.get().ignore();
        async.flushMicrotasks();
        h.clock.advance(const Duration(seconds: 20));
        h.serve((r) => throw http.ClientException('down', r.url));
        Object? error;
        h.get(policy: CachePolicy.revalidate).catchError((Object e) {
          error = e;
          return Future<CachedResponse>.error(e);
        }).ignore();
        async.elapse(const Duration(seconds: 30));
        expect(error, isA<NetCacheNetworkException>());
        expect(h.requests, 4);
        h.close();
        async.flushMicrotasks();
      });
    });

    test('does not retry 404 and other client errors', () {
      fakeAsync((async) {
        final h = Harness(retry: const RetryOptions(maxRetries: 3));
        for (final status in [400, 401, 403, 404, 410]) {
          h.respond(status, path: '$url/$status');
          h.get(path: '$url/$status').ignore();
        }
        async.elapse(const Duration(seconds: 30));
        expect(h.requests, 5);
        h.close();
        async.flushMicrotasks();
      });
    });

    test('retries 408 and 429 and network errors', () {
      fakeAsync((async) {
        final h = Harness(retry: const RetryOptions(maxRetries: 1));
        for (final status in [408, 429]) {
          var calls = 0;
          h.serve(
            (_) => FakeResponse(++calls == 1 ? status : 200),
            '$url/$status',
          );
          h.get(path: '$url/$status').ignore();
        }
        var calls = 0;
        h.serve((r) {
          if (++calls == 1) throw http.ClientException('reset', r.url);
          return FakeResponse(200);
        }, '$url/net');
        CachedResponse? recovered;
        h.get(path: '$url/net').then((r) => recovered = r);
        async.elapse(const Duration(seconds: 30));
        expect(h.network.count('$url/408'), 2);
        expect(h.network.count('$url/429'), 2);
        expect(recovered?.statusCode, 200);
        h.close();
        async.flushMicrotasks();
      });
    });

    test(
      'follows Retry-After, and returns the response when it is too long',
      () {
        fakeAsync((async) {
          final h = Harness(retry: const RetryOptions(maxRetries: 1));
          var calls = 0;
          h.serve(
            (_) => FakeResponse(
              ++calls == 1 ? 429 : 200,
              headers: {'retry-after': '3'},
            ),
          );
          CachedResponse? response;
          h.get().then((r) => response = r);
          async.elapse(const Duration(seconds: 2));
          expect(calls, 1);
          async.elapse(const Duration(seconds: 2));
          expect(response?.statusCode, 200);

          h.respond(503, headers: {'retry-after': '3600'}, path: '$url/long');
          CachedResponse? long;
          h.get(path: '$url/long').then((r) => long = r);
          async.elapse(const Duration(seconds: 1));
          expect(long?.statusCode, 503);
          expect(h.network.count('$url/long'), 1);
          h.close();
          async.flushMicrotasks();
        });
      },
    );

    test('a request can override the retry count', () {
      fakeAsync((async) {
        final h = Harness();
        h.respond(503);
        h.cache.get(uri, maxRetries: 2).ignore();
        async.elapse(const Duration(seconds: 30));
        expect(h.requests, 3);
        h.close();
        async.flushMicrotasks();
      });
    });

    // (method, extra headers, options, streamed body, attempts)
    const all = RetryOptions(
      maxRetries: 2,
      retryPutAndDelete: true,
      retryWithIdempotencyKey: true,
    );
    const basic = RetryOptions(maxRetries: 2);
    const key = {'Idempotency-Key': 'k1'};
    final cases = <(String, Map<String, String>, RetryOptions, bool, int)>[
      ('GET', {}, basic, false, 3),
      ('HEAD', {}, basic, false, 3),
      ('OPTIONS', {}, basic, false, 3),
      ('PUT', {}, basic, false, 1),
      ('PUT', {}, all, false, 3),
      ('DELETE', {}, basic, false, 1),
      ('DELETE', {}, all, false, 3),
      ('POST', {}, all, false, 1),
      ('POST', key, basic, false, 1),
      ('POST', key, all, false, 3),
      ('PATCH', key, all, false, 3),
      ('PUT', {}, all, true, 1),
      ('POST', key, all, true, 1),
      ('TRACE', {}, all, false, 1),
    ];
    for (final (method, headers, options, streamed, attempts) in cases) {
      final notes = [
        if (headers.isNotEmpty) 'with Idempotency-Key',
        if (streamed) 'streamed body',
        if (identical(options, all)) 'allowed by the options',
      ];
      final note = notes.isEmpty ? '' : ' (${notes.join(', ')})';
      test('$method$note: $attempts attempt${attempts == 1 ? '' : 's'}', () {
        fakeAsync((async) {
          final h = Harness(retry: options);
          h.respond(503);
          final http.BaseRequest request;
          if (streamed) {
            final streamedRequest = http.StreamedRequest(method, uri);
            streamedRequest.sink
              ..add([1, 2, 3])
              ..close();
            request = streamedRequest;
          } else {
            request = http.Request(method, uri)..body = 'x';
          }
          request.headers.addAll(headers);
          h.cache.send(request).ignore();
          async.elapse(const Duration(seconds: 30));
          expect(h.requests, attempts);
          h.close();
          async.flushMicrotasks();
        });
      });
    }
  });

  group('errors', () {
    test(
      'client errors become NetCacheNetworkException with the cause',
      () async {
        final h = Harness();
        addTearDown(h.close);
        h.serve((r) => throw const SocketException('Connection refused'));
        final error = await h.get().then<Object?>(
          (_) => null,
          onError: (Object e) => e,
        );
        expect(error, isA<NetCacheNetworkException>());
        expect(
          (error! as NetCacheNetworkException).cause,
          isA<SocketException>(),
        );
        expect(error, isA<http.ClientException>());
      },
    );

    test('a closed cache cancels requests and rejects new ones', () async {
      final h = Harness();
      h.serve((_) => Completer<FakeResponse>().future);
      final pending = h.get();
      await settle();
      final expectation = expectLater(
        pending,
        throwsA(isA<NetCacheCancelledException>()),
      );
      await h.close();
      await expectation;
      expect(h.get, throwsStateError);
    });
  });

  group('default client', () {
    test('uses the client of runWithClient', () async {
      final network = FakeNetwork()
        ..on(url, (_) => FakeResponse(200, body: 'zone'));
      await http.runWithClient(() async {
        final cache = NetCache(logLevel: LogLevel.none);
        addTearDown(cache.close);
        expect((await cache.get(uri)).body, 'zone');
      }, () => network);
      expect(network.count(), 1);
    });

    test('the default instance is created lazily in the zone and can be '
        'reset', () async {
      final network = FakeNetwork()
        ..on(url, (_) => FakeResponse(200, body: 'default'));
      await NetCache.resetInstance();
      await http.runWithClient(() async {
        expect((await NetCache.instance.get(uri)).body, 'default');
      }, () => network);
      final first = NetCache.instance;
      await NetCache.resetInstance();
      expect(first.isClosed, isTrue);
      expect(identical(NetCache.instance, first), isFalse);
      await NetCache.resetInstance();
    });

    test('the default instance can be replaced', () async {
      final custom = NetCache(logLevel: LogLevel.none);
      NetCache.instance = custom;
      expect(identical(NetCache.instance, custom), isTrue);
      await NetCache.resetInstance();
      expect(custom.isClosed, isTrue);
    });
  });

  test('a caching client closes its own cache, not the inner client it was '
      'given', () async {
    final network = FakeNetwork()..on(url, (_) => FakeResponse(200));
    final client = CachingClient(inner: network);
    await client.get(uri);
    client.close();
    expect(network.isClosed, isFalse);
    await settle();
    expect(client.cache.isClosed, isTrue);
    expect(() => client.get(uri), throwsA(isA<http.ClientException>()));
  });

  test('the cache client does not close the cache', () async {
    final h = Harness();
    addTearDown(h.close);
    h.cache.client.close();
    expect(h.cache.isClosed, isFalse);
  });

  test('the cache client works again after it was closed', () async {
    final h = Harness();
    addTearDown(h.close);
    h.respond(200, body: 'ok');
    h.cache.client.close();
    expect((await h.cache.client.get(uri)).body, 'ok');
  });
}
