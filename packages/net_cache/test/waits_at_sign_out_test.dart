// A request that still waits for a connection, or to be tried again, when a
// user signs out: one that reads ends, and is not sent, with the credentials
// of that user, with those that the client adds for the next one, or with
// none. One that writes at the server goes on.
import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:http/http.dart' as http;
import 'package:net_cache/net_cache.dart';
import 'package:net_cache/testing.dart';
import 'package:test/test.dart';

import 'held_store.dart';
import 'helpers.dart';
import 'request_before_sign_out.dart' show signOuts;

final _other = Uri.parse('https://example.com/other');

/// What reads: each returns the user that its response tells.
final _reads = <String, Future<String> Function(NetCache, Map<String, String>)>{
  'get': (cache, headers) async =>
      (await cache.get(uri, headers: headers)).body,
  'get with reload': (cache, headers) async =>
      (await cache.get(uri, headers: headers, policy: CachePolicy.reload)).body,
  'get whose headers are built': (cache, headers) async =>
      (await cache.get(uri, headersBuilder: () async => headers)).body,
  'get of a range': (cache, headers) async =>
      (await cache.get(uri, headers: {...headers, 'range': 'bytes=0-0'})).body,
  'get of several ranges': (cache, headers) async => (await cache.get(
    uri,
    headers: {...headers, 'range': 'bytes=0-0,2-2'},
  )).body,
  'get with a condition': (cache, headers) async =>
      (await cache.get(uri, headers: {...headers, 'if-match': '"1"'})).body,
  'HEAD': (cache, headers) async {
    final response = await cache.send(
      http.Request('HEAD', uri)..headers.addAll(headers),
    );
    await response.stream.drain<void>();
    return response.headers['x-user']!;
  },
  'post with CachePost': (cache, headers) async => (await cache.post(
    uri,
    headers: {...headers, 'idempotency-key': 'key'},
    body: 'query',
    cachePost: const CachePost(freshFor: Duration(minutes: 1)),
  )).body,
  'post with CachePost, of a range': (cache, headers) async =>
      (await cache.post(
        uri,
        headers: {...headers, 'idempotency-key': 'key', 'range': 'bytes=0-0'},
        body: 'query',
        cachePost: const CachePost(freshFor: Duration(minutes: 1)),
      )).body,
};

final class _World {
  /// Whose client adds the credentials of [user] with [clientAdds].
  _World({required this.retries, bool clientAdds = false}) {
    final network = FakeNetwork(
      fallback: (request) async {
        if (request.url == _other) {
          await connection.future;
          return FakeResponse(200);
        }
        final by = clientAdds
            ? user
            : request.headers['authorization'] ?? 'nobody';
        asked.add(by);
        if (fails) {
          fails = false;
          return FakeResponse(503);
        }
        return FakeResponse(200, body: by, headers: {'x-user': by});
      },
    );
    cache = NetCache(
      store: MemoryStore(maxBytes: 1 << 20),
      client: network,
      isAuthorized: clientAdds ? (_) => true : hasCredentialHeaders,
      maxConnections: 1,
      retry: const RetryOptions(
        maxRetries: 1,
        retryPutAndDelete: true,
        retryWithIdempotencyKey: true,
      ),
      logLevel: LogLevel.none,
    );
  }

  late final NetCache cache;

  /// Whether the first request fails, and waits to be tried again; it waits
  /// for the only [connection] otherwise.
  final bool retries;
  late var fails = retries;
  final connection = Completer<void>();
  String user = 'a';

  /// The users whose requests came to the server.
  final asked = <String>[];

  /// Signs a user out while [request] waits, and gives what became of it.
  Future<Object?> signOutDuring(
    Future<String> Function() request,
    Future<void> Function(NetCache cache) signOut,
  ) async {
    if (!retries) cache.get(_other).ignore();
    await _soon();
    final waiting = request().then<Object?>(
      (body) => body,
      onError: (Object error) => error,
    );
    await _soon();
    expect(asked, hasLength(retries ? 1 : 0));
    asked.clear();
    user = 'b';
    await signOut(cache);
    connection.complete();
    return waiting;
  }
}

Future<void> _soon() => Future<void>.delayed(const Duration(milliseconds: 1));

void _inFakeTime(Future<void> Function() body) => fakeAsync((time) {
  Object? failure;
  StackTrace? at;
  var done = false;
  body()
      .then<void>(
        (_) {},
        onError: (Object error, StackTrace stack) {
          failure = error;
          at = stack;
        },
      )
      .whenComplete(() => done = true);
  time.elapse(const Duration(minutes: 1));
  if (failure case final failure?) Error.throwWithStackTrace(failure, at!);
  expect(done, isTrue, reason: 'the test did not end');
});

void main() {
  for (final retries in [false, true]) {
    final wait = retries ? 'a retry' : 'a connection';
    for (final MapEntry(key: how, value: signOut) in signOuts.entries) {
      for (final clientAdds in [false, true]) {
        for (final MapEntry(key: what, value: read) in _reads.entries) {
          test(
            '$how: a $what that waits for $wait is not sent, with the '
            'credentials ${clientAdds ? 'of the client' : 'in a header'}',
            () {
              _inFakeTime(() async {
                final world = _World(retries: retries, clientAdds: clientAdds);
                Map<String, String> headers() => {
                  if (!clientAdds) 'authorization': world.user,
                };
                expect(
                  await world.signOutDuring(
                    () => read(world.cache, headers()),
                    signOut,
                  ),
                  isA<NetCacheCancelledException>(),
                );
                expect(world.asked, isEmpty);
                // It gave its connection back.
                expect(await read(world.cache, headers()), startsWith('b'));
                expect(world.asked, ['b']);
                await world.cache.close();
              });
            },
          );
        }
      }
    }

    test('a request without credentials that waits for $wait is not sent '
        'either, nor is that wait shared with one made after the call', () {
      _inFakeTime(() async {
        for (final signOut in signOuts.values) {
          final world = _World(retries: retries);
          Future<String> read() => _reads['get']!(world.cache, const {});
          late Future<String> next;
          final got = await world.signOutDuring(read, (cache) async {
            final ended = signOut(cache);
            next = read();
            await ended;
          });
          expect(got, isA<NetCacheCancelledException>());
          expect(await next, 'nobody');
          expect(world.asked, ['nobody']);
          await world.cache.close();
        }
      });
    });

    test('an authorized one that writes at the server is sent', () {
      _inFakeTime(() async {
        for (final method in ['PUT', 'DELETE', 'POST', 'PATCH']) {
          final world = _World(retries: retries);
          final got = await world.signOutDuring(() async {
            final response = await world.cache.send(
              http.Request(method, uri)
                ..headers.addAll({
                  'authorization': 'a',
                  'idempotency-key': 'key',
                }),
            );
            return response.stream.bytesToString();
          }, signOuts['clearAuthorized']!);
          expect(got, 'a');
          expect(world.asked, ['a']);
          await world.cache.close();
        }
      });
    });
  }

  test(
    'a prefetch that waits for a connection returns false, and a refresh in '
    'the background is not sent: nothing tells of them as failures',
    () async {
      final store = MemoryStore(maxBytes: 1 << 20);
      final held = Completer<void>();
      final clock = FakeClock(DateTime.utc(2027));
      final asked = <String>[];
      final told = <Object>[];
      final cache = NetCache(
        store: store,
        clock: clock.now,
        maxConnections: 1,
        client: FakeNetwork(
          fallback: (request) async {
            asked.add(request.url.path);
            if (request.url == _other) await held.future;
            return FakeResponse(
              200,
              headers: {
                'cache-control': 'max-age=1, stale-while-revalidate=600',
              },
            );
          },
        ),
        onError: (error, _) => told.add(error),
        logLevel: LogLevel.info,
        onLog: (record) => told.add(record.message),
      );
      addTearDown(cache.close);
      await cache.get(uri);
      await cache.flush();
      clock.advance(const Duration(minutes: 1));
      final other = cache.get(_other);
      await settle();
      final stale = await cache.get(uri);
      expect(stale.cacheInfo.source, CacheSource.staleWhileRevalidate);
      final prefetched = cache.prefetch(Uri.parse('https://example.com/next'));
      await settle();
      asked.clear();
      told.clear();
      await cache.clearAuthorized();
      held.complete();
      await other;
      expect(await prefetched, isFalse);
      await settle();
      await cache.flush();
      expect(asked, isEmpty);
      expect(told, isEmpty);
    },
  );

  test('a refresh in the background that ends so does not keep a request made '
      'after the call from starting its own', () async {
    final held = Completer<void>();
    final clock = FakeClock(DateTime.utc(2027));
    final asked = <String>[];
    final cache = NetCache(
      store: MemoryStore(maxBytes: 1 << 20),
      clock: clock.now,
      maxConnections: 1,
      client: FakeNetwork(
        fallback: (request) async {
          asked.add(request.url.path);
          if (request.url == _other) await held.future;
          return FakeResponse(
            200,
            headers: {'cache-control': 'max-age=1, stale-while-revalidate=600'},
          );
        },
      ),
      logLevel: LogLevel.none,
    );
    addTearDown(cache.close);
    Future<CacheSource> read() async => (await cache.get(uri)).cacheInfo.source;
    await read();
    await cache.flush();
    clock.advance(const Duration(minutes: 1));
    final other = cache.get(_other);
    await settle();
    expect(await read(), CacheSource.staleWhileRevalidate);
    await settle();
    await cache.clearAuthorized();
    expect(await read(), CacheSource.staleWhileRevalidate);
    asked.clear();
    held.complete();
    await other;
    await settle();
    await cache.flush();
    expect(asked, [uri.path]);
    expect(await read(), CacheSource.cache);
  });

  test(
    'once the cache is closed, no refresh in the background is sent',
    () async {
      final store = HeldStore();
      final clock = FakeClock(DateTime.utc(2027));
      final network = FakeNetwork(
        fallback: (_) => FakeResponse(
          200,
          headers: {'cache-control': 'max-age=1, stale-while-revalidate=600'},
        ),
      );
      final cache = NetCache(
        store: store,
        clock: clock.now,
        client: network,
        logLevel: LogLevel.none,
      );
      addTearDown(cache.close);
      await cache.get(uri);
      await cache.flush();
      clock.advance(const Duration(minutes: 1));
      network.requests.clear();
      // The lookup ends once the cache is closed.
      final lookup = Completer<void>();
      store.afterFind = () => lookup.future;
      final got = expectLater(
        cache.get(uri),
        throwsA(isA<NetCacheCancelledException>()),
      );
      await settle();
      final closed = cache.close();
      await settle();
      lookup.complete();
      await closed;
      await got;
      await settle();
      expect(network.requests, isEmpty);
    },
  );
}
