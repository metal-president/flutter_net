// A removal that is called and not waited for, right before `close` in
// the same turn: what an `IndexedDbStore` holds when it is opened next.
@TestOn('browser')
library;

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:net_cache/net_cache.dart';
import 'package:net_cache/web.dart';
import 'package:test/test.dart';
import 'package:web/web.dart' as web;

void main() {
  final url = Uri.parse('https://example.com/me');
  late String name;

  setUp(() {
    name = 'net_cache_close_${DateTime.now().microsecondsSinceEpoch}';
    addTearDown(() => web.window.indexedDB.deleteDatabase(name));
  });

  NetCache open({bool serves = true}) {
    final cache = NetCache(
      store: IndexedDbStore(name: name),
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

  Future<NetCache> withTheResponseOfA() async {
    final cache = open();
    await cache.get(url, headers: {'authorization': 'Bearer A'});
    await cache.flush();
    return cache;
  }

  /// The status of the stored response when the database is opened next.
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

  test('what remove removed right before a close is gone when the '
      'database is opened next', () async {
    final cache = await withTheResponseOfA();
    final removing = cache.remove(url);
    final closing = cache.close();
    expect(await removing, 1);
    await closing;
    expect(await atTheNextStart(), 504);
  });

  test('what a removeWhere removed right before a close is gone when the '
      'database is opened next', () async {
    final cache = await withTheResponseOfA();
    final removing = cache.removeWhere((entry) => true);
    final closing = cache.close();
    expect(await removing, 1);
    await closing;
    expect(await atTheNextStart(), 504);
  });

  test('a sign-out that reads a response and right after, without waiting, '
      'removes and closes: what it removed is gone when the database is '
      'opened next', () async {
    final cache = await withTheResponseOfA();
    // Its body is not stored yet when the call returns.
    await cache.get(
      Uri.parse('https://example.com/api/session'),
      headers: {'authorization': 'Bearer A'},
    );
    final removing = cache.remove(url);
    final closing = cache.close();
    expect(await removing, 1);
    await closing;
    expect(await atTheNextStart(), 504);
  });
}
