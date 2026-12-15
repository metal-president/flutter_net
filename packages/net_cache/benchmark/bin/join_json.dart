// Takes the results that the benchmark app printed to the log of a
// `flutter run`, in numbered parts (`JSON 1/5 ...`), and writes each run
// found to a JSON file that bin/compare.dart reads.
//
//     flutter run --profile | tee phone.log
//     dart run bin/join_json.dart phone.log phone-run
//
// writes phone-run1.json, phone-run2.json... in the order of the runs.
import 'dart:convert';
import 'dart:io';

import 'package:net_cache_benchmark/json_parts.dart';

void main(List<String> args) {
  if (args.length != 2) {
    stderr.writeln('usage: join_json.dart <flutter run log> <output prefix>');
    exitCode = 64;
    return;
  }
  final runs = joinJsonParts(
    File(args[0]).readAsLinesSync(),
    onError: (message) {
      stderr.writeln(
        '$message: that run is left out (use a copy of it made with the '
        'button of the app, or do the runs again)',
      );
      exitCode = 1;
    },
  );
  for (var i = 0; i < runs.length; i++) {
    final file = File('${args[1]}${i + 1}.json');
    try {
      final json = jsonDecode(runs[i]) as Map<String, Object?>;
      file.writeAsStringSync(const JsonEncoder.withIndent('  ').convert(json));
      stdout.writeln(
        '${file.path}: ${(json['results']! as List).length} results',
      );
    } on FormatException catch (e) {
      stderr.writeln('run ${i + 1} is not whole JSON ($e): not written');
      exitCode = 1;
    }
  }
  if (runs.isEmpty) {
    stderr.writeln('no complete run in ${args[0]}');
    exitCode = 1;
  }
}
