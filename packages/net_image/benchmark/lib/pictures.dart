// The pictures of the benchmark of the images shown after a restart, made
// by the benchmark itself (see jpeg.dart). Plain Dart, without Flutter, so
// that bin/restart.dart makes them too.
import 'dart:typed_data';

import 'jpeg.dart';

/// The kinds of picture of the benchmark: 12 JPEGs each, with 4:2:0 chroma
/// subsampling, a color gradient and grain.
enum RestartImages {
  /// 341 × 256 pixels, about 33 KB each, shown at their size.
  small(341, 256, 85, 52, 'small images (341 × 256, about 33 KB)'),

  /// 1600 × 1200 pixels, about 550 KB each, scaled down to be shown in
  /// 341 × 256.
  photo(
    1600,
    1200,
    80,
    47,
    'photos (1600 × 1200, about 550 KB, shown at 341 × 256)',
  );

  const RestartImages(
    this.width,
    this.height,
    this.quality,
    this.grain,
    this.description,
  );

  final int width;
  final int height;

  /// The JPEG quality, from 1 to 100.
  final int quality;

  /// The most levels of grain.
  final int grain;

  /// What the results name them.
  final String description;

  /// The JPEG of picture [index], from 0 to 11: the same bytes on every
  /// machine.
  Uint8List jpeg(int index) => encodeJpeg(
    gradientWithGrain(
      width,
      height,
      top: _colors[index % _colors.length].$1,
      bottom: _colors[index % _colors.length].$2,
      grain: grain,
      seed: 0x9e3779b9 ^ (index + 1) * 7919,
    ),
    width,
    height,
    quality: quality,
  );

  static const _colors = [
    (0x8a2be2, 0x32cd32),
    (0x1e90ff, 0xffd700),
    (0xdc143c, 0x00ced1),
    (0x2e8b57, 0xff8c00),
    (0x4b0082, 0xf0e68c),
    (0xb22222, 0x87ceeb),
  ];
}

/// The URL of picture [index] of [kind].
Uri imageUrl(RestartImages kind, int index) =>
    Uri.parse('https://images.example.com/${kind.name}/$index.jpg');
