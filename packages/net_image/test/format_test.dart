import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:net_image/net_image.dart';
import 'package:net_image/testing.dart';

const url = 'https://example.com/picture';

/// A format for bodies that start with `TEST w h`: a box of w × h logical
/// pixels.
class TestFormat extends NetImageFormat {
  TestFormat({this.maxCached = 100, this.failedRasters = 0});

  final int maxCached;

  /// How many rasterizations throw, for the first ones.
  int failedRasters;
  int parses = 0;
  final parsed = <TestImage>[];

  @override
  String get name => 'test';

  @override
  int get maxCachedImages => maxCached;

  @override
  bool canDecode(String? contentType, Uint8List head, {Uri? url}) {
    lastUrl = url;
    return head.length >= 4 && latin1.decode(head.sublist(0, 4)) == 'TEST';
  }

  /// The URL given to the last [canDecode].
  Uri? lastUrl;

  /// The options of each [parse].
  final parsedOptions = <List<NetImageFormatOptions>>[];

  @override
  Future<ParsedNetImage> parse(
    Uint8List bytes, {
    List<NetImageFormatOptions> options = const [],
  }) async {
    parses++;
    parsedOptions.add(options);
    final parts = ascii.decode(bytes).split(' ');
    if (parts.length != 3) throw const FormatException('bad test image');
    final image = TestImage(
      Size(double.parse(parts[1]), double.parse(parts[2])),
      this,
    );
    parsed.add(image);
    return image;
  }
}

class TestImage extends ParsedNetImage {
  TestImage(this.size, this.format);

  @override
  final Size size;

  final TestFormat format;

  bool disposed = false;
  final rasters = <(int, int)>[];

  @override
  Widget build(BuildContext context) =>
      const ColoredBox(key: ValueKey('vector'), color: Color(0xff00ff00));

  @override
  ui.Image toImage(int width, int height) {
    if (format.failedRasters > 0) {
      format.failedRasters--;
      throw StateError('raster failed');
    }
    rasters.add((width, height));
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

Future<void> load(WidgetTester tester) async {
  for (var i = 0; i < 5; i++) {
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
  }
  await tester.pump();
}

/// Waits for [future] while the test's fake clock runs: the cache returns
/// to the event loop between slices of its work, on the test's timers.
Future<T> completed<T>(WidgetTester tester, Future<T> future) async {
  var done = false;
  future.whenComplete(() => done = true).ignore();
  while (!done) {
    // With a duration, so that the timers due now run.
    await tester.pump(Duration.zero);
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  }
  return future;
}

Widget app(Widget child, {double ratio = 1}) => Directionality(
  textDirection: TextDirection.ltr,
  child: MediaQuery(
    data: MediaQueryData(size: const Size(400, 800), devicePixelRatio: ratio),
    child: Center(child: child),
  ),
);

final vector = find.byKey(const ValueKey('vector'));

@immutable
class TestOptions extends NetImageFormatOptions {
  const TestOptions(this.value);

  final String value;

  @override
  bool operator ==(Object other) =>
      other is TestOptions && other.value == value;

  @override
  int get hashCode => value.hashCode;
}

void main() {
  late FakeNetImage images;
  late TestFormat format;

  setUp(() {
    images = FakeNetImage();
    NetImage.debugOverride = images;
    format = TestFormat();
    NetImage.configure(formats: [format]);
  });

  tearDown(() {
    NetImage.debugOverride = null;
    NetImage.resetConfiguration();
  });

  void serve(String body, {String? contentType}) => images.image(
    url,
    bytes: utf8.encode(body),
    headers: {'cache-control': 'max-age=3600', 'content-type': ?contentType},
  );

  group('looksLikeSvg', () {
    bool svg(String body, [String? type]) =>
        NetImageFormat.looksLikeSvg(type, utf8.encode(body));

    test('by Content-Type or by the first element', () {
      expect(svg('<svg xmlns="http://www.w3.org/2000/svg"/>'), isTrue);
      expect(svg('<svg>'), isTrue);
      expect(svg('<SVG viewBox="0 0 1 1">'), isTrue);
      expect(svg('anything', 'image/svg+xml; charset=utf-8'), isTrue);
      expect(svg('<svg/>', 'text/plain'), isTrue);
      expect(svg('<svg/>', 'application/octet-stream'), isTrue);
      expect(svg('<html><svg/></html>'), isFalse);
      expect(svg('<svgx>'), isFalse);
      expect(svg('{"svg": true}'), isFalse);
    });

    test('after a BOM, a declaration, comments and a DOCTYPE', () {
      final body =
          '﻿  <?xml version="1.0" encoding="UTF-8"?>\n'
          '<!-- Generator: an editor -->\n'
          '<!DOCTYPE svg PUBLIC "-//W3C//DTD SVG 1.1//EN" '
          '"http://www.w3.org/Graphics/SVG/1.1/DTD/svg11.dtd" '
          '[ <!ENTITY ns "http://www.w3.org/2000/svg"> ]>\n'
          '<!-- ${'x' * 2000} -->\n'
          '<svg xmlns="&ns;"/>';
      expect(svg(body), isTrue);
    });

    test('only within the first 4 KB', () {
      expect(svg('<!-- ${'x' * 5000} --><svg/>'), isFalse);
    });

    test('a raster body is not SVG, whatever its Content-Type', () {
      expect(
        NetImageFormat.looksLikeSvg(
          'image/svg+xml',
          FakeNetImage.solidPng(1, 1),
        ),
        isFalse,
      );
    });
  });

  testWidgets('an unregistered SVG fails with a hint, and stays stored', (
    tester,
  ) async {
    NetImage.configure(formats: []);
    serve(
      '<svg xmlns="http://www.w3.org/2000/svg"/>',
      contentType: 'text/plain',
    );
    final errors = <NetImageLoadException>[];
    await tester.pumpWidget(app(NetImage(url, onError: errors.add)));
    await load(tester);
    final error = errors.single as NetImageDecodeException;
    expect(error.message, contains('net_svg'));
    expect(error.message, contains('NetImage.configure(formats: [svgFormat])'));
    expect(await images.cache.contains(url), isTrue);
  });

  testWidgets('without a fit, a format uses contain and a raster image '
      'scaleDown; a given fit applies to both', (tester) async {
    serve('TEST 30 10');
    const rasterUrl = 'https://example.com/raster';
    images.image(
      rasterUrl,
      bytes: FakeNetImage.solidPng(30, 10),
      headers: {'cache-control': 'max-age=3600'},
    );
    Future<void> show(BoxFit? fit) async {
      await tester.pumpWidget(
        app(
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              NetImage(url, width: 60, height: 60, fit: fit),
              NetImage(rasterUrl, width: 60, height: 60, fit: fit),
            ],
          ),
        ),
      );
      await load(tester);
    }

    FittedBox fitted() => tester.widget<FittedBox>(
      find.ancestor(of: vector, matching: find.byType(FittedBox)).first,
    );
    RawImage raw() => tester.widget<RawImage>(
      find
          .descendant(
            of: find.byWidgetPredicate(
              (w) => w is NetImage && w.url == rasterUrl,
            ),
            matching: find.byType(RawImage),
          )
          .last,
    );

    await show(null);
    expect(fitted().fit, BoxFit.contain);
    // 30 × 10 contained in 60 × 60: drawn twice as large, 60 × 20.
    expect(tester.getSize(vector), const Size(30, 10));
    expect(
      tester.getBottomRight(vector) - tester.getTopLeft(vector),
      const Offset(60, 20),
    );
    expect(raw().fit, BoxFit.scaleDown);

    await show(BoxFit.fill);
    expect(fitted().fit, BoxFit.fill);
    expect(raw().fit, BoxFit.fill);

    // As Image: fill with a center slice.
    await tester.pumpWidget(
      app(
        NetImage(
          rasterUrl,
          width: 60,
          height: 60,
          centerSlice: const Rect.fromLTWH(1, 1, 2, 2),
        ),
      ),
    );
    await load(tester);
    expect(raw().fit, BoxFit.fill);
  });

  testWidgets('a registered format is drawn by its widget', (tester) async {
    serve('TEST 30 10');
    NetImageLoadInfo? info;
    await tester.pumpWidget(
      app(NetImage(url, width: 60, height: 20, onLoad: (i) => info = i)),
    );
    await load(tester);
    expect(vector, findsOneWidget);
    expect(find.byType(RawImage), findsNothing);
    expect(info?.format, 'test');
    expect(info?.source, NetImageSource.network);
    expect(tester.getSize(find.byType(NetImage)), const Size(60, 20));
  });

  testWidgets('shown again in the first frame from the parsed image', (
    tester,
  ) async {
    serve('TEST 30 10');
    await tester.pumpWidget(app(const NetImage(url)));
    await load(tester);
    await tester.pumpWidget(app(const SizedBox()));
    PaintingBinding.instance.imageCache
      ..clear()
      ..clearLiveImages();
    NetImageLoadInfo? info;
    await tester.pumpWidget(app(NetImage(url, onLoad: (i) => info = i)));
    expect(vector, findsOneWidget);
    expect(info?.source, NetImageSource.memory);
    expect(info?.format, 'test');
    expect(format.parses, 1);
    expect(images.requests(url), 1);
  });

  testWidgets('format options are passed to parse and part of the key', (
    tester,
  ) async {
    serve('TEST 30 10');
    await tester.pumpWidget(
      app(const NetImage(url, formatOptions: [TestOptions('a')])),
    );
    await load(tester);
    expect(format.parsedOptions.single, const [TestOptions('a')]);
    expect(format.lastUrl, Uri.parse(url));

    // Other options: parsed again from the stored body.
    await tester.pumpWidget(
      app(const NetImage(url, formatOptions: [TestOptions('b')])),
    );
    await load(tester);
    expect(format.parses, 2);
    expect(format.parsedOptions.last, const [TestOptions('b')]);

    // The same options again: shown from the parsed image.
    await tester.pumpWidget(app(const SizedBox()));
    PaintingBinding.instance.imageCache
      ..clear()
      ..clearLiveImages();
    await tester.pumpWidget(
      app(const NetImage(url, formatOptions: [TestOptions('a')])),
    );
    expect(vector, findsOneWidget);
    expect(format.parses, 2);
    expect(images.requests(url), 1);
  });

  test('the provider key holds the format options', () {
    const a = NetImageProvider(url, formatOptions: [TestOptions('a')]);
    const b = NetImageProvider(url, formatOptions: [TestOptions('b')]);
    const config = ImageConfiguration.empty;
    expect(a.keyFor(config), isNot(b.keyFor(config)));
    expect(
      a.keyFor(config),
      const NetImageProvider(
        url,
        formatOptions: [TestOptions('a')],
      ).keyFor(config),
    );
    expect(a, isNot(b));
  });

  for (final brand in ['avif', 'heic', 'mif1']) {
    testWidgets('an undecodable $brand body fails with a hint, stays stored, '
        'and is not downloaded again', (tester) async {
      NetImage.configure(formats: []);
      final body = Uint8List(32);
      body.setAll(0, [0, 0, 0, 24, ...ascii.encode('ftyp')]);
      body.setAll(8, ascii.encode(brand == 'mif1' ? 'xxxx' : brand));
      body.setAll(16, ascii.encode(brand == 'mif1' ? 'mif1' : 'xxxx'));
      images.image(
        url,
        bytes: body,
        headers: {'cache-control': 'max-age=3600'},
      );
      final errors = <NetImageLoadException>[];
      await tester.pumpWidget(app(NetImage(url, onError: errors.add)));
      await load(tester);
      final error = errors.single as NetImageDecodeException;
      expect(error.message, contains('AVIF or HEIC'));
      expect(await images.cache.contains(url), isTrue);
      expect(images.requests(url), 1);
    });
  }

  testWidgets('an undecodable AVIF body read from the store is downloaded '
      'once more before the hint', (tester) async {
    NetImage.configure(formats: []);
    final body = Uint8List(32)
      ..setAll(0, [0, 0, 0, 24, ...ascii.encode('ftypavif')]);
    images.image(url, bytes: body, headers: {'cache-control': 'max-age=3600'});
    await tester.runAsync(() => images.cache.prefetch(Uri.parse(url)));
    final errors = <NetImageLoadException>[];
    await tester.pumpWidget(app(NetImage(url, onError: errors.add)));
    await load(tester);
    expect(images.requests(url), 2);
    expect(errors.single.message, contains('AVIF or HEIC'));
    expect(await images.cache.contains(url), isTrue);
  });

  testWidgets('a stale parsed image is checked with the server', (
    tester,
  ) async {
    serve('TEST 30 10');
    await tester.pumpWidget(app(const NetImage(url)));
    await load(tester);
    await tester.pumpWidget(app(const SizedBox()));
    PaintingBinding.instance.imageCache.clear();
    images.clock.advance(const Duration(hours: 2));
    await tester.pumpWidget(app(const NetImage(url)));
    for (var i = 0; vector.evaluate().isEmpty && i < 200; i++) {
      await tester.pump(Duration.zero);
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    }
    expect(vector, findsOneWidget, reason: 'the image within 200 turns');
    expect(images.requests(url), 2);
    // The second request started the automatic trim of the cache: wait,
    // with a limit, for its end, so that it leaves no timer.
    final trim = images.cache.trim();
    var trimmed = false;
    trim.whenComplete(() => trimmed = true).ignore();
    for (var i = 0; !trimmed && i < 200; i++) {
      await tester.pump(Duration.zero);
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    }
    expect(trimmed, isTrue, reason: 'the end of the trim within 200 turns');
    await trim;
  });

  testWidgets('evict, clearAll and clearAuthorized drop the parsed image', (
    tester,
  ) async {
    serve('TEST 30 10');
    await tester.pumpWidget(app(const NetImage(url)));
    await load(tester);
    final first = format.parsed.single;
    await NetImage.evict(url);
    await load(tester);
    expect(format.parses, 2);
    expect(first.disposed, isTrue);
    await NetImage.clearAll();
    await load(tester);
    expect(format.parses, 3);
    expect(format.parsed[1].disposed, isTrue);
  });

  testWidgets('clearAuthorized drops an authorized parsed image', (
    tester,
  ) async {
    serve('TEST 30 10');
    await tester.pumpWidget(
      app(const NetImage(url, headers: {'authorization': 'Bearer a'})),
    );
    await load(tester);
    expect(vector, findsOneWidget);
    await completed(tester, NetImage.clearAuthorized());
    // The headers of the next user (those of before the call are not sent
    // again).
    await tester.pumpWidget(
      app(const NetImage(url, headers: {'authorization': 'Bearer b'})),
    );
    await load(tester);
    expect(format.parses, 2);
    expect(format.parsed.first.disposed, isTrue);
  });

  testWidgets('the parsed image is disposed only when no widget shows it', (
    tester,
  ) async {
    NetImage.configure(formats: [format = TestFormat(maxCached: 0)]);
    serve('TEST 30 10');
    await tester.pumpWidget(app(const NetImage(url)));
    await load(tester);
    expect(vector, findsOneWidget);
    expect(format.parsed.single.disposed, isFalse);
    await tester.pumpWidget(app(const SizedBox()));
    expect(format.parsed.single.disposed, isTrue);
  });

  testWidgets('a parsed image whose raster fails is disposed', (tester) async {
    NetImage.configure(
      formats: [format = TestFormat(maxCached: 0, failedRasters: 1)],
    );
    serve('TEST 30 10');
    final errors = <NetImageLoadException>[];
    await tester.pumpWidget(app(NetImage(url, onError: errors.add)));
    await load(tester);
    expect(errors.single, isA<NetImageDecodeException>());
    expect(format.parsed.single.disposed, isTrue);
  });

  testWidgets('a parse error is a decode error, retried once from the '
      'network when stored', (tester) async {
    serve('TEST broken');
    final errors = <NetImageLoadException>[];
    await tester.pumpWidget(app(NetImage(url, onError: errors.add)));
    await load(tester);
    expect(errors.single, isA<NetImageDecodeException>());
    expect(await images.cache.contains(url), isFalse);

    await images.cache.put(
      url,
      utf8.encode('TEST broken'),
      freshFor: const Duration(hours: 1),
    );
    serve('TEST 30 10');
    errors.clear();
    await tester.pumpWidget(app(NetImage(url, key: const ValueKey(2))));
    await load(tester);
    expect(vector, findsOneWidget);
    expect(images.requests(url), 2);
  });

  testWidgets('a format replaced by a raster image on update', (tester) async {
    serve('TEST 30 10');
    await tester.pumpWidget(app(const NetImage(url)));
    await load(tester);
    expect(vector, findsOneWidget);
    await NetImage.put(
      url,
      FakeNetImage.solidPng(8, 8),
      freshFor: const Duration(hours: 1),
    );
    await load(tester);
    await tester.pump(const Duration(seconds: 1));
    expect(images.requests(url), 1);
    expect(vector, findsNothing);
    expect(find.byType(RawImage), findsOneWidget);
  });

  testWidgets('a thumbnail of another format stays until the image shows', (
    tester,
  ) async {
    serve('TEST 30 10');
    images.pending(
      'https://example.com/full.png',
      Future.delayed(
        const Duration(seconds: 1),
        () => throw StateError('never'),
      ),
    );
    await tester.pumpWidget(
      app(
        const NetImage(
          'https://example.com/full.png',
          thumbnailUrl: url,
          width: 30,
          height: 10,
        ),
      ),
    );
    await load(tester);
    expect(vector, findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
  });

  group('NetImageProvider', () {
    Future<ImageInfo> resolve(
      WidgetTester tester,
      NetImageProvider provider, {
      double ratio = 1,
    }) async {
      ImageInfo? result;
      Object? failure;
      final stream = provider.resolve(
        ImageConfiguration(devicePixelRatio: ratio),
      );
      final listener = ImageStreamListener(
        (info, _) => result = info,
        onError: (e, _) => failure = e,
      );
      stream.addListener(listener);
      await load(tester);
      stream.removeListener(listener);
      if (failure != null) throw failure!;
      return result!;
    }

    testWidgets('rasterizes at the size of the image times the ratio', (
      tester,
    ) async {
      serve('TEST 30 10');
      final info = await resolve(tester, const NetImageProvider(url), ratio: 2);
      expect(info.image.width, 60);
      expect(info.image.height, 20);
      expect(info.scale, 2);
    });

    testWidgets('rasterizes within the resize, enlarging', (tester) async {
      serve('TEST 30 10');
      final info = await resolve(
        tester,
        const NetImageProvider(
          url,
          resize: NetImageResize.exact(width: 300, height: 300),
        ),
      );
      expect((info.image.width, info.image.height), (300, 100));
      final cover = await resolve(
        tester,
        const NetImageProvider(
          url,
          resize: NetImageResize.exact(width: 300, height: 300, cover: true),
        ),
      );
      expect((cover.image.width, cover.image.height), (900, 300));
    });

    testWidgets('never larger than the screen', (tester) async {
      serve('TEST 30000 10000');
      final view = tester.view.physicalSize;
      final info = await resolve(tester, const NetImageProvider(url));
      expect(info.image.width, lessThanOrEqualTo(view.width));
      expect(info.image.height, lessThanOrEqualTo(view.height));
      expect(info.image.width / info.image.height, closeTo(3, 0.01));
    });

    testWidgets('uses 300 × 150 for an image without a size', (tester) async {
      serve('TEST 0 0');
      final info = await resolve(tester, const NetImageProvider(url));
      expect((info.image.width, info.image.height), (300, 150));
    });
  });
}
