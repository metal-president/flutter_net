// A removal that is called and not waited for, right before `close` in
// the same turn: what a `DiskStore` holds when it is opened next.
@TestOn('vm')
library;

import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:net_cache/io.dart';
import 'package:net_cache/net_cache.dart';
import 'package:test/test.dart';

void main() {
  final url = Uri.parse('https://example.com/me');
  late Directory root;

  setUp(() => root = Directory.systemTemp.createTempSync('net_cache_close'));
  tearDown(() {
    try {
      root.deleteSync(recursive: true);
    } on FileSystemException {
      // Left to the system (a file still open on Windows).
    }
  });

  NetCache open({bool serves = true}) {
    final cache = NetCache(
      store: DiskStore(
        Directory('${root.path}${Platform.pathSeparator}cache'),
        maxBytes: 1 << 20,
      ),
      memoryMaxBytes: 0,
      logLevel: LogLevel.none,
      client: MockClient(
        (request) async => serves
            ? http.Response(
                'of ${request.headers['authorization']}',
                200,
                headers: {'cache-control': 'max-age=600'},
              )
            : http.Response('', 500),
      ),
    );
    addTearDown(cache.close);
    return cache;
  }

  /// The status of the stored response when the directory is opened next.
  Future<int> atTheNextStart() async {
    final next = open(serves: false);
    final response = await next.get(
      url,
      headers: {'authorization': 'Bearer B'},
      policy: CachePolicy.cacheOnly,
    );
    await next.close();
    return response.statusCode;
  }

  Future<NetCache> withTheResponseOfA() async {
    final cache = open();
    await cache.get(url, headers: {'authorization': 'Bearer A'});
    await cache.flush();
    return cache;
  }

  for (final target in <Object>[url, '$url']) {
    test('what remove of a ${target is Uri ? 'Uri' : 'String'} removed '
        'right before a close is gone when the store is opened '
        'next', () async {
      final cache = await withTheResponseOfA();
      final removing = cache.remove(target);
      final closing = cache.close();
      expect(await removing, 1);
      await closing;
      expect(await atTheNextStart(), 504);
    });
  }

  test('what a removeWhere removed right before a close is gone when the '
      'store is opened next', () async {
    final cache = await withTheResponseOfA();
    final removing = cache.removeWhere((entry) => true);
    final closing = cache.close();
    expect(await removing, 1);
    await closing;
    expect(await atTheNextStart(), 504);
  });

  test('a sign-out that reads a response and right after, without waiting, '
      'removes and closes: what it removed is gone when the store is opened '
      'next', () async {
    final cache = await withTheResponseOfA();
    // Its body is not stored yet when the call returns.
    final read = await cache.get(
      Uri.parse('https://example.com/api/session'),
      headers: {'authorization': 'Bearer A'},
    );
    expect(read.statusCode, 200);
    final removing = cache.remove(url);
    final closing = cache.close();
    expect(await removing, 1);
    await closing;
    expect(await atTheNextStart(), 504);
  });
}
