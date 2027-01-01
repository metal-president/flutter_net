// The steps of a sign-out for a client that adds the credentials, with a cache
// for each user: nothing of the user before is sent, or returned, after them.
library;

import 'package:net_cache/net_cache.dart';
import 'package:test/test.dart';

import 'readme_sign_out.dart';

final _me = Uri.parse('https://example.com/me');

MemoryStore _store(String _, Object _) => MemoryStore(maxBytes: 1 << 20);

void main() {
  testRequestsThatWait('MemoryStore', _store);

  test('several caches, each step with all of them', () async {
    // The first two share a store for each user.
    final shared = <String, MemoryStore>{};
    final apps = [
      for (var i = 0; i < 3; i++)
        CookieApp(
          i < 2
              ? (user, _) => shared[user] ??= MemoryStore(maxBytes: 1 << 20)
              : _store,
          browser: true,
        ),
    ];
    for (final app in apps) {
      expect(await app.ask('GET', _me), 'of A');
      app.ask('GET', _me.replace(path: '/slow')).ignore();
    }
    await pumpEventQueue();
    final waiting = [for (final app in apps) app.ask('PUT', _me)];
    await pumpEventQueue();

    for (final app in apps) {
      app.cookie = null;
    }
    await [for (final app in apps) app.cache.clear()].wait;
    await [for (final app in apps) app.cache.close()].wait;
    shared.clear();
    await [for (final app in apps) app.signedIn('B')].wait;
    for (final app in apps) {
      app.answer.complete();
    }
    expect(await waiting.wait, everyElement(isA<NetCacheCancelledException>()));
    for (final app in apps) {
      expect(await app.ask('GET', _me), 'of B');
    }
    expect(
      [for (final app in apps) ...app.sent].where((s) => s.contains('PUT')),
      isEmpty,
    );
  });

  testAnotherTab('MemoryStore', _store, shared: false);

  testUsersApart('MemoryStore', _store);
}
