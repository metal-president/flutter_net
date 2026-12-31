// Compiles the web worker of net_svg, which parses SVG files on the web.
//
// Writes `svg_worker.js` and the licenses of the code in it next to
// packages/net_svg/lib/src/worker/svg_worker.dart. The result only depends
// on that code, on the Dart version and on pubspec.lock, so that CI can
// compile it again and compare:
//
//     dart run tool/build_svg_worker.dart          (writes the files)
//     dart run tool/build_svg_worker.dart --check  (fails when they differ)
//
// Run from the repository root, with the Flutter version of .fvmrc.
import 'dart:convert';
import 'dart:io';

const _folder = 'packages/net_svg/lib/src/worker';

Future<void> main(List<String> arguments) async {
  final build = Directory.systemTemp.createTempSync('svg_worker');
  try {
    final script = File('${build.path}/svg_worker.js');
    final result = await Process.run(Platform.resolvedExecutable, [
      'compile',
      'js',
      '-O2',
      '--no-source-maps',
      '-o',
      script.path,
      '$_folder/svg_worker.dart',
    ]);
    if (result.exitCode != 0) {
      stderr.writeln('${result.stdout}${result.stderr}');
      exitCode = 1;
      return;
    }
    final files = {
      'svg_worker.js': script.readAsStringSync(),
      'svg_worker_licenses.txt': _licenses(
        // The files that were compiled, one `file:` URL in each line.
        File('${script.path}.deps').readAsLinesSync(),
      ),
    };
    var isCurrent = true;
    files.forEach((name, content) {
      final file = File('$_folder/$name');
      if (arguments.contains('--check')) {
        // Git can change the ends of the lines on Windows.
        final current = file.existsSync()
            ? file.readAsStringSync().replaceAll('\r\n', '\n')
            : null;
        if (current == content) return;
        isCurrent = false;
        stderr.writeln('$_folder/$name is not what its source compiles to.');
      } else {
        file.writeAsStringSync(content);
        stdout.writeln('Wrote $_folder/$name (${content.length} characters)');
      }
    });
    if (!isCurrent) {
      stderr.writeln('Run: dart run tool/build_svg_worker.dart');
      exitCode = 1;
      return;
    }
  } finally {
    build.deleteSync(recursive: true);
  }
}

/// The licenses of the Dart SDK and of the packages that [sources] are in.
String _licenses(List<String> sources) {
  final config = jsonDecode(
    File('.dart_tool/package_config.json').readAsStringSync(),
  ) as Map<String, Object?>;
  final sdk = File(Platform.resolvedExecutable).parent.parent.uri;
  final licenses = <String, String>{
    'Dart SDK': File.fromUri(sdk.resolve('LICENSE')).readAsStringSync(),
  };
  for (final package in config['packages']! as List<Object?>) {
    package as Map<String, Object?>;
    final name = package['name']! as String;
    final root = Directory('.dart_tool').absolute.uri
        .resolve('${package['rootUri']! as String}/');
    if (name != 'net_svg' &&
        sources.any((source) => source.startsWith('$root'))) {
      licenses[name] = File.fromUri(root.resolve('LICENSE')).readAsStringSync();
    }
  }
  final names = licenses.keys.toList()..sort();
  return [
    'svg_worker.js contains compiled code of these projects.\n',
    for (final name in names)
      '${'-' * 80}\n$name\n\n${licenses[name]!.trim()}\n',
  ].join('\n').replaceAll('\r\n', '\n');
}
