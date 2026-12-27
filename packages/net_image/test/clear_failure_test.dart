// What `NetImage.clearAll` and `NetImage.clearAuthorized` do when a cache
// cannot be cleared: the other caches are still handled, and no response
// of an authorized request is left for the next user.
import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:net_cache/io.dart';
import 'package:net_cache/net_cache.dart';
import 'package:net_image/net_image.dart';
import 'package:net_image/src/global.dart';
import 'package:net_image/testing.dart';

/// A store whose clear throws, and clears nothing.
final class _FailingClear extends CacheStore {
  final inner = MemoryStore(maxBytes: 1 << 20);
  @override
  int get maxBytes => inner.maxBytes;
  @override
  int? get maxEntries => inner.maxEntries;
  @override
  Duration? get maxUnusedAge => inner.maxUnusedAge;
  @override
  Future<List<CacheEntry>> variants(String key) => inner.variants(key);
  @override
  Future<CacheEntry?> get(String id) => inner.get(id);
  @override
  Future<List<CacheEntry>> entries() => inner.entries();
  @override
  Future<StoredResponse?> openRead(CacheEntry entry) => inner.openRead(entry);
  @override
  Future<CacheWriter> openWrite(CacheEntry entry) => inner.openWrite(entry);
  @override
  Future<void> update(CacheEntry entry) => inner.update(entry);
  @override
  Future<void> touch(String id, DateTime time) => inner.touch(id, time);
  @override
  Future<void> remove(String id) => inner.remove(id);
  @override
  Future<void> clear() async =>
      throw const FileSystemException('Is a directory', 'owner');
  @override
  Future<int> totalBytes() => inner.totalBytes();
  @override
  Future<void> flush() => inner.flush();
  @override
  Future<void> close() => inner.close();
}

final url = Uri.parse('https://example.com/me.png');

NetCache cacheOver(CacheStore store) => NetCache(
  store: store,
  memoryMaxBytes: 0,
  logLevel: LogLevel.none,
  onError: (_, _) {},
  client: MockClient(
    (request) async => http.Response(
      'of ${request.headers['authorization']}',
      200,
      headers: {'cache-control': 'max-age=600'},
    ),
  ),
);

/// Whether [cache] still answers a request of another user with the
/// stored response of user A.
Future<bool> servesA(NetCache cache) async {
  final response = await cache.get(
    url,
    headers: {'authorization': 'Bearer B'},
    policy: CachePolicy.cacheOnly,
  );
  return response.statusCode == 200 && response.body == 'of Bearer A';
}

Future<void> storeA(NetCache cache) async {
  await cache.get(url, headers: {'authorization': 'Bearer A'});
  await cache.flush();
}

void main() {
  tearDown(() async {
    await NetImageGlobals.reset();
  });

  testWidgets('a clearAll that fails because the directory of the cache '
      'cannot be told to be its own still leaves no response of an '
      'authorized request to the next user', (tester) async {
    if (Platform.isWindows) return;
    await tester.runAsync(() async {
      // Resolved, as a DiskStore takes it for the paths of its files (on
      // macOS the temporary directory is behind a link).
      final root = Directory(
        Directory.systemTemp
            .createTempSync('clearall_owner')
            .resolveSymbolicLinksSync(),
      );
      addTearDown(() => root.deleteSync(recursive: true));
      final dir = Directory('${root.path}/cache');
      final cache = cacheOver(
        DiskStore(
          dir,
          maxBytes: 1 << 20,
          logLevel: LogLevel.none,
          onError: (_, _) {},
        ),
      );
      addTearDown(cache.close);
      await storeA(cache);
      final owner = '${dir.path}/owner';
      final token = File(owner).readAsStringSync();
      File(owner).deleteSync();
      Directory(owner).createSync();
      Object? error;
      try {
        await NetImage.clearAll(cache: cache);
      } on Object catch (e) {
        error = e;
      }
      expect(error, isNotNull);
      expect(await servesA(cache), isFalse);
      Directory(owner).deleteSync();
      File(owner).writeAsStringSync(token);
    });
  });

  testWidgets('a clearAll whose first cache cannot be cleared still clears '
      'the other caches, and leaves no response of an authorized request '
      'in any of them', (tester) async {
    await tester.runAsync(() async {
      final failing = cacheOver(_FailingClear());
      final memory = cacheOver(MemoryStore(maxBytes: 1 << 20));
      final own = cacheOver(MemoryStore(maxBytes: 1 << 20));
      addTearDown(failing.close);
      addTearDown(own.close);
      NetImageGlobals.diskCache = failing;
      NetImageGlobals.memoryCache = memory;
      // An image was loaded through a cache of the app's own.
      NetImageGlobals.cacheFor(own, null);
      for (final cache in [failing, memory, own]) {
        await storeA(cache);
      }
      // Also something that no credentials fetched, in the other default
      // cache and in the cache of the app.
      final plain = Uri.parse('https://example.com/plain.png');
      await memory.get(plain);
      await own.get(plain);
      Object? error;
      try {
        await NetImage.clearAll();
      } on Object catch (e) {
        error = e;
      }
      // The failure of the first cache, once the others are done.
      expect(error, isA<FileSystemException>());
      expect(
        [await servesA(failing), await servesA(memory), await servesA(own)],
        [false, false, false],
        reason:
            'the default cache that failed, the other default cache, '
            'and the cache of the app',
      );
      // The other default cache was cleared whole; the cache of the app
      // keeps what no credentials fetched.
      expect(await memory.count(), 0);
      expect(await own.count(), 1);
    });
  });

  testWidgets('a clearAll with two caches that cannot be cleared throws the '
      'failure of the first, and logs that of the second', (tester) async {
    await tester.runAsync(() async {
      final logs = <NetLogRecord>[];
      NetImage.configure(onLog: logs.add);
      final first = cacheOver(_FailingClear());
      final second = cacheOver(_FailingClear());
      addTearDown(first.close);
      NetImageGlobals.diskCache = first;
      NetImageGlobals.memoryCache = second;
      for (final cache in [first, second]) {
        await storeA(cache);
      }
      await expectLater(
        NetImage.clearAll(),
        throwsA(isA<FileSystemException>()),
      );
      expect(
        logs.where(
          (log) =>
              log.level == LogLevel.warning &&
              log.message.contains('another cache failed too'),
        ),
        hasLength(1),
      );
      expect([await servesA(first), await servesA(second)], [false, false]);
    });
  });

  testWidgets('a clearAuthorized whose first cache throws still removes the '
      'responses of authorized requests from the other caches', (tester) async {
    await tester.runAsync(() async {
      final closed = cacheOver(MemoryStore(maxBytes: 1 << 20));
      final memory = cacheOver(MemoryStore(maxBytes: 1 << 20));
      final own = cacheOver(MemoryStore(maxBytes: 1 << 20));
      addTearDown(own.close);
      NetImageGlobals.diskCache = closed;
      NetImageGlobals.memoryCache = memory;
      NetImageGlobals.cacheFor(own, null);
      for (final cache in [memory, own]) {
        await storeA(cache);
      }
      // Its clearAuthorized throws.
      await closed.close();
      await NetImage.clearAuthorized();
      expect([await servesA(memory), await servesA(own)], [false, false]);
    });
  });

  testWidgets('a cache that the app closes in the turn of the call loses '
      'its responses of authorized requests all the same: the next start '
      'finds none', (tester) async {
    await tester.runAsync(() async {
      // Resolved, as a DiskStore takes it for the paths of its files (on
      // macOS the temporary directory is behind a link).
      final root = Directory(
        Directory.systemTemp
            .createTempSync('clear_then_close')
            .resolveSymbolicLinksSync(),
      );
      addTearDown(() => root.deleteSync(recursive: true));
      final dir = Directory('${root.path}${Platform.pathSeparator}cache');
      NetCache open() =>
          cacheOver(DiskStore(dir, maxBytes: 1 << 20, logLevel: LogLevel.none));
      final own = open();
      await storeA(own);
      // As an app that signs out and lets go of its cache at once.
      final call = NetImage.clearAuthorized(cache: own);
      final closing = own.close();
      expect(await call, 1);
      await closing;
      final next = open();
      addTearDown(next.close);
      expect(await servesA(next), isFalse);
    });
  });

  testWidgets('a cache of the app that an image is first loaded through in '
      'the turn of the call, right after it, loses its responses of '
      'authorized requests too', (tester) async {
    await tester.runAsync(() async {
      final disk = cacheOver(MemoryStore(maxBytes: 1 << 20));
      final memory = cacheOver(MemoryStore(maxBytes: 1 << 20));
      final own = cacheOver(MemoryStore(maxBytes: 1 << 20));
      addTearDown(own.close);
      NetImageGlobals.diskCache = disk;
      NetImageGlobals.memoryCache = memory;
      // From an earlier run of the app.
      await storeA(own);
      // As a page that signs out in its initState and builds a NetImage
      // with that cache in the same build.
      final call = NetImage.clearAuthorized();
      NetImageGlobals.cacheFor(own, null);
      expect(await call, 1);
      expect(await servesA(own), isFalse);
    });
  });

  testWidgets('the removal of an image that NetImage.put stored is written '
      'before clearAuthorized returns: an app that ends right then does not '
      'find it at its next start, also when its files cannot be deleted', (
    tester,
  ) async {
    await tester.runAsync(() async {
      // Resolved, as a DiskStore takes it for the paths of its files (on
      // macOS the temporary directory is behind a link).
      final root = Directory(
        (await Directory.systemTemp.createTemp('net_image_put'))
            .resolveSymbolicLinksSync(),
      );
      addTearDown(() => root.delete(recursive: true));
      final separator = Platform.pathSeparator;
      final dir = Directory('${root.path}${separator}cache');
      const url = 'https://example.com/me/avatar.png';
      final own = NetCache(
        store: DiskStore(dir, maxBytes: 64 << 20),
        client: MockClient(
          (request) async => http.Response.bytes(
            FakeNetImage.solidPng(8, 8),
            200,
            headers: {
              'cache-control': 'max-age=3600',
              'content-type': 'image/png',
            },
          ),
        ),
        logLevel: LogLevel.none,
      );
      addTearDown(own.close);
      // The URL is loaded with credentials, then the app stores an upload
      // under it.
      final loaded = Completer<void>();
      final stream = NetImageProvider(
        url,
        headers: const {'authorization': 'Bearer A'},
        cache: own,
      ).resolve(ImageConfiguration.empty);
      final listener = ImageStreamListener(
        (_, _) {
          if (!loaded.isCompleted) loaded.complete();
        },
        onError: (error, _) {
          if (!loaded.isCompleted) loaded.completeError(error);
        },
      );
      stream.addListener(listener);
      addTearDown(() => stream.removeListener(listener));
      await loaded.future;
      await NetImage.put(
        url,
        FakeNetImage.solidPng(12, 12),
        freshFor: const Duration(days: 30),
        contentType: 'image/png',
        cache: own,
      );
      await own.flush();
      DiskStore.debugBeforeFileOperation = (operation, path) async {
        if (operation == 'delete' && !path.endsWith('index')) {
          throw FileSystemException('Operation not permitted', path);
        }
      };
      addTearDown(() => DiskStore.debugBeforeFileOperation = null);
      expect(await NetImage.clearAuthorized(cache: own), 1);
      // For an app that ends now: a copy of the directory, opened anew.
      final copy = Directory('${root.path}${separator}copy');
      for (final item in dir.listSync(recursive: true).whereType<File>()) {
        if (item.uri.pathSegments.last == 'lock') continue;
        final target = File(
          '${copy.path}${item.path.substring(dir.path.length)}',
        );
        target.parent.createSync(recursive: true);
        item.copySync(target.path);
      }
      DiskStore.debugBeforeFileOperation = null;
      final next = NetCache(
        store: DiskStore(copy, maxBytes: 64 << 20),
        client: MockClient((_) async => http.Response('', 500)),
        logLevel: LogLevel.none,
      );
      addTearDown(next.close);
      final response = await next.get(
        Uri.parse(url),
        headers: {'authorization': 'Bearer B'},
        policy: CachePolicy.cacheOnly,
      );
      expect(response.statusCode, 504);
    });
  });
}
