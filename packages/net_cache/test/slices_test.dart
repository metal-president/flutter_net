@TestOn('vm')
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:net_cache/io.dart';
import 'package:net_cache/net_cache.dart';
import 'package:net_cache/src/slices.dart';
import 'package:net_cache/testing.dart';
import 'package:test/test.dart';

/// The slices reported while [action] runs.
Future<List<int>> slicesOf(Future<void> Function() action) async {
  final slices = <int>[];
  debugSliceObserver = slices.add;
  try {
    await action();
  } finally {
    debugSliceObserver = null;
  }
  return slices;
}

void main() {
  late Directory root;
  late Directory directory;
  const count = 3000;

  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('net_cache_slices');
    directory = Directory('${root.path}${Platform.pathSeparator}cache');
    final cache = NetCache(
      store: DiskStore(
        directory,
        maxBytes: 1 << 40,
        flushDelay: const Duration(hours: 1),
      ),
      client: FakeNetwork(),
      memoryMaxBytes: 0,
      logLevel: LogLevel.none,
    );
    for (var i = 0; i < count; i++) {
      await cache.put(
        'https://example.com/$i.jpg',
        Uint8List(16),
        freshFor: const Duration(days: 1),
        headers: const {'content-type': 'image/jpeg', 'etag': '"v1"'},
      );
    }
    await cache.close();
  });

  tearDownAll(() async {
    debugSliceObserver = null;
    await root.delete(recursive: true);
  });

  void expectSlices(List<int> slices) {
    expect(slices, isNotEmpty);
    expect(slices, everyElement(greaterThanOrEqualTo(0)));
  }

  test('nothing is reported without an observer', () async {
    expect(debugSliceObserver, isNull);
    final store = DiskStore(directory, maxBytes: 1 << 40);
    addTearDown(store.close);
    expect(await store.entryCount(), count);
  });

  test('the load of the index reports its slices, in this isolate or after '
      'another one parsed it', () async {
    for (final isolateBytes in [1 << 30, 0]) {
      DiskStore.isolateIndexBytes = isolateBytes;
      addTearDown(() => DiskStore.isolateIndexBytes = 1024 * 1024);
      final store = DiskStore(directory, maxBytes: 1 << 40);
      final slices = await slicesOf(store.isDiskAvailable);
      expect(await store.entryCount(), count);
      await store.close();
      expectSlices(slices);
    }
  });

  test('listing, finding, removing by URL and clearing report their '
      'slices', () async {
    final cache = NetCache(
      store: DiskStore(directory, maxBytes: 1 << 40),
      client: FakeNetwork(),
      memoryMaxBytes: 0,
      logLevel: LogLevel.none,
    );
    addTearDown(cache.close);
    await cache.count();
    expectSlices(await slicesOf(cache.entries));
    expectSlices(
      await slicesOf(() => cache.remove('https://other.example.com/x.jpg')),
    );
    expectSlices(await slicesOf(cache.clearAuthorized));
  });

  test('eviction and compaction report their slices', () async {
    final copy = Directory('${root.path}${Platform.pathSeparator}evict');
    await copy.create();
    for (final entity in directory.listSync(recursive: true)) {
      final relative = entity.path.substring(directory.path.length);
      final target = '${copy.path}$relative';
      if (entity is Directory) {
        await Directory(target).create(recursive: true);
      } else if (entity is File) {
        await entity.copy(target);
      }
    }
    final store = DiskStore(
      copy,
      maxBytes: 1 << 40,
      maxEntries: count ~/ 2,
      flushDelay: const Duration(hours: 1),
    );
    final cache = NetCache(
      store: store,
      client: FakeNetwork(),
      memoryMaxBytes: 0,
      logLevel: LogLevel.none,
    );
    addTearDown(cache.close);
    await store.isDiskAvailable();
    expectSlices(await slicesOf(cache.trim));
    expect(await store.entryCount(), lessThanOrEqualTo(count ~/ 2));
    expectSlices(await slicesOf(store.flush));
  });
}
