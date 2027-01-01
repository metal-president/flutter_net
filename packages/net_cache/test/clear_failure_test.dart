// What `NetCache.clear` does when its store cannot be emptied: the
// responses of authorized requests are removed all the same, so that a
// clear that an app calls when the user signs out leaves none of them for
// the next user.
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:net_cache/net_cache.dart';
import 'package:test/test.dart';

void main() {
  group('a clear that the store fails:', () {
    final mine = Uri.parse('https://example.com/mine');
    final other = Uri.parse('https://example.com/other');
    late _FailingClear failing;
    late NetCache cache;
    late List<Object> errors;
    late List<NetLogRecord> logs;
    late List<CacheChange> changes;

    setUp(() async {
      failing = _FailingClear();
      errors = [];
      logs = [];
      changes = [];
      cache = NetCache(
        store: failing,
        memoryMaxBytes: 0,
        client: MockClient(
          (request) async => http.Response(
            'of ${request.headers['authorization']}',
            200,
            headers: {'cache-control': 'max-age=600'},
          ),
        ),
        logLevel: LogLevel.warning,
        onLog: logs.add,
        onError: (error, _) => errors.add(error),
      );
      await cache.get(mine, headers: {'authorization': 'Bearer A'});
      await cache.get(other);
      await cache.flush();
      final listening = cache.updates.listen(changes.add);
      addTearDown(listening.cancel);
    });

    tearDown(() => cache.close());

    /// Whether the cache alone answers a request of user B for [url].
    Future<bool> stored(Uri url) async {
      final response = await cache.get(
        url,
        headers: {'authorization': 'Bearer B'},
        policy: CachePolicy.cacheOnly,
      );
      return response.statusCode == 200;
    }

    test('the responses of authorized requests are removed all the same, '
        'which is told as a sign-out is; the failure goes to the caller, '
        'and to onError as well, once, as an incomplete clear', () async {
      await expectLater(
        cache.clear(),
        throwsA(isA<StateError>().having((e) => e.message, 'message', 'full')),
      );
      expect(await stored(mine), isFalse);
      // The store kept the rest.
      expect(await stored(other), isTrue);
      expect(changes.map((c) => (c.type, c.scope)), [
        (CacheChangeType.cleared, CacheClearScope.authorized),
      ]);
      expect(errors, [_toldAsIncomplete]);
      // The next user's request goes to the network.
      final own = await cache.get(mine, headers: {'authorization': 'Bearer B'});
      expect(own.body, 'of Bearer B');
    });

    test('when removing them fails too, the failure of the clear goes to '
        'the caller, and the second one to the log', () async {
      failing.failRemovals = {'all'};
      await expectLater(
        cache.clear(),
        throwsA(isA<StateError>().having((e) => e.message, 'message', 'full')),
      );
      expect(errors, [_toldAsIncomplete]);
      expect(
        logs.where(
          (log) =>
              log.level == LogLevel.warning &&
              log.message.contains('authorized') &&
              '${log.error}'.contains('removal refused'),
        ),
        hasLength(1),
      );
      // Told as clearAuthorized tells it, whatever it could remove.
      expect(changes.map((c) => (c.type, c.scope)), [
        (CacheChangeType.cleared, CacheClearScope.authorized),
      ]);
    });

    test('when the write after the removal fails, the caller still gets '
        'the failure of the clear, and the log that of the write', () async {
      failing.failFlush = true;
      await expectLater(
        cache.clear(),
        throwsA(isA<StateError>().having((e) => e.message, 'message', 'full')),
      );
      expect(await stored(mine), isFalse);
      expect(errors, [_toldAsIncomplete]);
      expect(
        logs.where(
          (log) =>
              log.level == LogLevel.warning &&
              log.message.contains('authorized') &&
              '${log.error}'.contains('write refused'),
        ),
        hasLength(1),
      );
      failing.failFlush = false;
    });

    test('one response that cannot be removed does not keep the others: '
        'each is tried, the one left is not returned, and the log has the '
        'failures once', () async {
      final more = [
        for (var i = 0; i < 3; i++) Uri.parse('https://example.com/more$i'),
      ];
      for (final url in more) {
        await cache.get(url, headers: {'authorization': 'Bearer A'});
      }
      await cache.flush();
      changes.clear();
      // The first removal that is asked for fails.
      failing.failRemovals = {'first'};
      await expectLater(cache.clear(), throwsA(isA<StateError>()));
      expect(failing.removals, 4);
      // The store keeps one; the cache does not return it.
      expect(
        (await failing.entries()).where((entry) => entry.authorized),
        hasLength(1),
      );
      final left = [
        for (final url in [mine, ...more])
          if (await stored(url)) url,
      ];
      expect(left, isEmpty);
      expect(changes.map((c) => (c.type, c.scope)), [
        (CacheChangeType.cleared, CacheClearScope.authorized),
      ]);
      expect(errors, [_toldAsIncomplete]);
      expect(
        logs.where(
          (log) =>
              log.level == LogLevel.warning &&
              log.message.contains('authorized'),
        ),
        hasLength(1),
      );
    });

    test('the part of an interrupted download of an authorized request is '
        'removed as well, and that of another request stays', () async {
      CacheEntry part(String key, {required bool authorized}) => CacheEntry(
        id: key,
        key: key,
        url: Uri.parse(key),
        statusCode: 200,
        headers: const {'etag': '"1"'},
        requestTime: DateTime.utc(2026),
        responseTime: DateTime.utc(2026),
        storedAt: DateTime.utc(2026),
        lastAccessedAt: DateTime.utc(2026),
        size: 10,
        authorized: authorized,
      );
      failing.partials['$mine'] = part('$mine', authorized: true);
      failing.partials['$other'] = part('$other', authorized: false);
      await expectLater(cache.clear(), throwsA(isA<StateError>()));
      expect(failing.partials.keys, ['$other']);
    });

    test('a close that follows at once does not come before that removal: '
        'the responses of authorized requests are removed, and the removal '
        'is written, before the store closes', () async {
      failing.calls.clear();
      final clearing = cache.clear();
      final closing = cache.close();
      await expectLater(
        clearing,
        throwsA(isA<StateError>().having((e) => e.message, 'message', 'full')),
      );
      await closing;
      expect(failing.calls, ['clear', 'remove', 'flush', 'close']);
      await pumpEventQueue();
      expect(changes.map((c) => (c.type, c.scope)), [
        (CacheChangeType.cleared, CacheClearScope.authorized),
      ]);
      expect(errors, [_toldAsIncomplete]);
      // Only that report is logged: the removal and its write worked.
      expect(logs.map((log) => log.error), [_toldAsIncomplete]);
    });

    test('in a shared cache, which stores no response of an authorized '
        'request, nothing more is asked of the store, and the change is '
        'told', () async {
      final store = _FailingClear();
      final shared = NetCache(
        store: store,
        shared: true,
        memoryMaxBytes: 0,
        client: MockClient(
          (request) async => http.Response(
            'x',
            200,
            headers: {'cache-control': 'max-age=600'},
          ),
        ),
        logLevel: LogLevel.warning,
        onLog: logs.add,
        onError: (error, _) => errors.add(error),
      );
      addTearDown(shared.close);
      await shared.get(other);
      await shared.flush();
      final seen = <CacheChange>[];
      final listening = shared.updates.listen(seen.add);
      addTearDown(listening.cancel);
      store.calls.clear();
      await expectLater(
        shared.clear(),
        throwsA(isA<StateError>().having((e) => e.message, 'message', 'full')),
      );
      await pumpEventQueue();
      expect(store.calls, ['clear']);
      expect(seen.map((change) => (change.type, change.scope)), [
        (CacheChangeType.cleared, CacheClearScope.authorized),
      ]);
      expect(errors, [_toldAsIncomplete]);
      expect(logs.map((log) => log.error), [_toldAsIncomplete]);
    });

    test('a store that throws an incomplete clear itself has it go to '
        'onError as it is', () async {
      final thrown = NetCacheStoreException.incompleteClear(
        'left',
        CacheClearScope.all,
      );
      failing.failure = thrown;
      await expectLater(cache.clear(), throwsA(same(thrown)));
      expect(errors, [same(thrown)]);
    });

    test('a clear that succeeds tells of the clear alone', () async {
      failing.failClear = false;
      await cache.clear();
      expect(await stored(mine), isFalse);
      expect(await stored(other), isFalse);
      expect(changes.map((c) => (c.type, c.scope)), [
        (CacheChangeType.cleared, CacheClearScope.all),
      ]);
      expect(errors, isEmpty);
    });
  });
}

/// What onError gets for a clear that the store failed: the failure that
/// the caller gets too, as an incomplete clear of all.
final _toldAsIncomplete = isA<NetCacheStoreException>()
    .having((e) => e.incompleteClear, 'incompleteClear', CacheClearScope.all)
    .having(
      (e) => e.cause,
      'cause',
      isA<StateError>().having((e) => e.message, 'message', 'full'),
    );

/// A store in memory whose clear fails, and clears nothing.
final class _FailingClear extends CacheStore {
  final _inner = MemoryStore(maxBytes: 1 << 20);

  var failClear = true;

  /// What the clear throws.
  Object failure = StateError('full');

  /// Which removals of an entry fail as well: 'all', or the 'first'.
  var failRemovals = <String>{};

  /// Whether a flush fails as well.
  var failFlush = false;

  /// How many removals were asked for.
  var removals = 0;

  /// The calls that change the store, in their order.
  final calls = <String>[];

  @override
  int get maxBytes => _inner.maxBytes;

  @override
  int? get maxEntries => _inner.maxEntries;

  @override
  Duration? get maxUnusedAge => _inner.maxUnusedAge;

  @override
  Future<List<CacheEntry>> variants(String key) => _inner.variants(key);

  @override
  Future<CacheEntry?> get(String id) => _inner.get(id);

  @override
  Future<List<CacheEntry>> entries() => _inner.entries();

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
    calls.add('remove');
    removals++;
    if (failRemovals.contains('all') ||
        (failRemovals.contains('first') && removals == 1)) {
      throw StateError('removal refused');
    }
    await _inner.remove(id);
  }

  @override
  Future<void> clear() async {
    calls.add('clear');
    if (failClear) throw failure;
    await _inner.clear();
  }

  /// The parts of interrupted downloads that it keeps, by key.
  final partials = <String, CacheEntry>{};

  @override
  bool get keepsPartialBodies => true;

  @override
  Future<CacheEntry?> partialBody(String key) async => partials[key];

  @override
  Future<List<CacheEntry>> partialBodies() async => partials.values.toList();

  @override
  Future<void> removePartial(String key) async => partials.remove(key);

  @override
  Future<int> totalBytes() => _inner.totalBytes();

  @override
  Future<void> flush() async {
    calls.add('flush');
    if (failFlush) throw StateError('write refused');
    return _inner.flush();
  }

  @override
  Future<void> close() {
    calls.add('close');
    return _inner.close();
  }
}
