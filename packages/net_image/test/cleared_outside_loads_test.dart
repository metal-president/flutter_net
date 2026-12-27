// A load of an authorized request that is in progress when its cache is
// cleared without `NetImage.clearAuthorized` or `NetImage.clearAll` (a
// sign-out or a clear of another tab of the site, which the cache follows,
// or a `clearAuthorized` or `clear` that the app calls on the cache
// itself) ends as at a sign-out: its image is for nobody, and neither the
// next user nor the cache of parsed images gets it.
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:net_cache/net_cache.dart';
import 'package:net_image/net_image.dart';
import 'package:net_image/src/format.dart';
import 'package:net_image/src/registry.dart';
import 'package:net_image/testing.dart';

const url = 'https://example.com/me.svg';

/// Pumps, and lets real time pass, until [done] holds: 20 s at most.
Future<void> until(WidgetTester tester, bool Function() done) async {
  final watch = Stopwatch()..start();
  while (!done()) {
    if (watch.elapsed > const Duration(seconds: 20)) {
      fail('Not done within 20 s');
    }
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
  }
  await tester.pump();
}

/// Pumps, and lets a little real time pass: for what must not happen.
Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 3; i++) {
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
  }
  await tester.pump();
}

/// A store in memory whose [elsewhere] tells the sign-outs and clears of
/// another store of the same storage, as another tab's would.
final class _Shared extends CacheStore {
  final inner = MemoryStore(maxBytes: 1 << 20);

  // Closed by the tear-down of each test.
  // ignore: close_sinks
  final elsewhere = StreamController<CacheClearScope>.broadcast();

  @override
  Stream<CacheClearScope> get clearedElsewhere => elsewhere.stream;

  @override
  int get maxBytes => inner.maxBytes;
  @override
  int? get maxEntries => inner.maxEntries;
  @override
  Duration? get maxUnusedAge => inner.maxUnusedAge;
  @override
  Future<List<CacheEntry>> variants(String key) => inner.variants(key);
  @override
  Future<CacheEntry?> get(String id) => inner.get(id);
  @override
  Future<List<CacheEntry>> entries() => inner.entries();
  @override
  Future<StoredResponse?> openRead(CacheEntry entry) => inner.openRead(entry);
  @override
  Future<CacheWriter> openWrite(CacheEntry entry) => inner.openWrite(entry);
  @override
  Future<void> update(CacheEntry entry) => inner.update(entry);
  @override
  Future<void> touch(String id, DateTime time) => inner.touch(id, time);
  @override
  Future<void> remove(String id) => inner.remove(id);
  @override
  Future<void> clear() => inner.clear();
  @override
  Future<int> totalBytes() => inner.totalBytes();
  @override
  Future<void> flush() => inner.flush();
  @override
  Future<void> close() => inner.close();
}

/// A format for bodies that start with `TEST w`: a box of w × w pixels,
/// whose parsing waits for [gate] when it is set.
class GatedFormat extends NetImageFormat {
  Completer<void>? gate;
  final started = <Completer<void>>[];
  var parses = 0;
  final parsed = <GatedImage>[];

  /// Whether parsing fails, once [gate] is over.
  var fail = false;

  /// Called when a parsed image is rasterized.
  void Function()? onRaster;

  @override
  String get name => 'test';

  @override
  bool canDecode(String? contentType, Uint8List head, {Uri? url}) =>
      head.length >= 4 && latin1.decode(head.sublist(0, 4)) == 'TEST';

  @override
  Future<ParsedNetImage> parse(
    Uint8List bytes, {
    List<NetImageFormatOptions> options = const [],
  }) async {
    parses++;
    final gate = this.gate;
    if (gate != null) {
      final waiting = Completer<void>()..complete();
      started.add(waiting);
      await gate.future;
    }
    if (fail) throw const FormatException('Not an image.');
    final side = double.parse(ascii.decode(bytes).split(' ')[1]);
    final image = GatedImage(Size(side, side), onRaster);
    parsed.add(image);
    return image;
  }
}

class GatedImage extends ParsedNetImage {
  GatedImage(this.size, this.onRaster);

  @override
  final Size size;
  final void Function()? onRaster;
  var disposed = false;

  @override
  Widget build(BuildContext context) => const SizedBox();

  @override
  ui.Image toImage(int width, int height) {
    onRaster?.call();
    final recorder = ui.PictureRecorder();
    Canvas(recorder).drawRect(
      Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
      Paint()..color = const Color(0xff00ff00),
    );
    final picture = recorder.endRecording();
    final image = picture.toImageSync(width, height);
    picture.dispose();
    return image;
  }

  @override
  void dispose() => disposed = true;
}

/// What a listener that uses the provider itself, as `precacheImage` or a
/// `DecorationImage` does, got.
final class Direct {
  Direct(NetImageProvider provider) {
    stream = provider.resolve(ImageConfiguration.empty);
    listener = ImageStreamListener(
      (info, _) {
        images.add(info.image.width);
        info.dispose();
      },
      onChunk: chunks.add,
      onError: (error, _) => errors.add(error),
    );
    stream.addListener(listener);
  }

  late final ImageStream stream;
  late final ImageStreamListener listener;

  /// The widths of the images it got: 1 is the empty image of a load
  /// that ended for a sign-out.
  final images = <int>[];
  final chunks = <ImageChunkEvent>[];
  final errors = <Object>[];

  void close() => stream.removeListener(listener);
}

void main() {
  late _Shared store;
  late NetCache cache;
  late List<String?> sent;

  /// When set, the network answers once it completes.
  Completer<void>? networkGate;

  setUp(() {
    networkGate = null;
    NetImageRegistry.takeAuthorized();
    NetImageRegistry.debugRequestedWithCredentials.clear();
    store = _Shared();
    sent = [];
    final network = FakeNetwork(
      fallback: (request) async {
        final user = request.headers['authorization'];
        sent.add(user);
        await networkGate?.future;
        return FakeResponse(
          200,
          body: utf8.encode(switch (user) {
            'Bearer a' => 'TEST 8',
            'Bearer b' => 'TEST 16',
            _ => 'TEST 4',
          }),
          headers: {'cache-control': 'max-age=3600'},
        );
      },
    );
    cache = NetCache(
      store: store,
      client: network,
      retry: RetryOptions.none,
      logLevel: LogLevel.none,
    );
  });

  tearDown(() async {
    await store.elsewhere.close();
    await cache.close();
    NetImage.resetConfiguration();
  });

  /// Runs [clear], and waits (in real time) until the cache has told its
  /// clear, and [clear] has ended.
  Future<void> clearedBy(
    WidgetTester tester,
    Future<void> Function(NetCache cache) clear,
  ) => tester.runAsync(() async {
    final told = cache.updates.firstWhere(
      (change) => change.type == CacheChangeType.cleared,
    );
    await clear(cache);
    await told.timeout(const Duration(seconds: 20));
  });

  /// A load of the next user gets their own image, from the network.
  Future<void> nextUserGetsTheirs(WidgetTester tester) async {
    final next = Direct(
      NetImageProvider(
        url,
        cache: cache,
        headers: const {'authorization': 'Bearer b'},
      ),
    );
    addTearDown(next.close);
    await until(tester, () => next.images.isNotEmpty);
    expect(next.images, [16]);
    expect(sent, ['Bearer a', 'Bearer b']);
  }

  final clears = <String, Future<void> Function(NetCache cache)>{
    'another tab signs out': (cache) async =>
        store.elsewhere.add(CacheClearScope.authorized),
    'another tab clears the cache': (cache) async =>
        store.elsewhere.add(CacheClearScope.all),
    'the app calls clearAuthorized of the cache': (cache) =>
        cache.clearAuthorized().then((_) {}),
    'the app calls clear of the cache': (cache) => cache.clear(),
  };

  for (final MapEntry(key: how, value: clear) in clears.entries) {
    testWidgets('a parse in progress when $how ends, and the next user gets '
        'their own image', (tester) async {
      final format = GatedFormat()..gate = Completer<void>();
      NetImage.configure(formats: [format]);
      final ofA = Direct(
        NetImageProvider(
          url,
          cache: cache,
          headers: const {'authorization': 'Bearer a'},
        ),
      );
      await until(tester, () => format.started.isNotEmpty);
      expect(format.started, hasLength(1));
      await clearedBy(tester, clear);
      expect(await tester.runAsync(cache.entries), isEmpty);
      format.gate!.complete();
      format.gate = null;
      await until(tester, () => ofA.images.isNotEmpty);
      // The empty image of a load that ended for a sign-out.
      expect(ofA.images, [1]);
      ofA.close();
      await settle(tester);
      expect(ParsedImageCache.lookup(url, cache), isNull);
      await nextUserGetsTheirs(tester);
    });

    testWidgets('a request in progress when $how ends as at a sign-out, and '
        'the next user gets their own image', (tester) async {
      final format = GatedFormat();
      NetImage.configure(formats: [format]);
      networkGate = Completer<void>();
      final ofA = Direct(
        NetImageProvider(
          url,
          cache: cache,
          headers: const {'authorization': 'Bearer a'},
        ),
      );
      await until(tester, () => sent.isNotEmpty);
      await clearedBy(tester, clear);
      networkGate!.complete();
      networkGate = null;
      await until(tester, () => ofA.images.isNotEmpty);
      expect(ofA.images, [1]);
      ofA.close();
      await settle(tester);
      expect(ParsedImageCache.lookup(url, cache), isNull);
      await nextUserGetsTheirs(tester);
    });
  }

  testWidgets('a parse in progress of a request without credentials goes on '
      'when the app calls clearAuthorized of the cache', (tester) async {
    final format = GatedFormat()..gate = Completer<void>();
    NetImage.configure(formats: [format]);
    final open = Direct(NetImageProvider(url, cache: cache));
    addTearDown(open.close);
    await until(tester, () => format.started.isNotEmpty);
    expect(format.started, hasLength(1));
    await clearedBy(tester, (cache) => cache.clearAuthorized());
    format.gate!.complete();
    format.gate = null;
    await until(tester, () => open.images.isNotEmpty);
    expect(open.images, [4]);
    expect(sent, [null]);
  });
}
