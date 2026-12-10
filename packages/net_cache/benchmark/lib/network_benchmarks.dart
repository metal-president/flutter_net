// The benchmarks of first fetches through the cache and of the proxy, for
// the command line tool (bin/benchmark.dart). The origin server and the
// client of the proxy run in other processes: in the same isolate as the
// cache they would share its event loop, and the numbers would show that
// instead.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:net_cache/io.dart';
import 'package:net_cache/net_cache.dart';
import 'package:net_cache/proxy.dart';

import 'benchmarks.dart';

/// The size of the small bodies fetched together.
const smallBytes = 26 * 1024;

/// The size of the large body.
const largeBytes = 5 * 1024 * 1024;

/// The size of the video played through the proxy.
const videoBytes = 20 * 1024 * 1024;

/// Serves the bodies of the benchmarks on the loopback interface, and
/// prints the port. Paths (any query is ignored):
/// - `/small`: [smallBytes];
/// - `/large`: [largeBytes];
/// - `/video`: [videoBytes] in chunks of 64 KB.
Future<void> serveOrigin() async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  // Ends with the process that started it.
  stdin.listen(null, onDone: () => exit(0));
  stdout.writeln(server.port);
  final small = Uint8List(smallBytes)..fillRange(0, smallBytes, 1);
  final large = Uint8List(largeBytes)..fillRange(0, largeBytes, 2);
  final chunk = Uint8List(64 * 1024)..fillRange(0, 64 * 1024, 3);
  Future<void> answer(HttpRequest request) async {
    final response = request.response
      ..headers.set('cache-control', 'max-age=600')
      ..headers.set('etag', '"1"');
    try {
      switch (request.uri.path) {
        case '/small':
          response.headers.contentLength = smallBytes;
          response.add(small);
        case '/large':
          response.headers.contentLength = largeBytes;
          response.add(large);
        case '/video':
          response.headers
            ..contentLength = videoBytes
            ..contentType = ContentType('video', 'mp4')
            ..set('accept-ranges', 'bytes');
          var sent = 0;
          while (sent < videoBytes) {
            response.add(chunk);
            sent += chunk.length;
            await response.flush();
          }
        default:
          response.statusCode = 404;
      }
      await response.close();
    } on Object {
      // The client went away.
    }
  }

  await for (final request in server) {
    unawaited(answer(request));
  }
}

/// Requests each of [urls] with `Range: bytes=0-`, one after another, and
/// prints the milliseconds to the first byte of each body as JSON.
Future<void> measureFirstBytes(List<String> urls) async {
  final client = HttpClient();
  final times = <double>[];
  for (final url in urls) {
    final watch = Stopwatch()..start();
    final request = await client.getUrl(Uri.parse(url));
    request.headers.set('range', 'bytes=0-');
    final response = await request.close();
    if (response.statusCode != 200 && response.statusCode != 206) {
      throw StateError('$url answered ${response.statusCode}');
    }
    final first = Completer<void>();
    final subscription = response.listen(
      (_) {
        if (!first.isCompleted) first.complete();
      },
      onError: (Object error) {
        if (!first.isCompleted) first.completeError(error);
      },
      onDone: () {
        if (!first.isCompleted) first.completeError(StateError('No body'));
      },
    );
    await first.future;
    times.add(watch.elapsedMicroseconds / 1000);
    await subscription.cancel();
  }
  client.close(force: true);
  stdout.writeln(jsonEncode(times));
}

/// Runs the benchmarks against the origin server at [origin], with caches
/// in [root]. [firstBytes] runs [measureFirstBytes] in another process.
Future<List<BenchmarkResult>> runNetworkBenchmarks({
  required Directory root,
  required Uri origin,
  required Future<List<double>> Function(List<String> urls) firstBytes,
  bool quick = false,
  void Function(BenchmarkResult result)? onResult,
}) async {
  final runs = quick ? 3 : 9;
  final results = <BenchmarkResult>[];
  void add(BenchmarkResult result) {
    results.add(result);
    onResult?.call(result);
  }

  var caches = 0;
  Future<T> withCache<T>(
    Future<T> Function(NetCache cache) body, {
    http.Client? client,
  }) async {
    final dir = Directory('${root.path}/network${caches++}');
    final cache = NetCache(
      store: DiskStore(dir, maxBytes: 256 << 20),
      client: client,
      logLevel: LogLevel.none,
    );
    try {
      return await body(cache);
    } finally {
      await cache.close();
      await dir.delete(recursive: true);
    }
  }

  Future<void> fetch(NetCache cache, String path) async {
    // Read whole.
    final response = await cache.get(origin.resolve(path));
    if (response.statusCode != 200) {
      throw StateError('$path answered ${response.statusCode}');
    }
  }

  // Until the last response ends or, with [stored], until the bodies are
  // stored as well, which comes after the responses.
  Future<double> timedFetches(int count, String path, {bool stored = false}) =>
      withCache((cache) async {
        // A connection opened beforehand, as in an app that already fetched.
        await fetch(cache, '/small?warm');
        // Stored after its response ended.
        await cache.flush();
        final watch = Stopwatch()..start();
        await Future.wait([
          for (var i = 0; i < count; i++) fetch(cache, '$path&n=$i'),
        ]);
        if (stored) await cache.flush();
        return watch.elapsedMicroseconds / 1000;
      });

  var run = 0;
  Future<double> medianOf(Future<double> Function() measure) async {
    final values = [for (var i = 0; i < runs; i++) await measure()];
    return median(values);
  }

  add(
    BenchmarkResult(
      'First fetch of 1 body of 26 KB',
      await medianOf(() => timedFetches(1, '/small?run=${run++}')),
      'ms',
    ),
  );
  final twelve = await medianOf(() => timedFetches(12, '/small?run=${run++}'));
  add(
    BenchmarkResult(
      'First fetch of 12 bodies of 26 KB at once, last one',
      twelve,
      'ms',
    ),
  );
  // The same requests with a client of package:http alone, with the 6
  // connections for a host that the cache uses: what the cache adds is
  // the difference.
  final withoutCache = await medianOf(() async {
    final client = IOClient(HttpClient()..maxConnectionsPerHost = 6);
    Future<void> fetch(String path) async {
      final response = await client.get(origin.resolve(path));
      if (response.statusCode != 200) {
        throw StateError('$path answered ${response.statusCode}');
      }
    }

    try {
      await fetch('/small?warm');
      final path = '/small?run=${run++}';
      final watch = Stopwatch()..start();
      await Future.wait([for (var i = 0; i < 12; i++) fetch('$path&n=$i')]);
      return watch.elapsedMicroseconds / 1000;
    } finally {
      client.close();
    }
  });
  add(
    BenchmarkResult(
      'For reference: 12 bodies of 26 KB at once with no cache, last one',
      withoutCache,
      'ms',
    ),
  );
  add(
    BenchmarkResult(
      'For reference: first fetch of 12 bodies at once, as a multiple of '
          'the same with no cache',
      twelve / withoutCache,
      'times',
    ),
  );
  add(
    BenchmarkResult(
      'First fetch of 12 bodies of 26 KB at once, until stored',
      await medianOf(
        () => timedFetches(12, '/small?run=${run++}', stored: true),
      ),
      'ms',
    ),
  );
  add(
    BenchmarkResult(
      'First fetch of a body of 5 MB',
      await medianOf(() => timedFetches(1, '/large?run=${run++}')),
      'ms',
    ),
  );
  add(
    BenchmarkResult(
      'First fetch of a body of 5 MB, until stored',
      await medianOf(
        () => timedFetches(1, '/large?run=${run++}', stored: true),
      ),
      'ms',
    ),
  );
  // A body that arrives in one chunk, as bytes that piled up in the socket
  // while the app was busy (a client of the cache answers in this
  // process): it is written and digested in slices, and only the slices
  // of the cache's work have a limit.
  final slices = <int>[];
  final longestSlices = <double>[];
  // Repeated until the slices are enough for a percentile (about ten of
  // them each time): the longest of a few would let one garbage collection
  // decide the limited result.
  for (
    var i = 0;
    i < runs || (slices.length < minSlicesForPercentile && i < 64);
    i++
  ) {
    await withCache((cache) async {
      final timing = await timed(() async {
        await fetch(cache, '/large?run=${run++}');
        await cache.flush();
      });
      slices.addAll(timing.slices);
      longestSlices.add(timing.sliceMaxMs);
    }, client: _OneChunkClient());
  }
  const oneChunk = 'Store of a body of 5 MB that arrives in one chunk';
  add(
    BenchmarkResult(
      '$oneChunk: $sliceName',
      limitedSliceMs(slices),
      'ms',
      limit: defaultSliceLimitMs,
    ),
  );
  add(
    BenchmarkResult(
      '$oneChunk: $longestSliceName',
      longestSlices.reduce(max),
      'ms',
    ),
  );
  // A new cache and proxy for each request, so that it does not wait for
  // the end of the one before (which keeps or drops the part it stored).
  // The origin server sends 64 KB at a time; a first chunk of 5 MB, as when
  // bytes piled up in the socket while the app was busy, comes from a
  // client of the cache that answers in this process.
  for (final burst in [false, true]) {
    final times = <double>[];
    for (var i = 0; i < runs; i++) {
      times.addAll(
        await withCache((cache) async {
          final proxy = await NetCacheProxy.start(cache: cache);
          try {
            final video = burst
                ? Uri.parse('http://video.invalid/video?run=${run++}')
                : origin.resolve('/video?run=${run++}');
            return await firstBytes(['${proxy.urlFor(video)}']);
          } finally {
            await proxy.close();
          }
        }, client: burst ? _BurstClient() : null),
      );
    }
    add(
      BenchmarkResult(
        'Proxy, first byte of a 20 MB video not stored'
            '${burst ? ', first chunk 5 MB' : ''}',
        median(times),
        'ms',
      ),
    );
  }
  return results;
}

/// Answers every request with a body of [largeBytes] in one chunk.
final class _OneChunkClient extends http.BaseClient {
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async =>
      http.StreamedResponse(
        Stream.value(Uint8List(largeBytes)..fillRange(0, largeBytes, 2)),
        200,
        contentLength: largeBytes,
        headers: {'cache-control': 'max-age=600', 'etag': '"1"'},
        request: request,
      );
}

/// Answers every request with a video of [videoBytes] whose first chunk
/// has 5 MB, then 64 KB at a time.
final class _BurstClient extends http.BaseClient {
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    Stream<List<int>> body() async* {
      yield Uint8List(5 * 1024 * 1024);
      const chunkBytes = 64 * 1024;
      for (var sent = 5 * 1024 * 1024; sent < videoBytes; sent += chunkBytes) {
        await Future<void>.delayed(Duration.zero);
        // A list of its own for each chunk, as the cache asks of a client.
        yield Uint8List(chunkBytes);
      }
    }

    return http.StreamedResponse(
      body(),
      200,
      contentLength: videoBytes,
      headers: {
        'cache-control': 'max-age=600',
        'etag': '"1"',
        'content-type': 'video/mp4',
        'accept-ranges': 'bytes',
      },
      request: request,
    );
  }
}
