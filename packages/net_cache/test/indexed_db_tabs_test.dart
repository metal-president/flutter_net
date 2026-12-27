// A sign-out or a clear with an IndexedDbStore while other tabs of the
// site use the same database: the store reads the index again before a
// sign-out, so that it removes what the other tabs stored too, and tells
// the other tabs (a BroadcastChannel), whose caches then remove what
// they keep themselves. Two stores of the same database in one page
// stand for two tabs: a BroadcastChannel delivers between two objects of
// one page as between pages.
@TestOn('browser')
library;

import 'dart:async';
import 'dart:js_interop';

import 'package:net_cache/net_cache.dart';
import 'package:net_cache/testing.dart';
import 'package:net_cache/web.dart';
import 'package:test/test.dart';
import 'package:web/web.dart' as web;

const _a = {'authorization': 'Bearer A'};
final _mine = Uri.parse('https://example.com/me');
final _other = Uri.parse('https://example.com/me/other');
final _open = Uri.parse('https://example.com/news');

var _counter = 0;

void main() {
  late String name;
  final created = <String>[];

  setUp(() {
    name =
        'net_cache_tabs_${DateTime.now().microsecondsSinceEpoch}_'
        '${_counter++}';
    created.add(name);
  });

  tearDown(() async {
    IndexedDbStore.debugFailOpen = false;
    IndexedDbStore.debugBeforeReconcile = null;
    for (final n in created) {
      await _deleteDatabase(n);
    }
    created.clear();
  });

  IndexedDbStore store() =>
      IndexedDbStore(name: name, maxBytes: 1 << 20, flushDelay: Duration.zero);

  /// What a store that opens the database now holds: the keys of its
  /// entries, and whether each is of an authorized request.
  Future<Map<String, bool>> database() async {
    final fresh = store();
    try {
      return {
        for (final entry in await fresh.entries()) entry.key: entry.authorized,
      };
    } finally {
      await fresh.close();
    }
  }

  group('a sign-out reads the index again', () {
    test('and removes what a tab that has closed since stored', () async {
      final signing = _Tab(store);
      expect(await signing.cache.count(), 0);
      final closed = _Tab(store);
      await closed.storeOfA(_mine);
      await closed.storeOpen();
      await closed.cache.close();
      expect(await signing.cache.clearAuthorized(), 1);
      expect(await signing.kept(_mine, headers: _a), isNull);
      expect(await database(), {_open.toString(): false});
      // What the other tab stored without credentials is known now.
      expect(await signing.kept(_open), 'of anyone');
      expect(signing.errors, isEmpty);
    });

    test('and removes an entry that a tab that has closed since stored '
        'again for an authorized request', () async {
      final signing = _Tab(store);
      await signing.cache.get(_mine);
      await signing.cache.flush();
      final closed = _Tab(store);
      await closed.cache.get(_mine, headers: _a, policy: CachePolicy.reload);
      await closed.cache.flush();
      await closed.cache.close();
      expect(await signing.cache.clearAuthorized(), 1);
      expect(await database(), isEmpty);
      expect(signing.errors, isEmpty);
    });

    test(
      'and does not count what a tab that has closed since removed',
      () async {
        final signing = _Tab(store);
        await signing.storeOfA(_mine);
        final closed = _Tab(store);
        expect(await closed.cache.count(), 1);
        await closed.cache.remove(_mine);
        await closed.cache.flush();
        await closed.cache.close();
        expect(await signing.cache.clearAuthorized(), 0);
        expect(signing.errors, isEmpty);
      },
    );

    test('and keeps what the store itself changed meanwhile', () async {
      final s = store();
      addTearDown(s.close);
      final cache = _Tab(store, over: s);
      await cache.storeOpen();
      await cache.cache.get(_other);
      await cache.cache.flush();
      final [removed, kept] = [
        for (final url in [_other, _open])
          (await s.entries()).singleWhere((e) => e.key == url.toString()),
      ];
      final time = DateTime.utc(2026);
      final added = CacheEntry(
        id: 'f' * 64,
        key: _mine.toString(),
        url: _mine,
        statusCode: 200,
        headers: const {'cache-control': 'max-age=600'},
        requestTime: time,
        responseTime: time,
        storedAt: time,
        lastAccessedAt: time,
        size: 1,
      );
      IndexedDbStore.debugBeforeReconcile = () async {
        IndexedDbStore.debugBeforeReconcile = null;
        // After the index was read: a new entry, and a removed one.
        final writer = await s.openWrite(added);
        writer.add([1]);
        await writer.commit(added);
        await s.remove(removed.id);
      };
      await s.beforeClear(CacheClearScope.authorized);
      expect(IndexedDbStore.debugBeforeReconcile, isNull);
      expect(
        {for (final entry in await s.entries()) entry.id},
        {kept.id, added.id},
      );
      expect(await s.entryCount(), 2);
      expect(await database(), {
        _open.toString(): false,
        _mine.toString(): false,
      });
    });

    test('and keeps an entry that the store itself stored again '
        'meanwhile', () async {
      final s = store();
      addTearDown(s.close);
      final tab = _Tab(store, over: s);
      await tab.storeOpen();
      final before = (await s.entries()).single;
      final again = before.copyWith(
        storedAt: before.storedAt.add(const Duration(minutes: 1)),
        size: 3,
      );
      IndexedDbStore.debugBeforeReconcile = () async {
        IndexedDbStore.debugBeforeReconcile = null;
        final writer = await s.openWrite(again);
        writer.add([1, 2, 3]);
        await writer.commit(again);
      };
      await s.beforeClear(CacheClearScope.authorized);
      expect(IndexedDbStore.debugBeforeReconcile, isNull);
      final now = (await s.entries()).single;
      expect(now.storedAt, again.storedAt);
      expect(now.size, 3);
      expect(await s.totalBytes(), 3);
    });

    test(
      'and leaves the index empty when the store was cleared meanwhile',
      () async {
        final s = store();
        addTearDown(s.close);
        final tab = _Tab(store, over: s);
        await tab.storeOpen();
        await tab.storeOfA(_mine);
        IndexedDbStore.debugBeforeReconcile = () async {
          IndexedDbStore.debugBeforeReconcile = null;
          await s.clear();
        };
        await s.beforeClear(CacheClearScope.authorized);
        expect(IndexedDbStore.debugBeforeReconcile, isNull);
        expect(await s.entries(), isEmpty);
        expect(await s.totalBytes(), 0);
      },
    );

    test('and forgets what a tab with another cipher emptied', () async {
      final signing = _Tab(store);
      await signing.storeOfA(_mine);
      await signing.storeOpen();
      // Another version of the app, with a cipher: it empties the database
      // of this one when it opens it.
      final other = IndexedDbStore(
        name: name,
        maxBytes: 1 << 20,
        cipher: InsecureTestCipher(),
      );
      expect(await other.entryCount(), 0);
      await other.close();
      expect(await signing.cache.clearAuthorized(), 0);
      expect(await signing.cache.count(), 0);
      expect(signing.errors, isEmpty);
    });

    test('a failure is told as a sign-out that may have left something, and '
        'the removal goes on', () async {
      final signing = _Tab(store);
      await signing.storeOfA(_mine);
      IndexedDbStore.debugBeforeReconcile = () async {
        IndexedDbStore.debugBeforeReconcile = null;
        throw StateError('the index could not be read');
      };
      expect(await signing.cache.clearAuthorized(), 1);
      expect(signing.errors, [
        isA<NetCacheStoreException>().having(
          (e) => e.incompleteClear,
          'incompleteClear',
          CacheClearScope.authorized,
        ),
      ]);
      expect(await database(), isEmpty);
    });
  });

  group('the other tabs', () {
    for (final memory in [0, 1 << 20]) {
      final layer = memory == 0 ? 'without' : 'with';
      test('get nothing of the user who signed out once they have heard '
          'of the call ($layer a memory layer)', () async {
        final signing = _Tab(store, memoryMaxBytes: memory);
        final other = _Tab(store, memoryMaxBytes: memory);
        await other.storeOfA(_mine);
        await other.storeOpen();
        expect(await other.kept(_mine, headers: _a), 'of Bearer A');
        expect(await signing.cache.count(), 2);
        await signing.cache.clearAuthorized();
        // The call does not wait for the other tabs.
        await other.clearedTimes(1);
        expect(await other.kept(_mine, headers: _a), isNull);
        expect(await other.kept(_open), 'of anyone');
        expect(other.cleared, [CacheClearScope.authorized]);
        // No message back.
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(signing.cleared, [CacheClearScope.authorized]);
        expect(other.errors, isEmpty);
        expect(signing.errors, isEmpty);
      });
    }

    test('keep nothing that they hold in memory only', () async {
      final signing = _Tab(store);
      final other = _Tab(
        store,
        memoryMaxBytes: 1 << 20,
        storage: AuthorizedStorage.memoryOnly,
      );
      await other.cache.get(_mine, headers: _a);
      await other.cache.flush();
      expect(await database(), isEmpty);
      expect(await other.kept(_mine, headers: _a), 'of Bearer A');
      await signing.cache.clearAuthorized();
      await other.clearedTimes(1);
      expect(await other.kept(_mine, headers: _a), isNull);
      expect(other.errors, isEmpty);
    });

    test('list nothing once another tab cleared its cache', () async {
      final clearing = _Tab(store);
      final other = _Tab(store, memoryMaxBytes: 1 << 20);
      await other.storeOfA(_mine);
      await other.storeOpen();
      await clearing.cache.clear();
      await other.clearedTimes(1);
      expect(await other.kept(_open), isNull);
      expect(await other.kept(_mine, headers: _a), isNull);
      expect(await other.cache.count(), 0);
      expect(other.cleared, [CacheClearScope.all]);
      expect(clearing.cleared, [CacheClearScope.all]);
      expect(await database(), isEmpty);
      expect(other.errors, isEmpty);
    });

    test('a shared cache keeps the responses of authorized requests at a '
        'sign-out of another tab, and removes everything at a clear', () async {
      final signing = _Tab(store);
      final shared = _Tab(store, shared: true);
      await shared.storeOpen();
      await signing.cache.clearAuthorized();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(shared.cleared, isEmpty);
      expect(await shared.kept(_open), 'of anyone');
      await signing.cache.clear();
      await shared.clearedTimes(1);
      expect(await shared.kept(_open), isNull);
      expect(shared.errors, isEmpty);
    });

    test('hear nothing of a removal or a flush', () async {
      final removing = _Tab(store);
      final other = _Tab(store);
      await removing.storeOfA(_mine);
      await removing.cache.remove(_mine);
      await removing.cache.flush();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(other.changes, isEmpty);
    });

    test('a closed one hears nothing', () async {
      final signing = _Tab(store);
      final other = _Tab(store);
      await other.storeOpen();
      await other.cache.close();
      await signing.cache.clearAuthorized();
      await signing.cache.clear();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(other.cleared, isEmpty);
      expect(other.errors, isEmpty);
      expect(signing.errors, isEmpty);
    });
  });

  group('the store tells', () {
    Future<List<CacheClearScope>> heard(IndexedDbStore s) async {
      final out = <CacheClearScope>[];
      s.clearedElsewhere.listen(out.add);
      return out;
    }

    test('a sign-out and a clear of another store, once each', () async {
      final one = store();
      final two = store();
      addTearDown(one.close);
      addTearDown(two.close);
      await one.entryCount();
      await two.entryCount();
      final ofOne = await heard(one);
      final ofTwo = await heard(two);
      await one.beforeClear(CacheClearScope.authorized);
      await one.beforeClear(CacheClearScope.all);
      await one.clear();
      await two.clear();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(ofTwo, [CacheClearScope.authorized, CacheClearScope.all]);
      expect(ofOne, [CacheClearScope.all]);
    });

    test('a clear of another store, which it forgets the entries of before '
        'it tells it', () async {
      final one = store();
      final two = store();
      addTearDown(one.close);
      addTearDown(two.close);
      final writer = _Tab(store, over: two);
      await writer.storeOpen();
      await one.entryCount();
      final counts = <int>[];
      two.clearedElsewhere.listen((_) async {
        counts.add((await two.entries()).length);
      });
      await one.clear();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(counts, [0]);
      expect(await two.entryCount(), 0);
      expect(await two.totalBytes(), 0);
    });

    test('while it works in memory, and is told', () async {
      IndexedDbStore.debugFailOpen = true;
      final inMemory = store();
      addTearDown(inMemory.close);
      expect(await inMemory.isAvailable(), isFalse);
      IndexedDbStore.debugFailOpen = false;
      final other = store();
      addTearDown(other.close);
      expect(await other.isAvailable(), isTrue);
      final ofMemory = await heard(inMemory);
      final ofOther = await heard(other);
      await other.beforeClear(CacheClearScope.authorized);
      await inMemory.beforeClear(CacheClearScope.all);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(ofMemory, [CacheClearScope.authorized]);
      expect(ofOther, [CacheClearScope.all]);
    });

    test('nothing once it is closed, and its stream is done', () async {
      final one = store();
      final two = store();
      addTearDown(one.close);
      await one.entryCount();
      await two.entryCount();
      final ofTwo = await heard(two);
      final done = Completer<void>();
      two.clearedElsewhere.listen(null, onDone: done.complete);
      await two.close();
      await done.future.timeout(const Duration(seconds: 5));
      await one.beforeClear(CacheClearScope.authorized);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(ofTwo, isEmpty);
    });
  });
}

/// A tab: a cache over its own store of the database.
final class _Tab {
  _Tab(
    CacheStore Function() newStore, {
    int memoryMaxBytes = 0,
    bool shared = false,
    AuthorizedStorage storage = AuthorizedStorage.store,
    CacheStore? over,
  }) {
    store = over ?? newStore();
    cache = NetCache(
      store: store,
      client: network,
      memoryMaxBytes: memoryMaxBytes,
      shared: shared,
      storeAuthorizedResponses: storage,
      retry: RetryOptions.none,
      logLevel: LogLevel.none,
      onError: (error, _) => errors.add(error),
    );
    cache.updates.listen(changes.add);
    addTearDown(cache.close);
  }

  late final CacheStore store;
  late final NetCache cache;
  final errors = <Object>[];
  final changes = <CacheChange>[];
  final network = FakeNetwork(
    fallback: (request) => FakeResponse(
      200,
      body: 'of ${request.headers['authorization'] ?? 'anyone'}',
      headers: {'cache-control': 'max-age=600'},
    ),
  );

  /// The body that the cache returns for [url] from what it keeps, or
  /// null.
  Future<String?> kept(Uri url, {Map<String, String>? headers}) async {
    final response = await cache.get(
      url,
      headers: headers,
      policy: CachePolicy.cacheOnly,
    );
    return response.statusCode == 200 ? response.body : null;
  }

  Future<void> storeOfA(Uri url) async {
    await cache.get(url, headers: _a);
    await cache.flush();
  }

  Future<void> storeOpen() async {
    await cache.get(_open);
    await cache.flush();
  }

  /// The cleared changes it got.
  List<CacheClearScope?> get cleared => [
    for (final change in changes)
      if (change.type == CacheChangeType.cleared) change.scope,
  ];

  /// Waits until it got [count] cleared changes.
  Future<void> clearedTimes(int count) async {
    final watch = Stopwatch()..start();
    while (cleared.length < count) {
      if (watch.elapsed > const Duration(seconds: 5)) {
        fail('The tab got ${cleared.length} cleared changes, not $count');
      }
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
  }
}

Future<void> _deleteDatabase(String name) {
  final completer = Completer<void>();
  final request = web.window.indexedDB.deleteDatabase(name);
  request
    ..onsuccess = (web.Event _) {
      completer.complete();
    }.toJS
    ..onerror = (web.Event _) {
      completer.complete();
    }.toJS
    ..onblocked = (web.Event _) {
      completer.complete();
    }.toJS;
  return completer.future;
}
