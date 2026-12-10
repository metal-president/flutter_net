// The randomized concurrency test of the cache, for test/stress_test.dart
// (disk and memory stores) and test/stress_web_test.dart (IndexedDB and
// memory stores in a browser).
import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:net_cache/net_cache.dart';
import 'package:net_cache/src/http_date.dart';
import 'package:net_cache/testing.dart';
import 'package:test/test.dart';

/// A seed made of [values], the same in every run (unlike [Object.hash],
/// whose results change from one run to another), on the VM and on the
/// web (numbers stay below 2^31).
int _mix(List<int> values) {
  var h = 0x2545f491;
  for (final value in values) {
    h = (h ^ (value & 0x7fffffff)) & 0x7fffffff;
    // A multiply that stays exact on the web.
    h =
        ((h & 0xffff) * 0x9e37 + (((h >> 16) * 0x9e37) & 0x7fff) * 0x10000) &
        0x7fffffff;
    h ^= h >> 13;
  }
  return h;
}

/// The URLs of the server.
const _urlCount = 6;

String _urlOf(int i) => 'https://stress.test/u$i';

/// A server whose responses change: each URL has a version, and a body
/// that tells it (see [_bodyOf]).
final class _Server extends http.BaseClient {
  _Server(this.seed);

  /// Each response follows a random generator of its own, from [seed],
  /// the URL, its version and how many times it was asked for.
  final int seed;
  final _asked = List.filled(_urlCount, 0);
  final versions = List.filled(_urlCount, 1);
  final lengths = List.filled(_urlCount, 1000);
  final cacheControls = List.filled(_urlCount, 'max-age=1');
  int requests = 0;

  static const _cacheControls = [
    'max-age=0',
    'max-age=1',
    'max-age=60',
    'no-cache',
    'max-age=0, stale-while-revalidate=60',
    'max-age=1, stale-if-error=60',
    'no-store',
  ];

  /// Changes the response of URL [i].
  void change(int i, Random random) {
    versions[i]++;
    lengths[i] = random.nextInt(4) == 0
        ? random.nextInt(300 * 1024)
        : random.nextInt(4096);
    cacheControls[i] = _cacheControls[random.nextInt(_cacheControls.length)];
  }

  Future<void> _pause(Random random) async {
    final n = random.nextInt(10);
    if (n < 3) return;
    await Future<void>.delayed(Duration(microseconds: random.nextInt(3000)));
  }

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    requests++;
    final i = int.parse(request.url.path.substring(2));
    final random = Random(_mix([seed, i, versions[i], ++_asked[i]]));
    final version = '${_urlOf(i)}#${versions[i]}';
    final etag = '"${versions[i]}-$i"';
    final length = lengths[i];
    await _pause(random);
    if (random.nextInt(40) == 0) {
      throw http.ClientException('Connection refused', request.url);
    }
    final headers = {
      'etag': etag,
      'x-version': version,
      'cache-control': cacheControls[i],
      'accept-ranges': 'bytes',
      'date': formatHttpDate(DateTime.now()),
    };
    if (request.headers['if-none-match'] == etag) {
      return http.StreamedResponse(
        const Stream.empty(),
        304,
        headers: headers,
        request: request,
      );
    }
    final body = _bodyOf(version, length);
    var start = 0;
    var status = 200;
    final range = request.headers['range'];
    final ifRange = request.headers['if-range'];
    if (range != null && (ifRange == null || ifRange == etag)) {
      final match = RegExp(r'^bytes=(\d+)-(\d*)$').firstMatch(range);
      if (match != null) {
        final from = int.parse(match[1]!);
        final to = match[2]!.isEmpty
            ? length - 1
            : min(int.parse(match[2]!), length - 1);
        if (from >= length || from > to) {
          return http.StreamedResponse(
            const Stream.empty(),
            416,
            headers: {...headers, 'content-range': 'bytes */$length'},
            request: request,
          );
        }
        start = from;
        status = 206;
        headers['content-range'] = 'bytes $from-$to/$length';
        return http.StreamedResponse(
          _chunks(body, from, to + 1, random),
          206,
          contentLength: to + 1 - from,
          headers: headers,
          request: request,
        );
      }
    }
    return http.StreamedResponse(
      _chunks(body, start, length, random),
      status,
      contentLength: length - start,
      headers: headers,
      request: request,
    );
  }

  /// [body] from [start] to [end], in random pieces at random times, and
  /// now and then cut off.
  Stream<List<int>> _chunks(
    Uint8List body,
    int start,
    int end,
    Random random,
  ) async* {
    final cutAt = random.nextInt(30) == 0
        ? start + random.nextInt(max(1, end - start))
        : null;
    var at = start;
    while (at < end) {
      if (cutAt != null && at >= cutAt) {
        throw http.ClientException('Connection reset');
      }
      final size = 1 + random.nextInt(32 * 1024);
      final next = min(end, at + size);
      yield Uint8List.sublistView(body, at, next);
      at = next;
      await _pause(random);
    }
  }
}

/// The body of [version] (a URL and a number, or a stored response's
/// name): starts with the version, and then bytes that depend on it.
Uint8List _bodyOf(String version, int length) {
  final out = Uint8List(length);
  final head = utf8.encode('$version|');
  final seed = version.hashCode;
  for (var i = 0; i < length; i++) {
    out[i] = i < head.length ? head[i] : (i * 31 + seed) & 0xff;
  }
  return out;
}

/// The most bytes that the stores of a run keep.
const stressMaxBytes = 4 << 20;

/// The store of the runs of a variant.
abstract class StressPlatform {
  /// Prepares a run with [seed]: a directory, injected faults.
  Future<void> setUp(int seed) async {}

  /// Opens the store (again after [checkClosed]).
  CacheStore openStore(Random random);

  /// Checks the data of the store once the cache closed.
  Future<void> checkClosed(Never Function(String what) fail) async {}

  /// Whether store errors are expected, from injected faults.
  bool get faults => false;

  /// What the store holds now, for a failure message.
  String describe(CacheStore store) => '';

  /// Checks the store when no operation runs: no file left in use, for
  /// example.
  Future<void> checkIdle(
    CacheStore store,
    Never Function(String what) fail,
  ) async {}

  Future<void> tearDown() async {}
}

/// A store in memory.
final class MemoryStressPlatform extends StressPlatform {
  @override
  CacheStore openStore(Random random) => MemoryStore(maxBytes: stressMaxBytes);
}

/// The settings of the runs of a variant.
final class StressVariant {
  const StressVariant(
    this.name,
    this.platform, {
    this.memoryOnly = false,
    this.withoutTimers = false,
  });

  final String name;
  final StressPlatform Function() platform;

  /// Whether authorized responses are kept only in memory.
  final bool memoryOnly;

  /// Whether the cache does its work without timers (see
  /// `runCacheWorkWithoutTimers`): the same is stored and served.
  final bool withoutTimers;
}

/// Defines a test for each of [variants] and [seeds], of [operations]
/// operations. [replay] tells how to run a seed again.
void defineStressTests(
  List<StressVariant> variants, {
  required List<int> seeds,
  required int operations,
  required String Function(int seed, String variant) replay,
  bool verbose = false,
}) {
  for (final variant in variants) {
    for (final seed in seeds) {
      test(
        '${variant.name}, seed $seed',
        () => _Run(
          variant,
          variant.platform(),
          seed,
          operations,
          replay: replay,
          verbose: verbose,
        ).run(),
        timeout: const Timeout(Duration(minutes: 10)),
      );
    }
  }
}

final class _Run {
  _Run(
    this.variant,
    this.platform,
    this.seed,
    this.operations, {
    required this.replay,
    required this.verbose,
  }) : random = Random(seed),
       server = _Server(seed + 1);

  final StressVariant variant;
  final StressPlatform platform;
  final int seed;
  final int operations;
  final String Function(int seed, String variant) replay;
  final bool verbose;
  final Random random;
  final _Server server;
  final log = <String>[];
  final errors = <Object>[];
  late NetCache cache;
  final _inFlight = <Future<void>>{};
  int _putCount = 0;

  /// How many bodies were checked, and how many requests ended with an
  /// expected error (printed with STRESS_VERBOSE=1).
  int _checked = 0;
  int _failedAsExpected = 0;

  NetCache _openCache() => NetCache(
    store: platform.openStore(random),
    client: server,
    memoryMaxBytes: random.nextBool() ? 0 : 1 << 20,
    storeAuthorizedResponses: variant.memoryOnly
        ? AuthorizedStorage.memoryOnly
        : AuthorizedStorage.store,
    resume: const ResumeOptions(minBytes: 4096),
    responseTimeout: const Duration(seconds: 5),
    idleTimeout: const Duration(seconds: 5),
    random: Random(seed + 2),
    logLevel: LogLevel.none,
    onError: (error, _) {
      // Requests in the background (revalidations) fail as others may.
      if (error is NetCacheNetworkException ||
          error is NetCacheTimeoutException ||
          error is NetCacheHttpStatusException) {
        return;
      }
      errors.add(error);
    },
  );

  void _note(String what) {
    log.add(what);
    if (log.length > 40) log.removeAt(0);
  }

  Never _fail(String what) => fail(
    '$what\n'
    'Replay: ${replay(seed, variant.name)}\n'
    'Last operations:\n  ${log.join('\n  ')}',
  );

  Future<void> run() async {
    await platform.setUp(seed);
    if (variant.withoutTimers) runCacheWorkWithoutTimers();
    try {
      cache = _openCache();
      for (var n = 0; n < operations; n++) {
        while (_inFlight.length >= 8) {
          await Future.any(_inFlight);
        }
        await _start(n);
      }
      await _quiesce();
      await platform.checkIdle(cache.store, _fail);
      await _checkStore();
      await cache.close();
      await platform.checkClosed(_fail);
    } finally {
      try {
        await cache.close();
      } on Object {
        // Closed already.
      }
      runCacheWorkWithTimers();
      await platform.tearDown();
    }
    if (verbose) {
      print(
        '${variant.name}, seed $seed: $_checked bodies checked, '
        '$_failedAsExpected requests failed as they may, '
        '${server.requests} sent, ${errors.length} store errors; '
        'last operations ${log.skip(max(0, log.length - 3)).join(', ')}',
      );
    }
    if (!platform.faults && errors.isNotEmpty) {
      _fail('Store errors: $errors');
    }
  }

  /// Runs operation [n], or starts it when it runs alongside others. Its
  /// choices follow a random generator of its own, so that the operations
  /// of a seed are the same whatever the timing.
  Future<void> _start(int n) async {
    final r = Random(_mix([seed, n]));
    final i = r.nextInt(_urlCount);
    final roll = r.nextInt(100);
    if (roll < 48) {
      return _concurrently('read $n u$i', () => _read(i, r));
    }
    if (roll < 50) {
      return _concurrently('stalled read $n u$i', () => _stalledRead(i, r));
    }
    if (roll < 58) {
      return _concurrently('read part $n u$i', () => _readPart(i, r));
    }
    if (roll < 64) {
      return _concurrently('abort $n u$i', () => _abort(i, r));
    }
    if (roll < 76) {
      _note('change $n u$i');
      server.change(i, r);
      return;
    }
    if (roll < 82) {
      return _concurrently('put $n u$i', () => _put(i, r));
    }
    if (roll < 87) {
      return _concurrently('remove $n u$i', () => cache.remove(_urlOf(i)));
    }
    if (roll < 90) {
      return _concurrently(
        'removeWhere $n',
        () => cache.removeWhere((e) => e.size.isOdd),
      );
    }
    if (roll < 92) {
      // Alone or alongside reads and writes.
      return r.nextBool()
          ? _barrier('clear $n', cache.clear)
          : _concurrently('clear $n (concurrent)', cache.clear);
    }
    if (roll < 96) {
      // Alone, when no authorized entry may be left, or alongside reads
      // and writes, whose authorized downloads it stops.
      if (roll < 94) {
        return _concurrently(
          'clearAuthorized $n (concurrent)',
          cache.clearAuthorized,
        );
      }
      return _barrier('clearAuthorized $n', () async {
        await cache.clearAuthorized();
        final left = (await cache.entries()).where((e) => e.authorized);
        if (left.isNotEmpty) _fail('Authorized entries left: $left');
      });
    }
    return _barrier('reopen $n', () async {
      await _checkStore();
      await cache.close();
      await platform.checkClosed(_fail);
      cache = _openCache();
    });
  }

  /// Starts [operation], which fails the run when it takes too long.
  Future<void> _concurrently(
    String name,
    Future<void> Function() operation,
  ) async {
    _note(name);
    late Future<void> future;
    future = _watched(
      name,
      operation,
    ).whenComplete(() => _inFlight.remove(future));
    _inFlight.add(future);
  }

  /// Waits for the operations in flight, then runs [operation] alone.
  Future<void> _barrier(String name, Future<void> Function() operation) async {
    await _quiesce();
    await platform.checkIdle(cache.store, _fail);
    _note(name);
    await _watched(name, operation);
  }

  Future<void> _quiesce() async {
    while (_inFlight.isNotEmpty) {
      await Future.wait([..._inFlight]);
    }
  }

  Future<void> _watched(String name, Future<void> Function() operation) =>
      operation()
          .timeout(
            const Duration(seconds: 30),
            onTimeout: () => _fail(
              '$name did not end. Store: ${platform.describe(cache.store)}',
            ),
          )
          .catchError((Object error, StackTrace stack) {
            if (error is TestFailure) throw error;
            _fail('$name threw $error\n$stack');
          });

  Map<String, String> _requestHeaders(Random r) => {
    if (r.nextInt(5) == 0) 'authorization': 'Bearer ${r.nextInt(2)}',
    if (r.nextInt(10) == 0) 'range': _range(r),
  };

  String _range(Random r) {
    final from = r.nextInt(2000);
    return r.nextBool()
        ? 'bytes=$from-'
        : 'bytes=$from-${from + r.nextInt(5000)}';
  }

  CachePolicy _policy(Random r) => switch (r.nextInt(10)) {
    0 => CachePolicy.revalidate,
    1 => CachePolicy.reload,
    2 => CachePolicy.cacheOnly,
    _ => CachePolicy.standard,
  };

  http.Request _request(int i, Random r) =>
      http.Request('GET', Uri.parse(_urlOf(i)))
        ..headers.addAll(_requestHeaders(r));

  /// Whether [error] is one that a request may end with here.
  bool _expected(Object error) {
    final expected =
        error is NetCacheNetworkException ||
        error is NetCacheTimeoutException ||
        error is NetCacheCancelledException;
    if (expected) _failedAsExpected++;
    return expected;
  }

  Future<void> _read(int i, Random r) async {
    final request = _request(i, r);
    final CachedStreamedResponse response;
    try {
      response = await cache.send(request, policy: _policy(r));
    } on Object catch (error) {
      if (_expected(error)) return;
      rethrow;
    }
    final bytes = <int>[];
    try {
      if (r.nextInt(4) == 0) {
        // A reader that stops now and then.
        final done = Completer<void>();
        // Ends with the body, or with its error.
        // ignore: cancel_subscriptions
        late StreamSubscription<List<int>> subscription;
        subscription = response.stream.listen(
          (chunk) {
            bytes.addAll(chunk);
            if (r.nextInt(3) == 0) {
              subscription.pause(
                Future<void>.delayed(Duration(milliseconds: r.nextInt(20))),
              );
            }
          },
          onError: done.completeError,
          onDone: done.complete,
          cancelOnError: true,
        );
        await done.future;
      } else {
        await response.stream.forEach(bytes.addAll);
      }
    } on Object catch (error) {
      // A store error only from an injected fault.
      if (_expected(error) ||
          (platform.faults && error is NetCacheStoreException)) {
        return;
      }
      rethrow;
    }
    _check(response, bytes, request);
  }

  /// A read that stops after its first bytes for up to 0.5 s, keeping its
  /// file (and its file slot) meanwhile, then reads on or is cancelled.
  /// Other operations must go on in the meantime.
  Future<void> _stalledRead(int i, Random r) async {
    final request = _request(i, r);
    final stall = Duration(milliseconds: 50 + r.nextInt(450));
    final readOn = r.nextBool();
    final bytes = <int>[];
    try {
      final response = await cache.send(request, policy: _policy(r));
      final done = Completer<void>();
      final stalled = Completer<void>();
      // Ends with the body, or with its error, or is cancelled below.
      // ignore: cancel_subscriptions
      late StreamSubscription<List<int>> subscription;
      subscription = response.stream.listen(
        (chunk) {
          bytes.addAll(chunk);
          if (!stalled.isCompleted) {
            subscription.pause();
            stalled.complete();
          }
        },
        onError: (Object error, StackTrace stack) {
          if (!stalled.isCompleted) stalled.complete();
          if (!done.isCompleted) done.completeError(error, stack);
        },
        onDone: () {
          if (!stalled.isCompleted) stalled.complete();
          if (!done.isCompleted) done.complete();
        },
        cancelOnError: true,
      );
      await stalled.future;
      if (done.isCompleted) {
        await done.future;
      } else {
        await Future<void>.delayed(stall);
        if (!readOn) {
          await subscription.cancel();
          return;
        }
        subscription.resume();
        await done.future;
      }
      _check(response, bytes, request);
    } on Object catch (error) {
      if (_expected(error) ||
          (platform.faults && error is NetCacheStoreException)) {
        return;
      }
      rethrow;
    }
  }

  Future<void> _readPart(int i, Random r) async {
    try {
      final response = await cache.send(_request(i, r), policy: _policy(r));
      await response.stream.take(1 + r.nextInt(3)).drain<void>();
    } on Object catch (error) {
      if (_expected(error)) return;
      rethrow;
    }
  }

  Future<void> _abort(int i, Random r) async {
    final abort = Completer<void>();
    unawaited(
      Future<void>.delayed(Duration(milliseconds: r.nextInt(10)))
          .then((_) => abort.complete()),
    );
    try {
      final request = _request(i, r);
      final response = await cache.send(request, abortTrigger: abort.future);
      final bytes = <int>[];
      await response.stream.forEach(bytes.addAll);
      _check(response, bytes, request);
    } on Object catch (error) {
      if (_expected(error)) return;
      rethrow;
    }
  }

  Future<void> _put(int i, Random r) async {
    final name = 'put${_putCount++}';
    final length = r.nextInt(4096);
    final body = _bodyOf(name, length);
    await cache.put(
      _urlOf(i),
      body,
      freshFor: Duration(seconds: r.nextInt(3)),
      headers: {'x-version': name, 'etag': '"$name"'},
    );
  }

  /// Checks that the body of [response] is the one of its version.
  void _check(
    CachedStreamedResponse response,
    List<int> bytes,
    http.BaseRequest request,
  ) {
    final status = response.statusCode;
    if (status == 304 || status == 416 || status == 504) return;
    final version = response.headers['x-version'];
    if (version == null) _fail('No version: ${response.headers}');
    final etag = response.headers['etag'];
    final hash = version.lastIndexOf('#');
    final expectedEtag = version.startsWith('put')
        ? '"$version"'
        : '"${version.substring(hash + 1)}-'
              '${version.substring(hash - 1, hash)}"';
    if (etag != expectedEtag) {
      _fail('ETag $etag for version $version (${request.url})');
    }
    var start = 0;
    var total = bytes.length;
    final contentRange = response.headers['content-range'];
    if (status == 206) {
      final match = RegExp(r'^bytes (\d+)-(\d+)/(\d+)$')
          .firstMatch(contentRange ?? '');
      if (match == null) _fail('Content-Range $contentRange');
      start = int.parse(match[1]!);
      total = int.parse(match[3]!);
      if (int.parse(match[2]!) - start + 1 != bytes.length) {
        _fail('Content-Range $contentRange with ${bytes.length} bytes');
      }
    } else if (status != 200) {
      _fail('Status $status for ${request.url}');
    }
    final length = response.headers['content-length'];
    if (length != null && int.parse(length) != bytes.length) {
      _fail('Content-Length $length with ${bytes.length} bytes');
    }
    _checked++;
    final expected = _bodyOf(version, total);
    for (var k = 0; k < bytes.length; k++) {
      if (bytes[k] != expected[start + k]) {
        final head = String.fromCharCodes(
          bytes.take(40).map((b) {
            return b >= 32 && b < 127 ? b : 46;
          }),
        );
        _fail(
          'Byte ${start + k} of $version differs '
          '(status $status, ${response.cacheInfo.source}, ${request.url}, '
          '${bytes.length} bytes of $total, starting "$head", '
          'stored at ${response.cacheInfo.storedAt}, '
          'headers ${response.headers})',
        );
      }
    }
  }

  /// Checks the store when no operation runs: within its limits, and every
  /// entry readable whole.
  Future<void> _checkStore() async {
    final total = await cache.totalBytes();
    if (total > stressMaxBytes) _fail('$total bytes stored');
    for (final entry in await cache.entries()) {
      final response = await cache
          .send(
            http.Request('GET', entry.url)
              ..headers.addAll({
                if (entry.authorized) 'authorization': 'Bearer 0',
              }),
            policy: CachePolicy.cacheOnly,
          )
          .timeout(
            const Duration(seconds: 30),
            onTimeout: () => _fail('Reading ${entry.url} did not end'),
          );
      try {
        final bytes = await response.stream
            .expand((c) => c)
            .toList()
            .timeout(
              const Duration(seconds: 30),
              onTimeout: () => _fail('The body of ${entry.url} did not end'),
            );
        if (response.statusCode == 200 && entry.size == bytes.length) {
          _check(response, bytes, http.Request('GET', entry.url));
        }
      } on NetCacheStoreException {
        // Damaged by an injected fault.
        if (!platform.faults) rethrow;
      }
    }
  }
}
