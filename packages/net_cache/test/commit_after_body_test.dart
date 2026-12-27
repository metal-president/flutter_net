import 'dart:async';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:net_cache/net_cache.dart';
import 'package:net_cache/src/staged_writer.dart';
import 'package:net_cache/testing.dart';
import 'package:test/test.dart';

/// A [MemoryStore] whose commits wait for [gate] when it is set.
final class _GatedStore extends CacheStore {
  final inner = MemoryStore(maxBytes: 64 << 20);

  /// When set, commits wait for it.
  Completer<void>? gate;

  /// Completes when a commit starts waiting for [gate].
  Completer<void> waiting = Completer<void>();

  /// The entries committed to [inner].
  var committed = 0;

  /// The commits asked of the writers, also those that wait or fail.
  var commitCalls = 0;

  /// When set, the preparation of a commit, which the cache does before
  /// it takes its write lock (as a disk store moves its files), waits for
  /// it.
  Completer<void>? prepareGate;

  /// Completes when a preparation starts waiting for [prepareGate].
  Completer<void> preparing = Completer<void>();

  /// Whether [prepareGate] holds only the first preparation.
  var gateFirstOnly = false;
  var _prepared = 0;

  /// Whether the next read finds no body.
  var missingBody = false;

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
  Future<StoredResponse?> openRead(CacheEntry entry) async {
    if (missingBody) {
      missingBody = false;
      return null;
    }
    return inner.openRead(entry);
  }

  @override
  Future<CacheWriter> openWrite(CacheEntry entry) async =>
      _GatedWriter(this, await inner.openWrite(entry));

  @override
  Future<void> update(CacheEntry entry) => inner.update(entry);

  @override
  Future<void> touch(String id, DateTime time) => inner.touch(id, time);

  /// Whether removals fail.
  var refuseRemovals = false;

  @override
  Future<void> remove(String id) async {
    if (refuseRemovals) throw StateError('removal refused');
    await inner.remove(id);
  }

  /// When set, runs in place of each clear of [inner].
  Future<void> Function()? onClear;

  @override
  Future<void> clear() => (onClear ?? inner.clear)();

  @override
  Future<int> totalBytes() => inner.totalBytes();

  /// When set, each flush fails with it.
  Object? flushError;

  /// The flushes asked of the store.
  var flushes = 0;

  @override
  Future<void> flush() async {
    flushes++;
    final error = flushError;
    if (error != null) throw error;
    await inner.flush();
  }

  @override
  Future<void> close() => inner.close();
}

final class _GatedWriter implements StagedCacheWriter {
  _GatedWriter(this.store, this.inner);

  final _GatedStore store;
  final CacheWriter inner;

  @override
  void add(List<int> chunk) => inner.add(chunk);

  @override
  Future<CacheEntry> commit(CacheEntry entry) async {
    store.commitCalls++;
    final gate = store.gate;
    if (gate != null) {
      if (!store.waiting.isCompleted) store.waiting.complete();
      await gate.future;
    }
    final stored = await inner.commit(entry);
    store.committed++;
    return stored;
  }

  @override
  Future<void> finishWriting() async {}

  @override
  Future<void> prepareCommit(CacheEntry entry) async {
    final gate = store.prepareGate;
    if (gate == null) return;
    if (store.gateFirstOnly && store._prepared++ > 0) return;
    if (!store.preparing.isCompleted) store.preparing.complete();
    await gate.future;
  }

  @override
  Future<void> abort() => inner.abort();
}

/// Answers every request with [body], and counts the requests.
final class _CountingClient extends http.BaseClient {
  _CountingClient(this.body);

  final Uint8List body;
  var requests = 0;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    requests++;
    return http.StreamedResponse(
      Stream.value(body),
      200,
      contentLength: body.length,
      headers: {
        'cache-control': 'max-age=60',
        if (request.headers.containsKey('authorization'))
          'cache-control': 'private, max-age=60',
      },
      request: request,
    );
  }
}

void main() {
  final url = Uri.parse('https://example.com/a');
  final body = Uint8List.fromList(List.generate(26 * 1024, (i) => i & 0xff));
  late _GatedStore store;
  late _CountingClient client;
  late NetCache cache;

  setUp(() {
    store = _GatedStore()..gate = Completer<void>();
    client = _CountingClient(body);
    cache = NetCache(
      store: store,
      client: client,
      memoryMaxBytes: 0,
      logLevel: LogLevel.none,
    );
  });

  tearDown(() async {
    final gate = store.gate;
    if (gate != null && !gate.isCompleted) gate.complete();
    await cache.close();
  });

  Future<Uint8List> read({Map<String, String>? headers}) async {
    final response = await cache.send(
      http.Request('GET', url)..headers.addAll(headers ?? const {}),
    );
    return response.stream.toBytes();
  }

  test('a response ends once its body arrived, before it is stored', () async {
    expect(await read().timeout(const Duration(seconds: 5)), body);
    await store.waiting.future.timeout(const Duration(seconds: 5));
    expect(store.committed, 0);
    store.gate!.complete();
    expect(await cache.count(), 1);
  });

  // What a response waits for is its body, never the store: with a store
  // that ends no commit, every request still ends.
  for (final held in ['is prepared', 'is written under the lock']) {
    test('12 requests at once all end while no commit ends: each $held, '
        'and none ends', () async {
      if (held == 'is prepared') store.prepareGate = Completer<void>();
      final urls = [
        for (var i = 0; i < 12; i++) Uri.parse('https://example.com/$i'),
      ];
      final bodies = await Future.wait(urls.map(cache.getBytes))
          .timeout(const Duration(seconds: 5));
      expect(bodies, everyElement(body));
      expect(client.requests, 12);
      // Every body is read, and none is stored: the commits wait where
      // the store holds them (one at a time under the lock).
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(store.committed, 0);
      expect(store.commitCalls, held == 'is prepared' ? 0 : 1);
      expect(cache.debugPendingKeys, 12);
      store.prepareGate?.complete();
      store.gate!.complete();
      expect(await cache.count(), 12);
      expect(cache.debugPendingKeys, 0);
    });
  }

  test('a request while the body is stored is answered with that body, '
      'without the network', () async {
    await read().timeout(const Duration(seconds: 5));
    final again = cache.get(url);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    store.gate!.complete();
    final response = await again.timeout(const Duration(seconds: 5));
    expect(response.cacheInfo.source, CacheSource.cache);
    expect(response.bodyBytes, body);
    expect(client.requests, 1);
  });

  test(
    'peek and contains answer for the body stored after it arrived',
    () async {
      await read().timeout(const Duration(seconds: 5));
      final peeking = cache.peek(url);
      final containing = cache.contains(url);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      store.gate!.complete();
      expect(await peeking.timeout(const Duration(seconds: 5)), isNotNull);
      expect(await containing.timeout(const Duration(seconds: 5)), isTrue);
    },
  );

  for (final (name, act) in <(String, Future<void> Function(NetCache))>[
    ('remove', (c) => c.remove(url)),
    ('removeWhere', (c) => c.removeWhere((_) => true)),
    ('clear', (c) => c.clear()),
  ]) {
    test(
      '$name right after the body arrived is not undone by its store',
      () async {
        await read().timeout(const Duration(seconds: 5));
        final acting = act(cache);
        await Future<void>.delayed(const Duration(milliseconds: 20));
        store.gate!.complete();
        await acting.timeout(const Duration(seconds: 5));
        expect(await cache.count(), 0);
        expect(await cache.peek(url), isNull);
      },
    );
  }

  test('clearAuthorized right after an authorized body arrived leaves '
      'nothing of it in the store', () async {
    await read(headers: {'authorization': 'Bearer 1'})
        .timeout(const Duration(seconds: 5));
    final clearing = cache.clearAuthorized();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    store.gate!.complete();
    await clearing.timeout(const Duration(seconds: 5));
    expect(await cache.count(), 0);
  });

  test('entries, count and totalBytes include a body stored after it '
      'arrived', () async {
    await read().timeout(const Duration(seconds: 5));
    final counting = cache.count();
    final listing = cache.entries();
    final sizing = cache.totalBytes();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    store.gate!.complete();
    expect(await counting.timeout(const Duration(seconds: 5)), 1);
    expect(await listing, hasLength(1));
    expect(await sizing, body.length);
  });

  test('a POST right after the body arrived invalidates it once it is '
      'stored', () async {
    await read().timeout(const Duration(seconds: 5));
    final posting = cache.send(http.Request('POST', url));
    await Future<void>.delayed(const Duration(milliseconds: 20));
    store.gate!.complete();
    final posted = await posting.timeout(const Duration(seconds: 5));
    await posted.stream.drain<void>();
    await cache.flush();
    expect(await cache.peek(url), isNull);
    expect(await store.inner.entryCount(), 0);
  });

  test('remove of a URL right after a body arrived under another cache key '
      'is not undone by its store', () async {
    final response = await cache.send(http.Request('GET', url), cacheKey: 'k');
    await response.stream.drain<void>();
    final removing = cache.remove(url);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    store.gate!.complete();
    await removing.timeout(const Duration(seconds: 5));
    await cache.flush();
    expect(await cache.count(), 0);
  });

  test('a request that waits for the body to be stored can be '
      'cancelled', () async {
    await read().timeout(const Duration(seconds: 5));
    final cancel = Completer<void>();
    final waiting = cache.get(url, abortTrigger: cancel.future);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    cancel.complete();
    await expectLater(
      waiting.timeout(const Duration(seconds: 5)),
      throwsA(isA<NetCacheCancelledException>()),
    );
    expect(store.committed, 0);
  });

  group('while the commit is prepared, before the write lock', () {
    setUp(() {
      store
        ..gate = null
        ..prepareGate = Completer<void>();
    });

    tearDown(() {
      if (!store.prepareGate!.isCompleted) store.prepareGate!.complete();
    });

    test('clear is not undone by the commit', () async {
      await read().timeout(const Duration(seconds: 5));
      await store.preparing.future.timeout(const Duration(seconds: 5));
      final clearing = cache.clear();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      store.prepareGate!.complete();
      await clearing.timeout(const Duration(seconds: 5));
      expect(await cache.count(), 0);
    });

    test('clearAuthorized counts an authorized body that was read and is '
        'not stored yet, also when the store cannot remove the response '
        'stored before for its key', () async {
      store.prepareGate = null;
      const auth = {'authorization': 'Bearer 1'};
      await cache.get(url, headers: auth).timeout(const Duration(seconds: 5));
      await cache.flush();
      expect(store.committed, 1);
      store.prepareGate = Completer<void>();
      final response = await cache
          .get(url, headers: auth, policy: CachePolicy.reload)
          .timeout(const Duration(seconds: 5));
      await store.preparing.future.timeout(const Duration(seconds: 5));
      store.refuseRemovals = true;
      final cleared = cache.clearAuthorized();
      expect(await cleared.timeout(const Duration(seconds: 5)), 1);
      store.prepareGate!.complete();
      expect(response.cacheInfo.cacheKey, isNotNull);
    });

    test('clearAuthorizedKeys returns the key of an authorized body that '
        'was read and is not stored yet', () async {
      final response = await cache
          .get(url, headers: {'authorization': 'Bearer 1'})
          .timeout(const Duration(seconds: 5));
      expect(response.cacheInfo.isStored, isTrue);
      await store.preparing.future.timeout(const Duration(seconds: 5));
      final keys = await cache.clearAuthorizedKeys().timeout(
        const Duration(seconds: 5),
      );
      expect(keys, [response.cacheInfo.cacheKey]);
      store.prepareGate!.complete();
      await cache.flush();
      expect(store.committed, 0);
      // Nothing is left to return.
      expect(await cache.clearAuthorizedKeys(), isEmpty);
    });

    test('the bodies of one key are stored in the order they ended, '
        'whatever time the store takes for each', () async {
      // Only the preparation of the first body waits.
      store.gateFirstOnly = true;
      final bodies = [
        StreamController<List<int>>(),
        StreamController<List<int>>(),
      ];
      var requests = 0;
      final local = NetCache(
        store: store,
        client: MockClient.streaming(
          (request, _) async => http.StreamedResponse(
            bodies[requests++].stream,
            200,
            contentLength: 1000,
            headers: {'cache-control': 'max-age=60'},
          ),
        ),
        memoryMaxBytes: 0,
        logLevel: LogLevel.none,
      );
      addTearDown(local.close);
      final one = Uint8List.fromList(List.filled(1000, 1));
      final two = Uint8List.fromList(List.filled(1000, 2));
      // Two downloads of the key at once: a reload does not share the
      // other's.
      final first = local.getBytes(url);
      await pumpEventQueue();
      final second = local.getBytes(url, policy: CachePolicy.reload);
      await pumpEventQueue();
      expect(requests, 2);
      bodies[0].add(one);
      unawaited(bodies[0].close());
      expect(await first.timeout(const Duration(seconds: 5)), one);
      await store.preparing.future.timeout(const Duration(seconds: 5));
      bodies[1].add(two);
      unawaited(bodies[1].close());
      expect(await second.timeout(const Duration(seconds: 5)), two);
      // The second body, whose preparation does not wait, is not stored
      // before the first.
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(store.commitCalls, 0);
      store.prepareGate!.complete();
      await local.flush();
      expect(store.commitCalls, 2);
      final stored = await local.get(url, policy: CachePolicy.cacheOnly);
      expect(stored.bodyBytes, two);
    });

    test('clear does not wait for the body, which is not stored after '
        'it', () async {
      await read().timeout(const Duration(seconds: 5));
      await store.preparing.future.timeout(const Duration(seconds: 5));
      // The preparation has not ended.
      await cache.clear().timeout(const Duration(seconds: 2));
      store.prepareGate!.complete();
      await cache.flush();
      expect(store.committed, 0);
      expect(await cache.count(), 0);
      // A response that ends after the clear is stored.
      await read().timeout(const Duration(seconds: 5));
      expect(await cache.count(), 1);
    });

    test('clearAuthorized does not wait for the body of another '
        'response', () async {
      // An authorized response, stored.
      final gate = store.prepareGate;
      store.prepareGate = null;
      await read(headers: {'authorization': 'Bearer 1'})
          .timeout(const Duration(seconds: 5));
      await cache.flush();
      expect(store.committed, 1);
      // Then a response that anyone may get, whose store does not end.
      store.prepareGate = gate;
      final other = Uri.parse('https://example.com/b');
      await cache
          .get(other)
          .then((r) => r.bodyBytes)
          .timeout(const Duration(seconds: 5));
      await store.preparing.future.timeout(const Duration(seconds: 5));
      expect(
        await cache.clearAuthorized().timeout(const Duration(seconds: 2)),
        1,
      );
      expect(await store.entries(), isEmpty);
      store.prepareGate!.complete();
      await cache.flush();
      expect((await cache.entries()).map((e) => e.url), [other]);
    });

    test('a trim that is due while a body is stored reports nothing when '
        'the cache closes', () async {
      final clock = FakeClock(DateTime.utc(2026, 3, 1, 12));
      final errors = <Object>[];
      final local = NetCache(
        store: store,
        client: client,
        clock: clock.now,
        memoryMaxBytes: 0,
        logLevel: LogLevel.none,
        onError: (error, _) => errors.add(error),
      );
      await local
          .get(url)
          .then((r) => r.bodyBytes)
          .timeout(const Duration(seconds: 5));
      await store.preparing.future.timeout(const Duration(seconds: 5));
      // The first trim is due a minute after the first use: the next
      // request starts it, and it waits for the body.
      clock.advance(const Duration(minutes: 2));
      await local
          .get(Uri.parse('https://example.com/b'))
          .then((r) => r.bodyBytes)
          .timeout(const Duration(seconds: 5));
      final closing = local.close();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      store.prepareGate!.complete();
      await closing.timeout(const Duration(seconds: 10));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(errors, isEmpty);
    });

    test(
      'clearAuthorized keeps an authorized body from being stored',
      () async {
        await read(headers: {'authorization': 'Bearer 1'})
            .timeout(const Duration(seconds: 5));
        await store.preparing.future.timeout(const Duration(seconds: 5));
        final clearing = cache.clearAuthorized();
        await Future<void>.delayed(const Duration(milliseconds: 20));
        store.prepareGate!.complete();
        await clearing.timeout(const Duration(seconds: 5));
        await cache.flush();
        expect(store.committed, 0);
        expect(await cache.count(), 0);
      },
    );

    test('a method that waits for the body when the cache closes fails as '
        'closed, and the body is dropped', () async {
      final errors = <Object>[];
      final cache = NetCache(
        store: store,
        client: client,
        memoryMaxBytes: 0,
        logLevel: LogLevel.none,
        onError: (error, _) => errors.add(error),
      );
      await cache
          .get(url)
          .then((r) => r.bodyBytes)
          .timeout(const Duration(seconds: 5));
      await store.preparing.future.timeout(const Duration(seconds: 5));
      final counting = cache.count();
      // Gives up on the body after 5 seconds, and closes the store.
      await cache.close().timeout(const Duration(seconds: 10));
      store.prepareGate!.complete();
      await expectLater(
        counting,
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('NetCache'),
          ),
        ),
      );
      // The body that was not stored in time is dropped: the closed store
      // is not asked to store it.
      await pumpEventQueue();
      expect(store.commitCalls, 0);
      expect(errors, isEmpty);
    }, timeout: const Timeout(Duration(seconds: 30)));

    test('a HEAD with another ETag invalidates a response that is still '
        'being stored', () async {
      final local = NetCache(
        store: store,
        client: MockClient(
          (request) async => http.Response.bytes(
            request.method == 'HEAD' ? const [] : body,
            200,
            headers: {
              'cache-control': 'max-age=60',
              'etag': request.method == 'HEAD' ? '"v2"' : '"v1"',
            },
          ),
        ),
        memoryMaxBytes: 0,
        logLevel: LogLevel.none,
      );
      addTearDown(local.close);
      await local
          .get(url)
          .then((r) => r.bodyBytes)
          .timeout(const Duration(seconds: 5));
      await store.preparing.future.timeout(const Duration(seconds: 5));
      final head = local
          .send(http.Request('HEAD', url))
          .then((r) => r.stream.drain<void>());
      await Future<void>.delayed(const Duration(milliseconds: 20));
      store.prepareGate!.complete();
      await head.timeout(const Duration(seconds: 5));
      await local.flush();
      expect(await local.peek(url), isNull);
    });

    test(
      'put makes the files of its entry ready before the write lock',
      () async {
        final putting = cache.put(
          url,
          body,
          freshFor: const Duration(hours: 1),
        );
        await store.preparing.future.timeout(const Duration(seconds: 5));
        // The lock is free while the entry is prepared.
        await cache.clear().timeout(const Duration(seconds: 2));
        store.prepareGate!.complete();
        await putting.timeout(const Duration(seconds: 5));
        expect(await cache.count(), 1);
      },
    );

    for (final (name, make) in <(String, NetCache Function())>[
      (
        'a memory layer in front of the store',
        () => NetCache(
          store: store,
          client: client,
          memoryMaxBytes: 1 << 20,
          logLevel: LogLevel.none,
        ),
      ),
      (
        'authorized responses kept in memory only',
        () => NetCache(
          store: store,
          client: client,
          memoryMaxBytes: 0,
          storeAuthorizedResponses: AuthorizedStorage.memoryOnly,
          logLevel: LogLevel.none,
        ),
      ),
    ]) {
      test(
        'with $name, the commit is prepared before the write lock',
        () async {
          final local = make();
          addTearDown(local.close);
          await local
              .get(url)
              .then((r) => r.bodyBytes)
              .timeout(const Duration(seconds: 5));
          // The preparation reaches the writer of the store.
          await store.preparing.future.timeout(const Duration(seconds: 5));
          // The lock is free meanwhile.
          await local.clear().timeout(const Duration(seconds: 2));
          store.prepareGate!.complete();
          await local.flush();
        },
      );
    }

    test('prefetch returns once the body is stored', () async {
      final prefetching = cache.prefetch(url);
      var done = false;
      unawaited(prefetching.then((_) => done = true));
      await store.preparing.future.timeout(const Duration(seconds: 5));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(done, isFalse);
      store.prepareGate!.complete();
      expect(await prefetching.timeout(const Duration(seconds: 5)), isTrue);
      expect(store.committed, 1);
    });

    test('put is not undone by the body stored before it', () async {
      store.gateFirstOnly = true;
      await read().timeout(const Duration(seconds: 5));
      await store.preparing.future.timeout(const Duration(seconds: 5));
      final putting = cache.put(url, [
        9,
        9,
        9,
      ], freshFor: const Duration(minutes: 1));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      store.prepareGate!.complete();
      await putting.timeout(const Duration(seconds: 5));
      final stored = await cache.get(url, policy: CachePolicy.cacheOnly);
      expect(stored.bodyBytes, [9, 9, 9]);
    });

    test(
      'close waits for the body of a request not shared with others',
      () async {
        store.prepareGate = null;
        await cache.put(url, [1], freshFor: const Duration(minutes: 1));
        store
          ..missingBody = true
          ..prepareGate = Completer<void>();
        // Its stored body is missing: fetched again on its own.
        expect((await cache.get(url)).bodyBytes, body);
        await store.preparing.future.timeout(const Duration(seconds: 5));
        final closing = cache.close();
        var closed = false;
        unawaited(closing.then((_) => closed = true));
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(closed, isFalse);
        store.prepareGate!.complete();
        await closing.timeout(const Duration(seconds: 5));
        expect(store.committed, 2);
      },
    );
  });

  test('a 404 that comes while a body of its key is being stored removes '
      'it once it is stored', () async {
    final client = _ScriptClient();
    final local = NetCache(
      store: store,
      client: client,
      memoryMaxBytes: 0,
      logLevel: LogLevel.none,
    );
    addTearDown(local.close);
    store
      ..gate = null
      ..prepareGate = Completer<void>();
    // The first request, whose body comes when the test sends it.
    final first = await local.send(
      http.Request('GET', url)..headers['x-variant'] = 'a',
    );
    // The second, a request of its own (other headers), answered with 404
    // once the first body was read.
    final second = local.get(url, headers: {'x-variant': 'b'});
    await client.secondSent.future.timeout(const Duration(seconds: 5));
    client.firstBody.add(body);
    unawaited(client.firstBody.close());
    expect(await first.stream.toBytes(), body);
    await store.preparing.future.timeout(const Duration(seconds: 5));
    client.firstRead.complete();
    final notFound = second.timeout(const Duration(seconds: 5));
    await Future<void>.delayed(const Duration(milliseconds: 20));
    store.prepareGate!.complete();
    expect((await notFound).statusCode, 404);
    await local.flush();
    expect(store.committed, 1);
    expect(await local.count(), 0);
  });

  test('a commit that never ends holds the methods of the cache for a '
      'limited time', () async {
    final local = NetCache(
      store: store,
      client: client,
      memoryMaxBytes: 0,
      responseTimeout: const Duration(milliseconds: 100),
      idleTimeout: const Duration(milliseconds: 100),
      logLevel: LogLevel.none,
    );
    await local
        .get(url)
        .then((r) => r.bodyBytes)
        .timeout(const Duration(seconds: 5));
    await store.waiting.future.timeout(const Duration(seconds: 5));
    // The gate never opens.
    await local.flush().timeout(const Duration(seconds: 5));
    // A request for it waits too, then goes on.
    await local
        .get(url)
        .then((r) => r.bodyBytes)
        .timeout(const Duration(seconds: 5));
    expect(await local.count().timeout(const Duration(seconds: 5)), 0);
    unawaited(local.close());
  });

  group('clearAuthorized has the store write before it returns', () {
    setUp(() => store.gate = null);

    test('once the entries are removed', () async {
      await read(headers: {'authorization': 'Bearer 1'});
      await cache.flush();
      final before = store.flushes;
      expect(await cache.clearAuthorized(), 1);
      expect(store.flushes, before + 1);
      expect(await store.entries(), isEmpty);
    });

    test('and a failure of that goes to onError, with the entries removed '
        'and their keys returned', () async {
      final errors = <Object>[];
      final local = NetCache(
        store: store,
        client: client,
        memoryMaxBytes: 0,
        logLevel: LogLevel.none,
        onError: (error, _) => errors.add(error),
      );
      addTearDown(local.close);
      await local
          .get(url, headers: {'authorization': 'Bearer 1'})
          .then((r) => r.bodyBytes);
      await local.flush();
      store.flushError = StateError('The disk is full.');
      expect(await local.clearAuthorizedKeys(), [url.toString()]);
      store.flushError = null;
      expect(errors.single, isA<NetCacheStoreException>());
      expect(await store.entries(), isEmpty);
    });
  });

  group('the operations that change the store run one at a time', () {
    setUp(() => store.gate = null);

    test('in the order of the calls', () async {
      final log = <String>[];
      var calls = 0;
      store.onClear = () async {
        final call = ++calls;
        log.add('start $call');
        await Future<void>.delayed(const Duration(milliseconds: 1));
        log.add('end $call');
      };
      final ended = <int>[];
      await Future.wait([
        for (var i = 1; i <= 4; i++) cache.clear().then((_) => ended.add(i)),
      ]);
      expect(log, [
        for (var i = 1; i <= 4; i++) ...['start $i', 'end $i'],
      ]);
      expect(ended, [1, 2, 3, 4]);
    });

    test('also after one of them failed', () async {
      var calls = 0;
      store.onClear = () async {
        if (++calls == 2) throw StateError('The disk is full.');
      };
      final results = await Future.wait([
        for (var i = 0; i < 3; i++)
          cache.clear().then((_) => 'cleared', onError: (Object _) => 'failed'),
      ]);
      expect(results, ['cleared', 'failed', 'cleared']);
      // And once nothing runs or waits any more.
      await cache.put(url, body, freshFor: const Duration(minutes: 1));
      expect(await cache.count(), 1);
    });

    test('also when one is called as the last one ends', () async {
      var running = 0;
      var most = 0;
      var calls = 0;
      store.onClear = () async {
        calls++;
        most = most < ++running ? running : most;
        // Ends after a number of microtasks that changes from call to
        // call, so that later calls come before, at and after the end.
        for (var i = 0; i < calls % 4; i++) {
          await Future<void>.value();
        }
        running--;
      };
      final all = <Future<void>>[];
      // Each call comes some microtasks after the one before, and one
      // more from the end of each clear.
      for (var i = 0; i < 60; i++) {
        all.add(cache.clear().whenComplete(() => all.add(cache.clear())));
        for (var j = 0; j < i % 7; j++) {
          await Future<void>.value();
        }
      }
      // Until those added at the end of the others ended too.
      for (var done = 0; done < all.length; done++) {
        await all[done];
      }
      expect(calls, 120);
      expect(most, 1);
      expect(running, 0);
    });
  });

  group('when the cache closes while a method waits for a body', () {
    test('flush returns once the body is stored, and asks nothing of the '
        'closed store', () async {
      await read().timeout(const Duration(seconds: 5));
      await store.waiting.future.timeout(const Duration(seconds: 5));
      final flushing = cache.flush();
      final closing = cache.close();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      store.gate!.complete();
      await flushing.timeout(const Duration(seconds: 5));
      await closing.timeout(const Duration(seconds: 5));
      await pumpEventQueue();
      expect(store.committed, 1);
      expect(store.flushes, 0);
    });

    test('prefetch returns true for its own body, once it is stored', () async {
      final prefetching = cache.prefetch(url);
      await store.waiting.future.timeout(const Duration(seconds: 5));
      final closing = cache.close();
      var done = false;
      unawaited(prefetching.whenComplete(() => done = true));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(done, isFalse);
      store.gate!.complete();
      expect(await prefetching.timeout(const Duration(seconds: 5)), isTrue);
      await closing.timeout(const Duration(seconds: 5));
      expect(store.committed, 1);
    });

    test('prefetch of a body that another request is storing returns false '
        'at once, and prefetchWithInfo fails as cancelled', () async {
      await read().timeout(const Duration(seconds: 5));
      await store.waiting.future.timeout(const Duration(seconds: 5));
      final prefetching = cache.prefetch(url);
      final withInfo = cache.prefetchWithInfo(url);
      unawaited(withInfo.then<void>((_) {}, onError: (_) {}));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final closing = cache.close();
      // Before the body is stored.
      expect(await prefetching.timeout(const Duration(seconds: 5)), isFalse);
      await expectLater(withInfo, throwsA(isA<NetCacheCancelledException>()));
      expect(store.committed, 0);
      expect(client.requests, 1);
      store.gate!.complete();
      await closing.timeout(const Duration(seconds: 5));
      expect(store.committed, 1);
    });
  });

  test('close waits for a body that is being stored', () async {
    await read().timeout(const Duration(seconds: 5));
    final closing = cache.close();
    var closed = false;
    unawaited(closing.then((_) => closed = true));
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(closed, isFalse);
    store.gate!.complete();
    await closing.timeout(const Duration(seconds: 5));
    expect(store.committed, 1);
  });
}

/// Answers a first request with [firstBody], and a second one with 404
/// once [firstRead] completes.
final class _ScriptClient extends http.BaseClient {
  // Closed by the test.
  // ignore: close_sinks
  final firstBody = StreamController<List<int>>();
  final firstRead = Completer<void>();
  final secondSent = Completer<void>();
  var _requests = 0;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (_requests++ == 0) {
      return http.StreamedResponse(
        firstBody.stream,
        200,
        contentLength: 26 * 1024,
        headers: {'cache-control': 'max-age=60', 'vary': 'x-variant'},
        request: request,
      );
    }
    secondSent.complete();
    await firstRead.future;
    return http.StreamedResponse(
      const Stream.empty(),
      404,
      headers: {'cache-control': 'no-store'},
      request: request,
    );
  }
}
