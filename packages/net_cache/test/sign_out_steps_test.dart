// Which requests a sign-out ends, when it does not come alone: a layer that
// signs out of its caches in steps (as net_image does), two sign-outs that
// overlap, a sign-out in another tab. A request made before the first call
// ends, and so does one of the user who signs out next. Nothing tells a later
// step from that sign-out: so it ends the authorized requests made since the
// one before too, and leaves the public ones alone.
import 'dart:async';
import 'dart:collection';

import 'package:http/http.dart' as http;
import 'package:net_cache/net_cache.dart';
import 'package:net_cache/testing.dart';
import 'package:test/test.dart';

import 'held_store.dart';
import 'helpers.dart' show settle;
import 'request_before_sign_out.dart' show signOuts;

final _url = Uri.parse('https://example.com/me');

NetCache _cacheOn(CacheStore store) {
  final cache = NetCache(
    store: store,
    client: FakeNetwork(
      fallback: (request) =>
          FakeResponse.ok('of ${request.headers['authorization']}'),
    ),
    logLevel: LogLevel.none,
  );
  addTearDown(cache.close);
  return cache;
}

/// What the sign-outs of net_image do with [caches], [all] or not.
Future<void> _layer(List<NetCache> caches, {required bool all}) async {
  // What it does itself between the steps.
  Future<void> own() async {
    for (var i = 0; i < 60; i++) {
      await null;
    }
  }

  if (all) {
    await [for (final cache in caches) cache.clear()].wait;
    await own();
  }
  final keys = <String>{};
  final asked = [for (final cache in caches) cache.clearAuthorizedKeys()];
  for (final cleared in asked) {
    keys.addAll(await cleared);
  }
  await own();
  for (final cache in caches) {
    await cache.removeWhere(
      (entry) => keys.contains(entry.key),
      forSignOut: true,
    );
  }
}

/// A request of [user] (a public one without) that waits for its headers until
/// [headers] completes: gives what became of it.
Future<String> _ask(NetCache cache, String? user, Future<void> headers) => cache
    .get(
      _url,
      headersBuilder: () async {
        await headers;
        return {'authorization': ?user};
      },
    )
    .then(
      (response) => response.body,
      onError: (Object error) =>
          error is NetCacheCancelledException ? 'cancelled' : '$error',
    );

void main() {
  for (final all in [true, false]) {
    final what = all ? 'everything' : 'the authorized responses';
    for (final slow in [0, 1]) {
      test('a layer that removes $what from two caches, one of them slow '
          '($slow): the public requests made meanwhile get their responses, '
          'whichever step ran, and so do all that are made after it', () async {
        final stores = [HeldStore(), HeldStore()];
        final caches = [for (final store in stores) _cacheOn(store)];
        final headers = Completer<void>();
        for (final cache in caches) {
          // One for the removals to remove.
          await cache.put(
            _url.resolve('/other'),
            [1],
            freshFor: const Duration(minutes: 1),
            authorized: true,
          );
        }
        stores[slow].beforeClearing = settle;
        final removed = stores[slow].removed = Completer<void>();
        List<Future<String>> ask(String user) => [
          for (final cache in caches)
            for (final who in [user, null]) _ask(cache, who, headers.future),
        ];
        final before = ask('a');
        await settle();

        var ended = false;
        final signOut = _layer(caches, all: all);
        unawaited(signOut.then((_) => ended = true));
        final during = ask('b');
        var turns = 0;
        while (!ended) {
          await Future<void>.delayed(Duration.zero);
          if (!ended) during.addAll(ask('b'));
          if (++turns == 20) removed.complete();
          if (turns > 2000) fail('The sign-out does not end.');
        }
        await signOut;
        final after = ask('b');
        headers.complete();
        expect(await before.wait, everyElement('cancelled'));
        final got = await during.wait;
        expect(got.toSet(), {'cancelled', 'of null'});
        expect(
          got.where((body) => body == 'of null'),
          hasLength(got.length ~/ 2),
        );
        expect((await after.wait).toSet(), {'of b', 'of null'});

        // The next user signs out: not one step of the sign-out before.
        final later = Completer<void>();
        final next = [
          for (final cache in caches)
            for (final user in ['b', null]) _ask(cache, user, later.future),
        ];
        await settle();
        await _layer(caches, all: false);
        later.complete();
        expect(await next.wait, everyElement('cancelled'));
      });
    }
  }

  for (final MapEntry(key: how, value: signOut) in {
    ...signOuts,
    'a layer that removes everything': (NetCache cache) =>
        _layer([cache], all: true),
    'a layer': (NetCache cache) => _layer([cache], all: false),
  }.entries) {
    test('a layer and $how, called at once and not waited for: a public '
        'request made after them gets its response, an authorized one that '
        'waits ends, and so does each made before', () async {
      for (final layerFirst in [true, false]) {
        final cache = _cacheOn(MemoryStore(maxBytes: 1 << 20));
        final headers = Completer<void>();
        List<Future<String>> ask(String user) => [
          for (final who in [user, null]) _ask(cache, who, headers.future),
        ];
        final before = ask('a');
        final Future<void> first;
        final Future<void> second;
        if (layerFirst) {
          first = _layer([cache], all: false);
          second = signOut(cache);
        } else {
          first = signOut(cache);
          second = _layer([cache], all: false);
        }
        final after = ask('b');
        await [first, second].wait;
        final last = ask('b');
        headers.complete();
        expect(await before.wait, everyElement('cancelled'));
        expect(await after.wait, ['cancelled', 'of null']);
        expect(await last.wait, ['of b', 'of null']);
      }
    });
  }

  test('a sign-out that never ends does not make a later one a step of an '
      'earlier one', () async {
    final hanging = HeldStore();
    final caches = [
      _cacheOn(hanging),
      _cacheOn(MemoryStore(maxBytes: 1 << 20)),
      _cacheOn(MemoryStore(maxBytes: 1 << 20)),
    ];
    final hangs = Completer<void>();
    hanging.beforeClearing = () => hangs.future;
    final clears = [for (final cache in caches) cache.clear()];
    await clears.skip(1).wait;
    await settle();

    final headers = Completer<void>();
    final waiting = _ask(caches[1], 'b', headers.future);
    await settle();
    // Another sign-out, of one cache and then of the other.
    await caches[2].clear();
    await caches[1].clearAuthorizedKeys();
    headers.complete();
    expect(await waiting, 'cancelled');
    hangs.complete();
    await clears.first;
  });

  test('a sign-out in a zone that holds its microtasks (as that of a widget '
      'test does): a later one is no step of it', () async {
    final cache = _cacheOn(MemoryStore(maxBytes: 1 << 20));
    final held = Queue<void Function()>();
    var returned = false;
    runZoned(
      () => unawaited(cache.clear().then((_) => returned = true)),
      zoneSpecification: ZoneSpecification(
        scheduleMicrotask: (_, _, _, microtask) => held.add(microtask),
      ),
    );
    while (!returned) {
      if (held.isEmpty) {
        await settle();
      } else {
        held.removeFirst()();
      }
    }
    await settle();
    final headers = Completer<void>();
    final waiting = _ask(cache, 'b', headers.future);
    await settle();
    final keys = cache.clearAuthorizedKeys();
    headers.complete();
    expect(await waiting, 'cancelled');
    await keys;
  });

  for (final between in [false, true]) {
    test('a sign-out right after the steps of another one is one of its own'
        '${between ? ', a turn later' : ''}', () async {
      final cache = _cacheOn(MemoryStore(maxBytes: 1 << 20));
      for (final all in [true, false]) {
        await _layer([cache], all: all);
        final headers = Completer<void>();
        final before = _ask(cache, 'b', headers.future);
        if (between) await settle();
        final signOut = _layer([cache], all: false);
        final after = _ask(cache, null, headers.future);
        await signOut;
        final last = _ask(cache, 'c', headers.future);
        headers.complete();
        expect(await before, 'cancelled');
        expect(await after, 'of null');
        expect(await last, 'of c');
      }
    });
  }

  for (final MapEntry(key: how, value: signOut) in {
    ...signOuts,
    'a layer that removes everything': (NetCache cache) =>
        _layer([cache], all: true),
    'a layer': (NetCache cache) => _layer([cache], all: false),
  }.entries) {
    test('$how: a request that writes at the server and waits is sent and gets '
        'its response, also one made while it runs', () async {
      final sent = <String>[];
      final answer = Completer<void>();
      final store = HeldStore()..beforeClearing = settle;
      final cache = NetCache(
        store: store,
        client: FakeNetwork(
          fallback: (request) async {
            sent.add(request.method);
            if (request.method == 'GET') await answer.future;
            return FakeResponse.ok('of ${request.headers['authorization']}');
          },
        ),
        maxConnectionsPerHost: 1,
        logLevel: LogLevel.none,
      );
      addTearDown(cache.close);
      // It has the only connection.
      final first = cache.get(_url);
      await settle();
      const methods = ['PUT', 'DELETE', 'PATCH', 'POST'];
      List<Future<String>> write(String user) => [
        for (final method in methods)
          cache
              .send(http.Request(method, _url)..headers['authorization'] = user)
              .then((response) => response.stream.bytesToString()),
      ];
      final before = write('a');
      await settle();
      var ended = false;
      final call = signOut(cache).then((_) => ended = true);
      final during = <Future<String>>[];
      do {
        during.addAll(write('b'));
        await Future<void>.delayed(Duration.zero);
      } while (!ended);
      await call;
      // And one that another tab tells.
      store.elsewhere.add(CacheClearScope.all);
      store.elsewhere.add(CacheClearScope.authorized);
      await settle();
      expect(sent, ['GET']);
      answer.complete();
      await first;
      expect(await before.wait, everyElement('of a'));
      expect(await during.wait, everyElement('of b'));
      expect(sent, hasLength(1 + before.length + during.length));
    });
  }

  test('the sign-out of the next user, called as soon as the one before has '
      'returned, ends a request made while that one ran', () async {
    for (final all in [true, false]) {
      final store = HeldStore();
      final cache = _cacheOn(store);
      store.beforeClearing = settle;
      final headers = Completer<void>();
      final signOut = all ? cache.clear() : cache.clearAuthorizedKeys();
      final during = _ask(cache, 'b', headers.future);
      await signOut;
      await (all
          ? cache.clearAuthorizedKeys()
          : cache.removeWhere((_) => false, forSignOut: true));
      headers.complete();
      expect(await during, 'cancelled');
    }
  });

  group('a removal alone', () {
    const within = Duration(seconds: 2);
    tearDown(() => NetCache.debugSameSignOutWithin = within);

    for (final (soon, how) in [
      (true, 'soon after a step that nothing went on from'),
      (false, 'some time after one'),
    ]) {
      test('$how ends an authorized request that waits, shares no download '
          'with one, and ${soon ? 'leaves a public one alone' : 'ends a public '
                    'one too'}', () async {
        var user = 'a';
        final answer = Completer<void>();
        final cache = NetCache(
          client: FakeNetwork(
            fallback: (request) async {
              final who = request.headers['authorization'] == null
                  ? null
                  : user;
              if (request.url != _url) await answer.future;
              return FakeResponse.ok('of $who');
            },
          ),
          logLevel: LogLevel.none,
        );
        addTearDown(cache.close);
        // A layer that finds no keys calls nothing after this.
        await cache.clearAuthorizedKeys();
        await settle();
        if (!soon) NetCache.debugSameSignOutWithin = Duration.zero;
        final headers = Completer<void>();
        final waiting = [
          for (final who in [user, null]) _ask(cache, who, headers.future),
        ];
        Future<CachedResponse> get() => cache.get(
          _url.resolve('/slow'),
          headers: {'authorization': 'one for all'},
        );
        final before = get();
        await settle();
        await cache.removeWhere((_) => true, forSignOut: true);
        user = 'b';
        final after = get();
        await settle();
        headers.complete();
        answer.complete();
        expect(await waiting.wait, [
          'cancelled',
          soon ? 'of null' : 'cancelled',
        ]);
        expect((await before).body, 'of a');
        expect((await after).body, 'of b');
      });
    }
  });

  group('a sign-out in another tab', () {
    const within = Duration(seconds: 2);
    tearDown(() => NetCache.debugSameSignOutWithin = within);

    /// Lets the other tab tell a clear of [scope], and the cache remove it.
    Future<void> tell(HeldStore store, CacheClearScope scope) async {
      store.elsewhere.add(scope);
      await settle();
    }

    test('in steps ends the requests in progress, and of those that the app '
        'makes when the cache tells the first one, the authorized', () async {
      expect(NetCache.debugSameSignOutWithin, within);
      final store = HeldStore();
      final cache = _cacheOn(store);
      final headers = Completer<void>();
      final before = [
        for (final user in ['a', null]) _ask(cache, user, headers.future),
      ];
      await settle();
      final after = cache.updates
          .firstWhere((change) => change.type == CacheChangeType.cleared)
          .then(
            (_) => [
              for (final user in ['b', null]) _ask(cache, user, headers.future),
            ].wait,
          );
      await tell(store, CacheClearScope.all);
      await tell(store, CacheClearScope.authorized);
      final last = _ask(cache, 'b', headers.future);
      headers.complete();
      expect(await before.wait, everyElement('cancelled'));
      expect(await after, ['cancelled', 'of null']);
      expect(await last, 'of b');
    });

    test(
      'in steps of which one takes long here: a public request made since '
      'the first one gets its response, and an authorized one ends',
      () async {
        NetCache.debugSameSignOutWithin = const Duration(milliseconds: 100);
        final store = HeldStore();
        final cache = _cacheOn(store);
        // An earlier sign-out here is another one.
        await cache.clear();
        await cache.get(_url);
        await cache.flush();
        final removing = store.removing = Completer<void>();
        await tell(store, CacheClearScope.all);
        final headers = Completer<void>();
        final after = [
          for (final user in ['b', null]) _ask(cache, user, headers.future),
        ];
        await Future<void>.delayed(const Duration(milliseconds: 150));
        final ended = cache.updates.firstWhere(
          (change) => change.type == CacheChangeType.cleared,
        );
        removing.complete();
        await ended;
        store.elsewhere.add(CacheClearScope.authorized);
        await settle();
        headers.complete();
        expect(await after.wait, ['cancelled', 'of null']);
      },
    );

    for (final scope in CacheClearScope.values) {
      test('some time after another one (${scope.name}) ends the requests made '
          'since that one', () async {
        final store = HeldStore();
        final cache = _cacheOn(store);
        await tell(store, CacheClearScope.all);
        final headers = Completer<void>();
        final waiting = [
          for (final user in ['b', null]) _ask(cache, user, headers.future),
        ];
        await settle();
        NetCache.debugSameSignOutWithin = Duration.zero;
        await tell(store, scope);
        headers.complete();
        expect(await waiting.wait, everyElement('cancelled'));
      });
    }

    test('and one in this tab at the same time: a public request made after '
        'the call here gets its response, and an authorized one ends when it '
        'still waits', () async {
      final store = HeldStore();
      final cache = _cacheOn(store);
      // Also a clear here that takes longer.
      for (final wait in [false, true]) {
        NetCache.debugSameSignOutWithin = wait ? Duration.zero : within;
        final cleared = Completer<void>();
        store.beforeClearing = () => wait ? cleared.future : Future.value();
        final headers = Completer<void>();
        final before = _ask(cache, 'a', headers.future);
        await settle();
        final signOut = cache.clear();
        final after = [
          for (final user in ['b', null]) _ask(cache, user, headers.future),
        ];
        if (!wait) await signOut;
        await tell(store, CacheClearScope.all);
        cleared.complete();
        await signOut;
        headers.complete();
        expect(await before, 'cancelled');
        expect(await after.wait, ['cancelled', 'of null']);
      }
    });

    for (final scope in CacheClearScope.values) {
      for (final shared in [false, true]) {
        test('right after one in this tab (${scope.name}, shared: $shared): a '
            'request made once the cache told it shares no download with one '
            'made before', () async {
          final store = HeldStore();
          final answers = [Completer<String>(), Completer<String>()];
          var asked = 0;
          final cache = NetCache(
            store: store,
            client: FakeNetwork(
              fallback: (_) async =>
                  FakeResponse.ok(await answers[asked++].future),
            ),
            isAuthorized: (_) => true,
            shared: shared,
            logLevel: LogLevel.none,
          );
          addTearDown(cache.close);
          await cache.clearAuthorized();
          final before = cache.get(_url);
          await settle();
          expect(asked, 1);
          final told = cache.updates.firstWhere(
            (change) => change.type == CacheChangeType.cleared,
          );
          store.elsewhere.add(scope);
          await told;
          final after = cache.get(_url);
          await settle();
          expect(asked, 2);
          answers.first.complete('of a');
          answers.last.complete('of b');
          expect((await before).body, 'of a');
          expect((await after).body, 'of b');
        });
      }
    }
  });
}
