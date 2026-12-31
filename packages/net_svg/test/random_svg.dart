import 'dart:math';

/// Makes SVG files of random parts: elements of one kind, with two random
/// attributes on them, around them or on what refers to them. They are drawn
/// as they are, from `defs`, or through references in references.
class RandomSvg {
  /// The file is always the same for the same [seed].
  RandomSvg(int seed) : _random = Random(seed);

  final Random _random;

  T _of<T>(List<T> list) => list[_random.nextInt(list.length)];

  /// The next file.
  String next() {
    var onElement = '', around = '', onReference = '';
    final names = <String>{};
    while (names.length < 2) {
      final (kind, kindNames) = _of(_attributes);
      final name = _of(kindNames);
      if (!names.add(name)) continue;
      // Mostly a value that the attribute can have.
      final values = _values[_random.nextInt(4) > 0 ? kind : _of(_Kind.values)];
      String value(List<int> lengths) {
        final value = _of(values!)(_of(lengths));
        if (kind != _Kind.number && kind != _Kind.list) return value;
        // Often with a unit, sometimes with more than one.
        return value +
            [for (var i = _random.nextInt(4); i > 1; i--) _of(_units)].join();
      }

      switch (_random.nextInt(4)) {
        case 0:
          onElement += ' $name="${value(const [6, 60, 600])}"';
        case 1:
          onReference += ' $name="${value(const [6, 60, 600])}"';
        default:
          around += ' $name="${value(const [6, 20000, 70000])}"';
      }
    }
    final element = _of(_elements);
    String elements(int count) =>
        [for (var i = 1; i <= count; i++) element(i, onElement)].join();

    final String body;
    switch (_random.nextInt(4)) {
      case 0:
        body = '<g$around>${elements(_of(const [30, 3000]))}</g>';
      case 1:
        final container = _of(_containers);
        body =
            '<defs>${container.define('a', around, elements(_of(const [30, 3000])))}'
            '</defs>${container.refer('a', onReference, 1)}';
      case 2:
        final container = _of(_containers);
        final references = [
          for (var i = 0; i < _of(const [30, 900]); i++)
            container.refer('a', onReference, i),
        ].join();
        body =
            '<defs>${container.define('a', around, elements(_of(const [1, 20])))}'
            '</defs>$references';
      default:
        final levels = 2 + _random.nextInt(5);
        final count = _of(const [2, 5, 12]);
        final nested = StringBuffer();
        var content = elements(3);
        var container = _of(_containers);
        for (var level = 0; level < levels; level++) {
          nested.write(
            container.define('a$level', level == 0 ? around : '', content),
          );
          content = [
            for (var i = 0; i < count; i++)
              container.refer('a$level', onReference, i),
          ].join();
          if (_random.nextInt(3) == 0) container = _of(_containers);
        }
        body = '<defs>$nested</defs>$content';
    }
    return '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 99 99">'
        '<defs><path id="path" d="M0 0h9v9"/><text id="text">abc</text></defs>'
        '<g stroke="blue">$body</g></svg>';
  }
}

/// An element that others refer to by its id, and how they do.
class _Container {
  const _Container(this._tag, this.refer);

  final String _tag;
  final String Function(String id, String attributes, int i) refer;

  String define(String id, String attributes, String content) =>
      '<$_tag id="$id"$attributes>$content</${_tag.split(' ').first}>';
}

final _containers = [
  _Container('g', _use),
  _Container('g', _use),
  _Container('symbol', _use),
  _Container('text', _use),
  _Container('pattern width="9" height="9"', _fill),
  _Container('linearGradient', _fill),
  _Container('radialGradient', _fill),
  _Container('clipPath', (id, a, i) => _shape('$a clip-path="url(#$id)"', i)),
  _Container('mask', (id, a, i) => _shape('$a mask="url(#$id)"', i)),
  _Container('filter', (id, a, i) => _shape('$a filter="url(#$id)"', i)),
];

String _use(String id, String attributes, int i) =>
    '<use$attributes href="#$id" x="$i"/>';

String _fill(String id, String attributes, int i) =>
    _shape('$attributes fill="url(#$id)"', i);

String _shape(String attributes, int i) =>
    '<rect$attributes width="${i + 1}" height="9"/>';

/// An element with attributes. The number makes each one another. Its own
/// attributes come first: the last value of an attribute counts.
final _elements = <String Function(int i, String attributes)>[
  (i, a) => '<path d="M0 0h$i"$a/>',
  (i, a) => '<path d="M0 0h9999v$i"$a/>',
  (i, a) => '<rect width="$i" height="1"$a/>',
  (i, a) => '<circle r="$i"$a/>',
  (i, a) => '<ellipse rx="$i" ry="2"$a/>',
  (i, a) => '<line x2="$i"$a/>',
  (i, a) => '<polygon points="0 0 1 $i 2 2"$a/>',
  (i, a) => '<text$a>$i</text>',
  (i, a) => '<text>$i<tspan$a>$i</tspan></text>',
  (i, a) => '<g$a><path d="M0 0h$i"/></g>',
  (i, a) => '<use href="#path" x="$i"$a/>',
  (i, a) => '<use href="#text" x="$i"$a/>',
  (i, a) =>
      '<image width="1" height="$i" '
      'href="data:image/png;base64,iVBORw0KGgo="$a/>',
  (i, a) =>
      '<linearGradient id="q$i"><stop offset="0"$a/></linearGradient>'
      '<rect width="1" height="1" fill="url(#q$i)"/>',
  (i, a) => '<stop offset="${i / 9999}"$a/>',
  (i, a) => '<feOffset dx="$i" result="r$i"$a/>',
  (i, a) => '<feMerge$a><feMergeNode in="r$i"/><feMergeNode/></feMerge>',
];

const _units = ['px', 'pt', 'em', 'rem', 'ex', '%'];

enum _Kind { number, color, name, reference, list, transform, path, style }

const _attributes = [
  (
    _Kind.number,
    [
      'x', 'y', 'dx', 'dy', 'width', 'height', 'rx', 'ry', 'r', 'cx', 'cy', //
      'x1', 'x2', 'y1', 'y2', 'fx', 'fy', 'offset', 'font-size', 'opacity',
      'fill-opacity', 'stroke-opacity', 'stop-opacity', 'stroke-width',
      'stroke-miterlimit', 'stroke-dashoffset', 'letter-spacing',
      'stdDeviation',
    ],
  ),
  (
    _Kind.color,
    ['fill', 'stroke', 'color', 'stop-color', 'text-decoration-color'],
  ),
  (
    _Kind.name,
    [
      'id', 'class', 'font', 'font-family', 'font-weight', 'fill-rule', //
      'clip-rule', 'mask-type', 'mix-blend-mode', 'display', 'visibility',
      'stroke-linecap', 'stroke-linejoin', 'text-anchor', 'text-decoration',
      'text-decoration-style', 'patternUnits', 'gradientUnits', 'in',
      'spreadMethod', 'result', 'preserveAspectRatio', 'data-x', 'xml:space',
    ],
  ),
  // More often than the others.
  (_Kind.name, ['font-family', 'clip-rule']),
  (_Kind.list, ['stroke-dasharray']),
  (_Kind.reference, ['href', 'clip-path', 'mask', 'filter', 'fill']),
  (_Kind.list, ['stroke-dasharray', 'points', 'viewBox', 'values']),
  (
    _Kind.transform,
    ['transform', 'patternTransform', 'gradientTransform'], //
  ),
  (_Kind.path, ['d']),
  (_Kind.style, ['style']),
];

/// Values of about the length.
final _values = <_Kind, List<String Function(int length)>>{
  _Kind.number: [
    (_) => '1',
    (_) => '.01',
    (_) => '50%',
    (l) => '1' * l,
    (l) => '.${'1' * l}',
    (l) => '${'0' * l}1',
    (l) => '1e${'0' * l}1',
    (l) => '1${'em' * (l ~/ 2)}',
    (l) => '1${' ' * l}1',
  ],
  _Kind.color: [
    (_) => 'red',
    (_) => '#123456',
    (l) => 'rgb(${'1' * l})',
    (l) => 'rgb(1,2,3${' ' * l})',
    (l) => 'hsl(${'1,' * (l ~/ 2)})',
  ],
  _Kind.name: [
    (_) => 'none',
    (_) => 'evenodd',
    (_) => 'multiply',
    (_) => 'bold',
    (l) => 'a' * l,
    (l) => 'ab, ' * (l ~/ 4),
    (l) => '&#97;' * (l ~/ 5),
  ],
  _Kind.reference: [
    (_) => 'url(#a)',
    (_) => 'url(#a0)',
    (_) => 'url(#a1)',
    (_) => '#text',
    (l) => 'url(#${'a' * l})',
  ],
  _Kind.list: [
    (_) => '1 2 3 4',
    (_) => '.0001',
    (_) => '.9',
    (l) => '1 ' * (l ~/ 2),
    (l) => '.01 9 ' * (l ~/ 6),
    (l) => '${'.0001 ' * (l ~/ 6)}9999',
    (l) => '1${',' * l}1',
  ],
  _Kind.transform: [
    (_) => 'scale(2)',
    (l) => 'scale(1)' * (l ~/ 6),
    (l) => 'rotate(3 1 1) ' * (l ~/ 6),
    (l) => 'scale(1${' ' * l})',
  ],
  _Kind.path: [
    (l) => 'M0 0${'h1' * (l ~/ 2)}',
    (l) => 'M0 0${'c1 1 2 2 3 3' * (l ~/ 6)}',
  ],
  _Kind.style: [
    (_) => 'fill:url(#a);stroke:red',
    (_) => 'width:9empt;height:3e1ex;r:5rem%;x2:50%;stroke-dasharray:.1em',
    (_) => 'stroke-dasharray:1pt .2;rx:9ex;ry:4em;y2:7pt;x:-.9e2px',
    (l) => 'fill:red;' * (l ~/ 6),
    (l) => 'font-family:${'a' * l}',
    (l) => 'a:b${';' * l}',
    (l) => 'a${':' * l}',
  ],
};
