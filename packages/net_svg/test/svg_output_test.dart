import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Size;

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:net_image/testing.dart';
import 'package:net_svg/net_svg.dart';
import 'package:net_svg/src/compile_svg.dart';
import 'package:net_svg/src/svg_cost.dart';
import 'package:net_svg/src/svg_limits.dart';
import 'package:net_svg/src/svg_output.dart';
import 'package:vector_graphics_codec/vector_graphics_codec.dart';
import 'package:vector_graphics_compiler/vector_graphics_compiler.dart'
    show SvgTheme;

import 'image_files.dart';

/// Fills the view.
const rect = '<path d="M0 0h100v100H0z"/>';

void main() {
  SvgOutput count(
    String content, [
    String size = 'viewBox="0 0 100 100"',
    bool isTrusted = false,
  ]) => countOutput(
    compileSvg(
      utf8.encode(
        '<svg xmlns="http://www.w3.org/2000/svg" $size>$content</svg>',
      ),
      const SvgTheme(),
    ),
    isTrusted: isTrusted,
  );
  Future<void> check(String content, String size) async =>
      needsOf(count(content, size));

  const box = 'viewBox="0 0 100 100"';
  void passes(String name, String content, {String size = box}) =>
      test(name, () => check(content, size));
  Matcher failsWith(String message) => throwsA(
    isA<SvgFormatException>().having(
      (e) => e.message,
      'message',
      contains(message),
    ),
  );
  void fails(
    String name,
    String content,
    String message, {
    String size = box,
  }) => test(name, () => expectLater(check(content, size), failsWith(message)));

  const long = 'too long to draw';

  /// [content] passes [most] times, and not [more] times.
  void limits(
    String name,
    String content,
    int most,
    int more, {
    String before = '',
    String message = long,
    String size = box,
  }) {
    passes('$name: $most', before + content * most, size: size);
    fails('$name: $more', before + content * more, message, size: size);
  }

  test('an SVG is laid out as it states, or not', () {
    for (final (width, height, isAsStated) in [
      (100.0, 50.0, true),
      (.1, .1, true),
      (1e9, 1e6, true),
      // It is laid out larger than it is.
      (.05, .05, false),
      (.05, 9.0, false),
      (double.infinity, 50.0, false),
      (double.nan, 50.0, false),
      (100.0, -1.0, false),
      (0.0, 50.0, false),
    ]) {
      final size = SvgSize(width, height);
      expect(size.isAsStated, isAsStated, reason: '$width × $height');
      expect(size.layout.shortestSide, greaterThanOrEqualTo(.1));
      expect(size.layout, isAsStated ? Size(width, height) : isNot(Size.zero));
    }
  });

  group('the size of patterns', () {
    String pattern(
      num size, {
      num? height,
      String id = 'p',
      int shapes = 1,
      String? content,
    }) =>
        '<pattern id="$id" width="$size" height="${height ?? size}" '
        'patternUnits="userSpaceOnUse">${content ?? rect * shapes}</pattern>'
        '<rect width="9" height="9" fill="url(#$id)"/>';
    const tooLarge = 'images and patterns in the SVG are too large';
    passes('the most', pattern(2048, height: maxPixels ~/ 2048));
    final (width, height) = kIsWeb ? (347, 18131) : (257, 65281);
    assert(width * height == maxPixels + 1);
    fails('one pixel more', pattern(width, height: height), tooLarge);
    fails(
      'more in two of them',
      pattern(2048, height: maxPixels ~/ 4096) +
          pattern(2048, height: maxPixels ~/ 4096 + 1, id: 'q'),
      tooLarge,
    );
    // Devices have images with sides of 2048 at least. A longer one is made
    // smaller, and one that has no pixel left on a side cannot be drawn.
    const tooNarrow = 'pattern that is too long and narrow';
    void sides(String name, num short, num long, {required bool isDrawn}) {
      for (final (width, height) in [(short, long), (long, short)]) {
        final test = '$name: $width × $height';
        if (isDrawn) {
          passes(test, pattern(width, height: height));
        } else {
          fails(test, pattern(width, height: height), tooNarrow);
        }
      }
    }

    const withoutPixel = 'pattern that is less than half a pixel wide or high';
    for (final (side, isDrawn) in [
      (0, false),
      (.3, false),
      (.49, false),
      (.5, true),
      (.9, true),
      (1, true),
      (-.3, false),
      (-1, false),
      (-9, false),
    ]) {
      for (final (width, height) in [(side, 1), (1, side), (side, side)]) {
        final name = 'a side of less than a pixel: $width × $height';
        final content = pattern(width, height: height);
        // The compiler reads "0.5" as half of the `viewBox`.
        const size = 'viewBox="0 0 1 1"';
        if (isDrawn) {
          passes(name, content, size: size);
        } else {
          fails(name, content, withoutPixel, size: size);
        }
      }
    }
    // It is the size in the SVG that counts, not the number in the file.
    for (final (width, height, isDrawn) in [
      ('0.3', '9', true),
      ('9', '0.3', true),
      // 0.9 × 9 and 9 × 0.54 pixels.
      ('0.009', '9', true),
      ('9', '0.009', true),
      // 0.4 × 9 and 9 × 0.48 pixels.
      ('0.004', '9', false),
      ('9', '0.008', false),
    ]) {
      final name = 'a part of the viewBox: $width × $height';
      final content =
          '<pattern id="p" width="$width" height="$height" '
          'patternUnits="userSpaceOnUse">$rect</pattern>'
          '<rect width="9" height="9" fill="url(#p)"/>';
      const size = 'viewBox="0 0 100 60"';
      if (isDrawn) {
        passes(name, content, size: size);
      } else {
        fails(name, content, withoutPixel, size: size);
      }
    }

    // Not longer than images can be on many devices.
    for (final (short, long, isDrawn) in [
      (1, 2048, true),
      (1, 2049, false),
      (2, 4096, true),
      (2, 4097, false),
      (3, 6144, true),
      (3, 6145, false),
      // The sides are rounded first.
      (1, 2048.4, true),
      (1, 2048.6, false),
      (1.4, 2048, true),
      (1.4, 2049, false),
      (1.6, 4096, true),
      (1.6, 4097, false),
    ]) {
      sides('only the ratio is large', short, long, isDrawn: isDrawn);
    }
    // Longer than images can be on all devices.
    for (final (short, long, isDrawn) in [
      (100, 20000, true),
      (10, 20480, true),
      (10, 20481, false),
      (20, 40960, true),
      (20, 40961, false),
      // 49 * (2048 / 100352) is less than 1.
      (49, 100351, true),
      (49, 100352, false),
    ]) {
      sides('a side is long', short, long, isDrawn: isDrawn);
    }
    // What is drawn in one counts with the size of its image.
    passes('300 shapes that fill it', pattern(50, shapes: 300));
    fails('500 shapes that fill it', pattern(50, shapes: 500), long);
    passes('10000 shapes that are small in it', pattern(2000, shapes: 10000));
    // Not their pixels, which have a lower limit on the web.
    test(
      '1900 images in a large one',
      () => count(pattern(2000, content: _image * 1900)),
    );
    fails(
      '150 shapes after an image in a large one',
      pattern(2000, content: '$_image${'<path d="M0 0h2000v2000H0z"/>' * 150}'),
      long,
    );
    // Each command for a pattern has an image of its own, also when the same
    // pattern is used again.
    test('patterns count as often as they are drawn', () {
      String use(String id) => '<path fill="url(#$id)" d="M0 0h100v100H0z"/>';
      const patterns =
          '<pattern id="p" width="1000" height="1000" '
          'patternUnits="userSpaceOnUse">$rect$rect$rect$rect</pattern>'
          '<pattern id="q" width="9" height="9" '
          'patternUnits="userSpaceOnUse">$_dot</pattern>';
      SvgOutput of(int p, int q) =>
          count('$patterns${use('p') * p}${use('q') * q}');
      final p = of(1, 0);
      final q = of(0, 1);
      expect(p.work, greaterThan(q.work));
      for (final (times, others) in [(1, 1), (2, 1), (2, 30), (3, 9)]) {
        final both = of(times, others);
        expect(both.work, closeTo(p.work * times + q.work * others, .001));
        expect(
          both.patternPixels,
          p.patternPixels * times + q.patternPixels * others,
        );
      }
    });
    // So do the pixels of the shapes in them.
    for (final (times, message) in [(1, null), (2, long)]) {
      final content =
          '<pattern id="p" width="50" height="50" '
          'patternUnits="userSpaceOnUse">${rect * 250}</pattern>'
          '<pattern id="q" width="9" height="9" '
          'patternUnits="userSpaceOnUse">$_dot</pattern>'
          '${'<path fill="url(#p)" d="M0 0h1v1z"/>' * times}'
          '${'<path fill="url(#q)" d="M0 0h1v1z"/>' * 100}';
      final name = '$times of 250 shapes that fill it, and 100 small ones';
      message == null ? passes(name, content) : fails(name, content, message);
    }
    // Also when it is larger than the SVG is counted with.
    void draws(String name, String shape, int most, int more, String message) {
      for (final count in [most, more]) {
        final content =
            '${_blur(.1)}<pattern id="p" width="2000" height="2000" '
            'patternUnits="userSpaceOnUse">${shape * count}</pattern>'
            '<rect width="9" height="9" fill="url(#p)"/>';
        if (count == most) {
          passes('large, with $name: $count', content);
        } else {
          fails('large, with $name: $count', content, message);
        }
      }
    }

    const tooMany = 'more than 16 layers as large as the SVG';
    const all = '<path d="M0 0h2000v2000h-2000z"/>';
    draws('shapes that fill it', all, 110, 150, long);
    draws('blurs', _blurred(all), 1, 2, tooMany);
    draws('blends', _blend(all), 4, 5, tooMany);
    // It is not shown on a screen.
    const half = '<path d="M0 0h1000v2000h-1000z"/>';
    draws('blends of a half', _blend(half), 8, 9, tooMany);

    for (final (width, height) in [(1e5, 1e5), (1e9, 1e9)]) {
      test('$width × $height', () {
        const codec = VectorGraphicsCodec();
        final buffer = VectorGraphicsBuffer();
        codec
          ..writeSize(buffer, 100, 100)
          ..writePattern(buffer, 0, 0, width, height, Float64List(16));
        expect(
          () => countOutput(Uint8List.sublistView(buffer.done())),
          failsWith(tooLarge),
        );
      });
    }
  });

  group('the layers', () {
    String nested(int count) =>
        '${'<g opacity=".5">$rect' * count}${'</g>' * count}';
    passes('in each other: 16', nested(16));
    fails('in each other: 17', nested(17), 'more than 16 layers in each other');
    fails(
      'in each other: 18, with clips and masks between',
      [
        '<clipPath id="c">$rect</clipPath>',
        for (var i = 0; i < 9; i++)
          '<mask id="m$i">$rect</mask><g opacity=".5">$rect'
              '<g clip-path="url(#c)"><g mask="url(#m$i)">$rect',
        '</g></g></g>' * 9,
      ].join(),
      'more than 16 layers in each other',
    );

    const tooMany = 'more than 16 layers as large as the SVG';
    for (final (name, content) in [
      (
        'groups with an opacity or a blend mode',
        '<g opacity=".5">$rect$rect</g>',
      ),
      ('masks', '<mask id="m">$rect</mask><g mask="url(#m)">$rect</g>'),
      ('blurs', _blur(1) + _blurred(rect)),
      ('blend modes', _blend(rect)),
      ('large letters', '<text font-size="50">\u{1f600}</text>'),
    ]) {
      fails(
        'the largest part for $name',
        content * 20,
        '$tooMany, the largest part for $name. Convert it to PNG or WebP',
      );
    }
    void counts(
      String name,
      String content,
      int most, {
      String before = '',
      String size = box,
    }) => limits(
      name,
      content,
      most,
      most + 1,
      before: before,
      message: tooMany,
      size: size,
    );
    String group(String content, [String attribute = 'opacity=".5"']) =>
        '<g $attribute>$content$content</g>';
    counts('after each other', group(rect), 16);
    counts('that fill a tenth', group('<path d="M0 0h10v100H0z"/>'), 71);
    // With `BoxFit.cover`, a part of the SVG fills the screen of a phone.
    counts('that fill half', group('<path d="M0 0h100v50H0z"/>'), 16);
    for (final (size, shape, blurs) in [
      ('400 100', 'M150 0h100v100h-100z', 5),
      ('400 100', 'M300 0h100v100h-100z', 5),
      ('400 100', 'M0 0h400v100h-400z', 1),
      ('100 400', 'M0 150h100v100h-100z', 5),
      ('100 400', 'M0 0h100v400h-100z', 1),
    ]) {
      final path = '<path d="$shape"/>';
      final view = 'viewBox="0 0 $size"';
      counts('$shape in $size', group(path), 16, size: view);
      counts('for a blend, $shape in $size', _blend(path), 16, size: view);
      counts(
        'for a blur, $shape in $size',
        _blurred(path),
        blurs,
        before: _blur(.1),
        size: view,
      );
      // What is next to the screen is in the image that is blurred.
      if (blurs > 1) continue;
      counts(
        'in a wide blur, $shape in $size',
        group(path),
        1,
        before: '${_blur(50)}<g $_blurs>',
        size: view,
      );
    }
    // Shown as 300 × 150.
    for (final size in ['width="100%" height="100%"', 'width="0" height="0"']) {
      final path = '<path d="M0 0h300v150h-300z"/>';
      counts('in an SVG with $size', group(path), 16, size: size);
    }
    counts('with text', group('<text>a</text>'), 15);
    counts('with a wide line', group(_line('M50 0v100', width: 100)), 16);
    counts(
      'with corners that go far',
      group(
        _line('M50 -99l1 -99l1 99', width: 9, more: 'stroke-miterlimit="99"'),
      ),
      16,
    );
    // Flutter takes it for .02 wide.
    counts(
      'with a thin line in a tiny SVG',
      group(_line('M0 0v.001', width: 1e-6)),
      16,
      size: 'viewBox="0 0 .01 .01"',
    );
    counts('for emoji', '<text font-size="50">\u{1f600}</text>', 10);
    counts('for a blend', _blend(rect), 16);
    counts(
      'for a blend in a small clip',
      '<g clip-path="url(#c)">${_blend(rect)}</g>',
      16,
      before: '<clipPath id="c">$_dot</clipPath>',
    );
    // What has a pattern is drawn to an image first, all of it, and as large as
    // on a screen that the SVG fills.
    for (final (width, most) in [(100, 4), (300, 2)]) {
      counts(
        'for a blend with a pattern, $width wide',
        _blend('<path fill="url(#p)" d="M0 0h${width}v100H0z"/>'),
        most,
        before: _pattern,
      );
    }
    // The same on such a screen, with less than half of the SVG.
    const part = '<path d="M27 0h45v100h-45z"/>';
    counts('for a blend of a part', _blend(part), 16);
    counts('for a blur of a part', _blurred(part), 5, before: _blur(.1));
    // What is next to the screen is in the image that is blurred.
    const large = '<path d="M-150 -150h400v400h-400z"/>';
    counts('for a blend that is larger than the SVG', _blend(large), 16);
    counts(
      'for a blend in a wide blur',
      _blend(large),
      3,
      before: '${_blur(10)}<g $_blurs>',
    );
    counts(
      'in a clip in a wide blur',
      group(large),
      3,
      before:
          '<clipPath id="c">$large</clipPath>${_blur(10)}'
          '<g $_blurs><g clip-path="url(#c)">',
    );
    // The two shapes have it too.
    counts('with a blend', group(rect, 'style="mix-blend-mode:hue"'), 4);
    // The numbers of the CHANGELOG.
    const blended = 'style="mix-blend-mode:multiply"';
    const small = '<text x="5" y="20" font-size="5">a</text>';
    counts('with a text', '<g opacity=".5">$small</g>', 15);
    counts('with an image', '<g opacity=".5">$_image</g>', 16);
    counts('with a text and a blend', '<g $blended>$small</g>', 5);
    counts('with an image and a blend', '<g $blended>$_image</g>', 8);
    passes('for 13 texts in a blend', '<g $blended>${small * 13}</g>');
    fails('for 14 texts in a blend', '<g $blended>${small * 14}</g>', tooMany);
    // A line next to them changes none of these, and each shape counts itself.
    final lined = '$_dot${_line('M0 0h9v9z')}';
    const shapes = '$_dot$_dot';
    counts('with a line and a text', '<g opacity=".5">$small$lined</g>', 15);
    counts('with a line and an image', '<g opacity=".5">$_image$lined</g>', 16);
    counts(
      'with a line, a text and a blend',
      '<g $blended>$small$lined</g>',
      5,
    );
    counts(
      'with a line, an image and a blend',
      '<g $blended>$_image$lined</g>',
      7,
    );
    counts(
      'with shapes, an image and a blend',
      '<g $blended>$_image$shapes</g>',
      7,
    );
    final texts = '<g $blended>$lined${small * 13}';
    passes('for a line and 13 texts in a blend', '$texts</g>');
    fails('for a line and 14 texts in a blend', '$texts$small</g>', tooMany);
    // As the README says: the fill and the stroke, what is before, in and after
    // a `tspan`, and other groups in the group.
    for (final (name, content, most) in [
      ('a fill and a stroke', '<text stroke="#000">a</text>', 6),
      ('a tspan', '<text>a<tspan fill="red">b</tspan>c</text>', 4),
      ('a shape', rect, 14),
      ('a shape with a stroke', _line('M50 0v100', width: 100), 14),
      ('a group', '<g>$small</g>', 4),
      ('a use', '<use xlink:href="#t"/>', 4),
    ]) {
      final before =
          '<defs>${small.replaceFirst('<text', '<text id="t"')}</defs>';
      passes(
        'for $most of $name in a blend',
        '$before<g $blended>${content * most}</g>',
      );
      fails(
        'for ${most + 1} of $name in a blend',
        '$before<g $blended>${content * (most + 1)}</g>',
        tooMany,
      );
    }
    counts('for a blur', _blurred(rect), 5, before: _blur(1));
    // Also what is outside of the SVG.
    counts(
      'for a blur of a shape that is larger than the SVG',
      _blurred('<path d="M-50 -50h200v100h-200z"/>'),
      2,
      before: _blur(.1),
    );
    counts('with a blur', '<g $_blurs>$rect$rect</g>', 5, before: _blur(1));
    for (final type in ['luminance', 'alpha']) {
      final mask = '<mask id="m" mask-type="$type">';
      counts(
        'for an $type mask',
        '<g mask="url(#m)">$rect</g>',
        8,
        before: '$mask$rect</mask>',
      );
      counts(
        'for an $type mask around what is small',
        '<g mask="url(#m)">$_dot$_dot</g>',
        8,
        before: '$mask$_dot$_dot</mask>',
      );
    }
    // The renderer draws a text when the next one starts, there.
    counts(
      'with a text that has nothing to draw',
      group('$_dot<text></text>'),
      15,
      before: '<text>a</text>',
    );
    // Counted for the SVG, not for the pattern.
    for (final (name, content, most) in [
      ('an image in a layer', '<g opacity=".5">$_image</g>', 16),
      ('an image in a blend', '<g style="mix-blend-mode:hue">$_image</g>', 8),
      ('an image in a mask', '<g mask="url(#m)">$_image</g>', 8),
      ('a text in a layer', '<g opacity=".5"><text>a</text></g>', 15),
      ('a blurred text', '<text $_blurs>a</text>', 5),
    ]) {
      counts(
        'for $name in a small pattern',
        '<path fill="url(#p)" d="M0 0h9v9H0z"/>',
        most,
        before:
            '${_blur(1)}<mask id="m">$rect</mask>'
            '<pattern id="p" width="9" height="9" '
            'patternUnits="userSpaceOnUse">$_dot$content</pattern>',
      );
    }
    passes('that are small', group(_dot) * 300);
    passes(
      'in a small clip',
      '<clipPath id="c">$_dot</clipPath>'
          '<g clip-path="url(#c)">${group(rect) * 100}</g>',
    );
  });

  group('the number of layers, however small', () {
    const small = 'more than 400 layers, however small they are';
    void counts(String name, String content, int layers, {String before = ''}) {
      final most = 400 ~/ layers;
      limits(
        '$name count as $layers',
        content,
        most,
        most + 1,
        before: before,
        message: small,
      );
      // With what is left.
      final group = '<g opacity=".5">$_dot$_dot</g>' * (400 - most * layers);
      passes('$name and groups: 400', before + content * most + group);
      fails(
        '$name and groups: 401',
        '$before${content * most}$group<g opacity=".5">$_dot$_dot</g>',
        small,
      );
    }

    counts('groups with an opacity', '<g opacity=".5">$_dot$_dot</g>', 1);
    counts('shapes with a blend mode', _blend(_dot), 1);
    // Each has a pattern, so it counts as 2.
    limits(
      'groups next to 20 shapes with a pattern and a blend mode',
      '<g opacity=".5">$_dot$_dot</g>',
      360,
      361,
      before:
          '<pattern id="p" width="1" height="1" patternUnits="userSpaceOnUse">'
          '$_dot</pattern>'
          '${'<path fill="url(#p)" d="M0 0h.1v.1z" '
                  'style="mix-blend-mode:hue"/>' * 20}',
      message: small,
    );
    counts(
      'masks',
      '<g mask="url(#m)">$_dot</g>',
      2,
      before:
          '<clipPath id="c">$_dot</clipPath><mask id="m">$_dot</mask>'
          '<g clip-path="url(#c)">',
    );
    counts('blurs', _blurred(_dot), 3, before: _blur(.01));
    counts(
      'groups with a blur',
      '<g $_blurs>$_dot$_dot</g>',
      3,
      before: _blur(.01),
    );
    // With those in a pattern, once.
    for (final (most, isDrawn) in [(400, true), (401, false)]) {
      final content =
          '<pattern id="p" width="9" height="9" patternUnits="userSpaceOnUse">'
          '${_blend(_dot) * (most - 100)}</pattern>'
          '<path fill="url(#p)" d="M0 0h9v9H0z"/>${_blend(_dot) * 100}';
      if (isDrawn) {
        passes('in a pattern and next to it: $most', content);
      } else {
        fails('in a pattern and next to it: $most', content, small);
      }
    }
    // Each part of a text that has another font or direction is blurred or
    // mixed.
    String letters(String content, String attributes) =>
        '<text font-size=".1" $attributes>$content</text>';
    const font = 'font-family="a, b"';
    for (final (name, content, more) in [
      ('small and large', 'aA', font),
      ('and spaces', 'a ', font),
      ('and digits', 'a1', ''),
      ('of digits', '81', font),
      ('and brackets', 'a)', ''),
      ('that a font can lack', 'éü', ''),
      ('in two directions', 'aא', ''),
      ('of kanji', '漢字', ''),
      ('of kana and kanji', 'あ字', ''),
    ]) {
      limits(
        'a blurred text of 100 letters $name',
        letters(content * 50, '$_blurs $more'),
        1,
        2,
        before: _blur(.01),
        message: small,
      );
      limits(
        'a text of 200 letters $name with a blend',
        letters(content * 100, 'style="mix-blend-mode:hue" $more'),
        2,
        3,
        message: small,
      );
    }
    // Next to large ones, and in them.
    const together = 'too many layers together';
    for (final (large, most, more) in [
      (15, 100, 112),
      (12, 180, 189),
      (8, 285, 293),
      (5, 360, 372),
    ]) {
      const group = '<g opacity=".5">$_dot$_dot</g>';
      limits(
        'groups next to $large large ones',
        group,
        most,
        more,
        before: '<g opacity=".5">$rect$rect</g>' * large,
        message: together,
      );
      limits(
        'blurs next to $large large ones',
        _blurred(_dot),
        most ~/ 3,
        more ~/ 3 + 1,
        before: _blur(.01) + '<g opacity=".5">$rect$rect</g>' * large,
        message: together,
      );
    }
    limits(
      'groups next to 3 large ones',
      '<g opacity=".5">$_dot$_dot</g>',
      397,
      398,
      before: '<g opacity=".5">$rect$rect</g>' * 3,
      message: small,
    );
    // Not letters, clips, or a layer that nothing needs.
    passes('texts', '<text font-size=".1">a</text>' * 500);
    passes(
      'clips',
      '<clipPath id="c">$_dot</clipPath>'
          '${'<g clip-path="url(#c)">$_dot</g>' * 500}',
    );
    test('is not limited for a trusted SVG', () {
      count(_blur(.01) + _blurred(_dot) * 500, box, true);
    });
  });

  group('the work for a frame', () {
    String letters(String content, String attributes) =>
        '<text font-size=".1" $attributes>$content</text>';
    const font = 'font-family="a, b"';
    const blend = 'style="mix-blend-mode:hue"';
    for (final (name, content, more) in [
      ('and spaces', 'Fox, it jumps! ', ''),
      ('from a to z', 'fox', font),
      // Browsers load Japanese fonts in pieces.
      if (!kIsWeb) ('of Hiragana', 'あい', font),
      if (!kIsWeb) ('of Katakana', 'アー', font),
    ]) {
      passes(
        'a blurred text of 3000 letters $name',
        _blur(.01) +
            letters(content * (3000 ~/ content.length), '$_blurs $more'),
      );
    }
    // The renderer draws a text when the next one starts, with the clips that
    // are open there, again for each part.
    for (final (name, attributes) in [('blurred', _blurs), ('mixed', blend)]) {
      for (final (clips, isDrawn) in [(3, true), (300, false)]) {
        final content =
            '<clipPath id="c">$_dot</clipPath>${_blur(.01)}'
            '${letters('\u6f22\u5b57' * 25, attributes)}'
            '${'<g clip-path="url(#c)">' * clips}<text>a</text>'
            '${'</g>' * clips}';
        final test = 'a $name text, and the next one in $clips clips';
        if (isDrawn) {
          passes(test, content);
        } else {
          fails(test, content, long);
        }
      }
    }
    passes(
      'a blurred text of 60 words in a font',
      _blur(.01) + letters('jumps over ' * 30, '$_blurs $font'),
    );
    limits(
      'small layers in clips',
      '<g opacity=".5">$_dot$_dot</g>',
      40,
      50,
      before:
          '<clipPath id="c">$_dot</clipPath>'
          '${'<g clip-path="url(#c)">' * 20}',
    );

    // What they fill.
    limits('shapes that fill the SVG', rect, 480, 560);
    limits(
      'shapes that fill the SVG, with a line around them',
      '<path stroke="red" stroke-width=".1" d="M0 0h100v100h-100z"/>',
      320,
      360,
    );
    // More of its shorter side is seen when the SVG is shown as long as that.
    limits(
      'circles in a wide SVG',
      '<circle cx="50" cy="50" r="40"/>' * 100,
      7,
      8,
      size: 'viewBox="0 0 10000 100"',
    );
    limits(
      'shapes with a large box',
      '<path d="M0 0h1v1zM99 99h1v1z"/>',
      1700,
      2000,
    );
    limits('wide lines', _line('M0 0L100 100', width: 200), 250, 300);
    limits(
      'lines with corners that go far',
      _line('M-99 0l99 1l-99 1', width: 1, more: 'stroke-miterlimit="999"'),
      260,
      310,
    );
    passes('thin lines', _line('M0 0L100 100') * 390);
    // In one path. Short ones are only some of its lines.
    limits(
      'thin lines that go through the SVG',
      _line('M0 0${'v100v-100' * 500}', width: .1),
      9,
      10,
    );
    limits(
      'slanted lines that go through the SVG',
      _line('M0 0${'L100 100L0 0' * 500}', width: .1),
      9,
      10,
    );
    limits(
      'dashed lines that go through the SVG',
      _line('M0 0${'v100v-100' * 100}', more: 'stroke-dasharray="5 5"'),
      45,
      52,
    );
    passes('short thin lines', _line('M0 0${'v1v-1' * 50000}', width: .1));
    passes(
      'shapes outside of the SVG',
      '<g transform="translate(100)">'
          '${rect * 20000}</g>',
    );
    limits(
      'clips',
      '<path clip-path="url(#c)" d="M0 0h1v1z"/>',
      1700,
      2100,
      before: '<clipPath id="c">$_dot</clipPath>',
    );

    // The lines of a path.
    String path(String d) => '<path d="M0 0$d"/>';
    passes('short lines', path('h.01v.01' * 200000));
    passes('long lines', path('l100 100h-100v-100' * 600));
    fails('more long lines', path('l100 100h-100v-100' * 1200), long);
    passes('small curves', path('c0 .1 .1 .1 .1 0' * 100000));
    fails('large curves', path('c0 9e8 9e8 9e8 9e8 0'), long);
    limits(
      'large curves outside of the SVG',
      '<circle cx="-2e8" r="1e8"/>',
      3,
      4,
    );
    passes('large lines', path('h9e8v9e8z'));
    // The renderer divides the curves of wide lines into more parts, and
    // each goes through all of the SVG.
    limits('wide lines on curves', _line(_curve, width: 100), 230, 280);
    fails('very wide lines on curves', _line(_curve, width: 1e6), long);
    // The directions of the parts are lost there.
    fails(
      'very wide lines on curves far away',
      '<g transform="translate(-900000)">'
          '${_line('M900050 50c0 .1 .1 .1 .1 0', width: 1e6)}</g>',
      long,
    );
    const round = 'stroke-linecap="round"';
    passes('round ends', _line('M0 0${'h9v9' * 200}', width: 9, more: round));
    fails(
      'large round ends',
      _line('M-9e5 0${'h1v1' * 200}', width: 1e6, more: round),
      long,
    );

    // Colors.
    String gradient(String name) =>
        '<$name id="g">'
        '${'<stop offset="0" stop-color="red"/><stop offset="1"/>' * 50}'
        '</$name>';
    for (final name in ['linearGradient', 'radialGradient']) {
      limits(
        'a $name with 100 colors',
        '<path d="M0 0h100v100H0z" fill="url(#g)"/>',
        9,
        10,
        before: gradient(name),
      );
    }
    limits(
      'lines with a gradient',
      _line('M0 0L100 100L0 90', width: 10).replaceFirst('red', 'url(#g)'),
      9,
      12,
      before: gradient('linearGradient'),
    );
    for (final (name, path, most, more) in [
      ('very thin lines', 'M0 0${'h.2v.2' * 100}', 620, 730),
      ('dots', 'M0 0h.01M1 1h.01' * 50, 580, 690),
      ('dots far from each other', 'M0 0h.01M99 99h.01' * 50, 60, 70),
    ]) {
      limits(
        '$name with a gradient',
        _line(path, width: .0001).replaceFirst('red', 'url(#g)'),
        most,
        more,
        before: gradient('linearGradient'),
      );
    }

    // Many sharp corners at one point: more than one corner has each pixel
    // there. Not so in a shape that is not convex.
    String fan(String end) =>
        '<path d="M0 0${[for (var i = 0; i <= 90; i++) 'L${100 * math.cos(i * math.pi / 180)} '
              '${100 * math.sin(i * math.pi / 180)}'].join()}$end" fill="url(#g)"/>';
    limits(
      'sharp corners with a gradient',
      fan('z'),
      7,
      8,
      before: gradient('linearGradient'),
    );
    limits(
      'corners in a shape that is not convex',
      fan('L50 30L0 50z'),
      9,
      10,
      before: gradient('linearGradient'),
    );
    limits(
      'a pattern',
      '<path d="M0 0h100v100H0z" fill="url(#p)"/>',
      280,
      330,
      before: _pattern,
    );

    // Text.
    String text(String content, [String attributes = 'font-size="1"']) =>
        '<text $attributes>$content</text>';
    limits('texts', text('abcdefghi ' * 10), 440, 520);
    limits('long texts', text('a' * 10000), 2, 3);
    for (final (style, most, more) in [
      ('double', 440, 520),
      ('dotted', 300, 350),
      ('wavy', 180, 220),
    ]) {
      limits(
        'texts with a $style line',
        text(
          'abcdefghi ' * 10,
          'font-size="1" text-decoration="underline" '
          'text-decoration-style="$style"',
        ),
        most,
        more,
      );
    }
    limits('large letters', text('abcdefghi', 'font-size="100"'), 35, 42);
    limits('large Chinese letters', text('一', 'font-size="100"'), 100, 120);
    limits(
      'letters with a wide line',
      text('abcdefghi', 'font-size="1" stroke="red" stroke-width="100"'),
      6,
      8,
    );
    // A map with names.
    const line = 'stroke="#fff" stroke-linejoin="round"';
    passes(
      '1000 names with a line around them',
      text('abcdefghi', 'font-size="1" $line stroke-width=".1"') * 1000,
    );
    passes(
      '700 names with a wide line around them',
      '<g transform="scale(.05)">'
          '${text('abcdefghi', 'font-size="20" $line stroke-width="5"') * 700}'
          '</g>',
    );
    limits(
      'scaled letters',
      '<g transform="scale(100)">${text('abcdefghi')}</g>',
      35,
      42,
    );
    limits(
      'texts with a gradient',
      text('a', 'fill="url(#g)"'),
      150,
      180,
      before: gradient('radialGradient'),
    );
    // Each font can be tried for each letter.
    limits(
      'many fonts',
      text('a'),
      30,
      31,
      before: '<g font-family="${'abcdefghi,' * 6000}">',
    );
    final fonts = [for (var i = 0; i < 100; i++) 'f$i'].join(', ');
    for (final (name, content, paint, most, more) in [
      ('texts', 'abcdefghi ' * 10, 'fill="red"', 130, 145),
      ('long texts', 'abcdefghi ' * 100, 'fill="red"', 12, 15),
      ('texts with lines', 'a' * 100, 'fill="red" stroke="red"', 65, 72),
    ]) {
      limits(
        '$name in 100 fonts',
        text(content),
        most,
        more,
        before: '<g font-size="1" font-family="$fonts" $paint>',
      );
    }
    test('a text with a fill and a line counts as two', () {
      final works = [
        for (final paint in [
          'fill="red"',
          'fill="none" stroke="red"',
          'fill="red" stroke="red"',
        ])
          count(text('abc', 'font-size="9" $paint')).work,
      ];
      expect(works[2], works[0] + works[1]);
    });
  });

  group('a line of 10,000 times the size of the SVG, and a wider one', () {
    for (final MapEntry(key: name, value: content)
        in <String, String Function(num width)>{
          'as it is': (width) => _line('M9 9h9', width: width * 1e3),
          'with a transform': (width) =>
              '<g transform="scale(1000)">${_line('M0 0h1', width: width)}</g>',
          'with several': (width) =>
              '<g transform="scale(-1e4)"><g transform="rotate(9)">'
              '<path transform="scale(.01 .01)" stroke="red" '
              'stroke-width="${width * 10}" d="M0 0h1"/></g></g>',
          'with more on one side': (width) =>
              '<g transform="scale(1998 2)">${_line('M0 0h1', width: width)}'
              '</g>',
          'in a pattern': (width) =>
              '<pattern id="p" width="10" height="10" '
              'patternUnits="userSpaceOnUse"><g transform="scale(100)">'
              '${_line('M0 0h1', width: width)}</g></pattern>'
              '<path fill="url(#p)" d="M0 0h50v50"/>',
          // The compiler scales its line, and then all of it.
          'of a text': (width) =>
              '<text font-size="1" transform="scale(100)" stroke="red" '
              'stroke-width="${width / 10}">a</text>',
        }.entries) {
      test(name, () {
        // Without the limit for a frame, which some are past.
        count(content(999.9), box, true);
        for (final isTrusted in [false, true]) {
          expect(
            () => count(content(1000.1), box, isTrusted),
            failsWith('a line that is too wide'),
          );
        }
      });
    }
  });

  // The compiler does not write these, or not as often.
  group('the codec', () {
    const codec = VectorGraphicsCodec();
    SvgOutput countCodec(
      void Function(VectorGraphicsBuffer buffer) write, {
      double size = 100,
      bool isTrusted = false,
    }) {
      final buffer = VectorGraphicsBuffer();
      codec.writeSize(buffer, size, size);
      write(buffer);
      return countOutput(
        Uint8List.sublistView(buffer.done()),
        isTrusted: isTrusted,
      );
    }

    int line(
      VectorGraphicsBuffer buffer, {
      double x = 1,
      bool isCurve = false,
    }) => codec.writePath(
      buffer,
      Uint8List.fromList([
        ControlPointTypes.moveTo,
        if (isCurve) ControlPointTypes.cubicTo else ControlPointTypes.lineTo,
      ]),
      Float32List.fromList([
        0,
        0,
        if (isCurve) ...[1, 0, 1, 1],
        x,
        1,
      ]),
      0,
    );
    int stroke(
      VectorGraphicsBuffer buffer, {
      double miterLimit = 4,
      double width = 1,
    }) => codec.writeStroke(buffer, 0, 1, 0, 0, miterLimit, width);
    final identity = Float64List.fromList([
      for (var i = 0; i < 16; i++) i % 5 == 0 ? 1 : 0,
    ]);
    int text(VectorGraphicsBuffer buffer, {double size = 9}) =>
        codec.writeTextConfig(
          buffer: buffer,
          text: 'a',
          fontFamily: null,
          xAnchorMultiplier: 0,
          fontWeight: 3,
          fontSize: size,
          decoration: 0,
          decorationStyle: 0,
          decorationColor: 0,
        );

    // Does not compile once the codec has another command: `_Counter` must
    // count it then, and until then it refuses the SVG.
    test('has no command that is not counted', () {
      final buffer = VectorGraphicsBuffer();
      codec.writeSize(buffer, 100, 100);
      final image = codec.writeImage(buffer, 0, FakeNetImage.solidPng(1, 1));
      final colors = Int32List(2);
      codec.writeLinearGradient(
        buffer,
        fromX: 0,
        fromY: 0,
        toX: 1,
        toY: 1,
        colors: colors,
        offsets: Float32List(2),
        tileMode: 0,
      );
      codec.writeRadialGradient(
        buffer,
        centerX: 0,
        centerY: 0,
        radius: 1,
        focalX: null,
        focalY: null,
        colors: colors,
        offsets: Float32List(2),
        transform: null,
        tileMode: 0,
      );
      final paint = codec.writeFill(buffer, 0, 0);
      codec.writePaintBlur(buffer, stroke(buffer), 1, 1);
      final path = codec.writePath(
        buffer,
        Uint8List.fromList([
          ControlPointTypes.moveTo,
          ControlPointTypes.lineTo,
          ControlPointTypes.cubicTo,
          ControlPointTypes.close,
        ]),
        Float32List(10),
        0,
      );
      final position = codec.writeTextPosition;
      position(buffer, 1, 1, null, null, true, null);
      final letters = text(buffer);
      codec
        ..writeSaveLayer(buffer, paint)
        ..writeMask(buffer)
        ..writeClipPath(buffer, path)
        ..writeDrawPath(buffer, path, paint, null)
        ..writeUpdateTextPosition(buffer, 0)
        ..writeDrawText(buffer, letters, paint, null, null)
        ..writeDrawImage(buffer, image, 0, 0, 1, 1, null)
        ..writePattern(buffer, 0, 0, 9, 9, identity)
        ..writeRestoreLayer(buffer);
      final bytes = Uint8List.sublistView(buffer.done());
      final listener = _Commands();
      final data = ByteData.sublistView(bytes);
      // It stops once after the images.
      codec.decode(data, listener, response: codec.decode(data, listener));
      // All but the one for vertices.
      expect(listener.commands, hasLength(23));
      expect(countOutput(bytes).work, greaterThan(0));
    });

    test('vertices are refused', () {
      expect(
        () => countCodec(
          (buffer) =>
              codec.writeDrawVertices(buffer, Float32List(6), null, null),
        ),
        failsWith('cannot check'),
      );
    });

    test('a path that is drawn often', () {
      SvgOutput draw(int times) => countCodec((buffer) {
        final paint = codec.writeFill(buffer, 0, 0);
        final path = line(buffer);
        for (var i = 0; i < times; i++) {
          codec.writeDrawPath(buffer, path, paint, null);
        }
      });
      expect(draw(50000).work, 50000 * 22);
      expect(() => draw(100000), failsWith(long));
    });

    test('a long path that is drawn often', () {
      SvgOutput draw(int times) => countCodec((buffer) {
        final paint = codec.writeFill(buffer, 0, 0);
        final path = codec.writePath(
          buffer,
          Uint8List(1001)..fillRange(1, 1001, ControlPointTypes.lineTo),
          Float32List(2002),
          0,
        );
        for (var i = 0; i < times; i++) {
          codec.writeDrawPath(buffer, path, paint, null);
        }
      });
      expect(draw(1900).work, inInclusiveRange(1900 * 1000, 2000000));
      expect(() => draw(2000), failsWith(long));
    });

    // The positions of a gradient can be any number: what else is counted
    // and refused does not change.
    for (final number in [
      0.0,
      3e38,
      double.nan,
      double.infinity,
      double.negativeInfinity,
    ]) {
      test('a gradient with many colors, and the position $number', () {
        SvgOutput draw(
          int times, {
          double side = .01,
          double width = 1,
          bool isRadial = false,
        }) => countCodec((buffer) {
          final colors = Int32List(1000);
          final offsets = Float32List(1000)..fillRange(0, 1000, number);
          final gradient = isRadial
              ? codec.writeRadialGradient(
                  buffer,
                  centerX: number,
                  centerY: number,
                  radius: number,
                  focalX: number,
                  focalY: number,
                  colors: colors,
                  offsets: offsets,
                  transform: Float64List(16)..fillRange(0, 16, number),
                  tileMode: 0,
                )
              : codec.writeLinearGradient(
                  buffer,
                  fromX: number,
                  fromY: number,
                  toX: number,
                  toY: number,
                  colors: colors,
                  offsets: offsets,
                  tileMode: 0,
                );
          final paint = codec.writeFill(buffer, 0, 0, gradient);
          stroke(buffer, width: width);
          final path = line(buffer, x: side);
          for (var i = 0; i < times; i++) {
            codec.writeDrawPath(buffer, path, paint, null);
          }
        });
        for (final isRadial in [false, true]) {
          draw(180, isRadial: isRadial);
          expect(() => draw(210, isRadial: isRadial), failsWith(long));
          // More pixels.
          draw(105, side: 20, isRadial: isRadial);
          expect(
            () => draw(130, side: 20, isRadial: isRadial),
            failsWith(long),
          );
          expect(
            () => draw(1, width: 1e10, isRadial: isRadial),
            failsWith('a number that is too large'),
          );
        }
      });
    }

    // The compiler writes these too, in release builds: "from a file" in
    // `web/svg_worker_test.dart`.
    for (final isTrusted in [false, true]) {
      final who = isTrusted ? 'a trusted SVG' : 'an SVG';
      for (final isRadial in [false, true]) {
        final name = isRadial ? 'radial' : 'linear';
        test('a $name gradient without colors is refused in $who', () {
          SvgOutput draw(List<int> colors) => countCodec((buffer) {
            final stops = Int32List.fromList(colors);
            final offsets = Float32List(colors.length);
            final gradient = isRadial
                ? codec.writeRadialGradient(
                    buffer,
                    centerX: 0,
                    centerY: 0,
                    radius: 9,
                    focalX: null,
                    focalY: null,
                    colors: stops,
                    offsets: offsets,
                    transform: null,
                    tileMode: 0,
                  )
                : codec.writeLinearGradient(
                    buffer,
                    fromX: 0,
                    fromY: 0,
                    toX: 9,
                    toY: 9,
                    colors: stops,
                    offsets: offsets,
                    tileMode: 0,
                  );
            final paint = codec.writeFill(buffer, 0, 0, gradient);
            codec.writeDrawPath(buffer, line(buffer), paint, null);
          }, isTrusted: isTrusted);
          draw([0xffff0000]);
          expect(() => draw([]), failsWith('colors are not found'));
        });
      }

      test('a line much wider than $who is refused', () {
        SvgOutput draw(double width, {double size = 100}) => countCodec(
          (buffer) {
            final paint = stroke(buffer, width: width);
            codec.writeDrawPath(buffer, line(buffer), paint, null);
          },
          size: size,
          isTrusted: isTrusted,
        );
        for (final size in [1e-3, 1.0, 100.0, 9e4]) {
          for (final sign in [1, -1]) {
            draw(sign * 9999 * size, size: size);
            expect(
              () => draw(sign * 10001 * size, size: size),
              failsWith('a line that is too wide'),
              reason: '$size',
            );
          }
        }
      });
    }

    test('a size that is negative or not finite counts as the one shown', () {
      double work(double width, double height) {
        final buffer = VectorGraphicsBuffer();
        codec.writeSize(buffer, width, height);
        final paint = stroke(buffer, width: 5);
        codec.writeDrawPath(buffer, line(buffer, x: 100), paint, null);
        return countOutput(Uint8List.sublistView(buffer.done())).work;
      }

      final shown = work(300, 150);
      // The size does make a difference.
      expect(work(5, 5), isNot(shown));
      for (final size in [-5.0, double.infinity]) {
        expect(work(size, size), shown, reason: '$size');
      }
    });

    test('an image that is drawn often', () {
      SvgOutput draw(int times) => countCodec((buffer) {
        final id = codec.writeImage(buffer, 0, FakeNetImage.solidPng(1, 1));
        for (var i = 0; i < times; i++) {
          codec.writeDrawImage(buffer, id, 0, 0, 100, 100, null);
        }
      });
      expect(draw(1900).images, hasLength(1));
      expect(() => draw(2100), failsWith(long));
    });

    test('layers that do not end', () {
      SvgOutput layers(int count) => countCodec((buffer) {
        final paint = codec.writeFill(buffer, 0, 0);
        for (var i = 0; i < count; i++) {
          codec.writeSaveLayer(buffer, paint);
        }
      });
      layers(16);
      expect(() => layers(17), failsWith('16 layers in each other'));
    });

    test('an end without a start', () {
      expect(countCodec(codec.writeRestoreLayer).work, 0);
    });

    // The numbers that are counted. The sums of those that are allowed cannot
    // become infinite, or small again.
    final numbers =
        <String, void Function(VectorGraphicsBuffer buffer, double number)>{
          'position': (buffer, number) => line(buffer, x: number),
          'position of a curve': (buffer, number) =>
              line(buffer, x: number, isCurve: true),
          'line width': (buffer, number) => stroke(buffer, width: number),
          'miter limit': (buffer, number) => stroke(buffer, miterLimit: number),
          'blur': (buffer, number) =>
              codec.writePaintBlur(buffer, stroke(buffer), number, 1),
          'font size': (buffer, number) => text(buffer, size: number),
          'position of a text': (buffer, number) => codec.writeTextPosition(
            buffer,
            number,
            1,
            null,
            null,
            true,
            null,
          ),
          'scale of a text': (buffer, number) => codec.writeTextPosition(
            buffer,
            1,
            1,
            null,
            null,
            true,
            Float64List.fromList(identity)..[5] = number,
          ),
          'position of a pattern': (buffer, number) =>
              codec.writePattern(buffer, number, 0, 9, 9, identity),
          'width of a pattern': (buffer, number) =>
              codec.writePattern(buffer, 0, 0, number, 9, identity),
          'height of a pattern': (buffer, number) =>
              codec.writePattern(buffer, 0, 0, 9, number, identity),
          'height of an image': (buffer, number) {
            final id = codec.writeImage(buffer, 0, FakeNetImage.solidPng(1, 1));
            codec.writeDrawImage(buffer, id, 0, 0, 1, number, null);
          },
        };
    for (final MapEntry(key: name, value: write) in numbers.entries) {
      test('a $name that is too large, or not a number', () {
        // The codec does not write all of them, so they are put in its bytes.
        final buffer = VectorGraphicsBuffer();
        codec.writeSize(buffer, 100, 100);
        write(buffer, 1234.5);
        final bytes = Uint8List.sublistView(buffer.done());
        SvgOutput count(double number) =>
            countOutput(_replaced(bytes, 1234.5, number));
        // A pattern of these sizes has too many pixels.
        if (!RegExp('^(width|height) of a pattern').hasMatch(name)) {
          for (final number in [1e8, -1e8]) {
            count(number);
          }
        }
        for (final number in [
          1.1e9,
          -1.1e9,
          3e38,
          double.infinity,
          double.negativeInfinity,
          // How the codec writes that a text has no position.
          if (name != 'position of a text') double.nan,
        ]) {
          expect(
            () => count(number),
            failsWith('a number that is too large, or not a number'),
            reason: '$number',
          );
        }
      });
    }

    // The format has 16 bits for a number.
    group('is refused when two have the same number:', () {
      final transform = Float64List(16)
        ..[0] = 1
        ..[5] = 1
        ..[10] = 1
        ..[15] = 1;
      for (final (name, write)
          in <(String, void Function(VectorGraphicsBuffer))>[
            ('fills', (buffer) => codec.writeFill(buffer, 0xff000000, 0)),
            ('lines', stroke),
            ('paths', line),
            (
              'linear gradients',
              (buffer) => codec.writeLinearGradient(
                buffer,
                fromX: 0,
                fromY: 0,
                toX: 1,
                toY: 1,
                colors: Int32List(2),
                offsets: Float32List(2),
                tileMode: 0,
              ),
            ),
            (
              'radial gradients',
              (buffer) => codec.writeRadialGradient(
                buffer,
                centerX: 0,
                centerY: 0,
                radius: 1,
                focalX: null,
                focalY: null,
                colors: Int32List(2),
                offsets: Float32List(2),
                tileMode: 0,
                transform: null,
              ),
            ),
            (
              'texts',
              (buffer) => codec.writeTextConfig(
                buffer: buffer,
                text: 'text',
                fontFamily: null,
                xAnchorMultiplier: 0,
                fontWeight: 3,
                fontSize: 9,
                decoration: 0,
                decorationStyle: 0,
                decorationColor: 0,
              ),
            ),
            (
              'text positions',
              (buffer) =>
                  codec.writeTextPosition(buffer, 1, 1, null, null, true, null),
            ),
            (
              'images',
              (buffer) =>
                  codec.writeImage(buffer, 0, Uint8List.fromList([1, 2])),
            ),
            (
              'patterns',
              (buffer) {
                codec
                  ..writePattern(buffer, 0, 0, 9, 9, transform)
                  ..writeRestoreLayer(buffer);
              },
            ),
          ]) {
        test(name, () {
          Uint8List withSome(int count) {
            final buffer = VectorGraphicsBuffer();
            codec.writeSize(buffer, 100, 100);
            for (var i = 0; i < count; i++) {
              write(buffer);
            }
            return Uint8List.sublistView(buffer.done());
          }

          final first = withSome(0).length;
          final second = withSome(1).length;
          final bytes = withSome(2);
          countOutput(bytes);
          // The number is all that is different.
          var i = 0;
          while (bytes[first + i] == bytes[second + i]) {
            i++;
          }
          expect((bytes[first + i], bytes[second + i]), (0, 1));
          bytes[second + i] = 0;
          expect(() => countOutput(bytes), failsWith('cannot check'));
        });
      }
    });

    test('has 65,535 numbers for fills', () {
      countCodec((buffer) {
        for (var i = 0; i < 65535; i++) {
          codec.writeFill(buffer, i, 0);
        }
      });
    });

    test('the largest numbers together are past the limit', () {
      // As wide as a line can be.
      double width(double size) =>
          math.min(1e9, 9999 * (size.isFinite ? size : 100));
      for (final size in [1e-38, 100.0, 1e9, double.infinity, double.nan]) {
        expect(
          () => countCodec((buffer) {
            final paint = stroke(buffer, miterLimit: 1e9, width: width(size));
            final path = line(buffer, x: 1e9, isCurve: true);
            for (var i = 0; i < 1000; i++) {
              codec.writeDrawPath(buffer, path, paint, null);
            }
          }, size: size),
          failsWith(long),
          reason: '$size',
        );
      }
    });
  });

  // The checks before the parsing run too.
  fails('many elements', rect * 100000, 'too many elements');
  fails(
    'many dashes',
    '<path stroke="red" stroke-dasharray=".001" d="M0 0H9000"/>',
    'too many dashes',
  );

  passes('nothing', '');
}

const _curve = 'M50 50c0 9 9 9 9 0';

final _image =
    '<image width="9" height="9" href="data:image/png;base64,'
    '${base64.encode(imageFiles['PNG']!)}"/>';

const _pattern =
    '<pattern id="p" width="9" height="9" patternUnits="userSpaceOnUse">'
    '$_dot</pattern>';

/// Fills a ten thousandth of the view.
const _dot = '<path d="M1 1h1v1h-1z"/>';

/// The [bytes] with [to] in place of the only [from].
Uint8List _replaced(Uint8List bytes, double from, double to) {
  final result = Uint8List.fromList(bytes);
  final data = ByteData.sublistView(result);
  var count = 0;
  for (var i = 0; i + 4 <= bytes.length; i++) {
    if (data.getFloat32(i, Endian.little) == from) {
      data.setFloat32(i, to, Endian.little);
      count++;
    } else if (i + 8 <= bytes.length &&
        data.getFloat64(i, Endian.little) == from) {
      data.setFloat64(i, to, Endian.little);
      count++;
    }
  }
  expect(count, 1);
  return result;
}

String _line(String d, {num width = 1, String more = ''}) =>
    '<path fill="none" stroke="red" stroke-width="$width" $more d="$d"/>';

String _blend(String shape) =>
    shape.replaceFirst('d=', 'style="mix-blend-mode:hue" d=');

const _blurs = 'filter="url(#f)"';
String _blurred(String shape) => shape.replaceFirst('d=', '$_blurs d=');
String _blur(num size) =>
    '<filter id="f"><feGaussianBlur stdDeviation="$size"/></filter>';

/// Every command of the codec, on purpose without `noSuchMethod`.
class _Commands implements VectorGraphicsCodecListener {
  final commands = <String>{};

  @override
  void onSize(double width, double height) => commands.add('onSize');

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
  }) => commands.add('onPaintObject');

  @override
  void onPathStart(int id, int fillType) => commands.add('onPathStart');

  @override
  void onPathMoveTo(double x, double y) => commands.add('onPathMoveTo');

  @override
  void onPathLineTo(double x, double y) => commands.add('onPathLineTo');

  @override
  void onPathCubicTo(
    double x1,
    double y1,
    double x2,
    double y2,
    double x3,
    double y3,
  ) => commands.add('onPathCubicTo');

  @override
  void onPathClose() => commands.add('onPathClose');

  @override
  void onPathFinished() => commands.add('onPathFinished');

  @override
  void onDrawPath(int pathId, int? paintId, int? patternId) =>
      commands.add('onDrawPath');

  @override
  void onDrawVertices(
    Float32List vertices,
    Uint16List? indices,
    int? paintId,
  ) => commands.add('onDrawVertices');

  @override
  void onSaveLayer(int paintId) => commands.add('onSaveLayer');

  @override
  void onClipPath(int pathId) => commands.add('onClipPath');

  @override
  void onRestoreLayer() => commands.add('onRestoreLayer');

  @override
  void onMask() => commands.add('onMask');

  @override
  void onPaintBlur(int paintId, double sigmaX, double sigmaY) =>
      commands.add('onPaintBlur');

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
  ) => commands.add('onRadialGradient');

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
  ) => commands.add('onLinearGradient');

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
  ) => commands.add('onTextConfig');

  @override
  void onDrawText(int textId, int? fillId, int? strokeId, int? patternId) =>
      commands.add('onDrawText');

  @override
  void onImage(
    int imageId,
    int format,
    Uint8List data, {
    VectorGraphicsErrorListener? onError,
  }) => commands.add('onImage');

  @override
  void onDrawImage(
    int imageId,
    double x,
    double y,
    double width,
    double height,
    Float64List? transform,
  ) => commands.add('onDrawImage');

  @override
  void onPatternStart(
    int patternId,
    double x,
    double y,
    double width,
    double height,
    Float64List transform,
  ) => commands.add('onPatternStart');

  @override
  void onTextPosition(
    int textPositionId,
    double? x,
    double? y,
    double? dx,
    double? dy,
    bool reset,
    Float64List? transform,
  ) => commands.add('onTextPosition');

  @override
  void onUpdateTextPosition(int textPositionId) =>
      commands.add('onUpdateTextPosition');
}
