// Runs the disk store benchmarks from the command line.
//
//     mkdir -p build
//     dart compile exe bin/benchmark.dart -o build/benchmark
//     build/benchmark [--quick] [--json out.json]
//
// Use a compiled executable (AOT, as in a release app) for numbers to
// publish; `dart run` (JIT) is slower and only good for a quick check.
// Each load of an index runs in a new process of this program, so that
// nothing is loaded or warm beforehand.
import 'dart:convert';
import 'dart:io';

import 'package:net_cache_benchmark/benchmarks.dart';

Future<void> main(List<String> args) async {
  if (args.length >= 3 && args[0] == '--load') {
    // The child process of a load measurement.
    final timing = await measureLoad(
      Directory(args[1]),
      int.parse(args[2]),
      encrypted: args.contains('--encrypted'),
    );
    stdout.writeln(
      jsonEncode({
        'totalMs': timing.totalMs,
        'slices': timing.slices,
        'sliceMaxMs': timing.sliceMaxMs,
        'pauseMs': timing.pauseMs,
        'memoryBytes': timing.memoryBytes,
      }),
    );
    return;
  }
  final quick = args.contains('--quick');
  final jsonIndex = args.indexOf('--json');
  final jsonPath = jsonIndex >= 0 && jsonIndex + 1 < args.length
      ? args[jsonIndex + 1]
      : null;
  final root = await Directory.systemTemp.createTemp('net_cache_benchmark');
  final List<BenchmarkResult> results;
  try {
    results = await DiskStoreBenchmark(
      root: root,
      quick: quick,
      load: _loadInNewProcess,
      onResult: stdout.writeln,
    ).run();
  } finally {
    await root.delete(recursive: true);
  }
  if (jsonPath != null) {
    await File(jsonPath).writeAsString(
      const JsonEncoder.withIndent('  ').convert({
        'os': Platform.operatingSystem,
        'osVersion': Platform.operatingSystemVersion,
        'cpus': Platform.numberOfProcessors,
        'dart': Platform.version.split(' ').first,
        'aot': _aot,
        'quick': quick,
        'results': [for (final r in results) r.toJson()],
      }),
    );
  }
}

const _aot = bool.fromEnvironment('dart.vm.product');

Future<LoadTiming> _loadInNewProcess(
  Directory directory,
  int count, {
  bool encrypted = false,
}) async {
  final result = await Process.run(Platform.resolvedExecutable, [
    // Under `dart run`, the executable is the VM and needs the script.
    if (!_aot) ...[
      ...Platform.executableArguments,
      Platform.script.toFilePath(),
    ],
    '--load',
    directory.path,
    '$count',
    if (encrypted) '--encrypted',
  ]);
  if (result.exitCode != 0) {
    throw ProcessException(
      Platform.resolvedExecutable,
      const [],
      '${result.stderr}',
      result.exitCode,
    );
  }
  final json = jsonDecode(
    (result.stdout as String).trim().split('\n').last,
  ) as Map<String, Object?>;
  return (
    totalMs: (json['totalMs']! as num).toDouble(),
    slices: [for (final s in json['slices']! as List<Object?>) s! as int],
    sliceMaxMs: (json['sliceMaxMs']! as num).toDouble(),
    pauseMs: (json['pauseMs']! as num).toDouble(),
    memoryBytes: json['memoryBytes']! as int,
  );
}
