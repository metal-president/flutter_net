import 'dart:convert';
import 'dart:typed_data';

import 'package:vector_graphics_codec/vector_graphics_codec.dart';

import 'svg_exception.dart';

/// Why an SVG is refused whose compiled form is not as expected.
const isUnknownSvg = SvgFormatException(
  'The SVG has a part that this version of net_svg cannot check. A later '
  'version may show it',
);

/// The same when the reason is not the SVG: another one that is known to be as
/// expected, with all kinds of parts, is refused too.
const isUnknownFormat = SvgFormatException(
  'This version of net_svg does not know the format of the installed '
  'vector_graphics_codec and vector_graphics_compiler: the reason is not this '
  'SVG. Update net_svg, or use older versions of these two packages',
);

/// What a compiled SVG consists of, in the order in which it is written. The
/// last two are mixed. All but the first and the last have numbers.
enum SvgRecord {
  /// The width and the height, once.
  size,

  /// An image file.
  image,

  /// The colors of a gradient, and where they are.
  gradient,

  /// How something is filled, or a line is drawn. A blur can be after it.
  paint,

  /// The outline of a shape.
  path,

  /// Where a text is.
  textPosition,

  /// A text, and its font.
  text,

  /// The start of a pattern. What it consists of follows as commands.
  pattern,

  /// Something to draw, or the start or end of a layer or of a clip.
  command,
}

/// Follows the codec through a compiled SVG, and checks that what it reads is
/// what the compiler writes: the records in their order, with the numbers 0,
/// 1, 2 and so on, commands only for what is there, and no byte more or less.
///
/// The format has 16 bits for a number, and as many for the length of a text,
/// of the name of a font, and of the colors of a gradient. Two places check
/// that they are enough:
///
/// - `svg_limits.dart` the lengths, before the parsing. The compiled SVG does
///   not say how long they were.
/// - This the numbers, after it. Only the parser knows how many there are.
///
/// Do not remove one because of the other: each finds only its own.
class SvgLayout {
  /// Follows the codec through [_data].
  SvgLayout(this._data);

  final ByteData _data;

  /// Where the next record is. The first is after the name of the format (4
  /// bytes) and its version.
  var _position = 5;

  var _last = SvgRecord.size;
  final _counts = List.filled(SvgRecord.values.length, 0);

  var _segments = 0;
  var _numbers = 0;

  /// The version of the format for which the bytes of a record are known. In
  /// another one they are not checked, only the order and the numbers.
  bool get _isKnown => _data.getUint8(4) == 1;

  /// The mark before the first command. The start of a pattern has none.
  static const _mark = 48;

  /// The next record is a [record] of so many [bytes], with the number [id].
  /// The rest of it can follow, see [addBytes] and the others.
  void add(SvgRecord record, int bytes, [int? id]) {
    if (record.index < _last.index && record.index < SvgRecord.pattern.index) {
      throw isUnknownSvg;
    }
    _last = record;
    final count = _counts[record.index]++;
    if (id != null && count >= VectorGraphicsCodec.kMaxId) {
      throw const SvgFormatException(
        'The SVG has too many shapes, colors or texts. $convertIt',
      );
    }
    if (id != null && id != count) throw isUnknownSvg;
    if (record == SvgRecord.command && count == 0) {
      if (_isKnown &&
          (_position >= _data.lengthInBytes ||
              _data.getUint8(_position) != _mark)) {
        throw isUnknownSvg;
      }
      _position++;
    }
    _position += bytes;
  }

  /// So many [bytes] are next in the record.
  void addBytes(int bytes) => _position += bytes;

  /// A list of [length] numbers of so many [bytes] is next in the record. It
  /// starts at a multiple of them.
  void addList(int length, {int bytes = 4}) =>
      _position = ((_position / bytes).ceil() + length) * bytes;

  /// A [transform] with its length, or only the length 0, is next in the
  /// record.
  void addTransform(Float64List? transform) {
    addBytes(1);
    if (transform != null) addList(transform.length, bytes: 8);
  }

  /// [text], or null, is next in the record, with its length.
  void addText(String? text) =>
      _position += 2 + (text == null ? 0 : utf8.encode(text).length);

  /// The next segment of the path that is read has so many [numbers]. All of
  /// its bytes are counted by [endPath].
  void addSegment(int numbers) {
    _segments++;
    _numbers += numbers;
  }

  /// All segments of the path were read: first are their kinds, with a byte
  /// for each, then their numbers.
  void endPath() {
    addBytes(_segments + 4);
    addList(_numbers);
    _segments = _numbers = 0;
  }

  /// A blur is next, of the paint before it, which has the number [id].
  void addBlur(int id) {
    if (_last != SvgRecord.paint || id != _counts[_last.index] - 1) {
      throw isUnknownSvg;
    }
    addBytes(11);
  }

  /// A record uses the [record] with the number [id], if not null.
  void use(SvgRecord record, int? id) {
    if (id != null && id >= _counts[record.index]) throw isUnknownSvg;
  }

  /// The codec has read all of it.
  void end() {
    if (_counts[SvgRecord.size.index] != 1 ||
        _isKnown && _position != _data.lengthInBytes) {
      throw isUnknownSvg;
    }
  }
}
