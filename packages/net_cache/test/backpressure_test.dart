import 'dart:async';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:net_cache/net_cache.dart';
import 'package:net_cache/src/net_cache.dart'
    show debugLargestWaitingBytes, debugResetLargestWaitingBytes;
import 'package:test/test.dart';

/// A client whose body is produced chunk by chunk, only while it is
/// listened to and not paused, and that counts what it produced.
final class _CountingClient extends http.BaseClient {
  _CountingClient({
    required this.chunks,
    this.delay = Duration.zero,
    this.withLength = true,
  });

  static const chunkBytes = 64 * 1024;

  final int chunks;

  /// The time between two chunks, on average: a timer that wakes up late
  /// (Windows wakes timers up every 15.6 ms or so) does not slow the body
  /// down, since the next chunks catch up, by at most 10 chunks.
  final Duration delay;

  /// Whether the response has a Content-Length.
  final bool withLength;
  int produced = 0;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    Stream<List<int>> body() async* {
      final clock = Stopwatch()..start();
      var next = Duration.zero;
      for (var i = 0; i < chunks; i++) {
        produced++;
        yield Uint8List(chunkBytes);
        next += delay;
        final now = clock.elapsed;
        if (now - next > delay * 10) next = now - delay * 10;
        await Future<void>.delayed(next > now ? next - now : Duration.zero);
      }
    }

    return http.StreamedResponse(
      body(),
      200,
      contentLength: withLength ? chunks * chunkBytes : null,
      headers: {'cache-control': 'max-age=60'},
      request: request,
    );
  }
}

/// A server of large bodies (byte i of a path is a function of i and of
/// the path) with an ETag, that answers `Range: bytes=N-` with a 206 when
/// [ranges] is true, and of small bodies under `/small`.
final class _MediaClient extends http.BaseClient {
  _MediaClient({this.ranges = true, this.validator = true});

  static const length = 400 * _CountingClient.chunkBytes;

  final bool ranges;
  final bool validator;
  final requests = <http.BaseRequest>[];

  static int byteAt(String path, int i) => (i * 7 + path.length) & 0xff;

  /// The bytes of [path] from [start] to [end] (exclusive), in chunks.
  static Stream<List<int>> bodyOf(
    String path,
    int start, [
    int end = length,
  ]) async* {
    // byteAt repeats every 256 bytes: chunks are views of one pattern, so
    // that the bodies are produced quickly on every platform.
    const step = _CountingClient.chunkBytes;
    final pattern = Uint8List.fromList([
      for (var i = 0; i < step + 256; i++) byteAt(path, i),
    ]);
    for (var at = start; at < end; at += step) {
      final stop = at + step < end ? at + step : end;
      final offset = at % 256;
      yield Uint8List.sublistView(pattern, offset, offset + stop - at);
      await Future<void>.delayed(Duration.zero);
    }
  }

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    requests.add(request);
    final path = request.url.path;
    if (path.startsWith('/small')) {
      return http.StreamedResponse(
        Stream.value(Uint8List(10)),
        200,
        contentLength: 10,
        request: request,
      );
    }
    var start = 0;
    final range = request.headers['range'];
    if (ranges && range != null) {
      start = int.parse(RegExp(r'bytes=(\d+)-').firstMatch(range)!.group(1)!);
    }
    return http.StreamedResponse(
      bodyOf(path, start),
      start > 0 ? 206 : 200,
      contentLength: length - start,
      headers: {
        'cache-control': 'max-age=60',
        if (validator) 'etag': '"v1"',
        if (ranges) 'accept-ranges': 'bytes',
        if (start > 0) 'content-range': 'bytes $start-${length - 1}/$length',
      },
      request: request,
    );
  }
}

/// A [_MediaClient] that never answers a request with a Range header, and
/// ignores its abort trigger.
final class _NoContinueClient extends _MediaClient {
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    if (request.headers.containsKey('range')) {
      return Completer<http.StreamedResponse>().future;
    }
    return super.send(request);
  }
}

/// A server of large bodies that answers the first request for a path with
/// a 200 and a request with a Range header with [reply].
final class _ContinueClient extends http.BaseClient {
  _ContinueClient(this.reply, {this.firstHeaders = const {'etag': '"v1"'}});

  /// The response to a request for [path] with `Range: bytes=<start>-`.
  final http.StreamedResponse Function(
    http.BaseRequest request,
    String path,
    int start,
  )
  reply;

  /// The validator headers of the first response.
  final Map<String, String> firstHeaders;

  final requests = <http.BaseRequest>[];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    requests.add(request);
    final path = request.url.path;
    final range = request.headers['range'];
    if (range != null) {
      final start = int.parse(
        RegExp(r'bytes=(\d+)-').firstMatch(range)!.group(1)!,
      );
      return reply(request, path, start);
    }
    return http.StreamedResponse(
      _MediaClient.bodyOf(path, 0),
      200,
      contentLength: _MediaClient.length,
      headers: {
        'cache-control': 'max-age=60',
        'accept-ranges': 'bytes',
        ...firstHeaders,
      },
      request: request,
    );
  }
}

/// A server whose body, with a Content-Length, an ETag and
/// `Accept-Ranges: bytes`, never ends after its last byte. It fails a
/// request with a Range header.
final class _NoEndClient extends http.BaseClient {
  /// 65 chunks: a reader that took one pauses the download with the other
  /// 64 (4 MB) waiting, when every byte arrived but not the end.
  static const length = 65 * _CountingClient.chunkBytes;

  final requests = <http.BaseRequest>[];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    requests.add(request);
    if (request.headers.containsKey('range')) {
      throw http.ClientException('Range not expected', request.url);
    }
    // Never closed: the body has no end.
    // ignore: close_sinks
    final body = StreamController<List<int>>();
    unawaited(body.addStream(_MediaClient.bodyOf(request.url.path, 0, length)));
    return http.StreamedResponse(
      body.stream,
      200,
      contentLength: length,
      headers: {'etag': '"v1"', 'accept-ranges': 'bytes'},
      request: request,
    );
  }
}

/// Reads the body of a request for [url] through [cache], pausing after
/// the first chunk long enough for the download to give up its
/// connection. Completes with the bytes, or with the error of the body.
Future<List<int>> _readPausedOnce(NetCache cache, Uri url) async {
  final response = await cache.send(http.Request('GET', url));
  final bytes = <int>[];
  final first = Completer<void>();
  // Cancelled by asFuture when the body ends or fails.
  // ignore: cancel_subscriptions
  final subscription = response.stream.listen((chunk) {
    bytes.addAll(chunk);
    if (!first.isCompleted) first.complete();
  });
  await first.future;
  subscription.pause();
  await Future<void>.delayed(const Duration(milliseconds: 2500));
  subscription.resume();
  await subscription.asFuture<void>().timeout(const Duration(seconds: 20));
  return bytes;
}

void _expectMovie(List<int> body, String path) {
  expect(body.length, _MediaClient.length);
  for (var i = 0; i < body.length; i += 4093) {
    expect(body[i], _MediaClient.byteAt(path, i), reason: '$i');
  }
}

/// A [_MediaClient] without ranges whose responses under `/hold` wait
/// for [gate], holding their connections meanwhile.
final class _HoldClient extends _MediaClient {
  _HoldClient() : super(ranges: false);

  final gate = Completer<void>();

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (request.url.path.startsWith('/hold')) {
      await gate.future;
      return http.StreamedResponse(
        Stream.value(Uint8List(10)),
        200,
        contentLength: 10,
        request: request,
      );
    }
    return super.send(request);
  }
}

const _isWeb = bool.fromEnvironment('dart.library.js_interop');

/// Whether [future] completes within a short time.
Future<bool> _completesSoon(Future<void> future) => future
    .then((_) => true)
    .timeout(const Duration(milliseconds: 100), onTimeout: () => false);

void main() {
  for (final (name, ranges, validator) in [
    ('that can be continued', true, true),
    ('without ranges', false, true),
    ('without a validator', true, false),
  ]) {
    test('paused downloads $name give up their connections', () async {
      final client = _MediaClient(ranges: ranges, validator: validator);
      final cache = NetCache(client: client, memoryMaxBytes: 0);
      addTearDown(cache.close);
      final subscriptions = <StreamSubscription<List<int>>>[];
      final received = <List<int>>[];
      for (var i = 0; i < 6; i++) {
        final response = await cache.send(
          http.Request('GET', Uri.parse('https://example.com/movie$i')),
        );
        final bytes = <int>[];
        received.add(bytes);
        final first = Completer<void>();
        // Cancelled by asFuture when the body ends, or by the tear-down.
        // ignore: cancel_subscriptions
        final subscription = response.stream.listen((chunk) {
          bytes.addAll(chunk);
          if (!first.isCompleted) first.complete();
        });
        await first.future;
        subscription.pause();
        subscriptions.add(subscription);
      }
      addTearDown(() async {
        for (final s in subscriptions) {
          await s.cancel();
        }
      });
      // Every connection of the host is held by a paused download: a
      // request for the same host gets one once they give them up, about
      // 2 seconds after the downloads pause. Without that, it would wait
      // until the paused bodies are read: the timeout leaves room for slow
      // platforms such as wasm.
      final small = await cache
          .send(http.Request('GET', Uri.parse('https://example.com/small')))
          .timeout(const Duration(seconds: 20));
      expect((await small.stream.toBytes()).length, 10);
      // A body that can be continued gives up its connection too, except
      // on the web, where the Range request of the continuation would need
      // CORS permissions that the server may not give.
      final first = client.requests.firstWhere((r) => r.url.path == '/movie0');
      expect(
        await _completesSoon((first as http.Abortable).abortTrigger!),
        ranges && validator && !_isWeb,
      );
      // A paused download goes on where it stopped when read again.
      subscriptions[0].resume();
      await subscriptions[0].asFuture<void>();
      final path = '/movie0';
      expect(received[0].length, _MediaClient.length);
      for (var i = 0; i < received[0].length; i += 4093) {
        expect(received[0][i], _MediaClient.byteAt(path, i), reason: '$i');
      }
      final resumed = client.requests.where(
        (r) => r.url.path == path && r.headers.containsKey('range'),
      );
      if (ranges && validator && !_isWeb) {
        expect(resumed, isNotEmpty);
        expect(resumed.first.headers['if-range'], '"v1"');
      } else {
        expect(resumed, isEmpty);
      }
    }, timeout: const Timeout(Duration(seconds: 30)));
  }

  test('a download paused again while it waits for a connection goes on '
      'when it gets one', () async {
    final client = _HoldClient();
    final cache = NetCache(
      client: client,
      memoryMaxBytes: 0,
      idleTimeout: const Duration(seconds: 4),
    );
    addTearDown(cache.close);
    // A conditional request passes through: the reader pauses the
    // download itself.
    final response = await cache.send(
      http.Request('GET', Uri.parse('https://example.com/movie'))
        ..headers['if-none-match'] = '"other"',
    );
    final bytes = <int>[];
    final first = Completer<void>();
    // Cancelled by asFuture when the body ends.
    // ignore: cancel_subscriptions
    final subscription = response.stream.listen((chunk) {
      bytes.addAll(chunk);
      if (!first.isCompleted) first.complete();
    });
    await first.future;
    subscription.pause();
    // Paused long enough to give up its connection, which other requests
    // then hold.
    await Future<void>.delayed(const Duration(milliseconds: 2500));
    final held = [
      for (var i = 0; i < 6; i++)
        cache.send(
          http.Request('GET', Uri.parse('https://example.com/hold$i')),
        ),
    ];
    await Future<void>.delayed(const Duration(milliseconds: 100));
    // Read again, paused and read again while it waits for a connection.
    subscription.resume();
    await Future<void>.delayed(const Duration(milliseconds: 100));
    subscription.pause();
    await Future<void>.delayed(const Duration(milliseconds: 100));
    subscription.resume();
    client.gate.complete();
    for (final r in held) {
      await (await r).stream.drain<void>();
    }
    // Stuck, it would fail with an idle timeout.
    await subscription.asFuture<void>().timeout(const Duration(seconds: 20));
    expect(bytes.length, _MediaClient.length);
  }, timeout: const Timeout(Duration(seconds: 30)));

  // On the web, a paused download keeps its connection: there is no
  // continuation.
  test(
    'a paused download that the server does not continue fails with a '
    'response timeout',
    () async {
      final cache = NetCache(
        client: _NoContinueClient(),
        memoryMaxBytes: 0,
        responseTimeout: const Duration(seconds: 1),
      );
      addTearDown(cache.close);
      final response = await cache.send(
        http.Request('GET', Uri.parse('https://example.com/movie')),
      );
      final first = Completer<void>();
      // Cancelled by asFuture when the body fails.
      // ignore: cancel_subscriptions
      final subscription = response.stream.listen((_) {
        if (!first.isCompleted) first.complete();
      });
      await first.future;
      subscription.pause();
      await Future<void>.delayed(const Duration(milliseconds: 2500));
      subscription.resume();
      await expectLater(
        subscription.asFuture<void>().timeout(const Duration(seconds: 5)),
        throwsA(
          isA<NetCacheTimeoutException>().having(
            (e) => e.phase,
            'phase',
            TimeoutPhase.response,
          ),
        ),
      );
    },
    timeout: const Timeout(Duration(seconds: 30)),
    testOn: 'vm',
  );

  for (final stored in [true, false]) {
    test('a body that arrives in one chunk of more than 8 MB is read'
        '${stored ? ' (stored)' : ' (not stored)'}', () async {
      const length = 10 * 1024 * 1024;
      final client = MockClient.streaming(
        (request, _) async => http.StreamedResponse(
          Stream.value(Uint8List(length)),
          200,
          contentLength: length,
          headers: {'cache-control': 'max-age=60'},
          request: request,
        ),
      );
      final cache = NetCache(
        client: client,
        store: MemoryStore(maxBytes: stored ? 64 << 20 : 1024),
        memoryMaxBytes: 0,
      );
      addTearDown(cache.close);
      final response = await cache.send(
        http.Request('GET', Uri.parse('https://example.com/big')),
      );
      final body = await response.stream.toBytes().timeout(
        const Duration(seconds: 5),
      );
      expect(body.length, length);
    });
  }

  for (final stored in [true, false]) {
    test(
      'a reader that stops after another one fell behind holds a few MB, '
      'not the rest of the body${stored ? ' (stored)' : ' (not stored)'}',
      () async {
        // 64 MB, slowly enough that much more than a few MB is left when
        // B stops.
        final client = _CountingClient(
          chunks: 1000,
          delay: const Duration(milliseconds: 1),
        );
        final cache = NetCache(
          client: client,
          store: MemoryStore(maxBytes: stored ? 128 << 20 : 1024),
          memoryMaxBytes: 0,
          logLevel: LogLevel.none,
        );
        addTearDown(cache.close);
        final url = Uri.parse('https://example.com/movie');
        final responses = await Future.wait([
          cache.send(http.Request('GET', url)),
          cache.send(http.Request('GET', url)),
        ]);
        // B reads while A does not: A falls behind.
        var b = 0;
        final doneB = Completer<void>();
        // Ends with the body.
        // ignore: cancel_subscriptions
        final readerB = responses[1].stream.listen(
          (c) => b += c.length,
          onDone: doneB.complete,
        );
        for (var i = 0; i < 400 && client.produced < 150; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        // A takes what waited, and then the rest from the store, or fails
        // when the body is not stored; then B stops.
        var a = 0;
        Object? failure;
        final readA = responses[0].stream
            .forEach((c) => a += c.length)
            .catchError((Object error) => failure = error);
        await Future<void>.delayed(const Duration(milliseconds: 50));
        debugResetLargestWaitingBytes();
        readerB.pause();
        await Future<void>.delayed(const Duration(seconds: 1));
        expect(debugLargestWaitingBytes, lessThanOrEqualTo(9 * 1024 * 1024));
        readerB.resume();
        await doneB.future.timeout(const Duration(seconds: 10));
        await readA.timeout(const Duration(seconds: 10));
        expect(b, 1000 * _CountingClient.chunkBytes);
        if (stored) {
          expect(a, b);
        } else {
          expect(failure, isA<NetCacheNetworkException>());
        }
      },
    );
  }

  test('a reader that fell behind fails as soon as the body is no longer '
      'stored, and another reader that pauses goes on', () async {
    // 64 MB without a Content-Length: written until it exceeds the store.
    final client = _CountingClient(
      chunks: 1000,
      delay: const Duration(milliseconds: 1),
      withLength: false,
    );
    final cache = NetCache(
      client: client,
      store: MemoryStore(maxBytes: 20 << 20),
      memoryMaxBytes: 0,
      logLevel: LogLevel.none,
    );
    addTearDown(cache.close);
    final url = Uri.parse('https://example.com/movie');
    final responses = await Future.wait([
      cache.send(http.Request('GET', url)),
      cache.send(http.Request('GET', url)),
    ]);
    var b = 0;
    final doneB = Completer<void>();
    // Ends with the body.
    // ignore: cancel_subscriptions
    final readerB = responses[1].stream.listen(
      (c) => b += c.length,
      onDone: doneB.complete,
    );
    // A falls behind while the body is stored (at about 8 MB), and the
    // write is dropped later (at 18 MB).
    for (var i = 0; i < 2000 && client.produced < 400; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    Object? failure;
    var failedAt = 0;
    final readA = responses[0].stream.drain<void>().catchError((Object error) {
      failure = error;
      failedAt = client.produced;
    });
    await readA.timeout(const Duration(seconds: 5));
    // Long before the end of the download.
    expect(failure, isA<NetCacheNetworkException>());
    expect(failedAt, lessThan(900));
    // B, alone now, pauses and goes on.
    readerB.pause();
    await Future<void>.delayed(const Duration(milliseconds: 500));
    readerB.resume();
    await doneB.future.timeout(const Duration(seconds: 20));
    expect(b, 1000 * _CountingClient.chunkBytes);
  });

  test('a single reader that has bytes waiting still gets a large chunk '
      'of a body that is not stored', () async {
    // A slow app reads several MB that piled up in the socket at once.
    const small = 1024 * 1024;
    const large = 9 * 1024 * 1024;
    final source = StreamController<List<int>>();
    final client = MockClient.streaming(
      (request, _) async => http.StreamedResponse(
        source.stream,
        200,
        contentLength: small + large,
        headers: {'cache-control': 'max-age=60'},
        request: request,
      ),
    );
    final cache = NetCache(
      client: client,
      store: MemoryStore(maxBytes: 1024),
      memoryMaxBytes: 0,
    );
    addTearDown(cache.close);
    final response = await cache.send(
      http.Request('GET', Uri.parse('https://example.com/big')),
    );
    var received = 0;
    // Cancelled by asFuture when the body ends.
    // ignore: cancel_subscriptions
    final subscription = response.stream.listen(
      (chunk) => received += chunk.length,
    )..pause();
    // The first chunk waits for the paused reader when the large one
    // arrives.
    source.add(Uint8List(small));
    await Future<void>.delayed(Duration.zero);
    source.add(Uint8List(large));
    unawaited(source.close());
    await Future<void>.delayed(const Duration(milliseconds: 50));
    subscription.resume();
    await subscription.asFuture<void>().timeout(const Duration(seconds: 5));
    expect(received, small + large);
  });

  for (final storeBytes in [0, 64 << 20]) {
    final stored = storeBytes > 0;
    test('a reader that stops reading stops the download'
        '${stored ? ' (stored)' : ' (not stored)'}', () async {
      final client = _CountingClient(chunks: 400);
      final cache = NetCache(
        client: client,
        store: MemoryStore(maxBytes: stored ? storeBytes : 1024),
        memoryMaxBytes: 0,
      );
      addTearDown(cache.close);
      final response = await cache.send(
        http.Request('GET', Uri.parse('https://example.com/movie')),
      );
      final first = Completer<void>();
      // Cancelled by asFuture when the body ends.
      // ignore: cancel_subscriptions
      final subscription = response.stream.listen((_) {
        if (!first.isCompleted) first.complete();
      });
      await first.future;
      subscription.pause();
      await Future<void>.delayed(const Duration(milliseconds: 500));
      // At most about 4 MB waits for the reader.
      expect(client.produced, lessThan(100));
      final paused = client.produced;
      subscription.resume();
      await subscription.asFuture<void>();
      expect(client.produced, 400);
      expect(paused, lessThan(400));
    });
  }

  test('a reader that has not listened yet holds at most about 4 MB', () async {
    final client = _CountingClient(chunks: 400);
    final cache = NetCache(client: client, memoryMaxBytes: 0);
    addTearDown(cache.close);
    final response = await cache.send(
      http.Request('GET', Uri.parse('https://example.com/movie')),
    );
    await Future<void>.delayed(const Duration(milliseconds: 500));
    expect(client.produced, lessThan(100));
    var bytes = 0;
    await response.stream.forEach((chunk) => bytes += chunk.length);
    expect(bytes, 400 * 64 * 1024);
  });

  test('a small body that is not read is still received and stored', () async {
    final client = _CountingClient(chunks: 4);
    final cache = NetCache(client: client, memoryMaxBytes: 0);
    addTearDown(cache.close);
    await cache.send(
      http.Request('GET', Uri.parse('https://example.com/small')),
    );
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(client.produced, 4);
  });

  for (final stored in [true, false]) {
    test('two readers: the download goes on while one of them reads, and '
        'the other does not hold the whole body'
        '${stored ? '' : ' (not stored)'}', () async {
      debugResetLargestWaitingBytes();
      final client = _MediaClient();
      final cache = NetCache(
        client: client,
        store: MemoryStore(maxBytes: stored ? 64 << 20 : 1024),
        memoryMaxBytes: 0,
      );
      addTearDown(cache.close);
      final url = Uri.parse('https://example.com/movie');
      final responses = await Future.wait([
        cache.send(http.Request('GET', url)),
        cache.send(http.Request('GET', url)),
      ]);
      // The second reads everything; the first does not read meanwhile.
      var bytes = 0;
      await responses[1].stream.forEach((chunk) => bytes += chunk.length);
      expect(bytes, _MediaClient.length);
      expect(client.requests, hasLength(1));
      expect(debugLargestWaitingBytes, lessThanOrEqualTo(9 * 1024 * 1024));
      final late = responses[0].stream.toBytes();
      if (!stored) {
        // Nothing to read the rest from.
        await expectLater(late, throwsA(isA<NetCacheException>()));
        return;
      }
      final body = await late;
      expect(body.length, _MediaClient.length);
      for (var i = 0; i < body.length; i += 4093) {
        expect(body[i], _MediaClient.byteAt('/movie', i), reason: '$i');
      }
    });
  }

  group('the continuation of a paused download', () {
    http.StreamedResponse full(
      http.BaseRequest request,
      String path,
      Map<String, String> headers,
    ) => http.StreamedResponse(
      _MediaClient.bodyOf(path, 0),
      200,
      contentLength: _MediaClient.length,
      headers: headers,
      request: request,
    );

    http.StreamedResponse partial(
      http.BaseRequest request,
      String path,
      int start,
      String contentRange, {
      int end = _MediaClient.length,
    }) => http.StreamedResponse(
      _MediaClient.bodyOf(path, start, end),
      206,
      contentLength: end - start,
      headers: {'etag': '"v1"', 'content-range': contentRange},
      request: request,
    );

    test('goes on with a 200 that has the same ETag', () async {
      final client = _ContinueClient(
        (request, path, _) => full(request, path, {'etag': '"v1"'}),
      );
      final cache = NetCache(client: client, memoryMaxBytes: 0);
      addTearDown(cache.close);
      final body = await _readPausedOnce(
        cache,
        Uri.parse('https://example.com/movie'),
      );
      expect(client.requests.where((r) => r.headers['range'] != null), [
        isA<http.BaseRequest>(),
      ]);
      _expectMovie(body, '/movie');
    });

    test('goes on with a 200 that has the same ETag without quotes', () async {
      final client = _ContinueClient(
        (request, path, _) => full(request, path, {'etag': 'abc123'}),
        firstHeaders: {'etag': 'abc123'},
      );
      final cache = NetCache(client: client, memoryMaxBytes: 0);
      addTearDown(cache.close);
      final body = await _readPausedOnce(
        cache,
        Uri.parse('https://example.com/movie'),
      );
      _expectMovie(body, '/movie');
    });

    test('goes on with a slow 200 whose skipped part takes longer than the '
        'idle timeout', () async {
      final client = _ContinueClient((request, path, _) {
        // The part received before the pause (at least the 4 MB that wait
        // for the paused reader, 64 chunks) arrives slowly again: about
        // 2 s in all, with gaps far below the idle timeout.
        var chunks = 0;
        return http.StreamedResponse(
          _MediaClient.bodyOf(path, 0).asyncMap((chunk) async {
            if (chunks++ < 100) {
              await Future<void>.delayed(const Duration(milliseconds: 30));
            }
            return chunk;
          }),
          200,
          contentLength: _MediaClient.length,
          headers: {'etag': '"v1"'},
          request: request,
        );
      });
      final cache = NetCache(
        client: client,
        memoryMaxBytes: 0,
        idleTimeout: const Duration(seconds: 1),
      );
      addTearDown(cache.close);
      final body = await _readPausedOnce(
        cache,
        Uri.parse('https://example.com/movie'),
      );
      _expectMovie(body, '/movie');
    });

    test('goes on with a 206 whose total length is unknown', () async {
      final client = _ContinueClient(
        (request, path, start) => partial(
          request,
          path,
          start,
          'bytes $start-${_MediaClient.length - 1}/*',
        ),
      );
      final cache = NetCache(client: client, memoryMaxBytes: 0);
      addTearDown(cache.close);
      final body = await _readPausedOnce(
        cache,
        Uri.parse('https://example.com/movie'),
      );
      _expectMovie(body, '/movie');
    });

    test('fails with a 206 of another ETag', () async {
      final client = _ContinueClient(
        (request, path, start) => http.StreamedResponse(
          _MediaClient.bodyOf(path, start),
          206,
          contentLength: _MediaClient.length - start,
          headers: {
            'etag': 'other',
            'content-range':
                'bytes $start-${_MediaClient.length - 1}/'
                '${_MediaClient.length}',
          },
          request: request,
        ),
        firstHeaders: {'etag': 'abc123'},
      );
      final cache = NetCache(client: client, memoryMaxBytes: 0);
      addTearDown(cache.close);
      await expectLater(
        _readPausedOnce(cache, Uri.parse('https://example.com/movie')),
        throwsA(isA<NetCacheNetworkException>()),
      );
    });

    test('goes on with a 206 without an ETag', () async {
      final client = _ContinueClient(
        (request, path, start) => http.StreamedResponse(
          _MediaClient.bodyOf(path, start),
          206,
          headers: {
            'content-range':
                'bytes $start-${_MediaClient.length - 1}/'
                '${_MediaClient.length}',
          },
          request: request,
        ),
      );
      final cache = NetCache(client: client, memoryMaxBytes: 0);
      addTearDown(cache.close);
      final body = await _readPausedOnce(
        cache,
        Uri.parse('https://example.com/movie'),
      );
      _expectMovie(body, '/movie');
    });

    test('is not requested when the whole body arrived before the '
        'connection was given up', () async {
      final client = _NoEndClient();
      final cache = NetCache(client: client, memoryMaxBytes: 0);
      addTearDown(cache.close);
      final body = await _readPausedOnce(
        cache,
        Uri.parse('https://example.com/short'),
      );
      expect(body.length, _NoEndClient.length);
      expect(client.requests, hasLength(1));
    });

    test('fails with a compressed 206', () async {
      final client = _ContinueClient(
        (request, path, start) => http.StreamedResponse(
          _MediaClient.bodyOf(path, start),
          206,
          headers: {
            'etag': '"v1"',
            'content-encoding': 'gzip',
            'content-range':
                'bytes $start-${_MediaClient.length - 1}/'
                '${_MediaClient.length}',
          },
          request: request,
        ),
      );
      final cache = NetCache(client: client, memoryMaxBytes: 0);
      addTearDown(cache.close);
      await expectLater(
        _readPausedOnce(cache, Uri.parse('https://example.com/movie')),
        throwsA(isA<NetCacheNetworkException>()),
      );
    });

    test(
      'fails with a 206 of another Last-Modified, without an ETag',
      () async {
        final client = _ContinueClient(
          (request, path, start) => http.StreamedResponse(
            _MediaClient.bodyOf(path, start),
            206,
            headers: {
              'last-modified': 'Wed, 03 Jan 2024 00:00:00 GMT',
              'content-range':
                  'bytes $start-${_MediaClient.length - 1}/'
                  '${_MediaClient.length}',
            },
            request: request,
          ),
          firstHeaders: {
            'last-modified': 'Mon, 01 Jan 2024 00:00:00 GMT',
            'date': 'Tue, 02 Jan 2024 00:00:00 GMT',
          },
        );
        final cache = NetCache(client: client, memoryMaxBytes: 0);
        addTearDown(cache.close);
        await expectLater(
          _readPausedOnce(cache, Uri.parse('https://example.com/movie')),
          throwsA(isA<NetCacheNetworkException>()),
        );
      },
    );

    test('fails with a 200 shorter than the part already received', () async {
      final client = _ContinueClient(
        (request, path, _) => http.StreamedResponse(
          _MediaClient.bodyOf(path, 0, 1000),
          200,
          headers: {'etag': '"v1"'},
          request: request,
        ),
      );
      final cache = NetCache(client: client, memoryMaxBytes: 0);
      addTearDown(cache.close);
      await expectLater(
        _readPausedOnce(cache, Uri.parse('https://example.com/movie')),
        throwsA(isA<NetCacheNetworkException>()),
      );
    });

    test('goes on with a 200 that has the same Last-Modified, without an '
        'ETag', () async {
      const lastModified = 'Mon, 01 Jan 2024 00:00:00 GMT';
      final client = _ContinueClient(
        (request, path, _) =>
            full(request, path, {'last-modified': lastModified}),
        firstHeaders: {
          'last-modified': lastModified,
          'date': 'Tue, 02 Jan 2024 00:00:00 GMT',
        },
      );
      final cache = NetCache(client: client, memoryMaxBytes: 0);
      addTearDown(cache.close);
      final body = await _readPausedOnce(
        cache,
        Uri.parse('https://example.com/movie'),
      );
      final continued = client.requests.where(
        (r) => r.headers['range'] != null,
      );
      expect(continued.single.headers['if-range'], lastModified);
      _expectMovie(body, '/movie');
    });

    test('fails with a 200 that has another ETag', () async {
      final client = _ContinueClient(
        (request, path, _) => full(request, path, {'etag': '"v2"'}),
      );
      final cache = NetCache(client: client, memoryMaxBytes: 0);
      addTearDown(cache.close);
      await expectLater(
        _readPausedOnce(cache, Uri.parse('https://example.com/movie')),
        throwsA(isA<NetCacheNetworkException>()),
      );
    });

    test('fails with a 206 whose total length is not the length of the '
        'body', () async {
      const length = _MediaClient.length;
      final client = _ContinueClient(
        (request, path, start) => partial(
          request,
          path,
          start,
          'bytes $start-${length - 1}/${length + 100}',
        ),
      );
      final cache = NetCache(client: client, memoryMaxBytes: 0);
      addTearDown(cache.close);
      await expectLater(
        _readPausedOnce(cache, Uri.parse('https://example.com/movie')),
        throwsA(isA<NetCacheNetworkException>()),
      );
    });

    test('fails with a 206 that ends before the end of the body', () async {
      final client = _ContinueClient(
        (request, path, start) => partial(
          request,
          path,
          start,
          'bytes $start-${start + 999}/${_MediaClient.length}',
          end: start + 1000,
        ),
      );
      final cache = NetCache(client: client, memoryMaxBytes: 0);
      addTearDown(cache.close);
      await expectLater(
        _readPausedOnce(cache, Uri.parse('https://example.com/movie')),
        throwsA(isA<NetCacheNetworkException>()),
      );
    });
  }, testOn: 'vm');
}
