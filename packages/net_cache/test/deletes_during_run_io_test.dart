// The files that a DiskStore could not delete (in use, as on Windows) are
// tried again while the store runs, and not just when the store is opened
// next: those that a clear left in the directories it could not empty, at
// the next flush and close, and those waiting to be deleted again, up to
// 16 at each flush that the store starts by itself.
@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:net_cache/io.dart';
import 'package:net_cache/net_cache.dart';
import 'package:net_cache/src/staged_writer.dart' as staged;
import 'package:test/test.dart';

import 'continue_downloads.dart';

final _t0 = DateTime.utc(2026);
final _sep = Platform.pathSeparator;

CacheEntry _entry(String id) => CacheEntry(
  id: id,
  key: 'https://example.com/$id',
  url: Uri.parse('https://example.com/$id'),
  statusCode: 200,
  headers: const {},
  requestTime: _t0,
  responseTime: _t0,
  storedAt: _t0,
  lastAccessedAt: _t0,
  size: 1024,
  digest: '0000000000000001',
);

void main() {
  late Directory root;
  late bool locked;
  late List<String> operations;

  setUp(() async {
    // Resolved, as a DiskStore takes it for the paths of its files (on
    // macOS the temporary directory is behind a link).
    root = Directory(
      (await Directory.systemTemp.createTemp('net_cache_deletes_run'))
          .resolveSymbolicLinksSync(),
    );
    locked = false;
    operations = [];
    // A delete that fails is not retried at once, on Windows either: the
    // counts below are those of the tries of the store.
    DiskStore.debugRetryOnNoPlatform = true;
    DiskStore.debugBeforeFileOperation = (operation, path) async {
      operations.add('$operation $path');
      if (operation == 'delete' && locked) {
        throw FileSystemException('in use', path);
      }
    };
  });

  tearDown(() async {
    DiskStore.debugBeforeFileOperation = null;
    DiskStore.debugFlushWaitsForIndexLock = null;
    DiskStore.debugRetryOnNoPlatform = false;
    try {
      await root.delete(recursive: true);
    } on FileSystemException {
      // Already gone.
    }
  });

  DiskStore store({
    Duration flushDelay = const Duration(hours: 1),
    void Function(Object error, StackTrace stack)? onError,
  }) => DiskStore(
    Directory('${root.path}${_sep}cache'),
    maxBytes: 64 << 20,
    flushDelay: flushDelay,
    onError: onError,
  );

  /// The files in the data and headers directories of [s].
  List<String> files(DiskStore s) => [
    for (final name in ['data', 'headers'])
      for (final f in Directory(
        '${s.directory.path}$_sep$name',
      ).listSync().whereType<File>())
        f.path,
  ];

  /// Waits until [s] has [count] files (see [files]), within 10 seconds.
  Future<void> untilFiles(DiskStore s, int count) async {
    final watch = Stopwatch()..start();
    while (files(s).length != count &&
        watch.elapsed < const Duration(seconds: 10)) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(files(s), hasLength(count));
  }

  /// Waits until [done], within 10 seconds.
  Future<void> until(bool Function() done, String what) async {
    final watch = Stopwatch()..start();
    while (!done()) {
      if (watch.elapsed > const Duration(seconds: 10)) fail('no $what');
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
  }

  Future<void> put(DiskStore s, String id) async {
    final writer = await s.openWrite(_entry(id));
    writer.add(Uint8List(1024));
    await writer.commit(_entry(id));
  }

  /// Stores [count] entries in [s], then removes them while their files
  /// cannot be deleted.
  Future<void> removeWhileLocked(DiskStore s, int count) async {
    for (var i = 0; i < count; i++) {
      await put(s, 'e$i');
    }
    await s.flush();
    locked = true;
    for (var i = 0; i < count; i++) {
      await s.remove('e$i');
    }
    // The flush that follows the removals deleted nothing either.
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(files(s), hasLength(2 * count));
  }

  const partKey = 'https://example.com/p';

  Future<void> keepPart(DiskStore s) async {
    final part = CacheEntry(
      id: 'part',
      key: partKey,
      url: Uri.parse(partKey),
      statusCode: 200,
      headers: const {
        'etag': '"v1"',
        'accept-ranges': 'bytes',
        'content-length': '10',
      },
      requestTime: _t0,
      responseTime: _t0,
      storedAt: _t0,
      lastAccessedAt: _t0,
      size: 3,
    );
    final writer = await s.openWrite(part);
    writer.add([1, 2, 3]);
    expect(await s.keepPartial(writer, part), isTrue);
  }

  /// Keeps a part in [s], then removes it while its files cannot be
  /// deleted. Returns the path of its metadata file, which is left.
  Future<String> partLeft(DiskStore s) async {
    await keepPart(s);
    await put(s, 'e0');
    await s.flush();
    final meta = Directory('${s.directory.path}${_sep}partial')
        .listSync()
        .whereType<File>()
        .map((f) => f.path)
        .singleWhere((p) => p.endsWith('.json'));
    locked = true;
    await expectLater(
      s.removePartial(partKey),
      throwsA(isA<NetCacheStoreException>()),
    );
    locked = false;
    return meta;
  }

  for (final call in ['flush', 'close']) {
    test('the files that a clear could not delete are tried again at the '
        'next $call', () async {
      final errors = <Object>[];
      final s = store(onError: (error, _) => errors.add(error));
      addTearDown(s.close);
      for (var i = 0; i < 16; i++) {
        await put(s, 'e$i');
      }
      await s.flush();
      locked = true;
      await s.clear();
      expect(errors.whereType<NetCacheStoreException>().map((e) => e.message), [
        startsWith('After a clear, 32 files '),
      ]);
      expect(files(s), hasLength(32));
      // No longer in use.
      locked = false;
      if (call == 'flush') {
        await s.flush();
      } else {
        await s.close();
      }
      expect(files(s), isEmpty);
    });
  }

  // A clear (A) that waited for its directory to be restored empties it
  // after a later clear (B) ended: a version that is stored or prepared
  // meanwhile does not wait for A, and keeps its files.
  for (final prepared in [false, true]) {
    test('a version ${prepared ? 'prepared' : 'stored'} during the clear '
        'that waited for a restore, while a later clear ended first, keeps '
        'its files', () async {
      if (_skippedOnWindows()) return;
      final s = store();
      addTearDown(s.close);
      for (var i = 0; i < 4; i++) {
        await put(s, 'e$i');
      }
      await s.flush();
      final owner = File('${s.directory.path}${_sep}owner');
      final dataDir = '${s.directory.path}${_sep}data';
      var syncs = 0;
      var dataDeletes = 0;
      final xAt = Completer<void>(), xGate = Completer<void>();
      final yAt = Completer<void>(), yGate = Completer<void>();
      final aAt = Completer<void>(), aGate = Completer<void>();
      // Before the close, after a failure.
      addTearDown(() {
        for (final gate in [xGate, yGate, aGate]) {
          if (!gate.isCompleted) gate.complete();
        }
      });
      DiskStore.debugBeforeFileOperation = (operation, path) async {
        if (operation == 'sync') {
          syncs++;
          if (syncs == 1) {
            xAt.complete();
            await xGate.future;
          } else if (syncs == 2) {
            yAt.complete();
            await yGate.future;
          }
        }
        if (operation == 'delete' && path == dataDir) {
          dataDeletes++;
          // The second clear to empty the directory: the first one called.
          if (dataDeletes == 2) {
            aAt.complete();
            await aGate.future;
          }
        }
        if (operation == 'delete' && locked) {
          throw FileSystemException('in use', path);
        }
      };
      // X: a flush that holds the index lock.
      await s.touch('e0', DateTime.now());
      final x = s.flush();
      await xAt.future;
      // A: a clear, queued behind X.
      final a = s.clear();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      // Y: a flush that found the directory the store's, queued behind A.
      await s.touch('e1', DateTime.now());
      var yQueued = false;
      DiskStore.debugFlushWaitsForIndexLock = () async => yQueued = true;
      final y = s.flush();
      await until(() => yQueued, 'Y');
      DiskStore.debugFlushWaitsForIndexLock = null;
      await Future<void>.delayed(const Duration(milliseconds: 20));
      // B: a second clear, queued behind Y.
      final b = s.clear();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      // The directory went (its owner file): A finds it gone and waits for
      // the restore, which writes the owner file again while Y holds the
      // lock.
      owner.deleteSync();
      locked = true;
      xGate.complete();
      await yAt.future;
      await until(owner.existsSync, 'owner restored');
      yGate.complete();
      await b;
      // A empties the directories now, with no clear in progress for the
      // commits.
      await aAt.future;
      Future<void> putting;
      if (prepared) {
        // Its files are in place, and it is indexed after A. (Under load,
        // the store may restore its directory again first, and that
        // waits for A: then the version is prepared after A.)
        late CacheWriter writer;
        var ready = false;
        final preparing = () async {
          writer = await s.openWrite(_entry('c'));
          writer.add(Uint8List(1024));
          await staged.prepareCommit(writer, _entry('c'));
          ready = true;
        }();
        final watch = Stopwatch()..start();
        while (!ready && watch.elapsed < const Duration(seconds: 5)) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        aGate.complete();
        await a;
        await preparing;
        putting = writer.commit(_entry('c'));
      } else {
        putting = put(s, 'c');
        await Future<void>.delayed(const Duration(milliseconds: 100));
        aGate.complete();
        await a;
      }
      await putting;
      await x;
      await y;
      expect(await s.findIds((_) => true), ['c']);
      locked = false;
      await s.flush();
      expect(await s.findIds((_) => true), ['c']);
      final read = await s.openRead(_entry('c'));
      expect(read, isNotNull, reason: 'c readable');
      await read!.body.drain<void>();
      expect(files(s).where((f) => f.contains('${_sep}c-')), hasLength(2));
    });
  }

  test('a flush that the store starts by itself tries again 16 of the '
      'deletes that failed', () async {
    final s = store(flushDelay: const Duration(milliseconds: 50));
    addTearDown(s.close);
    await removeWhileLocked(s, 20);
    locked = false;
    // A change: the flush that follows it tries 16 files again.
    await put(s, 'x');
    await untilFiles(s, 40 - 16 + 2);
    // The next ones try the others.
    await put(s, 'y');
    await untilFiles(s, 40 - 32 + 4);
    await put(s, 'z');
    await untilFiles(s, 6);
  });

  test('the flushes that the store starts by itself try in turn the '
      'deletes that failed', () async {
    final s = store(flushDelay: const Duration(milliseconds: 50));
    addTearDown(s.close);
    await removeWhileLocked(s, 20);
    // The 16 files that the flush after a change tries stay in use.
    operations.clear();
    await put(s, 'x');
    final watch = Stopwatch()..start();
    Set<String> tried() => {
      for (final o in operations)
        if (o.startsWith('delete ')) o.substring('delete '.length),
    };
    while (tried().length < 16 && watch.elapsed < const Duration(seconds: 10)) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    final inUse = tried();
    expect(inUse, hasLength(16));
    DiskStore.debugBeforeFileOperation = (operation, path) async {
      if (operation == 'delete' && inUse.contains(path)) {
        throw FileSystemException('in use', path);
      }
    };
    locked = false;
    // The next one tries 16 of the others first, which go.
    await put(s, 'y');
    await untilFiles(s, 44 - 16);
    expect(files(s).where(inUse.contains), hasLength(16));
  });

  test('a close waits for the deletes that a flush of the store tries '
      'again', () async {
    final gate = Completer<void>();
    final s = store(flushDelay: const Duration(milliseconds: 50));
    await removeWhileLocked(s, 4);
    locked = false;
    // The first try of each file of the entries waits.
    final waited = <String>{};
    DiskStore.debugBeforeFileOperation = (operation, path) async {
      operations.add('$operation $path');
      if (operation == 'delete' &&
          path.contains('${_sep}data$_sep') &&
          waited.add(path)) {
        await gate.future;
      }
    };
    await put(s, 'x');
    final watch = Stopwatch()..start();
    while (waited.length < 4 && watch.elapsed < const Duration(seconds: 10)) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(waited, hasLength(4));
    var closed = false;
    final closing = s.close().then((_) => closed = true);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(closed, isFalse);
    gate.complete();
    await closing;
    final count = operations.length;
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(operations, hasLength(count), reason: 'nothing after the close');
  });

  test('a close after the store moved to memory waits for the deletes that '
      'a flush of the store tries again', () async {
    final gate = Completer<void>();
    final s = store(flushDelay: const Duration(milliseconds: 50));
    await removeWhileLocked(s, 4);
    locked = false;
    // The data files of the entries removed: not those that the store
    // deletes as it moves to memory.
    final removed = {
      for (final f in files(s))
        if (f.contains('${_sep}data$_sep')) f,
    };
    final waited = <String>{};
    var closed = false;
    final afterClose = <String>[];
    DiskStore.debugBeforeFileOperation = (operation, path) async {
      if (closed) afterClose.add('$operation $path');
      if (operation == 'delete' && removed.contains(path) && waited.add(path)) {
        await gate.future;
      }
    };
    await put(s, 'x');
    final watch = Stopwatch()..start();
    while (waited.length < 4 && watch.elapsed < const Duration(seconds: 10)) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(waited, hasLength(4));
    await s.debugTakenByAnotherStore();
    final closing = s.close().then((_) => closed = true);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(closed, isFalse);
    gate.complete();
    await closing;
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(afterClose, isEmpty);
  });

  test('a flush that the store starts by itself, once another store took '
      'its directory, deletes nothing there', () async {
    if (_skippedOnWindows()) return;
    final s = store(flushDelay: const Duration(milliseconds: 50));
    addTearDown(s.close);
    final meta = await partLeft(s);
    // Another process took the directory, and kept a part of the same key:
    // the file of that name is its own now.
    File('${s.directory.path}${_sep}owner').writeAsStringSync('another');
    File(meta).writeAsStringSync('{}');
    operations.clear();
    await s.touch('e0', DateTime.now());
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(operations.where((o) => o.startsWith('delete ')), isEmpty);
    expect(File(meta).existsSync(), isTrue);
  });

  test('a part kept again keeps its metadata file, which the flushes that '
      'the store starts by itself do not try to delete again', () async {
    continueDownloads();
    final s = store(flushDelay: const Duration(milliseconds: 50));
    final meta = await partLeft(s);
    operations.clear();
    await s.touch('e0', DateTime.now());
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(operations, isNot(contains('delete $meta')));
    await keepPart(s);
    await s.close();
    expect(File(meta).existsSync(), isTrue);
    final again = store();
    addTearDown(again.close);
    expect(await again.partialBodies(), hasLength(1));
  });
}

/// Skips a test whose directory changes hands, or loses its owner file,
/// while the store runs: on Windows the lock file cannot be deleted while
/// the store holds it open, so no other store takes the directory, and
/// the store does not read the owner file to tell whose it is.
bool _skippedOnWindows() {
  if (!Platform.isWindows) return false;
  markTestSkipped('Not run on Windows.');
  return true;
}
