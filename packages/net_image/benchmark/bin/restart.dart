// Measures the time to show 12 images from the disk cache after a restart
// (lib/restart.dart), with the desktop app built in profile mode: each run
// is a new process of the app. For each kind of picture, first runs from a
// fake network, each in an empty store (the last one leaves it filled),
// then the runs after a restart.
//
//     flutter build linux --profile
//     dart run bin/restart.dart \
//         --app build/linux/x64/profile/bundle/net_image_benchmark \
//         [--runs 15] [--quick] [--json restart.json]
//
// Without a display (a server, CI), start it under a virtual display:
// `xvfb-run -a -s "-screen 0 1280x1024x24" dart run bin/restart.dart ...`. The
// results are medians over the runs, in the JSON format of the other
// benchmarks, which bin/compare.dart of the net_cache benchmarks reads.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:net_image_benchmark/pictures.dart';

const _variable = 'NET_IMAGE_RESTART_BENCHMARK';
const _prefix = 'NET_IMAGE_RESTART_RESULT ';

Future<void> main(List<String> args) async {
  String? option(String name) {
    final i = args.indexOf(name);
    return i >= 0 && i + 1 < args.length ? args[i + 1] : null;
  }

  final app = option('--app');
  if (app == null) {
    stderr.writeln(
      'usage: restart.dart --app <built app> [--runs <n>] [--quick] '
      '[--json <out.json>]',
    );
    exitCode = 64;
    return;
  }
  final quick = args.contains('--quick');
  final runs = int.parse(option('--runs') ?? (quick ? '5' : '15'));
  final jsonPath = option('--json');
  final root = await Directory.systemTemp.createTemp('net_image_restart');
  final results = <Map<String, Object?>>[];
  Map<String, Object?>? system;
  void report(String name, double value) {
    final result = {'name': name, 'value': value, 'unit': 'ms'};
    results.add(result);
    stdout.writeln('${name.padRight(86)} ${_format(value).padLeft(8)} ms');
  }

  try {
    for (final kind in RestartImages.values) {
      final description = kind.description;
      // Made here, so that the app does not make them before it measures.
      final pictures = Directory('${root.path}/${kind.name}-pictures')
        ..createSync();
      for (var i = 0; i < 12; i++) {
        File('${pictures.path}/$i.jpg').writeAsBytesSync(kind.jpeg(i));
      }
      final directory = Directory('${root.path}/${kind.name}');
      final first = <double>[];
      // The first run only warms up the machine (the files of the app and
      // of the pictures, the graphics driver).
      for (var i = -1; i < (quick ? 3 : 9); i++) {
        if (directory.existsSync()) await directory.delete(recursive: true);
        final run = await _run(
          app,
          kind,
          'network',
          directory,
          pictures: pictures,
        );
        system ??= run;
        if (i >= 0) first.add(_ms(run, 'shown'));
      }
      final shown = <double>[];
      final lastLoad = <double>[];
      final bodiesRead = <double>[];
      final netCache = <double>[];
      for (var i = 0; i < runs; i++) {
        final run = await _run(app, kind, 'restart', directory);
        final read = _ms(run, 'bodiesRead');
        shown.add(_ms(run, 'shown'));
        lastLoad.add(_ms(run, 'lastLoad'));
        bodiesRead.add(read);
        netCache.add(read - _ms(run, 'storeFirstCall'));
      }
      // For reference only (no slowdown warning): the cache stores the
      // bodies meanwhile, and the frame after the last image may wait for
      // that work or not, from run to run.
      report(
        'For reference: 12 $description from the network, shown',
        _median(first),
      );
      report('12 $description after a restart, shown', _median(shown));
      report(
        '12 $description after a restart: net_cache, from its first call '
        'of the store to the last body read',
        _median(netCache),
      );
      report(
        '12 $description after a restart: the last body read',
        _median(bodiesRead),
      );
      report(
        '12 $description after a restart: the last image decoded',
        _median(lastLoad),
      );
    }
  } on _RunFailed catch (failure) {
    stderr
      ..writeln(failure.message)
      ..writeln('Its error output:')
      ..writeln(failure.errorOutput);
    exitCode = 1;
    return;
  } finally {
    await root.delete(recursive: true);
  }
  if (jsonPath != null) {
    await File(jsonPath).writeAsString(
      const JsonEncoder.withIndent('  ').convert({
        'os': system?['os'],
        'osVersion': system?['osVersion'],
        'cpus': system?['cpus'],
        'dart': system?['dart'],
        'aot': system?['aot'],
        'quick': quick,
        'results': results,
      }),
    );
  }
}

/// Runs the app once, and returns the result it printed.
Future<Map<String, Object?>> _run(
  String app,
  RestartImages kind,
  String mode,
  Directory directory, {
  Directory? pictures,
}) async {
  final process = await Process.start(
    app,
    const [],
    environment: {
      _variable: jsonEncode({
        'kind': kind.name,
        'mode': mode,
        'directory': directory.path,
        'pictures': ?pictures?.path,
      }),
    },
  );
  final out = process.stdout.transform(utf8.decoder).join();
  final err = process.stderr.transform(utf8.decoder).join();
  final code = await process.exitCode.timeout(
    const Duration(seconds: 60),
    onTimeout: () {
      process.kill();
      return -1;
    },
  );
  final line = const LineSplitter()
      .convert(await out)
      .where((line) => line.startsWith(_prefix))
      .firstOrNull;
  if (code != 0 || line == null) {
    final end = switch (code) {
      -1 => 'did not end within 60 s',
      0 => 'printed no result',
      _ => 'ended with exit code $code',
    };
    throw _RunFailed(
      'The $mode run of the ${kind.name} images $end.',
      await err,
    );
  }
  return jsonDecode(line.substring(_prefix.length)) as Map<String, Object?>;
}

/// A run of the app that gave no result.
class _RunFailed implements Exception {
  _RunFailed(this.message, this.errorOutput);

  final String message;
  final String errorOutput;
}

/// The time [name] of a [run], in milliseconds.
double _ms(Map<String, Object?> run, String name) =>
    (run[name]! as num).toDouble();

double _median(List<double> values) {
  final sorted = [...values]..sort();
  final middle = sorted.length ~/ 2;
  return sorted.length.isOdd
      ? sorted[middle]
      : (sorted[middle - 1] + sorted[middle]) / 2;
}

/// [value] with 1 decimal, or none from 100.
String _format(double value) =>
    value >= 100 ? value.toStringAsFixed(0) : value.toStringAsFixed(1);
