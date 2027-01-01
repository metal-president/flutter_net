// NetImage.clearAuthorized and NetImage.clearAll sign out of every cache in
// steps. A public request that the app makes with one of these caches once it
// called them, without waiting for them, gets its response, whichever step
// runs. An authorized one can end: it gets its response once they have
// returned. One that the app made before ends.
import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:net_cache/io.dart';
import 'package:net_cache/net_cache.dart';
import 'package:net_cache/testing.dart';
import 'package:net_image/net_image.dart';
import 'package:net_image/src/global.dart';

final _url = Uri.parse('https://example.com/me');

/// The calls of an app that signs a user out, all at once, for [cache] and
/// the other caches.
final _signOuts = <String, List<Future<void>> Function(NetCache cache)>{
  'clearAuthorized': (_) => [NetImage.clearAuthorized()],
  'clearAll': (_) => [NetImage.clearAll()],
  'clearAuthorized twice': (_) => [
    NetImage.clearAuthorized(),
    NetImage.clearAuthorized(),
  ],
  'clearAuthorized and that of the cache': (cache) => [
    NetImage.clearAuthorized(),
    cache.clearAuthorized(),
  ],
  'clearAuthorized of the cache and clearAll': (cache) => [
    cache.clearAuthorized(),
    NetImage.clearAll(),
  ],
};

void main() {
  tearDown(NetImageGlobals.reset);

  for (final MapEntry(key: how, value: signOut) in _signOuts.entries) {
    test(
      '$how: public requests made while it runs get their responses, and '
      'authorized ones once it has returned, through each of two caches',
      () async {
        final root = await Directory.systemTemp.createTemp('net_image_steps');
        addTearDown(() => root.delete(recursive: true));
        final caches = [
          for (final store in [
            DiskStore(root, maxBytes: 1 << 20),
            MemoryStore(maxBytes: 1 << 20),
          ])
            NetCache(
              store: store,
              client: FakeNetwork(
                fallback: (request) => FakeResponse.ok(
                  'of ${request.headers['authorization']}',
                  headers: {
                    'cache-control': 'max-age=600',
                    'x-user': 'of ${request.headers['authorization']}',
                  },
                ),
              ),
              logLevel: LogLevel.none,
            ),
        ];
        NetImage.defaultCache = caches.first;
        NetImage.memoryCache = caches.last;
        for (final cache in caches) {
          addTearDown(cache.close);
          for (var i = 0; i < 10; i++) {
            await cache.get(
              _url.resolve('/$i'),
              headers: {'authorization': 'a'},
            );
          }
          await cache.flush();
        }

        // The headers of every request come once the sign-out has ended.
        final headers = Completer<void>();
        Future<String> ask(NetCache cache, String? user) => cache
            .get(
              _url,
              policy: CachePolicy.reload,
              headersBuilder: () async {
                await headers.future;
                return {'authorization': ?user};
              },
            )
            .then(
              (response) {
                expect(response.headers['x-user'], response.body);
                return response.body;
              },
              onError: (Object error) =>
                  error is NetCacheCancelledException ? 'cancelled' : '$error',
            );

        List<Future<String>> all(String user) => [
          for (final cache in caches)
            for (final who in [user, null]) ask(cache, who),
        ];
        final before = all('a');
        await pumpEventQueue();
        var ended = false;
        final calls = signOut(caches.first).wait;
        calls.whenComplete(() => ended = true).ignore();
        final during = <Future<String>>[];
        do {
          during.addAll(all('b'));
          await Future<void>.delayed(Duration.zero);
        } while (!ended);
        await calls;
        final after = all('b');
        headers.complete();
        expect(await before.wait, everyElement('cancelled'));
        final got = await during.wait;
        for (var i = 0; i < got.length; i += 2) {
          expect(got[i], anyOf('cancelled', 'of b'));
          expect(got[i + 1], 'of null');
        }
        expect((await after.wait).toSet(), {'of b', 'of null'});
      },
    );
  }
}
