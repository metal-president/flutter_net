import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:net_image/net_image.dart';
import 'package:net_image/testing.dart';
import 'package:net_svg/net_svg.dart';
import 'package:net_svg/src/gunzip_io.dart';
import 'package:net_svg/src/svg_needs.dart';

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
  (w) => w is CustomPaint && w.painter.runtimeType.toString() == '_SvgPainter',
);

// Tests with `skip: kIsWeb` decode raster images (or use dart:io), which
// does not finish in widget tests in a browser; the SVG paths run there.
/// How the size of an SVG can be written, and the size in which it is shown.
const _sizes = <(String, double, double)>[
  ('viewBox="0 0 300 150"', 300, 150),
  ('viewBox="-50 -50 100 100"', 100, 100),
  ('width="100%" height="100%" viewBox="0 0 300 150"', 300, 150),
  ('width="-5" height="-5" viewBox="0 0 10 10"', 10, 10),
  // Not there, or in percent: each side on its own.
  ('', 300, 150),
  ('width="100"', 100, 150),
  ('height="100"', 300, 100),
  ('width="100%"', 300, 150),
  ('height="100%"', 300, 150),
  ('width="100%" height="100%"', 300, 150),
  ('width="50" height="100%"', 50, 150),
  ('width="100%" height="50"', 300, 50),
  // The letters are 14 units large, and an x is half of that.
  ('width="2em" height="4ex"', 28, 28),
  ('width="10rem"', 140, 150),
  // Too large.
  ('width="1e999" height="1e999"', 300, 150),
  ('width="100px" height="1e999px"', 100, 150),
  ('viewBox="0 0 1e999 1e999"', 300, 150),
  ('viewBox="0 0 Infinity 100"', 300, 100),
  ('width="100" height="100" viewBox="0 0 1e999 1e999"', 300, 150),
  // Too large for the 32 bits that the compiled SVG has.
  ('viewBox="0 0 1e39 1e39"', 300, 150),
  // Not known, or not a number.
  ('width="50vw" height="50vh"', 300, 150),
  ('width="auto" height="auto"', 300, 150),
  ('width="calc(1px)" height="50"', 300, 50),
  ('width="NaN" height="NaN"', 300, 150),
  ('viewBox="0 0 NaN NaN"', 300, 150),
  ('viewBox="" width="100%"', 300, 150),
  // Negative.
  ('width="-3000" height="100"', 300, 100),
  ('width="100" height="-3000"', 100, 150),
  ('viewBox="0 0 -3000 -3000"', 300, 150),
  ('viewBox="0 0 -3000 10"', 300, 10),
  ('viewBox="0 0 10 -3000"', 10, 150),
  ('viewBox="0 0 -1e9 -1e9"', 300, 150),
  ('viewBox="0 0 -1e999 -1e999"', 300, 150),
  // Large, and so small that Flutter would paint it in another place.
  ('width="1e8" height="1e8"', 1e8, 1e8),
  ('width="1e5" height="10"', 1e5, 10),
  ('width=".5" height="5e3"', .5, 5e3),
  ('width=".5" height=".1"', .5, .1),
  ('viewBox="0 0 .001 .002"', .1, .2),
  ('width="1e-9" height="1e-9"', .1, .1),
  // A side below 0.1 is made larger, with the other one.
  ('width=".09" height="20"', .1, 20 / .9),
  ('width="20" height=".09"', 20 / .9, .1),
  ('width=".1" height="20"', .1, 20),
  ('width="20" height=".1"', 20, .1),
  ('width=".11" height="20"', .11, 20),
  ('width="20" height=".11"', 20, .11),
  ('width=".5" height="20"', .5, 20),
  ('width="20" height=".5"', 20, .5),
  ('width="1" height="20"', 1, 20),
  ('width="20" height="1"', 20, 1),
];

/// An SVG with this [size], and shapes around all of it, also when it is large
/// or tiny. Those that are much larger than it are not exact with Impeller.
String svgOf(String size) =>
    '<svg xmlns="http://www.w3.org/2000/svg" $size>${[
      for (final far in [9e8, 1e8, 1e4, 1, 1e-6]) //
      '<path fill="#f00" d="M-$far -${far}h${2 * far}v${2 * far}h-${2 * far}z"/>',
    ].join()}</svg>';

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

  void serve(
    String body, {
    String? contentType = 'image/svg+xml',
    String address = url,
  }) => images.image(
    address,
    bytes: utf8.encode(body),
    headers: {'cache-control': 'max-age=3600', 'content-type': ?contentType},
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

  group('checks before the drawing', () {
    const open =
        '<svg xmlns="http://www.w3.org/2000/svg" width="24" height="12">';
    const rect = '<rect width="24" height="12" fill="#ff0000"/>';
    String filter(int layers) =>
        '<filter id="f"><feMerge>'
        '${'<feMergeNode in="SourceGraphic"/>' * layers}</feMerge></filter>';

    for (final (name, body) in [
      (
        'an internal subset of a DOCTYPE',
        '<?xml version="1.0"?>\n'
            '<!DOCTYPE svg PUBLIC "-//W3C//DTD SVG 1.1//EN" "svg11.dtd" [\n'
            '<!ENTITY a "]>"> <!-- ]> \' --> <?b ]> ?> %c;\n]>\n'
            '$open$rect</svg>',
      ),
      (
        'a shadow and dashes',
        '$open<filter id="f"><feOffset in="SourceAlpha" dx="1"/>'
            '<feGaussianBlur stdDeviation="1" result="b"/><feMerge>'
            '<feMergeNode in="b"/><feMergeNode in="SourceGraphic"/></feMerge>'
            '</filter><g filter="url(#f)">$rect'
            '<path d="M0 6h24" stroke="#000000" stroke-dasharray="4 2"/></g>'
            '</svg>',
      ),
    ]) {
      testWidgets('$name is drawn', (tester) async {
        serve(body);
        await show(tester, const NetImage(url));
        expect(drawn, findsOneWidget);
        expect(tester.getSize(find.byType(NetImage)), const Size(24, 12));
      });
    }

    testWidgets('a shadow is blurred', (tester) async {
      await tester.runAsync(() async {
        final svg = await svgFormat.parse(
          utf8.encode(
            '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100">'
            '<filter id="f"><feGaussianBlur in="SourceAlpha" '
            'stdDeviation="6"/><feMerge><feMergeNode/>'
            '<feMergeNode in="SourceGraphic"/></feMerge></filter>'
            '<rect x="25" y="25" width="50" height="50" fill="#ff0000" '
            'filter="url(#f)"/></svg>',
          ),
        );
        final image = svg.toImage(100, 100);
        final pixels = (await image.toByteData())!;
        int color(int x, int y) => pixels.getUint32((y * 100 + x) * 4);
        expect(color(50, 50), 0xff0000ff);
        // Next to the rectangle: black that is partly transparent.
        expect(color(78, 50) >> 8, 0);
        expect(color(78, 50), inExclusiveRange(20, 200));
        image.dispose();
        svg.dispose();
      });
    });

    // `flutter_svg` draws each of these, or fails with another error.
    for (final (name, body) in [
      (
        'an internal subset that does not end',
        '<!DOCTYPE svg [<!-- ]>$open$rect</svg>',
      ),
      (
        'two internal subsets',
        '<!DOCTYPE svg [ ]>$open$rect</svg><!DOCTYPE svg [ ]>',
      ),
      (
        'a negative value in a stroke-dasharray',
        '$open<path d="M0 6h24" stroke="#000000" stroke-dasharray="4 -1"/>'
            '</svg>',
      ),
      (
        'a filter with 17 layers',
        '$open${filter(17)}<g filter="url(#f)">$rect</g></svg>',
      ),
      (
        'a shape that is drawn too many times',
        '$open${filter(10)}${'<g filter="url(#f)">' * 6}$rect${'</g>' * 6}'
            '</svg>',
      ),
    ]) {
      testWidgets('$name is a decode error', (tester) async {
        serve(body);
        final errors = <NetImageLoadException>[];
        await show(tester, NetImage(url, onError: errors.add));
        expect(drawn, findsNothing);
        expect(
          errors.single,
          isA<NetImageDecodeException>().having(
            (e) => e.cause,
            'cause',
            isA<SvgFormatException>(),
          ),
        );
      });
    }

    for (final (side, isDrawn) in [
      (-1, false),
      (0, false),
      (.49, false),
      (.5, true),
      (.9, true),
      (1, true),
    ]) {
      for (final (width, height) in [(side, 1), (1, side), (side, side)]) {
        final what = isDrawn ? 'is drawn' : 'is a decode error';
        testWidgets('a pattern of $width × $height pixels $what', (
          tester,
        ) async {
          // The compiler reads "0.5" as half of the `viewBox`.
          serve(
            '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1 1">'
            '<pattern id="p" patternUnits="userSpaceOnUse" width="$width" '
            'height="$height"><path d="M0 0h1v1H0z"/></pattern>'
            '<path fill="url(#p)" d="M0 0h1v1H0z"/></svg>',
          );
          final errors = <NetImageLoadException>[];
          await show(tester, NetImage(url, onError: errors.add));
          expect(drawn, isDrawn ? findsOneWidget : findsNothing);
          expect(errors, hasLength(isDrawn ? 0 : 1));
          if (isDrawn) return;
          expect(
            errors.single,
            isA<NetImageDecodeException>().having(
              (e) => '${e.cause}',
              'cause',
              contains('less than half a pixel wide or high'),
            ),
          );
        });
      }
    }
  });

  group('the size in which an SVG is shown,', () {
    // Reading the pixels takes long in a browser.
    final fits = kIsWeb ? const [BoxFit.fill, BoxFit.contain] : BoxFit.values;

    /// The pixels in and around [image], in a [frame] in the middle of a screen
    /// with 240 × 160.
    Future<({int around, int inside})> pixelsOf(
      WidgetTester tester,
      Widget image, {
      Size frame = const Size(100, 60),
    }) async {
      tester.view.physicalSize = const Size(240, 160);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final key = GlobalKey();
      await tester.pumpWidget(
        app(
          RepaintBoundary(
            key: key,
            child: SizedBox(
              width: 240,
              height: 160,
              child: Center(
                child: SizedBox.fromSize(size: frame, child: image),
              ),
            ),
          ),
        ),
      );
      // With the other fits it is parsed already.
      if (drawn.evaluate().isEmpty) await load(tester);
      // It fades in.
      await tester.pump(const Duration(seconds: 1));
      expect(drawn, findsOneWidget);
      return (await tester.runAsync(() async {
        final boundary =
            key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
        final image = await boundary.toImage();
        final data = (await image.toByteData())!;
        final visible = Rect.fromCenter(
          center: const Offset(120, 80),
          width: frame.width,
          height: frame.height,
        );
        var around = 0;
        var inside = 0;
        for (var y = 0; y < 160; y++) {
          for (var x = 0; x < 240; x++) {
            if (data.getUint8((y * 240 + x) * 4 + 3) == 0) continue;
            // Also one of which the frame has only a part.
            if (visible.overlaps(Offset(x + 0.0, y + 0.0) & const Size(1, 1))) {
              inside++;
            } else {
              around++;
            }
          }
        }
        image.dispose();
        return (around: around, inside: inside);
      }))!;
    }

    for (final (size, width, height) in _sizes) {
      testWidgets('with "$size"', (tester) async {
        serve(svgOf(size));
        for (final fit in fits) {
          final (:around, :inside) = await pixelsOf(
            tester,
            NetImage(url, fit: fit),
          );
          expect(around, 0, reason: '$fit');
          final Size(width: w, height: h) = applyBoxFit(
            fit,
            Size(width, height),
            const Size(100, 60),
          ).destination;
          // The pixels at the edges.
          expect(inside, closeTo(w * h, 2 * (w + h)), reason: '$fit');
        }
      });
    }

    // What is inside of these is too far away for the numbers of the renderer.
    for (final size in [
      'width="1e9" height="1e9"',
      'width="1e9" height="1e5"',
      'width="1e-44" height="1e-44"',
      'width="2e-37" height="1e-33"',
      'width="1e-9" height="1e-6"',
      'width="1e-3" height="10"',
    ]) {
      testWidgets('with "$size"', (tester) async {
        serve(svgOf(size));
        for (final fit in fits) {
          final pixels = await pixelsOf(tester, NetImage(url, fit: fit));
          expect(pixels.around, 0, reason: '$fit');
        }
      });
    }

    // The renderers of browsers do not cut off some of these.
    for (final size in [
      'viewBox="0 0 1e8 1e-37"',
      'width="1e8" height="1e-37"',
      'width="1e-32" height="1e8"',
      'width="1e-44" height="3e38"',
      'width="3e38" height="3e38"',
      'width="2e9" height="2e9"',
      'width="1" height="10001"',
      'viewBox="0 0 10001 1"',
      'width="1e7"',
      'height=".001"',
      'width="100%" height="1e7"',
      'width=".001" height="50%"',
      'width="1e6em" height="100"',
      'width="1ex" height="1e6"',
      'width="NaN" height="1e7"',
      'viewBox="0 0 Infinity .001"',
      'width="-5" height="1e7"',
      'viewBox="0 0 -1 .001"',
      'width="0" height="2e9"',
    ]) {
      testWidgets('with "$size": it is refused', (tester) async {
        for (final trusted in [false, true]) {
          await tester.runAsync(
            () => expectLater(
              svgFormat.parse(
                utf8.encode(svgOf(size)),
                options: [SvgOptions(trusted: trusted)],
              ),
              throwsA(
                isA<SvgFormatException>().having(
                  (e) => e.message,
                  'message',
                  anyOf(
                    contains('more than 10000 times as long'),
                    contains('a number that is too large'),
                  ),
                ),
              ),
            ),
          );
        }
      });
    }

    // SVG draws nothing in these.
    for (final size in [
      'width="0" height="0"',
      'width="0" height="100"',
      'viewBox="0 0 0 0"',
      'viewBox="0 0 100 0"',
    ]) {
      testWidgets('with "$size": it is empty', (tester) async {
        serve(svgOf(size));
        for (final fit in fits) {
          final pixels = await pixelsOf(tester, NetImage(url, fit: fit));
          expect(pixels, (around: 0, inside: 0), reason: '$fit');
        }
      });
    }

    for (final frame in const [
      Size(200, .01),
      Size(.01, 150),
      Size(200, 1),
      Size(1, 150),
      Size(1e-3, 1e-3),
      Size(1e-9, 100),
      Size(3, 3),
    ]) {
      testWidgets('in a frame of ${frame.width} × ${frame.height}', (
        tester,
      ) async {
        for (final size in const [
          'width="24" height="12"',
          'width="10000" height="1"',
          'width="1" height="10000"',
          'width="1e9" height="1e9"',
          'width="1e9" height="1e5"',
          'width="1e-3" height="10"',
          'width="1e-44" height="1e-44"',
          'width="100%"',
        ]) {
          final address = '$url?${Uri.encodeComponent(size)}';
          serve(svgOf(size), address: address);
          for (final fit in BoxFit.values) {
            final reason = '$size, $fit';
            final image = NetImage(address, key: ValueKey(size), fit: fit);
            final pixels = await pixelsOf(tester, image, frame: frame);
            expect(pixels.around, 0, reason: reason);
            for (final element
                in find
                    .descendant(
                      of: find.byType(NetImage),
                      matching: find.byWidgetPredicate((_) => true),
                    )
                    .evaluate()) {
              final box = element.renderObject! as RenderBox;
              expect(box.size.isFinite, isTrue, reason: reason);
              expect(
                box.getTransformTo(null).storage,
                everyElement(isA<double>().having((n) => n.isFinite, '', true)),
                reason: reason,
              );
            }
          }
        }
      });
    }

    // Whatever shows it decides where it is cut off, not the SVG.
    testWidgets('with less room than that', (tester) async {
      for (final (size, width, height) in _sizes) {
        final parsed = (await tester.runAsync(
          () => svgFormat.parse(utf8.encode(svgOf(size))),
        ))!;
        addTearDown(parsed.dispose);
        final pixels = await pixelsOf(tester, Builder(builder: parsed.build));
        expect(pixels.around, 0, reason: size);
        // Less than a pixel can be too little to see.
        if (width < 1 || height < 1) continue;
        expect(pixels.inside, greaterThan(0), reason: size);
      }
    });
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

  test('large bodies are decompressed in another isolate', () async {
    debugGunzipsInIsolate = 0;
    expect(await gunzip(iconGzip, icon.length), utf8.encode(icon));
    expect(debugGunzipsInIsolate, 0);
    // About 20 KB of gzip for 20 MB of zeros.
    final large = Uint8List.fromList(gzip.encode(Uint8List(20 << 20)));
    expect(large.length, lessThan(64 * 1024));
    expect(await gunzip(large, 20 << 20), hasLength(20 << 20));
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
          (w.painter! as dynamic).svg,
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

  testWidgets('toImage refuses a size that no screen has', (tester) async {
    await tester.runAsync(() async {
      for (final (width, height) in const [
        (0, 9),
        (9, 0),
        (65537, 9),
        (9, 65537),
        // As large as these sides allow, and more than 32 × 1024 × 1024 pixels.
        (65536, 65536),
        (65536, 513),
        (513, 65536),
        (8192, 4097),
      ]) {
        final reason = '$width × $height';
        final before = svgNeeds.memory;
        final parsed = await svgFormat.parse(utf8.encode(icon));
        expect(svgNeeds.memory, greaterThan(before), reason: reason);
        expect(
          () => parsed.toImage(width, height),
          throwsA(isA<SvgFormatException>()),
          reason: reason,
        );
        expect(svgNeeds.memory, before, reason: reason);
      }
    });
  });

  testWidgets('toImage makes one as large as an 8K screen', (tester) async {
    await tester.runAsync(() async {
      final parsed = await svgFormat.parse(utf8.encode(icon));
      final image = parsed.toImage(7680, 4320);
      expect((image.width, image.height), (7680, 4320));
      image.dispose();
      parsed.dispose();
    });
  });

  group('NetImageProvider', () {
    Future<ImageInfo> resolve(
      WidgetTester tester,
      NetImageProvider provider, {
      double ratio = 1,
    }) async {
      final result = Completer<ImageInfo>();
      final stream = provider.resolve(
        ImageConfiguration(devicePixelRatio: ratio),
      );
      final listener = ImageStreamListener(
        (info, _) => result.complete(info),
        onError: result.completeError,
      );
      stream.addListener(listener);
      try {
        return await completed(tester, result.future);
      } finally {
        stream.removeListener(listener);
      }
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

    testWidgets('300 × 150 with a size in percent, cut off there', (
      tester,
    ) async {
      serve(
        '<svg xmlns="http://www.w3.org/2000/svg" width="100%" height="100%">'
        '<rect x="150" width="900" height="900" fill="#ff0000"/></svg>',
      );
      final info = await resolve(tester, const NetImageProvider(url));
      expect(sizeOf(info), (300, 150));
      final data = (await tester.runAsync(info.image.toByteData))!;
      int color(int x, int y) => data.getUint32((y * 300 + x) * 4);
      expect(color(149, 75), 0);
      expect(color(151, 1), 0xff0000ff);
      expect(color(299, 149), 0xff0000ff);
    }, skip: kIsWeb);

    testWidgets('the size in which it is shown, however it is written', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(800, 600);
      addTearDown(tester.view.resetPhysicalSize);
      for (final (size, width, height) in _sizes) {
        final address = '$url?${Uri.encodeComponent(size)}';
        serve(svgOf(size), address: address);
        final info = await resolve(tester, NetImageProvider(address));
        final (w, h) = sizeOf(info);
        expect(w, inInclusiveRange(1, 800), reason: size);
        expect(h, inInclusiveRange(1, 600), reason: size);
        // The logical size, with whole pixels.
        expect(w / info.scale, closeTo(width, width / 100), reason: size);
        expect(h / info.scale, lessThan(height + 1 / info.scale), reason: size);
      }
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

    testWidgets('without a screen, a very large one fails until there is one', (
      tester,
    ) async {
      addTearDown(tester.view.resetPhysicalSize);
      for (final (size, expected) in [
        ('0 0 70000 700', (800, 8)),
        ('0 0 8000 6000', (800, 600)),
      ]) {
        final address = '$url?${Uri.encodeComponent(size)}';
        serve(
          '<svg xmlns="http://www.w3.org/2000/svg" viewBox="$size"></svg>',
          address: address,
        );
        final provider = NetImageProvider(address);
        tester.view.physicalSize = Size.zero;
        Object? cause;
        try {
          await resolve(tester, provider);
        } on NetImageDecodeException catch (error) {
          cause = error.cause;
        }
        expect('$cause', contains('for an image of its size'), reason: size);
        tester.view.physicalSize = const Size(800, 600);
        final info = await resolve(tester, provider);
        expect(sizeOf(info), expected);
        info.dispose();
      }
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

    testWidgets('a side below 0.1 fills the image as it should', (
      tester,
    ) async {
      // Red on the left, blue on the right.
      serve(
        '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 .01 .02">'
        '<path fill="#ff0000" d="M0 0h.005v.02h-.005z"/>'
        '<path fill="#0000ff" d="M.005 0h.005v.02h-.005z"/></svg>',
      );
      final info = await resolve(
        tester,
        const NetImageProvider(url, resize: NetImageResize.exact(width: 20)),
      );
      expect(sizeOf(info), (20, 40));
      final data = (await tester.runAsync(info.image.toByteData))!;
      int color(int x, int y) => data.getUint32((y * 20 + x) * 4);
      expect([color(1, 1), color(8, 38)], everyElement(0xff0000ff));
      expect([color(11, 1), color(18, 38)], everyElement(0x0000ffff));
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
