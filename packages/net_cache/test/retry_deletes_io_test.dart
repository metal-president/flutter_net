// A DiskStore tries again, at each flush and as it closes, to delete the
// files that it could not delete (a file in use, as on Windows): a delete
// that fails waits for its retries, about 0.4 s, so the files are tried
// several at a time, and not one by one.
@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:net_cache/io.dart';
import 'package:net_cache/net_cache.dart';
import 'package:test/test.dart';

final _t0 = DateTime.utc(2026);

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

  setUp(() async {
    // Resolved, as a DiskStore takes it for the paths of its files (on
    // macOS the temporary directory is behind a link).
    root = Directory(
      (await Directory.systemTemp.createTemp('net_cache_retry_deletes'))
          .resolveSymbolicLinksSync(),
    );
  });

  tearDown(() async {
    DiskStore.debugBeforeFileOperation = null;
    DiskStore.debugRetryOnAllPlatforms = false;
    try {
      await root.delete(recursive: true);
    } on FileSystemException {
      // Already gone.
    }
  });

  DiskStore store({
    void Function(NetLogRecord record)? onLog,
    void Function(Object error, StackTrace stack)? onError,
  }) => DiskStore(
    Directory('${root.path}${Platform.pathSeparator}cache'),
    maxBytes: 64 << 20,
    flushDelay: const Duration(hours: 1),
    onLog: onLog,
    onError: onError,
  );

  /// The files in the data and headers directories of [s].
  List<String> files(DiskStore s) => [
    for (final name in ['data', 'headers'])
      for (final f in Directory(
        '${s.directory.path}${Platform.pathSeparator}$name',
      ).listSync().whereType<File>())
        f.path,
  ];

  /// Stores 16 entries in [s] (32 files), then removes them while their
  /// files cannot be deleted, with the retries of Windows on every
  /// platform. Returns a function that lets the files be deleted again.
  Future<void Function()> removeWhileLocked(DiskStore s) async {
    for (var i = 0; i < 16; i++) {
      final writer = await s.openWrite(_entry('e$i'));
      writer.add(Uint8List(1024));
      await writer.commit(_entry('e$i'));
    }
    await s.flush();
    expect(files(s), hasLength(32));
    DiskStore.debugRetryOnAllPlatforms = true;
    var locked = true;
    DiskStore.debugBeforeFileOperation = (operation, path) async {
      if (operation == 'delete' && locked) {
        throw FileSystemException('in use', path);
      }
    };
    for (var i = 0; i < 16; i++) {
      await s.remove('e$i');
    }
    return () => locked = false;
  }

  for (final call in ['flush', 'close']) {
    test(
      '$call tries again the deletes that failed several at a time',
      () async {
        final s = store();
        addTearDown(s.close);
        await removeWhileLocked(s);
        // Each file is tried in the background first, then again by the
        // call, up to 16 at a time: about 2 s in all (one by one, the
        // second tries took 32 x 0.41 s, 13 s).
        final watch = Stopwatch()..start();
        if (call == 'flush') {
          await s.flush();
        } else {
          await s.close();
        }
        expect(watch.elapsed, lessThan(const Duration(seconds: 5)));
        expect(files(s), hasLength(32), reason: 'still in use');
      },
    );
  }

  test('a flush tries again each delete that failed, and deletes the files '
      'once they are free', () async {
    final s = store();
    addTearDown(s.close);
    final unlock = await removeWhileLocked(s);
    await s.flush();
    expect(files(s), hasLength(32));
    // The second tries alone now: up to 16 at a time.
    final watch = Stopwatch()..start();
    await s.flush();
    expect(watch.elapsed, lessThan(const Duration(seconds: 3)));
    expect(files(s), hasLength(32));
    unlock();
    await s.flush();
    expect(files(s), isEmpty);
    expect(await s.entryCount(), 0);
  });

  test('a clear while a flush tries again the deletes that failed tells '
      'each file left once', () async {
    final warnings = <String>[];
    final errors = <Object>[];
    final s = store(
      onLog: (record) {
        if (record.level == LogLevel.warning) warnings.add(record.message);
      },
      onError: (error, _) => errors.add(error),
    );
    addTearDown(s.close);
    await removeWhileLocked(s);
    await s.flush();
    warnings.clear();
    final flushing = s.flush();
    // While it tries the first 16 files again.
    await Future<void>.delayed(const Duration(milliseconds: 100));
    await s.clear();
    await flushing;
    expect(files(s), hasLength(32));
    expect(errors.whereType<NetCacheStoreException>().map((e) => e.message), [
      startsWith('After a clear, 32 files '),
    ]);
    expect(
      warnings.where((m) => m.startsWith('A cache file could not be')),
      isEmpty,
      reason: 'each was told the first time',
    );
  });

  test('a part kept again while a flush tries again the deletes that '
      'failed keeps its metadata file', () async {
    final s = store();
    addTearDown(s.close);
    const key = 'https://example.com/k';
    final part = CacheEntry(
      id: 'part',
      key: key,
      url: Uri.parse(key),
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
    Future<void> keepPart() async {
      final writer = await s.openWrite(part);
      writer.add([1, 2, 3]);
      expect(await s.keepPartial(writer, part), isTrue);
    }

    await keepPart();
    final meta = Directory(
      '${s.directory.path}${Platform.pathSeparator}partial',
    ).listSync().whereType<File>().singleWhere((f) => f.path.endsWith('.json'));
    final unlock = await removeWhileLocked(s);
    await s.flush();
    // The part goes, but its metadata file (of a fixed name) is left, and
    // tried again after the 32 files of the entries.
    try {
      await s.removePartial(key);
    } on NetCacheStoreException {
      // Left.
    }
    expect(meta.existsSync(), isTrue);
    final flushing = s.flush();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    // A new download of the key is interrupted: its part is kept, with a
    // metadata file of the same name.
    unlock();
    await keepPart();
    await flushing;
    expect(meta.existsSync(), isTrue);
    expect(await s.partialBodies(), hasLength(1));
  });

  test('a close whose retries meet an error that is not of the file '
      'system still closes, and tells it to onError', () async {
    var throwing = false;
    final errors = <Object>[];
    final s = DiskStore(
      Directory('${root.path}${Platform.pathSeparator}cache'),
      maxBytes: 64 << 20,
      flushDelay: const Duration(hours: 1),
      logLevel: LogLevel.debug,
      // As an app whose handler fails on one record.
      onLog: (record) {
        if (throwing && record.message.contains('gone already')) {
          throw StateError('onLog failed');
        }
      },
      onError: (error, _) => errors.add(error),
    );
    final unlock = await removeWhileLocked(s);
    await s.flush();
    unlock();
    // Gone before the close tries it again: logged at the debug level.
    File(files(s).first).deleteSync();
    throwing = true;
    await s.close();
    expect(errors, contains(isA<StateError>()));
    expect(files(s), isEmpty);
    // The lock was released: another store opens the directory.
    final next = store();
    addTearDown(next.close);
    expect(await next.entryCount(), 0);
  });
}
