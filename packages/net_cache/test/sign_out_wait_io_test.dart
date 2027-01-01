// A request that waits longer than the limit for the removal of a sign-out
// (see sign_out_wait_test.dart) reads nothing of the store: also not the
// part of an interrupted download of the user before, which a DiskStore
// keeps to continue it.
@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:net_cache/io.dart';
import 'package:net_cache/net_cache.dart';
import 'package:net_cache/testing.dart';
import 'package:test/test.dart';

import 'continue_downloads.dart';

const _a = {'authorization': 'Bearer A'};
const _b = {'authorization': 'Bearer B'};
final _url = Uri.parse('https://example.com/me.bin');

/// 1 MB with a pattern, so that misplaced bytes show.
final _whole = Uint8List.fromList([
  for (var i = 0; i < 1024 * 1024; i++) (i * 7 + i ~/ 256) & 255,
]);

const _kept = 600 * 1024;

const _headers = {
  'cache-control': 'max-age=600',
  'etag': '"v1"',
  'accept-ranges': 'bytes',
};

/// A 200 whose body stops with an error after [_kept] bytes.
FakeResponse _interrupted() {
  final body = StreamController<List<int>>();
  scheduleMicrotask(() async {
    for (var at = 0; at < _kept; at += 64 * 1024) {
      body.add(_whole.sublist(at, (at + 64 * 1024).clamp(0, _kept)));
      await Future<void>.delayed(Duration.zero);
    }
    body.addError(http.ClientException('Connection reset'));
    await body.close();
  });
  return FakeResponse(
    200,
    body: body.stream,
    headers: _headers,
    contentLength: _whole.length,
  );
}

void main() {
  late Directory root;
  late List<Object> errors;
  late List<NetLogRecord> logs;

  setUp(() async {
    // Resolved, as a DiskStore takes it for the paths of its files (on
    // macOS the temporary directory is behind a link).
    root = Directory(
      (await Directory.systemTemp.createTemp('net_cache_sign_out_wait'))
          .resolveSymbolicLinksSync(),
    );
    errors = [];
    logs = [];
    addTearDown(() => DiskStore.debugBeforeFileOperation = null);
  });

  tearDown(() async {
    await root.delete(recursive: true);
  });

  for (final (clear, kept) in [
    (false, false),
    (true, false),
    (false, true),
    (true, true),
  ]) {
    final name = clear ? 'clear' : 'clearAuthorized';

    test('$name: a request that waits longer than the limit does not '
        'continue the download that the user before left'
        '${kept ? ', whose part the store kept' : ''}', () async {
      if (kept) continueDownloads();
      final store = DiskStore(
        root,
        maxBytes: 8 << 20,
        flushDelay: Duration.zero,
      );
      final sent = <http.BaseRequest>[];
      var calls = 0;
      final network = FakeNetwork(
        fallback: (request) {
          sent.add(request);
          calls++;
          if (calls == 1) return _interrupted();
          return FakeResponse(200, body: _whole, headers: _headers);
        },
      );
      final cache = NetCache(
        store: store,
        client: network,
        memoryMaxBytes: 0,
        retry: RetryOptions.none,
        responseTimeout: const Duration(milliseconds: 100),
        idleTimeout: const Duration(milliseconds: 100),
        logLevel: LogLevel.warning,
        onLog: logs.add,
        onError: (error, _) => errors.add(error),
      );
      Completer<void>? gate;
      addTearDown(() async {
        if (gate != null && !gate.isCompleted) gate.complete();
        await cache.close();
      });
      await expectLater(
        cache.getBytes(_url, headers: _a),
        throwsA(isA<NetCacheNetworkException>()),
      );
      await cache.flush();
      // A flush waits for the part to be kept as long as a response may
      // take (here 200 ms): on a slow machine, the part can be kept after
      // it returns. Waited for up to 10 s.
      final waited = Stopwatch()..start();
      var parts = await store.partialBodies();
      while (kept &&
          parts.isEmpty &&
          waited.elapsed < const Duration(seconds: 10)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        parts = await store.partialBodies();
      }
      expect(
        parts,
        hasLength(kept ? 1 : 0),
        reason:
            'the part of the download of the user before (onError: '
            '$errors; log: ${[for (final log in logs) log.message]})',
      );

      // The sign-out is held where the store marks it, under the lock.
      final reached = Completer<void>();
      gate = Completer<void>();
      DiskStore.debugBeforeFileOperation = (operation, path) async {
        if (operation == 'write' && path.endsWith('pending-clear')) {
          if (!reached.isCompleted) reached.complete();
          await gate?.future;
        }
      };
      final Future<Object?> call = clear
          ? cache.clear()
          : cache.clearAuthorized();
      await reached.future;

      expect(await cache.getBytes(_url, headers: _b), _whole);
      expect(sent, hasLength(2));
      expect(sent.last.headers.keys, isNot(contains('range')));
      expect(sent.last.headers.keys, isNot(contains('if-range')));

      gate.complete();
      await call;
      expect(errors, isEmpty);
    });
  }
}
