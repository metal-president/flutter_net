// What a sign-out (`NetImage.clearAuthorized`) removes of the images that
// `NetImage.put` stored under the URL of an image that was requested with
// credentials: also once that image is no longer decoded or shown, also
// after a call with `cache`, and after a `NetImage.prefetch` with
// credentials.
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:net_cache/net_cache.dart';
import 'package:net_image/net_image.dart';
import 'package:net_image/src/format.dart';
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

/// Pumps until an image is shown (a revalidation takes more turns than
/// [load] waits for under load), for about 2 s of real time at most.
Future<void> shown(WidgetTester tester) async {
  bool done() => find
      .byType(RawImage)
      .evaluate()
      .any((element) => (element.widget as RawImage).image != null);
  for (var i = 0; i < 200 && !done(); i++) {
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
  }
  if (!done()) fail('No image was shown.');
  await tester.pumpAndSettle();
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

  testWidgets('NetImage.put marks what it stores under a URL that was '
      'requested with credentials: the sign-out removes it also when the '
      'app started again, which knows no URL', (tester) async {
    // The response of the request with credentials is not stored: the mark
    // is that of NetImage.put, not one that it keeps.
    images.network.on(url, (request) {
      sent.add(request.headers['authorization']);
      return FakeResponse(
        200,
        body: ofA,
        headers: {...png, 'cache-control': 'no-store'},
      );
    });
    await loadedWithCredentials(tester);
    expect(await status(tester), 504);
    final info = await completed(
      tester,
      NetImage.put(
        url,
        stored,
        freshFor: const Duration(hours: 1),
        contentType: 'image/png',
      ),
    );
    expect(info.storedWithAuthorization, isTrue);
    // As at the next start.
    NetImageRegistry.takeAuthorized();
    NetImageRegistry.debugRequestedWithCredentials.clear();
    expect(await completed(tester, NetImage.clearAuthorized()), 1);
    expect(await status(tester), 504);
  });

  testWidgets('NetImage.put does not mark what it stores under a URL that '
      'nothing requested with credentials', (tester) async {
    final info = await completed(
      tester,
      NetImage.put(
        url,
        stored,
        freshFor: const Duration(hours: 1),
        contentType: 'image/png',
      ),
    );
    expect(info.storedWithAuthorization, isFalse);
  });

  testWidgets('a public image that widgets without credentials showed stays '
      'at a sign-out, in the cache and on the screen', (tester) async {
    await tester.pumpWidget(app(const NetImage(url)));
    await load(tester);
    await tester.pumpAndSettle();
    expect(widths(tester), [16]);
    expect(sent, [null]);
    // Shown again, from the cache.
    await tester.pumpWidget(app(const SizedBox()));
    PaintingBinding.instance.imageCache
      ..clear()
      ..clearLiveImages();
    await tester.pumpWidget(app(const NetImage(url)));
    await load(tester);
    await tester.pumpAndSettle();
    expect(widths(tester), [16]);
    expect(sent, [null]);
    expect(await completed(tester, NetImage.clearAuthorized()), 0);
    await load(tester);
    await tester.pumpAndSettle();
    expect(widths(tester), [16]);
    expect(await status(tester), 200);
    // Not loaded again: nothing told the widget.
    expect(sent, [null]);
  });

  testWidgets('a public image that a widget with a headersBuilder got from '
      'the cache goes at a sign-out, and is downloaded again', (tester) async {
    // Stored by a request without credentials (the builder returns none
    // before the user signs in).
    Future<Map<String, String>> none() async => const {};
    await tester.pumpWidget(app(NetImage(url, headersBuilder: none)));
    await load(tester);
    await tester.pumpAndSettle();
    expect(sent, [null]);
    await tester.pumpWidget(app(const SizedBox()));
    PaintingBinding.instance.imageCache
      ..clear()
      ..clearLiveImages();
    // Answered from the cache, without asking the builder.
    await tester.pumpWidget(app(NetImage(url, headersBuilder: tokenHeaders)));
    await load(tester);
    await tester.pumpAndSettle();
    expect(widths(tester), [16]);
    expect(sent, [null]);
    token = 'Bearer b';
    expect(await completed(tester, NetImage.clearAuthorized()), 1);
    await load(tester);
    await tester.pumpAndSettle();
    expect(widths(tester), [16]);
    expect(sent, [null, 'Bearer b']);
  });

  testWidgets('a public image that a widget with a headersBuilder '
      'revalidated without credentials stays at a sign-out', (tester) async {
    const tagged = {...png, 'etag': '"v1"'};
    images.network.on(url, (request) {
      sent.add(request.headers['authorization']);
      return request.headers['if-none-match'] == '"v1"'
          ? FakeResponse(304, headers: tagged)
          : FakeResponse(200, body: ofB, headers: tagged);
    });
    // The builder returns no credentials (before the user signs in).
    Future<Map<String, String>> none() async => const {};
    await tester.pumpWidget(app(NetImage(url, headersBuilder: none)));
    await load(tester);
    await tester.pumpAndSettle();
    expect(sent, [null]);
    await tester.pumpWidget(app(const SizedBox()));
    PaintingBinding.instance.imageCache
      ..clear()
      ..clearLiveImages();
    // Stale: the cache asks the builder for the conditional request, which
    // the server answers with 304.
    images.clock.advance(const Duration(hours: 2));
    await tester.pumpWidget(app(NetImage(url, headersBuilder: none)));
    await load(tester);
    await shown(tester);
    expect(widths(tester), [16]);
    expect(sent, [null, null]);
    expect(await completed(tester, NetImage.clearAuthorized()), 0);
    await load(tester);
    await tester.pumpAndSettle();
    expect(widths(tester), [16]);
    expect(await status(tester), 200);
    expect(sent, [null, null]);
  });

  testWidgets('what put stored, which a widget with a headersBuilder finds '
      'already decoded, does not count: it stays at a sign-out (as the docs '
      'say)', (tester) async {
    await put(tester);
    await tester.pumpWidget(app(const NetImage(url)));
    await load(tester);
    await tester.pumpAndSettle();
    await tester.pumpWidget(
      app(
        Column(
          children: [
            const NetImage(url),
            NetImage(url, headersBuilder: tokenHeaders),
          ],
        ),
      ),
    );
    await load(tester);
    await tester.pumpAndSettle();
    expect(widths(tester), [12, 12]);
    expect(sent, isEmpty);
    token = 'Bearer b';
    expect(await completed(tester, NetImage.clearAuthorized()), 0);
    await load(tester);
    await tester.pumpAndSettle();
    expect(await status(tester), 200);
    expect(sent, isEmpty);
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

  for (final how in ['remove', 'read', 'list']) {
    testWidgets('what put stored, which the cache could not $how at a '
        'sign-out, is not shown while the app runs, also to the next user, '
        'and goes at the next flush', (tester) async {
      final store = _RefusingStore();
      final errors = <Object>[];
      NetImageGlobals.diskCache = NetCache(
        store: store,
        client: images.network,
        clock: images.clock.now,
        memoryMaxBytes: 0,
        logLevel: LogLevel.none,
        onError: (error, _) => errors.add(error),
      );
      // Stored before any request with credentials (without the mark of
      // one), then found by a widget with credentials.
      await put(tester);
      await tester.pumpWidget(app(NetImage(url, headersBuilder: tokenHeaders)));
      await shown(tester);
      expect(widths(tester), [12]);
      await tester.pumpWidget(app(const SizedBox()));
      await tester.pump();
      token = 'Bearer b';
      void refuse(bool on) => switch (how) {
        'remove' => store.refuse = on,
        'read' => store.refuseGet = on,
        _ => store.refuseFindIds = on,
      };
      refuse(true);
      final removed = await completed(tester, NetImage.clearAuthorized());
      refuse(false);
      expect(removed, 0);
      expect(
        errors.whereType<NetCacheStoreException>().where(
          (error) => error.incompleteClear != null,
        ),
        isNotEmpty,
      );
      // net_image forgot the URL: the cache keeps the image from being
      // returned.
      expect(NetImageRegistry.requestedWithCredentials, isEmpty);
      expect(await status(tester), 504);
      // The next flush removes it.
      await completed(tester, NetImageGlobals.diskCache.flush());
      final flushed = await completed(tester, store.inner.entries());
      expect([
        for (final entry in flushed)
          if (!entry.authorized) entry.key,
      ], isEmpty);
      // The next user.
      await tester.pumpWidget(app(NetImage(url, headersBuilder: tokenHeaders)));
      await shown(tester);
      expect(widths(tester), [16]);
      expect(sent, ['Bearer b']);
      await completed(tester, NetImageGlobals.diskCache.flush());
      // Only the response of the next user's request is left.
      final left = await completed(tester, store.inner.entries());
      expect([for (final entry in left) entry.authorized], [true]);
    });
  }

  for (final (pruned, ownCache) in const [
    (true, false),
    (false, false),
    (true, true),
  ]) {
    final how = [
      if (pruned) 'when the key of that URL was pruned before the call',
      if (!pruned) 'while the key of that URL is kept',
      if (ownCache) 'with a cache of the app\'s own, passed as cache',
    ].join(', ');
    testWidgets('what put stored under a URL that counts, which a widget '
        'without headers made while the call runs gets, is shown no more '
        'once the call returns, $how', (tester) async {
      final store = _RefusingStore();
      final storing = NetCache(
        store: store,
        client: images.network,
        clock: images.clock.now,
        memoryMaxBytes: 0,
        logLevel: LogLevel.none,
      );
      final NetCache? own;
      if (ownCache) {
        own = storing;
        addTearDown(storing.close);
      } else {
        own = null;
        NetImageGlobals.diskCache = storing;
      }
      // Stored before any request with credentials (without the mark of
      // one), then found by a widget with credentials: the URL counts.
      await put(tester, cache: own);
      await tester.pumpWidget(
        app(NetImage(url, headersBuilder: tokenHeaders, cache: own)),
      );
      await shown(tester);
      expect(widths(tester), [12]);
      await tester.pumpWidget(app(const SizedBox()));
      await tester.pump();
      if (pruned) {
        // Nothing of it is decoded or shown any more, and its key is
        // pruned once the key of another image is recorded.
        PaintingBinding.instance.imageCache
          ..clear()
          ..clearLiveImages();
        NetImageRegistry.debugPruneAt = 0;
        await tester.pumpWidget(app(const NetImage(other)));
        await shown(tester);
        await tester.pumpWidget(app(const SizedBox()));
        await tester.pump();
        // Only that of the other image is left.
        expect(NetImageRegistry.trackedKeys, 1);
      } else {
        expect(NetImageRegistry.variantsOf(NetCache.keyOf(url)), isNotEmpty);
      }
      token = 'Bearer b';
      // The call waits in the flush that ends the removal of the
      // responses of authorized requests, before it removes what put
      // stored.
      final gate = store.flushGate = Completer<void>();
      final reached = store.flushReached = Completer<void>();
      addTearDown(() {
        if (!gate.isCompleted) gate.complete();
      });
      final call = NetImage.clearAuthorized(cache: own);
      await completed(tester, reached.future);
      // A widget without headers, made meanwhile, gets what put stored.
      await tester.pumpWidget(app(NetImage(url, cache: own)));
      await shown(tester);
      expect(widths(tester), [12]);
      store.flushGate = null;
      gate.complete();
      expect(await completed(tester, call), 1);
      // It loads again, from the server: the cache no longer holds what
      // put stored.
      await load(tester);
      await tester.pumpAndSettle();
      expect(widths(tester), [16]);
      expect(sent, [null]);
    });
  }

  testWidgets('what put stored under a URL that counts, which a widget '
      'without headers made while the call runs keeps showing after its URL '
      'changed (keepOldImageOnUrlChange), is shown no more once the call '
      'returns, also when the key of that URL is left only as the image '
      'before', (tester) async {
    final store = _RefusingStore();
    NetImageGlobals.diskCache = NetCache(
      store: store,
      client: images.network,
      clock: images.clock.now,
      memoryMaxBytes: 0,
      logLevel: LogLevel.none,
    );
    const slow = 'https://example.com/slow.png';
    final never = Completer<FakeResponse>();
    addTearDown(() {
      if (!never.isCompleted) never.complete(FakeResponse(404));
    });
    images.network.on(slow, (request) => never.future);
    await put(tester);
    await tester.pumpWidget(app(NetImage(url, headersBuilder: tokenHeaders)));
    await shown(tester);
    expect(widths(tester), [12]);
    await tester.pumpWidget(app(const SizedBox()));
    await tester.pump();
    PaintingBinding.instance.imageCache
      ..clear()
      ..clearLiveImages();
    NetImageRegistry.debugPruneAt = 0;
    await tester.pumpWidget(app(const NetImage(other)));
    await shown(tester);
    await tester.pumpWidget(app(const SizedBox()));
    await tester.pump();
    expect(NetImageRegistry.trackedKeys, 1);
    token = 'Bearer b';
    final gate = store.flushGate = Completer<void>();
    final reached = store.flushReached = Completer<void>();
    addTearDown(() {
      if (!gate.isCompleted) gate.complete();
    });
    final call = NetImage.clearAuthorized();
    await completed(tester, reached.future);
    await tester.pumpWidget(
      app(const NetImage(url, keepOldImageOnUrlChange: true)),
    );
    await shown(tester);
    expect(widths(tester), [12]);
    // Nothing decoded is kept, so that the pruning below removes every
    // record of the URL but the image before of the widget.
    final imageCache = PaintingBinding.instance.imageCache;
    final size = imageCache.maximumSize;
    imageCache.maximumSize = 0;
    addTearDown(() => imageCache.maximumSize = size);
    NetImageRegistry.debugPruneAt = 0;
    await tester.pumpWidget(
      app(const NetImage(slow, keepOldImageOnUrlChange: true)),
    );
    for (var i = 0; i < 3; i++) {
      await tester.pump();
    }
    final key = NetCache.keyOf(url);
    expect(NetImageRegistry.variantsOf(key), isEmpty);
    expect(NetImageRegistry.clientsOf(key), isEmpty);
    expect([
      for (final client in NetImageRegistry.allClients) ...client.otherKeys,
    ], contains(key));
    expect(widths(tester), [12]);
    store.flushGate = null;
    gate.complete();
    expect(await completed(tester, call), 1);
    await tester.pump();
    expect(widths(tester), isNot(contains(12)));
    never.complete(FakeResponse(404));
    await load(tester);
    await tester.pumpAndSettle();
  });

  group('with a registered format', () {
    late _GatedFormat format;
    setUp(() {
      format = _GatedFormat();
      NetImage.configure(formats: [format]);
    });

    /// What [tester] shows: the widths of the decoded images and the
    /// sides of the parsed ones (as `v<side>`).
    List<Object?> seen(WidgetTester tester) => [
      ...widths(tester),
      for (final element in find.byType(_GatedShown).evaluate())
        'v${(element.widget as _GatedShown).side.toInt()}',
    ];

    /// Pumps until something is shown, for about 2 s of real time at most.
    Future<void> shownParsed(WidgetTester tester) async {
      bool done() => seen(tester).any((item) => item != null);
      for (var i = 0; i < 200 && !done(); i++) {
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
      }
      if (!done()) fail('Nothing was shown.');
      await tester.pumpAndSettle();
    }

    /// What [tester] shows under the widget with [key].
    List<Object?> seenIn(WidgetTester tester, Key key) => [
      for (final element
          in find
              .descendant(of: find.byKey(key), matching: find.byType(RawImage))
              .evaluate())
        (element.widget as RawImage).image?.width,
      for (final element
          in find
              .descendant(
                of: find.byKey(key),
                matching: find.byType(_GatedShown),
              )
              .evaluate())
        'v${(element.widget as _GatedShown).side.toInt()}',
    ];

    /// Stores, as put does without the mark of an authorized request, a
    /// parsed image of side 12, and makes its URL count: a widget with
    /// credentials shows it, and goes.
    Future<void> putAndCount(WidgetTester tester) async {
      await completed(
        tester,
        NetImage.put(
          url,
          Uint8List.fromList(utf8.encode('TEST 12')),
          freshFor: const Duration(hours: 1),
          contentType: 'image/x-test',
        ),
      );
      await tester.pumpWidget(app(NetImage(url, headersBuilder: tokenHeaders)));
      await shownParsed(tester);
      expect(seen(tester), ['v12']);
      await tester.pumpWidget(app(const SizedBox()));
      await tester.pump();
    }

    /// Starts a parse of what put stored for a widget without headers,
    /// which waits for the returned completer.
    Future<Completer<void>> parseHeld(WidgetTester tester, Key key) async {
      final held = format.gate = Completer<void>();
      addTearDown(() {
        if (!held.isCompleted) held.complete();
      });
      final before = format.parses;
      await tester.pumpWidget(app(NetImage(url, key: key)));
      for (var i = 0; i < 200 && format.parses == before; i++) {
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
      }
      expect(format.parses, before + 1);
      return held;
    }

    /// A widget of the next user (Bearer b) loads the URL: it gets what
    /// the server sends, not what put stored. It asks the server when
    /// [asks] (otherwise, what a widget without headers got from it is
    /// still decoded).
    Future<void> nextUser(WidgetTester tester, {required bool asks}) async {
      await tester.pumpWidget(app(const SizedBox()));
      await tester.pump();
      final asked = sent.length;
      await tester.pumpWidget(
        app(NetImage(url, headersBuilder: tokenHeaders, key: const Key('b'))),
      );
      await shownParsed(tester);
      expect(seen(tester), [16]);
      expect(sent.skip(asked), asks ? ['Bearer b'] : isEmpty);
    }

    testWidgets('what put stored under a URL that counts, whose parse for '
        'a widget without headers starts before the call and ends after '
        'it, is not kept for the next loads', (tester) async {
      await putAndCount(tester);
      ParsedImageCache.clear();
      PaintingBinding.instance.imageCache
        ..clear()
        ..clearLiveImages();
      final held = await parseHeld(tester, const Key('a'));
      // The screen changes as the user signs out.
      await tester.pumpWidget(app(const SizedBox()));
      await tester.pump();
      token = 'Bearer b';
      expect(await completed(tester, NetImage.clearAuthorized()), 1);
      held.complete();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      expect(ParsedImageCache.contains(NetCache.keyOf(url)), isFalse);
      await nextUser(tester, asks: true);
    });

    testWidgets('what put stored under a URL that counts, whose parse for '
        'a widget without headers ends after the app cleared the cache '
        'itself, is not kept for the next loads', (tester) async {
      await putAndCount(tester);
      ParsedImageCache.clear();
      PaintingBinding.instance.imageCache
        ..clear()
        ..clearLiveImages();
      final held = await parseHeld(tester, const Key('a'));
      await tester.pumpWidget(app(const SizedBox()));
      await tester.pump();
      token = 'Bearer b';
      await completed(tester, NetImageGlobals.diskCache.clear());
      await tester.pump();
      held.complete();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      expect(ParsedImageCache.contains(NetCache.keyOf(url)), isFalse);
      await nextUser(tester, asks: true);
    });

    testWidgets('what put stored under a URL that counts, whose parse for '
        'a widget without headers made while the call runs ends while the '
        'call still runs, goes at the end of the call, also when only the '
        'parsed image is left of that URL', (tester) async {
      final store = _RefusingStore();
      NetImageGlobals.diskCache = NetCache(
        store: store,
        client: images.network,
        clock: images.clock.now,
        memoryMaxBytes: 0,
        logLevel: LogLevel.none,
      );
      await putAndCount(tester);
      final key = NetCache.keyOf(url);
      PaintingBinding.instance.imageCache
        ..clear()
        ..clearLiveImages();
      ParsedImageCache.clear();
      NetImageRegistry.debugPruneAt = 0;
      await tester.pumpWidget(app(const NetImage(other)));
      await shownParsed(tester);
      await tester.pumpWidget(app(const SizedBox()));
      await tester.pump();
      expect(NetImageRegistry.trackedKeys, 1);
      token = 'Bearer b';
      // The call waits first in the flush that ends the removal of the
      // responses of authorized requests, then in the one that ends the
      // removal of what put stored.
      final first = store.flushGate = Completer<void>();
      final firstReached = store.flushReached = Completer<void>();
      final second = Completer<void>();
      addTearDown(() {
        if (!first.isCompleted) first.complete();
        if (!second.isCompleted) second.complete();
      });
      final call = NetImage.clearAuthorized();
      await completed(tester, firstReached.future);
      final held = await parseHeld(tester, const Key('a'));
      // The widget goes, nothing decoded is kept (memory pressure, for
      // example), and the key is pruned once more: only the parsed image
      // will be left of the URL.
      await tester.pumpWidget(app(const SizedBox()));
      await tester.pump();
      PaintingBinding.instance.imageCache
        ..clear()
        ..clearLiveImages();
      NetImageRegistry.debugPruneAt = 0;
      NetImageRegistry.addVariant(const NetImageKey('test:other'));
      await tester.pump();
      expect(NetImageRegistry.variantsOf(key), isEmpty);
      expect(NetImageRegistry.clientsOf(key), isEmpty);
      final secondReached = Completer<void>();
      store
        ..flushReached = secondReached
        ..flushGate = second;
      first.complete();
      await completed(tester, secondReached.future);
      held.complete();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
      // Kept while the call runs (no sign-out came since the load
      // started)...
      expect(ParsedImageCache.contains(key), isTrue);
      store.flushGate = null;
      second.complete();
      expect(await completed(tester, call), 1);
      // ...and gone at its end.
      expect(ParsedImageCache.contains(key), isFalse);
      await nextUser(tester, asks: true);
    });

    for (final withHeaders in const [true, false]) {
      testWidgets('with an ImageCache that is switched off, a provider '
          'without headers used directly, whose parse of what put stored '
          'under a URL that counts starts before the call and ends after '
          'it, is not joined by a provider that comes later, '
          '${withHeaders ? 'one of the next user' : 'one without headers'}', (
        tester,
      ) async {
        final imageCache = PaintingBinding.instance.imageCache;
        final size = imageCache.maximumSize;
        imageCache.maximumSize = 0;
        addTearDown(() => imageCache.maximumSize = size);
        await putAndCount(tester);
        ParsedImageCache.clear();
        imageCache
          ..clear()
          ..clearLiveImages();
        final held = format.gate = Completer<void>();
        addTearDown(() {
          if (!held.isCompleted) held.complete();
        });
        final before = format.parses;
        Widget tree(Widget second) => app(
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Image(
                key: Key('direct'),
                image: NetImageProvider(url),
                width: 50,
                height: 50,
              ),
              second,
            ],
          ),
        );
        await tester.pumpWidget(tree(const SizedBox(key: Key('later'))));
        for (var i = 0; i < 200 && format.parses == before; i++) {
          await tester.pump();
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
        }
        expect(format.parses, before + 1);
        token = 'Bearer b';
        expect(await completed(tester, NetImage.clearAuthorized()), 1);
        held.complete();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
        await tester.pump();
        final asked = sent.length;
        await tester.pumpWidget(
          tree(
            Image(
              key: const Key('later'),
              image: withHeaders
                  ? NetImageProvider(url, headersBuilder: tokenHeaders)
                  : const NetImageProvider(url),
              width: 50,
              height: 50,
            ),
          ),
        );
        bool done() =>
            seenIn(tester, const Key('later')).isNotEmpty &&
            seenIn(tester, const Key('later')).every((item) => item != null);
        for (var i = 0; i < 200 && !done(); i++) {
          await tester.pump();
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
        }
        await tester.pumpAndSettle();
        expect(seenIn(tester, const Key('later')), [16]);
        expect(sent.skip(asked), [if (withHeaders) 'Bearer b' else null]);
      });
    }

    for (final (pruned, together) in const [
      (false, false),
      (true, false),
      (false, true),
      (true, true),
    ]) {
      final how = [
        if (pruned) 'when the key of that URL was pruned before the call',
        if (!pruned) 'while the key of that URL is kept',
        if (together) 'and the parse ends in the turn the call returns',
      ].join(' ');
      testWidgets('what put stored under a URL that counts, whose parse for '
          'a widget without headers made while the call runs ends after '
          'the call, is not kept for the next loads, and that widget '
          'shows it no more, $how', (tester) async {
        final store = _RefusingStore();
        NetImageGlobals.diskCache = NetCache(
          store: store,
          client: images.network,
          clock: images.clock.now,
          memoryMaxBytes: 0,
          logLevel: LogLevel.none,
        );
        await putAndCount(tester);
        if (pruned) {
          PaintingBinding.instance.imageCache
            ..clear()
            ..clearLiveImages();
          ParsedImageCache.clear();
          NetImageRegistry.debugPruneAt = 0;
          await tester.pumpWidget(app(const NetImage(other)));
          await shownParsed(tester);
          await tester.pumpWidget(app(const SizedBox()));
          await tester.pump();
          expect(NetImageRegistry.trackedKeys, 1);
        }
        token = 'Bearer b';
        final gate = store.flushGate = Completer<void>();
        final reached = store.flushReached = Completer<void>();
        addTearDown(() {
          if (!gate.isCompleted) gate.complete();
        });
        final call = NetImage.clearAuthorized();
        await completed(tester, reached.future);
        final held = await parseHeld(tester, const Key('a'));
        store.flushGate = null;
        if (together) call.whenComplete(held.complete).ignore();
        gate.complete();
        expect(await completed(tester, call), 1);
        if (!held.isCompleted) held.complete();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        expect(ParsedImageCache.contains(NetCache.keyOf(url)), isFalse);
        // The widget loads again, from the server (without credentials).
        await shownParsed(tester);
        expect(seen(tester), [16]);
        expect(sent.last, null);
        await nextUser(tester, asks: false);
      });
    }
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

/// A [MemoryStore] whose removals fail while [refuse] is set, and whose
/// reads and listings fail while [refuseGet] and [refuseFindIds] are.
final class _RefusingStore extends CacheStore {
  final inner = MemoryStore();

  var refuse = false;
  var refuseGet = false;
  var refuseFindIds = false;

  /// When set, [flush] waits for it; [flushReached] completes when a
  /// flush comes to that wait.
  Completer<void>? flushGate;
  Completer<void>? flushReached;

  @override
  int get maxBytes => inner.maxBytes;

  @override
  int? get maxEntries => inner.maxEntries;

  @override
  Duration? get maxUnusedAge => inner.maxUnusedAge;

  @override
  Future<List<CacheEntry>> variants(String key) => inner.variants(key);

  @override
  Future<CacheEntry?> get(String id) async {
    if (refuseGet) throw StateError('The test refuses the read');
    return inner.get(id);
  }

  @override
  Future<List<CacheEntry>> entries() => inner.entries();

  @override
  Future<List<String>> findIds(bool Function(EntrySummary entry) test) async {
    if (refuseFindIds) throw StateError('The test refuses the listing');
    return inner.findIds(test);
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
    if (refuse) throw StateError('The test refuses the removal');
    await inner.remove(id);
  }

  @override
  Future<void> clear() => inner.clear();

  @override
  Future<int> totalBytes() => inner.totalBytes();

  @override
  Future<void> flush() async {
    if (flushReached case final reached? when !reached.isCompleted) {
      reached.complete();
    }
    await flushGate?.future;
    await inner.flush();
  }

  @override
  Future<void> close() => inner.close();
}

/// A format of test images (`TEST <side>`) whose parse waits for [gate].
class _GatedFormat extends NetImageFormat {
  Completer<void>? gate;
  var parses = 0;

  @override
  String get name => 'gated';

  @override
  bool canDecode(String? contentType, Uint8List head, {Uri? url}) =>
      head.length >= 4 && latin1.decode(head.sublist(0, 4)) == 'TEST';

  @override
  Future<ParsedNetImage> parse(
    Uint8List bytes, {
    List<NetImageFormatOptions> options = const [],
  }) async {
    parses++;
    await gate?.future;
    final side = double.parse(ascii.decode(bytes).split(' ')[1]);
    return _GatedImage(Size(side, side));
  }
}

class _GatedImage extends ParsedNetImage {
  _GatedImage(this.size);

  @override
  final Size size;

  @override
  Widget build(BuildContext context) => _GatedShown(size.width);

  @override
  ui.Image toImage(int width, int height) {
    final recorder = ui.PictureRecorder();
    Canvas(recorder).drawRect(
      Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
      Paint()..color = const Color(0xff00ff00),
    );
    final picture = recorder.endRecording();
    final image = picture.toImageSync(width, height);
    picture.dispose();
    return image;
  }

  @override
  void dispose() {}
}

class _GatedShown extends StatelessWidget {
  const _GatedShown(this.side);
  final double side;
  @override
  Widget build(BuildContext context) => SizedBox.square(dimension: side);
}
