// A store can take an entry away some time before its `remove` returns (it
// waits for a transaction, or for the deletes of files). A response that is
// stored under the same id meanwhile is another one: a sign-out that lists it
// removes it, though it waits for the first one.
import 'dart:async';

import 'package:net_cache/net_cache.dart';
import 'package:net_cache/testing.dart';
import 'package:test/test.dart';

import 'held_store.dart';
import 'helpers.dart';

const _a = {'authorization': 'Bearer A'};
const _b = {'authorization': 'Bearer B'};

void main() {
  /// Stores a response of [_a], starts [first], which has the store remove
  /// it and waits for it to return, and stores another response of [_a]
  /// under the same id ([inMemory]: with AuthorizedStorage.memoryOnly). Returns
  /// the end of [first], and what lets it end.
  Future<(Future<Object?>, void Function())> stored(
    Harness h,
    HeldStore store,
    Future<Object?> Function() first, {
    String? cacheKey,
    bool inMemory = false,
  }) async {
    h.respond(200, body: 'one', headers: {'cache-control': 'max-age=600'});
    await h.get(headers: _a, cacheKey: cacheKey);
    await h.cache.flush();
    final answer = Completer<void>();
    h.serve((_) async {
      await answer.future;
      return FakeResponse(
        200,
        body: 'two',
        headers: {
          'date': httpDate(h.clock.now()),
          'cache-control': 'max-age=600',
          'etag': '"two"',
        },
      );
    });
    final again = h.get(
      headers: _a,
      policy: CachePolicy.reload,
      cacheKey: cacheKey,
    );
    await settle();
    final removed = store.removed = Completer<void>();
    final removal = first();
    await settle();
    expect(await h.cache.entries(), isEmpty);
    answer.complete();
    expect((await again).body, 'two');
    await settle();
    expect(await store.inner.entries(), hasLength(inMemory ? 0 : 1));
    // Returned: the one before is not, also when the store puts it back.
    expect(await h.cache.entries(), hasLength(1));
    return (removal, removed.complete);
  }

  final firsts = <String, Future<Object?> Function(Harness h)>{
    'remove': (h) => h.cache.remove(uri),
    'removeWhere': (h) => h.cache.removeWhere((_) => true),
    'a 404': (h) {
      h.respond(404, headers: {'cache-control': 'no-store'});
      return h.get(headers: _a, policy: CachePolicy.revalidate);
    },
  };
  // What each removal returns for the one response that it removes.
  final seconds = <String, (Future<Object?> Function(Harness h), Object)>{
    'clearAuthorized': ((h) => h.cache.clearAuthorized(), 1),
    'clearAuthorizedKeys': ((h) => h.cache.clearAuthorizedKeys(), [url]),
    'removeWhere for a sign-out': (
      (h) => h.cache.removeWhere((e) => e.authorized, forSignOut: true),
      1,
    ),
  };

  for (final storage in [
    AuthorizedStorage.store,
    AuthorizedStorage.memoryOnly,
  ]) {
    for (final MapEntry(key: before, value: first) in firsts.entries) {
      for (final MapEntry(key: how, value: (second, result))
          in seconds.entries) {
        test('$how while $before ends leaves no response stored meanwhile '
            '(${storage.name})', () async {
          final store = HeldStore();
          final h = Harness(store: store, storeAuthorizedResponses: storage);
          addTearDown(() async {
            store.releaseAll();
            await h.close();
          });
          final (removal, end) = await stored(
            h,
            store,
            () => first(h),
            inMemory: storage == AuthorizedStorage.memoryOnly,
          );
          final removing = second(h);
          await settle();
          end();
          final removed = await removing;
          final others = await removal;
          if (before == 'remove' && removed is int) {
            // It looks for the URL a second time, under other keys, and may
            // be the one that takes it: counted once all the same.
            expect(removed + (others! as int), 2);
          } else {
            expect(removed, result);
          }
          expect(await h.cache.entries(), isEmpty);
          expect(await h.cache.count(), 0);
          h.respond(200, body: 'of B');
          expect((await h.get(headers: _b)).body, 'of B');
          expect(h.errors, isEmpty);
        });
      }
    }
  }

  for (final (what, target) in [('key', 'mine'), ('URL', uri as Object)]) {
    for (final before in ['remove', 'removeWhere']) {
      for (final since in [false, true]) {
        test(
          'remove of a $what while $before ends leaves no response stored '
          'before the call${since ? ', but one stored since' : ''}',
          () async {
            final store = HeldStore();
            final h = Harness(store: store);
            addTearDown(() async {
              store.releaseAll();
              await h.close();
            });
            final (removal, end) = await stored(
              h,
              store,
              () => firsts[before]!(h),
              cacheKey: 'mine',
            );
            final removing = h.cache.remove(target);
            await settle();
            if (since) {
              h.respond(
                200,
                body: 'three',
                headers: {'cache-control': 'max-age=600'},
              );
              await h.get(
                headers: _a,
                policy: CachePolicy.reload,
                cacheKey: 'mine',
              );
              await settle();
            }
            end();
            await removing;
            await removal;
            await h.cache.flush();
            h.respond(200, body: 'of B');
            expect(
              (await h.get(headers: _b, cacheKey: 'mine')).body,
              since ? 'three' : 'of B',
            );
            expect(h.errors, isEmpty);
          },
        );
      }
    }
  }

  // The clock of the device can be set between any two of these.
  for (final (what, target) in [('key', 'mine'), ('URL', uri as Object)]) {
    test('remove of a $what while removeWhere ends leaves a response stored '
        'since the call, also when the clock was set back', () async {
      final store = HeldStore();
      final h = Harness(store: store);
      addTearDown(() async {
        store.releaseAll();
        await h.close();
      });
      final (removal, end) = await stored(
        h,
        store,
        () => firsts['removeWhere']!(h),
        cacheKey: 'mine',
      );
      h.clock.advance(const Duration(minutes: 1));
      final removing = h.cache.remove(target);
      await settle();
      h.clock.advance(const Duration(hours: -1));
      h.respond(200, body: 'of B', headers: {'cache-control': 'max-age=600'});
      await h.get(headers: _b, policy: CachePolicy.reload, cacheKey: 'mine');
      await settle();
      end();
      expect(await removing, 0);
      await removal;
      await h.cache.flush();
      h.respond(200, body: 'of the server');
      expect((await h.get(headers: _b, cacheKey: 'mine')).body, 'of B');
      expect(h.errors, isEmpty);
    });

    test(
      'remove of a $what while removeWhere ends leaves no response that '
      'another cache, whose clock is ahead, stored before the call',
      () async {
        final store = HeldStore();
        final h = Harness(store: store);
        final other = Harness(store: store);
        addTearDown(() async {
          store.releaseAll();
          await h.close();
          await other.close();
        });
        other.clock.advance(const Duration(hours: 1));
        h.respond(200, body: 'one', headers: {'cache-control': 'max-age=600'});
        await h.get(headers: _a, cacheKey: 'mine');
        await h.cache.flush();
        final removed = store.removed = Completer<void>();
        final removal = firsts['removeWhere']!(h);
        await settle();
        other.respond(
          200,
          body: 'two',
          headers: {'cache-control': 'max-age=600'},
        );
        await other.get(headers: _a, cacheKey: 'mine');
        await other.cache.flush();
        expect(await store.inner.entries(), hasLength(1));
        final removing = h.cache.remove(target);
        await settle();
        removed.complete();
        expect(await removing, 1);
        await removal;
        expect(await store.inner.entries(), isEmpty);
        h.respond(200, body: 'of B');
        expect((await h.get(headers: _b, cacheKey: 'mine')).body, 'of B');
        expect(h.errors, isEmpty);
      },
    );
  }

  test('a response stored meanwhile that cannot be read goes at a sign-out '
      'all the same', () async {
    final store = HeldStore();
    final h = Harness(store: store);
    addTearDown(() async {
      store.releaseAll();
      await h.close();
    });
    final (removal, end) = await stored(
      h,
      store,
      () => h.cache.removeWhere((_) => true),
    );
    final signOut = h.cache.clearAuthorized();
    await settle();
    store.failGets = true;
    end();
    await signOut;
    await removal;
    store.failGets = false;
    expect(await store.inner.entries(), isEmpty);
  });

  test('a response stored meanwhile that cannot be read when a sign-out lists '
      'it goes all the same', () async {
    final store = HeldStore();
    final h = Harness(store: store);
    addTearDown(() async {
      store.releaseAll();
      await h.close();
    });
    final (removal, end) = await stored(
      h,
      store,
      () => h.cache.removeWhere((_) => true),
    );
    store.failGets = true;
    final signOut = h.cache.clearAuthorized();
    await settle();
    store.failGets = false;
    end();
    expect(await signOut, 1);
    await removal;
    expect(await store.inner.entries(), isEmpty);
  });

  test('a sign-out does not count a response that it could not read and that '
      'another removal removed meanwhile', () async {
    final store = HeldStore();
    final h = Harness(store: store);
    addTearDown(() async {
      store.releaseAll();
      await h.close();
    });
    h.respond(200, headers: {'cache-control': 'max-age=600'});
    await h.get(headers: _a);
    await h.cache.flush();
    // The store lists it until it is taken away.
    final removing = store.removing = Completer<void>();
    final removal = h.cache.removeWhere((_) => true);
    await settle();
    store.failGets = true;
    final signOut = h.cache.clearAuthorized();
    await settle();
    store.failGets = false;
    removing.complete();
    expect(await removal, 1);
    expect(await signOut, 0);
    expect(store.removeCalls, hasLength(1));
    expect(await store.inner.entries(), isEmpty);
  });

  test('a response stored meanwhile goes at a removeWhere for a sign-out that '
      'cannot read it again', () async {
    final store = HeldStore();
    final h = Harness(store: store);
    addTearDown(() async {
      store.releaseAll();
      await h.close();
    });
    final (removal, end) = await stored(
      h,
      store,
      () => h.cache.removeWhere((_) => true),
    );
    // It reads the response, asks the test, and reads it again.
    final signOut = h.cache.removeWhere((entry) {
      store.failGets = true;
      return entry.authorized;
    }, forSignOut: true);
    await settle();
    expect(store.failGets, isTrue);
    store.failGets = false;
    end();
    expect(await signOut, 1);
    await removal;
    expect(await store.inner.entries(), isEmpty);
  });

  // Of a response that the caller of the second removal may have seen.
  for (final MapEntry(key: how, value: second)
      in <String, Future<Object?> Function(Harness h)>{
        'remove of a URL': (h) => h.cache.remove(uri),
        'removeWhere': (h) => h.cache.removeWhere((_) => true),
      }.entries) {
    test('$how while removeWhere ends leaves no response stored '
        'meanwhile', () async {
      final store = HeldStore();
      final h = Harness(store: store);
      addTearDown(() async {
        store.releaseAll();
        await h.close();
      });
      final (removal, end) = await stored(
        h,
        store,
        () => h.cache.removeWhere((_) => true),
      );
      final removing = second(h);
      await settle();
      end();
      expect(await removing, 1);
      expect(await removal, 1);
      expect(await store.inner.entries(), isEmpty);
      expect(store.removeCalls, hasLength(2));
    });
  }

  for (final MapEntry(key: how, value: second)
      in <String, Future<Object?> Function(Harness h)>{
        'remove': (h) => h.cache.remove('me'),
        'remove of the URL': (h) => h.cache.remove(uri),
      }.entries) {
    for (final (what, store) in [
      ('a response', _storeResponse),
      ('a response from another URL', _storeFromElsewhere),
      ('what put stored', _storePut),
    ]) {
      test('$how while removeWhere ends leaves $what under the key that both '
          'list, once it was called', () async {
        final held = HeldStore();
        final h = Harness(store: held);
        addTearDown(() async {
          held.releaseAll();
          await h.close();
        });
        h.respond(200, body: 'one', headers: {'cache-control': 'max-age=600'});
        await h.get(cacheKey: 'me');
        await h.cache.flush();
        // The store lists it until it is taken away, and answers later.
        final removing = held.removing = Completer<void>();
        final removed = held.removed = Completer<void>();
        final first = h.cache.removeWhere((_) => true);
        await settle();
        final removal = second(h);
        await settle();
        removing.complete();
        await settle();
        expect(await held.inner.entries(), isEmpty);
        await store(h);
        await settle();
        expect(await held.inner.entries(), hasLength(1));
        removed.complete();
        expect(await first, 1);
        expect(await removal, 0);
        expect(await held.inner.entries(), hasLength(1));
      });
    }

    test('$how while removeWhere ends leaves a response that was stored after '
        'it was called', () async {
      final store = HeldStore();
      final h = Harness(store: store);
      addTearDown(() async {
        store.releaseAll();
        await h.close();
      });
      final (removal, end) = await stored(
        h,
        store,
        () => h.cache.removeWhere((_) => true),
        cacheKey: 'me',
      );
      final removing = second(h);
      await settle();
      h.respond(200, body: 'new', headers: {'cache-control': 'max-age=600'});
      await h.get(policy: CachePolicy.reload, cacheKey: 'me');
      await settle();
      end();
      expect(await removing, 0);
      await removal;
      expect((await h.get(cacheKey: 'me')).body, 'new');
      expect(store.removeCalls, hasLength(1));
    });
  }

  test('removeWhere while a removal ends removes the response stored '
      'meanwhile also when it is revalidated', () async {
    final store = HeldStore();
    final h = Harness(store: store);
    addTearDown(() async {
      store.releaseAll();
      await h.close();
    });
    final (removal, end) = await stored(
      h,
      store,
      () => h.cache.removeWhere((_) => true),
    );
    final removing = h.cache.removeWhere((_) => true);
    await settle();
    h.clock.advance(const Duration(minutes: 1));
    h.respond(304, body: '', headers: {'cache-control': 'max-age=900'});
    final again = await h.get(headers: _a, policy: CachePolicy.revalidate);
    expect(again.body, 'two');
    await settle();
    final now = (await store.inner.entries()).single;
    expect(now.headers['cache-control'], 'max-age=900');
    end();
    expect(await removing, 1);
    await removal;
    expect(await store.inner.entries(), isEmpty);
  });

  test('an eviction while a removal ends leaves the response stored '
      'meanwhile', () async {
    final store = HeldStore(maxUnusedAge: const Duration(days: 1));
    final h = Harness(store: store);
    addTearDown(() async {
      store.releaseAll();
      await h.close();
    });
    final (removal, end) = await stored(
      h,
      store,
      () => h.cache.removeWhere((_) => true),
    );
    h.clock.advance(const Duration(days: 2));
    final trim = h.cache.trim();
    await settle();
    end();
    await trim;
    await removal;
    expect(store.removeCalls, hasLength(1));
  });

  test('a sign-out leaves the response stored meanwhile when another cache '
      'stored one of a request without authorization in its place', () async {
    final store = HeldStore();
    final h = Harness(store: store);
    // As another tab does.
    final other = Harness(store: store);
    addTearDown(() async {
      store.releaseAll();
      await h.close();
      await other.close();
    });
    final (removal, end) = await stored(
      h,
      store,
      () => h.cache.removeWhere((_) => true),
    );
    final id = (await store.inner.entries()).single.id;
    final signOut = h.cache.clearAuthorized();
    await settle();
    other.respond(200, headers: {'cache-control': 'max-age=600'});
    await other.get(policy: CachePolicy.reload);
    await other.cache.flush();
    final now = (await store.inner.entries()).single;
    expect((now.id, now.authorized), (id, false));
    end();
    expect(await signOut, 0);
    await removal;
    expect((await store.inner.entries()).single.authorized, isFalse);
  });

  // Of two caches on one store, as in two tabs.
  for (final MapEntry(key: how, value: second)
      in <String, Future<Object?> Function(Harness h)>{
        for (final MapEntry(:key, :value) in seconds.entries) key: value.$1,
        'removeWhere': (h) => h.cache.removeWhere((_) => true),
        'a clear that the store fails': (h) {
          (h.cache.store as HeldStore).beforeClearing = () async =>
              throw StateError('The database refuses.');
          return expectLater(h.cache.clear(), throwsStateError);
        },
        'a sign-out in another tab': (h) {
          final done = h.cache.updates.firstWhere(
            (change) => change.key == null,
          );
          (h.cache.store as HeldStore).elsewhere.add(
            CacheClearScope.authorized,
          );
          return done;
        },
      }.entries) {
    test('$how while removeWhere ends removes a response that another cache '
        'stored before it was called', () async {
      final store = HeldStore();
      final h = Harness(store: store);
      final other = Harness(store: store);
      addTearDown(() async {
        store.releaseAll();
        await h.close();
        await other.close();
      });
      h.respond(200, body: 'one', headers: {'cache-control': 'max-age=600'});
      await h.get(headers: _a, cacheKey: 'me');
      await h.cache.flush();
      final removed = store.removed = Completer<void>();
      final first = h.cache.removeWhere((_) => true);
      await settle();
      other.respond(200, headers: {'cache-control': 'max-age=600'});
      await other.get(headers: _a, cacheKey: 'me');
      await other.cache.flush();
      expect(await store.inner.entries(), hasLength(1));
      final removal = second(h);
      await settle();
      removed.complete();
      await first;
      await removal;
      expect(await store.inner.entries(), isEmpty);
    });
  }

  for (final from in ['the call', 'the end of the other removal']) {
    test('a sign-out while removeWhere ends removes the response stored '
        'meanwhile also when the store does not answer reads from $from '
        'on', () async {
      final store = HeldStore();
      final h = Harness(store: store);
      addTearDown(() async {
        store.afterGet = null;
        store.releaseAll();
        await h.close();
      });
      final (first, end) = await stored(
        h,
        store,
        () => h.cache.removeWhere((_) => true),
        cacheKey: 'me',
      );
      Future<void> never() => Completer<void>().future;
      if (from == 'the call') store.afterGet = never;
      final signOut = h.cache.clearAuthorized();
      await settle();
      store.afterGet = never;
      end();
      await first;
      await signOut.timeout(const Duration(seconds: 10));
      expect(await store.inner.entries(), isEmpty);
      expect(h.errors, [
        isA<NetCacheStoreException>().having(
          (e) => e.cause,
          'cause',
          isA<TimeoutException>(),
        ),
      ]);
      h.respond(200, body: 'of B');
      store.afterGet = null;
      expect((await h.get(headers: _b, cacheKey: 'me')).body, 'of B');
    });
  }

  test(
    'a sign-out waits once for a store that does not answer reads',
    () async {
      final store = HeldStore();
      final h = Harness(store: store);
      addTearDown(() async {
        store.afterGet = null;
        store.releaseAll();
        await h.close();
      });
      final paths = [for (var i = 0; i < 6; i++) '$url/$i'];
      for (final path in paths) {
        h.respond(200, headers: {'cache-control': 'max-age=600'}, path: path);
        await h.get(path: path, headers: _a);
      }
      await h.cache.flush();
      final removing = store.removing = Completer<void>();
      final others = [
        for (final path in paths) h.cache.remove(Uri.parse(path)),
      ];
      await settle();
      final signOut = h.cache.clearAuthorized();
      await settle();
      store.afterGet = () => Completer<void>().future;
      final watch = Stopwatch()..start();
      removing.complete();
      await Future.wait(others);
      await signOut;
      expect(watch.elapsed, lessThan(const Duration(seconds: 9)));
      expect(store.removeCalls, hasLength(greaterThan(paths.length)));
      expect(await store.inner.entries(), isEmpty);
      expect(h.errors, isNotEmpty);
    },
  );

  for (final forSignOut in [false, true]) {
    test('what the test of removeWhere throws for a response stored meanwhile '
        'goes to the caller (forSignOut: $forSignOut)', () async {
      final store = HeldStore();
      final h = Harness(store: store);
      addTearDown(() async {
        store.releaseAll();
        await h.close();
      });
      final (removal, end) = await stored(
        h,
        store,
        () => h.cache.removeWhere((_) => true),
      );
      var throws = false;
      final removing = h.cache.removeWhere(
        (_) => throws ? throw const FormatException('of the test') : true,
        forSignOut: forSignOut,
      );
      final thrown = expectLater(removing, throwsFormatException);
      await settle();
      throws = true;
      end();
      await thrown;
      expect(await removal, 1);
      expect(h.errors, isEmpty);
      // Left in the store, and after a sign-out not returned.
      expect(await store.inner.entries(), hasLength(1));
      expect(await h.cache.entries(), hasLength(forSignOut ? 0 : 1));
      throws = false;
      await h.cache.flush();
      expect(await store.inner.entries(), hasLength(forSignOut ? 0 : 1));
    });
  }

  /// Has [removing] called for the response of [_a] under a key, while
  /// another removal of it ends, and [other] store one of a request without
  /// authorization in its place meanwhile.
  Future<void> replaced(
    Harness h,
    Harness other,
    HeldStore store,
    Future<Object?> Function() removing, {
    void Function()? before,
  }) async {
    final (removal, end) = await stored(
      h,
      store,
      () => h.cache.removeWhere((_) => true),
      cacheKey: 'me',
    );
    final second = removing();
    await settle();
    other.respond(200, headers: {'cache-control': 'max-age=600'});
    await other.get(cacheKey: 'me', policy: CachePolicy.reload);
    await other.cache.flush();
    before?.call();
    end();
    await removal;
    await second;
  }

  for (final MapEntry(key: how, value: removing)
      in <String, Future<Object?> Function(Harness h)>{
        'clearAuthorized': (h) => h.cache.clearAuthorized(),
        'removeWhere': (h) => h.cache.removeWhere((e) => e.authorized),
      }.entries) {
    test('$how removes any response stored meanwhile when the store cannot '
        'read it, and onError is told', () async {
      final store = HeldStore();
      final h = Harness(store: store);
      final other = Harness(store: store);
      addTearDown(() async {
        store
          ..failGets = false
          ..releaseAll();
        await h.close();
        await other.close();
      });
      await replaced(h, other, store, () => removing(h));
      expect(await store.inner.entries(), hasLength(1));
      expect(h.errors, isEmpty);
      await store.inner.clear();
      await replaced(
        h,
        other,
        store,
        () => removing(h),
        before: () => store.failGets = true,
      );
      expect(await store.inner.entries(), isEmpty);
      expect(h.errors, [isA<NetCacheStoreException>()]);
    });
  }

  test('a store that did not answer a read in time is asked again once it '
      'did', () async {
    final store = HeldStore();
    final h = Harness(store: store);
    final other = Harness(store: store);
    addTearDown(() async {
      store
        ..afterGet = null
        ..releaseAll();
      await h.close();
      await other.close();
    });
    final answer = Completer<void>();
    await replaced(
      h,
      other,
      store,
      h.cache.clearAuthorized,
      before: () => store.afterGet = () => answer.future,
    );
    expect(await store.inner.entries(), isEmpty);
    expect(h.errors, hasLength(1));
    store.afterGet = null;
    answer.complete();
    await settle();
    await replaced(h, other, store, h.cache.clearAuthorized);
    expect(await store.inner.entries(), hasLength(1));
    expect(h.errors, hasLength(1));
  });

  test('a read that is not answered is not told once the cache '
      'closed', () async {
    final store = HeldStore();
    final h = Harness(store: store);
    addTearDown(store.releaseAll);
    final (removal, end) = await stored(
      h,
      store,
      () => h.cache.removeWhere((_) => true),
    );
    final second = h.cache.removeWhere((_) => true);
    await settle();
    final closed = h.close();
    // The close waits as long as the read, and ends first.
    await Future<void>.delayed(const Duration(seconds: 1));
    store.afterGet = () => Completer<void>().future;
    end();
    await removal;
    await closed;
    await second;
    expect(h.errors, isEmpty);
  });

  test('a flush that tries the removal of a sign-out again leaves what another '
      'cache stored since', () async {
    final store = HeldStore();
    final h = Harness(store: store);
    final other = Harness(store: store);
    addTearDown(() async {
      store.releaseAll();
      await h.close();
      await other.close();
    });
    for (final each in [h, other]) {
      each.respond(200, headers: {'cache-control': 'max-age=600'});
    }
    await h.get(cacheKey: 'k1');
    await h.get(headers: _a, cacheKey: 'k2');
    await h.get(cacheKey: 'k3');
    await h.cache.flush();
    final ids = {for (final e in await store.inner.entries()) e.key: e.id};
    // It lists the three, and waits at the first and at the last.
    final first = store.removeGates[ids['k1']!] = Completer<void>();
    final third = store.removeGates[ids['k3']!] = Completer<void>();
    final removal = h.cache.remove(uri);
    await settle();
    expect(store.removeCalls, [ids['k1']]);
    store.failRemovals = true;
    await h.cache.clearAuthorized();
    store.failRemovals = false;
    expect(h.cache.debugLeftovers, 1);
    // It comes to the second one, which the store takes away.
    final taken = store.removed = Completer<void>();
    first.complete();
    await settle();
    final second = store.removed = Completer<void>();
    taken.complete();
    await settle();
    expect(store.removeCalls.last, ids['k2']);
    expect(await store.inner.get(ids['k2']!), isNull);
    await other.get(headers: _b, cacheKey: 'k2');
    await other.cache.flush();
    final flush = h.cache.flush();
    await settle();
    second.complete();
    await flush;
    third.complete();
    await removal;
    expect((await store.inner.entries()).map((e) => e.key), ['k2']);
  });

  test('a response that another removal removed is not removed again, nor '
      'counted', () async {
    final store = HeldStore();
    final h = Harness(store: store);
    addTearDown(() async {
      store.releaseAll();
      await h.close();
    });
    h.respond(200, headers: {'cache-control': 'max-age=600'});
    await h.get(headers: _a);
    await h.cache.flush();
    // The store lists it until the removal ends.
    final removing = store.removing = Completer<void>();
    final removal = h.cache.remove(uri);
    await settle();
    final signOut = h.cache.clearAuthorized();
    await settle();
    removing.complete();
    expect(await removal, 1);
    expect(await signOut, 0);
    expect(store.removeCalls, hasLength(1));
  });

  test('a sign-out waits for a removal that starts while it reads what was '
      'stored meanwhile', () async {
    final store = HeldStore();
    final h = Harness(store: store);
    addTearDown(() async {
      store.releaseAll();
      await h.close();
    });
    final (removal, end) = await stored(
      h,
      store,
      () => h.cache.removeWhere((_) => true),
    );
    final signOut = h.cache.clearAuthorized();
    await settle();
    final read = Completer<void>();
    store.afterGet = () => read.future;
    end();
    await settle();
    final ending = store.removed = Completer<void>();
    final third = h.cache.remove(uri);
    await settle();
    expect(store.removeCalls, hasLength(2));
    read.complete();
    await settle();
    ending.complete();
    expect(await signOut, 0);
    expect(await third, 1);
    await removal;
    expect(store.removeCalls, hasLength(2));
    expect(await h.cache.entries(), isEmpty);
  });

  test('a sign-out that cannot read what was stored meanwhile waits for a '
      'removal that starts while it reads', () async {
    final store = HeldStore();
    final h = Harness(store: store);
    addTearDown(() async {
      store.releaseAll();
      await h.close();
    });
    final (removal, end) = await stored(
      h,
      store,
      () => h.cache.removeWhere((_) => true),
    );
    final signOut = h.cache.clearAuthorized();
    await settle();
    final read = Completer<void>();
    store.afterGet = () async {
      await read.future;
      throw StateError('The database refuses.');
    };
    end();
    await settle();
    final ending = store.removed = Completer<void>();
    final third = h.cache.remove(uri);
    await settle();
    expect(store.removeCalls, hasLength(2));
    read.complete();
    await settle();
    expect(store.removeCalls, hasLength(2));
    ending.complete();
    await Future.wait([removal, signOut, third]);
    expect(await store.inner.entries(), isEmpty);
  });

  test('a sign-out removes what a removal that starts while it reads takes '
      'away and puts back', () async {
    final store = HeldStore();
    final h = Harness(store: store);
    addTearDown(() async {
      store.releaseAll();
      await h.close();
    });
    final (removal, end) = await stored(
      h,
      store,
      () => h.cache.removeWhere((_) => true),
    );
    final signOut = h.cache.clearAuthorized();
    await settle();
    final reading = store.getting[store.gets] = Completer<void>();
    end();
    await settle();
    final refused = store.refused = Completer<void>();
    final third = h.cache.remove(uri);
    await settle();
    expect(await store.inner.entries(), isEmpty);
    reading.complete();
    await settle();
    refused.complete();
    // Whichever of them takes it.
    expect(await signOut + await third, 1);
    await removal;
    expect(await store.inner.entries(), isEmpty);
  });

  test('a removal for a sign-out that waits for another removal when the '
      'store closes does not ask it for more', () async {
    final store = HeldStore();
    final h = Harness(store: store);
    addTearDown(store.releaseAll);
    final (removal, end) = await stored(
      h,
      store,
      () => h.cache.removeWhere((_) => true),
    );
    final signOut = h.cache.removeWhere((_) => true, forSignOut: true);
    await settle();
    // It does not wait longer than its limit.
    await h.close();
    final gets = store.gets;
    end();
    await signOut;
    await removal;
    expect(store.gets, gets);
    expect(store.removeCalls, hasLength(1));
  });

  test('a close does not wait longer for a sign-out that reads what another '
      'removal was at', () async {
    final store = HeldStore();
    final h = Harness(store: store);
    addTearDown(store.releaseAll);
    final (removal, end) = await stored(
      h,
      store,
      () => h.cache.removeWhere((_) => true),
    );
    final signOut = h.cache.clearAuthorized();
    await settle();
    // The store does not answer.
    final gets = store.gets;
    store.getting[gets] = Completer<void>();
    end();
    await removal;
    await settle();
    expect(store.gets, gets + 1);
    await h.close().timeout(const Duration(seconds: 20));
    await signOut;
    expect(store.removeCalls, hasLength(2));
    expect(store.events.last, 'close');
  });
}

Future<void> _storeResponse(Harness h) async {
  h.respond(200, body: 'new', headers: {'cache-control': 'max-age=600'});
  await h.get(policy: CachePolicy.reload, cacheKey: 'me');
}

Future<void> _storeFromElsewhere(Harness h) async {
  const path = '$url/elsewhere';
  h.respond(
    200,
    body: 'new',
    headers: {'cache-control': 'max-age=600'},
    path: path,
  );
  await h.get(path: path, policy: CachePolicy.reload, cacheKey: 'me');
}

Future<void> _storePut(Harness h) =>
    h.cache.put('me', [1, 2], url: uri, freshFor: const Duration(days: 1));
