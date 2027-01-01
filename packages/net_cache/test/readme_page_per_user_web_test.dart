// What an earlier version of an app stored, on a page whose cache keeps nothing
// of a user (see also readme_page_per_user_test.dart).
@TestOn('browser')
library;

import 'package:net_cache/net_cache.dart';
import 'package:net_cache/testing.dart';
import 'package:net_cache/web.dart';
import 'package:test/test.dart';

final _me = Uri.parse('https://example.com/me');
var _databases = 0;

void main() {
  /// The user of the cookies of the browser.
  late String cookie;
  late String name;

  final network = FakeNetwork(
    fallback: (_) => FakeResponse.ok(
      'of $cookie',
      headers: {'cache-control': 'max-age=600'},
    ),
  );

  setUp(() {
    cookie = 'A';
    name = 'page_${DateTime.now().microsecondsSinceEpoch}_${_databases++}';
  });

  NetCache open({
    CacheStore? store,
    bool marks = true,
    AuthorizedStorage stores = AuthorizedStorage.none,
    void Function(Object, StackTrace)? onError,
  }) {
    final cache = NetCache(
      client: network,
      store: store,
      isAuthorized: marks ? (_) => true : hasCredentialHeaders,
      storeAuthorizedResponses: stores,
      onError: onError,
      logLevel: LogLevel.none,
    );
    addTearDown(cache.close);
    return cache;
  }

  Future<String> ask(NetCache cache) async => (await cache.get(_me)).body;

  /// The call for the database of the earlier version, each time a page loads.
  /// Returns whether it has worked.
  Future<bool> clearsOld() async {
    var failed = false;
    void onError(Object error, StackTrace _) {
      if (error is NetCacheStoreException && error.incompleteClear != null) {
        failed = true;
      }
    }

    final old = open(
      store: IndexedDbStore(
        name: name,
        onError: onError,
        logLevel: LogLevel.none,
      ),
      onError: onError,
    );
    try {
      await old.clear();
    } catch (_) {
      failed = true;
    }
    await old.close();
    return !failed;
  }

  for (final marks in [false, true]) {
    test('a database with the responses of A${marks ? ', marked' : ''}, and '
        'B', () async {
      final old = open(
        store: IndexedDbStore(name: name),
        marks: marks,
        stores: AuthorizedStorage.store,
      );
      expect(await ask(old), 'of A');
      await old.close();
      cookie = 'B';

      // The setting alone does not remove what is there.
      final same = open(store: IndexedDbStore(name: name));
      expect(await ask(same), 'of A');
      await same.close();

      final page = open();
      expect(await ask(page), 'of B');
      expect(await clearsOld(), isTrue);
      expect(await ask(page), 'of B');
      final left = open(store: IndexedDbStore(name: name));
      expect(await left.count(), 0);
      expect(await ask(left), 'of B');
      expect(await left.count(), 0);
    });
  }

  test('a tab of the earlier version that stays open', () async {
    final old = open(
      store: IndexedDbStore(name: name),
      marks: false,
      stores: AuthorizedStorage.store,
    );
    expect(await ask(old), 'of A');
    expect(await clearsOld(), isTrue);
    expect(await ask(old), 'of A');
    await old.flush();
    cookie = 'B';
    expect(await ask(open()), 'of B');
    // The one for everyone has another name.
    final everyone = open(store: IndexedDbStore(name: '${name}_everyone'));
    expect(await everyone.count(), 0);
  });

  test('a clear of what the earlier version stored that fails', () async {
    addTearDown(() => IndexedDbStore.debugFailOpen = false);
    final old = open(
      store: IndexedDbStore(name: name),
      marks: false,
      stores: AuthorizedStorage.store,
    );
    expect(await ask(old), 'of A');
    await old.close();
    cookie = 'B';

    // The page goes on, and returns nothing of the database.
    IndexedDbStore.debugFailOpen = true;
    await clearsOld();
    final page = open();
    expect(await ask(page), 'of B');
    IndexedDbStore.debugFailOpen = false;
    final left = open(store: IndexedDbStore(name: name));
    expect(await left.count(), 1);
    await left.close();

    // The next one tries again.
    expect(await clearsOld(), isTrue);
    final then = open(store: IndexedDbStore(name: name));
    expect(await then.count(), 0);
  });

  test('a database for each user, for an app that adds the credentials in a '
      'header, and a tab that clears the one of another tab', () async {
    NetCache tab(String user) {
      final cache = NetCache(
        client: FakeNetwork(
          fallback: (request) => FakeResponse.ok(
            'of ${request.headers['authorization']}',
            headers: {'cache-control': 'max-age=600'},
          ),
        ),
        store: IndexedDbStore(name: '${name}_$user'),
        logLevel: LogLevel.none,
      );
      addTearDown(cache.close);
      return cache;
    }

    Future<String> read(NetCache cache, String user, [Uri? url]) async =>
        (await cache.get(url ?? _me, headers: {'authorization': user})).body;

    final a = tab('A');
    expect(await read(a, 'A'), 'of A');
    await a.flush();
    final b = tab('B');
    for (var i = 0; i < 20; i++) {
      final url = _me.replace(path: '/$i');
      final reads = [
        for (var j = 0; j < 4; j++) ...[
          read(a, 'A', url).then((body) => expect(body, 'of A')),
          read(b, 'B', url).then((body) => expect(body, 'of B')),
        ],
      ];
      final other = tab('A');
      await other.clear();
      await other.close();
      await reads.wait;
    }
    expect(await read(a, 'A'), 'of A');
    expect(await read(b, 'B'), 'of B');
  });
}
