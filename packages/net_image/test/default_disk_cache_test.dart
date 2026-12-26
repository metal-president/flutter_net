// The default disk cache where a binding of Flutter exists (each test
// makes it).
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:net_cache/io.dart';
import 'package:net_image/net_image.dart';
import 'package:net_image/src/global.dart';
import 'package:net_image/src/store_io.dart';

final url = Uri.parse('https://example.com/me.png');

void main() {
  late Directory root;

  String directory() => '${root.path}${Platform.pathSeparator}net_image';

  NetCache onDisk() => NetCache(
    store: DiskStore(Directory(directory()), maxBytes: 1 << 20),
    logLevel: LogLevel.none,
    client: MockClient(
      (request) async => http.Response(
        'of ${request.headers['authorization']}',
        200,
        headers: {'cache-control': 'max-age=600'},
      ),
    ),
  );

  /// Stores, as an earlier run did, a response of user A.
  Future<void> earlierRun() async {
    final earlier = onDisk();
    await earlier.get(url, headers: {'authorization': 'Bearer A'});
    await earlier.flush();
    await earlier.close();
  }

  /// How many entries the next run finds in the directory.
  Future<int> nextRunFinds() async {
    final next = DiskStore(Directory(directory()), maxBytes: 1 << 20);
    try {
      return (await next.entries()).length;
    } finally {
      await next.close();
    }
  }

  setUp(() {
    // Resolved, as a DiskStore takes it for the paths of its files (on
    // macOS the temporary directory is behind a link).
    root = Directory(
      Directory.systemTemp
          .createTempSync('net_image_binding_later')
          .resolveSymbolicLinksSync(),
    );
    // The lookup of the platform, which needs the binding.
    debugApplicationCacheDirectory = () async {
      ServicesBinding.instance;
      return root;
    };
    NetImage.configure(logLevel: LogLevel.none);
  });

  tearDown(() async {
    await NetImageGlobals.reset();
    NetImage.resetConfiguration();
    debugApplicationCacheDirectory = null;
    root.deleteSync(recursive: true);
  });

  test('with the binding, the cache uses the disk at once, and leaves what '
      'earlier runs stored until a sign-out', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await earlierRun();
    expect(await NetImage.isDiskAvailable(), isTrue);
    expect(await NetImage.defaultCache.count(), 1);
    expect(await NetImage.clearAuthorized(), 1);
    await NetImageGlobals.reset();
    expect(await nextRunFinds(), 0);
  });

  test('NetImage.clearAuthorized and NetImage.clearAll leave no mark of '
      'their removal in the directory once it is written', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await earlierRun();
    final mark = File('${directory()}${Platform.pathSeparator}pending-clear');
    expect(await NetImage.clearAuthorized(), 1);
    expect(mark.existsSync(), isFalse);
    await NetImage.clearAll();
    expect(mark.existsSync(), isFalse);
    await NetImageGlobals.reset();
    expect(mark.existsSync(), isFalse);
  });

  test('what is stored after a sign-out and a clear through the default '
      'disk store is still there at the next start', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await earlierRun();
    final cache = NetCache(
      store: createDiskStore(
        maxBytes: 1 << 20,
        memoryBytes: 1 << 20,
        onError: (_, _, {required usingMemory}) {},
      ),
      logLevel: LogLevel.none,
      client: MockClient(
        (request) async => http.Response(
          'of ${request.headers['authorization']}',
          200,
          headers: {'cache-control': 'max-age=600'},
        ),
      ),
    );
    addTearDown(cache.close);
    expect(await cache.clearAuthorized(), 1);
    await cache.get(url, headers: {'authorization': 'Bearer B'});
    await cache.clear();
    await cache.get(url, headers: {'authorization': 'Bearer B'});
    await cache.close();
    expect(await nextRunFinds(), 1);
  });

  test('a sign-out whose removal cannot be written keeps its mark, and a '
      'next start after the app was killed removes it again', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await earlierRun();
    final told = <Object>[];
    NetImage.configure(onCacheError: (error, _) => told.add(error));
    // Every sync of the index, also of a new index file that a flush
    // writes in its place.
    DiskStore.debugBeforeFileOperation = (operation, path) async {
      final name = path.split(Platform.pathSeparator).last;
      if (operation == 'sync' && name.startsWith('index')) {
        throw FileSystemException('Refused by the test', path);
      }
    };
    addTearDown(() => DiskStore.debugBeforeFileOperation = null);
    expect(await NetImage.clearAuthorized(), 1);
    expect(told, isNotEmpty);
    // The app is killed now: what the directory holds, copied.
    final killed = Directory('${root.path}${Platform.pathSeparator}killed')
      ..createSync();
    for (final entity in Directory(directory()).listSync(recursive: true)) {
      final to = '${killed.path}${entity.path.substring(directory().length)}';
      if (entity is Directory) {
        Directory(to).createSync(recursive: true);
      } else if (entity is File && !entity.path.endsWith('lock')) {
        File(to).parent.createSync(recursive: true);
        entity.copySync(to);
      }
    }
    final mark = File('${killed.path}${Platform.pathSeparator}pending-clear');
    expect(mark.existsSync(), isTrue);
    DiskStore.debugBeforeFileOperation = null;
    final next = DiskStore(killed, maxBytes: 1 << 20);
    try {
      expect(await next.entries(), isEmpty);
      await next.flush();
      expect(mark.existsSync(), isFalse);
    } finally {
      await next.close();
    }
  });

  test('with the binding, a directory that the platform does not give '
      'tells no sign-out as not done', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    debugApplicationCacheDirectory = () async =>
        throw MissingPluginException('No directory in this test');
    final logs = <NetLogRecord>[];
    NetImage.configure(logLevel: LogLevel.warning, onLog: logs.add);
    expect(await NetImage.clearAuthorized(), 0);
    await NetImage.clearAll();
    expect(await NetImage.clearAuthorized(), 0);
    expect(await NetImage.isDiskAvailable(), isFalse);
    // The lookup that failed, once.
    expect(logs, hasLength(1));
    expect(logs.single.error, isA<MissingPluginException>());
  });

  test('after the switch, a revalidation of an entry that an earlier run '
      'stored updates it on disk, also when the memory store got the same '
      'URL before', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    // An earlier run stores a response that is revalidated at each use.
    final earlier = NetCache(
      store: DiskStore(Directory(directory()), maxBytes: 1 << 20),
      logLevel: LogLevel.none,
      client: MockClient(
        (request) async => http.Response(
          'public',
          200,
          headers: {'cache-control': 'no-cache', 'etag': '"v1"'},
        ),
      ),
    );
    await earlier.get(url);
    await earlier.flush();
    await earlier.close();
    var found = false;
    debugApplicationCacheDirectory = () async {
      if (!found) throw MissingPluginException('Not yet');
      return root;
    };
    var requests = 0;
    final cache = NetCache(
      store: createDiskStore(
        maxBytes: 1 << 20,
        memoryBytes: 1 << 20,
        onError: (_, _, {required usingMemory}) {},
      ),
      memoryMaxBytes: 0,
      logLevel: LogLevel.none,
      client: MockClient((request) async {
        requests++;
        if (request.headers['if-none-match'] == '"v1"') {
          return http.Response(
            '',
            304,
            headers: {'cache-control': 'max-age=600', 'etag': '"v1"'},
          );
        }
        return http.Response(
          'public',
          200,
          headers: {'cache-control': 'no-cache', 'etag': '"v1"'},
        );
      }),
    );
    addTearDown(cache.close);
    // In memory: the same URL, so the same id as the entry of the earlier
    // run.
    expect((await cache.get(url)).body, 'public');
    expect(requests, 1);
    found = true;
    // A sign-out looks again, and switches to the disk store; the entry of
    // the earlier run is not authorized, and stays.
    expect(await cache.clearAuthorized(), 0);
    // Revalidated on disk: the 304 makes it fresh.
    expect((await cache.get(url)).body, 'public');
    expect(requests, 2);
    expect((await cache.get(url)).body, 'public');
    expect(requests, 2);
    await cache.close();
    final next = DiskStore(Directory(directory()), maxBytes: 1 << 20);
    try {
      final entry = (await next.entries()).single;
      final headers = (await next.readHeaders(entry))!;
      expect(headers['cache-control'], 'max-age=600');
    } finally {
      await next.close();
    }
  });
}
