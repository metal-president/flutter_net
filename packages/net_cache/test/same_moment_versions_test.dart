// Two responses for one URL that arrived at the same moment (to the
// millisecond) with the same body, one of an authorized request and one
// of a request without credentials, or those of two users, are two
// versions: what a request that started before a sign-out does with the
// one of the user who signed out does not reach the other. Also the times
// of storing that tell them apart, and a 304 for a response read before a
// 304 of an authorized request marked it, which no same moment needs.
import 'package:http/http.dart' as http;
import 'package:net_cache/net_cache.dart';
import 'package:net_cache/src/memory_front.dart';
import 'package:net_cache/testing.dart';
import 'package:test/test.dart';

import 'same_moment_versions.dart';

void main() {
  late SameMoment world;

  group('a request that holds the other version', () {
    setUp(() => world = SameMoment(MemoryStore(maxBytes: 1 << 20)));
    tearDown(() => world.cache.close());

    test(
      'after a sign-out, does not take the 304 of a revalidation that '
      'started before it, of a response of the user who signed out',
      () async {
        final cache = world.cache;
        await world.read(user: 'a');
        // A request without credentials revalidates the response of a. It
        // returns nothing of the store after the sign-out.
        final before = world.holdNextRevalidation();
        final first = expectLater(
          world.body(cache.send(world.request())),
          throwsA(isA<NetCacheCancelledException>()),
        );
        await before.arrived;
        await cache.clearAuthorized();
        // A response without credentials, at the same moment, with the
        // same body.
        await world.read(policy: CachePolicy.reload);
        final next = cache.send(world.request());
        await pumpEventQueue();
        before.release();
        await first;
        final (:user, :bytes) = await world.body(next);
        expect(user, isNull);
        expect(bytes, world.bytes);
        // Its own.
        expect(world.revalidations, 2);
        expect(world.downloads, 2);
      },
    );

    test('nor when it is a response of the next user', () async {
      final cache = world.cache;
      await world.read(user: 'a');
      final before = world.holdNextRevalidation();
      // Made before the sign-out, it does not get that response.
      final first = expectLater(
        world.body(cache.send(world.request())),
        throwsA(isA<NetCacheCancelledException>()),
      );
      await before.arrived;
      await cache.clearAuthorized();
      await world.read(user: 'b', policy: CachePolicy.reload);
      final next = cache.send(world.request());
      await pumpEventQueue();
      before.release();
      await first;
      expect((await world.body(next)).user, 'b');
      expect(world.revalidations, 2);
    });
  });

  test('a request that holds the same version still shares the '
      'revalidation of one that started before it, without a sign-out '
      'between them', () async {
    world = SameMoment(MemoryStore(maxBytes: 1 << 20));
    addTearDown(world.cache.close);
    final cache = world.cache;
    await world.read();
    final before = world.holdNextRevalidation();
    final first = cache.send(world.request());
    await before.arrived;
    final next = cache.send(world.request());
    await pumpEventQueue();
    before.release();
    expect((await world.body(first)).user, isNull);
    expect((await world.body(next)).user, isNull);
    expect(world.revalidations, 1);
  });

  test('a 304 for a response without credentials, read before a 304 of '
      'an authorized request marked it, does not take the mark off: the '
      'sign-out removes it', () async {
    world = SameMoment(MemoryStore(maxBytes: 1 << 20), userIn304: true);
    addTearDown(world.cache.close);
    await expectMarkKept(world);
  });

  test('the responses that a cache stores at the same moment get times '
      'of storing a millisecond apart, in whole milliseconds', () async {
    final clock = FakeClock(DateTime.utc(2026, 12, 15, 12, 0, 0, 5, 500));
    final network = FakeNetwork();
    for (final path in ['/1', '/2']) {
      network.on(
        Uri.https('example.com', path),
        (_) => FakeResponse.ok([1], headers: {'cache-control': 'max-age=60'}),
      );
    }
    final cache = NetCache(
      store: MemoryStore(maxBytes: 1 << 20),
      client: network,
      clock: clock.now,
    );
    addTearDown(cache.close);
    Future<DateTime> stored(String path) async {
      final got = await cache.send(
        http.Request('GET', Uri.https('example.com', path)),
      );
      await got.stream.drain<void>();
      await cache.flush();
      return got.cacheInfo.storedAt!;
    }

    final moment = DateTime.utc(2026, 12, 15, 12, 0, 0, 5);
    expect(await stored('/1'), moment);
    expect(await stored('/2'), moment.add(const Duration(milliseconds: 1)));
    await cache.put(Uri.https('example.com', '/3'), [
      1,
    ], freshFor: const Duration(minutes: 1));
    final put = (await cache.entries()).singleWhere(
      (entry) => entry.key.endsWith('/3'),
    );
    expect(put.storedAt, moment.add(const Duration(milliseconds: 2)));
    expect(put.storedAt.isUtc, isTrue);
    // The time of a response that arrives later, as it arrived.
    clock.advance(const Duration(milliseconds: 10));
    await cache.remove(Uri.https('example.com', '/1'));
    expect(await stored('/1'), moment.add(const Duration(milliseconds: 10)));
  });

  // The layer that a NetCache puts in front of a store other than a
  // MemoryStore (a DiskStore, an IndexedDbStore; see the DiskStore
  // counterpart).
  for (final by in ['a request', 'put']) {
    test('a body that a store keeps in memory once read stands for the '
        'version read only: a read of the response of the user who signed '
        'out that ends after the call does not stand for the response '
        'stored after it (by $by)', () async {
      // Room for 8 bodies of that size.
      final front = MemoryFrontStore(
        MemoryStore(maxBytes: 1 << 20),
        memoryMaxBytes: 8 * 29,
      );
      world = SameMoment(front, cacheControl: 'max-age=600');
      addTearDown(world.cache.close);
      final cache = world.cache;
      expect(world.bytes, hasLength(29));
      await world.read(user: 'a');
      await world.readOthers();
      // Started before the sign-out; its body is read after it.
      final first = await cache.send(world.request());
      expect(first.headers['x-user'], 'a');
      await cache.clearAuthorized();
      if (by == 'put') {
        await cache.put(
          world.request().url,
          world.bytes,
          freshFor: const Duration(minutes: 10),
        );
      } else {
        await world.read(policy: CachePolicy.reload);
      }
      await first.stream.drain<void>();
      final (:user, :bytes) = await world.body(cache.send(world.request()));
      expect(user, isNull);
      expect(bytes, world.bytes);
    });
  }
}
