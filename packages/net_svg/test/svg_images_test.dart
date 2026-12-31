import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:net_image/testing.dart';
import 'package:net_svg/net_svg.dart';
import 'package:net_svg/src/svg_limits.dart';

/// A PNG that says it has [width] × [height] pixels, with those of a small
/// image. With [isWhole], it has them all, in black: [width] is a multiple of
/// 32 then.
Uint8List png(int width, int height, {bool isWhole = false}) {
  // A row with one bit for each pixel has as many bytes as one with 32 bits
  // for each of a 32nd of the pixels.
  final png = isWhole
      ? FakeNetImage.solidPng(width ~/ 32, height, color: 0)
      : FakeNetImage.solidPng(1, 1);
  final data = ByteData.sublistView(png)
    ..setUint32(16, width)
    ..setUint32(20, height);
  if (isWhole) {
    data
      ..setUint8(24, 1) // Bit depth.
      ..setUint8(25, 0); // Grey.
  }
  // The checksum of the header: the 17 bytes from its name on.
  var crc = 0xffffffff;
  for (final byte in Uint8List.sublistView(png, 12, 29)) {
    crc ^= byte;
    for (var i = 0; i < 8; i++) {
      crc = crc.isOdd ? (crc >> 1) ^ 0xedb88320 : crc >> 1;
    }
  }
  data.setUint32(29, crc ^ 0xffffffff);
  return png;
}

String image(Uint8List bytes) =>
    '<image width="9" height="9" '
    'href="data:image/png;base64,${base64.encode(bytes)}"/>';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<void> parse(String content) async {
    final svg = await svgFormat.parse(
      utf8.encode(
        '<svg xmlns="http://www.w3.org/2000/svg" width="9" height="9">'
        '$content</svg>',
      ),
    );
    svg.dispose();
  }

  Matcher failsWith(String message) => throwsA(
    isA<SvgFormatException>().having(
      (e) => e.message,
      'message',
      contains(message),
    ),
  );

  test('images are drawn', () async {
    await parse(image(FakeNetImage.solidPng(100, 100)) * 3);
  });

  test('a large image is refused', () async {
    await expectLater(
      parse(image(png(5000, 5000))),
      failsWith('images and patterns in the SVG are too large'),
    );
  });

  // Exactly the most pixels, one more, and the sizes of the README.
  for (final (width, height, isShown) in [
    if (kIsWeb) (2048, 3072, true) else (4096, 4096, true),
    if (kIsWeb) (347, 18131, false) else (257, 65281, false),
    (3840, 2160, !kIsWeb),
    (3264, 2448, !kIsWeb),
    (2592, 1944, true),
  ]) {
    test('an image of $width × $height', () async {
      expect(width * height <= maxPixels, isShown);
      if (isShown) {
        await parse(image(png(width, height, isWhole: true)));
      } else {
        await expectLater(
          parse(image(png(width, height))),
          failsWith(
            'they may have ${maxPixels >> 20} x 1024 x 1024 pixels in all',
          ),
        );
      }
    });
  }

  test('images that are large together are refused', () async {
    await expectLater(
      parse(image(png(3000, 3000)) * 2),
      failsWith('images and patterns in the SVG are too large'),
    );
  });

  test('a small image counts as 64 × 64 pixels', () async {
    // It leaves room for 256 of them.
    final large = image(png(2048, maxPixels ~/ 2048 - 512, isWhole: true));
    final small = image(FakeNetImage.solidPng(1, 1));
    await parse(large + small * 256);
    await expectLater(
      parse(large + small * 257),
      failsWith('images and patterns in the SVG are too large'),
    );
  });

  test('an image that cannot be read is refused', () async {
    await expectLater(
      parse(image(utf8.encode('This is not a PNG'))),
      failsWith('size of an image in the SVG cannot be read'),
    );
  });
}
