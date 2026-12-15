// What NetImage.clearAuthorized returns and tells when a cache cannot
// remove a response of an authorized request: the count includes it
// (unlike NetCache.clearAuthorized since 0.2.1), and the flush that
// writes the removal of what is stored without the mark of an authorized
// request under a key that counts (what NetImage.put stored) tells it once
// more.
import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:net_cache/net_cache.dart';
import 'package:net_image/net_image.dart';
import 'package:net_image/src/global.dart';
import 'package:net_image/testing.dart';

/// A store in memory whose removal of an entry with a key in [refused]
/// fails.
final class _RefusingRemoval extends CacheStore {
  final inner = MemoryStore(maxBytes: 1 << 20);
  final refused = <String>{};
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
  Future<void> remove(String id) async {
    final entry = await inner.get(id);
    if (entry != null && refused.contains(entry.key)) {
      throw StateError('removal refused');
    }
    await inner.remove(id);
  }

  @override
  Future<void> clear() => inner.clear();
  @override
  Future<int> totalBytes() => inner.totalBytes();
  @override
  Future<void> flush() => inner.flush();
  @override
  Future<void> close() => inner.close();
}

const _a = {'authorization': 'Bearer A'};
const _kept = 'https://example.com/kept.png';
const _uploaded = 'https://example.com/me/avatar.png';

void main() {
  late _RefusingRemoval store;
  late NetCache cache;
  late List<Object> errors;

  setUp(() {
    store = _RefusingRemoval();
    errors = [];
    cache = NetCache(
      store: store,
      memoryMaxBytes: 0,
      logLevel: LogLevel.none,
      onError: (error, _) => errors.add(error),
      client: MockClient(
        (request) async => http.Response.bytes(
          FakeNetImage.solidPng(8, 8),
          200,
          headers: {
            'cache-control': 'max-age=600',
            'content-type': 'image/png',
          },
        ),
      ),
    );
  });

  tearDown(() async {
    await cache.close();
    await NetImageGlobals.reset();
  });

  Iterable<NetCacheStoreException> incomplete() => errors
      .whereType<NetCacheStoreException>()
      .where((error) => error.incompleteClear != null);

  test('the count includes a response that the cache could not '
      'remove', () async {
    await cache.get(Uri.parse(_kept), headers: _a);
    await cache.flush();
    store.refused.add(_kept);
    expect(await NetImage.clearAuthorized(cache: cache), 1);
    expect(await store.entries(), hasLength(1));
    expect(incomplete(), hasLength(1));
  });

  /// Resolves [url] through [cache] with [headers], until its image or
  /// error arrives.
  Future<void> load(String url, Map<String, String> headers) async {
    final loaded = Completer<void>();
    final stream = NetImageProvider(
      url,
      headers: headers,
      cache: cache,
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
  }

  Future<void> putUpload() => NetImage.put(
    _uploaded,
    FakeNetImage.solidPng(12, 12),
    freshFor: const Duration(days: 30),
    contentType: 'image/png',
    cache: cache,
  );

  testWidgets('when it also removes an image that NetImage.put stored '
      'without the mark, the flush that writes that removal tells the one '
      'left once more', (tester) async {
    await tester.runAsync(() async {
      await cache.get(Uri.parse(_kept), headers: _a);
      // The app stores an upload before any request of its URL with
      // credentials (not marked), then a widget that sends credentials
      // shows it from the cache.
      await putUpload();
      await load(_uploaded, _a);
      await cache.flush();
      store.refused.add(_kept);
      expect(await NetImage.clearAuthorized(cache: cache), 2);
      expect((await store.entries()).map((entry) => entry.key), [_kept]);
      expect(incomplete(), hasLength(2));
    });
  });

  testWidgets('an image that NetImage.put stored with the mark goes with '
      'the responses of authorized requests: no flush of its own tells the '
      'one left once more', (tester) async {
    await tester.runAsync(() async {
      await cache.get(Uri.parse(_kept), headers: _a);
      // The URL is loaded with credentials, then the app stores an upload
      // under it (marked).
      await load(_uploaded, _a);
      await putUpload();
      await cache.flush();
      store.refused.add(_kept);
      expect(await NetImage.clearAuthorized(cache: cache), 2);
      expect((await store.entries()).map((entry) => entry.key), [_kept]);
      expect(incomplete(), hasLength(1));
    });
  });
}
