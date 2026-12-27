// A sign-out (`NetImage.clearAuthorized`) removes, with a disk cache, what
// `NetImage.put` stored under the URL of an image that counts, as part of
// the sign-out: when a close does not wait longer for that removal, the
// cache's onError is told once, the mark of a removal of all stays, and
// the next start of the cache does not return the image.
@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:net_cache/io.dart';
import 'package:net_cache/net_cache.dart';
import 'package:net_image/net_image.dart';
import 'package:net_image/src/global.dart';
import 'package:net_image/src/registry.dart';
import 'package:net_image/testing.dart';

const _url = 'https://example.com/me/avatar.png';
const _public = 'https://example.com/logo.png';
const _auth = {'authorization': 'Bearer a'};

void main() {
  late Directory root;
  late Directory directory;
  late List<Object> errors;
  late FakeNetImage images;

  setUp(() {
    NetImageRegistry.takeAuthorized();
    NetImageRegistry.debugRequestedWithCredentials.clear();
    root = Directory.systemTemp.createTempSync('net_image_put_close');
    directory = Directory('${root.path}${Platform.pathSeparator}cache');
    errors = [];
    images = FakeNetImage();
  });

  tearDown(() async {
    await NetImageGlobals.reset();
    try {
      root.deleteSync(recursive: true);
    } on FileSystemException {
      // Left for the system.
    }
  });

  File markFile() =>
      File('${directory.path}${Platform.pathSeparator}pending-clear');

  Iterable<NetCacheStoreException> incompleteClears() => errors
      .whereType<NetCacheStoreException>()
      .where((error) => error.incompleteClear != null);

  /// A cache on [directory] whose store's removals can be held.
  (NetCache, _HeldRemovals) open() {
    final store = _HeldRemovals(
      DiskStore(
        directory,
        maxBytes: 16 << 20,
        logLevel: LogLevel.none,
        onError: (error, _) => errors.add(error),
      ),
    );
    final cache = NetCache(
      store: store,
      memoryMaxBytes: 0,
      client: images.network,
      logLevel: LogLevel.none,
      onError: (error, _) => errors.add(error),
    );
    return (cache, store);
  }

  /// Whether a cache opened anew on [directory] returns [url] from its
  /// store.
  Future<bool> foundAfterStart(String url) async {
    final next = NetCache(
      store: DiskStore(directory, maxBytes: 16 << 20, logLevel: LogLevel.none),
      memoryMaxBytes: 0,
      client: images.network,
      logLevel: LogLevel.none,
    );
    final response = await next.get(
      Uri.parse(url),
      policy: CachePolicy.cacheOnly,
    );
    await next.close();
    return response.statusCode == 200;
  }

  /// Stores an image of the user with `NetImage.put` (before any request
  /// with credentials: without the mark of an authorized request), and a
  /// public one; a provider with credentials then gets the image of the
  /// user from the cache, so that it counts for the next sign-out.
  Future<void> storeImages(NetCache cache) async {
    for (final url in [_url, _public]) {
      final info = await NetImage.put(
        url,
        FakeNetImage.solidPng(12, 12),
        freshFor: const Duration(hours: 1),
        contentType: 'image/png',
        cache: cache,
      );
      expect(info.storedWithAuthorization, isFalse);
    }
    final loaded = Completer<void>();
    NetImageProvider(_url, headers: _auth, cache: cache)
        .resolve(ImageConfiguration.empty)
        .addListener(
          ImageStreamListener(
            (_, _) {
              if (!loaded.isCompleted) loaded.complete();
            },
            onError: (error, _) {
              if (!loaded.isCompleted) loaded.completeError(error);
            },
          ),
        );
    await loaded.future;
    await cache.flush();
  }

  testWidgets('a sign-out removes the image, lets the mark go, and the next '
      'start keeps the other images', (tester) async {
    await tester.runAsync(() async {
      final (cache, _) = open();
      await storeImages(cache);
      expect(await NetImage.clearAuthorized(cache: cache), 1);
      expect(markFile().existsSync(), isFalse);
      expect(errors, isEmpty);
      await cache.close();
      expect(await foundAfterStart(_url), isFalse);
      expect(await foundAfterStart(_public), isTrue);
    });
  });

  testWidgets('when a close does not wait longer for the removal of the '
      'image: the cache tells it once, the mark stays, and the next start '
      'does not return the image', (tester) async {
    await tester.runAsync(() async {
      final (cache, store) = open();
      await storeImages(cache);
      store.hold = Completer<void>();
      final signingOut = NetImage.clearAuthorized(cache: cache);
      await store.reached.future;
      final watch = Stopwatch()..start();
      await cache.close();
      expect(watch.elapsed, greaterThan(const Duration(seconds: 4)));
      expect(incompleteClears(), hasLength(1));
      expect(incompleteClears().single.incompleteClear, CacheClearScope.all);
      expect(markFile().existsSync(), isTrue);
      store.hold!.complete();
      await signingOut;
      expect(incompleteClears(), hasLength(1));
      expect(markFile().existsSync(), isTrue);
      expect(await foundAfterStart(_url), isFalse);
      // The store was emptied: the public image is downloaded again.
      expect(await foundAfterStart(_public), isFalse);
    });
  });
}

/// Passes everything on to a [DiskStore]; its removals wait for [hold]
/// when it is set, and [reached] completes at the first that does.
final class _HeldRemovals extends CacheStore {
  _HeldRemovals(this.inner);

  final DiskStore inner;
  Completer<void>? hold;
  final reached = Completer<void>();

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
    if (hold case final hold?) {
      if (!reached.isCompleted) reached.complete();
      await hold.future;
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

  @override
  Future<void> beforeClear(CacheClearScope scope) => inner.beforeClear(scope);

  @override
  Future<void> clearsDone() => inner.clearsDone();
}
