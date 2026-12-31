import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:net_image/net_image.dart';
import 'package:net_svg/net_svg.dart';
import 'package:net_svg/src/svg_limits.dart';
import 'package:net_svg/src/svg_needs.dart';
import 'package:net_svg/src/svg_queue.dart';

/// The memory from which on fewer SVG images are kept.
const _much = maxPixels * 4;

final _bytes = utf8.encode(
  '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 9 9">'
  '<path d="M0 0h1v1z"/></svg>',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<ParsedNetImage> parse() {
    final parsed = svgFormat.parse(_bytes);
    addTearDown(() async => (await parsed).dispose());
    return parsed;
  }

  Future<ParsedNetImage> fail() => svgFormat.parse(utf8.encode('<svg'));
  final fails = throwsA(isA<SvgFormatException>());

  group('how many SVG images are kept', () {
    /// The value while [format] gives an image, and after it.
    Future<(int, int)> valuesOf(SvgFormat format) async {
      final image = await format.parse(_bytes);
      final taken = format.maxCachedImages;
      await Future<void>.delayed(Duration.zero);
      image.dispose();
      return (taken, format.maxCachedImages);
    }

    /// Needs [bytes] until the test ends.
    void need(int bytes) {
      final share = SvgShare(0)
        ..start()
        ..expect((memory: bytes, work: 0));
      addTearDown(share.end);
    }

    test('is the value of the app', () async {
      expect(await valuesOf(svgFormat), (100, 100));
      need(_much ~/ 2);
      expect(await valuesOf(svgFormat), (100, 100));
      expect(await valuesOf(const SvgFormat(maxCachedImages: 7)), (7, 7));
    });

    test('is 1 at most when a new one comes and all need much', () async {
      need(_much);
      expect(svgFormat.maxCachedImages, 100);
      expect(await valuesOf(svgFormat), (1, 100));
      expect(await valuesOf(const SvgFormat(maxCachedImages: 1)), (1, 1));
      expect(await valuesOf(const SvgFormat(maxCachedImages: 0)), (0, 0));
    });

    test('is that of the app again, also when nobody asked', () async {
      need(_much);
      const format = SvgFormat(maxCachedImages: 7);
      await parse();
      await Future<void>.delayed(Duration.zero);
      expect(format.maxCachedImages, 7);
      await expectLater(
        parse().then((_) => throw StateError('not taken')),
        throwsStateError,
      );
      expect(format.maxCachedImages, 7);
      final later = parse().then((_) async {
        expect(format.maxCachedImages, 1);
        await null;
        return format.maxCachedImages;
      });
      expect(await later, 7);
      await expectLater(fail(), fails);
      expect(format.maxCachedImages, 7);
    });

    test('changes neither == nor hashCode', () async {
      final hash = svgFormat.hashCode;
      need(_much);
      await parse();
      expect(svgFormat.maxCachedImages, 1);
      expect(svgFormat, SvgFormat());
      expect(svgFormat.hashCode, hash);
    });
  });

  group('the future of parse is like any other:', () {
    test('then, twice, with a value or a future', () async {
      final parsed = parse();
      final results = await Future.wait([
        parsed.then((image) => image.size),
        parsed.then((image) async => image.size),
      ]);
      expect(results, const [Size(9, 9), Size(9, 9)]);
      expect(await parsed, same(await parsed));
    });

    test('then, in the zone of the caller', () async {
      final parsed = parse();
      final zone = Zone.current.fork(zoneValues: {#test: 1});
      expect(await zone.run(() => parsed.then((_) => Zone.current[#test])), 1);
    });

    test('an error', () async {
      await expectLater(fail(), fails);
      await expectLater(fail().then((_) => 1), fails);
      expect(await fail().then((_) => 1, onError: (Object _) => 2), 2);
      expect(
        await fail().then<Object?>(
          (_) => null,
          onError: (Object _, StackTrace stackTrace) => stackTrace,
        ),
        isNotNull,
      );
      try {
        await fail();
        throw StateError('no error');
      } on SvgFormatException {
        // As expected.
      }
    });

    test('catchError', () async {
      final image = await parse();
      expect(await fail().catchError((Object _) => image), same(image));
      await expectLater(
        fail().catchError((Object _) => image, test: (_) => false),
        fails,
      );
      expect(await parse().catchError((Object _) => image), isNot(image));
    });

    test('whenComplete', () async {
      var completed = 0;
      expect(
        await parse().whenComplete(() => completed++),
        isA<ParsedNetImage>(),
      );
      await expectLater(fail().whenComplete(() => completed++), fails);
      await expectLater(
        parse().whenComplete(() => throw StateError('in it')),
        throwsStateError,
      );
      expect(completed, 2);
    });

    test('timeout', () async {
      debugCompileAway = true;
      addTearDown(() => debugCompileAway = false);
      const long = Duration(minutes: 1);
      expect(await parse().timeout(long), isA<ParsedNetImage>());
      await expectLater(fail().timeout(long), fails);
      await expectLater(
        parse().timeout(Duration.zero),
        throwsA(isA<TimeoutException>()),
      );
      final image = await parse();
      expect(
        await parse().timeout(Duration.zero, onTimeout: () => image),
        same(image),
      );
    });

    test('asStream', () async {
      expect(await parse().asStream().toList(), hasLength(1));
      await expectLater(fail().asStream().toList(), fails);
    });

    test('an error that nobody handles is reported', () async {
      final errors = <Object>[];
      await runZonedGuarded(
        () async => unawaited(fail()),
        (error, _) => errors.add(error),
      );
      for (var i = 0; i < 500 && errors.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(errors, [isA<SvgFormatException>()]);
    });
  });
}
