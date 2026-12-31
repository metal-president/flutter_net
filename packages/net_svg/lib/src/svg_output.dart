import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show BlendMode, StrokeCap, StrokeJoin, TextDecorationStyle;

import 'package:flutter/foundation.dart' show kIsWeb, visibleForTesting;
import 'package:vector_graphics_codec/vector_graphics_codec.dart';
import 'package:vector_graphics_compiler/vector_graphics_compiler.dart'
    show SvgTheme;

import 'compile_svg.dart';
import 'svg_cost.dart';
import 'svg_exception.dart';
import 'svg_images.dart';
import 'svg_layout.dart';
import 'svg_limits.dart';
import 'svg_sample.dart';

/// The most layers in each other. Each takes the memory of the image as it
/// is shown.
const _maxDepth = 16;

/// The most layers in all, with one as large as the SVG counted as 1. Impeller
/// keeps the memory of all of them for a frame: up to 30 MB for each when the
/// SVG fills the screen of a phone.
const _maxLayers = 16;

/// The most layers of any size. The renderer sets up memory and commands for
/// each, however small it is.
const _maxSmallLayers = 400;

/// How much of the two limits for layers an SVG can use together: all of one
/// and a quarter of the other.
const _maxLayerShares = 1.25;

/// The most work for a frame that shows the SVG in about 1,000 × 1,000 pixels.
/// One unit is about one line of a path.
const _maxFrameWork = 2000000;

const _drawWork = 20;
const _layerWork = 1000;

/// The work for a part of a stroke that goes through all of the SVG: a GPU
/// looks for it in each part of the screen.
const _spanWork = 200;

/// The work for a letter. It can be in another font or direction than the one
/// before it: then the renderer draws it on its own, like a shape.
const _characterWork = 40;

/// The work for a color of a gradient each time that it is drawn. Impeller
/// copies all of them for each, with up to six points for one color, and keeps
/// that for four frames.
const _colorWork = 10;

/// The work for the waves, or the dots or dashes, under a character.
const _wavesWork = 60;
const _dotsWork = 20;

/// Impeller draws letters of more than 250 pixels as paths. This is their size
/// in an SVG that fills the screen of a phone.
const _largeLetter = .02;

/// The work to fill all of the SVG once.
const _fillWork = 1000;

/// How many times longer than wide the image of a pattern can be: the largest
/// side of an image that every device has.
const _patternSides = 2048;

/// How often one color of a gradient fills what is drawn with it, and how
/// often a blur fills the image of what it is for.
const _colorFills = 2.0;
const _blurFills = 4.0;

/// A compiled SVG, its [size], and what it takes to draw it: the [work] for a
/// frame, whatever the size is in which it is shown, the pixels of its
/// patterns, and the files of its [images].
typedef SvgOutput = ({
  Uint8List bytes,
  SvgSize size,
  double work,
  double patternPixels,
  List<Uint8List> images,
});

/// Counts [compiled], an SVG in the format of `vector_graphics`. Throws an
/// [SvgFormatException] when drawing it would take too much time or memory.
///
/// Reads [compiled] with the codec that draws it, all of it: what the codec
/// reads is counted, whatever the SVG was. Runs in the isolate that compiled
/// the SVG or, on the web, on the page: the worker is compiled before the
/// app, and can have another codec.
///
/// Of an SVG that [isTrusted], what a frame takes is not counted. All else is
/// checked.
SvgOutput countOutput(Uint8List compiled, {bool isTrusted = false}) {
  try {
    return _count(compiled, isTrusted: isTrusted);
  } on OutOfMemoryError {
    rethrow;
  } on Object catch (error, stackTrace) {
    if (error is SvgFormatException && !identical(error, isUnknownSvg)) {
      rethrow;
    }
    Error.throwWithStackTrace(
      _isFormatKnown() ? isUnknownSvg : isUnknownFormat,
      stackTrace,
    );
  }
}

/// Whether the codec and the compiler of the app write and read what is
/// expected here, for an SVG with all that the compiler writes.
bool _isFormatKnown() {
  try {
    _count(
      debugSample ??
          // The compiler is not on the page, but in the worker.
          (kIsWeb
              ? base64.decode(compiledSample)
              : compileSvg(utf8.encode(sampleSvg), const SvgTheme())),
    );
    return true;
  } on Object {
    return false;
  }
}

/// Used in place of [compiledSample] when it is not null.
@visibleForTesting
Uint8List? debugSample;

SvgOutput _count(Uint8List compiled, {bool isTrusted = false}) {
  const codec = VectorGraphicsCodec();
  final data = ByteData.sublistView(compiled);
  final counter = _Counter(SvgLayout(data), isTrusted: isTrusted);
  final response = codec.decode(data, counter);
  // It stops once after the images.
  if (!response.complete) codec.decode(data, counter, response: response);
  counter._end();
  return (
    bytes: compiled,
    size: counter._size,
    work: counter._work,
    patternPixels: counter._patternPixels,
    images: counter._images,
  );
}

/// What [output] needs. Throws an [SvgFormatException] when its images are
/// too large.
Future<SvgNeeds> needsOf(SvgOutput output) async {
  final pixels =
      output.patternPixels.ceil() + await pixelsOf(output.images, maxPixels);
  if (pixels > maxPixels) throw tooManyPixels;
  // The commands need about 1.5 times their size here.
  return (
    memory: pixels * 4 + output.bytes.length * 2,
    work: output.work.ceil(),
  );
}

/// Counts what the codec reads. Throws once it is too much.
///
/// Every command and every number of the codec is here. It is counted, or it
/// makes no difference for the time and the memory of a frame: a color, or
/// where an image is. A command that is not known is refused, and what is not
/// as the compiler writes it (see [SvgLayout]).
class _Counter implements VectorGraphicsCodecListener {
  _Counter(this._layout, {required this._isTrusted});

  final SvgLayout _layout;
  final bool _isTrusted;

  /// The work that does not depend on the size in which the SVG is shown, and
  /// that for its pixels. All SVG images on a screen share its pixels, so only
  /// the first part is counted for all of them together.
  var _work = 0.0;
  var _pixelWork = 0.0;

  /// The size of all layers, with one as large as the SVG counted as 1.
  var _layers = 0.0;
  final _layersOf = List.filled(_Layer.values.length, 0.0);

  /// The number of the layers, however small they are. Letters have none of
  /// their own.
  var _smallLayers = 0;

  var _patternPixels = 0.0;
  final _images = <Uint8List>[];

  var _size = SvgSize(1000, 1000);
  late var _svg = SvgView(_size.units.width, _size.units.height);
  final _paths = <int, SvgPathCost>{};
  late SvgPathCost _path;
  final _strokes = <int, SvgStroke>{};
  final _blurs = <int, double>{};
  final _blends = <int>{};
  final _masks = <int>{};

  /// The number of colors of each gradient, and of those of each paint.
  final _gradients = <int, int>{};
  final _colors = <int, int>{};

  final _texts = <int, _Text>{};
  final _textScales = <int, double>{};
  var _textScale = 1.0;

  /// The parts of the texts that are not drawn yet and have a blur or a blend
  /// mode, each in an image of its own.
  var _lateParts = 0;

  /// The image of the pattern that is being drawn, or null. The next
  /// [onRestoreLayer] ends it.
  SvgView? _pattern;

  /// The open layers and clips, and all of the SVG.
  late final _groups = [_Group(_svg.box)];
  var _depth = 0;

  /// The work of the open clips, and how often they fill the SVG.
  var _clipWork = 0.0;
  var _clipFills = 0.0;

  void _add(num work, [num fills = 0]) {
    if (_isTrusted) return;
    _work += work;
    _pixelWork += fills * _fillWork * (_pattern?.size ?? 1);
    // Would also be past the limit if it were not a number.
    if (_work + _pixelWork <= _maxFrameWork) return;
    throw const SvgFormatException(
      'The SVG takes too long to draw. $convertOrTrustIt',
    );
  }

  /// Adds [count] layers that have [size] together.
  void _addLayer(_Layer kind, double size, [int count = 1]) {
    if (_isTrusted) return;
    _smallLayers += count;
    if (_smallLayers > _maxSmallLayers) {
      throw const SvgFormatException(
        'The SVG has more than $_maxSmallLayers layers, however small they '
        'are: one for a group with an opacity and for a blend mode, two for a '
        'mask, three for a blur. $convertOrTrustIt',
      );
    }
    final layer = size * (_pattern?.size ?? 1);
    _layers += layer;
    _layersOf[kind.index] += layer;
    if (_layers > _maxLayers) {
      final most = _layersOf.reduce(math.max);
      throw SvgFormatException(
        'The SVG has more than $_maxLayers layers as large as the SVG, the '
        'largest part for ${_Layer.values[_layersOf.indexOf(most)].name}. '
        '$convertOrTrustIt',
      );
    }
    final shares = _layers / _maxLayers + _smallLayers / _maxSmallLayers;
    if (shares <= _maxLayerShares) return;
    throw SvgFormatException(
      'The SVG has too many layers together: $_smallLayers, and some of them '
      'are large. $convertOrTrustIt',
    );
  }

  /// The renderer goes on in another image, and [fills] more. It draws the open
  /// clips again there. All of that [times] times.
  void _changeImage([double fills = 0, int times = 1]) =>
      _add((_layerWork / 2 + _clipWork) * times, (_clipFills + fills) * times);

  /// Something in [box] is drawn with the paint [paintId] or a pattern. It has
  /// [size], with the SVG as 1, is in an image of its own already or not, and
  /// is drawn in so many [parts].
  void _draw(
    SvgBox box,
    int? paintId, {
    double? size,
    bool isLayer = false,
    bool hasPattern = false,
    int parts = 1,
  }) {
    final view = _pattern ?? _svg;
    final all = size ?? view.sizeOf(box);
    var drawn = box;
    if (_blurs[paintId] case final sigma?) {
      drawn = box.grownBy(3 * sigma);
      // It is drawn to an image, with Impeller also what is far outside of the
      // SVG and of the open clips, and blurred from there to another and back.
      final layers = isLayer ? 2 : 3;
      final seen = math.max(all, view.screenOf(box));
      _addLayer(.blurs, layers * seen, layers * parts);
      // Skia blurs a layer that is as large as the SVG.
      final blurred = isLayer ? math.max(1, all) : all;
      _changeImage(_blurFills * (blurred + view.part(drawn)), parts);
    }
    if (_blends.contains(paintId)) {
      // It is mixed with a copy of what is below it, also outside of the open
      // clips. What has a pattern is drawn to an image before, all of it, and
      // as large as on the screen that the SVG fills.
      final margin = _pattern == null ? _groups.last.margin : 0.0;
      final copied = drawn.cutTo(view.box.grownBy(margin));
      _addLayer(
        .blendModes,
        view.layerOf(copied, margin) + (hasPattern ? all * view.sides : 0),
        hasPattern ? 2 * parts : parts,
      );
      _changeImage(view.part(drawn) + (hasPattern ? all : 0), parts);
    }
    if (_pattern == null) _groups.last.box.addBox(drawn);
  }

  void _openLayer(int? paintId) {
    if (++_depth > _maxDepth && !_isTrusted) {
      throw const SvgFormatException(
        'The SVG has more than $_maxDepth layers in each other. '
        '$convertOrTrustIt',
      );
    }
    // With Skia it is as large as the SVG.
    _changeImage(1);
    // What is near the open clips is in it too when it is blurred.
    final margin = 3.0 * (_blurs[paintId] ?? 0.0);
    final last = _groups.last;
    _groups.add(
      _Group(
        last.bounds.grownBy(margin),
        margin: last.margin + margin,
        paintId: paintId,
      ),
    );
  }

  void _close() {
    final group = _groups.removeLast();
    final box = group.box.cutTo(group.bounds);
    if (group.clip case (:final work, :final fills)?) {
      _clipWork -= work;
      _clipFills -= fills;
      _groups.last.box.addBox(box);
    } else {
      _depth--;
      final size = _svg.layerOf(box, group.margin);
      _addLayer(group.kind, size);
      _changeImage();
      _draw(box, group.paintId, size: size, isLayer: true);
    }
  }

  /// Closes what is still open.
  void _end() {
    _layout.end();
    while (_groups.length > 1) {
      _close();
    }
  }

  @override
  void onSize(double width, double height) {
    _layout.add(.size, 9);
    _size = SvgSize(width, height);
    _svg = SvgView(_size.units.width, _size.units.height);
  }

  @override
  void onLinearGradient(
    double fromX,
    double fromY,
    double toX,
    double toY,
    Int32List colors,
    Float32List? offsets,
    int tileMode,
    int id,
  ) {
    _layout
      ..add(.gradient, 21, id)
      ..addList(colors.length)
      ..addBytes(2)
      ..addList(offsets?.length ?? 0)
      ..addBytes(1);
    _addGradient(id, colors);
  }

  @override
  void onRadialGradient(
    double centerX,
    double centerY,
    double radius,
    double? focalX,
    double? focalY,
    Int32List colors,
    Float32List? offsets,
    Float64List? transform,
    int tileMode,
    int id,
  ) {
    _layout
      ..add(.gradient, focalX == null ? 18 : 26, id)
      ..addList(colors.length)
      ..addBytes(2)
      ..addList(offsets?.length ?? 0)
      ..addTransform(transform)
      ..addBytes(1);
    _addGradient(id, colors);
  }

  void _addGradient(int id, Int32List colors) {
    // Nothing says what to draw with it.
    if (colors.isEmpty) {
      throw const SvgFormatException(
        'The SVG has a gradient whose colors are not found. $convertIt',
      );
    }
    _gradients[id] = colors.length;
  }

  @override
  void onPaintObject({
    required int color,
    required int? strokeCap,
    required int? strokeJoin,
    required int blendMode,
    required double? strokeMiterLimit,
    required double? strokeWidth,
    required int paintStyle,
    required int id,
    required int? shaderId,
  }) {
    _layout
      ..use(.gradient, shaderId)
      ..add(.paint, paintStyle == 1 ? 20 : 10, id);
    if (shaderId != null) _colors[id] = _gradients[shaderId]!;
    if (blendMode >= BlendMode.screen.index) {
      _blends.add(id);
    } else if (blendMode != BlendMode.srcOver.index) {
      _masks.add(id);
    }
    if (paintStyle == 1) {
      _strokes[id] = SvgStroke(
        finite(strokeWidth ?? 1),
        miterLimit: (strokeJoin ?? 0) == StrokeJoin.miter.index
            ? finite(strokeMiterLimit ?? 4)
            : 1,
        isRound:
            strokeCap == StrokeCap.round.index ||
            strokeJoin == StrokeJoin.round.index,
      );
    }
  }

  @override
  void onPaintBlur(int paintId, double sigmaX, double sigmaY) {
    _layout.addBlur(paintId);
    _blurs[paintId] = math.max(0, math.max(finite(sigmaX), finite(sigmaY)));
  }

  @override
  void onPathStart(int id, int fillType) {
    _layout.add(.path, 8, id);
    _paths[id] = _path = SvgPathCost(_svg);
  }

  @override
  void onPathMoveTo(double x, double y) {
    _layout.addSegment(2);
    _path.moveTo(x, y);
  }

  @override
  void onPathLineTo(double x, double y) {
    _layout.addSegment(2);
    _path.lineTo(x, y);
  }

  @override
  void onPathCubicTo(
    double x1,
    double y1,
    double x2,
    double y2,
    double x3,
    double y3,
  ) {
    _layout.addSegment(6);
    _path.cubicTo(x1, y1, x2, y2, x3, y3);
  }

  @override
  void onPathClose() {
    _layout.addSegment(0);
    _path.close();
  }

  @override
  void onPathFinished() => _layout.endPath();

  @override
  void onDrawPath(int pathId, int? paintId, int? patternId) {
    _layout
      ..use(.path, pathId)
      ..use(.paint, paintId)
      ..use(.pattern, patternId)
      ..add(.command, 7);
    final path = _paths[pathId]!;
    final view = _pattern ?? _svg;
    final stroke = _strokes[paintId]?..checkIn(view);
    final box = path.box.grownBy(stroke?.reach ?? 0);
    final fills = path.boxes(view, stroke);
    final triangles = path.triangles(view, stroke);
    final shaded = switch (stroke) {
      null when path.canBeConvex => fills + path.edgesOf(view),
      null => fills,
      // The parts of a line are drawn over each other.
      _ => triangles,
    };
    _add(
      _drawWork +
          path.lines(view, stroke) +
          (stroke == null ? 0 : _spanWork * path.spans(view, stroke)) +
          _colorWork * (_colors[paintId] ?? 0),
      triangles + fills + shaded * _shades(paintId, patternId),
    );
    _draw(box, paintId, hasPattern: patternId != null);
  }

  /// The work to find the color of a pixel. A gradient goes through all of its
  /// colors for each.
  double _shades(int? paintId, int? patternId) =>
      patternId == null ? (_colors[paintId] ?? 0) * _colorFills : 1;

  @override
  void onTextConfig(
    String text,
    String? fontFamily,
    double xAnchorMultiplier,
    int fontWeight,
    double fontSize,
    int decoration,
    int decorationStyle,
    int decorationColor,
    int id,
  ) {
    _layout
      ..add(.text, 18, id)
      ..addText(fontFamily)
      ..addText(text);
    var dense = 0;
    var others = 0;
    // The renderer draws the characters next to each other that have the same
    // font and direction together. The ends of the text can have another one.
    var parts = 3;
    var last = -1;
    for (final unit in text.codeUnits) {
      final kind = _kindOf(unit, hasFont: fontFamily != null);
      if (kind != last) parts++;
      last = kind;
      if (_isOther(unit)) {
        others++;
      } else if (unit >= 0x3000) {
        dense++;
      }
    }
    _texts[id] = (
      characters: text.length,
      dense: dense,
      others: others,
      parts: math.max(1, math.min(parts, text.length)),
      line: switch (TextDecorationStyle.values[decorationStyle]) {
        _ when decoration == 0 => 0,
        .solid || .double => 0,
        .dotted || .dashed => _dotsWork,
        .wavy => _wavesWork,
      },
      fonts: ','.allMatches(fontFamily ?? '').length + 1,
      names: fontFamily?.length ?? 0,
      size: finite(fontSize),
    );
  }

  /// A number that is the same for characters that have the same font and
  /// direction when they are next to each other.
  ///
  /// A font that the SVG names can lack digits, signs or capitals. The font of
  /// the device has all of ASCII, but there digits and brackets can have
  /// another direction than a word. Browsers load Japanese fonts in pieces.
  static int _kindOf(int unit, {required bool hasFont}) => switch (unit) {
    >= 0x61 && <= 0x7a => 0,
    >= 0x30 && <= 0x39 when !hasFont => 1,
    0x28 || 0x29 || 0x5b || 0x5d || 0x7b || 0x7d => unit,
    >= 0x20 && < 0x7f when !hasFont => 0,
    >= 0x41 && <= 0x5a => 2,
    // Hiragana and Katakana.
    >= 0x3041 && <= 0x3093 when !kIsWeb => 3,
    >= 0x30a1 && <= 0x30f6 || 0x30fc when !kIsWeb => 4,
    _ => unit,
  };

  /// Whether a character can be many times wider than high, or have colors:
  /// all but most of Latin, Greek, Cyrillic, Chinese, Japanese and Korean.
  static bool _isOther(int unit) => switch (unit) {
    0xa9 || 0xae || 0x3030 || 0x303d || 0x3297 || 0x3299 => true,
    < 0x600 || >= 0x3000 && < 0xa000 || >= 0xac00 && < 0xd800 => false,
    _ => true,
  };

  @override
  void onTextPosition(
    int textPositionId,
    double? x,
    double? y,
    double? dx,
    double? dy,
    bool reset,
    Float64List? transform,
  ) {
    _layout
      ..add(.textPosition, 20, textPositionId)
      ..addTransform(transform);
    [?x, ?y, ?dx, ?dy, ...?transform].forEach(finite);
    if (transform == null) return;
    // The first two columns of a 4 × 4 matrix.
    _textScales[textPositionId] = [
      for (final i in const [0, 1, 4, 5]) transform[i].abs(),
    ].reduce(math.max);
  }

  @override
  void onUpdateTextPosition(int textPositionId) {
    _layout
      ..use(.textPosition, textPositionId)
      ..add(.command, 3);
    _textScale = _textScales[textPositionId] ?? 1;
    // The text before is drawn now, in the layers and clips that are open here.
    _groups.last.box.addBox(SvgBox.all());
    _add(_clipWork * _lateParts, _clipFills * _lateParts);
    _lateParts = 0;
  }

  @override
  void onDrawText(int textId, int? fillId, int? strokeId, int? patternId) {
    _layout
      ..use(.text, textId)
      ..use(.paint, fillId)
      ..use(.paint, strokeId)
      ..use(.pattern, patternId)
      ..add(.command, 9);
    final (:characters, :dense, :others, :parts, :line, :fonts, :names, :size) =
        _texts[textId]!;
    // It is laid out and drawn once for each.
    for (final id in [?fillId, ?strokeId]) {
      final stroke = _strokes[id]?..scaledBy(_textScale).checkIn(_svg);
      final side = size.abs() * _textScale;
      final wide = side + 2 * (stroke?.reach ?? 0) * _textScale;
      final letter = _svg.sizeOf(SvgBox.square(wide));
      final area = letter * (2 * (characters - others) + 20 * others);
      final box = math.min(1.0, area);
      final shades = _shades(id, patternId);
      var lines = 0.0;
      var fills = math.min(characters.toDouble(), area);
      // Drawn as paths by Impeller. Wide letters count as some.
      if (shades > 0 || letter > _largeLetter || (stroke?.width ?? 0) > 4) {
        final scaled = stroke?.scaledBy(_textScale);
        fills = box;
        for (final (count, curves) in [
          (characters - dense - others, 36),
          (dense + 4 * others, 256),
        ]) {
          final path = SvgPathCost.letter(_svg, side, curves: curves);
          lines += count * path.lines(_svg, scaled);
          fills += count * path.triangles(_svg, scaled);
        }
      }
      _add(
        _drawWork +
            _characterWork * characters +
            line * (characters + 9 * others) +
            // Many marks on one letter.
            characters * characters / 250 +
            names +
            // Each font is tried for each letter that those before it lack.
            fonts * characters +
            lines +
            _colorWork * (_colors[id] ?? 0),
        fills + (stroke == null ? box : fills) * shades,
      );
      // Impeller keeps an image of each letter that is not a path.
      _addLayer(
        .letters,
        math.min(letter, .0625) * (characters - others) / 2 +
            letter * others * 3,
        0,
      );
      _draw(
        SvgBox.all(),
        id,
        size: math.max(1, area),
        hasPattern: patternId != null,
        parts: parts,
      );
      if (_blurs.containsKey(id) || _blends.contains(id)) _lateParts += parts;
    }
  }

  @override
  void onImage(
    int imageId,
    int format,
    Uint8List data, {
    VectorGraphicsErrorListener? onError,
  }) {
    _layout.add(.image, 8 + data.length, imageId);
    _images.add(data);
  }

  @override
  void onDrawImage(
    int imageId,
    double x,
    double y,
    double width,
    double height,
    Float64List? transform,
  ) {
    _layout
      ..use(.image, imageId)
      ..add(.command, 19)
      ..addTransform(transform);
    [x, y, width, height, ...?transform].forEach(finite);
    // Counted for the SVG, not for the pattern.
    final pattern = _pattern;
    _pattern = null;
    _add(_drawWork, 1);
    _draw(SvgBox.all(), null);
    _pattern = pattern;
  }

  @override
  void onSaveLayer(int paintId) {
    _layout
      ..use(.paint, paintId)
      ..add(.command, 3);
    _masks.contains(paintId) ? _openMask(paintId) : _openLayer(paintId);
  }

  @override
  void onMask() {
    _layout.add(.command, 1);
    _openMask(null);
  }

  void _openMask(int? paintId) {
    // It clears what is around it, so it is as large as the SVG, like the
    // layer that it is for.
    _groups.last
      ..kind = .masks
      ..box.addBox(SvgBox.all());
    _openLayer(paintId);
    _groups.last
      ..kind = .masks
      ..box.addBox(SvgBox.all());
  }

  @override
  void onClipPath(int pathId) {
    _layout
      ..use(.path, pathId)
      ..add(.command, 3);
    final path = _paths[pathId]!;
    final work = _drawWork + path.lines(_svg, null);
    // All of the SVG is marked as in the clip or not.
    final fills = path.triangles(_svg, null) + path.boxes(_svg, null) + 1;
    _add(work, fills);
    _clipWork += work;
    _clipFills += fills;
    final last = _groups.last;
    _groups.add(
      _Group(
        last.bounds.cutTo(path.box),
        margin: last.margin,
        clip: (work: work, fills: fills),
      ),
    );
  }

  @override
  void onPatternStart(
    int patternId,
    double x,
    double y,
    double width,
    double height,
    Float64List transform,
  ) {
    _layout
      ..add(.pattern, 19, patternId)
      ..addTransform(transform);
    [x, y, width, height, ...transform].forEach(finite);
    // The sides of its image.
    final wide = width.round();
    final high = height.round();
    final short = math.min(wide, high);
    final long = math.max(wide, high);
    // Without a pixel it cannot be made. A size can be less than 0.
    if (short <= 0) {
      throw const SvgFormatException(
        'The SVG has a pattern that is less than half a pixel wide or high. '
        '$convertIt',
      );
    }
    // An image with a longer side than the device allows is made smaller, and
    // must have a pixel left on its other side.
    if (short * (_patternSides / long) < 1) {
      throw const SvgFormatException(
        'The SVG has a pattern that is too long and narrow. $convertIt',
      );
    }
    final pixels = width * height;
    _patternPixels += pixels;
    if (_patternPixels > maxPixels) throw tooManyPixels;
    _add(_layerWork);
    // Its image has one pixel for each unit.
    _pattern = SvgView.image(math.max(1, width), math.max(1, height));
  }

  @override
  void onRestoreLayer() {
    _layout.add(.command, 1);
    if (_pattern != null) {
      _pattern = null;
    } else if (_groups.length > 1) {
      _close();
    }
  }

  // The compiler makes none without its tessellator.
  @override
  void onDrawVertices(
    Float32List vertices,
    Uint16List? indices,
    int? paintId,
  ) => throw isUnknownSvg;

  @override
  void noSuchMethod(Invocation invocation) => throw isUnknownSvg;
}

/// A text: how many characters it has, with those that have many curves and
/// the [others] that can be wide, and the work for the [line] under each.
typedef _Text = ({
  int characters,
  int dense,
  int others,
  int parts,
  int line,
  int fonts,
  int names,
  double size,
});

/// An open layer, which is drawn with the paint [paintId], or an open [clip].
class _Group {
  _Group(this.bounds, {this.margin = 0, this.paintId, this.clip});

  final int? paintId;
  final ({double work, double fills})? clip;

  /// The box of the open clips. Nothing is drawn around it.
  final SvgBox bounds;

  /// How far around the SVG it is still drawn: the open layers are blurred.
  final double margin;

  /// The box around what is in it.
  final box = SvgBox();

  var kind = _Layer.groups;
}

/// What a layer is for.
enum _Layer {
  groups('groups with an opacity or a blend mode'),
  masks('masks'),
  blurs('blurs'),
  blendModes('blend modes'),
  letters('large letters');

  const _Layer(this.name);

  final String name;
}
