import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:net_cache_benchmark/benchmarks.dart';

void main() {
  test('without slices, the limited slice is zero', () {
    expect(limitedSliceMs(const []), 0);
  });

  test('with fewer than 100 slices, it is the longest', () {
    expect(limitedSliceMs([for (var i = 1; i <= 99; i++) i * 10]), 0.99);
  });

  test('from 100 slices, it is the 99th percentile', () {
    // 1..100 µs and one garbage collection of 9 ms in 101 slices: the
    // percentile is the 100th slice, not the collection.
    final slices = [for (var i = 1; i <= 100; i++) i, 9000]..shuffle();
    expect(limitedSliceMs(slices), 0.1);
    expect(limitedSliceMs([for (var i = 1; i <= 100; i++) i]), 0.099);
  });

  test('the slices of repetitions, pooled, reach the percentile', () {
    // Five repetitions of 24 slices of 500 µs, one of which had a garbage
    // collection of 4 ms: alone, a repetition counts its longest slice.
    final repetitions = [
      for (var run = 0; run < 5; run++)
        [for (var i = 0; i < 24; i++) run == 2 && i == 7 ? 4000 : 500],
    ];
    expect(limitedSliceMs(repetitions[2]), 4.0);
    expect(limitedSliceMs([for (final r in repetitions) ...r]), 0.5);
  });

  test('pooled slices still fewer than 100 count their longest', () {
    // Three repetitions of 20 slices, one with a collection of 4 ms.
    final pooled = [
      for (var run = 0; run < 3; run++)
        for (var i = 0; i < 20; i++) run == 0 && i == 3 ? 4000 : 500,
    ];
    expect(limitedSliceMs(pooled), 4.0);
  });

  group('the slices of entries()', () {
    const entries = "entries(), 10000 entries: $sliceName";
    const removal =
        'remove(url) of a URL not stored, 10000 entries: '
        '$sliceName';

    test('have no limit; the other operations keep theirs', () {
      final benchmark = DiskStoreBenchmark(
        root: Directory.systemTemp,
        sliceLimitMs: 2,
      );
      expect(benchmark.sliceLimitFor(entriesOperation), isNull);
      expect(benchmark.sliceLimitFor('remove(url) of a URL not stored'), 2);
    });

    test('are for reference, without a warning over 2 ms', () {
      const slow = BenchmarkResult(entries, 3, 'ms');
      // As an older run gave it, with a limit.
      const limited = BenchmarkResult(entries, 3, 'ms', limit: 2);
      expect(isReferenceOnly(slow), isTrue);
      expect(withoutReferenceLimits(const [limited]).single.limit, isNull);
      expect(
        limitWarnings(withoutReferenceLimits(const [slow, limited])),
        isEmpty,
      );
      expect(referenceSliceOperations, contains(entriesOperation));
      // Its total time is still compared.
      expect(
        isReferenceOnly(
          const BenchmarkResult('entries(), 10000 entries', 90, 'ms'),
        ),
        isFalse,
      );
    });

    test('do not change the warning of another operation', () {
      const removalResult = BenchmarkResult(removal, 3, 'ms', limit: 2);
      expect(isReferenceOnly(removalResult), isFalse);
      expect(limitWarnings(const [removalResult]), hasLength(1));
    });
  });
}
