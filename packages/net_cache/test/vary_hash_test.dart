// The values of the request headers that a `Vary` names: an entry keeps
// their hashes, never the values (with `Vary: Authorization`, a
// credential), whatever the store; an entry that a custom store kept from
// an earlier version, with the values themselves, is not selected, and is
// replaced.
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:net_cache/net_cache.dart';
import 'package:net_cache/src/keys.dart';
import 'package:test/test.dart';

const _secretOfA = 'Bearer secret-of-A';
const _secretOfB = 'Bearer secret-of-B';
final _url = Uri.parse('https://example.com/me');

void main() {
  late List<http.BaseRequest> requests;
  late List<Object> errors;
  late List<NetLogRecord> logs;

  setUp(() {
    requests = [];
    errors = [];
    logs = [];
  });

  NetCache open(CacheStore store) {
    final cache = NetCache(
      store: store,
      memoryMaxBytes: 1 << 20,
      retry: RetryOptions.none,
      logLevel: LogLevel.debug,
      onLog: logs.add,
      onError: (error, _) => errors.add(error),
      client: MockClient((request) async {
        requests.add(request);
        final who = request.headers['authorization'] ?? '-';
        return http.Response(
          'of ${who[who.length - 1]}',
          200,
          headers: {
            'cache-control': 'max-age=600',
            'vary': 'Authorization, Accept-Language',
          },
          request: request,
        );
      }),
    );
    addTearDown(cache.close);
    return cache;
  }

  test('an entry keeps the hashes of the values, and not the values, and '
      'a request with the same values selects it', () async {
    final store = MemoryStore();
    final cache = open(store);
    final headers = {
      'authorization': _secretOfA,
      // Normalized before it is hashed: its items trimmed.
      'accept-language': 'ja ,  en',
    };
    expect((await cache.get(_url, headers: headers)).body, 'of A');
    expect(
      (await cache.get(
        _url,
        headers: {'authorization': _secretOfA, 'accept-language': 'ja, en'},
      )).body,
      'of A',
    );
    expect(requests, hasLength(1));
    final entry = (await cache.entries()).single;
    expect(entry.varyValues, {
      'authorization': varyValueHash(_secretOfA),
      'accept-language': varyValueHash('ja, en'),
    });
    // The id of the versions before: made from the values.
    expect(
      entry.id,
      entryId('$_url', {
        'authorization': _secretOfA,
        'accept-language': 'ja, en',
      }),
    );
    // Also the entry that the store keeps, and what the memory layer
    // keeps (the entries of the cache come from both).
    expect((await store.get(entry.id))!.varyValues, entry.varyValues);
    for (final text in [
      '$entry',
      jsonEncode(entry.toJson()),
      for (final record in logs) ...[record.message, '${record.error}'],
      for (final error in errors) '$error',
    ]) {
      expect(text, isNot(contains('secret-of-A')));
    }
    expect(
      (await cache.get(
        _url,
        headers: {'authorization': _secretOfB, 'accept-language': 'ja, en'},
      )).body,
      'of B',
    );
    expect(requests, hasLength(2));
  });

  test('a header that the request does not send is kept as absent, and '
      'matches a request without it only', () async {
    final cache = open(MemoryStore());
    await cache.get(_url, headers: {'authorization': _secretOfA});
    final entry = (await cache.entries()).single;
    expect(entry.varyValues, {
      'authorization': varyValueHash(_secretOfA),
      'accept-language': null,
    });
    await cache.get(_url, headers: {'authorization': _secretOfA});
    expect(requests, hasLength(1));
    await cache.get(
      _url,
      headers: {'authorization': _secretOfA, 'accept-language': 'ja'},
    );
    expect(requests, hasLength(2));
  });

  test('an entry that a custom store kept from an earlier version, with the '
      'values themselves, is not selected, and the response that replaces '
      'it keeps the hashes', () async {
    final store = MemoryStore();
    final t0 = DateTime.now().toUtc();
    final vary = {'authorization': _secretOfA, 'accept-language': null};
    final body = utf8.encode('of A, of 0.2.0');
    final earlier = CacheEntry(
      id: entryId('$_url', vary),
      key: '$_url',
      url: _url,
      statusCode: 200,
      headers: const {
        'cache-control': 'max-age=600',
        'vary': 'Authorization, Accept-Language',
      },
      varyValues: vary,
      requestTime: t0,
      responseTime: t0,
      storedAt: t0,
      lastAccessedAt: t0,
      size: body.length,
      authorized: true,
    );
    final writer = await store.openWrite(earlier);
    writer.add(body);
    await writer.commit(earlier);
    final cache = open(store);
    expect(
      (await cache.get(_url, headers: {'authorization': _secretOfA})).body,
      'of A',
    );
    expect(requests, hasLength(1));
    await cache.flush();
    // The same id: the new response replaced the earlier one.
    final entries = await store.entries();
    expect(entries, hasLength(1));
    expect(entries.single.id, earlier.id);
    expect(entries.single.varyValues, {
      'authorization': varyValueHash(_secretOfA),
      'accept-language': null,
    });
  });

  test('the mark of a stored response to a POST request is kept as it '
      'is', () async {
    final cache = open(MemoryStore());
    await cache.post(
      _url,
      body: 'q',
      headers: {'authorization': _secretOfA},
      cachePost: const CachePost(freshFor: Duration(minutes: 5)),
    );
    final entry = (await cache.entries()).single;
    final marker = entry.varyValues[CacheEntry.postRequest];
    expect(marker, isNotNull);
    expect(entry.method, 'POST');
    expect(entry.varyValues['authorization'], varyValueHash(_secretOfA));
    await cache.post(
      _url,
      body: 'q',
      headers: {'authorization': _secretOfA},
      cachePost: const CachePost(freshFor: Duration(minutes: 5)),
    );
    expect(requests, hasLength(1));
    // Not hashed again where an earlier version's values are hashed.
    expect(hashVaryValues(entry.varyValues)[CacheEntry.postRequest], marker);
  });
}
