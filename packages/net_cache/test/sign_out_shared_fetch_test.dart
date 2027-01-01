// Requests for the same response share one fetch. An authorized request made
// after a sign-out was called shares none with those made before it, also
// when their headers are the same: the HTTP client may add the credentials
// by itself, for an app that tells the cache with isAuthorized that its
// requests are authorized. The requests of before that were sent go on, and
// their callers get their responses, which are not stored. The others end,
// and are not sent any more: they waited for a connection, or for a retry.
//
// What shares a fetch, and where it is held to this:
//
// | Request                                  | Test                        |
// | ---------------------------------------- | --------------------------- |
// | get, send, prefetch, a POST with         | here, in each state of the  |
// | CachePost                                | fetch, for each sign-out    |
// | a refresh in the background              | here                        |
// | a revalidation, and the download that    | here                        |
// | follows when its response is gone        |                             |
// | getFile, download, NetCacheProxy         | sign_out_shared_fetch_io_   |
// |                                          | test.dart                   |
// | NetImage, precacheImage, an ImageStream, | sign_out_shared_load_test   |
// | NetImage.prefetch                        | .dart of net_image          |
import 'dart:async';
import 'dart:convert';

import 'package:fake_async/fake_async.dart';
import 'package:http/http.dart' as http;
import 'package:net_cache/net_cache.dart';
import 'package:net_cache/testing.dart';
import 'package:test/test.dart';

import 'held_store.dart';
import 'helpers.dart';

/// The calls that sign a user out.
final _signOuts = <String, Future<void> Function(NetCache cache)>{
  'clearAuthorized': (cache) => cache.clearAuthorized(),
  'clearAuthorizedKeys': (cache) => cache.clearAuthorizedKeys(),
  'clear': (cache) => cache.clear(),
  'removeWhere with forSignOut': (cache) =>
      cache.removeWhere((_) => true, forSignOut: true),
};

/// What the fetch of the user who signs out waits for at the call.
enum _State {
  response,
  body,
  retry,
  connection;

  /// Whether its request is at the server, and goes on.
  bool get isSent => this == response || this == body;
}

/// The requests that share a fetch: each returns the body that its caller
/// gets.
final _requests = <String, Future<String> Function(NetCache cache)>{
  'get': (cache) async => (await cache.get(uri)).body,
  'send': (cache) async {
    final response = await cache.send(http.Request('GET', uri));
    return utf8.decodeStream(response.stream);
  },
  'prefetch': (cache) async {
    final info = await cache.prefetchWithInfo(uri);
    if (!info.isStored) return 'not stored';
    return (await cache.get(uri, policy: CachePolicy.cacheOnly)).body;
  },
  'post': (cache) async => (await cache.post(
    uri,
    // Told to the server, so that the request is retried.
    headers: {'idempotency-key': 'key'},
    body: 'query',
    cachePost: const CachePost(freshFor: Duration(minutes: 10)),
  )).body,
};

/// Runs [body] in fake time, so that no test waits for a retry.
void _inFakeTime(Future<void> Function() body) => fakeAsync((time) {
  AsyncError? failure;
  var done = false;
  body()
      .then<void>(
        (_) {},
        onError: (Object error, StackTrace stack) =>
            failure = AsyncError(error, stack),
      )
      .whenComplete(() => done = true);
  time.elapse(const Duration(minutes: 1));
  expect(done, isTrue, reason: 'the test did not end');
  if (failure case final failure?) {
    Error.throwWithStackTrace(failure.error, failure.stackTrace);
  }
});

/// Lets what does not wait for the server, or for a retry, end.
Future<void> _soon() => Future<void>.delayed(const Duration(milliseconds: 1));

/// A cache whose HTTP client adds the credentials by itself, and a server
/// that answers the first request for [uri] once [answer] completes, in the
/// [state], and the others at once. The body of each response is its number.
(Harness, Completer<void>) _harness(_State state) {
  final h = Harness(
    isAuthorized: _always,
    retry: const RetryOptions(maxRetries: 1, retryWithIdempotencyKey: true),
    maxConnectionsPerHost: state == _State.connection ? 1 : 6,
  );
  final answer = Completer<void>();
  final headers = {
    'date': httpDate(h.clock.now()),
    'cache-control': 'max-age=600',
  };
  var requests = 0;
  h
    ..serve((_) async {
      final n = ++requests;
      if (n == 1 && state == _State.retry) {
        throw http.ClientException('The connection was reset.');
      }
      if (n == 1 && state == _State.response) await answer.future;
      Stream<List<int>> body() async* {
        yield utf8.encode('response');
        if (n == 1 && state == _State.body) await answer.future;
        yield utf8.encode(' $n');
      }

      return FakeResponse(200, body: body(), headers: headers);
    })
    // Has the one connection that there is to the host.
    ..serve((_) async {
      await answer.future;
      return FakeResponse(200, headers: headers);
    }, '${url}nother');
  return (h, answer);
}

bool _always(Map<String, String> headers) => true;

void main() {
  for (final MapEntry(key: how, value: signOut) in _signOuts.entries) {
    group('$how:', () {
      for (final state in _State.values) {
        for (final MapEntry(key: what, value: request) in _requests.entries) {
          for (final during in [false, true]) {
            test('a $what made ${during ? 'while it runs' : 'after it'} '
                'shares nothing with one that waits for its ${state.name}'
                '${state.isSent ? '' : ', which is not sent any more'}', () {
              _inFakeTime(() async {
                final (h, answer) = _harness(state);
                if (state == _State.connection) {
                  h.get(path: '${url}nother').ignore();
                  await _soon();
                }
                final before = request(h.cache)..ignore();
                await _soon();
                final sent = h.network.count(uri);
                expect(sent, state == _State.connection ? 0 : 1);

                final call = signOut(h.cache);
                if (!during) await call;
                final after = request(h.cache);
                await call;
                await _soon();
                answer.complete();
                final next = await after;
                expect(next, startsWith('response '));
                if (!state.isSent) {
                  await expectLater(
                    before,
                    throwsA(isA<NetCacheCancelledException>()),
                  );
                } else {
                  // (A prefetch returns no body: the store then has that of
                  // the next user.)
                  final first = await before;
                  if (what != 'prefetch') {
                    expect(first, startsWith('response '));
                    expect(first, isNot(next));
                  }
                }
                // Only that of the next user is sent after the call.
                expect(h.network.count(uri), sent + 1);

                // Only the response of the next user is stored.
                await h.cache.flush();
                final requests = h.requests;
                expect(await request(h.cache), next);
                expect(h.requests, requests);
                await h.close();
              });
            });
          }
        }
      }

      test('requests made after it share a fetch', () {
        _inFakeTime(() async {
          final (h, answer) = _harness(_State.response);
          await signOut(h.cache);
          final first = h.get();
          await _soon();
          final second = h.get();
          await _soon();
          answer.complete();
          expect((await first).body, 'response 1');
          expect((await second).body, 'response 1');
          expect(h.requests, 1);
          await h.close();
        });
      });

      test('a request made before it, whose headers are built after it, '
          'is not sent, and shares nothing with one made after it', () {
        _inFakeTime(() async {
          final (h, answer) = _harness(_State.response);
          final built = Completer<Map<String, String>>();
          final before = expectLater(
            h.cache.get(uri, headersBuilder: () => built.future),
            throwsA(isA<NetCacheCancelledException>()),
          );
          await _soon();
          final call = signOut(h.cache);
          final after = h.get();
          await call;
          await _soon();
          expect(h.requests, 1);
          built.complete({});
          await before;
          expect(h.requests, 1);
          answer.complete();
          expect((await after).body, 'response 1');
          await h.cache.flush();
          expect((await h.get()).body, 'response 1');
          await h.close();
        });
      });

      test('requests known as authorized by the headers of a builder share '
          'nothing', () {
        _inFakeTime(() async {
          final h = Harness();
          final answer = Completer<void>();
          var requests = 0;
          h.serve((_) async {
            final n = ++requests;
            if (n == 1) await answer.future;
            return FakeResponse(
              200,
              body: 'response $n',
              headers: {
                'date': httpDate(h.clock.now()),
                'cache-control': 'max-age=600',
              },
            );
          });
          // The same for each user: a cookie of the app, for example.
          Future<CachedResponse> get() =>
              h.cache.get(uri, headersBuilder: () async => {'cookie': 'app=1'});
          final before = get();
          await _soon();
          await signOut(h.cache);
          final after = get();
          await _soon();
          answer.complete();
          expect((await before).body, 'response 1');
          expect((await after).body, 'response 2');
          await h.cache.flush();
          expect((await get()).body, 'response 2');
          await h.close();
        });
      });

      test('a request shares nothing with a refresh in the background', () {
        _inFakeTime(() async {
          final h = Harness(isAuthorized: _always);
          final answer = Completer<void>();
          var requests = 0;
          h.serve((_) async {
            final n = ++requests;
            if (n == 2) await answer.future;
            return FakeResponse(
              200,
              body: 'response $n',
              headers: {
                'date': httpDate(h.clock.now()),
                'cache-control': 'max-age=60, stale-while-revalidate=600',
              },
            );
          });
          await h.get();
          h.clock.advance(const Duration(minutes: 2));
          final stale = await h.get();
          expect(stale.body, 'response 1');
          await _soon();
          expect(h.requests, 2);

          await signOut(h.cache);
          final after = h.get();
          await _soon();
          answer.complete();
          expect((await after).body, 'response 3');
          await h.cache.flush();
          expect((await h.get()).body, 'response 3');
          await h.close();
        });
      });

      test('a request shares nothing with a revalidation, which no download '
          'follows', () {
        _inFakeTime(() async {
          final h = Harness(isAuthorized: _always);
          final revalidated = Completer<void>();
          final answer = Completer<void>();
          var requests = 0;
          h.serve((request) async {
            final n = ++requests;
            if (n == 2) {
              await revalidated.future;
              return FakeResponse(304, headers: {"etag": "\"1\""});
            }
            if (n == 3) await answer.future;
            return FakeResponse(
              200,
              body: 'response $n',
              headers: {
                'date': httpDate(h.clock.now()),
                'cache-control': 'max-age=60',
                'etag': '"$n"',
              },
            );
          });
          await h.get();
          h.clock.advance(const Duration(minutes: 2));
          final before = expectLater(
            h.get(),
            throwsA(isA<NetCacheCancelledException>()),
          );
          await _soon();
          expect(h.network.last(uri)!.headers['if-none-match'], '"1"');

          await signOut(h.cache);
          final after = h.get();
          await _soon();
          expect(h.requests, 3);
          // What the 304 is for is gone.
          revalidated.complete();
          await before;
          answer.complete();
          expect((await after).body, 'response 3');
          await h.cache.flush();
          expect((await h.get()).body, 'response 3');
          expect(h.requests, 3);
          await h.close();
        });
      });
    });
  }

  // A shared cache marks no response, and has none to remove. Its requests of
  // before the call go on.
  final ofShared = <String, Future<void> Function(NetCache, HeldStore)>{
    for (final MapEntry(key: how, value: signOut) in _signOuts.entries)
      how: (cache, _) => signOut(cache),
    for (final scope in CacheClearScope.values)
      'a sign-out in another tab (${scope.name})': (_, store) async =>
          store.elsewhere.add(scope),
  };
  for (final MapEntry(key: how, value: signOut) in ofShared.entries) {
    test('$how, with a shared cache: a request made after it shares no fetch '
        'with one made before, which goes on', () async {
      var user = 'a';
      final answers = Completer<void>();
      final store = HeldStore();
      final cache = NetCache(
        store: store,
        shared: true,
        isAuthorized: (_) => true,
        client: FakeNetwork(
          fallback: (_) async {
            final who = user;
            await answers.future;
            return FakeResponse(
              200,
              body: 'of $who',
              headers: {'cache-control': 'private, max-age=600'},
            );
          },
        ),
        logLevel: LogLevel.none,
      );
      addTearDown(cache.close);
      final before = cache.get(uri);
      await pumpEventQueue();
      user = 'b';
      final call = signOut(cache, store);
      if (how.contains('tab')) await pumpEventQueue();
      final during = cache.get(uri);
      await call;
      final after = cache.get(uri);
      await pumpEventQueue();
      answers.complete();
      expect((await before).body, 'of a');
      expect((await during).body, 'of b');
      expect((await after).body, 'of b');
    });
  }

  test('a shared cache too counts what another tab tells, also right after its '
      'own sign-out', () async {
    final store = HeldStore();
    final cache = NetCache(store: store, shared: true);
    addTearDown(cache.close);
    await cache.clearAuthorized();
    expect(cache.signOuts, 1);
    for (var told = 1; told <= 3; told++) {
      store.elsewhere.add(CacheClearScope.authorized);
      await pumpEventQueue();
      expect(cache.signOuts, 1 + told);
    }
  });

  for (final storage in AuthorizedStorage.values) {
    for (final signOutFirst in [false, true]) {
      test(
        'a download that an authorized request shares is one of such a '
        'request, whichever came first (${storage.name}, '
        '${signOutFirst ? 'a sign-out before it ends' : 'stored first'})',
        () async {
          final answer = Completer<void>();
          var user = 'a';
          final network = FakeNetwork(
            fallback: (_) async {
              final who = user;
              if (who == 'a') await answer.future;
              return FakeResponse.ok(
                'of $who',
                headers: {'cache-control': 'max-age=600'},
              );
            },
          );
          final cache = NetCache(
            client: network,
            // Names are compared as they are spelled.
            isAuthorized: (headers) =>
                headers.keys.any((n) => n == 'X-API-KEY'),
            storeAuthorizedResponses: storage,
            logLevel: LogLevel.none,
          );
          addTearDown(cache.close);
          final shared = [
            for (final name in ['x-api-key', 'X-API-KEY'])
              cache.get(uri, headers: {name: 'key'}),
          ];
          await pumpEventQueue();
          if (signOutFirst) {
            await cache.clearAuthorized();
            answer.complete();
            expect(
              [for (final r in await shared.wait) r.body],
              ['of a', 'of a'],
            );
            await cache.flush();
          } else {
            answer.complete();
            await shared.wait;
            await cache.flush();
            await cache.clearAuthorized();
          }
          expect(network.requests, hasLength(1));
          expect(await cache.entries(), isEmpty);
          user = 'b';
          final after = await cache.get(uri, headers: {'X-API-KEY': 'key'});
          expect(after.body, 'of b');
        },
      );
    }
  }

  for (final confirms in [false, true]) {
    test('nothing is stored without the mark when an authorized request comes '
        'to share a ${confirms ? 'revalidation' : 'download'} whose response '
        'is being stored', () async {
      final store = HeldStore();
      var user = 'a';
      final network = FakeNetwork(
        fallback: (request) => request.headers.containsKey('if-none-match')
            ? FakeResponse(304, headers: {'etag': '"1"', 'x-user': user})
            : FakeResponse.ok(
                'of $user',
                headers: {'cache-control': 'no-cache', 'etag': '"1"'},
              ),
      );
      final cache = NetCache(
        store: store,
        client: network,
        conditionalRequests: true,
        // Names are compared as they are spelled.
        isAuthorized: (headers) => headers.keys.any((n) => n == 'X-API-KEY'),
        logLevel: LogLevel.none,
      );
      addTearDown(() async {
        store.releaseAll();
        await cache.close();
      });
      Future<CachedResponse> get(String name) =>
          cache.get(uri, headers: {name: 'key'});
      if (confirms) {
        await get('x-api-key');
        await cache.flush();
      }
      final gate = Completer<void>();
      if (confirms) {
        // The read right before the update.
        network.requests.clear();
        store.afterGet = () async {
          if (network.requests.isNotEmpty) await gate.future;
        };
      } else {
        store.opening = gate;
      }
      final first = get('x-api-key');
      await pumpEventQueue();
      final second = get('X-API-KEY');
      await pumpEventQueue();
      gate.complete();
      expect(
        [
          for (final r in await [first, second].wait) r.body,
        ],
        ['of a', 'of a'],
      );
      expect(network.requests, hasLength(1));
      await cache.flush();
      await cache.clearAuthorized();
      user = 'b';
      for (final entry in await cache.entries()) {
        expect((await cache.storedHeaders(entry))?['x-user'], isNull);
      }
      expect(await cache.count(), confirms ? 1 : 0);
    });
  }
}
