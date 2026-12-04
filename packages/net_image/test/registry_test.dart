import 'dart:async';

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:net_image/net_image.dart';
import 'package:net_image/src/global.dart';
import 'package:net_image/src/registry.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDown(NetImageRegistry.reset);

  test('keys of images no longer in the ImageCache are forgotten', () {
    for (var i = 0; i < 2000; i++) {
      final key = 'https://example.com/$i.png';
      NetImageRegistry.addVariant(NetImageKey(key));
      NetImageRegistry.markAuthorized(key);
    }
    expect(NetImageRegistry.trackedKeys, lessThan(1000));
  });

  test('keys of images still shown are kept', () {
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
    }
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
