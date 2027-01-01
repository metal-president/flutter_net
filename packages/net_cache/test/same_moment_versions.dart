// The setting of same_moment_versions_test.dart and its DiskStore and
// IndexedDbStore counterparts: a clock that stays still, so that every
// response arrives at the same moment, and a server that answers every
// request for one URL with the same body and the same ETag, telling the
// user of an authorized request in a header of its 200 (and of its 304,
// when asked).
import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:net_cache/net_cache.dart';
import 'package:net_cache/testing.dart';
import 'package:test/test.dart';

final _url = Uri.parse('https://example.com/picture');

Uri _other(int i) => Uri.parse('https://example.com/other$i');

/// A revalidation that the server holds until [release].
final class HeldRevalidation {
  final _arrived = Completer<void>();
  final _released = Completer<FakeResponse?>();

  /// Completes when the revalidation reached the server.
  Future<void> get arrived => _arrived.future;

  /// Lets the server answer it, with [answer] in place of its 304.
  void release([FakeResponse? answer]) => _released.complete(answer);
}

/// Adds the credentials of a user, as a client that signs in by itself does:
/// a response names the request that was sent.
final class AddingClient extends http.BaseClient {
  AddingClient(this._inner, this._user);

  final http.Client _inner;
  final String? Function() _user;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final sent = http.Request(request.method, request.url)
      ..headers.addAll({...request.headers, 'authorization': ?_user()});
    final response = await _inner.send(sent);
    return http.StreamedResponse(
      response.stream,
      response.statusCode,
      contentLength: response.contentLength,
      request: sent,
      headers: response.headers,
      reasonPhrase: response.reasonPhrase,
    );
  }
}

final class SameMoment {
  /// With a cache on [store] that keeps up to [memoryMaxBytes] of bodies
  /// in memory and stores authorized responses as
  /// [storeAuthorizedResponses] says, and responses with [cacheControl].
  /// With [userIn304], a 304 tells the user too. [shared] makes it a shared
  /// cache. With [clientAdds], the HTTP client adds the credentials of
  /// [signedIn], and only the responses tell the cache. With [ownBodies], each
  /// user gets a body and an ETag of their own. Its clock stands [after] that
  /// of the others.
  SameMoment(
    CacheStore store, {
    int memoryMaxBytes = 0,
    AuthorizedStorage storeAuthorizedResponses = AuthorizedStorage.store,
    String cacheControl = 'no-cache',
    bool userIn304 = false,
    bool shared = false,
    bool clientAdds = false,
    this.ownBodies = false,
    Duration after = Duration.zero,
  }) {
    final network = FakeNetwork()
      ..on(_url, (request) async {
        final user = request.headers['authorization'];
        final etag = ownBodies ? '"$user"' : '"1"';
        final headers = {'etag': etag, 'cache-control': cacheControl};
        if (request.headers['if-none-match'] == etag) {
          revalidations++;
          final held = _held;
          if (held != null) {
            _held = null;
            held._arrived.complete();
            if (await held._released.future case final answer?) return answer;
          }
          return FakeResponse(
            304,
            headers: {...headers, if (userIn304) 'x-user': ?user},
          );
        }
        downloads++;
        return FakeResponse.ok(
          bytesOf(user),
          headers: {...headers, 'x-user': ?user},
        );
      });
    for (var i = 0; i < 8; i++) {
      network.on(
        _other(i),
        (_) =>
            FakeResponse.ok(bytes, headers: {'cache-control': 'max-age=600'}),
      );
    }
    clock = FakeClock(DateTime.utc(2026, 12, 15, 12).add(after));
    cache = NetCache(
      store: store,
      client: clientAdds ? AddingClient(network, () => signedIn) : network,
      clock: clock.now,
      shared: shared,
      memoryMaxBytes: memoryMaxBytes,
      storeAuthorizedResponses: storeAuthorizedResponses,
      // Also in a browser, where the cache leaves them to it by default.
      conditionalRequests: true,
    );
  }

  late final NetCache cache;
  late final FakeClock clock;

  /// The user whose credentials the client adds.
  String? signedIn;

  /// Whether each user gets a body and an ETag of their own.
  final bool ownBodies;

  /// The body of every 200, but with [ownBodies].
  final bytes = utf8.encode('the same picture for everyone');

  /// The body of the 200 that [user] gets.
  List<int> bytesOf(String? user) =>
      ownBodies ? utf8.encode('the picture of $user') : bytes;

  /// How many revalidations the server answered or holds.
  var revalidations = 0;

  /// How many 200s the server gave.
  var downloads = 0;

  HeldRevalidation? _held;

  /// Makes the server hold the next revalidation.
  HeldRevalidation holdNextRevalidation() => _held = HeldRevalidation();

  /// A request for the URL, with the credentials of [user] if given.
  http.Request request({String? user, Uri? url}) =>
      http.Request('GET', url ?? _url)
        ..headers.addAll({'authorization': ?user});

  /// Requests of [user] whose credentials are in the headers, or come from a
  /// builder at once or later; or that the client adds, with [clientAdds].
  List<Future<({String? user, List<int> bytes})>> requestsOf(
    String user, {
    required bool clientAdds,
  }) => [
    if (clientAdds) ...[
      body(cache.send(request())),
      body(cache.send(request(), headersBuilder: () async => {'x-one': '1'})),
    ] else ...[
      body(cache.send(request(user: user))),
      for (final delay in const [Duration.zero, Duration(milliseconds: 5)])
        body(
          cache.send(
            request(),
            headersBuilder: () async {
              await Future<void>.delayed(delay);
              return {'authorization': user};
            },
          ),
        ),
    ],
  ];

  /// Reads the URL with the credentials of [user], or with none, and waits
  /// for its response to be stored.
  Future<void> read({String? user, CachePolicy? policy}) async {
    await body(
      cache.send(request(user: user), policy: policy ?? CachePolicy.standard),
    );
    await cache.flush();
  }

  /// Reads 8 other URLs with bodies of the same size: a cache that keeps
  /// up to 8 such bodies in memory then keeps none of the URL.
  Future<void> readOthers() async {
    for (var i = 0; i < 8; i++) {
      await body(cache.send(request(url: _other(i))));
    }
    await cache.flush();
  }

  /// The user that [response] tells, and its body.
  Future<({String? user, List<int> bytes})> body(
    Future<CachedStreamedResponse> response,
  ) async {
    final got = await response;
    return (
      user: got.headers['x-user'],
      bytes: await got.stream.expand((chunk) => chunk).toList(),
    );
  }
}

/// Reads the URL without credentials; then, while the server holds a
/// revalidation of it without credentials, revalidates it with those of
/// a, whose 304 (with [SameMoment.userIn304]) marks the response; then
/// lets the first 304 come, and signs out. The response stays marked, the
/// sign-out removes it, and the next request downloads it again.
Future<void> expectMarkKept(SameMoment world) async {
  final cache = world.cache;
  await world.read();
  final before = world.holdNextRevalidation();
  final first = cache.send(world.request());
  await before.arrived;
  await world.read(user: 'a');
  expect((await cache.entries()).single.authorized, isTrue);
  before.release();
  await world.body(first);
  await cache.flush();
  expect((await cache.entries()).single.authorized, isTrue);
  await cache.clearAuthorized();
  final (:user, :bytes) = await world.body(cache.send(world.request()));
  expect(user, isNull);
  expect(bytes, world.bytes);
  expect(world.revalidations, 2);
}

/// Reads the URL as [user]; then, while the server holds a revalidation of
/// that response, and with a read of it open, signs out if [signsOut], and
/// stores the response to a request of [other] in its place. [confirm] then
/// lets the 304 come, and ends the read. The revalidated response is
/// returned with headers of its own (nothing is after a sign-out), and the
/// one stored now stays as it was.
Future<void> expectOwnHeaders(
  SameMoment world, {
  required String? user,
  required String? other,
  required bool signsOut,
  required Future<void> Function(
    HeldRevalidation revalidation,
    Future<void> Function() read,
  )
  confirm,
}) async {
  final cache = world.cache;
  await world.read(user: user);
  // Its headers are read from the store.
  await world.readOthers();
  final before = world.holdNextRevalidation();
  final first = world.body(cache.send(world.request(user: user)));
  final ended = signsOut
      ? expectLater(first, throwsA(isA<NetCacheCancelledException>()))
      : null;
  await before.arrived;
  final reading = await cache.send(
    world.request(user: user),
    policy: CachePolicy.cacheOnly,
  );
  if (signsOut) await cache.clearAuthorized();
  await world.read(user: other, policy: CachePolicy.reload);
  await confirm(before, () => reading.stream.drain<void>());
  if (signsOut) {
    await ended;
  } else {
    final got = await first;
    expect(got.user, user);
    expect(got.bytes, world.bytes);
  }
  expect(world.downloads, 2);
  await cache.flush();
  final now = await cache.send(world.request(), policy: CachePolicy.cacheOnly);
  expect(now.headers['x-user'], other);
  expect(now.cacheInfo.storedWithAuthorization, other != null);
  await now.stream.drain<void>();
}
