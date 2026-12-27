// When the cache tells its store that its removals ended
// (CacheStore.clearsDone, which lets a DiskStore delete its mark of them):
// once no clearAuthorized or clear runs, none left anything, and the last
// clear worked.
import 'dart:async';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:net_cache/net_cache.dart';
import 'package:test/test.dart';

void main() {
  late _Marking store;
  late NetCache cache;

  setUp(() async {
    store = _Marking();
    cache = NetCache(
      store: store,
      memoryMaxBytes: 0,
      retry: RetryOptions.none,
      logLevel: LogLevel.none,
      onError: (_, _) {},
      client: MockClient(
        (request) async => http.Response(
          'body',
          200,
          headers: {'cache-control': 'max-age=600'},
          request: request,
        ),
      ),
    );
    addTearDown(cache.close);
    await cache.get(
      Uri.parse('https://example.com/a'),
      headers: {'authorization': 'Bearer a'},
    );
    await cache.flush();
    store.events.clear();
  });

  test('a clearAuthorized that works tells it after the removal', () async {
    await cache.clearAuthorized();
    expect(store.events, ['beforeClear authorized', 'clearsDone']);
  });

  test('two sign-outs that overlap: told once both have ended', () async {
    final hold = store.holdBeforeClear = Completer<void>();
    final first = cache.clearAuthorized();
    await pumpEventQueue();
    store.holdBeforeClear = null;
    final second = cache.clearAuthorized();
    await pumpEventQueue();
    expect(store.events, ['beforeClear authorized']);
    hold.complete();
    await first;
    // The second removal ran in its turn after the first.
    await second;
    expect(store.events, [
      'beforeClear authorized',
      'beforeClear authorized',
      'clearsDone',
    ]);
  });

  test('a flush while a sign-out runs does not tell it', () async {
    final hold = store.holdBeforeClear = Completer<void>();
    final signingOut = cache.clearAuthorized();
    await pumpEventQueue();
    await cache.flush();
    expect(store.events, ['beforeClear authorized']);
    hold.complete();
    await signingOut;
    expect(store.events.last, 'clearsDone');
  });

  test('a sign-out that left a response: not told until a flush removed '
      'it', () async {
    store.refuseRemovals = true;
    await cache.clearAuthorized();
    expect(store.events, ['beforeClear authorized']);
    await cache.flush();
    expect(store.events, ['beforeClear authorized']);
    store.refuseRemovals = false;
    await cache.flush();
    expect(store.events, ['beforeClear authorized', 'clearsDone']);
  });

  test('a clear that fails is not told at the call; a flush tells it (a '
      'DiskStore keeps its mark until it emptied its entries)', () async {
    store.refuseClear = true;
    await expectLater(cache.clear(), throwsA(anything));
    expect(store.events, ['beforeClear all']);
    await cache.flush();
    expect(store.events, ['beforeClear all', 'clearsDone']);
  });

  test('a close after a sign-out that the app did not wait for tells it '
      'before the store closes', () async {
    unawaited(cache.clearAuthorized());
    await cache.close();
    // Once at the end of the sign-out, if it ended before the store
    // closed, and once before the store closes: the store makes nothing
    // of the second.
    expect(store.events.first, 'beforeClear authorized');
    expect(store.events.skip(1).toSet(), {'clearsDone', 'close'});
    expect(store.events.last, 'close');
    expect(store.events[store.events.length - 2], 'clearsDone');
  });

  test('a sign-out whose write ends after the cache closed the store asks '
      'that store nothing more', () async {
    final hold = store.holdFlush = Completer<void>();
    final signOut = cache.clearAuthorized();
    await cache.close();
    expect(store.events, ['beforeClear authorized', 'clearsDone', 'close']);
    hold.complete();
    await signOut;
    expect(store.events, ['beforeClear authorized', 'clearsDone', 'close']);
  });

  for (final (name, memoryMaxBytes, authorized) in [
    ('the memory layer', 1 << 20, AuthorizedStorage.store),
    (
      'the memory layer that keeps authorized responses',
      1 << 20,
      AuthorizedStorage.memoryOnly,
    ),
    (
      'the part that keeps authorized responses',
      0,
      AuthorizedStorage.memoryOnly,
    ),
  ]) {
    test('behind $name, a sign-out tells the store', () async {
      final behind = _Marking();
      final layered = NetCache(
        store: behind,
        memoryMaxBytes: memoryMaxBytes,
        storeAuthorizedResponses: authorized,
        retry: RetryOptions.none,
        logLevel: LogLevel.none,
        onError: (_, _) {},
        client: MockClient(
          (request) async => http.Response(
            'body',
            200,
            headers: {'cache-control': 'max-age=600'},
            request: request,
          ),
        ),
      );
      addTearDown(layered.close);
      await layered.clearAuthorized();
      await layered.clear();
      expect(behind.events, [
        'beforeClear authorized',
        'clearsDone',
        'beforeClear all',
        'clearsDone',
      ]);
    });
  }

  test(
    'a close after a sign-out that left a response does not tell it',
    () async {
      store.refuseRemovals = true;
      await cache.clearAuthorized();
      await cache.close();
      expect(store.events, ['beforeClear authorized', 'close']);
    },
  );
}

/// A store in memory that records the marks the cache asks of it.
final class _Marking extends CacheStore {
  final _inner = MemoryStore(maxBytes: 1 << 24);

  /// `beforeClear <scope>`, `clearsDone` and `close`, in order.
  final events = <String>[];

  /// When set, [beforeClear] waits for it.
  Completer<void>? holdBeforeClear;

  /// When set, [flush] waits for it.
  Completer<void>? holdFlush;

  /// Whether the removals of entries fail.
  var refuseRemovals = false;

  /// Whether [clear] fails.
  var refuseClear = false;

  @override
  Future<void> clearsDone() async => events.add('clearsDone');

  @override
  Future<void> beforeClear(CacheClearScope scope) async {
    events.add('beforeClear ${scope.name}');
    await holdBeforeClear?.future;
  }

  @override
  int get maxBytes => _inner.maxBytes;

  @override
  int? get maxEntries => null;

  @override
  Duration? get maxUnusedAge => null;

  @override
  Future<void> flush() async => holdFlush?.future;

  @override
  Future<void> close() async => events.add('close');

  @override
  Future<List<CacheEntry>> variants(String key) => _inner.variants(key);

  @override
  Future<CacheEntry?> get(String id) => _inner.get(id);

  @override
  Future<List<CacheEntry>> entries() => _inner.entries();

  @override
  Future<List<String>> findIds(bool Function(EntrySummary entry) test) =>
      _inner.findIds(test);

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
    if (refuseRemovals) throw StateError('removal refused');
    await _inner.remove(id);
  }

  @override
  Future<void> clear() async {
    if (refuseClear) throw StateError('clear refused');
    await _inner.clear();
  }

  @override
  Future<int> totalBytes() => _inner.totalBytes();
}
