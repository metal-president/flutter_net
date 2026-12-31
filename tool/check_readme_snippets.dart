// Compiles the Dart code examples of every package README.
//
// Each ```dart block of packages/<package>/README.md is written to a file
// in the package's example app and analyzed there; any analyzer error
// fails the check. A block that contains imports or top-level declarations
// is a file of its own; any other block is the body of an async function
// (with a `context` parameter in Flutter packages). A block right after the
// line `<!-- no-check -->` is skipped.
//
// Run from the repository root: dart run tool/check_readme_snippets.dart
import 'dart:io';

const _imports = {
  'net_cache': [
    "import 'dart:async';",
    "import 'dart:io';",
    "import 'package:http/http.dart' as http;",
    "import 'package:net_cache/io.dart';",
    "import 'package:net_cache/net_cache.dart';",
    "import 'package:net_cache/proxy.dart';",
    "import 'package:net_cache/testing.dart';",
  ],
  'net_http': [
    "import 'package:http/http.dart' as http;",
    "import 'package:material_ui/material_ui.dart';",
    "import 'package:net_http/net_http.dart';",
  ],
  'net_image': [
    "import 'package:http/http.dart' as http;",
    "import 'package:material_ui/material_ui.dart';",
    "import 'package:net_image/net_image.dart';",
    "import 'package:net_image/testing.dart';",
  ],
  'net_svg': [
    "import 'package:material_ui/material_ui.dart';",
    "import 'package:net_image/net_image.dart';",
    "import 'package:net_svg/net_svg.dart';",
  ],
};

final _topLevel = RegExp(
  r'^(import |export |library|part |void main|Future<void> main|'
  r'(abstract |final |base |sealed )*class |enum |typedef |extension |mixin )',
  multiLine: true,
);

/// Names that README examples use without declaring them.
const _given = {
  'net_cache': ['late final NetCache cache;'],
};

/// Files that README examples import.
const _files = {
  'net_svg': {
    'reload_none.dart': 'bool reloadOnce() => false;',
    'reload_web.dart': 'bool reloadOnce() => false;',
  },
};

Future<void> main() async {
  var failed = false;
  for (final dir in Directory('packages').listSync().whereType<Directory>()) {
    final name = dir.uri.pathSegments.where((s) => s.isNotEmpty).last;
    final readme = File('${dir.path}/README.md');
    final example = Directory('${dir.path}/example');
    final imports = _imports[name];
    if (!readme.existsSync() || !example.existsSync() || imports == null) {
      continue;
    }
    final snippets = _snippets(readme.readAsLinesSync());
    if (snippets.isEmpty) continue;
    final flutter = File('${dir.path}/pubspec.yaml')
        .readAsStringSync()
        .contains('sdk: flutter');
    final out = Directory('${example.path}/lib/readme_snippets');
    if (out.existsSync()) out.deleteSync(recursive: true);
    out.createSync(recursive: true);
    try {
      (_files[name] ?? const <String, String>{}).forEach(
        (file, code) => File('${out.path}/$file').writeAsStringSync(code),
      );
      for (final (index, (line, code)) in snippets.indexed) {
        final buffer = StringBuffer()
          ..writeln('// README.md line $line.')
          ..writeln(
            '// ignore_for_file: type=lint, unused_import, '
            'duplicate_import, unused_local_variable, dead_code',
          )
          ..writeAll(imports, '\n')
          ..writeln();
        if (_topLevel.hasMatch(code)) {
          buffer.writeln(code);
        } else {
          buffer
            ..writeAll(_given[name] ?? const <String>[], '\n')
            ..writeln()
            ..writeln(
              flutter
                  ? 'Future<void> snippet(BuildContext context) async {'
                  : 'Future<void> snippet() async {',
            )
            ..writeln(code)
            ..writeln('}');
        }
        File('${out.path}/snippet_${index + 1}.dart')
            .writeAsStringSync(buffer.toString());
      }
      final result = await Process.run('dart', [
        'analyze',
        '--no-fatal-warnings',
        out.path,
      ], runInShell: Platform.isWindows);
      final errors = '${result.stdout}'
          .split('\n')
          .where((l) => l.trimLeft().startsWith('error'))
          .toList();
      stdout.writeln(
        '$name: ${snippets.length} examples, '
        '${errors.length} errors',
      );
      if (errors.isNotEmpty || result.exitCode != 0) {
        failed = true;
        stdout.writeln(result.stdout);
        stderr.writeln(result.stderr);
      }
    } finally {
      out.deleteSync(recursive: true);
    }
  }
  if (failed) exitCode = 1;
}

/// The ```dart blocks of [lines], with their first line number.
List<(int, String)> _snippets(List<String> lines) {
  final result = <(int, String)>[];
  for (var i = 0; i < lines.length; i++) {
    if (lines[i].trim() != '```dart') continue;
    final skip = i > 0 && lines[i - 1].trim() == '<!-- no-check -->';
    final start = i + 1;
    final code = <String>[];
    for (i = start; i < lines.length && lines[i].trim() != '```'; i++) {
      code.add(lines[i]);
    }
    if (!skip) result.add((start + 1, code.join('\n')));
  }
  return result;
}
