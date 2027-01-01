// The tests of request_before_sign_out_test.dart, for a store of each
// platform: a request that a sign-out finds in progress returns nothing of
// the store after it, and is not sent again when the stored response that it
// was to return is gone.
import 'package:net_cache/net_cache.dart';
import 'package:net_cache/testing.dart';
import 'package:test/test.dart';

import 'same_moment_versions.dart';

/// The calls that sign a user out.
final signOuts = <String, Future<void> Function(NetCache cache)>{
  'clearAuthorized': (cache) => cache.clearAuthorized(),
  'clearAuthorizedKeys': (cache) => cache.clearAuthorizedKeys(),
  'clear': (cache) => cache.clear(),
  'removeWhere with forSignOut': (cache) =>
      cache.removeWhere((entry) => entry.authorized, forSignOut: true),
};

/// The sign-outs of a layer that keeps data of its own by key.
final stepsOfLayer = <String, Future<void> Function(NetCache cache)>{
  'clear, clearAuthorizedKeys and removeWhere': (cache) async {
    await cache.clear();
    await cache.clearAuthorizedKeys();
    await cache.removeWhere((entry) => true, forSignOut: true);
  },
  'clearAuthorizedKeys and removeWhere': (cache) async {
    final keys = await cache.clearAuthorizedKeys();
    await cache.removeWhere(
      (entry) => keys.contains(entry.key),
      forSignOut: true,
    );
  },
};

/// Tests a request that waits for the server while a user signs out and the
/// next one gets a response, with [store] in the settings that a cache has.
void testRequestsBeforeSignOut(CacheStore Function() store) {
  const inMemoryToo = 1 << 16;
  for (final (name, memoryMaxBytes, storage) in [
    ('', 0, AuthorizedStorage.store),
    (', with bodies in memory', inMemoryToo, AuthorizedStorage.store),
    (', in memory only', 0, AuthorizedStorage.memoryOnly),
  ]) {
    SameMoment open({
      String cacheControl = 'no-cache',
      bool userIn304 = false,
      bool clientAdds = false,
      bool ownBodies = false,
    }) {
      final world = SameMoment(
        store(),
        memoryMaxBytes: memoryMaxBytes,
        storeAuthorizedResponses: storage,
        cacheControl: cacheControl,
        userIn304: userIn304,
        clientAdds: clientAdds,
        ownBodies: ownBodies,
      );
      addTearDown(world.cache.close);
      return world;
    }

    for (final MapEntry(key: how, value: signOut) in signOuts.entries) {
      for (final fails in [false, true]) {
        test('$how: requests whose stored response the server '
            '${fails ? 'fails to confirm' : 'confirms'} once another one took '
            'its place end with an exception$name', () async {
          final world = open(cacheControl: 'max-age=0, stale-if-error=600');
          final cache = world.cache;
          await world.read(user: 'a');
          final before = world.holdNextRevalidation();
          final waiting = [
            // The others share the revalidation of the first.
            for (final range in [null, null, 'bytes=0-3'])
              expectLater(
                world.body(
                  cache.send(
                    world.request(user: 'a')..headers.addAll({'range': ?range}),
                    maxRetries: 0,
                  ),
                ),
                throwsA(isA<NetCacheCancelledException>()),
              ),
          ];
          await before.arrived;
          await signOut(cache);
          await world.read(user: 'b', policy: CachePolicy.reload);
          before.release(fails ? FakeResponse(500) : null);
          await waiting.wait;
          expect(world.revalidations, 1);
          expect(world.downloads, 2);
          // What is stored now stays, and is returned to the next requests.
          await cache.flush();
          final next = cache.send(
            world.request(user: 'b'),
            policy: CachePolicy.cacheOnly,
          );
          expect((await world.body(next)).user, 'b');
        });
      }

      for (final etag in ['"1"', '"2"']) {
        test('$how: a request whose stored response is gone is not sent '
            'again when the server confirms '
            '${etag == '"1"' ? 'that one' : 'another one'}$name', () async {
          final world = open();
          final cache = world.cache;
          await world.read(user: 'a');
          final before = world.holdNextRevalidation();
          final first = expectLater(
            world.body(cache.send(world.request(user: 'a'))),
            throwsA(isA<NetCacheCancelledException>()),
          );
          await before.arrived;
          await signOut(cache);
          before.release(FakeResponse(304, headers: {'etag': etag}));
          await first;
          expect(world.revalidations, 1);
          expect(world.downloads, 1);
          await cache.flush();
          expect(await cache.count(), 0);
        });
      }

      for (final answer in [304, 500]) {
        test('$how: nor does a request return the headers that a 304 for the '
            'next user gave a response without credentials, once the server '
            'answers it with a $answer$name', () async {
          final world = open(
            cacheControl: 'max-age=0, stale-if-error=600',
            userIn304: true,
          );
          final cache = world.cache;
          await world.read();
          final before = world.holdNextRevalidation();
          final waiting = [
            for (final range in [null, null, 'bytes=0-3'])
              expectLater(
                world.body(
                  cache.send(
                    world.request(user: 'a')..headers.addAll({'range': ?range}),
                    maxRetries: 0,
                  ),
                ),
                throwsA(isA<NetCacheCancelledException>()),
              ),
          ];
          await before.arrived;
          await signOut(cache);
          await world.read(user: 'b');
          before.release(answer == 500 ? FakeResponse(500) : null);
          await waiting.wait;
          final next = cache.send(
            world.request(user: 'b'),
            policy: CachePolicy.cacheOnly,
          );
          expect((await world.body(next)).user, 'b');
        });
      }

      for (final stored in ['a', null]) {
        for (final (what, answer) in [
          ('a 304', FakeResponse(304, headers: {'etag': '"1"'})),
          (
            'a 304 for another one',
            FakeResponse(304, headers: {'etag': '"2"'}),
          ),
          ('a 500', FakeResponse(500)),
        ]) {
          test(
            '$how: requests to which the client adds the credentials get '
            'nothing of the next user when the server answers with $what, '
            'when the stored response is one '
            '${stored == null ? 'without credentials' : 'of its user'}$name',
            () async {
              final world = open(
                cacheControl: 'max-age=0, stale-if-error=600',
                clientAdds: true,
              )..signedIn = stored;
              await world.read();
              world.signedIn = 'a';
              final before = world.holdNextRevalidation();
              final waiting = [
                for (final range in [null, null, 'bytes=0-3'])
                  expectLater(
                    world.body(
                      world.cache.send(
                        world.request()..headers.addAll({'range': ?range}),
                        maxRetries: 0,
                      ),
                    ),
                    throwsA(isA<NetCacheCancelledException>()),
                  ),
              ];
              await before.arrived;
              world.signedIn = 'b';
              await signOut(world.cache);
              before.release(answer);
              await waiting.wait;
              // Not sent again, with the credentials of b.
              expect(world.downloads, 1);
              expect(world.revalidations, 1);
            },
          );
        }
      }

      for (final hours in [-1, 1]) {
        for (final user in ['b', null]) {
          test('$how: nor what is stored after it, ${user == null ? 'also '
                        'without credentials, ' : ''}when the clock is set '
              '${hours < 0 ? 'back' : 'ahead'} meanwhile$name', () async {
            final world = open(cacheControl: 'max-age=0, stale-if-error=60');
            await world.read(user: 'a');
            final before = world.holdNextRevalidation();
            final waiting = [
              for (final range in [null, null, 'bytes=0-3'])
                expectLater(
                  world.body(
                    world.cache.send(
                      world.request(user: 'a')
                        ..headers.addAll({'range': ?range}),
                    ),
                  ),
                  throwsA(isA<NetCacheCancelledException>()),
                ),
            ];
            await before.arrived;
            world.clock.advance(Duration(hours: hours));
            await signOut(world.cache);
            await world.read(user: user, policy: CachePolicy.reload);
            before.release();
            await waiting.wait;
            expect(world.downloads, 2);
          });
        }
      }

      for (final stored in ['a', null, 'nothing']) {
        test('$how: requests made after the call, which nothing waits for, '
            'get their responses, when '
            '${stored == null
                ? 'one without credentials'
                : stored == 'a'
                ? 'one of the user before'
                : stored} '
            'was stored$name', () async {
          for (final clientAdds in [false, true]) {
            final world = open(clientAdds: clientAdds);
            final cache = world.cache;
            world.signedIn = stored;
            if (stored != 'nothing') {
              await world.read(user: clientAdds ? null : stored);
            }
            world.signedIn = 'b';
            final ended = signOut(cache);
            final gets = world.requestsOf('b', clientAdds: clientAdds);
            for (final (:user, :bytes) in await gets.wait) {
              // The 304 that confirms one without credentials tells no user.
              expect(user, anyOf('b', stored == null ? isNull : 'b'));
              expect(bytes, world.bytes);
            }
            await ended;
          }
        });
      }

      test('$how: a stale response returned at once is that of the user of '
          'the request, and its refresh in the background leaves the one '
          'stored after it$name', () async {
        final world = open(cacheControl: 'max-age=0, stale-while-revalidate=9');
        final cache = world.cache;
        await world.read(user: 'a');
        final before = world.holdNextRevalidation();
        final first = await world.body(cache.send(world.request(user: 'a')));
        expect(first.user, 'a');
        await before.arrived;
        await signOut(cache);
        await world.read(user: 'b', policy: CachePolicy.reload);
        before.release();
        await cache.flush();
        final next = cache.send(
          world.request(user: 'b'),
          policy: CachePolicy.cacheOnly,
        );
        expect((await world.body(next)).user, 'b');
      });
    }

    test('removeWhere of everything is no sign-out: the requests in progress '
        'go on$name', () async {
      for (final replaced in [false, true]) {
        final world = open(cacheControl: 'max-age=0');
        final cache = world.cache;
        await world.read(user: 'a');
        final before = world.holdNextRevalidation();
        final first = world.body(cache.send(world.request(user: 'a')));
        await before.arrived;
        await cache.removeWhere((entry) => true);
        expect(await cache.count(), 0);
        if (replaced) await world.read(user: 'a');
        before.release();
        final got = await first;
        expect(got.user, 'a');
        expect(got.bytes, world.bytes);
        expect(world.downloads, 2);
      }
    });

    for (final MapEntry(key: how, value: steps) in stepsOfLayer.entries) {
      test('$how, one after the other: a request made after the first call '
          'gets its response, or ends when it is an authorized one, those made '
          'before it end, and those made after the last one get their '
          'responses$name', () async {
        for (final (clientAdds, ownBodies) in [
          for (final clientAdds in [false, true])
            for (final ownBodies in [false, true]) (clientAdds, ownBodies),
        ]) {
          final world = open(clientAdds: clientAdds, ownBodies: ownBodies);
          final cache = world.cache;
          world.signedIn = 'a';
          await world.read(user: clientAdds ? null : 'a');
          final before = world.holdNextRevalidation();
          final first = expectLater(
            world.body(
              cache.send(world.request(user: clientAdds ? null : 'a')),
            ),
            throwsA(isA<NetCacheCancelledException>()),
          );
          await before.arrived;
          world.signedIn = 'b';
          final ended = steps(cache);
          Future<List<Object?>> gets() => [
            for (final got in world.requestsOf('b', clientAdds: clientAdds))
              got.then<Object?>((got) {
                expect(got.bytes, world.bytesOf('b'));
                return got.user;
              }, onError: (Object error) => error),
          ].wait;
          expect(
            await gets(),
            everyElement(
              // Nothing tells the cache of the credentials that a client adds
              // before the response comes.
              clientAdds ? 'b' : anyOf('b', isA<NetCacheCancelledException>()),
            ),
          );
          await ended;
          expect(await gets(), everyElement('b'));
          before.release();
          await first;
        }
      });
    }

    test('nor does an authorized request return one without credentials that '
        'took its place after a sign-out$name', () async {
      final world = open();
      await world.read(user: 'a');
      final before = world.holdNextRevalidation();
      final first = expectLater(
        world.body(world.cache.send(world.request(user: 'a'))),
        throwsA(isA<NetCacheCancelledException>()),
      );
      await before.arrived;
      await world.cache.clearAuthorized();
      await world.read(policy: CachePolicy.reload);
      before.release();
      await first;
    });

    test('a request without credentials does not return the response of the '
        'next user either$name', () async {
      final world = open();
      final cache = world.cache;
      await world.read();
      final before = world.holdNextRevalidation();
      final first = expectLater(
        world.body(cache.send(world.request())),
        throwsA(isA<NetCacheCancelledException>()),
      );
      await before.arrived;
      await cache.clearAuthorized();
      await world.read(user: 'b', policy: CachePolicy.reload);
      before.release();
      await first;
    });

    test('nor one without credentials that is stored after a clear'
        '$name', () async {
      final world = open(cacheControl: 'max-age=0');
      final cache = world.cache;
      await world.read();
      final before = world.holdNextRevalidation();
      final first = expectLater(
        world.body(cache.send(world.request())),
        throwsA(isA<NetCacheCancelledException>()),
      );
      await before.arrived;
      await cache.clear();
      await world.read(policy: CachePolicy.reload);
      before.release();
      await first;
      expect(world.downloads, 2);
    });

    test('without a sign-out, a request returns the response that took the '
        'place of the stored one$name', () async {
      final world = open(cacheControl: 'max-age=0');
      final cache = world.cache;
      await world.read(user: 'a');
      final before = world.holdNextRevalidation();
      final first = world.body(cache.send(world.request(user: 'a')));
      await before.arrived;
      await world.read(user: 'a', policy: CachePolicy.reload);
      before.release();
      final got = await first;
      expect(got.user, 'a');
      expect(got.bytes, world.bytes);
      expect(world.downloads, 2);
    });
  }
}

/// Tests an app that signs a user out right at its start, and does not wait
/// for it, with [store], which opens what the run before stored.
void testRequestsOfNextRun(CacheStore Function() store) {
  for (final MapEntry(key: how, value: signOut) in signOuts.entries) {
    for (final after in const [Duration(seconds: 1), Duration(hours: -1)]) {
      test(
        '$how as the first call of a run: the requests made after it get '
        'their responses'
        '${after.isNegative ? ', also when the clock was ahead before' : ''}',
        () async {
          final earlier = SameMoment(store(), cacheControl: 'max-age=600');
          await earlier.read();
          await earlier.cache.close();
          final world = SameMoment(
            store(),
            cacheControl: 'max-age=600',
            after: after,
          );
          addTearDown(world.cache.close);
          final ended = signOut(world.cache);
          final waiting = [
            world.body(world.cache.send(world.request(user: 'a'))),
            world.body(
              world.cache.send(
                world.request(),
                headersBuilder: () async => {'authorization': 'a'},
              ),
            ),
          ];
          for (final got in await waiting.wait) {
            expect(got.bytes, world.bytes);
          }
          await ended;
          // The stored one, unless a clear removed it.
          expect(world.downloads, how == 'clear' ? greaterThan(0) : 0);
        },
      );
    }
  }
}
