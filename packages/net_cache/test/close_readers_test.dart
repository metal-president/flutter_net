// What `close` does to the readers of a download: when the garbage
// collector ran since their requests were sent (the cancellation signal
// of a request is held weakly by the cache), and when the response
// arrives at the moment of the close.
@TestOn('vm')
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:net_cache/net_cache.dart';
import 'package:test/test.dart';

/// Makes the VM collect garbage, also what lived for a while.
Future<void> _collect() async {
  for (var round = 0; round < 6; round++) {
    final probe = WeakReference(Object());
    var keep = <Object>[];
    for (var i = 0; i < 400 && probe.target != null; i++) {
      keep.add(Uint8List(1 << 20));
      if (keep.length > 64) keep = <Object>[];
      if (i % 16 == 0) await Future<void>.delayed(Duration.zero);
    }
    keep = <Object>[];
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  final uri = Uri.parse('https://example.com/a');

  for (final readers in [1, 2, 3]) {
    test('close cancels the $readers reader(s) of one download, after a '
        'garbage collection', () async {
      final source = StreamController<List<int>>();
      addTearDown(() => unawaited(source.close()));
      final logs = <NetLogRecord>[];
      final cache = NetCache(
        store: MemoryStore(maxBytes: 64 << 20),
        client: MockClient.streaming(
          (request, _) async => http.StreamedResponse(
            source.stream,
            200,
            contentLength: 1 << 20,
            headers: {'cache-control': 'max-age=3600'},
            request: request,
          ),
        ),
        logLevel: LogLevel.debug,
        onLog: logs.add,
      );
      // The requests share one download.
      final responses = await Future.wait([
        for (var i = 0; i < readers; i++) cache.send(http.Request('GET', uri)),
      ]);
      final errors = <Object>[];
      final ended = <Future<void>>[];
      for (final response in responses) {
        final done = Completer<void>();
        ended.add(done.future);
        response.stream.listen(
          (_) {},
          onError: (Object error) {
            errors.add(error);
            done.complete();
          },
          onDone: done.complete,
          cancelOnError: true,
        );
      }
      source.add(Uint8List(1000));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await _collect();
      final watch = Stopwatch()..start();
      await cache.close();
      // Not after the 5 seconds that close waits for a download that it
      // could not cancel.
      expect(watch.elapsed, lessThan(const Duration(seconds: 3)));
      await Future.wait(ended).timeout(const Duration(seconds: 1));
      expect(errors, hasLength(readers));
      expect(errors, everyElement(isA<NetCacheCancelledException>()));
      expect(
        logs.where((l) => l.level == LogLevel.warning),
        isEmpty,
        reason: 'close gave up on nothing',
      );
    });
  }

  for (var microtasks = 0; microtasks <= 8; microtasks++) {
    test('a response that arrives $microtasks microtask(s) before the close '
        'is ended by it', () async {
      final arrive = Completer<void>();
      final source = StreamController<List<int>>();
      addTearDown(() => unawaited(source.close()));
      final logs = <NetLogRecord>[];
      final cache = NetCache(
        store: MemoryStore(maxBytes: 64 << 20),
        client: MockClient.streaming((request, _) async {
          await arrive.future;
          return http.StreamedResponse(
            source.stream,
            200,
            contentLength: 4 << 20,
            headers: {'cache-control': 'max-age=3600'},
            request: request,
          );
        }),
        logLevel: LogLevel.debug,
        onLog: logs.add,
      );
      // The store is open.
      await cache.count();
      final getting = cache
          .send(http.Request('GET', uri))
          .then<Object?>((response) => response, onError: (Object e) => e);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      arrive.complete();
      source.add(Uint8List(1 << 20));
      for (var i = 0; i < microtasks; i++) {
        await Future<void>.value();
      }
      final watch = Stopwatch()..start();
      await cache.close();
      expect(watch.elapsed, lessThan(const Duration(seconds: 3)));
      expect(
        logs.where((l) => l.level == LogLevel.warning),
        isEmpty,
        reason: 'close gave up on nothing',
      );
      final got = await getting.timeout(const Duration(seconds: 1));
      if (got is http.StreamedResponse) {
        // The response came: its body fails as cancelled.
        await expectLater(
          got.stream.drain<void>(),
          throwsA(isA<NetCacheCancelledException>()),
        );
      } else {
        expect(got, isA<NetCacheCancelledException>());
      }
    });
  }
}
