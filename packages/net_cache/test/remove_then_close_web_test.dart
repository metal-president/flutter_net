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

  test('what remove removed right before a close is gone when the '
      'database is opened next', () async {
    final name = 'net_cache_close_${DateTime.now().microsecondsSinceEpoch}';
    addTearDown(() => web.window.indexedDB.deleteDatabase(name));
    NetCache open({bool serves = true}) => NetCache(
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
    final cache = open();
    await cache.get(url, headers: {'authorization': 'Bearer A'});
    await cache.flush();
    final removing = cache.remove(url);
    final closing = cache.close();
    expect(await removing, 1);
    await closing;
    final next = open(serves: false);
    addTearDown(next.close);
    final response = await next.get(
      url,
      headers: {'authorization': 'Bearer B'},
      policy: CachePolicy.cacheOnly,
    );
    expect(response.statusCode, 504);
  });
}
