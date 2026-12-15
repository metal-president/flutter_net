import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:net_image_benchmark/jpeg.dart';
import 'package:net_image_benchmark/pictures.dart';

void main() {
  /// The pixels of [jpeg], decoded by the engine, as RGBA.
  Future<(int, int, Uint8List)> decode(Uint8List jpeg) async {
    final codec = await ui.instantiateImageCodec(jpeg);
    final frame = await codec.getNextFrame();
    final image = frame.image;
    final data = await image.toByteData();
    final result = (image.width, image.height, data!.buffer.asUint8List());
    image.dispose();
    codec.dispose();
    return result;
  }

  /// The mean absolute difference of [rgba] from [rgb].
  double difference(Uint8List rgb, Uint8List rgba) {
    var sum = 0;
    for (var p = 0, q = 0; p < rgb.length; p += 3, q += 4) {
      for (var c = 0; c < 3; c++) {
        sum += (rgb[p + c] - rgba[q + c]).abs();
      }
    }
    return sum / rgb.length;
  }

  testWidgets('a JPEG decodes to its pixels, also with partial blocks', (
    tester,
  ) async {
    // Sizes that are not multiples of 16, a flat color and a gradient.
    for (final (width, height, grain) in [(37, 21, 0), (341, 256, 30)]) {
      final rgb = gradientWithGrain(
        width,
        height,
        top: 0x204080,
        bottom: 0xe0c040,
        grain: grain,
        seed: 1,
      );
      final jpeg = encodeJpeg(rgb, width, height, quality: 90);
      final (w, h, rgba) = (await tester.runAsync(() => decode(jpeg)))!;
      expect((w, h), (width, height));
      expect(difference(rgb, rgba), lessThan(grain == 0 ? 2 : 8));
    }
  });

  testWidgets('the pictures have the sizes that the README gives', (
    tester,
  ) async {
    for (final (kind, low, high) in [
      (RestartImages.small, 31, 35),
      (RestartImages.photo, 520, 580),
    ]) {
      final jpeg = kind.jpeg(0);
      expect(jpeg.length / 1024, inInclusiveRange(low, high), reason: '$kind');
      expect(kind.jpeg(0), jpeg, reason: 'the same bytes each time');
      final (w, h, _) = (await tester.runAsync(() => decode(jpeg)))!;
      expect((w, h), (kind.width, kind.height));
    }
  });

  test('the pictures are the same bytes on every machine', () {
    // FNV-1a of the bytes. A change of the encoder or of the pictures
    // changes these on purpose: write the new values.
    int fnv(List<int> bytes) {
      var hash = 0x811c9dc5;
      for (final byte in bytes) {
        hash = ((hash ^ byte) * 0x01000193) & 0xffffffff;
      }
      return hash;
    }

    expect(
      [
        for (final kind in RestartImages.values)
          for (final index in [0, 11])
            (kind.jpeg(index).length, fnv(kind.jpeg(index))),
      ],
      [
        (33560, 0x119289aa),
        (33456, 0x55eed877),
        (559381, 0x5297040f),
        (557655, 0xb2212f1c),
      ],
    );
  });
}
