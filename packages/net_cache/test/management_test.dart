import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:net_cache/net_cache.dart';
import 'package:net_cache/testing.dart';
import 'package:test/test.dart';

import 'package:net_cache/src/keys.dart';
import 'package:net_cache/src/memory_front.dart';
import 'package:net_cache/src/split_store.dart';

import 'helpers.dart';

const cacheable = {'cache-control': 'max-age=60'};

void main() {
  late Harness h;

  setUp(() => h = Harness());
  tearDown(() => h.close());

  group('reading', () {
    test('peek returns metadata without using the network', () async {
      h.respond(200, headers: cacheable);
      expect(await h.cache.peek(url), isNull);
      await h.get();
      final info = await h.cache.peek(url);
      expect(info, isNotNull);
      expect(info!.isStale, isFalse);
      expect(info.source, CacheSource.cache);
      expect(h.requests, 1);
    });

    test('peek and contains accept a String, a Uri or a request', () async {
      h.respond(200, headers: cacheable);
      await h.get();
      for (final target in <Object>[
        url,
        uri,
        'https://EXAMPLE.com:443/a#top',
        http.Request('GET', uri),
      ]) {
        expect(await h.cache.contains(target), isTrue, reason: '$target');
      }
      expect(await h.cache.contains('https://example.com/b'), isFalse);
    });

    test('entries, count and totalBytes describe the store', () async {
      h
        ..respond(200, body: 'aaa', headers: cacheable)
        ..respond(
          200,
          body: 'bbbbb',
          headers: cacheable,
          path: 'https://example.com/b',
        );
      await h.get();
      await h.get(path: 'https://example.com/b');
      expect(await h.cache.count(), 2);
      expect(await h.cache.totalBytes(), 8);
      expect(
        (await h.cache.entries()).map((e) => e.key),
        unorderedEquals([url, 'https://example.com/b']),
      );
    });
  });

  group('removing', () {
    test('remove deletes every variant of a key and reports it', () async {
      h.respond(200, headers: {...cacheable, 'vary': 'accept-language'});
      await h.get(headers: {'accept-language': 'en'});
      await h.get(headers: {'accept-language': 'ja'});
      expect(await h.cache.count(), 2);
      final changes = <CacheChange>[];
      final sub = h.cache.updates.listen(changes.add);
      expect(await h.cache.remove(url), 2);
      await settle();
      await sub.cancel();
      expect(await h.cache.count(), 0);
      expect(
        changes.map((c) => c.type),
        everyElement(CacheChangeType.invalidated),
      );
    });

    test(
      'remove by URL also removes entries stored under a cacheKey',
      () async {
        h.respond(200, headers: cacheable, path: 'https://cdn.test/a?sig=1');
        await h.get(path: 'https://cdn.test/a?sig=1', cacheKey: 'avatar');
        expect(await h.cache.contains('avatar'), isTrue);
        expect(await h.cache.remove('https://cdn.test/a?sig=1'), 1);
        expect(await h.cache.contains('avatar'), isFalse);
      },
    );

    test('remove by URL matches the URL in another spelling, and keeps the '
        'entries of other URLs', () async {
      for (final path in ['a?sig=1', 'b']) {
        h.respond(200, headers: cacheable, path: 'https://cdn.test/$path');
      }
      await h.get(path: 'https://cdn.test/a?sig=1', cacheKey: 'avatar');
      await h.get(path: 'https://cdn.test/b');
      expect(await h.cache.remove('HTTPS://CDN.test:443/a?sig=1'), 1);
      expect(await h.cache.contains('avatar'), isFalse);
      expect(await h.cache.contains('https://cdn.test/b'), isTrue);
    });

    test('removeWhere removes matching entries', () async {
      for (final path in ['a', 'b', 'c']) {
        h.respond(200, headers: cacheable, path: 'https://example.com/$path');
        await h.get(path: 'https://example.com/$path');
      }
      final removed = await h.cache.removeWhere(
        (entry) => entry.key.endsWith('/b'),
      );
      expect(removed, 1);
      expect(await h.cache.count(), 2);
    });

    test('clear removes everything', () async {
      h.respond(200, headers: cacheable);
      await h.get();
      await h.cache.clear();
      expect(await h.cache.count(), 0);
      await h.get();
      expect(h.requests, 2);
    });
  });

  group('put', () {
    test('a stored body is served without the network', () async {
      final info = await h.cache.put(
        url,
        utf8.encode('uploaded'),
        freshFor: const Duration(hours: 1),
        headers: {'content-type': 'text/plain'},
      );
      expect(info.isStale, isFalse);
      final response = await h.get();
      expect(response.body, 'uploaded');
      expect(response.headers['content-type'], 'text/plain');
      expect(response.cacheInfo.source, CacheSource.cache);
      expect(h.requests, 0);
    });

    test('freshFor ends and the next request uses the network', () async {
      h.respond(200, body: 'server');
      await h.cache.put(
        url,
        utf8.encode('uploaded'),
        freshFor: const Duration(minutes: 5),
      );
      h.clock.advance(const Duration(minutes: 6));
      expect((await h.get()).body, 'server');
    });

    test('a key that is not a URL records a placeholder URL', () async {
      await h.cache.put('profile', [
        1,
        2,
        3,
      ], freshFor: const Duration(days: 1));
      final entry = (await h.cache.entries()).single;
      expect(entry.key, 'profile');
      expect(entry.url.scheme, 'net-cache');
    });

    test('is stored with max-age and the given validators', () async {
      await h.cache.put(
        url,
        [1],
        freshFor: const Duration(minutes: 10),
        headers: {'etag': '"v1"', 'cache-control': 'no-store'},
      );
      final entry = (await h.cache.entries()).single;
      expect(entry.headers['cache-control'], 'max-age=600');
      expect(entry.headers['date'], isNotNull);
      expect(entry.statusCode, 200);

      // After freshFor, the ETag revalidates it.
      h.clock.advance(const Duration(minutes: 11));
      h.respond(304, headers: {'etag': '"v1"'});
      final r = await h.get();
      expect(r.cacheInfo.source, CacheSource.revalidated);
      expect(h.network.last()!.headers['if-none-match'], '"v1"');
      // The stored max-age still applies after the 304.
      expect((await h.get()).cacheInfo.source, CacheSource.cache);
    });

    test('Duration.zero stores it but revalidates before use', () async {
      await h.cache.put(url, [1], freshFor: Duration.zero);
      expect(await h.cache.contains(url), isTrue);
      h.respond(200, body: 'server');
      expect((await h.get()).body, 'server');
    });

    test('a body larger than the store is rejected', () async {
      final small = Harness(store: MemoryStore(maxBytes: 4));
      addTearDown(small.close);
      await expectLater(
        small.cache.put(url, [1, 2, 3, 4, 5], freshFor: Duration.zero),
        throwsArgumentError,
      );
      expect(await small.cache.count(), 0);
    });
  });

  group('prefetch', () {
    test('stores the response and returns true', () async {
      h.respond(200, body: 'later', headers: cacheable);
      expect(await h.cache.prefetch(uri), isTrue);
      expect((await h.get()).body, 'later');
      expect(h.requests, 1);
    });

    test('does not download a fresh response again', () async {
      h.respond(200, headers: cacheable);
      expect(await h.cache.prefetch(uri), isTrue);
      expect(await h.cache.prefetch(uri), isTrue);
      expect(h.requests, 1);
    });

    test('returns false and reports to onError instead of throwing', () async {
      h.respond(404);
      expect(await h.cache.prefetch(uri), isFalse);
      expect(
        h.errors.single,
        isA<NetCacheHttpStatusException>().having(
          (e) => e.statusCode,
          'statusCode',
          404,
        ),
      );
      h.serve(
        (r) => throw http.ClientException('down', r.url),
        'https://example.com/other',
      );
      expect(
        await h.cache.prefetch(Uri.parse('https://example.com/other')),
        isFalse,
      );
      expect(h.errors.last, isA<NetCacheNetworkException>());
    });
  });

  group('updates', () {
    test('report stored, updated, notModified and invalidated', () async {
      final changes = <CacheChangeType>[];
      final sub = h.cache.updates.listen((c) => changes.add(c.type));
      var body = 'one';
      h.serve(
        (request) => request.headers['if-none-match'] == '"2"'
            ? FakeResponse(304, headers: {'etag': '"2"'})
            : FakeResponse(
                200,
                body: body,
                headers: {
                  'cache-control': 'no-cache',
                  'etag': body == 'one' ? '"1"' : '"2"',
                },
              ),
      );
      await h.get();
      body = 'two';
      await h.get();
      await h.get();
      await h.cache.remove(url);
      await settle();
      await sub.cancel();
      expect(changes, [
        CacheChangeType.stored,
        CacheChangeType.updated,
        CacheChangeType.notModified,
        CacheChangeType.invalidated,
      ]);
    });

    test('a download with the same body is reported as notModified', () async {
      final changes = <CacheChangeType>[];
      final sub = h.cache.updates.listen((c) => changes.add(c.type));
      h.respond(200, body: 'same', headers: {'cache-control': 'no-cache'});
      await h.get();
      await h.get();
      await settle();
      await sub.cancel();
      expect(changes, [CacheChangeType.stored, CacheChangeType.notModified]);
    });

    test('put reports stored and clear reports one cleared change', () async {
      final changes = <CacheChange>[];
      final sub = h.cache.updates.listen(changes.add);
      for (final path in ['a', 'b']) {
        await h.cache.put(
          'https://example.com/$path',
          utf8.encode(path),
          freshFor: const Duration(minutes: 1),
        );
      }
      await h.cache.clear();
      await settle();
      await sub.cancel();
      expect(changes.map((c) => c.type), [
        CacheChangeType.stored,
        CacheChangeType.stored,
        CacheChangeType.cleared,
      ]);
      expect(changes.last.scope, CacheClearScope.all);
      expect(changes.last.key, isNull);
    });
  });

  group('limits', () {
    test('the least recently used entries are evicted past maxBytes', () async {
      final small = Harness(store: MemoryStore(maxBytes: 10));
      addTearDown(small.close);
      for (final path in ['a', 'b', 'c']) {
        small.respond(
          200,
          body: '1234',
          headers: cacheable,
          path: 'https://example.com/$path',
        );
      }
      await small.get(path: 'https://example.com/a');
      small.clock.advance(const Duration(seconds: 1));
      await small.get(path: 'https://example.com/b');
      small.clock.advance(const Duration(seconds: 1));
      // Using a makes b the least recently used.
      await small.get(path: 'https://example.com/a');
      small.clock.advance(const Duration(seconds: 1));
      await small.get(path: 'https://example.com/c');
      await settle();
      expect(await small.cache.contains('https://example.com/a'), isTrue);
      expect(await small.cache.contains('https://example.com/b'), isFalse);
      expect(await small.cache.contains('https://example.com/c'), isTrue);
      expect(await small.cache.totalBytes(), lessThanOrEqualTo(10));
    });

    test('eviction goes down to 90% of the limit', () async {
      final small = Harness(store: MemoryStore(maxEntries: 20));
      addTearDown(small.close);
      for (var i = 0; i < 21; i++) {
        final path = 'https://example.com/$i';
        small.respond(200, headers: cacheable, path: path);
        await small.get(path: path);
        small.clock.advance(const Duration(seconds: 1));
      }
      await settle();
      expect(await small.cache.count(), 18);
      // The oldest went first.
      expect(await small.cache.contains('https://example.com/2'), isFalse);
      expect(await small.cache.contains('https://example.com/3'), isTrue);
      expect(await small.cache.contains('https://example.com/20'), isTrue);
    });

    test('a store that sorts for eviction is trimmed the same way', () async {
      final small = Harness(
        store: _DefaultOrderStore(
          MemoryStore(
            maxEntries: 20,
            maxUnusedAge: const Duration(seconds: 30),
          ),
        ),
      );
      addTearDown(small.close);
      for (var i = 0; i < 21; i++) {
        final path = 'https://example.com/$i';
        small.respond(200, headers: cacheable, path: path);
        await small.get(path: path);
        small.clock.advance(const Duration(seconds: 1));
      }
      await settle();
      expect(await small.cache.count(), 18);
      expect(await small.cache.contains('https://example.com/2'), isFalse);
      expect(await small.cache.contains('https://example.com/3'), isTrue);
      // Entries 3 to 10 are now unused for more than 30 seconds.
      small.clock.advance(const Duration(seconds: 20));
      await small.cache.trim();
      expect(await small.cache.count(), 10);
      expect(await small.cache.contains('https://example.com/10'), isFalse);
      expect(await small.cache.contains('https://example.com/11'), isTrue);
    });

    test('maxEntries limits the number of entries', () async {
      final small = Harness(store: MemoryStore(maxEntries: 2));
      addTearDown(small.close);
      for (final path in ['a', 'b', 'c']) {
        small.respond(
          200,
          headers: cacheable,
          path: 'https://example.com/$path',
        );
        await small.get(path: 'https://example.com/$path');
        small.clock.advance(const Duration(seconds: 1));
      }
      await settle();
      expect(await small.cache.count(), 2);
      expect(await small.cache.contains('https://example.com/a'), isFalse);
    });

    test('expired entries without validators are evicted first', () async {
      final small = Harness(store: MemoryStore(maxEntries: 2));
      addTearDown(small.close);
      small
        ..respond(
          200,
          headers: {'cache-control': 'max-age=1', 'etag': '"x"'},
          path: 'https://example.com/old',
        )
        ..respond(
          200,
          headers: {'cache-control': 'max-age=1'},
          path: 'https://example.com/expired',
        )
        ..respond(200, headers: cacheable, path: 'https://example.com/new');
      await small.get(path: 'https://example.com/old');
      small.clock.advance(const Duration(seconds: 1));
      await small.get(path: 'https://example.com/expired');
      small.clock.advance(const Duration(seconds: 10));
      await small.get(path: 'https://example.com/new');
      await settle();
      expect(await small.cache.contains('https://example.com/old'), isTrue);
      expect(
        await small.cache.contains('https://example.com/expired'),
        isFalse,
      );
    });

    test('no-cache entries without validators are evicted first', () async {
      final small = Harness(store: MemoryStore(maxEntries: 2));
      addTearDown(small.close);
      small
        ..respond(200, headers: cacheable, path: 'https://example.com/old')
        ..respond(
          200,
          headers: {'cache-control': 'no-cache, max-age=3600'},
          path: 'https://example.com/no-cache',
        )
        ..respond(200, headers: cacheable, path: 'https://example.com/new');
      await small.get(path: 'https://example.com/old');
      small.clock.advance(const Duration(seconds: 1));
      await small.get(path: 'https://example.com/no-cache');
      small.clock.advance(const Duration(seconds: 1));
      await small.get(path: 'https://example.com/new');
      await settle();
      expect(await small.cache.contains('https://example.com/old'), isTrue);
      expect(
        await small.cache.contains('https://example.com/no-cache'),
        isFalse,
      );
    });

    test('stores reject a digest that is not 16 hex digits', () async {
      final store = MemoryStore();
      addTearDown(store.close);
      final entry = _entry('d', DateTime.utc(2026), 0);
      final writer = await store.openWrite(entry);
      expect(
        () => writer.commit(entry.copyWith(digest: 'ABC')),
        throwsArgumentError,
      );
    });

    test(
      'a response larger than the store is returned but not stored',
      () async {
        final small = Harness(store: MemoryStore(maxBytes: 4));
        addTearDown(small.close);
        small.respond(200, body: 'too large', headers: cacheable);
        final response = await small.get();
        expect(response.body, 'too large');
        expect(response.cacheInfo.isStored, isFalse);
        expect(await small.cache.count(), 0);
      },
    );

    test('a body over 90% of maxBytes is not stored', () async {
      final small = Harness(store: MemoryStore(maxBytes: 10));
      addTearDown(small.close);
      small
        ..respond(200, body: '1234567890', headers: cacheable)
        ..respond(
          200,
          body: '123456789',
          headers: cacheable,
          path: 'https://example.com/fits',
        );
      final tooLarge = await small.get();
      expect(tooLarge.cacheInfo.isStored, isFalse);
      final fits = await small.get(path: 'https://example.com/fits');
      expect(fits.cacheInfo.isStored, isTrue);
      expect(
        () => small.cache.put(
          url,
          List.filled(10, 0),
          freshFor: const Duration(minutes: 1),
        ),
        throwsArgumentError,
      );
    });

    test('a large body without Content-Length is not stored', () async {
      final small = Harness(store: MemoryStore(maxBytes: 4));
      addTearDown(small.close);
      small.serve(
        (_) => FakeResponse(
          200,
          body: Stream.fromIterable([
            [1, 2, 3],
            [4, 5, 6],
          ]),
          headers: cacheable,
        ),
      );
      final response = await small.get();
      expect(response.bodyBytes, [1, 2, 3, 4, 5, 6]);
      await settle();
      expect(await small.cache.count(), 0);
    });

    test('trim removes entries unused for maxUnusedAge', () async {
      final small = Harness(
        store: MemoryStore(maxUnusedAge: const Duration(days: 1)),
      );
      addTearDown(small.close);
      small.respond(200, headers: cacheable);
      await small.get();
      small.clock.advance(const Duration(days: 2));
      await small.cache.trim();
      expect(await small.cache.count(), 0);
    });

    test('trim runs on its own a minute after first use', () async {
      final small = Harness(
        store: MemoryStore(maxUnusedAge: const Duration(seconds: 30)),
      );
      addTearDown(small.close);
      small
        ..respond(200, headers: cacheable)
        ..respond(200, headers: cacheable, path: 'https://example.com/b');
      await small.get();
      small.clock.advance(const Duration(minutes: 2));
      await small.get(path: 'https://example.com/b');
      await settle();
      expect(await small.cache.contains(url), isFalse);
      expect(await small.cache.contains('https://example.com/b'), isTrue);
    });
  });

  group('stats', () {
    test('resetStats starts the counters again', () async {
      h.respond(200, headers: cacheable);
      await h.get();
      await h.get();
      expect(h.cache.stats.hits, 1);
      h.cache.resetStats();
      expect(h.cache.stats.hits, 0);
      expect(h.cache.stats.misses, 0);
    });
  });

  group('store conformance', () {
    test('MemoryStore conforms', () async {
      final report = await checkStoreConformance(MemoryStore.new);
      expect(report.failures, isEmpty, reason: '$report');
      expect(report.conforms, isTrue);
      expect(report.passed, isNotEmpty);
      expect(
        report.skipped.map((s) => s.check),
        contains('committed entries persist after reopening'),
      );
    });

    test('the default evictionCandidates conforms', () async {
      final report = await checkStoreConformance(
        () => _DefaultOrderStore(MemoryStore()),
      );
      expect(report.failures, isEmpty, reason: '$report');
    });

    test('MemoryFrontStore conforms', () async {
      final report = await checkStoreConformance(
        () => MemoryFrontStore(MemoryStore(), memoryMaxBytes: 1 << 20),
      );
      expect(report.failures, isEmpty, reason: '$report');
    });

    test('SplitStore conforms', () async {
      final report = await checkStoreConformance(
        () => SplitStore(MemoryStore(), onEvicted: (_) {}),
      );
      expect(report.failures, isEmpty, reason: '$report');
    });

    test('SplitStore merges the eviction order of its two parts', () async {
      final store = SplitStore(MemoryStore(), onEvicted: (_) {});
      addTearDown(store.close);
      final t0 = DateTime.utc(2026);
      Future<void> add(String name, int second, {bool authorized = false}) =>
          store
              .openWrite(_entry(name, t0, second, authorized: authorized))
              .then(
                (writer) => (writer..add([1])).commit(
                  _entry(name, t0, second, authorized: authorized, size: 1),
                ),
              );
      await add('a', 4);
      await add('b', 1, authorized: true);
      await add('c', 3, authorized: true);
      await add('d', 2);
      final order = await store.evictionCandidates(count: 3, now: t0);
      expect(order.map((e) => e.key.split('/').last), ['b', 'd', 'c']);
    });

    test('SplitStore moves an entry that becomes authorized to memory, '
        'unless it is too large', () async {
      final t0 = DateTime.utc(2026);
      for (final (size, memoryBytes, moves) in [
        (10, 100, true),
        (10, 4, false),
      ]) {
        final main = MemoryStore();
        final store = SplitStore(
          main,
          onEvicted: (_) {},
          memoryBytes: memoryBytes,
        );
        addTearDown(store.close);
        final entry = _entry('a', t0, 1, size: size);
        final writer = await store.openWrite(entry);
        writer.add(List.filled(size, 1));
        await writer.commit(entry);
        final body = await store.readToMove(entry);
        expect(body != null, moves, reason: '$memoryBytes');
        if (body == null) {
          // It stays in main as it was.
          expect((await main.get(entry.id))?.authorized, isFalse);
          continue;
        }
        await store.move(entry.copyWith(authorized: true), body);
        expect(await main.get(entry.id), isNull);
        final moved = (await store.get(entry.id))!;
        expect(moved.authorized, isTrue);
        final read = await store.openRead(moved);
        expect(await read!.body.expand((c) => c).toList(), hasLength(size));
      }
    });

    test('SplitStore does not move a version replaced meanwhile, and never '
        'keeps an authorized entry in main', () async {
      final t0 = DateTime.utc(2026);
      final main = MemoryStore();
      final store = SplitStore(main, onEvicted: (_) {});
      addTearDown(store.close);
      final newer = _entry('a', t0, 2, size: 1);
      final writer = await store.openWrite(newer);
      writer.add([2]);
      await writer.commit(newer);
      // The version that a request revalidated, stored before the newer one.
      final older = newer.copyWith(
        storedAt: t0.subtract(const Duration(hours: 1)),
      );
      expect(await store.readToMove(older), isNull);
      expect((await main.get(newer.id))?.storedAt, newer.storedAt);
      // An update that would mark it authorized in main removes it.
      await store.update(newer.copyWith(authorized: true));
      expect(await main.get(newer.id), isNull);
    });

    test('SplitStore reads the bodies to move one at a time', () async {
      final t0 = DateTime.utc(2026);
      final main = _HeldGetStore(MemoryStore());
      final store = SplitStore(main, onEvicted: (_) {});
      addTearDown(store.close);
      final entries = [
        _entry('a', t0, 1, size: 1),
        _entry('b', t0, 2, size: 1),
      ];
      for (final entry in entries) {
        final writer = await store.openWrite(entry);
        writer.add([1]);
        await writer.commit(entry);
      }
      main.hold = Completer<void>();
      final first = store.readToMove(entries[0]);
      final second = store.readToMove(entries[1]);
      await pumpEventQueue();
      // The second read starts when the first one ended.
      expect(main.gets, [entries[0].id]);
      main.hold!.complete();
      expect(await first, [1]);
      expect(await second, [1]);
      expect(main.gets, [entries[0].id, entries[1].id]);
    });

    test(
      'MemoryStore.openRead tells that the entry was stored again',
      () async {
        final t0 = DateTime.utc(2026);
        final store = MemoryStore();
        addTearDown(store.close);
        Future<CacheEntry> put(DateTime storedAt, List<int> body) async {
          final entry = _entry(
            'a',
            t0,
            1,
            size: body.length,
          ).copyWith(storedAt: storedAt);
          final writer = await store.openWrite(entry);
          writer.add(body);
          return writer.commit(entry);
        }

        final first = await put(t0, [1]);
        final second = await put(
          t0.add(const Duration(days: 1, microseconds: 250)),
          [2, 2],
        );
        final read = await store.openRead(first);
        expect(read!.replacedBy?.storedAt, second.storedAt);
        expect(await read.body.expand((c) => c).toList(), [2, 2]);
        expect((await store.openReadRange(first, 0, 1))!.replacedBy, isNotNull);
        expect((await store.openRead(second))!.replacedBy, isNull);
        // The same version, with its time kept to the millisecond.
        final rounded = second.copyWith(
          storedAt: DateTime.fromMillisecondsSinceEpoch(
            second.storedAt.millisecondsSinceEpoch,
            isUtc: true,
          ),
        );
        expect((await store.openRead(rounded))!.replacedBy, isNull);
      },
    );

    test('a failing store gets a readable report', () async {
      final report = await checkStoreConformance(_ForgetfulStore.new);
      expect(report.conforms, isFalse);
      final failure = report.failures.firstWhere(
        (f) => f.check == 'a committed entry can be read back',
      );
      expect(failure.expected, 'at least 5');
      expect(failure.actual, '0');
      expect('$report', contains('FAILED a committed entry can be read back'));
      expect('$report', contains('expected: at least 5'));
    });

    test('a check that hangs times out without stopping the others', () async {
      final report = await checkStoreConformance(
        _HangingStore.new,
        timeout: const Duration(milliseconds: 50),
      );
      expect(report.failures.map((f) => f.actual), contains('still running'));
      expect(report.passed, contains('a new store is empty'));
    });
  });
}

CacheEntry _entry(
  String name,
  DateTime t0,
  int second, {
  bool authorized = false,
  int size = 0,
}) {
  final key = 'https://example.com/$name';
  return CacheEntry(
    id: entryId(key, const <String, String?>{}),
    key: key,
    url: Uri.parse(key),
    statusCode: 200,
    headers: const {},
    requestTime: t0,
    responseTime: t0,
    storedAt: t0,
    lastAccessedAt: t0.add(Duration(seconds: second)),
    size: size,
    authorized: authorized,
  );
}

/// A store that uses the default [CacheStore.evictionCandidates] (which
/// sorts the entries) over [inner].
final class _DefaultOrderStore extends CacheStore {
  _DefaultOrderStore(this.inner);

  final CacheStore inner;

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

/// A store whose [get] waits for [hold] when it is set, and notes the ids
/// asked for in [gets].
final class _HeldGetStore extends _DefaultOrderStore {
  _HeldGetStore(super.inner);

  Completer<void>? hold;
  final gets = <String>[];

  @override
  Future<CacheEntry?> get(String id) async {
    final hold = this.hold;
    if (hold != null) {
      gets.add(id);
      await hold.future;
    }
    return super.get(id);
  }
}

/// Reports a size of 0 for every body.
final class _ForgetfulStore extends CacheStore {
  final _inner = MemoryStore();

  @override
  int get maxBytes => _inner.maxBytes;
  @override
  int? get maxEntries => _inner.maxEntries;
  @override
  Duration? get maxUnusedAge => _inner.maxUnusedAge;
  @override
  Future<List<CacheEntry>> variants(String key) => _inner.variants(key);
  @override
  Future<CacheEntry?> get(String id) => _inner.get(id);
  @override
  Future<List<CacheEntry>> entries() => _inner.entries();
  @override
  Future<StoredResponse?> openRead(CacheEntry entry) => _inner.openRead(entry);
  @override
  Future<Map<String, String>?> readHeaders(CacheEntry entry) =>
      _inner.readHeaders(entry);
  @override
  Future<CacheWriter> openWrite(CacheEntry entry) => _inner.openWrite(entry);
  @override
  Future<void> update(CacheEntry entry) => _inner.update(entry);
  @override
  Future<void> touch(String id, DateTime time) => _inner.touch(id, time);
  @override
  Future<void> remove(String id) => _inner.remove(id);
  @override
  Future<void> clear() => _inner.clear();
  @override
  Future<int> totalBytes() async => 0;
  @override
  Future<int> entryCount() => _inner.entryCount();
  @override
  Future<void> flush() => _inner.flush();
  @override
  Future<void> close() => _inner.close();
}

/// Never finishes a write.
final class _HangingStore extends CacheStore {
  final _inner = MemoryStore();

  @override
  int get maxBytes => _inner.maxBytes;
  @override
  int? get maxEntries => _inner.maxEntries;
  @override
  Duration? get maxUnusedAge => _inner.maxUnusedAge;
  @override
  Future<List<CacheEntry>> variants(String key) => _inner.variants(key);
  @override
  Future<CacheEntry?> get(String id) => _inner.get(id);
  @override
  Future<List<CacheEntry>> entries() => _inner.entries();
  @override
  Future<StoredResponse?> openRead(CacheEntry entry) => _inner.openRead(entry);
  @override
  Future<Map<String, String>?> readHeaders(CacheEntry entry) =>
      _inner.readHeaders(entry);
  @override
  Future<CacheWriter> openWrite(CacheEntry entry) =>
      Completer<CacheWriter>().future;
  @override
  Future<void> update(CacheEntry entry) => _inner.update(entry);
  @override
  Future<void> touch(String id, DateTime time) => _inner.touch(id, time);
  @override
  Future<void> remove(String id) => _inner.remove(id);
  @override
  Future<void> clear() => _inner.clear();
  @override
  Future<int> totalBytes() => _inner.totalBytes();
  @override
  Future<int> entryCount() => _inner.entryCount();
  @override
  Future<void> flush() => _inner.flush();
  @override
  Future<void> close() => _inner.close();
}
