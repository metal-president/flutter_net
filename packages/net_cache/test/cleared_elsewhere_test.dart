// A clear that another store of the same storage made (another tab of a
// site, with an IndexedDbStore): the store tells it on
// CacheStore.clearedElsewhere, and the cache removes what it keeps of
// that scope as at a sign-out of its own, without telling the store a
// removal again.
import 'dart:async';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:net_cache/net_cache.dart';
import 'package:net_cache/src/memory_front.dart';
import 'package:net_cache/src/store.dart' show SignOutTellingStore;
import 'package:net_cache/testing.dart';
import 'package:test/test.dart';

const _a = {'authorization': 'Bearer A'};
final _mine = Uri.parse('https://example.com/me');
final _open = Uri.parse('https://example.com/news');

/// A store in memory that another store shares: [elsewhere] tells the
/// clears of the other one.
final class _Shared extends CacheStore {
  final inner = MemoryStore(maxBytes: 1 << 20);

  // Closed by the tear-down of each test.
  // ignore: close_sinks
  final elsewhere = StreamController<CacheClearScope>.broadcast();
  final events = <String>[];

  /// While set, removals wait for it.
  Completer<void>? holdRemovals;

  /// Whether removals throw.
  var refuseRemovals = false;

  /// Whether listing throws.
  var refuseListing = false;

  /// Whether emptying it throws.
  var refuseClear = false;

  @override
  Future<List<String>> findIds(bool Function(EntrySummary entry) test) {
    if (refuseListing) throw StateError('refused');
    return inner.findIds(test);
  }

  @override
  Stream<CacheClearScope> get clearedElsewhere => elsewhere.stream;

  @override
  int get maxBytes => inner.maxBytes;
  @override
  int? get maxEntries => inner.maxEntries;
  @override
  Duration? get maxUnusedAge => inner.maxUnusedAge;
  @override
  Future<List<CacheEntry>> variants(String key) => inner.variants(key);
  @override
  Future<CacheEntry?> get(String id) => inner.get(id);
  @override
  Future<List<CacheEntry>> entries() => inner.entries();
  @override
  Future<StoredResponse?> openRead(CacheEntry entry) => inner.openRead(entry);
  @override
  Future<CacheWriter> openWrite(CacheEntry entry) => inner.openWrite(entry);
  @override
  Future<void> update(CacheEntry entry) => inner.update(entry);
  @override
  Future<void> touch(String id, DateTime time) => inner.touch(id, time);
  @override
  Future<void> remove(String id) async {
    events.add('remove');
    await holdRemovals?.future;
    if (refuseRemovals) throw StateError('refused');
    await inner.remove(id);
  }

  @override
  Future<void> clear() async {
    events.add('clear');
    if (refuseClear) throw StateError('refused');
    await inner.clear();
  }

  @override
  Future<void> beforeClear(CacheClearScope scope) async {
    events.add('beforeClear ${scope.name}');
  }

  @override
  Future<void> clearsDone() async {
    events.add('clearsDone');
  }

  @override
  Future<int> totalBytes() => inner.totalBytes();
  @override
  Future<void> flush() async {
    events.add('flush');
    await inner.flush();
  }

  @override
  Future<void> close() => inner.close();
}

/// One that can tell the other store of a sign-out alone.
final class _Telling extends _Shared implements SignOutTellingStore {
  /// Whether it throws.
  var refuse = false;

  @override
  Future<void> tellSignOut() async {
    events.add('tellSignOut');
    if (refuse) throw StateError('refused');
  }
}

void main() {
  late _Shared store;
  late FakeNetwork network;
  late List<Object> errors;
  late List<CacheChange> changes;

  setUp(() {
    store = _Shared();
    addTearDown(() => store.elsewhere.close());
    errors = [];
    changes = [];
    network = FakeNetwork(
      fallback: (request) => FakeResponse(
        200,
        body: 'of ${request.headers['authorization'] ?? 'anyone'}',
        headers: {'cache-control': 'max-age=600'},
      ),
    );
  });

  NetCache open({
    int memoryMaxBytes = 0,
    AuthorizedStorage storage = AuthorizedStorage.store,
    bool shared = false,
  }) {
    final cache = NetCache(
      store: store,
      client: network,
      memoryMaxBytes: memoryMaxBytes,
      storeAuthorizedResponses: storage,
      shared: shared,
      retry: RetryOptions.none,
      logLevel: LogLevel.none,
      onError: (error, _) => errors.add(error),
    );
    cache.updates.listen(changes.add);
    addTearDown(() async {
      store.holdRemovals?.complete();
      await cache.close();
    });
    return cache;
  }

  Future<String?> stored(NetCache cache, Uri url) async {
    final response = await cache.get(url, policy: CachePolicy.cacheOnly);
    return response.statusCode == 200 ? response.body : null;
  }

  /// Stores a response of user A and one without credentials.
  Future<void> storeBoth(NetCache cache) async {
    expect((await cache.get(_mine, headers: _a)).body, 'of Bearer A');
    expect((await cache.get(_open)).body, 'of anyone');
    await cache.flush();
    // Read once more: from the memory layer, when there is one.
    expect(await stored(cache, _mine), 'of Bearer A');
    changes.clear();
    store.events.clear();
  }

  /// Lets the cache handle what the store told.
  Future<void> settle() => pumpEventQueue();

  for (final memory in [0, 1 << 20]) {
    final layer = memory == 0 ? 'without' : 'with';

    test('$layer a memory layer: a clear of the responses of authorized '
        'requests elsewhere removes those that the store still lists, '
        'keeps the others, and tells the updates of the cache, without '
        'telling the store a removal of its own', () async {
      final cache = open(memoryMaxBytes: memory);
      await storeBoth(cache);
      store.elsewhere.add(CacheClearScope.authorized);
      await settle();
      expect(changes.map((c) => (c.type, c.scope)), [
        (CacheChangeType.cleared, CacheClearScope.authorized),
      ]);
      expect(store.events, ['remove']);
      expect(await stored(cache, _mine), isNull);
      expect(await stored(cache, _open), 'of anyone');
      expect(errors, isEmpty);
    });

    test('$layer a memory layer: a clear of everything elsewhere removes '
        'what the store still lists, and does not clear the store '
        'again', () async {
      final cache = open(memoryMaxBytes: memory);
      await storeBoth(cache);
      store.elsewhere.add(CacheClearScope.all);
      await settle();
      expect(changes.map((c) => (c.type, c.scope)), [
        (CacheChangeType.cleared, CacheClearScope.all),
      ]);
      expect(store.events, ['remove', 'remove']);
      expect(await stored(cache, _mine), isNull);
      expect(await stored(cache, _open), isNull);
      expect(errors, isEmpty);
    });
  }

  test('a response of an authorized request that the cache keeps only in '
      'memory is removed', () async {
    final cache = open(storage: AuthorizedStorage.memoryOnly);
    await storeBoth(cache);
    expect(await store.inner.entryCount(), 1, reason: 'the other one');
    store.elsewhere.add(CacheClearScope.authorized);
    await settle();
    expect(await stored(cache, _mine), isNull);
    expect(await stored(cache, _open), 'of anyone');
    expect(changes.map((c) => c.scope), [CacheClearScope.authorized]);
  });

  test('a download of an authorized request that is in progress when the '
      'clear comes is not stored', () async {
    final cache = open();
    final body = StreamController<List<int>>();
    network.on(_mine, (_) {
      return FakeResponse(
        200,
        body: body.stream,
        headers: {'cache-control': 'max-age=600'},
      );
    });
    final response = await cache.send(
      http.Request('GET', _mine)..headers.addAll(_a),
    );
    store.elsewhere.add(CacheClearScope.authorized);
    await settle();
    body.add('of Bearer A'.codeUnits);
    unawaited(body.close());
    expect(await response.stream.bytesToString(), 'of Bearer A');
    await cache.flush();
    expect(await store.inner.entryCount(), 0);
    expect(await stored(cache, _mine), isNull);
  });

  test('a request that starts while the cache removes waits for the '
      'removal', () async {
    final cache = open();
    await storeBoth(cache);
    store.holdRemovals = Completer<void>();
    store.elsewhere.add(CacheClearScope.authorized);
    await settle();
    final sent = network.requests.length;
    var answered = false;
    final asked = cache
        .get(_mine, policy: CachePolicy.cacheOnly)
        .whenComplete(() => answered = true);
    await settle();
    expect(answered, isFalse);
    expect(network.requests, hasLength(sent));
    store.holdRemovals!.complete();
    store.holdRemovals = null;
    expect((await asked).statusCode, isNot(200));
  });

  test('a shared cache leaves its responses at a clear of the responses of '
      'authorized requests elsewhere, as at its own clearAuthorized, and '
      'removes them at a clear of everything', () async {
    final cache = open(shared: true);
    expect((await cache.get(_open)).body, 'of anyone');
    await cache.flush();
    store.events.clear();
    changes.clear();
    store.elsewhere.add(CacheClearScope.authorized);
    await settle();
    // What keeps something of its own, such as decoded images, hears of it.
    expect(changes.map((c) => (c.key, c.type, c.scope)), [
      (null, CacheChangeType.cleared, CacheClearScope.authorized),
    ]);
    changes.clear();
    expect(store.events, isEmpty);
    expect(await stored(cache, _open), 'of anyone');
    expect(await cache.clearAuthorized(), 0);
    expect(changes.map((c) => (c.key, c.type, c.scope)), [
      (null, CacheChangeType.cleared, CacheClearScope.authorized),
    ]);
    changes.clear();
    store.elsewhere.add(CacheClearScope.all);
    await settle();
    expect(await stored(cache, _open), isNull);
    expect(changes.map((c) => c.scope), [CacheClearScope.all]);
  });

  test('a removal that fails goes to onError, as at a sign-out of its '
      'own', () async {
    final cache = open();
    await storeBoth(cache);
    store.refuseRemovals = true;
    store.elsewhere.add(CacheClearScope.authorized);
    await settle();
    expect(errors, [
      isA<NetCacheStoreException>().having(
        (e) => e.incompleteClear,
        'incompleteClear',
        CacheClearScope.authorized,
      ),
    ]);
    // Not returned all the same.
    expect(await stored(cache, _mine), isNull);
    store.refuseRemovals = false;
  });

  test('a clear of everything elsewhere whose listing fails goes to '
      'onError as a removal that is not complete, and the cache still tells '
      'its clear', () async {
    final cache = open();
    await storeBoth(cache);
    store.refuseListing = true;
    store.elsewhere.add(CacheClearScope.all);
    await settle();
    expect(errors, isNotEmpty);
    expect(
      errors,
      everyElement(
        isA<NetCacheStoreException>().having(
          (e) => e.incompleteClear,
          'incompleteClear',
          isNotNull,
        ),
      ),
    );
    expect(
      errors.whereType<NetCacheStoreException>().map((e) => e.incompleteClear),
      contains(CacheClearScope.all),
    );
    expect(changes.map((c) => c.scope), [CacheClearScope.all]);
    // Not returned all the same, nor what was stored without
    // credentials, in this tab.
    expect(await stored(cache, _mine), isNull);
    expect(await stored(cache, _open), isNull);
    store.refuseListing = false;
  });

  test('a clear of everything elsewhere whose removals fail: what was '
      'stored before is not returned in this tab, and goes at the next '
      'flush; what is stored after is returned', () async {
    final cache = open();
    await storeBoth(cache);
    store.refuseRemovals = true;
    store.elsewhere.add(CacheClearScope.all);
    await settle();
    store.refuseRemovals = false;
    expect(
      errors.whereType<NetCacheStoreException>().map((e) => e.incompleteClear),
      contains(CacheClearScope.all),
    );
    expect(await stored(cache, _open), isNull);
    expect(await stored(cache, _mine), isNull);
    await cache.flush();
    expect(await store.inner.findIds((_) => true), isEmpty);
    expect((await cache.get(_open)).body, 'of anyone');
    expect(await stored(cache, _open), 'of anyone');
  });

  test('a put in progress at a clear of everything elsewhere that could '
      'not remove all stores its entry, as at a clear: while the cache '
      'keeps that removal, and once it ended', () async {
    final cache = open();
    await storeBoth(cache);
    final up = [
      Uri.parse('https://example.com/up'),
      Uri.parse('https://example.com/up-2'),
    ];
    final bodies = [
      StreamController<List<int>>(),
      StreamController<List<int>>(),
    ];
    final putting = [
      for (var i = 0; i < 2; i++)
        cache.putStream(
          up[i],
          bodies[i].stream,
          freshFor: const Duration(hours: 1),
        ),
    ];
    await pumpEventQueue();
    store.refuseRemovals = true;
    store.elsewhere.add(CacheClearScope.all);
    await settle();
    store.refuseRemovals = false;
    // While the cache keeps the removal: stored (and removed with the rest
    // at the next flush, as what the cache listed before).
    bodies[0].add([1, 2, 3]);
    await bodies[0].close();
    final first = await putting[0];
    expect(first.isStored, isTrue);
    expect(first.notStoredReason, isNull);
    await cache.flush();
    // Once it ended (and the cache keeps nothing of it for puts).
    expect(cache.debugTestsForPuts, 0);
    bodies[1].add([1, 2, 3]);
    await bodies[1].close();
    final second = await putting[1];
    expect(second.isStored, isTrue);
    expect(second.notStoredReason, isNull);
    final response = await cache.get(up[1], policy: CachePolicy.cacheOnly);
    expect(response.statusCode, 200);
    expect(response.bodyBytes, [1, 2, 3]);
  });

  test('what a clear of everything elsewhere could not remove is told as '
      'such when a flush and close try again: no mark of it was '
      'written', () async {
    final cache = open();
    await storeBoth(cache);
    store.refuseRemovals = true;
    store.elsewhere.add(CacheClearScope.all);
    await settle();
    errors.clear();
    await cache.flush();
    await cache.close();
    store.refuseRemovals = false;
    final again = [
      for (final error in errors.whereType<NetCacheStoreException>())
        if (error.message.startsWith('Removing again')) error.message,
    ];
    expect(again, hasLength(2));
    for (final message in again) {
      expect(
        message,
        contains('what the removal after a clear in another tab could not'),
      );
      expect(message, isNot(contains('forSignOut) could not')));
    }
    expect(again.first, contains('tried again at the next flush'));
    expect(
      again.last,
      allOf(
        contains(
          'before the cache closed, and no mark of the removal was '
          'written',
        ),
        contains('may return them when it is opened next'),
      ),
    );
  });

  test('a closed cache does nothing with it, and no longer listens', () async {
    final cache = open();
    await storeBoth(cache);
    expect(store.elsewhere.hasListener, isTrue);
    await cache.close();
    expect(store.elsewhere.hasListener, isFalse);
    store.events.clear();
    changes.clear();
    store.elsewhere.add(CacheClearScope.all);
    await settle();
    expect(changes, isEmpty);
    expect(store.events, isEmpty);
    expect(errors, isEmpty);
  });

  for (final memory in [0, 1 << 20]) {
    final layer = memory == 0 ? 'without' : 'with';

    test('$layer a memory layer: a sign-out of a shared cache only tells the '
        'other stores, once', () async {
      store = _Telling();
      final cache = open(memoryMaxBytes: memory, shared: true);
      expect((await cache.get(_open)).body, 'of anyone');
      await cache.flush();
      store.events.clear();
      expect(await cache.clearAuthorized(), 0);
      expect(store.events, ['tellSignOut']);
      expect(await stored(cache, _open), 'of anyone');
      expect(errors, isEmpty);
    });

    test('$layer a memory layer: one that is not shared tells them as it '
        'prepares its removal', () async {
      store = _Telling();
      final cache = open(memoryMaxBytes: memory);
      await storeBoth(cache);
      expect(await cache.clearAuthorized(), 1);
      expect(store.events, contains('beforeClear authorized'));
      expect(store.events, isNot(contains('tellSignOut')));
      expect(errors, isEmpty);
    });
  }

  for (final shared in [true, false]) {
    for (final (memory, storage) in [
      (0, AuthorizedStorage.store),
      (1 << 20, AuthorizedStorage.store),
      (0, AuthorizedStorage.memoryOnly),
      (1 << 20, AuthorizedStorage.memoryOnly),
    ]) {
      test('a cache that is told of a sign-out tells nobody again (shared: '
          '$shared, $storage, $memory bytes in memory)', () async {
        store = _Telling();
        final cache = open(
          memoryMaxBytes: memory,
          storage: storage,
          shared: shared,
        );
        await cache.get(_mine, headers: _a);
        await cache.get(_open);
        await cache.flush();
        store.events.clear();
        store.elsewhere.add(CacheClearScope.authorized);
        await settle();
        expect(cache.signOuts, 1);
        expect(store.events, everyElement('remove'));
        expect(await stored(cache, _mine), isNull);
        expect(await stored(cache, _open), 'of anyone');
        expect(errors, isEmpty);
      });

      test('a sign-out reaches the store under every layer (shared: '
          '$shared, $storage, $memory bytes in memory)', () async {
        store = _Telling();
        final cache = open(
          memoryMaxBytes: memory,
          storage: storage,
          shared: shared,
        );
        await cache.get(_open);
        await cache.flush();
        store.events.clear();
        await cache.clearAuthorized();
        expect(
          store.events.where(
            (e) => e == 'tellSignOut' || e.startsWith('beforeClear'),
          ),
          [if (shared) 'tellSignOut' else 'beforeClear authorized'],
        );
      });
    }
  }

  group('the updates of a shared cache receive one change for a sign-out', () {
    const authorized = CacheClearScope.authorized;
    const all = CacheClearScope.all;

    List<CacheClearScope?> cleared() => [
      for (final change in changes)
        if (change.type == CacheChangeType.cleared) change.scope,
    ];

    /// As a layer that keeps data of its own by key signs out.
    Future<void> steps(NetCache cache, {required bool all}) async {
      try {
        if (all) await cache.clear();
      } on Object {
        // The test looks at what was told.
      }
      final keys = await cache.clearAuthorizedKeys();
      await cache.removeWhere(
        (entry) => keys.contains(entry.key),
        forSignOut: true,
      );
    }

    for (final (how, signOut, scopes, told) in [
      ('clearAuthorized', (NetCache c) => c.clearAuthorized(), [authorized], 1),
      (
        'clearAuthorizedKeys',
        (NetCache c) => c.clearAuthorizedKeys(),
        [authorized],
        1,
      ),
      ('clear', (NetCache c) => c.clear(), [all], 0),
      ('steps', (NetCache c) => steps(c, all: false), [authorized], 1),
      ('steps after a clear', (NetCache c) => steps(c, all: true), [all], 0),
      (
        'two calls at once',
        (NetCache c) => [c.clearAuthorized(), c.clearAuthorized()].wait,
        [authorized, authorized],
        2,
      ),
      (
        'one call after another',
        (NetCache c) => c.clear().then((_) => c.clearAuthorized()),
        [all, authorized],
        1,
      ),
    ]) {
      test('here: $how', () async {
        store = _Telling();
        final cache = open(shared: true);
        await cache.get(_open);
        await cache.flush();
        changes.clear();
        store.events.clear();
        await signOut(cache);
        await settle();
        expect(cleared(), scopes);
        // The other stores: the clear of a store tells them itself.
        expect(store.events.where((e) => e == 'tellSignOut'), hasLength(told));
      });
    }

    for (final (how, signOut) in [
      ('clear', (NetCache c) => c.clear().catchError((Object _) {})),
      ('steps', (NetCache c) => steps(c, all: true)),
    ]) {
      test('here: $how, when the store cannot be emptied', () async {
        store = _Telling()..refuseClear = true;
        final cache = open(shared: true);
        await signOut(cache);
        await settle();
        expect(cleared(), [authorized]);
        expect(errors, [isA<NetCacheStoreException>()]);
      });
    }

    for (final (told, scopes) in [
      ([authorized], [authorized]),
      ([all], [all]),
      // The steps of one sign-out elsewhere.
      ([all, authorized], [all]),
      // And the next one.
      ([all, authorized, authorized], [all, authorized]),
      ([authorized, authorized], [authorized, authorized]),
      ([all, all], [all, all]),
    ]) {
      test(
        'elsewhere: ${told.map((scope) => scope.name).join(', ')}',
        () async {
          final cache = open(shared: true);
          await cache.get(_open);
          await cache.flush();
          changes.clear();
          for (final scope in told) {
            store.elsewhere.add(scope);
            await settle();
          }
          expect(cleared(), scopes);
        },
      );
    }

    test('elsewhere: a step that comes while the clear before it still '
        'removes', () async {
      final cache = open(shared: true);
      await cache.get(_open);
      await cache.flush();
      changes.clear();
      final removing = store.holdRemovals = Completer<void>();
      store.elsewhere
        ..add(all)
        ..add(authorized);
      await settle();
      expect(cleared(), isEmpty);
      store.holdRemovals = null;
      removing.complete();
      await settle();
      expect(cleared(), [all]);
    });

    test('elsewhere: some time after a clear, it is another one', () async {
      final within = NetCache.debugSameSignOutWithin;
      addTearDown(() => NetCache.debugSameSignOutWithin = within);
      NetCache.debugSameSignOutWithin = Duration.zero;
      open(shared: true);
      store.elsewhere.add(all);
      await settle();
      store.elsewhere.add(authorized);
      await settle();
      expect(cleared(), [all, authorized]);
    });

    test(
      'elsewhere: after a clear and a sign-out here, it is another one',
      () async {
        final cache = open(shared: true);
        store.elsewhere.add(all);
        await settle();
        await cache.clearAuthorized();
        store.elsewhere.add(authorized);
        await settle();
        expect(cleared(), [all, authorized, authorized]);
      },
    );
  });

  test('a sign-out of a shared cache whose store cannot tell a sign-out '
      'alone (one of the app\'s own) asks nothing of the store', () async {
    for (final memory in [0, 1 << 20]) {
      store = _Shared();
      final cache = open(memoryMaxBytes: memory, shared: true);
      await cache.get(_open);
      await cache.flush();
      store.events.clear();
      expect(await cache.clearAuthorized(), 0);
      expect(await cache.clearAuthorizedKeys(), isEmpty);
      expect(cache.signOuts, 2);
      expect(store.events, isEmpty);
      expect(await stored(cache, _open), 'of anyone');
      expect(errors, isEmpty);
    }
  });

  test('a sign-out of a shared cache that the store cannot tell is one all the '
      'same, and the error goes to onError', () async {
    store = _Telling()..refuse = true;
    final cache = open(shared: true);
    expect(await cache.clearAuthorized(), 0);
    expect(cache.signOuts, 1);
    expect(errors, [isA<NetCacheStoreException>()]);
  });

  group('MemoryFrontStore', () {
    CacheEntry entryOf(String id, {required bool authorized}) => CacheEntry(
      id: id,
      key: 'https://example.com/$id',
      url: Uri.parse('https://example.com/$id'),
      statusCode: 200,
      headers: const {},
      requestTime: DateTime.utc(2026),
      responseTime: DateTime.utc(2026),
      storedAt: DateTime.utc(2026),
      lastAccessedAt: DateTime.utc(2026),
      size: 4,
      authorized: authorized,
    );

    Future<void> write(CacheStore front, CacheEntry entry) async {
      final writer = await front.openWrite(entry);
      writer.add(Uint8List.fromList([1, 2, 3, 4]));
      await writer.commit(entry);
    }

    test('passes the clears on, and forgets the bodies of their scope that '
        'it keeps', () async {
      final front = MemoryFrontStore(store, memoryMaxBytes: 1 << 20);
      final told = <CacheClearScope>[];
      final listening = front.clearedElsewhere.listen(told.add);
      addTearDown(listening.cancel);
      await write(front, entryOf('a', authorized: true));
      await write(front, entryOf('b', authorized: false));
      expect(front.memoryBytes, 8);
      store.elsewhere.add(CacheClearScope.authorized);
      await settle();
      expect(told, [CacheClearScope.authorized]);
      expect(front.memoryBytes, 4);
      store.elsewhere.add(CacheClearScope.all);
      await settle();
      expect(told, [CacheClearScope.authorized, CacheClearScope.all]);
      expect(front.memoryBytes, 0);
    });
  });

  test('a store tells no clear elsewhere by default', () async {
    expect(await MemoryStore().clearedElsewhere.isEmpty, isTrue);
  });
}
