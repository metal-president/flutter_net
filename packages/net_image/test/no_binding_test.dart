// A sign-out where no binding of Flutter exists (before `runApp` or
// `WidgetsFlutterBinding.ensureInitialized`, in another isolate): no
// `testWidgets` and no binding in this file.
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:net_cache/io.dart';
import 'package:net_image/net_image.dart';
import 'package:net_image/src/global.dart';

final url = Uri.parse('https://example.com/me.png');

NetCache cacheOfA() => NetCache(
  store: MemoryStore(maxBytes: 1 << 20),
  logLevel: LogLevel.none,
  client: MockClient(
    (request) async => http.Response(
      'of ${request.headers['authorization']}',
      200,
      headers: {'cache-control': 'max-age=600'},
    ),
  ),
);

/// Whether [cache] still has the response of user A.
Future<bool> hasA(NetCache cache) async =>
    (await cache.get(url, policy: CachePolicy.cacheOnly)).statusCode == 200;

void main() {
  late NetCache own;

  setUp(() async {
    own = cacheOfA();
    await own.get(url, headers: {'authorization': 'Bearer A'});
    await own.flush();
    expect(await hasA(own), isTrue);
  });

  tearDown(() async {
    await own.close();
    await NetImageGlobals.reset();
    NetImage.resetConfiguration();
  });

  test('clearAuthorized(cache: ...) removes the responses of authorized '
      'requests, and returns their number', () async {
    expect(await NetImage.clearAuthorized(cache: own), 1);
    expect(await hasA(own), isFalse);
  });

  test('clearAll(cache: ...) empties the cache', () async {
    await NetImage.clearAll(cache: own);
    expect(await hasA(own), isFalse);
    expect(await own.count(), 0);
  });

  test('clearAuthorized(cache: ...) returns too when a provider made a key '
      'there before', () async {
    await NetImageProvider(
      '$url',
      cache: own,
    ).obtainKey(ImageConfiguration.empty);
    expect(await NetImage.clearAuthorized(cache: own), 1);
    expect(await hasA(own), isFalse);
  });

  test('without a cache and without a directory from NetImage.configure, '
      'the default disk cache does not find its directory in a test: it '
      'works in memory, and the calls return', () async {
    NetImage.configure(logLevel: LogLevel.none);
    expect(await NetImage.clearAuthorized(), 0);
    await NetImage.clearAll();
    expect(await NetImage.isDiskAvailable(), isFalse);
  });

  test('without a cache, with a directory from NetImage.configure: '
      'clearAuthorized() removes what an earlier run stored there', () async {
    final root = Directory.systemTemp.createTempSync('net_image_no_binding');
    addTearDown(() => root.deleteSync(recursive: true));
    final path = '${root.path}${Platform.pathSeparator}images';
    NetCache onDisk() => NetCache(
      store: DiskStore(Directory(path), maxBytes: 1 << 20),
      logLevel: LogLevel.none,
      client: MockClient(
        (request) async => http.Response(
          'of ${request.headers['authorization']}',
          200,
          headers: {'cache-control': 'max-age=600'},
        ),
      ),
    );
    // The earlier run.
    final earlier = onDisk();
    await earlier.get(url, headers: {'authorization': 'Bearer A'});
    await earlier.flush();
    await earlier.close();
    // This run.
    NetImage.configure(cacheDirectory: path, logLevel: LogLevel.none);
    expect(await NetImage.clearAuthorized(), 1);
    expect(await NetImage.isDiskAvailable(), isTrue);
    await NetImageGlobals.reset();
    // The next run.
    final next = onDisk();
    addTearDown(next.close);
    expect(await hasA(next), isFalse);
  });
}
