// What stays of an answer that arrives after a sign-out was called and has
// returned, to an authorized request made before it: nothing, whatever the
// answer is and wherever it would go. (The one who asked gets what the
// server itself answered, and nothing of the store.) A request is authorized as
// isAuthorized told when the app made it, also when it tells otherwise once
// the user is signed out.
//
// Where such an answer can go:
//
// | Answer                       | Where it would go                      |
// | ---------------------------- | -------------------------------------- |
// | a response to a GET, to a    | the store                              |
// | POST with a CachePost, or to |                                        |
// | a refresh in the background  |                                        |
// | a 304, a response to HEAD    | the headers of the stored response,    |
// |                              | which can move to memory               |
// | a 404, a 410                 | the errors remembered in memory        |
//
// The others have a file of their own:
//
// - a part of a response that was cut short, which no store keeps:
//   interrupted_downloads_test.dart
// - the temporary file of a getFile, and the request that it makes again:
//   get_file_sign_out_test.dart, get_file_again_test.dart
// - a request that shares the download of another:
//   sign_out_shared_fetch_test.dart
// - what the app itself puts: put_authorized_test.dart
//
// How a request is known as an authorized one only later:
// authorized_later_test.dart.
import 'dart:async';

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
      cache.removeWhere((entry) => entry.authorized, forSignOut: true),
};

enum _Answer {
  response,

  /// The response to a POST with a [CachePost].
  post,

  /// The response to a refresh in the background, of a stale response that
  /// was returned.
  refresh,
  notModified,

  /// A 304 for a response that then moves to memory.
  moved,
  head,
  notFound,
  gone;

  /// Whether it is for a response that is stored already.
  bool get isForStored => switch (this) {
    refresh || notModified || moved || head => true,
    response || post || notFound || gone => false,
  };
}

/// How the cache knows an authorized request.
enum _Mark {
  /// By the headers that the app gives.
  headers,

  /// By the headers that a builder returns.
  builder,

  /// The app tells that all are: its HTTP client adds the credentials.
  always,

  /// The app tells whether a user is signed in.
  signedIn,
}

void main() {
  for (final MapEntry(key: how, value: signOut) in _signOuts.entries) {
    for (final answer in _Answer.values) {
      for (final mark in _Mark.values) {
        // A HEAD request does not ask a builder.
        if (answer == _Answer.head && mark == _Mark.builder) continue;
        test('$how, ${answer.name}, a request known by ${mark.name}', () async {
          String? user;
          final h = Harness(
            store: answer == _Answer.moved ? HeldStore() : null,
            storeAuthorizedResponses: answer == _Answer.moved
                ? AuthorizedStorage.memoryOnly
                : AuthorizedStorage.store,
            isAuthorized: switch (mark) {
              _Mark.headers || _Mark.builder => hasCredentialHeaders,
              _Mark.always => (_) => true,
              _Mark.signedIn => (_) => user != null,
            },
          );
          addTearDown(h.close);
          final arrives = Completer<void>();
          var held = false;
          h.serve((request) async {
            final asker = user;
            final late = held && asker == 'A';
            if (late) await arrives.future;
            final headers = {
              'date': httpDate(h.clock.now()),
              'cache-control': answer == _Answer.refresh && asker == null
                  ? 'max-age=0, stale-while-revalidate=600'
                  : 'max-age=600',
              'etag': '"1"',
              'x-user': '$asker',
            };
            if (late &&
                (answer == _Answer.notFound || answer == _Answer.gone)) {
              // Without an age of its own: such an answer is not stored, but
              // remembered for a minute.
              return FakeResponse(
                answer == _Answer.gone ? 410 : 404,
                body: 'for A',
                headers: headers..remove('cache-control'),
              );
            }
            return request.headers['if-none-match'] == '"1"' &&
                    answer != _Answer.refresh
                ? FakeResponse(304, headers: headers)
                : FakeResponse(200, body: 'for $asker', headers: headers);
          });

          if (answer.isForStored) {
            // The response that the answer would update or replace: one that
            // a request without credentials got.
            await h.get();
            await h.cache.flush();
            h.clock.advance(const Duration(seconds: 1));
          }

          Map<String, String>? given() =>
              mark == _Mark.headers ? {'authorization': 'Bearer $user'} : null;
          HeadersBuilder? builder() {
            final value = {'authorization': 'Bearer $user'};
            return mark == _Mark.builder ? () async => value : null;
          }

          Future<CachedStreamedResponse> ask({bool revalidate = false}) {
            final request = http.Request(switch (answer) {
              _Answer.head when held => 'HEAD',
              _Answer.post => 'POST',
              _ => 'GET',
            }, uri)..headers.addAll(given() ?? const {});
            if (answer == _Answer.post) request.body = 'question';
            return h.cache.send(
              request,
              headersBuilder: builder(),
              policy: revalidate
                  ? CachePolicy.revalidate
                  : CachePolicy.standard,
              cachePost: answer == _Answer.post
                  ? const CachePost(freshFor: Duration(minutes: 10))
                  : null,
            );
          }

          user = 'A';
          held = true;
          final asked = ask(
            revalidate:
                answer == _Answer.notModified || answer == _Answer.moved,
          );
          final ended = asked.then(
            (response) => response.stream.drain<void>().then((_) => response),
          );
          await settle();

          user = null;
          await signOut(h.cache);
          arrives.complete();
          final isUpdate =
              answer == _Answer.notModified || answer == _Answer.moved;
          if (isUpdate) {
            // The 304 confirms a stored response, which is not returned.
            await expectLater(
              ended,
              throwsA(isA<NetCacheCancelledException>()),
            );
          } else {
            // The one who asked gets the answer (a stale one before a
            // refresh).
            expect(
              (await ended).headers['x-user'],
              answer == _Answer.refresh ? 'null' : 'A',
            );
          }
          await settle();
          await h.cache.flush();

          expect(
            (await h.cache.entries()).where(
              (entry) => entry.authorized || entry.headers['x-user'] == 'A',
            ),
            isEmpty,
          );
          user = 'B';
          held = false;
          final next = await http.Response.fromStream(await ask());
          expect(next.statusCode, 200);
          expect(next.headers['x-user'], isNot('A'));
          expect(next.body, isNot('for A'));
          expect(h.errors, isEmpty);
        });
      }
    }
  }

  // The last moment at which a sign-out can come: the cache has the answer,
  // holds the lock of its writes, and reads the store one last time before
  // it gives it the answer. The sign-out waits for that lock.
  for (final MapEntry(key: how, value: signOut) in _signOuts.entries) {
    for (final update in [false, true]) {
      test('$how while the store is read right before it is given '
          '${update ? 'the headers of a 304' : 'a response'}', () async {
        final store = HeldStore();
        final h = Harness(store: store, isAuthorized: (_) => true);
        addTearDown(h.close);
        addTearDown(store.releaseAll);
        h.serve(
          (request) => FakeResponse(
            request.headers.containsKey('if-none-match') ? 304 : 200,
            body: 'body',
            headers: {
              'date': httpDate(h.clock.now()),
              'cache-control': 'max-age=600',
              'etag': '"1"',
            },
          ),
        );
        if (update) {
          await h.get();
          await h.cache.flush();
        }
        final reading = store.getting[store.gets] = Completer<void>();
        final read = store.gets;
        final asked = h.get(policy: CachePolicy.revalidate);
        unawaited(asked.then((_) {}, onError: (Object _) {}));
        await settle();
        expect(store.gets, read + 1, reason: 'the cache reads the store');
        final signedOut = signOut(h.cache);
        await settle();
        reading.complete();
        await signedOut;
        if (update) {
          await expectLater(asked, throwsA(isA<NetCacheCancelledException>()));
        } else {
          expect((await asked).body, 'body');
        }
        await h.cache.flush();
        expect(store.updates, isEmpty);
        if (!update) {
          expect(store.writers.single.commitCalls, 0);
          expect(store.writers.single.aborted, isTrue);
        }
        expect(await h.cache.contains(uri), isFalse);
        expect(h.errors, isEmpty);
      });
    }
  }

  test('the answer is held to each call since the request', () async {
    // The first call is for another response; the second is for this one.
    final h = Harness(isAuthorized: (_) => true);
    addTearDown(h.close);
    final arrives = Completer<void>();
    h.serve((_) async {
      if (h.requests == 1) await arrives.future;
      return FakeResponse(
        200,
        body: 'response ${h.requests}',
        headers: {
          'date': httpDate(h.clock.now()),
          'cache-control': 'max-age=600',
        },
      );
    });
    final first = h.get();
    await settle();
    await h.cache.removeWhere((entry) => false, forSignOut: true);
    await h.cache.removeWhere((entry) => true, forSignOut: true);
    await h.cache.removeWhere((entry) => false, forSignOut: true);
    arrives.complete();
    await first;
    await h.cache.flush();
    expect(await h.cache.contains(uri), isFalse);
  });

  for (final MapEntry(key: how, value: signOut) in _signOuts.entries) {
    test('$how: a response that arrives after it tells that it is not '
        'stored', () async {
      final h = Harness(isAuthorized: (_) => true);
      addTearDown(h.close);
      final arrives = Completer<void>();
      h.serve((_) async {
        await arrives.future;
        return FakeResponse(
          200,
          body: 'for A',
          headers: {
            'date': httpDate(h.clock.now()),
            'cache-control': 'max-age=600',
          },
        );
      });
      final asked = h.get();
      await settle();
      await signOut(h.cache);
      arrives.complete();
      final response = await asked;
      expect(response.body, 'for A');
      expect(response.cacheInfo.isStored, isFalse);
      expect(response.cacheInfo.notStoredReason, NotStoredReason.authorized);
      await h.cache.flush();
      expect(await h.cache.contains(uri), isFalse);
    });
  }

  for (final MapEntry(key: how, value: signOut) in _signOuts.entries) {
    test('$how: a response that the store makes room for while it is called '
        'tells that it is not stored', () async {
      final store = HeldStore()..opening = Completer<void>();
      final h = Harness(store: store, isAuthorized: (_) => true);
      addTearDown(h.close);
      addTearDown(store.releaseAll);
      h.respond(200, body: 'for A', headers: {'cache-control': 'max-age=600'});
      final asked = h.get();
      await settle();
      expect(store.opens, 1);
      final signedOut = signOut(h.cache);
      await settle();
      store.opening!.complete();
      final response = await asked;
      await signedOut;
      expect(response.body, 'for A');
      expect(response.cacheInfo.isStored, isFalse);
      expect(response.cacheInfo.notStoredReason, NotStoredReason.authorized);
      await h.cache.flush();
      expect(await h.cache.contains(uri), isFalse);
    });
  }

  test('a removal that is not for the response leaves it', () async {
    final h = Harness(isAuthorized: (_) => true);
    addTearDown(h.close);
    final arrives = Completer<void>();
    h.serve((_) async {
      await arrives.future;
      return FakeResponse(
        200,
        headers: {
          'date': httpDate(h.clock.now()),
          'cache-control': 'max-age=600',
        },
      );
    });
    final asked = h.get();
    await settle();
    await h.cache.removeWhere((entry) => false, forSignOut: true);
    arrives.complete();
    await asked;
    await h.cache.flush();
    expect(await h.cache.contains(uri), isTrue);
  });

  test('a request that is not authorized is stored after a sign-out', () async {
    final h = Harness(isAuthorized: (_) => false);
    addTearDown(h.close);
    final arrives = Completer<void>();
    h.serve((_) async {
      await arrives.future;
      return FakeResponse(
        200,
        headers: {
          'date': httpDate(h.clock.now()),
          'cache-control': 'max-age=600',
        },
      );
    });
    final asked = h.get();
    await settle();
    await h.cache.clearAuthorized();
    arrives.complete();
    await asked;
    await h.cache.flush();
    expect(await h.cache.contains(uri), isTrue);
  });

  test('a stored response stands in when isAuthorized throws and the network '
      'fails', () async {
    var throws = false;
    final h = Harness(
      isAuthorized: (_) => throws ? throw StateError('no answer') : false,
    );
    addTearDown(h.close);
    h.serve((_) {
      if (throws) throw http.ClientException('no network');
      return FakeResponse(
        200,
        body: 'stored',
        headers: {
          'date': httpDate(h.clock.now()),
          'cache-control': 'max-age=1',
        },
      );
    });
    await h.get();
    h.clock.advance(const Duration(minutes: 1));
    throws = true;
    final response = await h.get();
    expect(response.body, 'stored');
    expect(response.cacheInfo.isStale, isTrue);
  });
}
