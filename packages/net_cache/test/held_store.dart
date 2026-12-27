import 'dart:async';

import 'package:net_cache/net_cache.dart';
import 'package:net_cache/src/staged_writer.dart';

/// A [MemoryStore] whose writers wait where the test holds them, and that
/// keeps partial bodies (their metadata only), for tests of what the cache
/// does while a body is opened, written, committed, kept or discarded.
final class HeldStore extends CacheStore {
  final inner = MemoryStore(maxBytes: 64 << 20);

  /// The writers opened, in order.
  final writers = <HeldWriter>[];

  /// The calls of [openWrite], also those that wait for [opening].
  var opens = 0;

  /// When set, [openWrite] waits for it.
  Completer<void>? opening;

  /// What the writers wait for, by their place in [writers]: before the
  /// cache takes its write lock ([finishing], [preparing]), under it
  /// ([committing], [keeping]), and when they are aborted ([aborting]).
  final finishing = <int, Completer<void>>{};
  final preparing = <int, Completer<void>>{};
  final committing = <int, Completer<void>>{};
  final keeping = <int, Completer<void>>{};
  final aborting = <int, Completer<void>>{};

  /// The partial bodies kept, by key.
  final partials = <String, CacheEntry>{};

  /// When set, [remove] waits for it before it removes.
  Completer<void>? removing;

  /// What [remove] of an id waits for before it removes, by id.
  final removeGates = <String, Completer<void>>{};

  /// The ids that [remove] was called with, in order (also those that
  /// wait).
  final removeCalls = <String>[];

  /// Whether the writers fail the next bytes they are given.
  var failWrites = false;

  /// Whether the writers fail their commit.
  var failCommits = false;

  /// What changed the store as a whole, in order: `remove <id>`, `clear`
  /// and `close`.
  final events = <String>[];

  /// The writers that had not ended (committed, kept or aborted) when the
  /// store was closed: what a `DiskStore` would still have a temporary
  /// file of.
  List<HeldWriter>? openAtClose;

  /// Lets every writer go on.
  void releaseAll() {
    final opening = this.opening;
    if (opening != null && !opening.isCompleted) opening.complete();
    final removing = this.removing;
    if (removing != null && !removing.isCompleted) removing.complete();
    for (final gate in removeGates.values) {
      if (!gate.isCompleted) gate.complete();
    }
    for (final gates in [finishing, preparing, committing, keeping, aborting]) {
      for (final gate in gates.values) {
        if (!gate.isCompleted) gate.complete();
      }
    }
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
  Future<StoredResponse?> openRead(CacheEntry entry) => inner.openRead(entry);

  @override
  Future<CacheWriter> openWrite(CacheEntry entry) async {
    opens++;
    await opening?.future;
    final inner = await this.inner.openWrite(entry);
    final writer = HeldWriter(this, writers.length, entry, inner);
    writers.add(writer);
    return writer;
  }

  @override
  Future<void> update(CacheEntry entry) => inner.update(entry);

  @override
  Future<void> touch(String id, DateTime time) => inner.touch(id, time);

  @override
  Future<void> remove(String id) async {
    removeCalls.add(id);
    await removing?.future;
    await removeGates[id]?.future;
    await inner.remove(id);
    events.add('remove $id');
  }

  @override
  Future<void> clear() async {
    partials.clear();
    await inner.clear();
    events.add('clear');
  }

  @override
  Future<int> totalBytes() => inner.totalBytes();

  @override
  Future<void> flush() => inner.flush();

  @override
  Future<void> close() async {
    openAtClose = [
      for (final writer in writers)
        if (!writer.committed && !writer.kept && !writer.aborted) writer,
    ];
    await inner.close();
    events.add('close');
  }

  @override
  bool get keepsPartialBodies => true;

  @override
  Future<bool> keepPartial(CacheWriter writer, CacheEntry partial) async {
    final held = writer as HeldWriter;
    await keeping[held.index]?.future;
    partials[partial.key] = partial;
    held.kept = true;
    return true;
  }

  @override
  Future<CacheEntry?> partialBody(String key) async => partials[key];

  @override
  Future<List<CacheEntry>> partialBodies() async => partials.values.toList();

  @override
  Future<void> removePartial(String key) async => partials.remove(key);
}

/// A writer of a [HeldStore].
final class HeldWriter implements StagedCacheWriter {
  HeldWriter(this.store, this.index, this.entry, this.inner);

  final HeldStore store;

  /// Its place in [HeldStore.writers].
  final int index;
  final CacheEntry entry;
  final CacheWriter inner;

  /// The bytes it was given.
  var bytes = 0;

  /// Whether its files were made ready, how often its commit and its
  /// abort were asked, and how it ended.
  var prepared = false;
  var commitCalls = 0;
  var abortCalls = 0;
  var committed = false;
  var kept = false;
  var aborted = false;

  @override
  void add(List<int> chunk) {
    if (store.failWrites) throw StateError('The disk is full.');
    bytes += chunk.length;
    inner.add(chunk);
  }

  @override
  Future<void> finishWriting() async => store.finishing[index]?.future;

  @override
  Future<void> prepareCommit(CacheEntry entry) async {
    await store.preparing[index]?.future;
    prepared = true;
  }

  @override
  Future<CacheEntry> commit(CacheEntry entry) async {
    commitCalls++;
    await store.committing[index]?.future;
    if (store.failCommits) throw StateError('The disk is full.');
    final stored = await inner.commit(entry);
    committed = true;
    return stored;
  }

  @override
  Future<void> abort() async {
    abortCalls++;
    await store.aborting[index]?.future;
    await inner.abort();
    aborted = true;
  }
}
