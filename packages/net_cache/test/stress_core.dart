// The randomized concurrency test of the cache, for test/stress_test.dart
// (disk and memory stores) and test/stress_web_test.dart (IndexedDB and
// memory stores in a browser).
//
// The users of a run sign out, one after the other, in the middle of the
// other operations: each `clearAuthorized` and each `clear` is the
// sign-out of the user of that moment, and the authorized requests that
// start afterwards are those of the next user. The body of a response to
// an authorized request tells its user, and no request that starts once
// a sign-out has returned may get a response, or a part of a body, of a
// user who had signed out by then.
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

  /// The requests that came while [recording].
  final recorded = <http.BaseRequest>[];
  bool recording = false;

  /// Where the body of the next response breaks off, if set.
  int? breakNextAt;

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
    if (recording) recorded.add(request);
    final i = int.parse(request.url.path.substring(2));
    final random = Random(_mix([seed, i, versions[i], ++_asked[i]]));
    final version = '${_urlOf(i)}#${versions[i]}';
    final user = _userOf(request.headers);
    // The same for every user, as a version number is: the cache cannot
    // tell the users apart by it. Where the body differs by user, it
    // tells a response to an authorized request from one to a request
    // without credentials, whose bodies never go together.
    final etag = _etagOf(i, versions[i], authorized: user != null);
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
    // The user of an authorized request, told by the response (not by a
    // 304: the stored response keeps the user that it was stored for).
    if (user != null) headers[_userHeader] = user;
    final body = _bodyOf(_bodyNameOf(i, version, user), length);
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
    final randomCut = random.nextInt(30) == 0
        ? start + random.nextInt(max(1, end - start))
        : null;
    final forced = breakNextAt;
    final cutAt = forced ?? randomCut;
    breakNextAt = null;
    var at = start;
    while (at < end) {
      if (cutAt != null && at >= cutAt) {
        throw http.ClientException('Connection reset');
      }
      final size = 1 + random.nextInt(32 * 1024);
      var next = min(end, at + size);
      // A break that is asked for comes where it is asked for, and not
      // after the piece in which it falls.
      if (forced != null && at < forced && next > forced) next = forced;
      yield Uint8List.sublistView(body, at, next);
      at = next;
      await _pause(random);
    }
  }
}

/// The header by which a response tells the user of its request.
const _userHeader = 'x-user';

/// The user of a request with [headers] (`u3` for the fourth user of a
/// run), or null without credentials.
String? _userOf(Map<String, String> headers) =>
    headers['authorization']?.substring('Bearer '.length);

/// The number of [user].
int _numberOf(String user) => int.parse(user.substring(1));

/// Whether the body of URL [i] differs by user. Where it does not, an
/// authorized request and one without credentials revalidate and continue
/// the responses of each other.
bool _differsByUser(int i) => i.isOdd;

String _etagOf(int i, int version, {required bool authorized}) =>
    '"$version-$i${authorized && _differsByUser(i) ? 'a' : ''}"';

/// What the body of [version] of URL [i] for [user] is made from (see
/// [_bodyOf]).
String _bodyNameOf(int i, String version, String? user) =>
    user != null && _differsByUser(i) ? '$version$user' : version;

/// The body of [version] (a URL and a number, then the user of an
/// authorized request; or a stored response's name): starts with the
/// version, and then bytes that depend on it.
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

/// The longest a close may take in a run with no operation running (see
/// `_Run._close`), besides the waits of the store before it tries a file
/// operation again (see [StressPlatform.retryWaitsNoted]): far below the
/// 5 s after which a close gives up waiting, and far above what a close
/// takes then.
const _closeLimit = Duration(seconds: 3);

/// The store of the runs of a variant.
abstract class StressPlatform {
  /// Prepares a run with [seed]: a directory, injected faults.
  Future<void> setUp(int seed) async {}

  /// Opens the store (again after [checkClosed]), with its warnings to
  /// [onLog].
  CacheStore openStore(Random random, {LogHandler? onLog});

  /// Checks the data of the store once the cache closed.
  Future<void> checkClosed(Never Function(String what) fail) async {}

  /// Whether store errors are expected, from injected faults.
  bool get faults => false;

  /// What the store holds now, for a failure message.
  String describe(CacheStore store) => '';

  /// Starts to note the attempts of file operations of the store (see
  /// [retriesNoted]).
  void noteFileOperations() {}

  /// How many of the attempts noted since [noteFileOperations] were of an
  /// operation on a file that was noted before (the store tries a refused
  /// one again).
  int get retriesNoted => 0;

  /// How long the store waits before those attempts (on Windows, 10, 50,
  /// 100 and then 250 ms before the attempts that follow the first), with
  /// a margin of 50 ms for each.
  Duration get retryWaitsNoted => Duration.zero;

  /// The last attempts noted, for a failure message.
  String get fileOperationsNoted => '';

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
  CacheStore openStore(Random random, {LogHandler? onLog}) =>
      MemoryStore(maxBytes: stressMaxBytes);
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

/// The users when a request started: the one whose credentials authorized
/// requests had, and the last one whose sign-out had returned.
typedef _Users = ({int user, int signedOut});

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

  /// The user whose credentials the authorized requests have now: the
  /// next one from the start of each sign-out on.
  int _user = 0;

  /// The users up to this one have signed out, and their sign-out has
  /// returned (-1: none yet).
  int _signedOut = -1;

  /// How many parts of authorized downloads the store had before the
  /// sign-outs that ran alone: what [_expectNothingOfSignedOut] checks
  /// the removal of (printed with STRESS_VERBOSE=1).
  int _authorizedPartsBefore = 0;

  /// The users of now, for a request that starts now.
  _Users get _now => (user: _user, signedOut: _signedOut);

  /// How many bodies were checked, and how many requests ended with an
  /// expected error (printed with STRESS_VERBOSE=1).
  int _checked = 0;
  int _failedAsExpected = 0;

  /// Whether [_close] is closing the cache, and the warnings logged
  /// meanwhile that a wait was given up (see [_close]).
  bool _closingNow = false;
  final _closeWarnings = <String>[];

  /// The longest [_close] of the run (printed with STRESS_VERBOSE=1).
  Duration _longestClose = Duration.zero;

  NetCache _openCache() => NetCache(
    store: platform.openStore(random, onLog: _onLog),
    client: server,
    memoryMaxBytes: random.nextBool() ? 0 : 1 << 20,
    storeAuthorizedResponses: variant.memoryOnly
        ? AuthorizedStorage.memoryOnly
        : AuthorizedStorage.store,
    resume: const ResumeOptions(minBytes: 4096),
    responseTimeout: const Duration(seconds: 5),
    idleTimeout: const Duration(seconds: 5),
    random: Random(seed + 2),
    logLevel: LogLevel.warning,
    onLog: _onLog,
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

  /// Keeps the warnings of the cache and of its store that a wait was
  /// given up, while [_close] runs. The others are dropped, as they were
  /// before the runs looked at any.
  void _onLog(NetLogRecord record) {
    if (_closingNow && record.message.contains('did not wait longer')) {
      _closeWarnings.add('${record.package}: ${record.message}');
    }
  }

  /// Closes the cache when no operation runs. It has nothing to wait for
  /// then: a close that waits for something until it gives up (5 s) and
  /// warns, or that takes longer than [_closeLimit] and the waits of the
  /// store before it tries a file operation again, fails the run. (A
  /// close that waited its whole limit, with no operation running, went
  /// unseen by the runs before.)
  Future<void> _close() async {
    _closingNow = true;
    platform.noteFileOperations();
    final watch = Stopwatch()..start();
    try {
      await cache.close();
    } finally {
      _closingNow = false;
    }
    final took = watch.elapsed;
    final retries = platform.retriesNoted;
    final limit = _closeLimit + platform.retryWaitsNoted;
    if (took > _longestClose) _longestClose = took;
    if (_closeWarnings.isNotEmpty) {
      _fail('close gave up a wait: ${_closeWarnings.join('; ')}');
    }
    if (took > limit) {
      _fail(
        'close took ${took.inMilliseconds} ms with no operation running '
        '(limit ${limit.inMilliseconds} ms, with $retries attempts of file '
        'operations that the store tried again). Store: '
        '${platform.describe(cache.store)}. File operations: '
        '${platform.fileOperationsNoted}',
      );
    }
  }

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
      await _close();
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
        '${server.requests} sent, ${errors.length} store errors, '
        '${_signedOut + 1} sign-outs, $_authorizedPartsBefore parts of '
        'authorized downloads before a sign-out that ran alone, longest '
        'close ${_longestClose.inMilliseconds} ms; '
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
          ? _barrier('clear $n', () async {
              await _breakOffADownload(r);
              await _countAuthorizedParts();
              await _signOut(cache.clear);
              await _expectNothingOfSignedOut();
            })
          : _concurrently('clear $n (concurrent)', () => _signOut(cache.clear));
    }
    if (roll < 96) {
      // Alone, when no authorized entry may be left, or alongside reads
      // and writes, whose authorized downloads it stops.
      if (roll < 94) {
        return _concurrently(
          'clearAuthorized $n (concurrent)',
          () => _signOut(cache.clearAuthorized),
        );
      }
      return _barrier('clearAuthorized $n', () async {
        await _breakOffADownload(r);
        await _countAuthorizedParts();
        await _signOut(cache.clearAuthorized);
        final left = (await cache.entries()).where((e) => e.authorized);
        if (left.isNotEmpty) _fail('Authorized entries left: $left');
        await _expectNothingOfSignedOut();
      });
    }
    return _barrier('reopen $n', () async {
      await _checkStore();
      await _close();
      await platform.checkClosed(_fail);
      cache = _openCache();
    });
  }

  /// The user of now signs out with [call] (`clearAuthorized` or `clear`):
  /// the authorized requests that start from now on are those of the next
  /// user, as an app replaces the credentials before the call.
  Future<void> _signOut(Future<Object?> Function() call) async {
    final user = _user++;
    await call();
    // A later sign-out that returned first removed what this user stored
    // as well.
    if (user > _signedOut) _signedOut = user;
  }

  /// After a sign-out that ran alone (no other operation in flight):
  /// the next user gets nothing of a user who signed out, for any URL,
  /// neither from the cache alone nor by a request that goes to the
  /// network (where a stored response would be revalidated, or a part
  /// continued). A response of such a user, or a body that goes on from
  /// a part of one, fails the run (see [_check]).
  Future<void> _expectNothingOfSignedOut() async {
    // Nor in the store, unless a removal failed by an injected fault
    // (then told to onError, and not returned).
    if (!platform.faults) {
      final parts = (await cache.store.partialBodies()).where(
        (part) => part.authorized,
      );
      if (parts.isNotEmpty) {
        _fail('Parts of authorized requests left: ${parts.map((p) => p.key)}');
      }
    }
    server
      ..recorded.clear()
      ..recording = true;
    try {
      await _askForEachUrl();
    } finally {
      server.recording = false;
    }
    // The next user has stored nothing yet: a validator of a response to
    // an authorized request is one of a user who signed out (where the
    // body differs by user, its ETag tells; see _etagOf).
    for (final request in server.recorded) {
      for (final name in ['if-none-match', 'if-range']) {
        final value = request.headers[name];
        if (value != null && value.endsWith('a"')) {
          _fail(
            'A request of the next user with the $name of a user who '
            'signed out: ${request.url} ${request.headers}',
          );
        }
      }
    }
  }

  /// Before a sign-out that runs alone: an authorized download of the
  /// user of now that breaks off in its middle, so that the cache keeps
  /// its part (the runs seldom leave one otherwise). Of a new version of a
  /// URL whose body differs by user, which may be stored and is long
  /// enough to be continued. (A store with a cipher keeps no parts.)
  Future<void> _breakOffADownload(Random r) async {
    final i = 1 + 2 * r.nextInt(_urlCount ~/ 2);
    server
      ..versions[i] += 1
      ..lengths[i] = 16384 + r.nextInt(16384)
      ..cacheControls[i] = 'max-age=60'
      ..breakNextAt = server.lengths[i] ~/ 2;
    try {
      final response = await cache.send(
        http.Request('GET', Uri.parse(_urlOf(i)))
          ..headers['authorization'] = _credentials(),
        policy: CachePolicy.reload,
      );
      await response.stream.drain<void>();
    } on Object catch (error) {
      if (!_expected(error)) rethrow;
    } finally {
      server.breakNextAt = null;
    }
    // The part is kept once it is written, which a flush waits for.
    await cache.flush();
  }

  Future<void> _countAuthorizedParts() async {
    _authorizedPartsBefore += (await cache.store.partialBodies())
        .where((part) => part.authorized)
        .length;
  }

  Future<void> _askForEachUrl() async {
    for (var i = 0; i < _urlCount; i++) {
      for (final policy in [CachePolicy.cacheOnly, CachePolicy.standard]) {
        final request = http.Request('GET', Uri.parse(_urlOf(i)))
          ..headers['authorization'] = _credentials();
        final asked = _now;
        try {
          final response = await cache.send(request, policy: policy);
          final bytes = await response.stream.expand((c) => c).toList();
          _check(response, bytes, request, asked);
        } on TestFailure {
          rethrow;
        } on Object catch (error) {
          if (_expected(error) ||
              (platform.faults && error is NetCacheStoreException)) {
            continue;
          }
          rethrow;
        }
      }
    }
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
    // (The second number is taken as before the runs had users, so that
    // a seed still gives the same operations.)
    if (r.nextInt(5) == 0) 'authorization': _credentials(r.nextInt(2)),
    if (r.nextInt(10) == 0) 'range': _range(r),
  };

  /// The credentials of the user of now.
  String _credentials([int _ = 0]) => 'Bearer u$_user';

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
    final asked = _now;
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
    _check(response, bytes, request, asked);
  }

  /// A read that stops after its first bytes for up to 0.5 s, keeping its
  /// file (and its file slot) meanwhile, then reads on or is cancelled.
  /// Other operations must go on in the meantime.
  Future<void> _stalledRead(int i, Random r) async {
    final request = _request(i, r);
    final stall = Duration(milliseconds: 50 + r.nextInt(450));
    final readOn = r.nextBool();
    final bytes = <int>[];
    final asked = _now;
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
      _check(response, bytes, request, asked);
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
      final asked = _now;
      final response = await cache.send(request, abortTrigger: abort.future);
      final bytes = <int>[];
      await response.stream.forEach(bytes.addAll);
      _check(response, bytes, request, asked);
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

  /// Checks that the body of [response] is the one of its version and
  /// of its user, and that its user had not signed out when its request
  /// started ([asked]).
  void _check(
    CachedStreamedResponse response,
    List<int> bytes,
    http.BaseRequest request,
    _Users asked,
  ) {
    final status = response.statusCode;
    if (status == 304 || status == 416 || status == 504) return;
    final version = response.headers['x-version'];
    if (version == null) _fail('No version: ${response.headers}');
    final user = response.headers[_userHeader];
    if (user != null) {
      final number = _numberOf(user);
      if (number <= asked.signedOut) {
        _fail(
          'A response of $user for a request that started after the '
          'sign-out of u${asked.signedOut} had returned (status $status, '
          '${response.cacheInfo.source}, ${request.url}, stored at '
          '${response.cacheInfo.storedAt})',
        );
      }
      // Nor of a user whose sign-out was still running when the request
      // started: the request waited for the removal.
      if (number < asked.user) {
        _fail(
          'A response of $user, who was signing out, for a request of '
          'u${asked.user} (status $status, '
          '${response.cacheInfo.source}, ${request.url})',
        );
      }
    }
    final etag = response.headers['etag'];
    final hash = version.lastIndexOf('#');
    final i = version.startsWith('put')
        ? -1
        : int.parse(version.substring(hash - 1, hash));
    final expectedEtag = i < 0
        ? '"$version"'
        : _etagOf(
            i,
            int.parse(version.substring(hash + 1)),
            authorized: user != null,
          );
    if (etag != expectedEtag) {
      _fail('ETag $etag for version $version of $user (${request.url})');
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
    final expected = _bodyOf(
      i < 0 ? version : _bodyNameOf(i, version, user),
      total,
    );
    for (var k = 0; k < bytes.length; k++) {
      if (bytes[k] != expected[start + k]) {
        if (i >= 0 &&
            _goesOnFromAPartOfSigningOut(
              i,
              version,
              bytes,
              start,
              total,
              asked,
            )) {
          _fail(
            'Byte ${start + k} of $version of $user is of a part of a user '
            'who was signing out, for a request of u${asked.user} '
            '(status $status, ${response.cacheInfo.source}, ${request.url})',
          );
        }
        final head = String.fromCharCodes(
          bytes.take(40).map((b) {
            return b >= 32 && b < 127 ? b : 46;
          }),
        );
        _fail(
          'Byte ${start + k} of $version of $user differs '
          '(status $status, ${response.cacheInfo.source}, ${request.url}, '
          '${bytes.length} bytes of $total, starting "$head", '
          'stored at ${response.cacheInfo.storedAt}, '
          'headers ${response.headers})',
        );
      }
    }
  }

  /// Whether [bytes], from byte [start] of a body of [total] bytes of
  /// [version] of URL [i], are the first bytes of the body for a user who
  /// was signing out when the request started ([asked]), then the rest of
  /// the body for another user of that moment (the user who signed in,
  /// or another one signing out): a part kept for the first, which the
  /// cache continued for the second. Only for a URL whose body differs by
  /// user.
  bool _goesOnFromAPartOfSigningOut(
    int i,
    String version,
    List<int> bytes,
    int start,
    int total,
    _Users asked,
  ) {
    if (!_differsByUser(i)) return false;
    final users = [for (var j = asked.signedOut + 1; j <= asked.user; j++) j];
    Uint8List bodyFor(int user) =>
        _bodyOf(_bodyNameOf(i, version, 'u$user'), total);
    // Where [bytes], from [from] on, stop being those of [body].
    int matching(Uint8List body, int from) {
      var k = from;
      while (k < bytes.length && bytes[k] == body[start + k]) {
        k++;
      }
      return k;
    }

    for (final first in users.where((user) => user < asked.user)) {
      final end = matching(bodyFor(first), 0);
      if (end == bytes.length) return true;
      for (final second in users) {
        if (second == first) continue;
        if (matching(bodyFor(second), end) == bytes.length) return true;
      }
    }
    return false;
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
                if (entry.authorized) 'authorization': _credentials(),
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
          _check(response, bytes, http.Request('GET', entry.url), _now);
        }
      } on NetCacheStoreException {
        // Damaged by an injected fault.
        if (!platform.faults) rethrow;
      }
    }
  }
}
