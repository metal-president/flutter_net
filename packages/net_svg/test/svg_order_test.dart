import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:net_svg/net_svg.dart';
import 'package:net_svg/src/compile_svg.dart';
import 'package:net_svg/src/svg_limits.dart';
import 'package:net_svg/src/svg_sample.dart';
import 'package:vector_graphics_codec/vector_graphics_codec.dart';
import 'package:vector_graphics_compiler/vector_graphics_compiler.dart';

import 'random_drawing.dart';
import 'random_svg.dart';

/// Keeps every command with all of its values.
class _Read implements VectorGraphicsCodecListener {
  final commands = <String>[];

  @override
  void noSuchMethod(Invocation invocation) {
    final name = '${invocation.memberName}'.split('"')[1];
    final named = invocation.namedArguments;
    commands.add(
      _command(name, [
        ...invocation.positionalArguments,
        if (name == 'onPaintObject') ...[
          named[#color],
          named[#strokeCap],
          named[#strokeJoin],
          named[#blendMode],
          named[#strokeMiterLimit],
          named[#strokeWidth],
          named[#paintStyle],
          named[#id],
          named[#shaderId],
        ],
      ]),
    );
  }
}

String _command(String name, List<Object?> values) => '$name $values';

/// [value] with 32 bits, as it is written.
double _float(double value) => (Float32List(1)..[0] = value)[0];

/// A place of a text, or null, which is written as what is not a number.
double? _place(double? value) =>
    value == null || value.isNaN ? null : _float(value);

/// What the codec must write for [svg], in its order.
Iterable<String> _commandsOf(VectorInstructions svg) sync* {
  yield _command('onSize', [_float(svg.width), _float(svg.height)]);
  for (final (id, image) in svg.images.indexed) {
    yield _command('onImage', [id, image.format, image.data]);
  }
  final gradients = <Gradient, int>{};
  var gradientId = 0;
  for (final paint in svg.paints) {
    for (final gradient in [?paint.fill?.shader, ?paint.stroke?.shader]) {
      final colors = [
        for (final color in gradient.colors!) color.value.toSigned(32),
      ];
      final offsets = gradient.offsets!.map(_float).toList();
      final mode = gradient.tileMode!.index;
      gradients[gradient] = gradientId;
      yield switch (gradient) {
        LinearGradient(:final from, :final to) => _command('onLinearGradient', [
          ...[from.x, from.y, to.x, to.y].map(_float),
          ...[colors, offsets, mode, gradientId],
        ]),
        RadialGradient(:final center, :final radius, :final focalPoint) =>
          _command('onRadialGradient', [
            ...[center.x, center.y, radius].map(_float),
            if (focalPoint != null)
              ...[focalPoint.x, focalPoint.y].map(_float)
            else ...[
              null,
              null,
            ],
            ...[colors, offsets],
            if (gradient.transform == AffineMatrix.identity)
              null
            else
              gradient.transform?.toMatrix4(),
            ...[mode, gradientId],
          ]),
        _ => throw StateError('$gradient'),
      };
      gradientId++;
    }
  }
  final fills = <int, int>{};
  final strokes = <int, int>{};
  var paintId = 0;
  for (final (i, paint) in svg.paints.indexed) {
    final blend = paint.blendMode.index;
    final blur = (paint.filterBlurX ?? paint.filterBlurY) == null
        ? null
        : [paint.filterBlurX ?? 0.0, paint.filterBlurY ?? 0.0].map(_float);
    if (paint.fill case final fill?) {
      yield _command('onPaintObject', [
        ...[fill.color.value, null, null, blend, null, null, 0, paintId],
        gradients[fill.shader],
      ]);
      if (blur != null) yield _command('onPaintBlur', [paintId, ...blur]);
      fills[i] = paintId++;
    }
    if (paint.stroke case final stroke?) {
      yield _command('onPaintObject', [
        stroke.color.value,
        stroke.cap?.index ?? 0,
        stroke.join?.index ?? 0,
        blend,
        _float(stroke.miterLimit ?? 4),
        _float(stroke.width ?? 1),
        1,
        paintId,
        gradients[stroke.shader],
      ]);
      if (blur != null) yield _command('onPaintBlur', [paintId, ...blur]);
      strokes[i] = paintId++;
    }
  }
  for (final (id, path) in svg.paths.indexed) {
    yield _command('onPathStart', [id, path.fillType.index]);
    for (final command in path.commands) {
      yield switch (command) {
        MoveToCommand(:final x, :final y) => _command('onPathMoveTo', [
          ...[x, y].map(_float),
        ]),
        LineToCommand(:final x, :final y) => _command('onPathLineTo', [
          ...[x, y].map(_float),
        ]),
        CubicToCommand(
          :final x1,
          :final y1,
          :final x2,
          :final y2,
          :final x3,
          :final y3,
        ) =>
          _command('onPathCubicTo', [
            ...[x1, y1, x2, y2, x3, y3].map(_float),
          ]),
        _ => _command('onPathClose', const []),
      };
    }
    yield _command('onPathFinished', const []);
  }
  for (final (id, place) in svg.textPositions.indexed) {
    yield _command('onTextPosition', [
      id,
      ...[place.x, place.y, place.dx, place.dy].map(_place),
      ...[place.reset, place.transform?.toMatrix4()],
    ]);
  }
  for (final (id, text) in svg.text.indexed) {
    final family = text.fontFamily ?? '';
    yield _command('onTextConfig', [
      ...[text.text, if (family.isEmpty) null else family],
      ...[_float(text.xAnchorMultiplier), text.fontWeight.index],
      ...[_float(text.fontSize), text.decoration.mask],
      ...[text.decorationStyle.index, text.decorationColor.value, id],
    ]);
  }
  var patternId = 0;
  for (final command in svg.commands) {
    final object = command.objectId;
    final fill = fills[command.paintId];
    final stroke = strokes[command.paintId];
    switch (command.type) {
      case DrawCommandType.path:
        for (final paint in [?fill, ?stroke]) {
          yield _command('onDrawPath', [object, paint, command.patternId]);
        }
      case DrawCommandType.vertices:
        yield _command('onDrawVertices', const []);
      case DrawCommandType.saveLayer:
        yield _command('onSaveLayer', [fill]);
      case DrawCommandType.restore:
        yield _command('onRestoreLayer', const []);
      case DrawCommandType.clip:
        yield _command('onClipPath', [object]);
      case DrawCommandType.mask:
        yield _command('onMask', const []);
      case DrawCommandType.text:
        yield _command('onDrawText', [object, fill, stroke, command.patternId]);
      case DrawCommandType.image:
        final image = svg.drawImages[object!];
        final rect = image.rect;
        yield _command('onDrawImage', [
          image.id,
          ...[rect.left, rect.top, rect.width, rect.height].map(_float),
          image.transform?.toMatrix4(),
        ]);
      case DrawCommandType.pattern:
        final data = svg.patternData[command.patternDataId!];
        yield _command('onPatternStart', [
          patternId++,
          ...[data.x, data.y, data.width, data.height].map(_float),
          data.transform.toMatrix4(),
        ]);
      case DrawCommandType.textPosition:
        yield _command('onUpdateTextPosition', [object]);
    }
  }
}

/// Compiles [svg], reads the result, and expects the commands of the parsed
/// SVG, as many and in the same order. Gives them back.
List<String> _check(String svg, {Object? reason}) {
  final data = ByteData.sublistView(
    compileSvg(utf8.encode(svg), const SvgTheme()),
  );
  final read = _Read();
  const codec = VectorGraphicsCodec();
  final response = codec.decode(data, read);
  // It stops once after the images.
  if (!response.complete) codec.decode(data, read, response: response);
  // One with a long dash array is drawn with a shorter one.
  final drawn = checkSvgLimits(svg, const SvgTheme()).dashed?.drawn ?? svg;
  final expected = _commandsOf(parseWithoutOptimizers(drawn)).toList();
  for (final (i, command) in expected.indexed) {
    if (i < read.commands.length && read.commands[i] == command) continue;
    fail('Command $i is not the one of the SVG: $reason');
  }
  expect(read.commands, hasLength(expected.length), reason: '$reason');
  return read.commands;
}

String _tspan(String content, [String around = 'text']) =>
    '<$around><tspan>$content</tspan></$around>';

String _hidden(String stops) =>
    '<linearGradient id="a"><stop/>$stops</linearGradient>'
    '<rect width="9" height="9" fill="url(#a)"/>';

void main() {
  String svg(String content) =>
      '<svg xmlns="http://www.w3.org/2000/svg" '
      'xmlns:xlink="http://www.w3.org/1999/xlink" viewBox="0 0 100 100">'
      '$content</svg>';

  test('all kinds of commands are read as they were written', () {
    final commands = _check(sampleSvg);
    // Without `onDrawVertices`, which the compiler does not write.
    final kinds = {for (final command in commands) command.split(' ').first};
    expect(kinds, hasLength(23));
  });

  // The compiled SVG has 16 bits for the length of a text, of a font name and
  // of the colors of a gradient. What is counted before the parsing must never
  // be less than what is written. The number is how often a form can have what
  // it repeats: it is written as a whole then, and refused with one more.
  void fits(String limit, List<(String, int, String Function(int))> forms) {
    for (final (name, most, form) in forms) {
      test('$name, $most times', () {
        _check(svg(form(most)));
        expect(
          () => checkSvgLimits(svg(form(most + 1)), const SvgTheme()),
          throwsA(
            isA<SvgFormatException>().having(
              (error) => error.message,
              'message',
              contains(limit),
            ),
          ),
        );
      });
    }
  }

  group('the longest text that fits:', () {
    // Each can get a space before it.
    fits('a text of more than 65535 bytes', [
      ('a letter', 65534, (n) => '<text>${'a' * n}</text>'),
      ('a letter of 3 bytes', 21844, (n) => '<text>${'\u3042' * n}</text>'),
      ('an emoji', 16383, (n) => '<text>${'\u{1f600}' * n}</text>'),
      ('an entity', 65534, (n) => '<text>${'&lt;' * n}</text>'),
      ('a decimal reference', 65534, (n) => '<text>${'&#97;' * n}</text>'),
      ('a hexadecimal one', 21844, (n) => '<text>${'&#x3042;' * n}</text>'),
      ('CDATA', 65534, (n) => '<text><![CDATA[${'<' * n}]]></text>'),
      (
        'CDATA after a text',
        21844,
        (n) => '<text>a <![CDATA[${'\u3042' * n}]]> b</text>',
      ),
      ('a letter in a tspan', 65534, (n) => _tspan('a' * n)),
      ('a letter in two', 65534, (n) => _tspan(_tspan('a' * n, 'tspan'))),
      (
        'a letter after a tspan and a space',
        65534,
        (n) => '<text>a<tspan>b</tspan> ${'a' * n}</text>',
      ),
      (
        'a letter in a tspan after a space',
        65534,
        (n) => '<text>a <tspan>${'a' * n}</tspan></text>',
      ),
      (
        'a letter with a place',
        65534,
        (n) => '<text x="1" y="2">${'a' * n}</text>',
      ),
      (
        'a letter in a shape in a text',
        65534,
        (n) => '<text><path>${'a' * n}</path></text>',
      ),
      // Less is written than counted: spaces are put together, and the ends of
      // lines left out.
      ('spaces', 21845, (n) => '<text>${'a  ' * n}</text>'),
      ('ends of lines', 32767, (n) => '<text>${'a\n' * n}</text>'),
      ('tabs', 32767, (n) => '<text>${'a\t' * n}</text>'),
      (
        'spaces that are kept in a browser',
        21845,
        (n) => '<text xml:space="preserve">${'a  ' * n}</text>',
      ),
      // A letter with more bytes as a capital. It is written as it is.
      (
        'capitals from a style',
        32767,
        (n) => '<text style="text-transform:uppercase">${'\u0149' * n}</text>',
      ),
    ]);
  });

  group('the longest font name that fits:', () {
    const text = '<text>a</text>';
    fits('a font-family of more than 65535 bytes', [
      ('an attribute', 65535, (n) => '<text font-family="${'a' * n}">a</text>'),
      (
        'a letter of 3 bytes',
        21845,
        (n) => '<text font-family="${'\u3042' * n}">a</text>',
      ),
      (
        'an entity',
        65535,
        (n) => '<text font-family="${'&amp;' * n}">a</text>',
      ),
      (
        'a style',
        65535,
        (n) => '<text style="fill:red; font-family : ${'a' * n}">a</text>',
      ),
      (
        'a style after an attribute',
        65535,
        (n) => '<text font-family="b" style="font-family:${'a' * n}">a</text>',
      ),
      (
        'a prefix',
        65535,
        (n) => '<text xlink:font-family="${'a' * n}">a</text>',
      ),
      ('of a group', 65535, (n) => '<g font-family="${'a' * n}">$text</g>'),
      (
        'of the style of a group',
        65535,
        (n) => '<g style="font-family:${'a' * n}"><g>$text</g></g>',
      ),
      (
        'of a group, said again',
        65535,
        (n) =>
            '<g font-family="${'a' * n}">'
            '<text font-family="inherit">a</text></g>',
      ),
      (
        'of the text of a tspan',
        65535,
        (n) =>
            '<text font-family="${'a' * n}"><tspan font-size="9">a</tspan>'
            '</text>',
      ),
      (
        'of a use',
        65535,
        (n) =>
            '<defs><text id="t">a</text></defs>'
            '<use xlink:href="#t" font-family="${'a' * n}"/>',
      ),
    ]);
  });

  for (final kind in ['linearGradient', 'radialGradient']) {
    group('the most colors that fit in a $kind:', () {
      const shape = '<rect width="9" height="9" fill="url(#a)"/>';
      String gradient(String content) => '<$kind id="a">$content</$kind>$shape';
      final other = kind == 'linearGradient'
          ? 'radialGradient'
          : 'linearGradient';
      fits('a gradient with more than 65535 color stops', [
        ('a stop', 65535, (n) => gradient('<stop/>' * n)),
        ('a stop with an end', 65535, (n) => gradient('<stop></stop>' * n)),
        // Every start tag is a color for the parser.
        ('another element', 65535, (n) => gradient('<g/>' * n)),
        ('one that it does not know', 65535, (n) => gradient('<b/>' * n)),
        ('one with a prefix', 65535, (n) => gradient('<xlink:b/>' * n)),
        ('one in each other', 65535, (n) => gradient('<b>' * n + '</b>' * n)),
        ('one in a stop', 32767, (n) => gradient('<stop><b/></stop>' * n)),
        (
          'one after two stops',
          65533,
          (n) => gradient('<stop/><stop/>${'<b/>' * n}'),
        ),
        (
          'a stop of another gradient',
          65535,
          (n) =>
              '<$other id="b">${'<stop/>' * n}</$other>'
              '<$kind id="a" xlink:href="#b"/>$shape',
        ),
        (
          'a stop of a later one',
          65535,
          (n) =>
              '<$kind id="a" href="#b"/>'
              '<$kind id="b">${'<stop/>' * n}</$kind>$shape',
        ),
        (
          'a stop, and those of another gradient',
          65535,
          (n) =>
              '<$other id="b"><stop/><stop/></$other>'
              '<$kind id="a" href="#b">${'<stop/>' * n}</$kind>$shape',
        ),
      ]);
    });
  }

  group('a long value that is not written:', () {
    final long = 'a' * 70000;
    for (final (name, content) in [
      for (final element in ['title', 'desc', 'style', 'script', 'textPath'])
        ('$element in a text', '<text>a<$element>$long</$element> b</text>'),
      ('a link in a text', '<text>a<a>$long</a> b</text>'),
      ('a hidden tspan', '<text>a<tspan display="none">$long</tspan></text>'),
      ('a text in a symbol', '<symbol id="s">$long</symbol><text>a</text>'),
      ('a comment in a text', '<text>a<!-- $long --> b</text>'),
      (
        'a font of a style sheet',
        '<style>text{font-family:$long}</style><text>a</text>',
      ),
      ('a font shorthand', '<text style="font:9px $long">a</text>'),
      ('hidden colors', _hidden('<stop display="none"/>' * 70000)),
    ]) {
      test(name, () {
        for (final command in _check(svg(content))) {
          expect(command.length, lessThan(1000));
        }
      });
    }
  });

  test('random SVG files', () {
    var drawn = 0;
    for (var seed = 0; seed < 60; seed++) {
      for (final svg in [RandomSvg(seed).next(), RandomDrawing(seed).file(3)]) {
        try {
          compileSvg(utf8.encode(svg), const SvgTheme());
        } on SvgFormatException {
          continue;
        }
        drawn++;
        _check(svg, reason: 'seed $seed');
      }
    }
    expect(drawn, greaterThan(60));
  });
}
