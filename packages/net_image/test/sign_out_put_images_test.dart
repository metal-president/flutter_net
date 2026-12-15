// What a sign-out (`NetImage.clearAuthorized`) removes of the images that
// `NetImage.put` stored under the URL of an image that was requested with
// credentials: also once that image is no longer decoded or shown, also
// after a call with `cache`, and after a `NetImage.prefetch` with
// credentials.
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:net_image/net_image.dart';
import 'package:net_image/src/global.dart';
import 'package:net_image/src/registry.dart';
import 'package:net_image/testing.dart';

const url = 'https://example.com/a.png';
const other = 'https://example.com/other.png';

Future<void> load(WidgetTester tester) async {
  for (var i = 0; i < 5; i++) {
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
  }
  await tester.pump();
}

/// Pumps until [future] completes, and returns it.
Future<T> completed<T>(WidgetTester tester, Future<T> future) async {
  var done = false;
  future.whenComplete(() => done = true).ignore();
  for (var i = 0; !done && i < 200; i++) {
    await tester.pump(Duration.zero);
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  }
  if (!done) fail('What the test waits for did not complete.');
  return future;
}

Widget app(Widget child) => Directionality(
  textDirection: TextDirection.ltr,
  child: MediaQuery(
    data: const MediaQueryData(size: Size(400, 800)),
    child: Center(child: child),
  ),
);

List<int?> widths(WidgetTester tester) => [
  for (final element in find.byType(RawImage).evaluate())
    (element.widget as RawImage).image?.width,
];

void main() {
  const png = {'cache-control': 'max-age=3600', 'content-type': 'image/png'};
  final ofA = FakeNetImage.solidPng(8, 8);
  final ofB = FakeNetImage.solidPng(16, 16);
  final stored = FakeNetImage.solidPng(12, 12);
  late FakeNetImage images;
  late List<String?> sent;
  late String token;
  Future<Map<String, String>> tokenHeaders() async => {'authorization': token};

  NetCache make() => NetCache(
    store: MemoryStore(),
    client: images.network,
    clock: images.clock.now,
    logLevel: LogLevel.none,
  );

  setUp(() {
    // Its network and its clock only: the caches are real ones (the fake
    // stands for every cache, also one passed as `cache`).
    images = FakeNetImage();
    NetImage.debugOverride = null;
    NetImageGlobals.diskCache = make();
    NetImageGlobals.memoryCache = make();
    NetImageRegistry.takeAuthorized();
    NetImageRegistry.debugRequestedWithCredentials.clear();
    sent = [];
    token = 'Bearer a';
    for (final target in [url, other]) {
      images.network.on(target, (request) {
        final user = request.headers['authorization'];
        if (target == url) sent.add(user);
        return FakeResponse(
          200,
          body: user == 'Bearer a' ? ofA : ofB,
          headers: png,
        );
      });
    }
  });

  tearDown(() async {
    NetImage.resetConfiguration();
    NetImageRegistry.debugPruneAt = 256;
    await NetImageGlobals.reset();
  });

  Future<void> put(WidgetTester tester, {NetCache? cache}) => completed(
    tester,
    NetImage.put(
      url,
      stored,
      freshFor: const Duration(hours: 1),
      contentType: 'image/png',
      cache: cache,
    ),
  );

  /// The status of what [cache] (by default, the default disk cache)
  /// holds under [url]: 200 while something is stored, 504 when nothing
  /// is.
  Future<int> status(WidgetTester tester, [NetCache? cache]) async {
    final response = await completed(
      tester,
      (cache ?? NetImageGlobals.diskCache).get(
        Uri.parse(url),
        policy: CachePolicy.cacheOnly,
      ),
    );
    return response.statusCode;
  }

  /// A widget of the user before loads [url] with credentials, and is
  /// gone again.
  Future<void> loadedWithCredentials(WidgetTester tester) async {
    await tester.pumpWidget(app(NetImage(url, headersBuilder: tokenHeaders)));
    await load(tester);
    await tester.pumpAndSettle();
    expect(widths(tester), [8]);
    await tester.pumpWidget(app(const SizedBox()));
    await tester.pump();
  }

  testWidgets('what put stored under the URL of an image that was loaded '
      'with credentials goes, also once nothing of that image is decoded '
      'or shown any more', (tester) async {
    await loadedWithCredentials(tester);
    final imageCache = PaintingBinding.instance.imageCache
      ..clear()
      ..clearLiveImages();
    // The keys of images of which nothing is decoded or shown are pruned
    // after the next key is recorded (that of another image here).
    NetImageRegistry.debugPruneAt = 0;
    await tester.pumpWidget(app(const NetImage(other)));
    await load(tester);
    await tester.pumpAndSettle();
    expect(widths(tester), [16]);
    expect(imageCache.statusForKey(url).tracked, isFalse);
    // Only that of the other image is left to evict.
    expect(NetImageRegistry.trackedKeys, 1);
    await put(tester);
    expect(await status(tester), 200);
    expect(await completed(tester, NetImage.clearAuthorized()), 1);
    expect(await status(tester), 504);
    token = 'Bearer b';
    await tester.pumpWidget(app(NetImage(url, headersBuilder: tokenHeaders)));
    await load(tester);
    await tester.pumpAndSettle();
    expect(widths(tester), [16]);
    expect(sent, ['Bearer a', 'Bearer b']);
  });

  testWidgets('a call with cache removes what put stored under such a URL '
      'from that cache only, and the call without cache that comes after '
      'it still removes it from the default caches', (tester) async {
    await loadedWithCredentials(tester);
    final own = make();
    addTearDown(own.close);
    await put(tester);
    await put(tester, cache: own);
    expect(await status(tester, own), 200);
    expect(await completed(tester, NetImage.clearAuthorized(cache: own)), 1);
    expect(await status(tester, own), 504);
    expect(await status(tester), 200);
    // The note of the URL is kept for the call without cache.
    expect(NetImageRegistry.debugRequestedWithCredentials, contains(url));
    expect(await completed(tester, NetImage.clearAuthorized()), 1);
    expect(await status(tester), 504);
    expect(NetImageRegistry.debugRequestedWithCredentials, isEmpty);
  });

  testWidgets('the call without cache that comes first removes what put '
      'stored under such a URL from the default caches, and from a cache '
      'of the app\'s own that put stored it in', (tester) async {
    await loadedWithCredentials(tester);
    final own = make();
    addTearDown(own.close);
    await put(tester);
    await put(tester, cache: own);
    expect(await completed(tester, NetImage.clearAuthorized()), 2);
    expect(await status(tester), 504);
    expect(await status(tester, own), 504);
    expect(await completed(tester, NetImage.clearAuthorized(cache: own)), 0);
  });

  testWidgets('what put stored under a URL that NetImage.prefetch requested '
      'with credentials goes', (tester) async {
    expect(
      await completed(
        tester,
        NetImage.prefetch(url, headers: {'authorization': 'Bearer a'}),
      ),
      isTrue,
    );
    expect(sent, ['Bearer a']);
    await put(tester);
    expect(await completed(tester, NetImage.clearAuthorized()), 1);
    expect(await status(tester), 504);
  });

  testWidgets('with a cacheKey, what put stored under that key goes after '
      'NetImage.prefetch requested it with credentials', (tester) async {
    expect(
      await completed(
        tester,
        NetImage.prefetch(
          url,
          cacheKey: '  avatars/42 ',
          headers: {'authorization': 'Bearer a'},
        ),
      ),
      isTrue,
    );
    // The key that the cache stored the response under.
    final keys = <String>[];
    await completed(
      tester,
      NetImageGlobals.diskCache.removeWhere((entry) {
        keys.add(entry.key);
        return false;
      }),
    );
    expect(NetImageRegistry.debugRequestedWithCredentials, keys.toSet());
    await completed(
      tester,
      NetImage.put(
        'avatars/42',
        stored,
        freshFor: const Duration(hours: 1),
        contentType: 'image/png',
      ),
    );
    expect(await completed(tester, NetImage.clearAuthorized()), 1);
    expect(await completed(tester, NetImageGlobals.diskCache.count()), 0);
  });

  testWidgets('what put stored under a URL that NetImage.prefetch requested '
      'without credentials stays: nothing tells that it is of one user', (
    tester,
  ) async {
    expect(await completed(tester, NetImage.prefetch(url)), isTrue);
    expect(sent, [null]);
    await put(tester);
    expect(await completed(tester, NetImage.clearAuthorized()), 0);
    expect(await status(tester), 200);
  });

  testWidgets('a call without cache that could not remove what put stored '
      'from a cache (closed while the call ran) keeps the URLs for the next '
      'call', (tester) async {
    await loadedWithCredentials(tester);
    final own = make();
    await put(tester, cache: own);
    final call = NetImage.clearAuthorized();
    final closing = own.close();
    await completed(tester, call);
    await completed(tester, closing);
    expect(NetImageRegistry.debugRequestedWithCredentials, {
      NetCache.keyOf(url),
    });
  });

  testWidgets('a call without cache forgets the URLs that it read at its '
      'start, and keeps one requested with credentials after that', (
    tester,
  ) async {
    await loadedWithCredentials(tester);
    expect(NetImageRegistry.debugRequestedWithCredentials, {
      NetCache.keyOf(url),
    });
    final call = NetImage.clearAuthorized();
    // (The call read them in its turn.)
    NetImageRegistry.markRequestedWithCredentials(NetCache.keyOf(other));
    await completed(tester, call);
    expect(NetImageRegistry.debugRequestedWithCredentials, {
      NetCache.keyOf(other),
    });
  });
}
