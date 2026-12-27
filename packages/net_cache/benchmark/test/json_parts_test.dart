import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:net_cache_benchmark/json_parts.dart';

void main() {
  final json = jsonEncode({
    'os': 'android',
    'results': [
      for (var i = 0; i < 40; i++)
        {'name': 'Result $i, with spaces ', 'value': i / 3, 'unit': 'ms'},
    ],
  });

  test('the parts of a run join to its JSON, among other lines', () {
    final parts = jsonParts(json);
    expect(parts.length, greaterThan(2));
    expect(parts.first, startsWith('JSON 1/${parts.length} '));
    final log = [
      'Launching lib/main.dart on a phone in profile mode...',
      for (final part in parts) 'I/flutter (12345): $part',
      'flutter: another line',
      for (final part in jsonParts('{"run":2}')) 'flutter: $part',
    ];
    final errors = <String>[];
    expect(joinJsonParts(log, onError: errors.add), [json, '{"run":2}']);
    expect(errors, isEmpty);
  });

  test('a part that lost its last characters is reported', () {
    final parts = jsonParts(json);
    // A log that trimmed the end of the first part.
    final log = [
      parts.first.substring(0, parts.first.length - 1),
      ...parts.skip(1),
    ];
    final errors = <String>[];
    expect(joinJsonParts(log, onError: errors.add), isEmpty);
    expect(errors, hasLength(1));
    expect(errors.single, contains('799 characters, not 800'));
  });

  test('a missing part is reported once', () {
    final parts = jsonParts(json);
    final errors = <String>[];
    expect(
      joinJsonParts([parts[0], ...parts.skip(2)], onError: errors.add),
      isEmpty,
    );
    expect(errors, hasLength(1));
    expect(errors.single, contains('out of order'));
  });

  test('a run whose last part is missing is reported', () {
    final parts = jsonParts(json);
    final cut = parts.take(parts.length - 1);
    final errors = <String>[];
    // Followed by another run, and at the end of the log.
    expect(
      joinJsonParts([...cut, ...jsonParts('{"run":2}')], onError: errors.add),
      ['{"run":2}'],
    );
    expect(joinJsonParts(cut, onError: errors.add), isEmpty);
    expect(errors, [
      allOf(contains('line 1:'), contains('another run starts at line')),
      allOf(contains('line 1:'), contains('the log ends')),
    ]);
  });

  test('a part out of order after a good run is reported', () {
    final parts = jsonParts(json);
    final errors = <String>[];
    expect(
      joinJsonParts([
        parts[0],
        ...parts.skip(2),
        ...jsonParts('{"run":2}'),
        ...parts.skip(1),
      ], onError: errors.add),
      ['{"run":2}'],
    );
    expect(errors, hasLength(2));
    expect(errors, everyElement(contains('out of order')));
  });

  test('a part numbered beyond its count is reported', () {
    final errors = <String>[];
    expect(
      joinJsonParts([
        'JSON 3/2 }',
        'JSON 99999999999999999999/2 }',
      ], onError: errors.add),
      isEmpty,
    );
    expect(errors, hasLength(2));
    expect(errors, everyElement(contains('is not a part')));
  });

  test('parts of runs with other counts of parts are not joined', () {
    final errors = <String>[];
    final part = 'x' * jsonPartLength;
    expect(
      joinJsonParts(['JSON 1/3 $part', 'JSON 2/2 }'], onError: errors.add),
      isEmpty,
    );
    expect(errors, hasLength(1));
    expect(errors.single, contains('part 2/2 out of order'));
  });
}
