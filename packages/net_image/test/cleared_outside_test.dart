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

/// A store in memory whose [elsewhere] tells the sign-outs and clears of
/// another store of the same storage, as another tab's would.
final class _Shared extends CacheStore {
  final inner = MemoryStore(maxBytes: 1 << 20);

  // Closed by the tear-down of each test.
  // ignore: close_sinks
  final elsewhere = StreamController<CacheClearScope>.broadcast();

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
  @override
  Future<List<CacheEntry>> entries() => inner.entries();
  @override
  Future<StoredResponse?> openRead(CacheEntry entry) => inner.openRead(entry);
  @override
  Future<CacheWriter> openWrite(CacheEntry entry) => inner.openWrite(entry);
  @override
  Future<void> update(CacheEntry entry) => inner.update(entry);
  @override
  Future<void> touch(String id, DateTime time) => inner.touch(id, time);
  @override
  Future<void> remove(String id) => inner.remove(id);
  @override
  Future<void> clear() => inner.clear();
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

  setUp(() {
    NetImageRegistry.takeAuthorized();
    NetImageRegistry.debugRequestedWithCredentials.clear();
    store = _Shared();
    token = 'Bearer a';
    sent = [];
    final network = FakeNetwork(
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
    // The removal of the cache, and its change.
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump();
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
