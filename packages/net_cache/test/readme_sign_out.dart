import 'dart:async';

import 'package:http/http.dart' as http;
import 'package:net_cache/net_cache.dart';
import 'package:net_cache/testing.dart';
import 'package:test/test.dart';

/// Makes the store of [user], with the `onError` of the app.
typedef StoreOf = CacheStore Function(
  String user,
  void Function(Object error, StackTrace trace) onError,
);

/// An app with a cache for each user: its HTTP client adds the credentials, and
/// each user has a cache and a client of their own. A is signed in when it
/// starts.
class CookieApp {
  /// Creates the app, whose caches use the stores of [store]. With [browser],
  /// all of its clients share the cookies.
  CookieApp(this.store, {this.browser = false, this.endsRequests = true}) {
    addTearDown(() => cache.close());
  }

  StoreOf store;
  final bool browser;

  /// Whether the clients end a request when its `abortTrigger` completes.
  final bool endsRequests;

  /// The user of the cookies of the browser.
  String? cookie = 'A';

  late NetCache cache = openCache('A');

  /// The `Cache-Control` of the responses.
  var cacheControl = 'max-age=600';

  /// What was sent: the user, the method and the path.
  final sent = <String>[];

  /// Completed when the server answers the requests to `/slow`. (Those of A
  /// to `/busy` get a 503.)
  final answer = Completer<void>();

  Future<FakeResponse> respond(http.BaseRequest request, String? user) async {
    sent.add('$user ${request.method} ${request.url.path}');
    if (request.url.path == '/slow') await answer.future;
    if (request.url.path == '/busy' && user == 'A') return FakeResponse(503);
    return FakeResponse.ok(
      'of $user',
      headers: {'cache-control': cacheControl},
    );
  }

  /// Whether the last clear left something.
  var incomplete = false;

  void onError(Object error, StackTrace stackTrace) {
    if (error is NetCacheStoreException && error.incompleteClear != null) {
      incomplete = true;
    }
  }

  NetCache openCache(String? user) => NetCache(
    client: _Cookies(this, user),
    store: store(user ?? 'nobody', onError),
    isAuthorized: (_) => true,
    onError: onError,
    maxConnectionsPerHost: 1,
    retry: const RetryOptions(
      maxRetries: 2,
      // Much longer than it takes until a sign-out.
      baseDelay: Duration(seconds: 1),
      retryPutAndDelete: true,
      retryWithIdempotencyKey: true,
    ),
    logLevel: LogLevel.none,
  );

  /// The user of [cache], or null for nobody.
  String? cacheUser = 'A';

  Future<void> last = Future.value();

  Future<T> inTurn<T>(Future<T> Function() call) {
    final result = last.then((_) => call());
    last = result.then((_) {}, onError: (_) {});
    return result;
  }

  /// The sign-out, after the session has ended: whether the next
  /// user can sign in.
  Future<bool> signOut() {
    cookie = null;
    return inTurn(() async {
      incomplete = false;
      try {
        await cache.clear();
      } catch (_) {
        return false;
      }
      if (incomplete) return false;
      await changeTo(null);
      return true;
    });
  }

  /// The call at a sign-in, and when the app starts with a user
  /// who is signed in.
  Future<void> signedIn(String user) => inTurn(() {
    cookie = user;
    return changeTo(user);
  });

  /// (What others left is deleted in readme_per_user.dart, and in
  /// readme_sign_out_web_test.dart.)
  Future<void> changeTo(String? user) async {
    if (user == cacheUser) return;
    try {
      await cache.close();
    } catch (_) {
      // It has closed all the same.
    }
    cache = openCache(user);
    cacheUser = user;
  }

  /// The body, or the exception, of a request with [method] to [url].
  Future<Object> ask(
    String method,
    Uri url, {
    Future<Map<String, String>> Function()? headersBuilder,
  }) => cache
      .send(
        http.Request(method, url)..headers['idempotency-key'] = '1',
        headersBuilder: headersBuilder,
      )
      .then<Object>((response) => response.stream.bytesToString())
      .onError<Object>((error, _) => error);
}

/// An HTTP client that keeps the cookie of its user, which each response sets
/// again.
class _Cookies extends http.BaseClient {
  _Cookies(this.app, this._cookie);

  final CookieApp app;
  String? _cookie;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final user = app.browser ? app.cookie : _cookie;
    final network = FakeNetwork(
      fallback: (request) => app.respond(request, user),
    );
    // A copy without the trigger, as a client can send one.
    final sent = app.endsRequests
        ? request
        : (http.Request(request.method, request.url)
            ..headers.addAll(request.headers));
    final response = await network.send(sent);
    if (!app.browser) _cookie = user;
    return response;
  }
}

/// The tests of requests that wait while the app signs out, with [store].
void testRequestsThatWait(String name, StoreOf store) {
  final url = Uri.parse('https://example.com/me');
  for (final (method, browser) in [
    for (final method in ['GET', 'PUT', 'POST', 'PATCH', 'DELETE'])
      (method, true),
    ('GET', false),
    ('PUT', false),
  ]) {
    for (final waits in [
      'a connection',
      'a retry',
      if (method == 'GET') 'its headers',
    ]) {
      test('$name: a $method that waits for $waits'
          '${browser ? '' : ', with cookies for each user'}', () async {
        final app = CookieApp(store, browser: browser);
        final path = url.replace(path: waits == 'a retry' ? '/busy' : '/me');
        final headers = Completer<Map<String, String>>();
        if (waits == 'a connection') {
          app.ask('GET', url.replace(path: '/slow')).ignore();
          while (app.sent.isEmpty) {
            await Future<void>.delayed(const Duration(milliseconds: 1));
          }
        }
        final asked = app.ask(
          method,
          path,
          headersBuilder: waits == 'its headers' ? () => headers.future : null,
        );
        while (waits == 'a retry' && app.sent.isEmpty) {
          await Future<void>.delayed(const Duration(milliseconds: 1));
        }
        await pumpEventQueue();

        expect(await app.signOut(), isTrue);
        await app.signedIn('B');
        app.answer.complete();
        headers.complete({'x-from': 'A'});
        // A retry can come before the cache closes: nobody is signed in then.
        expect(
          await asked,
          anyOf([
            isA<NetCacheCancelledException>(),
            if (waits == 'a retry' && method != 'GET') ...['of null', ''],
          ]),
        );
        // Longer than a retry waits.
        await Future<void>.delayed(
          Duration(milliseconds: waits == 'a retry' ? 1700 : 200),
        );
        expect(app.sent.where((s) => s.startsWith('B')), isEmpty);
        expect(await app.ask('GET', path), 'of B');
        expect(await app.ask('GET', path), 'of B');
      });
    }
  }
}

/// The tests of another tab that shows the user who signs out, with [store]:
/// another cache, which the tab clears and closes before it loads the page
/// again. When it does not, its request that waits is sent for the next user,
/// and it returns what the user before stored.
void testAnotherTab(String name, StoreOf store, {required bool shared}) {
  final page = Uri.parse('https://example.com/page');
  for (final loadsAgain in [true, false]) {
    test('$name: another tab, which closes its cache and loads again: '
        '$loadsAgain', () async {
      final tab = CookieApp(store, browser: true);
      final other = CookieApp(store, browser: true);
      expect(await other.ask('GET', page), 'of A');
      other.ask('GET', page.replace(path: '/slow')).ignore();
      while (other.sent.length < 2) {
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }
      final put = other.ask('PUT', page.replace(path: '/me'));
      await pumpEventQueue();

      other.cookie = null;
      expect(await tab.signOut(), isTrue);
      if (loadsAgain) {
        await other.cache.clear();
        await other.cache.close();
      }
      await tab.signedIn('B');
      other.cookie = 'B';
      other.answer.complete();
      expect(
        await put,
        loadsAgain ? isA<NetCacheCancelledException>() : 'of B',
      );
      expect(other.sent.where((s) => s.contains('PUT')), [
        if (!loadsAgain) 'B PUT /me',
      ]);
      if (loadsAgain) {
        // The page after it was loaded again.
        final again = CookieApp(store, browser: true);
        await again.signedIn('B');
        expect(await again.ask('GET', page), 'of B');
      } else {
        // An `IndexedDbStore` learns of the clear.
        expect(await other.ask('GET', page), shared ? 'of B' : 'of A');
      }
      expect(await tab.ask('GET', page), 'of B');
    });
  }
}

/// The tests of what one user leaves, and the next one does not get, with
/// [store]: a late response, and a session that ends without a sign-out.
void testUsersApart(String name, StoreOf store) {
  final me = Uri.parse('https://example.com/me');
  for (final endsRequests in [true, false]) {
    for (final method in ['GET', 'PUT']) {
      test(
        '$name: a response to a $method that comes after the next user '
        'signed in, with a client that ends requests: $endsRequests',
        () async {
          final app = CookieApp(store, endsRequests: endsRequests);
          expect(await app.ask('GET', me), 'of A');
          final asked = app.ask(method, me.replace(path: '/slow'));
          while (app.sent.length < 2) {
            await Future<void>.delayed(const Duration(milliseconds: 1));
          }
          expect(await app.signOut(), isTrue);
          expect(await app.ask('GET', me), 'of null');
          await app.signedIn('B');
          expect(await app.ask('GET', me), 'of B');
          app.answer.complete();
          expect(await asked, isA<NetCacheCancelledException>());
          await pumpEventQueue();
          app.sent.clear();
          expect(await app.ask('GET', me), 'of B');
          expect(await app.ask('GET', me.replace(path: '/slow')), 'of B');
          expect(app.sent, ['B GET /slow']);
        },
      );
    }
  }

  test('$name: a request that waits, and another user without a sign-out '
      'before', () async {
    final app = CookieApp(store, browser: true);
    app.ask('GET', me.replace(path: '/slow')).ignore();
    while (app.sent.isEmpty) {
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
    final asked = app.ask('PUT', me);
    await pumpEventQueue();
    await app.signedIn('B');
    app.answer.complete();
    expect(await asked, isA<NetCacheCancelledException>());
    expect(await app.ask('GET', me), 'of B');
    expect(app.sent, ['A GET /slow', 'B GET /me']);
  });

  test('$name: another user, without a sign-out before', () async {
    final app = CookieApp(store);
    expect(await app.ask('GET', me), 'of A');
    await app.signedIn('B');
    expect(await app.ask('GET', me), 'of B');
    // Another cache of A that goes on, as in a tab that was stopped.
    final late = CookieApp(store);
    expect(await late.ask('GET', me.replace(path: '/late')), 'of A');
    expect(await app.ask('GET', me.replace(path: '/late')), 'of B');
    await late.cache.close();
    expect(await app.signOut(), isTrue);
    // What came while nobody was signed in is not for the next user.
    expect(await app.ask('GET', me), 'of null');
    await app.signedIn('B');
    expect(await app.ask('GET', me), 'of B');
  });
}
