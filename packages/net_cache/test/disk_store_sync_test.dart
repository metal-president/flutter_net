// When a DiskStore syncs its index file to the disk: after the records
// that a sign-out, a flush that the app calls, or a close adds to it, and
// a new index file before it takes the place of the index; never in the
// flushes that the store starts by itself. What a power loss keeps cannot
// be tested here: the tests check the order of the operations, through
// the hooks of the store.
@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:net_cache/io.dart';
import 'package:net_cache/net_cache.dart';
import 'package:test/test.dart';

/// A file operation of the store, as its hooks for tests tell them:
/// [operation] on the index file (`index`) or on a new index file
/// (`index.tmp`).
typedef _Op = ({String operation, String where});

const _appendIndex = (operation: 'append', where: 'index');
const _syncIndex = (operation: 'sync', where: 'index');
const _syncNewIndex = (operation: 'sync', where: 'index.tmp');
const _renameNewIndex = (operation: 'rename', where: 'index.tmp');

void main() {
  late Directory root;
  late Directory directory;

  /// The operations on the index files, in order.
  late List<_Op> ops;

  /// The operation that waits, until [gate] completes; [reached] completes
  /// when it came.
  _Op? waiting;
  late Completer<void> gate;
  late Completer<void> reached;

  /// The operations that fail, once each, after [passing] more of them
  /// worked.
  late Set<_Op> failing;
  var passing = 0;

  /// Completes at the next append to the index file.
  Completer<void>? appended;

  _Op? opOf(String operation, String path) {
    if (!path.startsWith(directory.path)) return null;
    final name = path.substring(directory.path.length + 1);
    if (name == 'index') return (operation: operation, where: 'index');
    if (RegExp(r'^index\.[0-9a-f]+\.tmp$').hasMatch(name)) {
      return (operation: operation, where: 'index.tmp');
    }
    return null;
  }

  Future<void> before(String operation, String path) async {
    final op = opOf(operation, path);
    if (op == null) return;
    ops.add(op);
    if (op == _appendIndex) {
      final completer = appended;
      appended = null;
      completer?.complete();
    }
    if (waiting == op) {
      waiting = null;
      reached.complete();
      await gate.future;
    }
    if (failing.contains(op)) {
      if (passing > 0) {
        passing--;
      } else {
        failing.remove(op);
        throw FileSystemException('Refused by the test', path);
      }
    }
  }

  setUp(() {
    // Resolved, as a DiskStore takes it for the paths of its files (on
    // macOS the temporary directory is behind a link).
    root = Directory(
      Directory.systemTemp
          .createTempSync('net_cache_sync')
          .resolveSymbolicLinksSync(),
    );
    directory = Directory('${root.path}${Platform.pathSeparator}cache');
    ops = [];
    waiting = null;
    gate = Completer<void>();
    reached = Completer<void>();
    failing = {};
    passing = 0;
    appended = null;
    DiskStore.debugBeforeFileOperation = before;
    DiskStore.debugBeforeIndexAppend = (path) => before('append', path);
  });

  tearDown(() {
    DiskStore.debugBeforeFileOperation = null;
    DiskStore.debugBeforeIndexAppend = null;
    if (!gate.isCompleted) gate.complete();
    try {
      root.deleteSync(recursive: true);
    } on FileSystemException {
      // Left to the system (a file still open on Windows).
    }
  });

  DiskStore store({
    Duration flushDelay = const Duration(hours: 1),
    List<Object>? errors,
  }) {
    final s = DiskStore(
      directory,
      maxBytes: 1 << 30,
      flushDelay: flushDelay,
      logLevel: LogLevel.none,
      onError: errors == null ? null : (error, _) => errors.add(error),
    );
    addTearDown(s.close);
    return s;
  }

  /// Holds the next [op] until [gate] completes; fails when it does not
  /// come within 10 seconds of [call] (a limit, not a wait).
  Future<Future<T>> held<T>(_Op op, Future<T> Function() call) async {
    waiting = op;
    // Also when the test fails before it lets the operation go on: before
    // the store closes, which would wait for it.
    addTearDown(() {
      if (!gate.isCompleted) gate.complete();
    });
    final running = call();
    await reached.future.timeout(
      const Duration(seconds: 10),
      onTimeout: () => fail('The call did not come to $op'),
    );
    return running;
  }

  /// Whether [future] has completed (with a value or an error), once the
  /// events that are due ran.
  Future<bool> completed(Future<Object?> future) async {
    var done = false;
    unawaited(future.then((_) => done = true, onError: (_) => done = true));
    await pumpEventQueue();
    return done;
  }

  test('a flush that the app calls syncs the index file after the records '
      'that it added, and returns after that', () async {
    final s = store();
    await _put(s, 0);
    ops.clear();
    final flushing = await held(_syncIndex, s.flush);
    expect(await completed(flushing), isFalse);
    gate.complete();
    await flushing;
    expect(ops, [_appendIndex, _syncIndex]);
  });

  test('a close syncs the index file after the records that it added, '
      'and returns after that', () async {
    final s = store();
    await _put(s, 0);
    ops.clear();
    final closing = await held(_syncIndex, s.close);
    expect(await completed(closing), isFalse);
    gate.complete();
    await closing;
    expect(ops, [_appendIndex, _syncIndex]);
  });

  test('a flush with nothing added to the index file since it was synced '
      'does not sync it again', () async {
    final s = store();
    await _put(s, 0);
    await s.flush();
    ops.clear();
    await s.flush();
    await s.close();
    expect(ops, isEmpty);
  });

  test('a flush after a clear, with nothing added to the index since, does '
      'not sync the index file: the clear synced it', () async {
    final s = store(flushDelay: Duration.zero);
    // Added by a flush of the store itself, which does not sync it.
    appended = Completer<void>();
    final added = appended!.future;
    await _put(s, 0);
    await added;
    await s.clear();
    ops.clear();
    await s.flush();
    expect(ops, isEmpty);
  });

  test(
    'the flushes that the store starts by itself do not sync the index '
    'file; the next flush that the app calls syncs what they added',
    () async {
      final s = store(flushDelay: Duration.zero);
      // Each put is added by a flush of the store itself: the next one
      // waits for the index lock behind it.
      appended = Completer<void>();
      final first = appended!.future;
      await _put(s, 0);
      await first;
      appended = Completer<void>();
      final second = appended!.future;
      await _put(s, 1);
      await second;
      await s.flush();
      expect(ops.where((op) => op == _syncIndex), hasLength(1));
      expect(ops.last, _syncIndex);
      // Nothing added since: the close does not sync again.
      await s.close();
      expect(ops.where((op) => op == _syncIndex), hasLength(1));
    },
  );

  test('a clear syncs its new index file before the file takes the place '
      'of the index, and returns after that', () async {
    final s = store();
    await _put(s, 0);
    await s.flush();
    ops.clear();
    final clearing = await held(_syncNewIndex, s.clear);
    expect(await completed(clearing), isFalse);
    expect(ops, [_syncNewIndex]);
    gate.complete();
    await clearing;
    expect(ops, [_syncNewIndex, _renameNewIndex]);
  });

  test('the new index file that replaces one that a write failed for is '
      'synced before it takes the place of the index', () async {
    final s = store();
    await _put(s, 0);
    await s.flush();
    // A write that fails: the index file is not added to any more, and
    // the next flush writes it anew.
    DiskStore.debugAppendOnly = 0;
    addTearDown(() => DiskStore.debugAppendOnly = null);
    await _put(s, 1);
    await expectLater(s.flush(), throwsA(isA<FileSystemException>()));
    ops.clear();
    await s.flush();
    final renamed = ops.indexOf(_renameNewIndex);
    expect(renamed, greaterThan(0), reason: '$ops');
    expect(ops.sublist(0, renamed), contains(_syncNewIndex));
    expect(ops.sublist(0, renamed), isNot(contains(_appendIndex)));
  });

  test('a compaction syncs its new index file before the file takes the '
      'place of the index, also with what was added meanwhile, and not '
      'while it holds the index: a flush during that sync returns', () async {
    DiskStore.compactionSlack = 0;
    addTearDown(() => DiskStore.compactionSlack = 1000);
    final s = store();
    for (var i = 0; i < 300; i++) {
      await _put(s, i);
    }
    await s.flush();
    // Each entry stored again: the index is more than twice as long as
    // needed, and the next flush compacts it.
    for (var i = 0; i < 300; i++) {
      await _put(s, i, version: 2);
    }
    ops.clear();
    final compacting = await held(_syncNewIndex, s.flush);
    // Added to the index file and to the new one.
    await s.remove('id0');
    final second = s.flush();
    await second.timeout(
      const Duration(seconds: 10),
      onTimeout: () => fail('The flush waited for the sync of the compaction'),
    );
    expect(await completed(compacting), isFalse);
    gate.complete();
    await compacting;
    final renamed = ops.lastIndexOf(_renameNewIndex);
    expect(renamed, greaterThan(0), reason: '$ops');
    // The last write to the new file (what was added meanwhile) is synced
    // too, before the rename.
    expect(ops[renamed - 1], _syncNewIndex, reason: '$ops');
    await s.close();
    final reopened = store();
    final ids = {for (final entry in await reopened.entries()) entry.id};
    expect(ids, hasLength(299));
    expect(ids, isNot(contains('id0')));
  });

  /// A store of [entries] entries whose index is more than twice as long as
  /// needed: its next flush compacts it.
  Future<DiskStore> twiceTooLong({
    List<Object>? errors,
    int entries = 300,
  }) async {
    DiskStore.compactionSlack = 0;
    addTearDown(() => DiskStore.compactionSlack = 1000);
    final s = store(errors: errors);
    for (var i = 0; i < entries; i++) {
      await _put(s, i);
    }
    await s.flush();
    for (var i = 0; i < entries; i++) {
      await _put(s, i, version: 2);
    }
    ops.clear();
    return s;
  }

  /// The new index files in the directory.
  List<String> newIndexFiles() => [
    if (directory.existsSync())
      for (final item in directory.listSync())
        if (opOf('sync', item.path) == _syncNewIndex) item.path,
  ];

  /// The ids that a store opened after [s] closed finds.
  Future<Set<String>> idsAfterReopen(DiskStore s) async {
    await s.close();
    return {for (final entry in await store().entries()) entry.id};
  }

  test('when the sync of the new index file of a compaction fails, the '
      'file is deleted and the index file goes on being used', () async {
    final errors = <Object>[];
    final s = await twiceTooLong(errors: errors);
    failing = {_syncNewIndex};
    await s.flush();
    expect(errors, [isA<FileSystemException>()], reason: '$ops');
    expect(ops, isNot(contains(_renameNewIndex)));
    expect(newIndexFiles(), isEmpty);
    await s.remove('id5');
    await s.flush();
    final ids = await idsAfterReopen(s);
    expect(ids, hasLength(299));
    expect(ids, isNot(contains('id5')));
  });

  test('when the sync of what a compaction added to its new file at the '
      'end fails, the file is deleted, and what was added stays in the '
      'index file', () async {
    final errors = <Object>[];
    final s = await twiceTooLong(errors: errors);
    final compacting = await held(_syncNewIndex, s.flush);
    await s.remove('id0');
    await s.flush();
    // The second sync of the new file: of what was added meanwhile.
    failing = {_syncNewIndex};
    passing = 1;
    gate.complete();
    await compacting;
    expect(errors, [isA<FileSystemException>()], reason: '$ops');
    expect(ops.where((op) => op == _syncNewIndex), hasLength(2));
    expect(ops, isNot(contains(_renameNewIndex)));
    expect(newIndexFiles(), isEmpty);
    await s.remove('id1');
    await s.flush();
    final ids = await idsAfterReopen(s);
    expect(ids, hasLength(298));
    expect(ids, isNot(contains('id0')));
    expect(ids, isNot(contains('id1')));
  });

  test('a clear while a compaction syncs its new file returns without '
      'waiting for it, and the compaction puts nothing in place', () async {
    final errors = <Object>[];
    final s = await twiceTooLong(errors: errors);
    final compacting = await held(_syncNewIndex, s.flush);
    await s.clear().timeout(
      const Duration(seconds: 10),
      onTimeout: () => fail('The clear waited for the compaction'),
    );
    await _put(s, 900);
    await s.flush();
    gate.complete();
    await compacting;
    expect(errors, isEmpty);
    expect(newIndexFiles(), isEmpty);
    expect(await idsAfterReopen(s), {'id900'});
  });

  test('a compaction whose directory was deleted, and made again by the '
      'store, while it wrote its file puts nothing in place of the index '
      'that the store wrote anew', () async {
    // So many that the compaction writes its file in steps however fast the
    // machine is: with fewer, it does only where the first ones take long.
    final s = await twiceTooLong(entries: 600);
    var deleted = false;
    DiskStore.debugBetweenCompactionSteps = () async {
      DiskStore.debugBetweenCompactionSteps = null;
      deleted = true;
      _deleteWhileInUse(directory);
      // The store makes the directory again and writes the index anew
      // from its entries, before the compaction opens its file again.
      await s.flush();
    };
    addTearDown(() => DiskStore.debugBetweenCompactionSteps = null);
    await s.flush();
    expect(deleted, isTrue);
    expect(newIndexFiles(), isEmpty);
    await _put(s, 1000);
    await s.flush();
    final ids = await idsAfterReopen(s);
    expect(ids, hasLength(601));
    expect(ids, contains('id1000'));
    // Windows does not delete the lock and index files that the store has
    // open: only some of the directory would go.
  }, testOn: '!windows');

  test('when the sync of the index file fails, the flush throws, nothing '
      'more is added to that file, and the next flush writes the index '
      'anew: a store opened then finds no removed entry', () async {
    final s = store();
    await _put(s, 0);
    await _put(s, 1);
    await s.flush();
    await s.remove('id0');
    failing = {_syncIndex};
    await expectLater(s.flush(), throwsA(isA<FileSystemException>()));
    ops.clear();
    await _put(s, 2);
    await s.flush();
    final renamed = ops.indexOf(_renameNewIndex);
    expect(renamed, greaterThanOrEqualTo(0), reason: '$ops');
    expect(ops.sublist(0, renamed), isNot(contains(_appendIndex)));
    await s.close();
    final ids = {for (final entry in await store().entries()) entry.id};
    expect(ids, {'id1', 'id2'});
  });

  test('when the sync of the new index file of a clear fails, the clear '
      'throws, the file does not take the place of the index, and is not '
      'left in the directory', () async {
    final s = store();
    await _put(s, 0);
    await s.flush();
    ops.clear();
    failing = {_syncNewIndex};
    await expectLater(s.clear(), throwsA(isA<FileSystemException>()));
    expect(ops, isNot(contains(_renameNewIndex)));
    final left = [
      for (final item in directory.listSync())
        if (RegExp(r'index\.[0-9a-f]+\.tmp$').hasMatch(item.path)) item.path,
    ];
    expect(left, isEmpty);
    // The clear is done once it can be: nothing of before is found.
    await s.clear();
    await s.close();
    expect(await store().entries(), isEmpty);
  });

  test('a sign-out whose sync of the index file fails tells onError', () async {
    final errors = <Object>[];
    final cache = NetCache(
      store: store(),
      memoryMaxBytes: 0,
      retry: RetryOptions.none,
      logLevel: LogLevel.none,
      onError: (error, _) => errors.add(error),
      client: MockClient(
        (request) async => http.Response(
          'body',
          200,
          headers: {'cache-control': 'max-age=600'},
        ),
      ),
    );
    addTearDown(cache.close);
    final url = Uri.parse('https://example.com/a');
    await cache.get(url, headers: {'authorization': 'Bearer secret'});
    await cache.flush();
    failing = {_syncIndex};
    await cache.clearAuthorized();
    expect(errors, [isA<NetCacheStoreException>()]);
    expect(
      (await cache.get(
        url,
        headers: {'authorization': 'Bearer other'},
        policy: CachePolicy.cacheOnly,
      )).statusCode,
      504,
    );
  });
}

/// Stores a small entry with the id `id$i`, as [version].
/// Deletes [directory] as the system may while the store works in it:
/// again when the store made a file there meanwhile (the new index file of
/// a compaction, which its sink opens in the background, may be made while
/// the files are deleted), until it is gone.
void _deleteWhileInUse(Directory directory) {
  for (var tries = 1; ; tries++) {
    try {
      directory.deleteSync(recursive: true);
      return;
    } on FileSystemException {
      if (!directory.existsSync()) return;
      if (tries == 100) rethrow;
    }
  }
}

Future<void> _put(DiskStore s, int i, {int version = 1}) async {
  final t0 = DateTime.utc(2026);
  final key = 'https://example.com/$i';
  final entry = CacheEntry(
    id: 'id$i',
    key: key,
    url: Uri.parse(key),
    statusCode: 200,
    headers: {'etag': '"v$version"'},
    requestTime: t0,
    responseTime: t0,
    storedAt: t0,
    lastAccessedAt: t0,
    size: 1,
  );
  final writer = await s.openWrite(entry);
  writer.add([version]);
  await writer.commit(entry);
}
