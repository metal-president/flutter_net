// With a DiskStore whose files take a while to delete: a sign-out or a
// write during a trim waits for neither the rest of the trim nor the
// deletes of the files that the trim removes meanwhile.
@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:net_cache/io.dart';
import 'package:net_cache/net_cache.dart';
import 'package:net_cache/testing.dart';
import 'package:test/test.dart';

void main() {
  late Directory root;
  late DateTime time;
  late List<Object> errors;
  late Completer<void> firstDelete;
  NetCache? cache;

  /// Entries put, every tenth one for a request with credentials.
  const count = 300;
  bool authorized(int i) => i % 10 == 0;

  NetCache open({int? maxEntries}) => cache = NetCache(
    store: DiskStore(root, maxBytes: 1 << 30, maxEntries: maxEntries),
    client: FakeNetwork(),
    memoryMaxBytes: 0,
    logLevel: LogLevel.none,
    clock: () => time,
    onError: (error, _) => errors.add(error),
  );

  setUp(() async {
    // Resolved, as a DiskStore takes it for the paths of its files (on
    // macOS the temporary directory is behind a link).
    root = Directory(
      (await Directory.systemTemp.createTemp('net_cache_trim_slices'))
          .resolveSymbolicLinksSync(),
    );
    time = DateTime.utc(2026, 1, 1);
    errors = [];
    firstDelete = Completer<void>();
    final filling = open();
    for (var i = 0; i < count; i++) {
      time = time.add(const Duration(milliseconds: 1));
      await filling.put(
        'https://example.com/$i',
        Uint8List(64),
        freshFor: const Duration(days: 1),
        authorized: authorized(i),
      );
    }
    await filling.close();
    // Each delete of a file takes 3 ms: the trim removes entries faster
    // than their files go, as on a slow disk.
    DiskStore.debugBeforeFileOperation = (operation, path) async {
      if (operation != 'delete') return;
      if (!firstDelete.isCompleted) firstDelete.complete();
      await Future<void>.delayed(const Duration(milliseconds: 3));
    };
  });

  tearDown(() async {
    DiskStore.debugBeforeFileOperation = null;
    await cache?.close();
    await root.delete(recursive: true);
  });

  /// The names of the files of bodies and headers.
  Future<List<String>> files() async => [
    for (final name in ['data', 'headers'])
      if (Directory('${root.path}${Platform.pathSeparator}$name') case final dir
          when dir.existsSync())
        for (final item in dir.listSync())
          if (item is File) item.uri.pathSegments.last,
  ];

  /// Starts trim, and waits until it deletes the first file.
  Future<({Future<void> done, bool Function() ended})> startTrim(
    NetCache cache,
  ) async {
    var ended = false;
    final done = cache.trim().whenComplete(() => ended = true);
    await firstDelete.future;
    return (done: done, ended: () => ended);
  }

  test('a sign-out during a trim of unused entries', () async {
    final cache = open();
    final ids = {
      for (final entry in await cache.entries())
        int.parse(entry.url.pathSegments.last): entry.id,
    };
    // Every entry is past maxUnusedAge (30 days).
    time = time.add(const Duration(days: 31));
    final evicted = <String>[];
    final listening = cache.updates
        .where((c) => c.type == CacheChangeType.evicted)
        .listen((c) => evicted.add(c.key!));
    addTearDown(listening.cancel);
    final trim = await startTrim(cache);
    final removed = await cache.clearAuthorized();
    expect(trim.ended(), isFalse);
    // The files of the user who signed out are gone when it returns, also
    // those of the entries that the trim removed before it.
    final left = await files();
    for (final MapEntry(key: i, value: id) in ids.entries) {
      if (!authorized(i)) continue;
      expect(left.where((name) => name.startsWith('$id-')), isEmpty);
    }
    await trim.done;
    expect(evicted.length + removed, count);
    expect(await cache.entries(), isEmpty);
    expect(errors, isEmpty);
  });

  test('a sign-out during a trim while a body of the user is read', () async {
    final cache = open();
    final store = cache.store as DiskStore;
    // The read keeps the file of that entry: the sign-out removes the
    // entry, and the store deletes the file once the read lets it go.
    final entry = (await cache.entries()).firstWhere((e) => e.authorized);
    addTearDown(store.holdFile(store.fileOf(entry)!));
    time = time.add(const Duration(days: 31));
    final trim = await startTrim(cache);
    await cache.clearAuthorized();
    expect(trim.ended(), isFalse);
    await trim.done;
    expect(errors, isEmpty);
  });

  test('a put during a trim that evicts', () async {
    // Down to 90% of 100.
    final cache = open(maxEntries: 100);
    final trim = await startTrim(cache);
    await cache.put(
      'https://example.com/new',
      Uint8List(64),
      freshFor: const Duration(days: 1),
    );
    expect(trim.ended(), isFalse);
    // The put left the eviction to the trim: done by the put, it would
    // have gone down to 90 before the put returned. (The trim goes on
    // while the put writes its body, so how far it got varies.)
    expect(await cache.store.entryCount(), greaterThan(100));
    await trim.done;
    final entries = await cache.entries();
    expect(entries, hasLength(90));
    expect(entries.map((e) => e.url.path), contains('/new'));
    expect(errors, isEmpty);
  });
}
