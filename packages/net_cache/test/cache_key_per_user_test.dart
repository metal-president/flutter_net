// A cacheKey for each user, as the README shows it: which forms keep the
// responses of two users apart when nothing in their requests tells one from
// the other (the HTTP client adds the credentials by itself).
import 'dart:async';

import 'package:net_cache/net_cache.dart';
import 'package:net_cache/testing.dart';
import 'package:test/test.dart';

import 'helpers.dart';

void main() {
  late Harness h;
  late String signedIn;
  // What the answers wait for.
  Completer<void>? held;

  setUp(() {
    h = Harness();
    signedIn = 'A';
    held = null;
    h.serve((_) async {
      final user = signedIn;
      await held?.future;
      return FakeResponse(
        200,
        body: 'for $user',
        headers: {
          'date': httpDate(h.clock.now()),
          'cache-control': 'max-age=600, stale-while-revalidate=600',
        },
      );
    });
  });

  tearDown(() => h.close());

  Future<CachedResponse> ask(String user, String Function(String user) key) {
    signedIn = user;
    return h.cache.get(uri, cacheKey: key(user));
  }

  final apart = <String, String Function(String user)>{
    'the user in front': (user) => 'user-$user/me',
    'the user in front, with a #': (user) => '$user#$url',
    'the user in the path of a URL': (user) =>
        'https://example.com/users/$user/me',
  };
  for (final MapEntry(key: how, value: key) in apart.entries) {
    group(how, () {
      test('a stored response is that of its user', () async {
        expect((await ask('A', key)).body, 'for A');
        await h.cache.flush();
        expect((await ask('B', key)).body, 'for B');
        await h.cache.flush();
        expect((await ask('A', key)).body, 'for A');
        expect(h.requests, 2);
      });

      test('no request shares the download of another user', () async {
        final gate = held = Completer<void>();
        final a = ask('A', key);
        await settle();
        final b = ask('B', key);
        await settle();
        gate.complete();
        expect((await a).body, 'for A');
        expect((await b).body, 'for B');
      });

      test('a refresh in the background is that of its user', () async {
        await ask('A', key);
        await h.cache.flush();
        h.clock.advance(const Duration(minutes: 11));
        final gate = held = Completer<void>();
        expect((await ask('A', key)).cacheInfo.isStale, isTrue);
        await settle();
        await h.cache.clear();
        final b = h.cache.get(
          uri,
          cacheKey: key(signedIn = 'B'),
          policy: CachePolicy.revalidate,
        );
        await settle();
        gate.complete();
        expect((await b).body, 'for B');
        await settle();
        await h.cache.flush();
        expect((await ask('B', key)).body, 'for B');
        expect(h.requests, 3);
      });

      test('remove takes that of one user', () async {
        await ask('A', key);
        await ask('B', key);
        await h.cache.flush();
        await h.cache.remove(key('A'));
        expect(await h.cache.contains(key('A')), isFalse);
        expect(await h.cache.contains(key('B')), isTrue);
      });
    });
  }

  for (final background in [false, true]) {
    test('clearAuthorized as the user changes ends '
        '${background ? 'a refresh' : 'a request'} that waits for a '
        'connection', () async {
      final clock = FakeClock(DateTime.utc(2026, 3, 1, 12));
      var signedIn = 'A';
      Completer<void>? busy;
      final cache = NetCache(
        clock: clock.now,
        maxConnectionsPerHost: 1,
        logLevel: LogLevel.none,
        client: FakeNetwork(
          fallback: (request) async {
            // What the client adds as it sends the request.
            final user = signedIn;
            if (request.url.path == '/large') await busy!.future;
            return FakeResponse.ok(
              'for $user',
              headers: {
                'date': httpDate(clock.now()),
                'cache-control': 'max-age=60, stale-while-revalidate=6000',
              },
            );
          },
        ),
      );
      addTearDown(cache.close);
      Future<String> ask(String user) =>
          cache.get(uri, cacheKey: 'user-$user/me').then((r) => r.body);
      if (background) {
        expect(await ask('A'), 'for A');
        await cache.flush();
        clock.advance(const Duration(minutes: 5));
      }
      busy = Completer<void>();
      final large = cache.get(uri.resolve('/large'));
      await settle();
      final waiting = ask('A');
      final ended = background
          ? expectLater(waiting, completion('for A'))
          : expectLater(waiting, throwsA(isA<NetCacheCancelledException>()));
      await settle();
      signedIn = 'B';
      await cache.clearAuthorized();
      busy.complete();
      await large;
      await ended;
      await settle();
      await cache.flush();
      expect(await ask('B'), 'for B');
      signedIn = 'A';
      expect(await ask('A'), 'for A');
    });
  }

  test('the # of a key that is a URL, and what comes after it, are not part '
      'of the key: a user there keeps nothing apart', () async {
    String key(String user) => '$url#$user';
    final a = await ask('A', key);
    expect(a.cacheInfo.cacheKey, url);
    await h.cache.flush();
    final b = await ask('B', key);
    expect(b.cacheInfo.cacheKey, url);
    expect(h.requests, 1);
    await h.cache.remove(key('A'));
    expect(await h.cache.contains(key('B')), isFalse);
  });
}
