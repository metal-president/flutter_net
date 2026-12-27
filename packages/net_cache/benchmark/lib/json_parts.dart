// The results of the app, printed to the log as JSON in numbered parts
// (`JSON 1/5 ...`), since Android cuts a line of the log after about 1000
// characters; bin/join_json.dart joins them again. Plain Dart.
import 'dart:math';

/// The length of each part but the last.
const jsonPartLength = 800;

/// [json] as the lines to print: `JSON <part>/<parts> <text>`.
List<String> jsonParts(String json) {
  final parts = max(1, (json.length + jsonPartLength - 1) ~/ jsonPartLength);
  final lines = <String>[];
  for (var i = 0; i < parts; i++) {
    final start = i * jsonPartLength;
    final end = min(json.length, start + jsonPartLength);
    lines.add('JSON ${i + 1}/$parts ${json.substring(start, end)}');
  }
  return lines;
}

final _part = RegExp(r'JSON (\d+)/(\d+) (.*)$');

/// The JSON of each run printed in [lines] of a log (lines of the log
/// before and around the parts are skipped), in order. [onError] gets one
/// message for each run whose parts are missing, out of order, or not
/// whole (a log can lose the spaces at the end of a line); that run is
/// left out.
List<String> joinJsonParts(
  Iterable<String> lines, {
  required void Function(String message) onError,
}) {
  final runs = <String>[];
  // The parts of the run being read, and its count of parts and first line.
  List<String>? parts;
  var count = 0;
  var start = 0;
  // Whether the parts that follow belong to a run already reported.
  var reported = false;
  void fail(String message) {
    onError(message);
    parts = null;
    reported = true;
  }

  void failUnfinished(String why) {
    final read = parts;
    if (read == null) return;
    fail(
      'line $start: the run there has $count parts, and stops after '
      'part ${read.length} ($why)',
    );
  }

  var lineNumber = 0;
  for (final line in lines) {
    lineNumber++;
    final match = _part.firstMatch(line);
    if (match == null) continue;
    final text = match[3]!;
    final (index, partCount) = (
      int.tryParse(match[1]!) ?? 0,
      int.tryParse(match[2]!) ?? 0,
    );
    if (index < 1 || index > partCount) {
      fail('line $lineNumber: part ${match[1]}/${match[2]} is not a part');
      continue;
    }
    if (index == 1) {
      failUnfinished('another run starts at line $lineNumber');
      parts = [];
      count = partCount;
      start = lineNumber;
      reported = false;
    } else {
      final read = parts;
      if (read == null || read.length != index - 1 || partCount != count) {
        if (!reported) {
          fail('line $lineNumber: part $index/$partCount out of order');
        }
        continue;
      }
    }
    if (index < partCount && text.length != jsonPartLength) {
      fail(
        'line $lineNumber: part $index/$partCount has ${text.length} '
        'characters, not $jsonPartLength',
      );
      continue;
    }
    final read = parts!..add(text);
    if (index == partCount) {
      runs.add(read.join());
      parts = null;
    }
  }
  failUnfinished('the log ends');
  return runs;
}
