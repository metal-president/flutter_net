// A request (and a peek, or entries()) that comes while a sign-out
// removes the responses of the user before waits for that removal before
// it reads the store, for `responseTimeout` + `idleTimeout` at most: after
// that, it reads nothing of the store, and goes to the network.
import 'dart:async';

import 'package:net_cache/net_cache.dart';
import 'package:net_cache/testing.dart';
import 'package:test/test.dart';

const _a = {'authorization': 'Bearer A'};
const _b = {'authorization': 'Bearer B'};
final _url = Uri.parse('https://example.com/me');

/// A store in memory whose removals of an entry wait at [gate] while it
/// is set.
final class _Gated extends CacheStore {
  final inner = MemoryStore(maxBytes: 1 << 20);
  Completer<void>? gate;
  final reached = Completer<void>();

  @override
  int get maxBytes => inner.maxBytes;
  @override
  int? get maxEntries => inner.maxEntries;
  @override
  Duration? get maxUnusedAge => inner.maxUnusedAge;
  @override
  Future<List<CacheEntry>> variants(String key) => inner.variants(key);
  @override
  Future<CacheEntry?> get(String id) => inner.get(id);

  /// Whether [entries] holds the indexed headers only, as those of a
  /// `DiskStore` do.
  bool partialHeaders = false;

  @override
  Future<List<CacheEntry>> entries() async => [
    for (final entry in await inner.entries())
      partialHeaders ? entry.copyWith(hasAllHeaders: false) : entry,
  ];
  @override
  Future<StoredResponse?> openRead(CacheEntry entry) => inner.openRead(entry);
  @override
  Future<CacheWriter> openWrite(CacheEntry entry) => inner.openWrite(entry);
  @override
  Future<void> update(CacheEntry entry) => inner.update(entry);
  @override
  Future<void> touch(String id, DateTime time) => inner.touch(id, time);

  /// Whether [remove] fails.
  bool refuseRemoves = false;

  @override
  Future<void> remove(String id) async {
    if (!reached.isCompleted) reached.complete();
    await gate?.future;
    if (refuseRemoves) throw StateError('refused');
    await inner.remove(id);
  }

  @override
  Future<void> clear() async {
    if (!reached.isCompleted) reached.complete();
    await gate?.future;
    await inner.clear();
  }

  @override
  Future<int> totalBytes() => inner.totalBytes();
  @override
  Future<void> flush() => inner.flush();
  @override
  Future<void> close() => inner.close();
}

void main() {
  late _Gated store;
  late NetCache cache;
  late FakeNetwork network;
  late List<Object> errors;

  /// A cache over [store] that waits [limit] in all (`responseTimeout` +
  /// `idleTimeout`) for what a sign-out waits for.
  NetCache open({
    Duration limit = const Duration(seconds: 20),
    bool? conditionalRequests,
  }) {
    final half = limit ~/ 2;
    final opened = NetCache(
      store: store,
      conditionalRequests: conditionalRequests,
      client: network,
      memoryMaxBytes: 0,
      retry: RetryOptions.none,
      responseTimeout: half,
      idleTimeout: half,
      logLevel: LogLevel.none,
      onError: (error, _) => errors.add(error),
    );
    addTearDown(() async {
      final gate = store.gate;
      if (gate != null && !gate.isCompleted) gate.complete();
      store.gate = null;
      await opened.close();
    });
    return opened;
  }

  /// Whether the responses have a validator, which a request that
  /// revalidates sends: then the answer is 304.
  var validated = false;

  setUp(() {
    store = _Gated();
    errors = [];
    validated = false;
    network = FakeNetwork(
      fallback: (request) {
        if (validated && request.headers['if-none-match'] == '"v1"') {
          return FakeResponse(304, headers: {'etag': '"v1"'});
        }
        return FakeResponse(
          200,
          body: 'of ${request.headers['authorization'] ?? 'nobody'}'.codeUnits,
          headers: {
            'cache-control': 'max-age=600',
            if (validated) 'etag': '"v1"',
          },
        );
      },
    );
  });

  Future<String?> body(
    NetCache cache, {
    Map<String, String>? headers,
    CachePolicy policy = CachePolicy.standard,
  }) async {
    final response = await cache.get(_url, headers: headers, policy: policy);
    return response.statusCode == 200 ? response.body : null;
  }

  /// Signs user A out, with the store held at the removal: returns the
  /// call, once the store got there.
  Future<Future<Object?>> signingOut(
    NetCache cache, {
    bool clear = false,
  }) async {
    expect(await body(cache, headers: _a), 'of Bearer A');
    // Stored: the call removes it.
    await cache.flush();
    store.gate = Completer<void>();
    final Future<Object?> call = clear
        ? cache.clear()
        : cache.clearAuthorized();
    await store.reached.future;
    return call;
  }

  for (final clear in [false, true]) {
    final name = clear ? 'clear' : 'clearAuthorized';

    test('$name: a request in the same turn as the call gets nothing of '
        'the user before', () async {
      cache = open();
      expect(await body(cache, headers: _a), 'of Bearer A');
      await cache.flush();
      final call = clear ? cache.clear() : cache.clearAuthorized();
      final asked = body(cache, headers: _b);
      final none = body(cache, policy: CachePolicy.cacheOnly);
      expect(await asked, 'of Bearer B');
      expect(await none, isNot('of Bearer A'));
      await call;
      expect(errors, isEmpty);
    });

    test('$name: a request that waits longer than the limit reads nothing '
        'of the store: it gets its own response from the network, which '
        'reaches it, and no error', () async {
      cache = open(limit: const Duration(milliseconds: 200));
      final call = await signingOut(cache, clear: clear);
      final sent = network.requests.length;
      expect(await body(cache, headers: _b), 'of Bearer B');
      expect(await body(cache, policy: CachePolicy.cacheOnly), isNull);
      // Sent to the network as it is: neither a validator nor a range.
      final request = network.requests.skip(sent).single;
      expect(request.headers.keys, isNot(contains('if-none-match')));
      expect(request.headers.keys, isNot(contains('range')));
      store.gate!.complete();
      await call;
      expect(
        await body(cache, policy: CachePolicy.cacheOnly),
        isNot('of Bearer A'),
      );
      expect(errors, isEmpty);
    });

    test('$name: a peek while the call removes waits for it, and finds '
        'nothing then', () async {
      cache = open();
      final call = await signingOut(cache, clear: clear);
      var peeked = false;
      final peek = cache.peek(_url).whenComplete(() => peeked = true);
      await pumpEventQueue();
      expect(peeked, isFalse);
      store.gate!.complete();
      expect(await peek, isNull);
      await call;
    });

    test('$name: a peek that waits longer than the limit finds '
        'nothing', () async {
      cache = open(limit: const Duration(milliseconds: 200));
      final call = await signingOut(cache, clear: clear);
      expect(await cache.peek(_url), isNull);
      store.gate!.complete();
      await call;
    });

    test('$name: entries() in the same turn as the call lists nothing of '
        'the user before', () async {
      cache = open();
      expect(await body(cache, headers: _a), 'of Bearer A');
      await cache.flush();
      expect(await cache.entries(), hasLength(1));
      final call = clear ? cache.clear() : cache.clearAuthorized();
      final listed = cache.entries();
      expect(await listed, isEmpty);
      await call;
    });

    test('$name: entries() while the call removes waits for it, and lists '
        'nothing of the user before then', () async {
      cache = open();
      // A response of a request without credentials, which a clear
      // removes too.
      final public = Uri.parse('https://example.com/public');
      expect((await cache.get(public)).body, 'of nobody');
      final call = await signingOut(cache, clear: clear);
      var listed = false;
      final entries = cache.entries().whenComplete(() => listed = true);
      await pumpEventQueue();
      expect(listed, isFalse);
      store.gate!.complete();
      expect(
        [for (final entry in await entries) entry.key],
        [if (!clear) '$public'],
      );
      await call;
    });

    test('$name: storedHeaders() of an entry listed before the call waits '
        'for it, and finds nothing of the user before then', () async {
      cache = open();
      store.partialHeaders = true;
      // A response of a request without credentials, which a clear
      // removes too.
      final public = Uri.parse('https://example.com/public');
      expect((await cache.get(public)).body, 'of nobody');
      expect(await body(cache, headers: _a), 'of Bearer A');
      await cache.flush();
      final listed = {
        for (final entry in await cache.entries()) entry.key: entry,
      };
      final entry = listed['$_url']!;
      expect(entry.hasAllHeaders, isFalse);
      expect(await cache.storedHeaders(entry), isNotNull);
      final call = await signingOut(cache, clear: clear);
      var read = false;
      final headers = cache
          .storedHeaders(entry)
          .whenComplete(() => read = true);
      final publicHeaders = cache.storedHeaders(listed['$public']!);
      await pumpEventQueue();
      expect(read, isFalse);
      store.gate!.complete();
      expect(await headers, isNull);
      expect(await publicHeaders, clear ? isNull : isNotNull);
      await call;
    });

    test('$name: storedHeaders() of an entry that holds all of them gives '
        'them at once', () async {
      cache = open();
      expect(await body(cache, headers: _a), 'of Bearer A');
      await cache.flush();
      final entry = (await cache.entries()).single;
      expect(entry.hasAllHeaders, isTrue);
      final call = await signingOut(cache, clear: clear);
      // The removal still waits at the gate.
      expect(await cache.storedHeaders(entry), entry.headers);
      store.gate!.complete();
      await call;
    });

    test('$name: storedHeaders() that waits longer than the limit finds '
        'nothing', () async {
      cache = open(limit: const Duration(milliseconds: 200));
      store.partialHeaders = true;
      expect(await body(cache, headers: _a), 'of Bearer A');
      await cache.flush();
      final entry = (await cache.entries()).single;
      final call = await signingOut(cache, clear: clear);
      expect(await cache.storedHeaders(entry), isNull);
      store.gate!.complete();
      await call;
    });

    test('$name: entries() that waits longer than the limit lists '
        'nothing', () async {
      cache = open(limit: const Duration(milliseconds: 200));
      final call = await signingOut(cache, clear: clear);
      expect(await cache.entries(), isEmpty);
      store.gate!.complete();
      await call;
      expect(errors, isEmpty);
    });
  }

  test('a request aborted while it waits fails as cancelled, and the '
      'sign-out goes on', () async {
    cache = open();
    final call = await signingOut(cache);
    final sent = network.requests.length;
    final abort = Completer<void>();
    final asked = cache.get(_url, headers: _b, abortTrigger: abort.future);
    await pumpEventQueue();
    abort.complete();
    await expectLater(asked, throwsA(isA<NetCacheCancelledException>()));
    expect(network.requests, hasLength(sent), reason: 'not sent');
    store.gate!.complete();
    expect(await call, 1);
    expect(errors, isEmpty);
  });

  test('a close while a request, a peek, entries() and storedHeaders() '
      'wait ends them at once, also while the removal goes on, and '
      'returns', () async {
    cache = open();
    store.partialHeaders = true;
    expect(await body(cache, headers: _a), 'of Bearer A');
    await cache.flush();
    final entry = (await cache.entries()).single;
    final call = await signingOut(cache);
    final asked = expectLater(
      cache.get(_url, headers: _b),
      throwsA(isA<NetCacheCancelledException>()),
    );
    final peeked = expectLater(cache.peek(_url), throwsStateError);
    final listed = expectLater(cache.entries(), throwsStateError);
    final read = expectLater(cache.storedHeaders(entry), throwsStateError);
    await pumpEventQueue();
    final closing = cache.close();
    // The store still removes: none of them waits for it.
    await asked.timeout(const Duration(seconds: 2));
    await peeked.timeout(const Duration(seconds: 2));
    await listed.timeout(const Duration(seconds: 2));
    await read.timeout(const Duration(seconds: 2));
    store.gate!.complete();
    store.gate = null;
    await closing;
    await call;
  });

  group('storedHeaders() of an entry listed before finds nothing of what '
      'the cache does not return', () {
    test('a response that a sign-out could not remove', () async {
      cache = open();
      store.partialHeaders = true;
      expect(await body(cache, headers: _a), 'of Bearer A');
      await cache.flush();
      final entry = (await cache.entries()).single;
      store.refuseRemoves = true;
      await cache.clearAuthorized();
      expect(errors, isNotEmpty);
      expect(await cache.peek(_url), isNull);
      expect(await cache.storedHeaders(entry), isNull);
    });

    test('a response of the user who signed out stored under the id of an '
        'entry listed before, which a removal for a sign-out could not '
        'remove', () async {
      cache = open();
      store.partialHeaders = true;
      expect(await body(cache), 'of nobody');
      await cache.flush();
      final before = (await cache.entries()).single;
      expect(before.authorized, isFalse);
      // Stored in its place, under the same id.
      expect(
        await body(cache, headers: _a, policy: CachePolicy.reload),
        'of Bearer A',
      );
      await cache.flush();
      expect((await cache.entries()).single.id, before.id);
      store.refuseRemoves = true;
      await cache.removeWhere((entry) => entry.authorized, forSignOut: true);
      expect(errors, isNotEmpty);
      expect(await cache.peek(_url), isNull);
      expect(await cache.storedHeaders(before), isNull);
    });

    test('the same version, which the request of the user who signed out '
        'revalidated, and which a removal for a sign-out could not '
        'remove', () async {
      // Revalidations are off by default on the web.
      cache = open(conditionalRequests: true);
      store.partialHeaders = true;
      validated = true;
      expect(await body(cache), 'of nobody');
      await cache.flush();
      final before = (await cache.entries()).single;
      expect(before.authorized, isFalse);
      // A 304 for the user who signs out: the same version, now of an
      // authorized request.
      expect(
        await body(cache, headers: _a, policy: CachePolicy.revalidate),
        'of nobody',
      );
      await cache.flush();
      final now = (await cache.entries()).single;
      expect(now.authorized, isTrue);
      expect(now.storedAt, before.storedAt);
      store.refuseRemoves = true;
      await cache.removeWhere((entry) => entry.authorized, forSignOut: true);
      expect(errors, isNotEmpty);
      expect(await cache.storedHeaders(before), isNull);
    });

    test('another version stored in its place, without a sign-out', () async {
      cache = open();
      store.partialHeaders = true;
      expect(await body(cache), 'of nobody');
      await cache.flush();
      final before = (await cache.entries()).single;
      // A version stored in another millisecond than the first (the cache
      // tells versions apart by the time they were stored).
      while (DateTime.now().millisecondsSinceEpoch ==
          before.storedAt.millisecondsSinceEpoch) {
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }
      expect(await body(cache, policy: CachePolicy.reload), 'of nobody');
      await cache.flush();
      final now = (await cache.entries()).single;
      expect(now.id, before.id);
      expect(now.storedAt, isNot(before.storedAt));
      expect(await cache.storedHeaders(now), isNotNull);
      expect(await cache.storedHeaders(before), isNull);
    });

    test('a response that a removal for a sign-out removes, while it '
        'runs', () async {
      cache = open();
      store.partialHeaders = true;
      expect(await body(cache, headers: _a), 'of Bearer A');
      await cache.flush();
      final entry = (await cache.entries()).single;
      store.gate = Completer<void>();
      final call = cache.removeWhere((_) => true, forSignOut: true);
      await store.reached.future;
      expect(await cache.storedHeaders(entry), isNull);
      store.gate!.complete();
      expect(await call, 1);
    });
  });

  test('a request without a sign-out does not wait', () async {
    cache = open();
    expect(await body(cache, headers: _a), 'of Bearer A');
    await cache.flush();
    store.gate = Completer<void>();
    // Nothing waits at the gate: no removal comes.
    expect(await body(cache, headers: _a), 'of Bearer A');
    expect(network.requests, hasLength(1));
  });
}
