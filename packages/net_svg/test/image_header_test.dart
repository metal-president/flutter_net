import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:net_image/testing.dart';
import 'package:net_svg/src/image_header.dart';
import 'package:net_svg/src/image_pixels.dart';

import 'image_files.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  /// The most pixels of a frame of [bytes], decoded, or null when that fails.
  Future<int?> decode(Uint8List bytes) async {
    try {
      final codec = await ui.instantiateImageCodec(bytes);
      var pixels = 0;
      for (var i = 0; i < codec.frameCount; i++) {
        final image = (await codec.getNextFrame()).image;
        if (image.width * image.height > pixels) {
          pixels = image.width * image.height;
        }
        image.dispose();
      }
      codec.dispose();
      return pixels;
    } on Object {
      return null;
    }
  }

  for (final MapEntry(key: name, value: bytes) in imageFiles.entries) {
    test('the size of a $name', () async {
      expect(pixelsInHeader(bytes), 16 * 12);
      // Never less than what is decoded.
      final decoded = await decode(bytes);
      if (decoded == null) return;
      expect(decoded, lessThanOrEqualTo(16 * 12));
      if (kIsWeb) expect(await imagePixels(bytes), 16 * 12);
      expect(await imagePixels(bytes), greaterThanOrEqualTo(decoded));
    });

    test('a $name that is cut off', () {
      for (var length = 0; length < bytes.length; length++) {
        try {
          final pixels = pixelsInHeader(
            Uint8List.sublistView(bytes, 0, length),
          );
          expect(pixels, inInclusiveRange(1, 16 * 12), reason: '$length');
        } on FormatException {
          // Not even its size is there.
        }
      }
    });
  }

  test('the largest sizes', () {
    final png = Uint8List.fromList(imageFiles['PNG']!);
    final data = ByteData.sublistView(png)
      ..setUint32(16, 0x7fffffff)
      ..setUint32(20, 0x7fffffff);
    expect(pixelsInHeader(png), greaterThan(4e18));
    data.setUint32(16, 0xffffffff);
    expect(() => pixelsInHeader(png), throwsFormatException);
    data.setUint32(16, 0);
    expect(() => pixelsInHeader(png), throwsFormatException);
  });

  test('something else', () {
    for (final bytes in [
      Uint8List(0),
      Uint8List(100),
      Uint8List.fromList('<svg xmlns="http://www.w3.org/2000/svg"/>'.codeUnits),
      Uint8List.fromList('\x00\x00\x00\x20ftypavif'.codeUnits),
    ]) {
      expect(() => pixelsInHeader(bytes), throwsFormatException);
    }
  });

  test('a file of many small parts takes a short time', () {
    final watch = Stopwatch()..start();
    for (final start in ['\xff\xd8', 'GIF89a\x01\x00\x01\x00\x00\x00\x00']) {
      final bytes = Uint8List(1 << 20)..setAll(0, start.codeUnits);
      for (var i = start.length; i + 2 < bytes.length; i += 3) {
        // Comments without text, and segments without data.
        bytes.setAll(i, start.length == 2 ? const [255, 0, 0] : [0x21, 1, 0]);
      }
      try {
        pixelsInHeader(bytes);
      } on FormatException {
        // It has no image.
      }
    }
    expect(watch.elapsed, lessThan(const Duration(seconds: 5)));
  });

  test('a solid image of the test tools', () async {
    final png = FakeNetImage.solidPng(30, 20);
    expect(pixelsInHeader(png), 600);
    expect(await imagePixels(png), 600);
  });
}
