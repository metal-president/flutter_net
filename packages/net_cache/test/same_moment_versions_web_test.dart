// Two responses for one URL that arrived at the same moment (see
// same_moment_versions_test.dart), in an IndexedDbStore: what a request
// that started before a sign-out does with the one of the user who signed
// out does not reach the other; and a 304 for a response read before a
// 304 of an authorized request marked it does not take the mark off. And a
// response that a 304 confirms is returned with headers of its own.
@TestOn('browser')
library;

import 'dart:async';
import 'dart:js_interop';

import 'package:net_cache/net_cache.dart';
import 'package:net_cache/web.dart';
import 'package:test/test.dart';
import 'package:web/web.dart' as web;

import 'same_moment_versions.dart';

var _counter = 0;

void main() {
  late String name;

  setUp(() {
    name =
        'net_cache_same_moment_${DateTime.now().microsecondsSinceEpoch}_'
        '${_counter++}';
  });
  tearDown(() => _deleteDatabase(name));

  IndexedDbStore store() =>
      IndexedDbStore(name: name, maxBytes: 1 << 20, flushDelay: Duration.zero);

  test('after a sign-out, a request that holds the other version does not '
      'take the 304 of a revalidation that started before it, of a '
      'response of the user who signed out', () async {
    final world = SameMoment(store());
    addTearDown(world.cache.close);
    final cache = world.cache;
    await world.read(user: 'a');
    final before = world.holdNextRevalidation();
    // It returns nothing of the store after the sign-out.
    final first = expectLater(
      world.body(cache.send(world.request())),
      throwsA(isA<NetCacheCancelledException>()),
    );
    await before.arrived;
    await cache.clearAuthorized();
    await world.read(policy: CachePolicy.reload);
    final next = cache.send(world.request());
    await pumpEventQueue();
    before.release();
    await first;
    final (:user, :bytes) = await world.body(next);
    expect(user, isNull);
    expect(bytes, world.bytes);
    expect(world.revalidations, 2);
    expect(world.downloads, 2);
  });

  for (final cacheControl in ['max-age=600', 'no-cache']) {
    test('a read of the response of the user who signed out that ends '
        'after the call does not stand for the response stored after it, '
        'in the memory in front of the store (responses with '
        '$cacheControl)', () async {
      // The cache keeps up to 8 bodies of that size in memory.
      final world = SameMoment(
        store(),
        memoryMaxBytes: 8 * 29,
        cacheControl: cacheControl,
      );
      addTearDown(world.cache.close);
      final cache = world.cache;
      expect(world.bytes, hasLength(29));
      await world.read(user: 'a');
      await world.readOthers();
      // Started before the sign-out; its body is read after it.
      final first = await cache.send(world.request());
      expect(first.headers['x-user'], 'a');
      await cache.clearAuthorized();
      await world.read(policy: CachePolicy.reload);
      await first.stream.drain<void>();
      final (:user, :bytes) = await world.body(cache.send(world.request()));
      expect(user, isNull);
      expect(bytes, world.bytes);
    });
  }

  test('a 304 for a response without credentials, read before a 304 of '
      'an authorized request marked it, does not take the mark off: the '
      'sign-out removes it', () async {
    final world = SameMoment(store(), userIn304: true);
    addTearDown(world.cache.close);
    await expectMarkKept(world);
  });

  for (final user in [null, 'a']) {
    for (final other in ['b', if (user != null) null]) {
      for (final signsOut in [false, true]) {
        test(
          'a response ${user == null ? 'without credentials' : 'of a user'} '
          'whose 304 comes once one ${other == null ? 'without' : 'of b'} '
          'took its place '
          '${signsOut ? 'after a sign-out is not returned' : 'is returned with '
                    'its own headers'}',
          () async {
            final world = SameMoment(
              store(),
              memoryMaxBytes: 8 * 29,
              cacheControl: 'max-age=0',
            );
            addTearDown(world.cache.close);
            await expectOwnHeaders(
              world,
              user: user,
              other: other,
              signsOut: signsOut,
              // An IndexedDbStore has all headers of an entry in memory: the
              // 304 reads none.
              confirm: (revalidation, read) async {
                await read();
                revalidation.release();
              },
            );
          },
        );
      }
    }
  }
}

Future<void> _deleteDatabase(String name) {
  final completer = Completer<void>();
  final request = web.window.indexedDB.deleteDatabase(name);
  request
    ..onsuccess = (web.Event _) {
      completer.complete();
    }.toJS
    ..onerror = (web.Event _) {
      completer.complete();
    }.toJS
    ..onblocked = (web.Event _) {
      completer.complete();
    }.toJS;
  return completer.future;
}
