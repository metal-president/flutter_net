// The BlurHash algorithm, in plain Dart (no Flutter), so that the
// benchmark can run it compiled ahead of time on the command line.
import 'dart:math' as math;
import 'dart:typed_data';

const _characters =
    '0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz'
    r'#$%*+,-.:;=?@[]^_{|}~';

/// The value of each ASCII character, or -1 for one that is not a digit.
final Int8List _values = () {
  final values = Int8List(128)..fillRange(0, 128, -1);
  for (var i = 0; i < _characters.length; i++) {
    values[_characters.codeUnitAt(i)] = i;
  }
  return values;
}();

/// The number of components (x, y) of [hash], or null when it is not a
/// valid BlurHash.
(int, int)? blurHashComponents(String hash) {
  if (hash.length < 6) return null;
  for (var i = 0; i < hash.length; i++) {
    final unit = hash.codeUnitAt(i);
    if (unit >= 128 || _values[unit] < 0) return null;
  }
  final sizeFlag = _decode83(hash, 0, 1);
  final numY = sizeFlag ~/ 9 + 1;
  final numX = sizeFlag % 9 + 1;
  if (hash.length != 4 + 2 * numX * numY) return null;
  return (numX, numY);
}

/// Decodes [hash] into [width] × [height] colors (0xAARRGGBB, row by
/// row), or null when it is not a valid BlurHash.
Int32List? decodeBlurHash(String hash, int width, int height, double punch) {
  final components = blurHashComponents(hash);
  if (components == null || width < 1 || height < 1) return null;
  final (numX, numY) = components;
  final maximum = (_decode83(hash, 1, 2) + 1) / 166 * punch;
  final count = numX * numY;
  final colors = Float64List(count * 3);
  final dc = _decode83(hash, 2, 6);
  colors[0] = _toLinear(dc >> 16);
  colors[1] = _toLinear((dc >> 8) & 255);
  colors[2] = _toLinear(dc & 255);
  for (var i = 1; i < count; i++) {
    final value = _decode83(hash, 4 + i * 2, 6 + i * 2);
    colors[i * 3] = _signPow((value ~/ (19 * 19) - 9) / 9, 2) * maximum;
    colors[i * 3 + 1] = _signPow((value ~/ 19 % 19 - 9) / 9, 2) * maximum;
    colors[i * 3 + 2] = _signPow((value % 19 - 9) / 9, 2) * maximum;
  }
  // The cosines of each column and row, computed once.
  final cosX = Float64List(width * numX);
  for (var x = 0; x < width; x++) {
    for (var i = 0; i < numX; i++) {
      cosX[x * numX + i] = math.cos(math.pi * x * i / width);
    }
  }
  final cosY = Float64List(height * numY);
  for (var y = 0; y < height; y++) {
    for (var j = 0; j < numY; j++) {
      cosY[y * numY + j] = math.cos(math.pi * y * j / height);
    }
  }
  final argb = Int32List(width * height);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      var r = 0.0;
      var g = 0.0;
      var b = 0.0;
      for (var j = 0; j < numY; j++) {
        final cy = cosY[y * numY + j];
        for (var i = 0; i < numX; i++) {
          final basis = cosX[x * numX + i] * cy;
          final c = (j * numX + i) * 3;
          r += colors[c] * basis;
          g += colors[c + 1] * basis;
          b += colors[c + 2] * basis;
        }
      }
      argb[y * width + x] =
          0xff000000 | (_toSrgb(r) << 16) | (_toSrgb(g) << 8) | _toSrgb(b);
    }
  }
  return argb;
}

int _decode83(String text, int start, int end) {
  var value = 0;
  for (var i = start; i < end; i++) {
    value = value * 83 + _values[text.codeUnitAt(i)];
  }
  return value;
}

String _encode83(int value, int length) {
  final buffer = StringBuffer();
  for (var i = 1; i <= length; i++) {
    final digit = value ~/ math.pow(83, length - i).toInt() % 83;
    buffer.write(_characters[digit]);
  }
  return buffer.toString();
}

double _toLinear(int value) {
  final v = value / 255;
  return v <= 0.04045 ? v / 12.92 : math.pow((v + 0.055) / 1.055, 2.4) * 1.0;
}

int _toSrgb(double value) {
  final v = value.clamp(0.0, 1.0);
  return v <= 0.0031308
      ? (v * 12.92 * 255 + 0.5).floor()
      : ((1.055 * math.pow(v, 1 / 2.4) - 0.055) * 255 + 0.5).floor();
}

double _signPow(double value, double exponent) =>
    (math.pow(value.abs(), exponent) * value.sign).toDouble();

/// The BlurHash of the pixels of [request]; see `BlurHash.encode`.
String encodeBlurHash(BlurHashEncodeRequest request) {
  final BlurHashEncodeRequest(
    :pixels,
    :width,
    :height,
    :componentsX,
    :componentsY,
  ) = request;
  if (pixels.length < width * height * 4) {
    throw ArgumentError('Fewer pixels than width × height');
  }
  // The linear values of each pixel, computed once.
  final linear = Float64List(width * height * 3);
  for (var p = 0; p < width * height; p++) {
    linear[p * 3] = _toLinear(pixels[p * 4]);
    linear[p * 3 + 1] = _toLinear(pixels[p * 4 + 1]);
    linear[p * 3 + 2] = _toLinear(pixels[p * 4 + 2]);
  }
  final factors = <(double, double, double)>[];
  for (var j = 0; j < componentsY; j++) {
    for (var i = 0; i < componentsX; i++) {
      final normalisation = i == 0 && j == 0 ? 1 : 2;
      var r = 0.0;
      var g = 0.0;
      var b = 0.0;
      for (var y = 0; y < height; y++) {
        final cy = math.cos(math.pi * j * y / height);
        for (var x = 0; x < width; x++) {
          final basis = normalisation * math.cos(math.pi * i * x / width) * cy;
          final p = (y * width + x) * 3;
          r += basis * linear[p];
          g += basis * linear[p + 1];
          b += basis * linear[p + 2];
        }
      }
      final scale = 1 / (width * height);
      factors.add((r * scale, g * scale, b * scale));
    }
  }
  final buffer = StringBuffer()
    ..write(_encode83((componentsX - 1) + (componentsY - 1) * 9, 1));
  final ac = factors.skip(1);
  double maximum;
  if (ac.isNotEmpty) {
    var actual = 0.0;
    for (final (r, g, b) in ac) {
      actual = math.max(actual, math.max(r.abs(), math.max(g.abs(), b.abs())));
    }
    final quantised = (actual * 166 - 0.5).floor().clamp(0, 82);
    maximum = (quantised + 1) / 166;
    buffer.write(_encode83(quantised, 1));
  } else {
    maximum = 1;
    buffer.write(_encode83(0, 1));
  }
  final (dr, dg, db) = factors.first;
  buffer.write(
    _encode83((_toSrgb(dr) << 16) + (_toSrgb(dg) << 8) + _toSrgb(db), 4),
  );
  int quantise(double v) =>
      (_signPow(v / maximum, 0.5) * 9 + 9.5).floor().clamp(0, 18);
  for (final (r, g, b) in ac) {
    buffer.write(
      _encode83(quantise(r) * 19 * 19 + quantise(g) * 19 + quantise(b), 2),
    );
  }
  return buffer.toString();
}

/// The input of [encodeBlurHash], sent to another isolate.
final class BlurHashEncodeRequest {
  /// The RGBA [pixels] of [width] × [height], and the components.
  const BlurHashEncodeRequest(
    this.pixels,
    this.width,
    this.height,
    this.componentsX,
    this.componentsY,
  );

  /// The pixels, 4 bytes each (red, green, blue, alpha).
  final Uint8List pixels;

  /// The width in pixels.
  final int width;

  /// The height in pixels.
  final int height;

  /// The components across (1 to 9).
  final int componentsX;

  /// The components down (1 to 9).
  final int componentsY;
}
