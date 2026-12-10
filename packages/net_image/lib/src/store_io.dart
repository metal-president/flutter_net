import 'dart:async';
import 'dart:io';

import 'package:net_cache/io.dart';
import 'package:net_cache/net_cache.dart';
import 'package:path_provider/path_provider.dart';

/// Creates the store of the default disk cache: a [DiskStore] in
/// [directory], or by default in the application cache directory, opened
/// on first use. Falls back to memory when the directory cannot be found or
/// used. [onError] receives what the store reports, and whether the store
/// works in memory then.
CacheStore createDiskStore({
  required int maxBytes,
  required int memoryBytes,
  required DiskStoreErrorHandler onError,
  String? directory,
}) => _LazyDiskStore(maxBytes, memoryBytes, onError, directory);

/// Receives an error that the store of the default disk cache reports;
/// [usingMemory] tells whether the store works in memory (it left its
/// directory, or never could use it).
typedef DiskStoreErrorHandler = void Function(
  Object error,
  StackTrace stack, {
  required bool usingMemory,
});

/// Whether disk stores are available.
const bool diskStoresAvailable = true;

/// Whether [store] keeps its entries on disk: false for a memory store, or
/// for a disk store that fell back to memory.
Future<bool> storeUsesDisk(CacheStore store) async {
  final resolved = store is _LazyDiskStore ? await store._ready : store;
  if (resolved is! DiskStore) return false;
  try {
    return await resolved.isDiskAvailable();
  } on Object {
    return false;
  }
}

final class _LazyDiskStore extends CacheStore {
  _LazyDiskStore(
    this._maxBytes,
    this._memoryBytes,
    this._onError,
    this._directory,
  );

  final String? _directory;
  final int _maxBytes;
  final int _memoryBytes;
  final DiskStoreErrorHandler _onError;
  Future<CacheStore>? _store;
  CacheStore? _resolved;

  @override
  int get maxBytes => _resolved?.maxBytes ?? _maxBytes;

  @override
  int? get maxEntries => _resolved?.maxEntries;

  @override
  Duration? get maxUnusedAge =>
      _resolved?.maxUnusedAge ?? const Duration(days: 30);

  Future<CacheStore> get _ready =>
      _store ??= _open().then((store) => _resolved = store);

  Future<CacheStore> _open() async {
    try {
      final path = _directory;
      final Directory directory;
      if (path != null) {
        directory = Directory(path);
      } else {
        final base = await getApplicationCacheDirectory();
        directory = Directory('${base.path}${Platform.pathSeparator}net_image');
      }
      late final DiskStore store;
      return store = DiskStore(
        directory,
        maxBytes: _maxBytes,
        fallbackToMemory: true,
        // A store that falls back has done so when it reports that.
        onError: (error, stack) =>
            _onError(error, stack, usingMemory: store.isUsingMemoryFallback),
        // onError logs what the store reports, with the settings of
        // net_image.
        logLevel: LogLevel.none,
      );
    } on Object catch (error, stack) {
      _onError(error, stack, usingMemory: true);
      return MemoryStore(maxBytes: _memoryBytes);
    }
  }

  @override
  Future<List<CacheEntry>> variants(String key) async =>
      (await _ready).variants(key);

  @override
  Future<CacheEntry?> get(String id) async => (await _ready).get(id);

  @override
  Future<List<CacheEntry>> entries() async => (await _ready).entries();

  @override
  Future<StoredResponse?> openRead(CacheEntry entry) async =>
      (await _ready).openRead(entry);

  @override
  Future<StoredResponse?> openReadRange(
    CacheEntry entry,
    int start,
    int end,
  ) async => (await _ready).openReadRange(entry, start, end);

  @override
  Future<Map<String, String>?> readHeaders(CacheEntry entry) async =>
      (await _ready).readHeaders(entry);

  @override
  Future<CacheWriter> openWrite(CacheEntry entry) async =>
      (await _ready).openWrite(entry);

  @override
  Future<void> update(CacheEntry entry) async => (await _ready).update(entry);

  @override
  Future<void> touch(String id, DateTime time) async =>
      (await _ready).touch(id, time);

  @override
  Future<void> remove(String id) async => (await _ready).remove(id);

  @override
  Future<void> clear() async => (await _ready).clear();

  @override
  Future<int> totalBytes() async => (await _ready).totalBytes();

  // A DiskStore, or a MemoryStore when it cannot open.
  @override
  bool get keepsEvictionOrder => _resolved?.keepsEvictionOrder ?? true;

  @override
  Future<List<EvictionCandidate>> evictionCandidates({
    required int count,
    required DateTime now,
    Set<String> skip = const {},
  }) async =>
      (await _ready).evictionCandidates(count: count, now: now, skip: skip);

  @override
  Future<int> entryCount() async => (await _ready).entryCount();

  @override
  Future<List<String>> findIds(bool Function(EntrySummary entry) test) async =>
      (await _ready).findIds(test);

  // A DiskStore keeps partial bodies; the methods below give the answer of
  // the store it opens (a MemoryStore discards them).
  @override
  bool get keepsPartialBodies => _resolved?.keepsPartialBodies ?? true;

  @override
  Future<bool> keepPartial(CacheWriter writer, CacheEntry partial) async =>
      (await _ready).keepPartial(writer, partial);

  @override
  Future<CacheEntry?> partialBody(String key) async =>
      (await _ready).partialBody(key);

  @override
  Future<List<CacheEntry>> partialBodies() async =>
      (await _ready).partialBodies();

  @override
  Future<Stream<List<int>>?> openReadPartial(CacheEntry partial) async =>
      (await _ready).openReadPartial(partial);

  @override
  Future<CacheWriter> openWriteAfterPartial(
    CacheEntry entry,
    CacheEntry partial,
  ) async => (await _ready).openWriteAfterPartial(entry, partial);

  @override
  Future<void> removePartial(String key) async =>
      (await _ready).removePartial(key);

  @override
  Future<void> flush() async => (await _ready).flush();

  @override
  Future<void> close() async {
    final store = _store;
    if (store != null) await (await store).close();
  }
}
