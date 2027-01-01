import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:net_cache/net_cache.dart';
import 'package:test/test.dart';

import 'continue_downloads.dart';
import 'held_store.dart';

/// Answers each request with what [answer] gives, and keeps the requests.
final class _Client extends http.BaseClient {
  FutureOr<http.StreamedResponse> Function(http.BaseRequest request) answer = (
    request,
  ) => _response(request, 'body');
  final requests = <http.BaseRequest>[];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    requests.add(request);
    return answer(request);
  }
}

http.StreamedResponse _response(
  http.BaseRequest request,
  String body, {
  int status = 200,
  Map<String, String> headers = const {},
}) {
  final bytes = utf8.encode(body);
  return http.StreamedResponse(
    Stream.value(bytes),
    status,
    contentLength: bytes.length,
    headers: {'cache-control': 'max-age=60', ...headers},
    request: request,
  );
}

void main() {
  // The methods of the cache give up on a body that is not stored after
  // this time.
  const limit = Duration(milliseconds: 200);
  final a = Uri.parse('https://example.com/a');
  final b = Uri.parse('https://example.com/b');
  late HeldStore store;
  late _Client client;
  late List<NetLogRecord> logs;
  late List<CacheChange> changes;
  late List<Object> errors;
  late NetCache cache;

  /// A cache over a new store, whose methods give up on a body that is
  /// not stored after [limit]; with the limits of an app without one.
  void open({Duration? limit}) {
    store = HeldStore();
    cache = NetCache(
      store: store,
      client: client,
      memoryMaxBytes: 0,
      responseTimeout: limit == null ? const Duration(seconds: 30) : limit ~/ 2,
      idleTimeout: limit == null ? const Duration(seconds: 30) : limit ~/ 2,
      resume: const ResumeOptions(minBytes: 10),
      logLevel: LogLevel.debug,
      onLog: logs.add,
      onError: (error, _) => errors.add(error),
    );
    final listening = cache.updates.listen(changes.add);
    addTearDown(listening.cancel);
  }

  /// For the tests in which no wait gives up: they do not depend on the
  /// time that the machine takes.
  Future<void> withUsualLimits() async {
    await cache.close();
    open();
  }

  setUp(() {
    client = _Client();
    logs = [];
    changes = [];
    errors = [];
    open(limit: limit);
  });

  tearDown(() async {
    store.releaseAll();
    await cache.close();
  });

  /// Waits until [test] holds.
  Future<void> until(bool Function() test, String what) async {
    final watch = Stopwatch()..start();
    while (!test() && watch.elapsed < const Duration(seconds: 15)) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(test(), isTrue, reason: what);
  }

  /// Holds the writer at [index] where [gates] are waited for.
  Completer<void> hold(Map<int, Completer<void>> gates, int index) =>
      gates[index] = Completer<void>();

  /// Reads a response whole; its body is then stored, or waits where the
  /// test holds its writer.
  Future<String> read(
    Uri url, {
    String method = 'GET',
    Map<String, String> headers = const {},
    CachePolicy policy = CachePolicy.standard,
    String? cacheKey,
    CachePost? cachePost,
  }) async {
    final response = await cache.send(
      http.Request(method, url)..headers.addAll(headers),
      policy: policy,
      cacheKey: cacheKey,
      cachePost: cachePost,
    );
    return response.stream.bytesToString();
  }

  /// The body stored for [url], or null.
  Future<String?> stored(Uri url, {String? cacheKey}) async {
    final response = await cache.get(
      url,
      policy: CachePolicy.cacheOnly,
      cacheKey: cacheKey,
    );
    return response.statusCode == 200 ? response.body : null;
  }

  List<(CacheChangeType, String?)> changed() => [
    for (final change in changes) (change.type, change.key),
  ];

  Iterable<NetLogRecord> logged(LogLevel level, String text) =>
      logs.where((l) => l.level == level && l.message.contains(text));

  /// Checks that the body of [writer] was dropped: never committed, and
  /// what it made is discarded.
  void expectDropped(HeldWriter writer) {
    expect(writer.commitCalls, 0);
    expect(writer.committed, isFalse);
    expect(writer.aborted, isTrue);
  }

  group('a removeWhere that gave up waiting', () {
    test('keeps the response that was read before it from being stored: no '
        'change is reported, what the writer made is discarded, and the '
        'next request goes to the network', () async {
      final gate = hold(store.preparing, 0);
      expect(await read(a), 'body');
      final watch = Stopwatch()..start();
      // Whatever the test: it cannot be asked about a response that is
      // not stored.
      expect(await cache.removeWhere((entry) => false), 0);
      expect(watch.elapsed, greaterThanOrEqualTo(limit * 0.9));
      expect(
        logged(LogLevel.info, 'removeWhere did not wait longer than'),
        hasLength(1),
      );
      gate.complete();
      await cache.flush();
      expectDropped(store.writers.single);
      expect(changed(), isEmpty);
      expect(logged(LogLevel.debug, 'Not stored: $a'), hasLength(1));
      expect(errors, isEmpty);
      expect(await stored(a), isNull);

      client.answer = (request) => _response(request, 'again');
      expect(await read(a), 'again');
      expect(client.requests, hasLength(2));
      await cache.flush();
      expect(await stored(a), 'again');
      expect(changed(), [(CacheChangeType.stored, '$a')]);
    });

    test('waits for the commit that is writing under the lock, and removes '
        'what it stored when its test matches it', () async {
      final writing = hold(store.committing, 0);
      await read(a);
      var removed = -1;
      final removing = cache
          .removeWhere((entry) => entry.key == '$a')
          .then((n) => removed = n);
      await until(
        () => logged(LogLevel.info, 'removeWhere did not wait').isNotEmpty,
        'the removeWhere gave up',
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(removed, -1);
      writing.complete();
      await removing.timeout(const Duration(seconds: 5));
      expect(removed, 1);
      await cache.flush();
      expect(await stored(a), isNull);
    });

    test('keeps a response whose commit waits for the lock already from '
        'being stored', () async {
      // The commit of another response is writing under the lock.
      final writing = hold(store.committing, 0);
      await read(b);
      await read(a);
      var removed = -1;
      final removing = cache
          .removeWhere((entry) => false)
          .then((n) => removed = n);
      await until(
        () => logged(LogLevel.info, 'removeWhere did not wait').isNotEmpty,
        'the removeWhere gave up',
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(removed, -1);
      writing.complete();
      await removing.timeout(const Duration(seconds: 5));
      expect(removed, 0);
      await cache.flush();
      // The one that was writing is stored; the one behind it never was.
      expectDropped(store.writers[1]);
      expect(await stored(a), isNull);
      expect(await stored(b), 'body');
      expect(changed(), [(CacheChangeType.stored, '$b')]);
    });

    test('that waited to the end keeps no response from being stored, also '
        'one that was read while it waited', () async {
      await withUsualLimits();
      final first = hold(store.preparing, 0);
      final second = hold(store.preparing, 1);
      await read(a);
      final removing = cache.removeWhere((entry) => false);
      await read(b);
      first.complete();
      expect(await removing.timeout(const Duration(seconds: 5)), 0);
      second.complete();
      await cache.flush();
      expect(await stored(a), 'body');
      expect(await stored(b), 'body');
      expect(logged(LogLevel.info, 'did not wait'), isEmpty);
    });
  });

  // What is removed, and the key that its response is stored under.
  for (final (what, Object target, cacheKey) in [
    ('a URL', a, null),
    ('a key', 'custom', 'custom'),
    ('a URL whose response is stored under another key', a, 'custom'),
  ]) {
    group('a remove of $what', () {
      Future<String> readIt() => read(a, cacheKey: cacheKey);
      Future<String?> storedIt() => stored(a, cacheKey: cacheKey);
      final key = cacheKey ?? '$a';

      test('that gave up waiting keeps its response from being stored, '
          'and not the response of another key', () async {
        final first = hold(store.preparing, 0);
        final second = hold(store.preparing, 1);
        await readIt();
        await read(b);
        expect(await cache.remove(target), 0);
        expect(logged(LogLevel.info, 'remove did not wait'), hasLength(1));
        first.complete();
        second.complete();
        await cache.flush();
        expectDropped(store.writers.first);
        expect(await storedIt(), isNull);
        expect(await stored(b), 'body');
        expect(changed(), [(CacheChangeType.stored, '$b')]);
      });

      test('that gave up waiting waits for the commit that is writing '
          'under the lock, and removes what it stored', () async {
        final writing = hold(store.committing, 0);
        await readIt();
        var removed = -1;
        final removing = cache.remove(target).then((n) => removed = n);
        // It gives up on the wait, and waits for the lock.
        await until(
          () => logged(LogLevel.info, 'remove did not wait').isNotEmpty,
          'the remove gave up',
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(removed, -1);
        writing.complete();
        await removing.timeout(const Duration(seconds: 5));
        expect(removed, 1);
        await cache.flush();
        expect(await storedIt(), isNull);
      });

      // The commit of another key is writing under the lock; the commit
      // of the response comes to the lock before the remove gives up, or
      // after it.
      for (final before in [true, false]) {
        test('that gave up waiting keeps its response from being stored '
            'when its commit waits for the lock '
            '${before ? 'already' : 'behind the remove'}', () async {
          final writing = hold(store.committing, 0);
          final preparing = before ? null : hold(store.preparing, 1);
          await read(b);
          await readIt();
          var removed = -1;
          final removing = cache.remove(target).then((n) => removed = n);
          await until(
            () => logged(LogLevel.info, 'remove did not wait').isNotEmpty,
            'the remove gave up',
          );
          await Future<void>.delayed(const Duration(milliseconds: 20));
          expect(removed, -1);
          preparing?.complete();
          await Future<void>.delayed(const Duration(milliseconds: 20));
          writing.complete();
          await removing.timeout(const Duration(seconds: 5));
          expect(removed, 0);
          await cache.flush();
          expectDropped(store.writers[1]);
          expect(await storedIt(), isNull);
          expect(await stored(b), 'body');
          // Never stored: nothing but the other response is reported.
          expect(changed(), [(CacheChangeType.stored, '$b')]);
        });
      }

      test('that gave up waiting leaves a response read after it ended to '
          'be stored', () async {
        // With a longer limit than the tests around it: the answer of the
        // second request is held while the first body is dropped, for
        // less than its response timeout (500 ms here) on any machine.
        await cache.close();
        open(limit: const Duration(seconds: 1));
        final first = hold(store.preparing, 0);
        await readIt();
        expect(await cache.remove(target), 0);
        // The next one is fetched while the first is still not stored
        // (its request waited for it, and gave up), and its body arrives
        // once the first one was dropped.
        final answer = Completer<void>();
        client.answer = (request) async {
          await answer.future;
          return _response(request, 'again');
        };
        final reading = readIt();
        await until(
          () => client.requests.length == 2,
          'the second request was sent',
        );
        first.complete();
        await until(
          () => store.writers.first.aborted,
          'the first body was dropped',
        );
        answer.complete();
        expect(await reading, 'again');
        await cache.flush();
        expectDropped(store.writers.first);
        expect(await storedIt(), 'again');
        expect(changed(), [(CacheChangeType.stored, key)]);
      });

      test('that waited to the end keeps its response, read while it '
          'waited, from being stored', () async {
        await withUsualLimits();
        final other = hold(store.preparing, 0);
        final mine = hold(store.preparing, 1);
        await read(b);
        final removing = cache.remove(target);
        await readIt();
        other.complete();
        expect(await removing.timeout(const Duration(seconds: 5)), 0);
        mine.complete();
        await cache.flush();
        expectDropped(store.writers[1]);
        expect(await storedIt(), isNull);
        expect(await stored(b), 'body');
        expect(logged(LogLevel.info, 'did not wait'), isEmpty);
      });

      test('that waited to the end waits for the commit of its response, '
          'read while it waited, that is writing under the lock, and '
          'removes what it stored', () async {
        await withUsualLimits();
        // The remove waits for the commit of another key, which is
        // writing under the lock; the commit of its own response comes
        // behind that one, and is writing when the wait ends.
        final other = hold(store.committing, 0);
        final mine = hold(store.committing, 1);
        await read(b);
        await until(
          () => store.writers.isNotEmpty && store.writers[0].commitCalls == 1,
          'the commit of the other key is writing',
        );
        var removed = -1;
        final removing = cache.remove(target).then((n) => removed = n);
        await readIt();
        await Future<void>.delayed(const Duration(milliseconds: 20));
        other.complete();
        await until(
          () => store.writers.length > 1 && store.writers[1].commitCalls == 1,
          'the commit of the response is writing',
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(removed, -1);
        mine.complete();
        await removing.timeout(const Duration(seconds: 5));
        expect(removed, 1);
        await cache.flush();
        expect(await storedIt(), isNull);
        expect(await stored(b), 'body');
        expect(logged(LogLevel.info, 'did not wait'), isEmpty);
      });
    });
  }

  test('a remove of a URL that gave up waiting takes the lock once: it does '
      'not wait for the commit of another key that comes to the lock '
      'behind it', () async {
    final c = Uri.parse('https://example.com/c');
    // The commit of c is writing under the lock; the response of a is
    // read, and its files are never made ready.
    final writing = hold(store.committing, 0);
    await read(c);
    await until(
      () => store.writers.isNotEmpty && store.writers[0].commitCalls == 1,
      'the commit of c is writing',
    );
    hold(store.preparing, 1);
    await read(a);
    var removed = -1;
    final removing = cache.remove(a).then((n) => removed = n);
    await until(
      () => logged(LogLevel.info, 'remove did not wait').isNotEmpty,
      'the remove gave up',
    );
    await Future<void>.delayed(const Duration(milliseconds: 20));
    // The remove waits for the lock, behind c. The response of b is read
    // now: its commit comes to the lock behind the remove, and never ends.
    hold(store.committing, 2);
    await read(b);
    await until(() => store.writers.length == 3, 'the response of b is read');
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(removed, -1);
    writing.complete();
    await removing.timeout(const Duration(seconds: 5));
    expect(removed, 0);
    expect(store.writers[2].committed, isFalse);
  });

  test('a HEAD that waited to the end keeps a response of its key that was '
      'read while it waited from being stored', () async {
    await withUsualLimits();
    // A GET, a second GET and a HEAD that do not share a fetch, answered
    // with the validator that the test gives each.
    final answers = [for (var i = 0; i < 3; i++) Completer<String>()];
    client.answer = (request) async {
      final n = int.parse(request.headers['x-request'] ?? '1');
      final etag = await answers[n - 1].future;
      return _response(
        request,
        request.method == 'HEAD' ? '' : 'body$n',
        headers: {'etag': etag},
      );
    };
    final first = hold(store.preparing, 0);
    final second = hold(store.preparing, 1);
    final reads = [
      read(a),
      read(a, policy: CachePolicy.reload, headers: {'x-request': '2'}),
      read(a, method: 'HEAD', headers: {'x-request': '3'}),
    ];
    await until(() => client.requests.length == 3, 'the requests were sent');
    // The first is read, and not stored yet; the HEAD, with another
    // validator, waits for it.
    answers[0].complete('"1"');
    expect(await reads[0], 'body1');
    answers[2].complete('"2"');
    await Future<void>.delayed(const Duration(milliseconds: 20));
    // The second, with the old validator, is read while the HEAD waits.
    answers[1].complete('"1"');
    expect(await reads[1], 'body2');
    first.complete();
    await reads[2].timeout(const Duration(seconds: 5));
    second.complete();
    await cache.flush();
    // The HEAD removed the first, and did not see the second.
    expect(store.writers[0].committed, isTrue);
    expectDropped(store.writers[1]);
    expect(await stored(a), isNull);
    expect(logged(LogLevel.info, 'did not wait'), isEmpty);
  });

  test('a remove that gave up waiting for the response of another key '
      'does not wait for the lock when no response of its own key is '
      'waiting to be stored', () async {
    // The commit of the other key never ends, under the lock.
    hold(store.committing, 0);
    await read(b);
    expect(await cache.remove(a).timeout(const Duration(seconds: 5)), 0);
    expect(logged(LogLevel.info, 'remove did not wait'), hasLength(1));
    expect(store.writers.single.committed, isFalse);
  });

  test('a put is not replaced by a response for its key that was read '
      'before it and is stored after it', () async {
    final first = hold(store.preparing, 0);
    await read(a);
    await cache.put(
      a,
      utf8.encode('put'),
      freshFor: const Duration(minutes: 1),
    );
    expect(logged(LogLevel.info, 'put did not wait'), hasLength(1));
    first.complete();
    await cache.flush();
    expectDropped(store.writers.first);
    expect(await stored(a), 'put');

    // One read after the put replaces it.
    client.answer = (request) => _response(request, 'newer');
    expect(await read(a, policy: CachePolicy.reload), 'newer');
    await cache.flush();
    expect(await stored(a), 'newer');
  });

  // Held before the cache takes its write lock, the body that was read
  // is dropped when its turn comes; held under the lock, where it is being
  // written, it is waited for and then removed.
  for (final (where, underLock) in [
    ('before its commit', false),
    ('while it is committed', true),
  ]) {
    group('a response that removes stored ones, once it gave up waiting, '
        'leaves nothing of the response that was read before it, held '
        '$where:', () {
      late Completer<void> first;

      setUp(() {
        first = hold(underLock ? store.committing : store.preparing, 0);
      });

      /// Lets the first body go on once [removing], which logs [gaveUp]
      /// when its wait gives up, waits for the lock, and checks that
      /// nothing of it is stored in the end.
      Future<void> expectRemoved(
        Future<Object?> removing,
        String gaveUp,
      ) async {
        if (underLock) {
          var done = false;
          unawaited(removing.whenComplete(() => done = true));
          await until(
            () => logged(LogLevel.info, gaveUp).isNotEmpty,
            'the removal gave up',
          );
          await Future<void>.delayed(const Duration(milliseconds: 20));
          expect(done, isFalse);
          first.complete();
        }
        await removing.timeout(const Duration(seconds: 5));
        if (!underLock) first.complete();
        await cache.flush();
        if (underLock) {
          expect(store.writers.first.committed, isTrue);
        } else {
          expectDropped(store.writers.first);
        }
      }

      for (final status in [404, 410]) {
        test('a $status to a GET request', () async {
          await read(a);
          client.answer = (request) =>
              _response(request, 'gone', status: status);
          await expectRemoved(read(a), 'The $status for $a did not wait');
          expect(
            logged(LogLevel.info, 'The $status for $a did not wait'),
            hasLength(1),
          );
          expect(await stored(a), isNull);
        });
      }

      test('a 404 to a POST request that is cached', () async {
        const post = CachePost(freshFor: Duration(minutes: 1));
        await read(a, method: 'POST', cachePost: post);
        client.answer = (request) => _response(request, 'gone', status: 404);
        await expectRemoved(
          read(a, method: 'POST', cachePost: post),
          'The 404 for $a did not wait',
        );
        client.answer = (request) => _response(request, 'again');
        expect(await read(a, method: 'POST', cachePost: post), 'again');
        expect(client.requests, hasLength(3));
      });

      for (final (name, target, headers) in [
        ('its URL', a, const <String, String>{}),
        ('its Location', b, {'location': '/a'}),
        ('its Content-Location', b, {'content-location': '/a'}),
      ]) {
        test('a DELETE that succeeded, for $name', () async {
          await read(a);
          client.answer = (request) =>
              _response(request, '', status: 204, headers: headers);
          await expectRemoved(
            read(target, method: 'DELETE'),
            'The invalidation of $a did not wait',
          );
          expect(
            logged(LogLevel.info, 'The invalidation of $a did not wait'),
            hasLength(1),
          );
          expect(await stored(a), isNull);
        });
      }

      test('a HEAD response', () async {
        client.answer = (request) =>
            _response(request, 'body', headers: {'etag': '"1"'});
        await read(a);
        // With the same validator the stored response would stay: the one
        // that the HEAD did not see is not stored. The one that it waited
        // for under the lock is seen, and removed for its other validator.
        final etag = underLock ? '"2"' : '"1"';
        client.answer = (request) =>
            _response(request, '', headers: {'etag': etag});
        await expectRemoved(
          read(a, method: 'HEAD'),
          'The HEAD response for $a did not wait',
        );
        expect(
          logged(LogLevel.info, 'The HEAD response for $a did not wait'),
          hasLength(1),
        );
        expect(await stored(a), isNull);
      });
    });
  }

  // The order of a removal that gave up waiting: first the response that
  // is not stored yet is marked as not to be stored, then the removal
  // takes its turn under the lock. The commit of the response waits for
  // the lock already, behind the commit of another key that is writing:
  // it is dropped at its turn, and not stored first and removed after.
  group('a response that removes stored ones, once it gave up waiting, '
      'keeps the response that was read before it from being stored when '
      'its commit waits for the lock already:', () {
    const post = CachePost(freshFor: Duration(minutes: 1));
    for (final (name, method, status, gaveUp) in [
      ('a 404 to a GET request', 'GET', 404, 'The 404 for'),
      ('a 404 to a POST request that is cached', 'POST', 404, 'The 404 for'),
      ('a DELETE that succeeded', 'DELETE', 204, 'The invalidation of'),
      ('a HEAD response', 'HEAD', 200, 'The HEAD response for'),
    ]) {
      test(name, () async {
        final cachePost = method == 'POST' ? post : null;
        client.answer = (request) =>
            _response(request, 'body', headers: {'etag': '"1"'});
        final writing = hold(store.committing, 0);
        await read(b);
        await read(
          a,
          method: cachePost == null ? 'GET' : 'POST',
          cachePost: cachePost,
        );
        // With the same validator, a HEAD leaves a stored response: the
        // one that it did not see is not stored.
        client.answer = (request) => _response(
          request,
          status == 404 ? 'gone' : '',
          status: status,
          headers: {'etag': '"1"'},
        );
        var done = false;
        final removing = read(a, method: method, cachePost: cachePost);
        unawaited(removing.whenComplete(() => done = true));
        await until(
          () => logged(LogLevel.info, '$gaveUp $a did not wait').isNotEmpty,
          'the removal gave up',
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(done, isFalse);
        writing.complete();
        await removing.timeout(const Duration(seconds: 5));
        await cache.flush();
        expectDropped(store.writers[1]);
        expect(await stored(b), 'body');
        if (cachePost != null) return;
        expect(await stored(a), isNull);
        // Never stored: nothing but the other response is reported (and
        // the 404 itself, which is stored in its place).
        expect(changed(), [
          (CacheChangeType.stored, '$b'),
          if (status == 404) (CacheChangeType.stored, '$a'),
        ]);
      });
    }
  });

  test('a 404 to a POST request that waited to the end keeps a response '
      'of its key that was read while it waited from being stored', () async {
    const post = CachePost(freshFor: Duration(minutes: 1));
    // Nothing gives up here.
    await withUsualLimits();
    // Three requests that do not share a fetch, answered when the test
    // says so.
    final answers = [for (var i = 0; i < 3; i++) Completer<String>()];
    client.answer = (request) async {
      final n = int.parse(request.headers['x-request'] ?? '1');
      final body = await answers[n - 1].future;
      return _response(request, body, status: body == 'gone' ? 404 : 200);
    };
    final first = hold(store.preparing, 0);
    final second = hold(store.preparing, 1);
    final reads = [
      read(a, method: 'POST', cachePost: post),
      for (final n in ['2', '3'])
        read(
          a,
          method: 'POST',
          cachePost: post,
          policy: CachePolicy.reload,
          headers: {'x-request': n},
        ),
    ];
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(client.requests, hasLength(3));
    // The first is read, and not stored yet; the 404 waits for it.
    answers[0].complete('one');
    expect(await reads[0], 'one');
    answers[2].complete('gone');
    await Future<void>.delayed(const Duration(milliseconds: 20));
    // The second is read while the 404 waits.
    answers[1].complete('two');
    expect(await reads[1], 'two');
    first.complete();
    expect(await reads[2].timeout(const Duration(seconds: 5)), 'gone');
    second.complete();
    await cache.flush();
    expect(store.writers[0].committed, isTrue);
    expectDropped(store.writers[1]);
    expect(logged(LogLevel.info, 'did not wait'), isEmpty);
    // Nothing is stored for the request.
    client.answer = (request) => _response(request, 'again');
    expect(await read(a, method: 'POST', cachePost: post), 'again');
    expect(client.requests, hasLength(4));
  });

  test('a response that gave up waiting for an older one of its key to be '
      'stored is not stored itself, and the next request goes to the '
      'network', () async {
    final first = hold(store.preparing, 0);
    await read(a);
    client.answer = (request) => _response(request, 'newer');
    expect(await read(a), 'newer');
    expect(client.requests, hasLength(2));
    // The second body waits for the first, and gives up.
    await until(
      () => store.writers.length > 1 && store.writers[1].aborted,
      'the second body was dropped',
    );
    expectDropped(store.writers[1]);
    expect(store.writers[1].prepared, isFalse);
    expect(
      logged(LogLevel.debug, 'Not stored: $a (a response for it'),
      hasLength(1),
    );
    expect(changed(), isEmpty);
    // The request that waited for it finds nothing stored.
    client.answer = (request) => _response(request, 'newest');
    expect(await read(a), 'newest');
    expect(client.requests, hasLength(3));
    // The older body is stored in the end, and not replaced afterwards.
    first.complete();
    await cache.flush();
    expect(store.writers.first.committed, isTrue);
    expect(errors, isEmpty);
  });

  test('a response of an authorized request that a sign-out discards '
      'while it waits for an older response of its key is discarded once, '
      'and not again when its wait gives up', () async {
    final first = hold(store.preparing, 0);
    await read(a);
    client.answer = (request) => _response(request, 'newer');
    expect(await read(a, headers: {'authorization': 'Bearer one'}), 'newer');
    expect(client.requests, hasLength(2));
    await until(() => store.writers.length > 1, 'the second body is written');
    // It waits for the first one: the user signs out meanwhile.
    expect(store.writers[1].abortCalls, 0);
    await cache.clearAuthorized();
    expect(store.writers[1].abortCalls, 1);
    await until(
      () => logged(
        LogLevel.debug,
        'Not stored: $a (a response for it',
      ).isNotEmpty,
      'the wait of the second body gave up',
    );
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(store.writers[1].abortCalls, 1);
    expect(store.writers[1].commitCalls, 0);
    // The older body, of a request without credentials, is stored.
    first.complete();
    await cache.flush();
    expect(store.writers.first.committed, isTrue);
    expect(errors, isEmpty);
  });

  test('the part of an interrupted download is not kept once a remove '
      'that gave up waiting removed its key', () async {
    continueDownloads();
    final finishing = hold(store.finishing, 0);
    final body = StreamController<List<int>>();
    client.answer = (request) => http.StreamedResponse(
      body.stream,
      200,
      contentLength: 1000,
      headers: {
        'cache-control': 'max-age=60',
        'etag': '"1"',
        'accept-ranges': 'bytes',
      },
      request: request,
    );
    final response = await cache.send(http.Request('GET', a));
    final reading = response.stream.drain<void>().then<Object?>(
      (_) => null,
      onError: (Object error) => error,
    );
    body
      ..add(List.filled(500, 1))
      ..addError(const SocketExceptionLike());
    expect(await reading, isNotNull);
    await body.close();
    // The part is being kept: the next request for the key waits for it.
    expect(cache.debugPendingKeys, 1);
    expect(await cache.remove(a), 0);
    finishing.complete();
    await cache.flush();
    expect(store.partials, isEmpty);
    expect(store.writers.single.aborted, isTrue);
    expect(logged(LogLevel.debug, 'Not kept to continue later: $a'), [
      anything,
    ]);
    expect(cache.debugPendingKeys, 0);
  });

  test('the part of an interrupted download is kept when nothing removed '
      'its key', () async {
    continueDownloads();
    final body = StreamController<List<int>>();
    client.answer = (request) => http.StreamedResponse(
      body.stream,
      200,
      contentLength: 1000,
      headers: {
        'cache-control': 'max-age=60',
        'etag': '"1"',
        'accept-ranges': 'bytes',
      },
      request: request,
    );
    final response = await cache.send(http.Request('GET', a));
    final reading = response.stream.drain<void>().then<Object?>(
      (_) => null,
      onError: (Object error) => error,
    );
    body
      ..add(List.filled(500, 1))
      ..addError(const SocketExceptionLike());
    expect(await reading, isNotNull);
    await body.close();
    await cache.flush();
    expect(store.partials.keys, ['$a']);
  });

  test('clear keeps the response that was read before it from being '
      'stored: no change but the clear is reported, what the writer made '
      'is discarded, and the next request goes to the network', () async {
    // The clear does not wait for the body: with the usual limits, it
    // would not end in time if it did.
    await withUsualLimits();
    final first = hold(store.preparing, 0);
    await read(a);
    await cache.clear().timeout(const Duration(seconds: 5));
    first.complete();
    await cache.flush();
    expectDropped(store.writers.single);
    expect(changed(), [(CacheChangeType.cleared, null)]);
    expect(await stored(a), isNull);
    expect(await read(a), 'body');
    expect(client.requests, hasLength(2));
  });

  group('a method that gave up waiting says so in the log:', () {
    test('info for the methods that read', () async {
      hold(store.preparing, 0);
      await read(a);
      expect(await cache.count(), 0);
      expect(await cache.contains(a), isFalse);
      expect(await cache.entries(), isEmpty);
      expect(await cache.totalBytes(), 0);
      for (final method in ['count', 'peek', 'entries', 'totalBytes']) {
        expect(
          logged(
            LogLevel.info,
            '$method did not wait longer than ${limit.inMilliseconds} ms',
          ),
          hasLength(1),
          reason: method,
        );
      }
      expect(logs.where((l) => l.level == LogLevel.warning), isEmpty);
    });

    test('a warning for flush', () async {
      hold(store.preparing, 0);
      await read(a);
      await cache.flush();
      expect(logged(LogLevel.warning, 'flush did not wait'), hasLength(1));
    });

    test('a warning for close', () async {
      hold(store.preparing, 0);
      await read(a);
      await cache.close();
      expect(
        logged(LogLevel.warning, 'close did not wait longer than 5 s'),
        hasLength(1),
      );
    });

    test('nothing when the wait ended', () async {
      await read(a);
      await cache.flush();
      expect(await cache.count(), 1);
      await cache.close();
      expect(logged(LogLevel.info, 'did not wait'), isEmpty);
      expect(logged(LogLevel.warning, 'did not wait'), isEmpty);
    });
  });

  test('no key is remembered once its bodies are stored or dropped', () async {
    expect(cache.debugPendingKeys, 0);
    expect(cache.debugWrites, 0);
    final urls = [for (var i = 0; i < 40; i++) Uri.parse('$a$i')];
    for (var i = 0; i < 10; i++) {
      hold(store.preparing, i);
    }
    await Future.wait(urls.map(read));
    expect(cache.debugPendingKeys, greaterThanOrEqualTo(10));
    // The others are stored.
    final watch = Stopwatch()..start();
    while (cache.debugPendingKeys > 10 &&
        watch.elapsed < const Duration(seconds: 5)) {
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
    expect(cache.debugPendingKeys, 10, reason: '${watch.elapsed}');
    // Some are removed, replaced or cleared while they wait.
    expect(await cache.remove(urls[0]), 0);
    await cache.put(
      urls[1],
      utf8.encode('put'),
      freshFor: const Duration(minutes: 1),
    );
    await cache.removeWhere((entry) => entry.key.endsWith('7'));
    expect(cache.debugPendingKeys, 10);
    for (final gate in store.preparing.values) {
      gate.complete();
    }
    await cache.flush();
    expect(cache.debugPendingKeys, 0);
    await Future.wait(urls.map((url) => read(url, policy: CachePolicy.reload)));
    await cache.clear();
    await cache.flush();
    expect(cache.debugPendingKeys, 0);
    // Nor is a write of a body, once it ended (stored, dropped, or
    // replaced; a discard may end a moment after the clear).
    await until(() => cache.debugWrites == 0, 'every write ended');
  });
}

/// The error of a connection that drops.
final class SocketExceptionLike implements Exception {
  const SocketExceptionLike();
}
