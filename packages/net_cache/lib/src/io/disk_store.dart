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
import '../cache_info.dart';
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
import 'replaced_files.dart';

part 'disk_index.dart';

const _formatName = 'net_cache.disk';
const _formatVersion = 9;

/// The version of the index files of net_cache 0.1.0 and 0.2.0, which the
/// store reads and writes anew as [_formatVersion] when it opens: the same
/// records, with the Vary values themselves in place of their hashes.
const _formatVersionBefore = 8;

/// The version of the metadata of a part of a download that the store
/// keeps (see [DiskStore._readPartials]): that of net_cache 0.1.0 and
/// 0.2.0 has none, and holds the Vary values themselves.
const _partialFormatVersion = 1;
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
/// record or a missing file is discarded instead of failing. After a write
/// to the index file that failed (a full disk, for example), or when the
/// file cannot be opened again to add to it, nothing more is added to that
/// file: the next flush writes the index anew from the entries in memory,
/// in the steps of a compaction. Not to return a response that was removed
/// comes before keeping what is stored: until the index can be written
/// anew, what is stored is known in memory only, and is downloaded again
/// if the app ends before. While that fails, the store tries again by
/// itself: first after [flushDelay], then at intervals that double, of 1
/// second at least and 60 seconds at most, and after that when the store
/// changes next. [flush] and [close] (and a sign-out of the cache) try at
/// once, also a [flush] that waited for another flush whose write failed;
/// an attempt of theirs that fails widens the interval too, and the store
/// goes on from there. Like [close], a [flush] flushes once more when
/// something reached the store while it wrote. The store flushes again by
/// itself in the same way after a flush that could not tell whose the
/// directory is (its owner file could not be read), while something waits
/// to be written. Once these flushes of the store itself have ended, the next
/// change is flushed after the longest interval, once; a flush that
/// worked makes the interval [flushDelay] again. A program does not end
/// while such a flush waits (about two minutes in all; with a
/// [flushDelay] of 60 seconds or more, that delay once): a command-line
/// tool or a test calls [close] before it ends.
///
/// Each version of an entry has its own files: storing an entry again
/// writes new files, and a read goes on with the files of the version it
/// started with, which are deleted when no read uses them (a body dropped
/// unread gives them back when it is garbage-collected, and one kept
/// unread holds them until the store closes).
///
/// Only one store at a time may use a directory: the store takes a file lock,
/// and operations fail with [NetCacheStoreLockedException] when another process
/// holds it or another store of the same isolate uses the directory. A store
/// of the same isolate whose [close] started (from the start of the close
/// of its cache: see [closeStarted]) is waited for once it took the directory,
/// until it released it (10 seconds at most in all): one that had not taken it
/// yet is not. The lock is per process on Android, iOS, macOS and Linux, so
/// give each isolate its own directory. With [fallbackToMemory], a store that
/// cannot use its directory keeps working in memory instead.
///
/// The store reads its index on first use, asynchronously.
///
/// Before a removal of the cache (a sign-out or a clear, see
/// [beforeClear]), the store writes a file named `pending-clear` in its
/// directory, with the scope of the removal, and deletes it once that is
/// written: a store that finds it when it opens (an earlier run ended
/// before) removes that scope again before it returns anything.
///
/// With a [cipher], the store encrypts the bodies, the response headers
/// and the records of its index, and names its files with an HMAC of their
/// ids (see [StoreCipher]).
final class DiskStore extends CacheStore implements CloseAwareStore {
  /// Creates a store in [directory], which is created if needed and should be
  /// used by nothing else. A directory that no store has used (it has no
  /// `index` file) cannot be used when it holds an `index` that is not a file,
  /// or when one of the folders that the store empties when it opens (`data`,
  /// `files`, `headers`, `partial`, `tmp`) is not a folder, or holds a folder
  /// or a file whose name is not of the forms of the store's files (with the
  /// ids that `NetCache` gives, or with a [cipher]): the store deletes nothing
  /// there (it writes only its lock file, `lock`), and the open fails with a
  /// [NetCacheStoreException] (see [fallbackToMemory]). At a sign-out or a
  /// clear of the cache, it deletes only the files of the store's names there
  /// (see [beforeClear]).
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
  ///   problem is not hidden (except [findIds] and [partialBodies], which
  ///   return none: such a store keeps nothing, so that the cache's
  ///   `removeWhere` removes nothing from it, without an error).
  ///   [isDiskAvailable] tells which happened.
  ///   Either way, a store that could not open its directory deletes what
  ///   earlier runs stored there at a sign-out or a clear of the cache,
  ///   when it can take the directory then (see [beforeClear]; in a
  ///   directory that no store used, only the files of the store's names).
  ///   A store whose directory was deleted while it runs, and that finds
  ///   the directory locked by a store of another process when it makes it
  ///   again (or cannot write its owner file there, or cannot lock it
  ///   again for a [clear]), works in memory whatever this setting (on
  ///   Android, iOS, macOS and Linux). When it does so, it deletes the
  ///   files it wrote in the directory, by their names, and no other file:
  ///   those of its entries (of authorized responses too), the bodies of
  ///   its partial bodies and the temporary files of its writers. A file
  ///   that cannot be deleted then is logged (a warning), and tried again
  ///   at each [flush], at a sign-out or a clear of the cache (see
  ///   [beforeClear]) and when the store closes. The small metadata file
  ///   of a partial body, whose name is fixed, stays until a store opens
  ///   the directory again (it holds the URL with its query, the response
  ///   headers and whether the request was authorized, and no body).
  /// - [flushDelay]: how long metadata changes may wait before they are written
  ///   (1 second). [flush] writes them at once.
  /// - [onError]: called for errors of background work, such as a failed index
  ///   write, and when the store falls back to memory.
  /// - [logLevel], [onLog]: logging of the warnings of the store (a
  ///   fallback to memory, a file that could not be deleted, a directory
  ///   whose owner could not be checked, an index that could not be
  ///   written anew, a clear that failed, data that fails to decrypt),
  ///   in the same form as the log of `NetCache` ([LogLevel.warning];
  ///   `dart:developer` when [onLog] is null). Damaged records of the
  ///   index go to [onError].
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

  /// Called when a store releases its directory, before it closes the
  /// lock file, for tests: the release waits for the future it returns.
  @visibleForTesting
  static Future<void> Function()? debugBeforeLockRelease;

  /// Called when a store of this isolate starts to wait for the close of
  /// another one of this isolate that holds its directory, for tests.
  @visibleForTesting
  static void Function()? debugWaitsForClose;

  /// What the store holds now (file slots, files in use, writers), to tell
  /// why something waits. For tests.
  @visibleForTesting
  String get debugState =>
      'free file slots ${_files._permits} of $maxOpenFiles, '
      '${_files._waiters.length} waiting, files in use $_pins, '
      'deletes left for later $_deferredDeletes, '
      'partial writers $_partialWriters, committing $_committing, '
      'slot requests of reads ${_slotRequests.length}';

  /// How many body files reads opened (or tried to). For tests.
  @visibleForTesting
  static int debugFilesOpened = 0;

  /// Called by a read of a body file (or of a partial body) with the path
  /// of the file, before it closes the file and gives it back, for tests:
  /// the read waits for the future it returns.
  @visibleForTesting
  static Future<void> Function(String path)? debugBeforeReadClose;

  /// How many files reads use now (see [debugState]). For tests.
  @visibleForTesting
  int get debugFilesInUse => _pins.length;

  /// Makes the next write to the index file fail after this many of its
  /// bytes were written, as on a disk that fills up. For tests.
  @internal
  @visibleForTesting
  static int? debugAppendOnly;

  /// Whether the index file is open, to add records to it: not while the
  /// file has to be written anew (see [_indexStale]). For tests.
  @internal
  @visibleForTesting
  bool get debugIndexOpenForAppend => _journal != null;

  /// Whether the store is to flush by itself (see [flushDelay]). For
  /// tests.
  @internal
  @visibleForTesting
  bool get debugFlushScheduled => _flushTimer != null;

  /// How many scans pin the index of the entries now (a listing, a
  /// compaction of the index file): while there is one, the index is not
  /// compacted in memory. For tests.
  @internal
  @visibleForTesting
  int get debugIndexPins => _entries.pins;

  /// Called by a read before it opens a body, once it read the headers of
  /// the version stored now. For tests.
  @visibleForTesting
  static Future<void> Function()? debugBeforeOpeningBody;

  /// Whether a file operation that failed is retried on every platform,
  /// as it is on Windows (a rename, a delete, a copy or a write of a file
  /// that the store puts in place). For tests.
  @visibleForTesting
  static bool debugRetryOnAllPlatforms = false;

  /// Whether a file operation that failed is retried on no platform, not
  /// on Windows either, whatever [debugRetryOnAllPlatforms] says. For
  /// tests that count the attempts of a file operation, or the time
  /// between them.
  @visibleForTesting
  static bool debugRetryOnNoPlatform = false;

  /// The directory of the store.
  ///
  /// When it opens, the store resolves this path ([resolvedPath]), and from
  /// then on it makes the path of each file from the resolved one: a link on
  /// the way to the directory that leads elsewhere later, or a change of the
  /// current directory when the path is relative, does not move the store.
  /// Before that, and when it could not make or resolve the directory, it makes
  /// them from this path; so it does too when the resolved path has U+FFFD
  /// (which Windows gives in place of a name that it cannot read), and such a
  /// change then moves it. The names on the way (also those of the current
  /// directory, when the path is relative) are to be UTF-8: with another name,
  /// the store can wait for ever to open (and its clears and its close with
  /// it), and a replacement of a cache over the store in `net_image` can stop
  /// the isolate; so can, during a sign-out there with a cache that is closed
  /// meanwhile, a cache that `net_image` is given, makes or first uses, when
  /// the store is that of the closed one or of the new one.
  final Directory directory;

  /// The path of [directory] as the store resolved it when it opened
  /// (absolute, with links, `.` and `..` resolved; also when it could not
  /// use the directory then, as another store held it), or null until it
  /// has resolved it (before its first operation, for example) and when it
  /// could not make or resolve the directory. Once set, it does not change:
  /// also when a link on the way leads elsewhere later, and once the store
  /// is closed. The store keeps its files there, unless it has U+FFFD (see
  /// [directory]).
  String? get resolvedPath => _resolvedPath;
  String? _resolvedPath;

  /// [resolvedPath] once set, unless it has U+FFFD (see [_root]).
  String? _resolvedRoot;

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

  /// Whether the store could not open its directory: it works in memory
  /// since it opened, or (without [fallbackToMemory]) its operations throw
  /// what opening threw. [beforeClear] then deletes what earlier runs
  /// stored there.
  bool _directoryNotOpened = false;

  /// The widest scope of a [beforeClear] that could not delete all that it
  /// deletes, which [close] tries again; null when none is owed.
  CacheClearScope? _clearOwed;

  /// The widest scope of a [beforeClear] that could neither write anew nor
  /// delete the index file of the version before (see
  /// [_dropIndexOfVersionBefore]), which [close] tries to delete again;
  /// null when none is owed.
  CacheClearScope? _indexDropOwed;

  /// The file that marks a removal of the cache that is not written yet
  /// (see [beforeClear]): it holds the scope of that removal, and the next
  /// start removes that scope again while it is there.
  File get _markFile => File(_path('pending-clear'));

  /// The scope that [_markFile] holds; null when there is none.
  CacheClearScope? _marked;

  /// Whether [_markFile] may go once the index is written and synced, and
  /// no file of a partial body waits to be deleted again (see
  /// [clearsDone]). A [beforeClear] unsets it.
  bool _markMayGo = false;

  /// The write or the delete of [_markFile] in progress: one at a time.
  Future<void> _markWork = Future.value();

  /// Whether a [clear] started, and the store has not emptied its entries
  /// since (it failed): [_markFile] stays until it has. Not a [beforeClear]
  /// of all alone: a removal of the cache for a sign-out (a `removeWhere`
  /// with `forSignOut`) marks a removal of all too, and removes entries
  /// one by one.
  bool _clearPending = false;

  /// The files of the entries of authorized requests that the store
  /// dropped since a [beforeClear] and has not deleted yet (of all entries
  /// after a [beforeClear] of all: a removal for a sign-out removes those
  /// that it matched one by one, marked authorized or not), until
  /// [clearsDone] tells of those that it could not delete; null when no
  /// [beforeClear] came since.
  Set<String>? _removedFiles;

  /// The widest scope of the [beforeClear] calls since [_removedFiles]
  /// began: that of what [clearsDone] tells (authorized again once a clear
  /// emptied the entries).
  CacheClearScope? _removedScope;

  /// The deletion of [_sweepDirectory] in progress, if any.
  Future<void>? _sweeping;

  /// The directories of the stores open in this isolate.
  static final _openDirectories = <String>{};

  /// The deletions of [beforeClear] in progress in this isolate, by
  /// directory: a store that opens a directory waits for its deletion.
  static final _sweeps = <String, Completer<void>>{};

  /// The directories of the stores of this isolate that are closing (their
  /// [close], or that of their cache, started: see [closeStarted]), until
  /// they release them: a store that opens one of them, or deletes what is
  /// there ([_sweepDirectory]), waits for that first (see [_holderOf]).
  static final _closingDirectories = <String, Completer<void>>{};

  /// The mark of this store in [_closingDirectories], if any.
  Completer<void>? _closingMark;

  /// Whether the cache of this store started to close (see
  /// [closeStarted]).
  bool _cacheClosing = false;

  /// Notes that the cache of this store started to close: a store of this
  /// isolate that opens the directory from now on waits for the close of
  /// this one, also while the cache still ends its own work before it calls
  /// [close]. A store that is still opening notes it once it opened.
  @override
  void closeStarted() {
    _cacheClosing = true;
    _markClosing();
  }

  /// Notes that this store is closing (its [close], or that of its cache,
  /// started), while it holds its directory (see [_closingDirectories]).
  void _markClosing() {
    final canonical = _canonicalPath;
    if (canonical == null || _closingMark != null) return;
    _closingMark = _closingDirectories[canonical] ??= Completer<void>();
  }

  /// Ends the mark of [_markClosing]: the directory was released, or the
  /// close ended.
  void _endClosingMark() {
    final mark = _closingMark;
    if (mark == null) return;
    _closingMark = null;
    _closingDirectories.removeWhere((_, closing) => identical(closing, mark));
    if (!mark.isCompleted) mark.complete();
  }

  /// What a store of this isolate that takes [canonical] waits for first,
  /// or null when there is nothing: the release by a store that is closing
  /// it (see [_closingDirectories]), until [waited] reached 10 seconds (a
  /// directory that such a store still holds then is one that another
  /// store has: see [NetCacheStoreLockedException]); and, with [sweeps], a
  /// deletion of [_sweepDirectory] there. The caller asks again after each
  /// wait, and takes the directory in the same turn once there is nothing:
  /// another store that waited too may have taken it meanwhile, and started
  /// to close.
  static Future<void>? _holderOf(
    String canonical,
    Stopwatch waited, {
    required bool sweeps,
  }) {
    final closing = _closingDirectories[canonical];
    final left = const Duration(seconds: 10) - waited.elapsed;
    if (closing != null && left > Duration.zero) {
      debugWaitsForClose?.call();
      return closing.future.timeout(left, onTimeout: () {});
    }
    return sweeps ? _sweeps[canonical]?.future : null;
  }

  RandomAccessFile? _journal;
  final _journalLock = _Lock();

  /// Whether records were added to the index file since it was last
  /// synced (see [_sync]), or put in place, or are being added. A flush
  /// that the app calls ([flush], which a sign-out of the cache calls) and
  /// [close] sync it then, once they added what waits: the removals of a
  /// sign-out stay after a power loss. The flushes that the store starts
  /// by itself do not: a sync for each response stored would make storing
  /// slower.
  bool _indexUnsynced = false;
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
  final _replacedFiles = ReplacedFiles();

  /// The names of the files written while [_removeEncryptedOrphans] runs,
  /// or null.
  Set<String>? _namesWritten;

  /// Files that failed to delete, deleted again at the next flush.
  final _pendingDeletes = <String>{};

  /// Files of removed entries, deleted in the background a batch at a
  /// time, so that removing many entries does not wait for each file.
  final _deleteQueue = <String>{};
  final _deletingNow = <String, Future<void>>{};

  /// The temporary files of this store's writers that may exist.
  final _writing = <String>{};

  /// After a fallback to memory while the store ran (see [_restoreLock]):
  /// the files that this store wrote and still deletes. The directory may
  /// be another store's now, so no other file is deleted.
  Set<String>? _ownFiles;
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
  /// (see [fallbackToMemory], also for the files that the store deletes
  /// then); see [isDiskAvailable].
  bool get isUsingMemoryFallback => _fallback != null;

  /// Whether the store opened its directory and still uses it, as far as
  /// is known now: `getFile` writes its files in [transientDirectory] then
  /// (not in a directory that the store could not open, which may be
  /// another store's, or the app's).
  @internal
  bool get usesItsDirectory => !_directoryNotOpened && _fallback == null;

  /// Opens the store if needed, and returns whether it uses its directory:
  /// false when it could not open it (it works in memory, see
  /// [fallbackToMemory], or, without that, its operations throw what
  /// opening threw), and when it left it while it ran. Throws only a
  /// [StateError], once the store is closed.
  Future<bool> isDiskAvailable() async {
    _checkOpen();
    try {
      await _ensureReady();
    } on Object {
      // Opening failed, and the store does not fall back to memory.
      return false;
    }
    return _fallback == null;
  }

  /// A directory for files that are not cache entries (for example
  /// downloads that may not be stored), in the directory where the store
  /// keeps its files (see [directory]). Emptied when the store opens.
  Directory get transientDirectory => Directory(_path('files'));

  /// The path where the store keeps its files: the one that it resolved
  /// when it opened, so that a link on the way, or the current directory,
  /// that changes later does not move it (see [directory]). The path of
  /// [directory] before that, when it could not make or resolve it, and
  /// when the resolved path has U+FFFD, which Windows gives in place of a
  /// name that it cannot read: that path may lead nowhere.
  String get _root => _resolvedRoot ?? directory.path;

  String _path(String name) => '$_root${Platform.pathSeparator}$name';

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
    // Once closed, nothing is deleted from here: the file stays in the list
    // for a store that fell back to memory, which deletes its own files as
    // it closes (see _deleteOwnFilesInUse).
    if (_closed) return;
    if (_deferredDeletes.remove(path)) _deleteLater(File(path));
  }

  void _checkOpen() {
    if (_closed) throw StateError('The DiskStore is closed.');
  }

  /// Set when [close] starts.
  bool _closing = false;

  /// Like [_checkOpen], for the steps of a commit: none once [close]
  /// started, since its last flush may have run (an entry indexed then
  /// would not reach the index file).
  void _checkCommitOpen() {
    if (_closed || _closing) throw StateError('The DiskStore is closed.');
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
  /// files went are dropped when they are read. When a store of another
  /// process holds the directory, this one falls back to memory and
  /// deletes the files it wrote there (see [_fallBackToMemory]).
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
        if (_closed || _fallback != null) return;
        // An index file from before a clear that failed (see _indexStale)
        // is written anew by the next flush, in steps: not here, at once.
        if (_indexStale) {
          _scheduleFlush();
          return;
        }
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
        await _closeIndexHandle(journal);
        try {
          await _rewriteIndex();
        } finally {
          // Not an empty index without its header record, when the index
          // could not be written: the next operation tries again.
          if (await File(_path('index')).exists()) {
            await _reopenIndex();
          } else {
            _directoriesGone = true;
          }
        }
      });
    } on Object catch (error, stack) {
      _noteMissing(error);
      _report(error, stack);
    }
    // Records that a flush skipped while the directory was gone.
    if (_pendingRecords.isNotEmpty || _pendingTouches.isNotEmpty) {
      _scheduleFlush();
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
    } on PathNotFoundException {
      // Gone with the directory: locked again below. (Any other error:
      // whose the directory is cannot be told, and nothing is locked or
      // written there; see _ownsDirectory.)
    }
    final handle = await File(_path('lock')).open(mode: FileMode.append);
    try {
      await handle.lock(FileLock.exclusive);
    } on FileSystemException catch (e, stack) {
      await handle.close();
      // A store of another process opened the directory meanwhile: this
      // one no longer writes to it, and works in memory until the app
      // restarts.
      await _takenByAnotherStore(
        NetCacheStoreLockedException(directory.path, e),
        stack,
      );
      return false;
    }
    // The handle before is kept open until the store closes: it may be of
    // the same lock file (when only `owner` went), whose lock closing it
    // would release.
    _formerLockHandles.add(_lockHandle!);
    _lockHandle = handle;
    try {
      await _writeLockToken();
    } on FileSystemException catch (e, stack) {
      // Without its token (a full disk, for example), the store could not
      // tell later whether the directory is still its own: it works in
      // memory until the app restarts, as when another store holds the
      // directory, instead of locking it again at every operation.
      await _takenByAnotherStore(
        NetCacheStoreException(
          'The disk cache in ${directory.path} cannot be used: its owner '
          'file cannot be written',
          e,
        ),
        stack,
      );
      return false;
    }
    return true;
  }

  /// Works in memory from now on: a store of another process took the
  /// directory, or this one cannot record that the directory is its own.
  /// A write to the index file that is in progress (it holds the index
  /// lock) writes nothing once it comes to its bytes (see [_append]), unless
  /// it began to write them before; nothing is written after it. [close]
  /// waits until the index file is closed and the directory released.
  Future<void> _takenByAnotherStore(Object error, StackTrace stack) async {
    _fallBackToMemory(error, stack);
    // Close waits for this and is not told its failure, which goes to the
    // caller, as before.
    final given = Completer<void>();
    final before = _givingUp;
    _givingUp = before == null
        ? given.future
        : before.then((_) => given.future);
    try {
      await _journalLock.run(() async {
        await _journal?.close();
        _journal = null;
      });
      await _releaseLock();
    } finally {
      given.complete();
    }
  }

  /// What [_takenByAnotherStore] still does (it closes the index file and
  /// releases the directory), which [close] waits for. Never fails.
  Future<void>? _givingUp;

  /// Does what the store does when it finds that a store of another
  /// process took its directory. For tests; not from a
  /// [debugBeforeFileOperation] hook of an operation under the index lock
  /// (as in a clear), which it, and a close, would wait for.
  @visibleForTesting
  Future<void> debugTakenByAnotherStore() => _takenByAnotherStore(
    NetCacheStoreLockedException(directory.path),
    StackTrace.current,
  );

  /// Whether the directory is still this store's, before this one writes
  /// its records or empties its directories: after the directory was
  /// deleted, a store of another process may have made it again, and this
  /// store's file operations would go on working in it. Only reads the
  /// file `owner`, and makes or locks nothing: when it is missing or is
  /// another store's, the directory counts as gone, and the next operation
  /// restores it (see [_restoreDirectories]), which locks it again or
  /// falls back to memory.
  ///
  /// When the file is there and cannot be read (no file handle is free
  /// for a moment, for example), the store cannot tell whose the directory
  /// is. The flush or the clear then fails with that error: it writes to
  /// no index, deletes no file that may be another store's, and does not
  /// fall back to memory. A clear that fails this way deletes nothing. A
  /// flush that fails this way still deletes, by their exact names, the
  /// files of the versions that this store replaced (see
  /// [_flushPending]); the files of an entry that is removed are deleted
  /// by their names at the removal, whatever the owner file says. The
  /// next flush or clear checks again: the store starts a flush by itself
  /// while the index file has to be written anew or something waits to
  /// be written to it (see [_flushAgainLater]), and so do the next change
  /// of the store, `flush`, `clear` and a sign-out of the cache.
  Future<bool> _ownsDirectory() async {
    if (_fallback != null || _closed) return false;
    // On Windows the lock file cannot be deleted while it is open.
    if (_lockHandle == null || Platform.isWindows) return true;
    try {
      final token = await File(_path('owner')).readAsString();
      // Also the token of a store in another isolate of this process,
      // which the file lock does not exclude (each isolate needs a
      // directory of its own): the stores of one process are not told
      // apart, and none takes the directory from another at each flush.
      if (token == _lockToken || token.startsWith('$pid-')) return true;
    } on PathNotFoundException {
      // Gone with the directory.
    } on FileSystemException catch (error, stack) {
      logMessage(
        enabled: logLevel,
        handler: onLog,
        package: 'net_cache',
        level: LogLevel.warning,
        message:
            'The owner of the cache directory ${directory.path} could not '
            'be checked',
        time: DateTime.now(),
        error: error,
        stackTrace: stack,
      );
      rethrow;
    }
    _directoriesGone = true;
    return false;
  }

  /// The handles of lock files that [_restoreLock] replaced.
  ///
  /// The rule for the file `lock`: on Android, iOS, macOS and Linux a file
  /// lock belongs to the process, and closing any handle of the file in
  /// the process releases it, silently. So the file is opened only where
  /// the lock is taken ([_open], [_restoreLock], [_sweepDirectory]), its
  /// handles are closed only where the lock is given up ([_releaseLock],
  /// the end of [_sweepDirectory]; or at once, for a handle that did not
  /// get the lock), and nothing else opens it: not to
  /// read it, to take its length or to copy it. Who owns the directory is
  /// read from the file `owner` instead, and the code that lists and
  /// deletes files works in the directories below (`data`, `headers`,
  /// `tmp`, `partial`) or on the index files by their names.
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
      _resolvedPath = canonical;
      if (!canonical.contains('\u{FFFD}')) _resolvedRoot = canonical;
      // A store of this isolate that is closing holds it until it closed;
      // a store that deletes what earlier runs stored there (one that
      // could not open the directory) holds it for that time only.
      final waited = Stopwatch()..start();
      for (
        Future<void>? holder;
        (holder = _holderOf(canonical, waited, sweeps: true)) != null;
      ) {
        await holder;
      }
      // File locks do not exclude a second store in the same process.
      if (!_openDirectories.add(canonical)) {
        throw NetCacheStoreLockedException(directory.path);
      }
      _canonicalPath = canonical;
      // It, or its cache, started to close while it opened (see
      // closeStarted).
      if (_cacheClosing || _closing) _markClosing();
      final lockFile = File(_path('lock'));
      final handle = await lockFile.open(mode: FileMode.append);
      try {
        await handle.lock(FileLock.exclusive);
      } on FileSystemException catch (e) {
        await handle.close();
        throw NetCacheStoreLockedException(directory.path, e);
      }
      _lockHandle = handle;
      // A directory that no store used: not one whose folders hold what
      // is not a store's, which an open would delete (see _foreignFolder).
      if (!await _hasIndexFile()) {
        if (await _foreignFolder() case (final what, final fix)?) {
          throw NetCacheStoreException(
            'The directory ${directory.path} has no index of a disk cache, '
            'and $what: the store does not use the directory. Nothing there '
            'was deleted. Give the store a directory of its own, or $fix',
          );
        }
      }
      // The index and the parts of interrupted downloads are read while
      // the stages below run, and before the index is taken: reads only.
      // What changes the directory runs as before, one stage after the
      // other from the owner file on, so that an open that fails ends as
      // before: with the error of the same stage, and nothing changed by
      // the stages after it.
      final readingIndex = _readIndex();
      final readingPartials = _readPartials();
      try {
        await _writeLockToken();
        await Directory(_path('data')).create(recursive: true);
        await Directory(_path('headers')).create(recursive: true);
        await _emptyLeftovers(Directory(_path('tmp')));
        await _emptyLeftovers(transientDirectory);
        await _deleteIndexFilesOfEarlierRuns();
      } on Object {
        // The lock is released once the reads have ended.
        await readingIndex;
        await readingPartials;
        rethrow;
      }
      final partials = await readingPartials;
      // _load comes after the deletion of the index files of earlier runs
      // (a new index that it writes has a name of theirs), and once the
      // parts are read: its reset deletes their files and forgets them.
      final discarded = await _load(await readingIndex);
      await _loadPartials(partials, discarded: discarded);
      final clearedAgain = await _clearAgainIfMarked();
      // Not an index file that cannot be relied on, or one of the version
      // before (see _rewriteIndexOfVersionBefore): the next flush writes
      // it anew, and opens it.
      if (!_indexStale && _journal == null) {
        _journal = await _openIndexToAppend();
      }
      if (clearedAgain case (final scope, final records)?) {
        await _writeClearedAgain(scope, records);
      }
      _background = _removeOrphans();
      // Only once the store is open: a flush that started while it opened
      // could write the index of a directory that the store then did not
      // open (see _rewriteIndexOfVersionBefore).
      if (_indexStale) _scheduleFlush();
    } on Object catch (error, stack) {
      _flushTimer?.cancel();
      _flushTimer = null;
      _directoryNotOpened = true;
      await _releaseLock();
      // What the reads took is not used: every operation throws, or the
      // store works in memory.
      _entries.clear();
      _partials.clear();
      _partialFiles.clear();
      _partialBytes = 0;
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
      // Nothing of the directory is deleted: this instance wrote nothing
      // yet, and the lock is released.
      _fallBackToMemory(error, stack, logged: true, deleteOwnFiles: false);
    }
  }

  /// Works in memory from now on, after [error] made the directory
  /// unusable; logs a warning unless the caller [logged] one.
  void _fallBackToMemory(
    Object error,
    StackTrace stack, {
    bool logged = false,
    bool deleteOwnFiles = true,
  }) {
    // Once only: a lock may be found taken twice at the same time.
    if (_fallback != null) return;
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
    // Compactions and scans stop, and nothing more is written to the
    // index, which may be another store's.
    _generation++;
    _flushTimer?.cancel();
    _flushTimer = null;
    _pendingRecords.clear();
    _pendingTouches.clear();
    if (!deleteOwnFiles) {
      _ownFiles = {};
      _entries.clear();
      _partials.clear();
      _partialFiles.clear();
      _partialBytes = 0;
      _report(error, stack);
      return;
    }
    // From now on, only the files that this store wrote are deleted, by
    // their exact names: the directory may be another store's. (The files
    // of the entries read from the index, of earlier runs, are this
    // store's too: a store of another process that took the index finds
    // them missing, and downloads them again.)
    final own = _ownFiles = {
      ..._writing,
      ..._deferredDeletes,
      ..._deleteQueue,
      ..._pendingDeletes,
      ..._replacedFiles,
      ..._partialFiles.values,
      // The partial bodies that writers continue: no longer in
      // _partialFiles, and of a writer only once it is made.
      ..._partialWriters.values,
      for (final name in _committing) ...[_dataPath(name), _headersPath(name)],
    };
    // The files of the entries are deleted now, those of authorized
    // responses included: everything is served from memory from now on, so
    // no file of the directory is read again (those that reads still use
    // go when the reads end).
    final stale = <String>{
      ..._deleteQueue,
      ..._pendingDeletes,
      ..._replacedFiles,
      ..._partialFiles.values,
    };
    for (final pos in _entries.positions()) {
      final meta = _entries.metaAt(pos);
      stale
        ..add(_bodyFile(meta).path)
        ..add(_headersFile(meta.id, meta.version).path);
    }
    // Never the metadata files of partial bodies, whose names are fixed.
    stale.removeWhere(_isFixedName);
    own
      ..addAll(stale)
      ..removeWhere(_isFixedName);
    _replacedFiles.clear();
    _pendingDeletes.clear();
    _entries.clear();
    _partials.clear();
    _partialFiles.clear();
    _partialBytes = 0;
    for (final path in stale) {
      _deleteLater(File(path));
    }
    _report(error, stack);
  }

  /// After a fallback to memory: records [paths], files that this store
  /// wrote, as its own, and deletes them (never those of fixed names).
  void _deleteOwn(Iterable<String> paths) {
    final own = _ownFiles;
    if (own == null) return;
    for (final path in paths) {
      if (_isFixedName(path)) continue;
      own.add(path);
      _deleteLater(File(path));
    }
  }

  /// After a fallback to memory: the file at [path] is deleted, and no
  /// longer this store's to delete (a store that took the directory may
  /// write one of that name), unless this store wrote it again while the
  /// delete ran and asked for its delete again (see [_deleteOwn]).
  void _deletedOwn(String path) {
    if (_deleteQueue.contains(path) || _deferredDeletes.contains(path)) {
      return;
    }
    _ownFiles?.remove(path);
  }

  /// The folders that the store empties when it opens, and the forms of
  /// the names of the files that it keeps in each: those of the versions
  /// of entries ([_versionName], with an extension in `data`), of partial
  /// bodies and their metadata, of the files being written in `tmp`, and of
  /// the files of `getFile` in `files` (the [transientDirectory]). The ids
  /// in the names are those that `NetCache` gives (64 hex digits), or
  /// HMACs of the ids with a cipher: a store used directly with other ids
  /// has files of other names.
  static final _ownNames = {
    'data': RegExp(r'^[0-9a-f]{64}-[0-9a-z]+(?:\.[0-9A-Za-z]+)?$'),
    'headers': RegExp(r'^[0-9a-f]{64}-[0-9a-z]+$'),
    'partial': RegExp(r'^[0-9a-f]{64}(?:-[0-9a-z]+\.body|\.json(?:\.tmp)?)$'),
    'tmp': RegExp(
      r'^(?:[0-9]+-[0-9a-f]+\.part|[0-9a-f]{64}-[0-9a-z]+\.[0-9a-f]+\.headers)$',
    ),
    'files': RegExp(
      r'^(?:[0-9a-f]{64}|[0-9a-f]{32})-[0-9a-z]+-[0-9a-z]+'
      // With `.part` while it is being written.
      r'(?:\.[0-9A-Za-z]+)?(?:\.part)?$',
    ),
  };

  /// Whether the directory has an index file: a store used it. (Not a
  /// folder of that name.)
  Future<bool> _hasIndexFile() async =>
      await FileSystemEntity.type(_path('index'), followLinks: false) ==
      FileSystemEntityType.file;

  /// What is wrong with an "index" that is not a file, or with the first of
  /// the folders that the store empties when it opens ([_ownNames]) that
  /// is not a folder, or that holds a folder or a file whose name is not
  /// of the forms of the store's files (nor of those that a system writes
  /// in the folders that it shows, see
  /// [_isSystemFile]), with how many of them it holds and the name of one,
  /// and what the app can do about it; null when there is none. A
  /// directory that no store used (it has no index file) and has one is
  /// not opened, and a sign-out deletes only the store's files there (see
  /// [_deleteStoredFiles]): it may be a directory of the app, whose own
  /// folders have these names. In one that a store used, the folders are
  /// the store's.
  Future<(String what, String fix)?> _foreignFolder() async {
    // Called when no index file is there: an "index" that is not a file
    // (a folder of the app, for example) is not the store's either.
    if (await FileSystemEntity.type(_path('index'), followLinks: false) !=
        FileSystemEntityType.notFound) {
      return ('"index" in it is not a file', 'move "index" away');
    }
    for (final MapEntry(key: name, value: form) in _ownNames.entries) {
      final path = _path(name);
      final type = await FileSystemEntity.type(path, followLinks: false);
      if (type == FileSystemEntityType.notFound) continue;
      if (type != FileSystemEntityType.directory) {
        return ('"$name" in it is not a folder', 'move "$name" away');
      }
      String? first;
      var count = 0;
      await for (final item in Directory(path).list(followLinks: false)) {
        final itemName = item.path.substring(path.length + 1);
        if (item is File &&
            (form.hasMatch(itemName) || _isSystemFile(itemName))) {
          continue;
        }
        first ??= itemName;
        count++;
      }
      if (first != null) {
        final items = count == 1 ? '1 item that is' : '$count items that are';
        return (
          'its folder "$name" holds $items not the cache\'s (such as '
              '"$first")',
          'empty the folder "$name"',
        );
      }
    }
    return null;
  }

  /// Whether [name] is that of a file that a system writes in the folders
  /// that it shows (macOS: `.DS_Store`, and those whose names start with
  /// `._`; Windows: `Thumbs.db`, `desktop.ini`): such a file does not make
  /// a folder of the store another's (see [_foreignFolder]), and goes as
  /// the other files there do.
  static bool _isSystemFile(String name) =>
      name == '.DS_Store' ||
      name == 'Thumbs.db' ||
      name == 'desktop.ini' ||
      name.startsWith('._');

  /// Whether [path] is of a file whose name another store uses as well:
  /// the metadata file of a partial body (a body file may end in `.json`
  /// too, and is this store's own).
  bool _isFixedName(String path) =>
      path.startsWith('${_path('partial')}${Platform.pathSeparator}') &&
      (path.endsWith('.json') || path.endsWith('.json.tmp'));

  /// Releases the directory: closes the lock file. Calls that come while
  /// a release is in progress wait for it.
  Future<void> _releaseLock() =>
      _releasing ??= _releaseLockOnce().whenComplete(() => _releasing = null);

  /// The release of the directory in progress (see [_releaseLock]).
  Future<void>? _releasing;

  Future<void> _releaseLockOnce() async {
    final formers = [..._formerLockHandles];
    _formerLockHandles.clear();
    for (final former in formers) {
      try {
        await former.close();
      } on Object {
        // Ignore: the handle is being discarded.
      }
    }
    final canonical = _canonicalPath;
    _canonicalPath = null;
    final handle = _lockHandle;
    _lockHandle = null;
    try {
      if (handle == null) return;
      final hook = debugBeforeLockRelease;
      if (hook != null) await hook();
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
    } finally {
      // Only once the handle is closed: a store of this isolate that
      // opened the directory while it was closing would have its lock
      // released by that close (a lock belongs to the process).
      if (canonical != null) _openDirectories.remove(canonical);
      _endClosingMark();
    }
  }

  /// Deletes [dir] with what is in it, and makes it again. Returns false
  /// when the delete failed (files in use, a directory that refuses, or a
  /// directory that was missing): what is left in it is no longer used.
  Future<bool> _emptyDirectory(Directory dir) async {
    var emptied = true;
    try {
      await _retry('delete', dir.path, () => dir.delete(recursive: true));
    } on FileSystemException {
      // Missing (nothing is left then), or not deleted.
      emptied = false;
    }
    await dir.create(recursive: true);
    return emptied;
  }

  /// Empties [dir] of what earlier runs left there ([_emptyDirectory]):
  /// nothing to do when it is there and empty, as it mostly is.
  Future<void> _emptyLeftovers(Directory dir) async {
    try {
      if (await dir.list().isEmpty) return;
    } on FileSystemException {
      // Missing, or not a directory: as below.
    }
    await _emptyDirectory(dir);
  }

  /// How many files a clear could not delete: those in the directories of
  /// [left], which could not be emptied, and those that were deleted one
  /// by one and wait to be tried again (see [_pendingDeletes], empty when
  /// the clear began).
  Future<int> _countLeftAfterClear(List<Directory> left) async {
    var count = _pendingDeletes.length;
    for (final dir in left) {
      try {
        await for (final item in dir.list()) {
          if (item is File) count++;
        }
      } on FileSystemException {
        // Not counted.
      }
    }
    return count;
  }

  /// Tells, once for a clear, how many files could not be deleted (see
  /// [_countLeftAfterClear]): to [onError] and to the log, with their
  /// number and no name (a clear goes on and returns, since no entry
  /// names them any more).
  Future<void> _reportLeftAfterClear(List<Directory> left) async {
    await _retryLaterLeftByClear(left);
    final count = await _countLeftAfterClear(const []);
    // Nothing is left.
    if (count == 0) return;
    final message =
        'After a clear, $count files of the disk cache in ${directory.path} '
        'could not be deleted. No entry names them any more. The store '
        'tries again to delete them when the app calls flush, at a '
        'sign-out, when it closes, and up to 16 at a time at the flushes '
        'that it starts by itself (not the metadata file of a part). Those '
        'that are not parts of interrupted downloads and are still there '
        'are deleted when the store is opened next; while a part is left, '
        'the next start of the app may continue that download';
    // Not complete: a part that is left may be continued, for the next
    // user too; the files that no entry names are not returned, and stay
    // on the disk until a delete tried again works, at the latest until
    // the next start.
    final error = NetCacheStoreException.incompleteClear(
      message,
      CacheClearScope.all,
    );
    logMessage(
      enabled: logLevel,
      handler: onLog,
      package: 'net_cache',
      level: LogLevel.warning,
      message: error.message,
      time: DateTime.now(),
    );
    _report(error, StackTrace.current);
  }

  /// Puts the files that a clear left in the directories of [left], which
  /// it could not empty, with the deletes to try again (see
  /// [_retryPendingDeletes]): once the empty index is written, no entry
  /// names them, and they are deleted while the store runs, and not just
  /// when it is opened next. Not a file that an entry names, nor one of a
  /// version being stored: a clear that waited for its directory to be
  /// restored can empty it after a later clear ended, and the versions
  /// stored meanwhile are indexed.
  Future<void> _retryLaterLeftByClear(List<Directory> left) async {
    for (final dir in left) {
      final data = dir.path == _path('data');
      try {
        await for (final item in dir.list()) {
          if (item is! File) continue;
          final name = item.uri.pathSegments.last;
          if (_isCommitting(item.path) ||
              (data ? _isBodyFile(name) : _isHeadersFile(name))) {
            continue;
          }
          _pendingDeletes.add(item.path);
        }
      } on FileSystemException {
        // Not listed: deleted when the store is opened next.
      }
    }
  }

  /// What a clear that could not write its empty index tells of the files
  /// that it could not delete either: their number, in the log alone. The
  /// caller of the clear gets its failure, so [onError] gets nothing; and
  /// the index file still names the entries of those files, so nothing is
  /// said about what is read (see [_indexStale]).
  Future<void> _logLeftByFailedClear(List<Directory> left) async {
    final count = await _countLeftAfterClear(left);
    if (count == 0) return;
    logMessage(
      enabled: logLevel,
      handler: onLog,
      package: 'net_cache',
      level: LogLevel.warning,
      message:
          'A clear of the disk cache in ${directory.path} failed: its index '
          'could not be written, and $count files could not be deleted',
      time: DateTime.now(),
    );
  }

  /// Reads the index file and parses it (into [_entries], or, for a large
  /// one, in another isolate), for [_load]: returns what it found, or the
  /// error that it met. Changes nothing in the directory, and never
  /// throws.
  Future<_IndexRead> _readIndex() async {
    final file = File(_path('index'));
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
      return (data: parsed, failure: null);
    } on Object catch (error, stack) {
      return (data: null, failure: (error, stack));
    }
  }

  /// Takes the index that [_readIndex] [read], and returns whether it
  /// discarded it ([_reset], which deletes every stored file and part):
  /// when it is missing, cannot be read, is not valid, or is of another
  /// format. Tells of damaged or undecryptable records, and writes the
  /// index anew when it is damaged, incomplete or of the version before.
  Future<bool> _load(_IndexRead read) async {
    if (read.failure case (final error, final stack)?) {
      switch (error) {
        case PathNotFoundException():
          break;
        case FileSystemException():
          _report(
            NetCacheStoreCorruptedException(
              'The cache index could not be read',
              error,
            ),
            stack,
          );
        case FormatException():
          _report(
            NetCacheStoreCorruptedException(
              'The cache index is not valid',
              error,
            ),
            stack,
          );
        default:
          // Where it was met.
          Error.throwWithStackTrace(error, stack);
      }
      await _reset();
      return true;
    }
    final data = read.data!;
    if (!data.valid) {
      // Empty, or another format or version: discard the old cache.
      await _reset();
      return true;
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
    if (data.migrated) {
      await _rewriteIndexOfVersionBefore();
    } else if (damaged > 0 || !data.complete) {
      await _rewriteIndex();
    }
    return false;
  }

  /// Writes anew, in the form of this version, the index file of the
  /// version before that [_readIndex] read (see [_formatVersionBefore]), whose
  /// Vary values are the values themselves. No record is ever added to
  /// that file: a store that read it then would take the hashes that
  /// those records hold for values, and hash them again. When it cannot
  /// be written now, the store opens all the same and adds nothing to it
  /// until a flush has written it anew (see [_indexStale]); if the app
  /// ends before, the next start reads the file of the version before
  /// again.
  Future<void> _rewriteIndexOfVersionBefore() async {
    try {
      await _rewriteIndex();
    } on FileSystemException catch (error, stack) {
      _indexOfVersionBefore = true;
      // The flush that writes it anew is scheduled once the store is
      // open (see _open), not now: the directory may yet not be opened.
      _markIndexStale(schedule: false);
      _report(
        NetCacheStoreException(
          'The index of the disk cache in ${directory.path} is of an '
          'earlier version, and could not be written in the form of this '
          'version: nothing is added to the index file until it can be, and '
          'the store tries again at each flush',
          error,
        ),
        stack,
      );
    }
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
  static Future<void> _yield() => afterEventLoop();

  /// Awaited between the steps of a compaction, for tests.
  @visibleForTesting
  static Future<void> Function()? debugBetweenCompactionSteps;

  /// The longest interval between two attempts of the store itself to
  /// write an index anew that cannot be written (see [_indexStale]). For
  /// tests.
  @internal
  @visibleForTesting
  static Duration debugIndexRetryLimit = const Duration(seconds: 60);

  /// The shortest interval after such an attempt failed. For tests.
  @internal
  @visibleForTesting
  static Duration debugIndexRetryStart = const Duration(seconds: 1);

  /// Awaited before records are added to the index file (with its path),
  /// for tests: throwing a [FileSystemException] simulates a write that
  /// fails.
  @internal
  @visibleForTesting
  static Future<void> Function(String path)? debugBeforeIndexAppend;

  /// Awaited by a flush right before it waits for the lock under which it
  /// adds what waits to the index file, for tests: a flush that holds the
  /// lock (see [debugBeforeIndexAppend]) goes first, and so does one that
  /// takes the lock meanwhile.
  @internal
  @visibleForTesting
  static Future<void> Function()? debugFlushWaitsForIndexLock;

  /// Awaited before the store closes the handle that it added records to
  /// the index file with, for tests: throwing a [FileSystemException]
  /// simulates a closing that fails.
  @internal
  @visibleForTesting
  static Future<void> Function()? debugBeforeIndexCloses;

  /// Awaited before the index file is opened to add records to it, for
  /// tests: throwing a [FileSystemException] simulates a file that cannot
  /// be opened.
  @internal
  @visibleForTesting
  static Future<void> Function()? debugBeforeIndexOpens;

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

  /// Deletes every body and writes an empty index. With [clearing], for a
  /// clear: the files that cannot be deleted are then told in one report
  /// (see [_reportLeftAfterClear]). A store that discards its index when
  /// it opens tells of no clear.
  Future<void> _reset({bool clearing = false}) async {
    // No wait from here to the emptying of the entries below: a clear
    // counts on it (see _clearIfOwned).
    // Scans in progress stop at their next slice.
    _generation++;
    // The files of this store that the reset drops from its records: they
    // are deleted if the store falls back to memory meanwhile, since the
    // reset then stops.
    final dropped = <String>{
      ..._deleteQueue,
      ..._replacedFiles,
      ..._partialFiles.values,
    };
    for (final pos in _entries.positions()) {
      final meta = _entries.metaAt(pos);
      dropped
        ..add(_bodyFile(meta).path)
        ..add(_headersFile(meta.id, meta.version).path);
    }
    bool stopped() {
      if (_fallback == null) return false;
      _deleteOwn(dropped);
      return true;
    }

    _entries.clear();
    // The removal of a clear is in memory now; it tells of the files that
    // it leaves itself.
    _clearPending = false;
    _removedFiles?.clear();
    // What is dropped from now on is no longer of that removal of all (a
    // removal for a sign-out that runs ends once a clear worked).
    if (_removedScope == CacheClearScope.all) {
      _removedScope = CacheClearScope.authorized;
    }
    _replacedFiles.clear();
    _deleteQueue.clear();
    await _deleting;
    _pendingDeletes.clear();
    // After a fallback to memory meanwhile, the directory may be another
    // store's (here and below).
    if (stopped()) return;
    // The directories that could not be emptied: told once the empty
    // index is written, when nothing names their files any more.
    final left = <Directory>[];
    if (_pins.isEmpty && _committing.isEmpty) {
      final data = Directory(_path('data'));
      if (!await _emptyDirectory(data)) left.add(data);
      if (stopped()) return;
      final headers = Directory(_path('headers'));
      if (!await _emptyDirectory(headers)) left.add(headers);
    } else {
      // The files that reads use are deleted when the reads end, and the
      // files of a version that is being stored stay: it is stored after
      // the reset.
      for (final name in ['data', 'headers']) {
        if (stopped()) return;
        final dir = Directory(_path(name));
        await dir.create(recursive: true);
        await for (final item in dir.list()) {
          if (stopped()) return;
          if (item is! File) continue;
          if (_isCommitting(item.path)) continue;
          if (_pins.containsKey(item.path)) {
            _deferredDeletes.add(item.path);
          } else {
            await _delete(item, summarized: clearing);
          }
        }
      }
    }
    if (stopped()) return;
    await Directory(_path('tmp')).create(recursive: true);
    _partials.clear();
    _partialFiles.clear();
    _partsLeft.clear();
    _partialBytes = 0;
    // Except the bodies that writers append to.
    final active = {..._partialWriters.values};
    final partialDir = Directory(_path('partial'));
    await partialDir.create(recursive: true);
    await for (final item in partialDir.list()) {
      if (item is File && !active.contains(item.path)) {
        await _delete(item, summarized: clearing);
      }
    }
    if (stopped()) return;
    try {
      await _replaceIndex([_headerRecord(cipher?.id)]);
    } on Object {
      // Not of a directory that the store left meanwhile.
      if (clearing && _fallback == null) await _logLeftByFailedClear(left);
      rethrow;
    }
    _recordCount = 1;
    // Not of a directory that the store left while it wrote the index.
    if (stopped()) return;
    if (clearing) await _reportLeftAfterClear(left);
  }

  /// A file for a new index, under a name of this store only: a store of
  /// another process that took the directory (see [_restoreLock]) never
  /// writes it, and this store can always delete it. Those of earlier runs
  /// are deleted when the store opens.
  File _newIndexFile() =>
      File(_path('index.${_random.nextInt(1 << 32).toRadixString(16)}.tmp'));

  /// Deletes the files of new indexes that earlier runs left (see
  /// [_newIndexFile]; `index.tmp` and `index.restored` of 0.1.0).
  Future<void> _deleteIndexFilesOfEarlierRuns() async {
    final pattern = RegExp(r'^index\.(?:[0-9a-f]+\.tmp|tmp|restored)$');
    await for (final item in Directory(_root).list()) {
      if (item is File && pattern.hasMatch(item.uri.pathSegments.last)) {
        await _deleteNow(item.path);
      }
    }
  }

  /// Makes [tmp] the index, unless the store works in memory: the index may
  /// be another store's then. The one place that replaces the index file,
  /// and the only check for a fallback that comes while a compaction or a
  /// rewrite of the index closes its files.
  Future<bool> _installIndex(File tmp) async {
    var refused = false;
    try {
      await _retry('rename', tmp.path, () async {
        // As late as it can be checked.
        if (_fallback != null) {
          refused = true;
          return tmp;
        }
        return tmp.rename(_path('index'));
      });
    } on Object {
      await _deleteNow(tmp.path);
      rethrow;
    }
    if (refused) {
      await _deleteNow(tmp.path);
    } else {
      // Synced before it was put in place.
      _indexUnsynced = false;
      _indexOfVersionBefore = false;
    }
    return !refused;
  }

  /// Replaces the index file with [records], atomically, by renaming the
  /// file that they are written to, once that file is synced (see
  /// [_sync]).
  Future<void> _replaceIndex(List<Uint8List> records) async {
    final tmp = _newIndexFile();
    final sink = openFileSink(tmp);
    var length = 0;
    for (final record in records) {
      sink.add(record);
      length += record.length;
    }
    try {
      await closeFileSink(sink);
      final handle = await _openNewIndexAgain(tmp, length);
      try {
        await _sync(handle);
      } finally {
        await _closeQuietly(handle);
      }
    } on Object {
      await _deleteNow(tmp.path);
      rethrow;
    }
    await _installIndex(tmp);
  }

  /// Opens [file], a new index file that a sink wrote [length] bytes to
  /// and closed, again: to sync it, and to add to it. Throws a
  /// [PathNotFoundException] when the file is gone: when its directory
  /// was deleted, or deleted and made again, in between (the open then
  /// made an empty file, which the caller deletes with the name).
  Future<RandomAccessFile> _openNewIndexAgain(File file, int length) async {
    final handle = await file.open(mode: FileMode.append);
    int found;
    try {
      found = await handle.length();
    } on Object {
      await _closeQuietly(handle);
      rethrow;
    }
    if (found == length) return handle;
    await _closeQuietly(handle);
    throw PathNotFoundException(
      file.path,
      const OSError('The new index file was deleted'),
      'Cannot sync the new index file',
    );
  }

  /// Closes [handle] of a new index file. A failure is ignored: the file
  /// is deleted, or the failure that the caller tells came first; a
  /// rename that follows fails on Windows when the file is still open.
  Future<void> _closeQuietly(RandomAccessFile handle) async {
    try {
      await handle.close();
    } on Object {
      // See above.
    }
  }

  /// Syncs the file of [handle] (the index file, or a new one) to the
  /// disk: what was written to it is kept after a power loss. Not on
  /// macOS and iOS, where Dart syncs with `fsync` and not `F_FULLFSYNC`:
  /// the disk may still hold the bytes in its cache, and lose them. Nor
  /// the name of a new index file that a rename put in place: the
  /// directory is not synced (Dart cannot open a directory as a file),
  /// so the index from before can come back after a power loss.
  ///
  /// Only where a sign-out, or the app, needs what was written to stay
  /// (see [_indexUnsynced]): not in the flushes that the store starts by
  /// itself after each change. Not tried again after a failure: the bytes
  /// may then be lost although a second attempt reports none.
  Future<void> _sync(RandomAccessFile handle) async {
    await debugBeforeFileOperation?.call('sync', handle.path);
    await handle.flush();
  }

  /// Rewrites the index with one record per entry, at once: while the
  /// store opens, before anything else uses it, or under the journal lock
  /// when the index file was deleted (see [_restoreDirectories]).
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

  Future<void> _append(
    RandomAccessFile journal,
    List<Uint8List> records,
  ) async {
    final builder = BytesBuilder(copy: false);
    records.forEach(builder.add);
    // From the first byte on: what this adds may not be on the disk until
    // it is synced, and the mark of a removal does not go while it is
    // written (see _unmarkIfDone), when the records of that removal are no
    // longer among those that wait.
    _indexUnsynced = true;
    await debugBeforeIndexAppend?.call(journal.path);
    // A store that gave up the directory meanwhile writes nothing there:
    // it may be another store's now.
    if (_fallback != null) return;
    final bytes = builder.takeBytes();
    final part = debugAppendOnly;
    if (part != null) {
      debugAppendOnly = null;
      await journal.writeFrom(bytes, 0, min(part, bytes.length));
      throw FileSystemException('No space left on device', journal.path);
    }
    await journal.writeFrom(bytes);
    _recordCount += records.length;
    _compactionTail?.addAll(records);
  }

  void _scheduleFlush() {
    if (_flushTimer != null || _closed) return;
    _flushTimer = Timer(_flushDelayNow, () {
      _flushTimer = null;
      final flushing = _flushPending(ownAfter: _rewritesFailed)
          .catchError(_reportFlushFailure);
      _retryingSome ??= flushing
          .then((_) => _retrySomePendingDeletes())
          .whenComplete(() => _retryingSome = null);
    });
  }

  /// The deletes that a flush that the store started by itself tries again
  /// (see [_retrySomePendingDeletes]): [close] waits for them.
  Future<void>? _retryingSome;

  /// Tries again up to [_deleteBatch] of the deletes that failed, after a
  /// flush that the store started by itself, and puts them at the end of
  /// the list: the next such flush tries the others first. A delete that
  /// fails on Windows waits for its retries, about 0.4 s, so not all of
  /// them: [flush] and [close] try them all.
  Future<void> _retrySomePendingDeletes() async {
    if (_closing ||
        _closed ||
        _fallback != null ||
        _directoryNotOpened ||
        _directoriesGone ||
        _restoring != null) {
      return;
    }
    final some = _pendingDeletes.take(_deleteBatch).toList();
    for (final path in some) {
      _pendingDeletes
        ..remove(path)
        ..add(path);
    }
    await Future.wait([
      for (final path in some)
        // Not when it was deleted, or written again, meanwhile; nor the
        // metadata file of a part, whose name a part stored again uses.
        if (_pendingDeletes.contains(path) && !_isFixedName(path))
          _delete(File(path), again: true).catchError(_report),
    ]);
  }

  /// When the store flushes by itself after a change: after [flushDelay],
  /// or, while the index cannot be written anew (see [_indexStale]) or
  /// the store cannot tell whose the directory is (see [_ownsDirectory]),
  /// after an interval that doubles with each flush that failed so (see
  /// [_flushAgainLater]), from [debugIndexRetryStart] at least (1 second,
  /// also for a shorter [flushDelay]) up to [debugIndexRetryLimit] (60
  /// seconds; a longer [flushDelay] stays): an attempt writes the whole
  /// index. [flush] and [close] do not wait.
  Duration get _flushDelayNow => _staleIndexRetryDelay ?? flushDelay;

  /// After an attempt to write the index anew failed, or a flush that
  /// could not tell whose the directory is: the next interval.
  void _widenStaleIndexRetry() {
    final limit = debugIndexRetryLimit;
    if (flushDelay >= limit) return;
    final start = debugIndexRetryStart;
    final doubled = _flushDelayNow * 2;
    final next = doubled > start ? doubled : start;
    _setStaleIndexRetry(next < limit ? next : limit);
  }

  /// After a flush that could not do what it is for (the index could not
  /// be written anew, or the store could not tell whose the directory
  /// is): the store flushes again by itself after the next, longer
  /// interval, also when nothing changes it meanwhile. Not after the
  /// flush that followed the longest interval: then the next change of
  /// the store starts the next one.
  void _flushAgainLater() {
    final last = _flushDelayNow >= debugIndexRetryLimit;
    _widenStaleIndexRetry();
    if (!last) _scheduleFlush();
  }

  /// Whether a flush has something to do for the index file: write it
  /// anew, or add what waits to it.
  bool get _flushIsOwed => _indexStale || _somethingWaits;

  /// Whether records or times of reads wait to be added to the index
  /// file.
  bool get _somethingWaits =>
      _pendingRecords.isNotEmpty || _pendingTouches.isNotEmpty;

  /// Sets the interval of the store's own flushes (null: [flushDelay]). A
  /// flush that waits (after a change during the attempt that just ended)
  /// waits the new interval. A flush whose timer had already run out, and
  /// that still waits for [_ownsDirectory] when an attempt fails: when the
  /// attempt was one to write the index anew, it makes none at once, and
  /// leaves it to the flush after the new interval (see [_flushPending]);
  /// when the directory could not be checked, it is not held back, and
  /// checks once more at once.
  void _setStaleIndexRetry(Duration? delay) {
    _staleIndexRetryDelay = delay;
    if (_flushTimer == null) return;
    _flushTimer!.cancel();
    _flushTimer = null;
    _scheduleFlush();
  }

  /// Reports the failure of a flush that the store started by itself (its
  /// timer, its close). An index that cannot be written anew (see
  /// [_replaceStaleIndex]) is told once while the failure lasts, not at
  /// each flush.
  void _reportFlushFailure(Object error, StackTrace stack) {
    if (identical(error, _staleIndexFailure)) {
      if (_staleIndexReported) return;
      _staleIndexReported = true;
    }
    _report(error, stack);
  }

  /// The index file was written from the entries in memory.
  void _indexWritten() {
    _indexStale = false;
    _setStaleIndexRetry(null);
    _staleIndexFailure = null;
    _staleIndexLogged = false;
    _staleIndexReported = false;
  }

  /// Writes the index file anew from the entries in memory, while it is
  /// stale (see [_indexStale]): in the steps of a compaction, so that a
  /// large index does not hold up the event loop. Throws when the file
  /// could not be written or put in place, or could not be opened to add
  /// to it afterwards (the failure then says "could not be written
  /// again" too): the index stays stale, and the next flush tries again.
  Future<void> _replaceStaleIndex() => _replacingIndex ??= () async {
    try {
      await _compact(stale: true);
      // Stopped before its file was in place, and the index file is
      // still to be written anew (a clear that failed before it emptied
      // anything stops what is in progress, and marks nothing): the store
      // tries again as after an attempt that failed.
      if (_indexStale && _fallback == null) {
        _rewritesFailed++;
        _flushAgainLater();
      }
    } on Object catch (error, stack) {
      final failure = _staleIndexFailure = NetCacheStoreException(
        'The index of the disk cache in ${directory.path} could not be '
        'written again after a clear or a write to it that failed, after '
        'it could not be opened to add to it, or after the store found it '
        'in the form of an earlier version: nothing is added to the index '
        'file until it can be',
        error,
      );
      if (!_staleIndexLogged) {
        _staleIndexLogged = true;
        logMessage(
          enabled: logLevel,
          handler: onLog,
          package: 'net_cache',
          level: LogLevel.warning,
          message: failure.message,
          time: DateTime.now(),
          error: error,
          stackTrace: stack,
        );
      }
      _rewritesFailed++;
      _flushAgainLater();
      Error.throwWithStackTrace(failure, stack);
    } finally {
      _replacingIndex = null;
    }
  }();

  /// Writes what waits to the index file. With [sync], syncs the file
  /// afterwards when anything was added to it since its last sync (see
  /// [_indexUnsynced]); a sync that fails is a failure of the write.
  ///
  /// [ownAfter] is given by a flush that the store started by itself (its
  /// timer): [_rewritesFailed] when it started. When an attempt to write
  /// the index anew failed since, that failure set the next attempt after
  /// an interval: this flush makes no attempt then, and only deletes the
  /// files of the versions replaced so far, as a flush whose attempt
  /// failed does. Each failure is one attempt, and widens the interval
  /// once. Without [compact], it starts no compaction (see
  /// [_flushRestoring]).
  Future<void> _flushPending({
    bool sync = false,
    int? ownAfter,
    bool compact = true,
  }) async {
    // A store that could not open its directory writes nothing to it, at
    // close too: the index there may be another store's now, and what it
    // read of it before it failed may be what a sign-out removed since
    // (see _open and beforeClear).
    if (_directoryNotOpened) return;
    // Not to the index of a store of another process (see _ownsDirectory),
    // and no compaction, which only a flush starts: the next operation
    // restores the directory, and writes the index from the entries.
    final bool owned;
    try {
      owned = await _ownsDirectory();
    } on FileSystemException {
      // Whose the directory is cannot be told: the index is not written.
      // The files of the versions that this store replaced go all the
      // same, as they do when the records cannot be written (see below):
      // the index file still names those versions, and one of them may
      // be what a sign-out meant to remove. They are deleted by their
      // exact names, which no file of another store has: the name of a
      // version ends with a random number of 48 bits, chosen at each
      // write (see _newVersion).
      _deleteReplacedFiles();
      // What this flush was for is written by a later one, which the
      // store starts by itself: when nothing waits, none.
      if (_flushIsOwed) _flushAgainLater();
      rethrow;
    }
    if (!owned) return;
    // An index file that cannot be relied on is written anew first:
    // nothing is appended to it (see _indexStale).
    if (_indexStale && _fallback == null && !_closed) {
      if (ownAfter != null && ownAfter != _rewritesFailed) {
        _deleteReplacedFiles();
        // (After the longest interval, none waits: this flush came from a
        // change, which starts the next one.)
        _scheduleFlush();
        return;
      }
      try {
        await _replaceStaleIndex();
      } on Object {
        // The index file stays as it is, and may name versions that were
        // replaced since: their files go all the same, as above.
        _deleteReplacedFiles();
        rethrow;
      }
    }
    final beforeLock = debugFlushWaitsForIndexLock;
    if (beforeLock != null) await beforeLock();
    await _journalLock.run(() async {
      final journal = _journal;
      if (journal == null || _fallback != null) return;
      for (final MapEntry(key: id, value: time) in _pendingTouches.entries) {
        if (_entries.contains(id)) {
          _pendingRecords.add(_sealed(_touchPayload(id, time)));
        }
      }
      _pendingTouches.clear();
      // Those replaced so far. They stay in the list while the records
      // are written, for a fallback to memory meanwhile, which deletes the
      // files of the list.
      final replaced = [..._replacedFiles];
      try {
        if (_pendingRecords.isNotEmpty) {
          final records = [..._pendingRecords];
          _pendingRecords.clear();
          try {
            await _append(journal, records);
          } on Object {
            await _abandonIndexFile(journal);
            rethrow;
          }
        }
        if (sync && _indexUnsynced) {
          try {
            await _sync(journal);
          } on Object {
            // What was added may not be on the disk, and a sync of the
            // same file that worked later would not tell whether it is:
            // the index is written anew, as after a failed write.
            await _abandonIndexFile(journal);
            rethrow;
          }
          _indexUnsynced = false;
        }
      } finally {
        // Also when the records could not be written (a full disk): the
        // index file may then still name a version before, and a store
        // that opens it must find no file of that version rather than
        // serve it, since it may be one that a sign-out meant to remove.
        // (It then drops the entry at its first read.)
        _replacedFiles.removeAll(replaced);
        for (final path in replaced) {
          _deleteLater(File(path));
        }
      }
      // The flush ran to its end: the flushes of the store itself come
      // after the usual interval again, after ones that could not tell
      // whose the directory is (see _flushAgainLater). (Nothing to do
      // while nothing failed; an index written anew has done it.)
      if (!_indexStale && _staleIndexRetryDelay != null) {
        _setStaleIndexRetry(null);
      }
    });
    // No compaction while the index file cannot be relied on: the attempt
    // that writes it anew is its compaction, and a compaction that began
    // now would put the entries of this moment in place of an index
    // written anew later, without what that attempt dropped (see
    // _takeEntriesForNewIndex). This condition is enough because of two
    // things, which have to stay so: from here to the lines of _compact
    // that take the generation and the entries there is no await; and the
    // index is only marked under the index lock, with an advance of the
    // generation (see _markIndexStale), which stops a compaction that
    // began before the mark.
    if (compact &&
        _compaction == null &&
        !_closed &&
        !_indexStale &&
        _fallback == null &&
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

  /// Opens the index file, to add records to it.
  Future<RandomAccessFile> _openIndexToAppend() async {
    await debugBeforeIndexOpens?.call();
    return File(_path('index')).open(mode: FileMode.append);
  }

  /// Opens the index file again to add records to it, after a file was
  /// put in its place (a compaction, a clear, the directories of the
  /// store made again). When it cannot be opened, nothing can be added to
  /// it: the next flush writes the index anew, and opens it (see
  /// [_indexStale]). (An attempt to write a marked index anew opens its
  /// file itself: see [_compact].)
  Future<void> _reopenIndex() async {
    try {
      _journal = await _openIndexToAppend();
    } on Object {
      _markIndexStale();
      rethrow;
    }
  }

  /// Marks the index file as one that cannot be relied on (see
  /// [_indexStale]), and has the store flush by itself, which writes the
  /// index anew: also when nothing changes the store afterwards (unless
  /// not to [schedule] it: the caller does, later). A
  /// compaction in progress stops, however the file came to be marked: it
  /// began from the entries of before, and would put them in place of the
  /// index written anew, without what the records dropped since say (see
  /// [_takeEntriesForNewIndex]).
  void _markIndexStale({bool schedule = true}) {
    // Newly marked: the attempts start after the usual interval, also
    // when flushes that could not tell whose the directory is had widened
    // it (see _flushAgainLater). Not when the index is marked already:
    // the attempts in progress keep their intervals, and their end.
    if (!_indexStale && _staleIndexRetryDelay != null) {
      _setStaleIndexRetry(null);
    }
    _indexStale = true;
    _indexMarks++;
    _generation++;
    if (schedule) _scheduleFlush();
  }

  /// After a write to the index file failed: the file lacks the records
  /// of that write (a removal among them, perhaps), or has a part of
  /// them, after which nothing that is added can be read. It is not added
  /// to any more: the next flush writes the index anew from the entries
  /// in memory (see [_indexStale]). A compaction in progress stops (see
  /// [_markIndexStale]).
  Future<void> _abandonIndexFile(RandomAccessFile journal) async {
    _markIndexStale();
    _journal = null;
    await _closeIndexHandle(journal);
  }

  /// Closes [handle], through which the store added records to the index
  /// file and which it lets go of. A closing that fails is ignored:
  /// nothing more is written through the handle, and the store goes on to
  /// open the file again, or to write the index anew.
  Future<void> _closeIndexHandle(RandomAccessFile? handle) async {
    if (handle == null) return;
    try {
      await debugBeforeIndexCloses?.call();
      await handle.close();
    } on Object {
      // Let go of.
    }
  }

  /// Deletes the files of the versions that were replaced and waited for
  /// the index file to have the versions after them: when a flush cannot
  /// write the index, the file may still name those versions, and a store
  /// that opens it must find no file of them rather than serve them (it
  /// drops such an entry at its first read). A file that cannot be deleted
  /// is tried again as other files are (see [_delete]).
  void _deleteReplacedFiles() {
    final replaced = [..._replacedFiles];
    _replacedFiles.removeAll(replaced);
    for (final path in replaced) {
      _deleteLater(File(path));
    }
  }

  /// The entries, in the order of use, for an index file that is written
  /// anew in place of one that cannot be relied on (see [_indexStale]),
  /// taken together with what waited to be added to the index file: the
  /// records and the times of reads that wait are dropped, because the
  /// entries of this moment have what they say, whether the attempt that
  /// writes them works or a later one does. What is queued afterwards,
  /// while the file is written, waits as before, and is added after the
  /// new file.
  ///
  /// Not `async`, on purpose: no `await` can stand between taking the
  /// entries and emptying the two, so no change of the store can come
  /// between them, which would be neither in the new file nor added
  /// after it. Only an attempt to write such an index anew calls this: a
  /// compaction leaves what waits alone, since its file may not take the
  /// place of the index.
  List<int> _takeEntriesForNewIndex() {
    final entries = _entries.ordered();
    _pendingRecords.clear();
    _pendingTouches.clear();
    return entries;
  }

  /// Rewrites the index with one record per entry while the store keeps
  /// working: the entries are written in small steps, and the records
  /// written in the meantime are added at the end.
  ///
  /// With [stale], the index file is one that cannot be relied on (see
  /// [_indexStale]): no record was added to it since, so there is none
  /// to add at the end. The records and the times of reads that waited
  /// when this starts are dropped (see [_takeEntriesForNewIndex]); those
  /// queued while this runs are appended by the flush, once the new file
  /// is in place. The file is not opened again when the new one cannot
  /// take its place. Throws then, and when the new file is in place and
  /// cannot be opened to add to it (the index stays marked).
  Future<void> _compact({bool stale = false}) async {
    final generation = _generation;
    final watch = Stopwatch()..start();
    // The positions stay valid while pinned. In the order of use, so that
    // reading the index links each entry at the end.
    final snapshot = stale ? _takeEntriesForNewIndex() : _entries.ordered();
    _entries.pins++;
    final pinnedAt = _entries.clears;
    // The records written in the meantime, for a compaction. The rewrite
    // of a stale index has none (see below) and leaves the list alone: a
    // compaction can start while that rewrite is stopping, after a clear
    // that succeeded meanwhile, and the list is then that compaction's.
    final tail = stale ? null : _compactionTail = <Uint8List>[];
    final tmp = _newIndexFile();
    // Closed below, or in the finally block when the compaction stops.
    // ignore: close_sinks
    IOSink? sink;
    // The new file, open again to add what was added to the index file
    // meanwhile, and to sync it; closed as the sink above.
    RandomAccessFile? handle;
    try {
      final header = _headerRecord(cipher?.id);
      sink = openFileSink(tmp)..add(header);
      // What the sink got, to tell the file when it is opened again.
      var length = header.length;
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
          length += used;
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
      length += used;
      endSlice(watch);
      // The entries are written, and synced (see _sync), before the index
      // lock is taken: the sync of a large file can take long, and the
      // flushes wait for that lock, those of a sign-out too. What was
      // added to the index file meanwhile is written and synced under the
      // lock, below.
      final written = sink;
      sink = null;
      try {
        await closeFileSink(written);
      } on Object {
        // Not written whole (a full disk, for example): not left behind.
        await _deleteNow(tmp.path);
        rethrow;
      }
      try {
        handle = await _openNewIndexAgain(tmp, length);
      } on Object {
        await _deleteNow(tmp.path);
        rethrow;
      }
      // From here on, deleted in the finally block when it is not put in
      // place.
      if (generation != _generation) return;
      await _sync(handle);
      if (generation != _generation) return;
      await _journalLock.run(() async {
        if (generation != _generation) return;
        // An attempt to write a marked index anew puts no file in place
        // once the index is no longer marked: a clear that succeeded has
        // put its own index in place, and records may have been added to
        // that one since. The generation does not tell this, although a
        // clear advances it: an attempt that began during the clear,
        // after the clear emptied the entries (its last advance), has the
        // generation of after it. Such an attempt took no entry; when
        // flushes waited for the index lock ahead of it, one of them has
        // appended what was stored right after the clear, which the
        // attempt's empty file would replace. So this line is needed
        // beside the check of the generation.
        if (stale && !_indexStale) return;
        // Without a journal there is no index file to replace, unless the
        // file is the stale one, which has none (and stays stale until
        // this ends: nothing else writes it meanwhile).
        if (!stale && _journal == null) return;
        // Nothing was appended to a stale file meanwhile.
        final added = tail ?? const <Uint8List>[];
        final done = handle!;
        if (added.isNotEmpty) {
          final builder = BytesBuilder(copy: false);
          added.forEach(builder.add);
          // A failure: the file is deleted in the finally block.
          await done.writeFrom(builder.takeBytes());
          await _sync(done);
        }
        handle = null;
        try {
          await done.close();
        } on Object {
          await _deleteNow(tmp.path);
          rethrow;
        }
        final journal = _journal;
        _journal = null;
        await _closeIndexHandle(journal);
        var installed = false;
        try {
          if (await _installIndex(tmp)) {
            installed = true;
            _recordCount = snapshot.length + added.length + 1;
          }
        } finally {
          // Not the index of another store, after a fallback to memory.
          // Nor the file from before the clear, when the new one could
          // not take its place.
          if (_fallback == null && (!stale || installed)) {
            if (stale) {
              // Not through _reopenIndex: the index is still marked, and
              // a failure to open it is the failure of this attempt (see
              // _replaceStaleIndex), after which the store tries again
              // as after any other, and stops after the longest interval.
              _journal = await _openIndexToAppend();
              // Written anew, and open: no longer stale.
              _indexWritten();
            } else {
              await _reopenIndex();
            }
          }
        }
      });
    } on Object catch (error, stack) {
      _noteMissing(error);
      if (stale) rethrow;
      _report(error, stack);
    } finally {
      if (tail != null) _compactionTail = null;
      // Not when the index was emptied meanwhile, which dropped the pin.
      // (A clear that failed before it emptied anything has advanced the
      // generation all the same.)
      if (_entries.clears == pinnedAt) _entries.pins--;
      final open = sink;
      final file = handle;
      if (open != null || file != null) {
        try {
          await open?.close();
        } on Object {
          // Discarded below.
        }
        try {
          await file?.close();
        } on Object {
          // Discarded below.
        }
        await _deleteNow(tmp.path);
      }
    }
  }

  /// Deletes body files that no entry refers to (left by a crash or by a
  /// failed delete), in small steps. Stops, with nothing told, when the
  /// store is emptied, falls back to memory, finds its index file
  /// unreliable or closes meanwhile (see [_orphansStopped]): a clear
  /// empties the directories itself (and a listing in progress may find
  /// them gone), and after a fallback the directory may be another
  /// store's. The next start of the store deletes what is left.
  Future<void> _removeOrphans() async {
    final generation = _generation;
    try {
      if (cipher != null) return await _removeEncryptedOrphans();
      var count = 0;
      for (final dir in ['data', 'headers']) {
        await for (final item in Directory(_path(dir)).list()) {
          if (_orphansStopped(generation)) return;
          if (item is! File) continue;
          final name = item.uri.pathSegments.last;
          final named = dir == 'data'
              ? _isBodyFile(name)
              : _isHeadersFile(name);
          if (named || _committing.contains(name)) continue;
          await _delete(item);
          if (++count % 50 == 0) await afterEventLoop();
        }
      }
    } on Object catch (error, stack) {
      if (_orphansStopped(generation)) return;
      _report(error, stack);
    }
  }

  /// Whether the deletion of the files that no entry refers to, which
  /// began at [generation], stops (see [_removeOrphans]).
  bool _orphansStopped(int generation) =>
      _closed || _fallback != null || generation != _generation;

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
          if (_orphansStopped(generation)) return;
          if (item is File) candidates.add(item.path);
        }
      }
      if (candidates.isEmpty) return;
      // The positions stay valid while pinned.
      _entries.pins++;
      final pinnedAt = _entries.clears;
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
        // Not when the index was emptied meanwhile, which dropped the pin.
        // (A clear that failed before it emptied anything has advanced the
        // generation all the same.) As things are, the index is not
        // emptied while this scan, entries() or findIds() holds its pin:
        // a clear empties it only after file operations that it waits
        // for, and the scan reaches its next slice, and gives its pin
        // back, before they end. The condition does not rely on that.
        if (_entries.clears == pinnedAt) _entries.pins--;
      }
      var count = 0;
      for (final path in candidates) {
        if (_orphansStopped(generation)) return;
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

  /// Deletes [file], unless a read uses it ([inUse]: also then) or the
  /// index file still names it. With [summarized], the caller tells the
  /// deletes that failed in one report (see [_reportLeftAfterClear]), and
  /// each one is logged at the debug level.
  Future<void> _delete(
    File file, {
    bool summarized = false,
    bool inUse = false,
    bool again = false,
  }) async {
    // After a fallback to memory, the directory may be another store's:
    // only the store's own files are deleted. (A second defence: what is
    // deleted after a fallback is chosen by _deleteOwn and by the list
    // made in _fallBackToMemory, which leave out every other file.)
    if (_fallback != null && !(_ownFiles?.contains(file.path) ?? false)) {
      return;
    }
    if (!inUse && _pins.containsKey(file.path)) {
      // Deleted when the reads that use it end.
      _deferredDeletes.add(file.path);
      return;
    }
    // Deleted once the index file has the version that replaced it.
    if (_replacedFiles.contains(file.path)) return;
    try {
      await _retry('delete', file.path, file.delete);
      _pendingDeletes.remove(file.path);
      _removedFiles?.remove(file.path);
      _deletedOwn(file.path);
    } on PathNotFoundException catch (error, stack) {
      _pendingDeletes.remove(file.path);
      _removedFiles?.remove(file.path);
      _deletedOwn(file.path);
      _logDelete(file.path, error, stack);
    } on FileSystemException catch (error, stack) {
      // Tried again, and taken off the list meanwhile (by a clear, or a
      // write of the same name): not put back.
      if (again && !_pendingDeletes.contains(file.path)) return;
      // After a fallback to memory, an own file stays in _ownFiles, and
      // is tried again at a flush, a removal and the close (see
      // _retryOwnFiles, which tells their number). Before, it is tried
      // again too, since the file may be in use (for example by antivirus
      // software on Windows): logged the first time.
      if (_fallback != null || _pendingDeletes.add(file.path)) {
        _logDelete(file.path, error, stack, summarized: summarized);
      }
    }
  }

  /// Logs a delete that failed: at [LogLevel.debug] when the file was
  /// gone already, which is no harm, or when the caller tells the failed
  /// deletes in one report ([summarized]), and as a warning otherwise.
  void _logDelete(
    String path,
    FileSystemException error,
    StackTrace stack, {
    bool summarized = false,
  }) {
    final gone = error is PathNotFoundException;
    logMessage(
      enabled: logLevel,
      handler: onLog,
      package: 'net_cache',
      level: gone || summarized ? LogLevel.debug : LogLevel.warning,
      message: gone
          ? 'A cache file to delete was gone already: $path'
          : 'A cache file could not be deleted: $path',
      time: DateTime.now(),
      error: error,
      stackTrace: stack,
    );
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

  /// The batches of [_runDeletes] started, and those that ended.
  int _batchesStarted = 0;
  int _batchesEnded = 0;

  Future<void> _runDeletes() async {
    try {
      while (_deleteQueue.isNotEmpty) {
        final batch = _deleteQueue.take(_deleteBatch).toList();
        _deleteQueue.removeAll(batch);
        final done = _batchDone = Completer<void>();
        _batchesStarted++;
        try {
          await Future.wait([
            for (final path in batch)
              _deletingNow[path] = _delete(File(path)).catchError(_report),
          ]);
        } finally {
          batch.forEach(_deletingNow.remove);
          _batchesEnded++;
          done.complete();
        }
      }
    } finally {
      _batchDone = null;
      _deleting = null;
    }
  }

  /// Waits for the deletes in the background that are queued or in
  /// progress now, not for those queued later ([_deleting] goes on until
  /// the queue is empty, which removals that go on, as those of a trim,
  /// may keep from happening). The queue goes in the order it was filled,
  /// a batch at a time: what it holds now is in the batches up to the
  /// last one counted here.
  Future<void> _deletesQueuedNow() async {
    final last =
        _batchesStarted +
        (_deleteQueue.length + _deleteBatch - 1) ~/ _deleteBatch;
    while (_batchesEnded < last) {
      // None in progress: the queue is empty.
      final done = _batchDone;
      if (done == null) return;
      await done.future;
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
    // Several at a time, as in the background (see _runDeletes): a delete
    // that fails on Windows waits for its retries, about 0.4 s.
    final paths = _pendingDeletes.toList();
    for (var i = 0; i < paths.length; i += _deleteBatch) {
      await Future.wait([
        for (final path in paths.skip(i).take(_deleteBatch))
          // Not when it was deleted, or written again, meanwhile.
          if (_pendingDeletes.contains(path))
            _delete(File(path), again: true).catchError(_report),
      ]);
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
    final removed = _removedFiles;
    final all = _removedScope == CacheClearScope.all;
    final pos = removed == null || all ? null : _entries.find(id);
    final recorded =
        removed != null && (all || (pos != null && _entries.authorizedAt(pos)));
    final files = _unindex(id);
    if (files == null) return;
    _record(_sealed(_deletePayload(id)));
    if (recorded) {
      removed
        ..add(files.$1.path)
        ..add(files.$2.path);
    }
    _deleteLater(files.$1);
    _deleteLater(files.$2);
    // Also the files of the versions before, which stay until the index
    // file has the version that replaced them (see _replacedFiles): the
    // index file may still name such a version, and an app that ends
    // before the next flush would find the entry again, as it was before.
    if (_replacedFiles.isEmpty) return;
    // Taken out of the list first: a file of the list is not deleted.
    _replacedFiles.takeOf(_storedName(id)).map(File.new).forEach(_deleteLater);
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
    final pinnedAt = _entries.clears;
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
      // Not when the index was emptied meanwhile, which dropped the pin.
      // (A clear that failed before it emptied anything has advanced the
      // generation all the same.)
      if (_entries.clears == pinnedAt) _entries.pins--;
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

  /// Reads the entries from the packed index, without building them. A
  /// store that could not open its directory and throws (without
  /// [fallbackToMemory]) returns none: it keeps none (see
  /// [_keepsNothing]).
  @override
  Future<List<String>> findIds(bool Function(EntrySummary entry) test) async {
    if (await _keepsNothing()) return const [];
    final fallback = _fallback;
    if (fallback != null) return fallback.findIds(test);
    final watch = Stopwatch()..start();
    final positions = _entries.positions();
    final summary = _PackedSummary(_entries);
    final out = <String>[];
    // Positions stay valid while the index is pinned, until a clear.
    _entries.pins++;
    final pinnedAt = _entries.clears;
    try {
      for (final pos in positions) {
        if (watch.elapsedMicroseconds > 500) {
          await yieldSlice(watch);
          watch.reset();
          // Closed, or the index was emptied meanwhile (a clear, a
          // fallback to memory): what was found is gone. A clear that
          // failed before it emptied anything does not stop the scan:
          // the positions are still pinned, and every entry is still
          // there to find.
          if (_closed || _entries.clears != pinnedAt) break;
        }
        summary.pos = pos;
        if (!test(summary)) continue;
        final id = summary.id;
        // Unless it was removed or replaced meanwhile.
        if (_entries.find(id) == pos) out.add(id);
      }
      endSlice(watch);
    } finally {
      // Not when the index was emptied meanwhile, which dropped the pin.
      // (A clear that failed before it emptied anything has advanced the
      // generation all the same.)
      if (_entries.clears == pinnedAt) _entries.pins--;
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
    final givenBack = Completer<void>();
    final path = file.path;
    var started = false;
    var letGo = false;
    final body = _decrypted(
      meta,
      cipher,
      _readFile(
        file,
        onClose: onClose,
        givenBack: givenBack,
        onListen: () {
          started = true;
          if (letGo) _letGo(givenBack, path);
        },
      ),
    );
    if (meta.storedSize > decryptWholeBytes) {
      // The decryption hears of a cancel at its next chunk, not before:
      // the read counts as let go at the cancel (see _letGo), or when it
      // starts after it. One that never starts gives nothing back (the
      // file goes back when its stream is collected).
      return _onCancelAtOnce(
        start == 0 && end == null
            ? body
            : sliceBody(body, start, end ?? meta.size),
        () {
          letGo = true;
          if (started) _letGo(givenBack, path);
        },
      );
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
  /// [onClose] runs once the file was read or the read was cancelled, and
  /// [givenBack] (when given) completes right after it. [onListen] runs
  /// when the returned stream is listened to.
  Stream<List<int>> _readFile(
    File file, {
    int start = 0,
    int? end,
    void Function()? onClose,
    Completer<void>? givenBack,
    void Function()? onListen,
  }) {
    late final StreamController<List<int>> controller;
    var cancelled = false;
    Completer<void>? resumed;
    final done = Completer<void>();
    final released = givenBack ?? Completer<void>();
    var acquired = false;
    void wake() {
      final waiting = resumed;
      if (waiting != null && !waiting.isCompleted) waiting.complete();
    }

    // The file is given back once: when the read ends, or when it is
    // cancelled while it still waits for a file slot.
    void giveBack() {
      if (released.isCompleted) return;
      onClose?.call();
      released.complete();
    }

    Future<void> read() async {
      RandomAccessFile? handle;
      final key = released.future;
      try {
        final slot = _slotRequests[key] = _files.request();
        try {
          await slot.future;
        } finally {
          _slotRequests.remove(key);
        }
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
        final hook = debugBeforeReadClose;
        if (hook != null) await hook(file.path);
        try {
          await handle?.close();
        } on Object {
          // The bytes were read.
        }
        if (acquired) _files.release();
        giveBack();
        if (!cancelled) unawaited(controller.close());
        done.complete();
      }
    }

    // A body dropped unread gives its file back when it is collected.
    final unread = Object();
    controller = StreamController<List<int>>(
      onListen: () {
        onListen?.call();
        if (onClose != null) _unread.detach(unread);
        unawaited(read());
      },
      onResume: wake,
      onCancel: () {
        cancelled = true;
        wake();
        // Still waiting for a file slot: the file is given back at once
        // (the read ends without opening it once it has a slot).
        if (!acquired) giveBack();
        _letGo(released, file.path);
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

  /// The reads of body files that were let go before their end (their
  /// streams cancelled, by the app or by the cache as it closes) and that
  /// have not given their files back yet (see [_readFile]), with the path
  /// of each file.
  final _readsLetGo = <Future<void>, String>{};

  /// The file slot requests (see [_files]) of the reads of body files, until
  /// each read has its slot, by the future that completes when the read
  /// gives its file back: [flush], [clear] and [close] do not wait for
  /// those that were let go and still wait (see [_waitForReadsLetGo]).
  final _slotRequests = <Future<void>, Completer<void>>{};

  /// Records a read let go before it gave its file back ([givenBack] not
  /// completed yet), once: [flush] and [close] wait for it (see
  /// [_waitForReadsLetGo]).
  void _letGo(Completer<void> givenBack, String path) {
    if (givenBack.isCompleted) return;
    final giving = givenBack.future;
    if (_readsLetGo.containsKey(giving)) return;
    _readsLetGo[giving] = path;
    unawaited(giving.then((_) => _readsLetGo.remove(giving)));
  }

  /// [body], whose cancel calls [onCancel] at once, before it reaches what
  /// [body] reads.
  static Stream<List<int>> _onCancelAtOnce(
    Stream<List<int>> body,
    void Function() onCancel,
  ) {
    late StreamSubscription<List<int>> source;
    final controller = StreamController<List<int>>(sync: true);
    controller.onListen = () {
      source = body.listen(
        controller.add,
        onError: controller.addError,
        onDone: controller.close,
      );
    };
    controller.onPause = () => source.pause();
    controller.onResume = () => source.resume();
    controller.onCancel = () {
      onCancel();
      // What the decryption meets after the cancel (a file that a close
      // deleted while the read waited for a slot, for example) reaches
      // nobody, as with a body that is not encrypted.
      return source.cancel().then((_) {}, onError: (Object _) {});
    };
    return controller.stream;
  }

  /// How long [flush] and [close] wait for [_readsLetGo].
  static const _readsLetGoLimit = Duration(seconds: 1);

  /// Waits until the reads let go so far have given their files back,
  /// which lets the file of an entry removed meanwhile be deleted (see
  /// [_unpin]), within [_readsLetGoLimit] (for [flush], [clear] and
  /// [close]): a read closes its file a moment after the cancel, later on
  /// Windows. A read that goes on is not waited for, nor one that still
  /// waits for a file slot.
  Future<void> _waitForReadsLetGo(String call) async {
    // Not those that wait for a file slot, which no wait here would give
    // them: one whose cancel reached it gave its file back already, and
    // one whose cancel has not (the decryption of an encrypted body hears
    // of it once the read has bytes) gives it back once it has a slot.
    final reads = [
      for (final read in _readsLetGo.keys)
        if (_slotRequests[read]?.isCompleted ?? true) read,
    ];
    if (reads.isEmpty) return;
    final limit = Completer<void>();
    final timer = Timer(_readsLetGoLimit, limit.complete);
    try {
      await Future.any([Future.wait(reads), limit.future]);
    } finally {
      timer.cancel();
    }
    final left = reads.where(_readsLetGo.containsKey).length;
    if (left == 0) return;
    final String then;
    if (call != 'close') {
      then = 'goes when the read ends, or when the store is opened next';
    } else if (Platform.isWindows) {
      then = 'stays until the store is opened next';
    } else {
      then = 'is deleted all the same, unless something else still uses it';
    }
    _warn(
      '$call did not wait longer than ${_readsLetGoLimit.inSeconds} s for '
      'the end of $left ${left == 1 ? 'read' : 'reads'} that '
      '${left == 1 ? 'was' : 'were'} let go: the file of an entry removed '
      'or cleared meanwhile $then',
    );
  }

  /// As the store closes, where a file that is open can be deleted: the
  /// files to be deleted that no use holds but reads let go (which did not
  /// give them back within [_readsLetGoLimit]) go now. They would go when
  /// those reads end, which a closed store no longer does (see [_unpin]).
  Future<void> _deleteFilesOfReadsLetGo() async {
    final uses = <String, int>{};
    for (final path in _readsLetGo.values) {
      uses[path] = (uses[path] ?? 0) + 1;
    }
    for (final MapEntry(key: path, value: count) in uses.entries) {
      if (_pins[path] == count && _deferredDeletes.remove(path)) {
        await _delete(File(path), inUse: true);
      }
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

  /// Reads the partial bodies, and takes those that are whole into
  /// [_partials], [_partialFiles] and [_partialBytes]; returns, for
  /// [_loadPartials], the files of the directory of parts that none of them
  /// keeps (those of damaged or incomplete ones, and all of them for a
  /// store with a [cipher]), or the error that the listing met. Changes
  /// nothing in the directory, and never throws.
  Future<_PartialsRead> _readPartials() async {
    final keep = <String>{};
    final files = <String>[];
    try {
      await for (final item in Directory(_path('partial')).list()) {
        if (item is! File) continue;
        files.add(item.path);
        // An encrypting store keeps none (they may be from before).
        if (cipher != null || !item.path.endsWith('.json')) continue;
        try {
          final json = jsonDecode(await item.readAsString()) as Map;
          // A part of a download of an earlier version, whose metadata
          // holds the Vary values themselves, is deleted, and the download
          // starts again.
          if (json['format'] != _partialFormatVersion) {
            throw const FormatException('partial body of an earlier version');
          }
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
          final body = File(
            '${_path('partial')}${Platform.pathSeparator}$name',
          );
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
          // Damaged: deleted by _loadPartials.
        }
      }
    } on PathNotFoundException {
      // None yet: _loadPartials makes the directory.
    } on Object catch (error, stack) {
      return (left: const <String>[], failure: (error, stack));
    }
    return (
      left: [
        for (final path in files)
          if (!keep.contains(path)) path,
      ],
      failure: null,
    );
  }

  /// Once [_load] took the index: makes the directory of parts, throws the
  /// error that [_readPartials] met when it listed it, and deletes the
  /// files there that no partial body keeps ([read]), unless the index was
  /// [discarded] (its reset deleted them, and forgot the partial bodies
  /// that [_readPartials] took).
  Future<void> _loadPartials(
    _PartialsRead read, {
    required bool discarded,
  }) async {
    await Directory(_path('partial')).create(recursive: true);
    if (read.failure case (final error, _)?) throw error;
    if (discarded) return;
    for (final path in read.left) {
      await _delete(File(path));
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

  Future<bool> _storePartial(File body, CacheEntry partial) {
    // A close meanwhile waits for it before it gives up the directory, so
    // that no file of the partial body is written after it.
    final storing = _storePartialFiles(body, partial);
    _trackClosing(storing);
    return storing;
  }

  Future<bool> _storePartialFiles(File body, CacheEntry partial) async {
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
    // The store may have fallen back to memory meanwhile (here and below).
    _checkDirectory();
    if (target.path != body.path) {
      await _retry('rename', body.path, () => body.rename(target.path));
    }
    if (_fallback != null) {
      _ownFiles?.add(target.path);
      await _delete(target);
      _checkDirectory();
    }
    final meta = _partialMetaFile(key);
    final tmp = File('${meta.path}.tmp');
    try {
      await tmp.writeAsString(
        jsonEncode({
          // One of 0.1.0 or 0.2.0 has none, and holds the Vary values
          // themselves (see _readPartials).
          'format': _partialFormatVersion,
          'body': target.uri.pathSegments.last,
          'entry': partial.toJson(),
        }),
      );
      if (_fallback != null) {
        // Not over the metadata of another store's partial body.
        try {
          await tmp.delete();
        } on FileSystemException {
          // Gone already.
        }
        _deleteOwn([target.path]);
        _checkDirectory();
      }
      await _retry('rename', tmp.path, () => tmp.rename(meta.path));
      // The file of before, which could not be deleted, is replaced: the
      // new one is not deleted in its place.
      _pendingDeletes.remove(meta.path);
      _partsLeft[key]?.remove(meta.path);
      if (_fallback != null) {
        _deleteOwn([target.path]);
        _checkDirectory();
      }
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
    if (_fallback != null) return null;
    return _partials[key];
  }

  /// None in a store that could not open its directory (see
  /// [_keepsNothing]).
  @override
  Future<List<CacheEntry>> partialBodies() async {
    if (await _keepsNothing()) return const [];
    if (_fallback != null) return const [];
    return [..._partials.values];
  }

  /// Opens the store if needed, and returns whether it could not open its
  /// directory and throws what opening threw (without [fallbackToMemory]).
  /// Such a store keeps no entries and no partial bodies, so that what a
  /// removal lists ([findIds], [partialBodies]) is none: a sign-out has
  /// nothing of it to remove, and does not report a failure for it. What
  /// earlier runs stored in the directory is for [beforeClear]. Throws
  /// what opening the store throws otherwise (a [StateError] once it is
  /// closed).
  Future<bool> _keepsNothing() async {
    try {
      await _ensureReady();
      return false;
    } on Object {
      if (!_closed && _directoryNotOpened && _fallback == null) return true;
      rethrow;
    }
  }

  @override
  Future<Stream<List<int>>?> openReadPartial(CacheEntry partial) async {
    await _ensureReady();
    if (_fallback != null) return null;
    final kept = _partials[partial.key];
    final path = _partialFiles[partial.key];
    if (kept == null || path == null || !_isPartial(kept, partial)) {
      return null;
    }
    // Gone, as when the directory was deleted while the store is open: not
    // continued (the cache downloads the body again and removes the
    // partial body), like an entry whose files went.
    // Kept while it is read, also if the partial body is removed meanwhile.
    _pin(path);
    if (!await File(path).exists()) {
      _unpin(path);
      _directoriesGone = true;
      return null;
    }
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

  /// Removes the part of an interrupted download of [key], if any. Throws
  /// a [NetCacheStoreException] when a file of the part cannot be
  /// deleted: the part is not continued while the store runs, but its
  /// files may be found when it is opened next; the next call for [key]
  /// tries again to delete them (also after a clear that could not delete
  /// them, and forgot the part).
  @override
  Future<void> removePartial(String key) async {
    await _ensureReady();
    if (_fallback != null) return;
    final meta = _partialMetaFile(key).path;
    final known = _partials.containsKey(key) || _partialFiles.containsKey(key);
    // Those that an earlier call left, and the metadata file of a part
    // that is no longer listed but could not be deleted (by a clear that
    // failed, for example): a part is continued from its metadata file.
    final earlier = {
      ...?_partsLeft.remove(key),
      if (!known && _pendingDeletes.contains(meta)) meta,
    };
    // The files of the part that the store knows of, which the line
    // below tries to delete.
    final paths = {...earlier, if (known) meta, ?_partialFiles[key]};
    await _dropPartial(key);
    // Those of before are tried once more here: a moment may have kept
    // them from being deleted. (Not those that were just tried: on
    // Windows, each try waits for the retries of a file in use.)
    for (final path in earlier) {
      if (_pendingDeletes.contains(path)) await _delete(File(path));
    }
    final left = {...paths.where(_pendingDeletes.contains)};
    if (left.isEmpty) return;
    // Not continued in this run: the part is no longer in the lists of
    // the store. Its files may be found at the next start, which would
    // continue it: the caller (a sign-out) tells it, and asks again.
    _partsLeft[key] = left;
    throw NetCacheStoreException(
      '${left.length} files of the part of an interrupted download of $key '
      'in the disk cache in ${directory.path} could not be deleted',
    );
  }

  /// The files of parts of interrupted downloads that [removePartial]
  /// could not delete, by key: the next [removePartial] of the key tries
  /// them again. Emptied by a clear, which deletes every part: the
  /// metadata file of a part that it could not delete still waits to be
  /// deleted (see [_pendingDeletes]), and the next [removePartial] of the
  /// key finds it there.
  final _partsLeft = <String, Set<String>>{};

  /// Forgets the partial body of [key] and deletes its files (the body
  /// only without [keepBody]).
  Future<void> _dropPartial(String key, {bool keepBody = false}) {
    final removed = _partials.remove(key);
    if (removed != null) _partialBytes -= removed.size;
    final body = _partialFiles.remove(key);
    final deleting = _deletePartFiles(key, body, keepBody: keepBody);
    _droppingParts.add(deleting);
    return deleting.whenComplete(() => _droppingParts.remove(deleting));
  }

  /// The deletes of [_dropPartial] in progress. They do not go through the
  /// queue of deletes, and may run outside the write lock (a `remove` of
  /// the cache): a removal for a sign-out waits for them before it looks
  /// for files of partial bodies left (see [_deletePartsLeft]), and the
  /// mark of a removal does not go before they end (see [_unmarkIfDone]).
  final _droppingParts = <Future<void>>{};

  /// How long [_partsDropped] waits: longer than the retries of the two
  /// deletes of a part on Windows (0.4 s each, see [_retry]).
  static const _partsDroppedLimit = Duration(seconds: 2);

  /// Waits for [_droppingParts], including those that start meanwhile,
  /// within [_partsDroppedLimit]. False when some still run then (on a
  /// file system that stopped answering, for example): what waits for
  /// them goes on as if they had failed.
  Future<bool> _partsDropped() async {
    if (_droppingParts.isEmpty) return true;
    final limit = Completer<void>();
    final timer = Timer(_partsDroppedLimit, limit.complete);
    try {
      while (_droppingParts.isNotEmpty && !limit.isCompleted) {
        await Future.any([
          Future.wait([..._droppingParts]),
          limit.future,
        ]);
      }
    } finally {
      timer.cancel();
    }
    return _droppingParts.isEmpty;
  }

  /// Deletes the files of a partial body that [_dropPartial] took from the
  /// lists of the store: its metadata file, and its body file [body].
  Future<void> _deletePartFiles(
    String key,
    String? body, {
    required bool keepBody,
  }) async {
    await _delete(_partialMetaFile(key));
    if (body == null) return;
    if (_fallback != null) {
      // Fallen back to memory meanwhile, when the body was in no list of
      // the store's files any more: its own file, deleted now (a writer
      // that continues it fails).
      _deleteOwn([body]);
      return;
    }
    // A writer may be appending to the body file.
    if (!keepBody && _partialWriters[key] != body) await _delete(File(body));
  }

  /// Moves the body [tmp] of [entry] in place and writes its headers, as
  /// a new version whose files are not in the index yet: the version
  /// before stays whole, for the reads that use it and for the index on
  /// disk until the new record is written. Then [_indexPrepared] or
  /// [_dropPrepared].
  Future<_PreparedFiles> _prepare(File tmp, CacheEntry entry) {
    final preparing = _prepareFiles(tmp, entry);
    _trackClosing(preparing);
    return preparing;
  }

  /// Prepares, partial bodies being kept, and deletes of prepared files
  /// after close, that [close] waits for before it gives up the directory.
  final _beforeClose = <Future<void>>{};

  void _trackClosing(Future<Object?> work) {
    late final Future<void> tracked;
    tracked = work
        .then<void>((_) {}, onError: (Object _) {})
        .whenComplete(() => _beforeClose.remove(tracked));
    _beforeClose.add(tracked);
  }

  /// Waits for the work of [_beforeClose], including what it adds, then
  /// deletes the files of the versions prepared and not indexed: once the
  /// store is closed, they never are.
  Future<void> _afterClosingWork() async {
    while (_beforeClose.isNotEmpty) {
      await Future.wait([..._beforeClose]);
    }
    for (final name in [..._committing]) {
      for (final path in [_dataPath(name), _headersPath(name)]) {
        await _deleteNow(path);
      }
    }
  }

  Future<_PreparedFiles> _prepareFiles(File tmp, CacheEntry entry) async {
    // Not while a clear empties the directories: one that starts later
    // keeps the files of [_committing].
    await _afterClears();
    _checkCommitOpen();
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
    final version = _newVersion();
    final files = _PreparedFiles(
      id: entry.id,
      version: version,
      fileExtension: entry.fileExtension,
      bodyName: _fileName(entry.id, entry.fileExtension, version),
      headersName: _versionName(entry.id, version),
    );
    _namesWritten
      ?..add(files.bodyName)
      ..add(files.headersName);
    // Kept by a clear and by the removal of orphan files until indexed.
    _committing
      ..add(files.bodyName)
      ..add(files.headersName);
    final target = File(_dataPath(files.bodyName));
    var moved = false;
    try {
      await _writeHeaders(entry.id, version, entry.headers);
      files.headers = entry.headers;
      // Not after close: the directory may be another store's by now.
      _checkCommitOpen();
      if (_pins.containsKey(tmp.path)) {
        // A partial body that this writer continued, which a read still
        // uses: copied, and deleted once the read ends. A copy that fails
        // may leave part of the target, deleted below.
        moved = true;
        await _retry('copy', tmp.path, () => tmp.copy(target.path));
        await _delete(tmp);
      } else {
        await _retry('rename', tmp.path, () => tmp.rename(target.path));
        moved = true;
      }
      // The store may have fallen back to memory meanwhile: the new files
      // are then deleted below.
      _checkDirectory();
      return files;
    } on Object {
      _dropPrepared(files, bodyMoved: moved);
      rethrow;
    }
  }

  /// Deletes [path], a file of this store, now (with the retries of
  /// Windows), if it is there.
  Future<void> _deleteNow(String path) async {
    try {
      await _retry('delete', path, () => File(path).delete());
    } on FileSystemException catch (error, stack) {
      // Not there, or removed at the next start.
      _logDelete(path, error, stack);
    }
  }

  /// Waits until no clear is in progress.
  Future<void> _afterClears() async {
    for (var clearing = _clearing; clearing != null; clearing = _clearing) {
      await clearing.then<void>((_) {}, onError: (Object _) {});
    }
  }

  /// Puts the files of [files] in the index as the entry [entry].
  /// [storedSize] is the size of the body file when it differs from the
  /// size of the body.
  Future<CacheEntry> _indexPrepared(
    _PreparedFiles files,
    CacheEntry entry, {
    int? storedSize,
  }) async {
    var indexed = false;
    try {
      // Not while a clear runs, which keeps the files of [_committing]
      // only until it sees none: it could empty the directories after the
      // entry is indexed.
      await _afterClears();
      _checkCommitOpen();
      _checkDirectory();
      checkEntryDigest(entry);
      if (entry.id != files.id || entry.fileExtension != files.fileExtension) {
        throw ArgumentError.value(
          '${entry.id} ${entry.fileExtension ?? ''}',
          'entry',
          'must have the id and file extension it was prepared with',
        );
      }
      while (!_sameHeaders(files.headers, entry.headers) || _clearing != null) {
        if (!_sameHeaders(files.headers, entry.headers)) {
          await _writeHeaders(entry.id, files.version, entry.headers);
          files.headers = entry.headers;
        }
        // A clear may have started meanwhile, and the store may have
        // fallen back to memory.
        await _afterClears();
        _checkCommitOpen();
        _checkDirectory();
      }
      final previous = _metaOf(entry.id);
      _record(
        _putRecordOf(
          _index(
            _Meta.of(entry, version: files.version, storedSize: storedSize),
          ),
        ),
      );
      indexed = true;
      if (previous != null) {
        final name = _storedName(previous.id);
        _replacedFiles
          ..add(name, _bodyFile(previous).path)
          ..add(name, _headersFile(previous.id, previous.version).path);
      }
      return entry;
    } finally {
      if (indexed) {
        _committing
          ..remove(files.bodyName)
          ..remove(files.headersName);
      } else {
        // The version before stays.
        _dropPrepared(files);
      }
    }
  }

  /// Whether [path] is a file of a version that is being stored.
  bool _isCommitting(String path) => _committing.any(
    (name) => path == _dataPath(name) || path == _headersPath(name),
  );

  /// Deletes the files of a prepared version that is not indexed.
  void _dropPrepared(_PreparedFiles files, {bool bodyMoved = true}) {
    _committing
      ..remove(files.bodyName)
      ..remove(files.headersName);
    final paths = [
      _headersPath(files.headersName),
      if (bodyMoved) _dataPath(files.bodyName),
    ];
    if (_closed) {
      // After close too: their names are new and this store's own (a
      // rename may have ended after close).
      for (final path in paths) {
        _trackClosing(_deleteNow(path));
      }
      return;
    }
    paths.map(File.new).forEach(_deleteLater);
  }

  static bool _sameHeaders(Map<String, String>? a, Map<String, String> b) {
    if (a == null || a.length != b.length) return false;
    for (final MapEntry(:key, :value) in b.entries) {
      if (a[key] != value) return false;
    }
    return true;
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
      // Not once close started or after a fallback to memory: the
      // directory may be another store's by now. Checked before the delete
      // of the file that a fallback queued is cancelled, and again after
      // the wait.
      _checkCommitOpen();
      _checkDirectory();
      await _settle(file.path);
      _checkCommitOpen();
      _checkDirectory();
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
        final file = _headersFile(entry.id, current.version);
        if (_fallback != null) {
          // Written as the store fell back to memory: its own file.
          _deleteOwn([file.path]);
        } else {
          _deleteLater(file);
        }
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
    // The mark of all that the cache wrote before stays until the entries
    // are emptied (see _reset): also when this fails.
    _clearPending = true;
    // Set at once, so that a commit that comes meanwhile waits for it.
    final clearing = _clearUnlessTaken();
    _clearing = clearing;
    try {
      await clearing;
    } finally {
      if (identical(_clearing, clearing)) _clearing = null;
    }
    // The files that reads let go still used are deleted once those reads
    // give them back, as after a flush.
    await _waitForReadsLetGo('clear');
    await _deleting;
  }

  /// Before the cache removes the entries of [scope] (at a sign-out, or a
  /// `clear` of the cache).
  ///
  /// A store that could not open its directory (it works in memory since
  /// it opened, or its operations throw, see [fallbackToMemory]) never
  /// read what earlier runs stored there, and its removals do not reach
  /// it. Here it deletes all of it, whatever [scope], the responses that
  /// are not of authorized requests too: it takes the directory as
  /// opening it does, for the time of the deletion (it cannot while
  /// another store, of this isolate or of another process, holds it),
  /// deletes the index file, the partial bodies, the bodies and the
  /// temporary files there, and gives the directory up again. In a
  /// directory with no index file whose folders hold what is not a store's
  /// (see the constructor), it deletes only the files of the store's names
  /// there, one by one. It goes on
  /// as before: in memory, or throwing (except [findIds] and
  /// [partialBodies], which return none: such a store keeps none). (A
  /// store that throws keeps the
  /// directory of [transientDirectory], which a `getFile` that came before
  /// its open failed may use: it is emptied when a store opens the
  /// directory.) A store of this
  /// isolate that opens the directory meanwhile waits for the deletion; a
  /// store of another process cannot take the directory then, and works
  /// in memory (or throws) as when another store holds it. Body files
  /// that cannot be deleted are told, with their number, to [onError] and
  /// to the log, at each such deletion: no entry names them any more, and
  /// the next store that opens the directory deletes them while it opens.
  ///
  /// A store that left its directory while it ran deleted its own files
  /// there then (see [fallbackToMemory]): here it tries once more to
  /// delete those that it could not delete then, and no other file. It
  /// tries once more at each [flush] (which tells nothing of those left)
  /// and when it closes as well.
  ///
  /// A store that uses its directory first writes the file
  /// `pending-clear` there, with [scope] (or the wider scope that the file
  /// holds already), and syncs it: the mark of a removal that is not
  /// written yet. It deletes the file once the cache tells it that its
  /// removals ended and left nothing ([clearsDone]: at the end of the
  /// sign-out or clear, at a flush that the app calls, or when the cache
  /// closes), the index is written and synced, and no file of a partial
  /// body waits to be deleted again; after a [clear] that failed, once a
  /// clear emptied the entries. A store that opens
  /// and finds the file (an earlier run ended before) removes the entries
  /// and the partial bodies of its scope again, before anything reads the
  /// store, and writes that removal to its index, as a sign-out does (a
  /// removal of all writes the empty index); a file that it cannot read
  /// counts as a mark of all. A mark that cannot be written does not stop the
  /// removal: this throws as below, once it has done the rest.
  ///
  /// A store that uses its directory tries once more to delete the files
  /// of the partial bodies that it removed before (by a removal of the
  /// cache, a [clear], a response that took the place of one, or to make
  /// room) and could not delete then, whatever [scope] and the requests
  /// of those partial bodies: while the metadata file of one is left, a
  /// later run can continue that download, also for another user.
  ///
  /// A store whose index file is still of an earlier version, which it
  /// could not write anew when it opened (that file holds the values of
  /// the request headers that responses vary on themselves), tries once
  /// more, and deletes that file when it cannot: it goes on with its
  /// entries in memory and writes its index once it can, and a start
  /// before that finds no index file and starts empty. It deletes no
  /// other file for that: not the lock or owner file.
  ///
  /// When the directory cannot be taken (or is not there: one that this store
  /// could not open may be on storage that is not mounted now, and come back
  /// with what earlier runs stored there), the mark cannot be written, or the
  /// index file, a file of a partial body or an own file cannot be deleted
  /// (also when a delete of a file of a partial body that a removal started
  /// does not end within 2 seconds), this throws a [NetCacheStoreException]
  /// with [NetCacheStoreException.incompleteClear] set to [scope]: those
  /// responses (or those downloads) can be found again by a later run. The
  /// store tries again at the next call of this method, and, but for the mark,
  /// when it closes (a store that left its directory tries its own files again
  /// at each [flush] as well).
  @override
  Future<void> beforeClear(CacheClearScope scope) async {
    _checkOpen();
    try {
      await _ensureReady();
    } on Object {
      // Opening failed, and the store does not fall back to memory.
    }
    if (_directoryNotOpened) {
      await _deleteEarlierRuns(scope);
    } else if (_fallback != null) {
      await _deleteOwnFilesLeft(scope);
    } else {
      Object? markFailure;
      StackTrace? markStack;
      _removedFiles ??= {};
      _removedScope = _wider(_removedScope, scope);
      try {
        await _mark(scope);
      } on FileSystemException catch (error, stack) {
        markFailure = error;
        markStack = stack;
      }
      // Each is tried whatever the one before did; the first that failed
      // is thrown (the mark, the partial bodies, the index file), the
      // others go to the log.
      Object? partsFailure;
      StackTrace? partsStack;
      try {
        await _deletePartsLeft(scope);
      } on Object catch (error, stack) {
        partsFailure = error;
        partsStack = stack;
      }
      Object? indexFailure;
      StackTrace? indexStack;
      try {
        await _dropIndexOfVersionBefore();
        _indexDropOwed = null;
      } on FileSystemException catch (error, stack) {
        indexFailure = error;
        indexStack = stack;
        _indexDropOwed = _wider(_indexDropOwed, scope);
      }
      void logAlso(String message, Object error, StackTrace stack) =>
          logMessage(
            enabled: logLevel,
            handler: onLog,
            package: 'net_cache',
            level: LogLevel.warning,
            message: message,
            time: DateTime.now(),
            error: error,
            stackTrace: stack,
          );
      if (markFailure != null || partsFailure != null) {
        if (indexFailure != null) {
          // Told once: the failure before it, often for the same reason.
          logAlso(_indexOfVersionBeforeLeft, indexFailure, indexStack!);
        }
      }
      if (partsFailure != null) {
        if (markFailure != null) {
          logAlso(
            partsFailure is NetCacheStoreException
                ? partsFailure.message
                : '$partsFailure',
            partsFailure,
            partsStack!,
          );
        } else {
          Error.throwWithStackTrace(partsFailure, partsStack!);
        }
      }
      if (markFailure != null) {
        Error.throwWithStackTrace(
          NetCacheStoreException.incompleteClear(
            'The disk cache in ${directory.path} could not mark the removal '
            'before it: if the app ends before the removal is written, the '
            'next start does not remove it again',
            scope,
            markFailure,
          ),
          markStack!,
        );
      }
      if (indexFailure != null) {
        Error.throwWithStackTrace(
          NetCacheStoreException.incompleteClear(
            _indexOfVersionBeforeLeft,
            scope,
            indexFailure,
          ),
          indexStack!,
        );
      }
    }
  }

  String get _indexOfVersionBeforeLeft =>
      'The disk cache in ${directory.path} could neither write anew nor '
      'delete its index file of an earlier version, which holds the values '
      'of the request headers that responses vary on themselves (with '
      'Vary: Authorization, credentials): they stay in that file until it '
      'can be written';

  /// At a sign-out or a clear while the index file is still of the
  /// version before ([_indexOfVersionBefore]): writes it anew, as a flush
  /// does, and when that fails again, deletes it, so that the Vary values
  /// themselves that it holds do not stay on the disk, nor its entries
  /// for a later start. The store goes on with its entries in memory, and
  /// writes the index once it can; a start before that finds no index
  /// file and starts empty. It deletes that file only: never the lock or
  /// owner file. Throws a [FileSystemException] when that delete fails,
  /// or when it cannot tell whose the directory is.
  Future<void> _dropIndexOfVersionBefore() async {
    if (!_indexOfVersionBefore || _fallback != null) return;
    try {
      await _flushPending();
    } on Object {
      // Told by the flushes, once while it lasts (see _reportFlushFailure).
    }
    await _journalLock.run(() async {
      // Not when an index was put in place meanwhile, nor in a directory
      // that another store took.
      if (!_indexOfVersionBefore || _fallback != null) return;
      if (!await _ownsDirectory()) return;
      final index = File(_path('index'));
      try {
        await _retry('delete', index.path, index.delete);
      } on PathNotFoundException {
        // Gone already.
      }
      _indexOfVersionBefore = false;
    });
  }

  /// Writes [_markFile], with [scope] or the wider scope that it holds,
  /// and syncs it: the removal of [scope] that follows is not written yet.
  Future<void> _mark(CacheClearScope scope) {
    _markMayGo = false;
    return _markWork = _markWork.then((_) {}, onError: (Object _) {}).then((
      _,
    ) async {
      final wider = _wider(_marked, scope);
      if (_marked == wider) return;
      final file = _markFile;
      await _retry('write', file.path, () async {
        final handle = await file.open(mode: FileMode.write);
        try {
          await handle.writeString(wider.name);
          await handle.flush();
        } finally {
          await handle.close();
        }
      });
      _marked = wider;
    });
  }

  /// Deletes [_markFile] once what it marks is written: the index is
  /// written and synced, and no file of a partial body waits to be
  /// deleted again, since [clearsDone] (or since the store opened, after
  /// it removed the scope of a mark of an earlier run again). A delete
  /// that fails leaves it: the next start removes that scope again.
  Future<void> _unmarkIfDone() => _markWork = _markWork
      .then((_) {}, onError: (Object _) {})
      .then((_) async {
        if (_marked == null || !_markMayGo || _fallback != null) return;
        // Not while records wait to be added: those of the removal among
        // them, when the flush could not tell whose the directory is. Nor
        // while a flush adds them, or they are not synced (see
        // _indexUnsynced).
        if (_clearPending || _indexStale || _indexUnsynced) return;
        if (_pendingRecords.isNotEmpty) return;
        // A delete of a part that runs now can fail (see _droppingParts):
        // the mark stays while one does not end, and goes at a later flush
        // or close, or the next start removes that scope again.
        if (!await _partsDropped()) return;
        final partial = '${_path('partial')}${Platform.pathSeparator}';
        if (_pendingDeletes.any((path) => path.startsWith(partial))) return;
        final file = _markFile;
        try {
          await _retry('delete', file.path, file.delete);
        } on PathNotFoundException {
          // Gone with the directory.
        } on FileSystemException catch (error, stack) {
          logMessage(
            enabled: logLevel,
            handler: onLog,
            package: 'net_cache',
            level: LogLevel.debug,
            message:
                'The mark of a removal could not be deleted: the next start '
                'removes it again',
            time: DateTime.now(),
            error: error,
            stackTrace: stack,
          );
          return;
        }
        _marked = null;
        _markMayGo = false;
      });

  /// Lets the file `pending-clear` that [beforeClear] wrote go, once what it
  /// marks is written: the index written and synced, and no file of a
  /// partial body left to delete. Behind a store that wraps this one and
  /// does not pass this call on, the file stays until the next start, which
  /// removes that scope again.
  ///
  /// Throws a [NetCacheStoreException] whose
  /// [NetCacheStoreException.incompleteClear] is set (to the widest scope
  /// of those [beforeClear] calls) when files of the entries of authorized
  /// requests that the store removed since [beforeClear] could not be
  /// deleted, or of any entry that it removed after a [beforeClear] of all
  /// (as a `removeWhere` with `forSignOut` does, marked authorized or not),
  /// until a [clear] emptied the entries (after it, those of authorized
  /// requests only, with [CacheClearScope.authorized]): no entry names
  /// them, so none is returned, and the store deletes them when it opens
  /// next (it tries again when the app calls [flush], and when it closes).
  /// Once for those files.
  @override
  Future<void> clearsDone() async {
    if (_closed) return;
    final removed = _removedFiles;
    final scope = _removedScope ?? CacheClearScope.authorized;
    _removedFiles = null;
    _removedScope = null;
    if (_marked != null) {
      _markMayGo = true;
      await _unmarkIfDone();
    }
    if (removed == null || removed.isEmpty) return;
    // The removed files are queued already: those of the removals that go
    // on meanwhile (as those of a trim) are not waited for.
    await _deletesQueuedNow();
    final left = removed.where(_pendingDeletes.contains).length;
    if (left == 0) return;
    throw NetCacheStoreException.incompleteClear(
      'After a sign-out or a clear, $left files of the disk cache in '
      '${directory.path} could not be deleted. No entry names them any '
      'more, so none of them is returned; they are deleted when the store '
      'is opened next',
      scope,
    );
  }

  /// When the store opens and finds [_markFile] (an earlier run ended
  /// before the removal that it marks was written): removes the entries
  /// and the partial bodies of its scope again, the files of the removal
  /// before included, before anything reads the store. A mark that cannot
  /// be read counts as one of all. Returns the scope and, for the
  /// authorized scope, the records of the removal, which
  /// [_writeClearedAgain] adds to the index file once it is open (as a
  /// sign-out does); a removal of all writes the empty index here. Returns
  /// null when there is no mark.
  Future<(CacheClearScope, List<Uint8List>)?> _clearAgainIfMarked() async {
    String? text;
    try {
      text = await _markFile.readAsString();
    } on PathNotFoundException {
      return null;
    } on FileSystemException {
      // Read as a mark of all.
    } on FormatException {
      // Not a mark that this store wrote: read as one of all.
    }
    final scope = text == CacheClearScope.authorized.name
        ? CacheClearScope.authorized
        : CacheClearScope.all;
    _marked = scope;
    _markMayGo = true;
    // In slices, as a removal of the cache: nothing else reaches the
    // store before it is open.
    final watch = Stopwatch()..start();
    final ids = <String>[];
    for (final pos in _entries.positions()) {
      if (watch.elapsedMicroseconds > 500) {
        await yieldSlice(watch);
        watch.reset();
      }
      if (scope == CacheClearScope.all || _entries.authorizedAt(pos)) {
        ids.add(_entries.idAt(pos));
      }
    }
    final records = <Uint8List>[];
    for (final id in ids) {
      if (watch.elapsedMicroseconds > 500) {
        await yieldSlice(watch);
        watch.reset();
      }
      final files = _unindex(id);
      if (files == null) continue;
      if (scope == CacheClearScope.authorized) {
        records.add(_sealed(_deletePayload(id)));
      }
      _deleteLater(files.$1);
      _deleteLater(files.$2);
    }
    endSlice(watch);
    for (final MapEntry(:key, :value) in _partials.entries.toList()) {
      if (scope == CacheClearScope.all || value.authorized) {
        await _dropPartial(key);
      }
    }
    if (scope == CacheClearScope.all) {
      try {
        // No entry is left: the index of its header alone.
        await _rewriteIndex();
      } on FileSystemException catch (error, stack) {
        // The flush that writes the index anew is scheduled once the
        // store is open (see _open).
        _markIndexStale(schedule: false);
        _reportNotClearedAgain(scope, error, stack);
      }
    }
    return (scope, records);
  }

  /// Once the store opened its index file to add to it: adds [records],
  /// the removal of [_clearAgainIfMarked] of the authorized scope, and
  /// syncs the file. The mark then goes, once no file of a partial body
  /// waits to be deleted again; else it stays for the next start. When
  /// the index file cannot be relied on (it is written anew at the next
  /// flush), or cannot be written, the mark stays until a flush that the
  /// app calls, or the close, finds the index written.
  Future<void> _writeClearedAgain(
    CacheClearScope scope,
    List<Uint8List> records,
  ) async {
    final journal = _journal;
    if (journal == null || _indexStale) return;
    if (records.isNotEmpty) {
      try {
        await _append(journal, records);
        await _sync(journal);
        _indexUnsynced = false;
      } on FileSystemException catch (error, stack) {
        // As a flush whose write fails: the index file is written anew,
        // at the flush that the store starts once it is open (see _open).
        _markIndexStale(schedule: false);
        _journal = null;
        await _closeIndexHandle(journal);
        _reportNotClearedAgain(scope, error, stack);
        return;
      }
    }
    await _unmarkIfDone();
  }

  /// Tells that the removal of a mark found at the start could not be
  /// written.
  void _reportNotClearedAgain(
    CacheClearScope scope,
    Object error,
    StackTrace stack,
  ) => _report(
    NetCacheStoreException.incompleteClear(
      'The disk cache in ${directory.path} found the mark of a removal that '
      'an earlier run did not write, and could not write it now: the store '
      'tries again at each flush, and the next start removes it again',
      scope,
      error,
    ),
    stack,
  );

  /// Deletes again the files of partial bodies that could not be deleted
  /// when they were removed (see [beforeClear]): those of [_pendingDeletes]
  /// in the folder of partial bodies, once the deletes that wait in the
  /// background have run. Throws the error of the removal of [scope] while
  /// some are left; without a [scope] (at a close with no failed removal
  /// owed), they are only tried again.
  Future<void> _deletePartsLeft(CacheClearScope? scope) async {
    final partial = '${_path('partial')}${Platform.pathSeparator}';
    bool isPart(String path) => path.startsWith(partial);
    // A delete that is queued or runs can fail, and add its file below:
    // also one of a removal that does not take the write lock (a remove
    // of the cache, which the app may not wait for). One that does not
    // end in time counts as left: its files may stay.
    final ended = await _partsDropped();
    if (_deleteQueue.any(isPart) || _deletingNow.keys.any(isPart)) {
      await _deleting;
    }
    for (final path in _pendingDeletes.where(isPart).toList()) {
      await _delete(File(path));
    }
    final left = _pendingDeletes.where(isPart).length;
    // (One that failed meanwhile is among those left.)
    final running = ended ? 0 : _droppingParts.length;
    if (left == 0 && running == 0) {
      _clearOwed = null;
      return;
    }
    if (scope == null) return;
    _clearOwed = _wider(_clearOwed, scope);
    final what = [
      if (left > 0)
        '$left files of partial bodies of interrupted downloads could not be '
            'deleted',
      if (running > 0)
        'the deletes of the files of $running partial '
            '${running == 1 ? 'body' : 'bodies'} of interrupted downloads did '
            'not end within ${_partsDroppedLimit.inSeconds} s',
    ].join(', and ');
    throw NetCacheStoreException.incompleteClear(
      'In the disk cache in ${directory.path}, $what: while the metadata '
      'file of one is left, a later start of the app may continue that '
      'download',
      scope,
    );
  }

  /// Deletes what earlier runs stored in the directory, which this store
  /// could not open (see [beforeClear]). Throws the error of the
  /// removal of [scope] when it cannot.
  Future<void> _deleteEarlierRuns(CacheClearScope scope) async {
    try {
      await (_sweeping ??= _sweepDirectory().whenComplete(
        () => _sweeping = null,
      ));
    } on Object catch (error, stack) {
      _clearOwed = _wider(_clearOwed, scope);
      // The directory where its files are (see [_root]).
      final at = _root == directory.path
          ? directory.path
          : '${directory.path} (resolved: $_root)';
      Error.throwWithStackTrace(
        NetCacheStoreException.incompleteClear(
          switch (error) {
            NetCacheStoreLockedException() =>
              'The disk cache in $at is in use by another instance: what '
                  'earlier runs stored there is not deleted',
            _DirectoryNotFound() =>
              'The disk cache found no directory at $at: what earlier runs '
                  'stored there, if anything, is not deleted, and can be '
                  'found again if the directory comes back (as on storage '
                  'that is not mounted now)',
            _ =>
              'What earlier runs stored in the disk cache in $at could not '
                  'all be deleted',
          },
          scope,
          error,
        ),
        stack,
      );
    }
    _clearOwed = null;
  }

  /// Takes the directory, which this store could not open, as [_open]
  /// does, deletes the files of the store there ([_deleteStoredFiles]),
  /// and gives the directory up. Throws a [NetCacheStoreLockedException]
  /// when another store holds the directory, and a [_DirectoryNotFound]
  /// when there is no directory at its path.
  Future<void> _sweepDirectory() async {
    // The directory may be on storage that comes back, with what earlier
    // runs stored there (one that is not mounted now): nothing tells that
    // none is there. None is made.
    if (!await Directory(_root).exists()) {
      throw _DirectoryNotFound(_root);
    }
    // As _open takes it, for the directory where the files are: where
    // [_root] leads now. That is the path that _open resolved, unless that
    // directory, or one on its way, is a link now (the files are where it
    // leads), or the store makes the paths of its files from [directory].
    final canonical = await Directory(_root).resolveSymbolicLinks();
    final waited = Stopwatch()..start();
    for (
      Future<void>? holder;
      (holder = _holderOf(canonical, waited, sweeps: false)) != null;
    ) {
      await holder;
    }
    // File locks do not exclude a second store in the same process.
    if (!_openDirectories.add(canonical)) {
      throw NetCacheStoreLockedException(directory.path);
    }
    final done = _sweeps[canonical] = Completer<void>();
    RandomAccessFile? handle;
    try {
      final opened = await File(_path('lock')).open(mode: FileMode.append);
      try {
        await opened.lock(FileLock.exclusive);
      } on FileSystemException catch (e) {
        await opened.close();
        throw NetCacheStoreLockedException(directory.path, e);
      }
      handle = opened;
      await _deleteStoredFiles();
    } finally {
      if (handle != null) {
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
      // Only once the handle is closed (see _releaseLock).
      _openDirectories.remove(canonical);
      _sweeps.remove(canonical);
      done.complete();
    }
  }

  /// Under the lock of [_sweepDirectory]: deletes the files that the store
  /// keeps in its directory. First the index file and the metadata files
  /// of partial bodies, which a later run would read: when one of them
  /// cannot be deleted, this throws that error, once it has tried the
  /// others. Then the bodies, the files of headers, the temporary files
  /// and the files of new indexes that runs left, which nothing names
  /// once those are gone: those that cannot be deleted are told, in one
  /// report. In a directory with no index whose folders hold what is not a
  /// store's (see [_foreignFolder]), only the files of the forms of the
  /// store's names, one by one.
  Future<void> _deleteStoredFiles() async {
    final foreign = !await _hasIndexFile() && await _foreignFolder() != null;
    Object? failure;
    StackTrace? failureStack;
    Future<void> deleteRead(String path) async {
      try {
        await _retry('delete', path, () => File(path).delete());
      } on PathNotFoundException {
        // Not there.
      } on FileSystemException catch (error, stack) {
        failure ??= error;
        failureStack ??= stack;
      }
    }

    // Not an "index" that is not a file (see _foreignFolder).
    if (await _hasIndexFile()) await deleteRead(_path('index'));
    try {
      await for (final item in Directory(_path('partial')).list()) {
        if (item is File &&
            _isFixedName(item.path) &&
            (!foreign ||
                _ownNames['partial']!.hasMatch(item.uri.pathSegments.last))) {
          await deleteRead(item.path);
        }
      }
    } on PathNotFoundException {
      // No partial body.
    } on FileSystemException catch (error, stack) {
      failure ??= error;
      failureStack ??= stack;
    }
    var left = 0;
    for (final name in [
      'data',
      'headers',
      'partial',
      'tmp',
      // Not those of a store that throws, which it may use while it runs.
      if (_fallback != null) 'files',
    ]) {
      final dir = Directory(_path(name));
      if (foreign) {
        left += await _deleteOwnNamed(dir, _ownNames[name]!);
        continue;
      }
      try {
        await _retry('delete', dir.path, () => dir.delete(recursive: true));
      } on PathNotFoundException {
        // Not there.
      } on FileSystemException {
        left += await _countFiles(dir);
      }
    }
    final newIndex = RegExp(r'^index\.(?:[0-9a-f]+\.tmp|tmp|restored)$');
    try {
      await for (final item in Directory(_root).list()) {
        if (item is! File || !newIndex.hasMatch(item.uri.pathSegments.last)) {
          continue;
        }
        try {
          await _retry('delete', item.path, item.delete);
        } on PathNotFoundException {
          // Gone meanwhile.
        } on FileSystemException {
          left++;
        }
      }
    } on FileSystemException {
      // Not listed: those files are deleted when a store opens the
      // directory.
    }
    final error = failure;
    if (error != null) Error.throwWithStackTrace(error, failureStack!);
    if (left == 0) return;
    final leftError = NetCacheStoreException(
      '$left files that earlier runs stored in the disk cache in '
      '${directory.path} could not be deleted. No entry names them any '
      'more: the next store that opens the directory deletes them',
    );
    logMessage(
      enabled: logLevel,
      handler: onLog,
      package: 'net_cache',
      level: LogLevel.warning,
      message: leftError.message,
      time: DateTime.now(),
    );
    _report(leftError, StackTrace.current);
  }

  /// Deletes the files in [dir] whose names have [form], and nothing else;
  /// returns how many of them could not be deleted.
  Future<int> _deleteOwnNamed(Directory dir, RegExp form) async {
    var left = 0;
    try {
      await for (final item in dir.list(followLinks: false)) {
        if (item is! File || !form.hasMatch(item.uri.pathSegments.last)) {
          continue;
        }
        try {
          await _retry('delete', item.path, item.delete);
        } on PathNotFoundException {
          // Gone meanwhile.
        } on FileSystemException {
          left++;
        }
      }
    } on FileSystemException {
      // Missing, or not a folder: none of the store's files.
    }
    return left;
  }

  /// The number of files in [dir] and below, as far as it can be listed.
  static Future<int> _countFiles(Directory dir) async {
    var count = 0;
    try {
      await for (final item in dir.list(recursive: true)) {
        if (item is File) count++;
      }
    } on FileSystemException {
      // Not counted.
    }
    return count;
  }

  /// After a fallback to memory while the store ran (see
  /// [_fallBackToMemory]): deletes again, by their names, the files that
  /// this store wrote in the directory that it left and could not delete
  /// then. Those that reads or writers still use are not counted: they go
  /// when those end. Throws the error of the removal of [scope] when
  /// files are left; without a [scope] (at a close with no failed removal
  /// owed), their number is logged only (each file at the debug level).
  Future<void> _deleteOwnFilesLeft(CacheClearScope? scope) async {
    final (:left, inUse: _) = await _retryOwnFiles(warn: scope == null);
    if (left == 0 || scope == null) return;
    _clearOwed = _wider(_clearOwed, scope);
    throw NetCacheStoreException.incompleteClear(
      '$left files that this store wrote in the disk cache in '
      '${directory.path}, which it left, could not be deleted',
      scope,
    );
  }

  /// Tries once more to delete the files that this store wrote in the
  /// directory that it left and could not delete then (see
  /// [_deleteOwnFilesLeft]), and returns how many are left ([left]) and
  /// how many reads or writers still use ([inUse]: they go when those
  /// end, and are not counted in [left]; a writer that has no file yet
  /// is in neither). When none is left, no removal owes anything any more.
  /// With [warn], one warning tells the number of those that cannot be
  /// deleted, instead of one for each file at each try (a caller that
  /// throws an error with that number passes false).
  Future<({int left, int inUse})> _retryOwnFiles({bool warn = true}) async {
    // Those of the fallback that are still being deleted.
    await _deleting;
    final own = _ownFiles;
    if (own == null) return (left: 0, inUse: 0);
    bool inUse(String path) =>
        _pins.containsKey(path) || _writing.contains(path);
    for (final path in own.toList()) {
      if (!inUse(path)) await _delete(File(path), summarized: true);
    }
    // A read that ended meanwhile deletes its file in the background.
    await _deleting;
    var left = 0;
    var used = 0;
    for (final path in own.toList()) {
      if (_pins.containsKey(path)) {
        used++;
      } else if (!_writing.contains(path)) {
        left++;
      } else if (await File(path).exists()) {
        // A writer opens its file at its first bytes.
        used++;
      }
    }
    if (left == 0) {
      _clearOwed = null;
    } else if (warn) {
      logMessage(
        enabled: logLevel,
        handler: onLog,
        package: 'net_cache',
        level: LogLevel.warning,
        message:
            '$left files that this store wrote in the disk cache in '
            '${directory.path}, which it left, could not be deleted again',
        time: DateTime.now(),
      );
    }
    return (left: left, inUse: used);
  }

  /// What [close] does when a [beforeClear] could not delete everything:
  /// tries once more (the files of partial bodies, and the index file of
  /// the version before, see [_indexDropOwed]), and tells a failure to
  /// [onError] and the log. A store that left its directory while it ran
  /// also tries once more to delete its own files there without that (see
  /// [_deleteOwnFilesLeft]).
  Future<void> _retryOwedClear() async {
    try {
      await _sweeping;
    } on Object {
      // Told by its beforeClear.
    }
    final scope = _clearOwed;
    try {
      if (_directoryNotOpened) {
        if (scope != null) await _deleteEarlierRuns(scope);
      } else if (_fallback != null) {
        await _deleteOwnFilesLeft(scope);
      } else if (scope != null) {
        await _deletePartsLeft(scope);
      }
    } on Object catch (error, stack) {
      _toldAtClose(error, stack);
    }
    final indexScope = _indexDropOwed;
    if (indexScope != null && !_directoryNotOpened && _fallback == null) {
      try {
        await _dropIndexOfVersionBefore();
        _indexDropOwed = null;
      } on FileSystemException catch (error, stack) {
        _toldAtClose(
          NetCacheStoreException.incompleteClear(
            _indexOfVersionBeforeLeft,
            indexScope,
            error,
          ),
          stack,
        );
      }
    }
  }

  void _toldAtClose(Object error, StackTrace stack) {
    logMessage(
      enabled: logLevel,
      handler: onLog,
      package: 'net_cache',
      level: LogLevel.warning,
      message: 'When the store closed: $error',
      time: DateTime.now(),
      error: error,
      stackTrace: stack,
    );
    _report(error, stack);
  }

  static CacheClearScope _wider(CacheClearScope? a, CacheClearScope b) =>
      a == CacheClearScope.all ? a! : b;

  Future<void> _clearUnlessTaken() async {
    // Queued at once under the index lock, before a close that comes
    // after it. When the directory is not this store's (see
    // _ownsDirectory), it is restored first (locked again, or the store
    // falls back to memory), and the clear tried again.
    var cleared = await _journalLock.run(_clearIfOwned);
    if (!cleared) {
      await _ensureReady();
      cleared = await _journalLock.run(_clearIfOwned);
    }
    NetCacheStoreException? notLocked;
    if (!cleared && _fallback == null) {
      // Closed meanwhile: nothing is cleared.
      _checkOpen();
      // The directory could not be locked again (its errors went to
      // onError), so the store cannot empty it: it may be another
      // store's. As when another store holds it, this one works in memory
      // from now on, and deletes its own files by their names (each
      // once): nothing of it is served any more in this run, nor in the
      // next unless files could not be deleted.
      notLocked = NetCacheStoreException(
        'The disk cache in ${directory.path} could not be locked again to '
        'clear it: it works in memory, and deletes the files that it wrote '
        'there',
      );
      await _takenByAnotherStore(notLocked, StackTrace.current);
    }
    // Fallen back to memory meanwhile, by the restore, or above.
    await _fallback?.clear();
    if (notLocked == null) return;
    // Whether every file went is known once their deletes ended, and
    // tried once more (see _deleteOwn).
    final (:left, :inUse) = await _retryOwnFiles(warn: false);
    final cannot =
        'The disk cache in ${directory.path} could not be locked again to '
        'clear it: it works in memory, and';
    if (left == 0) {
      final used = inUse == 0
          ? ''
          : ', except $inUse that reads or writes still use, which go when '
                'those end';
      throw NetCacheStoreException(
        '$cannot deleted the files that it wrote there$used',
        notLocked,
      );
    }
    final used = inUse == 0
        ? ''
        : '; $inUse more that reads or writes still use go when those end';
    _clearOwed = _wider(_clearOwed, CacheClearScope.all);
    throw NetCacheStoreException.incompleteClear(
      '$cannot $left files that it wrote there could not be deleted (it '
      'tries again at the next flush, sign-out or clear, and when it '
      'closes)$used',
      CacheClearScope.all,
      notLocked,
    );
  }

  /// Under the index lock: empties the store, unless its directory is not
  /// its own. Returns false then.
  Future<bool> _clearIfOwned() async {
    if (_fallback != null) return true;
    // Closed meanwhile (while the directory was restored): nothing is
    // cleared.
    _checkOpen();
    if (!await _ownsDirectory()) return false;
    _flushTimer?.cancel();
    _flushTimer = null;
    final journal = _journal;
    _journal = null;
    await _closeIndexHandle(journal);
    // What waits to be written is dropped here, and not before the wait
    // above. Dropping it, advancing the generation and emptying the
    // entries (the two last are what _reset does before its first wait)
    // are one stretch with no wait in it: keep them so. With a wait
    // between the drop and the two others, an update of the indexed
    // fields of an entry that reached the store meanwhile still found the
    // entry, and its record was left to wait and was then added to the
    // empty index of this clear: the next start found an entry that the
    // clear had removed (and returned it, when its files could not be
    // deleted either).
    _pendingRecords.clear();
    _pendingTouches.clear();
    try {
      await _reset(clearing: true);
    } on Object catch (error) {
      // The entries in memory are gone, and the index file may still name
      // them: it is written anew, from the entries in memory, before
      // anything is added to it (see _indexStale). The next flush does
      // that: the store starts one by itself.
      _markIndexStale();
      _noteMissing(error);
      rethrow;
    }
    // Not after a fallback to memory meanwhile.
    if (_fallback == null) {
      // The index file is the empty one (also after a clear before this
      // one that could not write it).
      await _reopenIndex();
      _indexWritten();
    }
    return true;
  }

  /// The [clear] in progress, if any.
  Future<void>? _clearing;

  /// Whether the index file cannot be relied on, and has to be written
  /// anew from the entries in memory before anything is added to it.
  /// Either a clear emptied the entries in memory and could not write the
  /// empty index, so the file still names the entries from before the
  /// clear; or a write to the file failed (see [_abandonIndexFile]), so
  /// the file lacks records, of removals perhaps, or ends with a part of
  /// one; or the file could not be opened again to add to it (see
  /// [_reopenIndex]). Until [_replaceStaleIndex] succeeds, the file is not opened for
  /// appending ([_journal] stays null) and what is stored is in memory
  /// only: a record added to that file would keep, for the next start,
  /// entries that were cleared or removed, or could not be read there.
  /// Not to return a response that was removed comes before keeping what
  /// is stored meanwhile. Each flush tries again: those that the store
  /// starts by itself (one when this is set, and one after each attempt
  /// that failed, at longer and longer intervals: see [_flushDelayNow];
  /// after the attempt that followed the longest interval, the next
  /// change of the store starts the next one), and those of [flush] and
  /// [close] that start once this is set, and a [flush] or a [close] that
  /// was already waiting for the index lock when a write failed (see
  /// [_flushRestoring]). A flush that the store started by itself and
  /// that was already waiting then returns without trying (it checked
  /// this before it waited); the flush that the store starts when this is
  /// set tries after [flushDelay].
  bool _indexStale = false;

  /// The index file is still the one of the version before that the store
  /// read when it opened, and could not write anew then (see
  /// [_rewriteIndexOfVersionBefore]): it holds the Vary values themselves.
  /// Until an index file is put in place, or [_dropIndexOfVersionBefore]
  /// deleted it.
  bool _indexOfVersionBefore = false;

  /// How many times the index file was marked (see [_markIndexStale]):
  /// tells [flush] and [close] whether their flush marked the file, also
  /// when the file was marked before and written anew during that flush.
  int _indexMarks = 0;

  /// The [_replaceStaleIndex] in progress, if any.
  Future<void>? _replacingIndex;

  /// How many attempts of [_replaceStaleIndex] ended without the index in
  /// place: tells a flush of the store itself whether one failed since it
  /// started (see [_flushPending]).
  int _rewritesFailed = 0;

  /// The last failure of [_replaceStaleIndex], and whether the log and
  /// [onError] were told of the failure since the index was last written:
  /// a failure that lasts is told once, not at each flush.
  Object? _staleIndexFailure;
  bool _staleIndexLogged = false;
  bool _staleIndexReported = false;

  /// The interval of the store's own flushes while [_replaceStaleIndex]
  /// keeps failing, or while the store cannot tell whose the directory is
  /// (see [_flushDelayNow]), or null for [flushDelay].
  Duration? _staleIndexRetryDelay;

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

  /// Writes what is pending to the index and syncs it, as
  /// [CacheStore.flush] does; then waits for the reads that were let go to
  /// give their files back, 1 second at most (see [close]); then deletes
  /// the files that wait to be deleted, and tries again those whose
  /// delete failed.
  ///
  /// A store that left its directory while it ran (see [fallbackToMemory])
  /// tries again here to delete the files of its own that it could not
  /// delete there. Unlike a removal that it cannot write, it does not
  /// throw when some of them are still left: it logs one warning with
  /// their number, and the next `clearAuthorized` or `clear` of the cache
  /// (of a shared cache, `clear`) tells them with
  /// [NetCacheStoreException.incompleteClear].
  @override
  Future<void> flush() async {
    await _ensureReady();
    if (_fallback != null) {
      await _waitForReadsLetGo('flush');
      // Nothing to write in memory. The files that this store wrote in
      // the directory it left are deleted in the background: gone when
      // this returns, as after a flush to the directory. Those that could
      // not be deleted are tried once more (a failure is told by the
      // removal that owes it, by close, and in one warning of the log
      // with their number). A store in memory since it
      // opened wrote none there: what it owes is of earlier runs.
      if (_directoryNotOpened) {
        await _deleting;
      } else {
        await _retryOwnFiles();
      }
      return;
    }
    // This flush takes over the one that the store had waiting, if any.
    final waiting = _flushTimer != null;
    _flushTimer?.cancel();
    _flushTimer = null;
    var written = false;
    try {
      await _flushRestoring();
      written = true;
    } finally {
      // When this flush could not do what that one was for, the store
      // has its flush again: after the flush that followed the longest
      // interval none is started (see _flushAgainLater), and the one
      // that waited would be lost.
      if (waiting && _flushIsOwed) _scheduleFlush();
      // After the index is written and synced, which an app that goes to
      // the background needs before the system may stop it: the files
      // that reads let go still used are deleted once those reads give
      // them back.
      await _waitForReadsLetGo('flush');
      // While the mark of a removal waits to go (see _unmarkIfDone): what
      // reached the store during that wait is written too, as when the
      // wait came first, so that the mark does not stay for it.
      if (written &&
          _marked != null &&
          _pendingRecords.isNotEmpty &&
          _fallback == null) {
        try {
          await _flushPending(sync: true, compact: false);
        } on Object catch (error, stack) {
          _report(error, stack);
        }
      }
      // Also when the index could not be written: the files of removed
      // entries are gone when this returns or throws (what a sign-out
      // relies on, see NetCache.clearAuthorized), unless they cannot be
      // deleted either. Those of the removals that go on meanwhile (as
      // those of a trim) are not waited for.
      await _deletesQueuedNow();
      await _retryPendingDeletes();
    }
    await _unmarkIfDone();
  }

  /// Flushes, and when the directory turned out to be gone (see
  /// [_ownsDirectory]), restores it first and flushes again: the records
  /// are written, as [flush] and [close] promise, unless the store falls
  /// back to memory, or this throws.
  ///
  /// Flushes once more, as [close] does, when the index file was marked
  /// during that flush (see [_markIndexStale]: a write of another flush
  /// that this one waited for failed, or the file could not be opened
  /// again), which writes the index anew or throws, and when something
  /// waits to be written after it (what reached the store while it
  /// wrote). Once: not a third time. That second flush starts no
  /// compaction: one that the first one could not finish would fail
  /// again, and be told twice; the next flush starts it.
  Future<void> _flushRestoring() async {
    final marks = _indexMarks;
    await _flushPending(sync: true);
    if (_fallback != null) return;
    if (_directoriesGone) {
      await _ensureReady();
      if (_fallback == null) await _flushPending(sync: true);
      return;
    }
    if ((_indexStale && _indexMarks != marks) || _somethingWaits) {
      await _flushPending(sync: true, compact: false);
    }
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

  /// Writes what waits to the index file, waits for the files of the
  /// removed entries to be deleted, and releases the directory. From this
  /// call on the store takes no new entry, and no update of an entry that
  /// writes its file of headers. A removal or a read of an entry, or an
  /// update of the fields that the index holds, that still reaches it
  /// while it writes is written too, by a second write, the last one.
  /// What reaches the store once its last write began (during the second
  /// write, or after the last one, while the store waits for the files to
  /// be deleted) may not be written: an entry removed then, whose files
  /// could not be deleted either, can be found again when the store is
  /// opened next. So wait for the calls in progress, a `remove` for
  /// example, before you close the store.
  ///
  /// The file of an entry removed while a read uses it is deleted when the
  /// read ends. A read that was let go before its end (its stream
  /// cancelled, by the app or by a cache that closes) closes its file a
  /// moment later, later on Windows: close, like [flush] (once it has
  /// written the index) and [clear], waits for that, 1 second at most,
  /// with a warning in the log past it, but not for the read of an
  /// encrypted body that still waits for a file slot (see
  /// [maxOpenFiles]). Past the wait, and for such a read, close
  /// deletes the file all the same on platforms other than Windows (unless
  /// something else still uses it); on Windows the file stays until the
  /// store is opened next.
  ///
  /// On platforms other than Windows, when a `clear` that was not waited
  /// for cannot lock the directory again, it moves the store to memory;
  /// a `close` called during that returns once the store closed its index
  /// file and its lock file there.
  ///
  /// A later call returns when the first one does, once the directory is
  /// released. It waits 10 seconds at most, with a warning in the log, and
  /// returns then while the first call goes on (a close that writes a large
  /// index or deletes many files on a slow disk, or a first call made under
  /// the fake clock of a test that no longer runs, which does not end). A
  /// call made from within the first one, or from a timer or future that
  /// code it runs started (an `onLog`, for example), returns at once, as
  /// before.
  @override
  Future<void> close() async {
    if (_closeEnded || Zone.current[_closingKey] != null) return;
    if (_closing) return _afterFirstClose();
    try {
      await runZoned(_closeOnce, zoneValues: {_closingKey: true});
    } finally {
      _closeEnded = true;
      _endClosingMark();
      for (final waiter in _closeWaiters) {
        waiter.complete();
      }
      _closeWaiters.clear();
    }
  }

  /// Whether the first call of [close] ended.
  bool _closeEnded = false;

  /// The key of the zone of the first call of [close], of this store (the
  /// first call of another one, made within it, has its own): a call made
  /// within it does not wait for it.
  final _closingKey = Object();

  /// The later calls of [close] that wait for the first one.
  final _closeWaiters = <Completer<void>>[];

  /// A later call of [close]: it waits for the first one in its own zone
  /// (the future of the first one completes in the zone of that call,
  /// which may be the fake clock of a test that no longer runs), within 10
  /// seconds.
  Future<void> _afterFirstClose() async {
    final waiter = Completer<void>();
    _closeWaiters.add(waiter);
    final timer = Timer(const Duration(seconds: 10), () {
      if (waiter.isCompleted) return;
      _closeWaiters.remove(waiter);
      // Before the log, which may throw.
      waiter.complete();
      _warn(
        'close did not wait longer than 10 s for the close called before '
        'it, which goes on',
      );
    });
    try {
      await waiter.future;
    } finally {
      timer.cancel();
    }
  }

  Future<void> _closeOnce() async {
    _closing = true;
    _markClosing();
    final ready = _ready;
    // A store that never opened is closed at once: an operation that came
    // while this waits below would open it, and leave its directory
    // locked by a store that is closed.
    if (ready == null) _closed = true;
    if (ready != null) {
      try {
        await ready;
      } on Object {
        // The store never opened.
      }
      // One that opened meanwhile holds its directory now.
      _markClosing();
    }
    _flushTimer?.cancel();
    _flushTimer = null;
    await _retryOwedClear();
    await _waitForReadsLetGo('close');
    final fallback = _fallback;
    if (fallback != null) {
      _closed = true;
      await _afterClosingWork();
      await _background;
      await _compaction;
      await _afterReplacingIndex();
      await _deleting;
      await _restoring;
      await _deleteOwnFilesInUse();
      await _retryingSome;
      // The store gave up the directory, and may still be closing its
      // index file and lock file there: close returns once they are
      // closed.
      await _givingUp;
      await _releaseLock();
      await fallback.close();
      return;
    }
    final marks = _indexMarks;
    try {
      // Not restored here: a directory that was deleted, or that another
      // store used meanwhile, is left as it is. Whether the index is open
      // is checked under its lock (a compaction closes it for the moment
      // in which it installs its file).
      await _flushPending(sync: true);
    } on Object catch (error, stack) {
      _reportFlushFailure(error, stack);
    }
    if ((_indexStale && _indexMarks != marks) || _somethingWaits) {
      // No flush comes after a close, so this one flushes once more:
      // - when the index file was marked during that flush (its write
      //   failed, or the file could not be opened again), also when it
      //   was marked before and written anew in between: the index is
      //   written anew now;
      // - when something waits to be written after that flush: a removal
      //   or a read of an entry, or an update of its indexed fields, that
      //   reached the store while the flush wrote (once the close began
      //   the store refuses a commit, and an update that writes the file
      //   of headers, and nothing else), or what a flush that failed left.
      // Once, and no third time: what reaches the store during this
      // second flush is not written, nor what reaches it after the last
      // flush (this one, or the one above when it was the only one),
      // while close waits for the deletes below, unless a flush that the
      // timer of the store started comes during that wait.
      //
      // How many times a close flushes (twice at most; a flush that the
      // timer of the store started can still run while close waits for
      // the deletes):
      // - not marked before; the flush works, cannot read the owner file,
      //   or finds it gone: once, or twice when something waits after it;
      // - not marked before; the write fails, or the index cannot be
      //   opened again after a compaction: twice (the second writes the
      //   index anew);
      // - marked before; the index is written anew, cannot be written
      //   anew, is written anew and cannot be opened, or the owner file
      //   cannot be read: once, or twice when something waits after it;
      // - marked before; the index is written anew, and the write of what
      //   was queued meanwhile fails: twice.
      try {
        await _flushPending(sync: true);
      } on Object catch (error, stack) {
        _reportFlushFailure(error, stack);
      }
    }
    if (!Platform.isWindows) await _deleteFilesOfReadsLetGo();
    await _retryingSome;
    await _deleting;
    await _retryPendingDeletes();
    // The mark of a removal goes when what it marks is written now.
    await _unmarkIfDone();
    _closed = true;
    _generation++;
    // One that the flushes above scheduled (after an attempt to write the
    // index anew that failed, after a flush that could not tell whose the
    // directory is, or when the index file was marked), or a restore
    // during close.
    _flushTimer?.cancel();
    _flushTimer = null;
    // Prepares in progress write no more files, and delete theirs.
    await _afterClosingWork();
    await _background;
    await _compaction;
    await _afterReplacingIndex();
    await _restoring;
    // The deletes of a fallback to memory meanwhile.
    await _deleting;
    await _journalLock.run(() async {
      await _journal?.close();
      _journal = null;
    });
    // A fallback to memory meanwhile (by a restore, or the last flush).
    if (_fallback != null) await _deleteOwnFilesInUse();
    await _releaseLock();
    await _fallback?.close();
  }

  /// Waits for an index that is being written anew (see
  /// [_replaceStaleIndex]), as [close] waits for a compaction: one that a
  /// flush started during the close stops at its next step, and closes and
  /// deletes its file before the close returns. Whether it failed is told
  /// by the flush that started it.
  Future<void> _afterReplacingIndex() async {
    try {
      await _replacingIndex;
    } on Object {
      // Told by its flush.
    }
  }

  /// After a fallback to memory, as the store closes: its own files that
  /// reads still use, and those of writers that did not end, go now, since
  /// the directory may be another store's, which could read them. (A store
  /// falls back only where an open file can be deleted.)
  Future<void> _deleteOwnFilesInUse() async {
    final own = _ownFiles ?? const <String>{};
    for (final path in {..._deferredDeletes, ..._writing}) {
      if (own.contains(path)) await _deleteNow(path);
    }
    _deferredDeletes.clear();
  }
}

/// No directory at the path of a store that could not open its directory,
/// when it deletes what earlier runs stored there (see
/// [DiskStore.beforeClear]).
final class _DirectoryNotFound extends FileSystemException {
  const _DirectoryNotFound(String path)
    : super('No directory found at this path', path);
}

/// An error of reading a body file, within the decryption of the body.
final class _ReadFailure {
  _ReadFailure(this.error);

  final Object error;
}

/// The files of a version of an entry, moved in place and not in the index
/// yet (see [DiskStore._prepare]).
final class _PreparedFiles {
  _PreparedFiles({
    required this.id,
    required this.version,
    required this.fileExtension,
    required this.bodyName,
    required this.headersName,
  });

  final String id;
  final int version;
  final String? fileExtension;
  final String bodyName;
  final String headersName;

  /// The headers written, once they are.
  Map<String, String>? headers;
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
    _store._writing.add(_tmp.path);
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
    if (_store._closed || _store._fallback != null) {
      // No new file in a directory that may be another store's.
      _fail(
        NetCacheStoreException(
          'The disk cache in ${_store.directory.path} is no longer used',
        ),
      );
      return;
    }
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

  /// Once the temporary file is moved in place or deleted.
  void _forget() => _store._writing.remove(_tmp.path);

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

  /// The files moved in place by [prepareCommit], or its error.
  Future<_PreparedFiles>? _preparing;

  @override
  Future<void> prepareCommit(CacheEntry entry) {
    // Reported by the commit.
    if (_done) return Future.value();
    // Outside the cache's write lock: it may wait for a file slot, within
    // the bound of finishWriting (see maxOpenFiles).
    final preparing = _preparing ??= _prepare(entry, slotNow: false);
    // Its error is reported by the commit.
    return preparing.then<void>((_) {}, onError: (Object _) {});
  }

  Future<_PreparedFiles> _prepare(
    CacheEntry entry, {
    required bool slotNow,
  }) async {
    // Started first: a writer that took no bytes opens its file here.
    final finishing = finishWriting();
    // Under the cache's write lock (a commit not prepared before): never
    // waits for a slot.
    if (slotNow) _takeSlotNow();
    await finishing;
    _checkWritten(entry);
    return _store._prepare(_tmp, entry);
  }

  /// Throws if [entry] is not the entry of this writer, or if writing the
  /// body failed.
  void _checkWritten(CacheEntry entry) {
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
  }

  @override
  Future<CacheEntry> commit(CacheEntry entry) async {
    if (_done) throw StateError('The writer is closed.');
    _done = true;
    try {
      final preparing = _preparing;
      if (preparing != null) {
        // Prepared outside the lock; a slot it still waits for is taken
        // now.
        _takeSlotNow();
      }
      final files =
          await (preparing ?? (_preparing = _prepare(entry, slotNow: true)));
      return await _store._indexPrepared(
        files,
        entry,
        storedSize: _plain == null ? null : _stored,
      );
    } on Object catch (error) {
      _store._noteMissing(error);
      await _deleteTmp();
      rethrow;
    } finally {
      _release();
      _forget();
    }
  }

  /// Keeps the bytes written so far as the partial body [partial].
  Future<bool> _keepAsPartial(CacheEntry partial) async {
    if (_done) return false;
    if (_preparing != null) {
      // Its body is no longer a partial body.
      await abort();
      return false;
    }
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
      _forget();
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
      final preparing = _preparing;
      if (preparing != null) {
        try {
          _store._dropPrepared(await preparing);
        } on Object {
          // Nothing was prepared: the prepare deleted what it made.
        }
      }
    } finally {
      _release();
      await _deleteTmp();
      _forget();
    }
  }

  Future<void> _deleteTmp() async {
    // Unless a read uses it (a partial body that this writer continued):
    // deleted when the read ends.
    await _store._delete(_tmp);
  }
}

/// What [DiskStore._readIndex] read: the index, or the error that it met.
typedef _IndexRead = ({_IndexData? data, (Object, StackTrace)? failure});

/// What [DiskStore._readPartials] read: the files to delete in the
/// directory of parts, or the error that its listing met.
typedef _PartialsRead = ({List<String> left, (Object, StackTrace)? failure});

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
      final retries =
          !DiskStore.debugRetryOnNoPlatform &&
          (Platform.isWindows || DiskStore.debugRetryOnAllPlatforms);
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
