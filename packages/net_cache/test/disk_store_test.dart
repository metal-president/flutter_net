@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:net_cache/io.dart';
import 'package:net_cache/src/body_digest.dart';
import 'package:net_cache/src/io/files.dart'
    show debugTemporaryFilesBase, resetTemporaryFileSweeps;
import 'package:net_cache/src/keys.dart' show entryId;
import 'package:net_cache/src/memory_front.dart';
import 'package:net_cache/src/staged_writer.dart';
import 'package:net_cache/net_cache.dart';
import 'package:net_cache/testing.dart';
import 'package:test/test.dart';

import 'continue_downloads.dart';
import 'helpers.dart';

const cacheable = {'cache-control': 'max-age=60'};

void main() {
  late Directory root;
  var counter = 0;

  setUp(() async {
    // Resolved, as a DiskStore takes it for the paths of its files (on
    // macOS the temporary directory is behind a link).
    root = Directory(
      (await Directory.systemTemp.createTemp('net_cache_test'))
          .resolveSymbolicLinksSync(),
    );
  });

  tearDown(() async {
    DiskStore.debugBeforeFileOperation = null;
    DiskStore.debugBeforeLockRelease = null;
    DiskStore.debugWaitsForClose = null;
    DiskStore.debugRetryOnAllPlatforms = false;
    DiskStore.debugRetryOnNoPlatform = false;
    try {
      await root.delete(recursive: true);
    } on FileSystemException {
      // Already gone.
    }
  });

  Directory dir([String name = 'cache']) =>
      Directory('${root.path}${Platform.pathSeparator}$name');

  DiskStore store({
    Directory? directory,
    int maxBytes = 1 << 20,
    bool fallbackToMemory = false,
    List<Object>? errors,
    StoreCipher? cipher,
  }) => DiskStore(
    directory ?? dir(),
    maxBytes: maxBytes,
    fallbackToMemory: fallbackToMemory,
    cipher: cipher,
    flushDelay: Duration.zero,
    onError: errors == null ? null : (error, _) => errors.add(error),
  );

  Harness harness(DiskStore s) {
    final h = Harness(store: s);
    addTearDown(h.close);
    return h;
  }

  File index() => File('${dir().path}${Platform.pathSeparator}index');

  /// Waits until a writer of the store in [dir] has its file open.
  Future<void> untilWriting() async {
    final tmp = Directory('${dir().path}${Platform.pathSeparator}tmp');
    for (var i = 0; i < 500; i++) {
      if (tmp.existsSync() && tmp.listSync().isNotEmpty) return;
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    fail('No writer opened its file');
  }

  Directory data() => Directory('${dir().path}${Platform.pathSeparator}data');

  Future<List<String>> dataFiles() async => [
    await for (final f in data().list()) f.uri.pathSegments.last,
  ];

  Directory headersDir() =>
      Directory('${dir().path}${Platform.pathSeparator}headers');

  /// The payloads of the index records (each is a length and a checksum of
  /// 4 bytes, then JSON).
  Future<List<Uint8List>> records() async {
    final bytes = await index().readAsBytes();
    final data = ByteData.sublistView(bytes);
    final out = <Uint8List>[];
    var offset = 0;
    while (offset + 8 <= bytes.length) {
      final length = data.getUint32(offset, Endian.little);
      out.add(Uint8List.sublistView(bytes, offset + 8, offset + 8 + length));
      offset += 8 + length;
    }
    return out;
  }

  Uint8List frame(List<int> payload) {
    var hash = 0x811c9dc5;
    for (final byte in payload) {
      hash = ((hash ^ byte) * 0x01000193) & 0xffffffff;
    }
    final out = Uint8List(8 + payload.length);
    ByteData.sublistView(out)
      ..setUint32(0, payload.length, Endian.little)
      ..setUint32(4, hash, Endian.little);
    out.setRange(8, out.length, payload);
    return out;
  }

  Future<void> writeRecords(List<List<int>> payloads) =>
      index().writeAsBytes([for (final p in payloads) ...frame(p)]);

  test('conforms to the store contract', () async {
    continueDownloads();
    final report = await checkStoreConformance(
      () => store(directory: dir('c${counter++}')),
      reopen: (closed) => store(directory: (closed as DiskStore).directory),
    );
    expect(report.failures, isEmpty, reason: '$report');
    expect(report.skipped, isEmpty);
  });

  test('conforms to the store contract behind the memory layer', () async {
    continueDownloads();
    final report = await checkStoreConformance(
      () => MemoryFrontStore(
        store(directory: dir('c${counter++}')),
        memoryMaxBytes: 1 << 20,
      ),
      reopen: (closed) => MemoryFrontStore(
        store(
          directory:
              ((closed as MemoryFrontStore).inner as DiskStore).directory,
        ),
        memoryMaxBytes: 1 << 20,
      ),
    );
    expect(report.failures, isEmpty, reason: '$report');
    expect(report.skipped, isEmpty);
  });

  test('entries persist across instances', () async {
    final first = harness(store());
    first.respond(200, body: 'persisted', headers: cacheable);
    await first.get();
    await first.close();

    final second = harness(store());
    second.respond(500);
    final response = await second.get();
    expect(response.body, 'persisted');
    expect(response.cacheInfo.source, CacheSource.cache);
    expect(second.requests, 0);
  });

  test('access times persist across instances', () async {
    final first = harness(store());
    first.respond(200, headers: cacheable);
    await first.get();
    first.clock.advance(const Duration(hours: 1));
    await first.get();
    final used = first.clock.now();
    await first.close();

    final s = store();
    addTearDown(s.close);
    expect((await s.entries()).single.lastAccessedAt, used);
  });

  test('bodies have an extension from the Content-Type', () async {
    final h = harness(store());
    h.respond(200, headers: {...cacheable, 'content-type': 'image/png'});
    await h.get();
    await h.cache.flush();
    expect(await dataFiles(), [endsWith('.png')]);
  });

  test('leftover temporary files are removed when the store opens', () async {
    // A directory that a store used (one that no store used, with files
    // that are not of a store's names, is not opened).
    final first = store();
    await first.entries();
    await first.close();
    final tmp = Directory('${dir().path}${Platform.pathSeparator}tmp');
    await tmp.create(recursive: true);
    final leftover = File('${tmp.path}${Platform.pathSeparator}x.part');
    await leftover.writeAsString('partial');
    final s = store();
    addTearDown(s.close);
    await s.entries();
    expect(await leftover.exists(), isFalse);
  });

  test('files of new indexes that an earlier run left are removed when the '
      'store opens', () async {
    await dir().create(recursive: true);
    final left = [
      for (final name in ['index.tmp', 'index.restored', 'index.1f2e.tmp'])
        File('${dir().path}${Platform.pathSeparator}$name'),
    ];
    for (final file in left) {
      await file.writeAsString('left');
    }
    final s = store();
    addTearDown(s.close);
    await s.entries();
    for (final file in left) {
      expect(file.existsSync(), isFalse, reason: file.path);
    }
  });

  test('body files without an entry are removed in the background', () async {
    // A directory that a store used (see above).
    final first = store();
    await first.entries();
    await first.close();
    await data().create(recursive: true);
    final orphan = File('${data().path}${Platform.pathSeparator}orphan.bin');
    await orphan.writeAsString('orphan');
    final s = store();
    await s.entries();
    // In the background: a close stops it.
    for (var i = 0; i < 200 && await orphan.exists(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    await s.close();
    expect(await orphan.exists(), isFalse);
  });

  // The deletion in the background of the files that no entry names, and
  // what stops it.
  for (final (stop, encrypted, run)
      in <(String, bool, Future<void> Function(DiskStore))>[
        ('a clear', false, (s) => s.clear()),
        ('a clear, with a cipher', true, (s) => s.clear()),
      ]) {
    test('the deletion in the background of the files that no entry names '
        'stops at $stop, and tells nothing', () async {
      final sep = Platform.pathSeparator;
      StoreCipher? cipher() => encrypted ? InsecureTestCipher() : null;
      // Files of an earlier run that its index does not have (without an
      // index, opening empties the directories).
      final first = store(cipher: cipher());
      await _storeTestEntry(first, 'body', DateTime.utc(2026));
      await first.close();
      for (var i = 0; i < 3; i++) {
        File('${data().path}${sep}orphan$i-1').writeAsBytesSync([i]);
      }
      // Held at its first delete, until the clear has returned.
      final reached = Completer<void>();
      final held = Completer<void>();
      // The files deleted once the clear has returned.
      final deletedAfter = <String>[];
      DiskStore.debugBeforeFileOperation = (operation, path) async {
        if (operation != 'delete') return;
        if (held.isCompleted) deletedAfter.add(path);
        if (!path.contains('orphan') || reached.isCompleted) return;
        reached.complete();
        await held.future;
      };
      final errors = <Object>[];
      final s = store(errors: errors, cipher: cipher());
      addTearDown(s.close);
      // Before the close above, which would wait for the held delete,
      // also when the test fails before it lets it go on.
      addTearDown(() {
        if (!held.isCompleted) held.complete();
      });
      await s.entries();
      await reached.future;
      await run(s);
      // Named by no entry, and there once the clear has returned: the
      // deletion, which began before the clear, does not reach it (the
      // next start deletes it). Before, it went on into the directories
      // that the clear had emptied, and could find one of them gone while
      // the clear made it again (an error to onError then).
      final late = File('${headersDir().path}${sep}late-1')
        ..writeAsStringSync('late');
      held.complete();
      await s.close();
      DiskStore.debugBeforeFileOperation = null;
      expect(deletedAfter, isEmpty);
      expect(late.existsSync(), isTrue);
      expect(errors, isEmpty);
    });
  }

  group('a damaged index', () {
    Future<void> storeTwo() async {
      final h = harness(store());
      h
        ..respond(200, headers: cacheable)
        ..respond(200, headers: cacheable, path: 'https://example.com/b');
      await h.get();
      await h.get(path: 'https://example.com/b');
      await h.close();
    }

    test('a damaged line is skipped and reported', () async {
      await storeTwo();
      // A changed byte no longer matches the checksum of the record.
      final bytes = await index().readAsBytes();
      final second = (await records())[0].length + 8 + 8;
      bytes[second + 3] ^= 0x20;
      await index().writeAsBytes(bytes);
      final errors = <Object>[];
      final s = store(errors: errors);
      addTearDown(s.close);
      expect(await s.entries(), hasLength(1));
      expect(errors, [isA<NetCacheStoreCorruptedException>()]);
    });

    test('a record cut off at the end is skipped', () async {
      await storeTwo();
      final bytes = await index().readAsBytes();
      await index().writeAsBytes(bytes.sublist(0, bytes.length - 10));
      final s = store(errors: []);
      addTearDown(s.close);
      expect(await s.entries(), hasLength(1));
    });

    test('an index that is not text resets the store', () async {
      await storeTwo();
      await index().writeAsBytes([0xff, 0xfe, 0x00, 0xc3]);
      final errors = <Object>[];
      final s = store(errors: errors);
      addTearDown(s.close);
      expect(await s.entries(), isEmpty);
      expect(errors, [isA<NetCacheStoreCorruptedException>()]);
    });

    test(
      'another format version resets the store and deletes the bodies',
      () async {
        await storeTwo();
        final payloads = await records();
        payloads[0] = utf8.encode(
          jsonEncode({'format': 'net_cache.disk', 'version': 999}),
        );
        await writeRecords(payloads);
        final s = store();
        addTearDown(s.close);
        expect(await s.entries(), isEmpty);
        expect(await dataFiles(), isEmpty);
      },
    );
  });

  group('small buffers, shared hashes and compaction', () {
    setUp(
      () => DiskStore.debugSetIndexLayout(
        segmentBytes: 512,
        compactionThreshold: 0,
        hashMask: 0x3,
      ),
    );
    tearDown(DiskStore.debugSetIndexLayout);

    test('conforms to the store contract', () async {
      final report = await checkStoreConformance(
        () => store(directory: dir('l${counter++}')),
        reopen: (closed) => store(directory: (closed as DiskStore).directory),
      );
      expect(report.failures, isEmpty, reason: '$report');
    });

    for (final inIsolate in [false, true]) {
      test('replaced and removed entries, reopened '
          '${inIsolate ? 'in another isolate' : 'here'}', () async {
        if (inIsolate) DiskStore.isolateIndexBytes = 0;
        addTearDown(() => DiskStore.isolateIndexBytes = 1024 * 1024);
        final h = harness(store(maxBytes: 1 << 30));
        String url(int i) => 'https://example.com/$i';
        for (var round = 0; round < 3; round++) {
          for (var i = 0; i < 40; i++) {
            h.respond(
              200,
              body: 'r$round-$i',
              headers: cacheable,
              path: url(i),
            );
            await h.get(path: url(i));
            h.clock.advance(const Duration(minutes: 2));
          }
        }
        for (var i = 0; i < 40; i += 3) {
          await h.cache.remove(url(i));
        }
        await h.close();

        final second = harness(store(maxBytes: 1 << 30));
        final sizes = {
          for (final e in await second.cache.entries())
            e.url.toString(): e.size,
        };
        expect(sizes, {
          for (var i = 0; i < 40; i++)
            if (i % 3 != 0) url(i): 'r2-$i'.length,
        });
        for (var i = 0; i < 40; i++) {
          expect(
            await second.cache.peek(url(i)),
            i % 3 == 0 ? isNull : isNotNull,
          );
        }
      });
    }
  });

  group('an index parsed in another isolate', () {
    setUp(() => DiskStore.isolateIndexBytes = 0);
    tearDown(() => DiskStore.isolateIndexBytes = 1024 * 1024);

    test('keeps the entries, access times and deletions', () async {
      final first = harness(store());
      first
        ..respond(200, body: 'a', headers: cacheable)
        ..respond(200, headers: cacheable, path: 'https://example.com/b');
      await first.get();
      await first.get(path: 'https://example.com/b');
      first.clock.advance(const Duration(hours: 1));
      await first.get();
      final used = first.clock.now();
      await first.cache.remove('https://example.com/b');
      await first.close();

      final second = harness(store());
      second.respond(500);
      final response = await second.get();
      expect(response.body, 'a');
      expect(response.cacheInfo.source, CacheSource.cache);
      expect(response.cacheInfo.lastAccessedAt, used);
      expect(await second.cache.entries(), hasLength(1));
    });

    test('a damaged line is skipped and reported', () async {
      final h = harness(store());
      h
        ..respond(200, headers: cacheable)
        ..respond(200, headers: cacheable, path: 'https://example.com/b');
      await h.get();
      await h.get(path: 'https://example.com/b');
      await h.close();
      // A changed byte no longer matches the checksum of the record.
      final bytes = await index().readAsBytes();
      final second = (await records())[0].length + 8 + 8;
      bytes[second + 3] ^= 0x20;
      await index().writeAsBytes(bytes);
      final errors = <Object>[];
      final s = store(errors: errors);
      addTearDown(s.close);
      expect(await s.entries(), hasLength(1));
      expect(errors, [isA<NetCacheStoreCorruptedException>()]);
    });

    test('an index that is not text resets the store', () async {
      await index().parent.create(recursive: true);
      await index().writeAsBytes([0xff, 0xfe, 0x00, 0xc3]);
      final errors = <Object>[];
      final s = store(errors: errors);
      addTearDown(s.close);
      expect(await s.entries(), isEmpty);
      expect(errors, [isA<NetCacheStoreCorruptedException>()]);
    });
  });

  test('a missing body file drops the entry and downloads once', () async {
    final h = harness(store());
    h.respond(200, body: 'first', headers: cacheable);
    await h.get();
    await h.cache.flush();
    for (final name in await dataFiles()) {
      await File('${data().path}${Platform.pathSeparator}$name').delete();
    }
    h.respond(200, body: 'second', headers: cacheable);
    expect((await h.get()).body, 'second');
    expect((await h.get()).body, 'second');
    expect(h.requests, 2);
  });

  test('a body file of the wrong size drops the entry', () async {
    final h = harness(store());
    h.respond(200, body: 'complete', headers: cacheable);
    await h.get();
    await h.cache.flush();
    final name = (await dataFiles()).single;
    await File('${data().path}${Platform.pathSeparator}$name')
        .writeAsString('cut');
    h.respond(200, body: 'again', headers: cacheable);
    expect((await h.get()).body, 'again');
  });

  test('clear deletes the body files', () async {
    final h = harness(store());
    h.respond(200, headers: cacheable);
    await h.get();
    await h.cache.flush();
    expect(await dataFiles(), hasLength(1));
    await h.cache.clear();
    expect(await dataFiles(), isEmpty);
    expect(await h.cache.count(), 0);
  });

  test('remove deletes the body file', () async {
    final h = harness(store());
    h.respond(200, headers: cacheable);
    await h.get();
    await h.cache.remove(url);
    await h.cache.flush();
    expect(await dataFiles(), isEmpty);
  });

  test('a body stored again while its delete runs is kept', () async {
    final deleting = Completer<void>();
    final release = Completer<void>();
    var armed = false;
    DiskStore.debugBeforeFileOperation = (operation, path) async {
      if (armed && operation == 'delete' && path.contains('data')) {
        armed = false;
        deleting.complete();
        await release.future;
      }
    };
    final h = harness(store());
    h.respond(200, body: 'first', headers: cacheable);
    await h.get();
    armed = true;
    await h.cache.remove(url);
    await deleting.future;
    h.respond(200, body: 'second', headers: cacheable);
    final storing = h.get();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    release.complete();
    await storing;
    await h.cache.flush();
    expect(await dataFiles(), hasLength(1));
    h.respond(500);
    expect((await h.get()).body, 'second');
  });

  test('a body stored again after its delete failed is kept', () async {
    DiskStore.debugRetryOnAllPlatforms = true;
    var locked = true;
    DiskStore.debugBeforeFileOperation = (operation, path) async {
      if (operation == 'delete' && locked && path.contains('data')) {
        throw FileSystemException('in use', path);
      }
    };
    final h = harness(store());
    h.respond(200, body: 'first', headers: cacheable);
    await h.get();
    await h.cache.remove(url);
    await h.cache.flush();
    locked = false;
    h.respond(200, body: 'second', headers: cacheable);
    await h.get();
    // The failed delete is not retried on the new body.
    await h.cache.flush();
    expect(await dataFiles(), hasLength(1));
    h.respond(500);
    expect((await h.get()).body, 'second');
  });

  test('the eviction time of an entry updated many times', () async {
    final s = store();
    addTearDown(s.close);
    final t0 = DateTime.utc(2026);
    CacheEntry entry(String name, {DateTime? evictFirstAfter}) {
      final key = 'https://example.com/$name';
      return CacheEntry(
        id: name,
        key: key,
        url: Uri.parse(key),
        statusCode: 200,
        headers: const {},
        requestTime: t0,
        responseTime: t0,
        storedAt: t0,
        lastAccessedAt: t0,
        size: 1,
        evictFirstAfter: evictFirstAfter,
      );
    }

    for (final name in ['a', 'b']) {
      final writer = await s.openWrite(entry(name));
      writer.add([1]);
      await writer.commit(entry(name));
    }
    for (var i = 0; i < 300; i++) {
      await s.update(entry('b', evictFirstAfter: t0.add(Duration(hours: i))));
      await s.update(
        entry('a', evictFirstAfter: t0.add(Duration(hours: 300 - i))),
      );
    }
    // a is due at 1 hour, b at 299 hours.
    Future<List<String>> order(int hours) async => [
      for (final e in await s.evictionCandidates(
        count: 5,
        now: t0.add(Duration(hours: hours)),
      ))
        e.id,
    ];
    // Neither is due yet, and both were used at the same time.
    expect(await order(0), unorderedEquals(['a', 'b']));
    expect(await order(1), ['a', 'b']);
    expect(await order(299), ['a', 'b']);
    await s.update(entry('a'));
    expect(await order(299), ['b', 'a']);
  });

  test('lookups return the right entry, digest and access time', () async {
    final t0 = DateTime.utc(2026);
    // Hex digits of every value, with bytes from 0x00 to 0xff.
    String digestOf(int i) =>
        'f0${(i * 2654435761).toRadixString(16).padLeft(14, '0')}';
    CacheEntry entry(int i, {DateTime? accessed}) {
      final key = 'https://example.com/$i';
      return CacheEntry(
        id: 'id$i',
        key: key,
        url: Uri.parse(key),
        statusCode: 200,
        headers: const {'etag': '"e"'},
        requestTime: t0,
        responseTime: t0,
        storedAt: t0,
        lastAccessedAt: accessed ?? t0,
        size: 1,
        digest: digestOf(i),
      );
    }

    var s = store();
    for (var i = 0; i < 600; i++) {
      final writer = await s.openWrite(entry(i));
      writer.add([1]);
      await writer.commit(entry(i));
    }
    Future<void> check({DateTime? accessedOf0}) async {
      for (var round = 0; round < 2; round++) {
        for (var i = 0; i < 600; i++) {
          final found = (await s.get('id$i'))!;
          expect(found.key, 'https://example.com/$i');
          expect(found.digest, digestOf(i));
          if (i == 0 && accessedOf0 != null) {
            expect(found.lastAccessedAt, accessedOf0);
          }
        }
      }
    }

    await check();
    final later = t0.add(const Duration(hours: 1));
    await s.update(entry(0, accessed: later));
    await check(accessedOf0: later);
    await s.close();
    s = store();
    addTearDown(s.close);
    await check(accessedOf0: later);
  });

  test('entries are built a slice at a time', () async {
    final t0 = DateTime.utc(2026);
    CacheEntry entry(int i) {
      final key = 'https://example.com/$i';
      return CacheEntry(
        id: 'id$i',
        key: key,
        url: Uri.parse(key),
        statusCode: 200,
        headers: const {'etag': '"e"', 'content-type': 'image/jpeg'},
        requestTime: t0,
        responseTime: t0,
        storedAt: t0,
        lastAccessedAt: t0,
        size: 1,
      );
    }

    // Without a flush after each commit, which is slow on Windows.
    final s = DiskStore(
      dir(),
      maxBytes: 1 << 20,
      flushDelay: const Duration(hours: 1),
    );
    addTearDown(s.close);
    const count = 3000;
    // Written at the same time in batches, as many as the files the store
    // keeps open (maxOpenFiles): one after another is slow on Windows.
    const batch = 32;
    for (var first = 0; first < count; first += batch) {
      await Future.wait([
        for (var i = first; i < first + batch && i < count; i++)
          () async {
            final writer = await s.openWrite(entry(i));
            writer.add([1]);
            await writer.commit(entry(i));
          }(),
      ]);
    }
    // A timer due now runs while the entries are built, not after.
    var ticks = 0;
    var listed = false;
    void tick() {
      if (listed) return;
      ticks++;
      Timer.run(tick);
    }

    Timer.run(tick);
    final all = await s.entries();
    listed = true;
    expect(ticks, greaterThan(0));
    expect(all.map((e) => e.key).toSet(), {
      for (var i = 0; i < count; i++) 'https://example.com/$i',
    });

    // A clear meanwhile leaves out the entries built before it.
    final cleared = Completer<void>();
    Timer.run(() => cleared.complete(s.clear()));
    expect(await s.entries(), isEmpty);
    await cleared.future;
    // Writing 3000 files takes long on Windows.
  }, onPlatform: {'windows': const Timeout.factor(4)});

  test('the index is compacted when it grows', () async {
    final s = store();
    final h = harness(s);
    h.respond(200, headers: {'cache-control': 'no-cache', 'etag': '"1"'});
    h.serve(
      (r) => r.headers['if-none-match'] == '"1"'
          ? FakeResponse(304, headers: {'etag': '"1"'})
          : FakeResponse(
              200,
              body: 'x',
              headers: {'cache-control': 'no-cache', 'etag': '"1"'},
            ),
    );
    for (var i = 0; i < 1100; i++) {
      await h.get();
    }
    await h.cache.flush();
    expect((await records()).length, lessThan(1000));
    await h.close();
    final reopened = store();
    addTearDown(reopened.close);
    expect(await reopened.entries(), hasLength(1));
  });

  test('only the indexed headers are in the index and in memory', () async {
    final first = harness(store());
    first.respond(
      200,
      body: 'h',
      headers: {...cacheable, 'x-custom': 'kept', 'content-language': 'ja'},
    );
    await first.get();
    final listed = (await first.cache.entries()).single;
    expect(listed.hasAllHeaders, isFalse);
    expect(listed.headers.containsKey('x-custom'), isFalse);
    expect(listed.headers['cache-control'], 'max-age=60');
    expect(
      await first.cache.storedHeaders(listed),
      containsPair('x-custom', 'kept'),
    );
    await first.close();
    expect(
      latin1.decode(await index().readAsBytes()),
      isNot(contains('x-custom')),
    );

    final second = harness(store());
    final response = await second.get();
    expect(response.cacheInfo.source, CacheSource.cache);
    expect(response.headers, containsPair('x-custom', 'kept'));
    expect(response.headers, containsPair('content-language', 'ja'));
  });

  test('a 304 updates the headers file', () async {
    final h = harness(store());
    h.serve(
      (r) => r.headers['if-none-match'] == '"1"'
          ? FakeResponse(304, headers: {'etag': '"1"', 'x-custom': 'new'})
          : FakeResponse(
              200,
              body: 'x',
              headers: {
                'cache-control': 'no-cache',
                'etag': '"1"',
                'x-custom': 'old',
              },
            ),
    );
    await h.get();
    final revalidated = await h.get();
    expect(revalidated.cacheInfo.source, CacheSource.revalidated);
    expect(revalidated.headers['x-custom'], 'new');
    await h.close();
    final s = store();
    addTearDown(s.close);
    final entry = (await s.entries()).single;
    expect(await s.readHeaders(entry), containsPair('x-custom', 'new'));
  });

  test('a missing headers file drops the entry and downloads once', () async {
    final h = harness(store());
    h.respond(200, body: 'x', headers: cacheable);
    await h.get();
    await h.cache.flush();
    await for (final f in headersDir().list()) {
      await f.delete();
    }
    expect((await h.get()).cacheInfo.source, CacheSource.network);
    expect(h.requests, 2);
    expect((await h.get()).cacheInfo.source, CacheSource.cache);
  });

  // Not synced to the device: after a power loss, the file of headers of
  // an entry can be empty, or end early.
  for (final (name, keep) in [('empty', 0), ('cut off', 1)]) {
    test('a headers file that is $name drops the entry and downloads '
        'once', () async {
      final h = harness(store());
      h.respond(200, body: 'x', headers: cacheable);
      await h.get();
      await h.cache.flush();
      await for (final item in headersDir().list()) {
        if (item is! File) continue;
        final bytes = await item.readAsBytes();
        await item.writeAsBytes(bytes.sublist(0, keep * bytes.length ~/ 2));
      }
      expect((await h.get()).cacheInfo.source, CacheSource.network);
      expect(h.requests, 2);
      expect((await h.get()).cacheInfo.source, CacheSource.cache);
    });
  }

  test('writes during a compaction are kept', () async {
    DiskStore.compactionSlack = 0;
    addTearDown(() => DiskStore.compactionSlack = 1000);
    final s = DiskStore(
      dir(),
      maxBytes: 1 << 30,
      flushDelay: const Duration(hours: 1),
    );
    final cache = NetCache(
      store: s,
      memoryMaxBytes: 0,
      logLevel: LogLevel.none,
    );
    addTearDown(cache.close);
    for (var i = 0; i < 600; i++) {
      await cache.put('https://example.com/$i', [
        1,
      ], freshFor: const Duration(days: 1));
    }
    await s.flush();
    // Replacing every entry makes the index more than twice as long as
    // needed, so the next flush compacts it, in steps.
    for (var i = 0; i < 600; i++) {
      await cache.put('https://example.com/$i', [
        2,
      ], freshFor: const Duration(days: 1));
    }
    var during = 0;
    DiskStore.debugBetweenCompactionSteps = () async {
      DiskStore.debugBetweenCompactionSteps = null;
      // Written and flushed while the compaction runs.
      for (var i = 0; i < 20; i++) {
        await cache.put('https://example.com/new$i', [
          3,
        ], freshFor: const Duration(days: 1));
      }
      await s.flush();
      during = (await records()).length;
    };
    addTearDown(() => DiskStore.debugBetweenCompactionSteps = null);
    await s.flush();
    // The old index got the new records before it was replaced.
    expect(during, greaterThan(1200));
    await cache.remove('https://example.com/0');
    await s.flush();
    expect((await records()).length, lessThan(700));
    await cache.close();

    final reopened = store();
    addTearDown(reopened.close);
    final entries = await reopened.entries();
    expect(entries, hasLength(619));
    expect(entries.map((e) => e.key), contains('https://example.com/new19'));
    expect(entries.map((e) => e.key), isNot(contains('https://example.com/0')));
  });

  test(
    'a body replaced just before the app ends matches its metadata',
    () async {
      await dir().create(recursive: true);
      final process = await Process.start(Platform.resolvedExecutable, [
        'run',
        'test/fixtures/overwrite_then_die.dart',
        dir().path,
      ]);
      addTearDown(process.kill);
      final ready = await process.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .first
          .timeout(const Duration(seconds: 60));
      expect(ready, 'ready');
      process.kill(ProcessSignal.sigkill);
      await process.exitCode;

      final s = store();
      addTearDown(s.close);
      final entries = await s.entries();
      if (entries.isEmpty) return;
      final entry = entries.single;
      final stored = await s.openRead(entry);
      final body = stored == null ? null : await utf8.decodeStream(stored.body);
      final etag = stored?.headers['etag'] ?? entry.headers['etag'];
      expect({'"1"': 'old!', '"2"': 'new!'}[etag], body);
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );

  group('an index record with a name that is not a plain file name', () {
    // Writes an entry with the id [id] and the extension [ext], then
    // replaces those in the index file with [badId] and [badExt] (of the
    // same lengths), as a changed or corrupted file would, with valid
    // checksums. Returns the errors of the store that reads it again.
    Future<(DiskStore, List<Object>)> reopenWith({
      required String id,
      required String badId,
      String? ext,
      String? badExt,
    }) async {
      final t0 = DateTime.utc(2026);
      final entry = CacheEntry(
        id: id,
        key: 'https://example.com/a',
        url: Uri.parse('https://example.com/a'),
        statusCode: 200,
        headers: const {'etag': '"1"'},
        requestTime: t0,
        responseTime: t0,
        storedAt: t0,
        lastAccessedAt: t0,
        size: 4,
        fileExtension: ext,
      );
      final first = store();
      final writer = await first.openWrite(entry);
      writer.add(utf8.encode('body'));
      await writer.commit(entry);
      await first.close();
      final index = File('${dir().path}${Platform.pathSeparator}index');
      final bytes = index.readAsBytesSync();
      void replace(String from, String to) {
        final a = utf8.encode(from);
        final b = utf8.encode(to);
        expect(b.length, a.length);
        for (var i = 0; i + a.length <= bytes.length; i++) {
          var same = true;
          for (var j = 0; j < a.length && same; j++) {
            same = bytes[i + j] == a[j];
          }
          if (same) bytes.setRange(i, i + b.length, b);
        }
      }

      if (badId != id) replace(id, badId);
      if (ext != null) replace(ext, badExt!);
      // Each record: length (4 bytes), FNV-1a checksum (4 bytes), payload.
      final view = ByteData.sublistView(bytes);
      for (var at = 0; at + 8 <= bytes.length;) {
        final length = view.getUint32(at, Endian.little);
        var hash = 0x811c9dc5;
        for (var i = at + 8; i < at + 8 + length; i++) {
          hash = ((hash ^ bytes[i]) * 0x01000193) & 0xffffffff;
        }
        view.setUint32(at + 4, hash, Endian.little);
        at += 8 + length;
      }
      index.writeAsBytesSync(bytes);
      final errors = <Object>[];
      final s = store(errors: errors);
      addTearDown(s.close);
      await s.isDiskAvailable();
      return (s, errors);
    }

    test('is dropped when its id leads out of the directory', () async {
      final outside = File('${root.path}${Platform.pathSeparator}secret');
      outside.writeAsStringSync('keep');
      final (s, errors) = await reopenWith(
        id: 'aaaaaaaaaaaa',
        badId: '../../secret',
      );
      expect(await s.entryCount(), 0);
      expect(errors, [isA<NetCacheStoreCorruptedException>()]);
      await s.clear();
      expect(outside.readAsStringSync(), 'keep');
    });

    test('is dropped when its extension is not alphanumeric', () async {
      final (s, errors) = await reopenWith(
        id: 'aaaaaaaaaa',
        badId: 'aaaaaaaaaa',
        ext: 'abcd',
        badExt: '/../',
      );
      expect(await s.entryCount(), 0);
      expect(errors, [isA<NetCacheStoreCorruptedException>()]);
    });
  });

  test('the name of a Windows device is refused as an id', () async {
    final t0 = DateTime.utc(2026);
    final s = store();
    addTearDown(s.close);
    for (final id in ['CON', 'nul', 'Com1', 'lpt9']) {
      final entry = CacheEntry(
        id: id,
        key: 'https://example.com/$id',
        url: Uri.parse('https://example.com/$id'),
        statusCode: 200,
        headers: const {},
        requestTime: t0,
        responseTime: t0,
        storedAt: t0,
        lastAccessedAt: t0,
        size: 0,
      );
      final writer = await s.openWrite(entry);
      await expectLater(writer.commit(entry), throwsArgumentError, reason: id);
    }
  });

  test(
    'a writer refuses an entry with another id, and frees its file',
    () async {
      final t0 = DateTime.utc(2026);
      final s = DiskStore(dir(), maxBytes: 1 << 20, maxOpenFiles: 1);
      addTearDown(s.close);
      CacheEntry entry(String id) => CacheEntry(
        id: id,
        key: 'https://example.com/$id',
        url: Uri.parse('https://example.com/$id'),
        statusCode: 200,
        headers: const {},
        requestTime: t0,
        responseTime: t0,
        storedAt: t0,
        lastAccessedAt: t0,
        size: 1,
      );
      final writer = await s.openWrite(entry('a'));
      writer.add([1]);
      await expectLater(writer.commit(entry('b')), throwsArgumentError);
      // The only file slot is free again.
      final next = await s.openWrite(entry('c'));
      next.add([1]);
      await next.commit(entry('c')).timeout(const Duration(seconds: 5));
      expect(await s.entryCount(), 1);
    },
  );

  test('a writer frees its file once it finished writing, and takes no more '
      'bytes', () async {
    final t0 = DateTime.utc(2026);
    final s = DiskStore(dir(), maxBytes: 1 << 20, maxOpenFiles: 1);
    addTearDown(s.close);
    CacheEntry entry(String id) => CacheEntry(
      id: id,
      key: 'https://example.com/$id',
      url: Uri.parse('https://example.com/$id'),
      statusCode: 200,
      headers: const {},
      requestTime: t0,
      responseTime: t0,
      storedAt: t0,
      lastAccessedAt: t0,
      size: 1,
    );
    final first = await s.openWrite(entry('a'));
    first.add([1]);
    await finishWriting(first).timeout(const Duration(seconds: 5));
    expect(() => first.add([2]), throwsStateError);
    // The only file slot is free before the first writer commits.
    final second = await s.openWrite(entry('b'));
    second.add([2]);
    await second.commit(entry('b')).timeout(const Duration(seconds: 5));
    await first.commit(entry('a'));
    expect(await s.entryCount(), 2);
    // A writer aborted before any bytes never waits for a file.
    final held = await s.openWrite(entry('c'));
    held.add([3]);
    final unused = await s.openWrite(entry('d'));
    await unused.abort().timeout(const Duration(seconds: 5));
    await held.abort();
  });

  for (final memoryMaxBytes in [0, 8 << 20]) {
    for (final stream in [false, true]) {
      test('the list given to ${stream ? 'putStream' : 'put'} can be '
          'changed afterwards, and the stored body stays (memory front of '
          '$memoryMaxBytes bytes)', () async {
        final body = Uint8List.fromList(
          List.generate(1000, (i) => i % 251 + 1),
        );
        final cache = NetCache(
          store: store(),
          client: MockClient((request) async => http.Response('', 500)),
          memoryMaxBytes: memoryMaxBytes,
          logLevel: LogLevel.none,
        );
        addTearDown(cache.close);
        // The list of the app, which it uses again.
        final bytes = Uint8List.fromList(body);
        if (stream) {
          await cache.putStream(
            uri,
            Stream.value(bytes),
            freshFor: const Duration(hours: 1),
          );
        } else {
          await cache.put(uri, bytes, freshFor: const Duration(hours: 1));
        }
        bytes.fillRange(0, bytes.length, 0);
        // From the memory layer, when there is one.
        expect((await cache.get(uri)).bodyBytes, body);
        await cache.close();
        // From the disk.
        final again = NetCache(
          store: store(),
          client: MockClient((request) async => http.Response('', 500)),
          logLevel: LogLevel.none,
        );
        addTearDown(again.close);
        final stored = await again.get(uri, policy: CachePolicy.cacheOnly);
        expect(stored.bodyBytes, body);
      });
    }

    for (final size in [1000, 300 * 1024]) {
      test('the list of $size bytes given to a FakeResponse can be changed '
          'once the response ended, and the stored body stays (memory front '
          'of $memoryMaxBytes bytes)', () async {
        final body = Uint8List.fromList(
          List.generate(size, (i) => i % 251 + 1),
        );
        // The list of the test, which it uses again for the next version.
        final bytes = Uint8List.fromList(body);
        final network = FakeNetwork(
          fallback: (request) => FakeResponse(
            200,
            body: bytes,
            headers: {'cache-control': 'max-age=3600'},
          ),
        );
        final cache = NetCache(
          store: store(),
          client: network,
          memoryMaxBytes: memoryMaxBytes,
          logLevel: LogLevel.none,
        );
        addTearDown(cache.close);
        expect(await cache.getBytes(uri), body);
        bytes.fillRange(0, bytes.length, 0);
        expect((await cache.get(uri)).bodyBytes, body);
        await cache.close();
        // From the disk, with the digest of the body that was sent.
        final again = NetCache(
          store: store(),
          client: MockClient((request) async => http.Response('', 500)),
          logLevel: LogLevel.none,
        );
        addTearDown(again.close);
        final stored = await again.get(uri, policy: CachePolicy.cacheOnly);
        expect(stored.bodyBytes, body);
        expect((await again.entries()).single.digest, bodyDigest(body));
      });
    }

    test('the bytes of a body of one chunk that getBytes returns can be '
        'changed, and the stored body stays (memory front of '
        '$memoryMaxBytes bytes)', () async {
      final body = Uint8List.fromList(
        List.generate(100 * 1024, (i) => i % 251 + 1),
      );
      final client = MockClient.streaming(
        (request, _) async => http.StreamedResponse(
          Stream.value(Uint8List.fromList(body)),
          200,
          contentLength: body.length,
          headers: cacheable,
        ),
      );
      final cache = NetCache(
        store: store(),
        client: client,
        memoryMaxBytes: memoryMaxBytes,
        logLevel: LogLevel.none,
      );
      addTearDown(cache.close);
      final bytes = await cache.getBytes(uri);
      expect(bytes, body);
      bytes.fillRange(0, bytes.length, 0);
      await cache.close();
      final again = NetCache(
        store: store(),
        client: client,
        logLevel: LogLevel.none,
      );
      addTearDown(again.close);
      final stored = await again.get(uri, policy: CachePolicy.cacheOnly);
      expect(stored.bodyBytes, body);
    });
  }

  test('a store whose directory another process took after it was deleted '
      'clears nothing of the other store', () async {
    if (_skippedOnWindows()) return;
    final errors = <Object>[];
    final s = store(errors: errors);
    addTearDown(s.close);
    await _storeTestEntry(s, 'mine', DateTime.utc(2026));
    await s.flush();
    await dir().delete(recursive: true);
    final process = await Process.start(Platform.resolvedExecutable, [
      'run',
      'test/fixtures/peer_store.dart',
      dir().path,
    ]);
    addTearDown(process.kill);
    final replies = StreamIterator(
      process.stdout.transform(utf8.decoder).transform(const LineSplitter()),
    );
    // Not read any further once the test is over: a process whose output
    // is still read keeps this one alive when the tests are started
    // without a test runner.
    addTearDown(replies.cancel);
    Future<String> reply() async {
      expect(
        await replies.moveNext().timeout(const Duration(seconds: 60)),
        isTrue,
      );
      return replies.current;
    }

    Future<String> ask(String command) {
      process.stdin.writeln(command);
      return reply();
    }

    // `dart run` may print lines of its own first.
    while (await reply() != 'ready') {}
    expect(await ask('write peer hello'), 'written');
    // The directories are there again: the store finds nothing missing.
    await s.clear();
    expect(s.isUsingMemoryFallback, isTrue);
    expect(errors, contains(isA<NetCacheStoreLockedException>()));
    expect(await ask('read peer'), 'hello');
    process.stdin.writeln('quit');
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('a store whose directory another process took after it was deleted '
      'does not replace the index of the other store', () async {
    if (_skippedOnWindows()) return;
    final slack = DiskStore.compactionSlack;
    addTearDown(() => DiskStore.compactionSlack = slack);
    final s = store(errors: []);
    addTearDown(s.close);
    await _storeTestEntry(s, 'mine', DateTime.utc(2026));
    await s.flush();
    await dir().delete(recursive: true);
    final process = await Process.start(Platform.resolvedExecutable, [
      'run',
      'test/fixtures/peer_store.dart',
      dir().path,
    ]);
    addTearDown(process.kill);
    final replies = StreamIterator(
      process.stdout.transform(utf8.decoder).transform(const LineSplitter()),
    );
    // Not read any further once the test is over: a process whose output
    // is still read keeps this one alive when the tests are started
    // without a test runner.
    addTearDown(replies.cancel);
    Future<String> reply() async {
      expect(
        await replies.moveNext().timeout(const Duration(seconds: 60)),
        isTrue,
      );
      return replies.current;
    }

    Future<String> ask(String command) {
      process.stdin.writeln(command);
      return reply();
    }

    while (await reply() != 'ready') {}
    expect(await ask('write peer hello'), 'written');
    // Records of this store make it compact its index.
    DiskStore.compactionSlack = 0;
    for (var i = 0; i < 3; i++) {
      await s.touch('a', DateTime.utc(2026, 1, 1, 0, i));
      await s.flush();
    }
    expect(s.isUsingMemoryFallback, isTrue);
    expect(latin1.decode(await index().readAsBytes()), contains('peer'));
    expect(await ask('read peer'), 'hello');
    process.stdin.writeln('quit');
  }, timeout: const Timeout(Duration(minutes: 2)));

  for (final flushFirst in [true, false]) {
    test(
      'a store whose deleted directory another process used and left '
      '${flushFirst ? 'writes its entries when it flushes' : 'leaves the index of the other store when it only closes'}',
      () async {
        if (_skippedOnWindows()) return;
        final s = store(errors: []);
        await _storeTestEntry(s, 'one', DateTime.utc(2026));
        await s.flush();
        await dir().delete(recursive: true);
        final process = await Process.start(Platform.resolvedExecutable, [
          'run',
          'test/fixtures/peer_store.dart',
          dir().path,
        ]);
        addTearDown(process.kill);
        final replies = StreamIterator(
          process.stdout
              .transform(utf8.decoder)
              .transform(const LineSplitter()),
        );
        // Not read any further once the test is over: a process whose output
        // is still read keeps this one alive when the tests are started
        // without a test runner.
        addTearDown(replies.cancel);
        Future<String> reply() async {
          expect(
            await replies.moveNext().timeout(const Duration(seconds: 60)),
            isTrue,
          );
          return replies.current;
        }

        while (await reply() != 'ready') {}
        process.stdin.writeln('write peer hello');
        expect(await reply(), 'written');
        process.stdin.writeln('quit');
        await process.exitCode;
        // The directories are there: this write works, in a directory that is
        // no longer this store's until it locks it again.
        final entry = CacheEntry(
          id: 'b',
          key: '${url}b',
          url: Uri.parse('${url}b'),
          statusCode: 200,
          headers: const {},
          requestTime: DateTime.utc(2026),
          responseTime: DateTime.utc(2026),
          storedAt: DateTime.utc(2026),
          lastAccessedAt: DateTime.utc(2026),
          size: 3,
          digest: '0000000000000003',
        );
        final writer = await s.openWrite(entry);
        writer.add([1, 2, 3]);
        await writer.commit(entry);
        if (flushFirst) {
          // An app may be killed before it closes.
          await s.flush();
          expect(
            latin1.decode(await index().readAsBytes()),
            contains('${url}b'),
          );
        }
        await s.close();
        final again = store();
        addTearDown(again.close);
        // A flush is an operation: it locks the directory again, and
        // writes this store's index. A close restores nothing.
        final ids = [for (final e in await again.entries()) e.id];
        if (flushFirst) {
          expect(ids, contains('b'));
          expect(ids, isNot(contains('peer')));
        } else {
          expect(ids, ['peer']);
        }
      },
      timeout: const Timeout(Duration(minutes: 2)),
    );
  }

  test(
    'a clear in a directory that cannot be locked again keeps nothing',
    () async {
      if (_cannotMakeReadOnly) {
        markTestSkipped('The directory cannot be made read-only here.');
        return;
      }
      final errors = <Object>[];
      final s = store(errors: errors);
      await _storeTestEntry(s, 'secret', DateTime.utc(2026));
      await s.flush();
      expect(await dataFiles(), hasLength(1));
      // The lock file and the token go, and cannot be made again.
      await File('${dir().path}${Platform.pathSeparator}owner').delete();
      await File('${dir().path}${Platform.pathSeparator}lock').delete();
      await Process.run('chmod', ['a-w', dir().path]);
      addTearDown(() => Process.run('chmod', ['u+w', dir().path]));
      await expectLater(s.clear(), throwsA(isA<NetCacheStoreException>()));
      // The store cannot empty a directory that may be another store's:
      // it deletes its own files, and works in memory.
      expect(s.isUsingMemoryFallback, isTrue);
      expect(errors.whereType<NetCacheStoreException>(), isNotEmpty);
      expect(await s.get('a'), isNull);
      expect(await s.entries(), isEmpty);
      // The next clear has nothing to do.
      await s.clear();
      await s.close();
      expect(await dataFiles(), isEmpty);
      expect(headersDir().listSync(), isEmpty);
    },
  );

  test('a clear in a directory that cannot be locked again leaves no body '
      'for the next run', () async {
    if (_cannotMakeReadOnly) {
      markTestSkipped('The directory cannot be made read-only here.');
      return;
    }
    final s = store(errors: []);
    await _storeTestEntry(s, 'secret', DateTime.utc(2026));
    await s.flush();
    await File('${dir().path}${Platform.pathSeparator}owner').delete();
    await File('${dir().path}${Platform.pathSeparator}lock').delete();
    await Process.run('chmod', ['a-w', dir().path]);
    // Also when the test fails before it makes the directory writable.
    addTearDown(() => Process.run('chmod', ['u+w', dir().path]));
    await expectLater(s.clear(), throwsA(isA<NetCacheStoreException>()));
    // The app ends without another operation.
    await s.close();
    await Process.run('chmod', ['u+w', dir().path]);
    final again = store();
    addTearDown(again.close);
    final entry = await again.get('a');
    expect(entry == null ? null : await again.openRead(entry), isNull);
  });

  test('a store whose clear failed writes its index again at the next '
      'operation', () async {
    final s = store(errors: []);
    await _storeTestEntry(s, 'one', DateTime.utc(2026));
    await s.flush();
    // The empty index of the clear cannot be put in place.
    DiskStore.debugBeforeFileOperation = (operation, path) async {
      if (operation == 'rename' && path.contains('index.')) {
        throw FileSystemException('In use', path);
      }
    };
    await expectLater(s.clear(), throwsA(isA<FileSystemException>()));
    DiskStore.debugBeforeFileOperation = null;
    await _storeTestEntry(s, 'two', DateTime.utc(2026, 2));
    await s.flush();
    await s.close();
    final again = store();
    addTearDown(again.close);
    final read = await again.openRead((await again.get('a'))!);
    expect(await read!.body.expand((c) => c).toList(), utf8.encode('two'));
  });

  test('a store leaves the directory to a store in another isolate of the '
      'process, as before', () async {
    final s = store(errors: []);
    addTearDown(s.close);
    await _storeTestEntry(s, 'one', DateTime.utc(2026));
    await s.flush();
    final recordsBefore = (await records()).length;
    // The file lock does not exclude a store in another isolate, which
    // writes its token.
    final owner = File('${dir().path}${Platform.pathSeparator}owner');
    final other = '$pid-1-2';
    await owner.writeAsString(other);
    await _storeTestEntry(s, 'two', DateTime.utc(2026, 2));
    await s.flush();
    // Not taken back, and the index not written again from this store's
    // entries: its records are added to it.
    expect(await owner.readAsString(), other);
    expect((await records()).length, greaterThan(recordsBefore));
    expect(s.isUsingMemoryFallback, isFalse);
  });

  test('a store that failed to write its token does not take the directory '
      'of another process later', () async {
    if (_skippedOnWindows()) return;
    final s = store(errors: []);
    addTearDown(s.close);
    await _storeTestEntry(s, 'one', DateTime.utc(2026));
    await s.flush();
    // The token is gone and cannot be written again: its name is a link
    // into a directory that does not exist.
    final owner = '${dir().path}${Platform.pathSeparator}owner';
    await File(owner).delete();
    await Link(owner).create(
      '${dir().path}${Platform.pathSeparator}none${Platform.pathSeparator}owner',
    );
    await s.flush();
    // It left the directory at once, before any other process came (and
    // not only because the other process holds the lock later).
    expect(s.isUsingMemoryFallback, isTrue);
    await dir().delete(recursive: true);
    final process = await Process.start(Platform.resolvedExecutable, [
      'run',
      'test/fixtures/peer_store.dart',
      dir().path,
    ]);
    addTearDown(process.kill);
    final replies = StreamIterator(
      process.stdout.transform(utf8.decoder).transform(const LineSplitter()),
    );
    // Not read any further once the test is over: a process whose output
    // is still read keeps this one alive when the tests are started
    // without a test runner.
    addTearDown(replies.cancel);
    Future<String> reply() async {
      expect(
        await replies.moveNext().timeout(const Duration(seconds: 60)),
        isTrue,
      );
      return replies.current;
    }

    while (await reply() != 'ready') {}
    process.stdin.writeln('write peer hello');
    expect(await reply(), 'written');
    await s.flush();
    await s.clear().catchError((Object _) {});
    expect(s.isUsingMemoryFallback, isTrue);
    process.stdin.writeln('read peer');
    expect(await reply(), 'hello');
    process.stdin.writeln('quit');
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('a store that cannot write its owner file when it locks the directory '
      'again works in memory', () async {
    if (_skippedOnWindows()) return;
    final errors = <Object>[];
    final s = store(errors: errors);
    addTearDown(s.close);
    await _storeTestEntry(s, 'one', DateTime.utc(2026));
    await s.flush();
    // The token is gone and cannot be written again: its name is a link
    // into a directory that does not exist.
    final owner = '${dir().path}${Platform.pathSeparator}owner';
    await File(owner).delete();
    await Link(owner).create(
      '${dir().path}${Platform.pathSeparator}none${Platform.pathSeparator}owner',
    );
    // The flush finds no token, and locks the directory again: without a
    // token, the store leaves the directory.
    await s.flush();
    expect(s.isUsingMemoryFallback, isTrue);
    expect(errors.whereType<NetCacheStoreException>(), hasLength(1));
    // It does not try again at each operation.
    await _storeTestEntry(s, 'two', DateTime.utc(2026, 2));
    await s.flush();
    expect(errors, hasLength(1));
    final read = await s.openRead((await s.get('a'))!);
    expect(await read!.body.expand((c) => c).toList(), utf8.encode('two'));
  });

  test('a store that cannot read its owner file for a moment writes '
      'nothing to its index, and goes on once it can', () async {
    if (_skippedOnWindows()) return;
    final errors = <Object>[];
    final logs = <String>[];
    final s = DiskStore(
      dir(),
      maxBytes: 1 << 20,
      onError: (error, _) => errors.add(error),
      onLog: (record) => logs.add(record.message),
    );
    addTearDown(s.close);
    // Stops the deletion of the files that no entry names, which the
    // store starts when it opens, so that it deletes none of the files of
    // another store below (a slow machine may still be listing then).
    await s.clear();
    await _storeTestEntry(s, 'one', DateTime.utc(2026));
    await s.flush();
    // The file is there and cannot be read: a directory has its name. A
    // file of another store, as if it had taken the directory meanwhile.
    final owner = '${dir().path}${Platform.pathSeparator}owner';
    final token = await File(owner).readAsString();
    await File(owner).delete();
    await Directory(owner).create();
    final other = File(
      '${dir().path}${Platform.pathSeparator}data${Platform.pathSeparator}other-1',
    );
    await other.writeAsString('of another store');
    final indexBefore = await index().readAsBytes();
    final dataBefore = await dataFiles();
    await s.touch('a', DateTime.utc(2026, 1, 2));
    await expectLater(s.flush(), throwsA(isA<FileSystemException>()));
    await expectLater(s.clear(), throwsA(isA<FileSystemException>()));
    // Whose the directory is cannot be told: nothing is written or
    // deleted there, and the store does not leave it.
    expect(s.isUsingMemoryFallback, isFalse);
    expect(await index().readAsBytes(), indexBefore);
    expect(await dataFiles(), dataBefore);
    expect(await other.readAsString(), 'of another store');
    expect(await s.entryCount(), 1);
    expect(logs, contains(contains('could not be checked')));
    // Readable again: the next flush writes what waited.
    await Directory(owner).delete();
    await File(owner).writeAsString(token);
    await other.delete();
    await _storeTestEntry(s, 'two', DateTime.utc(2026, 2));
    await s.flush();
    expect(await index().readAsBytes(), isNot(indexBefore));
    await s.close();
    final again = store();
    addTearDown(again.close);
    final read = await again.openRead((await again.get('a'))!);
    expect(await read!.body.expand((c) => c).toList(), utf8.encode('two'));
    // And a clear works.
    await again.clear();
    expect(await again.entryCount(), 0);
  });

  test('a store that cannot read its owner file deletes the files of a '
      'version that it replaced, by their names, and no other file', () async {
    if (_skippedOnWindows()) return;
    final errors = <Object>[];
    final s = DiskStore(
      dir(),
      maxBytes: 1 << 20,
      flushDelay: const Duration(hours: 1),
      onError: (error, _) => errors.add(error),
      logLevel: LogLevel.none,
    );
    addTearDown(s.close);
    // The store deletes, in the background from its opening, the files
    // that no entry names, and a clear stops that: stopped here, so that
    // it deletes none of the files of the other store below (a slow
    // machine may still be listing the directories then).
    await s.clear();
    await _storeTestEntry(s, 'one', DateTime.utc(2026));
    await s.flush();
    final versionBefore = (await dataFiles()).single;
    // Stored again: the files of the version before wait for the index.
    await _storeTestEntry(s, 'two', DateTime.utc(2026, 2));
    final versionNow = (await dataFiles()).singleWhere(
      (name) => name != versionBefore,
    );
    final owner = '${dir().path}${Platform.pathSeparator}owner';
    await File(owner).delete();
    await Directory(owner).create();
    // Files of another store, as if it had taken the directory meanwhile:
    // of another entry, and of the same entry, with a version of its own.
    final sep = Platform.pathSeparator;
    final others = [
      File('${data().path}${sep}other-1'),
      File('${data().path}${sep}a-zz9'),
      File('${headersDir().path}${sep}other-1'),
      File('${headersDir().path}${sep}a-zz9'),
    ];
    for (final other in others) {
      await other.writeAsString('of another store');
    }
    final indexBefore = await index().readAsBytes();
    await expectLater(s.flush(), throwsA(isA<FileSystemException>()));
    // The index is not written, and the store does not leave the
    // directory.
    expect(s.isUsingMemoryFallback, isFalse);
    expect(await index().readAsBytes(), indexBefore);
    // Its own files of the version before are gone when the flush has
    // failed; the version of now and the files of the other store stay.
    expect(
      await dataFiles(),
      unorderedEquals([versionNow, 'other-1', 'a-zz9']),
    );
    expect([
      await for (final f in headersDir().list()) f.uri.pathSegments.last,
    ], unorderedEquals([versionNow, 'other-1', 'a-zz9']));
    for (final other in others) {
      expect(await other.readAsString(), 'of another store');
    }
    expect(await s.entryCount(), 1);
  });

  // A listing pins the index, so that it is not compacted meanwhile. A
  // clear that fails before it empties anything leaves the pin to the
  // listing, which gives it back: the index is compacted again afterwards.
  // (The tests with a clear that empties the store check what a listing
  // returns then, and that the index is still compacted afterwards: they
  // say nothing about the pin, which the listing gives back before the
  // index is emptied. The tests with a compaction of the index file,
  // below, hold a pin across the emptying.)
  for (final (fails, byIds) in [
    (true, false),
    (true, true),
    (false, false),
    (false, true),
  ]) {
    test('a clear that ${fails ? 'fails because the owner file cannot be '
                  'read' : 'empties the store'}, while the '
        '${byIds ? 'ids of the entries are found' : 'entries are listed'}, '
        'does not stop the index from being compacted in memory', () async {
      // Not on Windows: with a clear that fails, the test does not apply
      // there; with one that empties the store, time.
      if (_skippedOnWindows()) return;
      DiskStore.debugSetIndexLayout(
        segmentBytes: 16 * 1024,
        compactionThreshold: 16 * 1024,
      );
      addTearDown(DiskStore.debugSetIndexLayout);
      final s = DiskStore(
        dir(),
        maxBytes: 1 << 30,
        flushDelay: const Duration(hours: 1),
        logLevel: LogLevel.none,
        onError: (_, _) {},
      );
      addTearDown(s.close);
      final t0 = DateTime.utc(2026);
      CacheEntry entry(int i) {
        final key = 'https://example.com/$i';
        return CacheEntry(
          id: 'id$i',
          key: key,
          url: Uri.parse(key),
          statusCode: 200,
          headers: const {'etag': '"e"'},
          requestTime: t0,
          responseTime: t0,
          storedAt: t0,
          lastAccessedAt: t0,
          size: 1,
        );
      }

      Future<void> put(int count) async {
        const batch = 32;
        for (var first = 0; first < count; first += batch) {
          await Future.wait([
            for (var i = first; i < first + batch && i < count; i++)
              () async {
                final writer = await s.openWrite(entry(i));
                writer.add([1]);
                await writer.commit(entry(i));
              }(),
          ]);
        }
      }

      const count = 3000;
      await put(count);
      await s.flush();
      final owner = '${dir().path}${Platform.pathSeparator}owner';
      final token = File(owner).readAsStringSync();
      Object? clearError;
      var cleared = false;
      final clearEnded = Completer<void>();
      // Between two slices of the listing.
      Timer.run(() {
        if (fails) {
          // The clear finds the owner file unreadable.
          File(owner).deleteSync();
          Directory(owner).createSync();
        }
        unawaited(
          s
              .clear()
              .then<void>(
                (_) => cleared = true,
                onError: (Object error) {
                  clearError = error;
                  Directory(owner).deleteSync();
                  File(owner).writeAsStringSync(token);
                },
              )
              .whenComplete(clearEnded.complete),
        );
      });
      final listed = byIds
          ? (await s.findIds((_) => true)).length
          : (await s.entries()).length;
      // (A search for ids does not wait for the clear, as a listing of
      // the entries does.)
      await clearEnded.future.timeout(const Duration(seconds: 60));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      // Nothing pins the index any more (once a compaction of the index
      // file that the flush started is over): the listing gave its pin
      // back when the clear failed, and did not give it back a second
      // time when the clear emptied the index.
      final settling = Stopwatch()..start();
      while (s.debugIndexPins != 0 &&
          settling.elapsed < const Duration(seconds: 5)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(s.debugIndexPins, 0);
      if (fails) {
        expect(clearError, isA<FileSystemException>());
        // Nothing was cleared, and the listing went on to its end: the
        // clear that failed did not cut it short.
        expect(listed, count);
        expect(await s.entryCount(), count);
      } else {
        expect(cleared, isTrue);
        // Listed again once the clear was done. (A search for ids ends
        // with those it found before the index was emptied, whose entries
        // are gone.)
        if (byIds) {
          expect(listed, lessThanOrEqualTo(count));
          expect(await s.entryCount(), 0);
        } else {
          expect(listed, 0);
        }
        await put(count);
        await s.flush();
      }
      final before = await s.indexMemoryBytes();
      // Every entry is stored again, several times: the records of the
      // versions before are garbage, which a compaction in memory drops.
      for (var round = 0; round < 3; round++) {
        await put(count);
        await s.flush();
      }
      expect(await s.indexMemoryBytes(), lessThan(2 * before));
    }, timeout: const Timeout(Duration(minutes: 3)));
  }

  for (final fails in [true, false]) {
    final what = fails
        ? 'removes every entry that matches when a clear fails meanwhile '
              'because the owner file cannot be read'
        : 'ends, and leaves the store empty, when a clear empties the store '
              'meanwhile';
    test('removeWhere $what', () async {
      if (fails && _skippedOnWindows()) return;
      final errors = <Object>[];
      final s = DiskStore(
        dir(),
        maxBytes: 1 << 30,
        flushDelay: const Duration(hours: 1),
        logLevel: LogLevel.none,
        onError: (error, _) => errors.add(error),
      );
      final cache = NetCache(
        store: s,
        memoryMaxBytes: 0,
        logLevel: LogLevel.none,
        onError: (error, _) => errors.add(error),
      );
      addTearDown(cache.close);
      const count = 3000;
      await _putSmallEntries(s, count);
      await s.flush();
      expect(await cache.count(), count);
      final owner = '${dir().path}${Platform.pathSeparator}owner';
      final token = File(owner).readAsStringSync();
      Object? clearError;
      var cleared = false;
      final clearEnded = Completer<void>();
      // Between two slices of the search for the ids.
      Timer.run(() {
        if (fails) {
          File(owner).deleteSync();
          Directory(owner).createSync();
        }
        unawaited(
          cache
              .clear()
              .then<void>(
                (_) => cleared = true,
                onError: (Object error) {
                  clearError = error;
                  Directory(owner).deleteSync();
                  File(owner).writeAsStringSync(token);
                },
              )
              .whenComplete(clearEnded.complete),
        );
      });
      final removed = await cache.removeWhere((_) => true);
      // (A clear that fails ends after it removed what it still can: see
      // NetCache.clear.)
      await clearEnded.future.timeout(const Duration(seconds: 60));
      if (fails) {
        expect(
          clearError,
          isNotNull,
          reason: 'the clear did not fail meanwhile',
        );
        // Every entry, and not only those found before the clear.
        expect(removed, count);
      } else {
        // Those that it removed before the clear did.
        expect(removed, lessThanOrEqualTo(count));
        await cache.flush();
        expect(cleared, isTrue);
        expect(errors, isEmpty);
      }
      expect(await cache.count(), 0);
      expect(await s.entryCount(), 0);
    }, timeout: const Timeout(Duration(minutes: 2)));
  }

  // The sweep of the files that no entry names, when a store with a cipher
  // opens, pins the index too.
  test('a clear that fails because the owner file cannot be read during the '
      'sweep of a store with a cipher leaves the index unpinned', () async {
    if (_skippedOnWindows()) return;
    DiskStore open() => DiskStore(
      dir(),
      maxBytes: 1 << 30,
      flushDelay: const Duration(hours: 1),
      cipher: InsecureTestCipher(),
      logLevel: LogLevel.none,
      onError: (_, _) {},
    );
    const count = 6000;
    final first = open();
    await _putSmallEntries(first, count);
    await first.close();
    final s = open();
    addTearDown(s.close);
    expect(await s.entryCount(), count);
    final watch = Stopwatch()..start();
    while (s.debugIndexPins == 0 && watch.elapsedMilliseconds < 5000) {
      await Future<void>.delayed(Duration.zero);
    }
    expect(s.debugIndexPins, 1, reason: 'the sweep was not caught');
    final owner = '${dir().path}${Platform.pathSeparator}owner';
    final token = File(owner).readAsStringSync();
    File(owner).deleteSync();
    Directory(owner).createSync();
    try {
      await expectLater(s.clear(), throwsA(isA<FileSystemException>()));
    } finally {
      Directory(owner).deleteSync();
      File(owner).writeAsStringSync(token);
    }
    // The sweep stops at its next slice, and gives its pin back.
    final settling = Stopwatch()..start();
    while (s.debugIndexPins != 0 &&
        settling.elapsed < const Duration(seconds: 5)) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(s.debugIndexPins, 0);
    expect(await s.entryCount(), count);
  }, timeout: const Timeout(Duration(minutes: 2)));

  for (final fails in [false, true]) {
    test('a clear that ${fails ? 'fails because the owner file cannot be '
                  'read' : 'empties the store'} while the index file is '
        'compacted leaves the index unpinned, and not with one pin too '
        '${fails ? 'many' : 'few'}', () async {
      if (fails && _skippedOnWindows()) return;
      final slack = DiskStore.compactionSlack;
      DiskStore.compactionSlack = 0;
      addTearDown(() => DiskStore.compactionSlack = slack);
      final s = DiskStore(
        dir(),
        maxBytes: 1 << 30,
        flushDelay: const Duration(hours: 1),
        logLevel: LogLevel.none,
        onError: (_, _) {},
      );
      addTearDown(s.close);
      final t0 = DateTime.utc(2026);
      Future<void> putAll(int value) async {
        for (var i = 0; i < 600; i++) {
          final key = 'https://example.com/$i';
          final entry = CacheEntry(
            id: 'id$i',
            key: key,
            url: Uri.parse(key),
            statusCode: 200,
            headers: const {'etag': '"e"'},
            requestTime: t0,
            responseTime: t0,
            storedAt: t0,
            lastAccessedAt: t0,
            size: 1,
          );
          final writer = await s.openWrite(entry);
          writer.add([value]);
          await writer.commit(entry);
        }
      }

      await putAll(1);
      await s.flush();
      // Replacing every entry makes the next flush compact the index file,
      // in steps: it is held between two of them, with its pin.
      await putAll(2);
      final reached = Completer<void>();
      final held = Completer<void>();
      DiskStore.debugBetweenCompactionSteps = () async {
        DiskStore.debugBetweenCompactionSteps = null;
        reached.complete();
        await held.future;
      };
      addTearDown(() => DiskStore.debugBetweenCompactionSteps = null);
      final flushed = s.flush();
      try {
        await reached.future.timeout(const Duration(seconds: 10));
        expect(s.debugIndexPins, 1);
        if (fails) {
          // The clear finds the owner file unreadable, and empties nothing:
          // the pin stays.
          final owner = '${dir().path}${Platform.pathSeparator}owner';
          final token = File(owner).readAsStringSync();
          File(owner).deleteSync();
          Directory(owner).createSync();
          try {
            await expectLater(
              s.clear().timeout(const Duration(seconds: 10)),
              throwsA(isA<FileSystemException>()),
            );
          } finally {
            Directory(owner).deleteSync();
            File(owner).writeAsStringSync(token);
          }
          expect(s.debugIndexPins, 1);
        } else {
          // The clear empties the index, which drops the pin.
          await s.clear().timeout(const Duration(seconds: 10));
          expect(s.debugIndexPins, 0);
        }
      } finally {
        held.complete();
      }
      // The compaction stops: it gives its pin back, and not a second time
      // when the clear dropped it.
      await flushed.timeout(const Duration(seconds: 10));
      expect(s.debugIndexPins, 0);
      expect(await s.entryCount(), fails ? 600 : 0);
    });
  }

  test('a store whose directories went, and that cannot read its owner '
      'file, does not take the directory as its own again, and does not '
      'leave it: it goes on once it can read the file', () async {
    if (_skippedOnWindows()) return;
    final errors = <Object>[];
    final s = DiskStore(
      dir(),
      maxBytes: 1 << 20,
      onError: (error, _) => errors.add(error),
      logLevel: LogLevel.none,
    );
    addTearDown(s.close);
    await _storeTestEntry(s, 'one', DateTime.utc(2026));
    await s.flush();
    final sep = Platform.pathSeparator;
    // Some of its directories go: the next write fails, and the store
    // notes that it has to restore them.
    await Directory('${dir().path}${sep}tmp').delete(recursive: true);
    await expectLater(
      _storeTestEntry(s, 'two', DateTime.utc(2026, 2)),
      throwsA(isA<NetCacheStoreException>()),
    );
    // The owner file is there and cannot be read: a directory has its
    // name.
    final owner = '${dir().path}${sep}owner';
    final token = await File(owner).readAsString();
    await File(owner).delete();
    await Directory(owner).create();
    // Whose the directory is cannot be told: the store makes its
    // directories again, reports the error, does not take the directory
    // as its own again (it would write its owner file), and does not
    // leave it either.
    errors.clear();
    await _storeTestEntry(
      s,
      'three',
      DateTime.utc(2026, 3),
    ).then<void>((_) {}, onError: (Object _) {});
    expect(errors, contains(isA<FileSystemException>()));
    expect(s.isUsingMemoryFallback, isFalse);
    expect(Directory(owner).existsSync(), isTrue);
    // Readable again: the store restores its directories and stores.
    await Directory(owner).delete();
    await File(owner).writeAsString(token);
    await _storeTestEntry(s, 'four', DateTime.utc(2026, 4));
    expect(s.isUsingMemoryFallback, isFalse);
    await s.flush();
    await s.close();
    final again = store();
    addTearDown(again.close);
    final read = await again.openRead((await again.get('a'))!);
    expect(await read!.body.expand((c) => c).toList(), utf8.encode('four'));
  });

  test('a delete that fails is logged: as a warning, or at the debug level '
      'when the file was gone already', () async {
    final logs = <(LogLevel, String)>[];
    final s = DiskStore(
      dir(),
      maxBytes: 1 << 20,
      logLevel: LogLevel.debug,
      onLog: (record) => logs.add((record.level, record.message)),
    );
    addTearDown(s.close);
    final t0 = DateTime.utc(2026);
    await _storeTestEntry(s, 'one', t0);
    await s.flush();
    // The body file goes before the store deletes it; the delete of the
    // headers file is refused.
    final body = File(
      '${data().path}${Platform.pathSeparator}${(await dataFiles()).single}',
    );
    await body.delete();
    DiskStore.debugBeforeFileOperation = (operation, path) async {
      if (operation == 'delete' && path.contains('headers')) {
        throw FileSystemException('Operation not permitted', path);
      }
    };
    addTearDown(() => DiskStore.debugBeforeFileOperation = null);
    await s.remove('a');
    await s.flush();
    DiskStore.debugBeforeFileOperation = null;
    expect(
      logs,
      contains((
        LogLevel.debug,
        'A cache file to delete was gone already: ${body.path}',
      )),
    );
    expect(
      logs.where(
        (log) =>
            log.$1 == LogLevel.warning &&
            log.$2.startsWith('A cache file could not be deleted: ') &&
            log.$2.contains('headers'),
      ),
      hasLength(1),
      reason: 'logged once, although it is tried again: $logs',
    );
  });

  test('a delete that the store waits for and that fails is logged as a '
      'warning too', () async {
    // The file of a new index that an earlier run left: deleted when the
    // store opens.
    await dir().create(recursive: true);
    final left = File('${dir().path}${Platform.pathSeparator}index.tmp')
      ..writeAsStringSync('left');
    DiskStore.debugBeforeFileOperation = (operation, path) async {
      if (operation == 'delete' && path.endsWith('index.tmp')) {
        throw FileSystemException('Operation not permitted', path);
      }
    };
    addTearDown(() => DiskStore.debugBeforeFileOperation = null);
    final logs = <(LogLevel, String)>[];
    final s = DiskStore(
      dir(),
      maxBytes: 1 << 20,
      logLevel: LogLevel.debug,
      onLog: (record) => logs.add((record.level, record.message)),
    );
    addTearDown(s.close);
    expect(await s.entryCount(), 0);
    DiskStore.debugBeforeFileOperation = null;
    expect(left.existsSync(), isTrue);
    expect(
      logs.where(
        (log) =>
            log.$1 == LogLevel.warning &&
            log.$2.startsWith('A cache file could not be deleted: ') &&
            log.$2.endsWith('index.tmp'),
      ),
      hasLength(1),
      reason: '$logs',
    );
  });

  test('a store whose directory was deleted does not make it again when it '
      'closes', () async {
    if (_skippedOnWindows()) return;
    final s = store(errors: []);
    await _storeTestEntry(s, 'one', DateTime.utc(2026));
    await s.flush();
    await dir().delete(recursive: true);
    // A change waits to be written.
    await s.touch('a', DateTime.utc(2026, 1, 2));
    await s.close();
    expect(dir().existsSync(), isFalse);
  });

  test('an operation that comes right after close() of a store that never '
      'opened fails as closed, and leaves the directory free', () async {
    final s = store();
    final closing = s.close();
    await expectLater(s.get('x'), throwsStateError);
    await closing;
    final next = store();
    expect(await next.totalBytes(), 0);
    await next.close();
  });

  test('a clear called as the store closes ends before the close', () async {
    final s = store();
    await _storeTestEntry(s, 'one', DateTime.utc(2026));
    await s.flush();
    final events = <String>[];
    DiskStore.debugBeforeFileOperation = (operation, path) async {
      events.add(operation);
    };
    final closing = s.close().then((_) => events.add('closed'));
    final clearing = s.clear().then(
      (_) => events.add('cleared'),
      onError: (Object _) => events.add('refused'),
    );
    await Future.wait([closing, clearing]);
    // Nothing touches the directory once the store closed.
    expect(events.last, anyOf('closed', 'refused'), reason: '$events');
    final again = store();
    addTearDown(again.close);
    expect(await again.entries(), isEmpty, reason: '$events');
  });

  test('a clear that waits for the directory when the store closes does '
      'not report an entry cleared that stays', () async {
    if (_skippedOnWindows()) return;
    final s = store(errors: []);
    await _storeTestEntry(s, 'one', DateTime.utc(2026));
    await s.flush();
    // The clear restores the directory first (it writes the index again),
    // and the store closes meanwhile.
    await File('${dir().path}${Platform.pathSeparator}owner').delete();
    Future<void>? closing;
    DiskStore.debugBeforeFileOperation = (operation, path) async {
      if (operation == 'rename' && path.contains('index.')) {
        DiskStore.debugBeforeFileOperation = null;
        closing = s.close();
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    };
    final cleared = await s.clear().then(
      (_) => true,
      onError: (Object _) => false,
    );
    expect(closing, isNotNull);
    await closing;
    final again = store();
    addTearDown(again.close);
    expect(await again.entries(), cleared ? isEmpty : hasLength(1));
  });

  group('when the app ends before the next flush', () {
    final t0 = DateTime.utc(2026);

    // A store that writes its index only when asked.
    DiskStore lazy({bool encrypted = false}) => DiskStore(
      dir(),
      maxBytes: 1 << 20,
      flushDelay: const Duration(hours: 1),
      cipher: encrypted ? InsecureTestCipher() : null,
    );

    /// A copy of the directory of the store as it is on disk now: what an
    /// app that is killed leaves.
    Future<Directory> killedNow() async {
      final copy = dir('killed${counter++}');
      await for (final item in dir().list(recursive: true)) {
        if (item is! File || _isLockFile(item)) continue;
        final target = File(
          '${copy.path}${item.path.substring(dir().path.length)}',
        );
        await target.parent.create(recursive: true);
        try {
          await item.copy(target.path);
        } on PathNotFoundException {
          // A temporary file that went meanwhile.
        }
      }
      return copy;
    }

    /// The same, taken at once: no code of the app runs while the files are
    /// copied, as when the app is killed in this very moment.
    Directory killedAtOnce() {
      final copy = dir('killed${counter++}');
      final copied = <String>{};
      var gone = true;
      while (gone) {
        gone = false;
        for (final item in dir().listSync(recursive: true).whereType<File>()) {
          final name = item.path.substring(dir().path.length);
          if (_isLockFile(item) || copied.contains(name)) continue;
          final target = File('${copy.path}$name');
          target.parent.createSync(recursive: true);
          try {
            item.copySync(target.path);
            copied.add(name);
          } on PathNotFoundException {
            // A delete or a rename that the store started before ended
            // meanwhile: the file is gone, or has its new name, which the
            // next listing finds.
            gone = true;
          }
        }
      }
      return copy;
    }

    /// Lets the deletes that a removal queued run, without a flush: until
    /// no headers file is left (a body file that is being read stays).
    Future<void> deleted() async {
      final headers = Directory(
        '${dir().path}${Platform.pathSeparator}headers',
      );
      final watch = Stopwatch()..start();
      while (headers.existsSync() &&
          headers.listSync().isNotEmpty &&
          watch.elapsed < const Duration(seconds: 10)) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
    }

    Future<String?> bodyOf(DiskStore s) async {
      final entry = await s.get('a');
      final read = entry == null ? null : await s.openRead(entry);
      return read == null ? null : utf8.decodeStream(read.body);
    }

    for (final encrypted in [false, true]) {
      test('an entry stored again and then removed does not come back as it '
          'was before${encrypted ? ' (encrypted store)' : ''}', () async {
        final s = lazy(encrypted: encrypted);
        addTearDown(s.close);
        await _storeTestEntry(s, 'one', t0);
        await s.flush();
        await _storeTestEntry(s, 'two', t0.add(const Duration(minutes: 1)));
        // Stored again once more: every version before goes with it.
        await _storeTestEntry(s, 'three', t0.add(const Duration(minutes: 2)));
        await s.remove('a');
        await deleted();
        expect(await dataFiles(), isEmpty);
        final next = DiskStore(
          await killedNow(),
          maxBytes: 1 << 20,
          cipher: encrypted ? InsecureTestCipher() : null,
        );
        addTearDown(next.close);
        expect(await bodyOf(next), isNull);
      });
    }

    test(
      'nor when the version before is still read: the read goes on',
      () async {
        final s = lazy();
        addTearDown(s.close);
        final first = 'one' * 100000;
        await _storeTestEntry(s, first, t0);
        await s.flush();
        final read = await s.openRead((await s.get('a'))!);
        final chunks = <List<int>>[];
        final done = Completer<void>();
        final subscription = read!.body.listen(
          chunks.add,
          onDone: done.complete,
        )..pause();
        addTearDown(subscription.cancel);
        await _storeTestEntry(s, 'two', t0.add(const Duration(minutes: 1)));
        await s.remove('a');
        await deleted();
        final next = DiskStore(await killedNow(), maxBytes: 1 << 20);
        addTearDown(next.close);
        expect(await bodyOf(next), isNull);
        // The read of the version before ends whole.
        subscription.resume();
        await done.future;
        expect(utf8.decode(chunks.expand((c) => c).toList()), first);
        await s.flush();
        expect(await dataFiles(), isEmpty);
      },
    );

    for (final replacedBy in ['the same user', 'a request of anyone']) {
      test('clearAuthorized leaves nothing of the user for the next start, '
          'also of a response that $replacedBy replaced', () async {
        var version = 0;
        final client = MockClient(
          (request) async => http.Response(
            'version ${++version}',
            200,
            headers: {'cache-control': 'max-age=3600'},
          ),
        );
        final cache = NetCache(
          store: lazy(),
          client: client,
          logLevel: LogLevel.none,
        );
        addTearDown(cache.close);
        const user = {'authorization': 'Bearer one'};
        await cache.getBytes(uri, headers: user);
        await cache.flush();
        // Stored again, and not written to the index yet.
        final storedAgain = cache.updates.firstWhere(
          (change) => change.type == CacheChangeType.updated,
        );
        await cache.getBytes(
          uri,
          headers: replacedBy == 'the same user' ? user : null,
          policy: CachePolicy.reload,
        );
        await storedAgain;
        await cache.clearAuthorized();
        final next = NetCache(
          store: DiskStore(await killedNow(), maxBytes: 1 << 20),
          client: MockClient((request) async => http.Response('', 500)),
          logLevel: LogLevel.none,
        );
        addTearDown(next.close);
        final response = await next.get(
          uri,
          headers: {'authorization': 'Bearer two'},
          policy: CachePolicy.cacheOnly,
        );
        // Not the response of the user who signed out.
        expect(response.body, isNot('version 1'));
        if (replacedBy == 'the same user') expect(response.statusCode, 504);
      });
    }

    for (final method in ['clearAuthorized', 'clear']) {
      test('$method leaves no temporary file of the body of an authorized '
          'request that is being downloaded', () async {
        // Two chunks of a body with a length: the first is on disk when
        // the user signs out.
        final source = StreamController<List<int>>();
        addTearDown(source.close);
        final client = MockClient.streaming(
          (request, _) async => http.StreamedResponse(
            source.stream,
            200,
            contentLength: 200000,
            headers: {
              'cache-control': 'max-age=3600',
              'etag': '"v1"',
              'accept-ranges': 'bytes',
            },
            request: request,
          ),
        );
        final cache = NetCache(
          store: lazy(),
          client: client,
          memoryMaxBytes: 0,
          logLevel: LogLevel.none,
        );
        addTearDown(cache.close);
        List<File> files(String name) {
          final directory = Directory(
            '${dir().path}${Platform.pathSeparator}$name',
          );
          return directory.existsSync()
              ? directory.listSync(recursive: true).whereType<File>().toList()
              : const [];
        }

        final response = await cache.send(
          http.Request('GET', uri)..headers['authorization'] = 'Bearer one',
        );
        final body = response.stream.toBytes();
        source.add(Uint8List(100000));
        final watch = Stopwatch()..start();
        // The sink may write the chunk in parts.
        while ((files('tmp').isEmpty ||
                files('tmp').single.lengthSync() < 100000) &&
            watch.elapsed < const Duration(seconds: 5)) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        expect(files('tmp').single.lengthSync(), 100000);

        if (method == 'clear') {
          await cache.clear();
        } else {
          await cache.clearAuthorized();
        }
        // With no chunk since, and for an app that ends now.
        final killed = killedAtOnce();
        expect(
          killed
              .listSync(recursive: true)
              .whereType<File>()
              .where((f) => f.lengthSync() >= 100000),
          isEmpty,
        );
        expect(files('tmp'), isEmpty);

        // The reader gets the rest, and nothing more is written: no body,
        // and no part of it to continue later.
        source.add(Uint8List(100000));
        await source.close();
        expect(await body, hasLength(200000));
        await cache.flush();
        expect(files('tmp'), isEmpty);
        expect(files('partial'), isEmpty);
        expect(await dataFiles(), isEmpty);
        expect(await cache.count(), 0);
      });
    }

    /// The files of the store that hold something of a response: all but
    /// the lock, the owner and the index.
    /// Waits until the temporary file of the one download has [bytes] or
    /// more.
    Future<void> untilWritten(int bytes) async {
      bool written() => dir()
          .listSync(recursive: true)
          .whereType<File>()
          .any((f) => f.path.endsWith('.part') && f.lengthSync() >= bytes);
      final watch = Stopwatch()..start();
      while (!written() && watch.elapsed < const Duration(seconds: 20)) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(written(), isTrue, reason: 'the body was written');
    }

    List<String> responseFiles([Directory? of]) {
      final root = of ?? dir();
      return [
        for (final f in root.listSync(recursive: true).whereType<File>())
          if (!{'lock', 'owner'}.contains(f.uri.pathSegments.last) &&
              !f.uri.pathSegments.last.startsWith('index'))
            '${f.path.substring(root.path.length)} (${f.lengthSync()} B)',
      ];
    }

    for (final delay in [0, 1, 4, 16]) {
      test('clearAuthorizedKeys $delay ms after an authorized body of 8 MB '
          'was read leaves no file of it, and returns its key', () async {
        final body = Uint8List(8 << 20);
        final client = MockClient.streaming(
          (request, _) async => http.StreamedResponse(
            Stream.fromIterable([
              for (var i = 0; i < body.length; i += 64 << 10)
                Uint8List.sublistView(body, i, i + (64 << 10)),
            ]),
            200,
            contentLength: body.length,
            headers: {'cache-control': 'max-age=3600'},
            request: request,
          ),
        );
        final cache = NetCache(
          store: DiskStore(
            dir(),
            maxBytes: 256 << 20,
            flushDelay: const Duration(hours: 1),
          ),
          client: client,
          memoryMaxBytes: 0,
          logLevel: LogLevel.none,
        );
        addTearDown(cache.close);
        final response = await cache.send(
          http.Request('GET', uri)..headers['authorization'] = 'Bearer one',
        );
        await response.stream.drain<void>();
        // The body is written, made ready and committed meanwhile.
        final watch = Stopwatch()..start();
        while (watch.elapsedMilliseconds < delay) {
          await Future<void>.delayed(Duration.zero);
        }
        final keys = await cache.clearAuthorizedKeys();
        // For an app that ends now.
        expect(responseFiles(killedAtOnce()), isEmpty);
        expect(keys, ['$uri']);
        await cache.flush();
        expect(responseFiles(), isEmpty);
        expect(await cache.count(), 0);
      });
    }

    for (final ending in [
      'its reader read it',
      'its reader left',
      'the cache is closed, when its reader never starts to read',
      'the store is opened again',
    ]) {
      test('the part that a continued download of an authorized request '
          'reads stays after clearAuthorized until $ending', () async {
        continueDownloads();
        // Also on Windows, where closing a file takes longer: the close
        // waits for the read that it stopped to close the file.
        const mb = 1 << 20;
        const headers = {
          'cache-control': 'max-age=3600',
          'etag': '"1"',
          'accept-ranges': 'bytes',
        };
        // A download of 8 MB that stops after 6 MB, then its rest. The
        // part is more than a reader takes before it reads (4 MB).
        final first = StreamController<List<int>>();
        final rest = StreamController<List<int>>();
        addTearDown(() => unawaited(rest.close()));
        var requests = 0;
        final client = MockClient.streaming(
          (request, _) async => ++requests == 1
              ? http.StreamedResponse(
                  first.stream,
                  200,
                  contentLength: 8 * mb,
                  headers: headers,
                  request: request,
                )
              : http.StreamedResponse(
                  rest.stream,
                  206,
                  contentLength: 2 * mb,
                  headers: {
                    ...headers,
                    'content-range': 'bytes ${6 * mb}-${8 * mb - 1}/${8 * mb}',
                  },
                  request: request,
                ),
        );
        final cache = NetCache(
          store: DiskStore(
            dir(),
            maxBytes: 256 << 20,
            flushDelay: const Duration(hours: 1),
          ),
          client: client,
          memoryMaxBytes: 0,
          logLevel: LogLevel.none,
        );
        addTearDown(cache.close);
        http.Request request() =>
            http.Request('GET', uri)..headers['authorization'] = 'Bearer one';
        final response = await cache.send(request());
        final failed = response.stream.drain<void>().then<Object?>(
          (_) => null,
          onError: (Object error) => error,
        );
        for (var i = 0; i < 6 * 16; i++) {
          first.add(Uint8List(64 << 10));
          await Future<void>.delayed(Duration.zero);
        }
        first.addError(const FormatException('cut'));
        expect(await failed, isNotNull);
        await first.close();
        await cache.flush();
        expect(responseFiles(), hasLength(2), reason: 'the part and its data');

        // The download goes on: its reader has not read the part yet.
        final again = await cache.send(request());
        expect(again.cacheInfo.resumedFrom, 6 * mb);
        await Future<void>.delayed(const Duration(milliseconds: 50));
        await cache.clearAuthorized();
        // Only the part, which the reader still reads.
        expect(responseFiles(), [contains('${6 * mb} B')]);
        // As where closing a file takes longer (Windows).
        DiskStore.debugBeforeReadClose = (_) =>
            Future<void>.delayed(const Duration(milliseconds: 300));
        addTearDown(() => DiskStore.debugBeforeReadClose = null);

        switch (ending) {
          case 'its reader read it':
            rest.add(Uint8List(2 * mb));
            unawaited(rest.close());
            expect(await again.stream.toBytes(), hasLength(8 * mb));
          case 'its reader left':
            await again.stream.listen(null).cancel();
          case 'the cache is closed, when its reader never starts to read':
            // Nothing tells the cache that the response was let go.
            await Future<void>.delayed(const Duration(milliseconds: 50));
            expect(responseFiles(), hasLength(1));
            await cache.close();
            expect(responseFiles(), isEmpty);
            return;
          default:
            final killed = killedAtOnce();
            final next = DiskStore(killed, maxBytes: 256 << 20);
            addTearDown(next.close);
            expect(await next.entries(), isEmpty);
            expect(await next.partialBodies(), isEmpty);
            await next.flush();
            expect(responseFiles(killed), isEmpty);
            return;
        }
        // When its reader left: the flush waits for the read that used the
        // file to close it, which takes a moment, longer on Windows.
        await cache.flush();
        expect(responseFiles(), isEmpty);
        expect(await cache.count(), 0);
      });
    }

    for (final ending in ['its reader left', 'the network failed']) {
      for (final megabytes in [4, 48]) {
        test('clearAuthorized right after $ending leaves no temporary file '
            'of an authorized body of which $megabytes MB arrived', () async {
          // Not kept as a part (no validator): the writer is discarded,
          // which goes on when the delivery has ended.
          final source = StreamController<List<int>>();
          addTearDown(() => unawaited(source.close()));
          final client = MockClient.streaming(
            (request, _) async => http.StreamedResponse(
              source.stream,
              200,
              contentLength: 64 << 20,
              headers: {'cache-control': 'max-age=3600'},
              request: request,
            ),
          );
          final cache = NetCache(
            store: DiskStore(
              dir(),
              maxBytes: 1024 << 20,
              flushDelay: const Duration(hours: 1),
            ),
            client: client,
            memoryMaxBytes: 0,
            logLevel: LogLevel.none,
          );
          addTearDown(cache.close);
          final response = await cache.send(
            http.Request('GET', uri)..headers['authorization'] = 'Bearer one',
          );
          var got = 0;
          final enough = Completer<void>();
          final reading = response.stream.listen((chunk) {
            got += chunk.length;
            if (got >= megabytes << 20 && !enough.isCompleted) {
              enough.complete();
            }
          }, onError: (Object _) {});
          for (var i = 0; i < megabytes * 16; i++) {
            source.add(Uint8List(64 << 10));
            await Future<void>.delayed(Duration.zero);
          }
          await enough.future;
          if (ending == 'its reader left') {
            await reading.cancel();
          } else {
            source.addError(const FormatException('cut'));
          }
          // One turn of the event loop later: the delivery has ended.
          await Future<void>.delayed(Duration.zero);
          await cache.clearAuthorized();
          expect(responseFiles(killedAtOnce()), isEmpty);
          await cache.flush();
          expect(responseFiles(), isEmpty);
        });
      }
    }

    for (final method in ['clearAuthorized', 'clear']) {
      test('$method right before close, while an authorized body arrives, '
          'leaves no authorized response for the next start', () async {
        final arriving = StreamController<List<int>>();
        addTearDown(() => unawaited(arriving.close()));
        final client = MockClient.streaming(
          (request, _) async => request.url.path == '/arriving'
              ? http.StreamedResponse(
                  arriving.stream,
                  200,
                  contentLength: 96 << 20,
                  headers: {'cache-control': 'max-age=3600'},
                  request: request,
                )
              : http.StreamedResponse(
                  Stream.value(utf8.encode('stored')),
                  200,
                  headers: {'cache-control': 'max-age=3600'},
                  request: request,
                ),
        );
        final cache = NetCache(
          store: DiskStore(dir(), maxBytes: 256 << 20),
          client: client,
          memoryMaxBytes: 0,
          logLevel: LogLevel.none,
        );
        const user = {'authorization': 'Bearer one'};
        await cache.getBytes(uri, headers: user);
        await cache.flush();
        final response = await cache.send(
          http.Request('GET', Uri.parse('https://example.com/arriving'))
            ..headers.addAll(user),
        );
        unawaited(response.stream.drain<void>().catchError((Object _) {}));
        // Enough for its discard to take longer than a close that does
        // not wait for it.
        arriving.add(Uint8List(48 << 20));
        // Its temporary file is being written.
        await untilWritten(1);
        // Not awaited before the close.
        final signingOut = method == 'clear'
            ? cache.clear()
            : cache.clearAuthorized();
        await cache.close();
        // When close returned: the close waited for the discard of what
        // the sign-out stopped.
        expect(responseFiles(), isEmpty);
        await signingOut;
        final next = DiskStore(dir(), maxBytes: 256 << 20);
        addTearDown(next.close);
        expect(await next.entries(), isEmpty);
        expect(await next.partialBodies(), isEmpty);
        await next.flush();
        expect(responseFiles(), isEmpty);
      });
    }

    for (final (kept, megabytes) in [
      (true, 1),
      (true, 6),
      (true, 24),
      // Enough for the discard to take longer than a close that does
      // not wait for it.
      (false, 24),
      (false, 48),
      (false, 64),
    ]) {
      {
        test('a download that close cancels after $megabytes MB, whose part '
            'would ${kept ? '' : 'not '}be kept, leaves no file when close '
            'returned', () async {
          final arriving = StreamController<List<int>>();
          addTearDown(() => unawaited(arriving.close()));
          final cache = NetCache(
            store: DiskStore(dir(), maxBytes: 256 << 20),
            client: MockClient.streaming(
              (request, _) async => http.StreamedResponse(
                arriving.stream,
                200,
                contentLength: megabytes << 21,
                headers: {
                  'cache-control': 'max-age=3600',
                  if (kept) 'etag': '"1"',
                  if (kept) 'accept-ranges': 'bytes',
                },
                request: request,
              ),
            ),
            memoryMaxBytes: 0,
            logLevel: LogLevel.none,
          );
          final response = await cache.send(http.Request('GET', uri));
          unawaited(response.stream.drain<void>().catchError((Object _) {}));
          arriving.add(Uint8List(megabytes << 20));
          // Its temporary file is being written.
          await untilWritten(1);
          await cache.close();
          // At that moment, as an app that ends now leaves it.
          expect(responseFiles(), isEmpty);
        });
      }
    }

    test('a response that a remove did not wait for leaves no file when it '
        'is not stored', () async {
      // The files of the body are made ready (moved in place) when the
      // test says so.
      final moving = Completer<void>();
      final held = Completer<void>();
      DiskStore.debugBeforeFileOperation = (operation, path) async {
        if (operation == 'rename' && !path.contains('index')) {
          if (!held.isCompleted) held.complete();
          await moving.future;
        }
      };
      addTearDown(() => DiskStore.debugBeforeFileOperation = null);
      final client = MockClient(
        (request) async => http.Response(
          'body',
          200,
          headers: {'cache-control': 'max-age=3600'},
        ),
      );
      final logs = <NetLogRecord>[];
      final cache = NetCache(
        store: lazy(),
        client: client,
        memoryMaxBytes: 0,
        // One second each: the flush below waits for the response that the
        // remove gave up on for at most responseTimeout + idleTimeout. With
        // 100 ms each, a slower runner (Windows on CI) had not yet made its
        // files ready and discarded them when the flush returned.
        responseTimeout: const Duration(seconds: 1),
        idleTimeout: const Duration(seconds: 1),
        logLevel: LogLevel.debug,
        onLog: logs.add,
      );
      addTearDown(cache.close);
      expect((await cache.get(uri)).body, 'body');
      await held.future.timeout(const Duration(seconds: 5));
      // Gives up on the response, which is then not stored.
      expect(await cache.remove(uri), 0);
      moving.complete();
      await cache.flush();
      expect(
        logs.where((l) => l.message.startsWith('Not stored: $uri')),
        hasLength(1),
      );
      expect(responseFiles(), isEmpty);
      expect(await cache.count(), 0);
    });

    group('when the index cannot be written (a full disk)', () {
      // Each append to the index fails.
      void failAppends() {
        _fileOperationHook = (operation, path) async {
          if (operation == 'append') {
            throw FileSystemException('No space left on device', path);
          }
        };
        addTearDown(() => _fileOperationHook = null);
      }

      test('clearAuthorized still returns once the files of the removed '
          'responses are deleted', () async {
        final errors = <Object>[];
        final cache = NetCache(
          store: lazy(),
          client: MockClient(
            (request) async => http.Response(
              'of ${request.url.path}',
              200,
              headers: {'cache-control': 'max-age=3600'},
            ),
          ),
          logLevel: LogLevel.none,
          onError: (error, _) => errors.add(error),
        );
        addTearDown(cache.close);
        const user = {'authorization': 'Bearer one'};
        final urls = [
          for (var i = 0; i < 30; i++) Uri.parse('https://example.com/$i'),
        ];
        for (final url in urls) {
          await cache.getBytes(url, headers: user);
        }
        await cache.flush();
        failAppends();
        expect(await cache.clearAuthorized(), 30);
        // What an app that ends now leaves.
        final killed = killedAtOnce();
        expect(errors.single, isA<NetCacheStoreException>());
        final next = NetCache(
          store: DiskStore(killed, maxBytes: 1 << 20),
          client: MockClient((request) async => http.Response('', 500)),
          logLevel: LogLevel.none,
        );
        addTearDown(next.close);
        final served = <int>[];
        for (final url in urls) {
          final response = await next.get(
            url,
            headers: {'authorization': 'Bearer two'},
            policy: CachePolicy.cacheOnly,
          );
          served.add(response.statusCode);
        }
        // The index of the copy still names the entries; none has its
        // files.
        expect(served, everyElement(504));
      });

      test('nor does the next start find the version before of a response '
          'that a request of anyone replaced', () async {
        var version = 0;
        final errors = <Object>[];
        final cache = NetCache(
          store: lazy(),
          client: MockClient(
            (request) async => http.Response(
              'version ${++version}',
              200,
              headers: {'cache-control': 'max-age=3600'},
            ),
          ),
          logLevel: LogLevel.none,
          onError: (error, _) => errors.add(error),
        );
        addTearDown(cache.close);
        await cache.getBytes(uri, headers: {'authorization': 'Bearer one'});
        await cache.flush();
        final storedAgain = cache.updates.firstWhere(
          (change) => change.type == CacheChangeType.updated,
        );
        await cache.getBytes(uri, policy: CachePolicy.reload);
        await storedAgain;
        failAppends();
        // Nothing of the user is in the store now: the version before
        // waits for the index to be written.
        expect(await cache.clearAuthorized(), 0);
        final killed = killedAtOnce();
        expect(errors.single, isA<NetCacheStoreException>());
        final next = NetCache(
          store: DiskStore(killed, maxBytes: 1 << 20),
          client: MockClient((request) async => http.Response('', 500)),
          logLevel: LogLevel.none,
        );
        addTearDown(next.close);
        final response = await next.get(
          uri,
          headers: {'authorization': 'Bearer two'},
          policy: CachePolicy.cacheOnly,
        );
        // The index of the copy names version 1, whose files are gone.
        expect(response.statusCode, 504);
      });

      test('nor when the store cannot read its owner file at the sign-out: '
          'the files of the version before go by their names', () async {
        if (_skippedOnWindows()) return;
        var version = 0;
        final errors = <Object>[];
        final store = lazy();
        final cache = NetCache(
          store: store,
          client: MockClient(
            (request) async => http.Response(
              'version ${++version}',
              200,
              headers: {'cache-control': 'max-age=3600'},
            ),
          ),
          logLevel: LogLevel.none,
          onError: (error, _) => errors.add(error),
        );
        addTearDown(cache.close);
        await cache.getBytes(uri, headers: {'authorization': 'Bearer one'});
        await cache.flush();
        final storedAgain = cache.updates.firstWhere(
          (change) => change.type == CacheChangeType.updated,
        );
        await cache.getBytes(uri, policy: CachePolicy.reload);
        await storedAgain;
        // The owner file is there and cannot be read: a directory has its
        // name.
        final owner = '${dir().path}${Platform.pathSeparator}owner';
        await File(owner).delete();
        await Directory(owner).create();
        final indexBefore = await index().readAsBytes();
        // Nothing of the user is in the store now: the version before
        // waits for the index to be written, which fails.
        expect(await cache.clearAuthorized(), 0);
        final killed = killedAtOnce();
        expect(errors.single, isA<NetCacheStoreException>());
        // Whose the directory is cannot be told: the index is not written,
        // and the store does not leave the directory.
        expect(await index().readAsBytes(), indexBefore);
        expect(store.isUsingMemoryFallback, isFalse);
        final next = NetCache(
          store: DiskStore(killed, maxBytes: 1 << 20),
          client: MockClient((request) async => http.Response('', 500)),
          logLevel: LogLevel.none,
        );
        addTearDown(next.close);
        final response = await next.get(
          uri,
          headers: {'authorization': 'Bearer two'},
          policy: CachePolicy.cacheOnly,
        );
        // The index of the copy names version 1, whose files are gone.
        expect(response.statusCode, 504);
      });
    });

    group('when a clear or a sign-out fails', () {
      final urls = [
        for (var i = 0; i < 3; i++) Uri.parse('https://example.com/a$i'),
      ];
      final public = Uri.parse('https://example.com/public');
      late List<Object> errors;
      late List<NetLogRecord> logs;
      late List<CacheChange> changes;

      /// The store of the cache opened last.
      late DiskStore disk;

      setUp(() {
        errors = [];
        logs = [];
        changes = [];
      });

      /// A cache over the store of the directory: its client answers
      /// with the credentials of the request.
      NetCache open(
        Directory directory, {
        bool lazily = true,
        Duration? flushDelay,
        LogLevel storeLogs = LogLevel.warning,
      }) {
        // (What a test of [_watched] keeps: see there. The record of the
        // test that opens the cache, also for what the cache tells later.)
        final seen = _watching;
        seen?.uses(directory);
        final cache = NetCache(
          store: disk = DiskStore(
            directory,
            maxBytes: 1 << 20,
            flushDelay:
                flushDelay ??
                (lazily ? const Duration(hours: 1) : Duration.zero),
            logLevel: storeLogs,
            onLog: (record) {
              logs.add(record);
              seen?.saw(record.error, 'a log record of the store');
            },
            onError: (error, _) {
              errors.add(error);
              seen?.saw(error, 'onError of the store');
            },
          ),
          client: MockClient(
            (request) async => http.Response(
              'of ${request.headers['authorization']} ${request.url.path}',
              200,
              headers: {'cache-control': 'max-age=3600'},
            ),
          ),
          memoryMaxBytes: 0,
          logLevel: LogLevel.none,
          onError: (error, _) {
            errors.add(error);
            seen?.saw(error, 'onError of the cache');
          },
        );
        addTearDown(cache.close);
        return cache;
      }

      /// The store with three responses of user A and one of nobody,
      /// written.
      Future<NetCache> withResponsesOfA({
        LogLevel storeLogs = LogLevel.warning,
      }) async {
        final cache = open(dir(), storeLogs: storeLogs);
        for (final url in urls) {
          await cache.getBytes(url, headers: {'authorization': 'Bearer A'});
        }
        await cache.getBytes(public);
        await cache.flush();
        final listening = cache.updates.listen(changes.add);
        addTearDown(listening.cancel);
        return cache;
      }

      /// The status of each of [urls] for user B, from the cache alone.
      Future<List<int>> forB(NetCache cache, [List<Uri>? of]) async => [
        for (final url in of ?? urls)
          (await cache.get(
            url,
            headers: {'authorization': 'Bearer B'},
            policy: CachePolicy.cacheOnly,
          )).statusCode,
      ];

      /// What the next start of an app that ends now finds. (Not for a
      /// test of [_watched]: its hook would keep each operation twice.)
      /// [withoutMark]: without the mark of a removal that the store had
      /// not written (`pending-clear`), for what the index file holds.
      NetCache nextStart({bool withoutMark = false}) {
        final hook = DiskStore.debugBeforeFileOperation;
        _fileOperationHook = null;
        final killed = killedAtOnce();
        if (withoutMark) {
          final mark = File(
            '${killed.path}${Platform.pathSeparator}pending-clear',
          );
          if (mark.existsSync()) mark.deleteSync();
        }
        _fileOperationHook = hook;
        return open(killed);
      }

      /// How many file operations the hook of [refuse] refused.
      var refusals = 0;

      /// Refuses the file operations that [refused] says.
      void refuse(bool Function(String operation, String path) refused) {
        refusals = 0;
        _fileOperationHook = (operation, path) async {
          if (refused(operation, path)) {
            refusals++;
            throw FileSystemException('Operation not permitted', path);
          }
        };
        addTearDown(() => _fileOperationHook = null);
      }

      /// Waits until [done], for 10 s at most (for a slow runner).
      Future<void> waitUntil(bool Function() done, String what) async {
        final watch = Stopwatch()..start();
        while (!done()) {
          if (watch.elapsed > const Duration(seconds: 10)) {
            fail('No $what after 10 s; refused $refusals; errors: $errors');
          }
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
      }

      bool isIndex(String path) => path
          .substring(path.lastIndexOf(Platform.pathSeparator) + 1)
          .startsWith('index');

      /// While the index cannot be written anew, the first interval
      /// between two attempts of the store itself is [shortest] at least
      /// (1 second outside tests).
      void shortestRetry(Duration shortest) {
        final before = DiskStore.debugIndexRetryStart;
        DiskStore.debugIndexRetryStart = shortest;
        addTearDown(() => DiskStore.debugIndexRetryStart = before);
      }

      /// Keeps the part of an interrupted download of an authorized
      /// request in the store.
      Future<void> keepPart() async {
        const key = 'https://example.com/part';
        final part = CacheEntry(
          id: 'part',
          key: key,
          url: Uri.parse(key),
          statusCode: 200,
          headers: const {'etag': '"1"'},
          requestTime: t0,
          responseTime: t0,
          storedAt: t0,
          lastAccessedAt: t0,
          size: 5,
          authorized: true,
        );
        final writer = await disk.openWrite(part);
        writer.add(utf8.encode('aaaaa'));
        expect(await disk.keepPartial(writer, part), isTrue);
      }

      /// The files of the parts of interrupted downloads.
      List<FileSystemEntity> partFiles() =>
          Directory('${dir().path}${Platform.pathSeparator}partial').listSync();

      /// The deletes of the files of the entries, and the write of a new
      /// index file: what a directory that became read-only refuses.
      bool deletesAndIndex(String operation, String path) =>
          (operation == 'delete' && !isIndex(path)) ||
          (operation == 'rename' && isIndex(path));

      test('a clear that fails because the owner file cannot be read '
          'leaves no response of an authorized request for another user: '
          'not in the same run, and not at the next start', () async {
        if (_skippedOnWindows()) return;
        final cache = await withResponsesOfA();
        final owner = '${dir().path}${Platform.pathSeparator}owner';
        final token = File(owner).readAsStringSync();
        File(owner).deleteSync();
        Directory(owner).createSync();
        // The store could not be emptied: the caller is told, and onError
        // gets the same failure once.
        await expectLater(cache.clear(), throwsA(isA<FileSystemException>()));
        expect(errors, [_clearFailed]);
        expect(changes.map((c) => (c.type, c.scope)), [
          (CacheChangeType.cleared, CacheClearScope.authorized),
        ]);
        // The same run: nothing of user A for user B. What nobody's
        // credentials fetched is still there.
        expect(await forB(cache), everyElement(504));
        expect(await forB(cache, [public]), [200]);
        // The next start, of an app that ends here (the owner file can
        // be read again then).
        final killed = killedAtOnce();
        File('${killed.path}${Platform.pathSeparator}owner')
            .writeAsStringSync(token);
        Directory(owner).deleteSync();
        File(owner).writeAsStringSync(token);
        final next = open(killed);
        expect(await forB(next), everyElement(504));
        // And user B's own requests go to the network.
        final own = await cache.get(
          urls.first,
          headers: {'authorization': 'Bearer B'},
        );
        expect(own.body, 'of Bearer B /a0');
      });

      test('a clear whose deletes fail tells it once, with the number of '
          'files and the directory, and still returns', () async {
        final cache = await withResponsesOfA();
        refuse((operation, path) => operation == 'delete' && !isIndex(path));
        await cache.clear();
        // Nothing is read from the cache any more.
        expect(await forB(cache), everyElement(504));
        expect(await forB(cache, [public]), [504]);
        expect(changes.map((c) => (c.type, c.scope)), [
          (CacheChangeType.cleared, CacheClearScope.all),
        ]);
        // Four responses, each with a body file and a headers file.
        final error = errors.single as NetCacheStoreException;
        expect(error.message, contains('8 files'));
        expect(error.message, contains(dir().path));
        expect(error.message, isNot(contains('example.com')));
        // One warning, with the same text.
        expect(
          logs
              .where((log) => log.level == LogLevel.warning)
              .map((log) => log.message),
          [error.message],
        );
        // Nor at the next start: the index names none of them.
        expect(await forB(nextStart()), everyElement(504));
      });

      test('a clear whose deletes fail while a body is being read tells it '
          'once as well, with the number of files: not once for each '
          'file', () async {
        final cache = await withResponsesOfA(storeLogs: LogLevel.debug);
        final read = await disk.openRead((await disk.entries()).first);
        refuse((operation, path) => operation == 'delete' && !isIndex(path));
        await cache.clear();
        expect(await forB(cache), everyElement(504));
        // Seven of the eight files: the body that is being read goes
        // when the read ends.
        final error = errors.single as NetCacheStoreException;
        expect(error.message, contains('7 files'));
        expect(error.message, contains(dir().path));
        expect(error.message, isNot(contains('example.com')));
        expect(
          logs
              .where((log) => log.level == LogLevel.warning)
              .map((log) => log.message),
          [error.message],
        );
        // Each file, for one who looks for it.
        expect(
          logs.where(
            (log) =>
                log.level == LogLevel.debug &&
                log.message.startsWith('A cache file could not be deleted: '),
          ),
          hasLength(7),
        );
        _fileOperationHook = null;
        await read!.body.drain<void>();
        // The store now deletes the body that was read, in the background:
        // the copy of the directory is taken once it is gone (the copy
        // lists the files and then copies each, and a file that goes in
        // between would fail it). The three other bodies stay.
        final data = Directory('${dir().path}${Platform.pathSeparator}data');
        final watch = Stopwatch()..start();
        while (data.listSync().length > 3 &&
            watch.elapsed < const Duration(seconds: 10)) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        expect(data.listSync(), hasLength(3));
        expect(await forB(nextStart()), everyElement(504));
      });

      test('the number of files that a clear tells has those of the part '
          'of an interrupted download that it could not delete: the store '
          'deletes them at the next flush that can', () async {
        final cache = await withResponsesOfA(storeLogs: LogLevel.debug);
        await keepPart();
        final parts = partFiles().length;
        expect(parts, greaterThan(0));
        refuse((operation, path) => operation == 'delete' && !isIndex(path));
        await cache.clear();
        // In this run the part is not used.
        expect(await disk.partialBodies(), isEmpty);
        final error = errors.single as NetCacheStoreException;
        expect(error.message, contains('${8 + parts} files'));
        expect(
          logs
              .where((log) => log.level == LogLevel.warning)
              .map((log) => log.message),
          [error.message],
        );
        expect(partFiles(), hasLength(parts));
        _fileOperationHook = null;
        await cache.flush();
        expect(partFiles(), isEmpty);
      });

      test('a store that leaves its directory while a clear, whose '
          'deletes failed, writes its empty index tells of no files left: '
          'the directory is no longer its own', () async {
        if (_skippedOnWindows()) return;
        final cache = await withResponsesOfA();
        await keepPart();
        var left = false;
        _fileOperationHook = (operation, path) async {
          if (left) return;
          if (operation == 'delete' && !isIndex(path)) {
            throw FileSystemException('Operation not permitted', path);
          }
          if (operation == 'rename' && isIndex(path)) {
            left = true;
            unawaited(disk.debugTakenByAnotherStore());
          }
        };
        addTearDown(() => _fileOperationHook = null);
        await cache.clear();
        await Future<void>.delayed(const Duration(milliseconds: 100));
        expect(left, isTrue);
        expect(disk.isUsingMemoryFallback, isTrue);
        // What it tells: that it works in memory, and nothing else.
        expect(errors, [isA<NetCacheStoreLockedException>()]);
        expect(
          logs.where((log) => log.message.contains('could not be deleted')),
          isEmpty,
        );
      });

      test('a store that discards its index when it opens tells of no '
          'clear: each file of a part that it cannot delete is a warning '
          'of its own, as before', () async {
        final cache = await withResponsesOfA();
        await keepPart();
        final parts = partFiles().length;
        expect(parts, greaterThan(0));
        await cache.close();
        errors.clear();
        logs.clear();
        // Not an index of this format.
        index().writeAsStringSync('not an index');
        refuse((operation, path) => operation == 'delete' && !isIndex(path));
        final again = open(dir());
        expect(await again.count(), 0);
        expect(errors, [isA<NetCacheStoreCorruptedException>()]);
        final warnings = [
          for (final log in logs)
            if (log.level == LogLevel.warning) log.message,
        ];
        expect(warnings, hasLength(parts));
        expect(
          warnings,
          everyElement(startsWith('A cache file could not be deleted: ')),
        );
      });

      test('a compaction of the index file that starts while the index is '
          'still being written anew, after a clear that succeeded '
          'meanwhile, loses nothing of what is stored during it', () async {
        _withoutRetries();
        final slack = DiskStore.compactionSlack;
        DiskStore.compactionSlack = 2;
        addTearDown(() => DiskStore.compactionSlack = slack);
        final cache = await withResponsesOfA();
        refuse(deletesAndIndex);
        await expectLater(cache.clear(), throwsA(isA<FileSystemException>()));
        for (var i = 0; i < 800; i++) {
          await cache.getBytes(Uri.parse('https://example.com/n$i'));
        }
        await cache.count();
        _fileOperationHook = null;
        var calls = 0;
        final compactionStarted = Completer<void>();
        final releaseCompaction = Completer<void>();
        addTearDown(() {
          if (!releaseCompaction.isCompleted) releaseCompaction.complete();
        });
        Future<void>? background;
        DiskStore.debugBetweenCompactionSteps = () async {
          final call = ++calls;
          if (call == 1) {
            // Between two steps of the rewrite of the stale index: a
            // clear that succeeds. The index can be added to again.
            await cache.clear();
            // Many records for few entries: a compaction is due.
            for (var i = 0; i < 1300; i++) {
              await cache.getBytes(Uri.parse('https://example.com/p$i'));
            }
            await cache.count();
            for (var i = 0; i < 600; i++) {
              await cache.remove('https://example.com/p$i');
            }
            background = disk.flush();
            await compactionStarted.future.timeout(
              Duration(seconds: Platform.isWindows ? 60 : 10),
            );
          } else if (call == 2) {
            // The first step of that compaction: held until the rewrite
            // of the stale index has stopped.
            compactionStarted.complete();
            await releaseCompaction.future;
          }
        };
        addTearDown(() => DiskStore.debugBetweenCompactionSteps = null);
        await disk.flush();
        expect(calls, 2);
        // Stored and written while the compaction is between two steps.
        final during = Uri.parse('https://example.com/during');
        await cache.getBytes(during);
        await cache.count();
        final writing = disk.flush();
        await Future<void>.delayed(const Duration(milliseconds: 100));
        releaseCompaction.complete();
        await writing;
        await background;
        DiskStore.debugBetweenCompactionSteps = null;
        final here = await cache.count();
        final next = nextStart();
        expect(await forB(next, [during]), [200]);
        expect(await next.count(), here);
      });

      for (final reading in [false, true]) {
        test('a clear whose deletes and whose write of the index both fail '
            '${reading ? 'while a body is being read ' : ''}tells the '
            'number of files in the log of the store alone', () async {
          final cache = await withResponsesOfA();
          final read = reading
              ? await disk.openRead((await disk.entries()).first)
              : null;
          refuse(deletesAndIndex);
          await expectLater(cache.clear(), throwsA(isA<FileSystemException>()));
          // The caller has the failure of the clear, and onError gets it
          // once: the files are told in the log of the store alone.
          expect(errors, [_clearFailed]);
          // The body that is being read goes when the read ends.
          final count = reading ? 7 : 8;
          final warning = logs.singleWhere(
            (log) => log.message.contains(' files'),
          );
          expect(warning.level, LogLevel.warning);
          expect(warning.message, contains('$count files'));
          expect(warning.message, contains(dir().path));
          expect(warning.message, isNot(contains('example.com')));
          // They may be read again: see the index test below.
          expect(warning.message, isNot(contains('read')));
          _fileOperationHook = null;
          await read?.body.drain<void>();
        });
      }

      test('a clear whose write of the index fails after every file was '
          'deleted tells of no files', () async {
        final cache = await withResponsesOfA();
        refuse((operation, path) => operation == 'rename' && isIndex(path));
        await expectLater(cache.clear(), throwsA(isA<FileSystemException>()));
        expect(logs.where((log) => log.message.contains(' files')), isEmpty);
      });

      test('a store that cannot discard its index when it opens tells of '
          'no clear', () async {
        final cache = await withResponsesOfA();
        await cache.close();
        errors.clear();
        logs.clear();
        // Not an index of this format; and nothing can be deleted, nor a
        // new index put in its place.
        index().writeAsStringSync('not an index');
        refuse(deletesAndIndex);
        final again = open(dir());
        try {
          await again.count();
        } on Object {
          // The store could not open.
        }
        expect(logs.where((log) => log.message.contains('clear')), isEmpty);
      });

      test('a clear whose write of the index fails as the store leaves its '
          'directory tells of no files: the directory is no longer its '
          'own', () async {
        if (_skippedOnWindows()) return;
        final cache = await withResponsesOfA();
        var left = false;
        _fileOperationHook = (operation, path) async {
          if (left) return;
          if (operation == 'delete' && !isIndex(path)) {
            throw FileSystemException('Operation not permitted', path);
          }
          if (operation == 'rename' && isIndex(path)) {
            left = true;
            unawaited(disk.debugTakenByAnotherStore());
            throw FileSystemException('Operation not permitted', path);
          }
        };
        addTearDown(() => _fileOperationHook = null);
        try {
          await cache.clear();
        } on FileSystemException {
          // The write of the index failed.
        }
        await Future<void>.delayed(const Duration(milliseconds: 100));
        expect(left, isTrue);
        expect(disk.isUsingMemoryFallback, isTrue);
        expect(logs.where((log) => log.message.contains('files')), isEmpty);
      });

      test('a clear whose deletes and whose write of the index both fail '
          'does not bring the responses back once the file operations '
          'work again: the next start finds none of them, and finds what '
          'was stored since', () async {
        final cache = await withResponsesOfA();
        refuse(deletesAndIndex);
        await expectLater(cache.clear(), throwsA(isA<FileSystemException>()));
        expect(await forB(cache), everyElement(504));
        // The file operations work again: a response is stored, and the
        // store writes.
        _fileOperationHook = null;
        final since = Uri.parse('https://example.com/since');
        await cache.getBytes(since);
        await cache.flush();
        final next = nextStart();
        expect(await forB(next), everyElement(504));
        expect(await forB(next, [public]), [504]);
        expect(await forB(next, [since]), [200]);
        expect(await next.count(), 1);
      });

      test('while the index cannot be written again after such a clear, '
          'nothing is added to the index file from before it, and what is '
          'stored meanwhile is not lost', () async {
        final cache = await withResponsesOfA();
        final before = index().readAsBytesSync();
        refuse(deletesAndIndex);
        await expectLater(cache.clear(), throwsA(isA<FileSystemException>()));
        // The caller has the failure, and onError gets it once: nothing
        // else was told (the files that could not be deleted are told by
        // a clear that returns).
        expect(errors, [_clearFailed]);
        errors.clear();
        // Stored while the index cannot be replaced: two responses, each
        // followed by a flush that the app asks for, which fails and
        // says so.
        final meanwhile = [
          for (var i = 0; i < 2; i++) Uri.parse('https://example.com/m$i'),
        ];
        for (final url in meanwhile) {
          await cache.getBytes(url);
          await cache.flush();
          // Not a byte more in the index file that still names the
          // responses from before the clear.
          expect(index().readAsBytesSync(), before);
        }
        expect(
          errors,
          everyElement(
            isA<NetCacheStoreException>().having(
              (e) => e.message,
              'message',
              contains('could not be written again after a clear'),
            ),
          ),
        );
        expect(errors, hasLength(2));
        // The log of the store has it once, from the first time on (the
        // write that the clear itself ended with).
        expect(
          logs.where((log) => log.message.contains('written again')),
          hasLength(1),
        );
        // They are served in this run.
        expect(await forB(cache, meanwhile), [200, 200]);
        // An app that ends now does not find the responses from before
        // the clear: nothing could be written but the mark of the clear,
        // and the next start removes everything again (what was stored
        // meanwhile too).
        final killed = nextStart();
        expect(await forB(killed), everyElement(504));
        expect(await forB(killed, meanwhile), [504, 504]);
        // The file operations work again: the next flush writes the
        // index as it is in memory.
        _fileOperationHook = null;
        await cache.flush();
        final next = nextStart();
        expect(await forB(next), everyElement(504));
        expect(await forB(next, meanwhile), [200, 200]);
        expect(await next.count(), 2);
        // And the store appends to its index again, without writing the
        // whole file once more.
        final operations = <String>[];
        _fileOperationHook = (operation, path) async {
          if (isIndex(path)) operations.add(operation);
        };
        final last = Uri.parse('https://example.com/last');
        await cache.getBytes(last);
        await cache.flush();
        _fileOperationHook = null;
        // And syncs it: a flush that the app calls.
        expect(operations, ['append', 'sync']);
        expect(await forB(nextStart(), [...meanwhile, last]), [200, 200, 200]);
      });

      test('while the index file is the one from before such a clear, it '
          'is not open to add records to: not after a flush that failed, '
          'and not after the directories were made again', () async {
        if (_skippedOnWindows()) return;
        final cache = await withResponsesOfA();
        expect(disk.debugIndexOpenForAppend, isTrue);
        refuse(deletesAndIndex);
        await expectLater(cache.clear(), throwsA(isA<FileSystemException>()));
        expect(disk.debugIndexOpenForAppend, isFalse);
        await cache.getBytes(Uri.parse('https://example.com/m0'));
        await cache.flush();
        expect(disk.debugIndexOpenForAppend, isFalse);
        // A directory of the store goes: the next write fails, and the
        // operation after it makes the directories again, and tries to
        // write the index, which is still refused.
        Directory('${dir().path}${Platform.pathSeparator}tmp')
            .deleteSync(recursive: true);
        await cache.getBytes(Uri.parse('https://example.com/m1'));
        await cache.count();
        await cache.getBytes(Uri.parse('https://example.com/m2'));
        expect(disk.debugIndexOpenForAppend, isFalse);
        // Once the index can be written: open again.
        _fileOperationHook = null;
        await cache.flush();
        expect(disk.debugIndexOpenForAppend, isTrue);
        expect(await forB(nextStart()), everyElement(504));
      });

      test('when the directories of the store are made again while the '
          'index file is the one from before such a clear, the store '
          'writes the index by itself, without waiting for the next '
          'change', () async {
        if (_skippedOnWindows()) return;
        final cache = open(dir(), lazily: false);
        for (final url in urls) {
          await cache.getBytes(url, headers: {'authorization': 'Bearer A'});
        }
        await cache.flush();
        refuse(deletesAndIndex);
        await expectLater(cache.clear(), throwsA(isA<FileSystemException>()));
        expect(disk.debugIndexOpenForAppend, isFalse);
        // The file operations work again, and nothing changes the store.
        _fileOperationHook = null;
        await Future<void>.delayed(const Duration(milliseconds: 100));
        expect(disk.debugIndexOpenForAppend, isFalse);
        // A directory of the store goes: the next write fails, and the
        // operation after it makes the directories again.
        Directory('${dir().path}${Platform.pathSeparator}tmp')
            .deleteSync(recursive: true);
        await cache.getBytes(Uri.parse('https://example.com/m1'));
        await cache.count();
        final watch = Stopwatch()..start();
        while (!disk.debugIndexOpenForAppend &&
            watch.elapsed < const Duration(seconds: 5)) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        expect(disk.debugIndexOpenForAppend, isTrue);
        expect(await forB(nextStart()), everyElement(504));
      });

      test('the index is written anew in the steps of a compaction, with '
          'what is stored between two steps', () async {
        final cache = await withResponsesOfA();
        refuse(deletesAndIndex);
        await expectLater(cache.clear(), throwsA(isA<FileSystemException>()));
        // Enough entries for the rewrite to take more than one step.
        final many = [
          for (var i = 0; i < 600; i++) Uri.parse('https://example.com/n$i'),
        ];
        for (final url in many) {
          await cache.getBytes(url);
        }
        _fileOperationHook = null;
        var steps = 0;
        final between = Uri.parse('https://example.com/between');
        DiskStore.debugBetweenCompactionSteps = () async {
          if (steps++ > 0) return;
          await cache.getBytes(between);
          // Stored (a response ends before its body is stored).
          final watch = Stopwatch()..start();
          while (await disk.entryCount() <= many.length &&
              watch.elapsed < const Duration(seconds: 10)) {
            await Future<void>.delayed(const Duration(milliseconds: 1));
          }
        };
        addTearDown(() => DiskStore.debugBetweenCompactionSteps = null);
        await cache.flush();
        DiskStore.debugBetweenCompactionSteps = null;
        expect(steps, greaterThan(0));
        final next = nextStart();
        expect(await forB(next), everyElement(504));
        expect(await next.count(), many.length + 1);
        expect(await forB(next, [many.first, many.last, between]), [
          200,
          200,
          200,
        ]);
      });

      test('no compaction of the index file runs while the index is '
          'written anew, also when the directories of the store are made '
          'again meanwhile: what is stored then is not lost', () async {
        if (_skippedOnWindows()) return;
        final slack = DiskStore.compactionSlack;
        DiskStore.compactionSlack = 2;
        addTearDown(() => DiskStore.compactionSlack = slack);
        final cache = await withResponsesOfA();
        refuse(deletesAndIndex);
        await expectLater(cache.clear(), throwsA(isA<FileSystemException>()));
        // Many records for few entries: a compaction is due as soon as the
        // index file can be added to.
        for (var i = 0; i < 800; i++) {
          await cache.getBytes(Uri.parse('https://example.com/n$i'));
        }
        for (var i = 0; i < 100; i++) {
          await cache.remove('https://example.com/n$i');
        }
        _fileOperationHook = null;
        var calls = 0;
        final compactionStarted = Completer<void>();
        final releaseCompaction = Completer<void>();
        addTearDown(() {
          if (!releaseCompaction.isCompleted) releaseCompaction.complete();
        });
        Future<void>? background;
        DiskStore.debugBetweenCompactionSteps = () async {
          if (++calls == 1) {
            // Between two steps of the rewrite: a directory goes, the
            // next write fails, and the operation after it makes the
            // directories again.
            Directory('${dir().path}${Platform.pathSeparator}tmp')
                .deleteSync(recursive: true);
            await cache.getBytes(Uri.parse('https://example.com/between'));
            await cache.count();
            // The index is still the one being written anew: nothing can
            // be added to it, and no compaction can start. (If it could,
            // one would start here, and be held at its first step.)
            if (disk.debugIndexOpenForAppend) {
              background = disk.flush();
              await compactionStarted.future.timeout(
                const Duration(seconds: 5),
              );
            }
          } else if (background != null && !compactionStarted.isCompleted) {
            compactionStarted.complete();
            await releaseCompaction.future;
          }
        };
        addTearDown(() => DiskStore.debugBetweenCompactionSteps = null);
        await cache.flush();
        expect(calls, greaterThan(0));
        expect(background, isNull);
        // Stored and written right after.
        final last = Uri.parse('https://example.com/last');
        await cache.getBytes(last);
        await cache.count();
        final writing = disk.flush();
        await Future<void>.delayed(const Duration(milliseconds: 100));
        releaseCompaction.complete();
        await writing;
        await background;
        DiskStore.debugBetweenCompactionSteps = null;
        final here = await cache.count();
        final next = nextStart();
        expect(await forB(next), everyElement(504));
        expect(await forB(next, [last]), [200]);
        expect(await next.count(), here);
      });

      /// Stores enough entries for the rewrite of the index to take more
      /// than one step.
      Future<void> storeMany(NetCache cache) async {
        final before = await disk.entryCount();
        for (var i = 0; i < 600; i++) {
          await cache.getBytes(Uri.parse('https://example.com/n$i'));
        }
        // Stored (a response ends before its body is stored). All of them:
        // with fewer entries the rewrite of the index may take no step at
        // all. (The limit is long for machines with slow file operations.)
        final watch = Stopwatch()..start();
        while (await disk.entryCount() < before + 600 &&
            watch.elapsed < const Duration(seconds: 60)) {
          await Future<void>.delayed(const Duration(milliseconds: 1));
        }
        expect(await disk.entryCount(), before + 600);
      }

      /// The files of indexes that are being written.
      List<String> newIndexFiles() => [
        for (final item in dir().listSync())
          if (RegExp(r'index\.[0-9a-f]+\.tmp$').hasMatch(item.path)) item.path,
      ];

      test('close waits for an index that is being written anew, also '
          'when a flush started that during the last file operations of '
          'the close: nothing of it is written or deleted after the '
          'close', () async {
        _withoutRetries();
        final cache = await withResponsesOfA();
        refuse(deletesAndIndex);
        await expectLater(cache.clear(), throwsA(isA<FileSystemException>()));
        await storeMany(cache);
        // One whose files cannot be deleted now: the close tries again.
        expect(await cache.remove('https://example.com/n0'), 1);
        var closing = false;
        Future<void>? flushing;
        final rewriting = Completer<void>();
        final release = Completer<void>();
        _fileOperationHook = (operation, path) async {
          if (operation == 'rename' && isIndex(path)) {
            throw FileSystemException('Operation not permitted', path);
          }
          if (operation != 'delete' || isIndex(path)) return;
          if (!closing) {
            throw FileSystemException('Operation not permitted', path);
          }
          // The close deletes the files that could not be deleted before,
          // after its own flush (which could not write the index). A flush
          // that starts now starts to write the index again, and is
          // between two steps of that when the close goes on.
          if (flushing != null) return;
          flushing = disk.flush().then((_) {}, onError: (Object _) {});
          await rewriting.future;
        };
        DiskStore.debugBetweenCompactionSteps = () async {
          if (flushing == null || rewriting.isCompleted) return;
          rewriting.complete();
          await release.future;
        };
        addTearDown(() => DiskStore.debugBetweenCompactionSteps = null);
        closing = true;
        var closed = false;
        final closingCache = cache.close().whenComplete(() => closed = true);
        await rewriting.future.timeout(
          Duration(seconds: Platform.isWindows ? 60 : 20),
        );
        await Future<void>.delayed(const Duration(milliseconds: 300));
        expect(newIndexFiles(), hasLength(1));
        expect(
          closed,
          isFalse,
          reason: 'the close returned while the index was being written',
        );
        release.complete();
        await closingCache;
        expect(newIndexFiles(), isEmpty);
        await flushing;
      });

      test('close waits for an index that is being written anew and then '
          'cannot take its place: the close ends as usual, and the flush '
          'that started the write has the failure', () async {
        final cache = await withResponsesOfA();
        refuse(deletesAndIndex);
        await expectLater(cache.clear(), throwsA(isA<FileSystemException>()));
        await cache.getBytes(Uri.parse('https://example.com/n0'));
        await cache.getBytes(Uri.parse('https://example.com/n1'));
        final watch = Stopwatch()..start();
        while (await disk.entryCount() < 2 &&
            watch.elapsed < const Duration(seconds: 10)) {
          await Future<void>.delayed(const Duration(milliseconds: 1));
        }
        // One whose files cannot be deleted now: the close tries again.
        expect(await cache.remove('https://example.com/n0'), 1);
        var closing = false;
        Future<Object?>? flushing;
        final installing = Completer<void>();
        final release = Completer<void>();
        _fileOperationHook = (operation, path) async {
          if (operation == 'rename' && isIndex(path)) {
            if (flushing != null && !installing.isCompleted) {
              // The new file of the flush below is about to take the
              // place of the index: the close goes on meanwhile.
              installing.complete();
              await release.future;
            }
            throw FileSystemException('Operation not permitted', path);
          }
          if (operation != 'delete' || isIndex(path)) return;
          if (!closing) {
            throw FileSystemException('Operation not permitted', path);
          }
          // During the last deletes of the close, after its own flush.
          if (flushing != null) return;
          flushing = disk.flush().then<Object?>(
            (_) => null,
            onError: (Object error) => error,
          );
          await installing.future;
        };
        closing = true;
        errors.clear();
        var closed = false;
        final closingCache = cache.close().whenComplete(() => closed = true);
        await installing.future.timeout(const Duration(seconds: 20));
        await Future<void>.delayed(const Duration(milliseconds: 300));
        expect(
          closed,
          isFalse,
          reason: 'the close returned while the index was being written',
        );
        release.complete();
        await closingCache;
        expect(newIndexFiles(), isEmpty);
        expect(await flushing, isA<NetCacheStoreException>());
        // The flush of the close itself could not write the index, which
        // the store tells; the close of the store did not fail.
        expect(errors, hasLength(1));
        expect(
          (errors.single as NetCacheStoreException).message,
          contains('could not be written again'),
        );
      });

      test('close waits for an index that was being written anew when the '
          'store left its directory', () async {
        _withoutRetries();
        final cache = await withResponsesOfA();
        refuse(deletesAndIndex);
        await expectLater(cache.clear(), throwsA(isA<FileSystemException>()));
        await storeMany(cache);
        _fileOperationHook = null;
        final rewriting = Completer<void>();
        final release = Completer<void>();
        DiskStore.debugBetweenCompactionSteps = () async {
          if (rewriting.isCompleted) return;
          rewriting.complete();
          await release.future;
        };
        addTearDown(() => DiskStore.debugBetweenCompactionSteps = null);
        final flushing = disk.flush().then((_) {}, onError: (Object _) {});
        await rewriting.future.timeout(
          Duration(seconds: Platform.isWindows ? 60 : 20),
        );
        unawaited(disk.debugTakenByAnotherStore());
        expect(disk.isUsingMemoryFallback, isTrue);
        var closed = false;
        final closingCache = cache.close().whenComplete(() => closed = true);
        await Future<void>.delayed(const Duration(milliseconds: 300));
        expect(newIndexFiles(), hasLength(1));
        expect(
          closed,
          isFalse,
          reason: 'the close returned while the index was being written',
        );
        release.complete();
        await closingCache;
        expect(newIndexFiles(), isEmpty);
        await flushing;
      });

      test('a clear that succeeds after one that failed leaves an index '
          'that the store adds to, without writing it anew', () async {
        final cache = await withResponsesOfA();
        refuse(deletesAndIndex);
        await expectLater(cache.clear(), throwsA(isA<FileSystemException>()));
        _fileOperationHook = null;
        await cache.clear();
        final operations = <String>[];
        _fileOperationHook = (operation, path) async {
          if (isIndex(path)) operations.add(operation);
        };
        final since = Uri.parse('https://example.com/since');
        await cache.getBytes(since);
        await cache.flush();
        _fileOperationHook = null;
        // And syncs it: a flush that the app calls.
        expect(operations, ['append', 'sync']);
        final next = nextStart();
        expect(await forB(next), everyElement(504));
        expect(await forB(next, [since]), [200]);
      });

      test('a clear of a store whose directories of files are gone tells '
          'of no file left', () async {
        final cache = await withResponsesOfA();
        for (final name in ['data', 'headers']) {
          Directory('${dir().path}${Platform.pathSeparator}$name')
              .deleteSync(recursive: true);
        }
        await cache.clear();
        expect(errors, isEmpty);
        expect(await cache.count(), 0);
      });

      test('the store tries to write its index again by itself after such '
          'a clear, and tells a failure that lasts only once', () async {
        _withoutRetries();
        // (Its attempts would come a second apart at least.)
        shortestRetry(const Duration(milliseconds: 1));
        final cache = open(dir(), lazily: false);
        for (final url in urls) {
          await cache.getBytes(url, headers: {'authorization': 'Bearer A'});
        }
        await cache.flush();
        refuse(deletesAndIndex);
        await expectLater(cache.clear(), throwsA(isA<FileSystemException>()));
        bool aboutTheIndex(Object error) =>
            error is NetCacheStoreException && error.message.contains('index');
        // Each change of the store, and the attempts of the store itself
        // (1 ms apart at first, then twice as long each time), fail: at
        // least one after each change (waited for, for a slow runner).
        for (var i = 0; i < 3; i++) {
          final before = refusals;
          await cache.getBytes(Uri.parse('https://example.com/m$i'));
          await waitUntil(() => refusals > before, 'refused write after $i');
        }
        await waitUntil(() => errors.any(aboutTheIndex), 'error of the index');
        // (Time for a failure that would be told again.)
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(errors.where(aboutTheIndex), hasLength(1));
        // Once the file operations work again, the store writes it (at
        // its next attempt: the intervals have grown meanwhile).
        final store = disk;
        _fileOperationHook = null;
        await cache.getBytes(Uri.parse('https://example.com/m3'));
        final watch = Stopwatch()..start();
        while ((!store.debugIndexOpenForAppend ||
                await store.entryCount() < 4) &&
            watch.elapsed < const Duration(seconds: 5)) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        // (The store's own flush of what was stored last.)
        await Future<void>.delayed(const Duration(milliseconds: 100));
        // No flush of the app since the clear that failed: an app that
        // ends now finds the mark of that clear at its next start, which
        // removes everything again.
        expect(await nextStart().count(), 0);
        // A flush of the app finds the clear written, and the mark goes.
        await cache.flush();
        final next = nextStart();
        expect(await forB(next), everyElement(504));
        expect(await next.count(), 4);
        expect(errors.where(aboutTheIndex), hasLength(1));
      });

      test('a close while the index still cannot be written again does not '
          'tell the failure a second time', () async {
        _withoutRetries();
        // (Its attempts would come a second apart at least.)
        shortestRetry(const Duration(milliseconds: 1));
        final cache = open(dir(), lazily: false);
        for (final url in urls) {
          await cache.getBytes(url, headers: {'authorization': 'Bearer A'});
        }
        await cache.flush();
        refuse(deletesAndIndex);
        await expectLater(cache.clear(), throwsA(isA<FileSystemException>()));
        await cache.getBytes(Uri.parse('https://example.com/m'));
        bool aboutTheIndex(Object error) =>
            error is NetCacheStoreException && error.message.contains('index');
        // The store's own attempt after that change fails (later on a
        // machine whose file operations are slow).
        final watch = Stopwatch()..start();
        while (errors.where(aboutTheIndex).isEmpty &&
            watch.elapsed < const Duration(seconds: 5)) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        expect(errors.where(aboutTheIndex), hasLength(1));
        await cache.close();
        expect(errors.where(aboutTheIndex), hasLength(1));
      });

      test('clearAuthorized whose deletes and whose write to the index '
          'both fail: once the file operations work again and the store '
          'flushes, the next start finds none of those responses', () async {
        final cache = await withResponsesOfA();
        refuse(
          (operation, path) =>
              operation == 'append' ||
              (operation == 'delete' && !isIndex(path)),
        );
        expect(await cache.clearAuthorized(), 3);
        expect(await forB(cache), everyElement(504));
        _fileOperationHook = null;
        final since = Uri.parse('https://example.com/since');
        await cache.getBytes(since);
        await cache.flush();
        // The flush tried the deletes again: the files of those responses
        // are gone, and those of the two others are there.
        for (final name in ['data', 'headers']) {
          expect(
            Directory('${dir().path}${Platform.pathSeparator}$name').listSync(),
            hasLength(2),
          );
        }
        final next = nextStart();
        expect(await forB(next), everyElement(504));
        expect(await forB(next, [public, since]), [200, 200]);
      });

      group('and a write to the index file failed:', () {
        /// Neither the files of the entries nor the index file can be
        /// changed (no record added, no new file put in its place).
        bool deletesAndAppends(String operation, String path) =>
            operation == 'append' || deletesAndIndex(operation, path);

        /// Waits until [store] has written its index anew by itself.
        Future<void> writtenAnew(DiskStore store) async {
          final watch = Stopwatch()..start();
          while (!store.debugIndexOpenForAppend &&
              watch.elapsed < const Duration(seconds: 5)) {
            await Future<void>.delayed(const Duration(milliseconds: 10));
          }
          expect(store.debugIndexOpenForAppend, isTrue);
        }

        /// When each entry of [store] was used last, by its id.
        Future<Map<String, DateTime>> usedAt(DiskStore store) async => {
          for (final entry in await store.entries())
            entry.id: entry.lastAccessedAt,
        };

        /// A store that flushes by itself, with the responses of A written.
        Future<NetCache> flushingByItself() async {
          final cache = open(dir(), lazily: false);
          for (final url in urls) {
            await cache.getBytes(url, headers: {'authorization': 'Bearer A'});
          }
          await cache.getBytes(public);
          await cache.flush();
          return cache;
        }

        for (final change in ['stores a response', 'reads a response']) {
          test('a sign-out whose deletes and whose write to the index both '
              'failed leaves nothing for the next start once the app '
              '$change and the store has flushed by itself', () async {
            final cache = await flushingByItself();
            // (The next start below opens another store.)
            final store = disk;
            refuse(deletesAndAppends);
            expect(await cache.clearAuthorized(), 3);
            expect(store.debugIndexOpenForAppend, isFalse);
            _fileOperationHook = null;
            // Neither the index nor the files could be changed: an app
            // that ends here does not find them at its next start all the
            // same, which finds the mark of the sign-out and removes them
            // again (see the dartdoc of NetCache.clearAuthorized).
            expect(await forB(nextStart()), everyElement(504));
            if (change == 'stores a response') {
              await cache.getBytes(Uri.parse('https://example.com/since'));
            } else {
              expect(await forB(cache, [public]), [200]);
            }
            // No flush, close or sign-out of the app: the store's own.
            // (The mark stays until one of those: without it, the index
            // file alone.)
            await writtenAnew(store);
            final next = nextStart(withoutMark: true);
            expect(await forB(next), everyElement(504));
            expect(await forB(next, [public]), [200]);
          });
        }

        test('nothing is added to the index file until it is written anew, '
            'and what was stored meanwhile, and what the write that '
            'failed was about, is found at the next start', () async {
          final cache = await withResponsesOfA();
          final operations = <String>[];
          var refused = (String operation, String path) =>
              operation == 'append';
          _fileOperationHook = (operation, path) async {
            if (isIndex(path)) operations.add(operation);
            if (refused(operation, path)) {
              throw FileSystemException('No space left on device', path);
            }
          };
          addTearDown(() => _fileOperationHook = null);
          final first = Uri.parse('https://example.com/m0');
          await cache.getBytes(first);
          await cache.flush();
          expect(operations, ['append']);
          expect(disk.debugIndexOpenForAppend, isFalse);
          final before = index().readAsBytesSync();
          // While no new index file can take its place either.
          refused = (operation, path) =>
              operation == 'append' || (operation == 'rename' && isIndex(path));
          final second = Uri.parse('https://example.com/m1');
          await cache.getBytes(second);
          await cache.flush();
          expect(operations.where((o) => o == 'append'), hasLength(1));
          expect(index().readAsBytesSync(), before);
          expect(disk.debugIndexOpenForAppend, isFalse);
          // Once it can: written anew (synced, then put in place), then
          // added to.
          refused = (operation, path) => false;
          operations.clear();
          await cache.flush();
          expect(operations.take(2), ['sync', 'rename']);
          expect(disk.debugIndexOpenForAppend, isTrue);
          final next = nextStart();
          expect(await forB(next, [first, second, public]), [200, 200, 200]);
          expect(await next.count(), 6);
        });

        test('while the index cannot be written anew, the store tells the '
            'write that failed, and then once that the index cannot be '
            'written', () async {
          _withoutRetries();
          // (Its attempts would come a second apart at least.)
          shortestRetry(const Duration(milliseconds: 1));
          final cache = await flushingByItself();
          refuse(
            (operation, path) =>
                operation == 'append' ||
                (operation == 'rename' && isIndex(path)),
          );
          bool again(Object error) =>
              error is NetCacheStoreException &&
              error.message.contains('could not be written again');
          // The attempts of the store itself to write the index fail: at
          // least one after each change (waited for, for a slow runner).
          for (var i = 0; i < 4; i++) {
            final before = refusals;
            await cache.getBytes(Uri.parse('https://example.com/m$i'));
            await waitUntil(() => refusals > before, 'refused write after $i');
          }
          await waitUntil(() => errors.any(again), 'error of the index');
          // (Time for a failure that would be told again.)
          await Future<void>.delayed(const Duration(milliseconds: 50));
          expect(errors.first, isA<FileSystemException>());
          expect(errors.skip(1), [predicate(again)]);
          expect(
            logs.where((log) => log.message.contains('written again')),
            hasLength(1),
          );
          await cache.close();
          expect(errors, hasLength(2));
        });

        test('a compaction of the index file that was running when the '
            'write failed does not put its file in place afterwards: the '
            'next start finds nothing of the user who signed out', () async {
          _withoutRetries();
          final slack = DiskStore.compactionSlack;
          DiskStore.compactionSlack = 2;
          addTearDown(() => DiskStore.compactionSlack = slack);
          final cache = await withResponsesOfA();
          // Many records for few entries: the next flush compacts.
          for (var i = 0; i < 1300; i++) {
            await cache.getBytes(Uri.parse('https://example.com/n$i'));
          }
          await cache.count();
          for (var i = 0; i < 700; i++) {
            await cache.remove('https://example.com/n$i');
          }
          var calls = 0;
          bool deletes(String operation, String path) =>
              operation == 'delete' && !isIndex(path);
          DiskStore.debugBetweenCompactionSteps = () async {
            if (++calls > 1) return;
            // The compaction is between two steps. The user signs out:
            // neither the files nor the index can be changed.
            refuse(deletesAndAppends);
            expect(await cache.clearAuthorized(), 3);
            expect(disk.debugIndexOpenForAppend, isFalse);
            // The index can be written again (the files still cannot be
            // deleted, so that the index alone decides what the next
            // start finds): the store writes it anew.
            refuse(deletes);
            await disk.flush();
            expect(disk.debugIndexOpenForAppend, isTrue);
          };
          addTearDown(() => DiskStore.debugBetweenCompactionSteps = null);
          await disk.flush();
          DiskStore.debugBetweenCompactionSteps = null;
          expect(calls, greaterThan(1));
          final here = await cache.count();
          final next = nextStart();
          expect(await forB(next), everyElement(504));
          expect(await next.count(), here);
        });

        /// The index file cannot be opened to add to it, [times] times.
        void refuseOpening({int times = 1}) {
          var refused = 0;
          DiskStore.debugBeforeIndexOpens = () async {
            if (refused >= times) return;
            refused++;
            throw FileSystemException('Too many open files', index().path);
          };
          addTearDown(() => DiskStore.debugBeforeIndexOpens = null);
        }

        /// The index file cannot be opened to add to it, once.
        void refuseOpeningOnce() => refuseOpening();

        /// The index file cannot be opened to add to it after the
        /// compaction of a flush of the app, nor when that flush writes it
        /// anew (once more, see DiskStore.flush): the flush throws, and
        /// the index stays marked.
        Future<void> flushThatLeavesItMarked(DiskStore store) async {
          refuseOpening(times: 2);
          await expectLater(
            store.flush(),
            throwsA(
              isA<NetCacheStoreException>().having(
                (e) => e.message,
                'message',
                contains('could not be written again'),
              ),
            ),
          );
        }

        test('an index file that could not be opened again to add to it, '
            'after a compaction, is written anew by the next flush: a '
            'sign-out whose deletes fail leaves nothing for the next '
            'start, and what is stored afterwards is found', () async {
          final slack = DiskStore.compactionSlack;
          DiskStore.compactionSlack = 2;
          addTearDown(() => DiskStore.compactionSlack = slack);
          final cache = await withResponsesOfA();
          // Many records for few entries: the next flush compacts.
          for (var i = 0; i < 40; i++) {
            await cache.getBytes(Uri.parse('https://example.com/n$i'));
          }
          await cache.count();
          for (var i = 0; i < 30; i++) {
            await cache.remove('https://example.com/n$i');
          }
          await flushThatLeavesItMarked(disk);
          expect(errors, [isA<FileSystemException>()]);
          expect(disk.debugIndexOpenForAppend, isFalse);
          errors.clear();
          // A flush of the app does not return as if it had written:
          // while the index cannot be written anew, it says so.
          refuse((operation, path) => operation == 'rename' && isIndex(path));
          await cache.flush();
          expect(errors, [isA<NetCacheStoreException>()]);
          expect(disk.debugIndexOpenForAppend, isFalse);
          errors.clear();
          refuse((operation, path) => operation == 'delete' && !isIndex(path));
          expect(await cache.clearAuthorized(), 3);
          expect(disk.debugIndexOpenForAppend, isTrue);
          final since = Uri.parse('https://example.com/since');
          await cache.getBytes(since);
          await cache.flush();
          // The files of A that could not be deleted are told once.
          expect(errors, [_bodiesLeft]);
          final next = nextStart();
          expect(await forB(next), everyElement(504));
          expect(await forB(next, [public, since]), [200, 200]);
        });

        test('after a clear whose index file could not be opened again to '
            'add to it, the next flush writes the index anew: what is '
            'stored afterwards is found at the next start', () async {
          final cache = await withResponsesOfA();
          refuseOpeningOnce();
          await expectLater(cache.clear(), throwsA(isA<FileSystemException>()));
          // (The cache flushes after a clear that failed: that flush may
          // have written the index anew already.)
          final since = Uri.parse('https://example.com/since');
          await cache.getBytes(since);
          await cache.flush();
          expect(disk.debugIndexOpenForAppend, isTrue);
          final next = nextStart();
          expect(await forB(next), everyElement(504));
          expect(await forB(next, [since]), [200]);
          expect(await next.count(), 1);
        });

        test('an index that was written anew and could not be opened to add '
            'to it is written anew again by the next flush', () async {
          final cache = await withResponsesOfA();
          refuse(deletesAndIndex);
          await expectLater(cache.clear(), throwsA(isA<FileSystemException>()));
          errors.clear();
          // The index can be written again, but not opened, once.
          _fileOperationHook = null;
          refuseOpeningOnce();
          final since = Uri.parse('https://example.com/since');
          await cache.getBytes(since);
          await cache.flush();
          expect(errors, hasLength(1));
          expect(disk.debugIndexOpenForAppend, isFalse);
          errors.clear();
          await cache.flush();
          expect(errors, isEmpty);
          expect(disk.debugIndexOpenForAppend, isTrue);
          final next = nextStart();
          expect(await forB(next), everyElement(504));
          expect(await forB(next, [since]), [200]);
        });

        _watched(
          'a store that flushes at once after each change does not try '
          'at each change while the index cannot be written anew: the '
          'first interval is the shortest one, and it doubles; once the '
          'index could be written, the store flushes at once again',
          () => _intervalsIn([200, 400, 800, 1600], (ended) async {
            _withoutRetries();
            // Intervals from 200 ms up to 1.6 s.
            shortestRetry(const Duration(milliseconds: 200));
            final limit = DiskStore.debugIndexRetryLimit;
            DiskStore.debugIndexRetryLimit = const Duration(milliseconds: 1600);
            addTearDown(() => DiskStore.debugIndexRetryLimit = limit);
            final cache = open(dir(), lazily: false);
            final store = disk;
            await cache.getBytes(public);
            await cache.flush();
            final clock = Stopwatch()..start();
            var attempts = <int>[];
            var appendFails = true;
            List<int>? beforeFailure;
            List<int>? beforeAttempt;
            var writable = false;
            var changedDuringSuccess = false;
            Future<void>? during;
            // What the store is like when the test fails or times out.
            addTearDown(() => printOnFailure(_told(store, errors)));
            _fileOperationHook = (operation, path) async {
              if (operation == 'append' && appendFails) {
                appendFails = false;
                if (changedDuringSuccess) {
                  beforeFailure = [...ended];
                  ended.clear();
                }
                throw FileSystemException('No space left on device', path);
              }
              if (operation != 'rename' || !isIndex(path)) return;
              if (!writable) {
                attempts.add(clock.elapsedMilliseconds);
                if (beforeFailure != null) beforeAttempt ??= [...ended];
                throw FileSystemException('No space left on device', path);
              }
              if (!changedDuringSuccess) {
                // The attempt that works: the store changes during it, and
                // the flush of that change must not wait the long interval.
                changedDuringSuccess = true;
                ended.clear();
                final change = during = cache.put(
                  'https://example.com/during',
                  [1],
                  freshFor: const Duration(hours: 1),
                );
                await _withinHook(change, store, errors);
              }
            };
            addTearDown(() => _fileOperationHook = null);
            var n = 0;
            Future<void> changesUntil(bool Function() done) async {
              final watch = Stopwatch()..start();
              while (!done() && watch.elapsed < const Duration(seconds: 20)) {
                await cache.getBytes(Uri.parse('https://example.com/c${n++}'));
                // Until its body is stored: the put in the hook waits for
                // every body that is not stored yet, and bodies left to
                // store one after another took it past its limit of 2 s on
                // a Windows runner.
                await cache.count();
                await Future<void>.delayed(const Duration(milliseconds: 5));
              }
              expect(done(), isTrue);
            }

            await changesUntil(() => attempts.length >= 4);
            // Not at each change (every few ms): after 200, 400 and 800 ms.
            expect(attempts[1] - attempts[0], greaterThanOrEqualTo(190));
            expect(attempts[2] - attempts[1], greaterThanOrEqualTo(380));
            expect(attempts[3] - attempts[2], greaterThanOrEqualTo(760));
            writable = true;
            await changesUntil(() => store.debugIndexOpenForAppend);
            expect(changedDuringSuccess, isTrue);
            await _ended(during);
            // Again: the write that fails, and the first attempt right
            // after it, with no interval.
            attempts = [];
            appendFails = true;
            writable = false;
            await changesUntil(() => attempts.isNotEmpty);
            // An interval of 1.6 s left from before would end between the
            // attempt that worked and the write that failed (the change made
            // during that attempt sets the store's next flush, which makes
            // that write), or between that write and the next attempt (the
            // flush that it sets, at the write or just before). Not told by
            // the time between them: the disk of a Windows runner has taken
            // longer than that interval for a write.
            expect(beforeFailure, isEmpty);
            expect(beforeAttempt, isEmpty);
          }),
        );

        _watched(
          'a flush of the store itself that started before an attempt to '
          'write the index anew failed makes no attempt at once: the next '
          'attempt comes after the interval',
          () async {
            // Not on Windows: the store reads no owner file there, which
            // is where this test holds that flush.
            if (_skippedOnWindows()) return;
            _withoutRetries();
            // (The interval that the next attempt waits for; this test
            // waits for no time of its own.)
            const interval = Duration(milliseconds: 300);
            shortestRetry(interval);
            final ownerHeld = Completer<void>();
            final ownerRead = Completer<void>();
            addTearDown(() {
              if (!ownerRead.isCompleted) ownerRead.complete();
            });
            var holdOwner = false;
            await IOOverrides.runZoned(
              () async {
                final cache = open(dir(), lazily: false);
                final store = disk;
                await cache.getBytes(public);
                await cache.flush();
                final clock = Stopwatch()..start();
                final attempts = <int>[];
                var appendFails = true;
                Future<void>? change;
                addTearDown(() => printOnFailure(_told(store, errors)));
                _fileOperationHook = (operation, path) async {
                  if (operation == 'append' && appendFails) {
                    appendFails = false;
                    throw FileSystemException('No space left on device', path);
                  }
                  if (operation != 'rename' || !isIndex(path)) return;
                  attempts.add(clock.elapsedMilliseconds);
                  if (attempts.length == 1) {
                    // A change during the attempt: the flush that it
                    // starts (at once) waits in the check of the owner
                    // file until this attempt has failed.
                    holdOwner = true;
                    change = cache.put('https://example.com/during', [
                      1,
                    ], freshFor: const Duration(hours: 1));
                    await _withinHook(ownerHeld.future, store, errors);
                  }
                  throw FileSystemException('No space left on device', path);
                };
                addTearDown(() => _fileOperationHook = null);
                // The write that fails, then a change: the store's own
                // flush makes the first attempt.
                await cache.getBytes(Uri.parse('https://example.com/a'));
                await cache.getBytes(Uri.parse('https://example.com/b'));
                Future<void> until(bool Function() done) async {
                  final watch = Stopwatch()..start();
                  while (!done() &&
                      watch.elapsed < const Duration(seconds: 5)) {
                    await Future<void>.delayed(Duration.zero);
                  }
                  expect(done(), isTrue);
                }

                // The first attempt failed (the store told it).
                await until(
                  () => errors.any(
                    (e) =>
                        e is NetCacheStoreException &&
                        e.message.contains('could not be written again'),
                  ),
                );
                expect(attempts, hasLength(1));
                holdOwner = false;
                ownerRead.complete();
                await _ended(change);
                await until(() => attempts.length >= 2);
                expect(
                  attempts[1] - attempts[0],
                  greaterThanOrEqualTo(interval.inMilliseconds - 5),
                );
              },
              createFile: (path) {
                final file = Zone.root.run(() => File(path));
                if (!holdOwner || !path.endsWith('owner')) return file;
                return _OwnerReadWaits(file, ownerHeld, ownerRead.future);
              },
            );
          },
        );

        test('while the index cannot be written anew, the store tries by '
            'itself at intervals that double, up to a limit', () async {
          // Not on Windows (not known: on the machines of the tests there
          // the seventh interval took 1.8 s once, above the 1.5 s that
          // this test allows. It was not the interval without a limit,
          // 3.2 s; the test as a whole took about 12 s there. Why it was
          // that slow there is not known).
          if (_skippedOnWindows()) return;
          _withoutRetries();
          final limit = DiskStore.debugIndexRetryLimit;
          DiskStore.debugIndexRetryLimit = const Duration(milliseconds: 150);
          addTearDown(() => DiskStore.debugIndexRetryLimit = limit);
          shortestRetry(const Duration(milliseconds: 1));
          final cache = open(
            dir(),
            flushDelay: const Duration(milliseconds: 25),
          );
          final store = disk;
          await cache.getBytes(public);
          await cache.flush();
          // When each attempt to write the index anew ended.
          final clock = Stopwatch()..start();
          final attempts = <int>[];
          var appendFails = true;
          var writable = false;
          _fileOperationHook = (operation, path) async {
            if (operation == 'append' && appendFails) {
              appendFails = false;
              throw FileSystemException('No space left on device', path);
            }
            if (operation == 'rename' && isIndex(path) && !writable) {
              attempts.add(clock.elapsedMilliseconds);
              throw FileSystemException('No space left on device', path);
            }
          };
          addTearDown(() => _fileOperationHook = null);
          // The store changes all the time.
          var n = 0;
          Future<void> changesUntil(bool Function() done) async {
            final watch = Stopwatch()..start();
            while (!done() && watch.elapsed < const Duration(seconds: 8)) {
              await cache.getBytes(Uri.parse('https://example.com/c${n++}'));
              await Future<void>.delayed(const Duration(milliseconds: 5));
            }
            expect(done(), isTrue);
          }

          List<int> gaps() => [
            for (var i = 1; i < attempts.length; i++)
              attempts[i] - attempts[i - 1],
          ];
          await changesUntil(() => attempts.length >= 8);
          // 25 ms doubled: 50, 100, then 150 (the limit) again and again.
          final first = gaps();
          expect(first[0], greaterThanOrEqualTo(45));
          expect(first[1], greaterThanOrEqualTo(95));
          for (final gap in first.skip(2)) {
            expect(gap, greaterThanOrEqualTo(145));
          }
          // (Without a limit, the seventh interval would be 3200 ms.)
          expect(first[6], lessThan(1500));
          // It can be written: the store does so at its next attempt.
          writable = true;
          await changesUntil(() => store.debugIndexOpenForAppend);
        });

        test('a change while the store waits for its next attempt is '
            'written when the interval ends, and a sign-out does not wait '
            'for it', () async {
          shortestRetry(const Duration(milliseconds: 1));
          for (final signOut in [false, true]) {
            final cache = open(
              dir('waits$signOut'),
              // With a sign-out, an interval long enough that a slow
              // runner does not come near its end before the sign-out
              // returns.
              flushDelay: Duration(milliseconds: signOut ? 2500 : 500),
            );
            final store = disk;
            for (final url in urls) {
              await cache.getBytes(url, headers: {'authorization': 'Bearer A'});
            }
            await cache.flush();
            // A clear that fails, and whose attempt to write the removal
            // fails: one failure so far. The interval of the store begins
            // right after the last rename of the index that is refused
            // (before the clear returns: how long before depends on the
            // machine).
            final sinceRefused = Stopwatch();
            _fileOperationHook = (operation, path) async {
              if (!deletesAndIndex(operation, path)) return;
              if (operation == 'rename' && isIndex(path)) {
                sinceRefused
                  ..reset()
                  ..start();
              }
              throw FileSystemException('Operation not permitted', path);
            };
            addTearDown(() => _fileOperationHook = null);
            await expectLater(
              cache.clear(),
              throwsA(isA<FileSystemException>()),
            );
            _fileOperationHook = null;
            final watch = Stopwatch()..start();
            await cache.getBytes(Uri.parse('https://example.com/since'));
            if (signOut) {
              await cache.clearAuthorized();
              expect(store.debugIndexOpenForAppend, isTrue);
              // (The interval ends 5000 ms after the refused rename.)
              expect(
                sinceRefused.elapsedMilliseconds,
                lessThan(3500),
                reason:
                    'since the clear threw: ${watch.elapsedMilliseconds} ms',
              );
            } else {
              // Twice the usual 500 ms after the attempt that failed.
              while (!store.debugIndexOpenForAppend &&
                  watch.elapsed < const Duration(seconds: 5)) {
                await Future<void>.delayed(const Duration(milliseconds: 10));
              }
              expect(store.debugIndexOpenForAppend, isTrue);
              expect(
                sinceRefused.elapsedMilliseconds,
                greaterThanOrEqualTo(950),
              );
            }
            await cache.close();
          }
        });

        _watched('a change during an attempt that fails is written after the '
            'longer interval, not after the one before', () async {
          _withoutRetries();
          shortestRetry(const Duration(milliseconds: 1));
          final cache = open(
            dir(),
            flushDelay: const Duration(milliseconds: 100),
          );
          await cache.getBytes(public);
          await cache.flush();
          final clock = Stopwatch()..start();
          final attempts = <int>[];
          var appendFails = true;
          Future<void>? during;
          final store = disk;
          // What the store is like when the test fails or times out.
          addTearDown(() => printOnFailure(_told(store, errors)));
          _fileOperationHook = (operation, path) async {
            if (operation == 'append' && appendFails) {
              appendFails = false;
              throw FileSystemException('No space left on device', path);
            }
            if (operation == 'rename' && isIndex(path)) {
              attempts.add(clock.elapsedMilliseconds);
              if (attempts.length == 1) {
                // The attempt is about to fail: the store changes now.
                final change = during = cache.put(
                  'https://example.com/during',
                  [1],
                  freshFor: const Duration(hours: 1),
                );
                await _withinHook(change, store, errors);
              }
              throw FileSystemException('No space left on device', path);
            }
          };
          addTearDown(() => _fileOperationHook = null);
          // The write that fails, then the first attempt.
          await cache.getBytes(Uri.parse('https://example.com/c0'));
          await Future<void>.delayed(const Duration(milliseconds: 150));
          await cache.getBytes(Uri.parse('https://example.com/c1'));
          final watch = Stopwatch()..start();
          while (attempts.length < 2 &&
              watch.elapsed < const Duration(seconds: 5)) {
            await Future<void>.delayed(const Duration(milliseconds: 10));
          }
          expect(attempts, hasLength(2));
          // Twice the 100 ms, after the attempt that failed.
          expect(attempts[1] - attempts[0], greaterThanOrEqualTo(190));
          await _ended(during);
        });

        test('a store whose own interval is longer than the limit keeps '
            'its interval while the index cannot be written anew', () async {
          _withoutRetries();
          final limit = DiskStore.debugIndexRetryLimit;
          DiskStore.debugIndexRetryLimit = const Duration(milliseconds: 20);
          addTearDown(() => DiskStore.debugIndexRetryLimit = limit);
          final cache = open(
            dir(),
            flushDelay: const Duration(milliseconds: 120),
          );
          await cache.getBytes(public);
          await cache.flush();
          final clock = Stopwatch()..start();
          final attempts = <int>[];
          var appendFails = true;
          _fileOperationHook = (operation, path) async {
            if (operation == 'append' && appendFails) {
              appendFails = false;
              throw FileSystemException('No space left on device', path);
            }
            if (operation == 'rename' && isIndex(path)) {
              attempts.add(clock.elapsedMilliseconds);
              throw FileSystemException('No space left on device', path);
            }
          };
          addTearDown(() => _fileOperationHook = null);
          final watch = Stopwatch()..start();
          var n = 0;
          // Up to 20 s for the 4 attempts: a slow runner (Windows) took 3.4 s
          // to the first one.
          while (attempts.length < 4 &&
              watch.elapsed < const Duration(seconds: 20)) {
            await cache.getBytes(Uri.parse('https://example.com/c${n++}'));
            await Future<void>.delayed(const Duration(milliseconds: 5));
          }
          expect(attempts, hasLength(4));
          // Three intervals of 120 ms: 360 ms from the first attempt to the
          // last (cut to the limit, the intervals would be 20 ms, 60 ms in
          // all). The whole span is checked, and not each interval: on a
          // busy machine the work before an attempt takes a time that
          // differs from one attempt to the next, which shortens a single
          // interval by tens of milliseconds.
          expect(attempts.last - attempts.first, greaterThanOrEqualTo(240));
        });

        test('a store whose own interval is longer than the limit tries once '
            'by itself while nothing changes, and once more after the next '
            'change', () async {
          _withoutRetries();
          final limit = DiskStore.debugIndexRetryLimit;
          DiskStore.debugIndexRetryLimit = const Duration(milliseconds: 20);
          addTearDown(() => DiskStore.debugIndexRetryLimit = limit);
          final cache = open(
            dir(),
            flushDelay: const Duration(milliseconds: 120),
          );
          await cache.getBytes(public);
          await cache.flush();
          var attempts = 0;
          var appendFails = true;
          _fileOperationHook = (operation, path) async {
            if (operation == 'append' && appendFails) {
              appendFails = false;
              throw FileSystemException('No space left on device', path);
            }
            if (operation == 'rename' && isIndex(path)) {
              attempts++;
              throw FileSystemException('No space left on device', path);
            }
          };
          addTearDown(() => _fileOperationHook = null);
          await cache.put('https://example.com/c0', [
            1,
          ], freshFor: const Duration(hours: 1));
          await cache.flush();
          expect(attempts, 0);
          await Future<void>.delayed(const Duration(milliseconds: 700));
          expect(attempts, 1);
          await cache.put('https://example.com/c1', [
            1,
          ], freshFor: const Duration(hours: 1));
          await Future<void>.delayed(const Duration(milliseconds: 700));
          expect(attempts, 2);
        });

        for (final mark in ['a write to it failed', 'it could not be opened']) {
          test(
            'a sign-out while the index cannot be written anew (after '
            '$mark) leaves no earlier version of a response that was '
            'stored again since: the next start does not return it',
            () async {
              final slack = DiskStore.compactionSlack;
              addTearDown(() => DiskStore.compactionSlack = slack);
              final cache = await withResponsesOfA();
              if (mark == 'a write to it failed') {
                DiskStore.debugAppendOnly = 0;
                addTearDown(() => DiskStore.debugAppendOnly = null);
                await cache.getBytes(Uri.parse('https://example.com/m0'));
                await cache.flush();
              } else {
                // A compaction, after which the file cannot be opened.
                DiskStore.compactionSlack = -100;
                await cache.getBytes(Uri.parse('https://example.com/m0'));
                await flushThatLeavesItMarked(disk);
                DiskStore.compactionSlack = slack;
              }
              expect(disk.debugIndexOpenForAppend, isFalse);
              // No new index file can be put in place.
              refuse(
                (operation, path) => operation == 'rename' && isIndex(path),
              );
              // A request without credentials stores the response of the
              // first URL again: the version of user A is replaced, and its
              // files wait for the index to be written.
              final storedAgain = cache.updates.firstWhere(
                (change) => change.type == CacheChangeType.updated,
              );
              await cache.getBytes(urls[0], policy: CachePolicy.reload);
              await storedAgain;
              expect(await cache.clearAuthorized(), 2);
              // The index file still names the version of user A: its files
              // must be gone.
              expect(await forB(nextStart()), everyElement(504));
            },
          );
        }

        test('a close while the index cannot be written anew leaves no '
            'earlier version of a response that was stored again since: '
            'the next start does not return it', () async {
          final cache = await withResponsesOfA();
          DiskStore.debugAppendOnly = 0;
          addTearDown(() => DiskStore.debugAppendOnly = null);
          await cache.getBytes(Uri.parse('https://example.com/m0'));
          await cache.flush();
          expect(disk.debugIndexOpenForAppend, isFalse);
          refuse((operation, path) => operation == 'rename' && isIndex(path));
          final storedAgain = cache.updates.firstWhere(
            (change) => change.type == CacheChangeType.updated,
          );
          await cache.getBytes(urls[0], policy: CachePolicy.reload);
          await storedAgain;
          await cache.close();
          _fileOperationHook = null;
          // The index file still names the version of user A.
          expect(await forB(open(dir()), [urls[0]]), [504]);
        });

        for (final later in ['a flush of the app', 'close']) {
          test('the files of a version that was replaced, which a flush that '
              'cannot write the index anew could not delete either, are '
              'deleted by $later once they can be', () async {
            final cache = await withResponsesOfA();
            DiskStore.debugAppendOnly = 0;
            addTearDown(() => DiskStore.debugAppendOnly = null);
            await cache.getBytes(Uri.parse('https://example.com/m0'));
            await cache.flush();
            expect(disk.debugIndexOpenForAppend, isFalse);
            // Neither a new index file nor a delete.
            refuse(deletesAndIndex);
            final storedAgain = cache.updates.firstWhere(
              (change) => change.type == CacheChangeType.updated,
            );
            await cache.getBytes(urls[0], policy: CachePolicy.reload);
            await storedAgain;
            await cache.flush();
            // The index file names the version of user A, and its files
            // are still there: an app that ends now finds it.
            expect(await forB(nextStart(), [urls[0]]), [200]);
            // The files can be deleted again; the index still cannot be
            // written.
            refuse((operation, path) => operation == 'rename' && isIndex(path));
            if (later == 'close') {
              await cache.close();
              _fileOperationHook = null;
              expect(await forB(open(dir()), [urls[0]]), [504]);
            } else {
              await cache.flush();
              expect(await forB(nextStart(), [urls[0]]), [504]);
            }
          });
        }

        test('after a clear that failed, a flush that cannot write the '
            'index anew still deletes the files of a version that was '
            'replaced since', () async {
          final cache = await withResponsesOfA();
          refuse(deletesAndIndex);
          await expectLater(cache.clear(), throwsA(isA<FileSystemException>()));
          // Only the index cannot be written from here on.
          refuse((operation, path) => operation == 'rename' && isIndex(path));
          int dataFiles() =>
              Directory('${dir().path}${Platform.pathSeparator}data')
                  .listSync()
                  .length;
          final left = dataFiles();
          final again = Uri.parse('https://example.com/again');
          await cache.put('$again', [1], freshFor: const Duration(hours: 1));
          await cache.put('$again', [2], freshFor: const Duration(hours: 1));
          // The file of the first version waits for the index.
          expect(dataFiles(), left + 2);
          errors.clear();
          await cache.flush();
          expect(errors, hasLength(1));
          expect(dataFiles(), left + 1);
        });

        /// The store cannot close the handle of its index file, once.
        void refuseClosingOnce() {
          var refused = false;
          DiskStore.debugBeforeIndexCloses = () async {
            if (refused) return;
            refused = true;
            throw FileSystemException('Input/output error', index().path);
          };
          addTearDown(() => DiskStore.debugBeforeIndexCloses = null);
        }

        test('a clear goes on when the handle of the index file cannot be '
            'closed: the store is emptied, and what is stored afterwards '
            'is found at the next start', () async {
          // Not on Windows (the tool of the test).
          if (_skippedOnWindows()) return;
          final cache = await withResponsesOfA();
          refuseClosingOnce();
          await cache.clear();
          expect(errors, isEmpty);
          expect(disk.debugIndexOpenForAppend, isTrue);
          final since = Uri.parse('https://example.com/since');
          await cache.getBytes(since);
          await cache.flush();
          final next = nextStart();
          expect(await forB(next), everyElement(504));
          expect(await forB(next, [since]), [200]);
          expect(await next.count(), 1);
        });

        for (final deletesFail in [true, false]) {
          test('an update of the indexed fields of an entry that reaches '
              'the store while a clear closes the handle of its index file '
              'is not written to the index of the clear'
              '${deletesFail ? ', when the files cannot be deleted either' : ''}'
              ': the next start finds nothing', () async {
            final store = DiskStore(
              dir(),
              maxBytes: 1 << 20,
              flushDelay: const Duration(hours: 1),
              onError: (error, _) => errors.add(error),
            );
            addTearDown(store.close);
            await _putSmallEntries(store, 3);
            await store.flush();
            if (deletesFail) {
              refuse(
                (operation, path) => operation == 'delete' && !isIndex(path),
              );
            }
            var updated = false;
            DiskStore.debugBeforeIndexCloses = () async {
              if (updated) return;
              // The clear waits here, and the entries are still in memory.
              final entry = (await store.get('id1'))!;
              await store.update(
                entry.copyWith(headers: {'etag': '"f"'}, hasAllHeaders: false),
              );
              updated = true;
            };
            addTearDown(() => DiskStore.debugBeforeIndexCloses = null);
            await store.clear();
            expect(updated, isTrue);
            expect(await store.entries(), isEmpty);
            // What the update left to be written, if anything, is written.
            await store.flush();
            _fileOperationHook = null;
            final next = DiskStore(killedAtOnce(), maxBytes: 1 << 20);
            addTearDown(next.close);
            expect(await next.entries(), isEmpty);
          });
        }

        test('a compaction goes on when the handle of the index file cannot '
            'be closed: its file is put in place, and what is stored '
            'afterwards is found at the next start', () async {
          // Not on Windows (the tool of the test).
          if (_skippedOnWindows()) return;
          final slack = DiskStore.compactionSlack;
          addTearDown(() => DiskStore.compactionSlack = slack);
          final cache = await withResponsesOfA();
          DiskStore.compactionSlack = -100;
          refuseClosingOnce();
          await cache.put('https://example.com/k', [
            1,
          ], freshFor: const Duration(hours: 1));
          await disk.flush();
          DiskStore.compactionSlack = slack;
          expect(errors, isEmpty);
          expect(disk.debugIndexOpenForAppend, isTrue);
          final since = Uri.parse('https://example.com/since');
          await cache.getBytes(since);
          await cache.flush();
          final here = await cache.count();
          final next = nextStart();
          expect(await forB(next, [since]), [200]);
          expect(await next.count(), here);
        });

        test('the directories of the store are made again also when the '
            'handle of the index file cannot be closed: what is stored '
            'afterwards is found at the next start', () async {
          if (_skippedOnWindows()) return;
          final cache = await withResponsesOfA();
          dir().deleteSync(recursive: true);
          refuseClosingOnce();
          await cache.flush();
          await cache.count();
          expect(disk.debugIndexOpenForAppend, isTrue);
          final since = Uri.parse('https://example.com/since');
          await cache.getBytes(since);
          await cache.flush();
          final here = await cache.count();
          final next = nextStart();
          expect(await forB(next, [since]), [200]);
          expect(await next.count(), here);
        });

        test('a close whose own write to the index fails writes the index '
            'anew before it closes: what was removed is not found at the '
            'next start, and what was stored is', () async {
          final cache = await withResponsesOfA();
          // The responses of user A are removed (their files cannot be
          // deleted), and one more is stored: nothing of it is written.
          refuse((operation, path) => operation == 'delete' && !isIndex(path));
          for (final url in urls) {
            expect(await cache.remove('$url'), 1);
          }
          final since = Uri.parse('https://example.com/since');
          await cache.put('$since', [1], freshFor: const Duration(hours: 1));
          DiskStore.debugAppendOnly = 0;
          addTearDown(() => DiskStore.debugAppendOnly = null);
          errors.clear();
          await cache.close();
          expect(DiskStore.debugAppendOnly, isNull);
          // The write that failed is told; the index was written anew.
          expect(errors, [isA<FileSystemException>()]);
          _fileOperationHook = null;
          final next = open(dir());
          expect(await forB(next), everyElement(504));
          expect(await forB(next, [since]), [200]);
        });

        test('a close whose own write to the index fails, and that cannot '
            'write the index anew either, closes all the same, and tells '
            'both', () async {
          final cache = await withResponsesOfA();
          await cache.put('https://example.com/since', [
            1,
          ], freshFor: const Duration(hours: 1));
          refuse(
            (operation, path) =>
                operation == 'append' ||
                (operation == 'rename' && isIndex(path)),
          );
          errors.clear();
          await cache.close();
          expect(errors, [
            isA<FileSystemException>(),
            isA<NetCacheStoreException>(),
          ]);
          _fileOperationHook = null;
          // The directory is free again.
          final next = open(dir());
          expect(await next.count(), 4);
        });

        test('while the index cannot be written anew and nothing changes, '
            'the store tries again by itself at the intervals that double; '
            'after the attempt that followed the longest interval it waits '
            'for the next change', () async {
          _withoutRetries();
          shortestRetry(const Duration(milliseconds: 1));
          final limit = DiskStore.debugIndexRetryLimit;
          DiskStore.debugIndexRetryLimit = const Duration(milliseconds: 200);
          addTearDown(() => DiskStore.debugIndexRetryLimit = limit);
          final cache = open(
            dir(),
            flushDelay: const Duration(milliseconds: 25),
          );
          await cache.getBytes(public);
          await cache.flush();
          final clock = Stopwatch()..start();
          final attempts = <int>[];
          var appendFails = true;
          _fileOperationHook = (operation, path) async {
            if (operation == 'append' && appendFails) {
              appendFails = false;
              throw FileSystemException('No space left on device', path);
            }
            if (operation == 'rename' && isIndex(path)) {
              attempts.add(clock.elapsedMilliseconds);
              throw FileSystemException('No space left on device', path);
            }
          };
          addTearDown(() => _fileOperationHook = null);
          // The write that fails, in a flush of the app. Nothing changes
          // the store afterwards.
          await cache.put('https://example.com/c0', [
            1,
          ], freshFor: const Duration(hours: 1));
          errors.clear();
          await cache.flush();
          // After 25, 50, 100 and 200 ms: four attempts (waited for up to
          // 10 s, for a slow runner), and no fifth: a real-time wait of
          // five times the longest interval, in which a store that went on
          // trying would make one.
          final waited = Stopwatch()..start();
          while (attempts.length < 4 &&
              waited.elapsed < const Duration(seconds: 10)) {
            await Future<void>.delayed(const Duration(milliseconds: 10));
          }
          await Future<void>.delayed(const Duration(milliseconds: 1000));
          expect(attempts, hasLength(4));
          expect(attempts[1] - attempts[0], greaterThanOrEqualTo(45));
          expect(attempts[2] - attempts[1], greaterThanOrEqualTo(95));
          expect(attempts[3] - attempts[2], greaterThanOrEqualTo(190));
          // Told as before: the write that failed, and once that the index
          // cannot be written.
          expect(errors, hasLength(2));
          // A change: one more attempt, after the longest interval, and
          // none after it.
          final changed = clock.elapsedMilliseconds;
          await cache.put('https://example.com/c1', [
            1,
          ], freshFor: const Duration(hours: 1));
          // The attempt after the longest interval (waited for up to 10 s,
          // for a slow runner), and none after it: a real-time wait of five
          // times the longest interval, in which a store that went on
          // trying would make one.
          waited.reset();
          while (attempts.length < 5 &&
              waited.elapsed < const Duration(seconds: 10)) {
            await Future<void>.delayed(const Duration(milliseconds: 10));
          }
          await Future<void>.delayed(const Duration(milliseconds: 1000));
          expect(attempts, hasLength(5));
          expect(attempts[4] - changed, greaterThanOrEqualTo(190));
          expect(errors, hasLength(2));
        });

        test('after a clear that failed, the store writes its index anew '
            'by itself once it can, with no change of the store: the next '
            'start finds nothing from before the clear', () async {
          shortestRetry(const Duration(milliseconds: 20));
          final cache = open(
            dir(),
            flushDelay: const Duration(milliseconds: 20),
          );
          final store = disk;
          for (final url in urls) {
            await cache.getBytes(url, headers: {'authorization': 'Bearer A'});
          }
          await cache.flush();
          refuse(deletesAndIndex);
          await expectLater(cache.clear(), throwsA(isA<FileSystemException>()));
          _fileOperationHook = null;
          await writtenAnew(store);
          expect(await forB(nextStart()), everyElement(504));
        });

        test('after a sign-out whose deletes and whose write to the index '
            'both failed, the store writes its index anew by itself once '
            'it can, with no change of the store', () async {
          shortestRetry(const Duration(milliseconds: 20));
          final cache = open(
            dir(),
            flushDelay: const Duration(milliseconds: 20),
          );
          final store = disk;
          for (final url in urls) {
            await cache.getBytes(url, headers: {'authorization': 'Bearer A'});
          }
          await cache.flush();
          refuse(deletesAndAppends);
          expect(await cache.clearAuthorized(), 3);
          _fileOperationHook = null;
          await writtenAnew(store);
          expect(await forB(nextStart()), everyElement(504));
        });

        for (final call in ['flush', 'clearAuthorized']) {
          test('after an attempt to write the index anew that a $call of '
              'the app started failed, the store tries again by itself, '
              'with no change of the store', () async {
            _withoutRetries();
            // Longer than the call of the app takes on a slow or loaded
            // machine: the attempt right after the failed write is that
            // of the call, and the next one is the store's own.
            shortestRetry(const Duration(seconds: 1));
            final cache = open(
              dir(),
              flushDelay: const Duration(milliseconds: 20),
            );
            await cache.getBytes(public);
            await cache.flush();
            // No flush of the store itself is waiting.
            expect(disk.debugFlushScheduled, isFalse);
            var attempts = 0;
            var appendFails = true;
            _fileOperationHook = (operation, path) async {
              if (operation == 'append' && appendFails) {
                appendFails = false;
                throw FileSystemException('No space left on device', path);
              }
              if (operation == 'rename' && isIndex(path)) {
                attempts++;
                throw FileSystemException('No space left on device', path);
              }
            };
            addTearDown(() => _fileOperationHook = null);
            await cache.put('https://example.com/c0', [
              1,
            ], freshFor: const Duration(hours: 1));
            // The write that fails. The flush that the store starts for
            // it is taken over by the call of the app that follows at
            // once, which makes the first attempt.
            await cache.flush();
            expect(attempts, 0);
            if (call == 'flush') {
              await cache.flush();
            } else {
              await cache.clearAuthorized();
            }
            expect(attempts, 1);
            // The next attempt, waited for up to 10 s (for a slow runner).
            final waited = Stopwatch()..start();
            while (attempts < 2 &&
                waited.elapsed < const Duration(seconds: 10)) {
              await Future<void>.delayed(const Duration(milliseconds: 10));
            }
            expect(attempts, greaterThan(1));
          });
        }

        test('a store that was closed tries no more', () async {
          shortestRetry(const Duration(milliseconds: 20));
          final cache = open(
            dir(),
            flushDelay: const Duration(milliseconds: 20),
          );
          await cache.getBytes(public);
          await cache.flush();
          var attempts = 0;
          var appendFails = true;
          _fileOperationHook = (operation, path) async {
            if (operation == 'append' && appendFails) {
              appendFails = false;
              throw FileSystemException('No space left on device', path);
            }
            if (operation == 'rename' && isIndex(path)) {
              attempts++;
              throw FileSystemException('No space left on device', path);
            }
          };
          addTearDown(() => _fileOperationHook = null);
          await cache.put('https://example.com/c0', [
            1,
          ], freshFor: const Duration(hours: 1));
          await cache.flush();
          // The store's own attempts, after 20 ms and more: the first one
          // (an attempt syncs the new index before it puts it in place,
          // which can take longer than its interval).
          final watch = Stopwatch()..start();
          while (attempts == 0 && watch.elapsed < const Duration(seconds: 5)) {
            await Future<void>.delayed(const Duration(milliseconds: 5));
          }
          expect(attempts, greaterThan(0));
          await cache.close();
          final atClose = attempts;
          // (A fixed time, in which nothing is to happen: longer than the
          // next three intervals would take without the close, 40, 80
          // and 160 ms.)
          await Future<void>.delayed(const Duration(milliseconds: 300));
          expect(attempts, atClose);
        });

        test('the records of what is stored while the index cannot be '
            'written anew do not wait to be added to it: once the index is '
            'written, nothing is added, and the next start finds all of '
            'it', () async {
          final cache = await withResponsesOfA();
          final operations = <String>[];
          var appendFails = true;
          var writable = false;
          _fileOperationHook = (operation, path) async {
            if (operation == 'append' && appendFails) {
              appendFails = false;
              throw FileSystemException('No space left on device', path);
            }
            if (!isIndex(path)) return;
            if (operation == 'rename' && !writable) {
              throw FileSystemException('No space left on device', path);
            }
            operations.add(operation);
          };
          addTearDown(() => _fileOperationHook = null);
          final stored = [
            for (var i = 0; i < 30; i++) Uri.parse('https://example.com/w$i'),
          ];
          for (final url in stored) {
            await cache.getBytes(url);
            // An attempt that fails, after each.
            await cache.flush();
          }
          writable = true;
          operations.clear();
          await cache.flush();
          // The new index file has it all (synced, then put in place): no
          // record is added after it.
          expect(operations, ['sync', 'rename']);
          final next = nextStart();
          expect(await forB(next, stored), everyElement(200));
          expect(await next.count(), 4 + stored.length);
        });

        test('the records of what is stored during the attempt that writes '
            'the index anew, and the times of what is read during it, are '
            'added after it, and only those', () async {
          final cache = await withResponsesOfA();
          DiskStore.debugAppendOnly = 0;
          addTearDown(() => DiskStore.debugAppendOnly = null);
          // Enough entries for the rewrite to take more than one step.
          for (var i = 0; i < 600; i++) {
            await cache.getBytes(Uri.parse('https://example.com/n$i'));
          }
          await cache.count();
          await cache.flush();
          expect(disk.debugIndexOpenForAppend, isFalse);
          // Stored before the attempt, while the index is not written.
          for (var i = 0; i < 20; i++) {
            await cache.put('https://example.com/p$i', [
              1,
            ], freshFor: const Duration(hours: 1));
          }
          // Every entry is read before the attempt.
          final ids = [for (final entry in await disk.entries()) entry.id];
          for (final id in ids) {
            await disk.touch(id, DateTime.utc(2030));
          }
          int? sizeBeforeAdding;
          _fileOperationHook = (operation, path) async {
            if (operation == 'append') {
              sizeBeforeAdding ??= index().lengthSync();
            }
          };
          addTearDown(() => _fileOperationHook = null);
          var steps = 0;
          final between = Uri.parse('https://example.com/between');
          DiskStore.debugBetweenCompactionSteps = () async {
            if (steps++ > 0) return;
            await cache.getBytes(between);
            await disk.touch(ids.first, DateTime.utc(2031));
            final watch = Stopwatch()..start();
            while (await disk.entryCount() < 625 &&
                watch.elapsed < const Duration(seconds: 10)) {
              await Future<void>.delayed(const Duration(milliseconds: 1));
            }
          };
          addTearDown(() => DiskStore.debugBetweenCompactionSteps = null);
          await cache.flush();
          DiskStore.debugBetweenCompactionSteps = null;
          expect(steps, greaterThan(0));
          // Added: the record of the response stored meanwhile and the
          // time of the read meanwhile, and not the 20 records nor the
          // 624 times of reads from before the attempt.
          expect(sizeBeforeAdding, isNotNull);
          expect(
            index().lengthSync() - sizeBeforeAdding!,
            inInclusiveRange(1, 800),
          );
          // The new file had its header and one record for each entry of
          // the moment at which the attempt began: nothing of what was
          // stored or read during it, which is added once, after it.
          var offset = 0;
          var inNewFile = 0;
          for (final record in await records()) {
            if (offset < sizeBeforeAdding!) inNewFile++;
            offset += 8 + record.length;
          }
          expect(inNewFile, 1 + ids.length);
          final next = nextStart();
          expect(await forB(next, [between]), [200]);
          expect(await next.count(), 625);
        });

        test('a compaction of an index file that can be relied on, which '
            'cannot put its file in place, loses nothing of what waited to '
            'be written when it started: the next start finds what was '
            'stored and the time of what was read, and not what was '
            'removed', () async {
          _withoutRetries();
          final slack = DiskStore.compactionSlack;
          DiskStore.compactionSlack = 2;
          addTearDown(() => DiskStore.compactionSlack = slack);
          final cache = await withResponsesOfA();
          // Many records for few entries: the next flush compacts.
          for (var i = 0; i < 1300; i++) {
            await cache.getBytes(Uri.parse('https://example.com/n$i'));
          }
          await cache.count();
          for (var i = 0; i < 700; i++) {
            await cache.remove('https://example.com/n$i');
          }
          final late = [
            for (var i = 0; i < 5; i++) Uri.parse('https://example.com/l$i'),
          ];
          final read = (await disk.entries())
              .firstWhere((entry) => entry.url == urls.first)
              .id;
          var appends = 0;
          var refused = 0;
          _fileOperationHook = (operation, path) async {
            if (operation == 'append' && appends++ == 0) {
              // The records are being added to the index file, and the
              // compaction starts after them: what is stored and removed
              // now waits, and the flush adds it after the compaction (see
              // DiskStore.flush).
              for (final url in late) {
                await cache.getBytes(url);
              }
              expect(await cache.remove('$public'), 1);
              await disk.touch(read, DateTime.utc(2030));
            }
            if (operation == 'rename' && isIndex(path)) {
              refused++;
              throw FileSystemException('Operation not permitted', path);
            }
          };
          addTearDown(() => _fileOperationHook = null);
          await disk.flush();
          // The flush writes once more what reached the store while it
          // wrote (see DiskStore.flush), and does not compact again.
          expect(refused, 1);
          expect(disk.debugIndexOpenForAppend, isTrue);
          // The index file is the one from before: the records that
          // waited were added to it.
          await disk.flush();
          final here = await cache.count();
          final next = nextStart();
          expect(await forB(next, late), everyElement(200));
          expect(await forB(next, [public]), [504]);
          expect(await next.count(), here);
          expect((await usedAt(disk))[read], DateTime.utc(2030));
        });

        test('the times of what is read before and during the attempt that '
            'writes the index anew are found at the next start', () async {
          final cache = await withResponsesOfA();
          final store = disk;
          DiskStore.debugAppendOnly = 0;
          addTearDown(() => DiskStore.debugAppendOnly = null);
          // Enough entries for the rewrite to take more than one step.
          for (var i = 0; i < 600; i++) {
            await cache.getBytes(Uri.parse('https://example.com/n$i'));
          }
          await cache.count();
          await cache.flush();
          expect(store.debugIndexOpenForAppend, isFalse);
          final ids = [for (final entry in await store.entries()) entry.id];
          final before = DateTime.utc(2030);
          final during = DateTime.utc(2031);
          for (final id in ids) {
            await store.touch(id, before);
          }
          var steps = 0;
          DiskStore.debugBetweenCompactionSteps = () async {
            if (steps++ > 0) return;
            // Every other entry is read again between two steps.
            for (var i = 0; i < ids.length; i += 2) {
              await store.touch(ids[i], during);
            }
          };
          addTearDown(() => DiskStore.debugBetweenCompactionSteps = null);
          await cache.flush();
          DiskStore.debugBetweenCompactionSteps = null;
          expect(steps, greaterThan(0));
          expect(store.debugIndexOpenForAppend, isTrue);
          nextStart();
          final used = await usedAt(disk);
          expect(used, hasLength(ids.length));
          expect(
            [for (var i = 0; i < ids.length; i++) used[ids[i]]],
            [for (var i = 0; i < ids.length; i++) i.isEven ? during : before],
          );
        });

        test('the times of what is read before an attempt to write the '
            'index anew that fails are written by the attempt that works, '
            'and found at the next start', () async {
          final cache = await withResponsesOfA();
          final store = disk;
          var appendFails = true;
          var writable = false;
          _fileOperationHook = (operation, path) async {
            if (operation == 'append' && appendFails) {
              appendFails = false;
              throw FileSystemException('No space left on device', path);
            }
            if (operation == 'rename' && isIndex(path) && !writable) {
              throw FileSystemException('No space left on device', path);
            }
          };
          addTearDown(() => _fileOperationHook = null);
          await cache.put('https://example.com/c0', [
            1,
          ], freshFor: const Duration(hours: 1));
          await cache.flush();
          expect(store.debugIndexOpenForAppend, isFalse);
          final ids = [for (final entry in await store.entries()) entry.id];
          final read = DateTime.utc(2030);
          for (final id in ids) {
            await store.touch(id, read);
          }
          // The attempt that fails.
          await cache.flush();
          expect(store.debugIndexOpenForAppend, isFalse);
          writable = true;
          await cache.flush();
          expect(store.debugIndexOpenForAppend, isTrue);
          nextStart();
          final used = await usedAt(disk);
          expect(used, hasLength(ids.length));
          expect(used.values, everyElement(read));
        });

        test('a write to the index file that failed is told as such also '
            'when the handle of the file cannot be closed afterwards, and '
            'the next flush writes the index anew', () async {
          // Not on Windows (the tool of the test).
          if (_skippedOnWindows()) return;
          final cache = await withResponsesOfA();
          final store = disk;
          final since = Uri.parse('https://example.com/since');
          await cache.put('$since', [1], freshFor: const Duration(hours: 1));
          DiskStore.debugAppendOnly = 0;
          addTearDown(() => DiskStore.debugAppendOnly = null);
          refuseClosingOnce();
          await expectLater(
            store.flush(),
            throwsA(
              isA<FileSystemException>().having(
                (error) => error.message,
                'message',
                'No space left on device',
              ),
            ),
          );
          expect(store.debugIndexOpenForAppend, isFalse);
          await store.flush();
          expect(store.debugIndexOpenForAppend, isTrue);
          expect(await forB(nextStart(), [since]), [200]);
        });

        test('a close while the index cannot be written anew tries once to '
            'write it', () async {
          _withoutRetries();
          final cache = await withResponsesOfA();
          var attempts = 0;
          var appendFails = true;
          _fileOperationHook = (operation, path) async {
            if (operation == 'append' && appendFails) {
              appendFails = false;
              throw FileSystemException('No space left on device', path);
            }
            if (operation == 'rename' && isIndex(path)) {
              attempts++;
              throw FileSystemException('No space left on device', path);
            }
          };
          addTearDown(() => _fileOperationHook = null);
          await cache.put('https://example.com/c0', [
            1,
          ], freshFor: const Duration(hours: 1));
          await cache.flush();
          expect(disk.debugIndexOpenForAppend, isFalse);
          expect(attempts, 0);
          await cache.close();
          expect(attempts, 1);
        });

        test('an index file that could not be opened again to add to it, '
            'after a compaction, is written anew by the store itself, with '
            'no change of the store', () async {
          shortestRetry(const Duration(milliseconds: 20));
          final slack = DiskStore.compactionSlack;
          addTearDown(() => DiskStore.compactionSlack = slack);
          final cache = open(
            dir(),
            flushDelay: const Duration(milliseconds: 20),
          );
          final store = disk;
          await cache.getBytes(public);
          await cache.flush();
          // No flush of the store itself is waiting.
          await Future<void>.delayed(const Duration(milliseconds: 100));
          DiskStore.compactionSlack = -100;
          await flushThatLeavesItMarked(store);
          DiskStore.compactionSlack = slack;
          expect(store.debugIndexOpenForAppend, isFalse);
          await writtenAnew(store);
          expect(await forB(nextStart(), [public]), [200]);
        });

        test('after a clear of the store alone that failed, with no flush '
            'of the app after it, the store writes its index anew by '
            'itself once it can', () async {
          shortestRetry(const Duration(milliseconds: 20));
          final cache = open(
            dir(),
            flushDelay: const Duration(milliseconds: 20),
          );
          final store = disk;
          for (final url in urls) {
            await cache.getBytes(url, headers: {'authorization': 'Bearer A'});
          }
          await cache.flush();
          // No flush of the store itself is waiting.
          await Future<void>.delayed(const Duration(milliseconds: 100));
          refuse(deletesAndIndex);
          await expectLater(store.clear(), throwsA(isA<FileSystemException>()));
          _fileOperationHook = null;
          await writtenAnew(store);
          expect(await forB(nextStart()), everyElement(504));
        });

        test('when the directories of the store are made again while the '
            'index cannot be relied on, and the flush of the store itself '
            'found them gone, the store writes its index by itself, with '
            'no change of the store', () async {
          if (_skippedOnWindows()) return;
          shortestRetry(const Duration(milliseconds: 20));
          final cache = open(
            dir(),
            flushDelay: const Duration(milliseconds: 20),
          );
          final store = disk;
          await cache.getBytes(public);
          await cache.flush();
          await cache.put('https://example.com/c0', [
            1,
          ], freshFor: const Duration(hours: 1));
          DiskStore.debugAppendOnly = 0;
          addTearDown(() => DiskStore.debugAppendOnly = null);
          await expectLater(store.flush(), throwsA(isA<FileSystemException>()));
          expect(store.debugIndexOpenForAppend, isFalse);
          // The directory goes before the flush that the store started
          // by itself: that flush finds it gone, and writes nothing.
          dir().deleteSync(recursive: true);
          await Future<void>.delayed(const Duration(milliseconds: 100));
          expect(store.debugIndexOpenForAppend, isFalse);
          // An operation that changes nothing makes the directories again.
          await cache.count();
          await writtenAnew(store);
          final since = Uri.parse('https://example.com/since');
          await cache.getBytes(since);
          await cache.flush();
          expect(await forB(nextStart(), [since]), [200]);
        });

        test('a compaction that was running when the directories of the '
            'store were made again, and the index file could not be opened '
            'afterwards, does not put its file in place: the next start '
            'finds nothing of the user who signed out', () async {
          if (_skippedOnWindows()) return;
          final slack = DiskStore.compactionSlack;
          addTearDown(() => DiskStore.compactionSlack = slack);
          final cache = await withResponsesOfA();
          final store = disk;
          for (var i = 0; i < 600; i++) {
            await cache.getBytes(Uri.parse('https://example.com/n$i'));
          }
          await cache.count();
          await cache.flush();
          expect(store.debugIndexOpenForAppend, isTrue);
          final owner = File('${dir().path}${Platform.pathSeparator}owner');
          var steps = 0;
          int? signedOut;
          DiskStore.debugBetweenCompactionSteps = () async {
            if (steps++ > 0) return;
            // The compaction is between two steps. The owner file is gone:
            // the flush of the sign-out makes the directories again, cannot
            // open the index file, and writes the index anew, without the
            // responses of user A (whose files cannot be deleted).
            DiskStore.compactionSlack = slack;
            owner.deleteSync();
            refuseOpeningOnce();
            refuse(
              (operation, path) => operation == 'delete' && !isIndex(path),
            );
            signedOut = await cache.clearAuthorized();
          };
          addTearDown(() => DiskStore.debugBetweenCompactionSteps = null);
          DiskStore.compactionSlack = -100000;
          await store.flush();
          DiskStore.debugBetweenCompactionSteps = null;
          expect(steps, greaterThan(1));
          expect(signedOut, 3);
          expect(store.debugIndexOpenForAppend, isTrue);
          expect(await forB(cache), everyElement(504));
          // The compaction began from the entries of before the sign-out.
          expect(await forB(nextStart()), everyElement(504));
        });

        test('a listing in progress when the index file cannot be opened '
            'again after a compaction starts again: it has nothing of what '
            'was removed meanwhile', () async {
          // Not on Windows (time: after its 3,000 entries come 1,500
          // removals and a compaction).
          if (_skippedOnWindows()) return;
          final slack = DiskStore.compactionSlack;
          addTearDown(() => DiskStore.compactionSlack = slack);
          final store = DiskStore(
            dir(),
            maxBytes: 1 << 20,
            flushDelay: const Duration(hours: 1),
            onError: (error, _) => errors.add(error),
          );
          addTearDown(store.close);
          // Enough entries for several slices of the listing.
          const count = 3000;
          await _putSmallEntries(store, count);
          await store.flush();
          // Every other entry, so that some are among those that the
          // listing has seen when they are removed.
          final removed = {for (var i = 0; i < count; i += 2) 'id$i'};
          Future<List<CacheEntry>>? listing;
          var listed = false;
          bool? inProgress;
          DiskStore.debugBeforeIndexOpens = () async {
            if (inProgress != null) return;
            // The compaction has put its file in place. A listing starts,
            // and is between two slices when the file cannot be opened.
            listing = store.entries();
            unawaited(listing!.whenComplete(() => listed = true));
            // (Two turns of the event loop: the listing takes the
            // positions of the entries, and then builds a first slice.)
            await Future<void>(() {});
            await Future<void>(() {});
            inProgress = !listed;
            // Entries are removed, some of which the listing has seen.
            for (final id in removed) {
              unawaited(store.remove(id));
            }
            throw FileSystemException('Too many open files', index().path);
          };
          addTearDown(() => DiskStore.debugBeforeIndexOpens = null);
          DiskStore.compactionSlack = -100000;
          await store.flush();
          DiskStore.compactionSlack = slack;
          expect(inProgress, isTrue);
          // The flush wrote the index anew once more, after the file was
          // marked (see DiskStore.flush).
          expect(store.debugIndexOpenForAppend, isTrue);
          final ids = {for (final entry in await listing!) entry.id};
          expect(ids.intersection(removed), isEmpty);
          expect(ids, hasLength(count - removed.length));
        });

        test('a close while the index cannot be written anew, whose attempt '
            'works and whose write after it fails, writes the index anew '
            'once more: what was removed meanwhile is not found at the next '
            'start', () async {
          final cache = await withResponsesOfA();
          final store = disk;
          DiskStore.debugAppendOnly = 0;
          addTearDown(() => DiskStore.debugAppendOnly = null);
          // Enough entries for the rewrite to take more than one step.
          for (var i = 0; i < 600; i++) {
            await cache.getBytes(Uri.parse('https://example.com/n$i'));
          }
          await cache.count();
          await cache.flush();
          expect(store.debugIndexOpenForAppend, isFalse);
          final victim = (await store.entries())
              .firstWhere((entry) => entry.url == public)
              .id;
          var steps = 0;
          var written = 0;
          DiskStore.debugBetweenCompactionSteps = () async {
            if (steps++ > 0) return;
            // During the attempt of the close: a response is removed (its
            // files cannot be deleted), and the write of its record, after
            // the new index file is in place, fails.
            _fileOperationHook = (operation, path) async {
              if (operation == 'rename' && isIndex(path)) written++;
              if (operation == 'delete' && !isIndex(path)) {
                throw FileSystemException('Operation not permitted', path);
              }
            };
            await store.remove(victim);
            DiskStore.debugAppendOnly = 0;
          };
          addTearDown(() => DiskStore.debugBetweenCompactionSteps = null);
          addTearDown(() => _fileOperationHook = null);
          await cache.close();
          DiskStore.debugBetweenCompactionSteps = null;
          _fileOperationHook = null;
          expect(steps, greaterThan(0));
          expect(DiskStore.debugAppendOnly, isNull);
          // The index was written anew twice, and no third time.
          expect(written, 2);
          expect(await forB(open(dir()), [public]), [504]);
        });

        test('a close while the index cannot be written anew leaves no '
            'timer of the store behind', () async {
          _withoutRetries();
          final timers = <(Timer, Duration)>[];
          await _recordingTimers(timers, () async {
            // After its first attempt the store waits 300 ms.
            shortestRetry(const Duration(milliseconds: 300));
            final store = DiskStore(
              dir(),
              maxBytes: 1 << 20,
              flushDelay: const Duration(milliseconds: 20),
              onError: (error, _) => errors.add(error),
            );
            await _putSmallEntries(store, 1);
            await store.flush();
            var attempts = 0;
            var appendFails = true;
            _fileOperationHook = (operation, path) async {
              if (operation == 'append' && appendFails) {
                appendFails = false;
                throw FileSystemException('No space left on device', path);
              }
              if (operation == 'rename' && isIndex(path)) {
                attempts++;
                throw FileSystemException('No space left on device', path);
              }
            };
            addTearDown(() => _fileOperationHook = null);
            await store.touch('id0', DateTime.utc(2030));
            await expectLater(
              store.flush(),
              throwsA(isA<FileSystemException>()),
            );
            // An attempt of the store itself failed, and has started
            // the next one, which waits.
            final watch = Stopwatch()..start();
            while (!timers.any((timer) => timer.$2.inMilliseconds == 300) &&
                watch.elapsed < const Duration(seconds: 5)) {
              await Future<void>.delayed(const Duration(milliseconds: 5));
            }
            expect(attempts, 1);
            // The close makes one more attempt, which fails too.
            await store.close();
            expect(attempts, 2);
          });
          expect(timers, isNotEmpty);
          expect(timers.where((timer) => timer.$1.isActive), isEmpty);
        });

        /// Makes the owner file of the store unreadable, until the
        /// function that this returns is called.
        void Function() unreadableOwner() {
          final owner = '${dir().path}${Platform.pathSeparator}owner';
          Process.runSync('chmod', ['000', owner]);
          var readable = false;
          void restore() {
            if (readable) return;
            readable = true;
            Process.runSync('chmod', ['600', owner]);
          }

          addTearDown(restore);
          return restore;
        }

        /// How many flushes could not tell whose the directory is.
        int ownerFailures() => logs
            .where((log) => log.message.contains('could not be checked'))
            .length;

        /// Waits until [done] holds, for five seconds at most.
        Future<void> until(bool Function() done) async {
          final watch = Stopwatch()..start();
          while (!done() && watch.elapsed < const Duration(seconds: 5)) {
            await Future<void>.delayed(const Duration(milliseconds: 7));
          }
          expect(done(), isTrue);
        }

        /// A store that flushes by itself after [delay], whose log goes
        /// to [logs].
        DiskStore flushingAfter(Duration delay) {
          final store = DiskStore(
            dir(),
            maxBytes: 1 << 20,
            flushDelay: delay,
            onLog: logs.add,
            onError: (error, _) => errors.add(error),
          );
          addTearDown(store.close);
          return store;
        }

        /// The durations, in milliseconds, of the timers of [timers] that
        /// last one of [durations]: those of the flushes of a store whose
        /// intervals are these (the waits of the tests are others).
        List<int> lasting(List<(Timer, Duration)> timers, Set<int> durations) =>
            [
              for (final (_, duration) in timers)
                if (durations.contains(duration.inMilliseconds))
                  duration.inMilliseconds,
            ];

        test(
          'while nothing fails, the store starts one flush of its own '
          'for the changes of an interval, and none after a flush of the '
          'app: its timers and its writes are those of the changes',
          () async {
            const delay = Duration(milliseconds: 40);
            final timers = <(Timer, Duration)>[];
            await _recordingTimers(timers, () async {
              final store = flushingAfter(delay);
              var appends = 0;
              Future<void> Function()? during;
              DiskStore.debugBeforeIndexAppend = (path) async {
                appends++;
                final change = during;
                during = null;
                await change?.call();
              };
              addTearDown(() => DiskStore.debugBeforeIndexAppend = null);
              (int, int) timersAndWrites() =>
                  (lasting(timers, {delay.inMilliseconds}).length, appends);
              Future<void> settled() =>
                  Future<void>.delayed(const Duration(milliseconds: 190));
              // Three responses stored at the same time: one flush.
              await _putSmallEntries(store, 3);
              await settled();
              expect(timersAndWrites(), (1, 1));
              // A read alone.
              await store.touch('id0', DateTime.utc(2030));
              await settled();
              expect(timersAndWrites(), (2, 2));
              // A flush of the app takes over the one that waits. What is
              // stored during it, it writes too, once more (see
              // DiskStore.flush): the flush of the store that it started
              // finds nothing to write.
              await store.touch('id1', DateTime.utc(2030));
              during = () => _putSmallEntries(store, 1);
              await store.flush();
              expect(timersAndWrites(), (4, 4));
              await settled();
              expect(timersAndWrites(), (4, 4));
              // The same with a read alone during it.
              await store.touch('id1', DateTime.utc(2031));
              during = () => store.touch('id2', DateTime.utc(2031));
              await store.flush();
              expect(timersAndWrites(), (6, 6));
              await settled();
              expect(timersAndWrites(), (6, 6));
              // With nothing during it: no flush of the store afterwards.
              await store.touch('id1', DateTime.utc(2032));
              await store.flush();
              await settled();
              expect(timersAndWrites(), (7, 7));
              // And a flush of the app with nothing to write starts none.
              await store.flush();
              await settled();
              expect(timersAndWrites(), (7, 7));
              await store.close();
            });
            expect(timers.where((timer) => timer.$1.isActive), isEmpty);
          },
        );

        test(
          'while the index cannot be relied on, a flush of the store '
          'itself that cannot tell whose the directory is starts the next '
          'one: the store writes its index anew by itself once it can',
          () async {
            if (_skippedOnWindows()) return;
            shortestRetry(const Duration(milliseconds: 20));
            final cache = open(
              dir(),
              flushDelay: const Duration(milliseconds: 20),
            );
            final store = disk;
            for (final url in urls) {
              await cache.getBytes(url, headers: {'authorization': 'Bearer A'});
            }
            await cache.flush();
            // No flush of the store itself is waiting.
            await Future<void>.delayed(const Duration(milliseconds: 100));
            refuse(deletesAndIndex);
            await expectLater(
              store.clear(),
              throwsA(isA<FileSystemException>()),
            );
            // The flush that the store starts for it cannot read the owner
            // file.
            final readable = unreadableOwner();
            await until(() => ownerFailures() > 0);
            expect(store.debugIndexOpenForAppend, isFalse);
            // Everything works again, and nothing changes the store.
            readable();
            _fileOperationHook = null;
            await writtenAnew(store);
            expect(await forB(nextStart()), everyElement(504));
          },
        );

        test('an attempt to write the index anew that a clear stops, when '
            'that clear fails because it cannot tell whose the directory '
            'is, is made again by the store itself', () async {
          if (_skippedOnWindows()) return;
          shortestRetry(const Duration(milliseconds: 20));
          final store = flushingAfter(const Duration(milliseconds: 20));
          // Enough entries for the rewrite to take more than one step.
          await _putSmallEntries(store, 600);
          await store.flush();
          await Future<void>.delayed(const Duration(milliseconds: 100));
          DiskStore.debugAppendOnly = 0;
          addTearDown(() => DiskStore.debugAppendOnly = null);
          var steps = 0;
          Object? clearFailure;
          DiskStore.debugBetweenCompactionSteps = () async {
            if (steps++ > 0) return;
            // The attempt of the store itself is between two steps.
            final readable = unreadableOwner();
            try {
              await store.clear();
            } on Object catch (error) {
              clearFailure = error;
            }
            readable();
          };
          addTearDown(() => DiskStore.debugBetweenCompactionSteps = null);
          await store.touch('id0', DateTime.utc(2030));
          await expectLater(store.flush(), throwsA(isA<FileSystemException>()));
          expect(store.debugIndexOpenForAppend, isFalse);
          await until(() => steps > 0);
          await writtenAnew(store);
          expect(clearFailure, isA<FileSystemException>());
          expect(await store.entryCount(), 600);
        });

        test('a sign-out whose flush cannot tell whose the directory is, '
            'and whose deletes fail: the store writes the removals by '
            'itself once it can, with no change of the store', () async {
          if (_skippedOnWindows()) return;
          shortestRetry(const Duration(milliseconds: 20));
          final cache = open(
            dir(),
            flushDelay: const Duration(milliseconds: 20),
          );
          final store = disk;
          for (final url in urls) {
            await cache.getBytes(url, headers: {'authorization': 'Bearer A'});
          }
          await cache.flush();
          // No flush of the store itself is waiting.
          await Future<void>.delayed(const Duration(milliseconds: 100));
          final size = index().lengthSync();
          final readable = unreadableOwner();
          refuse((operation, path) => operation == 'delete' && !isIndex(path));
          expect(await cache.clearAuthorized(), 3);
          // The index file is as it was, and can be relied on: the
          // records of the removals wait.
          expect(store.debugIndexOpenForAppend, isTrue);
          expect(index().lengthSync(), size);
          // The store flushes again by itself, and still cannot read the
          // owner file (the flush of the sign-out, which failed, started
          // the next one itself).
          await until(() => ownerFailures() >= 2);
          expect(index().lengthSync(), size);
          // The owner file can be read again (the files still cannot be
          // deleted, so that the index alone decides what the next start
          // finds), and nothing changes the store.
          readable();
          await until(() => index().lengthSync() > size);
          expect(await forB(nextStart()), everyElement(504));
        });

        test('a store that cannot tell whose its directory is tries its '
            'flush again by itself at the intervals that double, and then '
            'waits for the next change; a flush that worked makes the '
            'interval the usual one again', () async {
          if (_skippedOnWindows()) return;
          shortestRetry(const Duration(milliseconds: 1));
          final limit = DiskStore.debugIndexRetryLimit;
          DiskStore.debugIndexRetryLimit = const Duration(milliseconds: 200);
          addTearDown(() => DiskStore.debugIndexRetryLimit = limit);
          final timers = <(Timer, Duration)>[];
          List<int> ofTheStore() => lasting(timers, {25, 50, 100, 200});
          await _recordingTimers(timers, () async {
            final store = flushingAfter(const Duration(milliseconds: 25));
            await _putSmallEntries(store, 1);
            await store.flush();
            await Future<void>.delayed(const Duration(milliseconds: 90));
            timers.clear();
            final readable = unreadableOwner();
            // Something waits to be written.
            await store.touch('id0', DateTime.utc(2030));
            await Future<void>.delayed(const Duration(milliseconds: 1201));
            // After 25, 50, 100 and 200 ms: four flushes, and no fifth.
            expect(ofTheStore(), [25, 50, 100, 200]);
            expect(ownerFailures(), 4);
            // A change: one more, after the longest interval, and none
            // after it.
            await store.touch('id0', DateTime.utc(2031));
            await Future<void>.delayed(const Duration(milliseconds: 901));
            expect(ofTheStore(), [25, 50, 100, 200, 200]);
            expect(ownerFailures(), 5);
            // The owner file can be read again. The next change is
            // written after the longest interval, once more, and the
            // change after it after the usual one.
            readable();
            final size = index().lengthSync();
            await store.touch('id0', DateTime.utc(2032));
            await until(() => index().lengthSync() > size);
            // (The flush ends a moment after its write.)
            await Future<void>.delayed(const Duration(milliseconds: 90));
            expect(ofTheStore(), [25, 50, 100, 200, 200, 200]);
            await store.touch('id0', DateTime.utc(2033));
            expect(ofTheStore(), [25, 50, 100, 200, 200, 200, 25]);
            await store.close();
          });
          expect(ownerFailures(), 5);
        });

        test('a clear that succeeds while the store waits longer and longer '
            'for an index that cannot be written anew makes the interval '
            'the usual one again', () async {
          shortestRetry(const Duration(milliseconds: 1));
          final limit = DiskStore.debugIndexRetryLimit;
          DiskStore.debugIndexRetryLimit = const Duration(milliseconds: 400);
          addTearDown(() => DiskStore.debugIndexRetryLimit = limit);
          final timers = <(Timer, Duration)>[];
          List<int> ofTheStore() => lasting(timers, {25, 50, 100, 200, 400});
          await _recordingTimers(timers, () async {
            final store = flushingAfter(const Duration(milliseconds: 25));
            await _putSmallEntries(store, 1);
            await store.flush();
            await Future<void>.delayed(const Duration(milliseconds: 90));
            timers.clear();
            var appendFails = true;
            _fileOperationHook = (operation, path) async {
              if (operation == 'append' && appendFails) {
                appendFails = false;
                throw FileSystemException('No space left on device', path);
              }
              if (operation == 'rename' && isIndex(path)) {
                throw FileSystemException('No space left on device', path);
              }
            };
            addTearDown(() => _fileOperationHook = null);
            await store.touch('id0', DateTime.utc(2030));
            // The change, the mark, and two attempts that failed: the
            // third waits 100 ms.
            await until(() => ofTheStore().length == 4);
            expect(ofTheStore(), [25, 25, 50, 100]);
            // Everything works again, and the app clears the store.
            _fileOperationHook = null;
            await store.clear();
            expect(store.debugIndexOpenForAppend, isTrue);
            await _putSmallEntries(store, 1);
            expect(ofTheStore(), [25, 25, 50, 100, 25]);
            await store.close();
          });
        });

        test('a flush that cannot tell whose the directory is starts no '
            'flush of the store when nothing waits to be written', () async {
          if (_skippedOnWindows()) return;
          // (A flush that it started would come after 50 ms.)
          shortestRetry(const Duration(milliseconds: 1));
          final timers = <(Timer, Duration)>[];
          await _recordingTimers(timers, () async {
            final store = flushingAfter(const Duration(milliseconds: 25));
            await _putSmallEntries(store, 1);
            await store.flush();
            await Future<void>.delayed(const Duration(milliseconds: 90));
            timers.clear();
            final readable = unreadableOwner();
            await expectLater(
              store.flush(),
              throwsA(isA<FileSystemException>()),
            );
            await Future<void>.delayed(const Duration(milliseconds: 90));
            expect(ownerFailures(), 1);
            expect(lasting(timers, {25, 50}), isEmpty);
            readable();
            await store.close();
          });
        });

        for (final marked in [true, false]) {
          test('a flush of the app that takes over the flush that the '
              'store had waiting, and fails (${marked ? 'the index cannot '
                        'be written anew' : 'the owner file cannot be read'}), '
              'leaves the store its flush: the store tries once more, '
              'and no flush of the app starts one after that', () async {
            // Not on Windows: the second form makes the owner file
            // unreadable with a file mode. The first form, which shares
            // this body, was not run there.
            if (_skippedOnWindows()) return;
            shortestRetry(const Duration(milliseconds: 1));
            final limit = DiskStore.debugIndexRetryLimit;
            DiskStore.debugIndexRetryLimit = const Duration(milliseconds: 300);
            addTearDown(() => DiskStore.debugIndexRetryLimit = limit);
            final timers = <(Timer, Duration)>[];
            List<int> ofTheStore() => lasting(timers, {25, 50, 100, 200, 300});
            await _recordingTimers(timers, () async {
              final store = flushingAfter(const Duration(milliseconds: 25));
              await _putSmallEntries(store, 1);
              await store.flush();
              await Future<void>.delayed(const Duration(milliseconds: 90));
              timers.clear();
              var attempts = 0;
              void Function() readable = () {};
              if (marked) {
                var appendFails = true;
                _fileOperationHook = (operation, path) async {
                  if (operation == 'append' && appendFails) {
                    appendFails = false;
                    throw FileSystemException('No space left on device', path);
                  }
                  if (operation == 'rename' && isIndex(path)) {
                    attempts++;
                    throw FileSystemException('No space left on device', path);
                  }
                };
                addTearDown(() => _fileOperationHook = null);
              } else {
                readable = unreadableOwner();
              }
              int failures() => marked ? attempts : ownerFailures();
              Future<void> flushOfTheApp() async {
                try {
                  await store.flush();
                } on Object {
                  // Expected.
                }
              }

              await store.touch('id0', DateTime.utc(2030));
              // The store by itself: four flushes that fail, after 25,
              // 50, 100 and 200 ms (with a write that fails, a flush
              // first marks the index, after 25 ms too).
              final byItself = [if (marked) 25, 25, 50, 100, 200, 300];
              // (Until the fourth of them has started the flush after
              // the longest interval: the count alone comes earlier.)
              await until(() => ofTheStore().length == byItself.length);
              expect(ofTheStore(), byItself);
              expect(failures(), 4);
              // The flush after the longest interval waits. The app
              // flushes: that attempt fails after the longest interval.
              await flushOfTheApp();
              expect(failures(), 5);
              // The store has its flush again, tries once more, and stops.
              await Future<void>.delayed(const Duration(milliseconds: 1001));
              expect(failures(), 6);
              expect(ofTheStore(), [...byItself, 300]);
              // No flush of the store waits now: a flush of the app
              // starts none.
              await flushOfTheApp();
              expect(failures(), 7);
              await Future<void>.delayed(const Duration(milliseconds: 601));
              expect(failures(), 7);
              expect(ofTheStore(), [...byItself, 300]);
              readable();
              await store.close();
            });
          });
        }

        test('a flush that waited for the index while the write of another '
            'failed writes it anew, and a sign-out between two steps of that '
            'write leaves nothing for the next start', () async {
          final slack = DiskStore.compactionSlack;
          addTearDown(() => DiskStore.compactionSlack = slack);
          final cache = await withResponsesOfA();
          final store = disk;
          for (var i = 0; i < 600; i++) {
            await cache.getBytes(Uri.parse('https://example.com/n$i'));
          }
          await cache.count();
          await cache.flush();
          // Something waits to be written.
          await cache.getBytes(Uri.parse('https://example.com/more'));
          await cache.count();
          // The files of the responses of user A cannot be deleted: the
          // index alone decides what the next start finds.
          refuse((operation, path) => operation == 'delete' && !isIndex(path));
          Future<void>? second;
          DiskStore.debugBeforeIndexAppend = (path) async {
            DiskStore.debugBeforeIndexAppend = null;
            // A second flush starts while the first one writes, and waits
            // for the index. Then the write fails.
            final waits = Completer<void>();
            DiskStore.debugFlushWaitsForIndexLock = () async {
              DiskStore.debugFlushWaitsForIndexLock = null;
              waits.complete();
            };
            second = store.flush();
            await waits.future;
            throw FileSystemException('No space left on device', path);
          };
          addTearDown(() {
            DiskStore.debugBeforeIndexAppend = null;
            DiskStore.debugFlushWaitsForIndexLock = null;
          });
          var steps = 0;
          Future<int>? signedOut;
          DiskStore.debugBetweenCompactionSteps = () async {
            if (steps++ > 0) return;
            // The second flush writes the index anew. The user signs out
            // between two of its steps: the flush of the sign-out waits
            // for that write, and adds the removal to the index after it.
            DiskStore.compactionSlack = slack;
            signedOut = cache.clearAuthorized();
          };
          addTearDown(() => DiskStore.debugBetweenCompactionSteps = null);
          // Many records for the entries: a flush would compact.
          DiskStore.compactionSlack = -100000;
          await expectLater(store.flush(), throwsA(isA<FileSystemException>()));
          await second;
          expect(steps, greaterThan(0));
          expect(store.debugIndexOpenForAppend, isTrue);
          DiskStore.debugBetweenCompactionSteps = null;
          DiskStore.compactionSlack = slack;
          expect(await signedOut, 3);
          expect(await forB(cache), everyElement(504));
          expect(await forB(nextStart(withoutMark: true)), everyElement(504));
        });

        test('no compaction starts while the index cannot be relied on: a '
            'flush that the store started by itself, and that waited for the '
            'index while the write of another failed, starts none', () async {
          final slack = DiskStore.compactionSlack;
          addTearDown(() => DiskStore.compactionSlack = slack);
          // (The flush that the store starts once the index is marked
          // comes after flushDelay: after the checks below.)
          final cache = open(dir(), flushDelay: const Duration(seconds: 1));
          final store = disk;
          for (var i = 0; i < 600; i++) {
            await cache.getBytes(Uri.parse('https://example.com/n$i'));
          }
          await cache.count();
          await cache.flush();
          // Something waits to be written.
          await cache.getBytes(Uri.parse('https://example.com/more'));
          await cache.count();
          final read = (await store.entries()).first.id;
          DiskStore.debugBeforeIndexAppend = (path) async {
            DiskStore.debugBeforeIndexAppend = null;
            // A read while the flush of the app writes: the store starts
            // a flush for it, which waits for the index. Then the write
            // fails.
            final waits = Completer<void>();
            DiskStore.debugFlushWaitsForIndexLock = () async {
              DiskStore.debugFlushWaitsForIndexLock = null;
              waits.complete();
            };
            await store.touch(read, DateTime.utc(2030));
            await waits.future;
            throw FileSystemException('No space left on device', path);
          };
          var steps = 0;
          DiskStore.debugBetweenCompactionSteps = () async => steps++;
          addTearDown(() {
            DiskStore.debugBeforeIndexAppend = null;
            DiskStore.debugFlushWaitsForIndexLock = null;
            DiskStore.debugBetweenCompactionSteps = null;
          });
          // Many records for the entries: a flush would compact.
          DiskStore.compactionSlack = -100000;
          await expectLater(store.flush(), throwsA(isA<FileSystemException>()));
          // The flush of the store has the index lock after the failure,
          // and ends without touching a file: a few turns.
          await pumpEventQueue();
          // That flush started no compaction (it would have put the
          // entries of this moment in place of the index written anew
          // later), and the index stays marked.
          expect(steps, 0);
          expect(store.debugIndexOpenForAppend, isFalse);
          DiskStore.debugBetweenCompactionSteps = null;
          DiskStore.compactionSlack = slack;
          await cache.flush();
          expect(store.debugIndexOpenForAppend, isTrue);
          expect(await nextStart().count(), 601);
        });

        test('an index that is written anew and cannot be opened again to '
            'add to it: the store tries at the intervals that double, and '
            'then waits for the next change, as for an index that cannot '
            'be written', () async {
          shortestRetry(const Duration(milliseconds: 1));
          final limit = DiskStore.debugIndexRetryLimit;
          DiskStore.debugIndexRetryLimit = const Duration(milliseconds: 200);
          addTearDown(() => DiskStore.debugIndexRetryLimit = limit);
          final timers = <(Timer, Duration)>[];
          List<int> ofTheStore() => lasting(timers, {25, 50, 100, 200});
          await _recordingTimers(timers, () async {
            final store = flushingAfter(const Duration(milliseconds: 25));
            await _putSmallEntries(store, 5);
            await store.flush();
            await Future<void>.delayed(const Duration(milliseconds: 90));
            timers.clear();
            var placed = 0;
            var appendFails = true;
            _fileOperationHook = (operation, path) async {
              if (operation == 'append' && appendFails) {
                appendFails = false;
                throw FileSystemException('No space left on device', path);
              }
              if (operation == 'rename' && isIndex(path)) placed++;
            };
            addTearDown(() => _fileOperationHook = null);
            // From now on the index file cannot be opened to add to it.
            DiskStore.debugBeforeIndexOpens = () async {
              throw FileSystemException('Too many open files', index().path);
            };
            addTearDown(() => DiskStore.debugBeforeIndexOpens = null);
            await store.touch('id0', DateTime.utc(2030));
            await Future<void>.delayed(const Duration(milliseconds: 1501));
            // The change, the mark, and four attempts: each puts a whole
            // index in place; none after the longest interval.
            expect(ofTheStore(), [25, 25, 50, 100, 200]);
            expect(placed, 4);
            expect(timers.where((timer) => timer.$1.isActive), isEmpty);
            // A change: one more attempt, after the longest interval.
            await store.remove('id1');
            // (Longer than needed: a slow runner, and no attempt comes
            // after the one that followed the longest interval.)
            await Future<void>.delayed(const Duration(milliseconds: 3000));
            expect(ofTheStore(), [25, 25, 50, 100, 200, 200]);
            expect(placed, 5);
            // Each of these files is whole: what a next start finds.
            final killed = killedAtOnce();
            DiskStore.debugBeforeIndexOpens = null;
            _fileOperationHook = null;
            final next = DiskStore(killed, maxBytes: 1 << 20);
            addTearDown(next.close);
            expect(
              {for (final entry in await next.entries()) entry.id},
              {'id0', 'id2', 'id3', 'id4'},
            );
            await store.close();
          });
        });

        test(
          'an index that is marked while a flush of the store waits '
          'after a longer interval has that flush after the usual one',
          () async {
            if (_skippedOnWindows()) return;
            shortestRetry(const Duration(milliseconds: 1));
            final limit = DiskStore.debugIndexRetryLimit;
            DiskStore.debugIndexRetryLimit = const Duration(milliseconds: 200);
            addTearDown(() => DiskStore.debugIndexRetryLimit = limit);
            final timers = <(Timer, Duration)>[];
            List<int> ofTheStore() => lasting(timers, {25, 50, 100, 200});
            await _recordingTimers(timers, () async {
              final store = flushingAfter(const Duration(milliseconds: 25));
              await _putSmallEntries(store, 2);
              await store.flush();
              await Future<void>.delayed(const Duration(milliseconds: 90));
              timers.clear();
              final readable = unreadableOwner();
              await store.touch('id0', DateTime.utc(2030));
              await Future<void>.delayed(const Duration(milliseconds: 1201));
              expect(ofTheStore(), [25, 50, 100, 200]);
              readable();
              timers.clear();
              var attempts = 0;
              var appendFails = true;
              _fileOperationHook = (operation, path) async {
                if (operation == 'append' && appendFails) {
                  appendFails = false;
                  // A read comes while the write is in progress: the store
                  // starts a flush for it, after the longest interval. Then
                  // the write fails, which marks the index.
                  await store.touch('id1', DateTime.utc(2031));
                  throw FileSystemException('No space left on device', path);
                }
                if (operation == 'rename' && isIndex(path)) {
                  attempts++;
                  throw FileSystemException('No space left on device', path);
                }
              };
              addTearDown(() => _fileOperationHook = null);
              await store.touch('id0', DateTime.utc(2031));
              await Future<void>.delayed(const Duration(milliseconds: 1701));
              // The change and the read after 200 ms; the flush of the read
              // is set again, after 25 ms, when the index is marked; then
              // 50, 100 and 200 ms.
              expect(ofTheStore(), [200, 200, 25, 50, 100, 200]);
              expect(attempts, 4);
              _fileOperationHook = null;
              await store.close();
            });
          },
        );

        test('an index that is marked while a flush of the store waits '
            'after the usual interval leaves that flush as it is', () async {
          final slack = DiskStore.compactionSlack;
          addTearDown(() => DiskStore.compactionSlack = slack);
          final timers = <(Timer, Duration)>[];
          List<int> ofTheStore() => lasting(timers, {25, 50});
          await _recordingTimers(timers, () async {
            final store = flushingAfter(const Duration(milliseconds: 25));
            await _putSmallEntries(store, 3);
            await store.flush();
            await Future<void>.delayed(const Duration(milliseconds: 90));
            timers.clear();
            var refused = false;
            DiskStore.debugBeforeIndexOpens = () async {
              if (refused) return;
              refused = true;
              // A compaction has put its file in place. A read comes: the
              // store starts a flush for it. Then the index file cannot be
              // opened, which marks it.
              await store.touch('id0', DateTime.utc(2030));
              throw FileSystemException('Too many open files', index().path);
            };
            addTearDown(() => DiskStore.debugBeforeIndexOpens = null);
            DiskStore.compactionSlack = -100000;
            // A change: the flush that the store starts for it compacts.
            // (Not a flush of the app, which would write the index anew at
            // once: see DiskStore.flush.)
            await store.touch('id1', DateTime.utc(2030));
            final watch = Stopwatch()..start();
            while (!refused && watch.elapsed < const Duration(seconds: 5)) {
              await Future<void>.delayed(const Duration(milliseconds: 1));
            }
            DiskStore.compactionSlack = slack;
            expect(refused, isTrue);
            // The hook throws after the read that it awaits: the store
            // marks the index once that failure reaches it, a turn later.
            await Future<void>.delayed(Duration.zero);
            expect(store.debugIndexOpenForAppend, isFalse);
            // The flush of the change, and the one flush that the read
            // started: not started again.
            expect(ofTheStore(), [25, 25]);
            await writtenAnew(store);
            await store.close();
          });
        });

        test('a clear that fails while the index is marked already leaves '
            'the interval of the attempts as it is', () async {
          _withoutRetries();
          shortestRetry(const Duration(milliseconds: 1));
          final limit = DiskStore.debugIndexRetryLimit;
          DiskStore.debugIndexRetryLimit = const Duration(milliseconds: 400);
          addTearDown(() => DiskStore.debugIndexRetryLimit = limit);
          final timers = <(Timer, Duration)>[];
          List<int> ofTheStore() => lasting(timers, {25, 50, 100, 200, 400});
          await _recordingTimers(timers, () async {
            final store = flushingAfter(const Duration(milliseconds: 25));
            await _putSmallEntries(store, 1);
            await store.flush();
            await Future<void>.delayed(const Duration(milliseconds: 90));
            timers.clear();
            var appendFails = true;
            _fileOperationHook = (operation, path) async {
              if (operation == 'append' && appendFails) {
                appendFails = false;
                throw FileSystemException('No space left on device', path);
              }
              if (operation == 'rename' && isIndex(path)) {
                throw FileSystemException('No space left on device', path);
              }
            };
            addTearDown(() => _fileOperationHook = null);
            await store.touch('id0', DateTime.utc(2030));
            // The change, the mark, and two attempts that failed: the
            // third waits 100 ms.
            await until(() => ofTheStore().length == 4);
            expect(ofTheStore(), [25, 25, 50, 100]);
            // A clear, which cannot write its empty index either: the
            // index is marked again, and the store waits 100 ms as before.
            await expectLater(
              store.clear(),
              throwsA(isA<FileSystemException>()),
            );
            expect(ofTheStore(), [25, 25, 50, 100, 100]);
            _fileOperationHook = null;
            await store.close();
          });
        });

        test('a close while the index cannot be written anew, whose attempt '
            'puts the index in place and cannot open it, flushes once: the '
            'file is whole, and the next start finds everything', () async {
          final store = flushingAfter(const Duration(hours: 1));
          await _putSmallEntries(store, 5);
          await store.flush();
          DiskStore.debugAppendOnly = 0;
          addTearDown(() => DiskStore.debugAppendOnly = null);
          await store.touch('id0', DateTime.utc(2030));
          await expectLater(store.flush(), throwsA(isA<FileSystemException>()));
          expect(store.debugIndexOpenForAppend, isFalse);
          await store.remove('id1');
          var placed = 0;
          _fileOperationHook = (operation, path) async {
            if (operation == 'rename' && isIndex(path)) placed++;
          };
          addTearDown(() => _fileOperationHook = null);
          DiskStore.debugBeforeIndexOpens = () async {
            throw FileSystemException('Too many open files', index().path);
          };
          addTearDown(() => DiskStore.debugBeforeIndexOpens = null);
          await store.close();
          expect(placed, 1);
          DiskStore.debugBeforeIndexOpens = null;
          _fileOperationHook = null;
          final next = DiskStore(dir(), maxBytes: 1 << 20);
          addTearDown(next.close);
          expect(
            {for (final entry in await next.entries()) entry.id},
            {'id0', 'id2', 'id3', 'id4'},
          );
        });

        test('an index that is marked after flushes that could not tell '
            'whose the directory is: the attempts to write it anew start '
            'at the usual interval', () async {
          if (_skippedOnWindows()) return;
          shortestRetry(const Duration(milliseconds: 1));
          final limit = DiskStore.debugIndexRetryLimit;
          DiskStore.debugIndexRetryLimit = const Duration(milliseconds: 200);
          addTearDown(() => DiskStore.debugIndexRetryLimit = limit);
          final timers = <(Timer, Duration)>[];
          List<int> ofTheStore() => lasting(timers, {25, 50, 100, 200});
          await _recordingTimers(timers, () async {
            final store = flushingAfter(const Duration(milliseconds: 25));
            await _putSmallEntries(store, 1);
            await store.flush();
            await Future<void>.delayed(const Duration(milliseconds: 90));
            timers.clear();
            final readable = unreadableOwner();
            await store.touch('id0', DateTime.utc(2030));
            await Future<void>.delayed(const Duration(milliseconds: 1201));
            // The flushes of the store itself have ended, at the longest
            // interval.
            expect(ofTheStore(), [25, 50, 100, 200]);
            // The owner file can be read again. The next change is
            // flushed after the longest interval, and its write fails.
            readable();
            timers.clear();
            var attempts = 0;
            var appendFails = true;
            _fileOperationHook = (operation, path) async {
              if (operation == 'append' && appendFails) {
                appendFails = false;
                throw FileSystemException('No space left on device', path);
              }
              if (operation == 'rename' && isIndex(path)) {
                attempts++;
                throw FileSystemException('No space left on device', path);
              }
            };
            addTearDown(() => _fileOperationHook = null);
            await store.touch('id0', DateTime.utc(2031));
            await Future<void>.delayed(const Duration(milliseconds: 1701));
            // The change after 200 ms; then the index is marked, and the
            // attempts come after 25, 50, 100 and 200 ms.
            expect(ofTheStore(), [200, 25, 50, 100, 200]);
            expect(attempts, 4);
            _fileOperationHook = null;
            await store.close();
          });
        });

        /// A store with [count] small entries written, whose index is
        /// marked by a write that failed, and that flushes by itself after
        /// an hour.
        Future<DiskStore> markedStore(int count) async {
          final store = flushingAfter(const Duration(hours: 1));
          await _putSmallEntries(store, count);
          await store.flush();
          DiskStore.debugAppendOnly = 0;
          addTearDown(() => DiskStore.debugAppendOnly = null);
          await store.touch('id0', DateTime.utc(2030));
          await expectLater(store.flush(), throwsA(isA<FileSystemException>()));
          expect(store.debugIndexOpenForAppend, isFalse);
          return store;
        }

        /// The ids of the entries that a store finds when it opens [of]
        /// (a copy of the directory as it is now, by default).
        Future<Set<String>> idsAtNextStart([Directory? of]) async {
          final hook = DiskStore.debugBeforeFileOperation;
          _fileOperationHook = null;
          final next = DiskStore(of ?? killedAtOnce(), maxBytes: 1 << 20);
          final ids = {for (final entry in await next.entries()) entry.id};
          await next.close();
          _fileOperationHook = hook;
          return ids;
        }

        for (final waiting in [0, 1, 3]) {
          test('an attempt to write the index anew that began during a '
              'clear puts no file in place after the clear, with $waiting '
              '${waiting == 1 ? 'flush' : 'flushes'} waiting for the index '
              'before it: what is stored right after the clear is found at '
              'the next start', () async {
            // Enough entries for an attempt to take more than a step.
            final store = await markedStore(600);
            const key = 'https://example.com/during';
            final during = CacheEntry(
              id: 'during',
              key: key,
              url: Uri.parse(key),
              statusCode: 200,
              headers: const {'etag': '"e"'},
              requestTime: t0,
              responseTime: t0,
              storedAt: t0,
              lastAccessedAt: t0,
              size: 1,
            );
            // A response whose files are ready before the clear.
            final writer = await store.openWrite(during);
            writer.add([1]);
            await prepareCommit(writer, during);
            var held = false;
            var placed = 0;
            Future<void>? starter;
            Future<void>? storing;
            Future<void>? clearing;
            final flushes = <Future<void>>[];
            _fileOperationHook = (operation, path) async {
              if (operation == 'rename' && isIndex(path)) {
                placed++;
                if (!held) {
                  held = true;
                  // The clear is about to put its empty index in place. A
                  // flush comes, which starts an attempt (with no entry:
                  // the clear has emptied them, and advanced the
                  // generation for the last time), and the response is
                  // stored, which waits for the clear.
                  starter = store.flush();
                  storing = writer.commit(during);
                  await Future<void>.delayed(const Duration(milliseconds: 60));
                }
              }
            };
            addTearDown(() => _fileOperationHook = null);
            if (waiting == 0) {
              // No flush is in progress when the app clears the store.
              clearing = store.clear();
            } else {
              var steps = 0;
              DiskStore.debugBetweenCompactionSteps = () async {
                if (steps++ > 0) return;
                // An attempt is between two steps, for the flush that
                // started it and those that came since. The app clears
                // the store: the attempt stops, and these flushes wait
                // for the index behind the clear, ahead of the attempt
                // that begins during it.
                for (var i = 1; i < waiting; i++) {
                  flushes.add(store.flush());
                }
                await Future<void>.delayed(const Duration(milliseconds: 30));
                clearing = store.clear();
                await Future<void>.delayed(Duration.zero);
              };
              addTearDown(() => DiskStore.debugBetweenCompactionSteps = null);
              flushes.add(store.flush());
            }
            await Future.wait(flushes);
            await clearing;
            await starter;
            await storing;
            await store.flush();
            expect(held, isTrue);
            // Only the clear put an index file in place.
            expect(placed, 1);
            expect(
              [for (final entry in await store.entries()) entry.id],
              ['during'],
            );
            expect(await idsAtNextStart(), {'during'});
          });
        }

        test(
          'what is removed while a close writes is written by the close: '
          'it flushes once more when something waits after its flush',
          () async {
            final store = flushingAfter(const Duration(hours: 1));
            await _putSmallEntries(store, 10);
            await store.flush();
            await store.touch('id0', DateTime.utc(2030));
            var appends = 0;
            _fileOperationHook = (operation, path) async {
              if (operation == 'delete' && !isIndex(path)) {
                throw FileSystemException('Operation not permitted', path);
              }
              if (operation == 'append' && appends++ == 0) {
                // The flush of the close has taken what waited, and is about
                // to write it. An entry is removed (its files cannot be
                // deleted): its record waits.
                await store.remove('id1');
              }
            };
            addTearDown(() => _fileOperationHook = null);
            await store.close();
            expect(appends, 2);
            _fileOperationHook = null;
            final ids = await idsAtNextStart(dir());
            expect(ids, hasLength(9));
            expect(ids, isNot(contains('id1')));
          },
        );

        test('what is removed while a close writes the index anew, when the '
            'new index cannot be opened, is in the index that the close '
            'writes next', () async {
          final store = await markedStore(600);
          var placed = 0;
          _fileOperationHook = (operation, path) async {
            if (operation == 'rename' && isIndex(path)) placed++;
            if (operation == 'delete' && !isIndex(path)) {
              throw FileSystemException('Operation not permitted', path);
            }
          };
          addTearDown(() => _fileOperationHook = null);
          var steps = 0;
          DiskStore.debugBetweenCompactionSteps = () async {
            if (steps++ > 0) return;
            await store.remove('id1');
          };
          addTearDown(() => DiskStore.debugBetweenCompactionSteps = null);
          DiskStore.debugBeforeIndexOpens = () async {
            throw FileSystemException('Too many open files', index().path);
          };
          addTearDown(() => DiskStore.debugBeforeIndexOpens = null);
          await store.close();
          DiskStore.debugBeforeIndexOpens = null;
          DiskStore.debugBetweenCompactionSteps = null;
          _fileOperationHook = null;
          expect(steps, greaterThan(0));
          // Two flushes, and no third.
          expect(placed, 2);
          final ids = await idsAtNextStart(dir());
          expect(ids, hasLength(599));
          expect(ids, isNot(contains('id1')));
        });

        test('an index file that could not be opened again after the '
            'directories of the store were made again is written anew by '
            'the next flush: what is stored afterwards is found at the '
            'next start', () async {
          if (_skippedOnWindows()) return;
          final cache = await withResponsesOfA();
          dir().deleteSync(recursive: true);
          refuseOpeningOnce();
          // The flush finds the directory gone, and makes it again.
          await cache.flush();
          await cache.count();
          final since = [
            for (var i = 0; i < 4; i++) Uri.parse('https://example.com/s$i'),
          ];
          for (final url in since) {
            await cache.getBytes(url);
          }
          await cache.flush();
          expect(disk.debugIndexOpenForAppend, isTrue);
          final here = await cache.count();
          final next = nextStart();
          expect(await forB(next, since), everyElement(200));
          expect(await next.count(), here);
        });

        test(
          'a write that failed after a part of it was written does not '
          'hide what is written after it: a sign-out later in the same '
          'run, whose deletes fail, leaves nothing for the next start',
          () async {
            final cache = await withResponsesOfA();
            DiskStore.debugAppendOnly = 20;
            addTearDown(() => DiskStore.debugAppendOnly = null);
            await cache.getBytes(Uri.parse('https://example.com/m0'));
            await cache.flush();
            expect(DiskStore.debugAppendOnly, isNull);
            expect(errors, hasLength(1));
            // Later: only the deletes fail, and the sign-out tells only
            // that the files of A are left.
            errors.clear();
            refuse(
              (operation, path) => operation == 'delete' && !isIndex(path),
            );
            expect(await cache.clearAuthorized(), 3);
            expect(errors, [_bodiesLeft]);
            final next = nextStart();
            expect(await forB(next), everyElement(504));
            expect(await forB(next, [public]), [200]);
          },
        );
      });
    });

    test('a flush writes the index before it deletes the files of a '
        'version that was replaced', () async {
      final s = lazy();
      addTearDown(s.close);
      await _storeTestEntry(s, 'one', t0);
      await s.flush();
      await _storeTestEntry(s, 'two', t0.add(const Duration(minutes: 1)));
      // What is on disk when the first file of the version before goes.
      Directory? killed;
      DiskStore.debugBeforeFileOperation = (operation, path) async {
        if (operation != 'delete' || killed != null) return;
        killed = killedAtOnce();
      };
      addTearDown(() => DiskStore.debugBeforeFileOperation = null);
      await s.flush();
      DiskStore.debugBeforeFileOperation = null;
      expect(killed, isNotNull);
      final next = DiskStore(killed!, maxBytes: 1 << 20);
      addTearDown(next.close);
      expect(await bodyOf(next), 'two');
    });

    test('a close while a compaction installs its index still writes what '
        'was stored and removed meanwhile', () async {
      Future<void> put(DiskStore s, String id, String body) async {
        final bytes = utf8.encode(body);
        final entry = CacheEntry(
          id: id,
          key: 'https://example.com/$id',
          url: Uri.parse('https://example.com/$id'),
          statusCode: 200,
          headers: const {},
          requestTime: t0,
          responseTime: t0,
          storedAt: t0,
          lastAccessedAt: t0,
          size: bytes.length,
          digest: bytes.length.toRadixString(16).padLeft(16, '0'),
        );
        final writer = await s.openWrite(entry);
        writer.add(bytes);
        await writer.commit(entry);
      }

      Future<String?> read(DiskStore s, String id) async {
        final entry = await s.get(id);
        final body = entry == null ? null : await s.openRead(entry);
        return body == null ? null : utf8.decodeStream(body.body);
      }

      final s = lazy();
      await put(s, 'a', 'one');
      await put(s, 'b', 'kept');
      await s.flush();
      // The next flush compacts the index.
      DiskStore.compactionSlack = 0;
      addTearDown(() => DiskStore.compactionSlack = 1000);
      await s.touch('a', t0.add(const Duration(days: 1)));
      await s.touch('b', t0.add(const Duration(days: 1)));
      Future<void>? closing;
      var once = false;
      DiskStore.debugBeforeFileOperation = (operation, path) async {
        if (once || operation != 'rename' || !path.contains('index.')) return;
        once = true;
        // While the compaction puts its file in place: a response is
        // stored again, another is stored, another is removed, and the
        // store is closed.
        await put(s, 'a', 'two');
        await put(s, 'c', 'new');
        await s.remove('b');
        closing = s.close();
      };
      addTearDown(() => DiskStore.debugBeforeFileOperation = null);
      await s.flush();
      expect(closing, isNotNull);
      await closing;
      DiskStore.debugBeforeFileOperation = null;
      DiskStore.compactionSlack = 1000;
      final again = DiskStore(dir(), maxBytes: 1 << 20);
      addTearDown(again.close);
      expect(await read(again, 'a'), 'two');
      expect(await read(again, 'c'), 'new');
      expect(await again.get('b'), isNull);
    });
  });

  group('an empty response that arrives in the moment of the close', () {
    for (final ends in [true, false]) {
      for (var microtasks = 0; microtasks <= 8; microtasks++) {
        test('(its stream ${ends ? 'ends' : 'stays open'}) $microtasks '
            'microtask(s) before: no temporary file is left when close '
            'has returned', () async {
          final arrive = Completer<void>();
          final source = StreamController<List<int>>();
          addTearDown(() => unawaited(source.close()));
          final logs = <NetLogRecord>[];
          final errors = <Object>[];
          final cache = NetCache(
            store: DiskStore(dir(), maxBytes: 64 << 20),
            client: MockClient.streaming((request, _) async {
              await arrive.future;
              return http.StreamedResponse(
                source.stream,
                200,
                // Every byte of the body has arrived with the headers.
                contentLength: 0,
                headers: {'cache-control': 'max-age=3600'},
                request: request,
              );
            }),
            logLevel: LogLevel.debug,
            onLog: logs.add,
            onError: (error, _) => errors.add(error),
          );
          // The store is open.
          await cache.count();
          final getting = cache
              .send(http.Request('GET', uri))
              .then<Object?>((response) => response, onError: (Object e) => e);
          await Future<void>.delayed(const Duration(milliseconds: 20));
          arrive.complete();
          if (ends) unawaited(source.close());
          for (var i = 0; i < microtasks; i++) {
            await Future<void>.value();
          }
          final watch = Stopwatch()..start();
          await cache.close();
          final temporary = Directory(
            '${dir().path}${Platform.pathSeparator}tmp',
          ).listSync();
          expect(watch.elapsed, lessThan(const Duration(seconds: 3)));
          expect(temporary, isEmpty);
          expect(cache.debugWrites, 0);
          expect(
            logs.where((l) => l.level == LogLevel.warning),
            isEmpty,
            reason: 'close gave up on nothing',
          );
          expect(errors, isEmpty);
          await getting.timeout(const Duration(seconds: 2));
        });
      }
    }
  });

  group('once another store took the directory', () {
    final t0 = DateTime.utc(2026);

    tearDown(() => DiskStore.compactionSlack = 1000);

    test('a close during the release of the directory returns once the '
        'lock file is closed: a store of this isolate opened then uses the '
        'disk', () async {
      final s = store(errors: []);
      addTearDown(s.close);
      expect(await s.entries(), isEmpty);
      final release = Completer<void>();
      var releases = 0;
      DiskStore.debugBeforeLockRelease = () {
        releases++;
        return release.future;
      };
      unawaited(s.debugTakenByAnotherStore());
      for (var i = 0; i < 500 && releases == 0; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(releases, 1);
      var closed = false;
      final closing = s.close().then((_) => closed = true);
      // Time enough for the close to end, if it did not wait. In real
      // time, because the close works with real files, which a fake clock
      // does not move on. A slow machine cannot make this fail: a close
      // that waits has not ended however long this takes; a wait that is
      // too short only lets a close that does not wait pass.
      await Future.any([
        closing,
        Future<void>.delayed(const Duration(milliseconds: 200)),
      ]);
      expect(closed, isFalse);
      release.complete();
      await closing;
      expect(releases, 1);
      DiskStore.debugBeforeLockRelease = null;
      final next = store();
      addTearDown(next.close);
      expect(await next.isDiskAvailable(), isTrue);
    });

    test('the store no longer writes to the index', () async {
      final s = DiskStore(
        dir(),
        maxBytes: 1 << 20,
        flushDelay: const Duration(milliseconds: 200),
      );
      addTearDown(s.close);
      await _storeTestEntry(s, 'body', t0);
      await s.flush();
      final id = (await s.entries()).single.id;
      final indexBytes = await index().readAsBytes();
      // The compaction file of the other store.
      final otherTmp = File(
        '${dir().path}${Platform.pathSeparator}index.5ca1ab1e.tmp',
      );
      await otherTmp.writeAsString('other');
      // A touch waits to be written; any record would make a compaction.
      DiskStore.compactionSlack = 0;
      await s.touch(id, t0.add(const Duration(hours: 1)));
      await s.debugTakenByAnotherStore();
      await Future<void>.delayed(const Duration(milliseconds: 500));
      await s.flush();
      expect(await index().readAsBytes(), indexBytes);
      expect(await otherTmp.readAsString(), 'other');
    });

    test('clearAuthorized and remove after the store left the directory '
        'find no file of its responses there', () async {
      final cache = NetCache(
        store: store(),
        client: MockClient(
          (request) async => http.Response(
            'of ${request.url.path}',
            200,
            headers: {'cache-control': 'max-age=3600'},
          ),
        ),
        logLevel: LogLevel.none,
      );
      addTearDown(cache.close);
      final other = Uri.parse('https://example.com/other');
      await cache.getBytes(uri, headers: {'authorization': 'Bearer one'});
      await cache.getBytes(other);
      await cache.flush();
      expect(await dataFiles(), hasLength(2));
      await (cache.store as DiskStore).debugTakenByAnotherStore();
      await cache.clearAuthorized();
      await cache.remove(other);
      await cache.flush();
      expect(await dataFiles(), isEmpty);
      expect(headersDir().listSync(), isEmpty);
    });

    test('a sign-out during which the store leaves the directory returns '
        'once the files of its responses are deleted', () async {
      final cache = NetCache(
        store: store(),
        client: MockClient(
          (request) async => http.Response(
            'x',
            200,
            headers: {'cache-control': 'max-age=3600'},
          ),
        ),
        logLevel: LogLevel.none,
      );
      addTearDown(cache.close);
      // Many files, so that their deletion takes several rounds.
      for (var i = 0; i < 300; i++) {
        await cache.getBytes(
          Uri.parse('https://example.com/$i'),
          headers: {'authorization': 'Bearer one'},
        );
      }
      await cache.flush();
      expect(await dataFiles(), hasLength(300));
      unawaited((cache.store as DiskStore).debugTakenByAnotherStore());
      await cache.clearAuthorized();
      expect(await dataFiles(), isEmpty);
      expect(headersDir().listSync(), isEmpty);
    });

    test('the temporary file of a writer that has bytes when the store '
        'leaves the directory goes, whether the writer commits, is aborted '
        'or never ends', () async {
      // A store leaves its directory only where an open file can be
      // deleted, which the last check needs.
      if (_skippedOnWindows()) return;
      List<FileSystemEntity> tmp() =>
          Directory('${dir().path}${Platform.pathSeparator}tmp').listSync();
      CacheEntry entry(String id) => CacheEntry(
        id: id,
        key: 'https://example.com/$id',
        url: Uri.parse('https://example.com/$id'),
        statusCode: 200,
        headers: const {},
        requestTime: t0,
        responseTime: t0,
        storedAt: t0,
        lastAccessedAt: t0,
        size: 3,
      );
      final s = store();
      final writers = [
        for (final id in ['a', 'b', 'c'])
          await s.openWrite(entry(id))
            ..add([1, 2, 3]),
      ];
      // Their files are there, with their bytes.
      final watch = Stopwatch()..start();
      while (tmp().length < 3 && watch.elapsed < const Duration(seconds: 5)) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(tmp(), hasLength(3));
      await s.debugTakenByAnotherStore();
      // Stored in memory, or refused: either way no file stays.
      await writers[0]
          .commit(entry('a'))
          .then<void>((_) {}, onError: (Object _) {});
      await writers[1].abort();
      await s.flush();
      expect(tmp(), hasLength(1));
      await s.close();
      expect(tmp(), isEmpty);
      expect(await dataFiles(), isEmpty);
    });

    test('a body file still held when the store closes is deleted', () async {
      final s = store();
      await _storeTestEntry(s, 'secret', t0);
      final entry = (await s.entries()).single;
      final file = await s.fileFor(entry);
      final release = s.holdFile(file!);
      await s.debugTakenByAnotherStore();
      await s.close();
      expect(await dataFiles(), isEmpty);
      release();
    });

    test('a listing in progress when the directory is taken ends, with '
        'nothing of the directory', () async {
      CacheEntry entry(int i) {
        final key = 'https://example.com/$i';
        return CacheEntry(
          id: 'id$i',
          key: key,
          url: Uri.parse(key),
          statusCode: 200,
          headers: const {'etag': '"e"'},
          requestTime: t0,
          responseTime: t0,
          storedAt: t0,
          lastAccessedAt: t0,
          size: 1,
        );
      }

      final s = DiskStore(
        dir(),
        maxBytes: 1 << 20,
        flushDelay: const Duration(hours: 1),
      );
      addTearDown(s.close);
      // Enough entries for several slices of the listing.
      const count = 3000;
      const batch = 32;
      for (var first = 0; first < count; first += batch) {
        await Future.wait([
          for (var i = first; i < first + batch && i < count; i++)
            () async {
              final writer = await s.openWrite(entry(i));
              writer.add([1]);
              await writer.commit(entry(i));
            }(),
        ]);
      }
      // Between two slices of the listing.
      Timer.run(() => unawaited(s.debugTakenByAnotherStore()));
      expect(await s.entries(), isEmpty);
      expect(await s.findIds((_) => true), isEmpty);
    });

    group('leaves no file of an entry when it comes', () {
      CacheEntry entryOf(String id, int size) => CacheEntry(
        id: id,
        key: 'https://example.com/$id',
        url: Uri.parse('https://example.com/$id'),
        statusCode: 200,
        headers: const {},
        requestTime: t0,
        responseTime: t0,
        storedAt: t0,
        lastAccessedAt: t0,
        size: size,
        authorized: true,
        digest: size.toRadixString(16).padLeft(16, '0'),
      );

      Future<void> put(DiskStore s, String id, int size) async {
        final entry = entryOf(id, size);
        final writer = await s.openWrite(entry);
        writer.add(List.filled(size, 7));
        await writer.commit(entry);
      }

      /// The files of entries in [directory].
      List<String> entryFiles(Directory directory) => [
        for (final name in ['data', 'headers'])
          for (final f in Directory(
            '${directory.path}${Platform.pathSeparator}$name',
          ).listSync())
            '$name/${f.uri.pathSegments.last}',
      ];

      test('while the headers of an entry are written again', () async {
        final s = DiskStore(
          dir(),
          maxBytes: 1 << 20,
          flushDelay: Duration.zero,
          logLevel: LogLevel.none,
        );
        // More files than the store deletes at once.
        for (var i = 0; i < 400; i++) {
          await put(s, 'e$i', 10);
        }
        await s.flush();
        final last = (await s.get('e399'))!;
        DiskStore.debugBeforeFileOperation = (operation, path) async {
          if (operation == 'write' && path.endsWith('.headers')) {
            DiskStore.debugBeforeFileOperation = null;
            unawaited(s.debugTakenByAnotherStore());
          }
        };
        try {
          await s.update(last.copyWith(headers: {'etag': '"2"'}));
        } on NetCacheStoreException {
          // The directory is no longer used.
        }
        expect(s.isUsingMemoryFallback, isTrue);
        await s.close();
        expect(entryFiles(dir()), isEmpty);
      });

      test('while the records of replaced entries are written', () async {
        // The moment (while the flush waits for its write) is not known,
        // and depends on the machine: after each of the first turns of the
        // event loop of a flush.
        for (var turns = 0; turns < 300; turns++) {
          final directory = dir('c$turns');
          final s = DiskStore(
            directory,
            maxBytes: 1 << 20,
            flushDelay: const Duration(hours: 1),
            logLevel: LogLevel.none,
          );
          await put(s, 'a', 10);
          await s.flush();
          // The files of the first version are replaced.
          await put(s, 'a', 11);
          final flushing = s.flush();
          for (var i = 0; i < turns; i++) {
            await Future<void>.delayed(Duration.zero);
          }
          final taking = s.debugTakenByAnotherStore();
          await flushing;
          await s.close();
          await taking;
          expect(entryFiles(directory), isEmpty, reason: 'after $turns turns');
          // Also on Windows, once the call of debugTakenByAnotherStore
          // above is waited for: it closes the files of the store there
          // (the lock file and the index file), which Windows does not
          // delete while they are open.
          await directory.delete(recursive: true);
        }
      });

      test('and a read of an entry ends while the store closes', () async {
        final s = DiskStore(
          dir(),
          maxBytes: 1 << 20,
          flushDelay: Duration.zero,
          logLevel: LogLevel.none,
        );
        await put(s, 'a', 200000);
        await put(s, 'b', 10);
        await s.flush();
        final read = await s.openRead((await s.get('a'))!);
        final subscription = read!.body.listen((_) {})..pause();
        await Future<void>.delayed(const Duration(milliseconds: 20));
        // The deletes of the fallback take a while, so that the close waits
        // for them when the read ends.
        DiskStore.debugBeforeFileOperation = (operation, path) async {
          if (operation == 'delete') {
            await Future<void>.delayed(const Duration(milliseconds: 100));
          }
        };
        await s.debugTakenByAnotherStore();
        final closing = s.close();
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await subscription.cancel();
        await closing;
        DiskStore.debugBeforeFileOperation = null;
        expect(entryFiles(dir()), isEmpty);
      });
    });

    test('a clear in progress stops, and deletes only the files of the '
        'store', () async {
      final s = store(errors: []);
      addTearDown(s.close);
      await _storeTestEntry(s, 'body', t0);
      await s.flush();
      expect(headersDir().listSync(), hasLength(1));
      final other = File(
        '${headersDir().path}${Platform.pathSeparator}other-1',
      );
      late List<int> indexBytes;
      // Taken as the clear starts to empty the directories.
      DiskStore.debugBeforeFileOperation = (operation, path) async {
        DiskStore.debugBeforeFileOperation = null;
        indexBytes = await index().readAsBytes();
        await other.writeAsString('other');
        // Not awaited: the rest of it waits for the clear.
        unawaited(s.debugTakenByAnotherStore());
      };
      await s.clear();
      expect(s.isUsingMemoryFallback, isTrue);
      await s.close();
      // The file of the other store stays, and its index.
      expect(headersDir().listSync().map((f) => f.path), [other.path]);
      expect(await index().readAsBytes(), indexBytes);
    });

    test('a body file still held is deleted when the directory is taken '
        'while the store closes', () async {
      final slack = DiskStore.compactionSlack;
      addTearDown(() => DiskStore.compactionSlack = slack);
      final s = DiskStore(
        dir(),
        maxBytes: 1 << 30,
        flushDelay: const Duration(hours: 1),
      );
      addTearDown(s.close);
      final cache = NetCache(
        store: s,
        memoryMaxBytes: 0,
        logLevel: LogLevel.none,
      );
      addTearDown(cache.close);
      for (var value = 1; value <= 2; value++) {
        for (var i = 0; i < 600; i++) {
          await cache.put('https://example.com/$i', [
            value,
          ], freshFor: const Duration(days: 1));
        }
        if (value == 1) await s.flush();
      }
      final entry = (await s.entries()).first;
      final file = await s.fileFor(entry);
      final release = s.holdFile(file!);
      // The last flush of the close starts a compaction, during which the
      // directory is taken.
      var taken = false;
      DiskStore.compactionSlack = 0;
      DiskStore.debugBetweenCompactionSteps = () async {
        DiskStore.debugBetweenCompactionSteps = null;
        taken = true;
        await s.debugTakenByAnotherStore();
      };
      addTearDown(() => DiskStore.debugBetweenCompactionSteps = null);
      await s.close().timeout(const Duration(seconds: 10));
      expect(taken, isTrue);
      expect(await dataFiles(), isEmpty);
      release();
    });

    test('a compaction in progress replaces nothing, and leaves no file of '
        'its own', () async {
      final slack = DiskStore.compactionSlack;
      addTearDown(() => DiskStore.compactionSlack = slack);
      final s = DiskStore(
        dir(),
        maxBytes: 1 << 30,
        flushDelay: const Duration(hours: 1),
      );
      addTearDown(s.close);
      final cache = NetCache(
        store: s,
        memoryMaxBytes: 0,
        logLevel: LogLevel.none,
      );
      addTearDown(cache.close);
      for (var value = 1; value <= 2; value++) {
        for (var i = 0; i < 600; i++) {
          await cache.put('https://example.com/$i', [
            value,
          ], freshFor: const Duration(days: 1));
        }
        if (value == 1) await s.flush();
      }
      final otherTmp = File(
        '${dir().path}${Platform.pathSeparator}index.5ca1ab1e.tmp',
      );
      late List<int> indexBytes;
      DiskStore.compactionSlack = 0;
      DiskStore.debugBetweenCompactionSteps = () async {
        DiskStore.debugBetweenCompactionSteps = null;
        await s.debugTakenByAnotherStore();
        indexBytes = await index().readAsBytes();
        // The other store starts its own compaction.
        await otherTmp.writeAsString('other');
      };
      addTearDown(() => DiskStore.debugBetweenCompactionSteps = null);
      await s.flush().timeout(const Duration(seconds: 10));
      expect(s.isUsingMemoryFallback, isTrue);
      expect(await index().readAsBytes(), indexBytes);
      expect(await otherTmp.readAsString(), 'other');
      expect(
        [
          for (final f in dir().listSync())
            if (f.uri.pathSegments.last.startsWith('index.'))
              f.uri.pathSegments.last,
        ],
        ['index.5ca1ab1e.tmp'],
      );
    });

    test(
      'a compaction that is installing its index replaces nothing',
      () async {
        final slack = DiskStore.compactionSlack;
        addTearDown(() => DiskStore.compactionSlack = slack);
        final s = DiskStore(
          dir(),
          maxBytes: 1 << 30,
          flushDelay: const Duration(hours: 1),
        );
        addTearDown(s.close);
        final cache = NetCache(
          store: s,
          memoryMaxBytes: 0,
          logLevel: LogLevel.none,
        );
        addTearDown(cache.close);
        for (var value = 1; value <= 2; value++) {
          for (var i = 0; i < 600; i++) {
            await cache.put('https://example.com/$i', [
              value,
            ], freshFor: const Duration(days: 1));
          }
          if (value == 1) await s.flush();
        }
        late List<int> indexBytes;
        DiskStore.compactionSlack = 0;
        DiskStore.debugBeforeFileOperation = (operation, path) async {
          if (operation == 'rename' &&
              RegExp(r'index\.[0-9a-f]+\.tmp$').hasMatch(path)) {
            DiskStore.debugBeforeFileOperation = null;
            indexBytes = await index().readAsBytes();
            // The store finds the directory taken as the compaction ends.
            unawaited(s.debugTakenByAnotherStore());
          }
        };
        await s.flush().timeout(const Duration(seconds: 10));
        expect(s.isUsingMemoryFallback, isTrue);
        expect(await index().readAsBytes(), indexBytes);
        expect([
          for (final f in dir().listSync())
            if (RegExp(r'index\.[0-9a-f]+\.tmp$')
                .hasMatch(f.uri.pathSegments.last))
              f.path,
        ], isEmpty);
      },
    );

    test('an update whose headers are being written leaves no file', () async {
      final s = store();
      addTearDown(s.close);
      await _storeTestEntry(s, 'body', t0);
      final entry = (await s.entries()).single;
      DiskStore.debugBeforeFileOperation = (operation, path) async {
        if (operation == 'rename' && path.endsWith('.headers')) {
          DiskStore.debugBeforeFileOperation = null;
          await s.debugTakenByAnotherStore();
        }
      };
      // Fails or not, depending on when it finds out.
      await s
          .update(entry.copyWith(headers: {'etag': '"2"'}))
          .catchError((Object _) {}, test: (e) => e is NetCacheStoreException);
      await s.close();
      expect(headersDir().listSync(), isEmpty);
      expect(await dataFiles(), isEmpty);
    });

    test('an update whose headers file is written again while the delete '
        'of that file returns leaves no file', () async {
      // The delete that the fallback starts finds no file yet, and comes
      // back once the update has written the headers file and asked for
      // its delete again: that delete is still done.
      final s = store();
      addTearDown(s.close);
      await _storeTestEntry(s, 'body', t0);
      final entry = (await s.entries()).single;
      final headers = '${headersDir().path}${Platform.pathSeparator}';
      final deleted = Completer<void>();
      final returns = Completer<void>();
      addTearDown(() {
        if (!returns.isCompleted) returns.complete();
      });
      var holding = false;
      await IOOverrides.runZoned(
        () async {
          DiskStore.debugBeforeFileOperation = (operation, path) async {
            if (operation == 'rename' && path.endsWith('.headers')) {
              DiskStore.debugBeforeFileOperation = null;
              holding = true;
              await s.debugTakenByAnotherStore();
              await deleted.future;
            }
          };
          await s
              .update(entry.copyWith(headers: {'etag': '"2"'}))
              .catchError(
                (Object _) {},
                test: (e) => e is NetCacheStoreException,
              );
          holding = false;
          returns.complete();
          await s.close();
        },
        createFile: (path) {
          final file = Zone.root.run(() => File(path));
          if (!holding || !path.startsWith(headers)) return file;
          return _DeleteReturnsLater(file, deleted, returns.future);
        },
      );
      expect(headersDir().listSync(), isEmpty);
    });
  });

  group('a commit prepared before the cache takes its write lock', () {
    final t0 = DateTime.utc(2026);
    CacheEntry entry(String id, {Map<String, String> headers = const {}}) =>
        CacheEntry(
          id: id,
          key: 'https://example.com/$id',
          url: Uri.parse('https://example.com/$id'),
          statusCode: 200,
          headers: headers,
          requestTime: t0,
          responseTime: t0,
          storedAt: t0,
          lastAccessedAt: t0,
          size: 3,
        );

    Future<List<String>> headerFiles() async => [
      if (headersDir().existsSync())
        for (final f in headersDir().listSync()) f.path,
    ];

    test(
      'moves the files in place, and the commit only records them',
      () async {
        final s = store();
        addTearDown(s.close);
        final writer = await s.openWrite(entry('a'));
        writer.add([1, 2, 3]);
        await prepareCommit(writer, entry('a'));
        expect(await dataFiles(), hasLength(1));
        expect(await headerFiles(), hasLength(1));
        expect(await s.entryCount(), 0);
        DiskStore.debugBeforeFileOperation = (operation, path) async =>
            fail('$operation $path while committing');
        await writer.commit(entry('a'));
        DiskStore.debugBeforeFileOperation = null;
        expect(await s.entryCount(), 1);
        final read = await s.openRead((await s.entries()).single);
        expect(await read!.body.expand((c) => c).toList(), [1, 2, 3]);
      },
    );

    test('keeps its files while the files that no entry has are cleaned '
        'up, and is stored', () async {
      // Files of an earlier run that the index does not have.
      final first = store();
      await _storeTestEntry(first, 'body', t0);
      await first.close();
      for (var i = 0; i < 400; i++) {
        File('${data().path}${Platform.pathSeparator}orphan$i-1')
            .writeAsBytesSync([i & 0xff]);
      }
      final s = store();
      addTearDown(s.close);
      // Prepared while the cleanup deletes the orphans.
      final writer = await s.openWrite(entry('b'));
      writer.add([1, 2, 3]);
      var prepared = false;
      var deletesAfter = 0;
      DiskStore.debugBeforeFileOperation = (operation, path) async {
        if (operation != 'delete' || !path.contains('orphan')) return;
        if (prepared) deletesAfter++;
      };
      addTearDown(() => DiskStore.debugBeforeFileOperation = null);
      // Any operation starts the cleanup.
      await s.entryCount();
      await prepareCommit(writer, entry('b'));
      prepared = true;
      final preparedFiles = (await dataFiles())
          .where((name) => !name.startsWith('orphan'))
          .toList();
      // Until every orphan is gone.
      final watch = Stopwatch()..start();
      while ((await dataFiles()).any((name) => name.startsWith('orphan')) &&
          watch.elapsed < const Duration(seconds: 20)) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      DiskStore.debugBeforeFileOperation = null;
      // The cleanup went on after the files were prepared, and left them.
      expect(deletesAfter, greaterThan(0));
      expect(await dataFiles(), containsAll(preparedFiles));
      expect(await headerFiles(), hasLength(2));
      await writer.commit(entry('b'));
      final read = await s.openRead((await s.get('b'))!);
      expect(await read!.body.expand((c) => c).toList(), [1, 2, 3]);
    });

    test('deletes its files when the writer is aborted instead', () async {
      final s = store();
      addTearDown(s.close);
      final writer = await s.openWrite(entry('a'));
      writer.add([1, 2, 3]);
      await prepareCommit(writer, entry('a'));
      expect(await dataFiles(), hasLength(1));
      await writer.abort();
      await s.flush();
      expect(await dataFiles(), isEmpty);
      expect(await headerFiles(), isEmpty);
      expect(await s.entryCount(), 0);
    });

    test('keeps its files through a clear, and is stored after it', () async {
      final s = store();
      addTearDown(s.close);
      await _storeTestEntry(s, 'old', t0);
      final writer = await s.openWrite(entry('b'));
      writer.add([1, 2, 3]);
      await prepareCommit(writer, entry('b'));
      await s.clear();
      expect(await dataFiles(), hasLength(1));
      await writer.commit(entry('b'));
      expect((await s.entries()).map((e) => e.id), ['b']);
      final read = await s.openRead((await s.entries()).single);
      expect(await read!.body.expand((c) => c).toList(), [1, 2, 3]);
    });

    test('committed while a clear runs, is stored after it, with its '
        'files', () async {
      final s = store();
      addTearDown(s.close);
      await _storeTestEntry(s, 'old', t0);
      final writer = await s.openWrite(entry('b'));
      writer.add([1, 2, 3]);
      await prepareCommit(writer, entry('b'));
      final clearing = s.clear();
      await writer.commit(entry('b'));
      await clearing;
      expect((await s.entries()).map((e) => e.id), ['b']);
      final read = await s.openRead((await s.entries()).single);
      expect(await read!.body.expand((c) => c).toList(), [1, 2, 3]);
    });

    test('a clear that starts while the headers are written again does not '
        'delete the files of the entry', () async {
      final s = store();
      addTearDown(s.close);
      final writer = await s.openWrite(entry('b', headers: {'x': '1'}));
      writer.add([1, 2, 3]);
      await prepareCommit(writer, entry('b', headers: {'x': '1'}));
      Future<void>? clearing;
      DiskStore.debugBeforeFileOperation = (operation, path) async {
        if (operation == 'rename' && path.endsWith('.headers')) {
          clearing ??= s.clear();
        }
      };
      await writer.commit(entry('b', headers: {'x': '2'}));
      DiskStore.debugBeforeFileOperation = null;
      await clearing;
      expect((await s.entries()).map((e) => e.id), ['b']);
      final read = await s.openRead((await s.entries()).single);
      expect(read!.headers, {'x': '2'});
      expect(await read.body.expand((c) => c).toList(), [1, 2, 3]);
    });

    test('writes the headers again when the commit has others', () async {
      final s = store();
      addTearDown(s.close);
      final writer = await s.openWrite(entry('a', headers: {'x': '1'}));
      writer.add([1, 2, 3]);
      await prepareCommit(writer, entry('a', headers: {'x': '1'}));
      await writer.commit(entry('a', headers: {'x': '2'}));
      expect(await headerFiles(), hasLength(1));
      await s.close();
      final again = store();
      addTearDown(again.close);
      final read = await again.openRead((await again.entries()).single);
      expect(read!.headers, {'x': '2'});
      await read.body.drain<void>();
    });

    test('writes no file once the store closed', () async {
      final s = store();
      Future<void>? closing;
      DiskStore.debugBeforeFileOperation = (operation, path) async {
        if (operation == 'write' && path.endsWith('.headers')) {
          closing ??= s.close();
        }
      };
      final writer = await s.openWrite(entry('a'));
      writer.add([1, 2, 3]);
      await prepareCommit(writer, entry('a'));
      await closing;
      DiskStore.debugBeforeFileOperation = null;
      await expectLater(writer.commit(entry('a')), throwsStateError);
      expect(await dataFiles(), isEmpty);
      expect(await headerFiles(), isEmpty);
    });

    test('in progress when the store closes leaves no file', () async {
      final s = store();
      final renaming = Completer<void>();
      final release = Completer<void>();
      DiskStore.debugBeforeFileOperation = (operation, path) async {
        if (operation == 'rename' && path.endsWith('.part')) {
          renaming.complete();
          await release.future;
        }
      };
      final writer = await s.openWrite(entry('a'));
      writer.add([1, 2, 3]);
      final preparing = prepareCommit(writer, entry('a'));
      await renaming.future.timeout(const Duration(seconds: 5));
      // The store waits for it before it gives up the directory.
      final closing = s.close();
      var closed = false;
      unawaited(closing.then((_) => closed = true));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(closed, isFalse);
      release.complete();
      await closing.timeout(const Duration(seconds: 5));
      expect(await dataFiles(), isEmpty);
      expect(await headerFiles(), isEmpty);
      await preparing;
      DiskStore.debugBeforeFileOperation = null;
      await expectLater(writer.commit(entry('a')), throwsStateError);
      expect(await dataFiles(), isEmpty);
      expect(await headerFiles(), isEmpty);
    });

    test(
      'is refused once the store closes, also before its last flush',
      () async {
        final s = DiskStore(dir(), maxBytes: 1 << 20);
        await _storeTestEntry(s, 'old', t0);
        final writer = await s.openWrite(entry('a'));
        writer.add([1, 2, 3]);
        await prepareCommit(writer, entry('a'));
        // A delete that is slow holds the close.
        final deleting = Completer<void>();
        final release = Completer<void>();
        DiskStore.debugBeforeFileOperation = (operation, path) async {
          if (operation == 'delete') {
            if (!deleting.isCompleted) deleting.complete();
            await release.future;
          }
        };
        final removing = s.remove((await s.entries()).single.id);
        await deleting.future.timeout(const Duration(seconds: 5));
        final closing = s.close();
        final committing = writer.commit(entry('a'));
        release.complete();
        await expectLater(committing, throwsStateError);
        await removing;
        await closing;
        DiskStore.debugBeforeFileOperation = null;
        final again = store();
        addTearDown(again.close);
        expect(await again.entries(), isEmpty);
      },
    );

    test('reports its error at the commit, and leaves no file', () async {
      final s = store();
      addTearDown(s.close);
      DiskStore.debugBeforeFileOperation = (operation, path) async {
        if (operation == 'rename' && path.endsWith('.part')) {
          throw FileSystemException('refused', path);
        }
      };
      final writer = await s.openWrite(entry('a'));
      writer.add([1, 2, 3]);
      await prepareCommit(writer, entry('a'));
      await expectLater(
        writer.commit(entry('a')),
        throwsA(isA<FileSystemException>()),
      );
      DiskStore.debugBeforeFileOperation = null;
      await s.flush();
      expect(await dataFiles(), isEmpty);
      expect(await headerFiles(), isEmpty);
      expect(await s.entryCount(), 0);
    });
  });

  test('a file from getFile stays until it is released, also when its '
      'entry is fetched again', () async {
    final s = store();
    final h = harness(s);
    var body = 'first';
    h.serve(
      (_) => FakeResponse(
        200,
        body: body,
        headers: {'cache-control': 'max-age=60'},
      ),
    );
    final first = await h.cache.getFile(uri);
    expect(first.isTemporary, isFalse);
    body = 'second';
    await h.get(policy: CachePolicy.reload);
    await s.flush();
    // The new body has its own file; the file given out keeps its bytes.
    expect(await first.file.readAsString(), 'first');
    final second = await h.cache.getFile(uri);
    expect(second.file.path, isNot(first.file.path));
    expect(await second.file.readAsString(), 'second');
    first.release();
    for (var i = 0; i < 100 && first.file.existsSync(); i++) {
      await s.flush();
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(first.file.existsSync(), isFalse);
    second.release();
  });

  test('putStream ignores an extension that is not a plain name', () async {
    final s = store();
    final h = harness(s);
    await h.cache.putStream(
      'https://example.com/a.png',
      Stream.value(utf8.encode('body')),
      freshFor: const Duration(days: 1),
      fileExtension: '../x',
    );
    final file = await s.fileFor((await s.entries()).single);
    expect(file!.parent.path, endsWith('data'));
    expect(file.path, endsWith('.png'));
  });

  test('putStream discards the body when the cache closes first', () async {
    final s = store();
    final h = harness(s);
    final body = StreamController<List<int>>();
    final put = h.cache.putStream(
      'https://example.com/a',
      body.stream,
      freshFor: const Duration(days: 1),
    );
    body.add(utf8.encode('body'));
    await untilWriting();
    final closing = h.close();
    await body.close();
    await expectLater(put, throwsStateError);
    await closing;
    final tmp = Directory('${dir().path}${Platform.pathSeparator}tmp');
    expect(await tmp.list().toList(), isEmpty);
  });

  test('an id that is not a plain file name is refused when written', () async {
    final t0 = DateTime.utc(2026);
    final s = store();
    addTearDown(s.close);
    final entry = CacheEntry(
      id: '../a',
      key: 'https://example.com/a',
      url: Uri.parse('https://example.com/a'),
      statusCode: 200,
      headers: const {},
      requestTime: t0,
      responseTime: t0,
      storedAt: t0,
      lastAccessedAt: t0,
      size: 0,
    );
    final writer = await s.openWrite(entry);
    await expectLater(writer.commit(entry), throwsArgumentError);
    expect(await s.entryCount(), 0);
  });

  test('a replacement that fails keeps the version before, in memory and '
      'in the index', () async {
    final t0 = DateTime.utc(2026);
    CacheEntry entry(String etag) => CacheEntry(
      id: 'a',
      key: 'https://example.com/a',
      url: Uri.parse('https://example.com/a'),
      statusCode: 200,
      headers: {'etag': etag},
      requestTime: t0,
      responseTime: t0,
      storedAt: t0,
      lastAccessedAt: t0,
      size: 4,
    );
    Future<void> write(DiskStore s, String etag, String body) async {
      final writer = await s.openWrite(entry(etag));
      writer.add(utf8.encode(body));
      await writer.commit(entry(etag));
    }

    Future<String> read(DiskStore s) async {
      final stored = await s.openRead((await s.get('a'))!);
      return utf8.decodeStream(stored!.body);
    }

    var s = store();
    await write(s, '"1"', 'old!');
    await s.flush();
    // The headers file of the new version cannot be moved into place.
    DiskStore.debugBeforeFileOperation = (operation, path) async {
      if (operation == 'rename' && path.endsWith('.headers')) {
        throw FileSystemException('Refused', path);
      }
    };
    addTearDown(() => DiskStore.debugBeforeFileOperation = null);
    await expectLater(write(s, '"2"', 'new!'), throwsA(anything));
    DiskStore.debugBeforeFileOperation = null;
    expect((await s.get('a'))?.etag, '"1"');
    expect(await read(s), 'old!');
    await s.close();
    s = store();
    addTearDown(s.close);
    expect((await s.get('a'))?.etag, '"1"');
    expect(await read(s), 'old!');
  });

  group('locking', () {
    test('a second store in the same isolate is locked', () async {
      final first = store();
      addTearDown(first.close);
      await first.entries();
      final second = store();
      addTearDown(second.close);
      await expectLater(
        second.entries(),
        throwsA(isA<NetCacheStoreLockedException>()),
      );
    });

    group('a store of this isolate whose close started', () {
      /// Holds the release of the directory of the store that closes until
      /// the returned completer completes.
      Completer<void> holdRelease() {
        final release = Completer<void>();
        DiskStore.debugBeforeLockRelease = () => release.future;
        return release;
      }

      test('a store that opens its directory meanwhile waits for the close '
          'to end, and uses the disk', () async {
        final first = store();
        await first.entries();
        final release = holdRelease();
        final closing = first.close();
        final second = store();
        addTearDown(second.close);
        var opened = false;
        final entries = second.entries().whenComplete(() => opened = true);
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(opened, isFalse);
        DiskStore.debugBeforeLockRelease = null;
        release.complete();
        await closing;
        expect(await entries, isEmpty);
        expect(await second.isDiskAvailable(), isTrue);
      });

      test(
        'one whose close started while it was still opening: a store '
        'that opens the directory once it opened waits for the close too',
        () async {
          final first = store();
          final release = holdRelease();
          final opening = first.entries();
          final closing = first.close();
          await opening.then((_) {}, onError: (Object _) {});
          await Future<void>.delayed(const Duration(milliseconds: 50));
          final second = store();
          addTearDown(second.close);
          final entries = second.entries();
          await Future<void>.delayed(const Duration(milliseconds: 50));
          DiskStore.debugBeforeLockRelease = null;
          release.complete();
          await closing;
          expect(await entries, isEmpty);
          expect(await second.isDiskAvailable(), isTrue);
        },
      );

      test('a store that could not open the directory deletes what is there '
          'at a clear once the close ends', () async {
        final first = harness(store());
        first.respond(200, body: 'of A', headers: cacheable);
        await first.get();
        final errors = <Object>[];
        final second = Harness(
          store: store(fallbackToMemory: true, errors: errors),
        );
        addTearDown(second.close);
        await second.cache.count();
        expect(errors, [isA<NetCacheStoreLockedException>()]);
        // The cache closes its store once its own work ended: the clear
        // starts once the store's close reached the release of the lock.
        final reached = Completer<void>();
        final release = Completer<void>();
        DiskStore.debugBeforeLockRelease = () {
          if (!reached.isCompleted) reached.complete();
          return release.future;
        };
        final closing = first.close();
        await reached.future;
        final clear = second.cache.clear();
        await pumpEventQueue();
        DiskStore.debugBeforeLockRelease = null;
        release.complete();
        await closing;
        await clear;
        expect(errors, hasLength(1));
        // Before the second one closes, which would try again.
        final next = store();
        addTearDown(next.close);
        expect(await next.entries(), isEmpty);
      });

      for (final (name, make) in <(String, Harness Function(DiskStore))>[
        ('a cache', harness),
        (
          'a cache with a memory layer',
          (s) {
            final h = Harness(store: s, memoryMaxBytes: 1 << 20);
            addTearDown(h.close);
            return h;
          },
        ),
        (
          'a cache that keeps authorized responses in memory only',
          (s) {
            final h = Harness(
              store: s,
              memoryMaxBytes: 1 << 20,
              storeAuthorizedResponses: AuthorizedStorage.memoryOnly,
            );
            addTearDown(h.close);
            return h;
          },
        ),
      ]) {
        for (final busy in [
          '',
          ' while it downloads',
          ' right after a get',
          ' while it opens',
        ]) {
          test('a store that opens the directory right after the close of '
              '$name there was called$busy waits for it, and uses the '
              'disk', () async {
            final first = make(store());
            first.respond(200, body: 'of A', headers: cacheable);
            // The first get opens the store.
            final opening = first.get().then((_) {}, onError: (Object _) {});
            if (busy != ' while it opens') await opening;
            StreamController<List<int>>? body;
            Future<void>? pending;
            if (busy == ' while it downloads') {
              body = StreamController<List<int>>();
              first.serve(
                (_) => FakeResponse(
                  200,
                  body: body!.stream,
                  headers: {'date': httpDate(first.clock.now()), ...cacheable},
                ),
                '$url/big',
              );
              pending = first
                  .get(path: '$url/big')
                  .then((_) {}, onError: (Object _) {});
              body.add(List.filled(64 * 1024, 1));
              await untilWriting();
            } else if (busy == ' right after a get') {
              first.respond(
                200,
                body: 'x' * 100000,
                headers: cacheable,
                path: '$url/c',
              );
              // Stopped by the close, or stored before it.
              pending = first
                  .get(path: '$url/c')
                  .then((_) {}, onError: (Object _) {});
            }
            final closing = first.close();
            if (busy == ' while it opens') {
              // The first store took the directory (else the second one
              // could take it first, and the test would show nothing).
              final lock = File('${dir().path}/lock');
              while (!lock.existsSync()) {
                await Future<void>.delayed(const Duration(milliseconds: 1));
              }
            }
            final errors = <Object>[];
            final second = store(fallbackToMemory: true, errors: errors);
            addTearDown(second.close);
            final available = second.isDiskAvailable();
            // Not awaited: the download that the close stopped no longer
            // reads it.
            body?.close().ignore();
            await pending;
            await opening;
            await closing;
            expect(await available, isTrue);
            expect(errors, isEmpty);
          });
        }
      }

      test('a store that could not open the directory deletes what is there '
          'at a clear right after the close of the cache there was '
          'called', () async {
        final first = harness(store());
        first.respond(200, body: 'of A', headers: cacheable);
        await first.get();
        final errors = <Object>[];
        final second = Harness(
          store: store(fallbackToMemory: true, errors: errors),
        );
        addTearDown(second.close);
        await second.cache.count();
        expect(errors, [isA<NetCacheStoreLockedException>()]);
        final closing = first.close();
        await second.cache.clear();
        await closing;
        expect(errors, hasLength(1));
        expect(second.errors, isEmpty);
        // Before the second one closes, which would try again.
        final next = store();
        addTearDown(next.close);
        expect(await next.entries(), isEmpty);
      });

      /// Holds the release of the directory of the next store that closes,
      /// until the returned completer completes; [reached] completes once
      /// that store got there. Stores that close later release theirs as
      /// usual.
      ({Completer<void> reached, Completer<void> release}) holdNextRelease() {
        final reached = Completer<void>();
        final release = Completer<void>();
        DiskStore.debugBeforeLockRelease = () {
          if (reached.isCompleted) return Future<void>.value();
          reached.complete();
          return release.future;
        };
        addTearDown(() {
          DiskStore.debugBeforeLockRelease = null;
          if (!release.isCompleted) release.complete();
        });
        return (reached: reached, release: release);
      }

      test('a store that opens the directory while the store that waited '
          'with it for a close took it, and started to close, waits for that '
          'close too, and uses the disk', () async {
        final first = store();
        await first.entries();
        final held = holdNextRelease();
        final closingFirst = first.close();
        await held.reached.future;
        // The second store waits for the first one, and starts to close
        // meanwhile (as its cache would).
        final second = store();
        final opening = second.entries().then((_) {}, onError: (Object _) {});
        final errors = <Object>[];
        final third = store(fallbackToMemory: true, errors: errors);
        addTearDown(third.close);
        final available = third.isDiskAvailable();
        // Both wait for the first one now.
        await Future<void>.delayed(const Duration(milliseconds: 50));
        second.closeStarted();
        final closingSecond = second.close();
        held.release.complete();
        await closingFirst;
        await opening;
        await closingSecond;
        expect(await available, isTrue);
        expect(errors, isEmpty);
      });

      test(
        'a store that could not open the directory deletes what is there '
        'at a clear, while the store that waited with it for a close took '
        'the directory and started to close: once that close ended',
        () async {
          final first = harness(store());
          first.respond(200, body: 'of A', headers: cacheable);
          await first.get();
          final errors = <Object>[];
          final sweeping = Harness(
            store: store(fallbackToMemory: true, errors: errors),
          );
          addTearDown(sweeping.close);
          await sweeping.cache.count();
          expect(errors, [isA<NetCacheStoreLockedException>()]);
          final held = holdNextRelease();
          final closingFirst = first.close();
          await held.reached.future;
          final secondErrors = <Object>[];
          final second = store(fallbackToMemory: true, errors: secondErrors);
          final opening = second.entries().then((_) {}, onError: (Object _) {});
          await pumpEventQueue();
          final clear = sweeping.cache.clear();
          await Future<void>.delayed(const Duration(milliseconds: 50));
          second.closeStarted();
          final closingSecond = second.close();
          held.release.complete();
          await closingFirst;
          await opening;
          await closingSecond;
          await clear;
          // Neither found the directory held by the other.
          expect(secondErrors, isEmpty);
          expect(errors, hasLength(1));
          expect(sweeping.errors, isEmpty);
          // Before the sweeping one closes, which would try again.
          final next = store();
          addTearDown(next.close);
          expect(await next.entries(), isEmpty);
        },
      );

      for (final sweep in [false, true]) {
        test(
          sweep
              ? 'a store that could not open the directory deletes what is '
                    'there at a clear while one that is closed itself is still '
                    'opening it: once that close ended'
              : 'a store that opens the directory while one that is closed '
                    'itself is still opening it waits for that close, and uses '
                    'the disk',
          () async {
            final before = harness(store());
            before.respond(200, body: 'of A', headers: cacheable);
            await before.get();
            await before.close();
            final errors = <Object>[];
            Harness? sweeping;
            if (sweep) {
              final holder = store();
              await holder.entries();
              sweeping = Harness(
                store: store(fallbackToMemory: true, errors: errors),
              );
              addTearDown(sweeping.close);
              await sweeping.cache.count();
              expect(errors, [isA<NetCacheStoreLockedException>()]);
              await holder.close();
            }
            // Something for the open to remove: its turn holds the open,
            // once it took the directory.
            File(
              '${dir().path}${Platform.pathSeparator}tmp'
              '${Platform.pathSeparator}left',
            ).writeAsStringSync('x');
            final reached = Completer<void>();
            final release = Completer<void>();
            DiskStore.debugBeforeFileOperation = (operation, path) {
              if (operation != 'delete' || !path.endsWith('tmp')) {
                return Future<void>.value();
              }
              if (!reached.isCompleted) reached.complete();
              return release.future;
            };
            addTearDown(() {
              DiskStore.debugBeforeFileOperation = null;
              if (!release.isCompleted) release.complete();
            });
            final first = store();
            final opening = first.entries().then(
              (_) {},
              onError: (Object _) {},
            );
            // The app closes the store itself, while it opens.
            final closing = first.close();
            await reached.future;
            DiskStore.debugBeforeFileOperation = null;
            if (sweep) {
              final clear = sweeping!.cache.clear();
              await pumpEventQueue();
              release.complete();
              await opening;
              await closing;
              await clear;
              expect(errors, hasLength(1));
              expect(sweeping.errors, isEmpty);
              final next = store();
              addTearDown(next.close);
              expect(await next.entries(), isEmpty);
            } else {
              final second = store(fallbackToMemory: true, errors: errors);
              addTearDown(second.close);
              final available = second.isDiskAvailable();
              await pumpEventQueue();
              release.complete();
              await opening;
              await closing;
              expect(await available, isTrue);
              expect(errors, isEmpty);
            }
          },
        );
      }

      test('the directory closed and opened again twice in a row: each store '
          'that opens it waits for the close of the one before, and uses the '
          'disk', () async {
        var current = store();
        await current.entries();
        for (var i = 0; i < 2; i++) {
          final release = holdRelease();
          addTearDown(() {
            if (!release.isCompleted) release.complete();
          });
          final closing = current.close();
          final errors = <Object>[];
          final next = store(fallbackToMemory: true, errors: errors);
          addTearDown(next.close);
          final available = next.isDiskAvailable();
          await Future<void>.delayed(const Duration(milliseconds: 20));
          DiskStore.debugBeforeLockRelease = null;
          release.complete();
          await closing;
          expect(await available, isTrue, reason: 'store ${i + 2}');
          expect(errors, isEmpty, reason: 'store ${i + 2}');
          current = next;
        }
      });

      group('reached through another path', () {
        final sep = Platform.pathSeparator;
        String real() => dir().path;
        String link() => '${root.path}${sep}link';
        String dots() => '${root.path}${sep}other$sep..${sep}cache';

        setUp(() async {
          await dir().create(recursive: true);
          await Directory('${root.path}${sep}other').create();
          if (!Platform.isWindows) await Link(link()).create(dir().path);
        });

        for (final sweep in [false, true]) {
          for (final (name, closingAt, openingAt, linked)
              in <(String, String Function(), String Function(), bool)>[
                ('the closing one through a link', link, real, true),
                ('the other one through a link', real, link, true),
                ('the closing one through a path with ..', dots, real, false),
                ('the other one through a path with ..', real, dots, false),
              ]) {
            test(
              sweep
                  ? 'a store that could not open the directory deletes what '
                        'is there at a clear once the close of the store '
                        'there ended, $name'
                  : 'a store that opens the directory waits for the close of '
                        'the store there, and uses the disk, $name',
              () async {
                if (linked && _skippedOnWindows()) return;
                final first = harness(store(directory: Directory(closingAt())));
                first.respond(200, body: 'of A', headers: cacheable);
                await first.get();
                final errors = <Object>[];
                Harness? sweeping;
                if (sweep) {
                  sweeping = Harness(
                    store: store(
                      directory: Directory(openingAt()),
                      fallbackToMemory: true,
                      errors: errors,
                    ),
                  );
                  addTearDown(sweeping.close);
                  await sweeping.cache.count();
                  expect(errors, [isA<NetCacheStoreLockedException>()]);
                }
                final release = holdRelease();
                addTearDown(() {
                  if (!release.isCompleted) release.complete();
                });
                final closing = first.close();
                if (sweep) {
                  final clear = sweeping!.cache.clear();
                  await Future<void>.delayed(const Duration(milliseconds: 20));
                  DiskStore.debugBeforeLockRelease = null;
                  release.complete();
                  await closing;
                  await clear;
                  expect(errors, hasLength(1));
                  expect(sweeping.errors, isEmpty);
                  final next = store();
                  addTearDown(next.close);
                  expect(await next.entries(), isEmpty);
                } else {
                  final second = store(
                    directory: Directory(openingAt()),
                    fallbackToMemory: true,
                    errors: errors,
                  );
                  addTearDown(second.close);
                  final available = second.isDiskAvailable();
                  await Future<void>.delayed(const Duration(milliseconds: 20));
                  DiskStore.debugBeforeLockRelease = null;
                  release.complete();
                  await closing;
                  expect(await available, isTrue);
                  expect(errors, isEmpty);
                }
              },
            );
          }
        }
      });

      test('a deletion of what earlier runs left that waits for the close '
          'before a store that opens does takes the directory first, and '
          'the store that opens waits for it, and uses the disk', () async {
        final first = store();
        await first.entries();
        // A cache whose store could not use the directory: its clear
        // deletes what earlier runs left there once it can.
        final storeErrors = <Object>[];
        final cacheErrors = <Object>[];
        final sweeping = NetCache(
          store: store(fallbackToMemory: true, errors: storeErrors),
          memoryMaxBytes: 0,
          logLevel: LogLevel.none,
          onError: (error, _) => cacheErrors.add(error),
        );
        addTearDown(sweeping.close);
        await sweeping.count();
        expect(storeErrors, [isA<NetCacheStoreLockedException>()]);
        final reached = Completer<void>();
        final release = Completer<void>();
        DiskStore.debugBeforeLockRelease = () {
          if (!reached.isCompleted) reached.complete();
          return release.future;
        };
        final closing = first.close();
        await reached.future;
        final sweepWaits = Completer<void>();
        DiskStore.debugWaitsForClose = () {
          if (!sweepWaits.isCompleted) sweepWaits.complete();
        };
        final clear = sweeping.clear();
        await sweepWaits.future;
        final errors = <Object>[];
        final second = store(fallbackToMemory: true, errors: errors);
        addTearDown(second.close);
        final available = second.isDiskAvailable();
        await Future<void>.delayed(const Duration(milliseconds: 20));
        DiskStore.debugBeforeLockRelease = null;
        release.complete();
        await closing;
        await clear;
        expect(cacheErrors, isEmpty);
        expect(await available, isTrue);
        expect(errors, isEmpty);
      });

      test('the 10 seconds count in all: after a close that ends in 6 '
          'seconds, the store that waits waits for the close of a store that '
          'took the directory meanwhile only for what is left of them, then '
          'is locked out', () async {
        final first = store();
        await first.entries();
        DiskStore.debugBeforeLockRelease = () =>
            Future<void>.delayed(const Duration(seconds: 6));
        final closingFirst = first.close();
        final second = store();
        final secondOpen = second.entries().then<void>(
          (_) {},
          onError: (Object _) {},
        );
        // The second store waits for the close before the third does, and
        // takes the directory first.
        await Future<void>.delayed(const Duration(milliseconds: 50));
        final third = store();
        addTearDown(third.close);
        final watch = Stopwatch()..start();
        final thirdOpen = expectLater(
          third.entries(),
          throwsA(isA<NetCacheStoreLockedException>()),
        );
        // Closed while it waits: once it takes the directory, it is closing
        // (6 seconds again).
        final closingSecond = second.close();
        await thirdOpen;
        expect(watch.elapsed, greaterThanOrEqualTo(const Duration(seconds: 9)));
        await closingFirst;
        await secondOpen;
        await closingSecond;
      }, timeout: const Timeout(Duration(seconds: 60)));

      test('one that does not end in 10 seconds leaves the directory to it: '
          'the store that waits is locked out, as by an open one', () async {
        final first = store();
        await first.entries();
        final release = holdRelease();
        addTearDown(() {
          if (!release.isCompleted) release.complete();
        });
        final closing = first.close();
        final second = store();
        addTearDown(second.close);
        final watch = Stopwatch()..start();
        await expectLater(
          second.entries(),
          throwsA(isA<NetCacheStoreLockedException>()),
        );
        expect(watch.elapsed, greaterThanOrEqualTo(const Duration(seconds: 9)));
        DiskStore.debugBeforeLockRelease = null;
        release.complete();
        await closing;
      }, timeout: const Timeout(Duration(seconds: 60)));
    });

    test('resolvedPath is null before the store opens, then the path that it '
        'resolved when it opened, also once a link on the way leads '
        'elsewhere and after the close', () async {
      final sep = Platform.pathSeparator;
      final target = Directory('${root.path}${sep}target')..createSync();
      final other = Directory('${root.path}${sep}other')..createSync();
      final useLink = !Platform.isWindows;
      final link = Link('${root.path}${sep}alias');
      if (useLink) link.createSync(target.path);
      final s = store(directory: useLink ? Directory(link.path) : target);
      expect(s.resolvedPath, isNull);
      await s.entries();
      final resolved = target.resolveSymbolicLinksSync();
      expect(s.resolvedPath, resolved);
      if (useLink) link.updateSync(other.path);
      expect(s.resolvedPath, resolved);
      await s.close();
      expect(s.resolvedPath, resolved);
    });

    test('resolvedPath is set also when the store cannot use the directory, '
        'as another store holds it', () async {
      final first = store();
      addTearDown(first.close);
      await first.entries();
      final second = store(fallbackToMemory: true);
      addTearDown(second.close);
      expect(await second.isDiskAvailable(), isFalse);
      expect(second.resolvedPath, dir().resolveSymbolicLinksSync());
    });

    test('the directory can be used again after close', () async {
      final first = store();
      await first.entries();
      await first.close();
      final second = store();
      addTearDown(second.close);
      expect(await second.entries(), isEmpty);
    });

    test(
      'a store of another process fails with NetCacheStoreLockedException',
      () async {
        await dir().create(recursive: true);
        final process = await Process.start(Platform.resolvedExecutable, [
          'run',
          'test/fixtures/hold_lock.dart',
          dir().path,
        ]);
        addTearDown(process.kill);
        final ready = await process.stdout
            .transform(utf8.decoder)
            .transform(const LineSplitter())
            .first
            .timeout(const Duration(seconds: 60));
        expect(ready, 'ready');
        final s = store();
        addTearDown(s.close);
        await expectLater(
          s.entries(),
          throwsA(isA<NetCacheStoreLockedException>()),
        );
        await process.stdin.close();
        await process.exitCode;
      },
      timeout: const Timeout(Duration(minutes: 2)),
    );

    test('without fallbackToMemory, isDiskAvailable returns false, and the '
        'operations throw', () async {
      final first = store();
      addTearDown(first.close);
      await first.entries();
      final second = store();
      addTearDown(second.close);
      expect(await second.isDiskAvailable(), isFalse);
      await expectLater(
        second.entries(),
        throwsA(isA<NetCacheStoreLockedException>()),
      );
    });

    test('fallbackToMemory keeps working in memory', () async {
      final first = store();
      addTearDown(first.close);
      await first.entries();
      final errors = <Object>[];
      final second = store(fallbackToMemory: true, errors: errors);
      final h = harness(second);
      h.respond(200, body: 'memory', headers: cacheable);
      await h.get();
      expect(second.isUsingMemoryFallback, isTrue);
      expect(await second.isDiskAvailable(), isFalse);
      expect(await first.isDiskAvailable(), isTrue);
      expect(errors, [isA<NetCacheStoreLockedException>()]);
      expect((await h.get()).body, 'memory');
      expect(h.requests, 1);
    });
  });

  // The relative path whose current directory changed is tested in
  // net_image: the current directory belongs to the process, which runs
  // the other test files at the same time here.
  group('a link on the way that leads elsewhere once the store opened: '
      'the store goes on in the directory that it opened', () {
    final sep = Platform.pathSeparator;
    const ofA = {'authorization': 'Bearer A'};
    Uri url(String name) => Uri.parse('https://example.com/$name');

    /// The store of the cache opened last.
    late DiskStore disk;

    /// A cache over a store of [directory]: its client answers with the
    /// credentials of the request.
    NetCache open(Directory directory) {
      final cache = NetCache(
        store: disk = DiskStore(
          directory,
          maxBytes: 1 << 20,
          flushDelay: Duration.zero,
        ),
        client: MockClient(
          (request) async => http.Response(
            'of ${request.headers['authorization'] ?? 'nobody'}',
            200,
            headers: {'cache-control': 'max-age=3600'},
          ),
        ),
        logLevel: LogLevel.none,
      );
      addTearDown(cache.close);
      return cache;
    }

    /// Whether the cache of a next start on [directory] gives what it
    /// stored for user A at one of [names], to a request of user A or B.
    Future<bool> servesA(Directory directory, List<String> names) async {
      final next = NetCache(
        store: DiskStore(directory, maxBytes: 1 << 20),
        client: MockClient((request) async => http.Response('', 500)),
        logLevel: LogLevel.none,
      );
      try {
        for (final name in names) {
          for (final user in ['A', 'B']) {
            final response = await next.get(
              url(name),
              headers: {'authorization': 'Bearer $user'},
              policy: CachePolicy.cacheOnly,
            );
            if (response.body == 'of Bearer A') return true;
          }
        }
        return false;
      } finally {
        await next.close();
      }
    }

    for (final method in ['clearAuthorized', 'clear']) {
      for (final writes in [0, 1, 2]) {
        test('$method, after $writes writes since: it leaves nothing of the '
            'user in either directory, and wrote nothing in the other '
            'one', () async {
          if (Platform.isWindows) return;
          final a = Directory('${root.path}${sep}a')..createSync();
          final b = Directory('${root.path}${sep}b')..createSync();
          final link = Link('${root.path}${sep}alias')..createSync(a.path);
          final cache = open(Directory(link.path));
          await cache.getBytes(url('a0'), headers: ofA);
          await cache.flush();
          link.updateSync(b.path);
          for (var i = 0; i < writes; i++) {
            await cache.getBytes(url('w$i'), headers: ofA);
            await cache.flush();
          }
          await (method == 'clearAuthorized'
              ? cache.clearAuthorized()
              : cache.clear());
          await cache.close();
          final inB = b.listSync();
          final names = ['a0', for (var i = 0; i < writes; i++) 'w$i'];
          expect(await servesA(a, names), isFalse);
          expect(inB, isEmpty);
        });
      }
    }

    test('a link that leads elsewhere, then back: the store wrote nothing in '
        'the other directory, and a cache there finds nothing of the '
        'user', () async {
      if (Platform.isWindows) return;
      final a = Directory('${root.path}${sep}a')..createSync();
      final b = Directory('${root.path}${sep}b')..createSync();
      final link = Link('${root.path}${sep}alias')..createSync(a.path);
      final cache = open(Directory(link.path));
      await cache.getBytes(url('a0'), headers: ofA);
      await cache.flush();
      link.updateSync(b.path);
      for (var i = 0; i < 2; i++) {
        await cache.getBytes(url('w$i'), headers: ofA);
        await cache.flush();
      }
      link.updateSync(a.path);
      await cache.getBytes(url('w2'), headers: ofA);
      await cache.flush();
      await cache.clearAuthorized();
      await cache.close();
      final inB = b.listSync();
      const names = ['a0', 'w0', 'w1', 'w2'];
      expect(await servesA(b, names), isFalse);
      expect(await servesA(a, names), isFalse);
      expect(inB, isEmpty);
    });

    for (final to in ['another directory', 'nowhere']) {
      test('a store that could not open the directory, as another held it, '
          'whose link leads to $to now: a sign-out deletes what earlier runs '
          'stored in the directory that it resolved then', () async {
        if (Platform.isWindows) return;
        final a = Directory('${root.path}${sep}a')..createSync();
        final b = Directory('${root.path}${sep}b');
        if (to == 'another directory') b.createSync();
        final link = Link('${root.path}${sep}alias')..createSync(a.path);
        final earlier = open(a);
        await earlier.getBytes(url('a0'), headers: ofA);
        await earlier.close();
        // The file of a new index that an earlier run left, and one of
        // another in the other directory.
        File('${a.path}${sep}index.1a.tmp').writeAsStringSync('');
        if (to == 'another directory') {
          File('${b.path}${sep}index.2b.tmp').writeAsStringSync('');
        }
        final holder = DiskStore(a, maxBytes: 1 << 20);
        addTearDown(holder.close);
        await holder.entries();
        final errors = <Object>[];
        final cache = NetCache(
          store: disk = DiskStore(
            Directory(link.path),
            maxBytes: 1 << 20,
            fallbackToMemory: true,
            logLevel: LogLevel.none,
          ),
          client: MockClient((request) async => http.Response('', 500)),
          logLevel: LogLevel.none,
          onError: (error, _) => errors.add(error),
        );
        addTearDown(cache.close);
        expect(await disk.isDiskAvailable(), isFalse);
        expect(disk.resolvedPath, a.resolveSymbolicLinksSync());
        link.updateSync(b.path);
        // The sign-out waits for the close of the one that holds it.
        var waits = 0;
        DiskStore.debugWaitsForClose = () => waits++;
        final closing = holder.close();
        await cache.clearAuthorized();
        await closing;
        expect(waits, 1);
        expect(errors, isEmpty);
        String name(FileSystemEntity item) => item.path.split(sep).last;
        expect(a.listSync().map(name), everyElement(isIn(['lock', 'owner'])));
        expect(
          [if (b.existsSync()) ...b.listSync().map(name)],
          [if (to == 'another directory') 'index.2b.tmp'],
        );
        expect(await servesA(a, ['a0']), isFalse);
      });
    }

    test('a resolved path with U+FFFD (as Windows gives for a name that it '
        'cannot read): the store keeps its files where its path leads, which '
        'the resolved path may not lead to', () async {
      if (Platform.isWindows) return;
      final named = Directory('${root.path}${sep}a\u{FFFD}b')..createSync();
      final b = Directory('${root.path}${sep}b')..createSync();
      final link = Link('${root.path}${sep}alias')..createSync(named.path);
      final cache = open(Directory(link.path));
      await cache.getBytes(url('a0'));
      await cache.flush();
      expect(disk.resolvedPath, named.resolveSymbolicLinksSync());
      expect(disk.transientDirectory.path, '${link.path}${sep}files');
      link.updateSync(b.path);
      for (var i = 0; i < 2; i++) {
        await cache.getBytes(url('w$i'));
        await cache.flush();
      }
      await cache.close();
      expect(b.listSync(), isNotEmpty);
    });

    test('a store that could not open a directory whose resolved path has '
        'U+FFFD, whose link leads now to a directory that another store of '
        'the isolate holds: a sign-out deletes nothing there, and tells that '
        'it could not delete what earlier runs stored', () async {
      if (Platform.isWindows) return;
      final named = Directory('${root.path}${sep}a\u{FFFD}b')..createSync();
      final b = Directory('${root.path}${sep}b')..createSync();
      final link = Link('${root.path}${sep}alias')..createSync(named.path);
      final holder = DiskStore(named, maxBytes: 1 << 20);
      addTearDown(holder.close);
      await holder.entries();
      final errors = <Object>[];
      final cache = NetCache(
        store: disk = DiskStore(
          Directory(link.path),
          maxBytes: 1 << 20,
          fallbackToMemory: true,
          logLevel: LogLevel.none,
        ),
        client: MockClient((request) async => http.Response('', 500)),
        logLevel: LogLevel.none,
        onError: (error, _) => errors.add(error),
      );
      addTearDown(cache.close);
      expect(await disk.isDiskAvailable(), isFalse);
      await holder.close();
      link.updateSync(b.path);
      final other = NetCache(
        store: DiskStore(b, maxBytes: 1 << 20, flushDelay: Duration.zero),
        client: MockClient(
          (request) async => http.Response(
            'stored',
            200,
            headers: {'cache-control': 'max-age=3600'},
          ),
        ),
        memoryMaxBytes: 0,
        logLevel: LogLevel.none,
      );
      addTearDown(other.close);
      await other.getBytes(url('b0'));
      await other.flush();
      await cache.clearAuthorized();
      final response = await other.get(
        url('b0'),
        policy: CachePolicy.cacheOnly,
      );
      expect(response.body, 'stored');
      expect(
        errors,
        contains(
          isA<NetCacheStoreException>()
              .having(
                (error) => error.incompleteClear,
                'incompleteClear',
                isNotNull,
              )
              .having(
                (error) => error.message,
                'message',
                contains('in ${link.path} is in use'),
              ),
        ),
      );
    });

    test('a store that could not open the directory, as another held it, '
        'whose resolved directory is a link now to a directory that another '
        'store of the isolate holds: a sign-out deletes nothing there, and '
        'tells that it could not delete what earlier runs stored', () async {
      if (Platform.isWindows) return;
      final a = Directory('${root.path}${sep}a')..createSync();
      final b = Directory('${root.path}${sep}b')..createSync();
      final link = Link('${root.path}${sep}alias')..createSync(a.path);
      final holder = DiskStore(a, maxBytes: 1 << 20);
      addTearDown(holder.close);
      await holder.entries();
      final errors = <Object>[];
      final cache = NetCache(
        store: disk = DiskStore(
          Directory(link.path),
          maxBytes: 1 << 20,
          fallbackToMemory: true,
          logLevel: LogLevel.none,
        ),
        client: MockClient((request) async => http.Response('', 500)),
        logLevel: LogLevel.none,
        onError: (error, _) => errors.add(error),
      );
      addTearDown(cache.close);
      expect(await disk.isDiskAvailable(), isFalse);
      expect(disk.resolvedPath, a.resolveSymbolicLinksSync());
      await holder.close();
      a.renameSync('${root.path}${sep}a-before');
      Link(a.path).createSync(b.path);
      final other = NetCache(
        store: DiskStore(b, maxBytes: 1 << 20, flushDelay: Duration.zero),
        client: MockClient(
          (request) async => http.Response(
            'stored',
            200,
            headers: {'cache-control': 'max-age=3600'},
          ),
        ),
        memoryMaxBytes: 0,
        logLevel: LogLevel.none,
      );
      addTearDown(other.close);
      await other.getBytes(url('b0'));
      await other.flush();
      await cache.clearAuthorized();
      final response = await other.get(
        url('b0'),
        policy: CachePolicy.cacheOnly,
      );
      expect(response.body, 'stored');
      expect(
        errors,
        contains(
          isA<NetCacheStoreException>()
              .having(
                (error) => error.incompleteClear,
                'incompleteClear',
                isNotNull,
              )
              .having(
                (error) => error.message,
                'message',
                contains('${link.path} (resolved: ${a.path}) is in use'),
              ),
        ),
      );
    });

    test('what it stores since is found where it opened, and nowhere '
        'else', () async {
      if (Platform.isWindows) return;
      final a = Directory('${root.path}${sep}a')..createSync();
      final b = Directory('${root.path}${sep}b')..createSync();
      final link = Link('${root.path}${sep}alias')..createSync(a.path);
      final cache = open(Directory(link.path));
      await cache.getBytes(url('a0'));
      await cache.flush();
      link.updateSync(b.path);
      await cache.getBytes(url('w0'));
      await cache.flush();
      expect(
        disk.transientDirectory.path,
        '${a.resolveSymbolicLinksSync()}${sep}files',
      );
      await cache.close();
      expect(b.listSync(), isEmpty);
      final next = NetCache(
        store: DiskStore(a, maxBytes: 1 << 20),
        client: MockClient((request) async => http.Response('', 500)),
        logLevel: LogLevel.none,
      );
      addTearDown(next.close);
      for (final name in ['a0', 'w0']) {
        final response = await next.get(
          url(name),
          policy: CachePolicy.cacheOnly,
        );
        expect(response.body, 'of nobody');
      }
    });

    for (final keeps in [true, false]) {
      test('a body cut off, and a sign-out whose index cannot be written, '
          'once the link leads elsewhere: '
          '${keeps ? 'the part of the body and ' : 'no part is kept, and '}'
          'the mark of the sign-out ${keeps ? 'are' : 'is'} in the directory '
          'that it opened', () async {
        if (keeps) continueDownloads();
        if (Platform.isWindows) return;
        final a = Directory('${root.path}${sep}a')..createSync();
        final b = Directory('${root.path}${sep}b')..createSync();
        final link = Link('${root.path}${sep}alias')..createSync(a.path);
        var refused = false;
        Future<void> refuse(String operation, String path) async {
          final name = path.split(sep).last;
          if (refused &&
              (operation == 'append' && name == 'index' ||
                  operation == 'rename' && name.startsWith('index.'))) {
            throw FileSystemException('Refused by the test', path);
          }
        }

        DiskStore.debugRetryOnNoPlatform = true;
        DiskStore.debugBeforeFileOperation = refuse;
        DiskStore.debugBeforeIndexAppend = (path) => refuse('append', path);
        addTearDown(() => DiskStore.debugBeforeIndexAppend = null);
        const length = 2000;
        var cut = true;
        final cache = NetCache(
          store: disk = DiskStore(
            Directory(link.path),
            maxBytes: 16 << 20,
            flushDelay: const Duration(hours: 1),
            logLevel: LogLevel.none,
          ),
          memoryMaxBytes: 0,
          retry: RetryOptions.none,
          resume: const ResumeOptions(minBytes: 1),
          logLevel: LogLevel.none,
          client: MockClient.streaming((request, _) async {
            final body = utf8.encode('A' * length);
            final headers = {
              'cache-control': 'max-age=600',
              'etag': '"v1"',
              'accept-ranges': 'bytes',
            };
            if (request.url.path == '/part' && cut) {
              cut = false;
              return http.StreamedResponse(
                () async* {
                  yield body.sublist(0, length ~/ 2);
                  throw http.ClientException('Connection reset');
                }(),
                200,
                contentLength: length,
                headers: headers,
                request: request,
              );
            }
            return http.StreamedResponse(
              Stream.value(body),
              200,
              contentLength: length,
              headers: headers,
              request: request,
            );
          }),
        );
        addTearDown(cache.close);
        await cache.getBytes(url('a0'), headers: ofA);
        await cache.flush();
        link.updateSync(b.path);
        await expectLater(
          cache.get(url('part'), headers: ofA),
          throwsA(isA<NetCacheNetworkException>()),
        );
        // The store keeps the part once the request failed.
        await cache.flush();
        expect(
          Directory('${a.path}${sep}partial').listSync(),
          keeps ? isNotEmpty : isEmpty,
        );
        refused = true;
        await cache.clearAuthorized();
        expect(File('${a.path}${sep}pending-clear').existsSync(), isTrue);
        expect(b.listSync(), isEmpty);
      });
    }
  });

  test('a body read from disk is kept in the memory layer', () async {
    final directory = dir('memory-read');
    final first = harness(store(directory: directory));
    first.respond(200, body: 'stored', headers: cacheable);
    await first.get();
    await first.close();

    final reopened = store(directory: directory);
    final h = Harness(store: reopened, memoryMaxBytes: 1 << 20);
    addTearDown(h.close);
    expect((await h.get()).body, 'stored');
    await settle();
    final entry = (await reopened.entries()).single;
    await File(reopened.fileOf(entry)!.path).delete();
    expect((await h.get()).body, 'stored');
    expect(h.requests, 0);
  });

  group('files', () {
    test('getFile returns the stored body with an extension', () async {
      final h = harness(store());
      h.respond(
        200,
        body: 'video',
        headers: {...cacheable, 'content-type': 'video/mp4'},
      );
      final file = await h.cache.getFile(uri);
      expect(file.file.path, endsWith('.mp4'));
      expect(await file.file.readAsString(), 'video');
      expect(file.info.isStored, isTrue);
      final again = await h.cache.getFile(uri);
      expect(again.file.path, file.file.path);
      expect(again.info.source, CacheSource.cache);
      expect(h.requests, 1);
    });

    test('getFile with a Range header uses the stored body', () async {
      final h = harness(store());
      h.respond(200, body: 'video', headers: cacheable);
      final file = await h.cache.getFile(uri, headers: {'range': 'bytes=0-'});
      expect(await file.file.readAsString(), 'video');
      expect(file.info.isStored, isTrue);
      expect(h.requests, 1);
    });

    test('getFile uses the given extension', () async {
      final h = harness(store());
      h.respond(200, body: 'x', headers: cacheable);
      final file = await h.cache.getFile(uri, extension: 'm3u8');
      expect(file.file.path, endsWith('.m3u8'));
    });

    test('getFile with another extension copies the stored body', () async {
      final h = harness(store());
      h.respond(
        200,
        body: 'video',
        headers: {...cacheable, 'content-type': 'video/mp4'},
      );
      final first = await h.cache.getFile(uri);
      final second = await h.cache.getFile(uri, extension: 'mov');
      expect(second.file.path, endsWith('.mov'));
      expect(await second.file.readAsString(), 'video');
      expect(await first.file.exists(), isTrue);
      expect(h.requests, 1);
    });

    test('overlapping getFile calls for a response that may not be stored '
        'get separate files', () async {
      final h = harness(store());
      h.respond(
        200,
        body: 'private',
        headers: {'cache-control': 'no-store', 'content-type': 'text/plain'},
      );
      final files = await Future.wait([
        h.cache.getFile(uri),
        h.cache.getFile(uri),
      ]);
      expect(files[0].file.path, isNot(files[1].file.path));
      for (final file in files) {
        expect(await file.file.readAsString(), 'private');
      }
    });

    test('getFile writes a response that may not be stored to a temporary '
        'file', () async {
      final h = harness(store());
      h.respond(
        200,
        body: 'private',
        headers: {'cache-control': 'no-store', 'content-type': 'text/plain'},
      );
      final file = await h.cache.getFile(uri);
      expect(await file.file.readAsString(), 'private');
      expect(file.file.path, endsWith('.txt'));
      expect(file.info.isStored, isFalse);
      expect(file.info.source, CacheSource.network);
      expect(file.isTemporary, isTrue);
      expect(file.notStoredReason, NotStoredReason.noStore);
      expect(await h.cache.count(), 0);
      expect(await h.cache.totalBytes(), 0);

      // Not reused: the next call downloads again.
      final again = await h.cache.getFile(uri);
      expect(again.file.path, isNot(file.file.path));
      expect(h.requests, 2);

      // release deletes a temporary file.
      file.release();
      await settle();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(await file.file.exists(), isFalse);
    });

    test('a stored file is not temporary', () async {
      final h = harness(store());
      h.respond(200, body: 'x', headers: cacheable);
      final file = await h.cache.getFile(uri);
      expect(file.isTemporary, isFalse);
      expect(file.notStoredReason, isNull);
      file.release();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(await file.file.exists(), isTrue);
    });

    test('temporary files give the reason they were not stored', () async {
      final h = harness(store(maxBytes: 4));
      h.respond(200, body: 'too large', headers: cacheable);
      final large = await h.cache.getFile(uri);
      expect(large.notStoredReason, NotStoredReason.tooLarge);
      expect(large.info.notStoredReason, NotStoredReason.tooLarge);

      h.respond(200, body: 'x', headers: cacheable);
      final copy = await h.cache.getFile(uri, policy: CachePolicy.networkOnly);
      expect(copy.notStoredReason, NotStoredReason.policy);

      h.respond(200, body: 'mov', headers: cacheable);
      await h.cache.getFile(uri);
      final other = await h.cache.getFile(uri, extension: 'mov');
      expect(other.notStoredReason, NotStoredReason.otherExtension);
    });

    test('a body larger than the store once it arrives is downloaded again '
        'into a temporary file', () async {
      final h = harness(store(maxBytes: 4));
      h.serve(
        (_) => FakeResponse(
          200,
          body: Stream.fromIterable([
            [1, 2, 3],
            [4, 5, 6],
          ]),
          headers: cacheable,
        ),
      );
      final file = await h.cache.getFile(uri);
      expect(await file.file.readAsBytes(), [1, 2, 3, 4, 5, 6]);
      expect(file.isTemporary, isTrue);
      expect(file.notStoredReason, NotStoredReason.storeFailed);
    });

    test('getFile does not return the old body when the new one is not '
        'stored', () async {
      final h = harness(store(maxBytes: 10));
      h.respond(200, body: 'old', headers: {'cache-control': 'max-age=0'});
      await h.get();
      h.serve(
        (_) => FakeResponse(
          200,
          body: Stream.fromIterable([
            [1, 2, 3, 4],
            [5, 6, 7, 8],
            [9, 10, 11, 12],
          ]),
          headers: cacheable,
        ),
      );
      final file = await h.cache.getFile(uri);
      expect(await file.file.readAsBytes(), [for (var i = 1; i <= 12; i++) i]);
      expect(file.isTemporary, isTrue);
      expect(file.notStoredReason, NotStoredReason.storeFailed);
    });

    test('getFile returns the variant the request selected', () async {
      final h = harness(store());
      h.serve(
        (request) => FakeResponse(
          200,
          body: 'for ${request.headers['authorization']}',
          headers: {...cacheable, 'vary': 'authorization'},
        ),
      );
      Future<CachedFile> fileFor(String user) => h.cache.getFile(
        uri,
        headersBuilder: () async => {'authorization': user},
      );
      await fileFor('b');
      h.clock.advance(const Duration(seconds: 1));
      await fileFor('a');
      final file = await fileFor('b');
      expect(file.info.source, CacheSource.cache);
      expect(await file.file.readAsString(), 'for b');
      expect(h.requests, 2);
    });

    test('without a disk store, temporary files go to a directory that only '
        'this user writes to', () async {
      final h = Harness();
      addTearDown(h.close);
      h.respond(200, body: 'x', headers: {'cache-control': 'no-store'});
      final file = await h.cache.getFile(uri);
      expect(await file.file.readAsString(), 'x');
      final sep = Platform.pathSeparator;
      final env = Platform.environment;
      if (Platform.isLinux) {
        // The user's cache directory, unless that place is taken, not the
        // shared /tmp itself.
        final base = env['XDG_CACHE_HOME'] ?? '${env['HOME']}$sep.cache';
        final parent = file.file.parent.path;
        if (parent != '$base${sep}net_cache_files') {
          expect(parent, startsWith('${Directory.systemTemp.path}$sep'));
        }
        expect(FileStat.statSync(parent).mode & 0x3f, 0);
      } else {
        expect(file.file.parent.path, startsWith(Directory.systemTemp.path));
      }
    });

    group('on Linux, the directory of temporary files', () {
      late Directory base;
      setUp(() async {
        base = await root.createTemp('home');
        debugTemporaryFilesBase = base.path;
      });
      tearDown(() => debugTemporaryFilesBase = null);

      int modeOf(String path) => FileStat.statSync(path).mode & 0x1ff;

      test('only this user can open', () async {
        if (!Platform.isLinux) return;
        final h = Harness();
        addTearDown(h.close);
        h.respond(200, body: 'x', headers: {'cache-control': 'no-store'});
        final file = await h.cache.getFile(uri);
        final sep = Platform.pathSeparator;
        expect(file.file.parent.path, '${base.path}${sep}net_cache_files');
        expect(modeOf(file.file.parent.path) & 0x3f, 0);
      });

      test('is not one that others can open', () async {
        if (!Platform.isLinux) return;
        final sep = Platform.pathSeparator;
        final open = Directory('${base.path}${sep}net_cache_files');
        await open.create();
        File('${open.path}${sep}other').writeAsStringSync('');
        await Process.run('chmod', ['755', open.path]);
        final h = Harness();
        addTearDown(h.close);
        h.respond(200, body: 'x', headers: {'cache-control': 'no-store'});
        final file = await h.cache.getFile(uri);
        expect(file.file.parent.path, isNot(open.path));
        expect(modeOf(file.file.parent.path) & 0x3f, 0);
      });

      test('is not reached through a link', () async {
        if (!Platform.isLinux) return;
        final sep = Platform.pathSeparator;
        final elsewhere = await root.createTemp('elsewhere');
        await Link('${base.path}${sep}net_cache_files').create(elsewhere.path);
        final h = Harness();
        addTearDown(h.close);
        h.respond(200, body: 'x', headers: {'cache-control': 'no-store'});
        final file = await h.cache.getFile(uri);
        expect(
          file.file.resolveSymbolicLinksSync(),
          isNot(startsWith(elsewhere.path)),
        );
        expect(modeOf(file.file.parent.path) & 0x3f, 0);
      });
    });

    test('without a disk store, temporary files never follow links placed '
        'in the shared temporary directory', () async {
      if (_skippedOnWindows()) return;
      final sep = Platform.pathSeparator;
      final target = await Directory.systemTemp.createTemp('victim');
      addTearDown(() => target.delete(recursive: true));
      final old = File('${target.path}${sep}document')
        ..writeAsStringSync('keep');
      old.setLastModifiedSync(DateTime.now().subtract(const Duration(days: 3)));
      final planted = Link(
        '${Directory.systemTemp.path}${sep}net_cache_files_planted'
        '${DateTime.now().microsecondsSinceEpoch}',
      );
      await planted.create(target.path);
      addTearDown(planted.delete);
      resetTemporaryFileSweeps();
      final h = Harness();
      addTearDown(h.close);
      h.respond(200, body: 'x', headers: {'cache-control': 'no-store'});
      await h.cache.getFile(uri);
      expect(await old.exists(), isTrue);
    });

    test('temporary files older than the lifetime are deleted', () async {
      final h = harness(store());
      h.respond(200, headers: {'cache-control': 'no-store'});
      final old = await h.cache.getFile(uri);
      await old.file.setLastModified(
        DateTime.now().subtract(const Duration(hours: 25)),
      );
      resetTemporaryFileSweeps();
      final recent = await h.cache.getFile(uri);
      expect(await old.file.exists(), isFalse);
      expect(await recent.file.exists(), isTrue);

      await recent.file.setLastModified(
        DateTime.now().subtract(const Duration(hours: 2)),
      );
      resetTemporaryFileSweeps();
      await h.cache.getFile(
        uri,
        temporaryFileLifetime: const Duration(hours: 1),
      );
      expect(await recent.file.exists(), isFalse);
    });

    test(
      'a file that cannot be written gives a NetCacheStoreException',
      () async {
        final s = store();
        final h = harness(s);
        h.respond(200, headers: {'cache-control': 'no-store'});
        await h.get();
        // A file where the temporary directory should be.
        await s.transientDirectory.delete(recursive: true);
        await File(s.transientDirectory.path).create();
        await expectLater(
          h.cache.getFile(uri),
          throwsA(isA<NetCacheStoreException>()),
        );
      },
    );

    test(
      'getFile throws NetCacheHttpStatusException for other statuses',
      () async {
        final h = harness(store());
        h.respond(404);
        await expectLater(
          h.cache.getFile(uri),
          throwsA(isA<NetCacheHttpStatusException>()),
        );
      },
    );

    test('getFile with a MemoryStore writes a temporary file', () async {
      final h = Harness();
      addTearDown(h.close);
      h.respond(200, body: 'in memory', headers: cacheable);
      final file = await h.cache.getFile(uri);
      addTearDown(() => file.file.delete().ignore());
      expect(await file.file.readAsString(), 'in memory');
      expect(file.isTemporary, isTrue);
      expect(file.notStoredReason, NotStoredReason.memoryOnly);
      expect(h.requests, 1);
    });

    test('a protected entry is not evicted until it is released', () async {
      final h = harness(store(maxBytes: 10));
      h
        ..respond(200, body: '123456', headers: cacheable)
        ..respond(
          200,
          body: '123456',
          headers: cacheable,
          path: 'https://example.com/b',
        );
      final file = await h.cache.getFile(uri);
      h.clock.advance(const Duration(seconds: 1));
      await h.get(path: 'https://example.com/b');
      await settle();
      expect(await h.cache.contains(url), isTrue);
      expect(await file.file.exists(), isTrue);
      file.release();
      h.respond(
        200,
        body: '123456',
        headers: cacheable,
        path: 'https://example.com/c',
      );
      h.clock.advance(const Duration(seconds: 1));
      await h.get(path: 'https://example.com/c');
      await settle();
      expect(await h.cache.contains(url), isFalse);
    });

    test('download reports progress and ends with the file', () async {
      final h = harness(store());
      h.serve(
        (_) => FakeResponse(
          200,
          body: Stream.fromIterable([
            [1, 2],
            [3, 4],
          ]),
          headers: {...cacheable, 'content-length': '4'},
          contentLength: 4,
        ),
      );
      final events = await h.cache.download(uri).toList();
      expect(events.map((e) => e.receivedBytes), [2, 4, 4]);
      expect(events.first.fraction, 0.5);
      expect(events.last.isDone, isTrue);
      expect(await events.last.file!.file.readAsBytes(), [1, 2, 3, 4]);
    });

    test('cancelling a download stops it and stores nothing', () async {
      final h = harness(store());
      final body = StreamController<List<int>>();
      addTearDown(body.close);
      h.serve((_) => FakeResponse(200, body: body.stream, headers: cacheable));
      final first = Completer<void>();
      final sub = h.cache.download(uri).listen((_) {
        if (!first.isCompleted) first.complete();
      });
      body.add([1, 2, 3]);
      await first.future;
      await sub.cancel();
      await settle();
      expect(await h.cache.count(), 0);
    });
  });

  group('Windows file errors', () {
    test('a rename that fails for a moment is retried', () async {
      DiskStore.debugRetryOnAllPlatforms = true;
      var failures = 0;
      DiskStore.debugBeforeFileOperation = (operation, path) async {
        if (operation == 'rename' && path.endsWith('.part') && failures < 2) {
          failures++;
          throw FileSystemException('in use', path);
        }
      };
      final h = harness(store());
      h.respond(200, body: 'stored', headers: cacheable);
      await h.get();
      await h.cache.flush();
      expect(failures, 2);
      expect(await h.cache.count(), 1);
    });

    test('a delete that keeps failing is retried at the next flush', () async {
      DiskStore.debugRetryOnAllPlatforms = true;
      var locked = true;
      DiskStore.debugBeforeFileOperation = (operation, path) async {
        if (operation == 'delete' && locked && path.contains('data')) {
          throw FileSystemException('in use', path);
        }
      };
      final h = harness(store());
      h.respond(200, headers: cacheable);
      await h.get();
      await h.cache.remove(url);
      expect(await dataFiles(), hasLength(1));
      locked = false;
      await h.cache.flush();
      expect(await dataFiles(), isEmpty);
    });

    test('a rename that keeps failing does not store the entry', () async {
      DiskStore.debugRetryOnAllPlatforms = true;
      DiskStore.debugBeforeFileOperation = (operation, path) async {
        if (operation == 'rename' && path.endsWith('.part')) {
          throw FileSystemException('in use', path);
        }
      };
      final h = harness(store());
      h.respond(200, body: 'body', headers: cacheable);
      expect((await h.get()).body, 'body');
      await settle();
      expect(await h.cache.count(), 0);
      expect(h.errors, isNotEmpty);
    });
  });

  test('with AuthorizedStorage.none, a 304 to an authorized request leaves '
      'the copy on disk as it was', () async {
    final s = store();
    final h = Harness(
      store: s,
      storeAuthorizedResponses: AuthorizedStorage.none,
    );
    addTearDown(h.close);
    h.serve(
      (r) => r.headers['if-none-match'] == '"1"'
          ? FakeResponse(304, headers: {'etag': '"1"', 'x-new': 'yes'})
          : FakeResponse(
              200,
              body: 'public',
              headers: {'cache-control': 'no-cache', 'etag': '"1"'},
            ),
    );
    await h.get();
    await h.cache.flush();
    final before = (await s.entries()).single;
    final changes = <CacheChangeType>[];
    final subscription = h.cache.updates.listen((c) => changes.add(c.type));
    addTearDown(subscription.cancel);
    final r = await h.get(headers: const {'authorization': 'Bearer t'});
    expect(r.body, 'public');
    await Future<void>.delayed(Duration.zero);
    // Nothing changed in the store, so nothing is reported.
    expect(changes, isNot(contains(CacheChangeType.notModified)));
    final after = (await s.entries()).single;
    expect(after.authorized, isFalse);
    expect(after.headers.containsKey('x-new'), isFalse);
    expect(after.responseTime, before.responseTime);
  });

  test('with AuthorizedStorage.none, a 304 to an authorized request leaves '
      'an entry kept authorized with another setting as it was', () async {
    final s = store();
    final first = harness(s);
    first.serve(
      (r) => r.headers['if-none-match'] == '"1"'
          ? FakeResponse(304, headers: {'etag': '"1"', 'x-new': 'yes'})
          : FakeResponse(
              200,
              body: 'mine',
              headers: {'cache-control': 'no-cache', 'etag': '"1"'},
            ),
    );
    await first.get(headers: const {'authorization': 'Bearer t'});
    await first.cache.flush();
    final before = (await s.entries()).single;
    expect(before.authorized, isTrue);
    final h = Harness(
      store: s,
      storeAuthorizedResponses: AuthorizedStorage.none,
    );
    addTearDown(h.close);
    h.serve((r) => FakeResponse(304, headers: {'etag': '"1"', 'x-new': 'yes'}));
    final r = await h.get(headers: const {'authorization': 'Bearer t'});
    expect(r.body, 'mine');
    final after = (await s.entries()).single;
    expect(after.headers.containsKey('x-new'), isFalse);
    expect(after.responseTime, before.responseTime);
  });

  test('a 304 for a version replaced while it was revalidated leaves the '
      'new version', () async {
    late NetCache cache;
    final client = _CallbackClient((request) async {
      if (request.headers['if-none-match'] == '"1"') {
        // Another request stores a new version meanwhile.
        await cache.put(
          'https://example.com/a',
          utf8.encode('new'),
          freshFor: const Duration(hours: 1),
        );
        return http.StreamedResponse(
          const Stream.empty(),
          304,
          headers: {'etag': '"1"', 'x-new': 'yes'},
          request: request,
        );
      }
      return http.StreamedResponse(
        Stream.value(utf8.encode('old')),
        200,
        headers: {'cache-control': 'no-cache', 'etag': '"1"'},
        request: request,
      );
    });
    cache = NetCache(
      store: store(),
      client: client,
      memoryMaxBytes: 0,
      logLevel: LogLevel.none,
    );
    addTearDown(cache.close);
    final a = Uri.parse('https://example.com/a');
    await cache.get(a);
    await cache.get(a);
    final entry = (await cache.entries()).single;
    expect(entry.headers.containsKey('x-new'), isFalse);
    expect((await cache.get(a, policy: CachePolicy.cacheOnly)).body, 'new');
  });

  for (final (wrapped, empty) in [
    (false, false),
    (true, false),
    (false, true),
    (true, true),
  ]) {
    test('a download that waits for a file does not stop the cache'
        '${wrapped ? ', with writers wrapped by another store' : ''}'
        '${empty ? ', with an empty body' : ''}', () async {
      // Closed by the test.
      // ignore: close_sinks
      final held = StreamController<List<int>>();
      final disk = DiskStore(dir(), maxBytes: 1 << 20, maxOpenFiles: 1);
      final cache = NetCache(
        store: wrapped ? _WrappingStore(disk) : disk,
        client: _CallbackClient(
          (request) async => http.StreamedResponse(
            request.url.path == '/a'
                ? held.stream
                // An empty body adds no bytes to the writer.
                : empty
                ? const Stream<List<int>>.empty()
                : Stream.value([2]),
            200,
            headers: {'cache-control': 'max-age=60'},
            request: request,
          ),
        ),
        memoryMaxBytes: 0,
        logLevel: LogLevel.none,
      );
      addTearDown(cache.close);
      Future<Uint8List> read(String path) async => (await cache.send(
        http.Request('GET', Uri.parse('https://example.com$path')),
      )).stream.toBytes();
      // /a holds the only file while its body arrives.
      final a = read('/a');
      held.add([1]);
      await untilWriting();
      // /b waits for the file, and its body ends at once.
      final b = read('/b');
      await Future<void>.delayed(const Duration(milliseconds: 100));
      unawaited(held.close());
      expect(await a.timeout(const Duration(seconds: 5)), [1]);
      expect(
        await b.timeout(const Duration(seconds: 5)),
        empty ? <int>[] : [2],
      );
      expect(await cache.count().timeout(const Duration(seconds: 5)), 2);
    });
  }

  for (final chunks in [2, 200]) {
    test('a download of $chunks chunks ends while a stopped read holds every '
        'file', () async {
      final disk = DiskStore(dir(), maxBytes: 64 << 20, maxOpenFiles: 1);
      final cache = NetCache(
        store: disk,
        client: _CallbackClient(
          (request) async => http.StreamedResponse(
            Stream.fromIterable([
              for (var i = 0; i < chunks; i++) List<int>.filled(64 * 1024, i),
            ]),
            200,
            headers: {'cache-control': 'max-age=60'},
            request: request,
          ),
        ),
        memoryMaxBytes: 0,
        logLevel: LogLevel.none,
      );
      addTearDown(cache.close);
      Future<http.StreamedResponse> send(String path) => cache.send(
        http.Request('GET', Uri.parse('https://example.com$path')),
      );
      await (await send('/a')).stream.drain<void>();
      // A read of the stored /a that stopped after its first bytes keeps the
      // only file open.
      final stopped = (await send('/a')).stream.listen(null);
      final first = Completer<void>();
      stopped.onData((_) {
        stopped.pause();
        if (!first.isCompleted) first.complete();
      });
      addTearDown(stopped.cancel);
      await first.future.timeout(const Duration(seconds: 5));
      expect(disk.debugFilesInUse, 1);
      // /b is passed on whole, and its body is stored once the read ends.
      final b = await (await send('/b')).stream
          .toBytes()
          .timeout(const Duration(seconds: 5));
      expect(b, hasLength(chunks * 64 * 1024));
      await stopped.cancel();
      await cache.flush();
      expect(await cache.count().timeout(const Duration(seconds: 5)), 2);
    });
  }

  for (final prepared in [false, true]) {
    test(
      'writers whose body ended go over maxOpenFiles by at most as many '
      'files${prepared ? ', also when their commit is prepared' : ''}',
      () async {
        final disk = DiskStore(dir(), maxBytes: 1 << 20, maxOpenFiles: 2);
        addTearDown(disk.close);
        int freeSlots() => int.parse(
          RegExp(r'free file slots (-?\d+)').firstMatch(disk.debugState)![1]!,
        );
        CacheEntry entry(int i) => CacheEntry(
          id: 'w$i',
          key: '$url/$i',
          url: Uri.parse('$url/$i'),
          statusCode: 200,
          headers: const {},
          requestTime: DateTime.utc(2026),
          responseTime: DateTime.utc(2026),
          storedAt: DateTime.utc(2026),
          lastAccessedAt: DateTime.utc(2026),
          size: 3,
          digest: '0000000000000003',
        );
        final writers = <StagedCacheWriter>[];
        for (var i = 0; i < 20; i++) {
          final writer = await disk.openWrite(entry(i)) as StagedCacheWriter;
          writer.add([1, 2, 3]);
          writers.add(writer);
        }
        var lowest = freeSlots();
        final finishing = [
          for (final (i, w) in writers.indexed)
            prepared ? w.prepareCommit(entry(i)) : w.finishWriting(),
        ];
        lowest = min(lowest, freeSlots());
        // Each writer gives its file back as it finishes.
        await Future.wait([
          for (final f in finishing)
            f.whenComplete(() => lowest = min(lowest, freeSlots())),
        ]).timeout(const Duration(seconds: 5));
        expect(lowest, greaterThanOrEqualTo(-2));
        for (final w in writers) {
          await w.abort();
        }
        expect(freeSlots(), 2);
      },
    );
  }

  test('a request that holds another version of the entry revalidates it '
      'instead of sharing a running revalidation', () async {
    final held = Completer<void>();
    final holding = Completer<void>();
    final revalidated = <String>[];
    final second = Completer<void>();
    final client = _CallbackClient((request) async {
      final etag = request.headers['if-none-match'];
      if (etag != null) revalidated.add(etag);
      if (etag == '"2"') second.complete();
      if (etag == '"1"') {
        holding.complete();
        await held.future;
      }
      if (etag != null) {
        return http.StreamedResponse(
          const Stream.empty(),
          304,
          headers: {'etag': etag},
          request: request,
        );
      }
      return http.StreamedResponse(
        Stream.value(utf8.encode('first')),
        200,
        headers: {'cache-control': 'no-cache', 'etag': '"1"'},
        request: request,
      );
    });
    final cache = NetCache(
      store: store(),
      client: client,
      memoryMaxBytes: 0,
      logLevel: LogLevel.none,
    );
    addTearDown(cache.close);
    Future<(String, Map<String, String>)> read() async {
      final response = await cache.send(http.Request('GET', uri));
      return (await response.stream.bytesToString(), response.headers);
    }

    expect((await read()).$1, 'first');
    final a = read();
    await holding.future.timeout(const Duration(seconds: 5));
    // Another version, stored while the first one is revalidated.
    await cache.put(
      url,
      utf8.encode('second'),
      freshFor: Duration.zero,
      headers: {'etag': '"2"'},
    );
    final b = read();
    // Sent while the first revalidation is still held.
    await second.future.timeout(const Duration(seconds: 5));
    held.complete();
    // Both get the version stored now, with its headers.
    for (final (body, headers) in [await a, await b]) {
      expect(body, 'second');
      expect(headers['etag'], '"2"');
      expect(headers['content-length'], '6');
    }
    expect(revalidated, ['"1"', '"2"']);
  });

  test('openRead tells that the entry was stored again', () async {
    final s = store();
    addTearDown(s.close);
    await _storeTestEntry(s, 'one', DateTime.utc(2026));
    final first = (await s.entries()).single;
    await _storeTestEntry(s, 'second', DateTime.utc(2026, 1, 2));
    final read = await s.openRead(first);
    expect(read!.replacedBy?.storedAt, DateTime.utc(2026, 1, 2));
    expect(await read.body.expand((c) => c).toList(), utf8.encode('second'));
    final range = await s.openReadRange(first, 0, 2);
    expect(range!.replacedBy, isNotNull);
    await range.body.drain<void>();
    final current = await s.openRead((await s.entries()).single);
    expect(current!.replacedBy, isNull);
    await current.body.drain<void>();
  });

  test('fileFor gives no file for a version stored over', () async {
    final s = store();
    addTearDown(s.close);
    await _storeTestEntry(s, 'one', DateTime.utc(2026));
    final first = (await s.entries()).single;
    expect(await s.fileFor(first), isNotNull);
    await _storeTestEntry(s, 'second', DateTime.utc(2026, 1, 2));
    expect(await s.fileFor(first), isNull);
    final file = await s.fileFor((await s.entries()).single);
    expect(await file!.readAsString(), 'second');
  });

  for (final (name, encrypted, whole) in [
    ('', false, false),
    (', encrypted', true, false),
    (', encrypted and read whole', true, true),
  ]) {
    group('a read of an entry stored again or removed$name', () {
      late DiskStore s;
      late Directory root;

      /// The bytes of a body of [length] bytes made of [byte].
      List<int> bodyOf(int byte, int length) => List.filled(length, byte);

      /// Stores a body of [length] bytes made of [byte] under one id, with
      /// the header `x-version: byte`, as stored at [storedAt].
      Future<CacheEntry> put(
        int byte,
        DateTime storedAt, {
        int length = 5,
      }) async {
        final entry = CacheEntry(
          id: 'a',
          key: url,
          url: uri,
          statusCode: 200,
          headers: {'x-version': '$byte'},
          requestTime: storedAt,
          responseTime: storedAt,
          storedAt: storedAt,
          lastAccessedAt: storedAt,
          size: length,
        );
        final writer = await s.openWrite(entry);
        writer.add(bodyOf(byte, length));
        return writer.commit(entry);
      }

      DiskStore open({int maxOpenFiles = 32}) => DiskStore(
        root,
        maxBytes: 64 << 20,
        flushDelay: Duration.zero,
        maxOpenFiles: maxOpenFiles,
        cipher: encrypted ? InsecureTestCipher() : null,
      );

      /// The files of the store, by directory.
      Future<List<String>> filesIn(String name) async => [
        await for (final f in Directory(
          '${root.path}${Platform.pathSeparator}$name',
        ).list())
          f.uri.pathSegments.last,
      ];

      /// Waits until the store has one body and one headers file.
      Future<void> untilOneVersion() async {
        for (var i = 0; i < 200; i++) {
          await s.flush();
          if ((await filesIn('data')).length == 1 &&
              (await filesIn('headers')).length == 1) {
            return;
          }
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        fail(
          'Files left: ${await filesIn('data')} ${await filesIn('headers')}',
        );
      }

      setUp(() {
        root = dir();
        s = open();
        addTearDown(() => s.close());
        // Small bodies are decrypted whole before they are returned.
        final before = DiskStore.decryptWholeBytes;
        DiskStore.decryptWholeBytes = whole ? 1 << 20 : 0;
        addTearDown(() => DiskStore.decryptWholeBytes = before);
      });

      test(
        'stored again before the body opens reads the version read',
        () async {
          final first = await put(1, DateTime.utc(2026));
          final read = await s.openRead(first);
          await put(2, DateTime.utc(2026, 1, 2), length: 7);
          expect(read!.replacedBy, isNull);
          expect(read.headers['x-version'], '1');
          expect(await read.body.expand((c) => c).toList(), bodyOf(1, 5));
          // The version stored now reads whole, and the first one's files
          // are gone once it was read.
          final current = await s.openRead((await s.entries()).single);
          expect(current!.headers['x-version'], '2');
          expect(await current.body.expand((c) => c).toList(), bodyOf(2, 7));
          await untilOneVersion();
        },
      );

      test('stored again while the body waits for a file reads the version '
          'read', () async {
        await s.close();
        s = open(maxOpenFiles: 1);
        final first = await put(1, DateTime.utc(2026));
        // Another entry's writer holds the only file.
        final other = first.copyWith(id: 'b', key: '${url}b');
        final holder = await s.openWrite(other);
        holder.add([0]);
        // Whole (decrypted at once) or when it is listened to, the body
        // waits for the file.
        final reading = s
            .openRead(first)
            .then(
              (read) async =>
                  (read!, await read.body.expand((c) => c).toList()),
            );
        await Future<void>.delayed(const Duration(milliseconds: 20));
        await put(2, DateTime.utc(2026, 1, 2), length: 7);
        await holder.commit(other.copyWith(size: 1));
        final (read, bytes) = await reading.timeout(const Duration(seconds: 5));
        expect(read.headers['x-version'], '1');
        expect(bytes, bodyOf(1, 5));
      });

      test(
        'stored again while the body is read reads the version read',
        () async {
          // Larger than the first read of a file.
          const length = 300 * 1024;
          final first = await put(1, DateTime.utc(2026), length: length);
          final read = await s.openRead(first);
          final received = <int>[];
          Future<void>? replacing;
          final done = Completer<void>();
          read!.body.listen(
            (chunk) {
              received.addAll(chunk);
              replacing ??= put(2, DateTime.utc(2026, 1, 2));
            },
            onDone: done.complete,
            onError: done.completeError,
          );
          await done.future.timeout(const Duration(seconds: 5));
          await replacing;
          expect(read.headers['x-version'], '1');
          expect(received, bodyOf(1, length));
          await untilOneVersion();
        },
      );

      test('removed before the body opens reads the version read, and its '
          'files go after', () async {
        final first = await put(1, DateTime.utc(2026));
        final read = await s.openRead(first);
        await s.remove(first.id);
        expect(await read!.body.expand((c) => c).toList(), bodyOf(1, 5));
        for (var i = 0; i < 200; i++) {
          await s.flush();
          if ((await filesIn('data')).isEmpty &&
              (await filesIn('headers')).isEmpty) {
            return;
          }
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        fail(
          'Files left: ${await filesIn('data')} ${await filesIn('headers')}',
        );
      });

      test(
        'a commit in progress does not mix the headers of two versions',
        () async {
          final first = await put(1, DateTime.utc(2026));
          // The second version's body waits to be moved into place, after
          // its headers file was written.
          final moving = Completer<void>();
          final release = Completer<void>();
          DiskStore.debugBeforeFileOperation = (operation, path) async {
            if (operation == 'rename' && path.endsWith('.part')) {
              if (!moving.isCompleted) moving.complete();
              await release.future;
            }
          };
          addTearDown(() => DiskStore.debugBeforeFileOperation = null);
          final second = put(2, DateTime.utc(2026, 1, 2), length: 7);
          await moving.future.timeout(const Duration(seconds: 5));
          final read = (await s.openRead(first))!;
          release.complete();
          await second;
          expect(read.headers['x-version'], '1');
          expect(await read.body.expand((c) => c).toList(), bodyOf(1, 5));
        },
      );

      test(
        'files of a version that fail to delete are deleted later',
        () async {
          DiskStore.debugRetryOnAllPlatforms = true;
          addTearDown(() => DiskStore.debugRetryOnAllPlatforms = false);
          await put(1, DateTime.utc(2026));
          // The first version's files refuse to go, for a while.
          var refused = 0;
          DiskStore.debugBeforeFileOperation = (operation, path) async {
            if (operation == 'delete' && refused < 12) {
              refused++;
              throw FileSystemException('In use', path);
            }
          };
          addTearDown(() => DiskStore.debugBeforeFileOperation = null);
          await put(2, DateTime.utc(2026, 1, 2), length: 7);
          await untilOneVersion();
          expect(refused, greaterThan(0));
        },
      );

      test(
        'files left by an interrupted store are removed when it opens',
        () async {
          await put(1, DateTime.utc(2026));
          await put(2, DateTime.utc(2026, 1, 2), length: 7);
          await untilOneVersion();
          final body = (await filesIn('data')).single;
          final headers = (await filesIn('headers')).single;
          await s.close();
          // Files of another version of the entry, as a crash leaves them.
          final stray = [
            File('${root.path}/data/${body}x'),
            File('${root.path}/headers/${headers}x'),
          ];
          for (final f in stray) {
            await f.writeAsBytes([1, 2, 3]);
          }
          s = open();
          final current = await s.openRead((await s.entries()).single);
          expect(await current!.body.expand((c) => c).toList(), bodyOf(2, 7));
          await untilOneVersion();
          expect(await filesIn('data'), [body]);
          expect(await filesIn('headers'), [headers]);
        },
      );
    });
  }

  group('an entry stored again just before its body is read', () {
    late _WrappingStore wrapping;
    late NetCache cache;
    late DateTime time;
    late Completer<void> answer;
    late int requests;
    late bool offline;

    /// Stores [body] for [url] in the disk store itself, with
    /// [cacheControl] and the ETag [etag].
    Future<void> storeDirectly(
      String body,
      String cacheControl,
      String etag,
    ) async {
      final bytes = utf8.encode(body);
      final entry = CacheEntry(
        id: entryId(NetCache.keyOf(url), const <String, String?>{}),
        key: NetCache.keyOf(url),
        url: uri,
        statusCode: 200,
        headers: {
          'date': httpDate(time),
          'cache-control': cacheControl,
          'etag': etag,
        },
        requestTime: time,
        responseTime: time,
        storedAt: time,
        lastAccessedAt: time,
        size: bytes.length,
      );
      final writer = await wrapping.inner.openWrite(entry);
      writer.add(bytes);
      await writer.commit(entry);
    }

    /// Stores a response with [cacheControl], 5 minutes old, and then
    /// stores another version (with [then]) just before a body is opened
    /// the [nth] time.
    Future<void> storeAndReplace(
      String cacheControl, {
      String then = 'max-age=600',
      int nth = 1,
    }) async {
      time = DateTime.now().toUtc().subtract(const Duration(minutes: 5));
      await storeDirectly('old', cacheControl, '"1"');
      time = DateTime.now().toUtc();
      var opened = 0;
      wrapping.beforeOpenRead = (entry) async {
        if (++opened == nth) await storeDirectly('fresh', then, '"2"');
      };
    }

    setUp(() async {
      answer = Completer<void>();
      requests = 0;
      offline = false;
      wrapping = _WrappingStore(store());
      cache = NetCache(
        store: wrapping,
        // Once the test lets it answer: not modified, so that a
        // revalidation in the background stores nothing and opens no body
        // meanwhile, or the body of another version for a download.
        client: _CallbackClient((request) async {
          requests++;
          if (offline) throw http.ClientException('offline', request.url);
          await answer.future;
          final etag = request.headers['if-none-match'];
          if (etag == null) {
            return http.StreamedResponse(
              Stream.value(utf8.encode('network')),
              200,
              headers: {'cache-control': 'no-store', 'etag': '"n"'},
              request: request,
            );
          }
          return http.StreamedResponse(
            const Stream.empty(),
            304,
            headers: {'etag': etag},
            request: request,
          );
        }),
        memoryMaxBytes: 0,
        logLevel: LogLevel.none,
      );
      addTearDown(cache.close);
      addTearDown(() {
        if (!answer.isCompleted) answer.complete();
      });
    });

    test('is served as the fresh entry it now is', () async {
      // Stale, served while it is revalidated.
      await storeAndReplace('max-age=0, stale-while-revalidate=600');
      final response = await cache.send(http.Request('GET', uri));
      expect(await response.stream.bytesToString(), 'fresh');
      expect(response.headers['etag'], '"2"');
      expect(response.cacheInfo.source, CacheSource.cache);
      expect(cache.stats.staleServed, 0);
    });

    test('is looked up again when it is stale, for a fresh hit', () async {
      await storeAndReplace(
        'max-age=600',
        then: 'max-age=0, stale-while-revalidate=600',
      );
      final response = await cache.send(http.Request('GET', uri));
      expect(await response.stream.bytesToString(), 'fresh');
      // Served stale while it is revalidated, not as a fresh hit.
      expect(response.cacheInfo.source, CacheSource.staleWhileRevalidate);
      expect(response.cacheInfo.isStale, isTrue);
      expect(requests, 1);
    });

    test('does not stand in for a failed request when it may not', () async {
      offline = true;
      await storeAndReplace('max-age=0', then: 'no-cache');
      await expectLater(
        cache.send(http.Request('GET', uri)),
        throwsA(isA<NetCacheNetworkException>()),
      );
      // The request is not sent again.
      expect(requests, 1);
    });

    for (final policy in [CachePolicy.standard, CachePolicy.cacheOnly]) {
      test('makes getFile make its request again (${policy.name})', () async {
        // After the lookup, which opens the body once, before the copy.
        await storeAndReplace('max-age=600', nth: 2);
        final progress = <int>[];
        final file = await cache.getFile(
          uri,
          policy: policy,
          onProgress: (p) => progress.add(p.receivedBytes),
        );
        addTearDown(file.release);
        // The version stored now is fresh: copied, without the network.
        expect(await file.file.readAsString(), 'fresh');
        expect(file.info.etag, '"2"');
        expect(file.notStoredReason, NotStoredReason.memoryOnly);
        expect(requests, 0);
        // The last progress is of the version copied.
        expect(progress.last, utf8.encode('fresh').length);
      });
    }
  });

  test('a range of an encrypted entry stored again as a shorter body is '
      'read as far as it goes', () async {
    final s = DiskStore(
      dir(),
      maxBytes: 1 << 20,
      flushDelay: Duration.zero,
      cipher: InsecureTestCipher(),
    );
    addTearDown(s.close);
    final before = DiskStore.decryptWholeBytes;
    // Small bodies are decrypted whole.
    DiskStore.decryptWholeBytes = 1 << 20;
    addTearDown(() => DiskStore.decryptWholeBytes = before);
    Future<CacheEntry> put(int length, DateTime storedAt) async {
      final entry = CacheEntry(
        id: 'a',
        key: url,
        url: uri,
        statusCode: 200,
        headers: const {},
        requestTime: storedAt,
        responseTime: storedAt,
        storedAt: storedAt,
        lastAccessedAt: storedAt,
        size: length,
      );
      final writer = await s.openWrite(entry);
      writer.add(List.filled(length, 1));
      return writer.commit(entry);
    }

    final first = await put(100, DateTime.utc(2026));
    await put(10, DateTime.utc(2026, 1, 2));
    final read = await s.openReadRange(first, 50, 100);
    expect(read!.replacedBy?.size, 10);
    expect(await read.body.expand((c) => c).toList(), isEmpty);
  });

  test('a store operation that fails after the cache closed is not '
      'reported', () async {
    final wrapping = _WrappingStore(store());
    final errors = <Object>[];
    final cache = NetCache(
      store: wrapping,
      client: _CallbackClient(
        (request) async => http.StreamedResponse(
          Stream.value([1, 2, 3]),
          200,
          headers: {'cache-control': 'max-age=600'},
          request: request,
        ),
      ),
      memoryMaxBytes: 0,
      logLevel: LogLevel.none,
      onError: (error, _) => errors.add(error),
    );
    addTearDown(cache.close);
    await (await cache.send(http.Request('GET', uri))).stream.drain<void>();
    // The hit changes the access time when the cache is closed already.
    final touching = Completer<void>();
    final closed = Completer<void>();
    wrapping.beforeTouch = () async {
      touching.complete();
      await closed.future;
    };
    await (await cache.send(http.Request('GET', uri))).stream.drain<void>();
    await touching.future.timeout(const Duration(seconds: 5));
    await cache.close();
    closed.complete();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(errors, isEmpty);
  });

  test('a read cancelled while it waits for a file does not open it', () async {
    final s = DiskStore(
      dir(),
      maxBytes: 1 << 20,
      flushDelay: Duration.zero,
      maxOpenFiles: 1,
    );
    addTearDown(s.close);
    final t0 = DateTime.utc(2026);
    CacheEntry entry(String id) => CacheEntry(
      id: id,
      key: '$url$id',
      url: Uri.parse('$url$id'),
      statusCode: 200,
      headers: const {},
      requestTime: t0,
      responseTime: t0,
      storedAt: t0,
      lastAccessedAt: t0,
      size: 3,
    );
    final writer = await s.openWrite(entry('a'));
    writer.add([1, 2, 3]);
    final stored = await writer.commit(entry('a'));
    // Another writer holds the only file.
    final holder = await s.openWrite(entry('b'));
    holder.add([0, 0, 0]);
    final read = await s.openRead(stored);
    final subscription = read!.body.listen(null);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    final opened = DiskStore.debugFilesOpened;
    final cancelled = subscription.cancel();
    // Gone, as when something else removed it: the cancelled read must not
    // fail when it gets the file slot.
    await s.fileOf(stored)!.delete();
    await holder.commit(entry('b'));
    await cancelled.timeout(const Duration(seconds: 5));
    expect(DiskStore.debugFilesOpened, opened);
  });

  test(
    'an update that loses to a new version leaves no headers file',
    () async {
      final s = store();
      addTearDown(s.close);
      final t0 = DateTime.utc(2026);
      CacheEntry entry(String etag, DateTime at) => CacheEntry(
        id: 'a',
        key: url,
        url: uri,
        statusCode: 200,
        headers: {'etag': etag, 'x-more': 'yes'},
        requestTime: at,
        responseTime: at,
        storedAt: at,
        lastAccessedAt: at,
        size: 1,
      );
      Future<CacheEntry> put(String etag, DateTime at) async {
        final writer = await s.openWrite(entry(etag, at));
        writer.add([1]);
        return writer.commit(entry(etag, at));
      }

      final first = await put('"1"', t0);
      // The new version is stored, and the files of the one before are to
      // be deleted, while the update writes its headers file.
      final writing = Completer<void>();
      final release = Completer<void>();
      DiskStore.debugBeforeFileOperation = (operation, path) async {
        if (operation == 'write' &&
            path.endsWith('.headers') &&
            !writing.isCompleted) {
          writing.complete();
          await release.future;
        }
      };
      addTearDown(() => DiskStore.debugBeforeFileOperation = null);
      final updating = s.update(
        (await s.get('a'))!.copyWith(
          headers: {...first.headers, 'x-more': 'updated'},
          hasAllHeaders: true,
        ),
      );
      await writing.future.timeout(const Duration(seconds: 5));
      DiskStore.debugBeforeFileOperation = null;
      await put('"2"', t0.add(const Duration(minutes: 1)));
      await s.flush();
      release.complete();
      await updating;
      final headers = Directory(
        '${dir().path}${Platform.pathSeparator}headers',
      );
      for (var i = 0; i < 100; i++) {
        await s.flush();
        if (headers.listSync().length == 1) return;
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      fail('Headers files: ${headers.listSync()}');
    },
  );

  test('a body kept in memory from a read of the version before is not '
      'served for the version stored now', () async {
    final disk = store();
    final front = MemoryFrontStore(disk, memoryMaxBytes: 1 << 20);
    addTearDown(front.close);
    // With microseconds, as the cache stores them (the index keeps
    // milliseconds).
    final t0 = DateTime.utc(2026, 1, 1, 0, 0, 0, 0, 250);
    Future<void> put(String body, DateTime at) async {
      final entry = CacheEntry(
        id: 'a',
        key: url,
        url: uri,
        statusCode: 200,
        headers: {'etag': '"$body"'},
        requestTime: at,
        responseTime: at,
        storedAt: at,
        lastAccessedAt: at,
        size: body.length,
        digest: bodyDigest(utf8.encode(body)),
      );
      final writer = await front.openWrite(entry);
      writer.add(utf8.encode(body));
      await writer.commit(entry);
    }

    await put('aaaaa', t0);
    // A read of the first version ends after the second is stored...
    final first = await front.openRead((await front.entries()).single);
    await put('bbbbb', t0.add(const Duration(minutes: 1)));
    expect(await utf8.decodeStream(first!.body), 'aaaaa');
    // ...and the second is revalidated (a 304).
    final second = (await front.entries()).single;
    await front.update(second.copyWith(headers: {'etag': '"bbbbb"'}));
    final read = await front.openRead((await front.entries()).single);
    expect(await utf8.decodeStream(read!.body), 'bbbbb');
  });

  group('directories deleted while the store is open', () {
    /// A body of 4 parts that arrive one after another.
    Stream<List<int>> parts(String text) async* {
      for (var i = 0; i < 4; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 1));
        yield utf8.encode('$text$i ');
      }
    }

    void serveParts(Harness h, String path) => h.serve(
      (_) => FakeResponse(200, body: parts(path), headers: cacheable),
      path,
    );

    for (final (deleted, encrypted) in [
      ('the cache directory', false),
      ('the cache directory', true),
      ('tmp', false),
      ('data', false),
    ]) {
      DiskStore open() => encrypted
          ? DiskStore(
              dir(),
              maxBytes: 1 << 20,
              flushDelay: Duration.zero,
              cipher: InsecureTestCipher(),
            )
          : store();

      test('$deleted${encrypted ? ', encrypted' : ''}: bodies are passed '
          'on, and stored again after one write failed', () async {
        // Windows does not delete the lock and index files the store has
        // open.
        if (deleted == 'the cache directory' && _skippedOnWindows()) return;
        final h = harness(open());
        for (final path in ['$url/1', '$url/2', '$url/3']) {
          serveParts(h, path);
        }
        expect((await h.get(path: '$url/1')).body, startsWith('$url/1'));
        await h.cache.flush();
        await Directory(
          deleted == 'tmp' || deleted == 'data'
              ? '${dir().path}${Platform.pathSeparator}$deleted'
              : dir().path,
        ).delete(recursive: true);
        // Its file cannot be written, but the response does not wait for
        // it (the write of a file that could not open never ended).
        final second = await h
            .get(path: '$url/2')
            .timeout(const Duration(seconds: 5));
        expect(second.body, '$url/20 $url/21 $url/22 $url/23 ');
        // Stored after the response ends.
        await h.cache.flush();
        expect(h.errors, [isA<NetCacheStoreException>()]);
        // The store made its directories again.
        expect((await h.get(path: '$url/3')).body, startsWith('$url/3'));
        expect(h.errors, hasLength(1));
        await h.cache.flush();
        await h.close();

        final again = harness(open());
        final third = await again.get(path: '$url/3');
        expect(third.cacheInfo.source, CacheSource.cache);
        expect(third.body, startsWith('$url/3'));
        expect(again.requests, 0);
      });
    }

    test('clear ends when the cache directory was deleted', () async {
      if (_skippedOnWindows()) return;
      final h = harness(store());
      h.respond(200, body: 'stored', headers: cacheable);
      await h.get();
      await h.cache.flush();
      await dir().delete(recursive: true);
      await h.cache.clear().timeout(const Duration(seconds: 5));
      h.respond(200, body: 'stored again', headers: cacheable);
      await h.get();
      await h.cache.flush();
      await h.close();

      final again = harness(store());
      expect((await again.get()).body, 'stored again');
      expect(again.requests, 0);
    });

    test('a flush after the cache directory was deleted makes it again, '
        'without errors', () async {
      if (_skippedOnWindows()) return;
      final errors = <Object>[];
      final slack = DiskStore.compactionSlack;
      DiskStore.compactionSlack = 0;
      addTearDown(() => DiskStore.compactionSlack = slack);
      final s = DiskStore(
        dir(),
        maxBytes: 1 << 20,
        flushDelay: Duration.zero,
        onError: (error, _) => errors.add(error),
      );
      addTearDown(s.close);
      await _storeTestEntry(s, 'body', DateTime.utc(2026));
      await s.flush();
      await dir().delete(recursive: true);
      // Touching the entry adds records, which would start a compaction:
      // the flush finds the directory gone instead, and the store makes it
      // again (each flush ends).
      for (var i = 0; i < 3; i++) {
        await s.touch('a', DateTime.utc(2026, 1, 1, 0, i));
        await s.flush().timeout(const Duration(seconds: 5));
      }
      expect(errors, isEmpty);
      // The store made its directories and its index again.
      await _storeTestEntry(s, 'again', DateTime.utc(2026, 2));
      await s.flush();
      await s.close();
      final reopened = DiskStore(dir(), maxBytes: 1 << 20);
      addTearDown(reopened.close);
      final read = await reopened.openRead((await reopened.get('a'))!);
      expect(await read!.body.expand((c) => c).toList(), utf8.encode('again'));
    });

    test('the index comes back when the cache directory is deleted while a '
        'compaction runs', () async {
      if (_skippedOnWindows()) return;
      final slack = DiskStore.compactionSlack;
      DiskStore.compactionSlack = 0;
      addTearDown(() => DiskStore.compactionSlack = slack);
      final errors = <Object>[];
      final s = DiskStore(
        dir(),
        maxBytes: 1 << 30,
        flushDelay: const Duration(hours: 1),
        onError: (error, _) => errors.add(error),
      );
      final cache = NetCache(
        store: s,
        memoryMaxBytes: 0,
        logLevel: LogLevel.none,
      );
      addTearDown(cache.close);
      Future<void> putAll(int value) async {
        for (var i = 0; i < 600; i++) {
          await cache.put('https://example.com/$i', [
            value,
          ], freshFor: const Duration(days: 1));
        }
      }

      await putAll(1);
      await s.flush();
      // Replacing every entry makes the next flush compact the index, in
      // steps, between which the directory goes.
      await putAll(2);
      DiskStore.debugBetweenCompactionSteps = () async {
        DiskStore.debugBetweenCompactionSteps = null;
        await dir().delete(recursive: true);
      };
      addTearDown(() => DiskStore.debugBetweenCompactionSteps = null);
      await s.flush().timeout(const Duration(seconds: 10));
      expect(errors, isNotEmpty);
      await cache.put('https://example.com/new', [
        3,
      ], freshFor: const Duration(days: 1));
      await s.flush();
      expect(index().existsSync(), isTrue);
      await cache.close();

      final reopened = harness(store());
      reopened.respond(404);
      final response = await reopened.get(path: 'https://example.com/new');
      expect(response.bodyBytes, [3]);
      expect(reopened.requests, 0);
    });

    test('the index comes back when the cache directory is deleted and made '
        'again while a compaction runs', () async {
      if (_skippedOnWindows()) return;
      final slack = DiskStore.compactionSlack;
      DiskStore.compactionSlack = 0;
      addTearDown(() => DiskStore.compactionSlack = slack);
      final s = DiskStore(
        dir(),
        maxBytes: 1 << 30,
        flushDelay: const Duration(hours: 1),
        onError: (_, _) {},
      );
      final cache = NetCache(
        store: s,
        memoryMaxBytes: 0,
        logLevel: LogLevel.none,
      );
      addTearDown(cache.close);
      Future<void> putAll(int value) async {
        for (var i = 0; i < 600; i++) {
          await cache.put('https://example.com/$i', [
            value,
          ], freshFor: const Duration(days: 1));
        }
      }

      await putAll(1);
      await s.flush();
      await putAll(2);
      // As an app that empties the directory by deleting and making it.
      DiskStore.debugBetweenCompactionSteps = () async {
        DiskStore.debugBetweenCompactionSteps = null;
        await dir().delete(recursive: true);
        await dir().create();
      };
      addTearDown(() => DiskStore.debugBetweenCompactionSteps = null);
      await s.flush().timeout(const Duration(seconds: 10));
      await cache.put('https://example.com/new', [
        3,
      ], freshFor: const Duration(days: 1));
      await s.flush();
      await cache.close();

      final reopened = harness(store());
      reopened.respond(404);
      final response = await reopened.get(path: 'https://example.com/new');
      expect(response.bodyBytes, [3]);
      expect(reopened.requests, 0);
    });

    test('the lock is still held, for other processes, after the store '
        'checked its owner, cleared, rewrote its index, could not read its '
        'owner file for a moment, and made its directory again', () async {
      if (_skippedOnWindows()) return;
      Future<void> stillLocked(String after) async {
        final process = await Process.run(Platform.resolvedExecutable, [
          'run',
          'test/fixtures/open_store.dart',
          dir().path,
        ]);
        expect(process.stdout, contains('locked'), reason: after);
      }

      final t0 = DateTime.utc(2026);
      final s = DiskStore(dir(), maxBytes: 1 << 20, onError: (_, _) {});
      addTearDown(s.close);
      addTearDown(() => DiskStore.compactionSlack = 1000);
      // A flush checks the owner of the directory before it writes.
      await _storeTestEntry(s, 'one', t0);
      await s.flush();
      await stillLocked('a flush, which checks the owner');
      await s.clear();
      await stillLocked('a clear');
      // The next flush writes the index anew: a new file takes its place.
      DiskStore.compactionSlack = 0;
      final installed = <String>[];
      DiskStore.debugBeforeFileOperation = (operation, path) async {
        if (operation == 'rename' && path.endsWith('.tmp')) {
          installed.add(path.split(Platform.pathSeparator).last);
        }
      };
      addTearDown(() => DiskStore.debugBeforeFileOperation = null);
      await _storeTestEntry(s, 'two', t0);
      await s.touch('a', t0.add(const Duration(days: 1)));
      await s.touch('a', t0.add(const Duration(days: 2)));
      await s.flush();
      DiskStore.compactionSlack = 1000;
      DiskStore.debugBeforeFileOperation = null;
      expect(installed.where((name) => name.startsWith('index.')), [anything]);
      await stillLocked('a new index');
      // The owner file cannot be read for a moment.
      final owner = '${dir().path}${Platform.pathSeparator}owner';
      final token = await File(owner).readAsString();
      await File(owner).delete();
      await Directory(owner).create();
      await expectLater(s.flush(), throwsA(isA<FileSystemException>()));
      await Directory(owner).delete();
      await File(owner).writeAsString(token);
      await s.flush();
      await stillLocked('an owner file that could not be read');
      // The directory is deleted, and made again by the next operations.
      await dir().delete(recursive: true);
      await _storeTestEntry(s, 'three', t0).catchError((Object _) {});
      await s.flush();
      await _storeTestEntry(s, 'four', t0);
      await s.flush();
      expect(dir().existsSync(), isTrue);
      await stillLocked('the directory made again');
    }, timeout: const Timeout(Duration(minutes: 5)));

    test('the directory is locked again for other processes', () async {
      if (_skippedOnWindows()) return;
      final h = harness(store());
      for (final path in ['$url/1', '$url/2', '$url/3']) {
        serveParts(h, path);
      }
      await h.get(path: '$url/1');
      await h.cache.flush();
      await dir().delete(recursive: true);
      await h.get(path: '$url/2');
      await h.cache.flush();
      // The next operation makes the directories again.
      await h.get(path: '$url/3');
      await h.cache.flush();
      final process = await Process.run(Platform.resolvedExecutable, [
        'run',
        'test/fixtures/open_store.dart',
        dir().path,
      ]);
      expect(process.stdout, contains('locked'));
    }, timeout: const Timeout(Duration(minutes: 2)));

    test(
      'a store that cannot lock the directory again works in memory',
      () async {
        if (_skippedOnWindows()) return;
        final errors = <Object>[];
        final s = store(errors: errors);
        addTearDown(s.close);
        await _storeTestEntry(s, 'one', DateTime.utc(2026));
        // Written, so that no flush runs while the directory goes.
        await s.flush();
        await dir().delete(recursive: true);
        // Not stored: the store notes that its directories went.
        await expectLater(
          _storeTestEntry(s, 'two', DateTime.utc(2026, 2)),
          throwsA(isA<NetCacheStoreException>()),
        );
        // A store of another process opens the directory meanwhile.
        final process = await Process.start(Platform.resolvedExecutable, [
          'run',
          'test/fixtures/hold_lock.dart',
          dir().path,
        ]);
        addTearDown(process.kill);
        final ready = await process.stdout
            .transform(utf8.decoder)
            .transform(const LineSplitter())
            .first
            .timeout(const Duration(seconds: 60));
        expect(ready, 'ready');
        // The next operation finds the lock taken, and the store works in
        // memory instead of writing to the other store's files.
        await _storeTestEntry(s, 'three', DateTime.utc(2026, 3));
        expect(s.isUsingMemoryFallback, isTrue);
        expect(errors, contains(isA<NetCacheStoreLockedException>()));
        final read = await s.openRead((await s.get('a'))!);
        expect(
          await read!.body.expand((c) => c).toList(),
          utf8.encode('three'),
        );
        expect(Directory('${dir().path}/data').listSync(), isEmpty);
        await process.stdin.close();
        await process.exitCode;
      },
      timeout: const Timeout(Duration(minutes: 2)),
    );

    test('a store that works in memory after another process took its '
        'directory deletes the files it wrote, and only those', () async {
      if (_skippedOnWindows()) return;
      final errors = <Object>[];
      final s = store(errors: errors);
      addTearDown(s.close);
      // Stops the deletion of the files that no entry names, which the
      // store starts when it opens, so that it deletes none of the files
      // that the other process writes below.
      await s.clear();
      CacheEntry entryOf(
        String id,
        String body, {
        bool authorized = false,
        String? fileExtension,
      }) {
        final bytes = utf8.encode(body);
        final time = DateTime.utc(2026);
        return CacheEntry(
          id: id,
          key: 'https://example.com/$id',
          url: Uri.parse('https://example.com/$id'),
          statusCode: 200,
          headers: const {},
          requestTime: time,
          responseTime: time,
          storedAt: time,
          lastAccessedAt: time,
          size: bytes.length,
          digest: bytes.length.toRadixString(16).padLeft(16, '0'),
          authorized: authorized,
          fileExtension: fileExtension,
        );
      }

      Future<void> write(
        String id,
        String body, {
        bool authorized = false,
        String? fileExtension,
      }) async {
        final entry = entryOf(
          id,
          body,
          authorized: authorized,
          fileExtension: fileExtension,
        );
        final writer = await s.openWrite(entry);
        writer.add(utf8.encode(body));
        await writer.commit(entry);
      }

      List<String> files(String name) => [
        for (final f in Directory('${dir().path}/$name').listSync())
          f.uri.pathSegments.last,
      ];

      await write('auth', 'secret', authorized: true);
      await write('plain', 'body');
      // A JSON body, whose file name ends in .json.
      await write('api', '{}', authorized: true, fileExtension: 'json');
      await s.flush();
      final ownData = files('data');
      final ownHeaders = files('headers');
      expect(ownData, hasLength(3));
      expect(ownData, contains(endsWith('.json')));
      // A writer that opens its file only later.
      final late = await s.openWrite(entryOf('late', 'late'));
      // The lock goes with the files that tell it is this store's, and tmp:
      // the next write fails, and the store notes it.
      await File('${dir().path}/lock').delete();
      await File('${dir().path}/owner').delete();
      await Directory('${dir().path}/tmp').delete(recursive: true);
      await expectLater(
        write('failed', 'x'),
        throwsA(isA<NetCacheStoreException>()),
      );
      // A store of another process opens the directory, with the index of
      // this one, and stores an entry of its own.
      final process = await Process.start(Platform.resolvedExecutable, [
        'run',
        'test/fixtures/peer_store.dart',
        dir().path,
      ]);
      addTearDown(process.kill);
      final lines = process.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter());
      final replies = StreamIterator(lines);
      // Not read any further once the test is over: a process whose output
      // is still read keeps this one alive when the tests are started
      // without a test runner.
      addTearDown(replies.cancel);
      Future<String> reply() async {
        expect(
          await replies.moveNext().timeout(const Duration(seconds: 60)),
          isTrue,
        );
        return replies.current;
      }

      Future<String> ask(String command) {
        process.stdin.writeln(command);
        return reply();
      }

      // `dart run` may print lines of its own first.
      while (await reply() != 'ready') {}
      expect(await ask('write peer hello'), 'written');
      final peerData = files('data').where((f) => !ownData.contains(f));
      expect(peerData, hasLength(1));
      final peerHeaders = files('headers')
          .where((f) => !ownHeaders.contains(f));
      expect(peerHeaders, hasLength(1));
      // The next operation finds the lock taken: the store works in memory
      // and deletes the files it wrote.
      await s.entries();
      expect(s.isUsingMemoryFallback, isTrue);
      expect(errors, contains(isA<NetCacheStoreLockedException>()));
      late.add(utf8.encode('late'));
      await expectLater(
        late.commit(entryOf('late', 'late')),
        throwsA(isA<NetCacheStoreException>()),
      );
      await s.remove('plain');
      await s.clear();
      await s.close();
      expect(files('data'), isNot(contains(anyOf(ownData))));
      expect(files('headers'), isNot(contains(anyOf(ownHeaders))));
      expect(files('tmp'), isEmpty);
      // The other store keeps its files; an entry of this store that it
      // took from the index is a miss, not another body.
      expect(files('data'), containsAll(peerData));
      expect(files('headers'), containsAll(peerHeaders));
      expect(await ask('read peer'), 'hello');
      expect(await ask('read auth'), 'missing');
      expect(await ask('read plain'), 'missing');
      expect(await ask('write peer2 again'), 'written');
      expect(await ask('read peer2'), 'again');
      process.stdin.writeln('quit');
      await process.exitCode;
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('a store that cannot use its directory when it opens deletes none '
        'of its files', () async {
      final first = store();
      await _storeTestEntry(first, 'body', DateTime.utc(2026));
      await first.flush();
      await first.close();
      expect(data().listSync(), hasLength(1));
      // The store cannot read its partial bodies, after the index.
      await Directory('${dir().path}/partial').delete(recursive: true);
      await File('${dir().path}/partial').writeAsString('not a directory');
      final errors = <Object>[];
      final second = store(fallbackToMemory: true, errors: errors);
      await second.entries();
      expect(second.isUsingMemoryFallback, isTrue);
      await second.close();
      expect(data().listSync(), hasLength(1));
    });

    test('the lock is kept when only some of its files go', () async {
      if (_skippedOnWindows()) return;
      final h = harness(store());
      for (final path in ['$url/1', '$url/2', '$url/3']) {
        serveParts(h, path);
      }
      await h.get(path: '$url/1');
      // Stored first: the store moves the body into data once the response
      // ended, which could meet the delete of data below.
      await h.cache.flush();
      // The lock file stays, the file that tells it is this store's goes.
      await File('${dir().path}/owner').delete();
      await data().delete(recursive: true);
      await h.get(path: '$url/2');
      await h.get(path: '$url/3');
      final process = await Process.run(Platform.resolvedExecutable, [
        'run',
        'test/fixtures/open_store.dart',
        dir().path,
      ]);
      expect(process.stdout, contains('locked'));
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('getFile fails with a NetCacheStoreException when the directory '
        'of its file is deleted', () async {
      if (_skippedOnWindows()) return;
      final s = store();
      final h = harness(s);
      h.serve(
        (_) => FakeResponse(
          200,
          headers: {'cache-control': 'no-store'},
          body: () async* {
            // After the file was placed, before its first bytes; its open
            // fails before the bytes come.
            await s.transientDirectory.delete(recursive: true);
            await Future<void>.delayed(const Duration(milliseconds: 50));
            yield [1, 2, 3];
            // The file failed to open before the end of the body.
            await Future<void>.delayed(const Duration(milliseconds: 50));
            yield [4, 5, 6];
          }(),
        ),
      );
      await expectLater(
        h.cache.getFile(uri).timeout(const Duration(seconds: 5)),
        throwsA(isA<NetCacheStoreException>()),
      );
    });
  });

  group('versions in memory, partial bodies and given-out files', () {
    CacheEntry entryOf(String body, DateTime at) => CacheEntry(
      id: 'a',
      key: url,
      url: uri,
      statusCode: 200,
      headers: {'etag': '"$body"'},
      requestTime: at,
      responseTime: at,
      storedAt: at,
      lastAccessedAt: at,
      size: body.length,
      digest: bodyDigest(utf8.encode(body)),
    );

    test('a 304 drops a body kept in memory of the version before', () async {
      final disk = store();
      final front = MemoryFrontStore(disk, memoryMaxBytes: 1 << 20);
      addTearDown(front.close);
      final t0 = DateTime.utc(2026);
      // The first version straight into the disk store: not kept in memory.
      final e1 = entryOf('aaaaa', t0);
      final w1 = await disk.openWrite(e1);
      w1.add(utf8.encode('aaaaa'));
      await w1.commit(e1);
      final first = await front.openRead((await front.entries()).single);
      final e2 = entryOf('bbbbb', t0.add(const Duration(minutes: 1)));
      final w2 = await front.openWrite(e2);
      w2.add(utf8.encode('bbbbb'));
      await w2.commit(e2);
      // The read of the first version ends after the second is stored, and
      // the second is revalidated.
      expect(await utf8.decodeStream(first!.body), 'aaaaa');
      final second = (await front.entries()).single;
      await front.update(second.copyWith(headers: {'etag': '"bbbbb"'}));
      final read = await front.openRead((await front.entries()).single);
      expect(await utf8.decodeStream(read!.body), 'bbbbb');
    });

    test(
      'partial body metadata that names a file elsewhere is not used',
      () async {
        var s = store();
        final e = entryOf('x' * 100, DateTime.utc(2026));
        final writer = await s.openWrite(e);
        writer.add(List.filled(40, 1));
        expect(await s.keepPartial(writer, e.copyWith(size: 40)), isTrue);
        await s.close();
        final partialDir = Directory('${dir().path}/partial');
        final meta = partialDir.listSync().whereType<File>().firstWhere(
          (f) => f.path.endsWith('.json'),
        );
        final outside = File('${root.path}/outside.body')
          ..writeAsBytesSync(List.filled(100, 9));
        final json = jsonDecode(meta.readAsStringSync()) as Map;
        json['body'] = '../../outside.body';
        meta.writeAsStringSync(jsonEncode(json));
        s = store();
        addTearDown(s.close);
        expect(await s.partialBody(url), isNull);
        expect(outside.existsSync(), isTrue);
      },
    );

    test('files from getFile go once their protection ends', () async {
      final s = store();
      final h = harness(s);
      var n = 0;
      h.serve(
        (_) => FakeResponse(
          200,
          body: 'body${n++}',
          headers: {'cache-control': 'max-age=60'},
        ),
      );
      for (var i = 0; i < 5; i++) {
        await h.cache.getFile(
          uri,
          policy: CachePolicy.reload,
          protectFor: const Duration(hours: 1),
        );
        await s.flush();
      }
      h.clock.advance(const Duration(hours: 2));
      // The next file asked for releases those whose protection ended.
      h.serve(
        (_) => FakeResponse(
          200,
          body: 'other',
          headers: {'cache-control': 'max-age=60'},
        ),
        '${url}other',
      );
      (await h.cache.getFile(Uri.parse('${url}other'))).release();
      await h.cache.remove(url);
      await h.cache.remove('${url}other');
      final data = Directory('${dir().path}/data');
      for (var i = 0; i < 100 && data.listSync().isNotEmpty; i++) {
        await s.flush();
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(data.listSync(), isEmpty);
      expect(s.debugFilesInUse, 0);
    });

    for (final (name, act) in <(String, Future<void> Function(DiskStore))>[
      (
        'continued',
        (s) async {
          final e = entryOf('x' * 100, DateTime.utc(2026));
          final partial = (await s.partialBody(url))!;
          final writer = await s.openWriteAfterPartial(e, partial);
          writer.add(List.filled(60, 2));
          await writer.commit(e);
        },
      ),
      (
        'replaced',
        (s) async {
          final e = entryOf('x' * 100, DateTime.utc(2026));
          final writer = await s.openWrite(e);
          writer.add(List.filled(50, 1));
          await s.keepPartial(writer, e.copyWith(size: 50));
        },
      ),
      ('removed', (s) => s.removePartial(url)),
    ]) {
      test('a partial body that is $name as the directory is taken leaves '
          'no body file', () async {
        final s = store(errors: []);
        final e = entryOf('x' * 100, DateTime.utc(2026));
        final writer = await s.openWrite(e);
        writer.add(List.filled(40, 1));
        expect(await s.keepPartial(writer, e.copyWith(size: 40)), isTrue);
        final partial = Directory(
          '${dir().path}${Platform.pathSeparator}partial',
        );
        List<String> bodies() => [
          for (final f in partial.listSync())
            if (f.path.endsWith('.body')) f.uri.pathSegments.last,
        ];
        expect(bodies(), hasLength(1));
        // Taken while the metadata of the partial body is deleted, when
        // its body is in no list of the store any more.
        DiskStore.debugBeforeFileOperation = (operation, path) async {
          if (operation == 'delete' && path.endsWith('.json')) {
            DiskStore.debugBeforeFileOperation = null;
            unawaited(s.debugTakenByAnotherStore());
          }
        };
        try {
          await act(s);
        } on Object {
          // The directory is no longer used.
        }
        expect(s.isUsingMemoryFallback, isTrue);
        await s.close();
        expect(bodies(), isEmpty);
      });
    }

    for (final (name, at) in [
      ('its body is moved', (String path) => !path.endsWith('.json.tmp')),
      ('its metadata is written', (String path) => path.endsWith('.json.tmp')),
    ]) {
      test('a partial body kept as the directory is taken, when $name, '
          'leaves no body file', () async {
        final s = store(errors: []);
        final e = entryOf('x' * 100, DateTime.utc(2026));
        final partial = Directory(
          '${dir().path}${Platform.pathSeparator}partial',
        );
        // A first partial body, for the name of the metadata file.
        final first = await s.openWrite(e);
        first.add(List.filled(30, 1));
        expect(await s.keepPartial(first, e.copyWith(size: 30)), isTrue);
        final meta = partial.listSync().whereType<File>().singleWhere(
          (f) => f.path.endsWith('.json'),
        );
        final otherTmp = File('${meta.path}.tmp');
        final writer = await s.openWrite(e);
        writer.add(List.filled(40, 1));
        final movesBody = !name.contains('metadata');
        DiskStore.debugBeforeFileOperation = (operation, path) async {
          if (operation == 'rename' && at(path)) {
            DiskStore.debugBeforeFileOperation = null;
            unawaited(s.debugTakenByAnotherStore());
            // The other store writes the metadata of a partial body of
            // the same key.
            if (movesBody) await otherTmp.writeAsString('other');
          }
        };
        try {
          await s.keepPartial(writer, e.copyWith(size: 40));
        } on NetCacheStoreException {
          // The directory is no longer used.
        }
        expect(s.isUsingMemoryFallback, isTrue);
        await s.close();
        final left = [
          for (final f in partial.listSync()) f.uri.pathSegments.last,
        ];
        expect(left.where((f) => f.endsWith('.body')), isEmpty);
        // Nothing of a fixed name is written once the directory was
        // taken.
        if (movesBody) expect(await otherTmp.readAsString(), 'other');
      });
    }

    test('a close waits for a partial body that is being kept', () async {
      final s = store();
      final e = entryOf('x' * 100, DateTime.utc(2026));
      final writer = await s.openWrite(e);
      writer.add(List.filled(40, 1));
      var closed = false;
      bool? closedBeforeRename;
      late Future<void> closing;
      DiskStore.debugBeforeFileOperation = (operation, path) async {
        if (operation == 'rename' && path.endsWith('.json.tmp')) {
          DiskStore.debugBeforeFileOperation = null;
          closing = s.close().then((_) => closed = true);
          // Long enough for a close that does not wait.
          await Future<void>.delayed(const Duration(milliseconds: 100));
          closedBeforeRename = closed;
        }
      };
      await s.keepPartial(writer, e.copyWith(size: 40));
      await closing;
      // Nothing is written to the directory once the store closed.
      expect(closedBeforeRename, isFalse);
    });

    test('a partial body cut short is not continued with zeros', () async {
      final s = store();
      addTearDown(s.close);
      final e = entryOf('x' * 100, DateTime.utc(2026));
      final writer = await s.openWrite(e);
      writer.add(List.filled(40, 1));
      expect(await s.keepPartial(writer, e.copyWith(size: 40)), isTrue);
      final partial = (await s.partialBody(url))!;
      // Cut short by something else.
      final body = Directory('${dir().path}/partial')
          .listSync()
          .whereType<File>()
          .firstWhere((f) => f.path.endsWith('.body'));
      body.writeAsBytesSync(List.filled(10, 1));
      final continued = await s.openWriteAfterPartial(e, partial);
      continued.add(List.filled(60, 2));
      await expectLater(continued.commit(e), throwsA(anything));
      expect(await s.entries(), isEmpty);
    });

    test(
      'a partial body whose metadata cannot be written is not left',
      () async {
        final s = store();
        addTearDown(s.close);
        final e = entryOf('x' * 100, DateTime.utc(2026));
        DiskStore.debugBeforeFileOperation = (operation, path) async {
          if (operation == 'rename' && path.endsWith('.json.tmp')) {
            throw FileSystemException('Refused', path);
          }
        };
        addTearDown(() => DiskStore.debugBeforeFileOperation = null);
        final writer = await s.openWrite(e);
        writer.add(List.filled(40, 1));
        await expectLater(
          s.keepPartial(writer, e.copyWith(size: 40)),
          throwsA(anything),
        );
        DiskStore.debugBeforeFileOperation = null;
        final partial = Directory('${dir().path}/partial');
        for (var i = 0; i < 100; i++) {
          await s.flush();
          if (!partial.listSync().any((f) => f.path.endsWith('.body'))) return;
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        fail('Left: ${partial.listSync()}');
      },
    );

    test('a clear while a download starts to continue a partial body keeps '
        'it whole', () async {
      final s = store();
      addTearDown(s.close);
      final e = entryOf('x' * 100, DateTime.utc(2026));
      final writer = await s.openWrite(e);
      writer.add(List.filled(40, 1));
      expect(await s.keepPartial(writer, e.copyWith(size: 40)), isTrue);
      final partial = (await s.partialBody(url))!;
      final paused = Completer<void>();
      final go = Completer<void>();
      DiskStore.debugBeforeFileOperation = (operation, path) async {
        if (operation == 'delete' &&
            path.endsWith('.json') &&
            !paused.isCompleted) {
          paused.complete();
          await go.future;
        }
      };
      addTearDown(() => DiskStore.debugBeforeFileOperation = null);
      final opening = s.openWriteAfterPartial(e, partial);
      await paused.future;
      final clearing = s.clear();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      go.complete();
      final w = await opening;
      await clearing;
      w.add(List.filled(60, 2));
      await w.commit(e);
      final read = await s.openRead((await s.entries()).single);
      expect(await read!.body.expand((c) => c).toList(), [
        ...List.filled(40, 1),
        ...List.filled(60, 2),
      ]);
    });
  });

  group('a read of a partial body', () {
    late DiskStore s;
    final t0 = DateTime.utc(2026);
    CacheEntry entry(int size) => CacheEntry(
      id: 'a',
      key: url,
      url: uri,
      statusCode: 200,
      headers: const {'etag': '"1"'},
      requestTime: t0,
      responseTime: t0,
      storedAt: t0,
      lastAccessedAt: t0,
      size: size,
    );

    /// Keeps [bytes] as the partial body of [url].
    Future<CacheEntry> keep(List<int> bytes) async {
      final writer = await s.openWrite(entry(100));
      writer.add(bytes);
      expect(await s.keepPartial(writer, entry(bytes.length)), isTrue);
      return (await s.partialBody(url))!;
    }

    setUp(() {
      s = store();
      addTearDown(s.close);
    });

    test('goes on when a download that continued it is stored', () async {
      final partial = await keep(List.filled(40, 1));
      final read = await s.openReadPartial(partial);
      final writer = await s.openWriteAfterPartial(entry(100), partial);
      writer.add(List.filled(60, 2));
      await writer.commit(entry(100));
      expect(await read!.expand((c) => c).toList(), List.filled(40, 1));
      final stored = await s.openRead((await s.entries()).single);
      expect(await stored!.body.expand((c) => c).toList(), [
        ...List.filled(40, 1),
        ...List.filled(60, 2),
      ]);
    });

    test('is not taken for a longer one kept at the same time', () async {
      final shorter = await keep(List.filled(3, 1));
      // Another download, with the same validators, in the same
      // millisecond.
      final longer = await keep(List.filled(6, 1));
      final read = await s.openReadPartial(longer);
      expect(await s.openReadPartial(shorter), isNull);
      await expectLater(
        s.openWriteAfterPartial(entry(100), shorter),
        throwsStateError,
      );
      expect(await read!.expand((c) => c).toList(), List.filled(6, 1));
    });

    test('gets its own bytes when another partial body replaces it', () async {
      final first = await keep(List.filled(40, 1));
      final read = await s.openReadPartial(first);
      await s.removePartial(url);
      await keep(List.filled(40, 3));
      expect(await read!.expand((c) => c).toList(), List.filled(40, 1));
    });
  });

  test('a partial body removed while its read waits for a file is read '
      'whole', () async {
    final s = DiskStore(
      dir(),
      maxBytes: 1 << 20,
      flushDelay: Duration.zero,
      maxOpenFiles: 1,
    );
    addTearDown(s.close);
    final t0 = DateTime.utc(2026);
    CacheEntry entry(String id, int size) => CacheEntry(
      id: id,
      key: '$url$id',
      url: Uri.parse('$url$id'),
      statusCode: 200,
      headers: const {'etag': '"1"'},
      requestTime: t0,
      responseTime: t0,
      storedAt: t0,
      lastAccessedAt: t0,
      size: size,
    );
    final writer = await s.openWrite(entry('a', 100));
    writer.add(List.filled(40, 7));
    expect(await s.keepPartial(writer, entry('a', 40)), isTrue);
    final partial = (await s.partialBody('${url}a'))!;
    // Another writer holds the only file.
    final other = entry('b', 1);
    final holder = await s.openWrite(other);
    holder.add([0]);
    final read = await s.openReadPartial(partial);
    final bytes = read!.expand((c) => c).toList();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await s.removePartial(partial.key);
    await holder.commit(other);
    expect(await bytes.timeout(const Duration(seconds: 5)), List.filled(40, 7));
  });

  group('AuthorizedStorage.memoryOnly', () {
    const auth = {'authorization': 'Bearer t'};
    const other = 'https://example.com/other';

    Harness memoryOnly(DiskStore s) {
      final h = Harness(
        store: s,
        storeAuthorizedResponses: AuthorizedStorage.memoryOnly,
      );
      addTearDown(h.close);
      return h;
    }

    test('keeps authorized responses off the disk', () async {
      final s = store();
      final h = memoryOnly(s);
      h.respond(200, body: 'mine', headers: cacheable);
      h.respond(200, body: 'public', headers: cacheable, path: other);
      await h.get(headers: auth);
      await h.get(path: other);
      expect(h.requests, 2);

      // Both are served from the cache and listed.
      expect((await h.get(headers: auth)).body, 'mine');
      expect((await h.get(path: other)).body, 'public');
      expect(h.requests, 2);
      expect(await h.cache.entries(), hasLength(2));
      expect(await h.cache.totalBytes(), 10);

      // Only the public one is in the disk store.
      final onDisk = await s.entries();
      expect(onDisk.map((e) => e.url.toString()), [other]);
      expect(
        latin1.decode(await index().readAsBytes()),
        isNot(contains('example.com/a')),
      );
    });

    test('an authorized response replaces the copy on disk', () async {
      final s = store();
      final h = memoryOnly(s);
      h.respond(200, body: 'public', headers: cacheable);
      await h.get();
      await h.cache.flush();
      expect(await s.entries(), hasLength(1));
      await h.get(policy: CachePolicy.reload, headers: auth);
      await h.cache.flush();
      expect(await s.entries(), isEmpty);
      expect((await h.get()).body, 'public');
      expect(h.requests, 2);
      expect(await h.cache.clearAuthorized(), 1);
      expect(await h.cache.contains(url), isFalse);
    });

    /// Serves a no-cache response with an ETag, and a 304 to a request
    /// that sends it.
    void revalidated(Harness h) => h.serve(
      (r) => r.headers['if-none-match'] == '"1"'
          ? FakeResponse(304, headers: {'etag': '"1"'})
          : FakeResponse(
              200,
              body: 'public',
              headers: {'cache-control': 'no-cache', 'etag': '"1"'},
            ),
    );

    test('a 304 to an authorized request moves the copy on disk to '
        'memory', () async {
      final s = store();
      final h = memoryOnly(s);
      revalidated(h);
      await h.get();
      await h.cache.flush();
      expect(await s.entries(), hasLength(1));
      final r = await h.get(headers: auth);
      expect(r.body, 'public');
      expect(r.cacheInfo.source, CacheSource.revalidated);
      // Nothing authorized is left on the disk.
      expect(await s.entries(), isEmpty);
      // It is served from memory, and removed by clearAuthorized.
      final entry = (await h.cache.entries()).single;
      expect(entry.authorized, isTrue);
      expect((await h.get(headers: auth)).body, 'public');
      expect(await h.cache.clearAuthorized(), 1);
      expect(await h.cache.contains(url), isFalse);
    });

    for (final offline in [false, true]) {
      test('an authorized entry too large for memory, left on disk, is '
          'removed by a 304 and downloaded again once'
          '${offline ? ', with no stale copy when that fails' : ''}', () async {
        // Larger than the memory part of the store (32 MB).
        final body = Uint8List(33 << 20);
        for (var i = 0; i < body.length; i += 4096) {
          body[i] = i >> 12;
        }
        var requests = 0;
        var conditional = 0;
        var failing = false;
        final client = _CallbackClient((request) async {
          requests++;
          if (request.headers['if-none-match'] == '"1"') {
            conditional++;
            return http.StreamedResponse(
              const Stream.empty(),
              304,
              headers: {'etag': '"1"'},
              request: request,
            );
          }
          if (failing) throw http.ClientException('offline', request.url);
          return http.StreamedResponse(
            Stream.value(body),
            200,
            contentLength: body.length,
            headers: {
              // Stale at once, and allowed to stand in for errors.
              'cache-control': 'max-age=0, stale-if-error=86400',
              'etag': '"1"',
            },
            request: request,
          );
        });
        Future<Uint8List> read(NetCache cache) async => (await cache.send(
          http.Request('GET', Uri.parse(url))..headers.addAll(auth),
        )).stream.toBytes();
        // Stored on disk with AuthorizedStorage.store.
        final first = NetCache(
          store: store(maxBytes: 40 << 20),
          client: client,
          memoryMaxBytes: 0,
          logLevel: LogLevel.none,
        );
        expect((await read(first)).length, body.length);
        await first.close();

        final logs = <NetLogRecord>[];
        final disk = store(maxBytes: 40 << 20);
        final cache = NetCache(
          store: disk,
          client: client,
          memoryMaxBytes: 0,
          storeAuthorizedResponses: AuthorizedStorage.memoryOnly,
          onLog: logs.add,
        );
        addTearDown(cache.close);
        failing = offline;
        if (offline) {
          // The removed entry does not stand in for the failed download.
          await expectLater(
            Future.wait([read(cache), read(cache)]),
            throwsA(isA<NetCacheNetworkException>()),
          );
        } else {
          final both = await Future.wait([read(cache), read(cache)]);
          expect(both.map((b) => b.length), [body.length, body.length]);
          expect(both.first.sublist(0, 8192), body.sublist(0, 8192));
        }
        // One 304, then one download for both requests.
        expect(conditional, 1);
        expect(requests, 3);
        expect(await disk.entries(), isEmpty);
        expect(
          logs.where((r) => r.level.index <= LogLevel.warning.index),
          isEmpty,
        );
      });
    }

    test('a request during the download again after a 304 removed the entry '
        'shares it', () async {
      final body = Uint8List(33 << 20);
      var requests = 0;
      var second = false;
      final downloading = Completer<void>();
      final release = Completer<void>();
      final client = _CallbackClient((request) async {
        requests++;
        if (request.headers['if-none-match'] == '"1"') {
          return http.StreamedResponse(
            const Stream.empty(),
            304,
            headers: {'etag': '"1"'},
            request: request,
          );
        }
        if (second) {
          if (!downloading.isCompleted) downloading.complete();
          await release.future;
        }
        return http.StreamedResponse(
          Stream.value(body),
          200,
          contentLength: body.length,
          headers: {'cache-control': 'no-cache', 'etag': '"1"'},
          request: request,
        );
      });
      Future<Uint8List> read(NetCache cache) async => (await cache.send(
        http.Request('GET', Uri.parse(url))..headers.addAll(auth),
      )).stream.toBytes();
      final first = NetCache(
        store: store(maxBytes: 40 << 20),
        client: client,
        memoryMaxBytes: 0,
        logLevel: LogLevel.none,
      );
      await read(first);
      await first.close();

      var lookups = 0;
      final cache = NetCache(
        store: _WrappingStore(
          store(maxBytes: 40 << 20),
          onVariants: () => lookups++,
        ),
        client: client,
        memoryMaxBytes: 0,
        storeAuthorizedResponses: AuthorizedStorage.memoryOnly,
        logLevel: LogLevel.none,
      );
      addTearDown(cache.close);
      second = true;
      final a = read(cache);
      await downloading.future.timeout(const Duration(seconds: 5));
      // Finds no stored response, and joins the download.
      final looked = lookups;
      final b = read(cache);
      for (var i = 0; i < 500 && lookups == looked; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(lookups, greaterThan(looked));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      release.complete();
      expect((await a).length, body.length);
      expect((await b).length, body.length);
      // The first download, the 304 and one download again.
      expect(requests, 3);
    });

    test('a newer version that joins the download again after a 304 removed '
        'the entry still stands in when it fails', () async {
      final body = Uint8List(33 << 20);
      var phase = 0;
      var requests = 0;
      final downloading = Completer<void>();
      final release = Completer<void>();
      final client = _CallbackClient((request) async {
        if (phase == 1) requests++;
        final etag = request.headers['if-none-match'];
        if (etag != null) {
          return http.StreamedResponse(
            const Stream.empty(),
            304,
            headers: {'etag': etag},
            request: request,
          );
        }
        if (phase == 1) {
          if (!downloading.isCompleted) downloading.complete();
          await release.future;
          throw http.ClientException('offline', request.url);
        }
        return http.StreamedResponse(
          Stream.value(body),
          200,
          contentLength: body.length,
          headers: {'cache-control': 'no-cache', 'etag': '"1"'},
          request: request,
        );
      });
      Future<http.StreamedResponse> send(NetCache cache) =>
          cache.send(http.Request('GET', Uri.parse(url))..headers.addAll(auth));
      final first = NetCache(
        store: store(maxBytes: 40 << 20),
        client: client,
        memoryMaxBytes: 0,
        logLevel: LogLevel.none,
      );
      await (await send(first)).stream.drain<void>();
      await first.close();

      var lookups = 0;
      final cache = NetCache(
        store: _WrappingStore(
          store(maxBytes: 40 << 20),
          onVariants: () => lookups++,
        ),
        client: client,
        memoryMaxBytes: 0,
        storeAuthorizedResponses: AuthorizedStorage.memoryOnly,
        logLevel: LogLevel.none,
      );
      addTearDown(cache.close);
      phase = 1;
      final a = send(cache);
      await downloading.future.timeout(const Duration(seconds: 5));
      // A newer version of the same entry, stored meanwhile without
      // validators: a request for it goes to the network without a
      // stored response to revalidate, and shares the download again.
      await cache.put(url, utf8.encode('newer'), freshFor: Duration.zero);
      final looked = lookups;
      final b = send(cache);
      for (var i = 0; i < 500 && lookups == looked; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(lookups, greaterThan(looked));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      release.complete();
      await expectLater(a, throwsA(isA<NetCacheNetworkException>()));
      final stale = await b;
      expect(await stale.stream.bytesToString(), 'newer');
      // The 304 and the download again, shared with the second request.
      expect(requests, 2);
    });

    test('an authorized 304 while every file is held by a download does not '
        'stop the cache', () async {
      final client = _HoldingClient();
      final cache = NetCache(
        store: DiskStore(dir(), maxBytes: 1 << 20, maxOpenFiles: 1),
        client: client,
        memoryMaxBytes: 0,
        storeAuthorizedResponses: AuthorizedStorage.memoryOnly,
        logLevel: LogLevel.none,
      );
      addTearDown(cache.close);
      final a = Uri.parse('https://example.com/a');
      expect((await cache.get(a)).body, 'public');
      // A download in progress: its writer holds the only file.
      final b = (await cache.send(
        http.Request('GET', Uri.parse('https://example.com/b')),
      )).stream.toBytes();
      client.body.add([1]);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      // An authorized 304 for /a, which moves it to memory.
      final authorized = cache.get(a, headers: auth);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      // The download of /b ends: its commit waits for the write lock.
      unawaited(client.body.close());
      expect(
        (await authorized.timeout(const Duration(seconds: 5))).body,
        'public',
      );
      expect(await b.timeout(const Duration(seconds: 5)), [1]);
    });

    test('getFile writes an authorized body to a temporary file', () async {
      final s = store();
      final h = memoryOnly(s);
      h.respond(200, body: 'mine', headers: cacheable);
      final file = await h.cache.getFile(Uri.parse(url), headers: auth);
      expect(await file.file.readAsString(), 'mine');
      expect(file.file.path, startsWith(s.transientDirectory.path));
      expect(file.notStoredReason, NotStoredReason.memoryOnly);
      file.release();
    });

    test('a memory store is used as it is', () async {
      final h = Harness(storeAuthorizedResponses: AuthorizedStorage.memoryOnly);
      addTearDown(h.close);
      h.respond(200, headers: cacheable);
      await h.get(headers: auth);
      await h.cache.flush();
      expect(await h.cache.store.entries(), hasLength(1));
    });
  });
}

/// Serves `/a` (no-cache, with an ETag, and a 304 to a request that sends
/// it) and `/b`, whose body comes from [body].
final class _HoldingClient extends http.BaseClient {
  // Closed by the test.
  // ignore: close_sinks
  final body = StreamController<List<int>>();

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (request.url.path == '/a') {
      if (request.headers['if-none-match'] == '"1"') {
        return http.StreamedResponse(
          const Stream.empty(),
          304,
          headers: {'etag': '"1"'},
          request: request,
        );
      }
      return http.StreamedResponse(
        Stream.value(utf8.encode('public')),
        200,
        contentLength: 6,
        headers: {'cache-control': 'no-cache', 'etag': '"1"'},
        request: request,
      );
    }
    return http.StreamedResponse(
      body.stream,
      200,
      headers: {'cache-control': 'max-age=60'},
      request: request,
    );
  }
}

/// Whether [file] is the lock file of a store: a copy of a store's files
/// leaves it out, since reading it through another handle releases the
/// lock of the store that holds it (on Android, iOS, macOS and Linux a
/// file lock goes when the process closes any handle of the file).
bool _isLockFile(File file) => file.uri.pathSegments.last == 'lock';

/// Sets `DiskStore.debugBeforeFileOperation` to [hook], and has [hook]
/// called before each append to the index file as well, as the operation
/// `append` (through the store's internal entry for tests). In a test of
/// [_watched], the operations are kept before [hook] is called.
set _fileOperationHook(
  Future<void> Function(String operation, String path)? hook,
) {
  final seen = _watching;
  final called = hook == null || seen == null ? hook : seen.hook(hook);
  DiskStore.debugBeforeFileOperation = called;
  DiskStore.debugBeforeIndexAppend = called == null
      ? null
      : (path) => called('append', path);
}

/// Stores [count] entries with a body of one byte in [s], 32 at a time:
/// `https://example.com/<i>` with the id `id<i>`.
Future<void> _putSmallEntries(DiskStore s, int count) async {
  final t0 = DateTime.utc(2026);
  Future<void> put(int i) async {
    final key = 'https://example.com/$i';
    final entry = CacheEntry(
      id: 'id$i',
      key: key,
      url: Uri.parse(key),
      statusCode: 200,
      headers: const {'etag': '"e"'},
      requestTime: t0,
      responseTime: t0,
      storedAt: t0,
      lastAccessedAt: t0,
      size: 1,
    );
    final writer = await s.openWrite(entry);
    writer.add([1]);
    await writer.commit(entry);
  }

  const batch = 32;
  for (var first = 0; first < count; first += batch) {
    await Future.wait([
      for (var i = first; i < first + batch && i < count; i++) put(i),
    ]);
  }
}

/// Whether the test runs on Windows, where it is not run; the test is then
/// reported as skipped. The reasons (a note at the call names all but
/// the first):
/// - the test does not apply there: it deletes files that are open, or
///   uses file modes, links or locks as other systems have them;
/// - time: the test does more file operations than its time limit allows
///   on the Windows machines of the tests;
/// - the tool of the test: its hook throws before a file is closed, which
///   leaves the file open, and Windows does not replace an open file;
/// - not known: the test failed on the Windows machines of the tests at
///   a limit of time that it keeps elsewhere, and why is not known.
bool _skippedOnWindows() {
  if (!Platform.isWindows) return false;
  markTestSkipped('Not run on Windows.');
  return true;
}

/// Waits for [change], an operation of the cache that a test of
/// [_watched] starts from its hook on a file operation of the store, for
/// two seconds at most. Such a hook runs inside the operation, which the
/// store may do under the lock of its index, and an operation of the
/// cache can wait for that lock (when the store makes its directories
/// again, for example): waited for without a limit, the two could wait
/// for each other. A failure of [change] within the limit is thrown, as
/// if it were waited for. When the limit is reached, the hook goes on;
/// what [store] is like, what it has [told] so far and what the test kept
/// about missing paths is printed (it shows what the store is like then),
/// and the test waits for the end of [change] afterwards (see [_ended]).
/// A run in which [change] fails or the limit is reached does not pass
/// (see [_watched]).
Future<void> _withinHook(
  Future<Object?> change,
  DiskStore store,
  List<Object> told,
) async {
  // (Only a test of [_watched] acts on a change that failed or did not
  // end.)
  final seen = _watching!;
  seen.store = () => _told(store, told);
  var ended = false;
  final watched = change.whenComplete(() => ended = true);
  // Not an unhandled error when it fails after the limit.
  watched.ignore();
  final limit = Completer<void>();
  final timer = Timer(const Duration(seconds: 2), limit.complete);
  await Future.any<void>([
    watched.then<void>((_) {}, onError: (Object _) {}),
    limit.future,
  ]);
  timer.cancel();
  if (ended) {
    try {
      await watched;
    } on Object catch (error) {
      seen.saw(error, 'the change that a hook waited for');
      seen.changeFailed(error);
      rethrow;
    }
    return;
  }
  seen.reachedLimit(change);
  // ignore: avoid_print
  print(
    'A change that a hook waited for did not end within 2 s. '
    '${_told(store, told)}\n${seen.report()}',
  );
}

/// Waits for the end of [change], which a hook waited for with a limit
/// (see [_withinHook]). A failure of it is not thrown here, as when the
/// hook waited for it without a limit (it then failed that file
/// operation of the store only): it is printed, and the run does not
/// pass (see [_watched]).
Future<void> _ended(Future<Object?>? change) async {
  // (The record of the test that runs now: the test that waits, unless
  // that one has ended.)
  final seen = _watching;
  try {
    await change;
  } on Object catch (error) {
    seen?.saw(error, 'the change that a hook waited for');
    seen?.changeFailed(error);
    // ignore: avoid_print
    print('The change that a hook waited for failed: $error');
  }
}

/// What the test that runs keeps about missing paths, when it is one of
/// [_watched].
_MissingPaths? _watching;

/// Runs [body] with the list of the intervals, of those of [milliseconds],
/// that a timer made in it waited to the end so far.
Future<void> _intervalsIn(
  List<int> milliseconds,
  Future<void> Function(List<int> ended) body,
) {
  final ended = <int>[];
  return runZoned(
    () => body(ended),
    zoneSpecification: ZoneSpecification(
      createTimer: (self, parent, zone, duration, callback) =>
          parent.createTimer(zone, duration, () {
            final waited = duration.inMilliseconds;
            if (milliseconds.contains(waited)) ended.add(waited);
            callback();
          }),
    ),
  );
}

/// Like [test], for a test whose hook on a file operation starts a change
/// of the cache and waits for it with a limit (see [_withinHook]). One of
/// them did not end on the Windows machines of the tests, when its hook
/// waited without a limit. The same can be made to happen elsewhere,
/// without the limit, by telling the store that a path does not exist (a
/// hook that throws so, or a folder removed by the test); whether it
/// happened so there, and to which operation, is not known.
///
/// A run in which the hook reaches its limit, or in which the change
/// fails, did not check what the test is for (the store was not changed
/// during the file operation), whatever the checks of the test say
/// afterwards: it fails, with what the test kept as the text, once the
/// body of the test has returned or failed and the change has ended.
///
/// The test keeps every failure about a missing path that reaches it
/// (see [_MissingPaths]). What it kept is printed at the end: when there
/// was such a failure, also when the test passes; otherwise when the test
/// fails.
void _watched(String name, Future<void> Function() body) =>
    test(name, () async {
      final seen = _watching = _MissingPaths();
      var told = false;
      // (The first one: it runs after the others, which close the caches.)
      addTearDown(() {
        _watching = null;
        // (In the text of the failure, for a run that did not check.)
        if (told) return;
        if (seen.found) {
          // ignore: avoid_print
          print(seen.report());
        } else {
          printOnFailure(seen.report());
        }
      });
      Object? failure;
      try {
        await body();
      } on Object catch (error) {
        seen.saw(error, 'a call that the test waited for');
        if (seen.late != null) {
          // (Told at once: the wait below can last until the time limit of
          // the test.)
          // ignore: avoid_print
          print('After its hook reached the limit, the test failed: $error');
        }
        // (A change that reached the limit may fail only now.)
        await _ended(seen.late);
        if (seen.unchecked == null) rethrow;
        // What such a run checked says nothing: told below.
        failure = error;
      }
      final unchecked = seen.unchecked;
      if (unchecked == null) return;
      told = true;
      final text =
          'The change that a hook waited for $unchecked: this run did not '
          'check what the test is for.'
          '${failure == null ? '' : ' After that, the test failed: $failure'}'
          '\n${seen.store?.call() ?? ''}\n${seen.report()}';
      fail(text);
    });

/// What a test of [_watched] keeps: each failure that says a path does
/// not exist, however it reaches the test (the `onError` of the store or
/// of the cache, a log record of the store, the failure of a call that
/// the test waits for), also as the cause of a [NetCacheStoreException],
/// with what was on the disk at that moment; and the last file operations
/// of the store that the hook of the test was called for. Nothing here
/// fails a test: what cannot be looked at is left out.
final class _MissingPaths {
  final _clock = Stopwatch()..start();
  final _roots = <String>[];
  final _operations = <String>[];

  /// The count and the first one of each kind that was found, in the
  /// order of the first ones.
  final _kinds = <String, (int, String)>{};
  var _count = 0;

  /// Whether a failure about a missing path reached the test, or the
  /// store was about to work on a path that was not there.
  bool get found => _count > 0;

  /// The change that a hook waited for until its limit (see
  /// [_withinHook]), if one reached it.
  Future<Object?>? get late => _late;
  Future<Object?>? _late;

  /// Why this run did not check what the test is for, if it did not: the
  /// change that a hook waited for did not end within the limit, or
  /// failed (the first of the two).
  String? get unchecked => _unchecked;
  String? _unchecked;

  /// A hook reached its limit while it waited for [change].
  void reachedLimit(Future<Object?> change) {
    _late ??= change;
    _unchecked ??= 'did not end within 2 s';
  }

  /// The change that a hook waited for failed with [error].
  void changeFailed(Object error) =>
      _unchecked ??= 'failed (${'$error'.split('\n').first})';

  /// What the store is like and what it has told (see [_told]), once a
  /// hook waited for a change.
  String Function()? store;

  /// A store of the test uses [directory]: the paths in it are told
  /// without it.
  void uses(Directory directory) => _roots.add(directory.path);

  /// [hook] with each operation kept before it is called for it (see
  /// `_fileOperationHook`): the last twenty, each with whether its path
  /// and the folder of the path were there. One whose folder is missing,
  /// or whose file is (other than a file to write or to delete), counts
  /// as found: the store may tell nobody of a failure (it tells of an
  /// index that cannot be written anew once while that lasts).
  Future<void> Function(String operation, String path) hook(
    Future<void> Function(String operation, String path) hook,
  ) => (operation, path) {
    try {
      final (there, folder) = _look(path);
      final line =
          '+${_clock.elapsedMilliseconds} ms $operation ${_name(path)}'
          '${there ? '' : ' (not there)'}'
          '${folder ? '' : ' (its folder is not there)'}';
      _operations.add(line);
      if (_operations.length > 20) _operations.removeAt(0);
      final expected = operation == 'write' || operation == 'delete';
      if (!folder || !(there || expected)) {
        _found(
          'before $operation, ${there ? '' : 'not there, '}'
              '${folder ? '' : 'folder not there'}',
          'Before the store did it: $line. ${_store()}',
        );
      }
    } on Object {
      // Not looked at.
    }
    return hook(operation, path);
  };

  /// Keeps [error] if it says that a path does not exist, or was caused
  /// by an error that says so: the way it came, its message (which names
  /// the operation), the error of the system, and whether each path that
  /// it names (for a rename also the target, which the message carries)
  /// and the folder of that path are there now.
  void saw(Object? error, String way) {
    try {
      // (The cache wraps the failure of the store, which wraps that of
      // the file.)
      final outer = <String>[];
      var missing = error;
      while (missing is NetCacheStoreException && outer.length < 4) {
        outer.add('NetCacheStoreException "${_name(missing.message)}"');
        missing = missing.cause;
      }
      if (missing is! PathNotFoundException) return;
      final paths = {
        ?missing.path,
        for (final match in RegExp("'([^']+)'").allMatches(missing.message))
          match[1]!,
      };
      final looks = [
        for (final path in paths)
          switch (_look(path)) {
            (final there, final folder) =>
              '${_name(path)}: ${there ? 'there' : 'not there'}, its '
                  'folder: ${folder ? 'there' : 'not there'}',
          },
      ];
      final code = missing.osError?.errorCode;
      _found(
        '$way, ${outer.length} around, $code '
            '${missing.message.replaceAll(RegExp("'[^']*'"), "'...'")}',
        '+${_clock.elapsedMilliseconds} ms, by $way: '
            '${[for (final one in outer) '$one, caused by '].join()}'
            '${missing.runtimeType} "${_name(missing.message)}", error '
            '$code of the system "${missing.osError?.message}". '
            '${looks.join('; ')}. ${_store()}',
      );
    } on Object {
      // Not looked at.
    }
  }

  /// What was kept, and what is there of the stores now: for the output
  /// of the test.
  String report() {
    try {
      return [
        'Failures that say a path does not exist, and operations on a '
            'path that was not there: $_count, ${_kinds.length} kinds'
            '${_count == 0 ? '.' : ' (each with its count and its first):'}',
        for (final (count, first) in _kinds.values) '$count x $first',
        'The last file operations of the store: ${_operations.join(', ')}.',
        _store(),
      ].join('\n');
    } on Object catch (error) {
      return 'What the test kept about missing paths could not be told: '
          '$error';
    }
  }

  /// Counts one of [kind]: its first one is kept as [line], the first of
  /// all with the file operations before it. Twenty kinds at most.
  void _found(String kind, String line) {
    _count++;
    final (count, first) =
        _kinds[kind] ??
        (
          0,
          _kinds.isEmpty
              ? '$line The file operations before it: '
                    '${_operations.join(', ')}.'
              : line,
        );
    if (count > 0 || _kinds.length < 20) _kinds[kind] = (count + 1, first);
  }

  /// Whether [path] is there, and whether its folder is.
  (bool, bool) _look(String path) => (
    FileSystemEntity.typeSync(path, followLinks: false) !=
        FileSystemEntityType.notFound,
    File(path).parent.existsSync(),
  );

  /// Which of the folders and the index file of each store are not there
  /// now.
  String _store() {
    final gone = [
      for (final root in _roots)
        for (final name in ['', 'data', 'headers', 'tmp', 'partial', 'index'])
          if (!_look('$root${Platform.pathSeparator}$name').$1)
            name.isEmpty ? 'the directory' : name,
    ];
    return gone.isEmpty
        ? 'Of the store now, its folders and its index are there.'
        : 'Of the store now, not there: ${gone.join(', ')}.';
  }

  /// [text] with the paths in the directories of the stores told from
  /// those directories, and with the long names of files cut.
  String _name(String text) {
    for (final root in _roots) {
      text = text.replaceAll('$root${Platform.pathSeparator}', '');
    }
    return text.replaceAllMapped(
      RegExp('[0-9a-f]{16,}'),
      (match) => '${match[0]!.substring(0, 8)}...',
    );
  }
}

/// What [store] is like and what it has [told]: for the output of a test
/// that fails, and of a hook whose wait reached its limit. What it told
/// is grouped by kind (the type, the type of the cause, the number of the
/// error of the system, and the message without the names of files), in
/// the order of the first of each kind, each with its count and the
/// first line of that first one: twenty kinds at most.
String _told(DiskStore store, List<Object> told) {
  final kinds = <String, (int, Object)>{};
  for (final error in told) {
    final cause = error is NetCacheStoreException ? error.cause : null;
    final file = error is FileSystemException
        ? error
        : cause is FileSystemException
        ? cause
        : null;
    final message = file == null
        ? ''
        : ' ${file.osError?.errorCode} '
              '${file.message.replaceAll(RegExp("'[^']*'"), "'...'")}';
    final kind =
        '${error.runtimeType}'
        '${cause == null ? '' : ' (${cause.runtimeType})'}$message';
    final (count, first) = kinds[kind] ?? (0, error);
    kinds[kind] = (count + 1, first);
  }
  final lines = [
    for (final (count, first) in kinds.values.take(20))
      '$count x ${'$first'.split('\n').first}',
  ];
  return 'The index is open to add to: ${store.debugIndexOpenForAppend}; '
      'the store works in memory: ${store.isUsingMemoryFallback}; told '
      '${told.length} times, ${kinds.length} kinds: ${lines.join(' | ')}';
}

/// What onError gets for a clear that the store could not empty: the
/// failure that the clear throws, as an incomplete clear of all.
final _clearFailed = isA<NetCacheStoreException>()
    .having(
      (error) => error.incompleteClear,
      'incompleteClear',
      CacheClearScope.all,
    )
    .having((error) => error.cause, 'cause', isA<FileSystemException>());

/// The one error that a sign-out whose deletes of body files fail gives:
/// the next start deletes those files.
final _bodiesLeft = isA<NetCacheStoreException>().having(
  (error) => error.incompleteClear,
  'incompleteClear',
  CacheClearScope.authorized,
);

/// For a test that counts the attempts of a file operation or the time
/// between them, or whose hook expects a file operation at one moment: no
/// file operation is tried again, on Windows either. (There the store
/// tries one that failed up to five times, 10 to 250 ms apart, and calls
/// the hook of the test each time; the tests of 'Windows file errors'
/// check that.)
void _withoutRetries() {
  DiskStore.debugRetryOnNoPlatform = true;
  addTearDown(() => DiskStore.debugRetryOnNoPlatform = false);
}

/// Whether a directory cannot be made read-only for this process: on
/// Windows, and for root, who writes to it all the same.
final bool _cannotMakeReadOnly =
    Platform.isWindows ||
    (Process.runSync('id', ['-u']).stdout as String).trim() == '0';

/// Stores [body] under one id, as stored at [storedAt].
Future<void> _storeTestEntry(
  CacheStore s,
  String body,
  DateTime storedAt,
) async {
  final bytes = utf8.encode(body);
  final entry = CacheEntry(
    id: 'a',
    key: url,
    url: uri,
    statusCode: 200,
    headers: const {},
    requestTime: storedAt,
    responseTime: storedAt,
    storedAt: storedAt,
    lastAccessedAt: storedAt,
    size: bytes.length,
    digest: bytes.length.toRadixString(16).padLeft(16, '0'),
  );
  final writer = await s.openWrite(entry);
  writer.add(bytes);
  await writer.commit(entry);
}

/// Passes everything on to a [DiskStore], with its writers wrapped.
final class _WrappingStore extends CacheStore {
  _WrappingStore(this.inner, {this.onVariants});

  final DiskStore inner;

  /// Called when the cache looks up the stored responses of a key.
  final void Function()? onVariants;

  /// Called before a body is opened.
  Future<void> Function(CacheEntry entry)? beforeOpenRead;

  /// Called before an entry's access time is changed.
  Future<void> Function()? beforeTouch;

  @override
  int get maxBytes => inner.maxBytes;

  @override
  int? get maxEntries => inner.maxEntries;

  @override
  Duration? get maxUnusedAge => inner.maxUnusedAge;

  @override
  Future<List<CacheEntry>> variants(String key) {
    onVariants?.call();
    return inner.variants(key);
  }

  @override
  Future<CacheEntry?> get(String id) => inner.get(id);

  @override
  Future<List<CacheEntry>> entries() => inner.entries();

  @override
  Future<StoredResponse?> openRead(CacheEntry entry) async {
    await beforeOpenRead?.call(entry);
    return inner.openRead(entry);
  }

  @override
  Future<CacheWriter> openWrite(CacheEntry entry) async =>
      _WrappedWriter(await inner.openWrite(entry));

  @override
  Future<void> update(CacheEntry entry) => inner.update(entry);

  @override
  Future<void> touch(String id, DateTime time) async {
    await beforeTouch?.call();
    await inner.touch(id, time);
  }

  @override
  Future<void> remove(String id) => inner.remove(id);

  @override
  Future<void> clear() => inner.clear();

  @override
  Future<int> totalBytes() => inner.totalBytes();

  @override
  Future<void> flush() => inner.flush();

  @override
  Future<void> close() => inner.close();
}

final class _WrappedWriter implements CacheWriter {
  _WrappedWriter(this.inner);

  final CacheWriter inner;

  @override
  void add(List<int> chunk) => inner.add(chunk);

  @override
  Future<CacheEntry> commit(CacheEntry entry) => inner.commit(entry);

  @override
  Future<void> abort() => inner.abort();
}

/// Answers each request with [answer].
final class _CallbackClient extends http.BaseClient {
  _CallbackClient(this.answer);

  final Future<http.StreamedResponse> Function(http.BaseRequest request) answer;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      answer(request);
}

/// Runs [body] in a zone that adds each timer started in it to [timers],
/// with its duration.
Future<void> _recordingTimers(
  List<(Timer, Duration)> timers,
  Future<void> Function() body,
) => runZoned(
  body,
  zoneSpecification: ZoneSpecification(
    createTimer: (self, parent, zone, duration, callback) {
      final timer = parent.createTimer(zone, duration, callback);
      timers.add((timer, duration));
      return timer;
    },
  ),
);

/// A file whose first delete deletes at once, completes [deleted], and
/// returns (or throws) only when [returns] completes. Every other use of
/// the file is not supported.
final class _DeleteReturnsLater implements File {
  _DeleteReturnsLater(this._file, this.deleted, this.returns);

  final File _file;
  final Completer<void> deleted;
  final Future<void> returns;

  @override
  String get path => _file.path;

  @override
  Uri get uri => _file.uri;

  @override
  Future<FileSystemEntity> delete({bool recursive = false}) async {
    if (deleted.isCompleted) return _file.delete();
    deleted.complete();
    try {
      await _file.delete();
    } finally {
      await returns;
    }
    return this;
  }

  @override
  Object? noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('${invocation.memberName} in this test');
}

/// An owner file whose reads wait for [read]: [held] completes when one
/// starts.
final class _OwnerReadWaits implements File {
  _OwnerReadWaits(this._file, this.held, this.read);

  final File _file;
  final Completer<void> held;
  final Future<void> read;

  @override
  String get path => _file.path;

  @override
  Uri get uri => _file.uri;

  @override
  Future<String> readAsString({Encoding encoding = utf8}) async {
    if (!held.isCompleted) held.complete();
    await read;
    return _file.readAsString(encoding: encoding);
  }

  @override
  Object? noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('${invocation.memberName} in this test');
}
