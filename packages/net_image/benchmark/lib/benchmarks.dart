// The BlurHash benchmarks, in plain Dart so that they run compiled ahead of
// time from the command line (bin/benchmark.dart) and in the Flutter app
// (main.dart).
import 'dart:typed_data';

// The algorithm itself, without Flutter, so that it compiles to an
// executable.
// ignore: implementation_imports
import 'package:net_image/src/blur_hash_codec.dart';

/// One result: a median time, and the limit it should stay under.
final class BenchmarkResult {
  const BenchmarkResult(this.name, this.value, this.unit, {this.limit});

  final String name;
  final double value;
  final String unit;
  final double? limit;

  bool get overLimit => limit != null && value > limit!;

  Map<String, Object?> toJson() => {
    'name': name,
    'value': value,
    'unit': unit,
    'limit': ?limit,
  };

  @override
  String toString() {
    final mark = overLimit ? '  over the limit of ${format(limit!)} $unit' : '';
    return '${name.padRight(48)} ${format(value).padLeft(10)} $unit$mark';
  }
}

/// [value] with 2 decimals, or none from 100.
String format(double value) =>
    value >= 100 ? value.toStringAsFixed(0) : value.toStringAsFixed(2);

/// A BlurHash with 4 × 3 components (the default of `BlurHash.encode`).
const hash4x3 = 'LEHV6nWB2yk8pyo0adR*.7kCMdnj';

/// Decoding happens in the first frame of a `NetImage`, so it must take
/// well under a frame: the limit is 1 ms.
const decodeLimitMs = 1.0;

/// Runs the benchmarks, calling [onResult] with each result. [quick] runs
/// fewer repetitions.
List<BenchmarkResult> runBenchmarks({
  bool quick = false,
  void Function(BenchmarkResult result)? onResult,
}) {
  final results = <BenchmarkResult>[];
  void add(BenchmarkResult result) {
    results.add(result);
    onResult?.call(result);
  }

  final rounds = quick ? 21 : 101;
  final hash9x9 = encodeBlurHash(
    BlurHashEncodeRequest(_gradient(64, 64), 64, 64, 9, 9),
  );
  for (final (name, hash, width, height) in [
    ('Decode 4 × 3 components to 32 × 32', hash4x3, 32, 32),
    ('Decode 4 × 3 components to 32 × 18', hash4x3, 32, 18),
    ('Decode 9 × 9 components to 32 × 32', hash9x9, 32, 32),
  ]) {
    add(
      BenchmarkResult(
        name,
        _medianMs(rounds, () => decodeBlurHash(hash, width, height, 1)),
        'ms',
        limit: decodeLimitMs,
      ),
    );
  }
  for (final (name, cx, cy) in [
    ('Encode 64 × 64 pixels, 4 × 3 components', 4, 3),
    ('Encode 64 × 64 pixels, 9 × 9 components', 9, 9),
  ]) {
    final request = BlurHashEncodeRequest(_gradient(64, 64), 64, 64, cx, cy);
    add(
      BenchmarkResult(
        name,
        _medianMs(rounds, () => encodeBlurHash(request)),
        'ms',
      ),
    );
  }
  return results;
}

/// The median time of [rounds] runs of [body], in milliseconds, after a
/// warm-up.
double _medianMs(int rounds, Object? Function() body) {
  for (var i = 0; i < 10; i++) {
    body();
  }
  final times = <double>[];
  final watch = Stopwatch();
  for (var i = 0; i < rounds; i++) {
    watch
      ..reset()
      ..start();
    body();
    watch.stop();
    times.add(watch.elapsedMicroseconds / 1000);
  }
  times.sort();
  return times[times.length ~/ 2];
}

/// RGBA pixels with color ramps, so that every component has a value.
Uint8List _gradient(int width, int height) {
  final pixels = Uint8List(width * height * 4);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      final p = (y * width + x) * 4;
      pixels
        ..[p] = x * 255 ~/ (width - 1)
        ..[p + 1] = y * 255 ~/ (height - 1)
        ..[p + 2] = (x + y) * 255 ~/ (width + height - 2)
        ..[p + 3] = 255;
    }
  }
  return pixels;
}
