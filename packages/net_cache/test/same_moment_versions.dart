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
  final _released = Completer<void>();

  /// Completes when the revalidation reached the server.
  Future<void> get arrived => _arrived.future;

  /// Lets the server answer it.
  void release() => _released.complete();
}

final class SameMoment {
  /// With a cache on [store] that keeps up to [memoryMaxBytes] of bodies
  /// in memory and stores authorized responses as
  /// [storeAuthorizedResponses] says, and responses with [cacheControl].
  /// With [userIn304], a 304 tells the user too.
  SameMoment(
    CacheStore store, {
    int memoryMaxBytes = 0,
    AuthorizedStorage storeAuthorizedResponses = AuthorizedStorage.store,
    String cacheControl = 'no-cache',
    bool userIn304 = false,
  }) {
    final network = FakeNetwork()
      ..on(_url, (request) async {
        final headers = {'etag': '"1"', 'cache-control': cacheControl};
        final user = request.headers['authorization'];
        if (request.headers['if-none-match'] == '"1"') {
          revalidations++;
          final held = _held;
          if (held != null) {
            _held = null;
            held._arrived.complete();
            await held._released.future;
          }
          return FakeResponse(
            304,
            headers: {...headers, if (userIn304) 'x-user': ?user},
          );
        }
        return FakeResponse.ok(bytes, headers: {...headers, 'x-user': ?user});
      });
    for (var i = 0; i < 8; i++) {
      network.on(
        _other(i),
        (_) =>
            FakeResponse.ok(bytes, headers: {'cache-control': 'max-age=600'}),
      );
    }
    cache = NetCache(
      store: store,
      client: network,
      clock: FakeClock(DateTime.utc(2026, 12, 15, 12)).now,
      memoryMaxBytes: memoryMaxBytes,
      storeAuthorizedResponses: storeAuthorizedResponses,
      // Also in a browser, where the cache leaves them to it by default.
      conditionalRequests: true,
    );
  }

  late final NetCache cache;

  /// The body of every 200.
  final bytes = utf8.encode('the same picture for everyone');

  /// How many revalidations the server answered or holds.
  var revalidations = 0;

  HeldRevalidation? _held;

  /// Makes the server hold the next revalidation.
  HeldRevalidation holdNextRevalidation() => _held = HeldRevalidation();

  /// A request for the URL, with the credentials of [user] if given.
  http.Request request({String? user, Uri? url}) =>
      http.Request('GET', url ?? _url)
        ..headers.addAll({'authorization': ?user});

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
