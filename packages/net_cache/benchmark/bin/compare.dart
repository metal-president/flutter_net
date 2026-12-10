// Merges benchmark results into one file and prints them as a Markdown
// table next to a previous run, under a line that names the environment
// they were measured in (the one that the first input records: this tool
// may run on another machine), with a warning (a GitHub Actions annotation) for
// each result at least 30% slower than before and for each result over its
// limit.
//
//     dart run bin/compare.dart --out results.json \
//         [--previous previous.json] run1.json run2.json run3.json
//
// Inputs with the same results (repeated runs) are combined: each result is
// the median of its values. Every result is better when smaller (a time, a
// size). Results for reference (see `isReferenceOnly`: names that start
// with "For reference", the longest event-loop pauses and longest slices,
// which include the VM's garbage collection, and the slices of
// `entries()`) are shown without a limit and never warned about for a
// slowdown, and neither are differences below
// the noise of shared machines (see [noiseFloor]). There are no slowdown warnings
// when the previous run used another Dart version, --quick, or another
// kind of executable. The exit code is 0 whatever the results.
import 'dart:convert';
import 'dart:io';

import 'package:net_cache_benchmark/benchmarks.dart';

/// How much slower than the previous run a result may be before a warning.
const slowdownThreshold = 0.30;

/// The smallest difference, by unit, that can give a slowdown warning.
const noiseFloor = {'ms': 0.5, 'µs': 0.05};

void main(List<String> args) {
  String? out;
  String? previousPath;
  final inputs = <String>[];
  for (var i = 0; i < args.length; i++) {
    switch (args[i]) {
      case '--out' || '--previous' when i + 1 >= args.length:
        out = null;
        inputs.clear();
        i = args.length;
      case '--out':
        out = args[++i];
      case '--previous':
        previousPath = args[++i];
      default:
        inputs.add(args[i]);
    }
  }
  if (out == null || inputs.isEmpty) {
    stderr.writeln(
      'usage: compare.dart --out <results.json> [--previous <previous.json>] '
      '<input.json>...',
    );
    exitCode = 64;
    return;
  }

  final runs = [for (final path in inputs) _json(path)];
  final results = withoutReferenceLimits(
    _combine([for (final run in runs) _results(run)]),
  );
  // Where the results were measured, as the runs recorded it (the first
  // one that did): not where this tool runs, which may be another
  // machine (results of a phone compared on a desktop). Run files
  // without these fields are taken as those of this machine.
  final measured = runs.firstWhere(
    (run) => run['os'] != null,
    orElse: () => runs.first,
  );
  final os = measured['os'] as String? ?? Platform.operatingSystem;
  final osVersion =
      measured['osVersion'] as String? ?? Platform.operatingSystemVersion;
  final cpus = measured['cpus'] as int? ?? Platform.numberOfProcessors;
  final dart = measured['dart'] as String? ?? Platform.version.split(' ').first;
  final quick = runs.any((run) => run['quick'] == true);
  final aot = runs.every((run) => run['aot'] == true);
  File(out).writeAsStringSync(
    const JsonEncoder.withIndent('  ').convert({
      'os': os,
      'osVersion': osVersion,
      'cpus': cpus,
      'dart': dart,
      'aot': aot,
      'quick': quick,
      'runs': runs.length,
      'commit': ?Platform.environment['GITHUB_SHA'],
      'results': [for (final r in results) r.toJson()],
    }),
  );

  final previousFile = previousPath == null ? null : File(previousPath);
  final previousJson = previousFile != null && previousFile.existsSync()
      ? _json(previousFile.path)
      : null;
  final previous = previousJson == null
      ? null
      : {for (final r in _results(previousJson)) r.name: r};
  // Where the results were measured: they depend on the machine, and are
  // not comparable with those of another one.
  final table = StringBuffer()
    ..writeln(
      'Measured on $os ($osVersion), $cpus CPUs, Dart $dart, '
      '${aot ? 'compiled ahead of time' : 'not compiled ahead of time'}'
      '${quick ? ', with --quick' : ''}: each result is the median of '
      '${runs.length} ${runs.length == 1 ? 'run' : 'runs'}.',
    )
    ..writeln();
  final warnings = limitWarnings(results);
  var compare = true;
  if (previousJson != null) {
    final notes = [
      if (previousJson['dart'] != dart)
        'Dart ${previousJson['dart']} before, $dart now',
      if ((previousJson['quick'] == true) != quick)
        'a different --quick setting',
      if ((previousJson['aot'] == true) != aot) 'another kind of executable',
    ];
    if (notes.isNotEmpty) {
      compare = false;
      table
        ..writeln(
          'No slowdown warnings: the previous run differs '
          '(${notes.join(', ')}).',
        )
        ..writeln();
    }
  }
  if (previous == null) {
    table
      ..writeln('No previous run on main to compare with.')
      ..writeln()
      ..writeln('| Benchmark | Result | Limit |')
      ..writeln('| --- | ---: | ---: |');
    for (final r in results) {
      table.writeln('| ${r.name} | ${_show(r)} | ${_limit(r)} |');
    }
  } else {
    table
      ..writeln('| Benchmark | Result | Limit | Previous main | Change |')
      ..writeln('| --- | ---: | ---: | ---: | ---: |');
    for (final r in results) {
      final before = previous[r.name];
      final comparable =
          before != null && before.unit == r.unit && before.value > 0;
      final change = comparable ? r.value / before.value - 1 : null;
      table.writeln(
        '| ${r.name} | ${_show(r)} | ${_limit(r)} | '
        '${before == null ? '—' : '${format(before.value)} ${before.unit}'} | '
        '${change == null ? '—' : _percent(change)} |',
      );
      if (compare &&
          change != null &&
          change >= slowdownThreshold &&
          r.value - before!.value >= (noiseFloor[r.unit] ?? 0) &&
          !isReferenceOnly(r)) {
        warnings.add(
          'title=Benchmark slower than main::${r.name}: ${format(r.value)} '
          '${r.unit}, ${_percent(change)} from ${format(before.value)} '
          '${before.unit} on main',
        );
      }
    }
  }
  stdout.write(table);
  for (final warning in warnings) {
    stdout.writeln('::warning $warning');
  }
}

Map<String, Object?> _json(String path) =>
    jsonDecode(File(path).readAsStringSync()) as Map<String, Object?>;

List<BenchmarkResult> _results(Map<String, Object?> json) => [
  for (final r in json['results']! as List<Object?>)
    if (r case final Map<String, Object?> map) BenchmarkResult.fromJson(map),
];

/// The results of repeated runs, each as the median of its values, in the
/// order of the first run.
List<BenchmarkResult> _combine(List<List<BenchmarkResult>> runs) {
  final values = <String, List<double>>{};
  final first = <String, BenchmarkResult>{};
  for (final run in runs) {
    for (final r in run) {
      (values[r.name] ??= []).add(r.value);
      first.putIfAbsent(r.name, () => r);
    }
  }
  return [
    for (final MapEntry(key: name, value: r) in first.entries)
      BenchmarkResult(name, median(values[name]!), r.unit, limit: r.limit),
  ];
}

String _show(BenchmarkResult r) =>
    '${format(r.value)} ${r.unit}${r.overLimit ? ' ⚠️' : ''}';

String _limit(BenchmarkResult r) =>
    r.limit == null ? '' : '${format(r.limit!)} ${r.unit}';

String _percent(double change) =>
    '${change >= 0 ? '+' : '−'}${(change.abs() * 100).toStringAsFixed(0)}%';
