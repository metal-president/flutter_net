import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:net_svg/net_svg.dart';
import 'package:net_svg/src/svg_dashes.dart';
import 'package:net_svg/src/svg_limits.dart';
import 'package:vector_graphics_compiler/vector_graphics_compiler.dart';

const theme = SvgTheme();

String svg(String content) => '<svg width="24" height="12">$content</svg>';

/// A line with [dashes], drawn with [attributes].
String line(String dashes, [String attributes = '', String d = 'M0 0H9000']) =>
    '<path stroke="red" stroke-dasharray="$dashes" $attributes d="$d"/>';

void main() {
  void check(String content) {
    if (checkSvgLimits(svg(content), theme).dashed case final dashed?) {
      checkDashes(dashed, theme);
    }
  }

  void passes(String name, String content) => test(name, () => check(content));
  void fails(String name, String content) => test(name, () {
    expect(
      () => check(content),
      throwsA(
        isA<SvgFormatException>().having(
          (e) => e.message,
          'message',
          contains('too many dashes'),
        ),
      ),
    );
  });

  passes('no dashes', '<path stroke="red" d="M0 0H9e9"/>');
  passes('none', line('none', '', 'M0 0H9e9'));
  passes('all of length 0', line('0 0', '', 'M0 0H9e9'));
  passes('a dash longer than the line', line('10000'));
  passes('450,000 dashes', line('.02'));
  fails('1,800,000 dashes', line('.005'));
  for (final length in ['1e-9', '1e-30', '1e-45', '1e-300']) {
    fails('dashes of $length', line(length, '', 'M0 0h9'));
    fails('dashes of $length on a curve', line(length, '', 'M0 0c0 9 9 0 9 9'));
  }
  // A size that is not a number among others.
  fails('dashes of 5 NaN 3', line('5 NaN 3', '', 'M0 0h9'));
  fails('dashes of many lines', line('.02') * 3);
  fails('short and long dashes', line('.001 .003'));
  fails('a dash of length 0', line('0 .005'));
  passes('two different lengths', line('.001 10'));
  passes('many different lengths', line(_mixed(900)) * 1000);
  fails('too many different lengths', line(_mixed(1100)) * 1000);
  passes('different lengths on many lines', line(_mixed(900), '', _steps));
  passes('different lengths on a curve', line(_mixed(9000), '', _curve));
  fails('very many on a curve', line(_mixed(200000), '', _curve));
  passes('a line after a curve', line('4', '', '${_curve}H999999'));
  passes('different lengths on many curves', line(_mixed(4500), '', _curves));
  fails('dashes after others', line('9') + line('.005'));
  fails('dashes of a curve', line('.01', '', _curve));
  passes('circles', '<circle r="400" stroke="red" $_dotted/>' * 40);
  passes('large circles', '<circle r="2000" stroke="red" $_dotted/>' * 9);
  // The work for a curve grows with its dashes and its length.
  passes('a long curve', line('1', '', _curve));
  fails('a very long curve', line('90', '', 'M0 0C0 9e6 9e6 0 9e6 9e6'));
  fails(
    'a dash of length 0 on a line before a curve',
    line('0 .02', '', 'M0 0H9000c0 0 0 0 1 1'),
  );
  fails('dashes of a circle', '<circle r="999" stroke="red" $_fine/>');
  fails('a closed path', line('.005', '', 'M0 0H4000V1z'));
  fails('a shape that is scaled', line('1', 'transform="scale(300)"'));
  passes('a shape that is made small', line('.001', 'transform="scale(.01)"'));
  fails('in a group', '<g $_fine>${'<path stroke="red" d="M0 0H9000"/>'}</g>');
  passes(
    'none in a group with dashes',
    '<g $_fine><path stroke="red" stroke-dasharray="none" d="M0 0H9000"/></g>',
  );
  fails('in a style', '<path style="stroke:red;$_fineStyle" d="M0 0H9000"/>');
  fails(
    'drawn many times',
    '<g id="a">${line('.1')}</g>${'<use href="#a"/>' * 50}',
  );
  fails('a line far from 0', line('1', '', 'M1e15 0h9'));
  fails('a very long line', line('1', '', 'M0 0H1e30'));
  passes(
    'dashes in units of the font',
    line('.001em', '', 'M0 0H9') + line('.001ex', '', 'M0 0H9'),
  );
  passes('a stroke-miterlimit', line('4', 'stroke-miterlimit=".001"'));

  /// The path in [svg], or null when it cannot be parsed.
  Path? pathOf(String svg) {
    try {
      return parseWithoutOptimizers(svg).paths.single;
    } on FormatException {
      return null;
    }
  }

  /// Expects that `flutter_svg` makes no more of the [dashes] on the path [d]
  /// than counted.
  void expectCounted(String d, String dashes) {
    final text = svg(line(dashes, 'fill="none"', d));
    final dashed = checkSvgLimits(text, theme).dashed;
    // Null when all of them have the length 0.
    if (dashed == null) return;
    final counted = countDashes(
      parseWithoutOptimizers(dashed.counted).paths.single,
      dashed.dashes.single,
    );
    final drawn = pathOf(dashed.drawn);
    // As `flutter_svg` draws it.
    expect(drawn, pathOf(text), reason: text);
    expect(
      drawn?.commands.length ?? 0,
      lessThanOrEqualTo(counted.dashes + 1),
      reason: text,
    );
  }

  // `D` is the place of the dashes.
  for (final (name, content) in const [
    ('a unit', '<circle D r="9em"/><rect D width="9pt" height="9ex"/>'),
    ('two units', '<circle D r="9empt"/><line D x2="9rempx" y2="9exem"/>'),
    ('percent', '<ellipse D rx="50%" ry="9em%"/><line D x1="5%" x2="% 90"/>'),
    ('an exponent', '<circle D r="9e2"/><rect D width="1.5e+1px" height="1"/>'),
    (
      'a style',
      '<circle D style="r:9em"/><rect r="1" D style="width:9%;height:1"/>',
    ),
    ('a value twice', '<circle D r="1" style="r:2;r:9pt"/>'),
    ('a style element', '<style>circle{r:900}</style><circle D r="9"/>'),
    ('a group', '<g D r="9em" width="9"><circle/><rect height="9"/></g>'),
    (
      'a group that is scaled',
      '<g transform="scale(9)"><circle D r="9ex"/></g>',
    ),
    (
      'a use element',
      '<circle id="a" D r="9em"/><use href="#a" x="9%" y="9pt" r="5"/>'
          '<g transform="scale(2 .5)"><use href="#a" transform="skewX(9)"/></g>',
    ),
    (
      'a dash of a use element',
      '<circle id="a" r="9em"/><use D href="#a"/><g D><use href="#a"/></g>',
    ),
  ]) {
    test('the parser reads the length of the lines: $name', () {
      String withDashes(String attribute) =>
          svg('<g stroke="red">${content.replaceAll('D', attribute)}</g>');
      final text = withDashes('stroke-dasharray=".5em .1"');
      final dashed = checkSvgLimits(text, theme).dashed!;
      Iterable<Path> paths(String svg) => parseWithoutOptimizers(svg).paths;
      expect(paths(dashed.counted), paths(withDashes('')));
      expect(paths(dashed.drawn), paths(text));
      expect(paths(dashed.drawn), isNot(paths(dashed.counted)));
    });
  }

  // The parser goes on after them: there are few dashes, or none.
  for (final dashes in [
    'NaN',
    'NaN 0',
    '0 NaN',
    '1e999',
    '5 1e999',
    '1e-9 1e999',
    '1e300 1e-300',
  ]) {
    test('dashes of $dashes', () {
      for (final d in ['M0 0h9v9z', 'M0 0c0 9 9 0 9 9z']) {
        final text = svg(line(dashes, '', d));
        check(line(dashes, '', d));
        final drawn = checkSvgLimits(text, theme).dashed?.drawn ?? text;
        for (final path in parseWithoutOptimizers(drawn).paths) {
          expect(path.commands.length, lessThan(9));
        }
      }
    });
  }

  test('dashes are never more than counted', () {
    // A curve that starts slowly.
    expectCounted('M0 0c0 0 0 0 .01 0', '.00001');
    for (var seed = 0; seed < 400; seed++) {
      final random = Random(seed);
      String number([double size = 100]) =>
          (random.nextDouble() * size).toStringAsFixed(2);
      String point() => '${number()} ${number()}';
      final d = StringBuffer('M${point()}');
      for (var i = random.nextInt(4); i >= 0; i--) {
        d.write(switch (random.nextInt(6)) {
          0 => 'L${point()}',
          1 => 'M${point()}',
          2 => 'z',
          3 => 'Q${point()} ${point()}',
          4 => 'c0 0 0 0 ${point()}',
          _ => 'C${point()} ${point()} ${point()}',
        });
      }
      // Of all sizes, and up to 300 of them.
      final count = 1 + random.nextInt(random.nextBool() ? 3 : 300);
      final dashes = [
        for (var i = 0; i < count; i++)
          random.nextInt(5) == 0
              ? '0'
              : number(20 * pow(10, random.nextInt(5) - 2).toDouble()) +
                    [
                      if (random.nextInt(4) == 0)
                        for (var i = random.nextInt(3); i >= 0; i--)
                          _units[random.nextInt(_units.length)],
                    ].join(),
      ];
      expectCounted('$d', dashes.join(' '));
    }
  });
}

const _units = ['px', 'pt', 'em', 'rem', 'ex'];

const _dotted = 'stroke-dasharray="4"';
const _fine = 'stroke-dasharray=".005"';
const _fineStyle = 'stroke-dasharray:.005';

/// [count] short dashes and one that is longer than any line.
String _mixed(int count) => '${'.01 ' * count}99999';

const _curve = 'M0 0C0 9000 9000 0 9000 9000';
final _steps = 'M0 0${'h1' * 2000}';
final _curves = 'M0 0${'c0 9 9 0 9 9' * 2000}';
