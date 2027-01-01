// What `clearAuthorized` and `clear` do about the body of an authorized
// request that is on its way to the store, by the state of its writer when
// they are called. Each state has its tests below, in this order.
//
// | The writer                                | At the call                  |
// | ----------------------------------------- | ---------------------------- |
// | 1. not opened: the response has not come  | never opened                 |
// | 2. opening                                | discarded once it is open;   |
// |                                           | the call waits for that      |
// | 3. written: the body is arriving          | stopped and discarded; the   |
// |                                           | call waits for that          |
// | 4. the body ended, its commit is not      | discarded; the call waits    |
// |    under the lock yet (its files are      | for that                     |
// |    made ready, or it waits for the lock)  |                              |
// | 5. its commit writes under the lock       | left alone: the removal of   |
// |                                           | the call comes after it      |
// |                                           | under the lock, and removes  |
// |                                           | what it stored               |
// | 6. the part of an interrupted download    | as 4 before the lock, as 5   |
// |    is kept                                | under it                     |
// | 7. being discarded already                | the call waits for the same  |
// |                                           | discard; aborted once        |
// | 8. being discarded, after the delivery    | the same                     |
// |    of the body ended                      |                              |
//
// The rule behind the list: from before its writer opens until what the
// writer wrote is committed, kept or gone, the write is among those that a
// sign-out stops and waits for.
//
// In every state the readers get the whole body, nothing of it is stored
// when the call returned, and a body that was read and not stored yet has
// its key returned by `clearAuthorizedKeys`. A writer whose body was stored
// before the call is the ordinary case: its entry is removed (see the
// tests of authorized responses in rfc9111_test.dart). The rule, the ways
// a write ends and the states are in the documentation of `_BodyWrite`
// (lib/src/net_cache.dart).
import 'dart:async';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:net_cache/net_cache.dart';
import 'package:test/test.dart';

import 'continue_downloads.dart';
import 'held_store.dart';

/// The body of a response, sent a chunk at a time by the test.
final class _Download {
  _Download(this.length, {this.resumable = true});

  final int length;

  /// Whether the response has what lets its part be kept.
  final bool resumable;

  /// When set, the response (its headers) comes once this completes.
  Completer<void>? arriving;

  // Closed by the tests, or when the test ends.
  // ignore: close_sinks
  final source = StreamController<List<int>>();

  http.StreamedResponse response(http.BaseRequest request) =>
      http.StreamedResponse(
        source.stream,
        200,
        contentLength: length,
        // What lets the part of an interrupted download be kept.
        headers: {
          'cache-control': 'max-age=60',
          if (resumable) 'etag': '"1"',
          if (resumable) 'accept-ranges': 'bytes',
        },
        request: request,
      );
}

Uint8List _bytes(int length, int seed) {
  final bytes = Uint8List(length);
  for (var i = 0; i < length; i++) {
    bytes[i] = (i * 7 + seed) & 0xff;
  }
  return bytes;
}

Future<void> _settle() =>
    Future<void>.delayed(const Duration(milliseconds: 20));

/// Runs [body] under a fake clock, to its end: the times that it waits
/// for do not take real time.
void _underFakeClock(Future<void> Function() body) {
  fakeAsync((async) {
    var ended = false;
    Object? error;
    StackTrace? stack;
    body().then<void>(
      (_) => ended = true,
      onError: (Object e, StackTrace s) {
        error = e;
        stack = s;
        ended = true;
      },
    );
    for (var i = 0; !ended && i < 6000; i++) {
      async.elapse(const Duration(milliseconds: 50));
    }
    if (error != null) Error.throwWithStackTrace(error!, stack!);
    expect(ended, isTrue, reason: 'the test did not end');
  });
}

void main() {
  const auth = {'authorization': 'Bearer 1'};
  final private = Uri.parse('https://example.com/private');
  final public = Uri.parse('https://example.com/public');
  final body = _bytes(3000, 1);
  late HeldStore store;
  late Map<String, _Download> downloads;
  late List<Object> errors;
  late List<NetLogRecord> logs;
  late List<CacheChange> changes;
  late NetCache cache;

  /// A cache whose methods give up on a store after [limit]: with the
  /// limits of an app without one, so that nothing gives up.
  NetCache open({Duration limit = const Duration(seconds: 60)}) {
    cache = NetCache(
      store: store,
      client: MockClient.streaming((request, _) async {
        final download = downloads['${request.url}']!;
        await download.arriving?.future;
        return download.response(request);
      }),
      memoryMaxBytes: 0,
      responseTimeout: limit ~/ 2,
      idleTimeout: limit ~/ 2,
      resume: const ResumeOptions(minBytes: 10),
      logLevel: LogLevel.debug,
      onLog: logs.add,
      onError: (error, _) => errors.add(error),
    );
    final listening = cache.updates.listen(changes.add);
    addTearDown(listening.cancel);
    return cache;
  }

  setUp(() {
    store = HeldStore();
    downloads = {'$private': _Download(3000), '$public': _Download(3000)};
    errors = [];
    logs = [];
    changes = [];
  });

  tearDown(() async {
    store.releaseAll();
    for (final download in downloads.values) {
      if (!download.source.isClosed) unawaited(download.source.close());
    }
    await cache.close();
  });

  /// Starts a request, and returns what its reader gets.
  Future<(CachedStreamedResponse, Future<Uint8List>)> start(
    Uri url, {
    Map<String, String> headers = const {},
  }) async {
    final response = await cache.send(
      http.Request('GET', url)..headers.addAll(headers),
    );
    return (response, response.stream.toBytes());
  }

  /// Sends the bytes of [body] from [from] to [to], and ends the body at
  /// its end.
  Future<void> send(Uri url, int from, int to) async {
    final source = downloads['$url']!.source
      ..add(Uint8List.sublistView(body, from, to));
    if (to == body.length) await source.close();
  }

  /// Reads the whole body of an authorized request.
  Future<Uint8List> readPrivate() async {
    final (_, read) = await start(private, headers: auth);
    await send(private, 0, 3000);
    return read;
  }

  /// Holds the writer at [index] where [gates] are waited for.
  Completer<void> hold(Map<int, Completer<void>> gates, int index) =>
      gates[index] = Completer<void>();

  Iterable<NetLogRecord> logged(LogLevel level, String text) =>
      logs.where((l) => l.level == level && l.message.contains(text));

  /// Checks that the stop was not reported as a failure.
  void expectNoError() {
    expect(errors, isEmpty);
    expect(
      logs.where(
        (l) => l.level == LogLevel.warning || l.level == LogLevel.error,
      ),
      isEmpty,
    );
  }

  group('1. before the response arrives:', () {
    test('a response of an authorized request that arrives after '
        'clearAuthorized is not written at all', () async {
      final headers = Completer<void>();
      cache = NetCache(
        store: store,
        client: MockClient.streaming((request, _) async {
          await headers.future;
          return downloads['${request.url}']!.response(request);
        }),
        memoryMaxBytes: 0,
        logLevel: LogLevel.none,
        onError: (error, _) => errors.add(error),
      );
      final sending = cache.send(
        http.Request('GET', private)..headers.addAll(auth),
      );
      await _settle();
      await cache.clearAuthorized();
      headers.complete();
      final response = await sending;
      await send(private, 0, 3000);
      expect(await response.stream.toBytes(), body);
      await cache.flush();
      // No writer was opened: a disk store makes no temporary file.
      expect(store.opens, 0);
      expect(response.cacheInfo.isStored, isFalse);
      expect(response.cacheInfo.notStoredReason, NotStoredReason.authorized);
      expect(response.cacheInfo.storedWithAuthorization, isFalse);
      expect(await cache.contains(private), isFalse);
      expect(errors, isEmpty);

      // The next request, of the user who signed in, is stored.
      downloads['$private'] = _Download(3000);
      final (again, read) = await start(private, headers: auth);
      await send(private, 0, 3000);
      expect(await read, body);
      expect(again.cacheInfo.isStored, isTrue);
      await cache.flush();
      expect(await cache.contains(private), isTrue);
    });
  });

  group('2. while the writer opens:', () {
    test('the writer is discarded before clearAuthorized returns, and gets '
        'no byte', () async {
      open();
      store.opening = Completer<void>();
      final discarding = hold(store.aborting, 0);
      final sending = cache.send(
        http.Request('GET', private)..headers.addAll(auth),
      );
      await _settle();
      expect(store.opens, 1);
      expect(store.writers, isEmpty);
      var returned = false;
      final clearing = cache.clearAuthorized().whenComplete(
        () => returned = true,
      );
      await _settle();
      expect(returned, isFalse);
      store.opening!.complete();
      await _settle();
      // The writer is open, and is being discarded: the sign-out waits
      // for that too.
      expect(store.writers.single.abortCalls, 1);
      expect(returned, isFalse);
      discarding.complete();
      await clearing.timeout(const Duration(seconds: 5));
      expect(store.writers.single.aborted, isTrue);
      final response = await sending;
      await send(private, 0, 3000);
      expect(await response.stream.toBytes(), body);
      await cache.flush();
      expect(store.writers.single.bytes, 0);
      expect(store.writers.single.abortCalls, 1);
      expect(response.cacheInfo.isStored, isFalse);
      expect(response.cacheInfo.notStoredReason, NotStoredReason.authorized);
      expect(await cache.contains(private), isFalse);
      expect(logged(LogLevel.debug, 'Stopped storing $private'), hasLength(1));
      expectNoError();
    });

    test('the request ends although the store never ends the discard of '
        'the writer', () async {
      open(limit: const Duration(milliseconds: 200));
      store.opening = Completer<void>();
      hold(store.aborting, 0);
      final sending = cache.send(
        http.Request('GET', private)..headers.addAll(auth),
      );
      await _settle();
      final clearing = cache.clearAuthorized();
      await _settle();
      store.opening!.complete();
      // The sign-out gives up on the discard; the response does not wait
      // for it at all.
      final response = await sending.timeout(const Duration(seconds: 5));
      await send(private, 0, 3000);
      expect(await response.stream.toBytes(), body);
      await clearing.timeout(const Duration(seconds: 5));
      expect(logged(LogLevel.warning, 'did not stop within'), hasLength(1));
      expect(store.writers.single.aborted, isFalse);
      expect(store.writers.single.bytes, 0);
    });
  });

  group('3. while the body arrives:', () {
    for (final (name, signOut) in [
      ('clearAuthorized', () => cache.clearAuthorized()),
      ('clear', () => cache.clear()),
    ]) {
      test('$name stops the write before the next chunk comes, and the '
          'reader gets the whole body; the body of a request that is not '
          'authorized goes on and is stored', () async {
        open();
        final (_, privateBody) = await start(private, headers: auth);
        final (_, publicBody) = await start(public);
        await send(private, 0, 1000);
        await send(public, 0, 1000);
        await _settle();
        expect(store.writers, hasLength(2));
        final writer = store.writers.firstWhere((w) => w.entry.url == private);
        final other = store.writers.firstWhere((w) => w.entry.url == public);
        expect(writer.bytes, 1000);

        await signOut();
        // With no chunk since: what was written is discarded already.
        expect(writer.aborted, isTrue);
        expect(other.abortCalls, 0);

        await send(private, 1000, 3000);
        await send(public, 1000, 3000);
        expect(await privateBody, body);
        expect(await publicBody, body);
        await cache.flush();
        // Nothing more was written of the authorized body.
        expect(writer.bytes, 1000);
        expect(writer.commitCalls, 0);
        expect(writer.abortCalls, 1);
        expect(store.partials, isEmpty);
        expect(await cache.contains(private), isFalse);
        expect(other.committed, isTrue);
        expect(await cache.contains(public), isTrue);

        // Stopped on purpose: not an error, and no change but the clear
        // and the body that was stored.
        expectNoError();
        expect(
          logged(LogLevel.debug, 'Stopped storing $private'),
          hasLength(1),
        );
        expect(
          [for (final change in changes) (change.type, change.key)],
          [
            (CacheChangeType.cleared, null),
            (CacheChangeType.stored, '$public'),
          ],
        );
      });
    }

    test(
      'clearAuthorized waits for what was written to be discarded',
      () async {
        open();
        final (_, read) = await start(private, headers: auth);
        await send(private, 0, 1000);
        await _settle();
        final discarding = hold(store.aborting, 0);
        var returned = false;
        final clearing = cache.clearAuthorized().whenComplete(
          () => returned = true,
        );
        await _settle();
        expect(store.writers.single.abortCalls, 1);
        expect(returned, isFalse);
        discarding.complete();
        await clearing.timeout(const Duration(seconds: 5));
        expect(store.writers.single.aborted, isTrue);
        await send(private, 1000, 3000);
        expect(await read, body);
      },
    );

    test('clearAuthorized returns, with a warning, when a writer never ends '
        'its abort', () async {
      const limit = Duration(milliseconds: 600);
      open(limit: limit);
      final (_, read) = await start(private, headers: auth);
      await send(private, 0, 1000);
      await _settle();
      hold(store.aborting, 0);
      // The download goes on meanwhile, a byte at a time.
      // Closed by send, or when the test ends.
      // ignore: close_sinks
      final source = downloads['$private']!.source;
      var sent = 1000;
      final sending = Timer.periodic(const Duration(milliseconds: 20), (_) {
        source.add([body[sent]]);
        sent++;
      });
      addTearDown(sending.cancel);
      final watch = Stopwatch()..start();
      await cache.clearAuthorized().timeout(const Duration(seconds: 10));
      sending.cancel();
      expect(watch.elapsed, greaterThanOrEqualTo(limit * 0.9));
      expect(logged(LogLevel.warning, 'did not stop within'), hasLength(1));
      expect(errors, isEmpty);
      // The reader gets the rest; nothing more is written.
      await send(private, sent, 3000);
      expect(await read, body);
      expect(store.writers.single.bytes, 1000);
      expect(await cache.contains(private), isFalse);
    });

    test('a reader that had fallen behind fails, and the reader that keeps '
        'up gets the whole body', () async {
      open();
      const mb = 1024 * 1024;
      downloads['$private'] = _Download(14 * mb);
      final responses = await Future.wait([
        cache.send(http.Request('GET', private)..headers.addAll(auth)),
        cache.send(http.Request('GET', private)..headers.addAll(auth)),
      ]);
      var got = 0;
      final done = Completer<void>();
      final reading = responses[1].stream.listen(
        (chunk) => got += chunk.length,
        onDone: done.complete,
      );
      addTearDown(reading.cancel);
      // The first reader does not read: it falls behind once more than
      // 8 MB wait for it, and would read the rest from the store.
      final source = downloads['$private']!.source;
      for (var i = 0; i < 12; i++) {
        source.add(Uint8List(mb));
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
      await _settle();
      expect(got, 12 * mb);

      await cache.clearAuthorized();
      Object? failure;
      await responses[0].stream
          .drain<void>()
          .catchError((Object error) {
            failure = error;
          })
          .timeout(const Duration(seconds: 5));
      expect(failure, isA<NetCacheNetworkException>());

      source
        ..add(Uint8List(mb))
        ..add(Uint8List(mb));
      await source.close();
      await done.future.timeout(const Duration(seconds: 5));
      expect(got, 14 * mb);
      expect(await cache.contains(private), isFalse);
    });
  });

  group('4. once the body ended, before its commit is under the lock:', () {
    test('while its files are made ready, the writer is discarded before '
        'clearAuthorizedKeys returns, which returns its key', () async {
      open();
      final preparing = hold(store.preparing, 0);
      final discarding = hold(store.aborting, 0);
      expect(await readPrivate(), body);
      await _settle();
      List<String>? keys;
      final clearing = cache.clearAuthorizedKeys().then((k) => keys = k);
      await _settle();
      // Asked at the call, before the commit comes to the lock; the call
      // waits for it.
      expect(store.writers.single.abortCalls, 1);
      expect(keys, isNull);
      discarding.complete();
      await clearing.timeout(const Duration(seconds: 5));
      expect(store.writers.single.aborted, isTrue);
      expect(keys, ['$private']);
      preparing.complete();
      await cache.flush();
      expect(store.writers.single.commitCalls, 0);
      expect(store.writers.single.abortCalls, 1);
      expect(await cache.contains(private), isFalse);
      expect(logged(LogLevel.debug, 'Stopped storing $private'), hasLength(1));
      expectNoError();
    });

    test(
      'while it waits for the lock behind another commit, the same',
      () async {
        open();
        // The commit of the other body is writing under the lock.
        final writing = hold(store.committing, 0);
        final (_, read) = await start(public);
        await send(public, 0, 3000);
        await read;
        expect(await readPrivate(), body);
        await _settle();
        expect(store.writers, hasLength(2));
        List<String>? keys;
        final clearing = cache.clearAuthorizedKeys().then((k) => keys = k);
        await _settle();
        // Discarded at the call; the removal waits for the lock.
        expect(store.writers[1].aborted, isTrue);
        expect(keys, isNull);
        writing.complete();
        await clearing.timeout(const Duration(seconds: 5));
        expect(keys, ['$private']);
        await cache.flush();
        expect(store.writers[1].commitCalls, 0);
        expect(store.writers[1].abortCalls, 1);
        expect(await cache.contains(private), isFalse);
        expect(await cache.contains(public), isTrue);
        expectNoError();
      },
    );
  });

  group('4. once the body ended, with a store that never ends the discard '
      'of its writer:', () {
    for (final where in ['its files are made ready', 'it waits for the lock']) {
      test('clearAuthorized returns after its limit, with a warning, while '
          '$where, and the cache goes on', () async {
        const limit = Duration(milliseconds: 400);
        open(limit: limit);
        Completer<void>? held;
        var mine = 0;
        if (where == 'it waits for the lock') {
          // The commit of another body is writing under the lock.
          held = hold(store.committing, 0);
          final (_, read) = await start(public);
          await send(public, 0, 3000);
          await read;
          mine = 1;
        } else {
          held = hold(store.preparing, 0);
        }
        hold(store.aborting, mine);
        expect(await readPrivate(), body);
        await _settle();
        final watch = Stopwatch()..start();
        final clearing = cache.clearAuthorized();
        // The discard is asked at once; the call gives up on it.
        await _settle();
        expect(store.writers[mine].abortCalls, 1);
        held.complete();
        await clearing.timeout(const Duration(seconds: 5));
        expect(watch.elapsed, greaterThanOrEqualTo(limit * 0.9));
        expect(logged(LogLevel.warning, 'did not stop within'), hasLength(1));
        expect(store.writers[mine].commitCalls, 0);
        expect(await cache.contains(private), isFalse);
        // The lock is not held for the writer that does not end.
        await cache
            .put('https://example.com/other', [
              1,
              2,
              3,
            ], freshFor: const Duration(minutes: 1))
            .timeout(const Duration(seconds: 5));
        expect(errors, isEmpty);
      });
    }
  });

  group('4. once the body ended, while it waits for an older body of its '
      'key to be stored:', () {
    test(
      'the writer is discarded before clearAuthorizedKeys returns',
      () async {
        // Two requests for one URL that do not share a fetch: one of
        // anyone, then one of the user.
        final sources = [_Download(3000), _Download(3000)];
        var requests = 0;
        cache = NetCache(
          store: store,
          client: MockClient.streaming(
            (request, _) async => sources[requests++].response(request),
          ),
          memoryMaxBytes: 0,
          logLevel: LogLevel.debug,
          onLog: logs.add,
          onError: (error, _) => errors.add(error),
        );
        // The older body is not made ready.
        final older = hold(store.preparing, 0);
        final first = await cache.send(http.Request('GET', private));
        final second = await cache.send(
          http.Request('GET', private)..headers.addAll(auth),
          policy: CachePolicy.reload,
        );
        expect(requests, 2);
        final firstRead = first.stream.toBytes();
        final secondRead = second.stream.toBytes();
        sources[0].source.add(body);
        await sources[0].source.close();
        await firstRead;
        await _settle();
        sources[1].source.add(body);
        await sources[1].source.close();
        await secondRead;
        await _settle();
        expect(store.writers, hasLength(2));
        final mine = store.writers.firstWhere((w) => w.entry.authorized);
        final other = store.writers.firstWhere((w) => !w.entry.authorized);
        expect(mine.prepared, isFalse);
        final keys = await cache.clearAuthorizedKeys().timeout(
          const Duration(seconds: 5),
        );
        expect(mine.aborted, isTrue);
        expect(keys, ['$private']);
        older.complete();
        await cache.flush();
        expect(other.committed, isTrue);
        expect(mine.commitCalls, 0);
        expect(mine.abortCalls, 1);
        expectNoError();
      },
    );
  });

  group('5. while the commit of the body writes under the lock:', () {
    test('it is left to end, and the removal that follows removes what it '
        'stored', () async {
      open();
      final writing = hold(store.committing, 0);
      expect(await readPrivate(), body);
      await _settle();
      expect(store.writers.single.commitCalls, 1);
      List<String>? keys;
      final clearing = cache.clearAuthorizedKeys().then((k) => keys = k);
      await _settle();
      expect(store.writers.single.abortCalls, 0);
      expect(keys, isNull);
      writing.complete();
      await clearing.timeout(const Duration(seconds: 5));
      expect(keys, ['$private']);
      expect(store.writers.single.committed, isTrue);
      expect(store.writers.single.abortCalls, 0);
      expect(await cache.contains(private), isFalse);
      expect(await cache.count(), 0);
      expectNoError();
    });
  });

  group('6. while the part of an interrupted download is kept:', () {
    /// Starts a download that stops after 1000 of its 3000 bytes: its
    /// reader gets an error, or leaves.
    Future<void> interrupted({required bool readerLeaves}) async {
      final response = await cache.send(
        http.Request('GET', private)..headers.addAll(auth),
      );
      final got = Completer<void>();
      final reading = response.stream.listen((_) {
        if (!got.isCompleted) got.complete();
      }, onError: (Object _) {});
      await send(private, 0, 1000);
      await got.future;
      if (readerLeaves) {
        await reading.cancel();
      } else {
        downloads['$private']!.source.addError(const FormatException('cut'));
      }
      await _settle();
    }

    for (final (readerLeaves, keeps) in [
      (false, true),
      (true, true),
      (false, false),
      (true, false),
    ]) {
      test('before the lock, when the reader '
          '${readerLeaves ? 'left' : 'got an error'}, the writer is '
          'discarded before clearAuthorized returns'
          '${keeps ? '' : ' (the cache keeps no part)'}', () async {
        if (keeps) continueDownloads();
        open();
        final finishing = hold(store.finishing, 0);
        final discarding = hold(store.aborting, 0);
        await interrupted(readerLeaves: readerLeaves);
        expect(cache.debugPendingKeys, keeps ? 1 : 0);
        var returned = false;
        final clearing = cache.clearAuthorized().whenComplete(
          () => returned = true,
        );
        await _settle();
        expect(store.writers.single.abortCalls, 1);
        expect(returned, isFalse);
        discarding.complete();
        await clearing.timeout(const Duration(seconds: 5));
        expect(store.writers.single.aborted, isTrue);
        finishing.complete();
        await cache.flush();
        expect(store.partials, isEmpty);
        expect(store.writers.single.kept, isFalse);
        expect(store.writers.single.abortCalls, 1);
        expectNoError();
      });
    }

    test('under the lock, it is left to end, and the removal that follows '
        'removes the part', () async {
      continueDownloads();
      open();
      final keeping = hold(store.keeping, 0);
      await interrupted(readerLeaves: false);
      var returned = false;
      final clearing = cache.clearAuthorized().whenComplete(
        () => returned = true,
      );
      await _settle();
      expect(store.writers.single.abortCalls, 0);
      expect(returned, isFalse);
      keeping.complete();
      await clearing.timeout(const Duration(seconds: 5));
      expect(store.writers.single.kept, isTrue);
      expect(store.partials, isEmpty);
      expectNoError();
    });
  });

  group('7. while the writer is being discarded already:', () {
    test('a second clearAuthorized waits for the same discard, and the '
        'writer is aborted once', () async {
      open();
      final (_, read) = await start(private, headers: auth);
      await send(private, 0, 1000);
      await _settle();
      final discarding = hold(store.aborting, 0);
      var returned = 0;
      final first = cache.clearAuthorized().whenComplete(() => returned++);
      await _settle();
      final second = cache.clearAuthorized().whenComplete(() => returned++);
      await _settle();
      expect(returned, 0);
      expect(store.writers.single.abortCalls, 1);
      discarding.complete();
      await Future.wait([first, second]).timeout(const Duration(seconds: 5));
      expect(store.writers.single.abortCalls, 1);
      await send(private, 1000, 3000);
      expect(await read, body);
      expect(logged(LogLevel.debug, 'Stopped storing $private'), hasLength(1));
      expectNoError();
    });
  });

  group('8. while the writer is being discarded, after the delivery of the '
      'body ended:', () {
    /// A download of an authorized request whose part is not kept (it
    /// has no validator), of which 1000 bytes arrived.
    late StreamController<List<int>> source;
    Future<StreamSubscription<List<int>>> arriving({
      Duration limit = const Duration(seconds: 60),
    }) async {
      source = StreamController<List<int>>();
      addTearDown(() => unawaited(source.close()));
      cache = NetCache(
        store: store,
        client: MockClient.streaming(
          (request, _) async => http.StreamedResponse(
            source.stream,
            200,
            contentLength: 3000,
            headers: {'cache-control': 'max-age=60'},
            request: request,
          ),
        ),
        memoryMaxBytes: 0,
        responseTimeout: limit ~/ 2,
        idleTimeout: limit ~/ 2,
        logLevel: LogLevel.debug,
        onLog: logs.add,
        onError: (error, _) => errors.add(error),
      );
      final response = await cache.send(
        http.Request('GET', private)..headers.addAll(auth),
      );
      final got = Completer<void>();
      final reading = response.stream.listen((_) {
        if (!got.isCompleted) got.complete();
      }, onError: (Object _) {});
      source.add(Uint8List.sublistView(body, 0, 1000));
      await got.future;
      downloads['$private'] = _Download(3000);
      return reading;
    }

    for (final method in ['clearAuthorized', 'clear']) {
      test('$method waits for the discard that the reader, who left, '
          'started', () async {
        final discarding = hold(store.aborting, 0);
        final reading = await arriving();
        await reading.cancel();
        await _settle();
        // The delivery ended, and the writer is still being discarded.
        expect(store.writers.single.abortCalls, 1);
        expect(store.writers.single.aborted, isFalse);
        var returned = false;
        final clearing =
            (method == 'clear' ? cache.clear() : cache.clearAuthorized())
                .whenComplete(() => returned = true);
        await _settle();
        expect(returned, isFalse);
        discarding.complete();
        await clearing.timeout(const Duration(seconds: 5));
        expect(store.writers.single.aborted, isTrue);
        expect(store.writers.single.abortCalls, 1);
        expect(store.partials, isEmpty);
        expect(errors, isEmpty);
      });
    }

    test('clearAuthorized waits for the discard that a failure of the '
        'network started', () async {
      final discarding = hold(store.aborting, 0);
      await arriving();
      source.addError(const FormatException('cut'));
      await _settle();
      expect(store.writers.single.abortCalls, 1);
      var returned = false;
      final clearing = cache.clearAuthorized().whenComplete(
        () => returned = true,
      );
      await _settle();
      expect(returned, isFalse);
      discarding.complete();
      await clearing.timeout(const Duration(seconds: 5));
      expect(store.writers.single.aborted, isTrue);
    });

    test('clearAuthorized waits for the discard that a failed write '
        'started, once the readers left', () async {
      final discarding = hold(store.aborting, 0);
      final reading = await arriving();
      // The next bytes cannot be written: the body is no longer stored.
      store.failWrites = true;
      source.add(Uint8List.sublistView(body, 1000, 2000));
      await _settle();
      expect(store.writers.single.abortCalls, 1);
      await reading.cancel();
      await _settle();
      var returned = false;
      final clearing = cache.clearAuthorized().whenComplete(
        () => returned = true,
      );
      await _settle();
      expect(returned, isFalse);
      discarding.complete();
      await clearing.timeout(const Duration(seconds: 5));
      expect(store.writers.single.aborted, isTrue);
      expect(store.writers.single.abortCalls, 1);
    });

    test('a second clearAuthorized, after the readers left, waits for the '
        'discard that the first one started', () async {
      final discarding = hold(store.aborting, 0);
      final reading = await arriving();
      var returned = 0;
      final first = cache.clearAuthorized().whenComplete(() => returned++);
      await _settle();
      await reading.cancel();
      await _settle();
      final second = cache.clearAuthorized().whenComplete(() => returned++);
      await _settle();
      expect(returned, 0);
      discarding.complete();
      await Future.wait([first, second]).timeout(const Duration(seconds: 5));
      expect(store.writers.single.aborted, isTrue);
      expect(store.writers.single.abortCalls, 1);
    });

    test('a sign-out that gave up on a discard is not held by it again, '
        'and the writer is not aborted again', () {
      // Under a fake clock: the times do not depend on the machine.
      fakeAsync((async) {
        const limit = Duration(seconds: 60);
        final discarding = hold(store.aborting, 0);
        var left = false;
        unawaited(
          arriving().then((reading) {
            unawaited(reading.cancel());
            left = true;
          }),
        );
        async.elapse(const Duration(seconds: 1));
        expect(left, isTrue);
        expect(store.writers.single.abortCalls, 1);
        var first = false;
        unawaited(cache.clearAuthorized().then((_) => first = true));
        async.elapse(limit - const Duration(seconds: 1));
        expect(first, isFalse);
        async.elapse(const Duration(seconds: 2));
        expect(first, isTrue);
        expect(logged(LogLevel.warning, 'did not stop within'), hasLength(1));
        // The next one does not wait for that writer, nor warn again.
        var second = false;
        unawaited(cache.clearAuthorized().then((_) => second = true));
        async.elapse(const Duration(seconds: 1));
        expect(second, isTrue);
        expect(logged(LogLevel.warning, 'did not stop within'), hasLength(1));
        expect(store.writers.single.abortCalls, 1);
        // What it wrote goes when its discard ends.
        expect(store.writers.single.aborted, isFalse);
        discarding.complete();
        async.elapse(const Duration(seconds: 1));
        expect(store.writers.single.aborted, isTrue);
        expect(store.writers.single.abortCalls, 1);
      });
    });
  });

  group('a close right after a sign-out:', () {
    // One authorized response is stored, and the body of another one is
    // arriving; the store never ends the discard of its writer.
    late String storedId;
    Future<void> storedAndArriving({bool make = true}) async {
      if (make) open();
      downloads['$public'] = _Download(3000);
      final (_, read) = await start(public, headers: auth);
      await send(public, 0, 3000);
      await read;
      await cache.flush();
      storedId = (await store.entries()).single.id;
      final (_, arriving) = await start(private, headers: auth);
      unawaited(arriving.then<void>((_) {}, onError: (Object _) {}));
      await send(private, 0, 1000);
      await _settle();
      hold(store.aborting, 1);
      store.events.clear();
    }

    for (final (name, together) in [
      ('then close, not awaited between', false),
      ('and close, awaited together', true),
    ]) {
      test('clearAuthorizedKeys $name: the stored response is removed '
          'before the store closes, and its key is returned', () {
        _underFakeClock(() async {
          await storedAndArriving();
          final List<String> keys;
          if (together) {
            final results = await Future.wait<Object?>([
              cache.clearAuthorizedKeys(),
              cache.close(),
            ]).timeout(const Duration(seconds: 15));
            keys = results.first! as List<String>;
          } else {
            final clearing = cache.clearAuthorizedKeys();
            await cache.close().timeout(const Duration(seconds: 15));
            keys = await clearing.timeout(const Duration(seconds: 5));
          }
          // As without the close.
          expect(keys, ['$public']);
          expect(store.events, ['remove $storedId', 'close']);
          expect(errors, isEmpty);
          expect(logged(LogLevel.warning, 'did not stop within'), isEmpty);
        });
      });
    }

    test('clear then close: the store is cleared before it closes', () {
      _underFakeClock(() async {
        await storedAndArriving();
        final clearing = cache.clear();
        await cache.close().timeout(const Duration(seconds: 15));
        await clearing.timeout(const Duration(seconds: 5));
        expect(store.events, ['clear', 'close']);
        expect(errors, isEmpty);
      });
    });

    test('two sign-outs in progress, then close: both remove before the '
        'store closes', () {
      _underFakeClock(() async {
        await storedAndArriving();
        final first = cache.clearAuthorized();
        await _settle();
        final second = cache.clear();
        await _settle();
        // Both wait for the discard that does not end.
        expect(store.events, isEmpty);
        await cache.close().timeout(const Duration(seconds: 15));
        expect(await first.timeout(const Duration(seconds: 5)), 1);
        await second.timeout(const Duration(seconds: 5));
        expect(store.events, ['remove $storedId', 'clear', 'close']);
        expect(errors, isEmpty);
      });
    });

    test('the close waits for the discard that the sign-out started: what '
        'the stopped writer wrote is gone when the close returns', () {
      _underFakeClock(() async {
        await storedAndArriving();
        final clearing = cache.clearAuthorizedKeys();
        var closed = false;
        final closing = cache.close().whenComplete(() => closed = true);
        // The close ended the wait of the sign-out, which removed what
        // was stored and returned.
        expect(await clearing.timeout(const Duration(seconds: 1)), ['$public']);
        await Future<void>.delayed(const Duration(seconds: 2));
        // The close itself waits for the discard.
        expect(closed, isFalse);
        expect(store.events, ['remove $storedId']);
        store.aborting[1]!.complete();
        await closing.timeout(const Duration(seconds: 1));
        expect(store.openAtClose, isEmpty);
        expect(store.writers[1].aborted, isTrue);
        expect(store.events, ['remove $storedId', 'close']);
        expect(logged(LogLevel.warning, 'close did not wait'), isEmpty);
        expect(errors, isEmpty);
      });
    });

    test('the close waits also for a write that a sign-out gave up on '
        'before: what it wrote is gone when the close returns', () {
      fakeAsync((async) {
        var ready = false;
        var cleared = false;
        var closed = false;
        unawaited(storedAndArriving().then((_) => ready = true));
        async.elapse(const Duration(seconds: 1));
        expect(ready, isTrue);
        unawaited(cache.clearAuthorizedKeys().then((_) => cleared = true));
        // The sign-out gives up on the discard after its limit (60 s).
        async.elapse(const Duration(seconds: 61));
        expect(cleared, isTrue);
        expect(logged(LogLevel.warning, 'did not stop within'), hasLength(1));
        expect(cache.debugWrites, 1);
        unawaited(cache.close().then((_) => closed = true));
        async.elapse(const Duration(seconds: 2));
        expect(closed, isFalse);
        store.aborting[1]!.complete();
        async.elapse(const Duration(milliseconds: 1));
        expect(closed, isTrue);
        expect(store.openAtClose, isEmpty);
        expect(store.events, ['remove $storedId', 'close']);
      });
    });

    test('with a store that never ends that discard, the close returns '
        'after its 5 seconds, with a warning', () {
      _underFakeClock(() async {
        await storedAndArriving();
        final clearing = cache.clearAuthorizedKeys();
        // The time of the fake clock, in tenths of a second.
        var tenths = 0;
        final ticking = Timer.periodic(
          const Duration(milliseconds: 100),
          (_) => tenths++,
        );
        await cache.close().timeout(const Duration(seconds: 15));
        ticking.cancel();
        expect(tenths, inInclusiveRange(50, 52));
        expect(await clearing, ['$public']);
        expect(store.events, ['remove $storedId', 'close']);
        expect(store.openAtClose, [store.writers[1]]);
        expect(
          logged(
            LogLevel.warning,
            'close did not wait longer than 5 s for '
            'the store to discard',
          ),
          hasLength(1),
        );
      });
    });

    test('the commit of an authorized body that the sign-out left alone '
        'fails while the cache closes: what its writer wrote is gone when '
        'the close returns', () {
      _underFakeClock(() async {
        open();
        final committing = hold(store.committing, 0);
        final discarding = hold(store.aborting, 0);
        final (_, read) = await start(private, headers: auth);
        await send(private, 0, 3000);
        await read;
        await _settle();
        // The commit writes under the lock.
        expect(store.writers.single.commitCalls, 1);
        final clearing = cache.clearAuthorized();
        await _settle();
        var closed = false;
        final closing = cache.close().whenComplete(() => closed = true);
        await _settle();
        store.failCommits = true;
        committing.complete();
        await clearing.timeout(const Duration(seconds: 1));
        await Future<void>.delayed(const Duration(seconds: 2));
        // Its discard is not awaited under the lock, but by the close.
        expect(store.writers.single.abortCalls, 1);
        expect(closed, isFalse);
        expect(store.events, isEmpty);
        discarding.complete();
        await closing.timeout(const Duration(seconds: 1));
        expect(store.openAtClose, isEmpty);
        expect(store.events, ['close']);
        expect(errors.single, isA<NetCacheStoreException>());
      });
    });

    test('a sign-out that is called in a zone whose microtasks run later '
        'than those of the close, with nothing to stop: the stored '
        'response is removed before the store closes', () async {
      open();
      downloads['$public'] = _Download(3000);
      final (_, read) = await start(public, headers: auth);
      await send(public, 0, 3000);
      await read;
      await cache.flush();
      storedId = (await store.entries()).single.id;
      store.events.clear();
      // As a sign-out called under the fake clock of a test, and a close
      // called outside it. The sign-out has no write to stop, so nothing
      // of it waits for the close: only the close can wait for it.
      late Future<List<String>> clearing;
      runZoned(
        () {
          clearing = cache.clearAuthorizedKeys();
        },
        zoneSpecification: ZoneSpecification(
          scheduleMicrotask: (self, parent, zone, f) =>
              parent.createTimer(zone, Duration.zero, f),
        ),
      );
      await cache.close().timeout(const Duration(seconds: 15));
      expect(await clearing.timeout(const Duration(seconds: 5)), ['$public']);
      expect(store.events, ['remove $storedId', 'close']);
      expect(errors, isEmpty);
    });

    test('a sign-out that was called under a fake clock that no longer '
        'runs, with nothing to stop: the close returns after its 5 '
        'seconds, with a warning', () async {
      open();
      downloads['$public'] = _Download(3000);
      final (_, read) = await start(public, headers: auth);
      await send(public, 0, 3000);
      await read;
      await cache.flush();
      store.events.clear();
      // The sign-out never queues its removal: its zone does not run.
      fakeAsync((_) {
        unawaited(
          cache.clearAuthorizedKeys().then<void>(
            (_) {},
            onError: (Object _) {},
          ),
        );
      });
      // The close, under a fake clock of its own.
      fakeAsync((async) {
        var closed = false;
        unawaited(cache.close().then((_) => closed = true));
        async.elapse(const Duration(milliseconds: 4900));
        expect(closed, isFalse);
        expect(store.events, isEmpty);
        async.elapse(const Duration(milliseconds: 200));
        expect(closed, isTrue);
      });
      expect(store.events, ['close']);
      expect(
        logged(
          LogLevel.warning,
          'close did not wait longer than 5 s for a '
          'clearAuthorized or clear in progress',
        ),
        hasLength(1),
      );
    });

    test('a cache that was made under a fake clock that no longer runs: '
        'the close does not wait for the limit of the sign-out', () async {
      fakeAsync((_) => open(limit: const Duration(seconds: 6)));
      await storedAndArriving(make: false);
      final clearing = cache.clearAuthorizedKeys();
      await _settle();
      final watch = Stopwatch()..start();
      final closing = cache.close();
      // The close ends the wait of the sign-out at once: not after the 6
      // seconds that the sign-out would wait.
      expect(await clearing.timeout(const Duration(seconds: 3)), ['$public']);
      expect(watch.elapsed, lessThan(const Duration(seconds: 3)));
      // (The close waits for the discard, which ends here.)
      store.aborting[1]!.complete();
      await closing.timeout(const Duration(seconds: 20));
      expect(store.events, ['remove $storedId', 'close']);
    });

    test('the timer of the limit of the sign-out ends with its wait, when '
        'the cache closes meanwhile', () {
      fakeAsync((async) {
        // The limit of open(): responseTimeout + idleTimeout.
        const limit = Duration(seconds: 60);
        Iterable<FakeTimer> ofLimit() =>
            async.pendingTimers.where((timer) => timer.duration == limit);
        var ready = false;
        var cleared = false;
        var closed = false;
        unawaited(storedAndArriving().then((_) => ready = true));
        async.elapse(const Duration(seconds: 1));
        expect(ready, isTrue);
        unawaited(cache.clearAuthorizedKeys().then((_) => cleared = true));
        async.elapse(const Duration(seconds: 1));
        // The sign-out waits for the discard, up to its limit.
        expect(cleared, isFalse);
        expect(ofLimit(), hasLength(1));
        unawaited(cache.close().then((_) => closed = true));
        async.elapse(const Duration(seconds: 10));
        expect(cleared, isTrue);
        expect(closed, isTrue);
        expect(ofLimit(), isEmpty);
      });
    });

    test('a sign-out after the close fails as closed', () async {
      await storedAndArriving();
      // (A close alone waits for the discard of the download that it
      // cancels, to its limit: it ends here.)
      store.aborting[1]!.complete();
      await cache.close().timeout(const Duration(seconds: 15));
      expect(cache.clearAuthorized, throwsStateError);
      expect(cache.clear, throwsStateError);
    });
  });

  group('a close alone:', () {
    // A close cancels the downloads: what they wrote is discarded, not
    // kept as a part, and the close waits for that, within its 5 seconds,
    // before it closes the store.
    //
    // The body of an authorized response is arriving, with enough of it
    // to keep as a part; the store holds the discard of its writer. With
    // [ended], another body arrived whole, and the store does not make
    // its files ready.
    Future<void> arriving({bool ended = false}) async {
      open();
      if (ended) {
        hold(store.preparing, 0);
        final (_, read) = await start(public);
        await send(public, 0, 3000);
        await read;
      }
      final (_, rest) = await start(private, headers: auth);
      unawaited(rest.then<void>((_) {}, onError: (Object _) {}));
      await send(private, 0, 1000);
      await _settle();
      hold(store.aborting, ended ? 1 : 0);
      store.events.clear();
    }

    test('the store closes once the discard ended, and not before', () {
      fakeAsync((async) {
        var ready = false;
        var closed = false;
        unawaited(arriving().then((_) => ready = true));
        async.elapse(const Duration(seconds: 1));
        expect(ready, isTrue);
        unawaited(cache.close().then((_) => closed = true));
        async.elapse(const Duration(seconds: 2));
        // The part is not kept by a cache that closes: it is discarded,
        // and the close waits for that.
        expect(store.writers.single.abortCalls, 1);
        expect(store.writers.single.kept, isFalse);
        expect(closed, isFalse);
        expect(store.events, isEmpty);
        store.aborting[0]!.complete();
        async.elapse(const Duration(milliseconds: 1));
        expect(closed, isTrue);
        expect(store.writers.single.aborted, isTrue);
        expect(store.events, ['close']);
        expect(logged(LogLevel.warning, 'close did not wait'), isEmpty);
        expect(errors, isEmpty);
      });
    });

    test('a part whose writer still finishes its writes when the cache '
        'closes: the close waits for it to be dropped and discarded', () {
      continueDownloads();
      fakeAsync((async) {
        var ready = false;
        var closed = false;
        unawaited(arriving().then((_) => ready = true));
        async.elapse(const Duration(seconds: 1));
        expect(ready, isTrue);
        store.aborting.remove(0);
        final finishing = hold(store.finishing, 0);
        unawaited(cache.close().then((_) => closed = true));
        async.elapse(const Duration(seconds: 2));
        // Its turn under the lock has not come: the store stays open.
        expect(store.writers.single.abortCalls, 0);
        expect(closed, isFalse);
        expect(store.events, isEmpty);
        finishing.complete();
        async.elapse(const Duration(milliseconds: 1));
        expect(closed, isTrue);
        expect(store.openAtClose, isEmpty);
        expect(store.writers.single.aborted, isTrue);
        expect(store.writers.single.kept, isFalse);
        expect(store.events, ['close']);
        expect(logged(LogLevel.warning, 'close did not wait'), isEmpty);
        expect(errors, isEmpty);
      });
    });

    test('a part that is not kept (the response has no validator): the '
        'close waits for its discard', () {
      fakeAsync((async) {
        var ready = false;
        var closed = false;
        downloads['$private'] = _Download(3000, resumable: false);
        unawaited(arriving().then((_) => ready = true));
        async.elapse(const Duration(seconds: 1));
        expect(ready, isTrue);
        unawaited(cache.close().then((_) => closed = true));
        async.elapse(const Duration(seconds: 2));
        expect(store.writers.single.abortCalls, 1);
        expect(closed, isFalse);
        expect(store.events, isEmpty);
        store.aborting[0]!.complete();
        async.elapse(const Duration(milliseconds: 1));
        expect(closed, isTrue);
        expect(store.openAtClose, isEmpty);
        expect(store.events, ['close']);
        expect(errors, isEmpty);
      });
    });

    test('a part that the cache does not keep, whose writer still finishes '
        'its writes: the close waits for its discard', () {
      fakeAsync((async) {
        var ready = false;
        var closed = false;
        unawaited(arriving().then((_) => ready = true));
        async.elapse(const Duration(seconds: 1));
        expect(ready, isTrue);
        final finishing = hold(store.finishing, 0);
        unawaited(cache.close().then((_) => closed = true));
        async.elapse(const Duration(seconds: 2));
        expect(store.writers.single.abortCalls, 1);
        expect(closed, isFalse);
        expect(store.events, isEmpty);
        store.aborting[0]!.complete();
        finishing.complete();
        async.elapse(const Duration(milliseconds: 1));
        expect(closed, isTrue);
        expect(store.openAtClose, isEmpty);
        expect(store.writers.single.kept, isFalse);
        expect(store.events, ['close']);
        expect(errors, isEmpty);
      });
    });

    for (final policy in [CachePolicy.standard, CachePolicy.reload]) {
      test('a response whose headers arrive while the close waits opens no '
          'writer (${policy.name})', () {
        fakeAsync((async) {
          var ready = false;
          var closed = false;
          unawaited(arriving().then((_) => ready = true));
          async.elapse(const Duration(seconds: 1));
          expect(ready, isTrue);
          // A second request, whose response has not come.
          final later = downloads['$public'] = _Download(3000)
            ..arriving = Completer<void>();
          Object? outcome;
          unawaited(
            cache
                .send(http.Request('GET', public), policy: policy)
                .then<void>(
                  (response) => outcome = response,
                  onError: (Object error) => outcome = error,
                ),
          );
          async.elapse(const Duration(seconds: 1));
          expect(outcome, isNull);
          unawaited(cache.close().then((_) => closed = true));
          async.elapse(const Duration(seconds: 1));
          // The close waits for the discard of the first download; the
          // second request was cancelled.
          expect(closed, isFalse);
          expect(outcome, isA<NetCacheCancelledException>());
          // Its response comes now.
          later.arriving!.complete();
          later.source.add(Uint8List.sublistView(body, 0, 3000));
          async.elapse(const Duration(seconds: 1));
          expect(store.opens, 1);
          expect(cache.debugWrites, 1);
          expect(closed, isFalse);
          store.aborting[0]!.complete();
          async.elapse(const Duration(milliseconds: 1));
          expect(closed, isTrue);
          expect(cache.debugWrites, 0);
          expect(store.openAtClose, isEmpty);
          expect(store.opens, 1);
        });
      });
    }

    test('with a store that never ends the discard, the close returns '
        'after its 5 seconds', () {
      fakeAsync((async) {
        var ready = false;
        var closed = false;
        unawaited(arriving().then((_) => ready = true));
        async.elapse(const Duration(seconds: 1));
        expect(ready, isTrue);
        unawaited(cache.close().then((_) => closed = true));
        async.elapse(const Duration(milliseconds: 4990));
        expect(closed, isFalse);
        expect(store.events, isEmpty);
        async.elapse(const Duration(milliseconds: 20));
        expect(closed, isTrue);
        expect(store.writers.single.abortCalls, 1);
        expect(store.writers.single.aborted, isFalse);
        expect(store.events, ['close']);
        expect(
          logged(
            LogLevel.warning,
            'close did not wait longer than 5 s for '
            'the store to discard',
          ),
          hasLength(1),
        );
        expect(errors, isEmpty);
      });
    });

    test('the 5 seconds are one limit, for the responses that are not '
        'stored yet and for the discard together', () {
      fakeAsync((async) {
        var ready = false;
        var closed = false;
        unawaited(arriving(ended: true).then((_) => ready = true));
        async.elapse(const Duration(seconds: 1));
        expect(ready, isTrue);
        unawaited(cache.close().then((_) => closed = true));
        async.elapse(const Duration(milliseconds: 4990));
        expect(closed, isFalse);
        async.elapse(const Duration(milliseconds: 20));
        // Not after 5 more seconds for the discard.
        expect(closed, isTrue);
        expect(store.writers[1].abortCalls, 1);
        expect(store.writers[1].aborted, isFalse);
        expect(store.events, ['close']);
        expect(
          logged(LogLevel.warning, 'close did not wait longer than 5 s'),
          hasLength(2),
        );
        expect(errors, isEmpty);
      });
    });

    test('a commit that fails while the cache closes: the close does not '
        'wait longer than its 5 seconds for the discard either', () {
      fakeAsync((async) {
        var ready = false;
        var closed = false;
        Future<void> ended() async {
          open();
          final preparing = hold(store.preparing, 0);
          hold(store.aborting, 0);
          store.failCommits = true;
          final (_, read) = await start(public);
          await send(public, 0, 3000);
          await read;
          unawaited(cache.close().then((_) => closed = true));
          await _settle();
          // The close waits for the body, whose commit fails now.
          preparing.complete();
        }

        unawaited(ended().then((_) => ready = true));
        async.elapse(const Duration(seconds: 1));
        expect(ready, isTrue);
        expect(store.writers.single.commitCalls, 1);
        expect(store.writers.single.abortCalls, 1);
        expect(closed, isFalse);
        async.elapse(const Duration(milliseconds: 4100));
        expect(closed, isTrue);
        expect(store.writers.single.aborted, isFalse);
        expect(store.events, ['close']);
        expect(errors.single, isA<NetCacheStoreException>());
      });
    });
  });

  group('a 404 or 410 of an authorized request that arrives after a sign-out '
      'is not remembered:', () {
    for (final call in ['clearAuthorized', 'clear']) {
      for (final status in [404, 410]) {
        test('a $status, $call', () async {
          final gate = Completer<void>();
          var requests = 0;
          cache = NetCache(
            client: MockClient((request) async {
              requests++;
              final who = request.headers['authorization'];
              if (who == 'Bearer A') await gate.future;
              return http.Response('nothing for $who', status);
            }),
            logLevel: LogLevel.none,
          );
          final target = Uri.parse('https://example.com/gone');
          final old = cache.get(target, headers: {'authorization': 'Bearer A'});
          await pumpEventQueue();
          expect(requests, 1);
          if (call == 'clear') {
            await cache.clear();
          } else {
            await cache.clearAuthorized();
          }
          gate.complete();
          expect((await old).body, 'nothing for Bearer A');
          await cache.flush();
          // The next user asks the server: the answer of the user who
          // signed out is not kept for `errorCacheDuration`.
          final next = await cache.get(
            target,
            headers: {'authorization': 'Bearer B'},
          );
          expect(next.body, 'nothing for Bearer B');
          expect(requests, 2);
        });
      }
    }
  });

  test('a list given to put can be changed afterwards, with a MemoryStore '
      'alone as with the memory layer', () async {
    cache = NetCache(
      store: MemoryStore(maxBytes: 64 << 20),
      client: MockClient((_) async => http.Response('', 500)),
      logLevel: LogLevel.none,
    );
    for (final size in [10, 70000, 5 << 20]) {
      final url = Uri.parse('https://example.com/put$size');
      final list = Uint8List(size)..fillRange(0, size, 7);
      await cache.put(url, list, freshFor: const Duration(hours: 1));
      list.fillRange(0, size, 9);
      final stored = await cache.getBytes(url);
      expect(stored, hasLength(size));
      expect(stored.every((byte) => byte == 7), isTrue, reason: '$size bytes');
    }
  });
}
