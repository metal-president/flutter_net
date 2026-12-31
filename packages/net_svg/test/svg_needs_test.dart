import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:net_image/net_image.dart';
import 'package:net_image/testing.dart';
import 'package:net_svg/net_svg.dart';
import 'package:net_svg/src/svg_limits.dart';
import 'package:net_svg/src/svg_needs.dart';
import 'package:net_svg/src/svg_queue.dart';
import 'package:net_svg/src/svg_refusals.dart';

/// The memory that one SVG can need. Four of them are the most together.
const most = maxPixels * 4;

/// A pattern with this side needs nearly [most].
final _side = math.sqrt(maxPixels).floor() * 29 ~/ 30;

String svg(String content) =>
    '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 9 9">$content</svg>';

/// An SVG that needs nearly [most], for its pattern. Another [id] makes it
/// another file.
String large(int id, {int? size}) => svg(
  '<pattern id="p$id" width="${size ?? _side}" height="${size ?? _side}" '
  'patternUnits="userSpaceOnUse"><path d="M0 0h1v1z"/></pattern>'
  '<rect width="9" height="9" fill="url(#p$id)"/>',
);

/// An SVG that needs about 900,000 units of work, and little memory. It is
/// small enough to be parsed next to another one on the web.
String slow(int id) => large(id, size: 9).replaceFirst(
  '</svg>',
  '<path d="M0 0${'H9H0' * 2200}" fill="none" stroke="red" '
      'stroke-width=".001"/></svg>',
);

String small([int id = 1]) => svg('<path d="M0 0h${id}v1z"/>');

/// An SVG with two images.
String withImages(int id) {
  String image(int width) =>
      '<image width="9" height="9" href="data:image/png;base64,'
      '${base64.encode(FakeNetImage.solidPng(width, 200))}"/>';
  return svg('${image(200 + id)}${image(400 + id)}');
}

typedef ImageMaker = Widget Function(
  String url,
  VoidCallback onLoad,
  void Function(Object error) onError,
);

Widget _asWidget(
  String url,
  VoidCallback onLoad,
  void Function(Object error) onError,
) => NetImage(
  url,
  key: ValueKey(url),
  width: 40,
  height: 40,
  onLoad: (_) => onLoad(),
  onError: onError,
  errorBuilder: (_, _, _) => const Text('failed'),
);

Widget _asProvider(
  String url,
  VoidCallback onLoad,
  void Function(Object error) onError,
) => Image(
  key: ValueKey(url),
  image: NetImageProvider(url),
  width: 40,
  height: 40,
  frameBuilder: (_, child, frame, _) {
    if (frame != null) onLoad();
    return child;
  },
  errorBuilder: (_, error, _) {
    onError(error);
    return const Text('failed');
  },
);

void main() {
  late FakeNetImage images;
  late List<Object> errors;
  setUp(() {
    images = FakeNetImage();
    errors = [];
    debugRasters(keepSvgs: false);
    NetImage.debugOverride = images;
    NetImage.configure(formats: [svgFormat]);
  });
  tearDown(() async {
    NetImage.debugOverride = null;
    debugCompileAway = false;
    // Those that `net_image` kept leave the memory with their cache.
    await images.cache.close();
    expect(svgNeeds, (memory: 0, work: 0));
  });

  String serve(String svg, {bool store = true}) {
    final url = 'https://example.com/${svg.hashCode}.svg';
    images.image(
      url,
      bytes: utf8.encode(svg),
      headers: {
        'content-type': 'image/svg+xml',
        'cache-control': store ? 'max-age=3600' : 'no-store',
      },
    );
    return url;
  }

  Future<void> pumpAll(WidgetTester tester, List<Widget> widgets) =>
      tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Wrap(children: widgets),
        ),
      );

  Future<void> later(WidgetTester tester) async {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 10));
  }

  /// Waits for [future] while the images go on loading: it can wait for one
  /// of them.
  Future<void> ended(WidgetTester tester, Future<void> future) async {
    var isEnded = false;
    future.whenComplete(() => isEnded = true).ignore();
    for (var i = 0; i < 1000 && !isEnded; i++) {
      await later(tester);
    }
    expect(isEnded, isTrue);
    await future;
  }

  /// Shows [svgs], and waits until each was drawn or failed.
  Future<void> show(
    WidgetTester tester,
    List<String> svgs, {
    bool store = true,
    ImageMaker make = _asWidget,
  }) async {
    final ended = <String>{};
    await pumpAll(tester, [
      for (final svg in svgs)
        () {
          final url = serve(svg, store: store);
          return make(url, () => ended.add(url), (error) {
            if (ended.add(url)) errors.add(error);
          });
        }(),
    ]);
    for (var i = 0; i < 1000 && ended.length < svgs.length; i++) {
      await later(tester);
    }
    expect(ended, hasLength(svgs.length));
    await tester.pump(const Duration(seconds: 1));
  }

  /// Waits until nothing is counted any more, for some seconds. An image that
  /// nobody uses can need the garbage collector, which comes when enough is
  /// allocated.
  Future<void> allGivenBack(WidgetTester tester) async {
    for (var i = 0; i < 500 && svgNeeds.memory > 0; i++) {
      if (i % 10 == 0) await ended(tester, images.cache.clear());
      List.generate(100000, (i) => [i]);
      tester.binding.scheduleFrame();
      await later(tester);
    }
  }

  final drawn = find.descendant(
    of: find.byType(NetImage),
    matching: find.byType(CustomPaint),
  );
  Matcher failsWith(String message) => isA<NetImageDecodeException>().having(
    (e) => '${e.cause}',
    'cause',
    contains(message),
  );
  final isTooMuch = failsWith('are too large together');

  group('all SVG images together:', () {
    // Fails when `net_image` asks the format how many it keeps at another
    // time than when it takes the parsed image.
    testWidgets('those that are not shown leave the memory', (tester) async {
      await show(tester, [small()]);
      expect(svgNeeds.memory, inExclusiveRange(0, most / 100));
      for (var i = 0; i < 12; i++) {
        await show(tester, [large(i)]);
        expect(drawn, findsOneWidget);
        expect(svgNeeds.memory, lessThan(3 * most));
      }
      expect(errors, isEmpty);
      await show(tester, []);
      expect(svgNeeds.memory, lessThan(3 * most));
    });

    testWidgets('small ones stay, as many as the format keeps', (tester) async {
      for (var i = 0; i < 12; i++) {
        await show(tester, [small(i)]);
      }
      final kept = svgNeeds.memory;
      await show(tester, [small(3)]);
      expect(images.requests(), 12);
      expect(svgNeeds.memory, kept);
      expect(svgFormat.maxCachedImages, 100);
      const none = SvgFormat(maxCachedImages: 0);
      NetImage.configure(formats: [none]);
      await show(tester, [small(20)]);
      expect(svgNeeds.memory, greaterThan(kept));
      await show(tester, []);
      expect(svgNeeds.memory, kept);
    });

    for (final (name, make) in [
      ('NetImage', _asWidget),
      ('NetImageProvider', _asProvider),
    ]) {
      testWidgets('more than the memory is refused, with $name', (
        tester,
      ) async {
        debugCompileAway = true;
        await show(tester, [
          for (var i = 0; i < 40; i++) large(i),
          small(),
        ], make: make);
        if (make == _asWidget) {
          // Four large ones, and the small one.
          expect(drawn, findsNWidgets(5));
          expect(errors, hasLength(36));
          expect(errors, everyElement(isTooMuch));
        } else {
          // They are shown as raster images, and leave the memory.
          expect(errors, isEmpty);
        }
        expect(find.text('failed'), findsNWidgets(errors.length));
        expect(svgNeeds.memory, lessThan(4 * most));
        // Not loaded again and again.
        final requests = images.requests();
        for (var i = 0; i < 10; i++) {
          await later(tester);
        }
        expect(images.requests(), requests);
        // Each can be shown once the others are not any more.
        errors.clear();
        for (var i = 0; i < 40; i += 4) {
          await show(tester, []);
          await show(tester, [
            for (var j = i; j < i + 4; j++) large(j),
          ], make: make);
          expect(find.byKey(ValueKey(serve(large(i)))), findsOneWidget);
          expect(errors, isEmpty);
          expect(find.text('failed'), findsNothing);
        }
      });

      testWidgets('one that was refused is not drawn again, with $name', (
        tester,
      ) async {
        final shown = [for (var i = 0; i < 4; i++) large(i)];
        await show(tester, shown);
        expect(errors, isEmpty);
        // The four stay, next to it.
        final url = serve(large(4));
        for (var i = 0; i < 3; i++) {
          Object? error;
          var loads = 0;
          await pumpAll(tester, [
            for (final svg in shown) _asWidget(serve(svg), () {}, (_) {}),
            make(url, () => loads++, (e) => error ??= e),
          ]);
          for (var i = 0; i < 1000 && error == null && loads == 0; i++) {
            await later(tester);
          }
          expect(error, isTooMuch, reason: '$i');
          await tester.pump();
          expect(find.text('failed'), findsOneWidget);
          expect(svgNeeds.memory, lessThan(4 * most));
          await pumpAll(tester, [
            for (final svg in shown) _asWidget(serve(svg), () {}, (_) {}),
          ]);
          await tester.pump(const Duration(seconds: 1));
        }
        await show(tester, []);
        errors.clear();
        await show(tester, [large(4)], make: make);
        expect(errors, isEmpty);
      });
    }

    testWidgets('one that was refused shows when it is loaded again', (
      tester,
    ) async {
      var now = Duration.zero;
      debugRasters(keepSvgs: true, now: () => now);
      Future<void> showLarge(int id) => pumpAll(tester, [
        NetImage(
          serve(large(id)),
          key: ValueKey(id),
          width: 40,
          height: 40,
          onError: errors.add,
          errorBuilder: (_, _, retry) =>
              GestureDetector(onTap: retry, child: const Text('failed')),
        ),
      ]);
      Future<void> wait() async {
        for (var i = 0; i < 30; i++) {
          await later(tester);
        }
      }

      // One after the other, until the image cache may not be emptied again.
      var id = 0;
      for (; id < 20 && errors.isEmpty; id++) {
        await showLarge(id);
        for (var i = 0; i < 1000 && errors.isEmpty; i++) {
          if (drawn.evaluate().isNotEmpty) break;
          await later(tester);
        }
        await tester.pump(const Duration(seconds: 1));
      }
      expect(errors.single, isTooMuch);
      expect(find.text('failed'), findsOneWidget);
      // Small ones still show.
      await pumpAll(tester, [_asWidget(serve(small()), () {}, errors.add)]);
      await wait();
      expect(drawn, findsOneWidget);
      expect(errors, hasLength(1));
      // It is refused again before a minute is over.
      await showLarge(id - 1);
      await wait();
      expect(errors, hasLength(2));
      now += const Duration(seconds: 59);
      await tester.tap(find.text('failed'));
      await wait();
      expect(errors, hasLength(3));
      // It does not load by itself after that.
      now += const Duration(seconds: 1);
      await wait();
      expect(find.text('failed'), findsOneWidget);
      await tester.tap(find.text('failed'));
      await wait();
      expect(find.text('failed'), findsNothing);
      expect(drawn, findsOneWidget);
      expect(errors, hasLength(3));
    });

    testWidgets('small ones are refused past twice the memory', (tester) async {
      // Each needs a little less than 1 MB.
      final size = math.sqrt(1024 * 1024 / 4).floor() - 20;
      final each = size * size * 4;
      final others = (8 * most - 4 * _side * _side * 4) ~/ each;
      await show(tester, [
        for (var i = 0; i < 4; i++) large(i),
        for (var i = 0; i < others + 5; i++) large(100 + i, size: size),
      ]);
      expect(errors, hasLength(inInclusiveRange(4, 7)));
      expect(errors, everyElement(isTooMuch));
      expect(svgNeeds.memory, inInclusiveRange(8 * most - 3 * each, 8 * most));
    });

    testWidgets('more than the work of a frame is refused', (tester) async {
      await show(tester, [for (var i = 0; i < 4; i++) slow(i), small()]);
      expect(drawn, findsNWidgets(3));
      expect(errors, hasLength(2));
      expect(errors, everyElement(failsWith('too long to draw together')));
      // One after the other is not too much.
      errors.clear();
      for (var i = 4; i < 8; i++) {
        await show(tester, [slow(i)]);
        expect(drawn, findsOneWidget);
      }
      expect(errors, isEmpty);
    });

    test('those that started before have their place', () {
      SvgShare start() {
        final share = SvgShare(0)
          ..start()
          ..expect((memory: most * 3, work: 0));
        addTearDown(share.end);
        return share;
      }

      final first = start();
      final second = start();
      expect(second.keep, throwsA(isA<SvgFormatException>()));
      first.keep();
      expect(second.keep, throwsA(isA<SvgFormatException>()));
      first.end();
      second.keep();
    });

    test('one that is loaded at the same time has its place', () {
      SvgShare start() {
        final share = SvgShare(0)..start();
        addTearDown(share.end);
        return share;
      }

      const needs = (memory: most * 3, work: 0);
      final first = start();
      final second = start();
      second.take(needs);
      expect(() => first.take(needs), throwsA(isA<SvgFormatException>()));
      first.end();
      // One that `net_image` has can leave the memory for the next.
      second.keep();
      start().take(needs);
    });

    testWidgets('of two that start at the same time, one gets the last place', (
      tester,
    ) async {
      debugCompileAway = true;
      final shown = [for (var i = 0; i < 3; i++) large(i)];
      await show(tester, shown);
      expect(errors, isEmpty);
      var ended = 0;
      final next = [
        for (final svg in [large(3), large(4)])
          _asWidget(serve(svg), () => ended++, (error) {
            ended++;
            errors.add(error);
          }),
      ];
      await pumpAll(tester, [
        for (final svg in shown) _asWidget(serve(svg), () {}, errors.add),
        ...next,
      ]);
      for (var i = 0; i < 1000 && ended < 2; i++) {
        await later(tester);
      }
      await tester.pump(const Duration(seconds: 1));
      expect(drawn, findsNWidgets(4));
      expect(errors.single, isTooMuch);
      expect(svgNeeds.memory, lessThan(4 * most));
    });

    testWidgets('one that leaves the screen while it is parsed gives its place '
        'back', (tester) async {
      debugCompileAway = true;
      for (final isKept in [true, false]) {
        await pumpAll(tester, [
          for (var i = 0; i < 5; i++)
            _asWidget(
              serve(slow(isKept ? i : i + 5), store: isKept),
              () => fail('not shown'),
              (_) {},
            ),
        ]);
        for (var i = 0; i < 1000 && debugFreePlaces > 0; i++) {
          await later(tester);
        }
        expect(debugFreePlaces, 0);
        await pumpAll(tester, []);
        for (var i = 0; i < 2000 && debugFreePlaces < 2; i++) {
          await later(tester);
        }
        expect(debugFreePlaces, 2);
        expect(debugWaitingSvgs, 0);
        await show(tester, [small()]);
        expect(drawn, findsOneWidget);
        expect(errors, isEmpty);
      }
    });

    testWidgets('only those that a widget shows count as shown', (
      tester,
    ) async {
      Future<ParsedNetImage> parse(String svg) async {
        final parsed = (await tester.runAsync(
          () => svgFormat.parse(utf8.encode(svg)),
        ))!;
        addTearDown(parsed.dispose);
        // As `net_image` does when it takes it.
        parsed.toImage(1, 1).dispose();
        return parsed;
      }

      final one = await parse(large(1));
      final other = await parse(small());
      Future<void> pump(ParsedNetImage? svg) =>
          pumpAll(tester, [if (svg != null) Builder(builder: svg.build)]);

      // Fits only while the large one is not shown: all of them may not need
      // what it needs on top of this.
      void expectShown(bool isShown, String reason) {
        final next = SvgShare(0)..start();
        addTearDown(next.end);
        expect(
          () => next.take((memory: most * 7 ~/ 2, work: 0)),
          isShown ? throwsA(isA<SvgFormatException>()) : returnsNormally,
          reason: reason,
        );
        next.end();
      }

      expectShown(false, 'parsed only');
      await pump(one);
      expectShown(true, 'shown');
      await pump(other);
      expectShown(false, 'another one in its place');
      await pump(one);
      expectShown(true, 'in the place of another one');
      await pump(null);
      expectShown(false, 'removed');
    });

    testWidgets('one in the place of another counts for it', (tester) async {
      Widget inOnePlace(
        String url,
        VoidCallback onLoad,
        void Function(Object error) onError,
      ) => NetImage(
        url,
        key: const ValueKey('one place'),
        width: 40,
        height: 40,
        fadeInDuration: Duration.zero,
        keepOldImageOnUrlChange: true,
        onLoad: (_) => onLoad(),
        onError: onError,
      );
      for (var i = 0; i < 12; i++) {
        await show(tester, [large(i)], make: inOnePlace);
        expect(drawn, findsOneWidget);
        expect(svgNeeds.memory, lessThan(3 * most));
      }
      expect(errors, isEmpty);
    });

    testWidgets('those that are not stored count too', (tester) async {
      await show(tester, [for (var i = 0; i < 8; i++) large(i)], store: false);
      expect(errors, hasLength(4));
      await show(tester, []);
      expect(svgNeeds.memory, 0);
      // These are kept.
      errors.clear();
      await show(tester, [large(20), large(21)]);
      // `net_image` does not dispose them for one that it does not keep.
      for (var i = 0; i < 8; i++) {
        await show(tester, [large(i)], store: false);
        expect(svgNeeds.memory, lessThan(4 * most));
      }
      expect(errors, isEmpty);
    });

    testWidgets('those of other settings count too', (tester) async {
      for (var i = 0; i < 12; i++) {
        NetImage.configure(formats: [SvgFormat(maxCachedImages: 50 + i)]);
        await show(tester, [large(i)]);
        expect(svgNeeds.memory, lessThan(4 * most));
      }
      // Those of the settings of before stay: four are too much.
      expect(errors, isNotEmpty);
      expect(errors, everyElement(isTooMuch));
      await ended(tester, images.cache.clear());
      errors.clear();
      await show(tester, [large(20)]);
      expect(errors, isEmpty);
    });

    testWidgets('one that cannot be drawn takes nothing', (tester) async {
      await tester.runAsync(() async {
        await expectLater(
          svgFormat.parse(utf8.encode('${small()}<')),
          throwsA(isA<SvgFormatException>()),
        );
        expect(svgNeeds, (memory: 0, work: 0));
        final parsed = await svgFormat.parse(utf8.encode(large(1)));
        expect(svgNeeds.memory, greaterThan(most * .9));
        parsed.dispose();
        expect(svgNeeds, (memory: 0, work: 0));
        expect(() => parsed.toImage(9, 9), throwsA(isA<SvgFormatException>()));
        parsed.dispose();
        expect(svgNeeds, (memory: 0, work: 0));
      });
    });

    testWidgets('a raster image that is refused does not change those shown', (
      tester,
    ) async {
      await tester.runAsync(() async {
        final parsed = await svgFormat.parse(utf8.encode(small()));
        parsed.toImage(9, 9).dispose();
        final needs = svgNeeds;
        for (var i = 0; i < 2; i++) {
          expect(
            () => parsed.toImage(100000, 100000),
            throwsA(isA<SvgFormatException>()),
          );
          expect(svgNeeds, needs);
          parsed.toImage(9, 9).dispose();
        }
        parsed.dispose();
        expect(svgNeeds, (memory: 0, work: 0));
      });
    });

    test('one that nobody takes counts, soon after the parsing', () async {
      debugCompileAway = true;
      Future<ParsedNetImage> parse(int id) =>
          svgFormat.parse(utf8.encode(large(id)));
      final images = [for (var id = 0; id < 4; id++) await parse(id)];
      await Future<void>.delayed(const Duration(milliseconds: 300));
      await expectLater(parse(4), throwsA(isA<SvgFormatException>()));
      images.first.dispose();
      images.add(await parse(4));
      await Future<void>.delayed(const Duration(milliseconds: 300));
      // Small ones do not count those: with them, it would be too much.
      final shown = SvgShare(0)
        ..start()
        ..expect((memory: 5 * most, work: 0))
        ..shown = 1;
      addTearDown(shown.end);
      images.add(await svgFormat.parse(utf8.encode(small())));
      for (final image in images) {
        image.dispose();
      }
    });

    testWidgets(
      'small ones show while unused ones wait for the garbage collector',
      (tester) async {
        debugRasters(keepSvgs: true, now: () => Duration.zero);
        // Empties the image cache, which happens once a minute, and keeps
        // others there.
        for (var i = 0; i < 7; i++) {
          await show(tester, [large(i)]);
        }
        final unused = [
          for (var i = 0; i < 10; i++)
            SvgShare(0)
              ..start()
              ..expect((memory: most, work: 0))
              ..isLate = true,
        ];
        errors.clear();
        await show(tester, [small(1), small(2)]);
        await show(tester, [small(3)], make: _asProvider);
        expect(errors, isEmpty);
        await show(tester, [large(8)]);
        expect(errors.single, isTooMuch);
        for (final share in unused) {
          share.end();
        }
        errors.clear();
        debugRasters(keepSvgs: true);
        await show(tester, []);
        await show(tester, [large(8)]);
        expect(errors, isEmpty);
      },
    );

    testWidgets('one that nobody disposes is given back with its memory', (
      tester,
    ) async {
      debugCompileAway = true;
      await tester.runAsync(() => svgFormat.parse(utf8.encode(large(1))));
      expect(svgNeeds.memory, greaterThan(most * .9));
      await allGivenBack(tester);
      expect(svgNeeds, (memory: 0, work: 0));
      // A browser does not tell when it collects the garbage.
    }, skip: kIsWeb);

    testWidgets('in any order, all is given back', (tester) async {
      debugCompileAway = true;
      var now = Duration.zero;
      debugRasters(keepSvgs: true, now: () => now);
      final random = math.Random(42);
      T one<T>(List<T> list) => list[random.nextInt(list.length)];
      var failed = 0;
      var loads = 0;
      for (var i = 0; i < (kIsWeb ? 25 : 50); i++) {
        now += const Duration(seconds: 15);
        final id = random.nextInt(12);
        switch (random.nextInt(10)) {
          case 0:
            await ended(tester, images.cache.clear());
          case 1:
            await ended(tester, NetImage.clearAuthorized());
          case 2:
            NetImage.configure(
              formats: [
                SvgFormat(maxCachedImages: one([0, 1, 2, 100])),
              ],
            );
          case 3:
            await ended(tester, NetImage.evict(serve(large(id))));
          default:
            final svgs = {
              for (var i = random.nextInt(9); i > 0; i--)
                one([
                  large(id + i),
                  large(id + i),
                  large(id + i),
                  large(id + i),
                  small(i),
                  slow(i),
                  withImages(i),
                  // Refused after the parsing, before it, and by the parser.
                  large(id + i, size: 5000),
                  svg('<path stroke-dasharray="-$i"/>'),
                  svg('<path d="M$i"/><'),
                ]),
            };
            final store = random.nextInt(4) > 0;
            await pumpAll(tester, [
              for (final svg in svgs)
                one([_asWidget, _asProvider])(
                  serve(svg, store: store),
                  () => loads++,
                  (_) => failed++,
                ),
            ]);
        }
        // They leave the screen while they are loaded, or later.
        for (var i = random.nextInt(20); i > 0; i--) {
          await later(tester);
        }
        // And the two that are being parsed.
        expect(svgNeeds.memory, lessThan(6 * most));
      }
      expect(loads, greaterThan(0));
      expect(failed, greaterThan(0));
      errors.clear();
      await show(tester, [small(99), for (var i = 20; i < 28; i++) large(i)]);
      expect(errors, hasLength(greaterThanOrEqualTo(4)));
      expect(errors, everyElement(isTooMuch));
      await pumpAll(tester, []);
      NetImage.configure(formats: [svgFormat]);
      await allGivenBack(tester);
      expect(svgNeeds, (memory: 0, work: 0));
      svgRefusals = SvgRefusals();
    }, timeout: const Timeout(Duration(minutes: 2)));
  });

  // "Limits and errors" in the README tells these.
  group('one that needs more than half of the most, and is replaced:', () {
    const url = 'https://example.com/slow.svg';
    const black = [SvgOptions(currentColor: Color(0xff000000))];
    const white = [SvgOptions(currentColor: Color(0xffffffff))];
    final isTooSlow = failsWith('too long to draw together');

    void serveVersion(int version) => images.image(
      url,
      bytes: utf8.encode(
        '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ${9 + version} 9">'
        '${'<path fill="currentColor" d="M0 0h.1v.1z"/>' * 50000}</svg>',
      ),
      headers: {
        'content-type': 'image/svg+xml',
        'cache-control': 'max-age=3600',
        'etag': '"$version"',
      },
    );

    Future<void> wait(WidgetTester tester, bool Function() isDone) async {
      for (var i = 0; i < 2000 && !isDone(); i++) {
        await later(tester);
      }
      // It fades in.
      await tester.pump(const Duration(seconds: 1));
    }

    Future<void> showOne(
      WidgetTester tester, {
      List<NetImageFormatOptions> options = black,
      Color? color,
    }) => pumpAll(tester, [
      NetImage(
        url,
        color: color,
        formatOptions: options,
        onError: errors.add,
        errorBuilder: (_, _, retry) =>
            GestureDetector(onTap: retry, child: const Text('failed')),
      ),
    ]);

    /// The version that is drawn, or null.
    int? version(WidgetTester tester) => drawn.evaluate().isEmpty
        ? null
        : tester.getSize(drawn).width.round() - 9;

    testWidgets('the retry shows it with other options', (tester) async {
      serveVersion(0);
      await showOne(tester);
      await wait(tester, () => version(tester) == 0);
      expect(version(tester), 0);
      expect(svgNeeds.work, greaterThan(1000000));
      expect(errors, isEmpty);
      await showOne(tester, options: white);
      await wait(tester, () => errors.isNotEmpty);
      expect(errors.single, isTooSlow);
      expect(drawn, findsNothing);
      await tester.tap(find.text('failed'));
      await wait(tester, () => version(tester) == 0);
      expect(version(tester), 0);
      expect(errors, hasLength(1));
    });

    testWidgets('another color does not parse it again', (tester) async {
      serveVersion(0);
      await showOne(tester);
      await wait(tester, () => version(tester) == 0);
      final before = svgNeeds;
      for (final color in const [Color(0xffff0000), Color(0xff0000ff)]) {
        await showOne(tester, color: color);
        expect(version(tester), 0);
        for (var i = 0; i < 20; i++) {
          await later(tester);
          expect(svgNeeds, before);
        }
      }
      expect(images.requests(url), 1);
      expect(errors, isEmpty);
    });

    testWidgets('a refresh of one off the screen works', (tester) async {
      serveVersion(0);
      await showOne(tester);
      await wait(tester, () => version(tester) == 0);
      for (var i = 1; i < 4; i++) {
        serveVersion(i);
        await pumpAll(tester, []);
        await tester.runAsync(() => NetImage.refresh(url));
        await showOne(tester);
        await wait(tester, () => version(tester) == i);
        expect(version(tester), i);
      }
      expect(errors, isEmpty);
      // The old one stays when it is on the screen.
      serveVersion(4);
      NetImage.refresh(url).ignore();
      await wait(tester, () => errors.isNotEmpty);
      expect(errors.single, isTooSlow);
      expect(version(tester), 3);
    });
  });

  group('the image cache of Flutter', () {
    late ImageCache cache;
    setUp(() {
      cache = TestWidgetsFlutterBinding.ensureInitialized().imageCache
        ..clear()
        ..clearLiveImages();
    });

    testWidgets('does not keep the images in an SVG', (tester) async {
      await show(tester, [withImages(0)]);
      // Only the raster image of the SVG.
      expect(cache.currentSize, 1);
      await show(tester, []);
      expect((cache.currentSize, cache.liveImageCount), (1, 0));
      expect(errors, isEmpty);
    });

    testWidgets('is emptied when it keeps large ones', (tester) async {
      var now = Duration.zero;
      debugRasters(keepSvgs: true, now: () => now);
      final before = cache.maximumSizeBytes;
      addTearDown(() => cache.maximumSizeBytes = before);
      // A size that the app chose.
      cache.maximumSizeBytes = 2 * before;
      for (var i = 0; i < 20; i++) {
        await show(tester, [small(i)]);
      }
      expect(cache.currentSize, 20);
      var clears = 0;
      var size = cache.currentSize;
      // One after the other, again and again.
      for (var i = 1; i < 25; i++) {
        await show(tester, [large(i % 6)]);
        expect(svgNeeds.memory, lessThan(3 * most));
        if (cache.currentSize < size) clears++;
        size = cache.currentSize;
        now += const Duration(seconds: 5);
      }
      // Two minutes.
      expect(clears, inInclusiveRange(1, 3));
      expect(cache.maximumSizeBytes, 2 * before);
      // Some of them were refused, instead of emptying it more often.
      expect(errors, isNotEmpty);
      expect(errors, everyElement(isTooMuch));
      // Less often is no problem.
      errors.clear();
      now += const Duration(minutes: 1);
      for (var i = 1; i < 12; i++) {
        now += const Duration(seconds: 20);
        await show(tester, [large(i)]);
      }
      expect(errors, isEmpty);
    });

    testWidgets('is not emptied for small ones, nor with Impeller', (
      tester,
    ) async {
      debugRasters(keepSvgs: true);
      for (var i = 0; i < 40; i++) {
        await show(tester, [small(i)]);
      }
      expect(cache.currentSize, 40);
      debugRasters(keepSvgs: false);
      for (var i = 0; i < 10; i++) {
        await show(tester, [large(i)]);
      }
      expect(cache.currentSize, 50);
      expect(errors, isEmpty);
    });
  });
}
