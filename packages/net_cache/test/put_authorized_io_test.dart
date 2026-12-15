// `put` with `authorized` and a DiskStore: the mark is kept at the next
// start, and with AuthorizedStorage.memoryOnly the entry stays in memory.
@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';

import 'package:net_cache/io.dart';
import 'package:net_cache/net_cache.dart';
import 'package:test/test.dart';

import 'helpers.dart';

void main() {
  const authorized = {'authorization': 'Bearer a'};
  const fresh = {'cache-control': 'max-age=3600'};
  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('net_cache_put_authorized');
  });
  tearDown(() => root.delete(recursive: true));

  Harness open({AuthorizedStorage storage = AuthorizedStorage.store}) {
    final h = Harness(
      store: DiskStore(root, maxBytes: 1 << 20),
      storeAuthorizedResponses: storage,
    );
    addTearDown(h.close);
    return h;
  }

  Future<CacheInfo> put(Harness h, {bool authorized = false}) => h.cache.put(
    url,
    [1, 2, 3],
    freshFor: const Duration(hours: 1),
    authorized: authorized,
  );

  Future<CacheEntry?> stored(Harness h) async {
    final entries = await h.cache.entries();
    return entries.where((e) => e.key == url).firstOrNull;
  }

  test('the mark is kept at the next start, whose clearAuthorized removes '
      'the entry', () async {
    final first = open();
    await put(first, authorized: true);
    await first.close();
    final next = open();
    expect((await stored(next))!.authorized, isTrue);
    expect(await next.cache.clearAuthorizedKeys(), [url]);
    expect(await stored(next), isNull);
  });

  test('with AuthorizedStorage.memoryOnly, an entry with the mark is kept in '
      'memory only: the next start does not find it', () async {
    final first = open(storage: AuthorizedStorage.memoryOnly);
    final info = await put(first, authorized: true);
    expect(info.storedWithAuthorization, isTrue);
    expect((await stored(first))!.size, 3);
    await first.close();
    final next = open(storage: AuthorizedStorage.memoryOnly);
    expect(await stored(next), isNull);
  });

  test(
    'with AuthorizedStorage.memoryOnly, an entry that replaces the '
    'response of an authorized request keeps the mark, in memory only',
    () async {
      final first = open(storage: AuthorizedStorage.memoryOnly);
      first.respond(200, headers: fresh);
      await first.get(headers: authorized);
      final info = await put(first);
      expect(info.storedWithAuthorization, isTrue);
      expect((await stored(first))!.size, 3);
      await first.close();
      final next = open(storage: AuthorizedStorage.memoryOnly);
      expect(await stored(next), isNull);
    },
  );

  test(
    'with AuthorizedStorage.memoryOnly, an entry put over the response of '
    'an authorized request with Vary values keeps the mark, in memory only',
    () async {
      final first = open(storage: AuthorizedStorage.memoryOnly);
      first.respond(200, headers: {...fresh, 'vary': 'accept-encoding'});
      await first.get(headers: authorized);
      final info = await put(first);
      expect(info.storedWithAuthorization, isTrue);
      expect((await first.cache.clearAuthorizedKeys()).toSet(), {url});
      final next = await first.get(policy: CachePolicy.cacheOnly);
      expect(next.statusCode, 504);
      await first.close();
      final again = open(storage: AuthorizedStorage.memoryOnly);
      expect(await stored(again), isNull);
    },
  );

  test('with AuthorizedStorage.memoryOnly, an entry whose put was in '
      'progress when the response of an authorized request replaced the '
      'one it replaces is not stored, and the cache says so', () async {
    final h = open(storage: AuthorizedStorage.memoryOnly);
    h.respond(200, headers: fresh);
    final body = StreamController<List<int>>();
    final putting = h.cache.putStream(
      url,
      body.stream,
      freshFor: const Duration(hours: 1),
    );
    await settle();
    await h.get(headers: authorized);
    await h.cache.flush();
    body.add([1, 2, 3]);
    unawaited(body.close());
    final info = await putting;
    expect(info.isStored, isFalse);
    expect(info.notStoredReason, NotStoredReason.authorized);
    // The response of the authorized request stays, with its mark.
    final entry = (await stored(h))!;
    expect(entry.authorized, isTrue);
    expect(entry.size, isNot(3));
    await h.close();
    final next = open(storage: AuthorizedStorage.memoryOnly);
    expect(await stored(next), isNull);
  });
}
