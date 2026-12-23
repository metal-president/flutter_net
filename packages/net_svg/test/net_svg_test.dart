import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:net_image/net_image.dart';
import 'package:net_image/testing.dart';
import 'package:net_svg/net_svg.dart';
import 'package:net_svg/src/gunzip_io.dart';

const url = 'https://example.com/icon';
const png = 'https://example.com/photo';

const icon =
    '<svg xmlns="http://www.w3.org/2000/svg" width="24" height="12" '
    'viewBox="0 0 24 12"><rect width="24" height="12" fill="#ff0000"/></svg>';

/// [icon] compressed with gzip (svgz).
final iconGzip = Uint8List.fromList(const [
  31,
  139,
  8,
  0,
  0,
  0,
  0,
  0,
  2,
  255,
  117,
  140,
  73,
  14,
  131,
  48,
  12,
  0,
  191,
  98,
  153,
  59,
  54,
  41,
  167,
  42,
  206,
  129,
  175,
  208,
  108,
  82,
  90,
  16,
  88,
  152,
  231,
  55,
  125,
  64,
  175,
  163,
  153,
  241,
  231,
  149,
  225,
  126,
  183,
  207,
  41,
  88,
  84,
  247,
  39,
  145,
  153,
  141,
  246,
  24,
  183,
  35,
  147,
  99,
  102,
  234,
  6,
  130,
  213,
  151,
  22,
  65,
  55,
  35,
  148,
  88,
  115,
  81,
  193,
  201,
  33,
  92,
  53,
  218,
  178,
  221,
  130,
  12,
  12,
  110,
  134,
  206,
  130,
  63,
  226,
  170,
  255,
  130,
  84,
  91,
  19,
  28,
  82,
  234,
  103,
  70,
  10,
  254,
  183,
  15,
  95,
  134,
  104,
  77,
  255,
  134,
  0,
  0,
  0,
]);

/// Lets the fake network, the cache, the SVG parser and the image decoder
/// finish.
Future<void> load(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump();
    await tester.runAsync(
      // Decoding raster images takes longer in a browser.
      () => Future<void>.delayed(Duration(milliseconds: kIsWeb ? 200 : 20)),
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

/// The SVG drawn by `NetImage`.
final drawn = find.byWidgetPredicate(
  (w) =>
      w is CustomPaint && w.painter.runtimeType.toString() == '_PicturePainter',
);

// Tests with `skip: kIsWeb` decode raster images (or use dart:io), which
// does not finish in widget tests in a browser; the SVG paths run there.
void main() {
  late FakeNetImage images;

  setUp(() {
    images = FakeNetImage()..image(png, bytes: FakeNetImage.solidPng(8, 8));
    NetImage.debugOverride = images;
    NetImage.configure(formats: [svgFormat]);
  });

  tearDown(() {
    NetImage.debugOverride = null;
    NetImage.resetConfiguration();
  });

  void serve(String body, {String? contentType = 'image/svg+xml'}) =>
      images.image(
        url,
        bytes: utf8.encode(body),
        headers: {
          'cache-control': 'max-age=3600',
          'content-type': ?contentType,
        },
      );

  Future<void> show(WidgetTester tester, Widget image) async {
    await tester.pumpWidget(app(image));
    await load(tester);
  }

  testWidgets('an SVG response is drawn as a vector', (tester) async {
    serve(icon);
    NetImageLoadInfo? info;
    await show(tester, NetImage(url, width: 48, onLoad: (i) => info = i));
    expect(drawn, findsOneWidget);
    expect(find.byType(RawImage), findsNothing);
    expect(info?.format, 'svg');
    expect(tester.getSize(find.byType(NetImage)), const Size(48, 24));
  });

  testWidgets('without the format, the error says how to add it', (
    tester,
  ) async {
    NetImage.configure(formats: []);
    serve(icon);
    final errors = <NetImageLoadException>[];
    await show(tester, NetImage(url, onError: errors.add));
    expect(errors.single, isA<NetImageDecodeException>());
    expect(errors.single.message, contains('net_svg'));
  });

  testWidgets('an SVG with a wrong Content-Type is still SVG', (tester) async {
    serve(
      '<?xml version="1.0"?>\n<!-- ${'comment ' * 300} -->\n$icon',
      contentType: 'text/plain',
    );
    await show(tester, const NetImage(url));
    expect(drawn, findsOneWidget);
  });

  testWidgets('a PNG sent as image/svg+xml is shown as an image', (
    tester,
  ) async {
    images.image(
      url,
      bytes: FakeNetImage.solidPng(8, 8),
      headers: const {'content-type': 'image/svg+xml'},
    );
    await show(tester, const NetImage(url));
    expect(drawn, findsNothing);
    expect(find.byType(RawImage), findsOneWidget);
  }, skip: kIsWeb);

  testWidgets('shown again without flicker, from the parsed SVG', (
    tester,
  ) async {
    serve(icon);
    await show(tester, const NetImage(url));
    await tester.pumpWidget(app(const SizedBox()));
    PaintingBinding.instance.imageCache.clear();
    NetImageLoadInfo? info;
    await tester.pumpWidget(app(NetImage(url, onLoad: (i) => info = i)));
    expect(drawn, findsOneWidget);
    expect(info?.source, NetImageSource.memory);
  });

  testWidgets('a Hero flight shows the SVG in its first frame', (tester) async {
    serve(icon);
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      WidgetsApp(
        navigatorKey: navigator,
        color: const Color(0xffffffff),
        pageRouteBuilder: <T>(settings, builder) => PageRouteBuilder<T>(
          settings: settings,
          pageBuilder: (context, _, _) => builder(context),
        ),
        home: const Center(
          child: Hero(tag: 'icon', child: NetImage(url, width: 24, height: 12)),
        ),
      ),
    );
    await load(tester);
    expect(drawn, findsOneWidget);
    navigator.currentState!.push(
      PageRouteBuilder<void>(
        transitionDuration: const Duration(milliseconds: 300),
        pageBuilder: (context, _, _) => const Align(
          alignment: Alignment.topLeft,
          child: Hero(tag: 'icon', child: NetImage(url, width: 96, height: 48)),
        ),
      ),
    );
    // The flight starts with the next frame, and shows the image at once.
    await tester.pump();
    await tester.pump();
    expect(drawn, findsWidgets);
    await tester.pump(const Duration(milliseconds: 100));
    expect(drawn, findsWidgets);
    await tester.pump(const Duration(milliseconds: 300));
    expect(drawn, findsWidgets);
  });

  testWidgets('evict and clearAuthorized drop the parsed SVG', (tester) async {
    images.network.on(
      url,
      (_) => FakeResponse(
        200,
        body: utf8.encode(icon),
        headers: const {
          'cache-control': 'max-age=3600',
          'content-type': 'image/svg+xml',
        },
      ),
    );
    await show(
      tester,
      const NetImage(url, headers: {'authorization': 'Bearer a'}),
    );
    expect(drawn, findsOneWidget);
    await completed(tester, NetImage.clearAuthorized());
    await load(tester);
    // Fixed headers of before the sign-out load nothing; those of the next
    // user load the image again.
    expect(images.requests(url), 1);
    await show(
      tester,
      const NetImage(url, headers: {'authorization': 'Bearer b'}),
    );
    expect(images.requests(url), 2);
    await NetImage.evict(url);
    await load(tester);
    expect(images.requests(url), 3);
    expect(drawn, findsOneWidget);
  });

  testWidgets('a broken SVG is a decode error', (tester) async {
    serve('<svg xmlns="http://www.w3.org/2000/svg"><rect');
    final errors = <NetImageLoadException>[];
    await show(tester, NetImage(url, onError: errors.add));
    expect(errors.single, isA<NetImageDecodeException>());
    expect(await images.cache.contains(url), isFalse);
  });

  testWidgets('external references are not loaded', (tester) async {
    const external = 'https://example.com/external.png';
    images.image(external, bytes: FakeNetImage.solidPng(4, 4));
    serve(
      '<svg xmlns="http://www.w3.org/2000/svg" '
      'xmlns:xlink="http://www.w3.org/1999/xlink" width="10" height="10">'
      '<image href="$external" width="10" height="10"/>'
      '<image xlink:href="$external" width="10" height="10"/>'
      '<use href="$external#a"/></svg>',
    );
    await show(tester, const NetImage(url));
    expect(drawn, findsOneWidget);
    expect(images.requests(external), 0);
  });

  testWidgets('color is applied as a color filter', (tester) async {
    serve(icon);
    await show(tester, const NetImage(url, color: Color(0xff0000ff)));
    final filtered = tester.widget<ColorFiltered>(find.byType(ColorFiltered));
    expect(
      filtered.colorFilter,
      const ColorFilter.mode(Color(0xff0000ff), BlendMode.srcIn),
    );
  });

  testWidgets('keepOldImageOnUrlChange keeps the SVG while a PNG loads', (
    tester,
  ) async {
    serve(icon);
    await show(
      tester,
      const NetImage(url, width: 24, height: 12, keepOldImageOnUrlChange: true),
    );
    expect(drawn, findsOneWidget);
    await tester.pumpWidget(
      app(
        const NetImage(
          png,
          width: 24,
          height: 12,
          keepOldImageOnUrlChange: true,
        ),
      ),
    );
    expect(drawn, findsOneWidget);
    await load(tester);
    await tester.pump(const Duration(seconds: 1));
    expect(drawn, findsNothing);
    expect(find.byType(RawImage), findsOneWidget);
  }, skip: kIsWeb);

  testWidgets('an SVG replaced by a PNG on the server shows the PNG', (
    tester,
  ) async {
    serve(icon);
    await show(tester, const NetImage(url));
    expect(drawn, findsOneWidget);
    await NetImage.put(
      url,
      FakeNetImage.solidPng(8, 8),
      freshFor: const Duration(hours: 1),
      contentType: 'image/png',
    );
    await load(tester);
    await tester.pump(const Duration(seconds: 1));
    expect(drawn, findsNothing);
    expect(find.byType(RawImage), findsOneWidget);
  }, skip: kIsWeb);

  testWidgets('the default size goes on the root element only', (tester) async {
    serve(
      '<!-- <svg> in a comment -->'
      '<svg xmlns="http://www.w3.org/2000/svg" data-x="a>b" '
      'viewBox="0 0 24 12"><rect width="24" height="12"/></svg>',
    );
    ImageInfo? info;
    final stream = const NetImageProvider(url)
        .resolve(const ImageConfiguration(devicePixelRatio: 1));
    final listener = ImageStreamListener((i, _) => info = i);
    stream.addListener(listener);
    await load(tester);
    stream.removeListener(listener);
    expect((info?.image.width, info?.image.height), (24, 12));
  });

  testWidgets('bodies larger than maxBytes fail to decode', (tester) async {
    NetImage.configure(formats: [const SvgFormat(maxBytes: 100)]);
    serve(icon);
    final errors = <NetImageLoadException>[];
    await show(tester, NetImage(url, onError: errors.add));
    final error = errors.single as NetImageDecodeException;
    expect(error.cause, isA<SvgFormatException>());
  });

  group('svgz', () {
    void serveGzip(
      Uint8List body, {
      String path = url,
      String? contentType = 'image/svg+xml',
    }) => images.image(
      path,
      bytes: body,
      headers: {'cache-control': 'max-age=3600', 'content-type': ?contentType},
    );

    testWidgets('with Content-Type image/svg+xml is drawn', (tester) async {
      serveGzip(iconGzip);
      await show(tester, const NetImage(url));
      expect(drawn, findsOneWidget);
      expect(tester.getSize(find.byType(NetImage)), const Size(24, 12));
    });

    testWidgets('with a .svgz path is drawn whatever the Content-Type', (
      tester,
    ) async {
      const svgz = 'https://example.com/icon.svgz?v=1';
      serveGzip(iconGzip, path: svgz, contentType: 'application/octet-stream');
      await show(tester, const NetImage(svgz));
      expect(drawn, findsOneWidget);
    });

    testWidgets('a gzip body that is not said to be SVG is not taken', (
      tester,
    ) async {
      serveGzip(iconGzip, contentType: 'application/octet-stream');
      final errors = <NetImageLoadException>[];
      await show(tester, NetImage(url, onError: errors.add));
      expect(drawn, findsNothing);
      expect(errors.single, isA<NetImageDecodeException>());
      expect(
        (errors.single as NetImageDecodeException).cause,
        isNot(isA<SvgFormatException>()),
      );
    }, skip: kIsWeb);

    testWidgets('fails once the decompressed body passes maxBytes', (
      tester,
    ) async {
      NetImage.configure(formats: [const SvgFormat(maxBytes: 100)]);
      serveGzip(iconGzip);
      final errors = <NetImageLoadException>[];
      await show(tester, NetImage(url, onError: errors.add));
      final error = errors.single as NetImageDecodeException;
      expect(error.cause, isA<SvgFormatException>());
      expect(error.cause.toString(), contains('maxBytes'));
    });

    testWidgets('a large body is decompressed within the limit', (
      tester,
    ) async {
      // About 1 MB of zeros compresses to about 1 KB.
      final padded = gzip.encode([
        ...utf8.encode(icon.replaceFirst('</svg>', '<!--')),
        ...List.filled(1 << 20, 0x20),
        ...utf8.encode('--></svg>'),
      ]);
      NetImage.configure(formats: [const SvgFormat(maxBytes: 512 * 1024)]);
      serveGzip(Uint8List.fromList(padded));
      final errors = <NetImageLoadException>[];
      await show(tester, NetImage(url, onError: errors.add));
      expect(
        (errors.single as NetImageDecodeException).cause,
        isA<SvgFormatException>(),
      );
    }, skip: kIsWeb);

    testWidgets('a decompressed body that is not SVG fails', (tester) async {
      serveGzip(Uint8List.fromList(gzip.encode(utf8.encode('hello'))));
      final errors = <NetImageLoadException>[];
      await show(tester, NetImage(url, onError: errors.add));
      final error = errors.single as NetImageDecodeException;
      expect(error.cause.toString(), contains('not SVG'));
    }, skip: kIsWeb);

    testWidgets('a body cut off near its end fails', (tester) async {
      serveGzip(Uint8List.fromList(iconGzip.sublist(0, iconGzip.length - 3)));
      final errors = <NetImageLoadException>[];
      await show(tester, NetImage(url, onError: errors.add));
      final error = errors.single as NetImageDecodeException;
      expect(error.cause, isA<SvgFormatException>());
    });

    testWidgets('a damaged body fails', (tester) async {
      serveGzip(Uint8List.fromList(iconGzip.sublist(0, 40)));
      final errors = <NetImageLoadException>[];
      await show(tester, NetImage(url, onError: errors.add));
      final error = errors.single as NetImageDecodeException;
      expect(error.cause, isA<SvgFormatException>());
    });
  });

  test('a small body that says it inflates little, but inflates a lot, is '
      'decompressed in another isolate', () async {
    // About 20 KB of gzip for 20 MB of zeros, with a trailer that says
    // 1000 bytes.
    final bomb = Uint8List.fromList(gzip.encode(Uint8List(20 << 20)));
    expect(bomb.length, lessThan(64 * 1024));
    final n = bomb.length;
    bomb
      ..[n - 4] = 1000 & 0xff
      ..[n - 3] = 1000 >> 8
      ..[n - 2] = 0
      ..[n - 1] = 0;
    debugGunzipsInIsolate = 0;
    await expectLater(
      gunzip(bomb, 10 << 20),
      throwsA(isA<SvgFormatException>()),
    );
    expect(debugGunzipsInIsolate, 1);
    // A small body that inflates little stays on this isolate.
    expect(await gunzip(iconGzip, 10 << 20), utf8.encode(icon));
    expect(debugGunzipsInIsolate, 1);
  }, skip: kIsWeb);

  group('SvgOptions', () {
    const tinted =
        '<svg xmlns="http://www.w3.org/2000/svg" width="4" height="4">'
        '<rect width="4" height="4" fill="currentColor"/></svg>';

    Future<Color> pixel(WidgetTester tester, NetImageProvider provider) async {
      ImageInfo? info;
      final stream = provider.resolve(
        const ImageConfiguration(devicePixelRatio: 1),
      );
      final listener = ImageStreamListener((i, _) => info = i);
      stream.addListener(listener);
      await load(tester);
      stream.removeListener(listener);
      final data = await tester.runAsync(
        () => info!.image.toByteData(format: ui.ImageByteFormat.rawRgba),
      );
      final b = data!.buffer.asUint8List();
      return Color.fromARGB(b[3], b[0], b[1], b[2]);
    }

    testWidgets('currentColor of the image, then of the format', (
      tester,
    ) async {
      NetImage.configure(
        formats: [
          const SvgFormat(options: SvgOptions(currentColor: Color(0xff00ff00))),
        ],
      );
      serve(tinted);
      expect(
        await pixel(
          tester,
          const NetImageProvider(
            url,
            formatOptions: [SvgOptions(currentColor: Color(0xff0000ff))],
          ),
        ),
        const Color(0xff0000ff),
      );
      expect(
        await pixel(tester, const NetImageProvider(url)),
        const Color(0xff00ff00),
      );
    }, skip: kIsWeb);

    testWidgets('images with other options are drawn separately', (
      tester,
    ) async {
      serve(tinted);
      await show(
        tester,
        const Column(
          children: [
            NetImage(
              url,
              formatOptions: [SvgOptions(currentColor: Color(0xffff0000))],
            ),
            NetImage(
              url,
              formatOptions: [SvgOptions(currentColor: Color(0xff0000ff))],
            ),
          ],
        ),
      );
      expect(drawn, findsNWidgets(2));
      final pictures = [
        for (final w in tester.widgetList<CustomPaint>(drawn))
          (w.painter! as dynamic).picture,
      ];
      expect(identical(pictures[0], pictures[1]), isFalse);
      expect(images.requests(url), 1);
    });

    test('compare by value', () {
      expect(
        const SvgOptions(currentColor: Color(0xff000000), fontSize: 12),
        const SvgOptions(currentColor: Color(0xff000000), fontSize: 12),
      );
      expect(
        const SvgOptions(fontSize: 12),
        isNot(const SvgOptions(fontSize: 13)),
      );
    });
  });

  group('NetImageProvider', () {
    Future<ImageInfo> resolve(
      WidgetTester tester,
      NetImageProvider provider, {
      double ratio = 1,
    }) async {
      ImageInfo? result;
      Object? failure;
      final stream = provider.resolve(
        ImageConfiguration(devicePixelRatio: ratio),
      );
      final listener = ImageStreamListener(
        (info, _) => result = info,
        onError: (e, _) => failure = e,
      );
      stream.addListener(listener);
      await load(tester);
      stream.removeListener(listener);
      if (failure != null) throw failure!;
      return result!;
    }

    (int, int) sizeOf(ImageInfo info) => (info.image.width, info.image.height);

    testWidgets('the width and height of the SVG times the ratio', (
      tester,
    ) async {
      serve(icon);
      expect(
        sizeOf(await resolve(tester, const NetImageProvider(url), ratio: 2)),
        (48, 24),
      );
    });

    testWidgets('the viewBox without width and height', (tester) async {
      serve(
        '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 40 10">'
        '<rect width="40" height="10"/></svg>',
      );
      expect(sizeOf(await resolve(tester, const NetImageProvider(url))), (
        40,
        10,
      ));
    });

    testWidgets('300 × 150 without a size', (tester) async {
      serve('<svg xmlns="http://www.w3.org/2000/svg"><rect/></svg>');
      expect(sizeOf(await resolve(tester, const NetImageProvider(url))), (
        300,
        150,
      ));
    });

    testWidgets('a raster capped by the screen keeps the logical size', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(100, 100);
      addTearDown(tester.view.resetPhysicalSize);
      serve(
        '<svg xmlns="http://www.w3.org/2000/svg" width="400" height="200">'
        '<rect width="400" height="200"/></svg>',
      );
      final info = await resolve(tester, const NetImageProvider(url), ratio: 2);
      expect(sizeOf(info), (100, 50));
      expect(info.image.width / info.scale, 400);
    });

    testWidgets('the resize, larger than the SVG', (tester) async {
      serve(icon);
      expect(
        sizeOf(
          await resolve(
            tester,
            const NetImageProvider(
              url,
              resize: NetImageResize.exact(width: 240),
            ),
          ),
        ),
        (240, 120),
      );
    });

    testWidgets('the resize keeps the logical size', (tester) async {
      serve(icon);
      final info = await resolve(
        tester,
        const NetImageProvider(url, resize: NetImageResize.exact(width: 240)),
      );
      expect(info.image.width / info.scale, 24);
    });

    testWidgets('keys are stable and include the device pixel ratio', (
      tester,
    ) async {
      const a = NetImageProvider(url);
      expect(
        a.keyFor(const ImageConfiguration(devicePixelRatio: 2)),
        const NetImageProvider(url)
            .keyFor(const ImageConfiguration(devicePixelRatio: 2)),
      );
      expect(
        a.keyFor(const ImageConfiguration(devicePixelRatio: 2)),
        isNot(a.keyFor(const ImageConfiguration(devicePixelRatio: 3))),
      );
    });
  });

  test('SvgFormat compares by value', () {
    expect(const SvgFormat(maxBytes: 1), const SvgFormat(maxBytes: 1));
    expect(svgFormat.name, 'svg');
    expect(
      svgFormat.canDecode(null, Uint8List.fromList(utf8.encode(icon))),
      isTrue,
    );
  });
}
