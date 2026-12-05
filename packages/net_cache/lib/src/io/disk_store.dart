import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:meta/meta.dart';

import '../byte_range.dart';
import '../cache_entry.dart';
import '../digest.dart';
import '../entry_binding.dart';
import '../errors.dart';
import '../keys.dart';
import '../logging.dart';
import '../memory_store.dart';
import '../slices.dart';
import '../staged_writer.dart';
import '../store.dart';
import '../store_cipher.dart';
import 'file_sink.dart';

part 'disk_index.dart';

const _formatName = 'net_cache.disk';
const _formatVersion = 8;
// Bodies are read in chunks that grow from 64 KB to 1 MB: the first bytes
// arrive soon, and a large body needs few reads.
const _firstReadChunk = 64 * 1024;
const _maxReadChunk = 1024 * 1024;

/// A [CacheStore] that keeps bodies and metadata in files under a directory,
/// using only `dart:io` (no database). Not available on the web.
///
/// Each body is a file named after the SHA-256 of its key and the version of
/// the entry, with an extension taken from the `Content-Type` or the URL,
/// and its response headers are in a small file of their own. The metadata
/// that caching decisions need lives in memory and in an append-only index
/// file, which is compacted from time to time without stopping reads and
/// writes; each index record has a length and a checksum. Writes go to a temporary file that is renamed into place,
/// so an interrupted write never leaves a broken entry. A damaged index
/// record or a missing file is discarded instead of failing.
///
/// Each version of an entry has its own files: storing an entry again
/// writes new files, and a read goes on with the files of the version it
/// started with, which are deleted when no read uses them (a body dropped
/// unread gives them back when it is garbage-collected, and one kept
/// unread holds them until the store closes).
///
/// Only one store at a time may use a directory: the store takes a file lock,
/// and operations fail with [NetCacheStoreLockedException] when another process
/// holds it or another store of the same isolate uses the directory. The lock
/// is per process on Android, iOS, macOS and Linux, so give each isolate its
/// own directory. With [fallbackToMemory], a store that cannot use its
/// directory keeps working in memory instead.
///
/// The store reads its index on first use, asynchronously.
///
/// With a [cipher], the store encrypts the bodies, the response headers
/// and the records of its index, and names its files with an HMAC of their
/// ids (see [StoreCipher]).
final class DiskStore extends CacheStore {
  /// Creates a store in [directory], which is created if needed and should be
  /// used by nothing else.
  ///
  /// - [maxBytes]: the most bytes of bodies kept on disk.
  /// - [maxEntries]: the most entries, or null for no limit.
  /// - [maxUnusedAge]: how long an unused entry is kept (30 days).
  /// - [maxOpenFiles]: how many body files may be open at once (32). A
  ///   writer that is committed, aborted or kept as a partial body while it
  ///   waits for a file opens it at once, over the limit, so that the call
  ///   never waits for the files of other writes; a writer whose body ended
  ///   goes over it too, by at most [maxOpenFiles] files for all such
  ///   writers, so that a download ends while reads that stopped keep every
  ///   file.
  /// - [fallbackToMemory]: keep working in memory when the directory cannot be
  ///   used (locked by another instance, not writable), with a warning in the
  ///   log and a call to [onError]. False by default: the operations throw the
  ///   error (such as [NetCacheStoreLockedException]) instead, so that the
  ///   problem is not hidden. [isDiskAvailable] tells which happened. A
  ///   store whose directory was deleted while it runs, and that finds the
  ///   directory locked by a store of another process when it makes it
  ///   again, works in memory whatever this setting (on Android, iOS, macOS
  ///   and Linux).
  /// - [flushDelay]: how long metadata changes may wait before they are written
  ///   (1 second). [flush] writes them at once.
  /// - [onError]: called for errors of background work, such as a failed index
  ///   write, and when the store falls back to memory.
  /// - [logLevel], [onLog]: logging of the fallback to memory and of data
  ///   that fails to decrypt, in the same form as the log of `NetCache`
  ///   ([LogLevel.warning]; `dart:developer` when [onLog] is null).
  /// - [cipher]: encrypts what the store writes (none by default). When
  ///   its [StoreCipher.id] differs from the one the directory was written
  ///   with, or the directory was written without one, the store empties
  ///   it. The byte limit counts the encrypted sizes, and partial bodies
  ///   of interrupted downloads are not kept.
  DiskStore(
    this.directory, {
    required int maxBytes,
    this._maxEntries,
    this._maxUnusedAge = const Duration(days: 30),
    this.maxOpenFiles = 32,
    this.fallbackToMemory = false,
    this.flushDelay = const Duration(seconds: 1),
    this.onError,
    this.logLevel = LogLevel.warning,
    this.onLog,
    this.cipher,
  }) : assert(maxBytes >= 0, 'maxBytes must not be negative'),
       assert(maxOpenFiles > 0, 'maxOpenFiles must be positive'),
       _maxBytes = maxBytes,
       _files = _Semaphore(maxOpenFiles);

  /// Called before each rename and delete of a file, for tests: throwing a
  /// [FileSystemException] simulates a file that is in use.
  @visibleForTesting
  static Future<void> Function(String operation, String path)?
  debugBeforeFileOperation;

  /// What the store holds now (file slots, files in use, writers), to tell
  /// why something waits. For tests.
  @visibleForTesting
  String get debugState =>
      'free file slots ${_files._permits} of $maxOpenFiles, '
      '${_files._waiters.length} waiting, files in use $_pins, '
      'deletes left for later $_deferredDeletes, '
      'partial writers $_partialWriters, committing $_committing';

  /// How many body files reads opened (or tried to). For tests.
  @visibleForTesting
  static int debugFilesOpened = 0;

  /// How many files reads use now (see [debugState]). For tests.
  @visibleForTesting
  int get debugFilesInUse => _pins.length;

  /// Called by a read before it opens a body, once it read the headers of
  /// the version stored now. For tests.
  @visibleForTesting
  static Future<void> Function()? debugBeforeOpeningBody;

  /// Whether renames and deletes are retried on every platform, as they
  /// are on Windows. For tests.
  @visibleForTesting
  static bool debugRetryOnAllPlatforms = false;

  /// The directory of the store.
  final Directory directory;

  /// The most body files open at once.
  final int maxOpenFiles;

  /// Whether the store works in memory when the directory is unusable.
  final bool fallbackToMemory;

  /// The longest delay before metadata changes are written.
  final Duration flushDelay;

  /// Called for errors of background work.
  final void Function(Object error, StackTrace stackTrace)? onError;

  /// The most detailed level that the store logs.
  final LogLevel logLevel;

  /// Receives the store's log messages, or null for `dart:developer`.
  final LogHandler? onLog;

  /// Encrypts what the store writes, or null.
  final StoreCipher? cipher;

  /// The HMAC that names the files of an encrypting store.
  late final Hmac? _namer = switch (cipher) {
    null => null,
    final cipher => Hmac(sha256, cipher.nameKey),
  };

  final int _maxBytes;
  final int? _maxEntries;
  final Duration? _maxUnusedAge;
  final _Semaphore _files;

  Future<void>? _ready;
  MemoryStore? _fallback;
  RandomAccessFile? _lockHandle;
  String? _canonicalPath;

  /// The directories of the stores open in this isolate.
  static final _openDirectories = <String>{};
  RandomAccessFile? _journal;
  final _journalLock = _Lock();
  final _pendingRecords = <Uint8List>[];
  final _pendingTouches = <String, int>{};
  Timer? _flushTimer;
  int _recordCount = 0;

  /// The records written while a compaction runs, which it adds to the new
  /// index; null when no compaction runs.
  List<Uint8List>? _compactionTail;
  Future<void>? _compaction;

  /// Increased by [clear] and [close], so that a running compaction stops.
  int _generation = 0;

  final _entries = _Entries();

  /// The partial bodies by key, and their total size.
  final _partials = <String, CacheEntry>{};
  int _partialBytes = 0;

  /// The body files of the partial bodies, by key: each partial body has
  /// its own file, so that a read of the one before goes on.
  final _partialFiles = <String, String>{};

  /// The keys whose partial body a writer continues, and the files it
  /// appends to.
  final _partialWriters = <String, String>{};

  final _committing = <String>{};

  /// The files that reads use, with how many: they are deleted only once
  /// no read uses them (see [_deferredDeletes]).
  final _pins = <String, int>{};

  /// The files to delete once no read uses them.
  final _deferredDeletes = <String>{};

  /// The files of versions replaced since the index file was last written,
  /// deleted once it is: until then, an app that ends finds the version
  /// before in the index, with its files.
  final _replacedFiles = <String>{};

  /// The names of the files written while [_removeEncryptedOrphans] runs,
  /// or null.
  Set<String>? _namesWritten;

  /// Files that failed to delete, deleted again at the next flush.
  final _pendingDeletes = <String>{};

  /// Files of removed entries, deleted in the background a batch at a
  /// time, so that removing many entries does not wait for each file.
  final _deleteQueue = <String>{};
  final _deletingNow = <String, Future<void>>{};
  Future<void>? _deleting;
  Future<void>? _background;
  bool _closed = false;
  final _random = Random();

  @override
  int get maxBytes => _fallback?.maxBytes ?? _maxBytes;

  @override
  int? get maxEntries => _fallback?.maxEntries ?? _maxEntries;

  @override
  Duration? get maxUnusedAge => _maxUnusedAge;

  /// Whether the store fell back to memory because its directory could not
  /// be used. Known after the first operation, and may become true later
  /// (see [fallbackToMemory]); see [isDiskAvailable].
  bool get isUsingMemoryFallback => _fallback != null;

  /// Opens the store if needed, and returns whether it uses its directory
  /// (false when it fell back to memory, see [fallbackToMemory]). Throws
  /// what opening threw when the store does not fall back.
  Future<bool> isDiskAvailable() async {
    await _ensureReady();
    return _fallback == null;
  }

  /// A directory for files that are not cache entries (for example
  /// downloads that may not be stored). Emptied when the store opens.
  Directory get transientDirectory => Directory(_path('files'));

  String _path(String name) =>
      '${directory.path}${Platform.pathSeparator}$name';

  String _dataPath(String fileName) =>
      '${_path('data')}${Platform.pathSeparator}$fileName';

  /// The name of the files of the entry with [id]: the id, or with a
  /// cipher its HMAC.
  String _storedName(String id) {
    final namer = _namer;
    return namer == null ? id : namer.convert(utf8.encode(id)).toString();
  }

  /// The name of the files of [version] of the entry with [id]: each
  /// version has its own files, so that storing an entry again never
  /// writes over files that a read of the version before uses.
  String _versionName(String id, int version) =>
      '${_storedName(id)}-${version.toRadixString(36)}';

  /// The name of the body file: [_versionName], with [ext] when the store
  /// does not encrypt.
  String _fileName(String id, String? ext, int version) {
    final name = _versionName(id, version);
    if (cipher != null) return name;
    return ext == null || ext.isEmpty ? name : '$name.$ext';
  }

  File _bodyFile(_Meta meta) =>
      File(_dataPath(_fileName(meta.id, meta.ext, meta.version)));

  String _headersPath(String name) =>
      '${_path('headers')}${Platform.pathSeparator}$name';

  File _headersFile(String id, int version) =>
      File(_headersPath(_versionName(id, version)));

  /// A version for new files of an entry: random, so that it differs from
  /// the versions before, also those that a crash left.
  int _newVersion() =>
      _random.nextInt(1 << 32) * 0x10000 + _random.nextInt(0x10000) + 1;

  /// The file that holds the body of the version of [entry]'s id stored
  /// now, or null when none is. With a [cipher], the body in it is
  /// encrypted.
  File? fileOf(CacheEntry entry) {
    final meta = _metaOf(entry.id);
    return meta == null ? null : _bodyFile(meta);
  }

  /// Keeps the file at [path] while a read uses it.
  void _pin(String path) => _pins[path] = (_pins[path] ?? 0) + 1;

  /// Keeps [file] (a body file that [fileFor] gave) until the returned
  /// function is called, also when its entry is removed or stored again.
  @internal
  void Function() holdFile(File file) {
    final path = file.path;
    _pin(path);
    var held = true;
    return () {
      if (!held) return;
      held = false;
      _unpin(path);
    };
  }

  /// Ends a use of the file at [path] (see [_pin]), and deletes it if it
  /// was to be deleted meanwhile.
  void _unpin(String path) {
    final count = _pins[path];
    if (count == null) return;
    if (count > 1) {
      _pins[path] = count - 1;
      return;
    }
    _pins.remove(path);
    if (_deferredDeletes.remove(path) && !_closed) _deleteLater(File(path));
  }

  void _checkOpen() {
    if (_closed) throw StateError('The DiskStore is closed.');
  }

  /// Fails a write that began before the store fell back to memory: the
  /// directory may be another store's now.
  void _checkDirectory() {
    if (_fallback != null) {
      throw NetCacheStoreException(
        'The disk cache in ${directory.path} is no longer used',
      );
    }
  }

  Future<void> _ensureReady() {
    _checkOpen();
    final ready = _ready ??= _open();
    if (_directoriesGone) {
      _directoriesGone = false;
      late final Future<void> restoring;
      restoring = _restoring = (_restoring ?? ready)
          .then((_) => _restoreDirectories())
          .whenComplete(() {
            if (identical(_restoring, restoring)) _restoring = null;
          });
    }
    // Every operation waits for a restore in progress.
    return _restoring ?? ready;
  }

  /// The [_restoreDirectories] in progress, if any.
  Future<void>? _restoring;

  /// Whether a file operation found a directory of the store missing: it
  /// was deleted while the store is open, as the system may do with a
  /// cache directory when storage runs low.
  bool _directoriesGone = false;

  /// Notes a missing directory, if [error] is about a missing path.
  void _noteMissing(Object error) {
    if (error is PathNotFoundException ||
        (error is NetCacheStoreException &&
            error.cause is PathNotFoundException)) {
      _directoriesGone = true;
    }
  }

  /// Makes the directories of the store again after they were deleted while
  /// the store is open, locks the directory again if needed (see
  /// [_restoreLock]), and writes the index file from the entries in memory
  /// if it is gone or the directory was locked again. The entries whose
  /// files went are dropped when they are read.
  Future<void> _restoreDirectories() async {
    if (_fallback != null) return;
    try {
      for (final name in ['data', 'headers', 'tmp', 'partial']) {
        // Not after close: the app may delete the directory then.
        if (_closed) return;
        await Directory(_path(name)).create(recursive: true);
      }
      final relocked = await _restoreLock();
      if (_fallback != null) return;
      await _journalLock.run(() async {
        if (_closed) return;
        // Without a journal, a compaction failed to open the index again.
        // Locked again, the index may be that of a store of another
        // process that used the directory meanwhile.
        if (!relocked &&
            _journal != null &&
            await File(_path('index')).exists()) {
          return;
        }
        final journal = _journal;
        _journal = null;
        await journal?.close();
        try {
          // Under another name than the file of a compaction.
          await _rewriteIndex(tmpName: 'index.restored');
        } finally {
          // Not an empty index without its header record, when the index
          // could not be written: the next operation tries again.
          if (await File(_path('index')).exists()) {
            _journal = await File(_path('index')).open(mode: FileMode.append);
          } else {
            _directoriesGone = true;
          }
        }
      });
    } on Object catch (error, stack) {
      _noteMissing(error);
      _report(error, stack);
    }
  }

  /// Locks the lock file again when it was deleted with the directory, so
  /// that a store of another process does not open the directory too, and
  /// returns whether it did. The handle before is kept until the store
  /// closes.
  Future<bool> _restoreLock() async {
    // On Windows the lock file cannot be deleted while it is open.
    if (_closed || _lockHandle == null || Platform.isWindows) return false;
    try {
      // Still the lock file of this store. (Reading the lock file itself
      // would release the lock: closing any handle of a file releases the
      // POSIX locks of the process on it.)
      if (await File(_path('owner')).readAsString() == _lockToken) {
        return false;
      }
    } on FileSystemException {
      // Gone with the directory: locked again below.
    }
    final handle = await File(_path('lock')).open(mode: FileMode.append);
    try {
      await handle.lock(FileLock.exclusive);
    } on FileSystemException catch (e, stack) {
      await handle.close();
      // A store of another process opened the directory meanwhile: this
      // one no longer writes to it, and works in memory until the app
      // restarts.
      _fallBackToMemory(NetCacheStoreLockedException(directory.path, e), stack);
      await _journalLock.run(() async {
        await _journal?.close();
        _journal = null;
      });
      await _releaseLock();
      return false;
    }
    // The handle before is kept open until the store closes: it may be of
    // the same lock file (when only `owner` went), whose lock closing it
    // would release.
    _formerLockHandles.add(_lockHandle!);
    _lockHandle = handle;
    await _writeLockToken();
    return true;
  }

  /// The handles of lock files that [_restoreLock] replaced.
  final _formerLockHandles = <RandomAccessFile>[];

  /// Written to the file `owner` when this store locks the directory, so
  /// that it tells its own lock file from one that a store of another
  /// process made after the directory was deleted.
  final String _lockToken =
      '$pid-${DateTime.now().microsecondsSinceEpoch}-${Random().nextInt(1 << 32)}';

  Future<void> _writeLockToken() =>
      File(_path('owner')).writeAsString(_lockToken, flush: true);

  Future<void> _open() async {
    try {
      await directory.create(recursive: true);
      final canonical = await directory.resolveSymbolicLinks();
      // File locks do not exclude a second store in the same process.
      if (!_openDirectories.add(canonical)) {
        throw NetCacheStoreLockedException(directory.path);
      }
      _canonicalPath = canonical;
      final lockFile = File(_path('lock'));
      final handle = await lockFile.open(mode: FileMode.append);
      try {
        await handle.lock(FileLock.exclusive);
      } on FileSystemException catch (e) {
        await handle.close();
        throw NetCacheStoreLockedException(directory.path, e);
      }
      _lockHandle = handle;
      await _writeLockToken();
      await Directory(_path('data')).create(recursive: true);
      await Directory(_path('headers')).create(recursive: true);
      await _emptyDirectory(Directory(_path('tmp')));
      await _emptyDirectory(transientDirectory);
      await _load();
      await _loadPartials();
      _journal = await File(_path('index')).open(mode: FileMode.append);
      _background = _removeOrphans();
    } on Object catch (error, stack) {
      await _releaseLock();
      if (!fallbackToMemory) rethrow;
      final hint = error is NetCacheStoreLockedException && Platform.isWindows
          ? ' On Windows, a hot restart can leave the lock held by the old '
                'isolate; restart the app to use the disk again.'
          : '';
      logMessage(
        enabled: logLevel,
        handler: onLog,
        package: 'net_cache',
        level: LogLevel.warning,
        message:
            'The disk cache in ${directory.path} cannot be used; working in '
            'memory until the app restarts.$hint',
        time: DateTime.now(),
        error: error,
        stackTrace: stack,
      );
      _fallBackToMemory(error, stack, logged: true);
    }
  }

  /// Works in memory from now on, after [error] made the directory
  /// unusable; logs a warning unless the caller [logged] one.
  void _fallBackToMemory(
    Object error,
    StackTrace stack, {
    bool logged = false,
  }) {
    if (!logged) {
      logMessage(
        enabled: logLevel,
        handler: onLog,
        package: 'net_cache',
        level: LogLevel.warning,
        message:
            'The disk cache in ${directory.path} cannot be used any more; '
            'working in memory until the app restarts.',
        time: DateTime.now(),
        error: error,
        stackTrace: stack,
      );
    }
    _fallback = MemoryStore(
      maxBytes: min(_maxBytes, 32 * 1024 * 1024),
      maxEntries: _maxEntries,
      maxUnusedAge: _maxUnusedAge,
    );
    // Compactions and scans stop; no file of the directory is deleted any
    // more.
    _generation++;
    _deleteQueue.clear();
    _deferredDeletes.clear();
    _pendingDeletes.clear();
    _replacedFiles.clear();
    _report(error, stack);
  }

  Future<void> _releaseLock() async {
    for (final former in _formerLockHandles) {
      try {
        await former.close();
      } on Object {
        // Ignore: the handle is being discarded.
      }
    }
    _formerLockHandles.clear();
    final canonical = _canonicalPath;
    _canonicalPath = null;
    if (canonical != null) _openDirectories.remove(canonical);
    final handle = _lockHandle;
    _lockHandle = null;
    if (handle == null) return;
    try {
      await handle.unlock();
    } on Object {
      // Closing releases the lock as well.
    }
    try {
      await handle.close();
    } on Object {
      // Ignore: the handle is being discarded.
    }
  }

  Future<void> _emptyDirectory(Directory dir) async {
    try {
      await _retry('delete', dir.path, () => dir.delete(recursive: true));
    } on FileSystemException {
      // Missing, or files in use: removed at a later start.
    }
    await dir.create(recursive: true);
  }

  Future<void> _load() async {
    final file = File(_path('index'));
    final _IndexData data;
    try {
      final size = await file.length();
      _IndexData? parsed;
      if (size > isolateIndexBytes) {
        // Parsing a large index takes long enough to drop frames, so it
        // runs in another isolate, which returns the entries packed and
        // indexed in typed data: receiving and adopting them is immediate.
        final path = file.path;
        final hashMask = _Entries.hashMask;
        final cipher = this.cipher;
        // A cipher that cannot be sent to another isolate, or that does
        // not work there (for example with a key in a global variable of
        // this isolate), decrypts here instead.
        if (cipher == null || _canSend(cipher)) {
          final result = await Isolate.run(() {
            _Entries.hashMask = hashMask;
            return _parseIndexFile(path, cipher);
          });
          if (cipher == null || result.undecryptable == 0) parsed = result;
        }
      }
      if (parsed == null) {
        // Parsed here, in slices.
        final bytes = await file.readAsBytes();
        final watch = Stopwatch()..start();
        final replay = _IndexReplay(bytes, _entries, cipher);
        // Shorter slices when decrypting, whose allocations add pauses
        // of the garbage collector.
        final slice = cipher == null
            ? _sliceMicroseconds
            : _sliceMicroseconds ~/ 2;
        while (!replay.run(slice)) {
          await yieldSlice(watch);
          watch.reset();
        }
        parsed = replay.result();
        endSlice(watch);
      }
      data = parsed;
    } on PathNotFoundException {
      await _reset();
      return;
    } on FileSystemException catch (e, s) {
      _report(
        NetCacheStoreCorruptedException('The cache index could not be read', e),
        s,
      );
      await _reset();
      return;
    } on FormatException catch (e, s) {
      _report(
        NetCacheStoreCorruptedException('The cache index is not valid', e),
        s,
      );
      await _reset();
      return;
    }
    if (!data.valid) {
      // Empty, or another format or version: discard the old cache.
      await _reset();
      return;
    }
    if (data.packed != null) {
      final watch = Stopwatch()..start();
      _entries.adoptIndexed(data);
      endSlice(watch);
    }
    _recordCount = data.recordCount;
    final damaged = data.damaged;
    if (data.undecryptable > 0) {
      _warn(
        'Discarded ${data.undecryptable} records of the cache index that '
        'could not be decrypted',
      );
    }
    if (damaged > 0) {
      _report(
        NetCacheStoreCorruptedException(
          'Discarded $damaged damaged records of the cache index',
        ),
        StackTrace.current,
      );
    }
    if (damaged > 0 || !data.complete) await _rewriteIndex();
  }

  /// Whether [object] can be sent to another isolate.
  static bool _canSend(Object object) {
    final port = RawReceivePort();
    try {
      port.sendPort.send(object);
      return true;
    } on ArgumentError {
      return false;
    } finally {
      port.close();
    }
  }

  /// The longest stretch of work on this isolate while the index loads,
  /// before it returns to the event loop (about 1 ms).
  static const _sliceMicroseconds = 1000;

  /// Returns to the event loop, so that frames and other events run.
  static Future<void> _yield() => Future<void>.delayed(Duration.zero);

  /// Awaited between the steps of a compaction, for tests.
  @visibleForTesting
  static Future<void> Function()? debugBetweenCompactionSteps;

  /// How many records beyond twice the number of entries the index may
  /// have before it is compacted.
  @visibleForTesting
  static int compactionSlack = 1000;

  /// The size of the buffers that hold the entries in memory, the garbage
  /// (of replaced and removed entries) above which they are compacted, and
  /// the bits of the hashes of ids and keys that are used. For tests.
  @visibleForTesting
  static void debugSetIndexLayout({
    int segmentBytes = 256 * 1024,
    int compactionThreshold = 1024 * 1024,
    int hashMask = 0xffffffff,
  }) {
    _Entries.segmentBytes = segmentBytes;
    _Entries.compactionThreshold = compactionThreshold;
    _Entries.hashMask = hashMask;
  }

  /// The index size above which it is parsed in another isolate (1 MB).
  @visibleForTesting
  static int isolateIndexBytes = 1024 * 1024;

  /// Removes the entry with [id] from the index; returns its body and
  /// headers files, or null when there is no such entry. Unpacks nothing
  /// else, so that removing many entries allocates little.
  (File, File)? _unindex(String id) {
    final pos = _entries.find(id);
    if (pos == null) return null;
    final version = _entries.versionAt(pos);
    final body = File(_dataPath(_fileName(id, _entries.extAt(pos), version)));
    final headers = _headersFile(id, version);
    _entries.remove(pos);
    _entries.compactSome();
    return (body, headers);
  }

  /// Adds [meta], replacing the entry with its id, and returns the packed
  /// entry.
  Uint8List _index(_Meta meta) {
    final packed = meta.pack();
    _entries
      ..add(packed)
      ..compactSome();
    return packed;
  }

  /// Deletes every body and writes an empty index.
  Future<void> _reset() async {
    // Scans in progress stop at their next slice.
    _generation++;
    _entries.clear();
    _replacedFiles.clear();
    _deleteQueue.clear();
    await _deleting;
    _pendingDeletes.clear();
    if (_pins.isEmpty) {
      await _emptyDirectory(Directory(_path('data')));
      await _emptyDirectory(Directory(_path('headers')));
    } else {
      // The files that reads use are deleted when the reads end.
      for (final name in ['data', 'headers']) {
        final dir = Directory(_path(name));
        await dir.create(recursive: true);
        await for (final item in dir.list()) {
          if (item is! File) continue;
          if (_pins.containsKey(item.path)) {
            _deferredDeletes.add(item.path);
          } else {
            await _delete(item);
          }
        }
      }
    }
    await Directory(_path('tmp')).create(recursive: true);
    _partials.clear();
    _partialFiles.clear();
    _partialBytes = 0;
    // Except the bodies that writers append to.
    final active = {..._partialWriters.values};
    final partialDir = Directory(_path('partial'));
    await partialDir.create(recursive: true);
    await for (final item in partialDir.list()) {
      if (item is File && !active.contains(item.path)) await _delete(item);
    }
    await _replaceIndex([_headerRecord(cipher?.id)]);
    _recordCount = 1;
  }

  /// Replaces the index file with [records], atomically, by renaming the
  /// file [tmpName] that they are written to.
  Future<void> _replaceIndex(
    List<Uint8List> records, {
    String tmpName = 'index.tmp',
  }) async {
    final tmp = File(_path(tmpName));
    final sink = openFileSink(tmp);
    records.forEach(sink.add);
    await closeFileSink(sink);
    await _retry('rename', tmp.path, () => tmp.rename(_path('index')));
  }

  /// Rewrites the index with one record per entry, at once: while the
  /// store opens, before anything else uses it, or under the journal lock
  /// when the index file was deleted (see [_restoreDirectories]).
  Future<void> _rewriteIndex({String tmpName = 'index.tmp'}) async {
    await _replaceIndex([
      _headerRecord(cipher?.id),
      for (final pos in _entries.ordered())
        _putRecordOf(_entries.packedAt(pos)),
    ], tmpName: tmpName);
    _recordCount = _entries.length + 1;
  }

  /// The index record that stores the [packed] entry.
  Uint8List _putRecordOf(Uint8List packed) {
    final cipher = this.cipher;
    if (cipher == null) return _putFrame(packed);
    return _frameBytes(cipher.encrypt(_putPayload(packed)));
  }

  /// The index record with [payload], encrypted with a [cipher].
  Uint8List _sealed(Uint8List payload) =>
      _frameBytes(cipher?.encrypt(payload) ?? payload);

  void _record(Uint8List frame) {
    _pendingRecords.add(frame);
    _scheduleFlush();
  }

  Future<void> _append(
    RandomAccessFile journal,
    List<Uint8List> records,
  ) async {
    final builder = BytesBuilder(copy: false);
    records.forEach(builder.add);
    await journal.writeFrom(builder.takeBytes());
    _recordCount += records.length;
    _compactionTail?.addAll(records);
  }

  void _scheduleFlush() {
    if (_flushTimer != null || _closed) return;
    _flushTimer = Timer(flushDelay, () {
      _flushTimer = null;
      _flushPending().catchError(_report);
    });
  }

  Future<void> _flushPending() async {
    await _journalLock.run(() async {
      final journal = _journal;
      if (journal == null) return;
      for (final MapEntry(key: id, value: time) in _pendingTouches.entries) {
        if (_entries.contains(id)) {
          _pendingRecords.add(_sealed(_touchPayload(id, time)));
        }
      }
      _pendingTouches.clear();
      final replaced = [..._replacedFiles];
      _replacedFiles.clear();
      if (_pendingRecords.isNotEmpty) {
        final records = [..._pendingRecords];
        _pendingRecords.clear();
        await _append(journal, records);
      }
      for (final path in replaced) {
        _deleteLater(File(path));
      }
    });
    if (_compaction == null &&
        !_closed &&
        _recordCount > 2 * _entries.length + compactionSlack) {
      final compaction = _compact();
      _compaction = compaction;
      try {
        await compaction;
      } finally {
        _compaction = null;
      }
    }
  }

  /// Rewrites the index with one record per entry while the store keeps
  /// working: the entries are written in small steps, and the records
  /// written in the meantime are added at the end.
  Future<void> _compact() async {
    final generation = _generation;
    final watch = Stopwatch()..start();
    // The positions stay valid while pinned. In the order of use, so that
    // reading the index links each entry at the end.
    final snapshot = _entries.ordered();
    _entries.pins++;
    final tail = _compactionTail = <Uint8List>[];
    final tmp = File(_path('index.tmp'));
    // Closed below, or in the finally block when the compaction stops.
    // ignore: close_sinks
    IOSink? sink;
    try {
      sink = openFileSink(tmp)..add(_headerRecord(cipher?.id));
      // The records are written into chunks, so that a step allocates one
      // buffer instead of an object per entry.
      const chunkBytes = 64 * 1024;
      var chunk = Uint8List(chunkBytes);
      var used = 0;
      final encrypting = cipher != null;
      for (var i = 0; i < snapshot.length; i++) {
        final sealed = encrypting
            ? _putRecordOf(_entries.packedAt(snapshot[i]))
            : null;
        final needed = sealed?.length ?? _entries.putFrameBytes(snapshot[i]);
        if (used + needed > chunk.length) {
          if (used > 0) sink.add(Uint8List.sublistView(chunk, 0, used));
          chunk = Uint8List(max(chunkBytes, needed));
          used = 0;
        }
        if (sealed != null) {
          chunk.setRange(used, used + needed, sealed);
          used += needed;
        } else {
          used = _entries.writePutFrame(snapshot[i], chunk, used);
        }
        if (i % 32 == 31 &&
            (watch.elapsedMicroseconds > _sliceMicroseconds ~/ 2 ||
                i % 512 == 511)) {
          // Lets other work run between steps.
          await yieldSlice(watch);
          await debugBetweenCompactionSteps?.call();
          if (generation != _generation) return;
          watch.reset();
        }
      }
      if (used > 0) sink.add(Uint8List.sublistView(chunk, 0, used));
      endSlice(watch);
      await _journalLock.run(() async {
        if (generation != _generation || _journal == null) return;
        final done = sink!;
        sink = null;
        tail.forEach(done.add);
        await closeFileSink(done);
        final journal = _journal;
        _journal = null;
        await journal?.close();
        try {
          await _retry('rename', tmp.path, () => tmp.rename(_path('index')));
          _recordCount = snapshot.length + tail.length + 1;
        } finally {
          _journal = await File(_path('index')).open(mode: FileMode.append);
        }
      });
    } on Object catch (error, stack) {
      _noteMissing(error);
      _report(error, stack);
    } finally {
      _compactionTail = null;
      // After clear, the entries were replaced and are not pinned.
      if (generation == _generation) _entries.pins--;
      final open = sink;
      if (open != null) {
        try {
          await open.close();
        } on Object {
          // Discarded below.
        }
        try {
          await tmp.delete();
        } on FileSystemException {
          // Removed at the next start.
        }
      }
    }
  }

  /// Deletes body files that no entry refers to (left by a crash or by a
  /// failed delete), in small steps.
  Future<void> _removeOrphans() async {
    try {
      if (cipher != null) return await _removeEncryptedOrphans();
      var count = 0;
      await for (final item in Directory(_path('data')).list()) {
        if (_closed) return;
        if (item is! File) continue;
        final name = item.uri.pathSegments.last;
        if (_isBodyFile(name) || _committing.contains(name)) continue;
        await _delete(item);
        if (++count % 50 == 0) await Future<void>.delayed(Duration.zero);
      }
      await for (final item in Directory(_path('headers')).list()) {
        if (_closed) return;
        if (item is! File) continue;
        final name = item.uri.pathSegments.last;
        if (_isHeadersFile(name) || _committing.contains(name)) continue;
        await _delete(item);
        if (++count % 50 == 0) await Future<void>.delayed(Duration.zero);
      }
    } on Object catch (error, stack) {
      _report(error, stack);
    }
  }

  /// Deletes the files that no entry refers to, for a store with a
  /// [cipher], whose file names do not tell the ids: lists the files,
  /// takes away the names of the entries (computed in slices), and deletes
  /// the rest.
  Future<void> _removeEncryptedOrphans() async {
    final generation = _generation;
    // Before listing: a file listed may be of an entry being stored.
    final written = _namesWritten = {};
    try {
      final candidates = <String>{};
      for (final dir in [_path('data'), _path('headers')]) {
        await for (final item in Directory(dir).list()) {
          if (_closed) return;
          if (item is File) candidates.add(item.path);
        }
      }
      if (candidates.isEmpty) return;
      // The positions stay valid while pinned.
      _entries.pins++;
      try {
        final watch = Stopwatch()..start();
        for (final pos in _entries.positions()) {
          final name = _versionName(
            _entries.idAt(pos),
            _entries.versionAt(pos),
          );
          candidates
            ..remove(_dataPath(name))
            ..remove(_headersPath(name));
          if (watch.elapsedMicroseconds > _sliceMicroseconds) {
            await yieldSlice(watch);
            if (_closed || generation != _generation) return;
            watch.reset();
          }
        }
        endSlice(watch);
      } finally {
        // After clear, the entries were replaced and are not pinned.
        if (generation == _generation) _entries.pins--;
      }
      var count = 0;
      for (final path in candidates) {
        if (_closed || generation != _generation) return;
        final name = File(path).uri.pathSegments.last;
        if (written.contains(name) || _committing.contains(name)) continue;
        await _delete(File(path));
        if (++count % 50 == 0) await _yield();
      }
    } finally {
      _namesWritten = null;
    }
  }

  /// The position of the entry whose files are named [base] (see
  /// [_versionName]), or null.
  int? _entryNamed(String base) {
    final dash = base.lastIndexOf('-');
    if (dash <= 0) return null;
    final pos = _entries.find(base.substring(0, dash));
    if (pos == null) return null;
    final version = _entries.versionAt(pos).toRadixString(36);
    return base.substring(dash + 1) == version ? pos : null;
  }

  /// Whether [name] is the body file of an entry: its [_versionName], with
  /// its extension after a dot.
  bool _isBodyFile(String name) {
    final dot = name.indexOf('.');
    final pos = _entryNamed(dot < 0 ? name : name.substring(0, dot));
    if (pos == null) return false;
    final ext = _entries.extAt(pos);
    final id = _entries.idAt(pos);
    return _fileName(id, ext, _entries.versionAt(pos)) == name;
  }

  /// Whether [name] is the headers file of an entry.
  bool _isHeadersFile(String name) => _entryNamed(name) != null;

  Future<void> _delete(File file) async {
    // The directory may be another store's after a fallback to memory.
    if (_fallback != null) return;
    if (_pins.containsKey(file.path)) {
      // Deleted when the reads that use it end.
      _deferredDeletes.add(file.path);
      return;
    }
    // Deleted once the index file has the version that replaced it.
    if (_replacedFiles.contains(file.path)) return;
    try {
      await _retry('delete', file.path, file.delete);
      _pendingDeletes.remove(file.path);
    } on PathNotFoundException {
      _pendingDeletes.remove(file.path);
    } on FileSystemException {
      // In use (for example by antivirus software on Windows): try later.
      _pendingDeletes.add(file.path);
    }
  }

  /// Deletes [file] in the background (see [_deleteQueue]), once no read
  /// uses it.
  void _deleteLater(File file) {
    if (_pins.containsKey(file.path)) {
      _deferredDeletes.add(file.path);
      return;
    }
    _deleteQueue.add(file.path);
    _deleting ??= _runDeletes();
  }

  /// The most files deleted at once.
  static const _deleteBatch = 16;

  /// The most files waiting to be deleted before removals wait.
  static const _deleteBacklog = 64;

  /// Completes when the batch of deletes in progress is done.
  Completer<void>? _batchDone;

  Future<void> _runDeletes() async {
    try {
      while (_deleteQueue.isNotEmpty) {
        final batch = _deleteQueue.take(_deleteBatch).toList();
        _deleteQueue.removeAll(batch);
        final done = _batchDone = Completer<void>();
        try {
          await Future.wait([
            for (final path in batch)
              _deletingNow[path] = _delete(File(path)).catchError(_report),
          ]);
        } finally {
          batch.forEach(_deletingNow.remove);
          done.complete();
        }
      }
    } finally {
      _batchDone = null;
      _deleting = null;
    }
  }

  /// Before a file is written at [path]: cancels a queued delete of it, and
  /// waits for a delete of it in progress.
  Future<void> _settle(String path) async {
    _deferredDeletes.remove(path);
    _deleteQueue.remove(path);
    await _deletingNow[path];
    _pendingDeletes.remove(path);
  }

  Future<void> _retryPendingDeletes() async {
    for (final path in _pendingDeletes.toList()) {
      await _delete(File(path));
    }
  }

  void _report(Object error, StackTrace stack) {
    final handler = onError;
    if (handler == null) return;
    try {
      handler(error, stack);
    } on Object {
      // A failing handler must not break the store.
    }
  }

  Future<void> _drop(String id) async {
    final files = _unindex(id);
    if (files == null) return;
    _record(_sealed(_deletePayload(id)));
    _deleteLater(files.$1);
    _deleteLater(files.$2);
  }

  // -------------------------------------------------------------------
  // CacheStore
  // -------------------------------------------------------------------

  @override
  Future<List<CacheEntry>> variants(String key) async {
    await _ensureReady();
    final fallback = _fallback;
    if (fallback != null) return fallback.variants(key);
    return [for (final pos in _entries.ofKey(key)) _entries.entryAt(pos)];
  }

  @override
  Future<CacheEntry?> get(String id) async {
    await _ensureReady();
    final fallback = _fallback;
    if (fallback != null) return fallback.get(id);
    final pos = _entries.find(id);
    return pos == null ? null : _entries.entryAt(pos);
  }

  /// Builds the entries a slice at a time, returning to the event loop
  /// after about half a millisecond of work.
  @override
  Future<List<CacheEntry>> entries() async {
    await _ensureReady();
    final fallback = _fallback;
    if (fallback != null) return fallback.entries();
    final generation = _generation;
    final watch = Stopwatch()..start();
    final positions = _entries.positions();
    final out = <CacheEntry>[];
    // Positions stay valid while the index is pinned, until a clear.
    _entries.pins++;
    try {
      for (final pos in positions) {
        if (watch.elapsedMicroseconds > 500) {
          await yieldSlice(watch);
          watch.reset();
          if (generation != _generation) break;
        }
        final entry = _entries.metaAt(pos).toEntry();
        // Unless it was removed or replaced meanwhile.
        if (_entries.find(entry.id) == pos) out.add(entry);
      }
      endSlice(watch);
    } finally {
      if (generation == _generation) _entries.pins--;
    }
    // Cleared or closed meanwhile: the entries built so far are gone, and
    // the entries are listed again once the clear is done.
    if (generation != _generation) {
      try {
        await _clearing;
      } on Object {
        // Reported by clear.
      }
      return _closed ? [] : entries();
    }
    return out;
  }

  /// Reads the entries from the packed index, without building them.
  @override
  Future<List<String>> findIds(bool Function(EntrySummary entry) test) async {
    await _ensureReady();
    final fallback = _fallback;
    if (fallback != null) return fallback.findIds(test);
    final generation = _generation;
    final watch = Stopwatch()..start();
    final positions = _entries.positions();
    final summary = _PackedSummary(_entries);
    final out = <String>[];
    // Positions stay valid while the index is pinned, until a clear.
    _entries.pins++;
    try {
      for (final pos in positions) {
        if (watch.elapsedMicroseconds > 500) {
          await yieldSlice(watch);
          watch.reset();
          if (generation != _generation) break;
        }
        summary.pos = pos;
        if (!test(summary)) continue;
        final id = summary.id;
        // Unless it was removed or replaced meanwhile.
        if (_entries.find(id) == pos) out.add(id);
      }
      endSlice(watch);
    } finally {
      if (generation == _generation) _entries.pins--;
    }
    return out;
  }

  /// The body file of [meta] if it has the expected size; otherwise drops
  /// the entry and returns null.
  Future<File?> _checkedBody(_Meta meta) async {
    final file = _bodyFile(meta);
    try {
      if (await file.length() == meta.storedSize) return file;
    } on FileSystemException {
      // Missing.
    }
    // Unless it was stored again meanwhile (its files are another
    // version's).
    if (_isCurrent(meta)) await _drop(meta.id);
    return null;
  }

  Future<Map<String, String>?> _readHeadersFile(_Meta meta) async {
    Uint8List bytes;
    try {
      bytes = await _headersFile(meta.id, meta.version).readAsBytes();
    } on Object {
      // Missing: the entry cannot be served (unless it was stored again
      // or removed meanwhile).
      if (_isCurrent(meta)) await _drop(meta.id);
      return null;
    }
    final cipher = this.cipher;
    if (cipher != null) {
      try {
        bytes = unbound(cipher.decrypt(bytes), meta.id);
      } on Object catch (error, stack) {
        await _undecryptable(meta, error, stack);
        return null;
      }
    }
    try {
      // The index has the latest indexed headers (an update with only
      // those does not rewrite the file).
      return {
        for (final MapEntry(:key, :value) in _decodeHeaders(bytes).entries)
          if (!CacheEntry.indexedHeaders.contains(key)) key: value,
        ..._splitHeaders(meta.headers),
      };
    } on Object {
      // Damaged: the entry cannot be served.
      if (_isCurrent(meta)) await _drop(meta.id);
      return null;
    }
  }

  /// Removes the entry of [meta] whose data failed to decrypt (unless it
  /// was replaced meanwhile), with a warning in the log.
  Future<void> _undecryptable(
    _Meta meta,
    Object error,
    StackTrace stack,
  ) async {
    _warn(
      'The cached data of ${meta.key} could not be decrypted; removed',
      error,
      stack,
    );
    if (_isCurrent(meta)) await _drop(meta.id);
  }

  void _warn(String message, [Object? error, StackTrace? stack]) => logMessage(
    enabled: logLevel,
    handler: onLog,
    package: 'net_cache',
    level: LogLevel.warning,
    message: message,
    time: DateTime.now(),
    error: error,
    stackTrace: stack,
  );

  /// Bodies of a store with a [cipher] whose stored size is at most this
  /// (256 KB) are decrypted whole before they are returned, so that one
  /// that fails to decrypt is a miss. Larger bodies are decrypted as they
  /// are read: a failure ends the body with a
  /// [NetCacheStoreCorruptedException], and the entry is removed.
  @visibleForTesting
  static int decryptWholeBytes = 256 * 1024;

  /// The body of [meta], from [start] to [end] when given; null when it is
  /// missing, or (with a [cipher]) when a small body fails to decrypt.
  ///
  /// [onClose] runs once the file was read or the read was cancelled, and
  /// at once when there is no body.
  Future<Stream<List<int>>?> _openBody(
    _Meta meta, {
    int start = 0,
    int? end,
    void Function()? onClose,
  }) async {
    final File? file;
    try {
      file = await _checkedBody(meta);
    } on Object {
      onClose?.call();
      rethrow;
    }
    if (file == null) {
      onClose?.call();
      return null;
    }
    final cipher = this.cipher;
    if (cipher == null) {
      return _readFile(file, start: start, end: end, onClose: onClose);
    }
    final body = _decrypted(meta, cipher, _readFile(file, onClose: onClose));
    if (meta.storedSize > decryptWholeBytes) {
      return start == 0 && end == null
          ? body
          : sliceBody(body, start, end ?? meta.size);
    }
    final builder = BytesBuilder();
    try {
      await for (final chunk in body) {
        builder.add(chunk);
      }
    } on NetCacheStoreCorruptedException {
      return null;
    }
    final bytes = builder.takeBytes();
    // A range asked for an entry that was stored again may end after the
    // body read (the caller sees replacedBy).
    final to = min(end ?? bytes.length, bytes.length);
    return Stream.value(Uint8List.sublistView(bytes, min(start, to), to));
  }

  /// Decrypts the [stored] body of [meta]. A failure, or a size other than
  /// the size of the body, removes the entry and ends the body with a
  /// [NetCacheStoreCorruptedException].
  Stream<List<int>> _decrypted(
    _Meta meta,
    StoreCipher cipher,
    Stream<List<int>> stored,
  ) async* {
    var length = 0;
    // Errors of reading the file are not decryption failures: they are
    // marked, and passed on as they are.
    final marked = stored.handleError(
      (Object error, StackTrace stack) =>
          Error.throwWithStackTrace(_ReadFailure(error), stack),
    );
    final binding = entryBinding(meta.id);
    var bound = 0;
    try {
      await for (final decrypted in cipher.decryptStream(marked)) {
        var chunk = decrypted;
        // The body starts with the binding to its entry.
        if (bound < entryBindingBytes) {
          final n = min(entryBindingBytes - bound, chunk.length);
          for (var i = 0; i < n; i++) {
            if (chunk[i] != binding[bound + i]) {
              throw const FormatException('The body belongs to another entry');
            }
          }
          bound += n;
          if (n == chunk.length) continue;
          chunk = chunk.sublist(n);
        }
        length += chunk.length;
        if (length > meta.size) {
          throw const FormatException('The body is longer than stored');
        }
        yield chunk;
      }
      if (bound < entryBindingBytes) {
        throw const FormatException('The body is not bound to its entry');
      }
      if (length != meta.size) {
        throw const FormatException('The body is shorter than stored');
      }
    } on _ReadFailure catch (failure, stack) {
      Error.throwWithStackTrace(failure.error, stack);
    } on Object catch (error, stack) {
      await _undecryptable(meta, error, stack);
      Error.throwWithStackTrace(
        NetCacheStoreCorruptedException(
          'The cached body of ${meta.key} could not be decrypted',
          error,
        ),
        stack,
      );
    }
  }

  @override
  Future<StoredResponse?> openRead(CacheEntry entry) async {
    await _ensureReady();
    final fallback = _fallback;
    if (fallback != null) return fallback.openRead(entry);
    return _openVersion(
      entry,
      (meta, onClose) => _openBody(meta, onClose: onClose),
    );
  }

  @override
  Future<StoredResponse?> openReadRange(
    CacheEntry entry,
    int start,
    int end,
  ) async {
    await _ensureReady();
    final fallback = _fallback;
    if (fallback != null) return fallback.openReadRange(entry, start, end);
    return _openVersion(
      entry,
      (meta, onClose) =>
          _openBody(meta, start: start, end: end, onClose: onClose),
    );
  }

  /// The headers and the body (opened with [open]) of the version of
  /// [entry]'s id stored now, reported as [StoredResponse.replacedBy] when
  /// it is not [entry]. Its files are kept while they are read, also when
  /// the entry is stored again or removed meanwhile.
  Future<StoredResponse?> _openVersion(
    CacheEntry entry,
    Future<Stream<List<int>>?> Function(_Meta meta, void Function() onClose)
    open,
  ) async {
    final meta = _metaOf(entry.id);
    if (meta == null) return null;
    final replacedBy = _replacement(entry);
    // At once, before the files can be deleted.
    final headersPath = _headersFile(meta.id, meta.version).path;
    final bodyPath = _bodyFile(meta).path;
    _pin(headersPath);
    _pin(bodyPath);
    var bodyPinned = true;
    void releaseBody() {
      if (!bodyPinned) return;
      bodyPinned = false;
      _unpin(bodyPath);
    }

    try {
      final Map<String, String>? headers;
      try {
        headers = await _readHeadersFile(meta);
      } finally {
        _unpin(headersPath);
      }
      if (headers == null) {
        releaseBody();
        return null;
      }
      await debugBeforeOpeningBody?.call();
      final body = await open(meta, releaseBody);
      if (body == null) return null;
      return StoredResponse(headers, body, replacedBy: replacedBy);
    } on Object {
      releaseBody();
      rethrow;
    }
  }

  /// Whether [meta] is still the version stored for its id.
  bool _isCurrent(_Meta meta) {
    final pos = _entries.find(meta.id);
    return pos != null && _entries.versionAt(pos) == meta.version;
  }

  @override
  Future<Map<String, String>?> readHeaders(CacheEntry entry) async {
    await _ensureReady();
    final fallback = _fallback;
    if (fallback != null) return fallback.readHeaders(entry);
    final meta = _metaOf(entry.id);
    if (meta == null) return null;
    return _readHeadersFile(meta);
  }

  _Meta? _metaOf(String id) {
    final pos = _entries.find(id);
    return pos == null ? null : _entries.metaAt(pos);
  }

  /// The entry stored now with the id of [entry], when it is another
  /// version (stored again since [entry] was read).
  CacheEntry? _replacement(CacheEntry entry) {
    final pos = _entries.find(entry.id);
    if (pos == null) return null;
    final meta = _entries.metaAt(pos);
    final same =
        meta.storedAt == entry.storedAt.millisecondsSinceEpoch &&
        meta.size == entry.size &&
        meta.digest == entry.digest;
    return same ? null : _entries.entryAt(pos);
  }

  /// The bytes of [file], or those from [start] to [end] (exclusive).
  /// [onClose] runs once the file was read or the read was cancelled.
  Stream<List<int>> _readFile(
    File file, {
    int start = 0,
    int? end,
    void Function()? onClose,
  }) {
    late final StreamController<List<int>> controller;
    var cancelled = false;
    Completer<void>? resumed;
    final done = Completer<void>();
    void wake() {
      final waiting = resumed;
      if (waiting != null && !waiting.isCompleted) waiting.complete();
    }

    Future<void> read() async {
      RandomAccessFile? handle;
      var acquired = false;
      try {
        await _files.acquire();
        acquired = true;
        // Cancelled while it waited for a file: the file is not opened.
        if (cancelled) return;
        debugFilesOpened++;
        handle = await file.open();
        if (start > 0) await handle.setPosition(start);
        var left = end == null ? null : end - start;
        var size = _firstReadChunk;
        while (!cancelled && (left == null || left > 0)) {
          if (controller.isPaused) {
            await (resumed = Completer<void>()).future;
            resumed = null;
            continue;
          }
          final chunk = await handle.read(
            left == null ? size : min(size, left),
          );
          if (cancelled || chunk.isEmpty) break;
          if (left != null) left -= chunk.length;
          controller.add(chunk);
          if (size < _maxReadChunk) size *= 2;
        }
      } on Object catch (error, stack) {
        // After a cancel, nothing listens.
        if (!cancelled) controller.addError(error, stack);
      } finally {
        try {
          await handle?.close();
        } on Object {
          // The bytes were read.
        }
        if (acquired) _files.release();
        onClose?.call();
        if (!cancelled) unawaited(controller.close());
        done.complete();
      }
    }

    // A body dropped unread gives its file back when it is collected.
    final unread = Object();
    controller = StreamController<List<int>>(
      onListen: () {
        if (onClose != null) _unread.detach(unread);
        unawaited(read());
      },
      onResume: wake,
      onCancel: () {
        cancelled = true;
        wake();
        // Once the file is closed and its slot free.
        return done.future;
      },
    );
    final stream = controller.stream;
    if (onClose != null) _unread.attach(stream, onClose, detach: unread);
    return stream;
  }

  /// Runs the `onClose` of a read whose stream was dropped unread.
  static final _unread = Finalizer<void Function()>((onClose) => onClose());

  @override
  Future<CacheWriter> openWrite(CacheEntry entry) async {
    await _ensureReady();
    final fallback = _fallback;
    if (fallback != null) return fallback.openWrite(entry);
    final name =
        '${DateTime.now().microsecondsSinceEpoch}-'
        '${_random.nextInt(1 << 32).toRadixString(16)}.part';
    return _DiskWriter(
      this,
      File('${_path('tmp')}${Platform.pathSeparator}$name'),
      id: entry.id,
    );
  }

  // -------------------------------------------------------------------
  // Partial bodies: a body file and a metadata file per key in
  // `partial/`, outside the index. Kept across restarts.
  // -------------------------------------------------------------------

  String _partialPath(String key, String suffix) =>
      '${_path('partial')}${Platform.pathSeparator}'
      '${entryId(key, const {})}$suffix';

  /// A new body file for a partial body of [key].
  File _newPartialBody(String key) =>
      File(_partialPath(key, '-${_newVersion().toRadixString(36)}.body'));

  File _partialMetaFile(String key) => File(_partialPath(key, '.json'));

  /// Reads the partial bodies; removes those whose files are damaged or
  /// incomplete.
  Future<void> _loadPartials() async {
    final dir = Directory(_path('partial'));
    await dir.create(recursive: true);
    final keep = <String>{};
    await for (final item in dir.list()) {
      // An encrypting store keeps none (they may be from before).
      if (cipher != null) break;
      if (item is! File || !item.path.endsWith('.json')) continue;
      try {
        final json = jsonDecode(await item.readAsString()) as Map;
        final entry = CacheEntry.fromJson(
          (json['entry'] as Map).cast<String, Object?>(),
        );
        // A name of this key's partial bodies (never a path elsewhere).
        final name = json['body'] as String;
        final id = entryId(entry.key, const {});
        if (!RegExp('^${RegExp.escape(id)}-[0-9a-z]+\\.body\$')
            .hasMatch(name)) {
          throw const FormatException('partial body name');
        }
        final body = File('${_path('partial')}${Platform.pathSeparator}$name');
        if (item.path != _partialMetaFile(entry.key).path ||
            await body.length() < entry.size) {
          throw const FormatException('partial body');
        }
        _partials[entry.key] = entry;
        _partialFiles[entry.key] = body.path;
        _partialBytes += entry.size;
        keep
          ..add(item.path)
          ..add(body.path);
      } on Object {
        // Damaged: deleted below.
      }
    }
    await for (final item in dir.list()) {
      if (item is File && !keep.contains(item.path)) await _delete(item);
    }
  }

  @override
  bool get keepsPartialBodies => cipher == null;

  @override
  Future<bool> keepPartial(CacheWriter writer, CacheEntry partial) async {
    await _ensureReady();
    if (_fallback != null || cipher != null || writer is! _DiskWriter) {
      await writer.abort();
      return false;
    }
    return writer._keepAsPartial(partial);
  }

  Future<bool> _storePartial(File body, CacheEntry partial) async {
    _checkOpen();
    _checkDirectory();
    final key = partial.key;
    final writer = _partialWriters[key];
    if (writer != null && writer != body.path) {
      // Another download continues the partial body of this key.
      await _delete(body);
      return false;
    }
    // A download that continued a partial body keeps its file; another
    // gets a new one, so that reads of the partial body before go on.
    final continued = writer == body.path;
    final target = continued ? body : _newPartialBody(key);
    await _dropPartial(key, keepBody: continued);
    if (target.path != body.path) {
      await _retry('rename', body.path, () => body.rename(target.path));
    }
    final meta = _partialMetaFile(key);
    final tmp = File('${meta.path}.tmp');
    try {
      await tmp.writeAsString(
        jsonEncode({
          'body': target.uri.pathSegments.last,
          'entry': partial.toJson(),
        }),
      );
      await _retry('rename', tmp.path, () => tmp.rename(meta.path));
    } on Object {
      // No partial body without its metadata.
      await _delete(target);
      rethrow;
    }
    _partials[key] = partial;
    _partialFiles[key] = target.path;
    _partialBytes += partial.size;
    return true;
  }

  @override
  Future<CacheEntry?> partialBody(String key) async {
    await _ensureReady();
    return _partials[key];
  }

  @override
  Future<List<CacheEntry>> partialBodies() async {
    await _ensureReady();
    return [..._partials.values];
  }

  @override
  Future<Stream<List<int>>?> openReadPartial(CacheEntry partial) async {
    await _ensureReady();
    final kept = _partials[partial.key];
    final path = _partialFiles[partial.key];
    if (kept == null || path == null || !_isPartial(kept, partial)) {
      return null;
    }
    // Kept while it is read, also if the partial body is removed meanwhile.
    _pin(path);
    return _readFile(
      File(path),
      end: partial.size,
      onClose: () => _unpin(path),
    );
  }

  @override
  Future<CacheWriter> openWriteAfterPartial(
    CacheEntry entry,
    CacheEntry partial,
  ) async {
    await _ensureReady();
    final kept = _partials[partial.key];
    final path = _partialFiles[partial.key];
    if (_fallback != null ||
        kept == null ||
        path == null ||
        !_isPartial(kept, partial)) {
      throw StateError('No partial body for ${partial.key}');
    }
    // The body file stays where it is (it may still be read: its bytes
    // until the end of the partial body do not change) and is appended to;
    // it is moved into place by the commit. Registered before anything
    // waits, so that a clear meanwhile keeps the file.
    _partialWriters[partial.key] = path;
    try {
      await _dropPartial(partial.key, keepBody: true);
    } on Object {
      _partialWriters.remove(partial.key);
      rethrow;
    }
    return _DiskWriter(
      this,
      File(path),
      id: entry.id,
      appendAfter: partial.size,
      partialKey: partial.key,
    );
  }

  /// Whether [kept], the partial body kept for a key, is [partial] (another
  /// download of the key replaces it with another one).
  static bool _isPartial(CacheEntry kept, CacheEntry partial) =>
      kept.storedAt.millisecondsSinceEpoch ==
          partial.storedAt.millisecondsSinceEpoch &&
      kept.etag == partial.etag &&
      kept.lastModified == partial.lastModified &&
      kept.size == partial.size;

  @override
  Future<void> removePartial(String key) async {
    await _ensureReady();
    if (_fallback != null) return;
    await _dropPartial(key);
  }

  /// Forgets the partial body of [key] and deletes its files (the body
  /// only without [keepBody]).
  Future<void> _dropPartial(String key, {bool keepBody = false}) async {
    final removed = _partials.remove(key);
    if (removed != null) _partialBytes -= removed.size;
    final body = _partialFiles.remove(key);
    await _delete(_partialMetaFile(key));
    // A writer may be appending to the body file.
    if (body != null && !keepBody && _partialWriters[key] != body) {
      await _delete(File(body));
    }
  }

  /// Moves the body [tmp] into place and indexes [entry]. [storedSize] is
  /// the size of [tmp] when it differs from the size of the body.
  Future<CacheEntry> _commit(
    File tmp,
    CacheEntry entry, {
    int? storedSize,
  }) async {
    _checkOpen();
    _checkDirectory();
    checkEntryDigest(entry);
    if (!_arePlainNames(entry.id, entry.fileExtension)) {
      throw ArgumentError.value(
        '${entry.id} ${entry.fileExtension ?? ''}',
        'entry',
        'The id must be letters, digits, "-" and "_", and the file '
            'extension 1 to 10 lower-case letters or digits',
      );
    }
    // New files: the version before stays whole, for the reads that use
    // it and for the index on disk until the new record is written.
    final version = _newVersion();
    final name = _fileName(entry.id, entry.fileExtension, version);
    final headersName = _versionName(entry.id, version);
    final target = File(_dataPath(name));
    final headers = _headersFile(entry.id, version);
    _namesWritten
      ?..add(name)
      ..add(headersName);
    _committing
      ..add(name)
      ..add(headersName);
    var moved = false;
    try {
      await _writeHeaders(entry.id, version, entry.headers);
      if (_pins.containsKey(tmp.path)) {
        // A partial body that this writer continued, which a read still
        // uses: copied, and deleted once the read ends.
        await _retry('copy', tmp.path, () => tmp.copy(target.path));
        moved = true;
        await _delete(tmp);
      } else {
        await _retry('rename', tmp.path, () => tmp.rename(target.path));
        moved = true;
      }
      final previous = _metaOf(entry.id);
      _record(
        _putRecordOf(
          _index(_Meta.of(entry, version: version, storedSize: storedSize)),
        ),
      );
      if (previous != null) {
        _replacedFiles
          ..add(_bodyFile(previous).path)
          ..add(_headersFile(previous.id, previous.version).path);
      }
      return entry;
    } on Object {
      // The new files, if any: the version before stays.
      _deleteLater(headers);
      if (moved) _deleteLater(target);
      rethrow;
    } finally {
      _committing
        ..remove(name)
        ..remove(headersName);
    }
  }

  /// Writes the headers file of [version] of [id], atomically.
  Future<void> _writeHeaders(
    String id,
    int version,
    Map<String, String> headers,
  ) async {
    final name = _versionName(id, version);
    final file = _headersFile(id, version);
    _namesWritten?.add(name);
    final tmp = File(
      '${_path('tmp')}${Platform.pathSeparator}$name.'
      '${_random.nextInt(1 << 32).toRadixString(16)}.headers',
    );
    final encoded = _encodeHeaders(headers);
    final cipher = this.cipher;
    final bytes = cipher == null ? encoded : cipher.encrypt(bound(encoded, id));
    try {
      await _retry('write', tmp.path, () => tmp.writeAsBytes(bytes));
    } on Object catch (error) {
      _noteMissing(error);
      rethrow;
    }
    try {
      await _settle(file.path);
      await _retry('rename', tmp.path, () => tmp.rename(file.path));
    } on Object catch (error) {
      _noteMissing(error);
      try {
        await tmp.delete();
      } on FileSystemException {
        // Removed at the next start.
      }
      rethrow;
    }
  }

  @override
  Future<void> update(CacheEntry entry) async {
    await _ensureReady();
    final fallback = _fallback;
    if (fallback != null) return fallback.update(entry);
    checkEntryDigest(entry);
    final before = _entries.find(entry.id);
    if (before == null) return;
    final current = _entries.metaAt(before);
    // Everything but what a touch changes in place.
    final fields = _entries.fieldsAt(before);
    if (entry.hasAllHeaders) {
      await _writeHeaders(entry.id, current.version, entry.headers);
    }
    // The entry may have been removed, replaced or updated meanwhile.
    final after = _entries.find(entry.id);
    if (after == null || !_sameBytes(_entries.fieldsAt(after), fields)) {
      // Removed or stored again meanwhile: the headers file written is of
      // a version that is gone.
      if (entry.hasAllHeaders && !_isCurrent(current)) {
        _deleteLater(_headersFile(entry.id, current.version));
      }
      return;
    }
    final updated = _Meta.of(
      entry,
      version: current.version,
      size: current.size,
      storedSize: current.storedSize,
      ext: current.ext,
      digest: current.digest,
    );
    _record(_putRecordOf(_index(updated)));
  }

  @override
  Future<void> touch(String id, DateTime time) async {
    await _ensureReady();
    final fallback = _fallback;
    if (fallback != null) return fallback.touch(id, time);
    final pos = _entries.find(id);
    if (pos == null) return;
    final ms = time.millisecondsSinceEpoch;
    _entries.touch(pos, ms);
    _pendingTouches[id] = ms;
    _scheduleFlush();
  }

  @override
  Future<void> remove(String id) async {
    await _ensureReady();
    final fallback = _fallback;
    if (fallback != null) return fallback.remove(id);
    _pendingTouches.remove(id);
    await _drop(id);
    // Removing many entries waits for the deletes now and then, so that
    // the queue stays short.
    while (_deleteQueue.length > _deleteBacklog) {
      await _batchDone?.future;
    }
  }

  @override
  Future<void> clear() async {
    await _ensureReady();
    final fallback = _fallback;
    if (fallback != null) return fallback.clear();
    _generation++;
    final clearing = _journalLock.run(() async {
      _flushTimer?.cancel();
      _flushTimer = null;
      _pendingRecords.clear();
      _pendingTouches.clear();
      final journal = _journal;
      _journal = null;
      await journal?.close();
      await _reset();
      _journal = await File(_path('index')).open(mode: FileMode.append);
    });
    _clearing = clearing;
    try {
      await clearing;
    } finally {
      if (identical(_clearing, clearing)) _clearing = null;
    }
  }

  /// The [clear] in progress, if any.
  Future<void>? _clearing;

  @override
  bool get keepsEvictionOrder => true;

  /// Takes the entries from the order the store keeps (see
  /// [CacheStore.evictionCandidates]), without sorting, and without
  /// unpacking their headers.
  @override
  Future<List<EvictionCandidate>> evictionCandidates({
    required int count,
    required DateTime now,
    Set<String> skip = const {},
  }) async {
    await _ensureReady();
    final fallback = _fallback;
    if (fallback != null) {
      return fallback.evictionCandidates(count: count, now: now, skip: skip);
    }
    final out = <EvictionCandidate>[];
    _entries.evictionOrder(count, now.millisecondsSinceEpoch, (pos) {
      final id = _entries.idAt(pos);
      if (skip.contains(id)) return false;
      out.add(_entries.candidateAt(pos, id));
      return true;
    });
    return out;
  }

  @override
  Future<int> totalBytes() async {
    await _ensureReady();
    final fallback = _fallback;
    if (fallback != null) return fallback.totalBytes();
    return _entries.bytes + _partialBytes;
  }

  @override
  Future<int> entryCount() async {
    await _ensureReady();
    final fallback = _fallback;
    if (fallback != null) return fallback.entryCount();
    return _entries.length;
  }

  /// The bytes of memory that the index of the entries takes: the
  /// buffers that hold the entries and the tables that find them (a few
  /// hundred bytes per entry). Zero when the store works in memory.
  Future<int> indexMemoryBytes() async {
    await _ensureReady();
    return _fallback == null ? _entries.memoryBytes : 0;
  }

  @override
  Future<void> flush() async {
    await _ensureReady();
    if (_fallback != null) return;
    _flushTimer?.cancel();
    _flushTimer = null;
    await _flushPending();
    await _deleting;
    await _retryPendingDeletes();
  }

  /// Returns the file of the body of [entry]. Returns null when the entry
  /// or its file is missing, when it was stored again as another version,
  /// when the store works in memory or encrypts (see [cipher]), or when
  /// [extension] differs from the extension of the stored file (the file
  /// is never renamed, because a path handed out earlier may be in use).
  /// The file is deleted when the entry is removed or stored again (see
  /// `NetCacheFiles.getFile`, which keeps it until it is released).
  Future<File?> fileFor(CacheEntry entry, {String? extension}) async {
    await _ensureReady();
    if (_fallback != null || cipher != null) return null;
    final current = _metaOf(entry.id);
    if (current == null || _replacement(entry) != null) return null;
    if (extension != null && extension != current.ext) return null;
    final file = await _checkedBody(current);
    return file != null && _isCurrent(current) ? file : null;
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    final ready = _ready;
    if (ready != null) {
      try {
        await ready;
      } on Object {
        // The store never opened.
      }
    }
    _flushTimer?.cancel();
    _flushTimer = null;
    final fallback = _fallback;
    if (fallback != null) {
      _closed = true;
      await _background;
      await _compaction;
      await _deleting;
      await _restoring;
      await _releaseLock();
      await fallback.close();
      return;
    }
    if (_journal != null) {
      try {
        await _flushPending();
      } on Object catch (error, stack) {
        _report(error, stack);
      }
      await _deleting;
      await _retryPendingDeletes();
    }
    _closed = true;
    _generation++;
    await _background;
    await _compaction;
    await _restoring;
    await _journalLock.run(() async {
      await _journal?.close();
      _journal = null;
    });
    await _releaseLock();
    // A restore in progress may have fallen back to memory.
    await _fallback?.close();
  }
}

/// An error of reading a body file, within the decryption of the body.
final class _ReadFailure {
  _ReadFailure(this.error);

  final Object error;
}

final class _DiskWriter implements StagedCacheWriter {
  _DiskWriter(
    this._store,
    this._tmp, {
    required this.id,
    this.appendAfter = 0,
    this.partialKey,
  }) : _written = appendAfter,
       _plain = _store.cipher == null ? null : StreamController() {
    // An encrypted body starts with the binding to its entry.
    _plain?.add(entryBinding(id));
  }

  final DiskStore _store;
  final File _tmp;

  /// The id of the entry that the body is for.
  final String id;

  /// The bytes already in [_tmp] (of a partial body) that the body
  /// continues.
  final int appendAfter;

  /// The key of the partial body that this writer continues.
  final String? partialKey;
  int _written;

  /// Opens the file. Not before the first bytes (or the end of the body):
  /// the partial body that the writer continues may still be read, and
  /// the read and the writer may need the same file slot.
  Future<void> get _opening => _openingFuture ??= _open();
  Future<void>? _openingFuture;
  IOSink? _sink;

  /// With a cipher: the body, which is encrypted into [_sink], and the
  /// bytes written to the file.
  final StreamController<List<int>>? _plain;
  Future<void>? _encrypting;
  int _stored = 0;
  final _pending = <List<int>>[];
  Object? _error;
  StackTrace? _errorStack;
  bool _done = false;
  bool _aborted = false;
  bool _finished = false;
  bool _holdsSlot = false;

  /// The wait for a file slot, while the file waits to open.
  Completer<void>? _slotWait;

  Future<void> _open() async {
    final wait = _slotWait = _store._files.request();
    await wait.future;
    _slotWait = null;
    _holdsSlot = true;
    if (_aborted) return;
    try {
      if (appendAfter > 0) {
        // The partial body must still be there whole: a file created
        // again would start with zeros.
        if (await _tmp.length() < appendAfter) {
          throw StateError('The partial body ${_tmp.path} is gone');
        }
        // Drops what follows the partial body, if anything.
        final handle = await _tmp.open(mode: FileMode.append);
        try {
          await handle.truncate(appendAfter);
        } finally {
          await handle.close();
        }
      }
      if (_aborted) return;
      // Closed in _closeSink().
      // ignore: close_sinks
      final sink = openFileSink(
        _tmp,
        mode: appendAfter > 0 ? FileMode.append : FileMode.write,
      );
      unawaited(sink.done.catchError(_fail));
      final plain = _plain;
      if (plain != null) {
        final encrypted = _store.cipher!.encryptStream(plain.stream);
        _encrypting = sink
            .addStream(
              encrypted.map((chunk) {
                _stored += chunk.length;
                return chunk;
              }),
            )
            .catchError(_fail);
      } else {
        for (final chunk in _pending) {
          sink.add(chunk);
        }
        _pending.clear();
      }
      _sink = sink;
    } on Object catch (error, stack) {
      _fail(error, stack);
    }
  }

  void _fail(Object error, [StackTrace? stack]) {
    _error ??= error;
    _errorStack ??= stack;
    _store._noteMissing(error);
  }

  /// Gives back the file slot, once the file is closed.
  void _releaseFile() {
    if (!_holdsSlot) return;
    _holdsSlot = false;
    _store._files.release();
  }

  /// Ends the writer: it no longer appends to the partial body it
  /// continues, and holds no file slot.
  void _release() {
    final key = partialKey;
    if (key != null) _store._partialWriters.remove(key);
    _releaseFile();
  }

  @override
  void add(List<int> chunk) {
    if (_done || _finished) throw StateError('The writer is closed.');
    if (_error != null) return;
    _written += chunk.length;
    // Opens the file at the first bytes.
    unawaited(_opening);
    final plain = _plain;
    if (plain != null) {
      // Buffered until the file is open.
      plain.add(chunk);
      return;
    }
    final sink = _sink;
    if (sink == null) {
      _pending.add(chunk);
      return;
    }
    try {
      sink.add(chunk);
    } on Object catch (error, stack) {
      _fail(error, stack);
    }
  }

  Future<void> _closeSink() async {
    final plain = _plain;
    // Never listened to when the file did not open: not awaited.
    if (plain != null) unawaited(plain.close());
    final sink = _sink;
    _sink = null;
    if (sink == null) return;
    try {
      await _encrypting;
      await closeFileSink(sink);
    } on Object catch (error, stack) {
      _fail(error, stack);
    }
  }

  Future<void>? _finishing;

  /// Takes the file slot now if the file still waits for one: the writer
  /// is ending, possibly under the cache's write lock, and must not wait
  /// for a slot that another write keeps until it gets that lock.
  void _takeSlotNow() {
    final wait = _slotWait;
    if (wait != null) _store._files.grantNow(wait);
  }

  @override
  Future<void> finishWriting() {
    _finished = true;
    final finishing = _finishing ??= _finish();
    // The response waits for its body to be written: the writer is ending,
    // and must not wait for slots that stopped reads may keep. It goes over
    // the limit, by at most maxOpenFiles files for all finishing writers.
    final wait = _slotWait;
    if (wait != null) _store._files.grantSoon(wait);
    return finishing;
  }

  Future<void> _finish() async {
    // An aborted writer that never opened its file has nothing to write.
    if (!_aborted || _openingFuture != null) await _opening;
    await _closeSink();
    _releaseFile();
  }

  @override
  Future<CacheEntry> commit(CacheEntry entry) async {
    if (_done) throw StateError('The writer is closed.');
    _done = true;
    // Started first: a writer that took no bytes opens its file here.
    final finishing = finishWriting();
    _takeSlotNow();
    try {
      await finishing;
      if (entry.id != id) {
        throw ArgumentError.value(
          entry.id,
          'entry.id',
          'must be the id of the entry the writer was opened for ($id)',
        );
      }
      final error = _error;
      if (error != null) {
        Error.throwWithStackTrace(
          NetCacheStoreException('Writing a cache file failed', error),
          _errorStack ?? StackTrace.current,
        );
      }
      return await _store._commit(
        _tmp,
        entry,
        storedSize: _plain == null ? null : _stored,
      );
    } on Object catch (error) {
      _store._noteMissing(error);
      await _deleteTmp();
      rethrow;
    } finally {
      _release();
    }
  }

  /// Keeps the bytes written so far as the partial body [partial].
  Future<bool> _keepAsPartial(CacheEntry partial) async {
    if (_done) return false;
    _done = true;
    final finishing = finishWriting();
    _takeSlotNow();
    try {
      await finishing;
      if (_error != null) {
        await _deleteTmp();
        return false;
      }
      return await _store._storePartial(_tmp, partial.copyWith(size: _written));
    } on Object catch (error) {
      _store._noteMissing(error);
      await _deleteTmp();
      rethrow;
    } finally {
      _release();
    }
  }

  @override
  Future<void> abort() async {
    if (_done) return;
    _done = true;
    _aborted = true;
    _takeSlotNow();
    try {
      await finishWriting();
    } finally {
      _release();
      await _deleteTmp();
    }
  }

  Future<void> _deleteTmp() async {
    // Unless a read uses it (a partial body that this writer continued):
    // deleted when the read ends.
    await _store._delete(_tmp);
  }
}

/// Retries a file operation that can fail for a moment on Windows when
/// another program (such as antivirus software) has the file open.
Future<T> _retry<T>(
  String operation,
  String path,
  Future<T> Function() run,
) async {
  const delays = [10, 50, 100, 250];
  for (var attempt = 0; ; attempt++) {
    try {
      final hook = DiskStore.debugBeforeFileOperation;
      if (hook != null) await hook(operation, path);
      return await run();
    } on PathNotFoundException {
      rethrow;
    } on FileSystemException {
      final retries = Platform.isWindows || DiskStore.debugRetryOnAllPlatforms;
      if (attempt >= delays.length || !retries) rethrow;
      await Future<void>.delayed(Duration(milliseconds: delays[attempt]));
    }
  }
}

final class _Semaphore {
  _Semaphore(this._permits) : _limit = _permits;

  /// The free permits; below zero while [grantNow] or [grantSoon] went
  /// over the limit.
  int _permits;
  final int _limit;
  final _waiters = Queue<Completer<void>>();

  /// The requests that [grantSoon] grants before the other waiters.
  final _soon = Queue<Completer<void>>();

  Future<void> acquire() => request().future;

  /// A permit: completes when it is granted.
  Completer<void> request() {
    final completer = Completer<void>();
    if (_permits > 0) {
      _permits--;
      completer.complete();
    } else {
      _waiters.add(completer);
    }
    return completer;
  }

  /// Grants the waiting [request] now, over the limit if no permit is
  /// free. It is given back with [release] like any other.
  void grantNow(Completer<void> request) {
    if (!_waiters.remove(request)) return;
    _permits--;
    request.complete();
  }

  /// Grants the waiting [request] now if fewer than as many permits as the
  /// limit are given over it; otherwise as soon as that holds, before the
  /// other waiters.
  void grantSoon(Completer<void> request) {
    if (!_waiters.contains(request)) return;
    if (_permits > -_limit) {
      grantNow(request);
    } else {
      _soon.add(request);
    }
  }

  void release() {
    _permits++;
    // Requests granted meanwhile by grantNow.
    while (_soon.isNotEmpty && !_waiters.contains(_soon.first)) {
      _soon.removeFirst();
    }
    if (_soon.isNotEmpty && _permits > -_limit) {
      grantNow(_soon.removeFirst());
    } else if (_permits > 0 && _waiters.isNotEmpty) {
      // Back within the limit first.
      _permits--;
      _waiters.removeFirst().complete();
    }
  }
}

final class _Lock {
  Future<void> _last = Future.value();

  Future<T> run<T>(Future<T> Function() operation) {
    final previous = _last;
    final completer = Completer<void>();
    _last = completer.future;
    return previous.then((_) => operation()).whenComplete(completer.complete);
  }
}

// Header names and values never contain a NUL character.
const _separator = '\u0000';
// Marks a Vary value whose header was absent.
const _absent = '\u0001';

// The indexed headers in a fixed order, so that only values are stored.
final _indexedNames = CacheEntry.indexedHeaders.toList()..sort();

String _joinHeaders(Map<String, String> headers) =>
    [for (final name in _indexedNames) headers[name] ?? ''].join(_separator);

Map<String, String> _splitHeaders(String joined) {
  final values = joined.split(_separator);
  if (values.length != _indexedNames.length) {
    throw const FormatException('invalid indexed headers');
  }
  return {
    for (var i = 0; i < values.length; i++)
      if (values[i].isNotEmpty) _indexedNames[i]: values[i],
  };
}

String _joinVary(Map<String, String?> vary) => [
  for (final MapEntry(:key, :value) in vary.entries) ...[key, value ?? _absent],
].join(_separator);

Map<String, String?> _splitVary(String joined) {
  final parts = joined.split(_separator);
  return {
    for (var i = 0; i + 1 < parts.length; i += 2)
      parts[i]: parts[i + 1] == _absent ? null : parts[i + 1],
  };
}

const _extensions = {
  'jpg', 'jpeg', 'png', 'gif', 'webp', 'svg', 'json', 'html', 'txt', //
  'mp4', 'mp3', 'pdf', 'bin', 'avif', 'heic', 'js', 'css', 'xml',
};

/// The same string instance for common extensions, to save memory.
String? _intern(String? ext) {
  if (ext == null) return null;
  return _extensions.lookup(ext) ?? ext;
}

DateTime _time(int milliseconds) =>
    DateTime.fromMillisecondsSinceEpoch(milliseconds, isUtc: true);

Uint8List _encodeHeaders(Map<String, String> headers) => utf8.encode(
  jsonEncode([
    for (final MapEntry(:key, :value) in headers.entries) ...[key, value],
  ]),
);

Map<String, String> _decodeHeaders(Uint8List bytes) {
  final list = utf8.decoder.fuse(json.decoder).convert(bytes)! as List;
  return {
    for (var i = 0; i + 1 < list.length; i += 2)
      list[i] as String: list[i + 1] as String,
  };
}

bool _sameBytes(Uint8List a, Uint8List b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// An entry of the packed index for [CacheStore.findIds].
final class _PackedSummary implements EntrySummary {
  _PackedSummary(this._entries);

  final _Entries _entries;
  int pos = 0;

  @override
  String get id => _entries.idAt(pos);

  @override
  String get key => _entries.keyAt(pos);

  @override
  String get url => _entries.urlAt(pos);

  @override
  bool get authorized => _entries.authorizedAt(pos);
}
