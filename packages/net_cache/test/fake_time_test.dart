import 'dart:async';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:net_cache/net_cache.dart';
import 'package:net_cache/testing.dart';
import 'package:test/test.dart';

/// A store in memory that is not a [MemoryStore]: the cache puts its
/// memory layer in front of it, and keeps the responses to authorized
/// requests apart for [AuthorizedStorage.memoryOnly].
final class _OtherStore extends CacheStore {
  final inner = MemoryStore(maxBytes: 64 << 20);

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

  @override
  Future<List<CacheEntry>> entries() => inner.entries();

  @override
  Future<StoredResponse?> openRead(CacheEntry entry) => inner.openRead(entry);

  @override
  Future<CacheWriter> openWrite(CacheEntry entry) => inner.openWrite(entry);

  @override
  Future<void> update(CacheEntry entry) => inner.update(entry);

  @override
  Future<void> touch(String id, DateTime time) => inner.touch(id, time);

  @override
  Future<void> remove(String id) => inner.remove(id);

  @override
  Future<void> clear() => inner.clear();

  @override
  Future<int> totalBytes() => inner.totalBytes();

  @override
  Future<void> flush() => inner.flush();

  @override
  Future<void> close() => inner.close();
}

/// Whether the tests run in a browser, where numbers are of one kind.
const _web = identical(0, 0.0);

/// Answers every URL: `/large` with 600 KB in one chunk, `/validated` with
/// a response to revalidate at once (a 304 when asked with its validator),
/// anything else with a small body.
FakeNetwork _network() => FakeNetwork(
  fallback: (request) {
    final path = request.url.path;
    if (path.startsWith('/large')) {
      return FakeResponse(
        200,
        body: Stream.value(Uint8List(600 * 1024)),
        contentLength: 600 * 1024,
        headers: {'cache-control': 'max-age=60'},
      );
    }
    if (path.startsWith('/validated')) {
      const headers = {'cache-control': 'max-age=0', 'etag': '"v1"'};
      return request.headers['if-none-match'] == '"v1"'
          ? FakeResponse(304, headers: headers)
          : FakeResponse(200, body: 'validated', headers: headers);
    }
    return FakeResponse(
      200,
      body: 'hello',
      headers: {'cache-control': 'max-age=60'},
    );
  },
);

/// Uses [cache] in a zone with a fake clock of its own, as a widget test
/// does: with microtasks only, and time only where the documentation says
/// that a test has to give it. [round] makes the URLs of this use.
void _useInFakeTime(NetCache cache, int round) {
  fakeAsync((async) {
    Uri at(String path) => Uri.parse('https://example.com/$path$round');
    T done<T>(Future<T> future, String what) {
      T? result;
      var ended = false;
      future.then((value) {
        result = value;
        ended = true;
      });
      async.flushMicrotasks();
      expect(ended, isTrue, reason: '$what ends with microtasks only');
      return result as T;
    }

    final stored = <String?>[];
    final subscription = cache.updates.listen((change) {
      if (change.type == CacheChangeType.stored) stored.add(change.key);
    });
    final before = done(cache.count(), 'count');

    // A request, the same again, and what the store holds.
    expect(done(cache.get(at('a')), 'a request').body, 'hello');
    final again = done(cache.get(at('a')), 'the request again');
    expect(again.cacheInfo.source, CacheSource.cache);
    expect(done(cache.count(), 'count'), before + 1);
    expect(stored, contains(at('a').toString()));

    // put and prefetch. (In a browser, a put reads its body with a loop
    // whose end comes in the root zone: it needs real time, as in 0.1.0.)
    if (!_web) {
      done(
        cache.put(at('put'), [1, 2, 3], freshFor: const Duration(minutes: 1)),
        'put',
      );
    }
    expect(done(cache.prefetch(at('prefetched')), 'prefetch'), isTrue);
    final puts = _web ? 0 : 1;
    expect(done(cache.count(), 'count'), before + 2 + puts);

    // A response stored from a request without authorization, confirmed by
    // an authorized one: with AuthorizedStorage.memoryOnly it moves to
    // memory.
    expect(done(cache.get(at('validated')), 'a request').body, 'validated');
    // (In a browser, moving it reads its body with a loop like that of a
    // put: with a memory layer it needs real time, as in 0.1.0.)
    if (!_web || cache.store is MemoryStore) {
      final confirmed = done(
        cache.get(at('validated'), headers: {'authorization': 'Bearer 1'}),
        'an authorized request',
      );
      expect(confirmed.body, 'validated');
      expect(confirmed.cacheInfo.source, CacheSource.revalidated);
    }

    // 512 KB or more in one chunk: the response ends, and its body is
    // stored on timers of zero duration, which one elapse runs.
    final large = done(cache.get(at('large')), 'a large request');
    expect(large.bodyBytes.length, 600 * 1024);
    async.elapse(Duration.zero);
    expect(done(cache.count(), 'count'), before + 4 + puts);

    done(cache.clear(), 'clear');
    expect(done(cache.count(), 'count'), 0);
    // Not waited for: the future of a cancel may be one of the root zone.
    unawaited(subscription.cancel());
    // Nothing is left for the test to wait for.
    expect(async.pendingTimers, isEmpty);
  });
}

void main() {
  // What the documentation says about bodies that arrive in one chunk.
  for (final (size, timer) in [(512 * 1024 - 1, false), (512 * 1024, true)]) {
    test('a body of $size bytes in one chunk is stored '
        '${timer ? 'on timers of zero duration' : 'with no timer'}', () {
      fakeAsync((async) {
        final cache = NetCache(
          store: MemoryStore(maxBytes: 8 << 20),
          client: FakeNetwork(
            fallback: (request) => FakeResponse(
              200,
              body: Stream.value(Uint8List(size)),
              contentLength: size,
              headers: {'cache-control': 'max-age=60'},
            ),
          ),
          logLevel: LogLevel.none,
        );
        int? read;
        cache
            .getBytes(Uri.parse('https://example.com/one'))
            .then((bytes) => read = bytes.length);
        async.flushMicrotasks();
        // The response ends in both cases.
        expect(read, size);
        expect(
          async.pendingTimers.any((t) => t.duration == Duration.zero),
          timer,
        );
        int? count;
        cache.count().then((value) => count = value);
        async.flushMicrotasks();
        expect(count, timer ? isNull : 1);
        // One pump with a duration, as the documentation asks.
        async.elapse(Duration.zero);
        expect(count, 1);
        expect(async.pendingTimers, isEmpty);
        cache.close();
        async.elapse(const Duration(seconds: 6));
      });
    });
  }

  group('after runCacheWorkWithoutTimers', () {
    setUp(runCacheWorkWithoutTimers);
    tearDown(runCacheWorkWithTimers);

    for (final size in [512 * 1024, 600 * 1024, 20 << 20]) {
      test('a body of $size bytes in one chunk is stored with no timer, and '
          'no time has to pass', () {
        fakeAsync((async) {
          final cache = NetCache(
            store: MemoryStore(maxBytes: 64 << 20),
            client: FakeNetwork(
              fallback: (request) => FakeResponse(
                200,
                body: Stream.value(Uint8List(size)),
                contentLength: size,
                headers: {'cache-control': 'max-age=60'},
              ),
            ),
            logLevel: LogLevel.none,
          );
          final url = Uri.parse('https://example.com/one');
          int? read;
          int? count;
          CacheSource? again;
          cache.getBytes(url).then((bytes) => read = bytes.length);
          async.flushMicrotasks();
          cache.count().then((value) => count = value);
          cache.get(url).then((r) => again = r.cacheInfo.source);
          async.flushMicrotasks();
          expect(read, size);
          expect(count, 1);
          expect(again, CacheSource.cache);
          expect(async.pendingTimers, isEmpty);
          cache.close();
          async.flushMicrotasks();
        });
      });
    }

    test('removeWhere and an eviction over thousands of entries end with no '
        'timer', () {
      if (_web) {
        // In a browser, put needs real time under a fake clock.
        markTestSkipped('put needs real time in a browser');
        return;
      }
      fakeAsync((async) {
        final cache = NetCache(
          store: MemoryStore(maxBytes: 3000 * 900 + 1000),
          client: FakeNetwork(),
          memoryMaxBytes: 0,
          logLevel: LogLevel.none,
        );
        for (var i = 0; i < 3000; i++) {
          cache.put(
            Uri.parse('https://example.com/$i'),
            Uint8List(900),
            freshFor: const Duration(minutes: 10),
          );
        }
        async.flushMicrotasks();
        int? removed;
        cache
            .removeWhere((entry) => '${entry.url}'.endsWith('7'))
            .then((value) => removed = value);
        async.flushMicrotasks();
        expect(removed, 300);
        // Evicts about half of what is left.
        var put = false;
        cache
            .put(
              Uri.parse('https://example.com/large'),
              Uint8List(1500 * 900),
              freshFor: const Duration(minutes: 10),
            )
            .then((_) => put = true);
        async.flushMicrotasks();
        expect(put, isTrue);
        expect(async.pendingTimers, isEmpty);
        cache.close();
        async.flushMicrotasks();
      });
    });
  });

  // As in a widget test: the cache is made outside the zone of the fake
  // clock (in setUp, or once for several tests), and used inside.
  for (final (name, make) in <(String, NetCache Function())>[
    (
      'over a MemoryStore',
      () => NetCache(
        store: MemoryStore(),
        client: _network(),
        // Off by default in a browser.
        conditionalRequests: true,
        logLevel: LogLevel.none,
      ),
    ),
    (
      'with a memory layer and authorized responses in memory only',
      () => NetCache(
        store: _OtherStore(),
        client: _network(),
        conditionalRequests: true,
        storeAuthorizedResponses: AuthorizedStorage.memoryOnly,
        logLevel: LogLevel.none,
      ),
    ),
  ]) {
    test('a cache $name, made outside a fake clock, works inside one', () {
      final cache = make();
      addTearDown(cache.close);
      _useInFakeTime(cache, 1);
    });

    test('a cache $name works in one fake clock after another', () {
      final cache = make();
      addTearDown(cache.close);
      _useInFakeTime(cache, 1);
      _useInFakeTime(cache, 2);
      // And made in a fake clock, then used in another.
      late NetCache inside;
      fakeAsync((async) => inside = make());
      addTearDown(inside.close);
      _useInFakeTime(inside, 3);
    });
  }
}
