import 'dart:async';

import 'package:net_cache/net_cache.dart';
import 'package:net_cache/src/staged_writer.dart';

/// A [MemoryStore] whose writers wait where the test holds them, and that
/// keeps partial bodies (their metadata only), for tests of what the cache
/// does while a body is opened, written, committed, kept or discarded.
final class HeldStore extends CacheStore {
  HeldStore({int maxBytes = 64 << 20, Duration? maxUnusedAge})
    : inner = MemoryStore(maxBytes: maxBytes, maxUnusedAge: maxUnusedAge);

  final MemoryStore inner;

  /// The writers opened, in order.
  final writers = <HeldWriter>[];

  /// The calls of [openWrite], also those that wait for [opening].
  var opens = 0;

  /// When set, [openWrite] waits for it.
  Completer<void>? opening;

  /// What the writers wait for, by their place in [writers]: before the
  /// cache takes its write lock ([finishing], [preparing]), under it
  /// ([committing], [keeping]), also once the body is stored ([storing]), and
  /// when they are aborted ([aborting]).
  final finishing = <int, Completer<void>>{};
  final preparing = <int, Completer<void>>{};
  final committing = <int, Completer<void>>{};
  final storing = <int, Completer<void>>{};
  final keeping = <int, Completer<void>>{};
  final aborting = <int, Completer<void>>{};

  /// The partial bodies kept, by key.
  final partials = <String, CacheEntry>{};

  /// What [get] waits for once it has read.
  Future<void> Function()? afterGet;

  /// What [variants] waits for once it has read.
  Future<void> Function()? afterFind;

  /// What the next [get] of an id waits for once it has read, by id.
  final getGates = <String, Completer<void>>{};

  /// What [clear] waits for before it removes.
  Future<void> Function()? beforeClearing;

  /// The calls of [get].
  var gets = 0;

  /// What the calls of [get] wait for before they read, by their number
  /// (from 0).
  final getting = <int, Completer<void>>{};

  /// The entries that [update] was given.
  final updates = <CacheEntry>[];

  /// The calls of [openRead].
  var reads = 0;

  /// The calls of [variants].
  var finds = 0;

  /// What the calls of [variants] wait for before they read, by their
  /// number (from 0).
  final finding = <int, Completer<void>>{};

  /// What the calls of [openRead] wait for before they read, by their
  /// number (from 0).
  final reading = <int, Completer<void>>{};

  /// When set, [remove] waits for it before it removes.
  Completer<void>? removing;

  /// When set, the next [remove] waits for it once it has removed the
  /// entry, before it returns (as a store does that waits for a
  /// transaction, or for the deletes of its files).
  Completer<void>? removed;

  /// When set, the next [remove] takes the entry away, waits for it, puts
  /// the entry back (unless another one is stored in its place), and fails
  /// (as a store does whose database refuses the removal).
  Completer<void>? refused;

  /// What [remove] of an id waits for before it removes, by id.
  final removeGates = <String, Completer<void>>{};

  /// The ids that [remove] was called with, in order (also those that
  /// wait).
  final removeCalls = <String>[];

  /// Whether the writers fail the next bytes they are given.
  var failWrites = false;

  /// Whether the writers fail their commit.
  var failCommits = false;

  /// Whether [remove] and [clear] fail.
  var failRemovals = false;

  /// Whether [get] fails.
  var failGets = false;

  /// What [clearedElsewhere] tells.
  final elsewhere = StreamController<CacheClearScope>.broadcast();

  /// What changed the store as a whole, in order: `remove <id>`, `clear`
  /// and `close`.
  final events = <String>[];

  /// Whether [close] does nothing.
  var staysOpen = false;

  /// The writers that had not ended (committed, kept or aborted) when the
  /// store was closed: what a `DiskStore` would still have a temporary
  /// file of.
  List<HeldWriter>? openAtClose;

  /// Lets every writer go on.
  void releaseAll() {
    final opening = this.opening;
    if (opening != null && !opening.isCompleted) opening.complete();
    final refused = this.refused;
    if (refused != null && !refused.isCompleted) refused.complete();
    final removing = this.removing;
    if (removing != null && !removing.isCompleted) removing.complete();
    final removed = this.removed;
    if (removed != null && !removed.isCompleted) removed.complete();
    for (final gate in [...removeGates.values, ...getGates.values]) {
      if (!gate.isCompleted) gate.complete();
    }
    for (final gates in [
      finishing,
      preparing,
      committing,
      storing,
      keeping,
      aborting,
      getting,
      finding,
      reading,
    ]) {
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
  Future<List<CacheEntry>> variants(String key) async {
    await finding[finds++]?.future;
    final found = await inner.variants(key);
    await afterFind?.call();
    return found;
  }

  @override
  Future<CacheEntry?> get(String id) async {
    await getting[gets++]?.future;
    if (failGets) throw StateError('The database refuses.');
    final entry = await inner.get(id);
    await afterGet?.call();
    await getGates.remove(id)?.future;
    return entry;
  }

  @override
  Future<List<CacheEntry>> entries() => inner.entries();

  @override
  Future<StoredResponse?> openRead(CacheEntry entry) async {
    await reading[reads++]?.future;
    return inner.openRead(entry);
  }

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
  Future<void> update(CacheEntry entry) {
    updates.add(entry);
    return inner.update(entry);
  }

  @override
  Future<void> touch(String id, DateTime time) => inner.touch(id, time);

  @override
  Future<void> remove(String id) async {
    removeCalls.add(id);
    await removing?.future;
    await removeGates[id]?.future;
    if (failRemovals) throw StateError('The database refuses.');
    final removed = this.removed;
    final refused = this.refused;
    this.removed = null;
    this.refused = null;
    if (refused != null) return _refuse(id, refused);
    await inner.remove(id);
    events.add('remove $id');
    await removed?.future;
  }

  Future<void> _refuse(String id, Completer<void> refused) async {
    final entry = (await inner.get(id))!;
    final stored = (await inner.openRead(entry))!;
    final body = [await for (final chunk in stored.body) ...chunk];
    await inner.remove(id);
    await refused.future;
    if (await inner.get(id) == null) {
      final writer = await inner.openWrite(entry);
      writer.add(body);
      await writer.commit(entry);
    }
    throw StateError('The database refuses.');
  }

  @override
  Future<void> clear() async {
    if (failRemovals) throw StateError('The database refuses.');
    await beforeClearing?.call();
    partials.clear();
    await inner.clear();
    events.add('clear');
  }

  @override
  Stream<CacheClearScope> get clearedElsewhere => elsewhere.stream;

  @override
  Future<int> totalBytes() => inner.totalBytes();

  @override
  Future<void> flush() => inner.flush();

  @override
  Future<void> close() async {
    if (staysOpen) return;
    openAtClose = [
      for (final writer in writers)
        if (!writer.committed && !writer.kept && !writer.aborted) writer,
    ];
    await inner.close();
    await elsewhere.close();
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
    await store.storing[index]?.future;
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
