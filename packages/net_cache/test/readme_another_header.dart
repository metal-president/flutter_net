// An app whose credentials are in another header than `Authorization` and
// `Cookie`, and whose earlier version passed no isAuthorized that counts it:
// "What an earlier version of the app stored" of the README.
import 'package:net_cache/net_cache.dart';
import 'package:net_cache/testing.dart';
import 'package:test/test.dart';

final _me = Uri.parse('https://example.com/me');

bool Function(Map<String, String>) _counts(String name) =>
    (headers) =>
        hasCredentialHeaders(headers) ||
        headers.keys.any((header) => header.toLowerCase() == name);

/// Tests such an app with [open], which opens the store of a directory (or of
/// a database), and with [remove], which removes one as the README tells.
void testAnotherHeader(
  String description,
  CacheStore Function(String directory) open,
  Future<void> Function(String directory) remove,
) {
  NetCache cacheOf(
    String directory,
    bool Function(Map<String, String>)? isAuthorized,
  ) {
    final client = FakeNetwork(
      fallback: (request) => FakeResponse.ok(
        'of ${request.headers['x-api-key']}',
        headers: {'cache-control': 'max-age=600'},
      ),
    );
    return isAuthorized == null
        ? NetCache(store: open(directory), client: client)
        : NetCache(
            store: open(directory),
            client: client,
            isAuthorized: isAuthorized,
          );
  }

  Future<String> ask(NetCache cache, String user) async =>
      (await cache.get(_me, headers: {'X-Api-Key': user})).body;

  group(description, () {
    for (final (before, earlier) in [
      ('no isAuthorized', null),
      ('one that counts another name', _counts('x-token')),
    ]) {
      /// What the next user gets, when the new version uses [directory].
      Future<String> next(String directory) async {
        final old = cacheOf('old', earlier);
        expect(await ask(old, 'A'), 'of A');
        await old.flush();
        await old.close();

        if (directory != 'old') await remove('old');
        final cache = cacheOf(directory, _counts('x-api-key'));
        expect(await ask(cache, 'A'), 'of A');
        await cache.flush();
        await cache.clearAuthorized();
        final got = await ask(cache, 'B');
        await cache.close();
        return got;
      }

      test('$before before: another directory', () async {
        expect(await next('new'), 'of B');
        final left = open('old');
        expect(await left.entries(), isEmpty);
        await left.close();
      });

      // Why it takes another one: a mark is given when a response is stored.
      test('$before before: a response keeps the mark it got', () async {
        expect(await next('old'), 'of A');
      });
    }

    test('isAuthorized from the first version on', () async {
      final cache = cacheOf('new', _counts('x-api-key'));
      for (final user in ['A', 'B', 'A']) {
        expect(await ask(cache, user), 'of $user');
        await cache.flush();
        await cache.clearAuthorized();
      }
      await cache.close();
    });
  });
}
