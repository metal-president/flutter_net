import 'dart:math' as math;
import 'dart:ui' show Size;

import 'svg_exception.dart';

/// The largest number that is counted. It is far from where the squares and
/// sums here lose their value, and 100 times larger than the largest one in
/// tens of thousands of SVG files.
const _most = 1e9;

/// Gives [number] back. Throws an [SvgFormatException] when it is infinite,
/// not a number, or so large that nothing can be said about what is drawn.
double finite(double number) {
  if (number.abs() <= _most) return number;
  throw const SvgFormatException(
    'The SVG has a number that is too large, or not a number',
  );
}

/// The size of an SVG that states [width] × [height]. It is counted, laid out
/// and cut off with this one.
class SvgSize {
  /// A side that is not larger than 0, or not finite, such as one in percent,
  /// gets the length that browsers use, as in `net_image`.
  ///
  /// Throws an [SvgFormatException] when one side is too large, or too long
  /// for the other one: the renderers have numbers of 32 bits.
  SvgSize(double width, double height)
    : this._(
        Size(width, height),
        Size(
          width.isFinite && width > 0 ? width : 300,
          height.isFinite && height > 0 ? height : 150,
        ),
      );

  SvgSize._(this._stated, this.units)
    : scale = math.max(1, _shortest / units.shortestSide) {
    if (finite(units.longestSide) / units.shortestSide <= _sides) return;
    throw const SvgFormatException(
      'One side of the SVG is more than $_sides times as long as the other. '
      '$convertIt',
    );
  }

  final Size _stated;

  /// The size in the units of the SVG.
  final Size units;

  /// The shortest side with which an SVG is laid out. Flutter can paint an
  /// image that is enlarged very much in another place, since the renderer has
  /// 32-bit numbers.
  static const _shortest = 0.1;

  /// How many times longer than wide an SVG can be.
  static const _sides = 10000;

  /// How large a unit is in [layout].
  final double scale;

  /// The size in which it is laid out.
  Size get layout => units * scale;

  /// Whether it is laid out as the SVG states.
  bool get isAsStated => _stated == units && scale == 1;

  /// Whether a side is 0. SVG says that nothing is drawn then, while a negative
  /// size is an error that is ignored.
  bool get isEmpty => _stated.width == 0 || _stated.height == 0;
}

/// The size of an SVG as it is counted: about 1,000 × 1,000 pixels.
const _viewSide = 1000;

/// How many times longer than wide the screens of most phones are, at most.
const _screenSides = 2.25;

/// What an SVG, or the image of a pattern, is drawn in.
class SvgView {
  /// The view of an SVG with [width] × [height] units. A part of it can fill
  /// what it is shown in, for example with `BoxFit.cover`: one as wide and as
  /// high as its shorter side, anywhere in it.
  SvgView(double width, double height)
    : this._(
        width,
        height,
        math.min(width, height),
        math.min(width, height),
        _viewSide / math.min(width, height),
        math.sqrt(width * height) / _viewSide,
        _screenSides,
      );

  /// The view of the image of a pattern with [width] × [height] pixels.
  SvgView.image(double width, double height)
    : this._(width, height, width, height, 1, 1, 1);

  SvgView._(
    this.width,
    this.height,
    this._wide,
    this._high,
    this._scale,
    this._pixel,
    this.sides,
  ) : _area = _wide * _high,
      _coverage = math.sqrt(_wide * _wide + _high * _high) / (_wide * _high);

  /// The width, in units.
  final double width;

  /// The height, in units.
  final double height;

  /// The size of the part that fills what it is shown in.
  final double _wide;
  final double _high;
  final double _area;

  /// How large it is, with 1 for the size that an SVG counts with.
  double get size =>
      math.max(1, _area * _scale * _scale / (_viewSide * _viewSide));

  /// How many times longer than wide what it is shown in can be.
  final double sides;

  /// The most of the view that a triangle can fill, for each unit of the
  /// length of one of its sides.
  final double _coverage;

  /// The pixels for each unit: the most of them.
  final double _scale;

  /// The size of a pixel when all of the SVG is shown.
  final double _pixel;

  /// How much of the view the pixels next to a line fill, 2 for each of its
  /// length, when the line goes through all of the view.
  double get _edge => 2 / (_scale * _coverage * _area);

  /// How much of the view a triangle fills at least, also a tiny one: its
  /// pixels are found for squares of 2 x 2.
  double get _least => 8 / (_scale * _scale * _area);

  /// How much of the view the corner of a line can fill, or its end, when it
  /// goes as far as [reach].
  double _corner(double reach) =>
      math.min(1, math.min(reach * _coverage, 2 * reach * reach / _area));

  /// How much of the view [box] fills.
  double part(SvgBox box) => partOf(_widthOf(box), _heightOf(box));

  double _widthOf(SvgBox box) =>
      math.max(0, math.min(box._right, width) - math.max(box._left, 0));

  double _heightOf(SvgBox box) =>
      math.max(0, math.min(box._bottom, height) - math.max(box._top, 0));

  /// How much of the screen of a phone the part of [box] in the view fills when
  /// the SVG fills the screen, for example with `BoxFit.cover`: then less than
  /// the shorter side of the SVG can be as wide or as high as the screen.
  double screenOf(SvgBox box) {
    final wide = _widthOf(box) / _wide;
    final high = _heightOf(box) / _high;
    return math.max(
      math.min(1.0, wide * sides) * math.min(1.0, high),
      math.min(1.0, wide) * math.min(1.0, high * sides),
    );
  }

  /// The size of a layer for [box], with one as large as the view as 1. It is
  /// cut off [margin] units around the view.
  double layerOf(SvgBox box, double margin) => math.max(
    screenOf(box),
    math.max(0.0, math.min(box._right - box._left, _wide + 2 * margin)) *
        math.max(0.0, math.min(box._bottom - box._top, _high + 2 * margin)) /
        _area,
  );

  /// How large [box] is, with the view as 1, also where it is outside of it.
  double sizeOf(SvgBox box) =>
      math.max(0, box._right - box._left) *
      math.max(0, box._bottom - box._top) /
      _area;

  /// A box around the view.
  SvgBox get box => SvgBox()
    ..add(0, 0)
    ..add(width, height);

  /// How much of the view [width] × [height] units fill, 1 at most.
  double partOf(double width, double height) =>
      math.min(1, width / _wide) * math.min(1, height / _high);
}

/// A box around what is drawn.
class SvgBox {
  /// An empty box.
  SvgBox();

  /// A box around everything.
  SvgBox.all()
    : _left = double.negativeInfinity,
      _top = double.negativeInfinity,
      _right = double.infinity,
      _bottom = double.infinity;

  /// A box with this [side].
  SvgBox.square(double side)
    : _left = 0,
      _top = 0,
      _right = side,
      _bottom = side;

  double _left = double.infinity;
  double _top = double.infinity;
  double _right = double.negativeInfinity;
  double _bottom = double.negativeInfinity;

  double get _diagonal {
    final width = math.max(0.0, _right - _left);
    final height = math.max(0.0, _bottom - _top);
    return math.sqrt(width * width + height * height);
  }

  /// Makes it large enough for a point.
  void add(double x, double y) {
    _left = math.min(_left, x);
    _top = math.min(_top, y);
    _right = math.max(_right, x);
    _bottom = math.max(_bottom, y);
  }

  /// Makes it large enough for [other].
  void addBox(SvgBox other) {
    _left = math.min(_left, other._left);
    _top = math.min(_top, other._top);
    _right = math.max(_right, other._right);
    _bottom = math.max(_bottom, other._bottom);
  }

  /// The part of it that is in [other].
  SvgBox cutTo(SvgBox other) => SvgBox()
    .._left = math.max(_left, other._left)
    .._top = math.max(_top, other._top)
    .._right = math.min(_right, other._right)
    .._bottom = math.min(_bottom, other._bottom);

  /// This box with [distance] more on each side.
  SvgBox grownBy(double distance) => SvgBox()
    .._left = _left - distance
    .._top = _top - distance
    .._right = _right + distance
    .._bottom = _bottom + distance;
}

/// How a line is drawn.
class SvgStroke {
  /// A line of [width] units.
  SvgStroke(this.width, {required double miterLimit, required this.isRound})
    : _corners = math.max(math.sqrt2, miterLimit);

  /// How far its corners go, with half its width as 1.
  final double _corners;

  /// How many times more parts a curve has in [view] than when it is filled:
  /// Impeller goes by the units of the line, others by its pixels.
  double _finerFor(SvgView view) =>
      math.sqrt(math.max(1, width.abs() / 2 * math.max(1, view._scale)));

  /// Throws an [SvgFormatException] when the line is more than 10,000 times as
  /// wide as the shorter side of [view].
  void checkIn(SvgView view) {
    if (width.abs() <= 10000 * math.min(view.width, view.height)) return;
    throw const SvgFormatException(
      'The SVG has a line that is too wide for its size. $convertIt',
    );
  }

  /// This line, [scale] times as large.
  SvgStroke scaledBy(double scale) =>
      SvgStroke(width * scale, miterLimit: _corners, isRound: isRound);

  /// The width of the line.
  final double width;

  /// The width that it is drawn with in [view]: a pixel at least.
  double _widthIn(SvgView view) => math.max(width.abs(), view._pixel);

  /// Whether it has round ends or corners.
  final bool isRound;

  /// How far it can go from its path: at the ends of the path, and where the
  /// path has a corner. Flutter takes a thin line for this wide at least.
  double get reach => math.max(width.abs() / 2, .01) * _corners;
}

/// What a path takes to draw.
class SvgPathCost {
  /// The cost of a path in an SVG with [_svg].
  SvgPathCost(this._svg);

  /// The cost of a letter of [size] units with 4 parts and [curves], each of
  /// them an eighth of a circle.
  SvgPathCost.letter(this._svg, double size, {required int curves}) {
    final length = size / math.sqrt(curves);
    box
      ..add(0, 0)
      ..add(size, size);
    _lines = _starts = _contours = 4;
    _curves = curves;
    _bends = curves * math.sqrt(length * .15);
    _turns = curves / 4;
    _joins = curves / 4;
    _span(curves * length, curves);
  }

  final SvgView _svg;

  /// The box around it, without the width of its line.
  final box = SvgBox();

  /// How often it starts, and the parts of it that have a line or a curve.
  var _starts = 0;
  var _contours = 0;
  var _isStarted = false;

  /// The number of its lines and curves.
  var _lines = 0;
  var _curves = 0;

  /// The square roots of how far its curves are bent.
  var _bends = 0.0;

  /// The half circles that its curves turn, at most: a curve turns less than
  /// the lines between its points. And those that its corners turn.
  var _turns = 0.0;
  var _joins = 0.0;

  /// How much the direction of short parts of its curves can be wrong, since
  /// the renderers use 32-bit numbers: for each curve, and for a part of it
  /// when it has more.
  var _noise = 0.0;
  var _noiseOfParts = 0.0;

  /// The length of all of it, and how much of the SVG its lines can fill:
  /// each all of it at most.
  var _length = 0.0;
  var _spans = 0.0;

  /// The same for the ways between its parts.
  var _jumps = 0.0;

  var _x = 0.0;
  var _y = 0.0;
  var _startX = 0.0;
  var _startY = 0.0;

  /// Where the last line went.
  var _dx = 0.0;
  var _dy = 0.0;

  /// Goes on to a point, and gives the half circles that it turns before.
  double _go(double x, double y) {
    box.add(finite(x), finite(y));
    final dx = x - _x;
    final dy = y - _y;
    _x = x;
    _y = y;
    if (dx == 0 && dy == 0) return 0;
    final angle = math.atan2(_dx * dy - _dy * dx, _dx * dx + _dy * dy);
    _dx = dx;
    _dy = dy;
    if (_isStarted) _contours++;
    _isStarted = false;
    return angle.abs() / math.pi;
  }

  void _span(double length, num count) {
    _length += length;
    _spans += math.min(count, length * _svg._coverage);
  }

  /// Starts at another point. Impeller draws a line of no width there, for
  /// which a renderer without a GPU still looks at the pixels.
  void moveTo(double x, double y) {
    if (_starts > 0) {
      _jumps += math.min(1, _distance(_x, _y, x, y) * _svg._coverage);
    }
    _go(x, y);
    _lines++;
    _starts++;
    _isStarted = true;
    _startX = x;
    _startY = y;
    _dx = 0;
    _dy = 0;
  }

  /// Adds a line.
  void lineTo(double x, double y) {
    final length = _distance(_x, _y, x, y);
    _joins += _go(x, y);
    _lines++;
    _span(length, 1);
  }

  /// Adds a line to where it started.
  void close() => lineTo(_startX, _startY);

  /// Adds a curve.
  void cubicTo(
    double x1,
    double y1,
    double x2,
    double y2,
    double x3,
    double y3,
  ) {
    [x1, y1, x2, y2, x3, y3].forEach(finite);
    _curves++;
    final bend = math.sqrt(
      math.max(
        _distance(_x + x2, _y + y2, 2 * x1, 2 * y1),
        _distance(x1 + x3, y1 + y3, 2 * x2, 2 * y2),
      ),
    );
    _bends += bend;
    final length =
        _distance(_x, _y, x1, y1) +
        _distance(x1, y1, x2, y2) +
        _distance(x2, y2, x3, y3);
    _span(length, _parts(1, bend, _svg));
    if (length > 0) {
      final far = [
        _x,
        _y,
        x1,
        y1,
        x2,
        y2,
        x3,
        y3,
      ].fold<double>(0, (most, number) => math.max(most, number.abs()));
      final noise = far / length * 1e-6;
      _noise += noise;
      _noiseOfParts += noise * bend * bend;
    }
    _joins += _go(x1, y1);
    _turns += _go(x2, y2) + _go(x3, y3);
  }

  /// The lines that the renderers divide [curves] into (Wang's formula).
  static double _parts(int curves, double bends, SvgView view) =>
      curves + bends * math.sqrt(3 * view._scale);

  static double _distance(double x1, double y1, double x2, double y2) {
    final x = x2 - x1;
    final y = y2 - y1;
    return math.sqrt(x * x + y * y);
  }

  /// The lines that it is drawn as in [view], with [stroke] or filled: more
  /// and more for larger curves and round ends, wherever they are.
  double lines(SvgView view, SvgStroke? stroke) {
    final parts = _partsWith(view, stroke);
    if (stroke == null) return _lines + parts;
    // Up to this many for half a circle. Impeller finds them for each path.
    final round = 1 + 3.5 * math.sqrt(stroke._widthIn(view) / 2 * view._scale);
    final joins = stroke.isRound ? _joins + 2 * _starts : 0;
    return _lines + parts + round * (1 + _turnsWith(view, stroke) + joins);
  }

  double _partsWith(SvgView view, SvgStroke? stroke) =>
      _parts(_curves, _bends, view) * (stroke?._finerFor(view) ?? 1);

  /// The half circles that a line goes around: more where its parts are so
  /// short that their directions are wrong.
  double _turnsWith(SvgView view, SvgStroke stroke) {
    final finer = stroke._finerFor(view);
    final noise = _noise + _noiseOfParts * 3 * view._scale * finer * finer;
    return _turns + math.min(_partsWith(view, stroke), noise);
  }

  /// How often the box around it, with the width of its line, fills [view].
  double boxes(SvgView view, SvgStroke? stroke) =>
      view.part(box.grownBy(stroke?.reach ?? 0));

  /// How often the pixels at the sides of its triangles fill [view] when it is
  /// filled: all of them can start at one point, far from the others.
  double edgesOf(SvgView view) {
    final far = math.min(1, box._diagonal * view._coverage);
    final count = _lines + _parts(_curves, _bends, view);
    return count * (2 * far * view._edge + view._least);
  }

  /// Whether it can be convex, and goes around once then: Impeller finds the
  /// color of each pixel of its triangles. It fills other paths first, and
  /// finds the colors in the box around them.
  bool get canBeConvex => _contours < 2 && _turns + _joins < 2.5;

  /// How many of its lines go through all of [view], or how many together, at
  /// most.
  double spans(SvgView view, SvgStroke? stroke) =>
      math.min(_lines + _partsWith(view, stroke), _length * view._coverage);

  /// How often its triangles can fill [view]: one for each line, which has the
  /// line as one side, or some around the line with [stroke]. None goes out of
  /// the box, and each has the pixels along the line at least.
  double triangles(SvgView view, SvgStroke? stroke) {
    final count = _lines + _partsWith(view, stroke);
    final spans = this.spans(view, stroke);
    final boxes = this.boxes(view, stroke);
    if (stroke == null) {
      final area = _length * box._diagonal / 2 / view._area;
      return edgesOf(view) + math.min(math.min(spans, area), count * boxes);
    }
    final width = stroke._widthIn(view);
    final parts = lines(view, stroke);
    final across = parts * math.min(1, width * view._coverage);
    final sides = math.min(spans, _length * width / view._area);
    final corners =
        _lines * view._corner(width / 2 * stroke._corners) +
        2 * _turnsWith(view, stroke) * view._corner(width / 2);
    return (math.min(spans, _spans) + _jumps + across) * view._edge +
        2 * parts * view._least +
        math.min(2 * (sides + corners), 3 * count * boxes);
  }
}
