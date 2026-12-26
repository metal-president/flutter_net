import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart'
    show MissingPluginException, ServicesBinding;
import 'package:net_cache/io.dart';
import 'package:net_cache/net_cache.dart';
import 'package:path_provider/path_provider.dart';

/// Creates the store of the default disk cache: a [DiskStore] in
/// [directory], or by default in the application cache directory, opened
/// on first use. Falls back to memory when the directory cannot be found or
/// used. [onError] receives what the store reports, and whether the store
/// works in memory then.
///
/// Where the application cache directory cannot be found because no
/// binding of Flutter exists yet (its lookup can need one), the store
/// works in memory until one exists, and then looks again (at an
/// operation at most 0.1 s later): it uses the disk from then on, when it
/// finds the directory. When a sign-out or a clear came meanwhile, it
/// first empties the directory (see [CacheStore.beforeClear]), also when
/// it closes before that.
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

/// Whether [kept] and [next] keep their entries in the same directory: both a
/// [DiskStore], or the store of a default disk cache (which opens one), whose
/// directories are the same once links and `.` or `..` are resolved (the
/// directory of a default store that has not looked it up yet is that of the
/// default stores that looked it up, or that of another such store). The
/// compare creates the directory of [next], the store that is used from now on,
/// as it does when it opens; it creates none for [kept]. For [kept] that
/// opened, both the path that its store resolved then
/// ([DiskStore.resolvedPath]), where it keeps its files, and its path resolved
/// now must be that of [next]: when its path leads elsewhere now (a link on the
/// way changed, or the current directory for a relative path), [kept] is kept,
/// as for another directory. For [kept] that has not opened yet, its path
/// resolved now. False for any other store, whose directory cannot be told, and
/// for a directory that the system cannot create or resolve (as one after a
/// link to nothing, a loop of links, a file or a name that is too long, or one
/// of [kept] that does not exist), which a store cannot open either, or whose
/// resolved path has U+FFFD (which Windows gives for a name that it cannot
/// convert, so that two such directories can resolve the same): [kept] is then
/// kept, and cleared at the next sign-out.
bool sameDiskDirectory(CacheStore kept, CacheStore next) {
  final directory = _directoryOf(next, create: true);
  if (directory == null) return false;
  final resolved = _resolvedOf(kept);
  return (resolved == null || resolved == directory) &&
      directory == _directoryOf(kept, create: false);
}

/// The path that the disk store of [store] resolved when it opened, if it
/// did (see [sameDiskDirectory]).
String? _resolvedOf(CacheStore store) => switch (store) {
  DiskStore() => store.resolvedPath,
  _LazyDiskStore() => store._made?.resolvedPath,
  _ => null,
};

/// The directory of [store] (see [sameDiskDirectory]): a path, the
/// lookup of the application cache directory when no default store did
/// it yet, or null.
Object? _directoryOf(CacheStore store, {required bool create}) =>
    switch (store) {
      DiskStore() => _canonical(store.directory.path, create: create),
      _LazyDiskStore() => switch (store._directory ??
          _LazyDiskStore._lookedUp) {
        final path? => _canonical(path, create: create),
        null => _LazyDiskStore,
      },
      _ => null,
    };

/// The directory of [path] as the system resolves it, links and all. With
/// [create], the directory is created first, as a store creates it when it
/// opens, so that the system resolves the path that the store uses. Null
/// when the directory cannot be created or resolved (one that does not
/// exist, without [create]), when its resolved path has U+FFFD, or when
/// the compare fails (see [sameDiskDirectory]).
String? _canonical(String path, {required bool create}) {
  try {
    if (debugCanonicalFails?.call(path) ?? false) {
      throw ArgumentError.value(path, 'path');
    }
    final directory = Directory(path);
    if (create) directory.createSync(recursive: true);
    final resolved = directory.resolveSymbolicLinksSync();
    // Windows gives U+FFFD for a name that it cannot convert, and two
    // directories whose names differ only there resolve the same: another
    // directory.
    return resolved.contains('\u{FFFD}') ? null : resolved;
  } on Object {
    // A directory that the system cannot create or resolve, which a store
    // cannot open either: another directory.
    return null;
  }
}

/// Makes the directory compare (see [sameDiskDirectory]) fail for the
/// paths that it returns true for, for tests: such a path counts as
/// another directory.
@visibleForTesting
bool Function(String path)? debugCanonicalFails;

/// Replaces the lookup of the application cache directory, for tests.
/// Setting it forgets the directory that the default stores looked up (see
/// [sameDiskDirectory]).
@visibleForTesting
Future<Directory> Function()? get debugApplicationCacheDirectory =>
    _debugApplicationCacheDirectory;

@visibleForTesting
set debugApplicationCacheDirectory(Future<Directory> Function()? lookUp) {
  _debugApplicationCacheDirectory = lookUp;
  _LazyDiskStore._lookedUp = null;
}

Future<Directory> Function()? _debugApplicationCacheDirectory;

/// Whether [store] keeps its entries on disk: false for a memory store, or
/// for a disk store that fell back to memory.
Future<bool> storeUsesDisk(CacheStore store) async {
  final resolved = store is _LazyDiskStore
      ? await store._readyLookingAgain
      : store;
  if (resolved is! DiskStore) return false;
  try {
    return await resolved.isDiskAvailable();
  } on Object {
    return false;
  }
}

final class _LazyDiskStore extends CacheStore implements CloseAwareStore {
  _LazyDiskStore(
    this._maxBytes,
    this._memoryBytes,
    this._onError,
    this._directory,
  );

  final String? _directory;

  /// The application cache directory's `net_image`, once a default store
  /// without a directory of its own looked it up (see
  /// [sameDiskDirectory]).
  static String? _lookedUp;

  final int _maxBytes;
  final int _memoryBytes;
  final DiskStoreErrorHandler _onError;

  /// The disk store, once its directory is known.
  Future<CacheStore>? _disk;

  /// The store while the directory cannot be found. After the switch to
  /// [_disk] nothing reads it: it is emptied then, and at each sign-out
  /// or clear (a body that was being written into it at the switch is
  /// stored there, and not found: it is downloaded again).
  MemoryStore? _memory;

  /// The lookup of the directory in progress.
  Future<CacheStore>? _lookingUp;

  /// Whether the last lookup failed where no binding of Flutter existed:
  /// the store looks again once one exists.
  bool _waitingForBinding = false;

  /// Why the last lookup failed where a binding existed, when that does
  /// not tell that the platform gives no such directory (see
  /// [_noSuchDirectory]): a failure that may pass (a `PlatformException`,
  /// for example), after which earlier runs may have stored there. Null
  /// after a lookup that worked, or that failed for that reason.
  Object? _lookupFailure;

  /// Whether a sign-out or a clear came while the directory could not be
  /// found: the directory is emptied before the disk store is used.
  bool _clearOwed = false;

  /// Why the last switch to the disk store failed, when the directory was
  /// found and could not be emptied: kept until a switch works, also when
  /// a later lookup fails.
  Object? _switchFailure;

  /// The calls that wait for a lookup and tell its failure themselves
  /// ([beforeClear], [close]).
  int _telling = 0;

  /// Since the last check of [_bindingExists] by [_ready].
  final _sinceBindingCheck = Stopwatch();

  bool _closed = false;
  CacheStore? _resolved;

  /// The disk store, once it is made (see [closeStarted]).
  DiskStore? _made;

  /// Whether the cache of this store started to close.
  bool _cacheClosing = false;

  /// Passes the call on to the disk store, now or once it is made: a disk
  /// store of this isolate that opens its directory meanwhile waits for its
  /// close.
  @override
  void closeStarted() {
    _cacheClosing = true;
    _made?.closeStarted();
  }

  @override
  int get maxBytes => _resolved?.maxBytes ?? _maxBytes;

  @override
  int? get maxEntries => _resolved?.maxEntries;

  @override
  Duration? get maxUnusedAge =>
      _resolved?.maxUnusedAge ?? const Duration(days: 30);

  Future<CacheStore> get _ready {
    final disk = _disk;
    if (disk != null) return disk;
    final memory = _memory;
    if (memory != null &&
        (_closed || !_waitingForBinding || !_bindingAppeared())) {
      return Future.value(memory);
    }
    return _lookUp();
  }

  /// Like [_ready], but asks at once whether a binding exists, for a call
  /// that tells whether the disk is used.
  Future<CacheStore> get _readyLookingAgain {
    final memory = _memory;
    if (_disk == null &&
        memory != null &&
        !_closed &&
        _waitingForBinding &&
        _bindingExists()) {
      return _lookUp();
    }
    return _ready;
  }

  /// Whether a binding exists now, asked by the operations at most every
  /// 100 ms: while none exists, asking throws, which costs more than an
  /// operation of the memory store. An operation that comes sooner uses
  /// the memory store.
  bool _bindingAppeared() {
    if (_sinceBindingCheck.isRunning &&
        _sinceBindingCheck.elapsedMilliseconds < 100) {
      return false;
    }
    _sinceBindingCheck
      ..reset()
      ..start();
    return _bindingExists();
  }

  /// Looks for the directory (once at a time), and returns the store to
  /// use: the disk store when the directory is known, the memory store
  /// otherwise.
  Future<CacheStore> _lookUp() =>
      _lookingUp ??= _openDisk().whenComplete(() => _lookingUp = null);

  Future<CacheStore> _openDisk() async {
    final Directory directory;
    try {
      final path = _directory;
      if (path != null) {
        directory = Directory(path);
      } else {
        final base =
            await (debugApplicationCacheDirectory ??
                getApplicationCacheDirectory)();
        directory = Directory('${base.path}${Platform.pathSeparator}net_image');
      }
    } on Object catch (error, stack) {
      final withBinding = _bindingExists();
      // Told once while it waits for a binding, and once when it fails
      // with one.
      if (_memory == null || (withBinding && _waitingForBinding)) {
        _onError(error, stack, usingMemory: true);
      }
      _waitingForBinding = !withBinding;
      _lookupFailure = withBinding && !_noSuchDirectory(error) ? error : null;
      return _resolved = _memory ??= MemoryStore(maxBytes: _memoryBytes);
    }
    _waitingForBinding = false;
    _lookupFailure = null;
    if (_directory == null) _lookedUp = directory.path;
    late final DiskStore store;
    store = DiskStore(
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
    _made = store;
    if (_cacheClosing) store.closeStarted();
    if (_clearOwed) {
      // What earlier runs stored, of the user who signed out meanwhile
      // too: removed before anything of it can be read.
      var swept = true;
      try {
        await store.beforeClear(CacheClearScope.all);
      } on Object catch (error, stack) {
        // When the store could not open its directory either, it works in
        // memory: it deletes that at the next sign-out or clear, or when
        // it closes, by itself. Nothing of the disk is read meanwhile. A
        // store that uses its directory (it could not mark the removal,
        // or delete a file of a partial body there) is emptied all the
        // same.
        final usingMemory = store.isUsingMemoryFallback;
        swept = !usingMemory;
        if (_telling == 0) _onError(error, stack, usingMemory: usingMemory);
      }
      if (swept) {
        try {
          await store.clear();
        } on Object catch (error, stack) {
          try {
            await store.close();
          } on Object {
            // Not used.
          }
          _switchFailure = error;
          if (_telling == 0) {
            _onError(
              NetCacheStoreException.incompleteClear(
                'The image disk cache could not be emptied after a '
                'sign-out; using memory',
                CacheClearScope.all,
                error,
              ),
              stack,
              usingMemory: true,
            );
          }
          // Tried again at the next sign-out or clear, and at close.
          return _resolved = _memory!;
        }
      }
      _clearOwed = false;
      // That removal is written: the mark of it goes (see
      // DiskStore.beforeClear).
      await store.clearsDone();
    }
    _switchFailure = null;
    _disk = Future.value(store);
    // Its entries are no longer read.
    await _memory?.clear();
    return _resolved = store;
  }

  /// Whether the lookup failed with [error] because the platform gives no
  /// such directory (no plugin for it, or none of that kind): nothing can
  /// have been stored there.
  static bool _noSuchDirectory(Object error) =>
      error is MissingPluginException ||
      error is MissingPlatformDirectoryException;

  /// Whether a binding of Flutter exists, which the lookup of the
  /// directory can need.
  static bool _bindingExists() {
    try {
      // Without a binding this throws (a `FlutterError` in debug mode, a
      // `TypeError` otherwise), and the framework has no other way to
      // ask. Nothing else stands in this `try`.
      ServicesBinding.instance;
      return true;
    } on Object {
      return false;
    }
  }

  /// When the directory could not be found, looks for it once more (the
  /// binding may exist now): a disk store found then is used from now
  /// on. When it is not found where no binding exists, or for a reason
  /// that may pass (a `PlatformException`, for example), or is found and
  /// cannot be emptied (also when a later lookup fails), what earlier runs
  /// stored there is not removed: this throws, and the directory is
  /// emptied once the disk store can be used. Where a binding exists and
  /// the platform gives no such directory (a `MissingPluginException` or
  /// a `MissingPlatformDirectoryException`, and none before), nothing was
  /// stored there, and this returns. Once the disk store is used,
  /// this empties the memory store too, which nothing reads then.
  @override
  Future<void> beforeClear(CacheClearScope scope) async {
    final CacheStore store;
    final disk = _disk;
    if (disk != null) {
      store = await disk;
    } else {
      _telling++;
      try {
        store = await (_closed ? _ready : _lookUp());
      } finally {
        _telling--;
      }
    }
    if (identical(store, _memory)) {
      final switchFailure = _switchFailure;
      final lookupFailure = _lookupFailure;
      if (switchFailure == null &&
          lookupFailure == null &&
          !_waitingForBinding) {
        return;
      }
      _clearOwed = true;
      throw NetCacheStoreException.incompleteClear(
        switchFailure != null
            ? 'The image disk cache could not be emptied: what earlier runs '
                  'stored there is not removed'
            : lookupFailure != null
            ? 'The directory of the image disk cache could not be found: '
                  'what earlier runs stored there is not removed'
            : 'The directory of the image disk cache cannot be found yet: '
                  'what earlier runs stored there is not removed',
        scope,
        switchFailure ?? lookupFailure,
      );
    }
    // What a body that was being written at the switch left there.
    if (!_closed) await _memory?.clear();
    await store.beforeClear(scope);
  }

  /// Passes the call on to the disk store, once it is used: it deletes its
  /// mark of the removals then. The memory store keeps no mark.
  @override
  Future<void> clearsDone() async {
    final disk = _disk;
    if (disk != null) await (await disk).clearsDone();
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
  Future<void> remove(String id) async {
    final store = await _ready;
    final memory = _memory;
    if (memory != null && !identical(store, memory)) await memory.remove(id);
    await store.remove(id);
  }

  @override
  Future<void> clear() async {
    final store = await _ready;
    final memory = _memory;
    if (memory != null && !identical(store, memory)) await memory.clear();
    await store.clear();
  }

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
    _closed = true;
    try {
      await _lookingUp;
    } on Object {
      // Never throws: a store is returned.
    }
    if (_clearOwed && _disk == null) {
      // A sign-out that the directory was not found for (or could not be
      // emptied after): tried once more, the binding may exist now.
      _telling++;
      try {
        await _lookUp();
      } finally {
        _telling--;
      }
      // Where a binding exists and the platform gives no such directory,
      // nothing was stored there (as in beforeClear).
      if (_disk == null &&
          (_switchFailure != null ||
              _lookupFailure != null ||
              _waitingForBinding)) {
        _onError(
          NetCacheStoreException.incompleteClear(
            'The image disk cache closed before it could empty its '
            'directory after a sign-out: what earlier runs stored there is '
            'not removed',
            CacheClearScope.all,
            _switchFailure ?? _lookupFailure,
          ),
          StackTrace.current,
          usingMemory: true,
        );
      }
    }
    final disk = _disk;
    if (disk != null) await (await disk).close();
    await _memory?.close();
  }
}
