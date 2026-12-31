import 'dart:math' as math;
import 'dart:typed_data';

/// The number of pixels of the image file [bytes], as the file says it. It is
/// PNG, JPEG, GIF, WebP or BMP, all that an SVG can embed, whatever the SVG
/// calls it. A file that says more than one size has the largest one: which
/// one a browser takes is not known.
///
/// Throws a [FormatException] when the file is something else, or damaged.
int pixelsInHeader(Uint8List bytes) {
  final file = _ImageFile(bytes);
  try {
    file._read();
  } on RangeError {
    // It is cut off. What was read before counts.
  }
  if (file._width > 0 && file._height > 0) return file._width * file._height;
  throw const FormatException('it is not a PNG, JPEG, GIF, WebP or BMP image');
}

class _ImageFile {
  _ImageFile(Uint8List bytes) : _data = ByteData.sublistView(bytes);

  final ByteData _data;
  var _width = 0;
  var _height = 0;

  void _add(int width, int height) {
    // PNG and BMP have 32 bits for each. The product of larger ones is not
    // the number of the pixels.
    if (width > 0x7fffffff || height > 0x7fffffff) {
      throw const FormatException('it is too large');
    }
    _width = math.max(_width, width);
    _height = math.max(_height, height);
  }

  /// Gives back [at], where [bytes] bytes are read. A read after the end has
  /// another error in JavaScript.
  int _in(int at, int bytes) =>
      RangeError.checkValueInInterval(at, 0, _data.lengthInBytes - bytes);

  int _byte(int at) => _data.getUint8(_in(at, 1));
  int _big16(int at) => _data.getUint16(_in(at, 2));
  int _big32(int at) => _data.getUint32(_in(at, 4));
  int _little16(int at) => _data.getUint16(_in(at, 2), Endian.little);
  int _little24(int at) => _little16(at) + (_byte(at + 2) << 16);
  int _little32(int at) => _data.getUint32(_in(at, 4), Endian.little);
  int _signed32(int at) => _data.getInt32(_in(at, 4), Endian.little);

  /// Whether the characters of [text] are at [at].
  bool _has(String text, int at) {
    for (var i = 0; i < text.length; i++) {
      if (_byte(at + i) != text.codeUnitAt(i)) return false;
    }
    return true;
  }

  void _read() {
    if (_has('\x89PNG\r\n\x1a\n', 0)) {
      _readPng();
    } else if (_has('\xff\xd8', 0)) {
      _readJpeg();
    } else if (_has('GIF8', 0)) {
      _readGif();
    } else if (_has('RIFF', 0) && _has('WEBP', 8)) {
      _readWebP();
    } else if (_has('BM', 0)) {
      _readBmp();
    }
  }

  /// The chunks: the header, and the frames of an animation.
  void _readPng() {
    for (var at = 8; ; at += 12 + _big32(at)) {
      if (_has('IHDR', at + 4)) {
        _add(_big32(at + 8), _big32(at + 12));
      } else if (_has('fcTL', at + 4)) {
        _add(_big32(at + 12), _big32(at + 16));
      }
    }
  }

  /// The segments, each after its marker, up to the end of the image. What is
  /// between them is skipped, as the decoders do.
  void _readJpeg() {
    for (var at = 2; ; at++) {
      if (_byte(at) != 0xff) continue;
      switch (_byte(at + 1)) {
        // The other byte 0xff of the image data, filling, and markers without
        // a segment.
        case 0 || 0xff || 0x01 || >= 0xd0 && <= 0xd8:
          continue;
        case 0xd9:
          return;
        // A frame. The others among these are tables.
        case >= 0xc0 && <= 0xcf && != 0xc4 && != 0xc8 && != 0xcc:
          final height = _big16(at + 5);
          // The height comes after the image data: no decoder reads that.
          if (height == 0) throw const FormatException('it has no height');
          _add(_big16(at + 7), height);
      }
      // To the last byte of the segment.
      at += 1 + _big16(at + 2);
    }
  }

  /// The screen, and the frames. Browsers make the screen larger for them.
  void _readGif() {
    _add(_little16(6), _little16(8));
    var at = 13 + _gifColors(10);
    while (true) {
      switch (_byte(at)) {
        case 0x2c:
          _add(
            _little16(at + 1) + _little16(at + 5),
            _little16(at + 3) + _little16(at + 7),
          );
          at += 11 + _gifColors(at + 9);
        case 0x21:
          at += 2;
        default:
          return;
      }
      // The data, in blocks up to an empty one.
      for (var length = 1; length > 0;) {
        length = _byte(at);
        at += 1 + length;
      }
    }
  }

  /// The bytes of the color table that [at] tells of.
  int _gifColors(int at) => _byte(at) < 0x80 ? 0 : 6 << (_byte(at) & 7);

  /// The chunks: the canvas, the frames of an animation and the images in
  /// them.
  void _readWebP() {
    for (var at = 12; ;) {
      final data = at + 8;
      if (_has('VP8X', at)) {
        _add(1 + _little24(data + 4), 1 + _little24(data + 7));
      } else if (_has('ANMF', at)) {
        _add(1 + _little24(data + 6), 1 + _little24(data + 9));
        // The image of the frame is in the chunk.
        at = data + 16;
        continue;
      } else if (_has('VP8L', at)) {
        final sizes = _little32(data + 1);
        _add(1 + (sizes & 0x3fff), 1 + (sizes >> 14 & 0x3fff));
      } else if (_has('VP8 ', at)) {
        _add(_little16(data + 6) & 0x3fff, _little16(data + 8) & 0x3fff);
      }
      final length = _little32(at + 4);
      at = data + length + (length & 1);
    }
  }

  void _readBmp() {
    // The first version of the format has 16 bits for each.
    if (_little32(14) == 12) {
      _add(_little16(18), _little16(20));
    } else {
      // The height is negative when the first row is the one at the top.
      _add(_signed32(18).abs(), _signed32(22).abs());
    }
  }
}
