// What `NetImage.clearAll` and `NetImage.clearAuthorized` do when a cache
// cannot be cleared: the other caches are still handled, and no response
// of an authorized request is left for the next user.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:net_cache/io.dart';
import 'package:net_cache/net_cache.dart';
import 'package:net_image/net_image.dart';
import 'package:net_image/src/global.dart';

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
      final root = Directory.systemTemp.createTempSync('clearall_owner');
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
}
