import 'dart:convert';
import 'dart:math';

import 'package:net_image/testing.dart';

/// Makes SVG files that draw random things: one kind of shape with one kind
/// of paint, in some groups. [content] repeats it.
class RandomDrawing {
  /// The drawing is always the same for the same [seed].
  RandomDrawing(int seed) : _random = Random(seed) {
    final (w, h) = _of(const [
      (100.0, 100.0),
      (100.0, 100.0),
      (1000.0, 1000.0),
      (1.0, 1.0),
      (10000.0, 1.0),
      (1.0, 10000.0),
      (1e6, 1e6),
      (.01, .01),
      (300.0, 20.0),
    ]);
    width = w;
    height = h;
    _repeated = _shape();
    final around = _groups(_random.nextInt(3));
    final inside = _groups(_random.nextInt(3));
    _each = (i) => inside.$1 + _repeated(i) + inside.$2;
    _before = around.$1;
    _after = around.$2;
  }

  final Random _random;
  late final double width;
  late final double height;
  final _defs = StringBuffer();
  var _ids = 0;
  late final String Function(int i) _repeated;
  late final String Function(int i) _each;
  late final String _before;
  late final String _after;

  T _of<T>(List<T> list) => list[_random.nextInt(list.length)];
  bool _in(int times) => _random.nextInt(times) == 0;

  /// The SVG file with [count] of them.
  String file(int count) =>
      '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 $width $height">'
      '<defs>$_defs</defs>$_before'
      '${[for (var i = 0; i < count; i++) _each(i)].join()}$_after</svg>';

  static const _parts = [1e-4, .01, .1, .5, 1.0, 1.0, 3.0, 1e3, 1e6];

  /// One that is a little different for each.
  double _move(int i, double size) => (i * 7919 % 997) / 997 * size;

  String _id() => 'i${_ids++}';

  String Function(int i) _shape({bool isPlain = false}) {
    final side = _of(_parts);
    final tall = _in(3) ? _of(_parts) : side;
    final w = width * side;
    final h = height * tall;
    final count = _of(const [3, 10, 100, 1000, 5000]);
    final paint = isPlain ? '' : _paint();
    final random = _random.nextInt(1 << 30);
    String path(int i, String d) => '<path$paint d="$d"/>';
    double x(int i) => w >= width ? -_move(i, w - width) : _move(i, width - w);
    double y(int i) =>
        h >= height ? -_move(i, h - height) : _move(i * 31, height - h);
    switch (_random.nextInt(isPlain ? 5 : 8)) {
      case 0:
        return (i) => path(i, 'M${x(i)} ${y(i)}h${w}v${h}h-${w}z');
      case 1:
        return (i) => path(i, 'M${x(i)} ${y(i)}l$w ${h}l-${w / 2} -${h / 3}z');
      case 2:
        // Lines from one point to another.
        return (i) {
          final r = Random(random + i);
          return path(
            i,
            [
              for (var j = 0; j < count; j++)
                '${j == 0 ? 'M' : 'L'}${x(i) + r.nextDouble() * w} '
                    '${y(i) + r.nextDouble() * h}',
            ].join(),
          );
        };
      case 3:
        return (i) {
          final r = Random(random + i);
          String p() =>
              '${x(i) + r.nextDouble() * w} ${y(i) + r.nextDouble() * h}';
          return path(
            i,
            'M${p()}${[for (var j = 0; j < count; j++) 'C${p()} ${p()} ${p()}'].join()}',
          );
        };
      case 4:
        // Small parts all over it.
        return (i) {
          final r = Random(random + i);
          return path(
            i,
            [
              for (var j = 0; j < count; j++)
                'M${x(i) + r.nextDouble() * w} ${y(i) + r.nextDouble() * h}'
                    'h${width / 500}v${height / 500}z',
            ].join(),
          );
        };
      case 5:
        return (i) =>
            '<ellipse$paint cx="${x(i)}" cy="${y(i)}" rx="$w" ry="$h"/>';
      case 6:
        final text = _of(const ['a', 'W', '\u0301', '漢', 'ﷺ', 'a ', '.']);
        final letters = text * _of(const [1, 10, 100, 1000]);
        final more = _in(3)
            ? ' text-decoration="underline" text-decoration-style="'
                  '${_of(const ['solid', 'dotted', 'dashed', 'wavy'])}"'
            : '';
        return (i) =>
            '<text$paint$more font-size="$h" x="${x(i)}" y="${y(i) + h}">'
            '$letters</text>';
      default:
        final png = base64.encode(
          FakeNetImage.solidPng(_of(const [1, 100, 700]), _of(const [1, 100])),
        );
        final id = _id();
        _defs.write(
          '<image id="$id" width="$w" height="$h" '
          'href="data:image/png;base64,$png"/>',
        );
        return (i) =>
            '<g$paint transform="translate(${x(i)} ${y(i)})">'
            '<use href="#$id"/></g>';
    }
  }

  String _paint() {
    final result = StringBuffer();
    void add(String name, Object value) => result.write(' $name="$value"');
    final style = StringBuffer();
    switch (_random.nextInt(6)) {
      case 0:
        add('fill', 'none');
      case 1:
        add('fill', 'url(#${_gradient()})');
      case 2:
        final id = _id();
        final content = _shape(isPlain: true);
        final scale = _of(const [1.0, 1.0, .1, 50.0]);
        _defs.write(
          '<pattern id="$id" width="${_of(const [1, 9, 100, 1000])}" '
          'height="${_of(const [1, 9, 100, 1000])}" '
          'patternUnits="userSpaceOnUse" patternTransform="scale($scale)">'
          '${[
            for (var i = 0; i < _of(const [1, 5, 50]); i++) content(i),
          ].join()}'
          '</pattern>',
        );
        add('fill', 'url(#$id)');
      case 3:
        add('fill', '#48f');
      default:
        add('fill', '#4488ff88');
    }
    if (_in(2)) {
      add('stroke', _in(4) ? 'url(#${_gradient()})' : '#ff440088');
      final side = min(width, height);
      add(
        'stroke-width',
        side * _of(const [1e-6, .001, .01, .1, 1.0, 100.0, 1e5]),
      );
      if (_in(2)) add('stroke-linejoin', _of(const ['round', 'bevel']));
      if (_in(2)) add('stroke-linecap', _of(const ['round', 'square']));
      if (_in(3)) add('stroke-miterlimit', _of(const [1, 100, 1e6]));
      if (_in(8)) add('stroke-dasharray', side * _of(const [.01, .1, 1.0]));
    }
    if (_in(6)) add('opacity', .5);
    if (_in(6)) add('fill-rule', 'evenodd');
    if (_in(6)) add('filter', 'url(#${_blur()})');
    if (_in(6)) style.write('mix-blend-mode:${_of(_blends)}');
    if (_in(6)) add('transform', _of(_transforms));
    if (style.isNotEmpty) add('style', style);
    return result.toString();
  }

  String _gradient() {
    final id = _id();
    final name = _of(const ['linearGradient', 'radialGradient']);
    final stops = _of(const [2, 2, 10, 100, 1000, 3000]);
    final more = [
      if (_in(3)) ' spreadMethod="${_of(const ['reflect', 'repeat'])}"',
      if (_in(4)) ' gradientTransform="${_of(_transforms)}"',
      if (_in(3) && name == 'radialGradient') ' fx=".3" fy=".2" r=".1"',
    ].join();
    final random = Random(stops);
    _defs.write('<$name id="$id"$more>');
    for (var i = 0; i < stops; i++) {
      _defs.write(
        '<stop offset="${i / stops}" stop-color="#'
        '${random.nextInt(1 << 24).toRadixString(16).padLeft(6, '0')}" '
        'stop-opacity=".5"/>',
      );
    }
    _defs.write('</$name>');
    return id;
  }

  String _blur() {
    final id = _id();
    final side = min(width, height);
    final sigma = side * _of(const [1e-6, .001, .01, .1, 1.0, 100.0]);
    _defs.write(
      '<filter id="$id"><feGaussianBlur stdDeviation="$sigma"/></filter>',
    );
    return id;
  }

  /// The start and the end of [count] groups in each other.
  (String, String) _groups(int count) {
    var start = '';
    var end = '';
    for (var i = 0; i < count; i++) {
      final id = _id();
      final String attribute;
      switch (_random.nextInt(6)) {
        case 0:
          attribute = 'opacity=".5"';
        case 1:
          final shape = _shape(isPlain: true)(i);
          _defs.write('<clipPath id="$id">$shape</clipPath>');
          attribute = 'clip-path="url(#$id)"';
        case 2:
          final shape = _shape()(i);
          _defs.write('<mask id="$id">$shape</mask>');
          attribute = 'mask="url(#$id)"';
        case 3:
          attribute = 'style="mix-blend-mode:${_of(_blends)}"';
        case 4:
          attribute = 'filter="url(#${_blur()})"';
        default:
          attribute = 'transform="${_of(_transforms)}"';
      }
      // Some groups are left out when one shape is all that is in them.
      final more = _in(2) ? '<path d="M0 0h${width}v${height}z"/>' : '';
      start = '$start<g $attribute>$more';
      end = '</g>$end';
    }
    return (start, end);
  }

  static const _blends = [
    'hue',
    'multiply',
    'screen',
    'overlay',
    'color-dodge',
    'luminosity',
    'difference',
  ];
  static const _transforms = [
    'scale(.001)',
    'scale(1000)',
    'rotate(45)',
    'skewX(80)',
    'matrix(1 .5 .5 1 0 0)',
    'scale(1 1000)',
  ];
}
