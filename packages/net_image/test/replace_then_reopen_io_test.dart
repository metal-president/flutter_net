// Replacing `NetImage.defaultCache` with a cache on the same directory
// closes the cache before without waiting for it; an app that waits for
// that cache's close itself, and then opens its directory again, finds the
// directory free. A cache before that NetImage keeps (the new one uses
// another store) frees its directory once the app closed it itself.
@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:net_cache/io.dart';
import 'package:net_image/net_image.dart';
import 'package:net_image/src/global.dart';

NetCache _cache(CacheStore store) => NetCache(
  store: store,
  logLevel: LogLevel.none,
  client: MockClient(
    (request) async =>
        http.Response('image', 200, headers: {'cache-control': 'max-age=600'}),
  ),
);

void main() {
  tearDown(() async {
    DiskStore.debugBeforeLockRelease = null;
    await NetImageGlobals.reset();
    NetImage.resetConfiguration();
  });

  test('a cache that the app opens on the directory of the default cache it '
      'replaced with a cache on that directory, once it waited for the close '
      'of that cache, uses the directory', () async {
    final root = await Directory.systemTemp.createTemp('net_image_reopen');
    addTearDown(() => root.delete(recursive: true));
    final dir = Directory('${root.path}${Platform.pathSeparator}images');
    DiskStore store() => DiskStore(
      dir,
      maxBytes: 1 << 20,
      fallbackToMemory: false,
      logLevel: LogLevel.none,
    );
    final old = _cache(store());
    NetImage.defaultCache = old;
    await old.get(Uri.parse('https://example.com/me.png'));

    // The close that the setter starts holds the directory until the
    // release below, which comes after the app's own call of close.
    final reached = Completer<void>();
    final gate = Completer<void>();
    DiskStore.debugBeforeLockRelease = () {
      DiskStore.debugBeforeLockRelease = null;
      reached.complete();
      return gate.future;
    };
    final current = _cache(store());
    NetImage.defaultCache = current;
    await reached.future;
    unawaited(pumpEventQueue().then((_) => gate.complete()));
    await old.close();

    // Throws NetCacheStoreLockedException while the directory is held.
    expect(await current.count(), 1);
  });

  test('a default cache that NetImage keeps after it was replaced frees its '
      'directory once the app closed it', () async {
    final root = await Directory.systemTemp.createTemp('net_image_reopen');
    addTearDown(() => root.delete(recursive: true));
    final dir = Directory('${root.path}${Platform.pathSeparator}images');
    DiskStore store() => DiskStore(
      dir,
      maxBytes: 1 << 20,
      fallbackToMemory: false,
      logLevel: LogLevel.none,
    );
    final old = _cache(store());
    NetImage.defaultCache = old;
    await old.get(
      Uri.parse('https://example.com/me.png'),
      headers: {'authorization': 'Bearer A'},
    );
    NetImage.defaultCache = _cache(MemoryStore(maxBytes: 1 << 20));
    expect(old.isClosed, isFalse);
    // As the README says: cleared through NetImage before the app closes
    // it.
    await NetImage.clearAuthorized(cache: old);
    await old.close();

    final reopened = store();
    addTearDown(reopened.close);
    expect(await reopened.entryCount(), 0);
  });
}
