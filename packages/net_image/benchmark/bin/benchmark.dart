// Runs the BlurHash benchmarks from the command line.
//
//     dart build cli -t bin/benchmark.dart -o build/cli
//     build/cli/bundle/bin/benchmark [--quick] [--json out.json]
//
// (`dart build`, since a dependency of net_image has build hooks.) Use a
// compiled executable (AOT, as in a release app) for numbers to
// publish; `dart run` (JIT) is slower and only good for a quick check.
import 'dart:convert';
import 'dart:io';

import 'package:net_image_benchmark/benchmarks.dart';

Future<void> main(List<String> args) async {
  final quick = args.contains('--quick');
  final jsonIndex = args.indexOf('--json');
  final jsonPath = jsonIndex >= 0 && jsonIndex + 1 < args.length
      ? args[jsonIndex + 1]
      : null;
  final results = runBenchmarks(quick: quick, onResult: stdout.writeln);
  if (jsonPath != null) {
    await File(jsonPath).writeAsString(
      const JsonEncoder.withIndent('  ').convert({
        'os': Platform.operatingSystem,
        'osVersion': Platform.operatingSystemVersion,
        'cpus': Platform.numberOfProcessors,
        'dart': Platform.version.split(' ').first,
        'aot': const bool.fromEnvironment('dart.vm.product'),
        'quick': quick,
        'results': [for (final r in results) r.toJson()],
      }),
    );
  }
}
