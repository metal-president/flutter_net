// Requests that are found to be authorized only after they were made: by the
// headers that a builder returned, or by those with which the HTTP client
// sent the request again, or sent it to the target of a redirect, as its
// response tells. They are authorized requests from then on: the response is
// marked, a sign-out removes it, and one that arrives after a sign-out is
// not kept, nor given to a request made after it.
import 'dart:async';

import 'package:http/http.dart' as http;
import 'package:http/retry.dart';
import 'package:net_cache/net_cache.dart';
import 'package:net_cache/testing.dart';
import 'package:test/test.dart';

import 'helpers.dart';

/// How the credentials come to the request.
enum _Later {
  /// The client sends it again with them after a 401.
  after401,

  /// The client sends it again after a failure, with other headers.
  onRetry,

  /// The client follows a redirect, and adds them for its target.
  onRedirect,

  /// The builder of the app returns them: it did not for a request before
  /// this one, which got a 401.
  builder,
}

final _target = Uri.parse('https://example.com/target');

/// Follows redirects itself, with credentials for the target.
final class _FollowingClient extends http.BaseClient {
  _FollowingClient(this.inner, this.credentials);

  final http.Client inner;
  final String Function() credentials;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final response = await inner.send(request);
    final location = response.headers['location'];
    if (response.statusCode != 302 || location == null) return response;
    await response.stream.drain<void>();
    return inner.send(
      http.Request('GET', Uri.parse(location))
        ..headers['authorization'] = credentials(),
    );
  }
}

void main() {
  for (final later in _Later.values) {
    late Harness h;
    late http.Client client;
    late String user;
    // What the answer to the request of user A waits for.
    Completer<void>? held;

    setUp(() {
      h = Harness();
      user = 'A';
      held = null;
      Future<FakeResponse> answer(http.BaseRequest request) async {
        final given = request.headers['authorization'];
        if (later == _Later.onRetry && request.headers['x-again'] == null) {
          return FakeResponse(503);
        }
        if (later == _Later.onRedirect && request.url == uri) {
          return FakeResponse(302, headers: {'location': '$_target'});
        }
        if (given == null) return FakeResponse(401);
        if (given == 'Bearer A') await held?.future;
        return FakeResponse(
          200,
          body: 'for $given',
          headers: {
            'date': httpDate(h.clock.now()),
            'cache-control': 'max-age=600',
          },
        );
      }

      h
        ..serve(answer)
        ..serve(answer, '$_target');
      client = switch (later) {
        _Later.after401 || _Later.onRetry => RetryClient(
          h.network,
          retries: 1,
          when: (response) => const {401, 503}.contains(response.statusCode),
          delay: (_) => Duration.zero,
          onRetry: (request, _, _) => request.headers.addAll({
            'authorization': 'Bearer $user',
            'x-again': 'yes',
          }),
        ),
        _Later.onRedirect => _FollowingClient(h.network, () => 'Bearer $user'),
        _Later.builder => h.network,
      };
    });

    tearDown(() => h.close());

    // Both users call it in the same way.
    Future<CachedResponse> get() async {
      final asker = user;
      var signedIn = false;
      Future<CachedResponse> send() => h.cache.get(
        uri,
        client: client,
        headersBuilder: later == _Later.builder
            ? () async => {if (signedIn) 'authorization': 'Bearer $asker'}
            : null,
      );
      if (later == _Later.builder) {
        expect((await send()).statusCode, 401);
        signedIn = true;
      }
      return send();
    }

    test(
      '${later.name}: the response is that of an authorized request',
      () async {
        expect((await get()).body, 'for Bearer A');
        await h.cache.flush();
        expect((await h.cache.entries()).single.authorized, isTrue);
        expect(await h.cache.clearAuthorized(), 1);
        expect(await h.cache.contains(uri), isFalse);
      },
    );

    test('${later.name}: a sign-out ends what comes after it', () async {
      final gate = held = Completer<void>();
      final before = get();
      await settle();
      await h.cache.clearAuthorized();
      user = 'B';
      gate.complete();
      expect((await before).body, 'for Bearer A');
      await h.cache.flush();
      expect(await h.cache.contains(uri), isFalse);
      expect((await get()).body, 'for Bearer B');
    });

    test('${later.name}: a request made after a sign-out does not get the '
        'answer to one made before it', () async {
      final gate = held = Completer<void>();
      final before = get();
      await settle();
      await h.cache.clearAuthorized();
      user = 'B';
      final after = get();
      await settle();
      gate.complete();
      expect((await before).body, 'for Bearer A');
      expect((await after).body, 'for Bearer B');
      await h.cache.flush();
      expect((await h.cache.get(uri)).body, 'for Bearer B');
    });
  }

  group('credentials that the client added, as the response tells:', () {
    // Whether the response is stored, and is that of an authorized request
    // then: null when it is not stored.
    Future<bool?> stored({
      AuthorizedStorage storage = AuthorizedStorage.store,
      bool shared = false,
      String cacheControl = 'max-age=600',
      AuthorizedRequestTest isAuthorized = hasCredentialHeaders,
    }) async {
      final h = Harness(
        storeAuthorizedResponses: storage,
        shared: shared,
        isAuthorized: isAuthorized,
      );
      addTearDown(h.close);
      h.serve(
        (request) => request.headers['authorization'] == null
            ? FakeResponse(401)
            : FakeResponse(
                200,
                headers: {
                  'date': httpDate(h.clock.now()),
                  'cache-control': cacheControl,
                },
              ),
      );
      final client = RetryClient(
        h.network,
        when: (response) => response.statusCode == 401,
        delay: (_) => Duration.zero,
        onRetry: (request, _, _) =>
            request.headers['authorization'] = 'Bearer the-app',
      );
      expect((await h.cache.get(uri, client: client)).statusCode, 200);
      await h.cache.flush();
      return (await h.cache.entries()).firstOrNull?.authorized;
    }

    // It counts the credentials of a user, and not those that the app has
    // for every user.
    bool ofUser(Map<String, String> headers) =>
        hasCredentialHeaders(headers) &&
        headers['authorization'] != 'Bearer the-app';

    test('storeAuthorizedResponses applies to them', () async {
      expect(await stored(), isTrue);
      expect(await stored(storage: AuthorizedStorage.memoryOnly), isTrue);
      expect(await stored(storage: AuthorizedStorage.none), isNull);
    });

    test('a shared cache stores the response with public, s-maxage or '
        'must-revalidate', () async {
      expect(await stored(shared: true), isNull);
      for (final allowed in const [
        'public, max-age=600',
        's-maxage=600',
        'max-age=600, must-revalidate',
      ]) {
        expect(await stored(shared: true, cacheControl: allowed), isFalse);
      }
    });

    test('an isAuthorized that tells false for them keeps the response '
        'one of a request without', () async {
      expect(await stored(isAuthorized: ofUser), isFalse);
      expect(
        await stored(storage: AuthorizedStorage.none, isAuthorized: ofUser),
        isFalse,
      );
      expect(await stored(shared: true, isAuthorized: ofUser), isFalse);
    });
  });

  test('a 304 to a request that became an authorized one: its headers are '
      'not for a request made after a sign-out', () async {
    var user = 'A';
    Completer<void>? held;
    var locked = false;
    final h = Harness();
    addTearDown(h.close);
    h.serve((request) async {
      final given = request.headers['authorization'];
      if (locked && given == null) return FakeResponse(401);
      if (given == 'Bearer A') await held?.future;
      return FakeResponse(
        given == null ? 200 : 304,
        body: 'body',
        headers: {
          'date': httpDate(h.clock.now()),
          'cache-control': 'max-age=600',
          'etag': '"1"',
          'x-user': '$given',
        },
      );
    });
    final client = RetryClient(
      h.network,
      when: (response) => response.statusCode == 401,
      delay: (_) => Duration.zero,
      onRetry: (request, _, _) =>
          request.headers['authorization'] = 'Bearer $user',
    );
    await h.get();
    await h.cache.flush();
    locked = true;
    Future<CachedResponse> revalidate() =>
        h.cache.get(uri, client: client, policy: CachePolicy.revalidate);

    final gate = held = Completer<void>();
    final before = expectLater(
      revalidate(),
      throwsA(isA<NetCacheCancelledException>()),
    );
    await settle();
    await h.cache.clearAuthorized();
    user = 'B';
    final after = revalidate();
    await settle();
    gate.complete();
    await before;
    expect((await after).headers['x-user'], 'Bearer B');
    await h.cache.flush();
    expect((await h.cache.entries()).single.headers['x-user'], 'Bearer B');
  });

  for (final waits in [false, true]) {
    test('credentials of a builder, with an isAuthorized that answers by the '
        'state of the app: once the user signed out, nothing of the response '
        'is kept${waits ? ' (the builder was still building)' : ''}', () async {
      String? user = 'A';
      final building = Completer<void>();
      final arrived = Completer<void>();
      final answers = Completer<void>();
      if (!waits) building.complete();
      final h = Harness(
        isAuthorized: (headers) =>
            user != null && headers.containsKey('authorization'),
      );
      addTearDown(h.close);
      h.serve((request) async {
        final given = request.headers['authorization'];
        if (given != null) {
          arrived.complete();
          await answers.future;
        }
        return FakeResponse(
          200,
          body: 'for $given',
          headers: {
            'date': httpDate(h.clock.now()),
            'cache-control': 'max-age=600',
          },
        );
      });
      final before = h.cache.get(
        uri,
        headersBuilder: () async {
          await building.future;
          return {'authorization': 'Bearer A'};
        },
      );
      final ended = waits
          ? expectLater(before, throwsA(isA<NetCacheCancelledException>()))
          : before;
      waits ? await settle() : await arrived.future;
      user = null;
      await h.cache.clearAuthorized();
      building.isCompleted ? answers.complete() : building.complete();
      await ended;
      await h.cache.flush();
      expect(await h.cache.entries(), isEmpty);
      expect((await h.cache.get(uri)).body, 'for null');
    });
  }

  test('isAuthorized that throws: the request counts as an authorized one, '
      'and its caller gets the response', () async {
    final logged = <NetLogRecord>[];
    final h = Harness(
      isAuthorized: (headers) => throw StateError('$headers'),
      onLog: logged.add,
    );
    addTearDown(h.close);
    h.serve(
      (_) => FakeResponse(
        200,
        body: 'body',
        headers: {
          'date': httpDate(h.clock.now()),
          'cache-control': 'max-age=600',
        },
      ),
    );
    final response = await h.get(headers: {'x-session': 'secret'});
    expect(response.body, 'body');
    await h.cache.flush();
    expect((await h.cache.entries()).single.authorized, isTrue);
    // Told, without what the exception says: it can hold a header.
    expect(logged, isNotEmpty);
    expect(
      logged.map((record) => '$record ${record.error}').join(),
      isNot(contains('secret')),
    );
    await h.cache.clearAuthorized();
    expect(await h.cache.contains(uri), isFalse);
  });
}
