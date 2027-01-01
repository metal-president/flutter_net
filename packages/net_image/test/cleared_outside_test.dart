// A clear of a cache that images load through, which no
// `NetImage.clearAuthorized` or `NetImage.clearAll` made: a sign-out or a
// clear of another tab of the site, which the cache follows (with an
// `IndexedDbStore`, see `CacheStore.clearedElsewhere`), or a
// `clearAuthorized` or `clear` that the app calls on the cache itself.
// Once the cache has removed, what is decoded goes as at a sign-out.
import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:net_cache/net_cache.dart';
import 'package:net_image/net_image.dart';
import 'package:net_image/src/global.dart';
import 'package:net_image/src/registry.dart';
import 'package:net_image/testing.dart';

const _url = 'https://example.com/me.png';
const _open = 'https://example.com/news.png';
const _other = 'https://example.com/other.png';
const _third = 'https://example.com/third.png';

/// A store in memory whose [elsewhere] tells the sign-outs and clears of
/// another store of the same storage, as another tab's would.
final class _Shared extends CacheStore {
  /// With [oneListener], [clearedElsewhere] takes one listener only (that
  /// of the cache).
  _Shared({bool oneListener = false})
    : elsewhere = oneListener
          ? StreamController<CacheClearScope>()
          : StreamController<CacheClearScope>.broadcast();

  final inner = MemoryStore(maxBytes: 1 << 20);

  // Closed by the tear-down of each test.
  // ignore: close_sinks
  final StreamController<CacheClearScope> elsewhere;

  @override
  Stream<CacheClearScope> get clearedElsewhere => elsewhere.stream;

  @override
  int get maxBytes => inner.maxBytes;
  @override
  int? get maxEntries => inner.maxEntries;
  @override
  Duration? get maxUnusedAge => inner.maxUnusedAge;
  @override
  Future<List<CacheEntry>> variants(String key) => inner.variants(key);
  @override
  Future<CacheEntry?> get(String id) => inner.get(id);

  /// When set, the listing of the entries (as a removal for a sign-out
  /// starts) and the removals wait for it.
  Completer<void>? removals;

  @override
  Future<List<CacheEntry>> entries() async {
    await removals?.future;
    return inner.entries();
  }

  @override
  Future<StoredResponse?> openRead(CacheEntry entry) => inner.openRead(entry);
  @override
  Future<CacheWriter> openWrite(CacheEntry entry) => inner.openWrite(entry);
  @override
  Future<void> update(CacheEntry entry) => inner.update(entry);
  @override
  Future<void> touch(String id, DateTime time) => inner.touch(id, time);
  @override
  Future<void> remove(String id) async {
    await removals?.future;
    await inner.remove(id);
  }

  /// Whether [clear] fails.
  var failClears = false;

  /// The number of the call of [clear] that fails (the first is 1).
  int? failClear;

  var _clears = 0;

  @override
  Future<void> clear() async {
    final number = ++_clears;
    await removals?.future;
    if (failClears || number == failClear) {
      throw StateError('The clear failed');
    }
    await inner.clear();
  }

  /// When set, the end of each clear (once the store is emptied) waits for
  /// it.
  Completer<void>? ends;

  @override
  Future<void> clearsDone() async => ends?.future;

  @override
  Future<int> totalBytes() => inner.totalBytes();
  @override
  Future<void> flush() => inner.flush();
  @override
  Future<void> close() => inner.close();
}

/// Lets the fake network, the cache and the real image decoder finish.
Future<void> _load(WidgetTester tester) async {
  for (var i = 0; i < 5; i++) {
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
  }
  await tester.pump();
}

Widget _app(List<Widget> children) => Directionality(
  textDirection: TextDirection.ltr,
  child: MediaQuery(
    data: const MediaQueryData(size: Size(400, 800)),
    child: Column(children: children),
  ),
);

/// The widths of the images shown, in the order of the widgets.
List<int> _widths(WidgetTester tester) => [
  for (final element in find.byType(RawImage).evaluate())
    ?(element.widget as RawImage).image?.width,
];

void main() {
  final ofA = FakeNetImage.solidPng(8, 8);
  final ofB = FakeNetImage.solidPng(16, 16);
  final open = FakeNetImage.solidPng(4, 4);
  late _Shared store;
  late NetCache cache;
  late String token;
  late List<String?> sent;
  late FakeNetwork network;

  setUp(() {
    NetImageRegistry.takeAuthorized();
    NetImageRegistry.debugRequestedWithCredentials.clear();
    store = _Shared();
    token = 'Bearer a';
    sent = [];
    network = FakeNetwork(
      fallback: (request) {
        final user = request.headers['authorization'];
        sent.add(user);
        final body = request.url.toString() == _open
            ? open
            : (user == 'Bearer a' ? ofA : ofB);
        return FakeResponse(
          200,
          body: body,
          headers: {
            'cache-control': 'max-age=3600',
            'content-type': 'image/png',
          },
        );
      },
    );
    cache = NetCache(
      store: store,
      client: network,
      retry: RetryOptions.none,
      logLevel: LogLevel.none,
    );
  });

  tearDown(() async {
    await store.elsewhere.close();
    await cache.close();
    NetImage.resetConfiguration();
  });

  Future<void> show(WidgetTester tester) async {
    await tester.pumpWidget(
      _app([
        NetImage(
          _url,
          cache: cache,
          headersBuilder: () async => {'authorization': token},
        ),
        NetImage(_open, cache: cache),
      ]),
    );
    await _load(tester);
    await tester.pumpAndSettle();
    expect(_widths(tester), [8, 4]);
    expect(sent, unorderedEquals(['Bearer a', null]));
    sent.clear();
  }

  Future<void> afterRemoval(WidgetTester tester) async {
    // The removal of the cache, and its change. A clear called in the test
    // runs under its fake clock: when a slice of its work takes longer than
    // 500 µs (under load), it waits for a timer of zero duration, which
    // runs only when the test elapses time, so pump with a duration.
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump(Duration.zero);
  }

  for (final (name, signOut) in <(String, void Function())>[
    (
      'another tab signs out',
      () => store.elsewhere.add(CacheClearScope.authorized),
    ),
    (
      'the app calls clearAuthorized of the cache',
      () {
        unawaited(cache.clearAuthorized());
      },
    ),
  ]) {
    testWidgets('when $name, the image of an authorized request is shown no '
        'more and loads again, and the ImageCache is emptied', (tester) async {
      await show(tester);
      expect(PaintingBinding.instance.imageCache.liveImageCount, 2);
      token = 'Bearer b';
      signOut();
      await afterRemoval(tester);
      // Under load, the removal and its change can take longer: wait for
      // them (about 5 s at most).
      for (
        var i = 0;
        i < 100 && PaintingBinding.instance.imageCache.currentSize > 0;
        i++
      ) {
        await afterRemoval(tester);
      }
      expect(PaintingBinding.instance.imageCache.currentSize, 0);
      // Nothing of A on screen; the other image stays.
      expect(_widths(tester), [4]);
      await _load(tester);
      await tester.pumpAndSettle();
      expect(_widths(tester), [16, 4]);
      expect(sent, ['Bearer b']);
    });
  }

  for (final (name, clear) in <(String, void Function())>[
    (
      'another tab clears its cache',
      () => store.elsewhere.add(CacheClearScope.all),
    ),
    (
      'the app calls clear of the cache',
      () {
        unawaited(cache.clear());
      },
    ),
  ]) {
    testWidgets('when $name, every image of the cache loads again', (
      tester,
    ) async {
      await show(tester);
      token = 'Bearer b';
      clear();
      await afterRemoval(tester);
      expect(PaintingBinding.instance.imageCache.currentSize, 0);
      expect(_widths(tester), isEmpty);
      await _load(tester);
      await tester.pumpAndSettle();
      expect(_widths(tester), [16, 4]);
      expect(sent, unorderedEquals(['Bearer b', null]));
    });
  }

  testWidgets('the default cache, when another tab signs out: the image of '
      'an authorized request is shown no more and loads again', (tester) async {
    // The images take no cache of their own: the default one is this cache.
    NetImageGlobals.diskCache = cache;
    NetImageGlobals.memoryCache = cache;
    addTearDown(NetImageGlobals.reset);
    await tester.pumpWidget(
      _app([
        NetImage(_url, headersBuilder: () async => {'authorization': token}),
        NetImage(_open),
      ]),
    );
    await _load(tester);
    await tester.pumpAndSettle();
    expect(_widths(tester), [8, 4]);
    sent.clear();
    token = 'Bearer b';
    store.elsewhere.add(CacheClearScope.authorized);
    await afterRemoval(tester);
    expect(PaintingBinding.instance.imageCache.currentSize, 0);
    expect(_widths(tester), [4]);
    await _load(tester);
    await tester.pumpAndSettle();
    expect(_widths(tester), [16, 4]);
    expect(sent, ['Bearer b']);
  });

  testWidgets('a widget with fixed headers that had another cache while '
      'another tab signed out of this one is held once it has this cache', (
    tester,
  ) async {
    final elsewhere = NetCache(
      store: MemoryStore(),
      client: FakeNetwork(
        fallback: (request) {
          sent.add(request.headers['authorization']);
          return FakeResponse(
            200,
            body: ofA,
            headers: {
              'cache-control': 'max-age=3600',
              'content-type': 'image/png',
            },
          );
        },
      ),
      retry: RetryOptions.none,
      logLevel: LogLevel.none,
    );
    addTearDown(elsewhere.close);
    var mine = elsewhere;
    late StateSetter rebuild;
    await tester.pumpWidget(
      StatefulBuilder(
        builder: (context, setState) {
          rebuild = setState;
          return _app([
            NetImage(
              _url,
              cache: mine,
              headers: const {'authorization': 'Bearer a'},
            ),
            // Through this cache, so that NetImage watches it.
            NetImage(_open, cache: cache),
          ]);
        },
      ),
    );
    await _load(tester);
    await tester.pumpAndSettle();
    expect(sent, unorderedEquals(['Bearer a', null]));
    sent.clear();
    store.elsewhere.add(CacheClearScope.authorized);
    await afterRemoval(tester);
    rebuild(() => mine = cache);
    await _load(tester);
    await tester.pumpAndSettle();
    await tester.runAsync(() => NetImage.evict(_url, cache: cache));
    await _load(tester);
    await tester.pumpAndSettle();
    expect(sent, isEmpty);
    expect(_widths(tester), [4]);
  });

  // Another tab's clear counts as a sign-out: the user may have signed out
  // there. The app's own clear of a cache is no sign-out.
  for (final (name, clear, held) in <(String, void Function(), bool)>[
    (
      'another tab signs out of it',
      () => store.elsewhere.add(CacheClearScope.authorized),
      true,
    ),
    (
      'another tab clears it',
      () => store.elsewhere.add(CacheClearScope.all),
      true,
    ),
    (
      'the app calls clearAuthorized of the cache (not a sign-out)',
      () {
        unawaited(cache.clearAuthorized());
      },
      false,
    ),
  ]) {
    testWidgets('a widget with fixed headers on a cache when $name, then '
        'given another cache that was not cleared: '
        '${held ? 'loads nothing there either' : 'loads there'}', (
      tester,
    ) async {
      final other = NetCache(
        store: MemoryStore(),
        client: FakeNetwork(
          fallback: (request) {
            sent.add(request.headers['authorization']);
            return FakeResponse(
              200,
              body: ofA,
              headers: {
                'cache-control': 'max-age=3600',
                'content-type': 'image/png',
              },
            );
          },
        ),
        retry: RetryOptions.none,
        logLevel: LogLevel.none,
      );
      addTearDown(other.close);
      var mine = cache;
      late StateSetter rebuild;
      await tester.pumpWidget(
        StatefulBuilder(
          builder: (context, setState) {
            rebuild = setState;
            return _app([
              NetImage(
                _url,
                cache: mine,
                headers: const {'authorization': 'Bearer a'},
              ),
              NetImage(_open, cache: cache),
            ]);
          },
        ),
      );
      await _load(tester);
      await tester.pumpAndSettle();
      expect(sent, unorderedEquals(['Bearer a', null]));
      sent.clear();
      clear();
      await afterRemoval(tester);
      await _load(tester);
      await tester.pumpAndSettle();
      rebuild(() => mine = other);
      await _load(tester);
      await tester.pumpAndSettle();
      expect(sent, held ? isNot(contains('Bearer a')) : contains('Bearer a'));
    });
  }

  testWidgets('after another tab signed out, a later clear that the app '
      'makes on the cache itself is no sign-out: the headers given after the '
      'first load on another cache that was not cleared', (tester) async {
    final other = NetCache(
      store: MemoryStore(),
      client: FakeNetwork(
        fallback: (request) {
          sent.add(request.headers['authorization']);
          return FakeResponse(
            200,
            body: ofA,
            headers: {
              'cache-control': 'max-age=3600',
              'content-type': 'image/png',
            },
          );
        },
      ),
      retry: RetryOptions.none,
      logLevel: LogLevel.none,
    );
    addTearDown(other.close);
    var mine = cache;
    var headers = const {'authorization': 'Bearer a'};
    late StateSetter rebuild;
    await tester.pumpWidget(
      StatefulBuilder(
        builder: (context, setState) {
          rebuild = setState;
          return _app([
            NetImage(_url, cache: mine, headers: headers),
            NetImage(_open, cache: cache),
          ]);
        },
      ),
    );
    await _load(tester);
    await tester.pumpAndSettle();
    expect(sent, unorderedEquals(['Bearer a', null]));
    store.elsewhere.add(CacheClearScope.authorized);
    await afterRemoval(tester);
    rebuild(() => headers = const {'authorization': 'Bearer b'});
    await _load(tester);
    await tester.pumpAndSettle();
    expect(sent, contains('Bearer b'));
    sent.clear();
    unawaited(cache.clearAuthorized());
    await afterRemoval(tester);
    await _load(tester);
    await tester.pumpAndSettle();
    expect(sent, isNot(contains('Bearer b')));
    rebuild(() => mine = other);
    await _load(tester);
    await tester.pumpAndSettle();
    expect(sent, contains('Bearer b'));
  });

  testWidgets('a load of an authorized request through another cache, in '
      'progress while the app clears this one, goes on: it is not sent '
      'again', (tester) async {
    final gate = Completer<void>();
    var requests = 0;
    final other = NetCache(
      store: MemoryStore(),
      client: FakeNetwork(
        fallback: (request) async {
          requests++;
          await gate.future;
          return FakeResponse(
            200,
            body: ofA,
            headers: {
              'cache-control': 'max-age=3600',
              'content-type': 'image/png',
            },
          );
        },
      ),
      retry: RetryOptions.none,
      logLevel: LogLevel.none,
    );
    addTearDown(other.close);
    await tester.pumpWidget(
      _app([
        NetImage(
          _url,
          cache: other,
          headersBuilder: () async => {'authorization': token},
        ),
        // Through this cache, so that NetImage watches it.
        NetImage(_open, cache: cache),
      ]),
    );
    await _load(tester);
    expect(requests, 1);
    unawaited(cache.clearAuthorized());
    await afterRemoval(tester);
    gate.complete();
    await _load(tester);
    await tester.pumpAndSettle();
    await _load(tester);
    await tester.pumpAndSettle();
    expect(requests, 1);
    expect(_widths(tester), contains(8));
  });

  /// Another cache, which no other tab clears: it sends what the widget
  /// gives, once [wait] completes.
  NetCache another({Future<void> Function()? wait}) {
    final made = NetCache(
      store: MemoryStore(),
      client: FakeNetwork(
        fallback: (request) async {
          final user = request.headers['authorization'];
          sent.add(user);
          await wait?.call();
          return FakeResponse(
            200,
            body: user == 'Bearer a' ? ofA : ofB,
            headers: {
              'cache-control': 'max-age=3600',
              'content-type': 'image/png',
            },
          );
        },
      ),
      retry: RetryOptions.none,
      logLevel: LogLevel.none,
    );
    addTearDown(made.close);
    return made;
  }

  for (final (name, scope) in [
    ('signs out of', CacheClearScope.authorized),
    ('clears', CacheClearScope.all),
  ]) {
    testWidgets('a widget with fixed headers on another cache, given another '
        'URL while this cache removes what another tab $name it, sends '
        'nothing: that clear counts from when the tab tells it', (
      tester,
    ) async {
      final other = another();
      var image = _url;
      late StateSetter rebuild;
      await tester.pumpWidget(
        StatefulBuilder(
          builder: (context, setState) {
            rebuild = setState;
            return _app([
              NetImage(
                image,
                cache: other,
                headers: const {'authorization': 'Bearer a'},
              ),
              // What this cache removes; through it, so that NetImage
              // watches it.
              NetImage(
                _url,
                cache: cache,
                headersBuilder: () async => {'authorization': token},
              ),
            ]);
          },
        ),
      );
      await _load(tester);
      await tester.pumpAndSettle();
      expect(sent, ['Bearer a', 'Bearer a']);
      sent.clear();
      token = 'Bearer b';
      final removals = store.removals = Completer<void>();
      store.elsewhere.add(scope);
      // Told; the removal waits.
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      rebuild(() => image = _other);
      await _load(tester);
      final sentMeanwhile = [...sent];
      // Let go before any expectation, so that the cache can close.
      removals.complete();
      store.removals = null;
      await afterRemoval(tester);
      await _load(tester);
      await tester.pumpAndSettle();
      expect(sentMeanwhile, isEmpty);
      expect(sent, isNot(contains('Bearer a')));
    });

    testWidgets('a load of an authorized request through another cache, in '
        'progress when another tab $name this one, ends as at a sign-out: '
        'its image is shown to nobody, and the widget loads again', (
      tester,
    ) async {
      final gate = Completer<void>();
      final other = another(wait: () => gate.future);
      await tester.pumpWidget(
        _app([
          NetImage(
            _url,
            cache: other,
            headersBuilder: () async => {'authorization': token},
          ),
          // Through this cache, so that NetImage watches it.
          NetImage(_open, cache: cache),
        ]),
      );
      await _load(tester);
      final sentFirst = [...sent];
      token = 'Bearer b';
      store.elsewhere.add(scope);
      await afterRemoval(tester);
      gate.complete();
      for (var i = 0; i < 2; i++) {
        await _load(tester);
        await tester.pumpAndSettle();
      }
      expect(sentFirst, contains('Bearer a'));
      expect(_widths(tester), [16, 4]);
      expect(sent, contains('Bearer b'));
    });
  }

  for (final (name, signOut) in <(String, void Function(_Shared, NetCache))>[
    (
      'another tab signs out',
      (store, _) => store.elsewhere.add(CacheClearScope.authorized),
    ),
    (
      'the app calls clearAuthorized of the cache',
      (_, cache) => unawaited(cache.clearAuthorized()),
    ),
  ]) {
    testWidgets('a shared cache, when $name: an image that is shown after it '
        'is the one of the next user', (tester) async {
      final sharedStore = _Shared();
      addTearDown(sharedStore.elsewhere.close);
      final shared = NetCache(
        store: sharedStore,
        shared: true,
        client: network,
        retry: RetryOptions.none,
        logLevel: LogLevel.none,
      );
      addTearDown(shared.close);
      Widget image(String user) => _app([
        NetImage(
          _url,
          key: ValueKey(user),
          cache: shared,
          headersBuilder: () async => {'authorization': user},
        ),
      ]);
      await tester.pumpWidget(image('Bearer a'));
      await _load(tester);
      await tester.pumpAndSettle();
      expect(_widths(tester), [8]);
      await tester.pumpWidget(_app([]));
      signOut(sharedStore, shared);
      await afterRemoval(tester);
      expect(PaintingBinding.instance.imageCache.currentSize, 0);
      await tester.pumpWidget(image('Bearer b'));
      await _load(tester);
      await tester.pumpAndSettle();
      expect(_widths(tester), [16]);
      expect(sent, ['Bearer a', 'Bearer b']);
    });
  }

  testWidgets('a shared cache, when another tab signs out: fixed headers of '
      'before are held on every cache, and a later clear that the app makes '
      'of the shared cache is no sign-out', (tester) async {
    final sharedStore = _Shared();
    addTearDown(sharedStore.elsewhere.close);
    final shared = NetCache(
      store: sharedStore,
      shared: true,
      client: FakeNetwork(
        fallback: (request) => FakeResponse(
          200,
          body: open,
          headers: {
            'cache-control': 'max-age=3600',
            'content-type': 'image/png',
          },
        ),
      ),
      retry: RetryOptions.none,
      logLevel: LogLevel.none,
    );
    addTearDown(shared.close);
    final other = another();
    var image = _url;
    var headers = const {'authorization': 'Bearer a'};
    late StateSetter rebuild;
    await tester.pumpWidget(
      StatefulBuilder(
        builder: (context, setState) {
          rebuild = setState;
          return _app([
            NetImage(image, cache: other, headers: headers),
            // Through the shared cache, so that NetImage watches it.
            NetImage(_open, cache: shared),
          ]);
        },
      ),
    );
    await _load(tester);
    await tester.pumpAndSettle();
    expect(sent, ['Bearer a']);
    sent.clear();
    sharedStore.elsewhere.add(CacheClearScope.authorized);
    await afterRemoval(tester);
    rebuild(() => image = _other);
    await _load(tester);
    await tester.pumpAndSettle();
    expect(sent, isEmpty);
    rebuild(() => headers = {'authorization': 'Bearer b'});
    await _load(tester);
    await tester.pumpAndSettle();
    expect(sent, ['Bearer b']);
    sent.clear();
    unawaited(shared.clear());
    await afterRemoval(tester);
    rebuild(() => image = _third);
    await _load(tester);
    await tester.pumpAndSettle();
    expect(sent, ['Bearer b']);
  });

  testWidgets('a shared cache, when another tab clears it: fixed headers '
      'first given while it removes are held on another cache once it has '
      'removed', (tester) async {
    final sharedStore = _Shared();
    addTearDown(sharedStore.elsewhere.close);
    final shared = NetCache(
      store: sharedStore,
      shared: true,
      client: FakeNetwork(
        fallback: (request) => FakeResponse(
          200,
          body: open,
          headers: {
            'cache-control': 'max-age=3600',
            'content-type': 'image/png',
          },
        ),
      ),
      retry: RetryOptions.none,
      logLevel: LogLevel.none,
    );
    addTearDown(shared.close);
    final other = another();
    var image = _url;
    var headers = const {'authorization': 'Bearer a'};
    late StateSetter rebuild;
    await tester.pumpWidget(
      StatefulBuilder(
        builder: (context, setState) {
          rebuild = setState;
          return _app([
            NetImage(image, cache: other, headers: headers),
            // Through the shared cache, so that NetImage watches it.
            NetImage(_open, cache: shared),
          ]);
        },
      ),
    );
    await _load(tester);
    await tester.pumpAndSettle();
    expect(sent, ['Bearer a']);
    sent.clear();
    final removals = sharedStore.removals = Completer<void>();
    sharedStore.elsewhere.add(CacheClearScope.all);
    // Told; the removal waits.
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    rebuild(() => headers = {'authorization': 'Bearer b'});
    await _load(tester);
    // Let go before any expectation, so that the cache can close.
    removals.complete();
    sharedStore.removals = null;
    await afterRemoval(tester);
    await tester.pumpAndSettle();
    sent.clear();
    rebuild(() => image = _other);
    await _load(tester);
    await tester.pumpAndSettle();
    expect(sent, isEmpty);
  });

  testWidgets('a store of the app\'s own whose clearedElsewhere takes one '
      'listener only (that of its cache): images load through the cache', (
    tester,
  ) async {
    final one = _Shared(oneListener: true);
    final own = NetCache(
      store: one,
      client: FakeNetwork(
        fallback: (request) => FakeResponse(
          200,
          body: open,
          headers: {
            'cache-control': 'max-age=3600',
            'content-type': 'image/png',
          },
        ),
      ),
      retry: RetryOptions.none,
      logLevel: LogLevel.none,
    );
    addTearDown(() async {
      await own.close();
      unawaited(one.elsewhere.close());
    });
    await tester.pumpWidget(_app([NetImage(_open, cache: own)]));
    await _load(tester);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(_widths(tester), [4]);
  });

  testWidgets('a memory cache that NetImage.memoryCache replaced, set again '
      'after a sign-out: the clear that NetImage makes of it counts as any '
      'clear, and holds on it the headers that the next user gave after the '
      'sign-out and before it, until the widget is made anew', (tester) async {
    final memory = another();
    NetImage.memoryCache = memory;
    addTearDown(NetImageGlobals.reset);
    var image = _url;
    var headers = const {'authorization': 'Bearer a'};
    var user = 'a';
    late StateSetter rebuild;
    await tester.pumpWidget(
      StatefulBuilder(
        builder: (context, setState) {
          rebuild = setState;
          return _app([
            NetImage(
              image,
              key: ValueKey(user),
              mode: NetImageMode.memory,
              headers: headers,
            ),
          ]);
        },
      ),
    );
    await _load(tester);
    await tester.pumpAndSettle();
    expect(sent, ['Bearer a']);
    sent.clear();
    NetImage.memoryCache = another();
    await tester.runAsync(NetImage.clearAuthorized);
    rebuild(() => headers = {'authorization': 'Bearer b'});
    await _load(tester);
    await tester.pumpAndSettle();
    expect(sent, ['Bearer b']);
    expect(_widths(tester), [16]);
    sent.clear();
    NetImage.memoryCache = memory;
    await afterRemoval(tester);
    rebuild(() => image = _other);
    await _load(tester);
    await tester.pumpAndSettle();
    expect(sent, isEmpty);
    expect(_widths(tester), isEmpty);
    // Made anew, with a key that changes with the user.
    rebuild(() => user = 'b');
    await _load(tester);
    await tester.pumpAndSettle();
    expect(sent, ['Bearer b']);
    expect(_widths(tester), [16]);
  });

  testWidgets('a memory cache that NetImage.memoryCache replaced, set again '
      'after a sign-out while the app clears it: the clears hold the headers '
      'given before them on that cache', (tester) async {
    NetImage.configure(logLevel: LogLevel.none);
    // Nothing decoded by an earlier test of the same URL and headers.
    PaintingBinding.instance.imageCache
      ..clear()
      ..clearLiveImages();
    final memory = another();
    NetImage.memoryCache = memory;
    addTearDown(NetImageGlobals.reset);
    var image = _url;
    var headers = const {'authorization': 'Bearer a'};
    late StateSetter rebuild;
    await tester.pumpWidget(
      StatefulBuilder(
        builder: (context, setState) {
          rebuild = setState;
          return _app([
            NetImage(image, mode: NetImageMode.memory, headers: headers),
          ]);
        },
      ),
    );
    await _load(tester);
    await tester.pumpAndSettle();
    expect(sent, ['Bearer a']);
    sent.clear();
    NetImage.memoryCache = another();
    await tester.runAsync(NetImage.clearAuthorized);
    rebuild(() => headers = {'authorization': 'Bearer b'});
    await _load(tester);
    await tester.pumpAndSettle();
    expect(sent, ['Bearer b']);
    sent.clear();
    // The app clears it; NetImage clears it after that, as it is set
    // again.
    unawaited(memory.clear());
    NetImage.memoryCache = memory;
    await afterRemoval(tester);
    rebuild(() => image = _other);
    await _load(tester);
    await tester.pumpAndSettle();
    rebuild(() => image = _third);
    await _load(tester);
    await tester.pumpAndSettle();
    expect(sent, isEmpty);
  });

  testWidgets('a memory cache that NetImage.memoryCache replaced, set again '
      'after a sign-out, when NetImage had not loaded through it before: a '
      'later clear that the app makes of it holds the headers that were '
      'given before that clear on it', (tester) async {
    NetImage.configure(logLevel: LogLevel.none);
    final memory = another();
    NetImage.memoryCache = memory;
    addTearDown(NetImageGlobals.reset);
    NetImage.memoryCache = another();
    await tester.runAsync(NetImage.clearAuthorized);
    NetImage.memoryCache = memory;
    await afterRemoval(tester);
    var image = _url;
    late StateSetter rebuild;
    await tester.pumpWidget(
      StatefulBuilder(
        builder: (context, setState) {
          rebuild = setState;
          return _app([
            NetImage(
              image,
              mode: NetImageMode.memory,
              headers: const {'authorization': 'Bearer b'},
            ),
          ]);
        },
      ),
    );
    await _load(tester);
    await tester.pumpAndSettle();
    expect(sent, contains('Bearer b'));
    sent.clear();
    unawaited(memory.clear());
    await afterRemoval(tester);
    rebuild(() => image = _other);
    await _load(tester);
    await tester.pumpAndSettle();
    expect(sent, isEmpty);
  });

  for (final which in ['defaultCache', 'memoryCache']) {
    testWidgets('a cache set as NetImage.$which that no image used yet, '
        'cleared by the app before a widget with fixed headers changes to '
        'it: NetImage watches it from when it is set, and the clear holds '
        'the headers that the widget had before it', (tester) async {
      NetImage.configure(logLevel: LogLevel.none);
      // Nothing decoded by an earlier test of the same URL and headers.
      PaintingBinding.instance.imageCache
        ..clear()
        ..clearLiveImages();
      final memory = which == 'memoryCache';
      void setCache(NetCache cache) =>
          memory ? NetImage.memoryCache = cache : NetImage.defaultCache = cache;
      setCache(another());
      addTearDown(NetImageGlobals.reset);
      var image = _url;
      late StateSetter rebuild;
      await tester.pumpWidget(
        StatefulBuilder(
          builder: (context, setState) {
            rebuild = setState;
            return _app([
              NetImage(
                image,
                mode: memory ? NetImageMode.memory : NetImageMode.disk,
                headers: const {'authorization': 'Bearer a'},
              ),
            ]);
          },
        ),
      );
      await _load(tester);
      await tester.pumpAndSettle();
      expect(sent, ['Bearer a']);
      sent.clear();
      final next = another();
      setCache(next);
      await tester.runAsync(next.clearAuthorized);
      await afterRemoval(tester);
      rebuild(() => image = _other);
      await _load(tester);
      await tester.pumpAndSettle();
      expect(sent, isEmpty);
      expect(_widths(tester), isEmpty);
    });
  }

  for (final which in ['defaultCache', 'memoryCache']) {
    testWidgets('the cache that NetImage.$which made when the app read it, '
        'which no image used yet, cleared by the app before a widget with '
        'fixed headers changes to it: NetImage watches it from when it is '
        'made, and the clear holds the headers that the widget had before '
        'it', (tester) async {
      NetImage.configure(
        logLevel: LogLevel.none,
        client: FakeNetwork(
          fallback: (request) {
            sent.add(request.headers['authorization']);
            return FakeResponse(
              200,
              body: ofA,
              headers: const {
                'cache-control': 'max-age=3600',
                'content-type': 'image/png',
              },
            );
          },
        ),
      );
      addTearDown(NetImageGlobals.reset);
      // Nothing decoded by an earlier test of the same URL and headers.
      PaintingBinding.instance.imageCache
        ..clear()
        ..clearLiveImages();
      final memory = which == 'memoryCache';
      var image = _url;
      NetCache? through = cache;
      late StateSetter rebuild;
      await tester.pumpWidget(
        StatefulBuilder(
          builder: (context, setState) {
            rebuild = setState;
            return _app([
              NetImage(
                image,
                cache: through,
                mode: memory ? NetImageMode.memory : NetImageMode.disk,
                headers: const {'authorization': 'Bearer a'},
              ),
            ]);
          },
        ),
      );
      await _load(tester);
      await tester.pumpAndSettle();
      expect(sent, ['Bearer a']);
      sent.clear();
      expect(
        memory
            ? NetImageGlobals.memoryCacheOrNull
            : NetImageGlobals.diskCacheOrNull,
        isNull,
      );
      // Made now. (The default disk store finds no application cache
      // directory on the VM of the tests, and works in memory: it is
      // watched all the same.)
      final made = memory ? NetImage.memoryCache : NetImage.defaultCache;
      await tester.runAsync(made.clearAuthorized);
      await afterRemoval(tester);
      rebuild(() {
        through = null;
        image = _other;
      });
      await _load(tester);
      await tester.pumpAndSettle();
      expect(sent, isEmpty);
      expect(_widths(tester), isEmpty);
    });
  }

  testWidgets('NetImage.clearAuthorized loads the image again once', (
    tester,
  ) async {
    await show(tester);
    token = 'Bearer b';
    await tester.runAsync(() => NetImage.clearAuthorized(cache: cache));
    await afterRemoval(tester);
    await _load(tester);
    await tester.pumpAndSettle();
    expect(_widths(tester), [16, 4]);
    expect(sent, ['Bearer b']);
  });
}
