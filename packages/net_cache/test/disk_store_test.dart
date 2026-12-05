@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:net_cache/io.dart';
import 'package:net_cache/src/io/files.dart'
    show debugTemporaryFilesBase, resetTemporaryFileSweeps;
import 'package:net_cache/src/keys.dart' show entryId;
import 'package:net_cache/src/memory_front.dart';
import 'package:net_cache/src/staged_writer.dart';
import 'package:net_cache/net_cache.dart';
import 'package:net_cache/testing.dart';
import 'package:test/test.dart';

import 'helpers.dart';

const cacheable = {'cache-control': 'max-age=60'};

void main() {
  late Directory root;
  var counter = 0;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('net_cache_test');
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

  Directory dir([String name = 'cache']) =>
      Directory('${root.path}${Platform.pathSeparator}$name');

  DiskStore store({
    Directory? directory,
    int maxBytes = 1 << 20,
    bool fallbackToMemory = false,
    List<Object>? errors,
  }) => DiskStore(
    directory ?? dir(),
    maxBytes: maxBytes,
    fallbackToMemory: fallbackToMemory,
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
    final report = await checkStoreConformance(
      () => store(directory: dir('c${counter++}')),
      reopen: (closed) => store(directory: (closed as DiskStore).directory),
    );
    expect(report.failures, isEmpty, reason: '$report');
    expect(report.skipped, isEmpty);
  });

  test('conforms to the store contract behind the memory layer', () async {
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
    expect(await dataFiles(), [endsWith('.png')]);
  });

  test('leftover temporary files are removed when the store opens', () async {
    final tmp = Directory('${dir().path}${Platform.pathSeparator}tmp');
    await tmp.create(recursive: true);
    final leftover = File('${tmp.path}${Platform.pathSeparator}x.part');
    await leftover.writeAsString('partial');
    final s = store();
    addTearDown(s.close);
    await s.entries();
    expect(await leftover.exists(), isFalse);
  });

  test('body files without an entry are removed in the background', () async {
    await data().create(recursive: true);
    final orphan = File('${data().path}${Platform.pathSeparator}orphan.bin');
    await orphan.writeAsString('orphan');
    final s = store();
    await s.entries();
    await s.close();
    expect(await orphan.exists(), isFalse);
  });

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
    await for (final f in headersDir().list()) {
      await f.delete();
    }
    expect((await h.get()).cacheInfo.source, CacheSource.network);
    expect(h.requests, 2);
    expect((await h.get()).cacheInfo.source, CacheSource.cache);
  });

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

    test('without fallbackToMemory, isDiskAvailable throws', () async {
      final first = store();
      addTearDown(first.close);
      await first.entries();
      final second = store();
      addTearDown(second.close);
      await expectLater(
        second.isDiskAvailable(),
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
      if (Platform.isWindows) return;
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
      await settle();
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

  test('writers whose body ended go over maxOpenFiles by at most as many '
      'files', () async {
    final disk = DiskStore(dir(), maxBytes: 1 << 20, maxOpenFiles: 2);
    addTearDown(disk.close);
    int freeSlots() => int.parse(
      RegExp(r'free file slots (-?\d+)').firstMatch(disk.debugState)![1]!,
    );
    final writers = <StagedCacheWriter>[];
    for (var i = 0; i < 20; i++) {
      final writer = await disk.openWrite(
        CacheEntry(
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
        ),
      ) as StagedCacheWriter;
      writer.add([1, 2, 3]);
      writers.add(writer);
    }
    var lowest = freeSlots();
    final finishing = [for (final w in writers) w.finishWriting()];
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
  });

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
        digest: sha256.convert(utf8.encode(body)).toString().substring(0, 16),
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
        if (Platform.isWindows && deleted == 'the cache directory') return;
        final h = harness(open());
        for (final path in ['$url/1', '$url/2', '$url/3']) {
          serveParts(h, path);
        }
        expect((await h.get(path: '$url/1')).body, startsWith('$url/1'));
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
      if (Platform.isWindows) return;
      final h = harness(store());
      h.respond(200, body: 'stored', headers: cacheable);
      await h.get();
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

    test('a compaction of the index ends when the cache directory was '
        'deleted', () async {
      if (Platform.isWindows) return;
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
      // Touching the entry adds records, which starts a compaction: its
      // file cannot be written.
      for (var i = 0; i < 3; i++) {
        await s.touch('a', DateTime.utc(2026, 1, 1, 0, i));
        await s.flush().timeout(const Duration(seconds: 5));
      }
      expect(errors, isNotEmpty);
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
      if (Platform.isWindows) return;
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

    test('the directory is locked again for other processes', () async {
      if (Platform.isWindows) return;
      final h = harness(store());
      for (final path in ['$url/1', '$url/2', '$url/3']) {
        serveParts(h, path);
      }
      await h.get(path: '$url/1');
      await dir().delete(recursive: true);
      await h.get(path: '$url/2');
      // The next operation makes the directories again.
      await h.get(path: '$url/3');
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
        if (Platform.isWindows) return;
        final errors = <Object>[];
        final s = store(errors: errors);
        addTearDown(s.close);
        await _storeTestEntry(s, 'one', DateTime.utc(2026));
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

    test('the lock is kept when only some of its files go', () async {
      if (Platform.isWindows) return;
      final h = harness(store());
      for (final path in ['$url/1', '$url/2', '$url/3']) {
        serveParts(h, path);
      }
      await h.get(path: '$url/1');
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
      if (Platform.isWindows) return;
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
      digest: sha256.convert(utf8.encode(body)).toString().substring(0, 16),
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
      expect(await s.entries(), hasLength(1));
      await h.get(policy: CachePolicy.reload, headers: auth);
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
