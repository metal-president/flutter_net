// The benchmarks of the disk store, shared by the command line tool
// (bin/benchmark.dart) and the Flutter app (lib/main.dart).
import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:net_cache/io.dart';
import 'package:net_cache/net_cache.dart';
import 'package:net_cache/testing.dart';

import 'slice_hook.dart';

/// One result: [name] took (or used) [value] [unit]. Smaller is better.
/// A result above [limit] gives a warning.
final class BenchmarkResult {
  const BenchmarkResult(this.name, this.value, this.unit, {this.limit});

  factory BenchmarkResult.fromJson(Map<String, Object?> json) =>
      BenchmarkResult(
        json['name']! as String,
        (json['value']! as num).toDouble(),
        json['unit']! as String,
        limit: (json['limit'] as num?)?.toDouble(),
      );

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
    return '${name.padRight(62)} ${format(value).padLeft(10)} $unit$mark';
  }
}

/// [value] with 2 decimals, or none from 100.
String format(double value) =>
    value >= 100 ? value.toStringAsFixed(0) : value.toStringAsFixed(2);

/// How opening a store of a given size went: how long it took to load the
/// index, the slices of the cache's work (see [limitedSliceMs]) and the
/// longest pause of the event loop meanwhile, and the memory of the index
/// afterwards.
typedef LoadTiming = ({
  double totalMs,
  List<int> slices,
  double sliceMaxMs,
  double pauseMs,
  int memoryBytes,
});

/// The limit of the slices of the cache's own work between two returns to
/// the event loop (see [limitedSliceMs]): 2 ms on a desktop or server, 8 ms
/// on a phone. The longest slice and the pauses of the event loop also
/// include the garbage collector of the VM, which the cache does not
/// control: they are shown without a limit.
double get defaultSliceLimitMs =>
    Platform.isAndroid || Platform.isIOS ? 8.0 : 2.0;

/// The end of the name of the results that give the longest slice of the
/// cache's work over the repetitions of an operation: shown for
/// reference, without a limit or slowdown warnings (see bin/compare.dart).
const longestSliceName = "longest slice of the cache's work";

/// The end of the name of the results that give the longest pause of the
/// event loop: shown for reference, like [longestSliceName].
const longestPauseName = 'longest event-loop pause';

/// The end of the name of the results that give the 99th percentile of
/// the slices of the cache's work (see [limitedSliceMs]).
const sliceName = "slices of the cache's work, 99th percentile";

/// The name of the `entries()` operation in the results.
const entriesOperation = 'entries()';

/// The operations whose slices are shown for reference, without a limit:
/// `entries()` builds every entry in memory at once, so the garbage
/// collection of the VM can run inside its slices.
const referenceSliceOperations = {entriesOperation};

/// Whether [r] is shown for reference only: no limit and no slowdown
/// warning (see bin/compare.dart).
bool isReferenceOnly(BenchmarkResult r) =>
    r.name.startsWith('For reference') ||
    r.name.endsWith(longestPauseName) ||
    r.name.endsWith(longestSliceName) ||
    referenceSliceOperations.any(
      (operation) =>
          r.name.startsWith('$operation,') && r.name.endsWith(sliceName),
    );

/// [results] as bin/compare.dart compares them: the results for reference
/// lose their limit, which an older run may have given them.
List<BenchmarkResult> withoutReferenceLimits(List<BenchmarkResult> results) => [
  for (final r in results)
    isReferenceOnly(r) ? BenchmarkResult(r.name, r.value, r.unit) : r,
];

/// A warning for each of [results] over its limit, as a GitHub Actions
/// annotation without its `::warning` prefix. The results for reference
/// must have lost their limit first (see [withoutReferenceLimits]).
List<String> limitWarnings(List<BenchmarkResult> results) => [
  for (final r in results)
    if (r.overLimit)
      'title=Benchmark over its limit::${r.name}: ${format(r.value)} '
          '${r.unit}, over the limit of ${format(r.limit!)} ${r.unit}',
];

/// The fewest slices for [limitedSliceMs] to take a percentile.
const minSlicesForPercentile = 100;

/// The slice length, in milliseconds, that the limit applies to: the 99th
/// percentile of [slices] (lengths in microseconds), or the longest of
/// fewer than [minSlicesForPercentile]; 0 without slices. [slices] are
/// those of every repetition of an operation in a run of the benchmark,
/// so that an operation with few slices still reaches the percentile. A
/// slice timed by a stopwatch also contains the garbage collection that
/// ran inside it: the percentile keeps a rare collection from deciding the
/// result.
double limitedSliceMs(List<int> slices) {
  if (slices.isEmpty) return 0;
  final sorted = [...slices]..sort();
  final index = sorted.length < minSlicesForPercentile
      ? sorted.length - 1
      : (sorted.length * 0.99).ceil() - 1;
  return sorted[index] / 1000;
}

/// The most memory the index may take per entry.
const indexBytesPerEntryLimit = 500.0;

/// Opens the store in [directory], which has [count] entries (encrypted
/// with the test cipher when [encrypted]), and measures the load of its
/// index.
Future<LoadTiming> measureLoad(
  Directory directory,
  int count, {
  bool encrypted = false,
}) async {
  final store = DiskStore(
    directory,
    maxBytes: 1 << 40,
    cipher: encrypted ? InsecureTestCipher() : null,
  );
  try {
    final timing = await timed(store.isDiskAvailable);
    if (await store.entryCount() != count) {
      throw StateError('expected $count entries');
    }
    return (
      totalMs: timing.totalMs,
      slices: timing.slices,
      sliceMaxMs: timing.sliceMaxMs,
      pauseMs: timing.pauseMs,
      memoryBytes: await store.indexMemoryBytes(),
    );
  } finally {
    await store.close();
  }
}

/// Measures the first hit after a restart: a new cache, without a memory
/// layer, on the store in [directory], which holds [url] with a body of
/// [size] bytes, gets [url]. Returns how long the get took, in
/// milliseconds: with the opening of the store, which the get starts, or
/// without it when [storeOpen] (the store is opened first).
Future<double> measureFirstHit(
  Directory directory,
  String url,
  int size, {
  bool storeOpen = false,
}) async {
  final store = DiskStore(directory, maxBytes: 1 << 40);
  final cache = NetCache(
    store: store,
    client: FakeNetwork(),
    memoryMaxBytes: 0,
    logLevel: LogLevel.none,
  );
  try {
    if (storeOpen && !await store.isDiskAvailable()) {
      throw StateError('the store did not open its directory');
    }
    final uri = Uri.parse(url);
    final watch = Stopwatch()..start();
    final response = await cache.get(uri);
    watch.stop();
    if (response.cacheInfo.source != CacheSource.cache ||
        response.bodyBytes.length != size) {
      throw StateError('not a hit');
    }
    return _ms(watch.elapsed);
  } finally {
    await cache.close();
  }
}

/// Runs [action] and returns how long it took, the slices of the cache's
/// work meanwhile (reported by the cache between two returns to the event
/// loop: see [limitedSliceMs], and the longest), and the longest pause of
/// this isolate's event loop (what would drop frames in an app, garbage
/// collection included): the longest gap between ticks of a 1 ms timer,
/// less the 1 ms.
Future<({double totalMs, List<int> slices, double sliceMaxMs, double pauseMs})>
timed(Future<void> Function() action) async {
  final slices = <int>[];
  final previous = sliceObserver;
  sliceObserver = (microseconds) {
    slices.add(microseconds);
    previous?.call(microseconds);
  };
  var longest = Duration.zero;
  final gap = Stopwatch()..start();
  final ticker = Timer.periodic(const Duration(milliseconds: 1), (_) {
    if (gap.elapsed > longest) longest = gap.elapsed;
    gap.reset();
  });
  final watch = Stopwatch()..start();
  try {
    await action();
  } finally {
    watch.stop();
    ticker.cancel();
    sliceObserver = previous;
  }
  if (gap.elapsed > longest) longest = gap.elapsed;
  return (
    totalMs: _ms(watch.elapsed),
    slices: slices,
    sliceMaxMs: slices.isEmpty ? 0.0 : slices.reduce(max) / 1000,
    pauseMs: max(0.0, _ms(longest) - 1),
  );
}

double _ms(Duration d) => d.inMicroseconds / 1000;

double median(List<double> values) {
  final sorted = [...values]..sort();
  final middle = sorted.length ~/ 2;
  return sorted.length.isOdd
      ? sorted[middle]
      : (sorted[middle - 1] + sorted[middle]) / 2;
}

/// The disk store benchmarks: loading the index, metadata lookups, hits
/// read from disk, writes, eviction and compaction. Times are medians of
/// repeated measurements; the slices of the cache's work are pooled over
/// the repetitions (see [limitedSliceMs]), and the longest slice is the
/// longest of all of them.
final class DiskStoreBenchmark {
  DiskStoreBenchmark({
    required this.root,
    this.quick = false,
    double? sliceLimitMs,
    Future<LoadTiming> Function(
      Directory directory,
      int count, {
      bool encrypted,
    })?
    load,
    Future<double> Function(
      Directory directory,
      String url,
      int size, {
      bool storeOpen,
    })?
    firstHit,
    this.onResult,
    this.onProgress,
  }) : sliceLimitMs = sliceLimitMs ?? defaultSliceLimitMs,
       load = load ?? measureLoad,
       firstHit = firstHit ?? measureFirstHit;

  /// An empty directory for the stores.
  final Directory root;

  /// Fewer and smaller entries, for a fast check.
  final bool quick;

  /// The limit of the slices of the cache's work (see [limitedSliceMs])
  /// while the index loads, while entries are evicted or the index is
  /// compacted, while a URL is removed and while the authorized responses
  /// are cleared. The slices of the [referenceSliceOperations] have none
  /// (see [sliceLimitFor]).
  final double sliceLimitMs;

  /// The limit of the slices of [operation]: [sliceLimitMs], or none for
  /// the [referenceSliceOperations].
  double? sliceLimitFor(String operation) =>
      referenceSliceOperations.contains(operation) ? null : sliceLimitMs;

  /// Measures one load of an index; the command line tool runs it in a new
  /// process, so that nothing is loaded or warm beforehand.
  final Future<LoadTiming> Function(
    Directory directory,
    int count, {
    bool encrypted,
  })
  load;

  /// Measures one first hit after a restart (see [measureFirstHit]); the
  /// command line tool runs it in a new process, so that nothing is open,
  /// loaded or warm beforehand.
  final Future<double> Function(
    Directory directory,
    String url,
    int size, {
    bool storeOpen,
  })
  firstHit;

  /// Called with each result as soon as it is known.
  final void Function(BenchmarkResult result)? onResult;

  /// Called with what runs next.
  final void Function(String step)? onProgress;

  final _results = <BenchmarkResult>[];

  List<int> get indexSizes =>
      quick ? const [1000, 10000] : const [1000, 10000, 50000];

  Future<List<BenchmarkResult>> run() async {
    for (final count in indexSizes) {
      await _indexLoad(count);
    }
    await _encryptedIndexLoad(quick ? 1000 : 10000);
    await _lookups(quick ? 1000 : 10000);
    await _scans(10000);
    final hitSizes = quick
        ? const [50 * 1024, 500 * 1024]
        : const [50 * 1024, 500 * 1024, 5 * 1024 * 1024];
    for (final size in hitSizes) {
      await _diskHits(size);
    }
    for (final size in hitSizes) {
      await _firstHitsAfterRestart(size);
    }
    // With the test cipher of package:net_cache/testing.dart: what the
    // store adds around encryption (a real cipher has its own cost).
    await _diskHits(500 * 1024, encrypted: true);
    await _writes(quick ? 50 : 200);
    await _writes(quick ? 50 : 200, encrypted: true);
    await _removals(1000);
    await _removals(1000, encrypted: true);
    await _evictionAndCompaction(quick ? 2000 : 10000);
    return List.unmodifiable(_results);
  }

  void _report(String name, double value, String unit, {double? limit}) {
    final result = BenchmarkResult(name, value, unit, limit: limit);
    _results.add(result);
    onResult?.call(result);
  }

  Directory _dir(String name) =>
      Directory('${root.path}${Platform.pathSeparator}$name');

  static final _body = Uint8List.fromList(List.filled(256, 7));

  /// Stores [count] entries with small bodies and typical headers, and
  /// closes the store.
  static Future<void> fill(
    Directory directory,
    int count, {
    StoreCipher? cipher,
  }) async {
    final cache = NetCache(
      store: DiskStore(
        directory,
        maxBytes: 1 << 40,
        flushDelay: const Duration(hours: 1),
        cipher: cipher,
      ),
      client: FakeNetwork(),
      memoryMaxBytes: 0,
      logLevel: LogLevel.none,
    );
    const headers = {
      'content-type': 'image/jpeg',
      'etag': '"0123456789abcdef"',
      'last-modified': 'Tue, 01 Dec 2026 00:00:00 GMT',
      'accept-ranges': 'bytes',
      'server': 'example',
      'x-request-id': '5f0c1d2e-3a4b-4c5d-8e9f-0a1b2c3d4e5f',
    };
    for (var i = 0; i < count; i++) {
      await cache.put(
        'https://images.example.com/photos/$i/large.jpg?w=800',
        _body,
        freshFor: const Duration(days: 7),
        headers: headers,
      );
    }
    await cache.close();
  }

  Future<void> _indexLoad(int count) async {
    onProgress?.call('Index of $count entries');
    final directory = _dir('load_$count');
    await fill(directory, count);
    final index = File('${directory.path}${Platform.pathSeparator}index');
    final totals = <double>[];
    final slices = <int>[];
    final longestSlices = <double>[];
    final pauses = <double>[];
    final memory = <double>[];
    for (var run = 0; run < 5; run++) {
      final timing = await load(directory, count);
      totals.add(timing.totalMs);
      slices.addAll(timing.slices);
      longestSlices.add(timing.sliceMaxMs);
      pauses.add(timing.pauseMs);
      memory.add(timing.memoryBytes.toDouble());
    }
    _report('Index size, $count entries', await index.length() / 1024, 'KB');
    _report('Index load, $count entries', median(totals), 'ms');
    _report(
      'Index load, $count entries: $sliceName',
      limitedSliceMs(slices),
      'ms',
      limit: sliceLimitMs,
    );
    _report(
      'Index load, $count entries: $longestSliceName',
      longestSlices.reduce(max),
      'ms',
    );
    _report(
      'Index load, $count entries: $longestPauseName',
      median(pauses),
      'ms',
    );
    final bytes = median(memory);
    _report('Index memory, $count entries', bytes / (1024 * 1024), 'MB');
    _report(
      'Index memory per entry, $count entries',
      bytes / count,
      'B',
      limit: indexBytesPerEntryLimit,
    );
  }

  /// The load of an index encrypted with the test cipher.
  Future<void> _encryptedIndexLoad(int count) async {
    onProgress?.call('Encrypted index of $count entries');
    final directory = _dir('load_encrypted_$count');
    await fill(directory, count, cipher: InsecureTestCipher());
    final totals = <double>[];
    final slices = <int>[];
    final longestSlices = <double>[];
    final pauses = <double>[];
    for (var run = 0; run < 5; run++) {
      final timing = await load(directory, count, encrypted: true);
      totals.add(timing.totalMs);
      slices.addAll(timing.slices);
      longestSlices.add(timing.sliceMaxMs);
      pauses.add(timing.pauseMs);
    }
    _report(
      'Index load, $count entries, encrypted with the test cipher',
      median(totals),
      'ms',
    );
    _report(
      'Index load, $count entries, encrypted: $sliceName',
      limitedSliceMs(slices),
      'ms',
      limit: sliceLimitMs,
    );
    _report(
      'Index load, $count entries, encrypted: $longestSliceName',
      longestSlices.reduce(max),
      'ms',
    );
    _report(
      'Index load, $count entries, encrypted: $longestPauseName',
      median(pauses),
      'ms',
    );
  }

  /// Lookups of random entries and of the 100 entries shown on a screen,
  /// in the store and, for reference, in a Map with the same keys.
  Future<void> _lookups(int count) async {
    onProgress?.call('Lookups in $count entries');
    final directory = _dir('load_$count');
    if (!directory.existsSync()) await fill(directory, count);
    final store = DiskStore(directory, maxBytes: 1 << 40);
    final all = await store.entries();
    final keys = [for (final e in all) e.key];
    final random = Random(1);
    final randomKeys = [
      for (var i = 0; i < 4096; i++) keys[random.nextInt(keys.length)],
    ];
    final recentKeys = keys.sublist(0, 100);
    final map = {for (final e in all) e.key: e};
    const rounds = 50000;

    Future<double> perLookup(
      Future<bool> Function(String key) lookup,
      List<String> sample,
    ) async {
      final times = <double>[];
      for (var run = 0; run < 6; run++) {
        final watch = Stopwatch()..start();
        for (var i = 0; i < rounds; i++) {
          if (!await lookup(sample[i % sample.length])) {
            throw StateError('lookup failed');
          }
        }
        watch.stop();
        // The first run warms up.
        if (run > 0) times.add(watch.elapsedMicroseconds / rounds);
      }
      return median(times);
    }

    double perMapLookup(List<String> sample) {
      final times = <double>[];
      for (var run = 0; run < 6; run++) {
        var found = 0;
        final watch = Stopwatch()..start();
        for (var i = 0; i < rounds; i++) {
          if (map[sample[i % sample.length]] != null) found++;
        }
        watch.stop();
        if (found != rounds) throw StateError('lookup failed');
        if (run > 0) times.add(watch.elapsedMicroseconds / rounds);
      }
      return median(times);
    }

    Future<bool> inStore(String key) async =>
        (await store.variants(key)).isNotEmpty;
    // The store API is asynchronous: much of a lookup is the await.
    Future<bool> inMapAwaited(String key) async => map[key] != null;

    _report(
      'Metadata lookup, random entries of $count',
      await perLookup(inStore, randomKeys),
      'µs',
    );
    _report(
      'Metadata lookup, 100 recent entries of $count',
      await perLookup(inStore, recentKeys),
      'µs',
    );
    _report(
      'For reference: a Map lookup, random entries of $count',
      perMapLookup(randomKeys),
      'µs',
    );
    _report(
      'For reference: a Map lookup, 100 recent entries of $count',
      perMapLookup(recentKeys),
      'µs',
    );
    _report(
      'For reference: an awaited Map lookup, random entries of $count',
      await perLookup(inMapAwaited, randomKeys),
      'µs',
    );
    await store.close();
  }

  /// The operations that look at every entry: counting, listing the
  /// entries, removing a URL (which also finds the entries stored under
  /// another key) and removing the authorized responses. Only the slices
  /// of the cache's work are limited: counting has none, and the slices of
  /// `entries()` are shown for reference (see [referenceSliceOperations]).
  Future<void> _scans(int count) async {
    onProgress?.call('Scans of $count entries');
    final directory = _dir('load_$count');
    if (!directory.existsSync()) await fill(directory, count);
    final cache = NetCache(
      store: DiskStore(directory, maxBytes: 1 << 40),
      client: FakeNetwork(),
      memoryMaxBytes: 0,
      logLevel: LogLevel.none,
    );
    try {
      await cache.count();
      final operations = <String, Future<void> Function()>{
        'count()': cache.count,
        entriesOperation: cache.entries,
        'remove(url) of a URL not stored': () =>
            cache.remove('https://other.example.com/missing.jpg'),
        'clearAuthorized() with nothing authorized': cache.clearAuthorized,
      };
      for (final MapEntry(key: name, value: operation) in operations.entries) {
        final totals = <double>[];
        final slices = <int>[];
        final longestSlices = <double>[];
        final pauses = <double>[];
        for (var run = 0; run < 5; run++) {
          final timing = await timed(operation);
          totals.add(timing.totalMs);
          slices.addAll(timing.slices);
          longestSlices.add(timing.sliceMaxMs);
          pauses.add(timing.pauseMs);
        }
        _report('$name, $count entries', median(totals), 'ms');
        if (name != 'count()') {
          _report(
            '$name, $count entries: $sliceName',
            limitedSliceMs(slices),
            'ms',
            limit: sliceLimitFor(name),
          );
          _report(
            '$name, $count entries: $longestSliceName',
            longestSlices.reduce(max),
            'ms',
          );
        }
        _report(
          '$name, $count entries: $longestPauseName',
          median(pauses),
          'ms',
        );
      }
    } finally {
      await cache.close();
    }
  }

  /// [size] in KB or MB.
  static String _sizeLabel(int size) => size >= 1024 * 1024
      ? '${size ~/ (1024 * 1024)} MB'
      : '${size ~/ 1024} KB';

  /// A body of [size] bytes.
  static Uint8List _bytes(int size) {
    final bytes = Uint8List(size);
    for (var i = 0; i < size; i++) {
      bytes[i] = i & 0xff;
    }
    return bytes;
  }

  Future<void> _diskHits(int size, {bool encrypted = false}) async {
    final label = _sizeLabel(size);
    onProgress?.call('Hits of $label${encrypted ? ', encrypted' : ''}');
    final directory = _dir('hits_${size}_$encrypted');
    // No memory layer: every hit reads the body file.
    final cache = NetCache(
      store: DiskStore(
        directory,
        maxBytes: 1 << 40,
        cipher: encrypted ? InsecureTestCipher() : null,
      ),
      client: FakeNetwork(),
      memoryMaxBytes: 0,
      logLevel: LogLevel.none,
    );
    final url = Uri.parse('https://example.com/body_$size');
    final bytes = _bytes(size);
    await cache.put(url, bytes, freshFor: const Duration(days: 1));
    final file = File('${root.path}${Platform.pathSeparator}raw_$size');
    await file.writeAsBytes(bytes, flush: true);
    final rounds = size >= 5 * 1024 * 1024 ? 20 : 100;
    final hits = <double>[];
    final reads = <double>[];
    for (var i = 0; i < rounds; i++) {
      var watch = Stopwatch()..start();
      final response = await cache.get(url);
      watch.stop();
      if (response.cacheInfo.source != CacheSource.cache ||
          response.bodyBytes.length != size) {
        throw StateError('not a hit');
      }
      hits.add(_ms(watch.elapsed));
      watch = Stopwatch()..start();
      final raw = await file.readAsBytes();
      watch.stop();
      if (raw.length != size) throw StateError('short read');
      reads.add(_ms(watch.elapsed));
    }
    _report(
      'Hit read from disk, $label body'
          '${encrypted ? ', encrypted with the test cipher' : ''}',
      median(hits),
      'ms',
    );
    if (!encrypted) {
      _report('For reference: reading the $label file', median(reads), 'ms');
    }
    await cache.close();
  }

  /// The first hit after a restart, with no memory layer: a new cache on a
  /// store that holds one entry, closed beforehand (on the command line,
  /// in a new process each time), whose files the system may still have
  /// in memory, as after a quick restart. Measured with the opening of the
  /// store, which the hit starts, and, alternately, once the store is open.
  Future<void> _firstHitsAfterRestart(int size) async {
    final label = _sizeLabel(size);
    onProgress?.call('First hits of $label after a restart');
    final directory = _dir('first_hit_$size');
    final url = 'https://example.com/first_$size';
    final cache = NetCache(
      store: DiskStore(directory, maxBytes: 1 << 40),
      client: FakeNetwork(),
      memoryMaxBytes: 0,
      logLevel: LogLevel.none,
    );
    await cache.put(url, _bytes(size), freshFor: const Duration(days: 1));
    await cache.close();
    final rounds = quick ? 5 : 15;
    final opening = <double>[];
    final open = <double>[];
    for (var i = 0; i < rounds; i++) {
      opening.add(await firstHit(directory, url, size));
      open.add(await firstHit(directory, url, size, storeOpen: true));
    }
    _report(
      'First hit after a restart, $label body, opening the store',
      median(opening),
      'ms',
    );
    _report(
      'First hit after a restart, $label body, once the store is open',
      median(open),
      'ms',
    );
  }

  Future<void> _writes(int count, {bool encrypted = false}) async {
    onProgress?.call('Writes${encrypted ? ', encrypted' : ''}');
    final cache = NetCache(
      store: DiskStore(
        _dir('writes_$encrypted'),
        maxBytes: 1 << 40,
        cipher: encrypted ? InsecureTestCipher() : null,
      ),
      client: FakeNetwork(),
      memoryMaxBytes: 0,
      logLevel: LogLevel.none,
    );
    final bytes = Uint8List(50 * 1024);
    final times = <double>[];
    for (var i = 0; i < count; i++) {
      final watch = Stopwatch()..start();
      await cache.put(
        'https://example.com/new_$i.jpg',
        bytes,
        freshFor: const Duration(days: 1),
      );
      watch.stop();
      times.add(_ms(watch.elapsed));
    }
    _report(
      'Write of a new 50 KB entry'
          '${encrypted ? ', encrypted with the test cipher' : ''}',
      median(times),
      'ms',
    );
    await cache.close();
  }

  /// Removes [count] entries that were stored again since the index was
  /// written: each has the files of two versions, which are deleted with
  /// it.
  Future<void> _removals(int count, {bool encrypted = false}) async {
    onProgress?.call(
      'Removal of $count entries${encrypted ? ', encrypted' : ''}',
    );
    final times = <double>[];
    for (var run = 0; run < 3; run++) {
      final cache = NetCache(
        store: DiskStore(
          _dir('remove_${encrypted}_$run'),
          maxBytes: 1 << 40,
          flushDelay: const Duration(hours: 1),
          cipher: encrypted ? InsecureTestCipher() : null,
        ),
        client: FakeNetwork(),
        memoryMaxBytes: 0,
        logLevel: LogLevel.none,
      );
      final urls = [
        for (var i = 0; i < count; i++) 'https://example.com/again_$i.jpg',
      ];
      for (final version in [1, 2]) {
        for (final url in urls) {
          await cache.put(
            url,
            Uint8List(256)..fillRange(0, 256, version),
            freshFor: const Duration(days: 1),
          );
        }
        if (version == 1) await cache.flush();
      }
      final watch = Stopwatch()..start();
      for (final url in urls) {
        await cache.remove(url);
      }
      // With their files deleted.
      await cache.flush();
      watch.stop();
      times.add(_ms(watch.elapsed));
      await cache.close();
    }
    _report(
      'Removal of $count entries stored again since the index was written'
          '${encrypted ? ', encrypted with the test cipher' : ''}',
      median(times),
      'ms',
    );
  }

  Future<void> _evictionAndCompaction(int entries) async {
    onProgress?.call('Eviction and compaction of $entries entries');
    final half = entries ~/ 2;
    // Eviction goes down to 90% of the limit.
    final kept = half - half ~/ 10;
    final evictions = <double>[];
    final evictionSlices = <int>[];
    final evictionLongest = <double>[];
    final evictionPauses = <double>[];
    final compactions = <double>[];
    final compactionSlices = <int>[];
    final compactionLongest = <double>[];
    final compactionPauses = <double>[];
    final writes = <double>[];
    final slowest = <double>[];
    for (var run = 0; run < 3; run++) {
      final directory = _dir('evict_$run');
      await fill(directory, entries);
      final store = DiskStore(
        directory,
        maxBytes: 1 << 40,
        maxEntries: half,
        flushDelay: const Duration(hours: 1),
      );
      final cache = NetCache(
        store: store,
        client: FakeNetwork(),
        memoryMaxBytes: 0,
        logLevel: LogLevel.none,
      );
      await store.isDiskAvailable();
      final eviction = await timed(cache.trim);
      if (await store.entryCount() != kept) throw StateError('not trimmed');
      evictions.add(eviction.totalMs);
      evictionSlices.addAll(eviction.slices);
      evictionLongest.add(eviction.sliceMaxMs);
      evictionPauses.add(eviction.pauseMs);
      // The index now has a record for each removal, which makes it more
      // than twice as long as needed: the next flush compacts it.
      final index = File('${directory.path}${Platform.pathSeparator}index');
      final before = await index.length();
      final compaction = await timed(store.flush);
      if (await index.length() >= before) throw StateError('not compacted');
      compactions.add(compaction.totalMs);
      compactionSlices.addAll(compaction.slices);
      compactionLongest.add(compaction.sliceMaxMs);
      compactionPauses.add(compaction.pauseMs);
      // A full store: one write in a while evicts, the others do not have
      // to.
      final times = <double>[];
      for (var i = 0; i < half; i++) {
        final watch = Stopwatch()..start();
        await cache.put(
          'https://example.com/steady_$i.jpg',
          _body,
          freshFor: const Duration(days: 1),
        );
        watch.stop();
        times.add(_ms(watch.elapsed));
      }
      writes.add(median(times));
      slowest.add(times.reduce(max));
      await cache.close();
    }
    _report(
      'Eviction of ${entries - kept} of $entries entries (with their files)',
      median(evictions),
      'ms',
    );
    _report(
      'Eviction of ${entries - kept} entries: $sliceName',
      limitedSliceMs(evictionSlices),
      'ms',
      limit: sliceLimitMs,
    );
    _report(
      'Eviction of ${entries - kept} entries: $longestSliceName',
      evictionLongest.reduce(max),
      'ms',
    );
    _report(
      'Eviction of ${entries - kept} entries: $longestPauseName',
      median(evictionPauses),
      'ms',
    );
    _report(
      'Compaction of the index to $kept entries',
      median(compactions),
      'ms',
    );
    _report(
      'Compaction of the index: $sliceName',
      limitedSliceMs(compactionSlices),
      'ms',
      limit: sliceLimitMs,
    );
    _report(
      'Compaction of the index: $longestSliceName',
      compactionLongest.reduce(max),
      'ms',
    );
    _report(
      'Compaction of the index: $longestPauseName',
      median(compactionPauses),
      'ms',
    );
    _report(
      'Write to a full store ($half entries), median',
      median(writes),
      'ms',
    );
    _report('Write to a full store, slowest (evicts)', median(slowest), 'ms');
  }
}
