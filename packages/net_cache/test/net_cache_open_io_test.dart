// `NetCache.open`: the store starts opening before the first request, and
// a store that cannot open is told as at a request.
@TestOn('vm')
library;

import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:net_cache/io.dart';
import 'package:net_cache/net_cache.dart';
import 'package:test/test.dart';

final _url = Uri.parse('https://example.com/a');

void main() {
  late Directory root;

  setUp(() async {
    // Resolved, as a DiskStore takes it for the paths of its files (on
    // macOS the temporary directory is behind a link).
    root = Directory(
      (await Directory.systemTemp.createTemp('net_cache_open'))
          .resolveSymbolicLinksSync(),
    );
  });

  tearDown(() async {
    try {
      await root.delete(recursive: true);
    } on FileSystemException {
      // Already gone.
    }
  });

  Directory dir() => Directory('${root.path}${Platform.pathSeparator}cache');

  String inDir(String name) => '${dir().path}${Platform.pathSeparator}$name';

  DiskStore store({bool fallbackToMemory = true}) => DiskStore(
    dir(),
    maxBytes: 1 << 20,
    fallbackToMemory: fallbackToMemory,
    logLevel: LogLevel.none,
  );

  NetCache cacheOf(CacheStore store, List<Object> errors) => NetCache(
    store: store,
    logLevel: LogLevel.none,
    onError: (error, _) => errors.add(error),
    client: MockClient(
      (request) async =>
          http.Response('body', 200, headers: {'cache-control': 'max-age=600'}),
    ),
  );

  /// Whether a store of this isolate can open the directory now: not while
  /// another one holds it.
  Future<bool> directoryFree() async {
    final other = store(fallbackToMemory: false);
    try {
      await other.entries();
      return true;
    } on NetCacheStoreLockedException {
      return false;
    } finally {
      await other.close();
    }
  }

  test('without it, the store opens at the first request', () async {
    final errors = <Object>[];
    final cache = cacheOf(store(), errors);
    addTearDown(cache.close);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(File(inDir('owner')).existsSync(), isFalse);
    expect(await directoryFree(), isTrue);
    expect((await cache.get(_url)).body, 'body');
    expect(File(inDir('owner')).existsSync(), isTrue);
  });

  test('opens the store before any request', () async {
    final errors = <Object>[];
    final cache = cacheOf(store(), errors);
    addTearDown(cache.close);
    await cache.open();
    expect(File(inDir('owner')).existsSync(), isTrue);
    expect(await directoryFree(), isFalse);
    expect((await cache.get(_url)).body, 'body');
    expect(errors, isEmpty);
  });

  test('a second call opens nothing more', () async {
    final errors = <Object>[];
    final cache = cacheOf(store(), errors);
    addTearDown(cache.close);
    await Future.wait([cache.open(), cache.open()]);
    await cache.open();
    expect(await directoryFree(), isFalse);
    expect(errors, isEmpty);
  });

  test('a store that cannot open and throws: completes, and onError gets '
      'the error', () async {
    await dir().create(recursive: true);
    await Directory(inDir('owner')).create();
    final errors = <Object>[];
    final cache = cacheOf(store(fallbackToMemory: false), errors);
    addTearDown(cache.close);
    await cache.open();
    expect(errors, hasLength(1));
    expect(
      errors.single,
      isA<NetCacheStoreException>().having(
        (e) => e.cause,
        'cause',
        isA<FileSystemException>().having(
          (e) => e.path,
          'path',
          inDir('owner'),
        ),
      ),
    );
    // Requests go on, from the network.
    expect((await cache.get(_url)).body, 'body');
  });

  test('a store that cannot open and works in memory: completes, and tells '
      'nothing', () async {
    await dir().create(recursive: true);
    await Directory(inDir('owner')).create();
    final errors = <Object>[];
    final s = store();
    final cache = cacheOf(s, errors);
    addTearDown(cache.close);
    await cache.open();
    expect(s.isUsingMemoryFallback, isTrue);
    expect(errors, isEmpty);
    expect((await cache.get(_url)).body, 'body');
  });

  test('a close while it runs: completes, and tells nothing', () async {
    final errors = <Object>[];
    final cache = cacheOf(store(), errors);
    final opening = cache.open();
    await cache.close();
    await opening;
    expect(errors, isEmpty);
    expect(await directoryFree(), isTrue);
  });

  test('throws once the cache is closed', () async {
    final cache = cacheOf(store(), []);
    await cache.close();
    expect(cache.open, throwsStateError);
  });
}
