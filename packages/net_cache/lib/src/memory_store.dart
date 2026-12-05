import 'dart:async';
import 'dart:collection';
import 'dart:typed_data';

import 'cache_entry.dart';
import 'digest.dart';
import 'store.dart';

/// A [CacheStore] that keeps everything in memory. It works on every
/// platform, including the web, and loses its contents when the process
/// ends.
final class MemoryStore extends CacheStore {
  /// Creates a memory store that holds at most [maxBytes] of bodies
  /// (32 MB by default) and, if given, at most [maxEntries] entries.
  /// Entries not used for [maxUnusedAge] are removed by `NetCache.trim`.
  MemoryStore({
    this.maxBytes = 32 * 1024 * 1024,
    this.maxEntries,
    this.maxUnusedAge = const Duration(days: 30),
  }) : assert(maxBytes >= 0, 'maxBytes must not be negative'),
       assert(
         maxEntries == null || maxEntries >= 0,
         'maxEntries must not be negative',
       );

  @override
  final int maxBytes;

  @override
  final int? maxEntries;

  @override
  final Duration? maxUnusedAge;

  final _entries = <String, _Stored>{};
  final _byKey = <String, Set<String>>{};
  int _bytes = 0;
  bool _closed = false;

  /// The least and the most recently used entries, linked in that order.
  _Stored? _head;
  _Stored? _tail;

  /// The entries with an eviction time, by that time.
  final _due = SplayTreeSet<_Stored>(_byEvictionTime);
  int _sequence = 0;

  static int _byEvictionTime(_Stored a, _Stored b) {
    final byTime = a.entry.evictFirstAfter!.compareTo(b.entry.evictFirstAfter!);
    return byTime != 0 ? byTime : a.sequence.compareTo(b.sequence);
  }

  void _checkOpen() {
    if (_closed) throw StateError('The MemoryStore is closed.');
  }

  @override
  Future<List<CacheEntry>> variants(String key) async {
    _checkOpen();
    return [
      for (final id in _byKey[key] ?? const <String>{}) _entries[id]!.entry,
    ];
  }

  @override
  Future<CacheEntry?> get(String id) async {
    _checkOpen();
    return _entries[id]?.entry;
  }

  @override
  Future<List<CacheEntry>> entries() async {
    _checkOpen();
    return [for (final stored in _entries.values) stored.entry];
  }

  @override
  Future<StoredResponse?> openRead(CacheEntry entry) async {
    _checkOpen();
    final stored = _entries[entry.id];
    if (stored == null) return null;
    return StoredResponse(
      stored.entry.headers,
      Stream<List<int>>.value(stored.body),
      replacedBy: _replacement(entry, stored.entry),
    );
  }

  /// [current], stored with the id of [entry], when it is another version
  /// (stored again since [entry] was read).
  static CacheEntry? _replacement(CacheEntry entry, CacheEntry current) =>
      // To the millisecond, like the other stores.
      current.storedAt.millisecondsSinceEpoch ==
              entry.storedAt.millisecondsSinceEpoch &&
          current.size == entry.size &&
          current.digest == entry.digest
      ? null
      : current;

  @override
  Future<StoredResponse?> openReadRange(
    CacheEntry entry,
    int start,
    int end,
  ) async {
    _checkOpen();
    final stored = _entries[entry.id];
    if (stored == null) return null;
    // The body may have been replaced since [entry] was read.
    final body = stored.body;
    final to = end < body.length ? end : body.length;
    final from = start < to ? start : to;
    return StoredResponse(
      stored.entry.headers,
      Stream<List<int>>.value(Uint8List.sublistView(body, from, to)),
      replacedBy: _replacement(entry, stored.entry),
    );
  }

  @override
  Future<Map<String, String>?> readHeaders(CacheEntry entry) async {
    _checkOpen();
    return _entries[entry.id]?.entry.headers;
  }

  @override
  Future<CacheWriter> openWrite(CacheEntry entry) async {
    _checkOpen();
    return _MemoryWriter(this);
  }

  @override
  Future<void> update(CacheEntry entry) async {
    _checkOpen();
    checkEntryDigest(entry);
    final stored = _entries[entry.id];
    if (stored == null) return;
    final headers = entry.hasAllHeaders
        ? entry.headers
        : {
            for (final MapEntry(:key, :value) in stored.entry.headers.entries)
              if (!CacheEntry.indexedHeaders.contains(key)) key: value,
            ...entry.headers,
          };
    _put(
      entry.copyWith(size: stored.body.length, headers: headers),
      stored.body,
    );
  }

  @override
  Future<void> touch(String id, DateTime time) async {
    _checkOpen();
    final stored = _entries[id];
    if (stored == null) return;
    _unlink(stored);
    stored.entry = stored.entry.copyWith(lastAccessedAt: time);
    _link(stored);
  }

  @override
  bool get keepsEvictionOrder => true;

  /// Takes the entries from the order the store keeps (see
  /// [CacheStore.evictionCandidates]), without sorting.
  @override
  Future<List<CacheEntry>> evictionCandidates({
    required int count,
    required DateTime now,
    Set<String> skip = const {},
  }) async {
    _checkOpen();
    final out = <CacheEntry>[];
    if (count <= 0) return out;
    final seen = <_Stored>{};
    for (final stored in _due) {
      if (stored.entry.evictFirstAfter!.isAfter(now)) break;
      seen.add(stored);
      if (skip.contains(stored.entry.id)) continue;
      out.add(stored.entry);
      if (out.length == count) return out;
    }
    for (var stored = _head; stored != null; stored = stored.next) {
      if (seen.contains(stored) || skip.contains(stored.entry.id)) continue;
      out.add(stored.entry);
      if (out.length == count) break;
    }
    return out;
  }

  @override
  Future<void> remove(String id) async {
    _checkOpen();
    _remove(id);
  }

  @override
  Future<void> clear() async {
    _checkOpen();
    _entries.clear();
    _byKey.clear();
    _due.clear();
    _head = _tail = null;
    _bytes = 0;
  }

  @override
  Future<int> totalBytes() async {
    _checkOpen();
    return _bytes;
  }

  @override
  Future<int> entryCount() async {
    _checkOpen();
    return _entries.length;
  }

  @override
  Future<void> flush() async {}

  @override
  Future<void> close() async {
    if (_closed) return;
    await clear();
    _closed = true;
  }

  void _put(CacheEntry entry, Uint8List body) {
    _remove(entry.id);
    final stored = _Stored(entry, body, _sequence++);
    _entries[entry.id] = stored;
    (_byKey[entry.key] ??= <String>{}).add(entry.id);
    _bytes += body.length;
    _link(stored);
    if (entry.evictFirstAfter != null) _due.add(stored);
  }

  /// Links [stored] into the order of use, after the last entry used at or
  /// before it. Entries are mostly used now, so this rarely goes further
  /// than the end.
  void _link(_Stored stored) {
    final time = stored.entry.lastAccessedAt;
    var after = _tail;
    while (after != null && after.entry.lastAccessedAt.isAfter(time)) {
      after = after.previous;
    }
    final before = after == null ? _head : after.next;
    stored
      ..previous = after
      ..next = before;
    if (after == null) {
      _head = stored;
    } else {
      after.next = stored;
    }
    if (before == null) {
      _tail = stored;
    } else {
      before.previous = stored;
    }
  }

  void _unlink(_Stored stored) {
    final previous = stored.previous;
    final next = stored.next;
    if (previous == null) {
      _head = next;
    } else {
      previous.next = next;
    }
    if (next == null) {
      _tail = previous;
    } else {
      next.previous = previous;
    }
    stored.previous = stored.next = null;
  }

  void _remove(String id) {
    final stored = _entries.remove(id);
    if (stored == null) return;
    _unlink(stored);
    if (stored.entry.evictFirstAfter != null) _due.remove(stored);
    _bytes -= stored.body.length;
    final ids = _byKey[stored.entry.key];
    ids?.remove(id);
    if (ids != null && ids.isEmpty) _byKey.remove(stored.entry.key);
  }
}

final class _Stored {
  _Stored(this.entry, this.body, this.sequence);

  CacheEntry entry;
  final Uint8List body;

  /// Orders entries with the same eviction time.
  final int sequence;

  _Stored? previous;
  _Stored? next;
}

final class _MemoryWriter implements CacheWriter {
  _MemoryWriter(this._store);

  final MemoryStore _store;
  final _builder = BytesBuilder(copy: true);
  bool _done = false;

  @override
  void add(List<int> chunk) {
    if (_done) throw StateError('The writer is closed.');
    _builder.add(chunk);
  }

  @override
  Future<CacheEntry> commit(CacheEntry entry) async {
    if (_done) throw StateError('The writer is closed.');
    _done = true;
    _store._checkOpen();
    checkEntryDigest(entry);
    final body = _builder.takeBytes();
    final stored = entry.copyWith(size: body.length);
    _store._put(stored, body);
    return stored;
  }

  @override
  Future<void> abort() async {
    _done = true;
    _builder.clear();
  }
}
