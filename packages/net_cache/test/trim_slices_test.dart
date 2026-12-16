// While trim runs, the write lock is free between its slices: a write, a
// sign-out or a close that comes meanwhile waits for one slice, not for
// the whole trim. What they did meanwhile is not removed again, and an
// entry that a remove removes at the same moment as the trim or its
// eviction is told once.
import 'dart:async';
import 'dart:typed_data';

import 'package:net_cache/net_cache.dart';
import 'package:net_cache/src/slices.dart' show debugSliceMicroseconds;
import 'package:net_cache/testing.dart';
import 'package:test/test.dart';

void main() {
  late _SlowStore store;
  late NetCache cache;
  late DateTime time;
  late List<CacheChange> changes;
  late List<Object> errors;

  /// The cache keys of the entries put by [fill], by number.
  final keys = <int, String>{};

  Uri url(int i) => Uri.parse('https://example.com/$i');

  /// Puts [count] entries, one millisecond apart (the first is the least
  /// recently used), those in [authorized] for a request with credentials.
  Future<void> fill(int count, {Set<int> authorized = const {}}) async {
    for (var i = 0; i < count; i++) {
      time = time.add(const Duration(milliseconds: 1));
      await cache.put(
        url(i),
        Uint8List(16),
        freshFor: const Duration(days: 1),
        authorized: authorized.contains(i),
      );
    }
    keys.clear();
    for (final entry in await cache.entries()) {
      keys[int.parse(entry.url.pathSegments.last)] = entry.key;
    }
    expect(keys, hasLength(count));
  }

  /// The numbers of the entries that trim told as evicted: the changes
  /// come in later microtasks, so the tests let the event queue run once
  /// the trim ended.
  List<int> evicted() => [
    for (final change in changes)
      if (change.type == CacheChangeType.evicted)
        keys.entries.singleWhere((e) => e.value == change.key).key,
  ];

  Future<Set<int>> stored() async => {
    for (final entry in await store.inner.entries())
      if (entry.url.pathSegments.last case final last
          when int.tryParse(last) != null)
        int.parse(last),
  };

  setUp(() {
    time = DateTime.utc(2026, 1, 1);
    store = _SlowStore();
    changes = [];
    errors = [];
    cache = NetCache(
      store: store,
      client: FakeNetwork(),
      memoryMaxBytes: 0,
      logLevel: LogLevel.none,
      clock: () => time,
      onError: (error, _) => errors.add(error),
    );
    final listening = cache.updates.listen(changes.add);
    addTearDown(() async {
      store.release();
      await cache.close();
      await listening.cancel();
    });
  });

  /// Starts trim with every removal slow, and waits until it removes the
  /// first entry: it holds the write lock until that removal ends.
  Future<({Future<void> done, bool Function() ended})> startTrim() async {
    store.slow = true;
    var ended = false;
    final done = cache.trim().whenComplete(() => ended = true);
    await store.firstSlowRemove.future;
    return (done: done, ended: () => ended);
  }

  group('entries not used for maxUnusedAge', () {
    const count = 40;

    setUp(() async {
      await fill(count, authorized: {for (var i = 1; i < count; i += 2) i});
      // Every entry is past maxUnusedAge (30 days).
      time = time.add(const Duration(days: 31));
    });

    test('a put waits for one slice, and its entry stays', () async {
      final trim = await startTrim();
      await cache.put(
        'https://example.com/new',
        Uint8List(16),
        freshFor: const Duration(days: 1),
      );
      // One removal ends a slice: the put came after it, or the next one.
      expect(store.removeCalls.length, lessThanOrEqualTo(2));
      expect(trim.ended(), isFalse);
      await trim.done;
      await pumpEventQueue();
      expect(evicted(), unorderedEquals([for (var i = 0; i < count; i++) i]));
      expect(await stored(), isEmpty);
      expect((await store.inner.entries()).map((e) => e.url.path), ['/new']);
      expect(errors, isEmpty);
    });

    test('a put of an entry that trim was removing keeps its new '
        'body', () async {
      final trim = await startTrim();
      // The next entries in the order of eviction: in the candidates trim
      // took before the put.
      final replaced = [5, 6];
      for (final i in replaced) {
        await cache.put(
          url(i),
          Uint8List.fromList([1, 2, 3]),
          freshFor: const Duration(days: 1),
        );
      }
      await trim.done;
      await pumpEventQueue();
      // Told evicted: the others. The old entries of the keys put again
      // were replaced, not evicted.
      expect(
        evicted(),
        unorderedEquals([
          for (var i = 0; i < count; i++)
            if (!replaced.contains(i)) i,
        ]),
      );
      expect(await stored(), unorderedEquals(replaced));
      for (final i in replaced) {
        final response = await cache.get(url(i));
        expect(response.cacheInfo.source, CacheSource.cache);
        expect(response.bodyBytes, [1, 2, 3]);
      }
      expect(errors, isEmpty);
    });

    test('a sign-out waits for one slice, and trim does not tell what it '
        'removed', () async {
      final trim = await startTrim();
      final removed = await cache.clearAuthorized();
      // The sign-out came after the first slice, or the next one.
      expect(evicted().length, lessThanOrEqualTo(2));
      expect(trim.ended(), isFalse);
      await trim.done;
      await pumpEventQueue();
      final told = evicted();
      final authorized = {for (var i = 1; i < count; i += 2) i};
      // Each entry is removed once: by trim, or by the sign-out.
      expect(told.toSet(), hasLength(told.length));
      expect(told.length + removed, count);
      expect(
        told.where(authorized.contains).length + removed,
        authorized.length,
      );
      expect(await stored(), isEmpty);
      expect(errors, isEmpty);
    });

    test('a close waits for one slice, and trim stops', () async {
      final trim = await startTrim();
      await cache.close();
      expect(store.removeCalls.length, lessThanOrEqualTo(2));
      await trim.done;
      expect(store.afterClose, isEmpty);
      expect(errors, isEmpty);
    });

    test('a remove of the entry that trim is removing tells it '
        'once', () async {
      final id = (await store.inner.entries())
          .singleWhere((e) => e.url == url(2))
          .id;
      final hold = store.hold(id);
      store.slow = true;
      final trim = cache.trim();
      await hold.reached.future;
      // Trim removes entry 2 now; the app removes it too.
      final removing = cache.remove(url(2));
      await pumpEventQueue();
      hold.gate.complete();
      final removed = await removing;
      await trim;
      await pumpEventQueue();
      final told = evicted().where((i) => i == 2).length;
      expect(removed + told, 1);
      expect(await stored(), isEmpty);
      expect(errors, isEmpty);
    });
  });

  test('trim does not tell an entry that a remove removed after trim '
      'listed it', () async {
    await fill(10);
    time = time.add(const Duration(days: 31));
    // The whole trim in one slice: it goes on with the entries it listed
    // once the remove ended.
    debugSliceMicroseconds = 1 << 30;
    addTearDown(() => debugSliceMicroseconds = 500);
    final id = (await store.inner.entries())
        .singleWhere((e) => e.url == url(0))
        .id;
    final hold = store.hold(id);
    final trim = cache.trim();
    await hold.reached.future;
    // Trim listed every entry and removes entry 0 now; the app removes
    // entry 1, to the end.
    expect(await cache.remove(url(1)), 1);
    hold.gate.complete();
    await trim;
    await pumpEventQueue();
    expect(evicted(), unorderedEquals([0, for (var i = 2; i < 10; i++) i]));
    expect(await stored(), isEmpty);
    expect(errors, isEmpty);
  });

  group('over the limit of entries', () {
    const count = 40;
    // Down to 90% of the limit: 27.
    const limit = 30;
    // The most recently used entries are those of the user signing out.
    final authorized = {for (var i = 30; i < count; i++) i};

    setUp(() async {
      await fill(count, authorized: authorized);
      store.entriesLimit = limit;
    });

    test('trim removes no more than the limit needs after a sign-out '
        'meanwhile', () async {
      final trim = await startTrim();
      final removed = await cache.clearAuthorized();
      expect(removed, authorized.length);
      expect(trim.ended(), isFalse);
      await trim.done;
      await pumpEventQueue();
      // 40 - 10 removed by the sign-out = 30: trim removed down to 27, the
      // least recently used first.
      expect(evicted(), unorderedEquals([0, 1, 2]));
      expect(await stored(), {for (var i = 3; i < 30; i++) i});
      expect(errors, isEmpty);
    });

    test('a put waits for one slice, and its entry stays', () async {
      final trim = await startTrim();
      // The put comes after the first slice, and leaves the eviction to
      // the trim.
      await cache.put(
        'https://example.com/new',
        Uint8List(16),
        freshFor: const Duration(days: 1),
      );
      expect(store.removeCalls.length, lessThanOrEqualTo(2));
      expect(trim.ended(), isFalse);
      await trim.done;
      await pumpEventQueue();
      // 41 entries down to 27: the 14 least recently used, each once.
      final told = evicted();
      expect(told, unorderedEquals([for (var i = 0; i < 14; i++) i]));
      expect(store.removeCalls, hasLength(14));
      expect(
        (await store.inner.entries()).map((e) => e.url.path),
        contains('/new'),
      );
      expect(await store.inner.entryCount(), 27);
      expect(errors, isEmpty);
    });

    test('a put during the eviction keeps its entry, also one past its '
        'eviction time at once', () async {
      final trim = await startTrim();
      await cache.put(
        'https://example.com/new',
        Uint8List(16),
        freshFor: Duration.zero,
      );
      await trim.done;
      await pumpEventQueue();
      expect(evicted(), unorderedEquals([for (var i = 0; i < 14; i++) i]));
      expect(
        (await store.inner.entries()).map((e) => e.url.path),
        contains('/new'),
      );
      expect(await store.inner.entryCount(), 27);
      expect(errors, isEmpty);
    });

    test('a remove of the entry that eviction is removing tells it '
        'once', () async {
      final id = (await store.inner.entries())
          .singleWhere((e) => e.url == url(2))
          .id;
      final hold = store.hold(id);
      store.slow = true;
      final trim = cache.trim();
      await hold.reached.future;
      final removing = cache.remove(url(2));
      await pumpEventQueue();
      hold.gate.complete();
      final removed = await removing;
      await trim;
      await pumpEventQueue();
      final told = evicted().where((i) => i == 2).length;
      expect(removed + told, 1);
      // Down to 27 either way.
      expect(await store.inner.entryCount(), 27);
      expect(errors, isEmpty);
    });

    test('eviction does not tell an entry that a remove removed after it '
        'listed it', () async {
      // The whole eviction in one slice: it goes on with the entries it
      // listed once the remove ended.
      debugSliceMicroseconds = 1 << 30;
      addTearDown(() => debugSliceMicroseconds = 500);
      final id = (await store.inner.entries())
          .singleWhere((e) => e.url == url(0))
          .id;
      final hold = store.hold(id);
      final trim = cache.trim();
      await hold.reached.future;
      expect(await cache.remove(url(1)), 1);
      hold.gate.complete();
      await trim;
      await pumpEventQueue();
      // 39 entries down to 27: 0 and 2 to 12 by the eviction.
      expect(evicted(), unorderedEquals([0, for (var i = 2; i < 13; i++) i]));
      expect(await store.inner.entryCount(), 27);
      expect(errors, isEmpty);
    });

    test('a close waits for one slice, and trim stops', () async {
      final trim = await startTrim();
      await cache.close();
      expect(store.removeCalls.length, lessThanOrEqualTo(2));
      await trim.done;
      await pumpEventQueue();
      expect(store.afterClose, isEmpty);
      expect(errors, isEmpty);
    });
  });
}

/// A [MemoryStore] whose removals take a few milliseconds when [slow] is
/// set (each one ends a slice of trim's work), that removes an id only
/// once the test lets it ([hold]), and whose limit of entries the test
/// sets once it filled it.
final class _SlowStore extends CacheStore {
  final inner = MemoryStore(maxBytes: 1 << 30);

  /// The limit of entries that the cache sees: none while the test fills
  /// the store.
  int? entriesLimit;

  /// Whether each removal takes 2 ms.
  var slow = false;

  /// Completes at the first removal while [slow].
  final firstSlowRemove = Completer<void>();

  /// The ids that remove was called with, in order (also those that wait).
  final removeCalls = <String>[];

  final _holds = <String, ({Completer<void> gate, Completer<void> reached})>{};

  /// What the removals of [id] wait for, and what completes when the first
  /// one comes.
  ({Completer<void> gate, Completer<void> reached}) hold(String id) =>
      _holds[id] = (gate: Completer<void>(), reached: Completer<void>());

  var _closed = false;

  /// The calls made after [close].
  final afterClose = <String>[];

  void release() {
    for (final hold in _holds.values) {
      if (!hold.gate.isCompleted) hold.gate.complete();
    }
  }

  void _note(String call) {
    if (_closed) afterClose.add(call);
  }

  @override
  int get maxBytes => inner.maxBytes;

  @override
  int? get maxEntries => entriesLimit;

  @override
  Duration? get maxUnusedAge => inner.maxUnusedAge;

  @override
  bool get keepsEvictionOrder => inner.keepsEvictionOrder;

  @override
  Future<List<EvictionCandidate>> evictionCandidates({
    required int count,
    required DateTime now,
    Set<String> skip = const {},
  }) {
    _note('evictionCandidates');
    return inner.evictionCandidates(count: count, now: now, skip: skip);
  }

  @override
  Future<int> entryCount() {
    _note('entryCount');
    return inner.entryCount();
  }

  @override
  Future<List<CacheEntry>> variants(String key) {
    _note('variants');
    return inner.variants(key);
  }

  @override
  Future<CacheEntry?> get(String id) {
    _note('get');
    return inner.get(id);
  }

  @override
  Future<List<CacheEntry>> entries() {
    _note('entries');
    return inner.entries();
  }

  @override
  Future<List<String>> findIds(bool Function(EntrySummary entry) test) {
    _note('findIds');
    return inner.findIds(test);
  }

  @override
  Future<StoredResponse?> openRead(CacheEntry entry) {
    _note('openRead');
    return inner.openRead(entry);
  }

  @override
  Future<CacheWriter> openWrite(CacheEntry entry) {
    _note('openWrite');
    return inner.openWrite(entry);
  }

  @override
  Future<void> update(CacheEntry entry) {
    _note('update');
    return inner.update(entry);
  }

  @override
  Future<void> touch(String id, DateTime time) {
    _note('touch');
    return inner.touch(id, time);
  }

  @override
  Future<void> remove(String id) async {
    _note('remove');
    removeCalls.add(id);
    if (_holds[id] case final hold?) {
      if (!hold.reached.isCompleted) hold.reached.complete();
      await hold.gate.future;
    }
    if (slow) {
      if (!firstSlowRemove.isCompleted) firstSlowRemove.complete();
      await Future<void>.delayed(const Duration(milliseconds: 2));
    }
    await inner.remove(id);
  }

  @override
  Future<void> clear() {
    _note('clear');
    return inner.clear();
  }

  @override
  Future<int> totalBytes() {
    _note('totalBytes');
    return inner.totalBytes();
  }

  @override
  Future<void> flush() {
    _note('flush');
    return inner.flush();
  }

  @override
  Future<void> close() async {
    _closed = true;
    await inner.close();
  }
}
