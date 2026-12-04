import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:net_image/net_image.dart';
import 'package:net_image/testing.dart';

const url = 'https://example.com/a.png';

/// The example of the BlurHash specification, with 4 × 3 components and
/// the average color rgb(151, 150, 149).
const example = 'LEHV6nWB2yk8pyo0adR*.7kCMdnj';

double toLinear(int value) {
  final v = value / 255;
  return v <= 0.04045 ? v / 12.92 : math.pow((v + 0.055) / 1.055, 2.4) * 1.0;
}

int toSrgb(double value) {
  final v = value.clamp(0.0, 1.0);
  return v <= 0.0031308
      ? (v * 12.92 * 255 + 0.5).floor()
      : ((1.055 * math.pow(v, 1 / 2.4) - 0.055) * 255 + 0.5).floor();
}

/// The average color of [pixels], averaged in linear light.
(int, int, int) average(BlurHashPixels pixels) {
  var r = 0.0;
  var g = 0.0;
  var b = 0.0;
  for (final c in pixels.argb) {
    r += toLinear((c >> 16) & 255);
    g += toLinear((c >> 8) & 255);
    b += toLinear(c & 255);
  }
  final n = pixels.argb.length;
  return (toSrgb(r / n), toSrgb(g / n), toSrgb(b / n));
}

/// The color that digits 2 to 6 of [hash] encode: the average color.
(int, int, int) averageOf(String hash) {
  const characters =
      '0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz'
      r'#$%*+,-.:;=?@[]^_{|}~';
  var value = 0;
  for (var i = 2; i < 6; i++) {
    value = value * 83 + characters.indexOf(hash[i]);
  }
  return (value >> 16, (value >> 8) & 255, value & 255);
}

void expectColor((int, int, int) actual, (int, int, int) expected, int by) {
  final (r, g, b) = actual;
  final (er, eg, eb) = expected;
  expect(
    (r - er).abs() <= by && (g - eg).abs() <= by && (b - eb).abs() <= by,
    isTrue,
    reason: 'rgb$actual is not within $by of rgb$expected',
  );
}

/// A 32 × 24 image: a horizontal red ramp, a vertical green ramp and a
/// constant blue.
Uint8List gradient(int width, int height) {
  final pixels = Uint8List(width * height * 4);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      final p = (y * width + x) * 4;
      pixels[p] = (255 * x / (width - 1)).round();
      pixels[p + 1] = (255 * y / (height - 1)).round();
      pixels[p + 2] = 128;
      pixels[p + 3] = 255;
    }
  }
  return pixels;
}

Widget app(Widget child) => Directionality(
  textDirection: TextDirection.ltr,
  child: MediaQuery(
    data: const MediaQueryData(size: Size(400, 800)),
    child: Center(child: child),
  ),
);

Finder blurHashView() => find.byWidgetPredicate(
  (widget) => widget.runtimeType.toString() == 'BlurHashView',
);

void main() {
  setUp(BlurHash.clearCache);

  group('decode', () {
    test('the specification example has its average color', () {
      expect(averageOf(example), (151, 150, 149));
      final pixels = BlurHash.decode(example)!;
      expect((pixels.width, pixels.height), (32, 32));
      expect(pixels.argb, hasLength(32 * 32));
      expectColor(average(pixels), averageOf(example), 6);
      // Every pixel is opaque.
      expect(pixels.argb.every((c) => (c >> 24) & 255 == 255), isTrue);
    });

    test('a hash with only the average color decodes to that color', () {
      final solid = Uint8List(4 * 4 * 4);
      for (var p = 0; p < solid.length; p += 4) {
        solid
          ..[p] = 0x4c
          ..[p + 1] = 0x8b
          ..[p + 2] = 0xc5
          ..[p + 3] = 255;
      }
      final hash = BlurHash.encodeRgba(
        solid,
        4,
        4,
        componentsX: 1,
        componentsY: 1,
      );
      expect(hash, hasLength(6));
      expect(averageOf(hash), (0x4c, 0x8b, 0xc5));
      final pixels = BlurHash.decode(hash, width: 4, height: 3)!;
      expect(pixels.argb.map((c) => c & 0xffffffff).toSet(), {0xff4c8bc5});
    });

    test('punch raises the contrast', () {
      int spread(BlurHashPixels pixels) {
        final reds = pixels.argb.map((c) => (c >> 16) & 255);
        return reds.reduce(math.max) - reds.reduce(math.min);
      }

      final normal = BlurHash.decode(example)!;
      final punched = BlurHash.decode(example, punch: 2)!;
      final flat = BlurHash.decode(example, punch: 0)!;
      expect(spread(punched), greaterThan(spread(normal)));
      expect(spread(flat), 0);
      expect(() => BlurHash.decode(example, punch: -1), throwsArgumentError);
      expect(
        () => BlurHash.decode(example, punch: double.nan),
        throwsArgumentError,
      );
    });

    test('invalid strings decode to null', () {
      for (final hash in [
        '',
        'abc',
        // One character too short or too long for its components.
        example.substring(0, example.length - 1),
        '${example}0',
        // A character that is not a digit.
        'LEHV6nWB2yk8pyo0adR*.7kCMdn!',
        'LEHV6nWB2yk8pyo0adR*.7kCMdnü',
        'LEHV6nWB2yk8pyo0adR*.7kCMdn\u{1F600}',
      ]) {
        expect(BlurHash.isValid(hash), isFalse, reason: hash);
        expect(BlurHash.decode(hash), isNull, reason: hash);
      }
      expect(BlurHash.isValid(example), isTrue);
    });

    test('the size must be 1 to 128 pixels a side', () {
      expect(() => BlurHash.decode(example, width: 0), throwsArgumentError);
      expect(() => BlurHash.decode(example, height: 129), throwsArgumentError);
      expect(BlurHash.decode(example, width: 128, height: 1), isNotNull);
    });

    test('the size follows the aspect ratio, 32 on the longer side', () {
      expect(BlurHash.sizeFor(null), (width: 32, height: 32));
      expect(BlurHash.sizeFor(2), (width: 32, height: 16));
      expect(BlurHash.sizeFor(0.25), (width: 8, height: 32));
      expect(BlurHash.sizeFor(1000), (width: 32, height: 1));
      expect(BlurHash.sizeFor(double.infinity), (width: 32, height: 32));
      expect(BlurHash.sizeFor(0), (width: 32, height: 32));
    });

    test('the 200 most recently used results are kept', () {
      final first = BlurHash.decode(example, width: 1)!;
      expect(identical(BlurHash.decode(example, width: 1), first), isTrue);
      final others = [
        for (var i = 2; i <= 200; i++)
          BlurHash.decode(example, width: i % 128 + 1, height: i ~/ 128 + 2)!,
      ];
      // 200 kept; using the first again makes others[0] the oldest.
      expect(identical(BlurHash.decode(example, width: 1), first), isTrue);
      BlurHash.decode(example, width: 5, height: 9);
      expect(identical(BlurHash.decode(example, width: 1), first), isTrue);
      expect(
        identical(BlurHash.decode(example, width: 4, height: 2), others[1]),
        isTrue,
      );
      expect(
        identical(BlurHash.decode(example, width: 3, height: 2), others[0]),
        isFalse,
      );
    });
  });

  group('encode', () {
    test('encode and decode give back colors close to the image', () {
      const width = 32;
      const height = 24;
      final source = gradient(width, height);
      final hash = BlurHash.encodeRgba(source, width, height);
      expect(hash, hasLength(4 + 2 * 4 * 3));
      expect(hash[0], 'L'); // 4 × 3 components
      final pixels = BlurHash.decode(hash, width: width, height: height)!;
      var difference = 0;
      for (var p = 0; p < width * height; p++) {
        final c = pixels.argb[p];
        difference += (((c >> 16) & 255) - source[p * 4]).abs();
        difference += (((c >> 8) & 255) - source[p * 4 + 1]).abs();
        difference += ((c & 255) - source[p * 4 + 2]).abs();
      }
      final mean = difference / (width * height * 3);
      expect(mean, lessThan(8), reason: 'mean difference $mean');
      expectColor(average(pixels), (128, 128, 128), 40);
    });

    test('the components are 1 to 9', () {
      final pixels = gradient(4, 4);
      expect(
        BlurHash.encodeRgba(pixels, 4, 4, componentsX: 1, componentsY: 1),
        hasLength(6),
      );
      expect(
        BlurHash.encodeRgba(pixels, 4, 4, componentsX: 9, componentsY: 9),
        hasLength(4 + 2 * 81),
      );
    });

    testWidgets('encode scales down an image and encodes it', (tester) async {
      await tester.runAsync(() async {
        final recorder = ui.PictureRecorder();
        Canvas(recorder)
          ..drawRect(
            const Rect.fromLTWH(0, 0, 100, 50),
            Paint()..color = const Color(0xff2060a0),
          )
          ..drawRect(
            const Rect.fromLTWH(100, 0, 100, 50),
            Paint()..color = const Color(0xffa06020),
          );
        final picture = recorder.endRecording();
        final image = await picture.toImage(200, 50);
        picture.dispose();
        final hash = await BlurHash.encode(image);
        image.dispose();
        expect(BlurHash.isValid(hash), isTrue);
        expect(hash, hasLength(28));
        final pixels = BlurHash.decode(hash, width: 32, height: 8)!;
        // Blue on the left, orange on the right.
        expectColor(
          (
            pixels.colorAt(2, 4).r255,
            pixels.colorAt(2, 4).g255,
            pixels.colorAt(2, 4).b255,
          ),
          (0x20, 0x60, 0xa0),
          40,
        );
        expectColor(
          (
            pixels.colorAt(29, 4).r255,
            pixels.colorAt(29, 4).g255,
            pixels.colorAt(29, 4).b255,
          ),
          (0xa0, 0x60, 0x20),
          40,
        );
        await expectLater(
          BlurHash.encode(image, componentsX: 10),
          throwsArgumentError,
        );
      });
    });
  });

  group('NetImage', () {
    late FakeNetImage images;
    late List<NetLogRecord> logs;

    setUp(() {
      images = FakeNetImage();
      NetImage.debugOverride = images;
      logs = [];
      NetImage.configure(onLog: logs.add);
    });

    tearDown(() {
      NetImage.debugOverride = null;
      NetImage.resetConfiguration();
    });

    testWidgets('the BlurHash is drawn in the first frame', (tester) async {
      images.pending(url, Completer<FakeResponse>().future);
      final boundary = GlobalKey();
      await tester.pumpWidget(
        app(
          RepaintBoundary(
            key: boundary,
            child: const NetImage(
              url,
              width: 64,
              height: 32,
              blurHash: example,
              placeholderDelay: Duration.zero,
            ),
          ),
        ),
      );
      expect(blurHashView(), findsOneWidget);
      expect(tester.getSize(blurHashView()), const Size(64, 32));
      // Decoded with the aspect ratio of the widget.
      final decoded = BlurHash.decode(example, width: 32, height: 16)!;
      final render =
          boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final bytes = await tester.runAsync(() async {
        final image = await render.toImage();
        final data = await image.toByteData();
        image.dispose();
        return data!;
      });
      // Each drawn pixel at a pixel center has the decoded color.
      for (final (x, y) in [(0, 0), (10, 5), (31, 15), (20, 12)]) {
        final p = ((y * 2 + 1) * 64 + x * 2 + 1) * 4;
        final drawn = (
          bytes!.getUint8(p),
          bytes.getUint8(p + 1),
          bytes.getUint8(p + 2),
        );
        final c = decoded.colorAt(x, y);
        expectColor(drawn, (c.r255, c.g255, c.b255), 3);
      }
      await tester.pumpWidget(app(const SizedBox()));
    });

    testWidgets('the BlurHash follows placeholderDelay', (tester) async {
      images.pending(url, Completer<FakeResponse>().future);
      await tester.pumpWidget(
        app(
          const NetImage(
            url,
            width: 50,
            height: 50,
            blurHash: example,
            placeholderDelay: Duration(milliseconds: 100),
          ),
        ),
      );
      expect(blurHashView(), findsNothing);
      await tester.pump(const Duration(milliseconds: 100));
      expect(blurHashView(), findsOneWidget);
      await tester.pumpWidget(app(const SizedBox()));
    });

    testWidgets('the BlurHash wins over placeholder, with a warning', (
      tester,
    ) async {
      images.pending(url, Completer<FakeResponse>().future);
      await tester.pumpWidget(
        app(
          const Column(
            children: [
              NetImage(
                url,
                width: 50,
                height: 50,
                blurHash: example,
                placeholder: Text('placeholder'),
                placeholderDelay: Duration.zero,
              ),
              NetImage(
                url,
                width: 50,
                height: 50,
                blurHash: example,
                placeholder: Text('placeholder'),
                placeholderDelay: Duration.zero,
              ),
            ],
          ),
        ),
      );
      await tester.pump();
      expect(blurHashView(), findsNWidgets(2));
      expect(find.text('placeholder'), findsNothing);
      final warnings = logs.where((r) => r.message.contains('blurHash'));
      expect(warnings, hasLength(1));
      await tester.pumpWidget(app(const SizedBox()));
    });

    testWidgets('an invalid BlurHash shows the placeholder, with a warning', (
      tester,
    ) async {
      images.pending(url, Completer<FakeResponse>().future);
      await tester.pumpWidget(
        app(
          const NetImage(
            url,
            width: 50,
            height: 50,
            blurHash: 'not a hash',
            placeholder: Text('placeholder'),
            placeholderDelay: Duration.zero,
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(blurHashView(), findsNothing);
      expect(find.text('placeholder'), findsOneWidget);
      expect(
        logs.where((r) => r.message.contains('"not a hash"')),
        hasLength(1),
      );
      await tester.pumpWidget(app(const SizedBox()));
    });

    testWidgets('the image replaces the BlurHash', (tester) async {
      images.image(url, bytes: FakeNetImage.solidPng(40, 20));
      await tester.pumpWidget(
        app(
          const NetImage(
            url,
            width: 40,
            height: 20,
            blurHash: example,
            placeholderDelay: Duration.zero,
          ),
        ),
      );
      expect(blurHashView(), findsOneWidget);
      for (var i = 0; i < 5; i++) {
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
      }
      await tester.pumpAndSettle();
      expect(blurHashView(), findsNothing);
      expect(find.byType(RawImage), findsOneWidget);
      await tester.pumpWidget(app(const SizedBox()));
    });

    testWidgets('an unbounded side or an intrinsic size query works', (
      tester,
    ) async {
      images.pending(url, Completer<FakeResponse>().future);
      await tester.pumpWidget(
        app(
          const Column(
            children: [
              NetImage(
                url,
                width: 100,
                blurHash: example,
                placeholderDelay: Duration.zero,
              ),
              IntrinsicHeight(
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    NetImage(
                      url,
                      resize: NetImageResize.none,
                      blurHash: example,
                      placeholderDelay: Duration.zero,
                    ),
                    Text('x'),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(blurHashView(), findsNWidgets(2));
      expect(tester.getSize(blurHashView().first), const Size(100, 0));
      await tester.pumpWidget(app(const SizedBox()));
    });

    testWidgets('a bad blurHashPunch fails an assert', (tester) async {
      expect(
        () => NetImage(url, blurHash: example, blurHashPunch: double.nan),
        throwsAssertionError,
      );
    });

    testWidgets('without a size, the BlurHash fills the space with the fit', (
      tester,
    ) async {
      images.pending(url, Completer<FakeResponse>().future);
      await tester.pumpWidget(
        app(
          const SizedBox(
            width: 120,
            height: 60,
            child: NetImage(
              url,
              blurHash: example,
              fit: BoxFit.contain,
              placeholderDelay: Duration.zero,
            ),
          ),
        ),
      );
      expect(tester.getSize(blurHashView()), const Size(120, 60));
      // A square BlurHash (no width and height) contained in 120 × 60 is
      // drawn 60 × 60 in the middle.
      final paint = tester.widget<CustomPaint>(
        find.descendant(of: blurHashView(), matching: find.byType(CustomPaint)),
      );
      final canvas = _RecordingCanvas();
      paint.painter!.paint(canvas, const Size(120, 60));
      expect(canvas.clips.last, const Rect.fromLTWH(30, 0, 60, 60));
      await tester.pumpWidget(app(const SizedBox()));
    });
  });
}

extension on Color {
  int get r255 => (r * 255).round();
  int get g255 => (g * 255).round();
  int get b255 => (b * 255).round();
}

/// Records the clip rectangles in their own coordinates.
class _RecordingCanvas implements Canvas {
  final clips = <Rect>[];

  @override
  void clipRect(
    Rect rect, {
    ui.ClipOp clipOp = ui.ClipOp.intersect,
    bool doAntiAlias = true,
  }) => clips.add(rect);

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}
