@TestOn('browser')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:net_cache/net_cache.dart';
import 'package:net_cache/testing.dart';
import 'package:net_cache/web.dart';
import 'package:test/test.dart';
import 'package:web/web.dart' as web;

import 'helpers.dart';

const cacheable = {'cache-control': 'max-age=60', 'x-secret': 'header-value'};

var _counter = 0;

void main() {
  late String name;
  final created = <String>[];

  String newName() {
    final n =
        'net_cache_test_${DateTime.now().microsecondsSinceEpoch}_'
        '${_counter++}';
    created.add(n);
    return n;
  }

  setUp(() {
    name = newName();
  });

  tearDown(() async {
    IndexedDbStore.debugFailOpen = false;
    IndexedDbStore.debugQuotaFailures = 0;
    IndexedDbStore.debugDeleteFailures = 0;
    for (final n in created) {
      await _deleteDatabase(n);
    }
    created.clear();
  });

  IndexedDbStore store({
    String? database,
    StoreCipher? cipher,
    int maxBytes = 1 << 20,
    List<NetLogRecord>? logs,
  }) => IndexedDbStore(
    name: database ?? name,
    maxBytes: maxBytes,
    flushDelay: Duration.zero,
    cipher: cipher,
    onLog: logs?.add,
  );

  Harness harness(IndexedDbStore s) {
    final h = Harness(store: s);
    addTearDown(h.close);
    return h;
  }

  for (final encrypted in [false, true]) {
    test(
      'conforms to the store contract${encrypted ? ' with a cipher' : ''}',
      () async {
        final report = await checkStoreConformance(
          () => store(
            database: newName(),
            cipher: encrypted ? InsecureTestCipher() : null,
          ),
          reopen: (closed) => store(
            database: (closed as IndexedDbStore).name,
            cipher: encrypted ? InsecureTestCipher() : null,
          ),
        );
        expect(report.failures, isEmpty, reason: '$report');
      },
    );
  }

  test('keeps responses across a reload', () async {
    final h = harness(store());
    h.respond(200, body: 'stored body', headers: cacheable);
    await h.get();
    await h.close();
    final again = harness(store());
    final r = await again.get();
    expect(r.body, 'stored body');
    expect(r.headers['x-secret'], 'header-value');
    expect(r.cacheInfo.source, CacheSource.cache);
    expect(again.requests, 0);
  });

  test('keeps access times across a reload', () async {
    final s = store();
    final h = harness(s);
    h.respond(200, headers: cacheable);
    await h.get();
    await h.cache.flush();
    final later = DateTime.utc(2030);
    final entry = (await s.entries()).single;
    await s.touch(entry.id, later);
    await s.flush();
    await h.close();
    final reopened = store();
    addTearDown(reopened.close);
    expect((await reopened.entries()).single.lastAccessedAt, later);
  });

  test('a body removed by another tab is a miss', () async {
    final s = store();
    final h = harness(s);
    h.respond(200, body: 'first', headers: cacheable);
    await h.get();
    await h.cache.flush();
    final id = (await s.entries()).single.id;
    await _write(name, 'bodies', (o) => o.delete(id.toJS));
    h.respond(200, body: 'second', headers: cacheable);
    final r = await h.get();
    expect(r.body, 'second');
    expect(r.cacheInfo.source, CacheSource.network);
    await h.cache.flush();
    expect(await s.entryCount(), 1);
  });

  for (final encrypted in [false, true]) {
    test('a body replaced by another tab comes with its own metadata'
        '${encrypted ? ' with a cipher' : ''}', () async {
      StoreCipher? cipher() => encrypted ? InsecureTestCipher() : null;
      final first = harness(store(cipher: cipher()));
      first.respond(200, body: 'one', headers: {...cacheable, 'etag': '"1"'});
      await first.get();
      final other = harness(store(cipher: cipher()));
      await other.cache.count();
      for (final body in ['two', 'three']) {
        other.respond(
          200,
          body: body,
          headers: {...cacheable, 'etag': '"$body"'},
        );
        await other.get(policy: CachePolicy.reload);
        // Stored after the response of the other tab ended.
        await other.cache.flush();
        final r = await first.get();
        expect(r.headers['etag'], '"$body"');
        expect(r.body, body);
        expect(first.requests, 1);
      }
    });
  }

  test('bodies without an index record are removed', () async {
    final h = harness(store());
    h.respond(200, body: 'kept', headers: cacheable);
    await h.get();
    await h.close();
    await _write(
      name,
      'bodies',
      (o) => o.put(Uint8List(8).buffer.toJS, 'orphan'.toJS),
    );
    final s = store();
    addTearDown(s.close);
    await s.flush();
    final keys = await _keys(name, 'bodies');
    expect(keys, isNot(contains('orphan')));
    expect(keys, hasLength(1));
    expect(await s.entryCount(), 1);
  });

  test('damaged index records are discarded', () async {
    final h = harness(store());
    h.respond(200, headers: cacheable);
    await h.get();
    await h.close();
    await _write(name, 'index', (o) => o.put('not bytes'.toJS, 'abc'.toJS));
    final errors = <Object>[];
    final s = IndexedDbStore(name: name, onError: (e, _) => errors.add(e));
    addTearDown(s.close);
    expect(await s.entryCount(), 1);
    expect(errors.single, isA<NetCacheStoreCorruptedException>());
    expect(await _keys(name, 'index'), isNot(contains('abc')));
  });

  test('encrypts with a cipher', () async {
    final h = harness(store(cipher: InsecureTestCipher()));
    h.respond(200, body: 'secret body', headers: cacheable);
    await h.get();
    await h.close();
    for (final objectStore in ['index', 'bodies']) {
      for (final key in await _keys(name, objectStore)) {
        if (key == '#header') continue;
        expect(key, matches(RegExp(r'^[0-9a-f]{64}$')));
      }
      for (final value in await _values(name, objectStore)) {
        final text = latin1.decode(value);
        expect(text, isNot(contains('example.com')));
        expect(text, isNot(contains('secret body')));
        expect(text, isNot(contains('header-value')));
      }
    }
    final again = harness(store(cipher: InsecureTestCipher()));
    expect((await again.get()).body, 'secret body');
    expect(again.requests, 0);
  });

  test('encrypted bodies swapped between two entries are not read as the '
      'other entry', () async {
    const other = 'https://example.com/other';
    final h = harness(store(cipher: InsecureTestCipher()));
    h.respond(200, body: 'A' * 300, headers: cacheable);
    h.respond(200, body: 'B' * 300, headers: cacheable, path: other);
    await h.get();
    await h.get(path: other);
    await h.close();
    final keys = await _keys(name, 'bodies');
    final values = await _values(name, 'bodies');
    expect(keys, hasLength(2));
    await _write(name, 'bodies', (o) {
      o
        ..put(values[1].buffer.toJS, keys[0].toJS)
        ..put(values[0].buffer.toJS, keys[1].toJS);
    });
    final again = harness(store(cipher: InsecureTestCipher()));
    again.respond(200, body: 'fresh A', headers: cacheable);
    again.respond(200, body: 'fresh B', headers: cacheable, path: other);
    expect((await again.get()).body, 'fresh A');
    expect((await again.get(path: other)).body, 'fresh B');
  });

  test('another cipher id empties the database', () async {
    final h = harness(store(cipher: InsecureTestCipher(id: 'one')));
    h.respond(200, headers: cacheable);
    await h.get();
    await h.close();
    final other = store(cipher: InsecureTestCipher(id: 'two'));
    addTearDown(other.close);
    expect(await other.entryCount(), 0);
    expect(await _keys(name, 'bodies'), isEmpty);
  });

  test('a body that fails to decrypt is a miss', () async {
    final logs = <NetLogRecord>[];
    final s = store(cipher: InsecureTestCipher(), logs: logs);
    final h = harness(s);
    h.respond(200, body: 'first', headers: cacheable);
    await h.get();
    final key = (await _keys(name, 'bodies')).single;
    // Of the same size, so that only the decryption tells.
    final size = (await _values(name, 'bodies')).single.length;
    await _write(
      name,
      'bodies',
      (o) => o.put(Uint8List(size).buffer.toJS, key.toJS),
    );
    h.respond(200, body: 'second', headers: cacheable);
    final r = await h.get();
    expect(r.body, 'second');
    expect(logs.map((l) => l.message), contains(contains('decrypted')));
  });

  test('works in memory when IndexedDB cannot be opened', () async {
    IndexedDbStore.debugFailOpen = true;
    final logs = <NetLogRecord>[];
    final errors = <Object>[];
    final s = IndexedDbStore(
      name: name,
      onLog: logs.add,
      onError: (e, _) => errors.add(e),
    );
    final h = harness(s);
    expect(await s.isAvailable(), isFalse);
    expect(s.isUsingMemoryFallback, isTrue);
    expect(errors, hasLength(1));
    expect(logs.single.level, LogLevel.warning);
    h.respond(200, body: 'in memory', headers: cacheable);
    await h.get();
    expect((await h.get()).cacheInfo.source, CacheSource.cache);
  });

  group('a store that works in memory since it opened', () {
    Iterable<NetCacheStoreException> incomplete(List<Object> errors) => errors
        .whereType<NetCacheStoreException>()
        .where((e) => e.incompleteClear != null);

    /// Stores, as an earlier page load did, the response of an authorized
    /// request and one of a request without credentials.
    Future<void> earlierPageLoad() async {
      final h = Harness(store: store());
      h.respond(200, body: 'private', headers: cacheable, path: '${url}1');
      h.respond(200, body: 'public', headers: cacheable, path: '${url}2');
      await h.get(path: '${url}1', headers: {'authorization': 'Bearer one'});
      await h.get(path: '${url}2');
      await h.close();
    }

    Future<int> nextPageLoadFinds() async {
      final next = store();
      try {
        return await next.entryCount();
      } finally {
        await next.close();
      }
    }

    for (final scope in CacheClearScope.values) {
      final call = scope == CacheClearScope.all ? 'clear' : 'clearAuthorized';
      test('empties the database at $call, once it can be opened', () async {
        await earlierPageLoad();
        IndexedDbStore.debugFailOpen = true;
        final s = store();
        final h = Harness(store: s);
        addTearDown(h.close);
        expect(await s.isAvailable(), isFalse);
        IndexedDbStore.debugFailOpen = false;
        if (scope == CacheClearScope.all) {
          await h.cache.clear();
        } else {
          await h.cache.clearAuthorized();
        }
        expect(incomplete(h.errors), isEmpty);
        // Still in memory, until the page reloads.
        expect(s.isUsingMemoryFallback, isTrue);
        await h.close();
        expect(await nextPageLoadFinds(), 0);
      });
    }

    test('tells a sign-out while the database cannot be opened, and empties '
        'it when it closes', () async {
      await earlierPageLoad();
      IndexedDbStore.debugFailOpen = true;
      final errors = <Object>[];
      final s = IndexedDbStore(
        name: name,
        flushDelay: Duration.zero,
        onError: (e, _) => errors.add(e),
        logLevel: LogLevel.none,
      );
      final h = Harness(store: s);
      addTearDown(h.close);
      await h.cache.clearAuthorized();
      expect(
        incomplete(h.errors).single.incompleteClear,
        CacheClearScope.authorized,
      );
      IndexedDbStore.debugFailOpen = false;
      expect(await nextPageLoadFinds(), 2);
      await h.close();
      expect(incomplete(errors), isEmpty);
      expect(await nextPageLoadFinds(), 0);
    });

    test('tells it when it closes while the database still cannot be '
        'opened', () async {
      await earlierPageLoad();
      IndexedDbStore.debugFailOpen = true;
      final errors = <Object>[];
      final s = IndexedDbStore(
        name: name,
        flushDelay: Duration.zero,
        onError: (e, _) => errors.add(e),
        logLevel: LogLevel.none,
      );
      final h = Harness(store: s);
      await h.cache.clearAuthorized();
      await h.close();
      expect(incomplete(errors), hasLength(1));
      IndexedDbStore.debugFailOpen = false;
      expect(await nextPageLoadFinds(), 2);
    });

    test('tells nothing where the browser gives no IndexedDB', () async {
      final object = globalContext.getProperty<JSObject>('Object'.toJS);
      // A property of the global object itself (it is the global).
      final original = object.callMethodVarArgs<JSAny?>(
        'getOwnPropertyDescriptor'.toJS,
        [globalContext, 'indexedDB'.toJS],
      );
      expect(original, isNotNull);
      object.callMethodVarArgs<JSAny?>('defineProperty'.toJS, [
        globalContext,
        'indexedDB'.toJS,
        {'value': null, 'configurable': true}.jsify(),
      ]);
      final h = Harness(
        store: IndexedDbStore(
          name: name,
          flushDelay: Duration.zero,
          logLevel: LogLevel.none,
        ),
      );
      try {
        expect(await (h.cache.store as IndexedDbStore).isAvailable(), isFalse);
        await h.cache.clearAuthorized();
        await h.cache.clear();
        await h.close();
      } finally {
        // Before the tear-down, which deletes the databases.
        object.callMethodVarArgs<JSAny?>('defineProperty'.toJS, [
          globalContext,
          'indexedDB'.toJS,
          original,
        ]);
      }
      expect(incomplete(h.errors), isEmpty);
    });

    test(
      'a store that uses its database empties nothing before a removal',
      () async {
        await earlierPageLoad();
        final s = store();
        addTearDown(s.close);
        await s.beforeClear(CacheClearScope.all);
        expect(await s.entryCount(), 2);
      },
    );
  });

  test('opens again after another tab upgrades the database', () async {
    final s = store();
    final h = harness(s);
    h.respond(200, body: 'kept', headers: cacheable, path: '${url}1');
    await h.get(path: '${url}1');
    // Another tab, with a newer version of the database.
    final other = await _open(name, 2);
    other.close();
    h.respond(200, body: 'new', headers: cacheable, path: '${url}2');
    await h.get(path: '${url}2');
    expect((await h.get(path: '${url}1')).body, 'kept');
    expect(h.requests, 2);
    await h.close();
    final reopened = store();
    addTearDown(reopened.close);
    expect(await reopened.entryCount(), 2);
  });

  test('a full browser storage removes old entries and writes again', () async {
    final logs = <NetLogRecord>[];
    final s = IndexedDbStore(
      name: name,
      logLevel: LogLevel.info,
      onLog: logs.add,
    );
    final h = harness(s);
    for (var i = 0; i < 3; i++) {
      h.respond(200, body: 'body $i', headers: cacheable, path: '$url$i');
      await h.get(path: '$url$i');
    }
    IndexedDbStore.debugQuotaFailures = 1;
    h.respond(200, body: 'new', headers: cacheable, path: '${url}new');
    await h.get(path: '${url}new');
    await h.cache.flush();
    expect(await s.get((await s.entries()).last.id), isNotNull);
    final keys = [for (final e in await s.entries()) e.key];
    expect(keys, contains('${url}new'));
    expect(keys.length, lessThan(4));
    expect(logs.map((l) => l.message), contains(contains('storage is full')));
  });

  test('a removal that the database refuses keeps the entry and throws: '
      'a sign-out does not return it, and removes it once the database '
      'lets it, so that the next page load does not find it', () async {
    final s = store();
    final h = harness(s);
    h.respond(200, body: 'of A', headers: cacheable);
    await h.get(headers: {'authorization': 'Bearer A'});
    await h.cache.flush();
    IndexedDbStore.debugDeleteFailures = 1;
    expect(await h.cache.clearAuthorized(), 0);
    expect(
      h.errors.whereType<NetCacheStoreException>().where(
        (e) => e.incompleteClear == CacheClearScope.authorized,
      ),
      hasLength(1),
    );
    // Kept: in the database, and by the store.
    expect(await _keys(name, 'bodies'), hasLength(1));
    expect(await s.entries(), hasLength(1));
    // The cache does not return it.
    final miss = await h.get(
      headers: {'authorization': 'Bearer B'},
      policy: CachePolicy.cacheOnly,
    );
    expect(miss.statusCode, 504);
    h.errors.clear();
    await h.cache.flush();
    expect(h.errors, isEmpty);
    expect(await _keys(name, 'bodies'), isEmpty);
    await h.close();
    final next = store();
    addTearDown(next.close);
    expect(await next.entries(), isEmpty);
  });

  test('an eviction for room that the database refuses keeps the entries '
      'it would have removed: a sign-out still removes them', () async {
    final s = store();
    final h = harness(s);
    h.respond(200, body: 'of A', headers: cacheable);
    await h.get(headers: {'authorization': 'Bearer A'});
    await h.cache.flush();
    IndexedDbStore.debugQuotaFailures = 1;
    IndexedDbStore.debugDeleteFailures = 1;
    h.respond(200, body: 'other', headers: cacheable, path: '${url}other');
    await h.get(path: '${url}other');
    await h.cache.flush();
    // Kept, in memory too: the database refused.
    expect(await s.entries(), hasLength(1));
    expect(await h.cache.clearAuthorized(), 1);
    expect(await _keys(name, 'bodies'), isEmpty);
    await h.close();
    final next = store();
    addTearDown(next.close);
    expect(await next.entries(), isEmpty);
  });

  test(
    'a response that does not fit is returned without being stored',
    () async {
      final s = store();
      final h = harness(s);
      IndexedDbStore.debugQuotaFailures = 2;
      h.respond(200, body: 'not stored', headers: cacheable);
      final r = await h.get();
      expect(r.body, 'not stored');
      expect(await s.entryCount(), 0);
      expect(h.errors, isEmpty);
    },
  );
}

Future<web.IDBDatabase> _open(String name, [int? version]) {
  final completer = Completer<web.IDBDatabase>();
  final factory = web.window.indexedDB;
  final request = version == null
      ? factory.open(name)
      : factory.open(name, version);
  request
    ..onupgradeneeded = (web.Event _) {}.toJS
    ..onsuccess = (web.Event _) {
      completer.complete(request.result! as web.IDBDatabase);
    }.toJS
    ..onerror = (web.Event _) {
      completer.completeError(StateError('open failed'));
    }.toJS;
  return completer.future;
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

Future<void> _write(
  String name,
  String objectStore,
  void Function(web.IDBObjectStore store) change,
) async {
  final db = await _open(name);
  final completer = Completer<void>();
  final tx = db.transaction(objectStore.toJS, 'readwrite');
  change(tx.objectStore(objectStore));
  tx
    ..oncomplete = (web.Event _) {
      completer.complete();
    }.toJS
    ..onabort = (web.Event _) {
      completer.completeError(StateError('write failed'));
    }.toJS;
  await completer.future;
  db.close();
}

Future<JSArray<JSAny?>> _all(
  String name,
  String objectStore,
  web.IDBRequest Function(web.IDBObjectStore store) read,
) async {
  final db = await _open(name);
  final completer = Completer<JSArray<JSAny?>>();
  final request = read(
    db.transaction(objectStore.toJS, 'readonly').objectStore(objectStore),
  );
  request.onsuccess = (web.Event _) {
    completer.complete(request.result! as JSArray<JSAny?>);
  }.toJS;
  final result = await completer.future;
  db.close();
  return result;
}

Future<List<String>> _keys(String name, String objectStore) async => [
  for (final key in (await _all(
    name,
    objectStore,
    (o) => o.getAllKeys(),
  )).toDart)
    (key! as JSString).toDart,
];

Future<List<Uint8List>> _values(String name, String objectStore) async => [
  for (final value in (await _all(name, objectStore, (o) => o.getAll())).toDart)
    (value! as JSArrayBuffer).toDart.asUint8List(),
];
