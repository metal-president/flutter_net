// Runs the benchmarks from the command line: the disk store, then first
// fetches through the cache and the proxy, against an origin server in a
// process of its own (`--network-only` runs only these).
//
//     mkdir -p build
//     dart compile exe bin/benchmark.dart -o build/benchmark
//     build/benchmark [--quick] [--network-only] [--json out.json]
//
// Use a compiled executable (AOT, as in a release app) for numbers to
// publish; `dart run` (JIT) is slower and only good for a quick check.
// Each load of an index, and each first hit after a restart, runs in a new
// process of this program, so that nothing is loaded or warm beforehand.
import 'dart:convert';
import 'dart:io';

import 'package:net_cache_benchmark/benchmarks.dart';
import 'package:net_cache_benchmark/network_benchmarks.dart';

Future<void> main(List<String> args) async {
  if (args.isNotEmpty && args[0] == '--serve') return serveOrigin();
  if (args.isNotEmpty && args[0] == '--first-bytes') {
    return measureFirstBytes(args.sublist(1));
  }
  if (args.length >= 4 && args[0] == '--first-hit') {
    // The child process of a first hit after a restart.
    final ms = await measureFirstHit(
      Directory(args[1]),
      args[2],
      int.parse(args[3]),
      storeOpen: args.contains('--store-open'),
    );
    stdout.writeln(jsonEncode({'ms': ms}));
    return;
  }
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
  final results = <BenchmarkResult>[];
  final origin = await Process.start(Platform.resolvedExecutable, [
    ..._self,
    '--serve',
  ]);
  // Shown, so that its errors do not fill the pipe and stop the server.
  origin.stderr.listen(stderr.add);
  try {
    if (!args.contains('--network-only')) {
      results.addAll(
        await DiskStoreBenchmark(
          root: root,
          quick: quick,
          load: _loadInNewProcess,
          firstHit: _firstHitInNewProcess,
          onResult: stdout.writeln,
        ).run(),
      );
    }
    final port = int.parse(
      await origin.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .first,
    );
    results.addAll(
      await runNetworkBenchmarks(
        root: root,
        origin: Uri.parse('http://127.0.0.1:$port/'),
        firstBytes: _firstBytesInNewProcess,
        quick: quick,
        onResult: stdout.writeln,
      ),
    );
  } finally {
    origin.kill();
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

/// The arguments that run this program again: under `dart run`, the
/// executable is the VM and needs the script.
List<String> get _self => [
  if (!_aot) ...[...Platform.executableArguments, Platform.script.toFilePath()],
];

Future<List<double>> _firstBytesInNewProcess(List<String> urls) async {
  final result = await Process.run(Platform.resolvedExecutable, [
    ..._self,
    '--first-bytes',
    ...urls,
  ]);
  if (result.exitCode != 0) {
    throw ProcessException(
      Platform.resolvedExecutable,
      const [],
      '${result.stderr}',
      result.exitCode,
    );
  }
  final json =
      jsonDecode((result.stdout as String).trim().split('\n').last) as List;
  return [for (final ms in json) (ms as num).toDouble()];
}

Future<double> _firstHitInNewProcess(
  Directory directory,
  String url,
  int size, {
  bool storeOpen = false,
}) async {
  final result = await Process.run(Platform.resolvedExecutable, [
    ..._self,
    '--first-hit',
    directory.path,
    url,
    '$size',
    if (storeOpen) '--store-open',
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
  return (json['ms']! as num).toDouble();
}

Future<LoadTiming> _loadInNewProcess(
  Directory directory,
  int count, {
  bool encrypted = false,
}) async {
  final result = await Process.run(Platform.resolvedExecutable, [
    ..._self,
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
