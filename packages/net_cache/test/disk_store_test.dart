@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:net_cache/io.dart';
import 'package:net_cache/src/io/files.dart'
    show debugTemporaryFilesBase, resetTemporaryFileSweeps;
import 'package:net_cache/src/memory_front.dart';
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

  test('a replacement that fails leaves the entry out in memory too, as '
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

    var s = store();
    await write(s, '"1"', 'old!');
    await s.flush();
    // A directory where the headers file goes makes the rename fail.
    final headersDir = Directory(
      '${dir().path}${Platform.pathSeparator}headers',
    );
    final headers = headersDir.listSync().whereType<File>().single;
    headers.deleteSync();
    final blocker = Directory(headers.path)..createSync();
    File('${blocker.path}${Platform.pathSeparator}x').writeAsStringSync('x');
    await expectLater(write(s, '"2"', 'new!'), throwsA(anything));
    expect(await s.get('a'), isNull);
    await s.close();
    blocker.deleteSync(recursive: true);
    s = store();
    addTearDown(s.close);
    expect(await s.get('a'), isNull);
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
    await File(reopened.fileOf(entry).path).delete();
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
