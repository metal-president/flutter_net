// `put` and `putStream` with `authorized`: the entry is stored as the
// response of an authorized request (clearAuthorized removes it, and
// storeAuthorizedResponses applies to it), and an entry that replaces a
// response stored for an authorized request (any GET variant of its key)
// keeps that mark.
import 'dart:async';

import 'package:net_cache/net_cache.dart';
import 'package:test/test.dart';

import 'helpers.dart';

void main() {
  const authorized = {'authorization': 'Bearer a'};
  const fresh = {'cache-control': 'max-age=3600'};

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

  test('with authorized, the entry is marked, and clearAuthorized removes '
      'it', () async {
    final h = Harness();
    addTearDown(h.close);
    final info = await put(h, authorized: true);
    expect(info.isStored, isTrue);
    expect(info.storedWithAuthorization, isTrue);
    expect((await stored(h))!.authorized, isTrue);
    expect(await h.cache.clearAuthorizedKeys(), [url]);
    expect(await stored(h), isNull);
  });

  test(
    'without authorized, an entry that replaces the response of an '
    'authorized request keeps its mark, and clearAuthorized removes it',
    () async {
      final h = Harness();
      addTearDown(h.close);
      h.respond(200, headers: fresh);
      await h.get(headers: authorized);
      expect((await stored(h))!.authorized, isTrue);
      final info = await put(h);
      expect(info.storedWithAuthorization, isTrue);
      final entry = (await stored(h))!;
      expect(entry.authorized, isTrue);
      expect(entry.size, 3);
      expect(await h.cache.clearAuthorizedKeys(), [url]);
      expect(await stored(h), isNull);
    },
  );

  for (final vary in ['accept-encoding', 'origin']) {
    test('without authorized, an entry put over the response of an '
        'authorized request with Vary: $vary keeps the mark, and a sign-out '
        'removes it too', () async {
      final h = Harness();
      addTearDown(h.close);
      h.respond(200, headers: {...fresh, 'vary': vary});
      await h.get(headers: authorized);
      final info = await put(h);
      expect(info.storedWithAuthorization, isTrue);
      expect((await h.cache.clearAuthorizedKeys()).toSet(), {url});
      expect(await h.cache.entries(), isEmpty);
      final next = await h.get(policy: CachePolicy.cacheOnly);
      expect(next.statusCode, 504);
    });
  }

  test('a response of an authorized request with Vary values that comes '
      'while a put is in progress gives that put the mark', () async {
    final h = Harness();
    addTearDown(h.close);
    h.respond(200, headers: {...fresh, 'vary': 'accept-encoding'});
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
    expect(info.storedWithAuthorization, isTrue);
    expect((await h.cache.clearAuthorizedKeys()).toSet(), {url});
    final next = await h.get(policy: CachePolicy.cacheOnly);
    expect(next.statusCode, 504);
  });

  test('a POST of an authorized request stored under the key gives a put no '
      'mark: no GET gets that response', () async {
    final h = Harness();
    addTearDown(h.close);
    h.respond(200, headers: fresh);
    final posted = await h.cache.post(
      Uri.parse(url),
      body: 'q',
      headers: authorized,
      cachePost: const CachePost(freshFor: Duration(minutes: 5)),
    );
    expect(posted.cacheInfo.storedWithAuthorization, isTrue);
    final info = await put(h);
    expect(info.storedWithAuthorization, isFalse);
    expect(await h.cache.clearAuthorizedKeys(), [url]);
    expect((await stored(h))!.size, 3);
  });

  test('without authorized, an entry that replaces one without the mark is '
      'not marked, and clearAuthorized leaves it', () async {
    final h = Harness();
    addTearDown(h.close);
    h.respond(200, headers: fresh);
    await h.get();
    final info = await put(h);
    expect(info.storedWithAuthorization, isFalse);
    expect(await h.cache.clearAuthorizedKeys(), isEmpty);
    expect((await stored(h))!.size, 3);
  });

  test('removed first, an entry is stored without the mark', () async {
    final h = Harness();
    addTearDown(h.close);
    await put(h, authorized: true);
    await h.cache.remove(url);
    final info = await put(h);
    expect(info.storedWithAuthorization, isFalse);
    expect((await stored(h))!.authorized, isFalse);
  });

  test('with AuthorizedStorage.none, an entry with the mark is not stored, '
      'and the cache says so', () async {
    final h = Harness(storeAuthorizedResponses: AuthorizedStorage.none);
    addTearDown(h.close);
    final info = await put(h, authorized: true);
    expect(info.isStored, isFalse);
    expect(info.notStoredReason, NotStoredReason.authorized);
    expect(info.cacheKey, url);
    expect(await stored(h), isNull);
    // One without the mark is stored.
    expect((await put(h)).isStored, isTrue);
  });

  test('in a shared cache, an entry with the mark is not stored', () async {
    final h = Harness(shared: true);
    addTearDown(h.close);
    final info = await put(h, authorized: true);
    expect(info.isStored, isFalse);
    expect(info.notStoredReason, NotStoredReason.authorized);
    expect(await stored(h), isNull);
  });

  test('putStream takes authorized too, and its body is not read when the '
      'entry is not stored', () async {
    final h = Harness(storeAuthorizedResponses: AuthorizedStorage.none);
    addTearDown(h.close);
    var cancelled = false;
    final body = StreamController<List<int>>(onCancel: () => cancelled = true);
    addTearDown(body.close);
    final info = await h.cache.putStream(
      url,
      body.stream,
      freshFor: const Duration(hours: 1),
      authorized: true,
    );
    expect(info.isStored, isFalse);
    await Future<void>.delayed(Duration.zero);
    expect(cancelled, isTrue);
  });

  for (final (name, signOut) in [
    ('clearAuthorized', (NetCache c) => c.clearAuthorized()),
    ('clear', (NetCache c) => c.clear()),
  ]) {
    test('an entry with the mark whose put was in progress when $name ran is '
        'not stored, as the response of an authorized request', () async {
      final h = Harness();
      addTearDown(h.close);
      final body = StreamController<List<int>>();
      final putting = h.cache.putStream(
        url,
        body.stream,
        freshFor: const Duration(hours: 1),
        authorized: true,
      );
      await settle();
      body.add([1, 2, 3]);
      await signOut(h.cache);
      unawaited(body.close());
      final info = await putting;
      expect(info.isStored, isFalse);
      expect(info.notStoredReason, NotStoredReason.authorized);
      expect(await stored(h), isNull);
    });

    test('an entry with the mark whose put was called in the same turn '
        'before $name is not stored, as the response of an authorized '
        'request', () async {
      final h = Harness();
      addTearDown(h.close);
      final putting = put(h, authorized: true);
      await signOut(h.cache);
      final info = await putting;
      expect(info.isStored, isFalse);
      expect(info.notStoredReason, NotStoredReason.authorized);
      expect(await stored(h), isNull);
    });

    test('an entry without the mark whose put was in progress when $name '
        'ran is stored, as before', () async {
      final h = Harness();
      addTearDown(h.close);
      final body = StreamController<List<int>>();
      final putting = h.cache.putStream(
        url,
        body.stream,
        freshFor: const Duration(hours: 1),
      );
      await settle();
      body.add([1, 2, 3]);
      await signOut(h.cache);
      unawaited(body.close());
      final info = await putting;
      expect(info.isStored, isTrue);
      expect((await stored(h))!.authorized, isFalse);
    });
  }

  test('an entry that the response of an authorized request replaced while '
      'its put was in progress keeps the mark', () async {
    final h = Harness();
    addTearDown(h.close);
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
    expect((await stored(h))!.authorized, isTrue);
    body.add([1, 2, 3]);
    unawaited(body.close());
    final info = await putting;
    expect(info.storedWithAuthorization, isTrue);
    final entry = (await stored(h))!;
    expect(entry.authorized, isTrue);
    expect(entry.size, 3);
    expect(await h.cache.clearAuthorizedKeys(), [url]);
  });
}
