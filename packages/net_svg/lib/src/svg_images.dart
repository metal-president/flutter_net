import 'dart:math' as math;
import 'dart:typed_data';

import 'image_pixels.dart';
import 'svg_exception.dart';

/// The pixels that an image counts as at least, for what it takes to decode
/// it.
const _minPixels = 64 * 64;

/// The pixels of [images], the files in an SVG, or more than [most] once
/// they are more. Throws an [SvgFormatException] when the size of one of
/// them cannot be read. `flutter_svg` decodes all of them in their full size
/// before it draws the SVG.
Future<int> pixelsOf(List<Uint8List> images, int most) async {
  var pixels = 0;
  for (final image in images) {
    if (pixels > most) break;
    try {
      pixels += math.max(_minPixels, await imagePixels(image));
    } on Object catch (error) {
      throw SvgFormatException(
        'The size of an image in the SVG cannot be read: $error',
      );
    }
  }
  return pixels;
}
