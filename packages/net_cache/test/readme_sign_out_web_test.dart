// The steps of a sign-out with an IndexedDbStore: a cache for each user, and a
// page that loads again at any moment of them.
@TestOn('browser')
library;

import 'dart:async';

import 'package:net_cache/web.dart';
import 'package:test/test.dart';

import 'readme_sign_out.dart';

var _databases = 0;

void main() {
  late String name;

  setUp(() {
    name = 'steps_${DateTime.now().microsecondsSinceEpoch}_${_databases++}';
  });

  IndexedDbStore store(
    String user,
    void Function(Object, StackTrace) onError,
  ) => IndexedDbStore(
    name: '${name}_$user',
    maxBytes: 1 << 20,
    flushDelay: Duration.zero,
    onError: onError,
  );

  testRequestsThatWait('IndexedDbStore', store);

  // The page before goes on for a moment: another cache on the database.
  for (var turns = -1; turns < 40; turns += turns < 0 ? 1 : 2) {
    test(
      'a page that loads again ${turns < 0 ? 'before' : '$turns turns after'}'
      ' the sign-out starts, and the next user signs in',
      () async {
        final urls = [
          for (var i = 0; i < 5; i++) Uri.parse('https://example.com/$i'),
        ];
        final app = CookieApp(store);
        for (final url in urls) {
          expect(await app.ask('GET', url), 'of A');
        }
        await app.cache.flush();
        final before = turns < 0 ? null : app.signOut();
        for (var i = 0; i < turns; i++) {
          await Future<void>.delayed(Duration.zero);
        }

        final again = CookieApp(store);
        await again.signedIn('B');
        for (final url in urls) {
          expect(await again.ask('GET', url), 'of B');
        }
        await before;
        for (final url in urls) {
          expect(await again.ask('GET', url), 'of B');
        }
      },
    );
  }

  testAnotherTab('IndexedDbStore', store, shared: true);

  testUsersApart('IndexedDbStore', store);
}
