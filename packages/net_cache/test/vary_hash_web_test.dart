// The values of the request headers that a `Vary` names, with an
// IndexedDbStore: its records hold their hashes, never the values (with
// `Vary: Authorization`, a credential); and a database of an earlier
// version, whose records hold the values themselves, is written anew with
// their hashes when the store opens it, once, in one transaction.
@TestOn('browser')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:net_cache/net_cache.dart';
import 'package:net_cache/src/keys.dart';
import 'package:net_cache/web.dart';
import 'package:test/test.dart';
import 'package:web/web.dart' as web;

const _secretOfA = 'Bearer secret-of-A';
const _secretOfB = 'Bearer secret-of-B';
const _headerKey = '#header';

/// The body for a request with [credentials]: it tells the user by the
/// last letter, and holds no credential.
String _bodyFor(String? credentials) =>
    'of ${credentials == null ? '-' : credentials[credentials.length - 1]}' *
    50;
final _url = Uri.parse('https://example.com/me');
var _counter = 0;

void main() {
  late String name;
  late List<Object> errors;
  late List<NetLogRecord> logs;
  late List<http.BaseRequest> requests;

  setUp(() {
    name =
        'net_cache_vary_${DateTime.now().microsecondsSinceEpoch}_'
        '${_counter++}';
    errors = [];
    logs = [];
    requests = [];
  });

  tearDown(() async {
    IndexedDbStore.debugFailUpgrade = false;
    IndexedDbStore.debugBeforeUpgrade = null;
    await _deleteDatabase(name);
  });

  IndexedDbStore store() => IndexedDbStore(
    name: name,
    logLevel: LogLevel.debug,
    onLog: logs.add,
    onError: (error, _) => errors.add(error),
  );

  /// A cache over [store], whose server answers with `Vary:
  /// Authorization` and a body that tells the credentials.
  NetCache open(CacheStore store) {
    final cache = NetCache(
      store: store,
      memoryMaxBytes: 0,
      retry: RetryOptions.none,
      logLevel: LogLevel.debug,
      onLog: logs.add,
      onError: (error, _) => errors.add(error),
      client: MockClient((request) async {
        requests.add(request);
        return http.Response(
          _bodyFor(request.headers['authorization']),
          200,
          headers: {
            'cache-control': 'max-age=600',
            'vary': 'Authorization',
            'etag': '"v1"',
          },
          request: request,
        );
      }),
    );
    addTearDown(cache.close);
    return cache;
  }

  Future<String> get(NetCache cache, String credentials) async =>
      (await cache.get(_url, headers: {'authorization': credentials})).body;

  /// The object stores of the database whose records hold [text].
  Future<List<String>> holding(String text) async => [
    for (final objectStore in ['index', 'bodies'])
      if ((await _values(
        name,
        objectStore,
      )).any((bytes) => latin1.decode(bytes).contains(text)))
        objectStore,
  ];

  /// What the log messages and the errors of the test said.
  Iterable<String> told() => [
    for (final record in logs) ...[record.message, '${record.error}'],
    for (final error in errors) '$error',
  ];

  test('the records, the log and the errors hold the hash of the value, '
      'and not the value', () async {
    final cache = open(store());
    expect(await get(cache, _secretOfA), _bodyFor(_secretOfA));
    expect(await get(cache, _secretOfA), _bodyFor(_secretOfA));
    expect(requests, hasLength(1));
    await cache.flush();
    final entry = (await cache.entries()).single;
    expect(entry.varyValues, {'authorization': varyValueHash(_secretOfA)});
    expect(await holding('secret-of-A'), isEmpty);
    expect(await holding(varyValueHash(_secretOfA)), ['index']);
    expect(_versionOf(await _header(name)), 3);
    await cache.clearAuthorized();
    await cache.close();
    expect(told().where((text) => text.contains('secret-of-A')), isEmpty);
  });

  group('a database of an earlier version, whose records hold the values '
      'themselves:', () {
    /// What net_cache 0.2.0 left in the database: the response of a
    /// request with [_secretOfA] (`Vary: Authorization`, marked as
    /// authorized), one of a request with `Accept-Language: ja` (`Vary:
    /// Accept-Language`) and one without Vary, with the values as they
    /// are, and the header of version 2.
    Future<void> writtenByTheVersionBefore() async {
      final before = store();
      final t0 = DateTime.now().toUtc();
      Future<void> put(String key, Map<String, String?> vary) async {
        final body = utf8.encode(_bodyFor(vary['authorization']));
        final entry = CacheEntry(
          id: entryId(key, vary),
          key: key,
          url: Uri.parse(key),
          statusCode: 200,
          headers: {
            'cache-control': 'max-age=600',
            if (vary.isNotEmpty) 'vary': vary.keys.single,
          },
          varyValues: vary,
          requestTime: t0,
          responseTime: t0,
          storedAt: t0,
          lastAccessedAt: t0,
          size: body.length,
          authorized: vary.containsKey('authorization'),
        );
        final writer = await before.openWrite(entry);
        writer.add(body);
        await writer.commit(entry);
      }

      await put('$_url', {'authorization': _secretOfA});
      await put('https://example.com/open', {});
      await put('https://example.com/lang', {'accept-language': 'ja'});
      await before.close();
      final header = jsonDecode(utf8.decode(await _header(name))) as Map;
      header['version'] = 2;
      await _write(
        name,
        (o) => o.put(
          Uint8List.fromList(utf8.encode(jsonEncode(header))).buffer.toJS,
          _headerKey.toJS,
        ),
      );
      expect(await holding('secret-of-A'), ['index']);
    }

    test('it is written anew with the hashes when the store opens, and a '
        'request with the same value gets the stored response, one with '
        'another value does not', () async {
      await writtenByTheVersionBefore();
      final cache = open(store());
      final entries = await cache.entries();
      expect(entries, hasLength(3));
      final mine = entries.singleWhere((e) => e.authorized);
      expect(mine.varyValues, {'authorization': varyValueHash(_secretOfA)});
      expect(mine.id, entryId('$_url', {'authorization': _secretOfA}));
      expect(_versionOf(await _header(name)), 3);
      expect(await holding('secret-of-A'), isEmpty);
      expect(await get(cache, _secretOfA), _bodyFor(_secretOfA));
      expect(requests, isEmpty);
      expect(await get(cache, _secretOfB), _bodyFor(_secretOfB));
      expect(requests, hasLength(1));
      expect(errors, isEmpty);
    });

    test('when it is opened again, the hashes are not hashed again', () async {
      await writtenByTheVersionBefore();
      await open(store()).close();
      final cache = open(store());
      expect(await get(cache, _secretOfA), _bodyFor(_secretOfA));
      expect(requests, isEmpty);
      expect((await cache.entries()).map((e) => e.varyValues).toSet(), {
        <String, String?>{},
        {'authorization': varyValueHash(_secretOfA)},
        {'accept-language': varyValueHash('ja')},
      });
      expect(errors, isEmpty);
    });

    test('when the transaction that writes it anew fails, nothing of it '
        'changed, the store works in memory, and the next start writes it '
        'anew', () async {
      await writtenByTheVersionBefore();
      IndexedDbStore.debugFailUpgrade = true;
      final failing = store();
      final cache = open(failing);
      expect(await cache.entries(), isEmpty);
      expect(failing.isUsingMemoryFallback, isTrue);
      expect(errors, isNotEmpty);
      expect(_versionOf(await _header(name)), 2);
      expect(await holding('secret-of-A'), ['index']);
      await cache.close();
      IndexedDbStore.debugFailUpgrade = false;
      errors.clear();
      final next = open(store());
      expect(await get(next, _secretOfA), _bodyFor(_secretOfA));
      expect(requests, isEmpty);
      expect(_versionOf(await _header(name)), 3);
      expect(await holding('secret-of-A'), isEmpty);
      expect(errors, isEmpty);
    });

    test('a sign-out in a store that works in memory after such a failure '
        'empties the database', () async {
      await writtenByTheVersionBefore();
      IndexedDbStore.debugFailUpgrade = true;
      final cache = open(store());
      await cache.clearAuthorized();
      await cache.close();
      IndexedDbStore.debugFailUpgrade = false;
      expect(await holding('secret-of-A'), isEmpty);
      final next = open(store());
      expect(await next.entries(), isEmpty);
      expect(await get(next, _secretOfA), _bodyFor(_secretOfA));
      expect(requests, hasLength(1));
    });

    test('a record that a tab of 0.2.0 removes while another reads the '
        'database to write it anew is not written back', () async {
      await writtenByTheVersionBefore();
      final id = entryId('$_url', {'authorization': _secretOfA});
      IndexedDbStore.debugBeforeUpgrade = () async {
        // The store has read the records; the other tab removes one, and
        // leaves the header of 0.2.0.
        await _write(name, (records) => records.delete(id.toJS));
      };
      final cache = open(store());
      expect((await cache.entries()).map((e) => e.varyValues).toSet(), {
        <String, String?>{},
        {'accept-language': varyValueHash('ja')},
      });
      expect(_versionOf(await _header(name)), 3);
      expect(await holding('secret-of-A'), isEmpty);
      expect(await holding(varyValueHash(_secretOfA)), isEmpty);
      expect(errors, isEmpty);
    });

    test('a tab that signs out while another reads it to write it anew: '
        'the response it removed is not written back, and nothing is '
        'hashed twice', () async {
      await writtenByTheVersionBefore();
      NetCache? other;
      IndexedDbStore.debugBeforeUpgrade = () async {
        if (other != null) return;
        // The second store has read the records of the version before.
        // The first opens meanwhile, writes the database anew, and signs
        // out.
        final first = other = open(store());
        expect(await first.entries(), hasLength(3));
        await first.clearAuthorized();
        expect(await first.entries(), hasLength(2));
      };
      final cache = open(store());
      final entries = await cache.entries();
      expect(other, isNotNull);
      expect(entries.map((e) => e.varyValues).toSet(), {
        <String, String?>{},
        {'accept-language': varyValueHash('ja')},
      });
      expect(await holding('secret-of-A'), isEmpty);
      expect(await holding(varyValueHash(_secretOfA)), isEmpty);
      expect(await get(cache, _secretOfA), _bodyFor(_secretOfA));
      expect(requests, hasLength(1));
      expect(errors, isEmpty);
    });
  });
}

/// The version that the [header] record tells.
int _versionOf(Uint8List header) =>
    (jsonDecode(utf8.decode(header)) as Map)['version'] as int;

Future<web.IDBDatabase> _openDatabase(String name) {
  final completer = Completer<web.IDBDatabase>();
  final request = web.window.indexedDB.open(name);
  request
    ..onsuccess = (web.Event _) {
      completer.complete(request.result! as web.IDBDatabase);
    }.toJS
    ..onerror = (web.Event _) {
      completer.completeError(StateError('The database did not open'));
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

/// Changes the object store `index` of the database [name] in one
/// transaction.
Future<void> _write(
  String name,
  void Function(web.IDBObjectStore store) change,
) async {
  final db = await _openDatabase(name);
  final completer = Completer<void>();
  final tx = db.transaction('index'.toJS, 'readwrite');
  change(tx.objectStore('index'));
  tx
    ..oncomplete = (web.Event _) {
      completer.complete();
    }.toJS
    ..onabort = (web.Event _) {
      completer.completeError(StateError('The write failed'));
    }.toJS;
  await completer.future;
  db.close();
}

Future<JSAny?> _read(
  String name,
  String objectStore,
  web.IDBRequest Function(web.IDBObjectStore store) read,
) async {
  final db = await _openDatabase(name);
  try {
    final completer = Completer<JSAny?>();
    final request = read(
      db.transaction(objectStore.toJS, 'readonly').objectStore(objectStore),
    );
    request
      ..onsuccess = (web.Event _) {
        completer.complete(request.result);
      }.toJS
      ..onerror = (web.Event _) {
        completer.completeError(StateError('The read failed'));
      }.toJS;
    return await completer.future;
  } finally {
    db.close();
  }
}

Future<Uint8List> _header(String name) async =>
    ((await _read(name, 'index', (o) => o.get(_headerKey.toJS)))!
            as JSArrayBuffer)
        .toDart
        .asUint8List();

Future<List<Uint8List>> _values(String name, String objectStore) async => [
  for (final value
      in ((await _read(name, objectStore, (o) => o.getAll()))!
              as JSArray<JSAny?>)
          .toDart)
    (value! as JSArrayBuffer).toDart.asUint8List(),
];
