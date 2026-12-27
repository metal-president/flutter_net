// Two responses for one URL that arrived at the same moment (see
// same_moment_versions_test.dart), in a DiskStore, whose entries keep
// only some headers in memory (`readHeaders` gives those of the version
// stored now): a 304 for one, or a body kept in memory once read, does
// not leave the response of the user who signed out marked as one without
// credentials, which the sign-out would leave; nor does a 304 for a
// response read before a 304 of an authorized request marked it.
@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';

import 'package:net_cache/io.dart';
import 'package:net_cache/net_cache.dart';
import 'package:test/test.dart';

import 'same_moment_versions.dart';

void main() {
  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('net_cache_same_moment');
  });
  tearDown(() => root.delete(recursive: true));

  /// Whether a response that the store marks as one without credentials
  /// tells a user.
  Future<void> expectNoUserUnmarked(NetCache cache) async {
    for (final entry in await cache.entries()) {
      if (entry.authorized) continue;
      expect((await cache.store.readHeaders(entry))?['x-user'], isNull);
    }
  }

  test('a 304 for a response without credentials does not mark an '
      'authorized response that replaced it meanwhile as one without: '
      'the sign-out removes it', () async {
    final world = SameMoment(DiskStore(root, maxBytes: 1 << 20));
    addTearDown(world.cache.close);
    final cache = world.cache;
    await world.read();
    final before = world.holdNextRevalidation();
    final first = cache.send(world.request());
    await before.arrived;
    await world.read(user: 'a', policy: CachePolicy.reload);
    before.release();
    await world.body(first);
    await cache.flush();
    await expectNoUserUnmarked(cache);
    await cache.clearAuthorized();
    // Revalidated, a response that the sign-out left would be returned.
    final (:user, :bytes) = await world.body(cache.send(world.request()));
    expect(user, isNull);
    expect(bytes, world.bytes);
  });

  test('nor when the version stored now is another one without '
      'credentials, stored after the sign-out', () async {
    final store = _HeldHeaders(DiskStore(root, maxBytes: 1 << 20));
    final world = SameMoment(store);
    addTearDown(world.cache.close);
    final cache = world.cache;
    await world.read();
    final before = world.holdNextRevalidation();
    final first = cache.send(world.request());
    await before.arrived;
    await world.read(user: 'a', policy: CachePolicy.reload);
    // The 304 reads the headers of the response of a.
    final read = store.holdNextRead();
    before.release();
    await read.arrived;
    await cache.clearAuthorized();
    await world.read(policy: CachePolicy.reload);
    read.release();
    await world.body(first);
    await cache.flush();
    await expectNoUserUnmarked(cache);
    expect((await world.body(cache.send(world.request()))).user, isNull);
  });

  for (final (name, memoryMaxBytes, storage) in [
    ('', 0, AuthorizedStorage.store),
    (', with bodies in memory', 1 << 16, AuthorizedStorage.store),
    (
      ', with authorized responses in memory only',
      0,
      AuthorizedStorage.memoryOnly,
    ),
  ]) {
    test('a 304 for a response without credentials, read before a 304 of '
        'an authorized request marked it, does not take the mark off, nor '
        'leave the headers of that 304 to the next user$name', () async {
      final world = SameMoment(
        DiskStore(root, maxBytes: 1 << 20),
        memoryMaxBytes: memoryMaxBytes,
        storeAuthorizedResponses: storage,
        userIn304: true,
      );
      addTearDown(world.cache.close);
      await expectMarkKept(world);
      await world.cache.flush();
      await expectNoUserUnmarked(world.cache);
    });
  }

  for (final cacheControl in ['max-age=600', 'no-cache']) {
    test('a read of the response of the user who signed out that ends '
        'after the call leaves nothing of it in memory for the response '
        'stored after it (responses with $cacheControl)', () async {
      // The cache keeps up to 8 bodies of that size in memory.
      var world = SameMoment(
        DiskStore(root, maxBytes: 1 << 20),
        memoryMaxBytes: 8 * 29,
        cacheControl: cacheControl,
      );
      var cache = world.cache;
      addTearDown(cache.close);
      expect(world.bytes, hasLength(29));
      await world.read(user: 'a');
      await world.readOthers();
      // Started before the sign-out; its body is read after it.
      final first = await cache.send(world.request());
      expect(first.headers['x-user'], 'a');
      await cache.clearAuthorized();
      await world.read(policy: CachePolicy.reload);
      await first.stream.drain<void>();
      expect((await world.body(cache.send(world.request()))).user, isNull);
      await cache.flush();
      await expectNoUserUnmarked(cache);
      await cache.close();
      // Nor in the files, for the next start.
      world = SameMoment(DiskStore(root, maxBytes: 1 << 20));
      cache = world.cache;
      addTearDown(cache.close);
      expect((await world.body(cache.send(world.request()))).user, isNull);
    });
  }
}

/// A read of the headers that [_HeldHeaders] holds until [release].
final class _HeldRead {
  final _arrived = Completer<void>();
  final _released = Completer<void>();

  /// Completes when the headers were read.
  Future<void> get arrived => _arrived.future;

  void release() => _released.complete();
}

/// A [DiskStore] whose next `readHeaders` waits, once it read them, for
/// the test.
final class _HeldHeaders extends CacheStore {
  _HeldHeaders(this.inner);

  final DiskStore inner;
  _HeldRead? _held;

  _HeldRead holdNextRead() => _held = _HeldRead();

  @override
  Future<Map<String, String>?> readHeaders(CacheEntry entry) async {
    final headers = await inner.readHeaders(entry);
    final held = _held;
    if (held != null) {
      _held = null;
      held._arrived.complete();
      await held._released.future;
    }
    return headers;
  }

  @override
  int get maxBytes => inner.maxBytes;

  @override
  int? get maxEntries => inner.maxEntries;

  @override
  Duration? get maxUnusedAge => inner.maxUnusedAge;

  @override
  Future<List<CacheEntry>> variants(String key) => inner.variants(key);

  @override
  Future<CacheEntry?> get(String id) => inner.get(id);

  @override
  Future<List<CacheEntry>> entries() => inner.entries();

  @override
  Future<List<String>> findIds(bool Function(EntrySummary entry) test) =>
      inner.findIds(test);

  @override
  Future<StoredResponse?> openRead(CacheEntry entry) => inner.openRead(entry);

  @override
  Future<CacheWriter> openWrite(CacheEntry entry) => inner.openWrite(entry);

  @override
  Future<void> update(CacheEntry entry) => inner.update(entry);

  @override
  Future<void> touch(String id, DateTime time) => inner.touch(id, time);

  @override
  Future<void> remove(String id) => inner.remove(id);

  @override
  Future<void> clear() => inner.clear();

  @override
  Future<void> beforeClear(CacheClearScope scope) => inner.beforeClear(scope);

  @override
  Future<void> clearsDone() => inner.clearsDone();

  @override
  Future<int> totalBytes() => inner.totalBytes();

  @override
  Future<void> flush() => inner.flush();

  @override
  Future<void> close() => inner.close();
}
