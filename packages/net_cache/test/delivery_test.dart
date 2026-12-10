import 'dart:async';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:net_cache/net_cache.dart';
import 'package:net_cache/testing.dart';
import 'package:net_cache/src/body_digest.dart';
import 'package:test/test.dart';

/// A [MemoryStore] whose writers note in [events] each chunk they take.
final class _NotingStore extends CacheStore {
  _NotingStore(this.events, {this.slowWrites = false, this.failingAdd});

  final List<String> events;

  /// Whether each chunk takes 1 ms to write.
  final bool slowWrites;

  /// The add of a writer, counted from 1, that fails, if any.
  final int? failingAdd;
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
  Future<CacheWriter> openWrite(CacheEntry entry) async => _NotingWriter(
    await inner.openWrite(entry),
    events,
    slow: slowWrites,
    failingAdd: failingAdd,
  );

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

final class _NotingWriter implements CacheWriter {
  _NotingWriter(this.inner, this.events, {this.slow = false, this.failingAdd});

  final CacheWriter inner;
  final List<String> events;
  final bool slow;
  final int? failingAdd;
  var _chunks = 0;

  @override
  void add(List<int> chunk) {
    if (_chunks + 1 == failingAdd) throw StateError('The disk is full.');
    events.add('write ${_chunks++}');
    if (slow) {
      final watch = Stopwatch()..start();
      while (watch.elapsedMicroseconds < 1000) {}
    }
    inner.add(chunk);
  }

  @override
  Future<CacheEntry> commit(CacheEntry entry) => inner.commit(entry);

  @override
  Future<void> abort() => inner.abort();
}

/// Answers with [chunks], one after another.
final class _ChunksClient extends http.BaseClient {
  _ChunksClient(this.chunks);

  final List<Uint8List> chunks;
  var requests = 0;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    requests++;
    return http.StreamedResponse(
      Stream.fromIterable(chunks),
      200,
      contentLength: chunks.fold<int>(0, (n, c) => n + c.length),
      headers: {'cache-control': 'max-age=60'},
      request: request,
    );
  }
}

/// A timer that never fires, as a timer of zero duration in a widget test
/// that pumps without a duration.
final class _StalledTimer implements Timer {
  @override
  bool get isActive => true;

  @override
  int get tick => 0;

  @override
  void cancel() {}
}

Uint8List _bytes(int length, int seed) {
  final bytes = Uint8List(length);
  for (var i = 0; i < length; i++) {
    bytes[i] = (i * 7 + seed) & 0xff;
  }
  return bytes;
}

void main() {
  test('a chunk reaches the reader before it is written to the store and '
      'digested, and the stored body is the body', () async {
    final events = <String>[];
    final chunks = [
      _bytes(5 << 20, 1),
      _bytes(64 * 1024, 2),
      _bytes(3, 3),
      _bytes(100000, 4),
    ];
    final body = Uint8List.fromList([for (final c in chunks) ...c]);
    final cache = NetCache(
      store: _NotingStore(events),
      client: _ChunksClient(chunks),
      memoryMaxBytes: 0,
      logLevel: LogLevel.none,
    );
    addTearDown(cache.close);
    final response = await cache.send(
      http.Request('GET', Uri.parse('https://example.com/video')),
    );
    final received = BytesBuilder(copy: false);
    var read = 0;
    await response.stream.forEach((chunk) {
      events.add('read ${read++}');
      received.add(chunk);
    });
    expect(received.takeBytes(), body);
    // Stored once the readers have the whole body.
    final entry = await cache.entryOf(response);
    expect(entry!.digest, bodyDigest(body));
    expect(events.first, 'read 0');
    expect(events.indexOf('read 0'), lessThan(events.indexOf('write 0')));
    final stored = await cache.get(Uri.parse('https://example.com/video'));
    expect(stored.cacheInfo.source, CacheSource.cache);
    expect(stored.bodyBytes, body);
  });

  test('a body under 512 KB is read and stored with no timer of zero '
      'duration, which a test with a fake clock would have to run', () async {
    // Timers of zero duration never fire in this zone, as in a widget test
    // that pumps without a duration.
    final zone = Zone.current.fork(
      specification: ZoneSpecification(
        createTimer: (self, parent, zone, duration, f) =>
            duration == Duration.zero
            ? _StalledTimer()
            : parent.createTimer(zone, duration, f),
      ),
    );
    final chunks = [for (var i = 0; i < 6; i++) _bytes(80 * 1024, i)];
    final body = Uint8List.fromList([for (final c in chunks) ...c]);
    final url = Uri.parse('https://example.com/image');
    late NetCache cache;
    final read = zone.run(() async {
      cache = NetCache(
        store: _NotingStore([], slowWrites: true),
        client: _ChunksClient(chunks),
        memoryMaxBytes: 0,
        logLevel: LogLevel.none,
      );
      final first = await cache.get(url);
      final again = await cache.get(url);
      return (first.bodyBytes, again.cacheInfo.source);
    });
    final (bytes, source) = await read.timeout(const Duration(seconds: 5));
    addTearDown(() => zone.run(cache.close));
    expect(bytes, body);
    expect(source, CacheSource.cache);
  });

  test('a request right after a whole body was read, while it is written, '
      'is answered from the store', () async {
    final body = _bytes(8 << 20, 5);
    final client = _ChunksClient([body]);
    final cache = NetCache(
      // Written slowly, so that the reader leaves while it is.
      store: _NotingStore([], slowWrites: true),
      client: client,
      memoryMaxBytes: 0,
      logLevel: LogLevel.none,
    );
    addTearDown(cache.close);
    final url = Uri.parse('https://example.com/whole');
    final response = await cache.send(http.Request('GET', url));
    // The stream of the reader ends once it has the whole body, while the
    // body is still written.
    await response.stream.drain<void>();
    final again = await cache.get(url, policy: CachePolicy.cacheOnly);
    expect(again.statusCode, 200);
    expect(again.bodyBytes, body);
    expect(client.requests, 1);
  });

  test('a body of one chunk of 600 KB is read whole although the timers of '
      'zero duration never run, as in a test with a fake clock', () async {
    final zone = Zone.current.fork(
      specification: ZoneSpecification(
        createTimer: (self, parent, zone, duration, f) =>
            duration == Duration.zero
            ? _StalledTimer()
            : parent.createTimer(zone, duration, f),
      ),
    );
    final body = _bytes(600 * 1024, 7);
    final events = <String>[];
    late NetCache cache;
    final read = zone.run(() async {
      cache = NetCache(
        store: _NotingStore(events),
        client: _ChunksClient([body]),
        memoryMaxBytes: 0,
        logLevel: LogLevel.none,
      );
      return (await cache.get(Uri.parse('https://example.com/large')))
          .bodyBytes;
    });
    expect(await read.timeout(const Duration(seconds: 5)), body);
    // (The cache is not closed: its close would wait 5 seconds for the
    // body, whose store waits for a timer that never runs here.)
    // A chunk this large is written after a return to the event loop, so
    // that its readers take it first: nothing of it is written before.
    await pumpEventQueue();
    expect(events, isEmpty);
  });

  test('a body that turns out too large for the store ends its response '
      'although the timers of zero duration never run', () async {
    final zone = Zone.current.fork(
      specification: ZoneSpecification(
        createTimer: (self, parent, zone, duration, f) =>
            duration == Duration.zero
            ? _StalledTimer()
            : parent.createTimer(zone, duration, f),
      ),
    );
    // No Content-Length: the store of the body starts, and stops at the
    // second chunk, while the first waits for a timer to be written.
    final chunks = [_bytes(600 * 1024, 3), _bytes(600 * 1024, 4)];
    late NetCache cache;
    final read = zone.run(() async {
      cache = NetCache(
        store: MemoryStore(maxBytes: 1 << 20),
        client: MockClient.streaming(
          (request, _) async => http.StreamedResponse(
            Stream.fromIterable(chunks),
            200,
            headers: {'cache-control': 'max-age=60'},
          ),
        ),
        memoryMaxBytes: 0,
        logLevel: LogLevel.none,
      );
      return (await cache.get(Uri.parse('https://example.com/too-large')))
          .bodyBytes;
    });
    final bytes = await read.timeout(const Duration(seconds: 5));
    addTearDown(() => zone.run(cache.close));
    expect(bytes.length, 1200 * 1024);
  });

  test('a FakeNetwork sends a large body in parts, as a network does, '
      'which is read and stored with no timer of zero duration', () async {
    final zone = Zone.current.fork(
      specification: ZoneSpecification(
        createTimer: (self, parent, zone, duration, f) =>
            duration == Duration.zero
            ? _StalledTimer()
            : parent.createTimer(zone, duration, f),
      ),
    );
    final body = _bytes(3 << 20, 9);
    final url = Uri.parse('https://example.com/parts');
    final network = FakeNetwork()
      ..on(
        url,
        (_) => FakeResponse(
          200,
          body: body,
          headers: {'cache-control': 'max-age=60'},
        ),
      );
    final sent = await network.send(http.Request('GET', url));
    final parts = await sent.stream.toList();
    expect(parts.length, greaterThan(1));
    expect(parts.every((part) => part.length <= 64 * 1024), isTrue);
    expect(parts.expand((part) => part).toList(), body);
    late NetCache cache;
    final read = zone.run(() async {
      cache = NetCache(
        store: MemoryStore(),
        client: network,
        memoryMaxBytes: 0,
        logLevel: LogLevel.none,
      );
      final first = await cache.get(url);
      // Stored, with no timer to run first.
      final count = await cache.count();
      final again = await cache.get(url);
      return (first.bodyBytes, count, again.cacheInfo.source);
    });
    final (bytes, count, source) = await read.timeout(
      const Duration(seconds: 5),
    );
    addTearDown(() => zone.run(cache.close));
    expect(bytes, body);
    expect(count, 1);
    expect(source, CacheSource.cache);
  });

  test('the bytes of a whole body can be changed by the caller once it '
      'ended, also while they wait to be stored', () async {
    final body = _bytes(1 << 20, 9);
    final cache = NetCache(
      store: _NotingStore([]),
      client: _ChunksClient([Uint8List.fromList(body)]),
      memoryMaxBytes: 0,
      logLevel: LogLevel.none,
    );
    addTearDown(cache.close);
    final url = Uri.parse('https://example.com/changed');
    final bytes = await cache.getBytes(url);
    expect(bytes, body);
    bytes.fillRange(0, bytes.length, 0);
    await cache.flush();
    final stored = await cache.get(url, policy: CachePolicy.cacheOnly);
    expect(stored.bodyBytes, body);
  });

  test('the bytes of a response served from a MemoryStore are the '
      'caller\'s own', () async {
    final body = _bytes(10000, 11);
    final cache = NetCache(
      store: MemoryStore(maxBytes: 64 << 20),
      client: _ChunksClient([Uint8List.fromList(body)]),
      logLevel: LogLevel.none,
    );
    addTearDown(cache.close);
    final url = Uri.parse('https://example.com/memory');
    await cache.getBytes(url);
    await cache.flush();
    final hit = await cache.getBytes(url);
    expect(hit, body);
    hit.fillRange(0, hit.length, 0);
    expect(await cache.getBytes(url), body);
  });

  for (final method in ['get', 'getBytes', 'post']) {
    test('the bytes that $method returns for a body that came in one chunk '
        'and went to the memory layer are the caller\'s own', () async {
      final body = _bytes(10000, 13);
      final cache = NetCache(
        // The memory layer in front of a store that does not keep the
        // bodies in memory itself.
        store: _NotingStore([]),
        client: _ChunksClient([Uint8List.fromList(body)]),
        memoryMaxBytes: 8 << 20,
        logLevel: LogLevel.none,
      );
      addTearDown(cache.close);
      final url = Uri.parse('https://example.com/kept');
      Future<Uint8List> read() async => switch (method) {
        'get' => (await cache.get(url)).bodyBytes,
        'post' => (await cache.post(
          url,
          body: 'query',
          cachePost: const CachePost(freshFor: Duration(minutes: 1)),
        )).bodyBytes,
        _ => await cache.getBytes(url),
      };
      // From the network: the memory layer keeps the chunk that arrived.
      final first = await read();
      expect(first, body);
      first.fillRange(0, first.length, 0);
      await cache.flush();
      // From the memory layer.
      final second = await read();
      expect(second, body);
      second.fillRange(0, second.length, 0);
      expect(await read(), body);
    });
  }

  test('a download pauses while more than 16 MB wait to be written', () async {
    // Chunks of 1 MB (less than a reader may have waiting), as fast as the
    // event loop goes, and 1 ms for each write of 64 KB: the writes fall
    // behind.
    final source = StreamController<List<int>>();
    var paused = false;
    source.onPause = () {
      paused = true;
    };
    source.onListen = () async {
      for (var i = 0; i < 48; i++) {
        // As fast as the network would give it, but not while paused.
        while (source.isPaused) {
          await Future<void>.delayed(const Duration(milliseconds: 1));
        }
        source.add(Uint8List(1 << 20));
        await Future<void>.delayed(Duration.zero);
      }
      await source.close();
    };
    final client = MockClient.streaming(
      (request, _) async => http.StreamedResponse(
        source.stream,
        200,
        contentLength: 48 << 20,
        headers: {'cache-control': 'max-age=60'},
      ),
    );
    final cache = NetCache(
      store: _NotingStore([], slowWrites: true),
      client: client,
      memoryMaxBytes: 0,
      logLevel: LogLevel.none,
    );
    addTearDown(cache.close);
    final body = await cache.getBytes(Uri.parse('https://example.com/large'));
    expect(body, hasLength(48 << 20));
    expect(paused, isTrue);
  });

  test('a body is stored when its reader leaves at its last byte, before '
      'the stream ends', () async {
    final body = _bytes(1000, 17);
    final client = MockClient.streaming((request, _) async {
      final source = StreamController<List<int>>();
      source.onListen = () async {
        source.add(body);
        // The end of the stream comes a moment later.
        await Future<void>.delayed(const Duration(milliseconds: 50));
        await source.close();
      };
      return http.StreamedResponse(
        source.stream,
        200,
        contentLength: body.length,
        headers: {'cache-control': 'max-age=60'},
      );
    });
    final cache = NetCache(
      store: MemoryStore(maxBytes: 1 << 20),
      client: client,
      memoryMaxBytes: 0,
      logLevel: LogLevel.none,
    );
    addTearDown(cache.close);
    final url = Uri.parse('https://example.com/last');
    final response = await cache.send(http.Request('GET', url));
    final all = Completer<void>();
    late StreamSubscription<List<int>> subscription;
    var received = 0;
    subscription = response.stream.listen((chunk) {
      received += chunk.length;
      if (received == body.length) {
        // As a player that has the bytes of the Content-Length.
        subscription.cancel().ignore();
        all.complete();
      }
    });
    await all.future;
    await cache.flush();
    final again = await cache.get(url, policy: CachePolicy.cacheOnly);
    expect(again.statusCode, 200);
    expect(again.bodyBytes, body);
  });

  test('a download that stops and is not kept writes none of the chunks '
      'that wait', () async {
    final events = <String>[];
    // Half of the body arrives, in one chunk; with no validator, the
    // download cannot continue later.
    final source = StreamController<List<int>>();
    final cache = NetCache(
      store: _NotingStore(events),
      client: MockClient.streaming(
        (request, _) async => http.StreamedResponse(
          source.stream,
          200,
          contentLength: 16 << 20,
          headers: {'cache-control': 'max-age=60'},
        ),
      ),
      memoryMaxBytes: 0,
      logLevel: LogLevel.none,
    );
    addTearDown(cache.close);
    final url = Uri.parse('https://example.com/left');
    final response = await cache.send(http.Request('GET', url));
    final left = Completer<void>();
    late StreamSubscription<List<int>> subscription;
    subscription = response.stream.listen((chunk) {
      // The reader leaves with the first chunk, before it is written.
      subscription.cancel().ignore();
      left.complete();
    });
    source.add(Uint8List(8 << 20));
    await left.future.timeout(const Duration(seconds: 5));
    await cache.flush();
    await pumpEventQueue();
    expect(events, isEmpty);
    expect(await cache.count(), 0);
    unawaited(source.close());
  });

  test('the same is stored and reported, in the same order, with the work '
      'done on timers and without them', () async {
    // What a cache does with the same requests: the writes of the store
    // in their order, what the callers read, the changes in their order,
    // and what is stored in the end. (Whether a caller goes on before or
    // after the write of the body it read is what differs.)
    Future<Map<String, List<String>>> run({required bool withoutTimers}) async {
      if (withoutTimers) runCacheWorkWithoutTimers();
      addTearDown(runCacheWorkWithTimers);
      final writes = <String>[];
      final events = <String>[];
      final reads = <String>[];
      final bodies = {
        '/small': [_bytes(1000, 1)],
        '/chunk': [_bytes(600 * 1024, 2)],
        '/large': [_bytes(3 << 20, 3)],
        '/parts': [for (var i = 0; i < 32; i++) _bytes(64 * 1024, 4 + i)],
      };
      final cache = NetCache(
        store: _NotingStore(writes),
        client: MockClient.streaming(
          (request, _) async => http.StreamedResponse(
            Stream.fromIterable(bodies[request.url.path]!),
            200,
            headers: {'cache-control': 'max-age=60'},
          ),
        ),
        memoryMaxBytes: 0,
        logLevel: LogLevel.none,
      );
      final changes = cache.updates.listen(
        (change) => events.add('${change.type.name} ${change.key}'),
      );
      for (final path in bodies.keys) {
        final url = Uri.parse('https://example.com$path');
        final read = await cache.getBytes(url);
        reads.add('read $path ${read.length} ${bodyDigest(read)}');
        await cache.flush();
        // Stored again with the same content.
        await cache.getBytes(url, policy: CachePolicy.reload);
        await cache.flush();
      }
      await cache.removeWhere((entry) => '${entry.url}'.contains('parts'));
      final stored = [
        for (final entry in await cache.entries())
          'entry ${entry.url} ${entry.size} ${entry.digest}',
      ];
      await changes.cancel();
      await cache.close();
      runCacheWorkWithTimers();
      return {
        'writes': writes,
        'changes': events,
        'reads': reads,
        'stored': stored,
      };
    }

    final withTimers = await run(withoutTimers: false);
    final withoutTimers = await run(withoutTimers: true);
    expect(withTimers['changes'], contains(startsWith('stored ')));
    expect(withTimers['changes'], contains(startsWith('notModified ')));
    expect(withTimers['changes']!.last, startsWith('invalidated '));
    expect(withTimers['stored'], hasLength(3));
    expect(withTimers['writes'], hasLength(greaterThan(100)));
    for (final what in withTimers.keys) {
      expect(withoutTimers[what], withTimers[what], reason: what);
    }
  });

  test('a body of one chunk of 20 MB ends its response although the timers '
      'of zero duration never run', () async {
    final zone = Zone.current.fork(
      specification: ZoneSpecification(
        createTimer: (self, parent, zone, duration, f) =>
            duration == Duration.zero
            ? _StalledTimer()
            : parent.createTimer(zone, duration, f),
      ),
    );
    final body = Uint8List(20 << 20);
    late NetCache cache;
    final read = zone.run(() async {
      cache = NetCache(
        store: _NotingStore([]),
        client: _ChunksClient([body]),
        memoryMaxBytes: 0,
        logLevel: LogLevel.none,
      );
      return (await cache.getBytes(Uri.parse('https://example.com/huge')))
          .length;
    });
    expect(await read.timeout(const Duration(seconds: 5)), body.length);
    // (Not closed, as above: the store of the body waits for a timer.)
  });

  test('a write that fails in the middle of a chunk ends the store, not the '
      'response', () async {
    final errors = <Object>[];
    final body = _bytes(300 * 1024, 13);
    final cache = NetCache(
      // The second piece of the chunk fails.
      store: _NotingStore([], failingAdd: 2),
      client: _ChunksClient([body]),
      memoryMaxBytes: 0,
      logLevel: LogLevel.none,
      onError: (error, _) => errors.add(error),
    );
    addTearDown(cache.close);
    final response = await cache.get(Uri.parse('https://example.com/failed'));
    expect(response.bodyBytes, body);
    await cache.flush();
    expect(await cache.count(), 0);
    expect(errors.single, isA<NetCacheStoreException>());
  });

  test('a body that arrived whole is stored after its reader ended, while '
      'it was still written', () async {
    final body = _bytes(8 << 20, 5);
    final cache = NetCache(
      // Written slowly, so that the reader leaves while it is.
      store: _NotingStore([], slowWrites: true),
      client: _ChunksClient([body]),
      memoryMaxBytes: 0,
      logLevel: LogLevel.none,
    );
    addTearDown(cache.close);
    final url = Uri.parse('https://example.com/whole');
    final stored = cache.updates.firstWhere(
      (change) => change.type == CacheChangeType.stored,
    );
    final response = await cache.send(http.Request('GET', url));
    // The stream of the reader ends once it has the whole body.
    await response.stream.drain<void>();
    await stored.timeout(const Duration(seconds: 5));
    final again = await cache.get(url, policy: CachePolicy.cacheOnly);
    expect(again.statusCode, 200);
    expect(again.bodyBytes, body);
  });
}
