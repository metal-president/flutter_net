import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:net_svg/src/compile_svg.dart';
import 'package:net_svg/src/svg_exception.dart';
import 'package:net_svg/src/svg_layout.dart';
import 'package:net_svg/src/svg_output.dart';
import 'package:net_svg/src/svg_sample.dart';
import 'package:vector_graphics_codec/vector_graphics_codec.dart';
import 'package:vector_graphics_compiler/vector_graphics_compiler.dart'
    show SvgTheme;

const _codec = VectorGraphicsCodec();

/// The bytes that [write] writes, without the start of the format.
List<int> _bytes(void Function(VectorGraphicsBuffer buffer) write) {
  final buffer = VectorGraphicsBuffer();
  write(buffer);
  return Uint8List.sublistView(buffer.done()).sublist(5);
}

final _path = _bytes(
  (buffer) => _codec.writePath(buffer, Uint8List(0), Float32List(0), 0),
).sublist(0, 12);

/// A compiled SVG with these [parts].
Uint8List _svg(List<List<int>> parts) {
  final bytes = Uint8List.sublistView(VectorGraphicsBuffer().done()).toList();
  for (final part in parts) {
    bytes.addAll(part);
    // The numbers of a path start at a multiple of 4.
    while (part == _path && bytes.length % 4 > 0) {
      bytes.add(0);
    }
  }
  return Uint8List.fromList(bytes);
}

Matcher failsWith(String message) => throwsA(
  isA<SvgFormatException>().having(
    (error) => error.message,
    'message',
    contains(message),
  ),
);

void main() {
  final size = _bytes((buffer) => _codec.writeSize(buffer, 9, 9));
  final image = _bytes(
    (buffer) => _codec.writeImage(buffer, 0, Uint8List.fromList([1, 2])),
  );
  final fill = _bytes((buffer) => _codec.writeFill(buffer, 0, 3));
  final blur = _bytes((buffer) {
    _codec.writePaintBlur(buffer, _codec.writeFill(buffer, 0, 3), 1, 1);
  }).sublist(fill.length);
  final next = _bytes((buffer) {
    _codec
      ..writeFill(buffer, 0, 3)
      ..writeFill(buffer, 0, 3);
  }).sublist(fill.length);
  final place = _bytes(
    (buffer) => _codec.writeTextPosition(buffer, 1, 1, null, null, true, null),
  );
  final text = _bytes(
    (buffer) => _codec.writeTextConfig(
      buffer: buffer,
      text: 'text',
      fontFamily: 'font',
      xAnchorMultiplier: 0,
      fontWeight: 3,
      fontSize: 9,
      decoration: 0,
      decorationStyle: 0,
      decorationColor: 0,
    ),
  );
  // The first command has a mark of one byte before it.
  final marked = _bytes((buffer) => _codec.writeDrawPath(buffer, 0, 0, null));
  final mark = marked.sublist(0, 1);
  final draw = marked.sublist(1);

  void passes(String name, List<List<int>> parts) =>
      test(name, () => countOutput(_svg(parts)));

  void fails(String name, List<List<int>> parts) => test(name, () {
    for (final isTrusted in [false, true]) {
      expect(
        () => countOutput(_svg(parts), isTrusted: isTrusted),
        failsWith('cannot check'),
      );
    }
  });

  passes('in order', [
    ...[size, image, fill, blur, _path, place, text, mark, draw, draw],
  ]);
  passes('without commands', [size, fill, _path]);

  group('is refused:', () {
    fails('without a size', [fill, _path, mark, draw]);
    fails('with two sizes', [size, size]);
    fails('a size at the end', [fill, size]);
    fails('an image after a paint', [size, fill, image]);
    fails('a paint after a path', [size, _path, fill]);
    fails('a blur after a path', [size, fill, _path, blur]);
    fails('a blur of a paint that is not the last', [size, fill, next, blur]);
    fails('a path after a text position', [size, place, _path]);
    fails('a text position after a text', [size, text, place]);
    for (final (name, part) in [
      ('a size', size),
      ('an image', image),
      ('a paint', fill),
      ('a path', _path),
      ('a text position', place),
      ('a text', text),
    ]) {
      fails('$name after a command', [size, mark, _command, part]);
    }
    fails('a command without the mark', [size, fill, _path, draw]);
    fails('a command before the mark', [size, fill, _path, draw, mark, draw]);
    fails('a second mark', [size, fill, _path, mark, draw, mark, draw]);
    fails('a mark without a command', [size, fill, _path, mark]);
  });

  group('a command for what is not there is refused:', () {
    void missing(
      String name,
      List<List<int>> parts,
      void Function(VectorGraphicsBuffer buffer) command,
    ) => fails(name, [size, ...parts, _bytes(command)]);

    missing('a path', [
      fill,
    ], (buffer) => _codec.writeDrawPath(buffer, 0, 0, null));
    missing('the next path', [
      fill,
      _path,
    ], (buffer) => _codec.writeDrawPath(buffer, 1, 0, null));
    missing('a paint', [
      _path,
    ], (buffer) => _codec.writeDrawPath(buffer, 0, 0, null));
    missing('a pattern', [
      fill,
      _path,
    ], (buffer) => _codec.writeDrawPath(buffer, 0, 0, 0));
    missing('the path of a clip', [], (buffer) {
      _codec.writeClipPath(buffer, 0);
    });
    missing('the paint of a layer', [], (buffer) {
      _codec.writeSaveLayer(buffer, 0);
    });
    missing('a text position', [], (buffer) {
      _codec.writeUpdateTextPosition(buffer, 0);
    });
    missing('a text', [
      fill,
    ], (buffer) => _codec.writeDrawText(buffer, 0, 0, null, null));
    missing('the paint of a text', [
      fill,
      text,
    ], (buffer) => _codec.writeDrawText(buffer, 0, 1, null, null));
    missing('the paint of the line of a text', [
      fill,
      text,
    ], (buffer) => _codec.writeDrawText(buffer, 0, 0, 1, null));
    missing('the pattern of a text', [
      fill,
      text,
    ], (buffer) => _codec.writeDrawText(buffer, 0, 0, null, 0));
    missing('an image', [], (buffer) {
      _codec.writeDrawImage(buffer, 0, 0, 0, 1, 1, null);
    });
    fails('the gradient of a paint', [
      size,
      _bytes((buffer) => _codec.writeFill(buffer, 0, 3, 0)),
    ]);
    fails('the paint of a blur', [size, blur]);
  });

  test('the bytes of another version of the format are not checked', () {
    final data = ByteData(99)..setUint8(4, 2);
    SvgLayout(data)
      ..add(SvgRecord.size, 9)
      ..add(SvgRecord.command, 1)
      ..end();
    // The order is.
    final layout = SvgLayout(data)
      ..add(SvgRecord.size, 9)
      ..add(SvgRecord.path, 9, 0);
    expect(() => layout.add(SvgRecord.paint, 9, 0), failsWith('cannot check'));
    expect(() => layout.use(SvgRecord.path, 1), failsWith('cannot check'));
  });

  group('tells whether the reason is the SVG:', () {
    // Also when the codec does not get as far as the check.
    final refused = {
      'a part that is not in its place': _svg([size, fill, size]),
      'an end that is missing': _svg([size]).sublist(0, 9),
      'an unknown part': _svg([
        size,
        [99],
      ]),
      'another version of the format': _svg([size])..[4] = 2,
    };
    for (final MapEntry(key: name, value: compiled) in refused.entries) {
      test(name, () {
        addTearDown(() => debugSample = null);
        for (final isTrusted in [false, true]) {
          void count() => countOutput(compiled, isTrusted: isTrusted);
          debugSample = null;
          expect(count, failsWith('The SVG has a part that this version'));
          // Not for this SVG only: one with all kinds of parts fails too.
          for (final sample in refused.values) {
            debugSample = sample;
            expect(count, failsWith('the reason is not this SVG'));
          }
        }
      });
    }

    test('not for one that is past a limit', () {
      addTearDown(() => debugSample = null);
      debugSample = Uint8List(0);
      final many = _svg([
        size,
        _bytes((buffer) => _codec.writeFill(buffer, 0, 0)),
        mark,
        for (var i = 0; i < 17; i++) _saveLayer,
      ]);
      expect(() => countOutput(many), failsWith('layers in each other'));
    });
  });

  test('an SVG with all kinds of parts is as expected', () {
    countOutput(compileSvg(utf8.encode(sampleSvg), const SvgTheme()));
  });
}

final _command = _bytes(_codec.writeMask).sublist(1);

final _saveLayer = _bytes((buffer) => _codec.writeSaveLayer(buffer, 0))
    .sublist(1);
