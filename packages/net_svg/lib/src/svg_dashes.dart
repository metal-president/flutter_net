import 'dart:math' as math;

import 'package:vector_graphics_compiler/vector_graphics_compiler.dart';

import 'svg_exception.dart';

/// The most dashes that an SVG may have.
const _maxDashes = 1000000;

/// The most work for the dashes of curves, which grows with their number and
/// with the length of the curves.
const _maxParts = 50000000;

/// An SVG with dashes in two copies. `counted` has none, but the number of
/// its value in `dashes`, from 1 on, as the `stroke-miterlimit` of each
/// element that has one. 0 ends the dashes of the group around the element.
/// `drawn` has the lengths that were counted, as numbers without a unit.
typedef DashedSvg = ({String counted, String drawn, List<Dashes> dashes});

/// A value of `stroke-dasharray`: lengths that repeat along a line.
class Dashes {
  /// The dashes with these [lengths], of which one is more than 0.
  Dashes(List<double> lengths)
    : count = lengths.length,
      sum = lengths.fold(0, (sum, length) => sum + length),
      hasZero = lengths.contains(0);

  /// The number of lengths.
  final int count;

  /// The length of all of them.
  final double sum;

  /// Whether one of the lengths is 0.
  final bool hasZero;
}

/// Throws an [SvgFormatException] when an SVG would have too many dashes.
///
/// The number comes from the lines as they are drawn (after every
/// `transform`), because the length of a dash is not transformed.
void checkDashes(DashedSvg svg, SvgTheme theme) {
  final (:dashes, :parts) = countAllDashes(svg, theme);
  // Also when a number is not a number.
  if (!(dashes <= _maxDashes && parts <= _maxParts)) {
    throw const SvgFormatException('The SVG has too many dashes. $convertIt');
  }
}

/// The sums of [countDashes] for all lines in [svg].
({double dashes, double parts}) countAllDashes(DashedSvg svg, SvgTheme theme) {
  final drawing = parseWithoutOptimizers(svg.counted, theme: theme);
  var dashes = 0.0;
  var parts = 0.0;
  for (final command in drawing.commands) {
    if (command.type != DrawCommandType.path) continue;
    final paint = drawing.paints[command.paintId!];
    final number = paint.stroke?.miterLimit?.toInt() ?? 0;
    if (number > 0) {
      final count = countDashes(
        drawing.paths[command.objectId!],
        svg.dashes[number - 1],
      );
      dashes += count.dashes;
      parts += count.parts;
    }
  }
  return (dashes: dashes, parts: parts);
}

/// The number of [dashes] and gaps along [path], and the parts of its curves
/// that are measured for them, or more.
({double dashes, double parts}) countDashes(Path path, Dashes dashes) {
  final Dashes(count: lengths, :sum, :hasZero) = dashes;
  var start = Point.zero;
  var from = Point.zero;
  // The lines before a curve. With a dash of length 0, the curve can start
  // before them.
  var skipped = 0.0;
  var farthest = 0.0;

  // A part of the path that is [length] long has no more dashes than this,
  // wherever in the list it starts and however different the lengths are:
  // all of them for each time that their sum fits, and one time more.
  double most(double length) => lengths * (length / sum + 1);

  var commands = 0;
  var total = 0.0;
  // Counted for each curve, and the most of one curve.
  var parts = 0.0;
  var mostParts = 0.0;

  double lengthTo(Point to) {
    farthest = math.max(farthest, math.max(to.x.abs(), to.y.abs()));
    final length = Point.distance(from, to);
    from = to;
    return length;
  }

  void line(Point to) {
    final length = lengthTo(to);
    commands++;
    total += length;
    if (hasZero) skipped += length;
  }

  for (final command in path.commands) {
    switch (command) {
      case MoveToCommand(:final x, :final y):
        lengthTo(start = Point(x, y));
        commands++;
        skipped = 0;
      case LineToCommand(:final x, :final y):
        line(Point(x, y));
      case CubicToCommand():
        // The line through the control points is longer than the curve.
        final length =
            skipped +
            lengthTo(command.controlPoint1) +
            lengthTo(command.controlPoint2) +
            lengthTo(command.endPoint);
        commands++;
        // A dash is a part of the parameter of the curve, not of its length,
        // which makes up to 11 / 6 as many of them.
        total += 2 * length;
        // The work for a curve grows with its dashes and its length.
        final measured = 1 + 2 * math.sqrt(length / 1.5);
        parts += measured * (most(2 * length) + 1);
        mostParts = math.max(mostParts, measured);
        skipped = 0;
      case CloseCommand():
        line(start);
        skipped = 0;
    }
  }
  // Dashes this short, compared with the positions, count as too many.
  if (sum / lengths < farthest * _precision) {
    return (dashes: double.infinity, parts: 0);
  }
  final count = commands + most(total);
  return (dashes: count, parts: math.min(parts, mostParts * count));
}

/// The part of a position that a dash is at least. A double can tell
/// positions apart that differ by about 1e-16 of their size.
const _precision = 1e-12;
