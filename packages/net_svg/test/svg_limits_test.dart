import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:net_svg/net_svg.dart';
import 'package:net_svg/src/compile_svg.dart';
import 'package:net_svg/src/svg_limits.dart';
import 'package:vector_graphics_compiler/vector_graphics_compiler.dart'
    show DrawCommandType, SvgTheme, parseWithoutOptimizers;
import 'package:xml/xml.dart' show XmlException;

/// A filter that merges [layers] images.
String filter(int layers, {String id = 'f'}) =>
    '<filter id="$id"><feMerge>${'<feMergeNode in="SourceGraphic"/>' * layers}'
    '</feMerge></filter>';

/// The shadow that drawing programs write: a merge of two.
const shadow =
    '<filter id="f"><feGaussianBlur in="SourceAlpha" stdDeviation="2"/>'
    '<feOffset dx="1" dy="1" result="b"/><feMerge><feMergeNode in="b"/>'
    '<feMergeNode in="SourceGraphic"/></feMerge></filter>';

/// [count] `g` elements in each other with [attributes], around [content].
String nested(int count, String attributes, [String content = '<rect/>']) =>
    '${'<g $attributes>' * count}$content${'</g>' * count}';

/// A path with [segments].
String path(int segments, [String attributes = '']) =>
    '<path $attributes d="M0 0${'h1' * (segments - 1)}"/>';

void main() {
  void passes(String name, String content) => test(
    name,
    () => checkSvgLimits(
      '<svg width="24" height="12">$content</svg>',
      const SvgTheme(),
    ),
  );
  void fails(String name, String content, String message) => test(name, () {
    expect(
      () => checkSvgLimits(
        '<svg width="24" height="12">$content</svg>',
        const SvgTheme(),
      ),
      throwsA(
        isA<SvgFormatException>().having(
          (e) => e.message,
          'message',
          contains(message),
        ),
      ),
    );
  });

  group('a value that is too long for the compiled SVG:', () {
    // The parser can put a space before a text.
    passes('no text', '<text>${'a' * 65534}${' ' * 9}</text>');
    fails('a text', '<text>${'a' * 65535}</text>', 'a text of more than 65535');
    passes('no family', '<text font-family="${'a' * 65535}">a</text>');
    const family = 'a font-family of more than 65535 bytes';
    fails('a family', '<g font-family="${'a' * 65536}"/>', family);
    fails('of other letters', '<g font-family="${'\u3042' * 22000}"/>', family);
    fails('in a style', '<g style="font-family:${'a' * 65536}"/>', family);
    String gradient(int stops) =>
        '<linearGradient>${'<stop/>' * stops}</linearGradient>';
    passes('no gradient', gradient(65535));
    fails('a gradient', gradient(65536), 'more than 65535 color stops');
  });

  group('stroke-dasharray', () {
    const negative = 'a negative value';
    for (final (name, content) in const [
      ('of a line', '<line x2="9" stroke-dasharray="-1 4"/>'),
      ('of a curve', '<circle r="9" stroke-dasharray="-1 4"/>'),
      ('of a group', '<g stroke-dasharray="4,-1"><path d="M0 0h9"/></g>'),
      ('of the last value', '<path stroke-dasharray="4 -1"/>'),
      ('with a unit', '<path stroke-dasharray="4 -1px"/>'),
      ('with a unit before the number', '<path stroke-dasharray="4 -rem1"/>'),
      ('with an exponent', '<path stroke-dasharray="4, -1e-3"/>'),
      ('infinite', '<path stroke-dasharray="4 -1e999"/>'),
      ('in a style', '<path style="fill:none; stroke-dasharray : 4 , -1"/>'),
      (
        'in a style, written twice',
        '<path style="stroke-dasharray:4;'
            'stroke-dasharray:-1 4"/>',
      ),
      (
        'in the style after the attribute',
        '<path stroke-dasharray="4" '
            'style="stroke-dasharray:-1 4"/>',
      ),
      ('as a character reference', '<path stroke-dasharray="4 &#45;1"/>'),
      ('as a hexadecimal reference', '<path stroke-dasharray="4 &#x2D;1"/>'),
      (
        'in a style with a name of references',
        '<path '
            'style="&#115;troke&#x2d;dasharray:-1 4"/>',
      ),
      ('with a prefix', '<path a:stroke-dasharray="-1 4"/>'),
      ('in a style with a prefix', '<path a:style="stroke-dasharray:-1 4"/>'),
      ('in an element with a prefix', '<a:g stroke-dasharray="-1 4"/>'),
      ('in an element that is not known', '<b stroke-dasharray="-1 4"/>'),
      ('in a filter', '<filter><c stroke-dasharray="-1"/></filter>'),
      ('before an error', '<path stroke-dasharray="-1 4"/><'),
    ]) {
      fails('negative, $name', content, negative);
    }
    for (final (name, content) in const [
      ('none', '<path stroke-dasharray="none"/>'),
      ('empty', '<path stroke-dasharray=""/>'),
      ('positive', '<path stroke-dasharray="4 1.5px,.5 0"/>'),
      ('all zero', '<path stroke-dasharray="0 0"/>'),
      ('negative zero', '<path stroke-dasharray="4 -0"/>'),
      ('not a number', '<path stroke-dasharray="4 -a"/>'),
      ('in the text', '<text>stroke-dasharray="-1"</text>'),
      ('in a comment', '<!-- <path stroke-dasharray="-1"/> -->'),
      (
        'a negative stroke-dashoffset',
        '<path style="stroke-dasharray:4;'
            'stroke-dashoffset:-1"/>',
      ),
      (
        'negative, then written again',
        '<path stroke-dasharray="-1" '
            'style="stroke-dasharray:4"/>',
      ),
      ('in a style without a colon', '<path style="stroke-dasharray"/>'),
    ]) {
      passes(name, content);
    }
  });

  group('the layers of a filter', () {
    const many = 'a filter with more than 16 layers';
    passes('a shadow', '$shadow<rect filter="url(#f)"/>');
    passes('16', filter(16));
    fails('17', filter(17), many);
    fails('17, with prefixes', '''
      <filter id="f"><a:feMerge>${'<a:feMergeNode a:in="SourceAlpha"/>' * 17}
      </a:feMerge></filter>''', many);
    fails('17, unnamed inputs', '''
      <filter id="f"><feMerge>${'<feMergeNode/>' * 16}
        <feMergeNode in="inherit"/></feMerge></filter>''', many);
    fails('17 times an empty merge', '''
      <filter id="f"><feMerge result="a"/>
        <feMerge>${'<feMergeNode in="a"/>' * 17}</feMerge></filter>''', many);

    /// Merges of the last result, twice each.
    String doubled(int merges, {String first = ''}) =>
        '<filter id="f">$first${'<feMerge><feMergeNode/><feMergeNode/>'
                '</feMerge>' * merges}</filter>';
    passes('16 by merges of merges', doubled(4));
    fails('32 by merges of merges', doubled(5), many);
    fails('merges of an empty merge', doubled(5, first: '<feMerge/>'), many);
    fails(
      'merges of merges through blurs and offsets',
      '<filter>${'<feMerge><feMergeNode/><feMergeNode/></feMerge>'
                  '<feOffset dx="1"/><feGaussianBlur stdDeviation="1 2px"/>' * 5}'
          '</filter>',
      many,
    );
    fails('named results', '''
      <filter id="f">
        <feMerge style="result:a">${'<feMergeNode/>' * 9}</feMerge>
        <feMerge result="b">
          <feMergeNode in="a"/><feMergeNode in=" a "/>
        </feMerge>
      </filter>''', many);
    fails('a name used twice, the last one counts', '''
      <filter id="f">
        <feOffset result="a"/>
        <feMerge result="a">${'<feMergeNode in="SourceAlpha"/>' * 17}</feMerge>
        <feOffset in="a"/>
      </filter>''', many);
    fails('a hidden primitive does not take the name', '''
      <filter id="f">
        <feMerge result="a">${'<feMergeNode in="SourceAlpha"/>' * 17}</feMerge>
        <feOffset in="SourceAlpha" result="a" display="none"/>
        <feOffset in="SourceAlpha" result="a" style="visibility:hidden">
          <feOffset result="a"/>
        </feOffset>
        <feGaussianBlur in="SourceAlpha" result="a" stdDeviation="-1"/>
        <feGaussianBlur in="SourceAlpha" result="a" stdDeviation="1 b"/>
      </filter>''', many);
    fails('more than 16 before an input that is missing', '''
      <filter id="f">
        <feMerge>${'<feMergeNode in="SourceAlpha"/>' * 17}
          <feMergeNode in="none"/></feMerge>
      </filter>''', many);
    fails(
      'a filter without an end',
      '<filter><feMerge>${'<feMergeNode '
              'in="SourceAlpha"/>' * 17}</feMerge>',
      many,
    );
    passes('17 with another primitive', '''
      <filter id="f"><feFlood/>
        <feMerge>${'<feMergeNode/>' * 17}</feMerge></filter>''');
    passes('17 that the last result does not use', '''
      <filter id="f">
        <feMerge>${'<feMergeNode in="SourceAlpha"/>' * 17}</feMerge>
        <feOffset in="SourceAlpha"/>
      </filter>''');
    passes('a result that needs itself', '''
      <filter id="f">
        <feMerge result="a"><feMergeNode in="a"/><feMergeNode in="a"/></feMerge>
        <feMerge result="b"><feMergeNode in="c"/></feMerge>
        <feMerge result="c">${'<feMergeNode in="SourceAlpha"/>' * 9}
          <feMergeNode in="b"/></feMerge>
      </filter>''');
    passes('no primitive', '<filter/><filter></filter><filter> </filter>');
    passes(
      '100,000 primitives in a row',
      '<filter>${'<feOffset dx="1"/>' * 100000}'
          '<feMerge><feMergeNode/><feMergeNode/></feMerge></filter>',
    );
  });

  group('a transform', () {
    const wrong = 'a transform that is not a list of functions';
    for (final transform in [
      '',
      ' ',
      'scale(2)',
      'translate(1, 2) rotate(30),scale( .5 )',
      ' matrix(1 0 0 1 -2.5e-1 3)',
      'translate(${'1' * 1000})',
      'translate(1-1,1e-5 2)' * 1000,
    ]) {
      passes(
        transform.length > 50 ? '${transform.length} characters' : transform,
        '<g transform="$transform"/>',
      );
    }
    for (final transform in ['x', 'scale(2) x', 'scale(2', '(2)', '2)', ')(']) {
      fails(transform, '<g transform="$transform"/>', wrong);
    }
    fails('in a style', '<g style="transform:scale"/>', wrong);
    fails('of a gradient', '<linearGradient gradientTransform="a"/>', wrong);
    fails('in a clipPath', '<clipPath><path transform="a"/></clipPath>', wrong);
    fails(
      'with a long number',
      '<g transform="scale(${'1' * 2000})"/>',
      'a number of more than 1000 characters',
    );
    // `flutter_svg` does not read these.
    passes('of a hidden element', '<g transform="x" display="none"/>');
    passes('in an element that is not known', '<b><g transform="x"/></b>');
  });

  group('a color', () {
    const long = 'a color of more than 200';
    String color(int length) => 'rgb(${'1' * (length - 9)},2,3)';
    passes('of 200 characters', '<rect fill="${color(200)}"/>');
    fails('of 201 characters', '<rect fill="${color(201)}"/>', long);
    fails('in a style', '<rect style="fill:${color(201)}"/>', long);
    fails(
      'in capital letters',
      '<stop stop-color="HSL${color(201).substring(3)}"/>',
      long,
    );
    passes('of another kind', '<rect fill="url(#${'a' * 200})"/>');
  });

  group('the work', () {
    const many = 'too many elements, or draws them too many times';
    String use(String id) => '<use href="#$id"/>';
    final defs = '<defs>${path(10000, 'id="a"')}</defs>';

    passes('uses', defs + use('a') * 40);
    fails('many uses', defs + use('a') * 100, many);
    fails(
      'uses of uses',
      '$defs<g id="b">${use('a') * 10}</g>${use('b') * 10}',
      many,
    );
    fails('uses before the element', use('a') * 100 + defs, many);
    fails(
      'uses with xlink:href',
      '$defs${'<use xlink:href="#a"/>' * 100}',
      many,
    );
    fails(
      'uses in a symbol, a pattern and a mask',
      '$defs<symbol id="s">${use('a') * 25}</symbol>'
          '<pattern id="p" width="1" height="1">${use('s')}</pattern>'
          '<mask id="m"><rect fill="url(#p)"/></mask>'
          '${'<rect mask="url(#m)"/>' * 4}',
      many,
    );

    // The XML parser keeps an element until its end tag, and its attributes.
    // Just below the limit and just above it: the `svg` element counts 7.
    for (final (name, before, counted, element, each) in [
      ('elements that are not drawn', '', 0, '<x>', 5),
      ('elements that are not drawn and have no content', '', 0, '<x/>', 5),
      ('elements in a hidden one', '<g display="none">', 6, '<x>', 5),
      ('elements in a filter', '<filter id="f">', 6, '<x>', 5),
      ('hidden elements', '', 0, '<g display="none">', 6),
      ('uses of nothing', '', 0, '<use>', 5),
      ('images of nothing', '', 0, '<image>', 5),
      ('attributes', '<x', 5, ' a=""', 1),
      ('attributes in a hidden element', '<g display="none"><x', 11, ' a', 1),
      ('attributes of a group', '<g', 5, ' a', 1),
      ('attributes of a declaration', '<?xml', 0, ' a=""', 1),
      ('open elements with attributes', '', 0, '<x a b="1" c="2">', 8),
    ]) {
      final end = switch (before) {
        '<?xml' => '?>',
        _ when before.endsWith('<x') || before == '<g' => '/>',
        _ => '',
      };
      final most = (1000000 - 7 - counted) ~/ each;
      passes('$name below the limit', '$before${element * most}$end');
      fails('$name above it', '$before${element * (most + 1)}$end', many);
    }

    passes('filters in each other', filter(2) + nested(10, 'filter="url(#f)"'));
    fails(
      'many filters in each other',
      filter(2) + nested(20, 'filter="url(#f)"'),
      many,
    );
    fails(
      'filters in each other with a shape with a filter',
      filter(16) + nested(4, 'filter="url(#f)"', path(9, 'filter="url(#f)"')),
      many,
    );
    fails(
      'filters in each other, of use elements',
      '${filter(16)}<g id="a">${path(9)}</g>'
          '<g id="b"><use href="#a" filter="url(#f)"/></g>'
          '<g id="c"><use href="#b" filter="url(#f)"/></g>'
          '<g id="d"><use href="#c" filter="url(#f)"/></g>'
          '<use href="#d" filter="url(#f)"/>',
      many,
    );
    fails(
      'filters in each other, in a style',
      filter(2) + nested(20, 'style="filter: url(#f)"'),
      many,
    );
    passes(
      'filters next to each other',
      filter(16) + nested(1, 'filter="url(#f)"') * 1000,
    );

    final clip = '<clipPath id="c">${path(10000)}</clipPath>';
    passes('a clip', clip + '<rect clip-path="url(#c)"/>' * 40);
    fails(
      'a clip of many shapes',
      clip + '<rect clip-path="url(#c)"/>' * 100,
      many,
    );
    passes(
      'a large clip for each shape',
      [
        for (var i = 0; i < 20; i++)
          '${clip.replaceFirst('"c"', '"c$i"')}<rect clip-path="url(#c$i)"/>',
      ].join(),
    );
    fails(
      'a clip that makes many paths',
      '<clipPath id="c">'
          '${'<rect/><rect clip-rule="evenodd"/>' * 50}</clipPath>'
          '${nested(3, 'clip-path="url(#c)"')}',
      many,
    );
    fails(
      'uses in a clip',
      '$defs<clipPath id="c">${use('a') * 100}</clipPath>'
          '<rect clip-path="url(#c)"/>',
      many,
    );

    final gradient =
        '<linearGradient id="g">${'<stop/>' * 2000}</linearGradient>';
    passes('a gradient', gradient + '<rect fill="url(#g)"/>' * 100);
    fails(
      'a gradient of many shapes',
      gradient + '<rect fill="url(#g)"/>' * 1000,
      many,
    );
    fails(
      'a gradient that many shapes inherit',
      '$gradient<g stroke="url(#g)">${'<rect/>' * 1000}</g>',
      many,
    );
    fails(
      'a gradient in filters in each other',
      '${filter(16)}$gradient'
          '${nested(3, 'filter="url(#f)"', '<rect fill="url(#g)"/>')}',
      many,
    );
    fails(
      'a gradient with the stops of another one',
      '$gradient<radialGradient id="h" href="#g"/>'
          '${'<rect fill="url(#h)"/>' * 1000}',
      many,
    );

    fails(
      'attributes that many elements inherit',
      '<g ${[for (var i = 0; i < 4000; i++) 'a$i="1"'].join(' ')}>'
          '${'<rect/>' * 3000}</g>',
      many,
    );
    final long = 'a' * 60000;
    passes('a long value', '<text font-family="$long">a</text>');
    fails(
      'a long value that many elements inherit',
      '<g font-family="$long"><g fill="red">${'<text>a</text>' * 500}</g></g>',
      many,
    );
    fails(
      'a long value of a use element',
      '<g id="a">${'<text>a</text>' * 500}</g>'
          '<use href="#a" font-family="$long"/>',
      many,
    );
    fails(
      'a long value that is used many times',
      '<g id="a" style="font-family:$long"><text>a</text></g>${use('a') * 300}',
      many,
    );
    fails(
      'an image that is drawn many times',
      '<image id="a" href="data:image/png;base64,${'A' * 90000}"/>'
          '${use('a') * 990}',
      many,
    );
    fails(
      'a text that is drawn many times',
      '<text id="a">${'a' * 10000}</text>${use('a') * 99}',
      many,
    );

    // The parser takes the first element with an id, but leaves some out. The
    // heaviest one counts, wherever it is.
    for (final (name, light, heavy, use) in [
      (
        'group',
        '<g id="a"/>',
        '<g id="a">${'<rect/>' * 1000}</g>',
        '<use href="#a"/>',
      ),
      (
        'shape',
        '<rect id="a"/>',
        '<path id="a" d="M0 0${'h1' * 9000}"/>',
        '<use href="#a"/>',
      ),
      (
        'pattern',
        '<pattern id="a" width="1" height="1"></pattern>',
        '<pattern id="a" width="1" height="1">${'<rect/>' * 1000}</pattern>',
        '<rect fill="url(#a)"/>',
      ),
      (
        'mask',
        '<mask id="a"></mask>',
        '<mask id="a">${'<rect/>' * 1000}</mask>',
        '<rect mask="url(#a)"/>',
      ),
      (
        'clip path',
        '<clipPath id="a"></clipPath>',
        '<clipPath id="a">${'<rect/>' * 1000}</clipPath>',
        '<rect clip-path="url(#a)"/>',
      ),
      (
        'use in a clip path',
        '<rect id="b"/><clipPath id="a"><use href="#b"/></clipPath>',
        '<path id="b" d="M0 0${'h1' * 9000}"/>',
        '<rect clip-path="url(#a)"/>',
      ),
      (
        'gradient',
        '<linearGradient id="a"/>',
        '<linearGradient id="a">${'<stop/>' * 9000}</linearGradient>',
        '<rect fill="url(#a)"/>',
      ),
      (
        'gradient of a gradient',
        '<linearGradient id="a" href="#b"/><linearGradient id="b"/>',
        '<linearGradient id="b">${'<stop/>' * 9000}</linearGradient>',
        '<rect fill="url(#a)"/>',
      ),
    ]) {
      passes('uses of a light $name', light + use * 200);
      fails('uses of a heavy $name', heavy + light + use * 200, many);
      fails('its id after another $name', light + heavy + use * 200, many);
    }

    // The parser fails after 1,000 references, but follows only one here before
    // the last 200.
    fails(
      'references in an element that the parser does not take',
      '<defs><g id="a"><rect/></g><g id="b"><rect/></g>'
          '<g id="a">${'<use href="#b"/>' * 1000}</g>'
          '<g id="c">${'<rect/>' * 1000}</g></defs>'
          '<use href="#a"/>${'<use href="#c"/>' * 200}',
      many,
    );
    fails(
      'the same in a clip path',
      '<defs><g id="a"><rect/></g><g id="b"><rect/></g>'
          '<g id="a">${'<use href="#b"/>' * 1000}</g>'
          '<g id="c">${'<rect/>' * 2000}</g></defs>'
          '<clipPath id="d"><use href="#a"/>'
          '${'<use href="#c"/>' * 900}</clipPath>'
          '<rect clip-path="url(#d)"/>',
      many,
    );

    passes('50,000 shapes', '<rect/>' * 50000);
    fails('100,000 shapes', '<rect/>' * 100000, many);
    passes('a long path', path(400000));
    fails('a very long path', path(600000), many);
    fails('a path that is not drawn', '<defs>${path(600000)}</defs>', many);
    fails('elements that are not drawn', '<symbol/>' * 200000, many);
    fails('clips', '<clipPath></clipPath>' * 200000, many);
    fails('gradients', '<linearGradient/>' * 200000, many);
    fails(
      'color stops that are not used',
      '<linearGradient>${'<stop/>' * 60000}</linearGradient>' * 10,
      many,
    );
    fails('filters', '<filter></filter>' * 200000, many);
    fails(
      'the primitives of a filter',
      '<filter>${'<feOffset/>' * 200000}</filter>',
      many,
    );
    fails('attributes', '<rect a="" b="" c="" d="" e=""/>' * 60000, many);
    fails('many texts', '<text>${'a' * 60000}</text>' * 10, many);
    passes('1000 groups in each other', nested(1000, 'fill="red"'));
    passes(
      'references that need themselves',
      '<g id="a">${use('a')}${use('b')}</g><g id="b">${use('a')}</g>'
          '<mask id="m"><rect mask="url(#m)"/></mask><rect mask="url(#m)"/>'
          '<pattern id="p"><rect fill="url(#p)"/></pattern>'
          '<rect fill="url(#p)"/>'
          '<clipPath id="c"><use href="#d"/></clipPath>'
          '<use id="d" href="#e"/><use id="e" href="#d"/>'
          '<rect clip-path="url(#c)"/>'
          '<linearGradient id="g" href="#h"/><linearGradient id="h" href="#g"/>'
          '<rect fill="url(#g)"/>',
    );
    passes(
      'a large element that needs itself',
      '<g id="a">${path(10000)}${use('a')}</g>',
    );
    passes(
      'references to nothing',
      '${use('z')}<rect mask="url(#z)" clip-path="url(#z)" '
          'filter="url(#z)" fill="url(#z)"/>',
    );
    passes(
      'an element that is not drawn',
      '<symbol>${defs + use('a') * 100}</symbol>',
    );
    passes(
      'hidden elements',
      '$defs<g display="none">${use('a') * 100}</g>'
          '<g visibility="hidden">${use('a') * 100}</g>',
    );
  });

  group('an image', () {
    const shape = '<path id="a" d="M0 0h9v9z"/>';
    const use = '<use href="#a"/>';
    String svg(String content) => '<svg viewBox="0 0 9 9">$content</svg>';
    SvgNeeds needsOf(String content) =>
        checkSvgLimits(svg(content), const SvgTheme()).needs;

    /// How many paths the parser draws.
    int drawn(String content) => parseWithoutOptimizers(
      svg(content),
      warningsAsErrors: false,
    ).commands.where((command) => command.type == DrawCommandType.path).length;

    // The parser does so in three places.
    for (final (name, image) in [
      ('without a href', '<image id="a"/>'),
      ('with an empty href', '<image id="a" href=""/>'),
      (
        'of a type that is not known',
        '<image id="a" href="data:image/x;base64,AAAA"/>',
      ),
      (
        'that is an SVG',
        '<image id="a" href="data:image/svg+xml;base64,AAAA"/>',
      ),
      ('at another URL', '<image id="a" href="https://example.com/a.png"/>'),
      ('in another file', '<image id="a" href="a.png"/>'),
    ]) {
      test('$name counts as if it was not there', () {
        expect(drawn(image + shape + use), 2);
        expect(needsOf(image + shape + use), needsOf(shape + use));
        expect(
          () => needsOf('$image<g id="a">${'<rect/>' * 1000}</g>${use * 200}'),
          throwsA(isA<SvgFormatException>()),
        );
      });
    }

    // One pixel: the parser reads the size, whatever the type is.
    const data =
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAW'
        'jR9awAAAABJRU5ErkJggg==';
    for (final type in ['png', 'PNG', 'jpg', 'jpeg', 'webp', 'gif', 'bmp']) {
      test('of the type $type takes its id', () {
        final image = '<image id="a" href="data:image/$type;base64,$data"/>';
        expect(drawn(image + shape + use), 1);
        expect(needsOf(image).memory, greaterThan(0));
        expect(
          needsOf(image + shape + use).work,
          greaterThan(needsOf(shape + use).work),
        );
      });
    }
  });

  test('the error for a value that cannot be parsed is short', () {
    final svg =
        '<svg width="24" height="12">'
        '<text font-size="${'x' * 100000}">a</text></svg>';
    expect(
      () => compileSvg(utf8.encode(svg), const SvgTheme()),
      throwsA(
        isA<SvgFormatException>().having(
          (e) => e.message,
          'message',
          allOf(contains('xxxxxxxx'), hasLength(lessThan(400))),
        ),
      ),
    );
  });

  test('a text without an SVG is left to flutter_svg', () {
    for (final svg in ['', 'feMerge', '</svg><filter><feMerge></filter>']) {
      checkSvgLimits(svg, const SvgTheme());
    }
  });

  group('an XML error', () {
    for (final (name, svg) in [
      ('at the end', '<svg width="9" height="9"><path d="M0 0"/></svg><'),
      ('in an element', '<svg width="9" height="9"><path d="M0 0"</svg>'),
      ('in a hidden element', '<svg><g display="none"><x a=<</g></svg>'),
      ('in many attributes', '<svg><x${' a' * 100000}'),
    ]) {
      test('$name is found before the parsing', () {
        expect(
          () => checkSvgLimits(svg, const SvgTheme()),
          throwsA(isA<XmlException>()),
        );
        // It says where, as flutter_svg does.
        expect(
          () => compileSvg(utf8.encode(svg), const SvgTheme()),
          throwsA(
            isA<SvgFormatException>().having(
              (e) => e.message,
              'message',
              allOf(contains('XmlParserException'), contains(' at 1:')),
            ),
          ),
        );
      });
    }

    test('after the end of the parser does not matter, but the limits do', () {
      const svg = '<svg width="9" height="9"><path d="M0 0h9v9z"/></svg></x>';
      checkSvgLimits('$svg<', const SvgTheme());
      expect(
        () => checkSvgLimits(
          '$svg<path stroke-dasharray="-1"/><',
          const SvgTheme(),
        ),
        throwsA(isA<SvgFormatException>()),
      );
    });
  });
}
