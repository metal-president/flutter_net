@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// The source of [path] in the version of [package] that the tests run with.
String _sourceOf(String package, String path) {
  var folder = Directory.current;
  File config() => File('${folder.path}/.dart_tool/package_config.json');
  while (!config().existsSync()) {
    expect(folder.path, isNot(folder.parent.path), reason: 'No packages');
    folder = folder.parent;
  }
  final json = jsonDecode(config().readAsStringSync()) as Map<String, Object?>;
  final root = (json['packages']! as List<Object?>)
      .cast<Map<String, Object?>>()
      .firstWhere((entry) => entry['name'] == package)['rootUri']!;
  final uri = config().uri.resolve('$root/').resolve('lib/$path');
  return File.fromUri(uri).readAsStringSync();
}

// `svg_layout.dart` knows every byte of the format, `svg_output.dart` every
// command, and `svg_limits.dart` every element. When a test here fails, a new
// version of `vector_graphics_codec` or `vector_graphics_compiler` has others:
// correct these files and the table in `docs/development.md`, then this one.
void main() {
  test('the format has no other tags and fields', () {
    final source = _sourceOf(
      'vector_graphics_codec',
      'vector_graphics_codec.dart',
    );
    String numbers(String name) => [
      for (final match in RegExp(
        'static const int (?:$name) = (\\S+);',
      ).allMatches(source))
        match[1]!,
    ].join(' ');
    expect(
      numbers(r'_\w*[tT]ag\w*'),
      '27 28 29 30 31 37 38 39 40 41 42 43 44 45 46 47 48 49 50 51 52 53',
    );
    expect(numbers('_version'), '1');
    expect(numbers('kMaxId'), '65535');

    // The order of all.
    expect(
      RegExp(
        r'enum _CurrentSection {(.*?)}',
        dotAll: true,
      ).firstMatch(source)![1]!.split(RegExp(r'\W+')).join(' ').trim(),
      'size images shaders paints paths textPositions text commands',
    );

    // What is written for each, and how a list of numbers is aligned.
    final writers = <String, String>{
      for (final match in RegExp(
        r'^  (?:void|int) (_?write\w+|_put\w+List|_addCommandsTag)\(.*?^  }$',
        multiLine: true,
        dotAll: true,
      ).allMatches(source))
        match[1]!: [
          for (final part in RegExp(
            r'_put(\w+)\(|(_writeTransform|_addCommandsTag|_alignTo\(\d\))',
          ).allMatches(match[0]!.split('{\n').skip(1).join('{\n')))
            part[1] ?? part[2]!,
        ].join(' '),
    };
    expect(writers, {
      'writeSize': 'Uint8 Float32 Float32',
      'writeDrawPath': '_addCommandsTag Uint8 Uint16 Uint16 Uint16',
      'writeDrawVertices':
          '_addCommandsTag Uint8 Uint16 Uint16 Float32List Uint16 '
          'Uint16List Uint16',
      'writeFill': 'Uint8 Uint32 Uint8 Uint16 Uint16',
      'writeLinearGradient':
          'Uint8 Uint16 Float32 Float32 Float32 Float32 Uint16 '
          'Int32List Uint16 Uint16 Float32List Uint8',
      'writeRadialGradient':
          'Uint8 Uint16 Float32 Float32 Float32 Uint8 Float32 Float32 '
          'Uint8 Uint16 Int32List Uint16 Float32List Uint16 '
          '_writeTransform Uint8',
      'writeStroke':
          'Uint8 Uint32 Uint8 Uint8 Uint8 Float32 Float32 Uint16 Uint16',
      'writeSaveLayer': '_addCommandsTag Uint8 Uint16',
      'writeRestoreLayer': '_addCommandsTag Uint8',
      'writeTextConfig':
          'Uint8 Uint16 Float32 Float32 Uint8 Uint8 Uint8 Uint32 '
          'Uint16 Uint8List Uint16 Uint16 Uint8List',
      'writeDrawText': '_addCommandsTag Uint8 Uint16 Uint16 Uint16 Uint16',
      'writeTextPosition':
          'Uint8 Uint16 Float32 Float32 Float32 Float32 Uint8 '
          '_writeTransform',
      'writeUpdateTextPosition': '_addCommandsTag Uint8 Uint16',
      'writeClipPath': '_addCommandsTag Uint8 Uint16',
      'writeMask': '_addCommandsTag Uint8',
      'writePattern':
          'Uint8 Uint16 Float32 Float32 Float32 Float32 _writeTransform',
      'writePath':
          'Uint8 Uint8 Uint16 Uint32 Uint8List Uint32 Uint16List '
          'Float32List',
      'writeImage': 'Uint8 Uint16 Uint8 Uint32 Uint8List',
      'writeDrawImage':
          '_addCommandsTag Uint8 Uint16 Float32 Float32 Float32 '
          'Float32 _writeTransform',
      'writePaintBlur': 'Uint8 Uint16 Float32 Float32',
      '_addCommandsTag': 'Uint8',
      '_writeTransform': 'Uint8 Float64List Uint8',
      '_putInt32List': '_alignTo(4)',
      '_putUint8List': '',
      '_putUint16List': '_alignTo(2)',
      '_putFloat32List': '_alignTo(4)',
      '_putFloat64List': '_alignTo(8)',
    });
  });

  test('the parser has no other elements', () {
    final source = _sourceOf('vector_graphics_compiler', 'src/svg/parser.dart');
    String elements(String map) => [
      for (final match in RegExp(
        "^  '(\\w+)': ",
        multiLine: true,
      ).allMatches(source.split('$map = <').last.split('};').first))
        match[1]!,
    ].join(' ');
    expect(
      elements('_svgElementParsers'),
      'svg g a use symbol mask pattern radialGradient linearGradient clipPath '
      'image text tspan filter',
    );
    expect(
      elements('_svgPathFuncs'),
      'circle path rect polygon polyline ellipse line',
    );
  });
}
