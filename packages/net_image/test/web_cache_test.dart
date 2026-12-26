@TestOn('browser')
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:net_cache/web.dart';
import 'package:net_image/net_image.dart';
import 'package:net_image/src/global.dart';

final _client = MockClient(
  (request) async => http.Response(
    'of ${request.headers['authorization']}',
    200,
    headers: {'cache-control': 'max-age=600'},
  ),
);

NetCache _over([CacheStore? store]) => NetCache(
  store: store ?? MemoryStore(),
  memoryMaxBytes: 0,
  logLevel: LogLevel.none,
  client: _client,
);

const _url = 'https://example.com/me.png';
const _ofA = {'authorization': 'Bearer A'};

/// Whether [cache] answers a request of user B, from what it stored, with
/// the response of user A.
Future<bool> _servesA(NetCache cache) async {
  final response = await cache.get(
    Uri.parse(_url),
    headers: const {'authorization': 'Bearer B'},
    policy: CachePolicy.cacheOnly,
  );
  return response.statusCode == 200 && response.body == 'of Bearer A';
}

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

  test('a replaced default cache stays open on the web, and each sign-out '
      'clears it again', () async {
    // The default caches on the web keep images through defaultCache with
    // the persistent cache only.
    NetImage.configure(webPersistentCache: true, client: _client);
    final replaced = _over();
    addTearDown(replaced.close);
    NetImage.defaultCache = replaced;
    expect(await NetImage.prefetch(_url, headers: _ofA), isTrue);
    NetImage.defaultCache = _over();
    await NetImage.clearAuthorized();
    expect(replaced.isClosed, isFalse);
    expect(await _servesA(replaced), isFalse);
    // What gets into it again goes at the next sign-out.
    await replaced.get(Uri.parse(_url), headers: _ofA);
    expect(await _servesA(replaced), isTrue);
    await NetImage.clearAuthorized();
    expect(await _servesA(replaced), isFalse);
    expect(NetImageGlobals.replacedCaches, [replaced]);
  });

  test('a cache in IndexedDB that NetImage.memoryCache replaced is kept, '
      'stays open on the web, and each sign-out clears it again', () async {
    NetImage.configure(client: _client);
    final replaced = _over(
      IndexedDbStore(name: 'net_image_test_memory', logLevel: LogLevel.none),
    );
    addTearDown(replaced.close);
    NetImage.memoryCache = replaced;
    expect(
      await NetImage.prefetch(_url, headers: _ofA, mode: NetImageMode.memory),
      isTrue,
    );
    final current = _over();
    addTearDown(current.close);
    NetImage.memoryCache = current;
    expect(NetImageGlobals.replacedCaches, [replaced]);
    await NetImage.clearAuthorized();
    expect(replaced.isClosed, isFalse);
    expect(await _servesA(replaced), isFalse);
    await replaced.get(Uri.parse(_url), headers: _ofA);
    await NetImage.clearAuthorized();
    expect(await _servesA(replaced), isFalse);
    expect(NetImageGlobals.replacedCaches, [replaced]);
  });

  test('a memory cache that NetImage.memoryCache replaced is let go on the '
      'web too: it is not kept for a sign-out', () async {
    NetImage.configure(client: _client);
    final replaced = _over();
    addTearDown(replaced.close);
    NetImage.memoryCache = replaced;
    final current = _over();
    addTearDown(current.close);
    NetImage.memoryCache = current;
    expect(NetImageGlobals.replacedCaches, isEmpty);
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
