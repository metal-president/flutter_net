import 'dart:async';
import 'dart:math';

import 'cache_entry.dart';
import 'memory_store.dart';
import 'store.dart';

/// A store that keeps the entries of authorized requests in memory and the
/// others in [main], for `AuthorizedStorage.memoryOnly`.
///
/// An id lives in one of the two stores: a write to one removes it from the
/// other. The memory part holds at most [memoryBytes]; entries are removed
/// in the order of [CacheStore.evictionCandidates] (by the time of `clock`),
/// and [onEvicted] is called for each.
final class SplitStore extends CacheStore {
  /// Creates a split store over [main].
  SplitStore(
    this.main, {
    required this.onEvicted,
    int memoryBytes = 32 * 1024 * 1024,
    DateTime Function()? clock,
  }) : memoryBytes = min(memoryBytes, main.maxBytes),
       _clock = clock ?? DateTime.now;

  /// The store for responses to requests without `Authorization`.
  final CacheStore main;

  /// The most bytes kept in memory.
  final int memoryBytes;

  /// Called for each entry removed from memory to stay within
  /// [memoryBytes].
  final void Function(CacheEntry entry) onEvicted;

  final MemoryStore _memory = MemoryStore(maxUnusedAge: null);
  final DateTime Function() _clock;

  @override
  int get maxBytes => main.maxBytes;

  @override
  int? get maxEntries => main.maxEntries;

  @override
  Duration? get maxUnusedAge => main.maxUnusedAge;

  Future<CacheStore> _holder(String id) async =>
      await _memory.get(id) != null ? _memory : main;

  @override
  Future<List<CacheEntry>> variants(String key) async {
    final inMemory = await _memory.variants(key);
    final ids = {for (final e in inMemory) e.id};
    return [
      ...inMemory,
      for (final e in await main.variants(key))
        if (!ids.contains(e.id)) e,
    ];
  }

  @override
  Future<CacheEntry?> get(String id) async =>
      await _memory.get(id) ?? await main.get(id);

  @override
  Future<List<CacheEntry>> entries() async {
    final inMemory = await _memory.entries();
    final ids = {for (final e in inMemory) e.id};
    return [
      ...inMemory,
      for (final e in await main.entries())
        if (!ids.contains(e.id)) e,
    ];
  }

  @override
  Future<List<String>> findIds(bool Function(EntrySummary entry) test) async {
    final inMemory = await _memory.findIds(test);
    final ids = inMemory.toSet();
    return [
      ...inMemory,
      for (final id in await main.findIds(test))
        if (!ids.contains(id)) id,
    ];
  }

  @override
  Future<StoredResponse?> openRead(CacheEntry entry) async =>
      (await _holder(entry.id)).openRead(entry);

  @override
  Future<StoredResponse?> openReadRange(
    CacheEntry entry,
    int start,
    int end,
  ) async => (await _holder(entry.id)).openReadRange(entry, start, end);

  @override
  Future<Map<String, String>?> readHeaders(CacheEntry entry) async =>
      (await _holder(entry.id)).readHeaders(entry);

  @override
  Future<CacheWriter> openWrite(CacheEntry entry) async {
    if (entry.authorized) {
      return _SplitWriter(await _memory.openWrite(entry), () async {
        await main.remove(entry.id);
        await _fitMemory(keep: entry.id);
      });
    }
    return _SplitWriter(
      await main.openWrite(entry),
      () => _memory.remove(entry.id),
    );
  }

  // Partial bodies are kept by [main] only, never for authorized requests.

  @override
  bool get keepsPartialBodies => main.keepsPartialBodies;

  @override
  Future<bool> keepPartial(CacheWriter writer, CacheEntry partial) =>
      writer is _SplitWriter && !partial.authorized
      ? main.keepPartial(writer._writer, partial)
      : super.keepPartial(writer, partial);

  @override
  Future<CacheEntry?> partialBody(String key) => main.partialBody(key);

  @override
  Future<List<CacheEntry>> partialBodies() => main.partialBodies();

  @override
  Future<Stream<List<int>>?> openReadPartial(CacheEntry partial) =>
      main.openReadPartial(partial);

  @override
  Future<CacheWriter> openWriteAfterPartial(
    CacheEntry entry,
    CacheEntry partial,
  ) async => _SplitWriter(
    await main.openWriteAfterPartial(entry, partial),
    () => _memory.remove(entry.id),
  );

  @override
  Future<void> removePartial(String key) => main.removePartial(key);

  Future<void> _fitMemory({required String keep}) async {
    var total = await _memory.totalBytes();
    // Least recently used first; the new entry last, so it goes only if it
    // alone is too large.
    final skip = {keep};
    while (total > memoryBytes) {
      final batch = await _memory.evictionCandidates(
        count: 32,
        now: _clock(),
        skip: skip,
      );
      if (batch.isEmpty) break;
      for (final entry in batch) {
        if (total <= memoryBytes) return;
        await _memory.remove(entry.id);
        skip.add(entry.id);
        total -= entry.size;
        onEvicted(entry);
      }
    }
    if (total > memoryBytes) {
      final kept = await _memory.get(keep);
      if (kept != null) {
        await _memory.remove(keep);
        onEvicted(kept);
      }
    }
  }

  @override
  Future<void> update(CacheEntry entry) async =>
      (await _holder(entry.id)).update(entry);

  @override
  Future<void> touch(String id, DateTime time) async =>
      (await _holder(id)).touch(id, time);

  @override
  Future<void> remove(String id) async {
    await _memory.remove(id);
    await main.remove(id);
  }

  @override
  Future<void> clear() async {
    await _memory.clear();
    await main.clear();
  }

  @override
  bool get keepsEvictionOrder => main.keepsEvictionOrder;

  /// Merges the candidates of the memory part and of [main].
  @override
  Future<List<EvictionCandidate>> evictionCandidates({
    required int count,
    required DateTime now,
    Set<String> skip = const {},
  }) async {
    final inMemory = await _memory.evictionCandidates(
      count: count,
      now: now,
      skip: skip,
    );
    // An id is in one part only.
    final onDisk = await main.evictionCandidates(
      count: count,
      now: now,
      skip: skip,
    );
    return ([...inMemory, ...onDisk]
          ..sort((a, b) => CacheStore.compareEviction(a, b, now)))
        .take(count)
        .toList();
  }

  @override
  Future<int> totalBytes() async =>
      await _memory.totalBytes() + await main.totalBytes();

  @override
  Future<int> entryCount() async =>
      await _memory.entryCount() + await main.entryCount();

  @override
  Future<void> flush() => main.flush();

  @override
  Future<void> close() async {
    await _memory.close();
    await main.close();
  }
}

final class _SplitWriter implements CacheWriter {
  _SplitWriter(this._writer, this._afterCommit);

  final CacheWriter _writer;
  final Future<void> Function() _afterCommit;

  @override
  void add(List<int> chunk) => _writer.add(chunk);

  @override
  Future<CacheEntry> commit(CacheEntry entry) async {
    final committed = await _writer.commit(entry);
    await _afterCommit();
    return committed;
  }

  @override
  Future<void> abort() => _writer.abort();
}
