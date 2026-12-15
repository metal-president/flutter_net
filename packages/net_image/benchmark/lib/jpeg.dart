// A baseline JPEG encoder, so that the benchmark of images shown after a
// restart makes its own pictures: no binary files in the repository, and
// the same bytes on every machine. Plain Dart, without Flutter.
import 'dart:math';
import 'dart:typed_data';

/// The pixels of a picture made for the benchmark: a vertical gradient from
/// [top] to [bottom] (RGB colors as 0xRRGGBB), with grain of [grain] levels
/// at most (from a pseudo-random sequence that starts at [seed]), as 3
/// bytes per pixel (red, green, blue), row after row.
Uint8List gradientWithGrain(
  int width,
  int height, {
  required int top,
  required int bottom,
  required int grain,
  required int seed,
}) {
  final pixels = Uint8List(width * height * 3);
  // A xorshift generator: fast, and the same on every platform.
  var state = seed | 1;
  int next() {
    state ^= (state << 13) & 0xffffffff;
    state ^= state >> 17;
    state ^= (state << 5) & 0xffffffff;
    return state;
  }

  var p = 0;
  for (var y = 0; y < height; y++) {
    final t = height == 1 ? 0.0 : y / (height - 1);
    final r = _mix(top >> 16, bottom >> 16, t);
    final g = _mix(top >> 8, bottom >> 8, t);
    final b = _mix(top, bottom, t);
    for (var x = 0; x < width; x++) {
      final n = next();
      // Mostly light and dark grain, with a little of color.
      final light = (n & 0xff) * grain ~/ 255 - grain ~/ 2;
      final color = ((n >> 8) & 0x3f) * grain ~/ 252 - grain ~/ 8;
      pixels[p++] = (r + light + color).clamp(0, 255);
      pixels[p++] = (g + light).clamp(0, 255);
      pixels[p++] = (b + light - color).clamp(0, 255);
    }
  }
  return pixels;
}

int _mix(int from, int to, double t) =>
    ((from & 0xff) + ((to & 0xff) - (from & 0xff)) * t).round();

/// [rgb] (3 bytes per pixel, row after row) of [width] × [height] pixels,
/// encoded as a baseline JPEG with 4:2:0 chroma subsampling and the
/// Huffman tables of the standard (ITU T.81, annex K), at [quality] from 1
/// to 100 (50 gives the quantization tables of annex K; see [_scaled]).
Uint8List encodeJpeg(Uint8List rgb, int width, int height, {int quality = 85}) {
  if (rgb.length != width * height * 3) {
    throw ArgumentError.value(rgb.length, 'rgb', 'not $width × $height × 3');
  }
  if (width < 1 || height < 1 || width > 65535 || height > 65535) {
    throw RangeError('the size must be 1 to 65535 pixels a side');
  }
  final luma = _scaled(_lumaQuant, quality);
  final chroma = _scaled(_chromaQuant, quality);
  final out = _BitWriter();
  out
    ..bytes([0xff, 0xd8]) // SOI
    // APP0, JFIF 1.1, no density.
    ..bytes([0xff, 0xe0, 0, 16, 0x4a, 0x46, 0x49, 0x46, 0, 1, 1, 0, 0, 1])
    ..bytes([0, 1, 0, 0])
    // DQT: the two tables, in zigzag order.
    ..bytes([0xff, 0xdb, 0, 132, 0])
    ..bytes([for (var i = 0; i < 64; i++) luma[_zigzag[i]]])
    ..bytes([1])
    ..bytes([for (var i = 0; i < 64; i++) chroma[_zigzag[i]]])
    // SOF0: 8 bits, 3 components; Y 2 × 2, Cb and Cr 1 × 1.
    ..bytes([0xff, 0xc0, 0, 17, 8, height >> 8, height & 0xff])
    ..bytes([width >> 8, width & 0xff, 3, 1, 0x22, 0, 2, 0x11, 1, 3, 0x11, 1])
    // DHT: the four tables of annex K.
    ..huffmanTable(0x00, _dcLumaBits, _dcLumaValues)
    ..huffmanTable(0x10, _acLumaBits, _acLumaValues)
    ..huffmanTable(0x01, _dcChromaBits, _dcChromaValues)
    ..huffmanTable(0x11, _acChromaBits, _acChromaValues)
    // SOS: 3 components, all coefficients.
    ..bytes([0xff, 0xda, 0, 12, 3, 1, 0x00, 2, 0x11, 3, 0x11, 0, 63, 0]);

  final dcLuma = _codes(_dcLumaBits, _dcLumaValues);
  final acLuma = _codes(_acLumaBits, _acLumaValues);
  final dcChroma = _codes(_dcChromaBits, _dcChromaValues);
  final acChroma = _codes(_acChromaBits, _acChromaValues);
  final y = Float64List(256);
  final cb = Float64List(64);
  final cr = Float64List(64);
  final block = Float64List(64);
  final coefficients = Int32List(64);
  var previousY = 0;
  var previousCb = 0;
  var previousCr = 0;

  for (var mcuY = 0; mcuY < height; mcuY += 16) {
    for (var mcuX = 0; mcuX < width; mcuX += 16) {
      cb.fillRange(0, 64, 0);
      cr.fillRange(0, 64, 0);
      for (var dy = 0; dy < 16; dy++) {
        // The pixels past an edge repeat the last row or column.
        final row = (mcuY + dy < height ? mcuY + dy : height - 1) * width;
        for (var dx = 0; dx < 16; dx++) {
          final p = (row + (mcuX + dx < width ? mcuX + dx : width - 1)) * 3;
          final r = rgb[p];
          final g = rgb[p + 1];
          final b = rgb[p + 2];
          y[dy * 16 + dx] = 0.299 * r + 0.587 * g + 0.114 * b - 128;
          // Cb and Cr of the 2 × 2 pixels, averaged.
          final c = (dy >> 1) * 8 + (dx >> 1);
          cb[c] += (-0.168736 * r - 0.331264 * g + 0.5 * b) / 4;
          cr[c] += (0.5 * r - 0.418688 * g - 0.081312 * b) / 4;
        }
      }
      for (final (x0, y0) in const [(0, 0), (8, 0), (0, 8), (8, 8)]) {
        for (var i = 0; i < 64; i++) {
          block[i] = y[(y0 + (i >> 3)) * 16 + x0 + (i & 7)];
        }
        previousY = out.block(
          block,
          luma,
          coefficients,
          previousY,
          dcLuma,
          acLuma,
        );
      }
      previousCb = out.block(
        cb,
        chroma,
        coefficients,
        previousCb,
        dcChroma,
        acChroma,
      );
      previousCr = out.block(
        cr,
        chroma,
        coefficients,
        previousCr,
        dcChroma,
        acChroma,
      );
    }
  }
  out
    ..flushBits()
    ..bytes([0xff, 0xd9]); // EOI
  return out.takeBytes();
}

/// The quantization table [base] at [quality]: [base] itself at 50; below
/// that its values times 5000 ~/ [quality] % (a whole number), above it
/// times (200 - 2 × [quality]) %, rounded, within 1 to 255.
Uint8List _scaled(List<int> base, int quality) {
  final q = quality.clamp(1, 100);
  final scale = q < 50 ? 5000 ~/ q : 200 - q * 2;
  return Uint8List.fromList([
    for (final value in base) ((value * scale + 50) ~/ 100).clamp(1, 255),
  ]);
}

/// The Huffman codes of a table, as (code, length) by value.
List<(int, int)> _codes(List<int> bits, List<int> values) {
  final codes = List.filled(256, (0, 0));
  var code = 0;
  var k = 0;
  for (var length = 1; length <= 16; length++) {
    for (var i = 0; i < bits[length - 1]; i++) {
      codes[values[k++]] = (code, length);
      code++;
    }
    code <<= 1;
  }
  return codes;
}

/// cos((2x + 1)uπ/16) × c(u)/2, by u * 8 + x.
final Float64List _dctTable = () {
  final table = Float64List(64);
  for (var u = 0; u < 8; u++) {
    final c = u == 0 ? sqrt1_2 / 2 : 0.5;
    for (var x = 0; x < 8; x++) {
      table[u * 8 + x] = c * _cosine((2 * x + 1) * u);
    }
  }
  return table;
}();

/// cos(kπ/16), from [_cosines].
double _cosine(int k) {
  final turn = k % 32;
  final half = turn > 16 ? 32 - turn : turn;
  return half <= 8 ? _cosines[half] : -_cosines[16 - half];
}

/// cos(kπ/16) for k from 0 to 8, each the double nearest to it. Written
/// out rather than computed, so that the pictures are the same bytes
/// whatever the `cos` of the platform rounds to.
const _cosines = [
  1.0,
  0.9807852804032304,
  0.9238795325112867,
  0.8314696123025452,
  0.7071067811865476,
  0.5555702330196022,
  0.3826834323650898,
  0.19509032201612828,
  0.0,
];

final class _BitWriter {
  final _out = BytesBuilder(copy: false);
  final _chunk = Uint8List(4096);
  var _length = 0;
  var _bits = 0;
  var _count = 0;
  final _rows = Float64List(64);

  void bytes(List<int> values) {
    for (final value in values) {
      _byte(value);
    }
  }

  void _byte(int value) {
    if (_length == _chunk.length) {
      _out.add(Uint8List.fromList(_chunk));
      _length = 0;
    }
    _chunk[_length++] = value;
  }

  void huffmanTable(int classAndId, List<int> bits, List<int> values) {
    final length = 2 + 1 + 16 + values.length;
    bytes([0xff, 0xc4, length >> 8, length & 0xff, classAndId]);
    bytes(bits);
    bytes(values);
  }

  /// Writes the [length] low bits of [code], with a 0 byte after each 0xff
  /// byte of the entropy-coded data.
  void _write(int code, int length) {
    _bits = (_bits << length) | (code & ((1 << length) - 1));
    _count += length;
    while (_count >= 8) {
      final byte = (_bits >> (_count - 8)) & 0xff;
      _byte(byte);
      if (byte == 0xff) _byte(0);
      _count -= 8;
    }
    _bits &= (1 << _count) - 1;
  }

  /// Pads the last byte with 1 bits.
  void flushBits() {
    if (_count > 0) _write(0x7f, 8 - _count);
  }

  /// Transforms, quantizes and writes [block] (64 samples, centered on 0);
  /// returns its DC coefficient, for the next block of the component.
  int block(
    Float64List block,
    Uint8List quant,
    Int32List coefficients,
    int previousDc,
    List<(int, int)> dc,
    List<(int, int)> ac,
  ) {
    // The 2-D DCT, rows then columns.
    for (var row = 0; row < 8; row++) {
      for (var u = 0; u < 8; u++) {
        var sum = 0.0;
        for (var x = 0; x < 8; x++) {
          sum += _dctTable[u * 8 + x] * block[row * 8 + x];
        }
        _rows[row * 8 + u] = sum;
      }
    }
    for (var u = 0; u < 8; u++) {
      for (var v = 0; v < 8; v++) {
        var sum = 0.0;
        for (var y = 0; y < 8; y++) {
          sum += _dctTable[v * 8 + y] * _rows[y * 8 + u];
        }
        final index = v * 8 + u;
        coefficients[index] = (sum / quant[index]).round();
      }
    }
    final value = coefficients[0];
    final (code, length) = dc[_category(value - previousDc)];
    _write(code, length);
    _writeValue(value - previousDc);
    var zeros = 0;
    for (var i = 1; i < 64; i++) {
      final coefficient = coefficients[_zigzag[i]];
      if (coefficient == 0) {
        zeros++;
        continue;
      }
      while (zeros > 15) {
        final (zrl, zrlLength) = ac[0xf0];
        _write(zrl, zrlLength);
        zeros -= 16;
      }
      final category = _category(coefficient);
      final (code, length) = ac[(zeros << 4) | category];
      _write(code, length);
      _writeValue(coefficient);
      zeros = 0;
    }
    if (zeros > 0) {
      final (eob, eobLength) = ac[0x00];
      _write(eob, eobLength);
    }
    return value;
  }

  /// Writes the bits of [value] after its category: a negative value as
  /// its one's complement.
  void _writeValue(int value) {
    final category = _category(value);
    if (category == 0) return;
    _write(value < 0 ? value - 1 : value, category);
  }

  Uint8List takeBytes() {
    _out.add(Uint8List.sublistView(_chunk, 0, _length));
    _length = 0;
    return _out.takeBytes();
  }
}

/// The number of bits of the magnitude of [value].
int _category(int value) {
  var magnitude = value.abs();
  var bits = 0;
  while (magnitude > 0) {
    bits++;
    magnitude >>= 1;
  }
  return bits;
}

/// The index, in row order, of each coefficient in zigzag order.
const _zigzag = [
  0, 1, 8, 16, 9, 2, 3, 10, 17, 24, 32, 25, 18, 11, 4, 5, //
  12, 19, 26, 33, 40, 48, 41, 34, 27, 20, 13, 6, 7, 14, 21, 28,
  35, 42, 49, 56, 57, 50, 43, 36, 29, 22, 15, 23, 30, 37, 44, 51,
  58, 59, 52, 45, 38, 31, 39, 46, 53, 60, 61, 54, 47, 55, 62, 63,
];

// The tables of annex K of ITU T.81, in row order.
const _lumaQuant = [
  16, 11, 10, 16, 24, 40, 51, 61, 12, 12, 14, 19, 26, 58, 60, 55, //
  14, 13, 16, 24, 40, 57, 69, 56, 14, 17, 22, 29, 51, 87, 80, 62,
  18, 22, 37, 56, 68, 109, 103, 77, 24, 35, 55, 64, 81, 104, 113, 92,
  49, 64, 78, 87, 103, 121, 120, 101, 72, 92, 95, 98, 112, 100, 103, 99,
];

const _chromaQuant = [
  17, 18, 24, 47, 99, 99, 99, 99, 18, 21, 26, 66, 99, 99, 99, 99, //
  24, 26, 56, 99, 99, 99, 99, 99, 47, 66, 99, 99, 99, 99, 99, 99,
  99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99,
  99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99,
];

const _dcLumaBits = [0, 1, 5, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0, 0, 0];
const _dcLumaValues = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11];
const _dcChromaBits = [0, 3, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0];
const _dcChromaValues = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11];

const _acLumaBits = [0, 2, 1, 3, 3, 2, 4, 3, 5, 5, 4, 4, 0, 0, 1, 0x7d];
const _acLumaValues = [
  0x01, 0x02, 0x03, 0x00, 0x04, 0x11, 0x05, 0x12, 0x21, 0x31, 0x41, 0x06, //
  0x13, 0x51, 0x61, 0x07, 0x22, 0x71, 0x14, 0x32, 0x81, 0x91, 0xa1, 0x08,
  0x23, 0x42, 0xb1, 0xc1, 0x15, 0x52, 0xd1, 0xf0, 0x24, 0x33, 0x62, 0x72,
  0x82, 0x09, 0x0a, 0x16, 0x17, 0x18, 0x19, 0x1a, 0x25, 0x26, 0x27, 0x28,
  0x29, 0x2a, 0x34, 0x35, 0x36, 0x37, 0x38, 0x39, 0x3a, 0x43, 0x44, 0x45,
  0x46, 0x47, 0x48, 0x49, 0x4a, 0x53, 0x54, 0x55, 0x56, 0x57, 0x58, 0x59,
  0x5a, 0x63, 0x64, 0x65, 0x66, 0x67, 0x68, 0x69, 0x6a, 0x73, 0x74, 0x75,
  0x76, 0x77, 0x78, 0x79, 0x7a, 0x83, 0x84, 0x85, 0x86, 0x87, 0x88, 0x89,
  0x8a, 0x92, 0x93, 0x94, 0x95, 0x96, 0x97, 0x98, 0x99, 0x9a, 0xa2, 0xa3,
  0xa4, 0xa5, 0xa6, 0xa7, 0xa8, 0xa9, 0xaa, 0xb2, 0xb3, 0xb4, 0xb5, 0xb6,
  0xb7, 0xb8, 0xb9, 0xba, 0xc2, 0xc3, 0xc4, 0xc5, 0xc6, 0xc7, 0xc8, 0xc9,
  0xca, 0xd2, 0xd3, 0xd4, 0xd5, 0xd6, 0xd7, 0xd8, 0xd9, 0xda, 0xe1, 0xe2,
  0xe3, 0xe4, 0xe5, 0xe6, 0xe7, 0xe8, 0xe9, 0xea, 0xf1, 0xf2, 0xf3, 0xf4,
  0xf5, 0xf6, 0xf7, 0xf8, 0xf9, 0xfa,
];

const _acChromaBits = [0, 2, 1, 2, 4, 4, 3, 4, 7, 5, 4, 4, 0, 1, 2, 0x77];
const _acChromaValues = [
  0x00, 0x01, 0x02, 0x03, 0x11, 0x04, 0x05, 0x21, 0x31, 0x06, 0x12, 0x41, //
  0x51, 0x07, 0x61, 0x71, 0x13, 0x22, 0x32, 0x81, 0x08, 0x14, 0x42, 0x91,
  0xa1, 0xb1, 0xc1, 0x09, 0x23, 0x33, 0x52, 0xf0, 0x15, 0x62, 0x72, 0xd1,
  0x0a, 0x16, 0x24, 0x34, 0xe1, 0x25, 0xf1, 0x17, 0x18, 0x19, 0x1a, 0x26,
  0x27, 0x28, 0x29, 0x2a, 0x35, 0x36, 0x37, 0x38, 0x39, 0x3a, 0x43, 0x44,
  0x45, 0x46, 0x47, 0x48, 0x49, 0x4a, 0x53, 0x54, 0x55, 0x56, 0x57, 0x58,
  0x59, 0x5a, 0x63, 0x64, 0x65, 0x66, 0x67, 0x68, 0x69, 0x6a, 0x73, 0x74,
  0x75, 0x76, 0x77, 0x78, 0x79, 0x7a, 0x82, 0x83, 0x84, 0x85, 0x86, 0x87,
  0x88, 0x89, 0x8a, 0x92, 0x93, 0x94, 0x95, 0x96, 0x97, 0x98, 0x99, 0x9a,
  0xa2, 0xa3, 0xa4, 0xa5, 0xa6, 0xa7, 0xa8, 0xa9, 0xaa, 0xb2, 0xb3, 0xb4,
  0xb5, 0xb6, 0xb7, 0xb8, 0xb9, 0xba, 0xc2, 0xc3, 0xc4, 0xc5, 0xc6, 0xc7,
  0xc8, 0xc9, 0xca, 0xd2, 0xd3, 0xd4, 0xd5, 0xd6, 0xd7, 0xd8, 0xd9, 0xda,
  0xe2, 0xe3, 0xe4, 0xe5, 0xe6, 0xe7, 0xe8, 0xe9, 0xea, 0xf2, 0xf3, 0xf4,
  0xf5, 0xf6, 0xf7, 0xf8, 0xf9, 0xfa,
];
