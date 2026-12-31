import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:net_image/net_image.dart';
import 'package:net_image/testing.dart';
import 'package:net_svg/net_svg.dart';
import 'package:net_svg/src/svg_limits.dart';
import 'package:net_svg/src/svg_needs.dart';
import 'package:net_svg/src/svg_queue.dart';
import 'package:net_svg/src/svg_refusals.dart';
import 'package:vector_graphics_compiler/vector_graphics_compiler.dart'
    show SvgTheme;

import 'svg_images_test.dart' show image, png;
import 'svg_queue_test.dart' show slow;

const _trusted = [SvgOptions(trusted: true)];
const _untrusted = [SvgOptions(trusted: false)];
const _shape = '<path d="M0 0h9v9H0z"/><path d="M1 1h8v8H1z"/>';

Uint8List _svg(String content) => utf8.encode(
  '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 9 9">$content</svg>',
);

/// More layers than an SVG may have, shapes that take too long, and more layers
/// in each other.
final _layers = _svg('<g opacity=".5">$_shape</g>' * 17);
final _shapes = _svg(_shape * 400);
final _nested = _svg(
  '${'<g opacity=".5"><path d="M0 0h1v1z"/>' * 17}${'</g>' * 17}',
);

/// Counts the SVG files that were parsed and failed.
class _Refusals extends SvgRefusals {
  var parsed = 0;

  @override
  Future<void> add(
    Uint8List bytes,
    SvgTheme theme,
    String message,
    Duration time, {
    bool isTrusted = false,
  }) {
    parsed++;
    return super.add(bytes, theme, message, time, isTrusted: isTrusted);
  }
}

/// The ways to load an image.
enum _Way { widget, provider, precache }

void main() {
  late FakeNetImage images;
  NetImageLoadException? reported;
  var urls = 0;

  void configure([SvgOptions options = const SvgOptions()]) =>
      NetImage.configure(
        formats: [SvgFormat(options: options)],
        onError: (error) => reported = error,
      );

  setUp(() {
    images = FakeNetImage();
    NetImage.debugOverride = images;
    configure();
  });

  tearDown(() {
    NetImage.debugOverride = null;
    NetImage.resetConfiguration();
    debugCompileAway = false;
    debugSvgTime = null;
    debugSvgMemory = null;
    debugMemoryInUse = null;
    svgRefusals = SvgRefusals();
  });

  /// The new address of [svg].
  String serve(Uint8List svg) {
    final url = 'https://example.com/${urls++}.svg';
    images.image(
      url,
      bytes: svg,
      headers: {
        'content-type': 'image/svg+xml',
        'cache-control': 'max-age=3600',
      },
    );
    return url;
  }

  /// Waits for [isDone], for as long as a busy computer can take.
  Future<void> wait(WidgetTester tester, bool Function() isDone) async {
    for (var i = 0; i < 2000 && !isDone(); i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump(const Duration(milliseconds: 5));
    }
    expect(isDone(), isTrue);
    // It fades in.
    await tester.pump(const Duration(seconds: 1));
  }

  /// Loads [url] with [options], and tells the error, or null.
  Future<Object?> load(
    WidgetTester tester,
    String url,
    List<NetImageFormatOptions> options, [
    _Way way = .widget,
  ]) async {
    Object? error;
    var isLoaded = false;
    Widget onError(Object e) {
      error = e;
      return const SizedBox();
    }

    await tester.pumpWidget(
      Directionality(
        textDirection: .ltr,
        child: Center(
          child: SizedBox(
            // A new one each time.
            key: UniqueKey(),
            width: 9,
            height: 9,
            child: switch (way) {
              .widget => NetImage(
                url,
                formatOptions: options,
                onLoad: (_) => isLoaded = true,
                errorBuilder: (_, error, _) => onError(error),
              ),
              .provider => Image(
                image: NetImageProvider(url, formatOptions: options),
                frameBuilder: (_, child, frame, _) {
                  isLoaded = frame != null;
                  return child;
                },
                errorBuilder: (_, error, _) => onError(error),
              ),
              .precache => null,
            },
          ),
        ),
      ),
    );
    if (way == .precache) {
      reported = null;
      bool? result;
      unawaited(
        NetImage.precache(
          tester.element(find.byType(SizedBox)),
          url,
          formatOptions: options,
        ).then((value) => result = value),
      );
      await wait(tester, () => result != null);
      error = reported;
      expect(result, error == null);
    } else {
      await wait(tester, () => isLoaded || error != null);
    }
    return error;
  }

  Matcher failsWith(String message) => isA<NetImageDecodeException>().having(
    (e) => '${e.cause}',
    'cause',
    contains(message),
  );
  final isRefused = failsWith('more than 16 layers');

  testWidgets('it is shown past the limits for drawing', (tester) async {
    for (final (svg, message) in [
      (_layers, 'more than 16 layers'),
      (_shapes, 'too long to draw'),
      (_nested, 'more than 16 layers in each other'),
    ]) {
      final url = serve(svg);
      final error = await load(tester, url, const []);
      expect(error, failsWith(message));
      expect(error, failsWith('SvgOptions(trusted: true)'));
      expect(await load(tester, url, _trusted), isNull);
    }
  });

  testWidgets('the limits for parsing stay for it', (tester) async {
    for (final (what, svg) in [
      ('elements that are not drawn', _svg('<x/>' * 210000)),
      ('attributes that are not read', _svg('<x${' a' * 1010000}/>')),
      ('shapes', _svg('<rect width="1" height="1"/>' * 70000)),
    ]) {
      final url = serve(svg);
      for (final options in [_untrusted, _trusted]) {
        final error = await load(tester, url, options);
        expect(error, failsWith('too many elements'), reason: what);
      }
    }
  });

  testWidgets('the value of an image wins over that of the format', (
    tester,
  ) async {
    var url = serve(_layers);
    configure(const SvgOptions(trusted: true));
    expect(await load(tester, url, const []), isNull);
    expect(await load(tester, url, const [SvgOptions(fontSize: 9)]), isNull);
    expect(await load(tester, url, _untrusted), isRefused);
    url = serve(_layers);
    configure(const SvgOptions(trusted: false));
    expect(await load(tester, url, _trusted), isNull);
    expect(await load(tester, url, const []), isRefused);
  });

  // One that is trusted must not let the same file pass where it is not.
  for (final isAway in [false, true]) {
    for (final first in _Way.values) {
      for (final second in _Way.values) {
        final name =
            '${first.name}, then ${second.name}'
            '${isAway ? ', parsed away' : ''}';
        testWidgets('the same URL with and without it: $name', (tester) async {
          debugCompileAway = isAway;
          var url = serve(_layers);
          expect(await load(tester, url, _trusted, first), isNull);
          expect(await load(tester, url, const [], second), isRefused);
          expect(await load(tester, url, _untrusted, second), isRefused);
          url = serve(_layers);
          expect(await load(tester, url, const [], first), isRefused);
          expect(await load(tester, url, _trusted, second), isNull);
          expect(await load(tester, url, const [], first), isRefused);
        });
      }
    }
  }

  testWidgets('the same URL with and without it at once', (tester) async {
    for (final isAway in [false, true]) {
      debugCompileAway = isAway;
      final url = serve(_layers);
      final errors = <int, Object>{};
      final loaded = <int>{};
      await tester.pumpWidget(
        Directionality(
          textDirection: .ltr,
          child: Row(
            children: [
              for (var i = 0; i < 6; i++)
                NetImage(
                  url,
                  key: UniqueKey(),
                  width: 9,
                  height: 9,
                  formatOptions: i.isOdd ? _trusted : const [],
                  onLoad: (_) => loaded.add(i),
                  errorBuilder: (_, error, _) {
                    errors[i] = error;
                    return const SizedBox();
                  },
                ),
            ],
          ),
        ),
      );
      await wait(tester, () => errors.length + loaded.length == 6);
      expect(errors.keys, unorderedEquals([0, 2, 4]));
      expect(loaded, {1, 3, 5});
      expect(errors.values, everyElement(isRefused));
    }
  });

  testWidgets('a widget that does not trust it any more', (tester) async {
    final url = serve(_layers);
    Object? error;
    var isLoaded = false;
    Widget image(List<SvgOptions> options) => Directionality(
      textDirection: .ltr,
      child: NetImage(
        url,
        formatOptions: options,
        onLoad: (_) => isLoaded = true,
        errorBuilder: (_, e, _) {
          error = e;
          return const SizedBox();
        },
      ),
    );
    await tester.pumpWidget(image(_trusted));
    await wait(tester, () => isLoaded);
    expect(error, isNull);
    await tester.pumpWidget(image(const []));
    await wait(tester, () => error != null);
    expect(error, isRefused);
    expect(find.byType(CustomPaint), findsNothing);
  });

  test('compares by value', () {
    final options = [
      for (final trusted in [null, false, true]) SvgOptions(trusted: trusted),
    ];
    for (final one in options) {
      for (final other in options) {
        final same = SvgOptions(trusted: other.trusted);
        expect(one == same, identical(one, other));
        expect(one.hashCode == same.hashCode, identical(one, other));
      }
      expect('$one', contains('trusted: ${one.trusted}'));
    }
  });

  test('while others take all the time that there is', () {
    const large = (memory: 2 << 20, work: 0);
    final others = [
      for (var i = 0; i < 300; i++)
        SvgShare(0)
          ..start()
          ..expect((memory: 0, work: 9999)),
    ];
    expect(svgNeeds.work, greaterThan(2000000));
    for (final other in others) {
      other.shown = 1;
    }
    final trusted = SvgShare(0, isTrusted: true)..start();
    final untrusted = SvgShare(0)..start();
    final work = svgNeeds.work;
    trusted.expect((memory: 0, work: 5000));
    expect(svgNeeds.work, work);
    expect(() => untrusted.take(large), throwsA(isA<SvgFormatException>()));
    trusted.take(large);
    for (final share in [...others, trusted, untrusted]) {
      share.end();
    }
  });

  testWidgets('it does not count for how long the others take', (tester) async {
    final url = serve(_shapes);
    expect(await load(tester, url, _trusted), isNull);
    expect(svgNeeds.work, 0);
    expect(svgNeeds.memory, greaterThan(0));
  });

  testWidgets('it is cut off at its edges', (tester) async {
    tester.view.physicalSize = const Size(41, 41);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final url = serve(_svg('<path d="M-99 -99h207v207h-207z"/>'));
    final key = GlobalKey();
    await tester.pumpWidget(
      Directionality(
        textDirection: .ltr,
        child: RepaintBoundary(
          key: key,
          child: Center(
            child: NetImage(url, width: 9, height: 9, formatOptions: _trusted),
          ),
        ),
      ),
    );
    await wait(tester, () => find.byType(CustomPaint).evaluate().isNotEmpty);
    final (around, inside) = (await tester.runAsync(() async {
      final boundary =
          key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final image = await boundary.toImage();
      final data = (await image.toByteData())!;
      const frame = Rect.fromLTWH(16, 16, 9, 9);
      var around = 0;
      var inside = 0;
      for (var y = 0; y < 41; y++) {
        for (var x = 0; x < 41; x++) {
          if (data.getUint8((y * 41 + x) * 4 + 3) == 0) continue;
          if (frame.contains(Offset(x + .5, y + .5))) {
            inside++;
          } else {
            around++;
          }
        }
      }
      image.dispose();
      return (around, inside);
    }))!;
    expect(around, 0);
    expect(inside, 81);
  });

  testWidgets('the memory of all SVG images is limited for it', (tester) async {
    // All that there is, also for the small ones.
    final other = SvgShare(0)
      ..start()
      ..expect((memory: maxPixels * 32, work: 0))
      ..shown = 1;
    addTearDown(other.end);
    final url = serve(_layers);
    expect(
      await load(tester, url, _trusted),
      failsWith('are too large together'),
    );
  });

  Future<void> parseFails(Uint8List svg, String message) => expectLater(
    svgFormat.parse(svg, options: _trusted),
    throwsA(
      isA<SvgFormatException>().having(
        (e) => e.message,
        'message',
        contains(message),
      ),
    ),
  );

  // On the main isolate, and away from it.
  for (final isAway in [false, true]) {
    test('the pixels of its images are limited, away: $isAway', () async {
      debugCompileAway = isAway;
      await parseFails(
        _svg(image(png(2048, maxPixels ~/ 2048 + 32, isWhole: true))),
        'images and patterns in the SVG are too large',
      );
    });
  }

  test('the time and the memory of the parser are limited for it', () async {
    debugCompileAway = true;
    debugSvgTime = Duration.zero;
    await parseFails(slow(), 'was not parsed in');
    debugSvgTime = null;
    var inUse = 0;
    // More each time that it is asked for.
    debugMemoryInUse = () => inUse += 2;
    debugSvgMemory = 1;
    await parseFails(slow(id: 1), 'too much memory');
  });

  test('one that failed is remembered apart from the others', () async {
    debugCompileAway = true;
    final refusals = _Refusals();
    svgRefusals = refusals;
    var id = 0;
    for (final (first, second) in [
      (_trusted, _untrusted),
      (_untrusted, _trusted),
    ]) {
      for (final isLate in [false, true]) {
        // Another file each time.
        final failing = isLate ? slow(id: ++id) : _svg('<path d="M${++id}"/><');
        debugSvgTime = isLate ? Duration.zero : null;
        refusals.parsed = 0;
        // How often it was parsed after each.
        for (final (options, parsed) in [
          (first, 1),
          (first, 1),
          (second, 2),
          (second, 2),
          (first, 2),
        ]) {
          await expectLater(
            svgFormat.parse(failing, options: options),
            throwsA(isA<SvgFormatException>()),
          );
          expect(
            refusals.parsed,
            parsed,
            reason: '$first, then $options, too late: $isLate',
          );
        }
      }
    }
  });

  testWidgets('with more than one value, the last one counts', (tester) async {
    const none = SvgOptions();
    for (final (options, isShown) in const [
      ([..._untrusted, ..._trusted], true),
      ([..._trusted, ..._untrusted], false),
      ([..._trusted, none], true),
      ([..._untrusted, ..._trusted, none], true),
    ]) {
      expect(
        await load(tester, serve(_layers), options),
        isShown ? isNull : isRefused,
        reason: '$options',
      );
      expect(
        find.byType(CustomPaint),
        isShown ? findsOneWidget : findsNothing,
        reason: '$options',
      );
    }
  });

  // The limits that stay.
  for (final (name, content, message) in [
    (
      'a pattern that is too narrow',
      '<pattern id="p" width="1" height="2049" patternUnits="userSpaceOnUse">'
          '$_shape</pattern><path fill="url(#p)" d="M0 0h9v9H0z"/>',
      'too long and narrow',
    ),
    for (final height in [0, -.3, -9])
      (
        'a pattern with a height of $height',
        '<pattern id="p" width="9" height="$height" '
            'patternUnits="userSpaceOnUse">$_shape</pattern>'
            '<path fill="url(#p)" d="M0 0h9v9H0z"/>',
        'less than half a pixel wide or high',
      ),
    (
      'patterns that are too large',
      '<pattern id="p" width="2048" height="${maxPixels ~/ 2048 + 1}" '
          'patternUnits="userSpaceOnUse">$_shape</pattern>'
          '<path fill="url(#p)" d="M0 0h9v9H0z"/>',
      'patterns in the SVG are too large',
    ),
    ('a position that is too large', '<path d="M0 0h2e9v9H0z"/>', 'too large'),
    (
      'shapes that are drawn too many times',
      '<defs><g id="g">${_shape * 200}</g></defs>${'<use href="#g"/>' * 2000}',
      'draws them too many times',
    ),
    (
      'a filter with too many layers',
      '<filter id="f"><feMerge>${'<feMergeNode in="SourceGraphic"/>' * 17}'
          '</feMerge></filter><g filter="url(#f)">$_shape</g>',
      'a filter with more than 16 layers',
    ),
    for (final (dashes, message) in [
      ('1e-7', 'too many dashes'),
      ('1e-9', 'too many dashes'),
      ('1e-30', 'too many dashes'),
      ('1e-45', 'too many dashes'),
      ('5 NaN 3', 'too many dashes'),
      ('1 -1', 'negative value'),
      ('5 -9 3', 'negative value'),
      ('5 -9e8 3', 'negative value'),
      ('-1e-9', 'negative value'),
    ])
      (
        'dashes of $dashes',
        '<path stroke="#000" stroke-dasharray="$dashes" d="M0 0h9"/>',
        message,
      ),
  ]) {
    testWidgets('$name: refused as without it', (tester) async {
      final url = serve(_svg(content));
      for (final options in [_trusted, const <SvgOptions>[]]) {
        final error = await load(tester, url, options);
        expect(error, failsWith(message));
        expect(
          '${(error! as NetImageDecodeException).cause}',
          isNot(contains('trusted')),
        );
      }
    });
  }
}
