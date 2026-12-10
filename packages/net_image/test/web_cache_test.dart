@TestOn('browser')
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:net_cache/web.dart';
import 'package:net_image/net_image.dart';
import 'package:net_image/src/global.dart';

void main() {
  tearDown(() async {
    IndexedDbStore.debugFailOpen = false;
    NetImage.resetConfiguration();
    await NetImageGlobals.reset();
  });

  test('keeps images in memory on the web by default', () async {
    expect(NetImage.defaultCache.store, isNot(isA<IndexedDbStore>()));
    expect(NetImageGlobals.cacheFor(null, null), NetImage.memoryCache);
    expect(await NetImage.isDiskAvailable(), isFalse);
  });

  test('webPersistentCache keeps images in IndexedDB', () async {
    NetImage.configure(webPersistentCache: true);
    final store = NetImage.defaultCache.store;
    expect(store, isA<IndexedDbStore>());
    expect(store.maxBytes, lessThanOrEqualTo(50 * 1024 * 1024));
    expect(NetImageGlobals.cacheFor(null, null), NetImage.defaultCache);
    expect(
      NetImageGlobals.cacheFor(null, NetImageMode.memory),
      NetImage.memoryCache,
    );
    expect(await NetImage.isDiskAvailable(), isTrue);
  });

  test('a store in IndexedDB that cannot open its database is logged as '
      'working in memory', () async {
    IndexedDbStore.debugFailOpen = true;
    final logs = <NetLogRecord>[];
    NetImage.configure(webPersistentCache: true, onLog: logs.add);
    expect(await NetImage.defaultCache.count(), 0);
    expect(
      logs
          .where((log) => log.package == 'net_image')
          .map((log) => (log.level, log.message)),
      [
        (
          LogLevel.warning,
          'The image disk cache is not available; using memory.',
        ),
      ],
    );
    expect(await NetImage.isDiskAvailable(), isFalse);
  });
}
