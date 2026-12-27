import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:net_cache/io.dart';
import 'package:net_image/net_image.dart';
import 'package:net_image/testing.dart';

import 'animated_gif.dart';

const url = 'https://example.com/a.png';
const other = 'https://example.com/b.png';

/// Lets the fake network, the cache and the real image decoder finish.
Future<void> load(WidgetTester tester) async {
  for (var i = 0; i < 5; i++) {
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
  }
  await tester.pump();
}

/// Waits for [future] while the test's fake clock runs: the cache returns
/// to the event loop between slices of its work, on the test's timers.
Future<T> completed<T>(WidgetTester tester, Future<T> future) async {
  var done = false;
  future.whenComplete(() => done = true).ignore();
  while (!done) {
    // With a duration, so that the timers due now run.
    await tester.pump(Duration.zero);
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  }
  return future;
}

Widget app(Widget child) => Directionality(
  textDirection: TextDirection.ltr,
  child: MediaQuery(
    data: const MediaQueryData(size: Size(400, 800)),
    child: Center(child: child),
  ),
);

ui.Image? shown(WidgetTester tester) {
  final finder = find.byType(RawImage);
  if (finder.evaluate().isEmpty) return null;
  return tester.widget<RawImage>(finder.last).image;
}

void main() {
  late FakeNetImage images;

  setUp(() {
    images = FakeNetImage()..image(url, bytes: FakeNetImage.solidPng(40, 20));
    NetImage.debugOverride = images;
  });

  tearDown(() => NetImage.debugOverride = null);

  group('loading', () {
    testWidgets('shows the image and reports the source', (tester) async {
      final sources = <NetImageSource>[];
      await tester.pumpWidget(
        app(NetImage(url, onLoad: (info) => sources.add(info.source))),
      );
      await load(tester);
      expect(shown(tester)?.width, 40);
      expect(sources, [NetImageSource.network]);
      await tester.pumpAndSettle();
    });

    testWidgets('a decoded image appears in the first frame', (tester) async {
      await tester.pumpWidget(app(const NetImage(url, width: 40, height: 20)));
      await load(tester);
      await tester.pumpWidget(app(const SizedBox()));
      final sources = <NetImageSource>[];
      await tester.pumpWidget(
        app(
          NetImage(
            url,
            width: 40,
            height: 20,
            onLoad: (info) => sources.add(info.source),
          ),
        ),
      );
      expect(shown(tester), isNotNull);
      expect(find.byType(FadeTransition), findsNothing);
      expect(sources, [NetImageSource.memory]);
      expect(images.requests(), 1);
    });

    testWidgets('rebuilding does not load again', (tester) async {
      Widget build() =>
          app(NetImage(url, headersBuilder: () async => {'x-token': 'a'}));
      await tester.pumpWidget(build());
      await load(tester);
      final first = shown(tester);
      await tester.pumpWidget(build());
      await tester.pump();
      expect(shown(tester), same(first));
      expect(images.requests(), 1);
    });

    testWidgets('a stored image is shown without the network', (tester) async {
      await tester.pumpWidget(app(const NetImage(url)));
      await load(tester);
      NetImage.debugOverride = images; // Empties the ImageCache.
      final sources = <NetImageSource>[];
      await tester.pumpWidget(app(const SizedBox()));
      await tester.pumpWidget(
        app(NetImage(url, onLoad: (info) => sources.add(info.source))),
      );
      await load(tester);
      expect(sources, [NetImageSource.cache]);
      expect(images.requests(), 1);
    });

    // 720 KB: the cache would store a body of 512 KB or more that came in
    // one chunk in slices on timers, which these tests do not run; the
    // fake sends it in parts, as a network does.
    testWidgets('a large image leaves no timer in a test that pumps without '
        'a duration', (tester) async {
      images.image(url, bytes: FakeNetImage.solidPng(600, 300));
      await tester.pumpWidget(app(const NetImage(url)));
      await load(tester);
      expect(shown(tester)?.width, 600);
      // The test ends here: a timer left behind would fail it.
    });

    testWidgets('a large image is shown again from the cache in a test that '
        'pumps without a duration', (tester) async {
      images.image(url, bytes: FakeNetImage.solidPng(600, 300));
      await tester.pumpWidget(app(const NetImage(url)));
      await load(tester);
      NetImage.debugOverride = images; // Empties the ImageCache.
      final sources = <NetImageSource>[];
      await tester.pumpWidget(app(const SizedBox()));
      await tester.pumpWidget(
        app(NetImage(url, onLoad: (info) => sources.add(info.source))),
      );
      await load(tester);
      expect(sources, [NetImageSource.cache]);
      expect(images.requests(), 1);
    });
  });

  testWidgets('a body of 5 MB in one chunk is stored after one '
      'pump(Duration.zero), with the timers of the cache left on', (
    tester,
  ) async {
    var requests = 0;
    final cache = NetCache(
      store: MemoryStore(maxBytes: 16 << 20),
      client: MockClient((request) async {
        requests++;
        return http.Response.bytes(
          Uint8List(5 << 20),
          200,
          headers: {'cache-control': 'max-age=3600'},
        );
      }),
      logLevel: LogLevel.none,
    );
    final address = Uri.parse('https://example.com/large.bin');
    // The response ends with no pump.
    expect(await cache.getBytes(address), hasLength(5 << 20));
    // A method of the cache waits for the body to be stored. Not awaited
    // here: without the pump below it would not end, and this test would
    // only fail at its timeout.
    int? count;
    unawaited(cache.count().then((n) => count = n));
    await tester.pump();
    expect(count, isNull, reason: 'stored on timers, which did not run');
    // One pump with a duration runs every slice of the store of the body,
    // however many there are.
    await tester.pump(Duration.zero);
    expect(count, 1);
    final again = await cache.get(address);
    expect(again.cacheInfo.source, CacheSource.cache);
    expect(requests, 1);
    await cache.close();
    // The test ends here: a timer left behind would fail it.
  });

  group('after runCacheWorkWithoutTimers', () {
    setUp(runCacheWorkWithoutTimers);
    tearDown(runCacheWorkWithTimers);

    testWidgets('a client that sends a large image in one chunk leaves no '
        'timer, and the image is shown again from the cache, with pumps '
        'that give no time', (tester) async {
      final bytes = FakeNetImage.solidPng(600, 300);
      expect(bytes.length, greaterThan(512 * 1024));
      // The widget uses the cache below, with a client of the test's own.
      NetImage.debugOverride = null;
      var requests = 0;
      final cache = NetCache(
        store: MemoryStore(maxBytes: 16 << 20),
        client: MockClient((request) async {
          requests++;
          return http.Response.bytes(
            bytes,
            200,
            headers: {
              'cache-control': 'max-age=3600',
              'content-type': 'image/png',
            },
          );
        }),
        logLevel: LogLevel.none,
      );
      addTearDown(cache.close);
      const url = 'https://example.com/large.png';
      await tester.pumpWidget(app(NetImage(url, cache: cache)));
      await load(tester);
      expect(shown(tester)?.width, 600);
      // The methods of the cache end with no timer: a pump that gives no
      // time is enough. (Not awaited, so that the test fails here, and not
      // at its timeout, if the body were stored on timers.)
      int? count;
      unawaited(cache.count().then((n) => count = n));
      await tester.pump();
      expect(count, 1);
      // Shown again, from the cache.
      PaintingBinding.instance.imageCache.clear();
      final sources = <NetImageSource>[];
      await tester.pumpWidget(app(const SizedBox()));
      await tester.pumpWidget(
        app(
          NetImage(
            url,
            cache: cache,
            onLoad: (info) => sources.add(info.source),
          ),
        ),
      );
      await load(tester);
      expect(sources, [NetImageSource.cache]);
      expect(requests, 1);
      // The test ends here: a timer left behind would fail it.
    });
  });

  group('errors', () {
    testWidgets('a null or invalid URL shows the error widget', (tester) async {
      for (final value in [null, '', 'not a url', 'ftp://example.com/a']) {
        final errors = <NetImageLoadException>[];
        await tester.pumpWidget(
          app(
            NetImage(
              value,
              errorBuilder: (context, error, retry) => const Text('error'),
              onError: errors.add,
            ),
          ),
        );
        await tester.pump();
        expect(find.text('error'), findsOneWidget, reason: '$value');
        expect(errors.single, isA<NetImageInvalidUrlException>());
        expect(tester.takeException(), isNull);
      }
      expect(images.requests(), 0);
    });

    testWidgets('an HTTP error goes to errorBuilder, not FlutterError', (
      tester,
    ) async {
      images.status(url, 404);
      final errors = <NetImageLoadException>[];
      await tester.pumpWidget(
        app(
          NetImage(
            url,
            errorBuilder: (context, error, retry) => Text('$error'),
            onError: errors.add,
          ),
        ),
      );
      await load(tester);
      expect(errors.single, isA<NetImageHttpStatusException>());
      expect((errors.single as NetImageHttpStatusException).statusCode, 404);
      expect(find.textContaining('404'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('retry loads the image again', (tester) async {
      images.networkError(url);
      VoidCallback? retry;
      await tester.pumpWidget(
        app(
          NetImage(
            url,
            maxRetries: 0,
            errorBuilder: (context, error, r) {
              retry = r;
              return const Text('error');
            },
          ),
        ),
      );
      await load(tester);
      expect(find.text('error'), findsOneWidget);
      images.image(url);
      retry!();
      await load(tester);
      expect(find.text('error'), findsNothing);
      expect(shown(tester), isNotNull);
    });

    testWidgets('retry after a 404 asks the server again', (tester) async {
      images.status(url, 404);
      VoidCallback? retry;
      await tester.pumpWidget(
        app(
          NetImage(
            url,
            errorBuilder: (context, error, r) {
              retry = r;
              return const Text('error');
            },
          ),
        ),
      );
      await load(tester);
      expect(find.text('error'), findsOneWidget);
      expect(images.requests(), 1);
      images.image(url);
      retry!();
      await load(tester);
      expect(images.requests(), 2);
      expect(find.text('error'), findsNothing);
      expect(shown(tester), isNotNull);
    });

    testWidgets('retry uses the headers of the latest build', (tester) async {
      images.network.on(
        url,
        (r) => r.headers['authorization'] == 'new'
            ? FakeResponse(200, body: FakeNetImage.transparentPng)
            : FakeResponse(401),
      );
      VoidCallback? retry;
      Widget build(String token) => app(
        NetImage(
          url,
          headers: {'authorization': token},
          errorBuilder: (context, error, r) {
            retry = r;
            return const Text('error');
          },
        ),
      );
      await tester.pumpWidget(build('old'));
      await load(tester);
      expect(find.text('error'), findsOneWidget);
      await tester.pumpWidget(build('new'));
      retry!();
      await load(tester);
      expect(find.text('error'), findsNothing);
      expect(shown(tester), isNotNull);
    });

    testWidgets('retryAll reloads failed images', (tester) async {
      images.networkError(url);
      await tester.pumpWidget(
        app(
          NetImage(
            url,
            maxRetries: 0,
            errorBuilder: (context, error, retry) => const Text('error'),
          ),
        ),
      );
      await load(tester);
      images.image(url);
      NetImage.retryAll();
      await load(tester);
      expect(shown(tester), isNotNull);
    });

    testWidgets('bytes that are not an image fail with a decode error', (
      tester,
    ) async {
      images.image(url, bytes: 'not an image'.codeUnits);
      final errors = <NetImageLoadException>[];
      await tester.pumpWidget(app(NetImage(url, onError: errors.add)));
      await load(tester);
      expect(errors.single, isA<NetImageDecodeException>());
      expect(images.requests(), 1);
    });

    testWidgets('put stores the validators and headers', (tester) async {
      final put = NetImage.put(
        'https://example.com/uploaded.png',
        FakeNetImage.solidPng(4, 4),
        freshFor: Duration.zero,
        contentType: 'image/png',
        etag: '"u1"',
        lastModified: 'Tue, 01 Dec 2026 00:00:00 GMT',
        headers: {'x-upload': 'yes'},
      );
      await load(tester);
      await put;
      final entry = (await images.cache.entries()).single;
      expect(entry.headers, containsPair('etag', '"u1"'));
      expect(entry.headers, containsPair('content-type', 'image/png'));
      expect(entry.headers, containsPair('x-upload', 'yes'));
      expect(entry.headers, containsPair('cache-control', 'max-age=0'));
      expect(entry.lastModified, 'Tue, 01 Dec 2026 00:00:00 GMT');
    });

    testWidgets('a stored body that cannot be decoded is downloaded again', (
      tester,
    ) async {
      final put = NetImage.put(
        url,
        'broken'.codeUnits,
        freshFor: const Duration(days: 1),
      );
      await load(tester);
      await put;
      await tester.pumpWidget(app(const NetImage(url)));
      await load(tester);
      expect(shown(tester)?.width, 40);
      expect(images.requests(), 1);
    });

    testWidgets('a provider error in a DecorationImage is not reported', (
      tester,
    ) async {
      images.status(url, 500);
      await tester.pumpWidget(
        app(
          Container(
            width: 10,
            height: 10,
            decoration: BoxDecoration(
              image: DecorationImage(image: NetImage.provider(url)),
            ),
          ),
        ),
      );
      await load(tester);
      expect(tester.takeException(), isNull);
    });
  });

  group('placeholder and progress', () {
    testWidgets('the placeholder appears after the delay, under the fade-in', (
      tester,
    ) async {
      final response = Completer<FakeResponse>();
      images.pending(url, response.future);
      await tester.pumpWidget(
        app(const NetImage(url, placeholder: Text('loading'))),
      );
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('loading'), findsNothing);
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('loading'), findsOneWidget);
      response.complete(FakeResponse(200, body: FakeNetImage.transparentPng));
      await load(tester);
      // Under the image while it fades in, then removed.
      expect(find.text('loading'), findsOneWidget);
      expect(find.byType(FadeTransition), findsOneWidget);
      await tester.pumpAndSettle();
      expect(find.text('loading'), findsNothing);
    });

    testWidgets('NetImageDefaults sets the placeholder', (tester) async {
      images.pending(url, Completer<FakeResponse>().future);
      await tester.pumpWidget(
        app(
          const NetImageDefaults(
            data: NetImageDefaultsData(
              placeholder: Text('default'),
              placeholderDelay: Duration.zero,
            ),
            child: NetImage(url),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('default'), findsOneWidget);
      await tester.pumpWidget(app(const SizedBox()));
    });

    testWidgets('loadingBuilder receives the progress', (tester) async {
      final body = StreamController<List<int>>();
      final bytes = FakeNetImage.solidPng(40, 20);
      images.network.on(
        url,
        (_) =>
            FakeResponse(200, body: body.stream, contentLength: bytes.length),
      );
      final progress = <NetImageProgress>[];
      await tester.pumpWidget(
        app(
          NetImage(
            url,
            loadingBuilder: (context, p) {
              progress.add(p);
              return const SizedBox();
            },
          ),
        ),
      );
      await load(tester);
      body.add(bytes.sublist(0, 10));
      await load(tester);
      expect(progress.last.receivedBytes, 10);
      expect(progress.last.totalBytes, bytes.length);
      body.add(bytes.sublist(10));
      await body.close();
      await load(tester);
      expect(shown(tester), isNotNull);
    });
  });

  group('cancellation', () {
    testWidgets('removing the widget cancels the download', (tester) async {
      final response = Completer<FakeResponse>();
      images.pending(url, response.future);
      await tester.pumpWidget(app(const NetImage(url)));
      await tester.pump();
      expect(images.requests(), 1);
      await tester.pumpWidget(app(const SizedBox()));
      await tester.pump();
      response.complete(
        FakeResponse(
          200,
          body: FakeNetImage.transparentPng,
          headers: {'cache-control': 'max-age=60'},
        ),
      );
      await load(tester);
      final count = images.cache.count();
      await load(tester);
      expect(await count, 0);
    });

    testWidgets('removing the widget while the body arrives cancels the '
        'download', (tester) async {
      final bytes = FakeNetImage.solidPng(400, 200);
      var cancelled = false;
      final body = StreamController<List<int>>(
        onCancel: () => cancelled = true,
      );
      addTearDown(body.close);
      images.network.on(
        url,
        (_) => FakeResponse(
          200,
          body: body.stream,
          contentLength: bytes.length,
          headers: {'cache-control': 'max-age=60'},
        ),
      );
      await tester.pumpWidget(app(const NetImage(url)));
      await load(tester);
      body.add(bytes.sublist(0, 10));
      await load(tester);
      expect(cancelled, isFalse);
      await tester.pumpWidget(app(const SizedBox()));
      await load(tester);
      expect(cancelled, isTrue);
      final count = images.cache.count();
      await load(tester);
      expect(await count, 0);
    });

    testWidgets('another widget showing the image keeps the download', (
      tester,
    ) async {
      final response = Completer<FakeResponse>();
      images.pending(url, response.future);
      await tester.pumpWidget(
        app(
          const Column(
            children: [
              NetImage(url, width: 10, height: 10),
              NetImage(url, width: 10, height: 10),
            ],
          ),
        ),
      );
      await tester.pump();
      await tester.pumpWidget(
        app(const Column(children: [NetImage(url, width: 10, height: 10)])),
      );
      response.complete(FakeResponse(200, body: FakeNetImage.transparentPng));
      await load(tester);
      expect(shown(tester), isNotNull);
      expect(images.requests(), 1);
    });
  });

  group('resizing', () {
    setUp(() => images.image(url, bytes: FakeNetImage.solidPng(400, 200)));

    testWidgets('decodes at the laid-out size', (tester) async {
      await tester.pumpWidget(app(const NetImage(url, width: 50, height: 25)));
      await load(tester);
      // 50 × 25 rounds up to 64 × 64; the image fits within it.
      expect(shown(tester)?.width, 64);
      expect(shown(tester)?.height, 32);
    });

    testWidgets('uses the constraints when no size is given', (tester) async {
      await tester.pumpWidget(
        app(const SizedBox(width: 100, height: 300, child: NetImage(url))),
      );
      await load(tester);
      expect(shown(tester)?.width, 128);
    });

    testWidgets('BoxFit.cover covers the box', (tester) async {
      await tester.pumpWidget(
        app(const NetImage(url, width: 64, height: 64, fit: BoxFit.cover)),
      );
      await load(tester);
      expect(shown(tester)?.height, 64);
      expect(shown(tester)?.width, 128);
    });

    testWidgets('never enlarges', (tester) async {
      await tester.pumpWidget(
        app(const NetImage(url, width: 1000, height: 1000)),
      );
      await load(tester);
      expect(shown(tester)?.width, 400);
    });

    testWidgets('NetImageResize.none decodes at full size', (tester) async {
      await tester.pumpWidget(
        app(
          const NetImage(
            url,
            width: 50,
            height: 25,
            resize: NetImageResize.none,
          ),
        ),
      );
      await load(tester);
      expect(shown(tester)?.width, 400);
    });

    testWidgets('another decoded size is shown while a new size decodes', (
      tester,
    ) async {
      await tester.pumpWidget(app(const NetImage(url, width: 50, height: 25)));
      await load(tester);
      await tester.pumpWidget(
        app(const NetImage(url, width: 300, height: 150, key: ValueKey(2))),
      );
      // The first frame shows the small variant instead of nothing.
      expect(shown(tester)?.width, 64);
      await load(tester);
      expect(shown(tester)?.width, 320);
    });

    testWidgets('a smaller size reuses a larger decoded image', (tester) async {
      await tester.pumpWidget(
        app(const NetImage(url, width: 300, height: 150)),
      );
      await load(tester);
      expect(shown(tester)?.width, 320);
      // Shrinking, as in a Hero flight, keeps the larger decode.
      for (final width in [250.0, 200.0, 120.0, 60.0]) {
        await tester.pumpWidget(
          app(NetImage(url, width: width, height: width / 2)),
        );
        await load(tester);
        expect(shown(tester)?.width, 320, reason: '$width');
      }
      // Growing past it decodes again.
      await tester.pumpWidget(
        app(const NetImage(url, width: 400, height: 200)),
      );
      await load(tester);
      expect(shown(tester)?.width, 400);
    });
  });

  group('updates', () {
    testWidgets('evict removes the image and reloads it', (tester) async {
      await tester.pumpWidget(app(const NetImage(url, width: 40, height: 20)));
      await load(tester);
      images.image(url, bytes: FakeNetImage.solidPng(30, 20));
      final evicting = NetImage.evict(url);
      await load(tester);
      await evicting;
      await load(tester);
      expect(images.requests(), 2);
      expect(shown(tester)?.width, 30);
    });

    testWidgets('put replaces the shown image', (tester) async {
      await tester.pumpWidget(app(const NetImage(url)));
      await load(tester);
      final putting = NetImage.put(
        url,
        FakeNetImage.solidPng(10, 10),
        freshFor: const Duration(days: 1),
      );
      await load(tester);
      await putting;
      await load(tester);
      await tester.pumpAndSettle();
      expect(shown(tester)?.width, 10);
      expect(images.requests(), 1);
    });

    testWidgets('the list given to put can be changed afterwards', (
      tester,
    ) async {
      // A cache with a disk store and its memory layer, as the default
      // cache of an app has (the fake's cache keeps everything in memory).
      NetImage.debugOverride = null;
      final original = FakeNetImage.solidPng(10, 10);
      final bytes = Uint8List.fromList(original);
      final served = await tester.runAsync(() async {
        final directory = await Directory.systemTemp.createTemp('net_image');
        final cache = NetCache(
          store: DiskStore(directory, maxBytes: 1 << 20),
          client: MockClient((request) async => http.Response('', 500)),
          logLevel: LogLevel.none,
        );
        try {
          await NetImage.put(
            url,
            bytes,
            freshFor: const Duration(days: 1),
            cache: cache,
          );
          // The app uses its list again.
          bytes.fillRange(0, bytes.length, 0);
          return await cache.getBytes(Uri.parse(url));
        } finally {
          await cache.close();
          await directory.delete(recursive: true);
        }
      });
      expect(served, original);
    });

    testWidgets('put loads the shown image once', (tester) async {
      await tester.pumpWidget(app(const NetImage(url)));
      await load(tester);
      images.cache.resetStats();
      images.clock.advance(const Duration(seconds: 1));
      final putting = NetImage.put(
        url,
        FakeNetImage.solidPng(10, 10),
        freshFor: const Duration(days: 1),
      );
      await load(tester);
      await putting;
      for (var i = 0; i < 5; i++) {
        await load(tester);
      }
      await tester.pumpAndSettle();
      expect(shown(tester)?.width, 10);
      expect(images.cache.stats.hits, 1);
    });

    testWidgets('autoUpdate follows a background revalidation', (tester) async {
      images.image(
        url,
        headers: {'cache-control': 'max-age=1, stale-while-revalidate=600'},
      );
      await tester.pumpWidget(app(const NetImage(url)));
      await load(tester);
      expect(shown(tester)?.width, 1);
      images.clock.advance(const Duration(seconds: 5));
      images.image(
        url,
        bytes: FakeNetImage.solidPng(20, 20),
        headers: {'cache-control': 'max-age=600'},
      );
      // Another widget reads the stale entry and triggers revalidation.
      NetImage.debugOverride = images;
      await tester.pumpWidget(app(const NetImage(url, key: ValueKey(2))));
      await load(tester);
      await load(tester);
      await tester.pumpAndSettle();
      expect(shown(tester)?.width, 20);
    });

    testWidgets('keepOldImageOnUrlChange keeps the old image', (tester) async {
      images.pending(other, Completer<FakeResponse>().future);
      await tester.pumpWidget(
        app(const NetImage(url, keepOldImageOnUrlChange: true)),
      );
      await load(tester);
      await tester.pumpWidget(
        app(const NetImage(other, keepOldImageOnUrlChange: true)),
      );
      await tester.pump();
      expect(shown(tester)?.width, 40);
      await tester.pumpWidget(app(const SizedBox()));
    });

    testWidgets('without keepOldImageOnUrlChange the old image goes', (
      tester,
    ) async {
      images.pending(other, Completer<FakeResponse>().future);
      await tester.pumpWidget(app(const NetImage(url)));
      await load(tester);
      await tester.pumpWidget(app(const NetImage(other)));
      await tester.pump();
      expect(shown(tester), isNull);
      await tester.pumpWidget(app(const SizedBox()));
    });
  });

  group('thumbnail', () {
    testWidgets('is shown until the image is ready', (tester) async {
      final response = Completer<FakeResponse>();
      images
        ..image(other, bytes: FakeNetImage.solidPng(4, 2))
        ..pending(url, response.future);
      await tester.pumpWidget(app(const NetImage(url, thumbnailUrl: other)));
      await load(tester);
      expect(shown(tester)?.width, 4);
      response.complete(FakeResponse(200, body: FakeNetImage.solidPng(40, 20)));
      await load(tester);
      await tester.pumpAndSettle();
      expect(shown(tester)?.width, 40);
    });

    testWidgets('stays when the image fails', (tester) async {
      images
        ..image(other, bytes: FakeNetImage.solidPng(4, 2))
        ..status(url, 404);
      final errors = <NetImageLoadException>[];
      await tester.pumpWidget(
        app(
          NetImage(
            url,
            thumbnailUrl: other,
            onError: errors.add,
            errorBuilder: (context, error, retry) => const Text('error'),
          ),
        ),
      );
      await load(tester);
      expect(errors, hasLength(1));
      expect(find.text('error'), findsNothing);
      expect(shown(tester)?.width, 4);
    });
  });

  group('API', () {
    testWidgets('prefetch stores without decoding', (tester) async {
      final done = NetImage.prefetch(url);
      await load(tester);
      expect(await done, isTrue);
      expect(images.requests(), 1);
      await tester.pumpWidget(app(const NetImage(url)));
      await load(tester);
      expect(images.requests(), 1);
    });

    testWidgets('prefetch reports failures and never throws', (tester) async {
      final errors = <NetImageLoadException>[];
      NetImage.configure(onError: errors.add);
      addTearDown(NetImage.resetConfiguration);
      images.status(url, 404);
      final missing = NetImage.prefetch(url);
      final invalid = NetImage.prefetch('not a url');
      await load(tester);
      expect(await missing, isFalse);
      expect(await invalid, isFalse);
      expect(errors, [
        isA<NetImageInvalidUrlException>(),
        isA<NetImageHttpStatusException>(),
      ]);
    });

    testWidgets('prefetch is true when a fresh image is stored', (
      tester,
    ) async {
      final first = NetImage.prefetch(url);
      await load(tester);
      expect(await first, isTrue);
      final second = NetImage.prefetch(url);
      await load(tester);
      expect(await second, isTrue);
      expect(images.requests(), 1);
    });

    testWidgets('clearAll empties the cache', (tester) async {
      await tester.pumpWidget(app(const NetImage(url)));
      await load(tester);
      final clearing = NetImage.clearAll();
      await load(tester);
      await clearing;
      await load(tester);
      expect(images.requests(), 2);
    });

    testWidgets('keys compare by value', (tester) async {
      const a = NetImageProvider(url, resize: NetImageResize.exact(width: 10));
      final b = NetImageProvider(
        url,
        resize: const NetImageResize.exact(width: 10),
        headers: {'a': 'b'},
        headersBuilder: () async => {},
      );
      const config = ImageConfiguration(devicePixelRatio: 2);
      expect(a.keyFor(config), b.keyFor(config));
      expect(
        a.keyFor(config),
        isNot(const NetImageProvider(url, animate: false).keyFor(config)),
      );
      expect(
        a.keyFor(config),
        isNot(a.keyFor(const ImageConfiguration(devicePixelRatio: 3))),
      );
    });
  });

  group('more', () {
    testWidgets('the replaced image is released', (tester) async {
      images.image(other, bytes: FakeNetImage.solidPng(30, 30));
      await tester.pumpWidget(
        app(const NetImage(url, keepOldImageOnUrlChange: true)),
      );
      await load(tester);
      final old = shown(tester)!;
      await tester.pumpWidget(
        app(const NetImage(other, keepOldImageOnUrlChange: true)),
      );
      await load(tester);
      await tester.pumpAndSettle();
      expect(shown(tester)?.width, 30);
      expect(old.debugDisposed, isTrue);
    });

    testWidgets('animate: false keeps the first frame', (tester) async {
      images.image(url, bytes: animatedGif);
      await tester.pumpWidget(app(const NetImage(url, animate: false)));
      await load(tester);
      final first = shown(tester);
      expect(first, isNotNull);
      await tester.pump(const Duration(milliseconds: 300));
      await load(tester);
      expect(shown(tester), same(first));
    });

    testWidgets('an animated image plays', (tester) async {
      images.image(url, bytes: animatedGif);
      await tester.pumpWidget(app(const NetImage(url)));
      await load(tester);
      final first = shown(tester);
      await tester.pump(const Duration(milliseconds: 150));
      await load(tester);
      expect(shown(tester), isNot(same(first)));
      await tester.pumpWidget(app(const SizedBox()));
    });

    testWidgets('failed images are retried when the app resumes', (
      tester,
    ) async {
      images.networkError(url);
      await tester.pumpWidget(
        app(
          NetImage(
            url,
            maxRetries: 0,
            errorBuilder: (context, error, retry) => const Text('error'),
          ),
        ),
      );
      await load(tester);
      expect(find.text('error'), findsOneWidget);
      images.image(url);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await load(tester);
      expect(find.text('error'), findsNothing);
    });

    testWidgets('refresh revalidates and shows a changed image', (
      tester,
    ) async {
      images.image(
        url,
        headers: {'cache-control': 'max-age=600', 'etag': '"1"'},
      );
      await tester.pumpWidget(app(const NetImage(url)));
      await load(tester);
      images.image(
        url,
        bytes: FakeNetImage.solidPng(12, 12),
        headers: {'cache-control': 'max-age=600', 'etag': '"2"'},
      );
      final refreshing = NetImage.refresh(url);
      await load(tester);
      await refreshing;
      await load(tester);
      await tester.pumpAndSettle();
      expect(shown(tester)?.width, 12);
      expect(images.network.last()?.headers['if-none-match'], '"1"');
    });

    testWidgets('a failed refresh keeps the image and calls only onError', (
      tester,
    ) async {
      images.image(
        url,
        headers: {'cache-control': 'max-age=600', 'etag': '"1"'},
      );
      final errors = <NetImageLoadException>[];
      await tester.pumpWidget(
        app(
          NetImage(
            url,
            maxRetries: 0,
            onError: errors.add,
            errorBuilder: (context, error, retry) => const Text('error'),
          ),
        ),
      );
      await load(tester);
      expect(shown(tester), isNotNull);
      images.networkError(url);
      await NetImage.refresh(url);
      await load(tester);
      await tester.pumpAndSettle();
      expect(shown(tester), isNotNull);
      expect(find.text('error'), findsNothing);
      expect(errors, [isA<NetImageNetworkException>()]);
    });

    testWidgets('a Hero shows the image in every frame', (tester) async {
      final navigator = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        WidgetsApp(
          navigatorKey: navigator,
          color: const Color(0xff000000),
          pageRouteBuilder: <T>(settings, builder) => PageRouteBuilder<T>(
            settings: settings,
            pageBuilder: (context, _, _) => builder(context),
          ),
          home: const Center(
            child: Hero(tag: 'a', child: NetImage(url, width: 40, height: 20)),
          ),
        ),
      );
      await load(tester);
      navigator.currentState!.push(
        PageRouteBuilder<void>(
          transitionDuration: const Duration(milliseconds: 300),
          pageBuilder: (context, _, _) => const Center(
            child: Hero(
              tag: 'a',
              child: NetImage(url, width: 300, height: 150),
            ),
          ),
        ),
      );
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 50));
        expect(find.byType(RawImage), findsWidgets, reason: 'frame $i');
      }
      await load(tester);
      await tester.pumpAndSettle();
    });
  });

  group('configuration and callbacks', () {
    tearDown(NetImage.resetConfiguration);

    testWidgets('configure sets the client of every request', (tester) async {
      final seen = <Uri>[];
      final png = FakeNetImage.solidPng(8, 8);
      NetImage.configure(
        client: MockClient((request) async {
          seen.add(request.url);
          return http.Response.bytes(
            png,
            200,
            headers: {'cache-control': 'max-age=60'},
          );
        }),
      );
      await tester.pumpWidget(app(const NetImage(other)));
      await load(tester);
      expect(seen, [Uri.parse(other)]);
      expect(shown(tester)?.width, 8);
      expect(images.requests(), 0);
    });

    test('configure ignores the sizes once the default cache exists', () {
      final logs = <String>[];
      NetImage.configure(onLog: (record) => logs.add(record.message));
      final cache = NetImage.memoryCache;
      NetImage.configure(memoryCacheBytes: 1024);
      expect(logs.single, contains('ignored'));
      expect(cache.memoryMaxBytes, 32 * 1024 * 1024);
      expect(identical(NetImage.memoryCache, cache), isTrue);
    });

    testWidgets('an HTTP error is logged at info, a bad body at warning', (
      tester,
    ) async {
      final records = <NetLogRecord>[];
      NetImage.configure(logLevel: LogLevel.debug, onLog: records.add);
      images
        ..status(url, 404)
        ..image('https://example.com/text', bytes: [1, 2, 3]);
      await tester.pumpWidget(
        app(
          Column(
            children: [
              NetImage(url, errorBuilder: (_, _, _) => const Text('a')),
              NetImage(
                'https://example.com/text',
                errorBuilder: (_, _, _) => const Text('b'),
              ),
            ],
          ),
        ),
      );
      await load(tester);
      final failures = records.where((r) => r.package == 'net_image');
      final http = failures.singleWhere(
        (r) => r.error is NetImageHttpStatusException,
      );
      expect(http.level, LogLevel.info);
      final decode = failures.singleWhere(
        (r) => r.error is NetImageDecodeException,
      );
      expect(decode.level, LogLevel.warning);
    });

    test('log settings changed later apply to the default caches', () async {
      final records = <NetLogRecord>[];
      final cache = NetImage.memoryCache;
      NetImage.configure(logLevel: LogLevel.debug, onLog: records.add);
      await cache.prefetch(Uri.parse('ftp://example.com/a.png'));
      expect(records, isNotEmpty);
      expect(records.map((r) => r.package), contains('net_cache'));
      NetImage.configure(logLevel: LogLevel.none);
      records.clear();
      await cache.prefetch(Uri.parse('ftp://example.com/a.png'));
      expect(records, isEmpty);
    });

    testWidgets('configure sets onError for images without one', (
      tester,
    ) async {
      final errors = <NetImageLoadException>[];
      NetImage.configure(onError: errors.add);
      images.status(url, 500);
      await tester.pumpWidget(app(const NetImage(url)));
      await load(tester);
      expect(errors.single, isA<NetImageHttpStatusException>());
    });

    testWidgets('onLoad gives the cache metadata', (tester) async {
      final loads = <NetImageLoadInfo>[];
      await tester.pumpWidget(app(NetImage(url, onLoad: loads.add)));
      await load(tester);
      expect(loads.single.source, NetImageSource.network);
      expect(loads.single.cacheInfo?.source, CacheSource.network);
      expect(loads.single.cacheInfo?.isStored, isTrue);
      expect(loads.single.isHtmlElement, isFalse);
      await tester.pumpAndSettle();
    });

    testWidgets('a stale image is reported as stale', (tester) async {
      images.image(
        url,
        bytes: FakeNetImage.solidPng(40, 20),
        headers: const {'cache-control': 'max-age=60'},
      );
      await tester.pumpWidget(app(const NetImage(url)));
      await load(tester);
      await tester.pumpWidget(app(const SizedBox()));
      NetImage.debugOverride = images; // Empties the ImageCache.
      images.clock.advance(const Duration(minutes: 5));
      images.offline = true;
      final loads = <NetImageLoadInfo>[];
      await tester.pumpWidget(app(NetImage(url, onLoad: loads.add)));
      await load(tester);
      expect(loads.single.source, NetImageSource.stale);
      expect(loads.single.cacheInfo?.staleReason, StaleReason.offline);
    });

    testWidgets('placeholderDelay sets when the placeholder appears', (
      tester,
    ) async {
      images.pending(url, Completer<FakeResponse>().future);
      await tester.pumpWidget(
        app(
          const NetImage(
            url,
            placeholder: Text('loading'),
            placeholderDelay: Duration(milliseconds: 500),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('loading'), findsNothing);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('loading'), findsOneWidget);
      await tester.pumpWidget(app(const SizedBox()));
    });

    testWidgets('an image from the network fades in, a stored one does not', (
      tester,
    ) async {
      await tester.pumpWidget(app(const NetImage(url)));
      await load(tester);
      expect(find.byType(FadeTransition), findsOneWidget);
      await tester.pumpAndSettle();
      await tester.pumpWidget(app(const SizedBox()));
      NetImage.debugOverride = images; // Empties the ImageCache.
      await tester.pumpWidget(app(const NetImage(url)));
      await load(tester);
      expect(shown(tester), isNotNull);
      expect(find.byType(FadeTransition), findsNothing);
    });

    testWidgets('fadeIn: always fades a stored image', (tester) async {
      await tester.pumpWidget(app(const NetImage(url)));
      await load(tester);
      await tester.pumpAndSettle();
      await tester.pumpWidget(app(const SizedBox()));
      NetImage.debugOverride = images; // Empties the ImageCache.
      await tester.pumpWidget(
        app(const NetImage(url, fadeIn: NetImageFadeIn.always)),
      );
      await load(tester);
      expect(find.byType(FadeTransition), findsOneWidget);
      await tester.pumpAndSettle();
    });

    testWidgets('clearAuthorized removes and reloads authorized images', (
      tester,
    ) async {
      images.image(other, bytes: FakeNetImage.solidPng(8, 8));
      Widget screen(String user) => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          NetImage(url, headers: {'authorization': user}),
          const NetImage(other),
        ],
      );
      await tester.pumpWidget(app(screen('Bearer a')));
      await load(tester);
      await tester.pumpAndSettle();
      expect(await completed(tester, NetImage.clearAuthorized()), 1);
      // The headers of the next user (those of before the call are not
      // sent again).
      await tester.pumpWidget(app(screen('Bearer b')));
      await load(tester);
      await tester.pumpAndSettle();
      expect(images.requests(url), 2);
      expect(images.requests(other), 1);
      expect(await images.cache.contains(other), isTrue);
    });

    testWidgets('precache tells whether the image loaded', (tester) async {
      images.status(other, 404);
      late BuildContext context;
      await tester.pumpWidget(
        app(
          Builder(
            builder: (c) {
              context = c;
              return const SizedBox();
            },
          ),
        ),
      );
      final ok = NetImage.precache(context, url);
      final missing = NetImage.precache(context, other);
      final invalid = NetImage.precache(context, 'not a url');
      await load(tester);
      expect(await ok, isTrue);
      expect(await missing, isFalse);
      expect(await invalid, isFalse);
    });

    testWidgets('a downloaded body that cannot be decoded is not kept', (
      tester,
    ) async {
      images.image(url, bytes: 'not an image'.codeUnits);
      await tester.pumpWidget(app(const NetImage(url)));
      await load(tester);
      expect(await images.cache.contains(url), isFalse);
    });

    testWidgets('a cache passed to the widget wins over mode', (tester) async {
      final own = FakeNetImage()
        ..image(url, bytes: FakeNetImage.solidPng(6, 6));
      final logs = <String>[];
      NetImage.configure(onLog: (record) => logs.add(record.message));
      NetImage.debugOverride = null;
      await tester.pumpWidget(
        app(NetImage(url, cache: own.cache, mode: NetImageMode.none)),
      );
      await load(tester);
      expect(shown(tester)?.width, 6);
      expect(own.requests(), 1);
      expect(await own.cache.contains(url), isTrue);
      expect(logs, contains(contains('both cache and mode are set')));
      await tester.pumpAndSettle();
    });
  });

  group('a cache made outside the test works with pumps only', () {
    // The fake of setUp is made outside the fake clock of its test, as in
    // the README; this one is used by two tests, one fake clock after
    // another.
    final shared = FakeNetImage()
      ..image(url)
      ..image(other);

    // Reads [target], then reads it again and counts the entries, without
    // real time (tester.runAsync) and without time on the fake clock.
    Future<void> use(WidgetTester tester, NetCache cache, String target) async {
      var first = false;
      var second = false;
      var count = -1;
      unawaited(cache.getBytes(Uri.parse(target)).then((_) => first = true));
      await tester.pump();
      expect(first, isTrue);
      unawaited(cache.getBytes(Uri.parse(target)).then((_) => second = true));
      unawaited(cache.count().then((entries) => count = entries));
      await tester.pump();
      expect(second, isTrue);
      expect(count, greaterThan(0));
    }

    testWidgets('made in setUp', (tester) => use(tester, images.cache, url));

    testWidgets(
      'used by a first test',
      (tester) => use(tester, shared.cache, url),
    );

    testWidgets(
      'and by a second one',
      (tester) => use(tester, shared.cache, other),
    );
  });

  group('isDiskAvailable', () {
    test('is false for a memory cache', () async {
      final cache = NetCache();
      addTearDown(cache.close);
      expect(await NetImage.isDiskAvailable(cache: cache), isFalse);
    });

    test(
      'is true for a disk store that opened, false when it fell back',
      () async {
        final dir = await Directory.systemTemp.createTemp('net_image_test');
        addTearDown(() => dir.delete(recursive: true));
        final first = NetCache(store: DiskStore(dir, maxBytes: 1 << 20));
        addTearDown(first.close);
        expect(await NetImage.isDiskAvailable(cache: first), isTrue);
        final second = NetCache(
          store: DiskStore(dir, maxBytes: 1 << 20, fallbackToMemory: true),
        );
        addTearDown(second.close);
        expect(await NetImage.isDiskAvailable(cache: second), isFalse);
      },
    );
  });
}
