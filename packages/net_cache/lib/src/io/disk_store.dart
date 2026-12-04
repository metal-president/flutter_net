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
import '../errors.dart';
import '../keys.dart';
import '../logging.dart';
import '../memory_store.dart';
import '../slices.dart';
import '../store.dart';
import '../store_cipher.dart';

part 'disk_index.dart';

const _formatName = 'net_cache.disk';
const _formatVersion = 6;
// Bodies are read in chunks that grow from 64 KB to 1 MB: the first bytes
// arrive soon, and a large body needs few reads.
const _firstReadChunk = 64 * 1024;
const _maxReadChunk = 1024 * 1024;

/// A [CacheStore] that keeps bodies and metadata in files under a directory,
/// using only `dart:io` (no database). Not available on the web.
///
/// Each body is a file named after the SHA-256 of its key, with an extension
/// taken from the `Content-Type` or the URL, and its response headers are in
/// a small file of their own. The metadata that caching decisions need lives in
/// memory and in an append-only index file, which is compacted from time to
/// time without stopping reads and writes; each index record has a length
/// and a checksum. Writes go to a temporary file that is renamed into place,
/// so an interrupted write never leaves a broken entry. A damaged index
/// record or a missing file is discarded instead of failing.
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
  /// - [maxOpenFiles]: how many body files may be open at once (32).
  /// - [fallbackToMemory]: keep working in memory when the directory cannot be
  ///   used (locked by another instance, not writable), with a warning in the
  ///   log and a call to [onError]. False by default: the operations throw the
  ///   error (such as [NetCacheStoreLockedException]) instead, so that the
  ///   problem is not hidden. [isDiskAvailable] tells which happened.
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

  /// The keys whose partial body file a writer appends to.
  final _partialWriters = <String>{};

  final _committing = <String>{};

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
  /// be used. Known after the first operation; see [isDiskAvailable].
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

  /// The name of the body file: [_storedName], with [ext] when the store
  /// does not encrypt.
  String _fileName(String id, String? ext) {
    if (cipher != null) return _storedName(id);
    return ext == null || ext.isEmpty ? id : '$id.$ext';
  }

  File _bodyFile(_Meta meta) => File(_dataPath(_fileName(meta.id, meta.ext)));

  String _headersPath(String name) =>
      '${_path('headers')}${Platform.pathSeparator}$name';

  File _headersFile(String id) => File(_headersPath(_storedName(id)));

  /// The file that holds the body of [entry]. With a [cipher], the body in
  /// it is encrypted.
  File fileOf(CacheEntry entry) =>
      File(_dataPath(_fileName(entry.id, entry.fileExtension)));

  void _checkOpen() {
    if (_closed) throw StateError('The DiskStore is closed.');
  }

  Future<void> _ensureReady() {
    _checkOpen();
    return _ready ??= _open();
  }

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
      _fallback = MemoryStore(
        maxBytes: min(_maxBytes, 32 * 1024 * 1024),
        maxEntries: _maxEntries,
        maxUnusedAge: _maxUnusedAge,
      );
      _report(error, stack);
    }
  }

  Future<void> _releaseLock() async {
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

  /// Removes the entry with [id] and returns it, or null.
  /// Removes the entry with [id] from the index; returns the name of its
  /// body file, or null when there is no such entry. Unpacks nothing else,
  /// so that removing many entries allocates little.
  String? _unindex(String id) {
    final pos = _entries.find(id);
    if (pos == null) return null;
    final name = _fileName(id, _entries.extAt(pos));
    _entries.remove(pos);
    _entries.compactSome();
    return name;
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
    _deleteQueue.clear();
    await _deleting;
    _pendingDeletes.clear();
    await _emptyDirectory(Directory(_path('data')));
    await _emptyDirectory(Directory(_path('headers')));
    _partials.clear();
    _partialBytes = 0;
    // Except the bodies that writers append to.
    final active = {
      for (final key in _partialWriters) _partialBodyFile(key).path,
    };
    final partialDir = Directory(_path('partial'));
    await partialDir.create(recursive: true);
    await for (final item in partialDir.list()) {
      if (item is File && !active.contains(item.path)) await _delete(item);
    }
    await _replaceIndex([_headerRecord(cipher?.id)]);
    _recordCount = 1;
  }

  /// Replaces the index file with [records], atomically.
  Future<void> _replaceIndex(List<Uint8List> records) async {
    final tmp = File(_path('index.tmp'));
    final sink = tmp.openWrite();
    records.forEach(sink.add);
    await sink.flush();
    await sink.close();
    await _retry('rename', tmp.path, () => tmp.rename(_path('index')));
  }

  /// Rewrites the index with one record per entry, at once. Used while the
  /// store opens, before anything else uses it.
  Future<void> _rewriteIndex() async {
    await _replaceIndex([
      _headerRecord(cipher?.id),
      for (final pos in _entries.ordered())
        _putRecordOf(_entries.packedAt(pos)),
    ]);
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

  /// Writes [frame] to the index now, after the records waiting for the
  /// next flush.
  Future<void> _writeNow(Uint8List frame) async {
    await _journalLock.run(() async {
      final journal = _journal;
      if (journal == null) return;
      final records = [..._pendingRecords, frame];
      _pendingRecords.clear();
      await _append(journal, records);
    });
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
      if (_pendingRecords.isEmpty) return;
      final records = [..._pendingRecords];
      _pendingRecords.clear();
      await _append(journal, records);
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
      sink = tmp.openWrite()..add(_headerRecord(cipher?.id));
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
        await done.flush();
        await done.close();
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
        final id = item.uri.pathSegments.last;
        if (_entries.contains(id) || _committing.contains(id)) continue;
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
          final name = _storedName(_entries.idAt(pos));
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

  /// Whether [name] is the body file of an entry: the id, or the id and an
  /// extension after a dot.
  bool _isBodyFile(String name) {
    bool isBody(String id) {
      final pos = _entries.find(id);
      return pos != null && _fileName(id, _entries.extAt(pos)) == name;
    }

    if (isBody(name)) return true;
    final first = name.indexOf('.');
    if (first < 0) return false;
    final last = name.lastIndexOf('.');
    return isBody(name.substring(0, first)) ||
        (last != first && isBody(name.substring(0, last)));
  }

  Future<void> _delete(File file) async {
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

  /// Deletes [file] in the background (see [_deleteQueue]).
  void _deleteLater(File file) {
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
    final bodyName = _unindex(id);
    if (bodyName == null) return;
    _record(_sealed(_deletePayload(id)));
    // A commit of the same id in progress writes these files again.
    if (_committing.contains(id)) return;
    _deleteLater(File(_dataPath(bodyName)));
    _deleteLater(_headersFile(id));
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
    // Cleared or closed meanwhile: the entries built so far are gone.
    if (generation != _generation) return _closed ? [] : entries();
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
    await _drop(meta.id);
    return null;
  }

  Future<Map<String, String>?> _readHeadersFile(_Meta meta) async {
    Uint8List bytes;
    try {
      bytes = await _headersFile(meta.id).readAsBytes();
    } on Object {
      // Missing: the entry cannot be served.
      await _drop(meta.id);
      return null;
    }
    final cipher = this.cipher;
    if (cipher != null) {
      try {
        bytes = cipher.decrypt(bytes);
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
      await _drop(meta.id);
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
    final current = _metaOf(meta.id);
    if (current != null &&
        current.storedAt == meta.storedAt &&
        current.storedSize == meta.storedSize) {
      await _drop(meta.id);
    }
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
  Future<Stream<List<int>>?> _openBody(
    _Meta meta, {
    int start = 0,
    int? end,
  }) async {
    final file = await _checkedBody(meta);
    if (file == null) return null;
    final cipher = this.cipher;
    if (cipher == null) return _readFile(file, start: start, end: end);
    final body = _decrypted(meta, cipher, _readFile(file));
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
    return Stream.value(
      Uint8List.sublistView(bytes, start, end ?? bytes.length),
    );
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
    try {
      await for (final chunk in cipher.decryptStream(marked)) {
        length += chunk.length;
        if (length > meta.size) {
          throw const FormatException('The body is longer than stored');
        }
        yield chunk;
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
    final meta = _metaOf(entry.id);
    if (meta == null) return null;
    final headers = await _readHeadersFile(meta);
    if (headers == null) return null;
    final body = await _openBody(meta);
    if (body == null) return null;
    return StoredResponse(headers, body);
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
    final meta = _metaOf(entry.id);
    if (meta == null) return null;
    final headers = await _readHeadersFile(meta);
    if (headers == null) return null;
    final body = await _openBody(meta, start: start, end: end);
    if (body == null) return null;
    return StoredResponse(headers, body);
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

  /// The bytes of [file], or those from [start] to [end] (exclusive).
  Stream<List<int>> _readFile(File file, {int start = 0, int? end}) async* {
    await _files.acquire();
    RandomAccessFile? handle;
    try {
      handle = await file.open();
      if (start > 0) await handle.setPosition(start);
      var left = end == null ? null : end - start;
      var size = _firstReadChunk;
      while (left == null || left > 0) {
        final chunk = await handle.read(left == null ? size : min(size, left));
        if (chunk.isEmpty) break;
        if (left != null) left -= chunk.length;
        yield chunk;
        if (size < _maxReadChunk) size *= 2;
      }
    } finally {
      await handle?.close();
      _files.release();
    }
  }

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
    );
  }

  // -------------------------------------------------------------------
  // Partial bodies: a body file and a metadata file per key in
  // `partial/`, outside the index. Kept across restarts.
  // -------------------------------------------------------------------

  String _partialPath(String key, String suffix) =>
      '${_path('partial')}${Platform.pathSeparator}'
      '${entryId(key, const {})}$suffix';

  File _partialBodyFile(String key) => File(_partialPath(key, '.body'));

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
        final json = jsonDecode(await item.readAsString());
        final entry = CacheEntry.fromJson(json as Map<String, Object?>);
        final body = _partialBodyFile(entry.key);
        if (item.path != _partialMetaFile(entry.key).path ||
            await body.length() < entry.size) {
          throw const FormatException('partial body');
        }
        _partials[entry.key] = entry;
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
    final key = partial.key;
    final target = _partialBodyFile(key);
    if (body.path != target.path && _partialWriters.contains(key)) {
      // Another download continues the partial body of this key.
      await _delete(body);
      return false;
    }
    await _dropPartial(key, keepBody: body.path == target.path);
    if (body.path != target.path) {
      await _retry('rename', body.path, () => body.rename(target.path));
    }
    final meta = _partialMetaFile(key);
    final tmp = File('${meta.path}.tmp');
    await tmp.writeAsString(jsonEncode(partial.toJson()));
    await _retry('rename', tmp.path, () => tmp.rename(meta.path));
    _partials[key] = partial;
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
    if (kept == null || kept.size < partial.size) return null;
    return _readFile(_partialBodyFile(partial.key), end: partial.size);
  }

  @override
  Future<CacheWriter> openWriteAfterPartial(
    CacheEntry entry,
    CacheEntry partial,
  ) async {
    await _ensureReady();
    final kept = _partials[partial.key];
    if (_fallback != null || kept == null || kept.size < partial.size) {
      throw StateError('No partial body for ${partial.key}');
    }
    // The body file stays where it is (it may still be read) and is
    // appended to; it is renamed into place by the commit.
    await _dropPartial(partial.key, keepBody: true);
    _partialWriters.add(partial.key);
    return _DiskWriter(
      this,
      _partialBodyFile(partial.key),
      appendAfter: partial.size,
      partialKey: partial.key,
    );
  }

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
    await _delete(_partialMetaFile(key));
    // A writer may be appending to the body file.
    if (!keepBody && !_partialWriters.contains(key)) {
      await _delete(_partialBodyFile(key));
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
    checkEntryDigest(entry);
    final name = _fileName(entry.id, entry.fileExtension);
    final target = File(_dataPath(name));
    _namesWritten?.add(name);
    _committing
      ..add(name)
      ..add(entry.id);
    var forgotten = false;
    try {
      if (_metaOf(entry.id) != null) {
        // Replacing the files of an entry: the index forgets it first, so
        // that an app that ends before the new record is written does not
        // pair the old metadata with the new body.
        await _writeNow(_sealed(_deletePayload(entry.id)));
        forgotten = true;
      }
      await _writeHeaders(entry.id, entry.headers);
      await _settle(target.path);
      await _retry('rename', tmp.path, () => tmp.rename(target.path));
      final previous = _metaOf(entry.id);
      _record(_putRecordOf(_index(_Meta.of(entry, storedSize: storedSize))));
      if (previous != null && _fileName(previous.id, previous.ext) != name) {
        _deleteLater(_bodyFile(previous));
      }
      return entry;
    } on Object {
      if (forgotten) {
        // The index on disk no longer has the old entry, and its headers
        // may be replaced already: it goes from memory too.
        _pendingTouches.remove(entry.id);
        final bodyName = _unindex(entry.id);
        if (bodyName != null) {
          _deleteLater(File(_dataPath(bodyName)));
          _deleteLater(_headersFile(entry.id));
        }
      }
      rethrow;
    } finally {
      _committing
        ..remove(name)
        ..remove(entry.id);
    }
  }

  /// Writes the headers file of [id], atomically.
  Future<void> _writeHeaders(String id, Map<String, String> headers) async {
    final name = _storedName(id);
    _namesWritten?.add(name);
    final tmp = File(
      '${_path('tmp')}${Platform.pathSeparator}$name.'
      '${_random.nextInt(1 << 32).toRadixString(16)}.headers',
    );
    final encoded = _encodeHeaders(headers);
    await tmp.writeAsBytes(cipher?.encrypt(encoded) ?? encoded);
    try {
      await _settle(_headersFile(id).path);
      await _retry('rename', tmp.path, () => tmp.rename(_headersFile(id).path));
    } on Object {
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
    if (entry.hasAllHeaders) await _writeHeaders(entry.id, entry.headers);
    // The entry may have been removed, replaced or updated meanwhile.
    final after = _entries.find(entry.id);
    if (after == null || !_sameBytes(_entries.fieldsAt(after), fields)) {
      return;
    }
    final updated = _Meta.of(
      entry,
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
    await _journalLock.run(() async {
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
  }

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
  /// or its file is missing, when the store works in memory or encrypts
  /// (see [cipher]), or when
  /// [extension] differs from the extension of the stored file (the file
  /// is never renamed, because a path handed out earlier may be in use).
  Future<File?> fileFor(CacheEntry entry, {String? extension}) async {
    await _ensureReady();
    if (_fallback != null || cipher != null) return null;
    final current = _metaOf(entry.id);
    if (current == null) return null;
    if (extension != null && extension != current.ext) return null;
    return _checkedBody(current);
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
    await _journalLock.run(() async {
      await _journal?.close();
      _journal = null;
    });
    await _releaseLock();
  }
}

/// An error of reading a body file, within the decryption of the body.
final class _ReadFailure {
  _ReadFailure(this.error);

  final Object error;
}

final class _DiskWriter implements CacheWriter {
  _DiskWriter(this._store, this._tmp, {this.appendAfter = 0, this.partialKey})
    : _written = appendAfter,
      _plain = _store.cipher == null ? null : StreamController() {
    _opening = _open();
  }

  final DiskStore _store;
  final File _tmp;

  /// The bytes already in [_tmp] (of a partial body) that the body
  /// continues.
  final int appendAfter;

  /// The key of the partial body that this writer continues.
  final String? partialKey;
  int _written;
  late final Future<void> _opening;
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
  bool _holdsSlot = false;

  Future<void> _open() async {
    await _store._files.acquire();
    _holdsSlot = true;
    if (_aborted) return;
    try {
      if (appendAfter > 0) {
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
      final sink = _tmp.openWrite(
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
  }

  void _releaseSlot() {
    final key = partialKey;
    if (key != null) _store._partialWriters.remove(key);
    if (!_holdsSlot) return;
    _holdsSlot = false;
    _store._files.release();
  }

  @override
  void add(List<int> chunk) {
    if (_done) throw StateError('The writer is closed.');
    if (_error != null) return;
    _written += chunk.length;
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
      await sink.flush();
      await sink.close();
    } on Object catch (error, stack) {
      _fail(error, stack);
    }
  }

  @override
  Future<CacheEntry> commit(CacheEntry entry) async {
    if (_done) throw StateError('The writer is closed.');
    _done = true;
    try {
      await _opening;
      await _closeSink();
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
    } on Object {
      await _deleteTmp();
      rethrow;
    } finally {
      _releaseSlot();
    }
  }

  /// Keeps the bytes written so far as the partial body [partial].
  Future<bool> _keepAsPartial(CacheEntry partial) async {
    if (_done) return false;
    _done = true;
    try {
      await _opening;
      await _closeSink();
      if (_error != null) {
        await _deleteTmp();
        return false;
      }
      return await _store._storePartial(_tmp, partial.copyWith(size: _written));
    } on Object {
      await _deleteTmp();
      rethrow;
    } finally {
      _releaseSlot();
    }
  }

  @override
  Future<void> abort() async {
    if (_done) return;
    _done = true;
    _aborted = true;
    try {
      await _opening;
      await _closeSink();
    } finally {
      _releaseSlot();
      await _deleteTmp();
    }
  }

  Future<void> _deleteTmp() async {
    try {
      await _tmp.delete();
    } on FileSystemException {
      // Never created, or removed at the next start.
    }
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
  _Semaphore(this._permits);

  int _permits;
  final _waiters = Queue<Completer<void>>();

  Future<void> acquire() {
    if (_permits > 0) {
      _permits--;
      return Future.value();
    }
    final completer = Completer<void>();
    _waiters.add(completer);
    return completer.future;
  }

  void release() {
    if (_waiters.isNotEmpty) {
      _waiters.removeFirst().complete();
    } else {
      _permits++;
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
