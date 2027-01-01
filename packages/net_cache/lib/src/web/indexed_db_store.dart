import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:meta/meta.dart';
import 'package:web/web.dart' as web;

import '../cache_entry.dart';
import '../cache_info.dart';
import '../digest.dart';
import '../entry_binding.dart';
import '../errors.dart';
import '../keys.dart';
import '../logging.dart';
import '../memory_store.dart';
import '../slices.dart';
import '../store.dart';
import '../store_cipher.dart';

const _formatName = 'net_cache.idb';
const _formatVersion = 3;

/// The version of the index of net_cache 0.1.0 and 0.2.0, which the store
/// writes anew as [_formatVersion] when it opens it: the same records,
/// with the Vary values themselves in place of their hashes.
const _formatVersionBefore = 2;

const _indexStore = 'index';
const _bodyStore = 'bodies';

/// The key of the header record in the index store; never an entry id
/// (which is hex digits).
const _headerKey = '#header';

/// The lowest byte limit that the browser's estimate sets, so that writes
/// are still tried (and the estimate read again when one is refused).
const _minimumBytes = 1024 * 1024;

/// The longest slice of work, in microseconds, between two returns to the
/// event loop when the store reads its index again.
const _sliceMicroseconds = 500;

/// What a store tells the other stores of its database when a removal of
/// a scope starts: this, followed by the name of the scope.
const _clearedMessage = 'net_cache.cleared:';

/// A [CacheStore] that keeps bodies and metadata in the browser's
/// IndexedDB, so that they survive reloads and new visits. For the web
/// only (JavaScript and WebAssembly).
///
/// The database has two object stores: the index (one record per entry,
/// with its metadata and response headers) and the bodies (one
/// `ArrayBuffer` per entry). The index is read once, on first use, and
/// kept in memory; access times are written in batches. Each body is
/// written with its index record in one transaction.
///
/// The byte limit is [maxBytes] or the space the browser grants
/// (`navigator.storage.estimate()`), whichever is smaller. When the
/// browser refuses a write for lack of space, the store reads the estimate
/// again, removes its least recently used entries (at least a tenth of its
/// bytes, logged at [LogLevel.info]) and tries once more; when that fails
/// too, the write throws a [NetCacheStoreFullException], and `NetCache`
/// returns the response without storing it. The store does not
/// ask for persistent storage, so the browser may delete it when space is
/// low.
///
/// Tabs of the same origin share the database. Each tab keeps its own
/// copy of the index, which does not follow the writes of other tabs: an
/// entry whose body another tab removed is a miss and leaves the index.
/// When another tab upgrades the database, the store closes it and opens
/// it again on its next operation. A sign-out reaches every tab: before
/// `NetCache.clearAuthorized` removes, the store reads the index again
/// (see [beforeClear]), and `NetCache.clear` empties the database. When
/// either starts, the store tells the stores of the other tabs (on a
/// `BroadcastChannel`; see [clearedElsewhere]), and their caches sign out
/// as well (see On the web in the README).
///
/// It is not for the responses of users who sign in with cookies, which the
/// cache cannot see: see "Credentials that the cache cannot see" in the README.
///
/// The store works in windows and in workers. When IndexedDB cannot be
/// used (disabled, blocked, or in some private windows), or the database
/// that net_cache 0.1.0 or 0.2.0 wrote cannot be written anew with the
/// hashes of the Vary values (see `CacheEntry.varyValues`), the store
/// works in memory instead, with a warning in the log and a call to
/// [onError]; [isUsingMemoryFallback] tells. At a sign-out or a clear of
/// the cache, it then empties the database, when it can open it at that
/// moment (see [beforeClear]). The records with the values themselves that
/// a tab of an earlier version, still open, writes into the database are
/// written anew with the hashes when the store opens it, and when it reads
/// the index again before a sign-out.
///
/// With a [cipher], the store encrypts the bodies and the index records,
/// and the keys of both object stores are an HMAC of the entry ids (see
/// [StoreCipher]).
final class IndexedDbStore extends CacheStore implements SignOutTellingStore {
  /// Creates a store in the database [name].
  ///
  /// - [maxBytes]: the most bytes of bodies kept (50 MB), or less when the
  ///   browser grants less.
  /// - [maxEntries]: the most entries, or null for no limit.
  /// - [maxUnusedAge]: how long an unused entry is kept (30 days).
  /// - [flushDelay]: how long access times may wait before they are
  ///   written (1 second). [flush] writes them at once.
  /// - [cipher]: encrypts what the store writes (none by default). When
  ///   its [StoreCipher.id] differs from the one the database was written
  ///   with, or the database was written without one, the store empties
  ///   it.
  /// - [onError]: called for errors of background work, and when the store
  ///   works in memory instead.
  /// - [logLevel], [onLog]: logging, in the same form as the log of
  ///   `NetCache` ([LogLevel.warning]; `dart:developer` when [onLog] is
  ///   null).
  IndexedDbStore({
    this.name = 'net_cache',
    int maxBytes = 50 * 1024 * 1024,
    this._maxEntries,
    this._maxUnusedAge = const Duration(days: 30),
    this.flushDelay = const Duration(seconds: 1),
    this.cipher,
    this.onError,
    this.logLevel = LogLevel.warning,
    this.onLog,
  }) : assert(maxBytes >= 0, 'maxBytes must not be negative'),
       _maxBytes = maxBytes,
       _configuredMaxBytes = maxBytes;

  /// The name of the database.
  final String name;

  /// The longest delay before access times are written.
  final Duration flushDelay;

  /// Encrypts what the store writes, or null.
  final StoreCipher? cipher;

  /// Called for errors of background work.
  final void Function(Object error, StackTrace stackTrace)? onError;

  /// The most detailed level that the store logs.
  final LogLevel logLevel;

  /// Receives the store's log messages, or null for `dart:developer`.
  final LogHandler? onLog;

  /// [maxBytes] as given, then as the browser allows.
  int _maxBytes;
  final int _configuredMaxBytes;
  final int? _maxEntries;
  final Duration? _maxUnusedAge;

  Future<void>? _ready;
  MemoryStore? _fallback;
  Future<web.IDBDatabase>? _database;
  bool _closed = false;

  /// The widest scope of a [beforeClear] that could not empty the
  /// database, which [close] tries again; null when none is owed.
  CacheClearScope? _clearOwed;

  final _entries = <String, _Record>{};
  final _byKey = <String, Set<String>>{};
  int _bytes = 0;

  /// Access times not written yet, by id.
  final _pendingTouches = <String, int>{};
  Timer? _flushTimer;
  Future<void>? _background;

  /// The channel on which the stores of the database, in the other tabs
  /// of the site (and in this page), tell each other of their sign-outs
  /// and clears; null before the store opens, once it closed, and where
  /// the browser gives no `BroadcastChannel`.
  web.BroadcastChannel? _channel;

  /// The clears that the other stores told (see [clearedElsewhere]).
  late final _clearsElsewhere = StreamController<CacheClearScope>.broadcast(
    // From then on, not from the opening of the store, which its first use
    // starts: a cache learns also of a sign-out that comes before that.
    onListen: _listen,
    sync: true,
  );

  /// How many times the index in memory was emptied: by [_reset], or at a
  /// clear that another store told (see [_heard]). A reading again of the
  /// index that sees this change ([_readIndexAgain]) leaves the index as
  /// it is.
  int _emptied = 0;

  /// While [_readIndexAgain] runs: the ids that the store indexed or
  /// removed meanwhile; null otherwise.
  Set<String>? _changedMeanwhile;

  /// Serializes [_readIndexAgain].
  Future<void> _readingAgain = Future<void>.value();

  late final Hmac? _namer = switch (cipher) {
    null => null,
    final cipher => Hmac(sha256, cipher.nameKey),
  };

  @override
  int get maxBytes => _fallback?.maxBytes ?? _maxBytes;

  @override
  int? get maxEntries => _maxEntries;

  @override
  Duration? get maxUnusedAge => _maxUnusedAge;

  /// The sign-outs and clears of the other stores of the database: those
  /// of the other tabs of the site, and of another store of the same
  /// [name] in this page. Each store tells the others, on a
  /// `BroadcastChannel`, when a removal starts: a sign-out (its
  /// [beforeClear] with [CacheClearScope.authorized]) or a clear (its
  /// [clear], or [beforeClear] while it works in memory). A store learns
  /// of them once it has opened, until it closes, also while it works in
  /// memory; not of its own. Before it tells a clear here, a store that
  /// uses its database forgets the entries it knows (the other store
  /// empties the database); at a sign-out, the cache removes those of
  /// authorized requests that the store lists.
  @override
  Stream<CacheClearScope> get clearedElsewhere => _clearsElsewhere.stream;

  /// Whether the store works in memory because IndexedDB could not be
  /// used. Known after the first operation; see [isAvailable].
  bool get isUsingMemoryFallback => _fallback != null;

  /// Opens the store if needed, and returns whether it uses IndexedDB
  /// (false when it works in memory instead).
  Future<bool> isAvailable() async {
    await _ensureReady();
    return _fallback == null;
  }

  void _checkOpen() {
    if (_closed) throw StateError('The IndexedDbStore is closed.');
  }

  Future<void> _ensureReady() {
    _checkOpen();
    return _ready ??= _open();
  }

  /// The key of the records of the entry with [id]: the id, or with a
  /// cipher its HMAC.
  String _keyOf(String id) {
    final namer = _namer;
    return namer == null ? id : namer.convert(utf8.encode(id)).toString();
  }

  Future<void> _open() async {
    // First: a clear that another tab makes while this store reads the
    // index is not missed.
    _listen();
    try {
      await _load();
    } on Object catch (error, stack) {
      _warn(
        'IndexedDB cannot be used; the cache works in memory until the '
        'page reloads.',
        error,
        stack,
      );
      _entries.clear();
      _byKey.clear();
      _bytes = 0;
      _fallback = MemoryStore(
        maxBytes: min(_maxBytes, 32 * 1024 * 1024),
        maxEntries: _maxEntries,
        maxUnusedAge: _maxUnusedAge,
      );
      _report(error, stack);
      return;
    }
    await _limitToQuota();
    _background = _removeOrphanBodies();
  }

  /// The open database, opened again after another tab upgraded it.
  Future<web.IDBDatabase> _db() => _database ??= _openDatabase();

  /// Fails the opening of the database, for tests.
  @visibleForTesting
  static bool debugFailOpen = false;

  /// Aborts the transaction that writes anew an index of the version
  /// before (see [_formatVersionBefore]), and the one that writes anew the
  /// records with the values themselves that a version before wrote into
  /// an index of this version (see [_writePlainVaryAnew]), for tests.
  @visibleForTesting
  static bool debugFailUpgrade = false;

  /// Called, and waited for, before the transaction that writes anew an
  /// index of the version before, for tests.
  @visibleForTesting
  static Future<void> Function()? debugBeforeUpgrade;

  /// Opens the database at its current version (which another version of
  /// the package may have raised), and adds the object stores when they
  /// are missing.
  Future<web.IDBDatabase> _openDatabase() {
    late final Future<web.IDBDatabase> future;
    void forget() {
      if (identical(_database, future)) _database = null;
    }

    future = () async {
      if (debugFailOpen) {
        throw NetCacheStoreException('Opening the database $name failed');
      }
      var db = await _openAt(null);
      if (!_hasStores(db)) {
        final version = db.version + 1;
        db.close();
        db = await _openAt(version);
      }
      if (_closed) {
        db.close();
        throw StateError('The IndexedDbStore is closed.');
      }
      db
        ..onversionchange = (web.Event _) {
          // Another tab upgrades the database: let it. The next operation
          // opens it again.
          db.close();
          forget();
        }.toJS
        ..onclose = (web.Event _) {
          // Closed by the browser (the user cleared the site's data, for
          // example): the next operation opens it again.
          forget();
        }.toJS;
      return db;
    }();
    // A failed open is tried again by the next operation.
    future.then<void>((_) {}, onError: (Object _) => forget());
    return future;
  }

  static bool _hasStores(web.IDBDatabase db) =>
      db.objectStoreNames.contains(_indexStore) &&
      db.objectStoreNames.contains(_bodyStore);

  /// A transaction on [stores], on the database opened again once when it
  /// was closed meanwhile.
  Future<web.IDBTransaction> _transaction(
    List<String> stores,
    String mode,
  ) async {
    final names = [for (final store in stores) store.toJS].toJS;
    for (var attempt = 0; ; attempt++) {
      final future = _db();
      final db = await future;
      try {
        return db.transaction(names, mode);
      } on Object {
        // An InvalidStateError: the database was closed.
        if (attempt > 0) rethrow;
        if (identical(_database, future)) _database = null;
      }
    }
  }

  /// The IndexedDB of the window or worker.
  static web.IDBFactory get _factory {
    final factory = globalContext.getProperty<web.IDBFactory?>(
      'indexedDB'.toJS,
    );
    if (factory == null) {
      throw NetCacheStoreException('IndexedDB is not available');
    }
    return factory;
  }

  /// Opens the database at [version] (its current one when null), adding
  /// the missing object stores in an upgrade.
  Future<web.IDBDatabase> _openAt(int? version) {
    final completer = Completer<web.IDBDatabase>();
    final factory = _factory;
    final request = version == null
        ? factory.open(name)
        : factory.open(name, version);
    request
      ..onupgradeneeded = (web.Event _) {
        final db = request.result! as web.IDBDatabase;
        final names = db.objectStoreNames;
        if (!names.contains(_indexStore)) db.createObjectStore(_indexStore);
        if (!names.contains(_bodyStore)) db.createObjectStore(_bodyStore);
      }.toJS
      ..onsuccess = (web.Event _) {
        final db = request.result! as web.IDBDatabase;
        if (completer.isCompleted) {
          db.close();
          return;
        }
        completer.complete(db);
      }.toJS
      ..onerror = (web.Event event) {
        event.preventDefault();
        if (!completer.isCompleted) {
          completer.completeError(_errorOf(request.error, 'open'));
        }
      }.toJS
      ..onblocked = (web.Event _) {
        // Another tab keeps an older version open.
        if (!completer.isCompleted) {
          completer.completeError(
            NetCacheStoreException('Opening the database $name is blocked'),
          );
        }
      }.toJS;
    return completer.future;
  }

  /// Reads the index into memory, or empties the database when its header
  /// is missing or of another format or cipher. An index of the version
  /// before (see [_formatVersionBefore]) is written anew first, with the
  /// hashes of its Vary values (see [_upgrade]), and read then.
  Future<void> _load({bool upgraded = false}) async {
    final tx = await _transaction([_indexStore], 'readonly');
    final store = tx.objectStore(_indexStore);
    final keysRequest = store.getAllKeys();
    final valuesRequest = store.getAll();
    final keys = (await _result(keysRequest))! as JSArray<JSAny?>;
    final values = (await _result(valuesRequest))! as JSArray<JSAny?>;
    final keyList = keys.toDart;
    final valueList = values.toDart;
    int? headerVersion;
    final records = <(String, _Record)>[];
    final damaged = <String>[];
    var undecryptable = 0;
    final cipher = this.cipher;
    for (var i = 0; i < keyList.length; i++) {
      final key = (keyList[i]! as JSString).toDart;
      final bytes = _bytesOf(valueList[i]);
      if (key == _headerKey) {
        headerVersion = bytes == null ? null : _versionOf(bytes);
        continue;
      }
      if (bytes == null) {
        damaged.add(key);
        continue;
      }
      Uint8List plain;
      if (cipher != null) {
        try {
          plain = cipher.decrypt(bytes);
        } on Object {
          undecryptable++;
          damaged.add(key);
          continue;
        }
      } else {
        plain = bytes;
      }
      final record = _Record.decode(plain);
      if (record == null || _keyOf(record.entry.id) != key) {
        damaged.add(key);
        continue;
      }
      records.add((key, record));
    }
    if (headerVersion != _formatVersion &&
        headerVersion != _formatVersionBefore) {
      await _reset();
      return;
    }
    if (headerVersion == _formatVersionBefore) {
      // Once: the upgrade wrote the header of this version, or failed.
      if (upgraded) {
        throw NetCacheStoreException(
          'The index of the database $name stayed of the version before',
        );
      }
      await _upgrade();
      return _load(upgraded: true);
    }
    // Records that a tab of a version before 0.2.1 wrote since the index
    // is of this version: with the hashes in memory, and written anew.
    final plain = <String>[];
    for (final (key, record) in records) {
      final current = record.withPlainVaryHashed();
      if (!identical(current, record)) plain.add(key);
      _index(current);
    }
    if (plain.isNotEmpty) await _writePlainVaryAnew(plain);
    if (undecryptable > 0) {
      _warn(
        'Discarded $undecryptable records of the cache index that could not '
        'be decrypted',
      );
    }
    if (damaged.isNotEmpty) {
      _report(
        NetCacheStoreCorruptedException(
          'Discarded ${damaged.length} damaged records of the cache index',
        ),
        StackTrace.current,
      );
      await _deleteKeys(damaged);
    }
  }

  /// The version of the header [bytes], or null when it is not a header
  /// of this format and cipher.
  int? _versionOf(Uint8List bytes) {
    try {
      final header = jsonDecode(utf8.decode(bytes));
      if (header is! Map ||
          header['format'] != _formatName ||
          header['cipher'] != cipher?.id) {
        return null;
      }
      return switch (header['version']) {
        final int version => version,
        _ => null,
      };
    } on FormatException {
      return null;
    }
  }

  /// Writes anew an index of the version before (see
  /// [_formatVersionBefore]), in one transaction: each record with the
  /// hashes of the Vary values of its entry, and the header of this
  /// version. The records are read in that transaction, so that what
  /// another tab changed since [_load] read them is kept: a record that it
  /// removed (at a sign-out) is not written back, and an index that it
  /// wrote anew meanwhile (its header is of this version) is left as it
  /// is. Records that cannot be read are left to [_load]. When the
  /// transaction fails, nothing of the index changed: the store works in
  /// memory (see [_open]), and the next start tries again.
  Future<void> _upgrade() async {
    await debugBeforeUpgrade?.call();
    final tx = await _transaction([_indexStore], 'readwrite');
    final index = tx.objectStore(_indexStore);
    final header = index.get(_headerKey.toJS);
    final keys = index.getAllKeys();
    final values = index.getAll();
    // The requests run in order: the three results are in when the last
    // succeeds, while the transaction is still active.
    values.onsuccess = (web.Event _) {
      final bytes = _bytesOf(header.result);
      if (bytes == null || _versionOf(bytes) != _formatVersionBefore) return;
      final keyList = (keys.result! as JSArray<JSAny?>).toDart;
      final valueList = (values.result! as JSArray<JSAny?>).toDart;
      for (var i = 0; i < keyList.length; i++) {
        final key = keyList[i];
        if (!key.isA<JSString>()) continue;
        final name = (key! as JSString).toDart;
        if (name == _headerKey) continue;
        final record = _openRecord(_bytesOf(valueList[i]));
        if (record == null || _keyOf(record.entry.id) != name) continue;
        final hashed = record.withHashedVary();
        if (!identical(hashed, record)) {
          index.put(_buffer(_sealRecord(hashed)), key);
        }
      }
      index.put(_buffer(_header()), _headerKey.toJS);
      if (debugFailUpgrade) tx.abort();
    }.toJS;
    await _complete(tx, 'upgrade of the index');
  }

  /// Writes anew, with the hashes of their Vary values, the records with
  /// [keys] that hold the values themselves (see
  /// [_Record.withPlainVaryHashed]): those that a tab of a version before
  /// 0.2.1, which was not loaded again since, wrote into the index of this
  /// version. Each record is read in the transaction that writes it, so
  /// that what another tab changed meanwhile is kept. When the
  /// transaction fails, the records stay as they are (the store keeps the
  /// hashes in memory), and [onError] is told: the next start, or the next
  /// read of the index before a sign-out, tries again.
  Future<void> _writePlainVaryAnew(List<String> keys) async {
    try {
      final tx = await _transaction([_indexStore], 'readwrite');
      final index = tx.objectStore(_indexStore);
      for (final key in keys) {
        final request = index.get(key.toJS);
        request.onsuccess = (web.Event _) {
          final record = _openRecord(_bytesOf(request.result));
          if (record == null || _keyOf(record.entry.id) != key) return;
          final hashed = record.withPlainVaryHashed();
          if (!identical(hashed, record)) {
            index.put(_buffer(_sealRecord(hashed)), key.toJS);
          }
        }.toJS;
      }
      if (debugFailUpgrade) tx.abort();
      await _complete(tx, 'write');
    } on Object catch (error, stack) {
      final one = keys.length == 1;
      final records = one
          ? '1 record of the index of the IndexedDB database $name holds'
          : '${keys.length} records of the index of the IndexedDB database '
                '$name hold';
      _report(
        NetCacheStoreException(
          '$records the values of request headers that a Vary field names, '
          'as a tab of a version before 0.2.1 wrote them, and could not be '
          'written anew with their hashes: ${one ? 'it stays' : 'they stay'} '
          'so until the store tries again (at the next start, or before a '
          'sign-out)',
          error,
        ),
        stack,
      );
    }
  }

  Uint8List _header() => utf8.encode(
    jsonEncode({
      'format': _formatName,
      'version': _formatVersion,
      'cipher': ?cipher?.id,
    }),
  );

  /// Empties the database and writes the header.
  Future<void> _reset() async {
    _forgetIndex();
    final tx = await _transaction([_indexStore, _bodyStore], 'readwrite');
    final index = tx.objectStore(_indexStore);
    tx.objectStore(_bodyStore).clear();
    index
      ..clear()
      ..put(_buffer(_header()), _headerKey.toJS);
    await _complete(tx, 'clear');
  }

  /// Sets the byte limit to the smaller of [maxBytes] as given and what the
  /// browser grants (its quota less what other data of the origin uses),
  /// but not below [_minimumBytes].
  Future<void> _limitToQuota() async {
    try {
      final navigator = globalContext.getProperty<JSObject>('navigator'.toJS);
      final storage = navigator.getProperty<web.StorageManager>('storage'.toJS);
      final estimate = await storage.estimate().toDart;
      final available = estimate.quota - estimate.usage + _bytes;
      _maxBytes = min(_configuredMaxBytes, max(available, _minimumBytes));
    } on Object {
      // Not supported: the limit stays.
    }
  }

  /// Deletes the bodies that no index record refers to (left by a tab that
  /// was closed between the writes of another version). The keys of both
  /// object stores are read in the transaction that deletes, so that a
  /// body that another tab writes meanwhile is kept.
  Future<void> _removeOrphanBodies() async {
    try {
      final tx = await _transaction([_indexStore, _bodyStore], 'readwrite');
      final index = tx.objectStore(_indexStore);
      final bodies = tx.objectStore(_bodyStore);
      final bodyKeys = bodies.getAllKeys();
      final indexKeys = index.getAllKeys();
      // The requests run in order: both results are in when the second
      // succeeds, while the transaction is still active.
      indexKeys.onsuccess = (web.Event _) {
        final known = {
          for (final key in (indexKeys.result! as JSArray<JSAny?>).toDart)
            if (key.isA<JSString>()) (key! as JSString).toDart,
        };
        for (final key in (bodyKeys.result! as JSArray<JSAny?>).toDart) {
          if (key.isA<JSString>() &&
              !known.contains((key! as JSString).toDart)) {
            bodies.delete(key);
          }
        }
      }.toJS;
      await _complete(tx, 'delete');
    } on Object catch (error, stack) {
      _report(error, stack);
    }
  }

  void _index(_Record record) {
    _changedMeanwhile?.add(record.entry.id);
    _indexQuietly(record);
  }

  _Record? _unindex(String id) {
    _changedMeanwhile?.add(id);
    return _unindexQuietly(id);
  }

  /// [_index] and [_unindex], which [_readIndexAgain] does not take for
  /// the changes of the store meanwhile.
  void _indexQuietly(_Record record) {
    _unindexQuietly(record.entry.id);
    _entries[record.entry.id] = record;
    (_byKey[record.entry.key] ??= {}).add(record.entry.id);
    _bytes += record.storedSize;
  }

  _Record? _unindexQuietly(String id) {
    final record = _entries.remove(id);
    if (record == null) return null;
    _bytes -= record.storedSize;
    final ids = _byKey[record.entry.key];
    ids?.remove(id);
    if (ids != null && ids.isEmpty) _byKey.remove(record.entry.key);
    return record;
  }

  /// The index record of [record], encrypted with a [cipher].
  Uint8List _sealRecord(_Record record) {
    final bytes = record.encode();
    return cipher?.encrypt(bytes) ?? bytes;
  }

  /// The record that [_sealRecord] wrote as [bytes], or null.
  _Record? _openRecord(Uint8List? bytes) {
    if (bytes == null) return null;
    final cipher = this.cipher;
    try {
      return _Record.decode(cipher == null ? bytes : cipher.decrypt(bytes));
    } on Object {
      return null;
    }
  }

  /// Whether [a] and [b] are the same version of an entry.
  static bool _sameVersion(_Record a, _Record b) =>
      a.storedSize == b.storedSize && _replacement(a.entry, b) == null;

  /// Deletes the records (index and body) with [keys].
  Future<void> _deleteKeys(Iterable<String> keys) async {
    if (debugDeleteFailures > 0) {
      debugDeleteFailures--;
      throw NetCacheStoreException(
        'The browser refused the deletion',
        'debugDeleteFailures',
      );
    }
    final tx = await _transaction([_indexStore, _bodyStore], 'readwrite');
    final index = tx.objectStore(_indexStore);
    final bodies = tx.objectStore(_bodyStore);
    for (final key in keys) {
      index.delete(key.toJS);
      bodies.delete(key.toJS);
    }
    await _complete(tx, 'delete');
  }

  /// The number of deletions from the database to refuse, for tests.
  @visibleForTesting
  static int debugDeleteFailures = 0;

  /// Removes the entry with [id], in memory and in the database. When the
  /// database refuses, the entry stays, in memory too (unless it was
  /// stored again meanwhile), and this throws: a later removal tries
  /// again. (`NetCache` does not return such an entry of a sign-out
  /// meanwhile.)
  Future<void> _drop(String id) async {
    _pendingTouches.remove(id);
    final record = _unindex(id);
    if (record == null) return;
    try {
      await _deleteKeys([_keyOf(id)]);
    } on Object {
      if (!_entries.containsKey(id)) _index(record);
      rethrow;
    }
  }

  void _warn(String message, [Object? error, StackTrace? stack]) =>
      _log(LogLevel.warning, message, error, stack);

  void _log(
    LogLevel level,
    String message, [
    Object? error,
    StackTrace? stack,
  ]) => logMessage(
    enabled: logLevel,
    handler: onLog,
    package: 'net_cache',
    level: level,
    message: message,
    time: DateTime.now(),
    error: error,
    stackTrace: stack,
  );

  void _report(Object error, StackTrace stack) {
    final handler = onError;
    if (handler == null) return;
    try {
      handler(error, stack);
    } on Object {
      // A failing handler must not break the store.
    }
  }

  // -------------------------------------------------------------------
  // CacheStore
  // -------------------------------------------------------------------

  @override
  Future<List<CacheEntry>> variants(String key) async {
    await _ensureReady();
    final fallback = _fallback;
    if (fallback != null) return fallback.variants(key);
    return [
      for (final id in _byKey[key] ?? const <String>{}) _entries[id]!.entry,
    ];
  }

  @override
  Future<CacheEntry?> get(String id) async {
    await _ensureReady();
    final fallback = _fallback;
    if (fallback != null) return fallback.get(id);
    return _entries[id]?.entry;
  }

  @override
  Future<List<CacheEntry>> entries() async {
    await _ensureReady();
    final fallback = _fallback;
    if (fallback != null) return fallback.entries();
    return [for (final record in _entries.values) record.entry];
  }

  /// The body of the entry with [id] and the record it was read for; null
  /// (and the entry removed) when it is missing or fails to decrypt, and
  /// null when the entry was replaced or removed meanwhile.
  Future<({_Record record, Uint8List body})?> _readBody(String id) async {
    final known = _entries[id];
    if (known == null) return null;
    // The index record and the body are read together, so that a body that
    // another tab replaced comes with its own metadata.
    final tx = await _transaction([_indexStore, _bodyStore], 'readonly');
    final key = _keyOf(id).toJS;
    final indexRequest = tx.objectStore(_indexStore).get(key);
    final bodyRequest = tx.objectStore(_bodyStore).get(key);
    final indexValue = await _result(indexRequest);
    final value = await _result(bodyRequest);
    // Removed meanwhile.
    final latest = _entries[id];
    if (latest == null) return null;
    final stored = _bytesOf(value);
    final current = _openRecord(_bytesOf(indexValue))?.withPlainVaryHashed();
    if (stored == null ||
        current == null ||
        current.entry.id != id ||
        stored.length != current.storedSize) {
      // Removed by another tab, for example; unless this tab replaced it
      // meanwhile.
      if (identical(latest, known)) await _drop(id);
      return null;
    }
    var record = latest;
    if (!_sameVersion(current, latest)) {
      // Replaced or updated by another tab (indexed now), or by this tab
      // since the read (then its record stays).
      if (identical(latest, known)) {
        if (known.entry.lastAccessedAt.isAfter(current.entry.lastAccessedAt)) {
          current.entry = current.entry.copyWith(
            lastAccessedAt: known.entry.lastAccessedAt,
          );
        }
        _index(current);
      }
      record = current;
    }
    final cipher = this.cipher;
    if (cipher == null) return (record: record, body: stored);
    try {
      final builder = BytesBuilder(copy: false);
      await for (final chunk in cipher.decryptStream(Stream.value(stored))) {
        builder.add(chunk);
      }
      // The body starts with the binding to its entry.
      final body = unbound(builder.takeBytes(), record.entry.id);
      if (body.length != record.entry.size) {
        throw const FormatException('The body has another size');
      }
      return (record: record, body: body);
    } on Object catch (error, stack) {
      _warn(
        'The cached data of ${record.entry.key} could not be decrypted; '
        'removed',
        error,
        stack,
      );
      // Unless it was replaced meanwhile.
      if (identical(_entries[id], record)) await _drop(id);
      return null;
    }
  }

  @override
  Future<StoredResponse?> openRead(CacheEntry entry) async {
    await _ensureReady();
    final fallback = _fallback;
    if (fallback != null) return fallback.openRead(entry);
    final read = await _readBody(entry.id);
    if (read == null) return null;
    return StoredResponse(
      read.record.entry.headers,
      Stream.value(read.body),
      replacedBy: _replacement(entry, read.record),
    );
  }

  /// [record] when it is another version than [entry].
  static CacheEntry? _replacement(CacheEntry entry, _Record record) {
    final current = record.entry;
    final same =
        current.size == entry.size &&
        current.storedAt == entry.storedAt &&
        current.digest == entry.digest &&
        current.etag == entry.etag;
    return same ? null : current;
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
    final read = await _readBody(entry.id);
    if (read == null) return null;
    final body = read.body;
    final to = min(end, body.length);
    final from = min(start, to);
    return StoredResponse(
      read.record.entry.headers,
      Stream.value(Uint8List.sublistView(body, from, to)),
      replacedBy: _replacement(entry, read.record),
    );
  }

  @override
  Future<Map<String, String>?> readHeaders(CacheEntry entry) async {
    await _ensureReady();
    final fallback = _fallback;
    if (fallback != null) return fallback.readHeaders(entry);
    return _entries[entry.id]?.entry.headers;
  }

  @override
  Future<CacheWriter> openWrite(CacheEntry entry) async {
    await _ensureReady();
    final fallback = _fallback;
    if (fallback != null) return fallback.openWrite(entry);
    return _IndexedDbWriter(this);
  }

  Future<CacheEntry> _commit(CacheEntry entry, Uint8List body) async {
    _checkOpen();
    checkEntryDigest(entry);
    final stored = entry.copyWith(size: body.length);
    final cipher = this.cipher;
    final Uint8List value;
    if (cipher == null) {
      value = body;
    } else {
      final builder = BytesBuilder(copy: false);
      // The body starts with the binding to its entry.
      final plain = Stream.fromIterable([entryBinding(entry.id), body]);
      await for (final chunk in cipher.encryptStream(plain)) {
        builder.add(chunk);
      }
      value = builder.takeBytes();
    }
    final record = _Record(stored, value.length);
    try {
      await _put(record, value);
    } on NetCacheStoreFullException {
      await _limitToQuota();
      final removed = await _makeRoom(value.length, except: entry.id);
      _log(
        LogLevel.info,
        'The browser storage is full: removed $removed entries to store '
        '${entry.key}',
      );
      try {
        await _put(record, value);
      } on NetCacheStoreFullException catch (error) {
        throw NetCacheStoreFullException(
          'The browser storage has no room for ${entry.key}',
          error.cause,
        );
      }
    }
    _pendingTouches.remove(entry.id);
    _index(record);
    return stored;
  }

  /// The number of writes to refuse as if the browser storage were full,
  /// for tests.
  @visibleForTesting
  static int debugQuotaFailures = 0;

  /// Writes the body and the index record of [record] in one transaction.
  Future<void> _put(_Record record, Uint8List body) async {
    if (debugQuotaFailures > 0) {
      debugQuotaFailures--;
      throw NetCacheStoreFullException(
        'The browser storage is full',
        'debugQuotaFailures',
      );
    }
    final tx = await _transaction([_indexStore, _bodyStore], 'readwrite');
    final key = _keyOf(record.entry.id).toJS;
    tx.objectStore(_bodyStore).put(_buffer(body), key);
    tx.objectStore(_indexStore).put(_buffer(_sealRecord(record)), key);
    await _complete(tx, 'write');
  }

  /// Removes the least recently used entries (except [except]) until
  /// [needed] bytes, and at least a tenth of the store, are free. Returns
  /// how many it removed. When the database refuses, they all stay, and
  /// this throws (see [_drop]).
  Future<int> _makeRoom(int needed, {required String except}) async {
    final candidates = [
      for (final record in _entries.values)
        if (record.entry.id != except) record,
    ]..sort((a, b) => a.entry.lastAccessedAt.compareTo(b.entry.lastAccessedAt));
    final target = max(needed, _bytes ~/ 10);
    var freed = 0;
    final removed = <String>[];
    for (final record in candidates) {
      if (freed >= target) break;
      removed.add(record.entry.id);
      freed += record.storedSize;
    }
    final records = <_Record>[];
    for (final id in removed) {
      if (_unindex(id) case final record?) records.add(record);
      _pendingTouches.remove(id);
    }
    if (removed.isEmpty) return 0;
    try {
      await _deleteKeys(removed.map(_keyOf));
    } on Object {
      // They stay, in memory too, as in _drop: the database still has them.
      for (final record in records) {
        if (!_entries.containsKey(record.entry.id)) _index(record);
      }
      rethrow;
    }
    return removed.length;
  }

  @override
  Future<void> update(CacheEntry entry) async {
    await _ensureReady();
    final fallback = _fallback;
    if (fallback != null) return fallback.update(entry);
    checkEntryDigest(entry);
    final current = _entries[entry.id];
    if (current == null) return;
    final headers = entry.hasAllHeaders
        ? entry.headers
        : {
            for (final MapEntry(:key, :value) in current.entry.headers.entries)
              if (!CacheEntry.indexedHeaders.contains(key)) key: value,
            ...entry.headers,
          };
    final record = _Record(
      entry.copyWith(
        size: current.entry.size,
        headers: headers,
        digest: current.entry.digest,
      ),
      current.storedSize,
    );
    final tx = await _transaction([_indexStore], 'readwrite');
    final wrote = await _putUnlessReplaced(
      tx.objectStore(_indexStore),
      current,
      record,
    );
    await _complete(tx, 'write');
    // Unless it was removed or replaced meanwhile.
    if (wrote && identical(_entries[entry.id], current)) {
      _pendingTouches.remove(entry.id);
      _index(record);
    }
  }

  @override
  Future<void> touch(String id, DateTime time) async {
    await _ensureReady();
    final fallback = _fallback;
    if (fallback != null) return fallback.touch(id, time);
    final record = _entries[id];
    if (record == null) return;
    record.entry = record.entry.copyWith(lastAccessedAt: time);
    _pendingTouches[id] = time.millisecondsSinceEpoch;
    _scheduleFlush();
  }

  void _scheduleFlush() {
    if (_flushTimer != null || _closed) return;
    _flushTimer = Timer(flushDelay, () {
      _flushTimer = null;
      _flushTouches().catchError(_report);
    });
  }

  Future<void> _flushTouches() async {
    if (_pendingTouches.isEmpty) return;
    final records = [for (final id in _pendingTouches.keys) ?_entries[id]];
    _pendingTouches.clear();
    if (records.isEmpty) return;
    final tx = await _transaction([_indexStore], 'readwrite');
    final index = tx.objectStore(_indexStore);
    for (final record in records) {
      await _putUnlessReplaced(index, record, record);
    }
    await _complete(tx, 'write');
  }

  /// Writes [record] to [index] unless the stored record of its id is
  /// another version than [base] (replaced or removed by another tab):
  /// then indexes the stored record instead. Returns whether it wrote.
  Future<bool> _putUnlessReplaced(
    web.IDBObjectStore index,
    _Record base,
    _Record record,
  ) async {
    final id = base.entry.id;
    final key = _keyOf(id).toJS;
    final stored = _openRecord(_bytesOf(await _result(index.get(key))))
        ?.withPlainVaryHashed();
    if (stored != null && stored.entry.id == id && _sameVersion(stored, base)) {
      index.put(_buffer(_sealRecord(record)), key);
      return true;
    }
    if (identical(_entries[id], base)) {
      if (stored == null || stored.entry.id != id) {
        _unindex(id);
      } else {
        _index(stored);
      }
    }
    return false;
  }

  @override
  Future<void> remove(String id) async {
    await _ensureReady();
    final fallback = _fallback;
    if (fallback != null) return fallback.remove(id);
    await _drop(id);
  }

  @override
  Future<void> clear() async {
    await _ensureReady();
    final fallback = _fallback;
    if (fallback != null) return fallback.clear();
    _tell(CacheClearScope.all);
    await _reset();
  }

  /// Before the cache removes the entries of [scope] (at a sign-out, or a
  /// `clear` of the cache).
  ///
  /// A store that uses its database tells the other stores of it of a
  /// sign-out ([CacheClearScope.authorized]; see [clearedElsewhere]), and
  /// reads its index records again, so that the cache then removes, of
  /// what this store lists, what the other tabs stored since it read them
  /// too, and not what they removed. When the records cannot be read, this
  /// throws a [NetCacheStoreException] with
  /// [NetCacheStoreException.incompleteClear] set to [scope], and what the
  /// other tabs stored may stay. Before a clear, it does nothing here: its
  /// [clear] tells the other stores, and empties the database.
  ///
  /// A store that could not open its database works in memory (see
  /// [isUsingMemoryFallback]): it never read what earlier page loads
  /// stored there, and its removals do not reach it. Here it opens the
  /// database, if it can now, and empties it, whatever [scope], as `clear`
  /// of a store that uses it does (for every tab of the site). It goes on
  /// working in memory until the page reloads.
  ///
  /// When the database cannot be opened or emptied, this throws a
  /// [NetCacheStoreException] with [NetCacheStoreException.incompleteClear]
  /// set to [scope], and the store tries again at the next call of this
  /// method and when it closes. Where the browser gives no IndexedDB at
  /// all, nothing was stored, and this returns. Before it empties the
  /// database, it tells the other stores of [scope] (also of a clear).
  @override
  Future<void> beforeClear(CacheClearScope scope) async {
    await _ensureReady();
    if (_fallback != null) {
      _tell(scope);
      await _emptyDatabase(scope);
      return;
    }
    if (scope != CacheClearScope.authorized) return;
    _tell(scope);
    await _readIndexAgain();
  }

  /// Called, and waited for, once [_readIndexAgain] has read the index
  /// records, before it compares them with the index in memory, for
  /// tests.
  @visibleForTesting
  static Future<void> Function()? debugBeforeReconcile;

  /// Reads the index records of the database again before a sign-out, so
  /// that what the cache then removes of what the store lists includes
  /// what the other tabs of the site stored since this store read the
  /// index (tabs that have closed since too): adds the entries that it
  /// does not know, and the other version of an entry that another tab
  /// stored again; removes from memory those that are no longer in the
  /// database. What the store itself indexed or removed meanwhile stays as
  /// it is, and the index stays as it is when it was emptied meanwhile. In
  /// slices, between which the store goes on working. Throws a
  /// [NetCacheStoreException] with
  /// [NetCacheStoreException.incompleteClear] set to
  /// [CacheClearScope.authorized] when the records cannot be read.
  Future<void> _readIndexAgain() {
    final run = _readingAgain.then((_) => _readIndexOnce());
    _readingAgain = run.then<void>((_) {}, onError: (Object _) {});
    return run;
  }

  Future<void> _readIndexOnce() async {
    // A removal of this store that started before has its deletion in a
    // transaction made before the one that reads here, which IndexedDB
    // runs first: the records read do not have it. One that starts later
    // takes the entry out of the index first, which [changed] notes.
    final changed = _changedMeanwhile = <String>{};
    final emptied = _emptied;
    bool stale() => _closed || _emptied != emptied;
    try {
      final tx = await _transaction([_indexStore], 'readonly');
      final index = tx.objectStore(_indexStore);
      final keysRequest = index.getAllKeys();
      final valuesRequest = index.getAll();
      final keyList = ((await _result(keysRequest))! as JSArray<JSAny?>).toDart;
      final valueList =
          ((await _result(valuesRequest))! as JSArray<JSAny?>).toDart;
      await debugBeforeReconcile?.call();
      final watch = Stopwatch()..start();
      // The keys of the records in the database, also of those that this
      // store cannot read: an entry of it with such a key stays.
      final present = <String>{};
      final found = <_Record>[];
      final plain = <String>[];
      for (var i = 0; i < keyList.length; i++) {
        if (watch.elapsedMicroseconds > _sliceMicroseconds) {
          await _yieldSlice(watch);
          watch.reset();
        }
        final jsKey = keyList[i];
        if (!jsKey.isA<JSString>()) continue;
        final key = (jsKey! as JSString).toDart;
        final bytes = _bytesOf(valueList[i]);
        if (key == _headerKey) continue;
        present.add(key);
        final record = _openRecord(bytes);
        if (record != null && _keyOf(record.entry.id) == key) {
          // (See _load.)
          final current = record.withPlainVaryHashed();
          if (!identical(current, record)) plain.add(key);
          found.add(current);
        }
      }
      if (stale()) {
        endSlice(watch);
        return;
      }
      for (final record in found) {
        if (watch.elapsedMicroseconds > _sliceMicroseconds) {
          await _yieldSlice(watch);
          watch.reset();
          if (stale()) return;
        }
        final id = record.entry.id;
        if (changed.contains(id)) continue;
        final known = _entries[id];
        if (known != null) {
          if (_sameVersion(known, record)) continue;
          if (known.entry.lastAccessedAt.isAfter(record.entry.lastAccessedAt)) {
            record.entry = record.entry.copyWith(
              lastAccessedAt: known.entry.lastAccessedAt,
            );
          }
        }
        _indexQuietly(record);
      }
      for (final id in _entries.keys.toList()) {
        if (watch.elapsedMicroseconds > _sliceMicroseconds) {
          await _yieldSlice(watch);
          watch.reset();
          if (stale()) return;
        }
        if (changed.contains(id) || !_entries.containsKey(id)) continue;
        if (present.contains(_keyOf(id))) continue;
        _unindexQuietly(id);
      }
      endSlice(watch);
      if (plain.isNotEmpty && !stale()) await _writePlainVaryAnew(plain);
    } on Object catch (error, stack) {
      Error.throwWithStackTrace(
        NetCacheStoreException.incompleteClear(
          'The index of the IndexedDB database $name could not be read '
          'again: what other tabs stored since this one read it may not be '
          'removed',
          CacheClearScope.authorized,
          error,
        ),
        stack,
      );
    } finally {
      _changedMeanwhile = null;
    }
  }

  /// Empties the index in memory.
  void _forgetIndex() {
    _entries.clear();
    _byKey.clear();
    _bytes = 0;
    _pendingTouches.clear();
    _emptied++;
  }

  /// Opens [_channel], where the browser gives a `BroadcastChannel`.
  void _listen() {
    if (_channel != null || !globalContext.has('BroadcastChannel')) return;
    try {
      _channel = web.BroadcastChannel('net_cache:$name')
        ..onmessage = (web.MessageEvent event) {
          final scope = _scopeOf(event.data);
          if (scope != null) _heard(scope);
        }.toJS;
    } on Object catch (error, stack) {
      // Refused here (an opaque origin, for example): the store tells and
      // learns of no clear.
      _log(LogLevel.debug, 'No BroadcastChannel: $error', error, stack);
    }
  }

  /// The scope that a message on [_channel] tells, or null.
  static CacheClearScope? _scopeOf(JSAny? data) {
    if (data == null || !data.isA<JSString>()) return null;
    final text = (data as JSString).toDart;
    for (final scope in CacheClearScope.values) {
      if (text == '$_clearedMessage${scope.name}') return scope;
    }
    return null;
  }

  /// A removal of [scope] that another store of the database started.
  void _heard(CacheClearScope scope) {
    // (Not once the store closed: [_stopListening] takes the handler away
    // as it closes.)
    // The other store empties the database: what this one knows of it is
    // gone (and a reading again that runs leaves the index as it is).
    if (scope == CacheClearScope.all && _fallback == null) _forgetIndex();
    _clearsElsewhere.add(scope);
  }

  @internal
  @override
  Future<void> tellSignOut() async {
    await _ensureReady();
    _tell(CacheClearScope.authorized);
  }

  /// Tells the other stores of the database that a removal of [scope]
  /// starts.
  void _tell(CacheClearScope scope) {
    try {
      _channel?.postMessage('$_clearedMessage${scope.name}'.toJS);
    } on Object catch (error, stack) {
      _log(
        LogLevel.debug,
        'The other tabs were not told: $error',
        error,
        stack,
      );
    }
  }

  /// Closes [_channel] and [clearedElsewhere].
  void _stopListening() {
    final channel = _channel;
    _channel = null;
    if (channel != null) {
      channel.onmessage = null;
      channel.close();
    }
    unawaited(_clearsElsewhere.close());
  }

  /// Empties the database, which this store could not open (see
  /// [beforeClear]), and closes it again. Throws the error of the removal
  /// of [scope] when it cannot.
  Future<void> _emptyDatabase(CacheClearScope scope) async {
    // Where the browser gives no IndexedDB, nothing was stored in it.
    if (globalContext.getProperty<web.IDBFactory?>('indexedDB'.toJS) == null) {
      _clearOwed = null;
      return;
    }
    try {
      final tx = await _transaction([_indexStore, _bodyStore], 'readwrite');
      tx.objectStore(_bodyStore).clear();
      tx.objectStore(_indexStore)
        ..clear()
        ..put(_buffer(_header()), _headerKey.toJS);
      await _complete(tx, 'clear');
    } on Object catch (error, stack) {
      _clearOwed = _clearOwed == CacheClearScope.all ? _clearOwed : scope;
      Error.throwWithStackTrace(
        NetCacheStoreException.incompleteClear(
          'The IndexedDB database $name could not be emptied: what earlier '
          'page loads stored in it is not removed',
          scope,
          error,
        ),
        stack,
      );
    } finally {
      // Not kept open: the store works in memory.
      final database = _database;
      _database = null;
      if (database != null) {
        try {
          (await database).close();
        } on Object {
          // Not opened.
        }
      }
    }
    _clearOwed = null;
  }

  @override
  Future<int> totalBytes() async {
    await _ensureReady();
    final fallback = _fallback;
    if (fallback != null) return fallback.totalBytes();
    return _bytes;
  }

  @override
  Future<int> entryCount() async {
    await _ensureReady();
    final fallback = _fallback;
    if (fallback != null) return fallback.entryCount();
    return _entries.length;
  }

  @override
  Future<void> flush() async {
    await _ensureReady();
    if (_fallback != null) return;
    _flushTimer?.cancel();
    _flushTimer = null;
    await _flushTouches();
    await _background;
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    final ready = _ready;
    if (ready != null) {
      try {
        await ready;
      } on Object {
        // Never opened.
      }
    }
    _flushTimer?.cancel();
    _flushTimer = null;
    final fallback = _fallback;
    if (fallback != null) {
      final owed = _clearOwed;
      if (owed != null) {
        // What a beforeClear could not empty, tried once more.
        try {
          await _emptyDatabase(owed);
        } on Object catch (error, stack) {
          _warn('When the store closed: $error', error, stack);
          _report(error, stack);
        }
      }
      _closed = true;
      _stopListening();
      await fallback.close();
      return;
    }
    if (ready != null) {
      try {
        await _flushTouches();
      } on Object catch (error, stack) {
        _report(error, stack);
      }
      await _background;
    }
    _closed = true;
    _stopListening();
    final database = _database;
    _database = null;
    if (database != null) {
      try {
        (await database).close();
      } on Object {
        // Never opened.
      }
    }
  }
}

/// An entry with the size of its stored (perhaps encrypted) body.
final class _Record {
  _Record(this.entry, this.storedSize);

  /// This record with the hashes of the Vary values of its entry in place
  /// of the values (see `hashVaryValues`).
  _Record withHashedVary() => entry.varyValues.isEmpty
      ? this
      : _Record(
          entry.copyWith(varyValues: hashVaryValues(entry.varyValues)),
          storedSize,
        );

  /// This record with the hashes of the Vary values of its entry in place
  /// of the values (see [withHashedVary]) when it holds the values
  /// themselves, as a version before 0.2.1 wrote it: when the id of its
  /// entry is the one that those values give (see `entryId`), and one of
  /// them is a header value. Itself otherwise: one with the hashes gives
  /// another id.
  _Record withPlainVaryHashed() {
    final entry = this.entry;
    final values = entry.varyValues;
    if (!values.entries.any(
          (e) => e.value != null && e.key != CacheEntry.postRequest,
        ) ||
        entryId(entry.key, values) != entry.id) {
      return this;
    }
    return withHashedVary();
  }

  /// Reads a record written by [encode], or returns null.
  static _Record? decode(Uint8List bytes) {
    try {
      final json = jsonDecode(utf8.decode(bytes));
      if (json is! Map<String, Object?>) return null;
      final entry = json['entry'];
      final stored = json['stored'];
      if (entry is! Map<String, Object?> || stored is! int) return null;
      return _Record(CacheEntry.fromJson(entry), stored);
    } on FormatException {
      return null;
    }
  }

  CacheEntry entry;
  final int storedSize;

  Uint8List encode() =>
      utf8.encode(jsonEncode({'entry': entry.toJson(), 'stored': storedSize}));
}

final class _IndexedDbWriter implements CacheWriter {
  _IndexedDbWriter(this._store);

  final IndexedDbStore _store;
  final _body = BytesBuilder();
  bool _done = false;

  @override
  void add(List<int> chunk) {
    if (_done) throw StateError('The writer is closed.');
    _body.add(chunk);
  }

  @override
  Future<CacheEntry> commit(CacheEntry entry) async {
    if (_done) throw StateError('The writer is closed.');
    _done = true;
    return _store._commit(entry, _body.takeBytes());
  }

  @override
  Future<void> abort() async {
    _done = true;
    _body.clear();
  }
}

/// Reports the slice measured by [watch] (see `yieldSlice`), and returns
/// to the event loop on a message to a port of its own: the browser runs
/// it as the next task, where it delays a timer of zero duration that
/// follows others to 4 ms. With `debugWorkWithoutTimers`, only lets the
/// microtasks run. The caller resets [watch] afterwards.
Future<void> _yieldSlice(Stopwatch watch) {
  endSlice(watch);
  if (debugWorkWithoutTimers) return Future<void>.value();
  final web.MessageChannel channel;
  try {
    channel = web.MessageChannel();
  } on Object {
    return afterEventLoop();
  }
  final returned = Completer<void>();
  channel.port1.onmessage = (web.MessageEvent _) {
    channel.port1.close();
    channel.port2.close();
    returned.complete();
  }.toJS;
  channel.port2.postMessage(null);
  return returned.future;
}

/// The bytes of a stored `ArrayBuffer`, or null for anything else.
Uint8List? _bytesOf(JSAny? value) {
  if (value == null || !value.isA<JSArrayBuffer>()) return null;
  return (value as JSArrayBuffer).toDart.asUint8List();
}

/// [bytes] as an `ArrayBuffer` of their own.
JSArrayBuffer _buffer(Uint8List bytes) {
  final own =
      bytes.offsetInBytes == 0 &&
          bytes.lengthInBytes == bytes.buffer.lengthInBytes
      ? bytes
      : Uint8List.fromList(bytes);
  return own.buffer.toJS;
}

/// The result of [request].
Future<JSAny?> _result(web.IDBRequest request) {
  final completer = Completer<JSAny?>();
  request
    ..onsuccess = (web.Event _) {
      completer.complete(request.result);
    }.toJS
    ..onerror = (web.Event event) {
      // Handled here: the transaction is not aborted for it.
      event.preventDefault();
      completer.completeError(_errorOf(request.error, 'read'));
    }.toJS;
  return completer.future;
}

/// Completes when [transaction] is committed; fails when it is aborted.
Future<void> _complete(web.IDBTransaction transaction, String action) {
  final completer = Completer<void>();
  transaction
    ..oncomplete = (web.Event _) {
      if (!completer.isCompleted) completer.complete();
    }.toJS
    ..onabort = (web.Event _) {
      if (completer.isCompleted) return;
      final error = transaction.error;
      completer.completeError(_errorOf(error, action));
    }.toJS;
  return completer.future;
}

Object _errorOf(web.DOMException? error, String action) => switch (error) {
  null => NetCacheStoreException('IndexedDB: the $action failed'),
  final e when e.name == 'QuotaExceededError' => NetCacheStoreFullException(
    'The browser storage is full',
    e.message,
  ),
  final e => NetCacheStoreException(
    'IndexedDB: the $action failed',
    '${e.name}: ${e.message}',
  ),
};
