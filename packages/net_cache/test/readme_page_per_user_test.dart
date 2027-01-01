// A page whose cache keeps nothing of a user, whose cookies belong to the
// browser.
library;

import 'dart:async';

import 'package:http/http.dart' as http;
import 'package:net_cache/net_cache.dart';
import 'package:net_cache/testing.dart';
import 'package:test/test.dart';

final _me = Uri.parse('https://example.com/me');

void main() {
  /// The user of the cookies of the browser: another tab can change it.
  String? cookie;

  /// What was sent: the user, the method and the path.
  final sent = <String>[];
  late Completer<void> answer;

  final network = FakeNetwork(
    fallback: (request) async {
      final user = cookie;
      sent.add('$user ${request.method} ${request.url.path}');
      expect(request.headers, isNot(contains('if-none-match')));
      if (request.url.path.startsWith('/slow')) await answer.future;
      return FakeResponse.ok(
        'of $user',
        // Also when the server does not send `no-store`.
        headers: {
          'cache-control': 'max-age=600, stale-while-revalidate=600',
          'etag': '"$user"',
        },
      );
    },
  );

  NetCache load({CacheStore? store}) {
    final cache = NetCache(
      client: network,
      store: store,
      isAuthorized: (_) => true,
      storeAuthorizedResponses: AuthorizedStorage.none,
      logLevel: LogLevel.none,
    );
    addTearDown(cache.close);
    return cache;
  }

  setUp(() {
    cookie = 'A';
    sent.clear();
    answer = Completer();
  });

  Future<String> ask(NetCache cache, [String path = '/me']) async =>
      (await cache.get(_me.replace(path: path))).body;

  test('users who change while the page is open', () async {
    final cache = load();
    for (final user in ['A', 'B', null, 'A']) {
      cookie = user;
      expect(await ask(cache), 'of $user');
      expect(await ask(cache), 'of $user');
      expect(await cache.count(), 0);
      expect(await cache.peek(_me), isNull);
    }
    expect(sent, [
      for (final user in ['A', 'B', null, 'A'])
        for (var i = 0; i < 2; i++) '$user GET /me',
    ]);
  });

  test('a user who changes while requests are in progress', () async {
    final cache = load();
    final before = [for (var i = 0; i < 3; i++) ask(cache, '/slow$i')];
    await pumpEventQueue();
    cookie = 'B';
    answer.complete();
    expect(await before.wait, everyElement('of A'));
    for (var i = 0; i < 3; i++) {
      expect(await ask(cache, '/slow$i'), 'of B');
    }
    expect(await cache.count(), 0);
  });

  test('a page that closes its cache and loads again: nothing that waits goes '
      'out, and nothing is left', () async {
    final cache = load();
    final reads = [for (var i = 0; i < 6; i++) ask(cache, '/slow$i')];
    await pumpEventQueue();
    expect(sent, hasLength(6));
    final writes = [
      for (final method in ['PUT', 'POST', 'DELETE'])
        cache.send(http.Request(method, _me)),
    ];
    final ended = [
      for (final request in [...reads, ...writes])
        expectLater(request, throwsA(isA<NetCacheCancelledException>())),
    ];
    await pumpEventQueue();
    await cache.close();
    await ended.wait;
    cookie = 'B';
    answer.complete();
    final next = load();
    expect(await ask(next), 'of B');
    expect(sent.skip(6), ['B GET /me']);
  });

  test('what an earlier version of the app stored', () async {
    final store = MemoryStore();
    final old = NetCache(client: network, store: store);
    expect(await ask(old), 'of A');
    expect(await old.count(), 1);
    cookie = 'B';
    expect(await ask(old), 'of A');

    final cache = load(store: store);
    await cache.clear();
    expect(await ask(cache), 'of B');
    expect(await cache.count(), 0);
  });

  test('what is the same for everyone, in another cache', () async {
    final cache = load();
    final public = NetCache(client: network, logLevel: LogLevel.none);
    addTearDown(public.close);
    await ask(public, '/logo');
    await ask(public, '/logo');
    await ask(cache);
    await ask(cache);
    expect(sent, ['A GET /logo', 'A GET /me', 'A GET /me']);
  });
}
