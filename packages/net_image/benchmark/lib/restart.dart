// The benchmark of the images shown after a restart: 12 `NetImage`s in a
// grid, from a `NetCache` with a `DiskStore` and no network. One run of the
// app measures once: a first run fills the store from a fake network, and
// each run after it starts with the store on disk and nothing in memory.
// bin/restart.dart starts the runs, as new processes of the desktop app,
// and takes the medians.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:net_cache/io.dart';
import 'package:net_cache/net_cache.dart';
import 'package:net_cache/testing.dart';
import 'package:net_image/net_image.dart';

import 'pictures.dart';

/// The name of the environment variable that makes the app run this
/// benchmark once, as a JSON object: `kind` (a name of [RestartImages]),
/// `mode` (`network`, the first run, which fills the store in the
/// directory, or `restart`, with the store filled), `directory`, and for
/// the first run, `pictures`: the directory of the 12 pictures of the kind,
/// `0.jpg` to `11.jpg`, that the network returns.
const restartBenchmarkVariable = 'NET_IMAGE_RESTART_BENCHMARK';

/// The start of the line that the app prints with the result of a run, as
/// JSON (see [RestartTiming]).
const restartResultPrefix = 'NET_IMAGE_RESTART_RESULT ';

/// The width and height of each picture in the grid.
const shownWidth = 341.0;
const shownHeight = 256.0;

/// The times of one run, in milliseconds from the first build of the
/// grid.
typedef RestartTiming = ({
  /// The end of the frame after the 12th image was shown (its `onLoad`).
  double shown,

  /// The 12th `onLoad`.
  double lastLoad,

  /// The first call of the cache to its store (when a `DiskStore` starts
  /// to open), or null without one.
  double? storeFirstCall,

  /// The end of the 12th body read from the store, or null when the
  /// bodies came from the network.
  double? bodiesRead,
});

/// Runs the benchmark once, as [restartBenchmarkVariable] in the
/// environment asks, prints the result after [restartResultPrefix] and
/// ends the process (with exit code 1, and the error on stderr, when the
/// run fails). Returns false without that variable.
Future<bool> runRestartBenchmarkIfAsked() async {
  final variable = Platform.environment[restartBenchmarkVariable];
  if (variable == null) return false;
  final RestartImages kind;
  final String mode;
  final RestartTiming timing;
  try {
    final config = jsonDecode(variable) as Map<String, Object?>;
    kind = RestartImages.values.byName(config['kind']! as String);
    mode = config['mode']! as String;
    final pictures = config['pictures'] as String?;
    timing = await showImages(
      kind,
      Directory(config['directory']! as String),
      fromNetwork: switch (mode) {
        'network' => [
          for (var i = 0; i < 12; i++)
            File('$pictures${Platform.pathSeparator}$i.jpg').readAsBytesSync(),
        ],
        'restart' => null,
        _ => throw ArgumentError.value(mode, 'mode'),
      },
    );
  } on Object catch (error) {
    // The app would stay open: the driver sees the failure in the exit code.
    stderr.writeln('the run failed: $error');
    await stderr.flush();
    exit(1);
  }
  final result = {
    'os': Platform.operatingSystem,
    'osVersion': Platform.operatingSystemVersion,
    'cpus': Platform.numberOfProcessors,
    'dart': Platform.version.split(' ').first,
    'aot': const bool.fromEnvironment('dart.vm.product') || kProfileMode,
    'kind': kind.name,
    'mode': mode,
    'shown': timing.shown,
    'lastLoad': timing.lastLoad,
    'storeFirstCall': timing.storeFirstCall,
    'bodiesRead': timing.bodiesRead,
  };
  stdout.writeln('$restartResultPrefix${jsonEncode(result)}');
  await stdout.flush();
  exit(0);
}

/// Shows the 12 pictures of [kind] in a grid, from a cache on [directory]
/// without a fade, and returns when they were shown. [fromNetwork]: for
/// the first run, the 12 bodies that the network returns, which the cache
/// stores (the directory has none); null when they are all stored, and a
/// request to the network fails.
Future<RestartTiming> showImages(
  RestartImages kind,
  Directory directory, {
  required List<Uint8List>? fromNetwork,
}) async {
  final bodies = fromNetwork;
  final clock = Stopwatch()..start();
  final store = TimedStore(
    DiskStore(directory, maxBytes: 200 * 1024 * 1024),
    clock,
  );
  final cache = NetCache(
    store: store,
    client: FakeNetwork(
      fallback: (request) {
        if (bodies == null) throw StateError('the network was asked');
        final index = int.parse(request.url.pathSegments.last.split('.').first);
        return FakeResponse(
          200,
          body: bodies[index],
          headers: const {
            'content-type': 'image/jpeg',
            'cache-control': 'max-age=86400',
          },
        );
      },
    ),
    freshness: FreshnessOptions.images,
  );
  final loads = <int, int>{};
  final allLoaded = Completer<void>();
  int? built;
  WidgetsFlutterBinding.ensureInitialized();
  runApp(
    _Grid(
      kind: kind,
      cache: cache,
      onBuild: () => built ??= clock.elapsedMicroseconds,
      onLoad: (index) {
        loads[index] ??= clock.elapsedMicroseconds;
        if (loads.length == 12 && !allLoaded.isCompleted) {
          allLoaded.complete();
        }
      },
      // A failed image never loads: the run fails at once.
      onError: (index, error) {
        if (!allLoaded.isCompleted) {
          allLoaded.completeError(
            StateError('image ${imageUrl(kind, index)} failed: $error'),
          );
        }
      },
    ),
  );
  await allLoaded.future;
  await WidgetsBinding.instance.endOfFrame;
  final shown = clock.elapsedMicroseconds;
  await cache.close();
  final start = built!;
  double since(int microseconds) => (microseconds - start) / 1000;
  final reads = store.bodiesRead;
  return (
    shown: since(shown),
    lastLoad: since(loads.values.reduce((a, b) => a > b ? a : b)),
    storeFirstCall: store.firstCall == null ? null : since(store.firstCall!),
    bodiesRead: bodies != null || reads.length < 12
        ? null
        : since(reads.reduce((a, b) => a > b ? a : b)),
  );
}

class _Grid extends StatelessWidget {
  const _Grid({
    required this.kind,
    required this.cache,
    required this.onBuild,
    required this.onLoad,
    required this.onError,
  });

  final RestartImages kind;
  final NetCache cache;
  final void Function() onBuild;
  final void Function(int index) onLoad;
  final void Function(int index, NetImageLoadException error) onError;

  @override
  Widget build(BuildContext context) {
    onBuild();
    return Directionality(
      textDirection: TextDirection.ltr,
      child: Wrap(
        children: [
          for (var i = 0; i < 12; i++)
            SizedBox(
              width: shownWidth,
              height: shownHeight,
              child: NetImage(
                imageUrl(kind, i).toString(),
                cache: cache,
                width: shownWidth,
                height: shownHeight,
                fit: BoxFit.cover,
                fadeIn: NetImageFadeIn.never,
                onLoad: (_) => onLoad(i),
                onError: (error) => onError(i, error),
              ),
            ),
        ],
      ),
    );
  }
}

/// A store that passes every call on to [store], and notes, on [clock],
/// the first call (when a `DiskStore` starts to open) and the end of each
/// body read with [openRead]. It adds a step to each call, the same in
/// every version measured.
///
/// It does not pass on `beforeClear`, so that it builds with the versions
/// of net_cache before that call: the benchmark clears nothing.
final class TimedStore extends CacheStore {
  TimedStore(this.store, this.clock);

  final CacheStore store;
  final Stopwatch clock;

  /// When the first call came, in microseconds of [clock].
  int? firstCall;

  /// When each body read with [openRead] ended, in microseconds of
  /// [clock].
  final bodiesRead = <int>[];

  T _call<T>(T Function() call) {
    firstCall ??= clock.elapsedMicroseconds;
    return call();
  }

  @override
  int get maxBytes => store.maxBytes;

  @override
  int? get maxEntries => store.maxEntries;

  @override
  Duration? get maxUnusedAge => store.maxUnusedAge;

  @override
  bool get keepsEvictionOrder => store.keepsEvictionOrder;

  @override
  bool get keepsPartialBodies => store.keepsPartialBodies;

  @override
  Future<List<CacheEntry>> variants(String key) =>
      _call(() => store.variants(key));

  @override
  Future<CacheEntry?> get(String id) => _call(() => store.get(id));

  @override
  Future<List<CacheEntry>> entries() => _call(store.entries);

  @override
  Future<List<String>> findIds(bool Function(EntrySummary entry) test) =>
      _call(() => store.findIds(test));

  @override
  Future<StoredResponse?> openRead(CacheEntry entry) => _call(() async {
    final stored = await store.openRead(entry);
    if (stored == null) return null;
    return StoredResponse(
      stored.headers,
      stored.body.transform(
        StreamTransformer.fromHandlers(
          handleDone: (sink) {
            bodiesRead.add(clock.elapsedMicroseconds);
            sink.close();
          },
        ),
      ),
      replacedBy: stored.replacedBy,
    );
  });

  @override
  Future<StoredResponse?> openReadRange(CacheEntry entry, int start, int end) =>
      _call(() => store.openReadRange(entry, start, end));

  @override
  Future<Map<String, String>?> readHeaders(CacheEntry entry) =>
      _call(() => store.readHeaders(entry));

  @override
  Future<CacheWriter> openWrite(CacheEntry entry) =>
      _call(() => store.openWrite(entry));

  @override
  Future<void> update(CacheEntry entry) => _call(() => store.update(entry));

  @override
  Future<void> touch(String id, DateTime time) =>
      _call(() => store.touch(id, time));

  @override
  Future<void> remove(String id) => _call(() => store.remove(id));

  @override
  Future<void> clear() => _call(store.clear);

  @override
  Future<int> totalBytes() => _call(store.totalBytes);

  @override
  Future<int> entryCount() => _call(store.entryCount);

  @override
  Future<List<EvictionCandidate>> evictionCandidates({
    required int count,
    required DateTime now,
    Set<String> skip = const {},
  }) =>
      _call(() => store.evictionCandidates(count: count, now: now, skip: skip));

  @override
  Future<bool> keepPartial(CacheWriter writer, CacheEntry partial) =>
      _call(() => store.keepPartial(writer, partial));

  @override
  Future<CacheEntry?> partialBody(String key) =>
      _call(() => store.partialBody(key));

  @override
  Future<List<CacheEntry>> partialBodies() => _call(store.partialBodies);

  @override
  Future<Stream<List<int>>?> openReadPartial(CacheEntry partial) =>
      _call(() => store.openReadPartial(partial));

  @override
  Future<CacheWriter> openWriteAfterPartial(
    CacheEntry entry,
    CacheEntry partial,
  ) => _call(() => store.openWriteAfterPartial(entry, partial));

  @override
  Future<void> removePartial(String key) =>
      _call(() => store.removePartial(key));

  @override
  Future<void> flush() => _call(store.flush);

  @override
  Future<void> close() => store.close();
}
