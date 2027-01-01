import 'dart:async';

import 'package:meta/meta.dart';

import 'byte_range.dart';
import 'cache_entry.dart';
import 'cache_info.dart';
import 'errors.dart';
import 'slices.dart';

/// Where a `NetCache` keeps responses: their metadata ([CacheEntry]) and
/// bodies.
///
/// A store also carries the retention limits: how many bytes and entries it
/// may hold, and how long an unused entry is kept. Freshness (how long a
/// response may be used without asking the server) is decided by the cache,
/// not by the store.
///
/// The cache calls a store from one isolate, but may run several calls at
/// the same time. Methods may throw; the cache reports the error and carries
/// on without the store for that request. Use the conformance checks in
/// `package:net_cache/testing.dart` to test an implementation.
///
/// To write a store, extend this class (rather than implementing it): new
/// methods come with a default implementation, so a store keeps working
/// when later versions add them. Override the default implementations
/// that the store can do faster.
abstract class CacheStore {
  /// Creates a store.
  const CacheStore();

  /// The most bytes of bodies the store may hold. The cache removes the
  /// least recently used entries to stay at or below it, and does not store
  /// a response larger than it.
  int get maxBytes;

  /// The most entries the store may hold, or null for no limit.
  int? get maxEntries;

  /// How long an entry that is not used is kept, or null to keep it until
  /// the size limits remove it.
  Duration? get maxUnusedAge;

  /// The stored variants of [key].
  Future<List<CacheEntry>> variants(String key);

  /// The entry with [id], or null.
  Future<CacheEntry?> get(String id);

  /// All entries.
  Future<List<CacheEntry>> entries();

  /// The ids of the entries for which [test] returns true.
  ///
  /// The entries are visited a slice at a time, returning to the event loop
  /// after about a millisecond of work, so that a large store does not
  /// stop the isolate. [test] gets a summary of each entry, which a store
  /// may read without building a [CacheEntry]; it must not keep it.
  ///
  /// By default, the entries of [entries]. A store that keeps many entries
  /// out of their [CacheEntry] form (such as `DiskStore`) should override
  /// it.
  Future<List<String>> findIds(bool Function(EntrySummary entry) test) async {
    final out = <String>[];
    final summary = _EntryOf();
    final all = await entries();
    final watch = Stopwatch()..start();
    for (final entry in all) {
      if (watch.elapsedMicroseconds > 500) {
        await yieldSlice(watch);
        watch.reset();
      }
      summary.entry = entry;
      if (test(summary)) out.add(entry.id);
    }
    endSlice(watch);
    return out;
  }

  /// The body of [entry] with all its stored headers, or null when it is
  /// missing. A store that finds the body missing removes the entry.
  ///
  /// The stream of the body ends at its first error: the cache passes on
  /// what a stream sends after an error as it comes, and the stores of
  /// this package close their streams after one.
  Future<StoredResponse?> openRead(CacheEntry entry);

  /// Like [openRead], but the body holds only the bytes from [start]
  /// (inclusive) to [end] (exclusive), with `0 <= start <= end <=
  /// entry.size`. Used to answer a `Range` request from a stored body.
  ///
  /// By default, the body of [openRead] without the bytes before [start]
  /// and after [end]. A store that can seek in a body should override it.
  Future<StoredResponse?> openReadRange(
    CacheEntry entry,
    int start,
    int end,
  ) async {
    final stored = await openRead(entry);
    if (stored == null) return null;
    return StoredResponse(
      stored.headers,
      sliceBody(stored.body, start, end),
      replacedBy: stored.replacedBy,
    );
  }

  /// All stored response headers of [entry], or null when it is missing.
  /// The entries a store returns may hold only some of them (see
  /// [CacheEntry.hasAllHeaders]).
  ///
  /// By default, the headers of [openRead]; the body is not read.
  Future<Map<String, String>?> readHeaders(CacheEntry entry) async {
    final stored = await openRead(entry);
    if (stored == null) return null;
    // Releases what the body holds, such as an open file.
    await stored.body.listen(null).cancel();
    return stored.headers;
  }

  /// Starts writing a body for [entry]. The entry becomes visible only when
  /// [CacheWriter.commit] completes, and then replaces any entry with the
  /// same id.
  Future<CacheWriter> openWrite(CacheEntry entry);

  /// Replaces the metadata of the entry with the same id, keeping its body.
  /// Does nothing when there is no such entry. When [CacheEntry.hasAllHeaders]
  /// is false, the stored headers other than [CacheEntry.indexedHeaders]
  /// are kept.
  Future<void> update(CacheEntry entry);

  /// Records that the entry with [id] was used at [time]. Stores may write
  /// this lazily.
  Future<void> touch(String id, DateTime time);

  /// Removes the entry with [id] and its body.
  Future<void> remove(String id);

  /// Removes every entry and body, and every partial body.
  Future<void> clear();

  /// Called by the cache before it removes the entries of [scope]: at the
  /// start of `NetCache.clearAuthorized` ([CacheClearScope.authorized]),
  /// of `NetCache.clear` ([CacheClearScope.all]) and of a
  /// `NetCache.removeWhere` with `forSignOut` (a removal for a sign-out:
  /// [CacheClearScope.all], although it removes only what its test
  /// matches), before their calls of [findIds], [remove] or [clear], under
  /// the lock that the commits and the removals of the cache take.
  ///
  /// For a store that keeps what those calls do not reach, such as what
  /// earlier runs stored in a directory that the store could not open
  /// (see `DiskStore`): the store removes it here, or throws. The cache
  /// then goes on with the removal, and its `onError` gets a
  /// [NetCacheStoreException] with [NetCacheStoreException.incompleteClear]
  /// (the error that the store threw, when it is one already). A store
  /// that wraps another one passes the call on.
  ///
  /// Does nothing by default.
  Future<void> beforeClear(CacheClearScope scope) async {}

  /// Called by the cache once the removals that it began with
  /// [beforeClear] have ended, the cache had the store write them
  /// ([flush]), and the cache keeps nothing that it could not remove: at
  /// the end of `NetCache.clearAuthorized`, `NetCache.clear` and a
  /// `NetCache.removeWhere` with `forSignOut` (unless another one is
  /// running), and of `NetCache.flush` and `NetCache.close` (before it
  /// calls [close]; never after). It can come when nothing was
  /// removed too.
  ///
  /// For a store that marks a removal on its storage, so that the next
  /// start does it again when the app ends before the removal is written
  /// (see `DiskStore`): the store lets the mark go once what it marks is
  /// written. A store that wraps another one passes the call on. When
  /// files of those removals are left (see `DiskStore`), it can throw a
  /// [NetCacheStoreException] whose [NetCacheStoreException.incompleteClear]
  /// is set: the cache gives it to its `onError`.
  ///
  /// Does nothing by default.
  Future<void> clearsDone() async {}

  /// The removals that another store of the same storage starts, as this
  /// store learns of them: for a store whose storage other stores use at
  /// the same time (the tabs of a site share the database of an
  /// `IndexedDbStore`), a sign-out ([CacheClearScope.authorized]) or a
  /// clear ([CacheClearScope.all]) of the other store. The cache listens:
  /// it signs out as well (it stops the writes of authorized requests,
  /// forgets what it holds in memory of the scope, removes the entries of
  /// the scope that the store lists, and its `updates` receive a
  /// [CacheChangeType.cleared] change), without calling [beforeClear],
  /// [clear] or [flush] for it, and requests wait for that removal as for
  /// a sign-out of its own. A store that is told a clear forgets what it
  /// lists of the storage that the other store empties before it tells it
  /// here. A store that wraps another one passes it on.
  ///
  /// Empty by default.
  Stream<CacheClearScope> get clearedElsewhere => const Stream.empty();

  /// The bytes that the stored bodies take: the sum of their sizes, or
  /// more for a store that keeps them encoded (such as `DiskStore` with a
  /// cipher). Compared with [maxBytes].
  Future<int> totalBytes();

  /// The number of entries.
  ///
  /// By default, the length of [entries].
  Future<int> entryCount() async => (await entries()).length;

  /// Up to [count] entries in the order the cache evicts them when the
  /// store is over its limits, leaving out the ids in [skip]: first the
  /// entries whose [CacheEntry.evictFirstAfter] is not after [now] (the
  /// earliest first), then the others from the least recently used
  /// ([CacheEntry.lastAccessedAt]).
  ///
  /// By default, sorts [entries]. A store that keeps its entries in this
  /// order should override it, and [keepsEvictionOrder], so that eviction
  /// takes only what it removes. A store may return lighter objects than
  /// [CacheEntry]s.
  Future<List<EvictionCandidate>> evictionCandidates({
    required int count,
    required DateTime now,
    Set<String> skip = const {},
  }) async {
    final candidates = [
      for (final entry in await entries())
        if (!skip.contains(entry.id)) entry,
    ]..sort((a, b) => compareEviction(a, b, now));
    return candidates.take(count).toList();
  }

  /// Whether [evictionCandidates] takes the entries from an order the store
  /// keeps, so that asking for a few at a time is cheap. False by default,
  /// since the default sorts every entry for each call: the cache then asks
  /// for all it needs at once. A store that overrides [evictionCandidates]
  /// that way returns true.
  bool get keepsEvictionOrder => false;

  /// The order of [CacheStore.evictionCandidates]: negative when [a] goes
  /// before [b].
  static int compareEviction(
    EvictionCandidate a,
    EvictionCandidate b,
    DateTime now,
  ) {
    final aFirst = a.evictFirstAfter;
    final bFirst = b.evictFirstAfter;
    final aDue = aFirst != null && !aFirst.isAfter(now);
    final bDue = bFirst != null && !bFirst.isAfter(now);
    if (aDue != bDue) return aDue ? -1 : 1;
    if (aDue) {
      final byTime = aFirst.compareTo(bFirst!);
      if (byTime != 0) return byTime;
    }
    return a.lastAccessedAt.compareTo(b.lastAccessedAt);
  }

  // -------------------------------------------------------------------
  // Partial bodies of interrupted downloads: the cache of this version
  // keeps none, and only removes those that a store still holds
  // -------------------------------------------------------------------

  /// Whether the store keeps the received part of an interrupted download
  /// (a partial body), so that the cache can continue it with a `Range`
  /// request instead of downloading it again. False by default; a store
  /// that returns true implements the partial body methods below and is
  /// checked by the conformance checks.
  ///
  /// The cache of this version has no store keep one, and continues none:
  /// it calls [partialBodies] and [removePartial] to remove those that a
  /// store still holds from an earlier version. A store needs none of these
  /// methods for it.
  ///
  /// A partial body is described by a [CacheEntry] whose
  /// [CacheEntry.size] is the number of bytes received. There is at most
  /// one per cache key ([CacheEntry.key]). It is never one of [entries] or
  /// [variants], but its bytes count in [totalBytes].
  bool get keepsPartialBodies => false;

  /// Keeps what [writer] (a writer of this store) has written so far as
  /// the partial body [partial], replacing the partial body of the same
  /// key, and closes the writer. Returns whether it was kept: a store may
  /// discard it (for example while it works in memory).
  ///
  /// By default, discards it with [CacheWriter.abort]. Not called by the cache
  /// of this version (see [keepsPartialBodies]).
  Future<bool> keepPartial(CacheWriter writer, CacheEntry partial) async {
    await writer.abort();
    return false;
  }

  /// The partial body of [key], or null. Not called by the cache of this
  /// version (see [keepsPartialBodies]).
  Future<CacheEntry?> partialBody(String key) async => null;

  /// Every partial body. The cache of this version only removes them (see
  /// [keepsPartialBodies]).
  Future<List<CacheEntry>> partialBodies() async => const [];

  /// The bytes of [partial] ([CacheEntry.size] of them), or null when it is
  /// missing, or when the partial body kept for its key is another one (of
  /// another download, kept since [partial] was read). Not called by the cache
  /// of this version (see [keepsPartialBodies]).
  Future<Stream<List<int>>?> openReadPartial(CacheEntry partial) async => null;

  /// Starts writing the body of [entry] with the bytes of [partial]
  /// already in it: the bytes added to the writer follow them. [partial]
  /// is no longer a partial body after this; [CacheWriter.commit] stores
  /// the whole body, [CacheWriter.abort] discards it, and [keepPartial]
  /// keeps it as a longer partial body.
  ///
  /// [openReadPartial] of [partial] must have been called before, and may
  /// still be read while the writer writes. Throws a [StateError] when the
  /// partial body kept for its key is not [partial] any more. Not called by
  /// the cache of this version (see [keepsPartialBodies]).
  Future<CacheWriter> openWriteAfterPartial(
    CacheEntry entry,
    CacheEntry partial,
  ) => throw UnsupportedError('This store does not keep partial bodies');

  /// Removes the partial body of [key], if any: one that the store still holds
  /// from an earlier version (see [keepsPartialBodies]).
  Future<void> removePartial(String key) async {}

  /// Writes pending metadata, such as access times.
  ///
  /// A store that cannot write a removal of the cache since [beforeClear]
  /// here, so that a later run of the app may find what was removed,
  /// throws a [NetCacheStoreException] with
  /// [NetCacheStoreException.incompleteClear]: the cache gives it to its
  /// `onError` as it is, as a sign-out that is not done (see
  /// `NetCache.clearAuthorized`).
  Future<void> flush();

  /// Writes pending metadata and releases the store's resources. The store
  /// is not used after this.
  Future<void> close();
}

/// What a [CacheStore] implements to be told when the close of its cache
/// starts.
///
/// For a store that keeps a directory that another store of the same
/// isolate may open meanwhile, as a `DiskStore` does: that other store waits
/// for the close of this one instead of finding the directory held, also while
/// the cache still ends its own work. A store of your own that wraps a store
/// that is one implements it too, and passes [closeStarted] on: else the
/// other store waits only from the [CacheStore.close] of the store behind
/// it, and finds the directory held before that.
///
/// A type of its own, apart from [CacheStore], so that a store that
/// implements [CacheStore] has nothing to add for it.
abstract interface class CloseAwareStore {
  /// Called by the cache when its `NetCache.close` starts, before it ends
  /// its own work (it stops its downloads, and waits for the writes and
  /// removals in progress) and calls [CacheStore.close]: the store is
  /// closing from now on. Called once, also when the store was not used
  /// yet. What it throws goes to the `onError` of the cache, as a
  /// `NetCacheStoreException`, and the close goes on.
  void closeStarted();
}

/// What a store implements that tells the other stores of its storage of a
/// sign-out (see [CacheStore.clearedElsewhere]) without a removal of its own:
/// for a cache that has nothing to remove at a `NetCache.clearAuthorized` (one
/// with `shared`).
@internal
abstract interface class SignOutTellingStore {
  /// Tells the other stores of a sign-out ([CacheClearScope.authorized]), and
  /// does nothing else.
  Future<void> tellSignOut();
}

/// Writes one body into a [CacheStore].
abstract interface class CacheWriter {
  /// Appends [chunk] to the body. The readers of the response have the same
  /// bytes: do not change them, and copy them to keep them after the body
  /// ended.
  void add(List<int> chunk);

  /// Finishes the body and stores [entry] (with its final size and digest)
  /// in place of any entry with the same id. Returns the stored entry.
  Future<CacheEntry> commit(CacheEntry entry);

  /// Discards the body. The store is left as it was before [CacheStore.openWrite].
  Future<void> abort();
}

/// A stored body and all the response headers stored with it; see
/// [CacheStore.openRead].
final class StoredResponse {
  /// Creates a stored response.
  const StoredResponse(this.headers, this.body, {this.replacedBy});

  /// All stored response headers.
  final Map<String, String> headers;

  /// The body.
  final Stream<List<int>> body;

  /// The entry that [body] and [headers] belong to, when it is another
  /// version than the entry asked for: the entry was replaced meanwhile,
  /// for example by another tab or process sharing the store. Null
  /// otherwise.
  final CacheEntry? replacedBy;
}

/// What [CacheStore.findIds] tells about an entry.
abstract interface class EntrySummary {
  /// See [CacheEntry.id].
  String get id;

  /// See [CacheEntry.key].
  String get key;

  /// [CacheEntry.url] as text.
  String get url;

  /// See [CacheEntry.authorized].
  bool get authorized;
}

final class _EntryOf implements EntrySummary {
  late CacheEntry entry;

  @override
  String get id => entry.id;

  @override
  String get key => entry.key;

  @override
  String get url => entry.url.toString();

  @override
  bool get authorized => entry.authorized;
}
