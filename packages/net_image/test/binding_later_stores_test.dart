// Default disk caches first used before a binding of Flutter exists, where
// the lookup of their directory needs one: most get a sign-out then (in
// setUpAll), and each is used after the binding came (each test makes it).
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:net_cache/io.dart';
import 'package:net_cache/net_cache.dart';
import 'package:net_image/src/store_io.dart';

final url = Uri.parse('https://example.com/me.png');

final class _Case {
  _Case(this.root);

  final Directory root;
  final reports = <Object>[];
  late final CacheStore store;
  bool closed = false;

  String get directory => '${root.path}${Platform.pathSeparator}net_image';

  Iterable<NetCacheStoreException> get incompleteClears => reports
      .whereType<NetCacheStoreException>()
      .where((e) => e.incompleteClear != null);

  Future<void> close() async {
    if (closed) return;
    closed = true;
    await store.close();
  }

  /// How many entries the next run finds in the directory.
  Future<int> nextRunFinds() async {
    final next = DiskStore(Directory(directory), maxBytes: 1 << 20);
    try {
      return (await next.entries()).length;
    } finally {
      await next.close();
    }
  }
}

void main() {
  final cases = <String, _Case>{};
  late _Case current;

  /// The lookup of the platform, which needs the binding.
  Future<Directory> lookUp() async {
    ServicesBinding.instance;
    return current.root;
  }

  /// The empty index of a clear cannot be written.
  Future<void> renameFails(String operation, String path) async {
    if (operation == 'rename' && path.contains('index.')) {
      throw FileSystemException('Denied', path);
    }
  }

  setUpAll(() async {
    debugApplicationCacheDirectory = lookUp;
    for (final name in [
      'joined',
      'found, then lost',
      'closing',
      'no directory',
      'held',
      'held, joined',
    ]) {
      final c = current = cases[name] = _Case(
        Directory.systemTemp.createTempSync('net_image_binding_later'),
      );
      // An earlier run stores a response of user A.
      final earlier = NetCache(
        store: DiskStore(Directory(c.directory), maxBytes: 1 << 20),
        logLevel: LogLevel.none,
        client: MockClient(
          (request) async => http.Response(
            'of ${request.headers['authorization']}',
            200,
            headers: {'cache-control': 'max-age=600'},
          ),
        ),
      );
      await earlier.get(url, headers: {'authorization': 'Bearer A'});
      await earlier.flush();
      await earlier.close();
      c.store = createDiskStore(
        maxBytes: 1 << 20,
        memoryBytes: 1 << 20,
        onError: (error, _, {required usingMemory}) => c.reports.add(error),
      );
      // The sign-out before the binding exists.
      await expectLater(
        c.store.beforeClear(CacheClearScope.authorized),
        throwsA(
          isA<NetCacheStoreException>().having(
            (e) => e.incompleteClear,
            'incompleteClear',
            CacheClearScope.authorized,
          ),
        ),
      );
      // The lookup that failed, once.
      expect(c.reports, hasLength(1));
    }
  });

  // A cache whose memory store gets, before the binding exists, the URL
  // of an entry that an earlier run stored and that is revalidated at each
  // use.
  late _Case revalidated;
  late NetCache revalidatedCache;
  var requests = 0;
  setUpAll(() async {
    final c = current = revalidated = _Case(
      Directory.systemTemp.createTempSync('net_image_binding_later'),
    );
    http.Response response(http.Request request) =>
        request.headers['if-none-match'] == '"v1"'
        ? http.Response(
            '',
            304,
            headers: {'cache-control': 'max-age=600', 'etag': '"v1"'},
          )
        : http.Response(
            'public',
            200,
            headers: {'cache-control': 'no-cache', 'etag': '"v1"'},
          );
    final earlier = NetCache(
      store: DiskStore(Directory(c.directory), maxBytes: 1 << 20),
      logLevel: LogLevel.none,
      client: MockClient((request) async => response(request)),
    );
    await earlier.get(url);
    await earlier.flush();
    await earlier.close();
    c.store = createDiskStore(
      maxBytes: 1 << 20,
      memoryBytes: 1 << 20,
      onError: (error, _, {required usingMemory}) => c.reports.add(error),
    );
    revalidatedCache = NetCache(
      store: c.store,
      memoryMaxBytes: 0,
      logLevel: LogLevel.none,
      client: MockClient((request) async {
        requests++;
        return response(request);
      }),
    );
    expect((await revalidatedCache.get(url)).body, 'public');
    expect(requests, 1);
    expect(await storeUsesDisk(c.store), isFalse);
  });

  setUp(TestWidgetsFlutterBinding.ensureInitialized);

  tearDown(() {
    DiskStore.debugBeforeFileOperation = null;
    debugApplicationCacheDirectory = lookUp;
  });

  tearDownAll(() async {
    debugApplicationCacheDirectory = null;
    if (!revalidated.closed) {
      revalidated.closed = true;
      await revalidatedCache.close();
    }
    for (final c in [...cases.values, revalidated]) {
      await c.close();
      c.root.deleteSync(recursive: true);
    }
  });

  test('a sign-out that joins a switch that fails throws its failure, '
      'and the store does not tell it as well', () async {
    final c = current = cases['joined']!;
    DiskStore.debugBeforeFileOperation = renameFails;
    await expectLater(
      c.store.beforeClear(CacheClearScope.authorized),
      throwsA(
        isA<NetCacheStoreException>()
            .having(
              (e) => e.incompleteClear,
              'incompleteClear',
              CacheClearScope.authorized,
            )
            .having((e) => e.cause, 'cause', isA<FileSystemException>()),
      ),
    );
    // What the cache tells, from the throw.
    expect(c.incompleteClears, isEmpty);
    DiskStore.debugBeforeFileOperation = null;
    await c.store.beforeClear(CacheClearScope.authorized);
    expect(await storeUsesDisk(c.store), isTrue);
    await c.close();
    expect(c.incompleteClears, isEmpty);
    expect(await c.nextRunFinds(), 0);
  });

  test('a directory found that cannot be emptied, and then not found, '
      'is still told as not emptied', () async {
    final c = current = cases['found, then lost']!;
    DiskStore.debugBeforeFileOperation = renameFails;
    final failed = isA<NetCacheStoreException>()
        .having(
          (e) => e.incompleteClear,
          'incompleteClear',
          CacheClearScope.authorized,
        )
        .having((e) => e.cause, 'cause', isA<FileSystemException>());
    await expectLater(
      c.store.beforeClear(CacheClearScope.authorized),
      throwsA(failed),
    );
    DiskStore.debugBeforeFileOperation = null;
    debugApplicationCacheDirectory = () async =>
        throw MissingPluginException('Not found this time');
    await expectLater(
      c.store.beforeClear(CacheClearScope.authorized),
      throwsA(failed),
    );
    await c.close();
    expect(c.incompleteClears, hasLength(1));
  });

  test('a close that joins a switch that fails tells it once', () async {
    final c = current = cases['closing']!;
    DiskStore.debugBeforeFileOperation = renameFails;
    await c.close();
    expect(c.incompleteClears, hasLength(1));
    expect(c.incompleteClears.single.incompleteClear, CacheClearScope.all);
    expect(c.incompleteClears.single.cause, isA<FileSystemException>());
  });

  test('where the platform gives no directory once the binding exists, '
      'neither the next sign-out nor the close tells the one before as not '
      'done', () async {
    final c = current = cases['no directory']!;
    debugApplicationCacheDirectory = () async =>
        throw MissingPluginException('No directory in this test');
    await c.store.beforeClear(CacheClearScope.authorized);
    expect(await storeUsesDisk(c.store), isFalse);
    await c.close();
    expect(c.incompleteClears, isEmpty);
    // The lookup that failed with the binding, once.
    expect(c.reports, hasLength(2));
    expect(c.reports.last, isA<MissingPluginException>());
  });

  test('a disk store found that cannot take its directory reads nothing of '
      'it, and deletes it when it closes', () async {
    final c = current = cases['held']!;
    // Another store of this isolate holds the directory.
    final holder = DiskStore(Directory(c.directory), maxBytes: 1 << 20);
    expect(await holder.entries(), hasLength(1));
    expect(await storeUsesDisk(c.store), isFalse);
    expect(await c.store.entries(), isEmpty);
    expect(c.incompleteClears, hasLength(1));
    expect(
      c.incompleteClears.single.cause,
      isA<NetCacheStoreLockedException>(),
    );
    await holder.close();
    await c.close();
    expect(c.incompleteClears, hasLength(1));
    expect(await c.nextRunFinds(), 0);
  });

  test('a sign-out that joins a switch to a disk store that cannot take '
      'its directory throws its failure, and the store does not tell it as '
      'well', () async {
    final c = current = cases['held, joined']!;
    final holder = DiskStore(Directory(c.directory), maxBytes: 1 << 20);
    expect(await holder.entries(), hasLength(1));
    await expectLater(
      c.store.beforeClear(CacheClearScope.authorized),
      throwsA(
        isA<NetCacheStoreException>()
            .having(
              (e) => e.incompleteClear,
              'incompleteClear',
              CacheClearScope.authorized,
            )
            .having(
              (e) => e.cause,
              'cause',
              isA<NetCacheStoreLockedException>(),
            ),
      ),
    );
    expect(c.incompleteClears, isEmpty);
    expect(await c.store.entries(), isEmpty);
    await holder.close();
    await c.close();
    expect(c.incompleteClears, isEmpty);
    expect(await c.nextRunFinds(), 0);
  });

  test('once the binding exists, a revalidation of an entry that an earlier '
      'run stored updates it on disk, also when the memory store got the '
      'same URL before', () async {
    final c = current = revalidated;
    expect(await storeUsesDisk(c.store), isTrue);
    // Revalidated on disk: the 304 makes it fresh.
    expect((await revalidatedCache.get(url)).body, 'public');
    expect(requests, 2);
    expect((await revalidatedCache.get(url)).body, 'public');
    expect(requests, 2);
    c.closed = true;
    await revalidatedCache.close();
    final next = DiskStore(Directory(c.directory), maxBytes: 1 << 20);
    try {
      final entry = (await next.entries()).single;
      expect((await next.readHeaders(entry))!['cache-control'], 'max-age=600');
    } finally {
      await next.close();
    }
    expect(c.reports, hasLength(1));
  });
}
