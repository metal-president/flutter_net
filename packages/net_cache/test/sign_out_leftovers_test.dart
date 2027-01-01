// A sign-out with a store that cannot remove some of the responses of
// authorized requests (a store of the app's own whose remove throws): the
// call returns, those responses are not returned while the app runs,
// their removal is tried again, and onError gets one error that tells it.
import 'dart:async';
import 'dart:convert';

import 'package:fake_async/fake_async.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:net_cache/net_cache.dart';
import 'package:test/test.dart';

import 'continue_downloads.dart';

void main() {
  final mine = Uri.parse('https://example.com/mine');
  final more = [
    for (var i = 0; i < 3; i++) Uri.parse('https://example.com/$i'),
  ];
  final other = Uri.parse('https://example.com/other');
  late _Refusing store;
  late NetCache cache;
  late List<Object> errors;
  late int requests;
  late List<String> ranges;

  /// When set, the body of the next GET of [mine] comes from it (it can
  /// stop before its end), with what lets its part be kept. Closed by the
  /// test that sets it.
  // ignore: close_sinks
  StreamController<List<int>>? dropping;

  /// The `Vary` of the responses, if any.
  String? vary;

  /// When set, the status of the next response, which has no body.
  int? answer;

  setUp(() async {
    store = _Refusing();
    errors = [];
    requests = 0;
    ranges = [];
    dropping = null;
    vary = null;
    answer = null;
    cache = NetCache(
      store: store,
      memoryMaxBytes: 0,
      client: MockClient.streaming((request, _) async {
        requests++;
        if (request.headers['range'] case final range?) ranges.add(range);
        if (answer case final status?) {
          answer = null;
          return http.StreamedResponse(
            const Stream.empty(),
            status,
            contentLength: 0,
            request: request,
          );
        }
        final headers = {
          'cache-control': 'max-age=600',
          'etag': '"${request.method}"',
          'vary': ?vary,
        };
        if (dropping case final source? when request.url == mine) {
          dropping = null;
          return http.StreamedResponse(
            source.stream,
            200,
            contentLength: 100,
            headers: {...headers, 'accept-ranges': 'bytes'},
            request: request,
          );
        }
        final body = request.method == 'HEAD'
            ? const <int>[]
            : utf8.encode('of ${request.headers['authorization']}');
        return http.StreamedResponse(
          Stream.value(body),
          200,
          contentLength: body.length,
          headers: headers,
          request: request,
        );
      }),
      resume: const ResumeOptions(minBytes: 1),
      logLevel: LogLevel.none,
      onError: (error, _) => errors.add(error),
    );
    addTearDown(cache.close);
    for (final url in [mine, ...more]) {
      await cache.get(url, headers: {'authorization': 'Bearer A'});
    }
    await cache.get(other);
    await cache.flush();
    requests = 0;
  });

  /// Whether the cache alone answers a request of user B for [url].
  Future<bool> returned(Uri url) async {
    final response = await cache.get(
      url,
      headers: {'authorization': 'Bearer B'},
      policy: CachePolicy.cacheOnly,
    );
    return response.statusCode == 200;
  }

  /// The responses of authorized requests that the store still has.
  Future<List<String>> kept() async => [
    for (final entry in await store.entries())
      if (entry.authorized) entry.key,
  ];

  Iterable<NetCacheStoreException> incompleteClears() => errors
      .whereType<NetCacheStoreException>()
      .where((e) => e.incompleteClear == CacheClearScope.authorized);

  test('a response that the store cannot remove is not returned, the '
      'others are removed, and onError gets one error with their number; '
      'the count leaves it out, the keys do not', () async {
    store.refuse = {'$mine'};
    expect(await cache.clearAuthorized(), 3);
    expect(await kept(), ['$mine']);
    expect(await returned(mine), isFalse);
    for (final url in more) {
      expect(await returned(url), isFalse);
    }
    expect(await returned(other), isTrue);
    expect([for (final e in await cache.entries()) e.key], ['$other']);
    expect(await cache.peek(mine), isNull);
    expect(incompleteClears(), hasLength(1));
    expect(incompleteClears().single.message, contains('1 stored'));
    expect(incompleteClears().single.cause, isA<StateError>());
    expect(errors, hasLength(1));
    // The next user's request goes to the network, and stores its
    // response in place of the one left: that one is returned again.
    final own = await cache.get(mine, headers: {'authorization': 'Bearer B'});
    expect(own.body, 'of Bearer B');
    expect(requests, 1);
    final again = await cache.get(mine, headers: {'authorization': 'Bearer B'});
    expect(again.body, 'of Bearer B');
    expect(requests, 1);
  });

  test('clearAuthorizedKeys returns every key, also of a response that '
      'the store cannot remove', () async {
    store.refuse = {'$mine'};
    expect(
      await cache.clearAuthorizedKeys(),
      unorderedEquals(['$mine', for (final url in more) '$url']),
    );
    expect(await kept(), ['$mine']);
  });

  test(
    'a flush removes it once the store can, and tells nothing then',
    () async {
      store.refuse = {'$mine'};
      await cache.clearAuthorized();
      errors.clear();
      // Still refused: told again, once.
      await cache.flush();
      expect(await kept(), ['$mine']);
      expect(incompleteClears(), hasLength(1));
      errors.clear();
      store.refuse = {};
      await cache.flush();
      expect(await kept(), isEmpty);
      expect(errors, isEmpty);
      expect(await returned(mine), isFalse);
    },
  );

  test('the next sign-out removes it once the store can', () async {
    store.refuse = {'$mine'};
    await cache.clearAuthorized();
    store.refuse = {};
    errors.clear();
    expect(await cache.clearAuthorized(), 1);
    expect(await kept(), isEmpty);
    expect(errors, isEmpty);
  });

  test('a store that no longer lists a response whose removal failed: '
      'the next sign-out removes it all the same, and does not count it '
      'again', () async {
    store.refuse = {'$mine'};
    store.forgetRefused = true;
    expect(await cache.clearAuthorized(), 3);
    expect(await kept(), ['$mine']);
    store.refuse = {};
    errors.clear();
    final removals = store.removals;
    expect(await cache.clearAuthorizedKeys(), isEmpty);
    expect(await kept(), isEmpty);
    expect(store.removals, removals + 1);
    expect(errors, isEmpty);
    // Nothing is left to try again.
    await cache.flush();
    expect(store.removals, removals + 1);
  });

  test('when the store also fails before the removal, onError gets one '
      'error for the call, that tells both', () async {
    store.refuse = {'$mine'};
    store.failBeforeClear = true;
    expect(await cache.clearAuthorized(), 3);
    expect(incompleteClears(), hasLength(1));
    expect(errors, hasLength(1));
    final error = incompleteClears().single;
    expect(error.message, contains('failed before a removal'));
    expect(error.message, contains('1 stored'));
    expect(error.cause, isA<UnsupportedError>());
    expect(await returned(mine), isFalse);
    // Alone, when nothing is left.
    store.refuse = {};
    errors.clear();
    expect(await cache.clearAuthorized(), 1);
    expect(incompleteClears(), hasLength(1));
    expect(errors, hasLength(1));
    expect(
      incompleteClears().single.message,
      isNot(contains('could not be removed')),
    );
  });

  test('a store that no longer lists the responses whose removal failed, '
      'and that cannot list them at the next sign-out: they are still '
      'tried by their ids, and not returned', () async {
    store.refuse = {'$mine'};
    store.forgetRefused = true;
    await cache.clearAuthorized();
    store.failListing = true;
    await cache.clearAuthorized();
    store.failListing = false;
    errors.clear();
    await cache.flush();
    // Still refused: told, and not returned.
    expect(incompleteClears(), hasLength(1));
    expect(await returned(mine), isFalse);
    store.refuse = {};
    errors.clear();
    await cache.flush();
    expect(await kept(), isEmpty);
    expect(errors, isEmpty);
  });

  test('removeWhere and remove leave out, and do not tell again, a '
      'response that a sign-out could not remove', () async {
    store.refuse = {'$mine'};
    final keys = await cache.clearAuthorizedKeys();
    errors.clear();
    final seen = <String>[];
    expect(
      await cache.removeWhere((entry) {
        seen.add(entry.key);
        return keys.contains(entry.key);
      }),
      0,
    );
    expect(seen, ['$other']);
    expect(await cache.remove(mine), 0);
    expect(errors, isEmpty);
    expect(await kept(), ['$mine']);
  });

  test('a HEAD response for its URL does not touch it', () async {
    store.refuse = {'$mine'};
    await cache.clearAuthorized();
    errors.clear();
    final head = await cache.send(
      http.Request('HEAD', mine)..headers['authorization'] = 'Bearer B',
    );
    await head.stream.drain<void>();
    // Its ETag differs: without the filter, the cache would try to remove
    // the entry, and the store would refuse.
    expect(errors, isEmpty);
    expect(await kept(), ['$mine']);
    expect(await returned(mine), isFalse);
  });

  test('entryOf does not give it for a response that the app still '
      'holds', () async {
    final response = await cache.send(
      http.Request('GET', mine)..headers['authorization'] = 'Bearer A',
    );
    await response.stream.drain<void>();
    expect(await cache.entryOf(response), isNotNull);
    store.refuse = {'$mine'};
    await cache.clearAuthorized();
    expect(await cache.entryOf(response), isNull);
  });

  test('put for its URL takes its place, and is returned', () async {
    store.refuse = {'$mine'};
    await cache.clearAuthorized();
    final changes = <CacheChange>[];
    final listening = cache.updates.listen(changes.add);
    addTearDown(listening.cancel);
    await cache.put(
      mine,
      utf8.encode('put'),
      freshFor: const Duration(minutes: 10),
    );
    await Future<void>.delayed(Duration.zero);
    // Stored, not updated: the response before it was not returned.
    expect(changes.map((c) => c.type), [CacheChangeType.stored]);
    final response = await cache.get(mine, policy: CachePolicy.cacheOnly);
    expect(response.body, 'put');
    store.refuse = {};
    errors.clear();
    await cache.flush();
    expect(errors, isEmpty);
    expect((await cache.get(mine, policy: CachePolicy.cacheOnly)).body, 'put');
  });

  test('a response of the next user stored for the same request takes its '
      'place: stored, not updated', () async {
    store.refuse = {'$mine'};
    await cache.clearAuthorized();
    final changes = <CacheChange>[];
    final listening = cache.updates.listen(changes.add);
    addTearDown(listening.cancel);
    await cache.get(mine, headers: {'authorization': 'Bearer B'});
    await cache.flush();
    await Future<void>.delayed(Duration.zero);
    expect(changes.where((c) => c.key == '$mine').map((c) => c.type), [
      CacheChangeType.stored,
    ]);
  });

  test('1,000 that cannot be removed are still each known: the others are '
      'returned', () async {
    final many = [
      for (var i = 0; i < 996; i++) Uri.parse('https://example.com/many/$i'),
    ];
    for (final url in many) {
      await cache.get(url, headers: {'authorization': 'Bearer A'});
    }
    await cache.flush();
    // With the 4 of setUp: 1,000.
    store.refuse = {
      for (final url in [mine, ...more, ...many]) '$url',
    };
    expect(await cache.clearAuthorized(), 0);
    expect(incompleteClears().single.message, contains('1000 stored'));
    expect(
      incompleteClears().single.message,
      contains('they are not returned while the app runs'),
    );
    // Stored after the sign-out: returned.
    await cache.get(other, headers: {'authorization': 'Bearer B'});
    await cache.flush();
    final again = await cache.get(
      other,
      headers: {'authorization': 'Bearer B'},
      policy: CachePolicy.cacheOnly,
    );
    expect(again.statusCode, 200);
  });

  test('more than 1,000 that a store no longer lists once their removal '
      'failed: none of an authorized request is returned until a clear '
      'works', () async {
    final many = [
      for (var i = 0; i < 1001; i++) Uri.parse('https://example.com/many/$i'),
    ];
    for (final url in many) {
      await cache.get(url, headers: {'authorization': 'Bearer A'});
    }
    await cache.flush();
    store.refuse = {for (final url in many) '$url'};
    store.forgetRefused = true;
    await cache.clearAuthorized();
    store.refuse = {};
    errors.clear();
    await cache.flush();
    // The 1,000 known are removed; the one not known stays in the store.
    expect(await kept(), hasLength(1));
    expect(errors, isEmpty);
    for (final url in many) {
      expect(await returned(url), isFalse);
    }
    await cache.get(mine, headers: {'authorization': 'Bearer B'});
    expect(await returned(mine), isFalse);
    expect(await returned(other), isTrue);
    await cache.clear();
    await cache.get(mine, headers: {'authorization': 'Bearer B'});
    expect(await returned(mine), isTrue);
  });

  for (final keeps in [true, false]) {
    test(
      keeps
          ? 'a part that the next user keeps for the same URL takes the '
                'place of the one that could not be removed'
          : 'no part of the next '
                'user takes the place of the one that could not be removed, which is '
                'removed later, when the cache keeps none',
      () async {
        if (keeps) continueDownloads();
        store.partials['$mine'] = _part(
          '$mine',
          authorized: true,
          at: DateTime.now().toUtc(),
        );
        store.refusePartials = true;
        await cache.clearAuthorized();
        final source = dropping = StreamController<List<int>>();
        final reading = cache.get(
          mine,
          headers: {'authorization': 'Bearer B'},
          policy: CachePolicy.reload,
        );
        source
          ..add(List.filled(10, 1))
          ..addError(const FormatException('cut'));
        unawaited(source.close());
        await expectLater(reading, throwsA(anything));
        await cache.flush();
        expect(store.kept, keeps ? ['$mine'] : isEmpty);
        final attempts = store.partialRemovals;
        errors.clear();
        if (!keeps) store.refusePartials = false;
        await cache.flush();
        // Not removed: the next user's part.
        expect(store.partialRemovals, keeps ? attempts : attempts + 1);
        expect(store.partials.keys, keeps ? ['$mine'] : isEmpty);
        expect(errors, isEmpty);
      },
    );
  }

  test('after more than 1,000, close tells that some may still be there, '
      'also when all that the cache knows are removed', () async {
    final many = [
      for (var i = 0; i < 1001; i++) Uri.parse('https://example.com/many/$i'),
    ];
    for (final url in many) {
      await cache.get(url, headers: {'authorization': 'Bearer A'});
    }
    await cache.flush();
    store.refuse = {for (final url in many) '$url'};
    store.forgetRefused = true;
    await cache.clearAuthorized();
    store.refuse = {};
    await cache.flush();
    errors.clear();
    await cache.close();
    expect(await kept(), hasLength(1));
    expect(
      incompleteClears().single.message,
      allOf(contains('More than 1,000'), contains('before the cache closed')),
    );
  });

  test('over the limit, those that the store no longer lists are kept '
      'first: they can only be tried again by their ids', () async {
    final many = [
      for (var i = 0; i < 1001; i++) Uri.parse('https://example.com/many/$i'),
    ];
    for (final url in many) {
      await cache.get(url, headers: {'authorization': 'Bearer A'});
    }
    await cache.flush();
    store.refuse = {for (final url in many) '$url'};
    store.forgetRefused = true;
    await cache.clearAuthorized();
    // The store lists none of them now. The next user's, refused too:
    final next = [
      for (var i = 0; i < 5; i++) Uri.parse('https://example.com/next/$i'),
    ];
    for (final url in next) {
      await cache.get(url, headers: {'authorization': 'Bearer B'});
    }
    store.refuse.addAll([for (final url in next) '$url']);
    await cache.flush();
    expect(cache.debugLeftovers, 1000);
    store.refuse = {};
    await cache.flush();
    // The 1,000 of the first user that the cache knew are removed: the
    // one that it never knew is left, with those of the next user.
    final left = await kept();
    expect(left.where((key) => key.contains('/many/')), hasLength(1));
    expect(left.where((key) => key.contains('/next/')), hasLength(5));
  });

  test('responses and parts together: 1,000 are known at most', () async {
    final many = [
      for (var i = 0; i < 596; i++) Uri.parse('https://example.com/many/$i'),
    ];
    for (final url in many) {
      await cache.get(url, headers: {'authorization': 'Bearer A'});
    }
    await cache.flush();
    for (var i = 0; i < 600; i++) {
      final key = 'https://example.com/part/$i';
      store.partials[key] = _part(
        key,
        authorized: true,
        at: DateTime.now().toUtc(),
      );
    }
    store
      ..refuseAll = true
      ..refusePartials = true;
    expect(await cache.clearAuthorized(), 0);
    expect(incompleteClears().single.message, contains('1200 stored'));
    expect(cache.debugLeftovers, 1000);
  });

  test('remove for its URL leaves the part that could not be removed to '
      'the next flush', () async {
    store.partials['$mine'] = _part(
      '$mine',
      authorized: true,
      at: DateTime.now().toUtc(),
    );
    store.refusePartials = true;
    await cache.clearAuthorized();
    final attempts = store.partialRemovals;
    errors.clear();
    await cache.remove(mine);
    expect(store.partialRemovals, attempts);
    expect(errors, isEmpty);
  });

  test('a stored POST response that could not be removed: a 404 for the '
      'same POST does not try it again', () async {
    const post = CachePost(freshFor: Duration(minutes: 10));
    final query = Uri.parse('https://example.com/query');
    await cache.post(
      query,
      headers: {'authorization': 'Bearer A'},
      body: 'q',
      cachePost: post,
    );
    await cache.flush();
    store.refuseAll = true;
    await cache.clearAuthorized();
    final removals = store.removeCalls;
    errors.clear();
    answer = 404;
    final response = await cache.post(
      query,
      headers: {'authorization': 'Bearer B'},
      body: 'q',
      cachePost: post,
    );
    expect(response.statusCode, 404);
    expect(store.removeCalls, removals);
    expect(errors, isEmpty);
  });

  test('a response of the next user that would replace it under another '
      'id (the Vary of the server changed) is stored, and does not try it '
      'again', () async {
    final varied = Uri.parse('https://example.com/varied');
    vary = 'accept-language';
    await cache.get(
      varied,
      headers: {'authorization': 'Bearer A', 'accept-language': 'en'},
    );
    await cache.flush();
    store.refuse = {'$varied'};
    await cache.clearAuthorized();
    vary = null;
    errors.clear();
    final changes = <CacheChange>[];
    final listening = cache.updates.listen(changes.add);
    addTearDown(listening.cancel);
    final response = await cache.get(
      varied,
      headers: {'authorization': 'Bearer B', 'accept-language': 'en'},
    );
    expect(response.body, 'of Bearer B');
    await cache.flush();
    await Future<void>.delayed(Duration.zero);
    expect(
      errors.where(
        (e) => e is! NetCacheStoreException || e.incompleteClear == null,
      ),
      isEmpty,
    );
    expect(changes.map((c) => c.type), contains(CacheChangeType.stored));
  });

  test('a close that did not wait longer asks the store nothing more, '
      'and tells nothing more, when that removal goes on', () {
    fakeAsync((async) {
      final errors = <Object>[];
      final s = _Refusing();
      final c = NetCache(
        store: s,
        memoryMaxBytes: 0,
        client: MockClient(
          (request) async => http.Response(
            'of ${request.headers['authorization']}',
            200,
            headers: {'cache-control': 'max-age=600'},
          ),
        ),
        logLevel: LogLevel.none,
        onError: (error, _) => errors.add(error),
      );
      for (final url in [mine, ...more]) {
        c.get(url, headers: {'authorization': 'Bearer A'});
        async.flushMicrotasks();
      }
      c.flush();
      async.flushMicrotasks();
      s.refuseAll = true;
      c.clearAuthorized();
      async.flushMicrotasks();
      errors.clear();
      // The first removal fails at once, the second one does not end.
      final hang = Completer<void>();
      s
        ..hang = hang
        ..hangFrom = s.removeCalls + 1;
      var closed = false;
      c.close().then((_) => closed = true);
      async.elapse(const Duration(seconds: 6));
      expect(closed, isTrue);
      expect(errors, hasLength(1));
      final calls = s.removeCalls;
      hang.complete();
      async.elapse(const Duration(seconds: 1));
      expect(s.removeCalls, calls);
      expect(errors, hasLength(1));
    });
  });

  test('a close that did not wait longer for the removal of a part does '
      'not ask the store to list afterwards', () {
    fakeAsync((async) {
      final errors = <Object>[];
      final s = _Refusing();
      final c = NetCache(
        store: s,
        memoryMaxBytes: 0,
        client: MockClient(
          (request) async => http.Response(
            'of ${request.headers['authorization']}',
            200,
            headers: {'cache-control': 'max-age=600'},
          ),
        ),
        logLevel: LogLevel.none,
        onError: (error, _) => errors.add(error),
      );
      // No stored response is known one by one: the removal at close
      // lists.
      s.failListing = true;
      c.clearAuthorized();
      async.flushMicrotasks();
      s
        ..failListing = false
        ..partials['$mine'] = _part(
          '$mine',
          authorized: true,
          at: DateTime.utc(2026),
        );
      final hang = s.hangPartials = Completer<void>();
      errors.clear();
      var closed = false;
      c.close().then((_) => closed = true);
      async.elapse(const Duration(seconds: 6));
      expect(closed, isTrue);
      expect(errors, hasLength(1));
      final listings = s.listings;
      hang.complete();
      async.elapse(const Duration(seconds: 1));
      expect(s.listings, listings);
      expect(errors, hasLength(1));
    });
  });

  test('a close whose removal of them does not end returns after its 5 '
      'seconds, and tells that they are still there', () {
    fakeAsync((async) {
      final errors = <Object>[];
      final s = _Refusing();
      final c = NetCache(
        store: s,
        memoryMaxBytes: 0,
        client: MockClient(
          (request) async => http.Response(
            'of ${request.headers['authorization']}',
            200,
            headers: {'cache-control': 'max-age=600'},
          ),
        ),
        logLevel: LogLevel.none,
        onError: (error, _) => errors.add(error),
      );
      c.get(mine, headers: {'authorization': 'Bearer A'});
      async.flushMicrotasks();
      c.flush();
      async.flushMicrotasks();
      s.refuse = {'$mine'};
      c.clearAuthorized();
      async.flushMicrotasks();
      errors.clear();
      s.hangRemovals = true;
      var closed = false;
      c.close().then((_) => closed = true);
      async.elapse(const Duration(seconds: 4));
      expect(closed, isFalse);
      async.elapse(const Duration(seconds: 2));
      expect(closed, isTrue);
      expect(
        errors
            .whereType<NetCacheStoreException>()
            .where((e) => e.incompleteClear == CacheClearScope.authorized)
            .single
            .message,
        contains('close did not wait longer than 5 s'),
      );
    });
  });

  test('a clear that works leaves nothing to remove again', () async {
    store.refuse = {'$mine'};
    await cache.clearAuthorized();
    await cache.clear();
    expect(await store.entries(), isEmpty);
    errors.clear();
    await cache.flush();
    expect(errors, isEmpty);
    // Not tried again after the clear.
    expect(store.removals, 3);
  });

  test('close removes it once more; when the store still cannot, onError '
      'gets one error that says so', () async {
    store.refuse = {'$mine'};
    await cache.clearAuthorized();
    errors.clear();
    await cache.close();
    expect(await kept(), ['$mine']);
    expect(incompleteClears(), hasLength(1));
    expect(incompleteClears().single.message, contains('before the cache'));
  });

  test('close removes it when the store can then', () async {
    store.refuse = {'$mine'};
    await cache.clearAuthorized();
    store.refuse = {};
    errors.clear();
    await cache.close();
    expect(await kept(), isEmpty);
    expect(errors, isEmpty);
  });

  test('when the responses cannot be listed, no stored response of an '
      'authorized request is returned until a removal of all of them '
      'works; the others still are', () async {
    store.failListing = true;
    expect(await cache.clearAuthorized(), 0);
    expect(await kept(), hasLength(4));
    expect(incompleteClears(), hasLength(1));
    expect(incompleteClears().single.message, contains('listed'));
    for (final url in [mine, ...more]) {
      expect(await returned(url), isFalse);
    }
    expect(await returned(other), isTrue);
    // One that the next user stores meanwhile is not returned either.
    await cache.get(mine, headers: {'authorization': 'Bearer B'});
    expect(await returned(mine), isFalse);
    store.failListing = false;
    errors.clear();
    await cache.flush();
    expect(await kept(), isEmpty);
    expect(errors, isEmpty);
    await cache.get(mine, headers: {'authorization': 'Bearer B'});
    expect(await returned(mine), isTrue);
  });

  test(
    'more than 1,000 responses that cannot be removed: none of an '
    'authorized request is returned until a removal of all of them works',
    () async {
      final many = [
        for (var i = 0; i < 1001; i++) Uri.parse('https://example.com/many/$i'),
      ];
      for (final url in many) {
        await cache.get(url, headers: {'authorization': 'Bearer A'});
      }
      await cache.flush();
      store.refuse = {for (final url in many) '$url'};
      expect(await cache.clearAuthorized(), 4);
      expect(incompleteClears(), hasLength(1));
      expect(incompleteClears().single.message, contains('1001 stored'));
      expect(
        incompleteClears().single.message,
        contains('no stored response of an authorized request'),
      );
      // Stored after the sign-out: not returned either.
      await cache.get(mine, headers: {'authorization': 'Bearer B'});
      expect(await returned(mine), isFalse);
      expect(await returned(many.first), isFalse);
      expect(await returned(other), isTrue);
      store.refuse = {};
      errors.clear();
      await cache.flush();
      expect(await kept(), isEmpty);
      expect(errors, isEmpty);
    },
  );

  test('the part of an interrupted download that the store cannot remove '
      'is not continued, and is removed again at the next flush', () async {
    store.partials['$mine'] = _part(
      '$mine',
      authorized: true,
      at: DateTime.now().toUtc(),
    );
    store.refusePartials = true;
    await cache.clearAuthorized();
    expect(store.partials.keys, ['$mine']);
    expect(incompleteClears(), hasLength(1));
    // Not continued: downloaded from the start.
    final response = await cache.get(
      mine,
      headers: {'authorization': 'Bearer B'},
    );
    expect(response.body, 'of Bearer B');
    expect(ranges, isEmpty);
    expect(store.continued, isEmpty);
    store.refusePartials = false;
    errors.clear();
    await cache.flush();
    expect(store.partials, isEmpty);
    expect(errors, isEmpty);
  });
}

CacheEntry _part(
  String key, {
  required bool authorized,
  required DateTime at,
}) => CacheEntry(
  id: key,
  key: key,
  url: Uri.parse(key),
  statusCode: 200,
  headers: const {'etag': '"1"', 'content-length': '100'},
  requestTime: at,
  responseTime: at,
  storedAt: at,
  lastAccessedAt: at,
  size: 10,
  authorized: authorized,
);

/// A store in memory that refuses to remove some entries, or to list them.
final class _Refusing extends CacheStore {
  final _inner = MemoryStore(maxBytes: 1 << 24);

  /// The keys of the entries whose removal fails.
  var refuse = <String>{};

  /// Whether listing the entries to remove fails.
  var failListing = false;

  /// Whether [beforeClear] fails.
  var failBeforeClear = false;

  /// Whether an entry whose removal fails is no longer listed (it is
  /// still kept).
  var forgetRefused = false;

  /// The ids of the entries that are no longer listed.
  final _forgotten = <String>{};

  /// Whether removals never end.
  var hangRemovals = false;

  /// Whether the removal of every entry fails.
  var refuseAll = false;

  /// How many removals were asked.
  var removeCalls = 0;

  /// When set, the removals from the call number [hangFrom] on (counted
  /// from 0) wait for it.
  Completer<void>? hang;
  var hangFrom = 0;

  /// When set, the removals of parts wait for it.
  Completer<void>? hangPartials;

  /// How many times the entries to remove were listed.
  var listings = 0;

  /// How many removals of a part of a download were asked.
  var partialRemovals = 0;

  /// The keys of the parts that were kept, in order.
  final kept = <String>[];

  /// Whether removing a part of an interrupted download fails.
  var refusePartials = false;

  /// How many removals worked.
  var removals = 0;

  /// The parts of interrupted downloads that it keeps, by key.
  final partials = <String, CacheEntry>{};

  /// The keys of the parts that a download continued from.
  final continued = <String>[];

  @override
  int get maxBytes => _inner.maxBytes;

  @override
  int? get maxEntries => null;

  @override
  Duration? get maxUnusedAge => null;

  @override
  Future<void> flush() async {}

  // What it keeps stays readable after the cache closed it.
  @override
  Future<void> close() async {}

  @override
  Future<List<CacheEntry>> variants(String key) => _inner.variants(key);

  @override
  Future<CacheEntry?> get(String id) => _inner.get(id);

  @override
  Future<List<CacheEntry>> entries() => _inner.entries();

  @override
  Future<List<String>> findIds(bool Function(EntrySummary entry) test) async {
    listings++;
    if (failListing) throw StateError('listing refused');
    return [
      for (final id in await _inner.findIds(test))
        if (!_forgotten.contains(id)) id,
    ];
  }

  @override
  Future<StoredResponse?> openRead(CacheEntry entry) => _inner.openRead(entry);

  @override
  Future<CacheWriter> openWrite(CacheEntry entry) => _inner.openWrite(entry);

  @override
  Future<void> update(CacheEntry entry) => _inner.update(entry);

  @override
  Future<void> touch(String id, DateTime time) => _inner.touch(id, time);

  @override
  Future<void> remove(String id) async {
    final call = removeCalls++;
    if (hangRemovals) await Completer<void>().future;
    if (hang case final hang? when call >= hangFrom) await hang.future;
    final entry = await _inner.get(id);
    if (entry != null && (refuseAll || refuse.contains(entry.key))) {
      if (forgetRefused) _forgotten.add(id);
      throw StateError('removal refused');
    }
    _forgotten.remove(id);
    await _inner.remove(id);
    removals++;
  }

  @override
  Future<void> clear() => _inner.clear();

  @override
  Future<void> beforeClear(CacheClearScope scope) async {
    if (failBeforeClear) throw UnsupportedError('refused before the removal');
  }

  @override
  bool get keepsPartialBodies => true;

  @override
  Future<CacheEntry?> partialBody(String key) async => partials[key];

  @override
  Future<List<CacheEntry>> partialBodies() async => partials.values.toList();

  @override
  Future<Stream<List<int>>?> openReadPartial(CacheEntry partial) async {
    continued.add(partial.key);
    return Stream.value(List.filled(partial.size, 0));
  }

  @override
  Future<bool> keepPartial(CacheWriter writer, CacheEntry partial) async {
    await writer.abort();
    partials[partial.key] = partial;
    kept.add(partial.key);
    return true;
  }

  @override
  Future<void> removePartial(String key) async {
    partialRemovals++;
    if (hangPartials case final hang?) await hang.future;
    if (refusePartials) throw StateError('removal refused');
    partials.remove(key);
  }

  @override
  Future<int> totalBytes() => _inner.totalBytes();

  @override
  Future<int> entryCount() => _inner.entryCount();
}
