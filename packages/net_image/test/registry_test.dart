import 'dart:async';

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:net_image/net_image.dart';
import 'package:net_image/src/global.dart';
import 'package:net_image/src/registry.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDown(NetImageRegistry.reset);

  test('keys of images no longer in the ImageCache are forgotten', () async {
    for (var i = 0; i < 2000; i++) {
      final key = 'https://example.com/$i.png';
      NetImageRegistry.addVariant(NetImageKey(key));
      NetImageRegistry.markAuthorized(key);
      // The keys are forgotten after the code that recorded one returned
      // (see NetImageRegistry): each load is a run of its own.
      await null;
    }
    expect(NetImageRegistry.trackedKeys, lessThan(1000));
  });

  test('keys of images still shown are kept', () async {
    final imageCache = PaintingBinding.instance.imageCache;
    final key = NetImageKey('https://example.com/live.png');
    final completer = OneFrameImageStreamCompleter(
      Completer<ImageInfo>().future,
    );
    imageCache.putIfAbsent(key, () => completer);
    final listener = ImageStreamListener((_, _) {});
    completer.addListener(listener);
    addTearDown(() => completer.removeListener(listener));
    // Out of the cache, still shown.
    imageCache.clear();
    expect(imageCache.statusForKey(key).live, isTrue);
    NetImageRegistry.addVariant(key);
    for (var i = 0; i < 2000; i++) {
      NetImageRegistry.addVariant(NetImageKey('https://example.com/$i.png'));
      // The keys are forgotten after the code that recorded one returned.
      await null;
    }
    // Keys were forgotten meanwhile, and not this one.
    expect(NetImageRegistry.trackedKeys, lessThan(1000));
    NetImageRegistry.evictVariants(key.cacheKey);
    expect(imageCache.statusForKey(key).live, isFalse);
  });

  test('evict does not create the memory cache', () async {
    NetImageGlobals.diskCache = NetCache(logLevel: LogLevel.none);
    addTearDown(NetImageGlobals.reset);
    await NetImage.evict('https://example.com/a.png');
    await NetImage.clearAll();
    await NetImage.clearAuthorized();
    expect(NetImageGlobals.memoryCacheOrNull, isNull);
  });

  test('a cache of the app\'s own is noted once, and passed over once it '
      'is closed', () async {
    final own = NetCache(logLevel: LogLevel.none);
    NetImageGlobals.cacheFor(own, null);
    NetImageGlobals.cacheFor(own, null);
    expect(
      NetImageGlobals.ownCaches.where((cache) => identical(cache, own)),
      hasLength(1),
    );
    await own.close();
    expect(
      NetImageGlobals.ownCaches.where((cache) => identical(cache, own)),
      isEmpty,
    );
  });

  test('providers with other caches have other keys', () {
    final a = NetCache(logLevel: LogLevel.none);
    final b = NetCache(logLevel: LogLevel.none);
    addTearDown(a.close);
    addTearDown(b.close);
    const configuration = ImageConfiguration.empty;
    const url = 'https://example.com/a.png';
    expect(
      NetImageProvider(url, cache: a).keyFor(configuration),
      isNot(NetImageProvider(url, cache: b).keyFor(configuration)),
    );
    expect(
      NetImageProvider(url, cache: a).keyFor(configuration),
      NetImageProvider(url, cache: a).keyFor(configuration),
    );
  });
}
