import 'dart:async';
import 'dart:convert';
import 'dart:io' show gzip;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:net_image/net_image.dart';
import 'package:net_svg/net_svg.dart';
import 'package:net_svg/src/compile_svg.dart';
import 'package:net_svg/src/svg_job.dart';
import 'package:net_svg/src/svg_limits.dart';
import 'package:net_svg/src/svg_needs.dart';
import 'package:net_svg/src/svg_output.dart';
import 'package:net_svg/src/svg_queue.dart';
import 'package:net_svg/src/svg_refusals.dart';
import 'package:vector_graphics_compiler/vector_graphics_compiler.dart'
    show SvgTheme;

const theme = SvgTheme();

Uint8List svg(String content) => utf8.encode(
  '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24">$content</svg>',
);

final icon = svg('<path d="M4 4h16v16z"/>');

/// Takes about half a second to parse: it has 900,000 dashes. Another [id]
/// makes it another file.
Uint8List slow({int id = 0}) => utf8.encode(
  '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 9000 9000">'
  '<path id="$id" fill="none" stroke="#000" stroke-dasharray="1" '
  'd="M0 0${'h9000v9000' * 50}"/></svg>',
);

/// Gives the compiled SVG in place of an image.
class CompiledSvg extends Fake implements ParsedNetImage {
  CompiledSvg(this.bytes);

  final Uint8List bytes;
  var isDisposed = false;

  @override
  void dispose() => isDisposed = true;
}

Future<Uint8List> compileAway(
  Uint8List svg,
  SvgTheme theme, {
  bool isTrusted = false,
}) async {
  final share = SvgShare(svg.length, isTrusted: isTrusted);
  try {
    final image = await parseSvgAway(
      svg,
      theme,
      share,
      (output) async => CompiledSvg(output.bytes),
    );
    return image.bytes;
  } finally {
    share.end();
  }
}

Matcher failsWith(String message) => throwsA(
  isA<SvgFormatException>().having(
    (e) => e.message,
    'message',
    contains(message),
  ),
);

/// Tells of each SVG that was parsed and failed.
class _Refusals extends SvgRefusals {
  _Refusals(super.now, {required this.onAdd});

  final void Function() onAdd;

  @override
  Future<void> add(
    Uint8List bytes,
    SvgTheme theme,
    String message,
    Duration time, {
    bool isTrusted = false,
  }) {
    onAdd();
    return super.add(bytes, theme, message, time, isTrusted: isTrusted);
  }
}

/// Remembers nothing: tells which SVG starts, and when one fails.
class _Watched extends SvgRefusals {
  _Watched({required this.onStart, required this.onFail});

  final void Function(Uint8List bytes) onStart;
  final void Function() onFail;

  @override
  Future<String?> messageFor(
    Uint8List bytes,
    SvgTheme theme, {
    bool isTrusted = false,
  }) {
    onStart(bytes);
    return Future.value();
  }

  @override
  Future<void> add(
    Uint8List bytes,
    SvgTheme theme,
    String message,
    Duration time, {
    bool isTrusted = false,
  }) {
    onFail();
    return Future.value();
  }
}

/// A theme that fails in the other isolate with an error that cannot be sent
/// from it: a [Finalizer] is in it.
class _UnsendableTheme extends SvgTheme {
  const _UnsendableTheme();

  @override
  double get fontSize => throw _Unsendable();
}

class _Unsendable extends SvgFormatException {
  _Unsendable() : super('unsendable');

  final finalizer = Finalizer<void>((_) {});
}

/// An SVG with a comment of 300,000 bytes, compressed with gzip.
const _compressed =
    'H4sIAAAAAAAC/+3KQQ6CMAAAwa/U3ksb9GSAg38xaKJihFCeL+8gM9njdvM6hu39+sx9fCzL'
    '95pzrbWp52b6jbktpeT9iGF93utt2vpYQgntZS8O3SmlDQAAAAAAAAAAAAAAAAAAAAAAAAAA'
    'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'
    'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'
    'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'
    'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'
    'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'
    'DiSlocvzOg5/OhLI5SmUBAA=';

/// A PNG with one color.
Future<Uint8List> _photo(int width, int height) async {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawColor(const Color(0xff2962ff), BlendMode.src);
  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  final png = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  picture.dispose();
  return Uint8List.sublistView(png!);
}

void main() {
  setUp(() => debugCompileAway = true);
  final maxSmallest = debugMaxSmallest;
  tearDown(() {
    debugCompileAway = false;
    debugSvgTime = null;
    debugSvgLoadTime = null;
    debugSvgMemory = null;
    debugMemoryInUse = null;
    debugMaxSmallest = maxSmallest;
    svgRefusals = SvgRefusals();
  });

  test(
    'gives what compileSvg gives, and leaves the bytes as they are',
    () async {
      final before = Uint8List.fromList(icon);
      final compiled = compileSvg(icon, theme);
      expect(await compileAway(icon, theme), compiled);
      expect(await compileAway(icon, theme), compiled);
      expect(icon, before);
    },
  );

  test('uses the theme', () async {
    const other = SvgTheme(fontSize: 20, xHeight: 10);
    final text = svg('<rect width="1em" height="1ex" fill="currentColor"/>');
    expect(await compileAway(text, other), compileSvg(text, other));
    expect(await compileAway(text, theme), isNot(compileSvg(text, other)));
  });

  test('gives the error of a check', () async {
    await expectLater(
      compileAway(svg('<path stroke-dasharray="-1"/>'), theme),
      failsWith('a negative value'),
    );
  });

  test('what an SVG needs counts before the parser is done', () async {
    // The checks accept it, and the parser does not.
    final broken = utf8.encode(
      '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 9 9">'
      '<pattern id="p" width="500" height="500" patternUnits="userSpaceOnUse">'
      '<path d="M0 0h1v1z"/></pattern><rect width="9" height="9" '
      'fill="url(#p)"/><rect width="a"/></svg>',
    );
    final counted = <int>[];
    svgRefusals = _Watched(
      onStart: (_) => counted.add(svgNeeds.memory),
      onFail: () => counted.add(svgNeeds.memory),
    );
    await expectLater(
      compileAway(broken, theme),
      failsWith('cannot be parsed'),
    );
    // At first for the file alone, then for the pattern too.
    expect(counted, [broken.length * 2, broken.length * 2 + 500 * 500 * 4]);
  });

  test('gives an error that the isolate cannot send', () async {
    // The parser reads the font size for `em`.
    final text = svg('<rect width="1em" height="1em"/>');
    await expectLater(
      compileAway(text, const _UnsendableTheme()),
      throwsA(isA<Object>().having((e) => '$e', 'text', contains('Finalizer'))),
    );
  }, skip: kIsWeb);

  test('many at once, also with errors between them', () async {
    final broken = svg('<path');
    final compiled = compileSvg(icon, theme);
    await Future.wait([
      for (var i = 0; i < 20; i++) ...[
        expectLater(compileAway(broken, theme), throwsA(anything)),
        expectLater(compileAway(icon, theme), completion(compiled)),
      ],
    ]);
  });

  group('of the two places,', () {
    final started = <int>[];
    setUp(started.clear);

    /// An SVG with a comment of [length], which stays in its place until the
    /// [gate] completes. Tells in [started] when it is parsed.
    Future<void> parse(int length, [Future<void>? gate]) async {
      final file = svg('<!--${'x' * length}-->');
      final share = SvgShare(file.length);
      try {
        await parseSvgAway(file, theme, share, (output) async {
          started.add(length);
          await gate;
          return CompiledSvg(output.bytes);
        });
      } finally {
        share.end();
      }
    }

    Future<void> until(bool Function() isDone) async {
      while (!isDone()) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
    }

    /// Takes the place for the first one that waits, then the one for the
    /// smallest, until the returned gates complete.
    Future<(Completer<void>, Completer<void>)> takeBoth() async {
      final gates = (Completer<void>(), Completer<void>());
      final all = [parse(9000, gates.$1.future), parse(9001, gates.$2.future)];
      addTearDown(() async {
        for (final gate in [gates.$1, gates.$2]) {
          if (!gate.isCompleted) gate.complete();
        }
        await Future.wait(all);
      });
      await until(() => started.length == 2);
      started.clear();
      return gates;
    }

    const lengths = [5000, 30, 7000, 200, 31];

    test('one takes the smallest file', () async {
      final (_, smallest) = await takeBoth();
      final all = lengths.map(parse).toList();
      smallest.complete();
      await Future.wait(all);
      expect(started, [30, 31, 200, 5000, 7000]);
    });

    test('one takes the file that has waited longest', () async {
      final (first, _) = await takeBoth();
      final all = lengths.map(parse).toList();
      first.complete();
      await Future.wait(all);
      expect(started, lengths);
    });

    test('none is free while a file waits', () async {
      for (final lengths in [
        [100, 100, 100, 100],
        [100, 200, 300, 400],
        [400, 300, 200, 100],
      ]) {
        final gates = [for (final _ in lengths) Completer<void>()];
        final all = [
          for (final (i, length) in lengths.indexed)
            parse(length, gates[i].future),
        ];
        await until(() => started.length == 2);
        expect(debugWaitingSvgs, 2);
        // One of the two ends, and another one is there at once.
        gates[lengths.indexOf(started.first)].complete();
        await until(() => started.length == 3);
        expect(debugWaitingSvgs, 1);
        for (final gate in gates) {
          if (!gate.isCompleted) gate.complete();
        }
        await Future.wait(all);
        started.clear();
      }
    });

    test('a large file gets one while smaller ones come and come', () async {
      final (first, smallest) = await takeBoth();
      final all = [parse(30), parse(8000)];
      var isDone = false;
      var count = 0;
      // Two more for each one that ends: they would go on without the limit.
      Future<void> parseMore() async {
        count++;
        await parse(count % 7);
        if (!isDone && count < 500) all.addAll([parseMore(), parseMore()]);
      }

      all.addAll([for (var i = 0; i < 4; i++) parseMore()]);
      first.complete();
      smallest.complete();
      await until(() => started.contains(8000));
      isDone = true;
      // Before it, one place took only the one that came earlier.
      expect(started.indexOf(8000), lessThan(50));
      expect(debugWaitingSvgs, greaterThan(0));
      while (all.isNotEmpty) {
        await all.removeLast();
      }
    });

    group('only one takes large files on the web:', () {
      setUp(() {
        expect(maxSmallest, kIsWeb ? 64 * 1024 : null);
        debugMaxSmallest = svg('<!--${'x' * 1000}-->').length;
      });

      /// The large files that were parsed, in their order, when those of
      /// [lengths] came one after the other while the first one was parsed.
      Future<List<int>> startLarge(
        List<int> lengths, {
        Future<void> Function()? onEach,
      }) async {
        final gates = [for (final _ in lengths) Completer<void>()];
        final all = [
          for (final (i, length) in lengths.indexed)
            parse(length, gates[i].future),
        ];
        List<int> large() => [
          for (final length in started)
            if (length > 1000) length,
        ];
        for (var i = 0; i < lengths.length; i++) {
          await until(() => large().length == i + 1);
          await onEach?.call();
          expect(large(), hasLength(i + 1));
          expect(debugFreePlaces, 1);
          expect(debugWaitingSvgs, lengths.length - i - 1);
          gates[lengths.indexOf(large().last)].complete();
        }
        await Future.wait(all);
        return large();
      }

      test('small ones do not wait for them', () async {
        final lengths = [2000, 5000, 1001, 3000];
        await startLarge(
          lengths,
          onEach: () => Future.wait([parse(1000), parse(10), parse(999)]),
        );
        expect(started, hasLength(lengths.length * 4));
      });

      test('the smallest one, then the one that it passed', () async {
        expect(await startLarge([5000, 9000, 8000, 7000, 6000, 1001, 1002]), [
          5000,
          ...[1001, 9000],
          ...[1002, 8000],
          ...[6000, 7000],
        ]);
      });

      test('a smaller one waits only for the one that is parsed', () async {
        // The others came before it, one after the other.
        expect(await startLarge([9005, 9006, 9007, 9008, 2000]), [
          9005,
          2000,
          9006,
          9007,
          9008,
        ]);
      });

      test('one that waits longest gets it too, also a small one', () async {
        final most = debugMaxSmallest;
        debugMaxSmallest = null;
        final (first, smallest) = await takeBoth();
        debugMaxSmallest = most;
        final all = [parse(900), parse(5000), parse(2000)];
        await until(() => debugWaitingSvgs == 3);
        // The other place stays with another one.
        first.complete();
        await Future.wait(all);
        expect(started, [2000, 900, 5000]);
        smallest.complete();
      });
    });

    test('each counts its file from the start, not one that waits', () async {
      final starting = <int>[];
      svgRefusals = _Watched(
        onStart: (_) => starting.add(svgNeeds.memory),
        onFail: () {},
      );
      final (first, smallest) = await takeBoth();
      final needs = svgNeeds.memory;
      starting.clear();
      final gates = [Completer<void>(), Completer<void>()];
      final all = [
        for (final gate in gates) parse(6000, gate.future),
        parse(7000),
        parse(8000),
      ];
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(debugWaitingSvgs, 4);
      expect(starting, isEmpty);
      expect(svgNeeds.memory, needs);
      first.complete();
      smallest.complete();
      await until(() => started.length == 2);
      // Two start at the same time, and both count.
      expect(starting, hasLength(2));
      expect(starting.last, greaterThanOrEqualTo(2 * 2 * 6000));
      for (final gate in gates) {
        gate.complete();
      }
      await Future.wait(all);
      expect(starting, hasLength(4));
      expect(svgNeeds.memory, 0);
    });

    for (final (size, file) in [
      (300000, () => base64.decode(_compressed)),
      // `dart:io` is not there on the web.
      if (!kIsWeb)
        (
          9 * 1024 * 1024,
          () => Uint8List.fromList(
            gzip.encode(svg('<!--${'x' * (9 * 1024 * 1024)}-->')),
          ),
        ),
    ]) {
      test('a compressed file of $size bytes is as large as without', () async {
        final sizes = <int>[];
        svgRefusals = _Watched(
          onStart: (bytes) => sizes.add(bytes.length),
          onFail: () {},
        );
        final (first, smallest) = await takeBoth();
        sizes.clear();
        final large = file();
        final other = svg('<!--${'y' * 50000}-->');
        expect(large.length, lessThan(other.length));
        final all = <Future<ParsedNetImage>>[];
        for (final file in [large, other]) {
          all.add(svgFormat.parse(file));
          await until(() => debugWaitingSvgs == all.length);
        }
        smallest.complete();
        await until(() => sizes.isNotEmpty);
        // On the web, only this one takes a large file.
        first.complete();
        for (final image in await Future.wait(all)) {
          image.dispose();
        }
        expect(sizes, [other.length, greaterThan(size)]);
      });
    }

    test('that of a large SVG is free once `net_image` took it', () async {
      final (first, smallest) = await takeBoth();
      final file = svg('');
      final share = SvgShare(file.length);
      addTearDown(share.end);
      final image = parseSvgAway(file, theme, share, (output) async {
        share.expect((memory: 2 * 1024 * 1024, work: 0));
        return CompiledSvg(output.bytes);
      });
      smallest.complete();
      await image;
      final next = parse(10);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(started, isEmpty);
      expect(debugWaitingSvgs, 1);
      share.keep();
      await next;
      expect(share.isLate, isFalse);
      first.complete();
    });

    test('a compressed file is not decompressed before its turn', () async {
      final (first, smallest) = await takeBoth();
      final damaged = base64.decode(_compressed)..fillRange(100, 110, 0xff);
      Object? error;
      final parsed = svgFormat
          .parse(damaged)
          .then<void>((_) {}, onError: (Object e) => error = e);
      await until(() => debugWaitingSvgs == 1);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(error, isNull);
      first.complete();
      smallest.complete();
      await parsed;
      expect('$error', contains('The compressed SVG is damaged'));
    });

    for (final isFirst in [true, false]) {
      test('both are for one that is parsed again on its own, after the '
          '${isFirst ? 'first' : 'smallest'}', () async {
        final (first, smallest) = await takeBoth();
        final large = slow();
        var parsings = 0;
        var inUse = 0;
        svgRefusals = _Watched(
          onStart: (bytes) {
            if (identical(bytes, large)) parsings++;
          },
          onFail: () {},
        );
        // Too much for the first parsing only.
        debugMemoryInUse = () =>
            parsings == 1 ? inUse += 1024 * 1024 * 1024 : inUse;
        final share = SvgShare(large.length);
        final gate = Completer<void>();
        final again = parseSvgAway(large, theme, share, (output) async {
          started.add(-1);
          await gate.future;
          return CompiledSvg(output.bytes);
        }).whenComplete(share.end);
        (isFirst ? first : smallest).complete();
        await until(() => parsings == 1 && debugFreePlaces == 1);
        // It waits for both. Until then the one for the smallest is used.
        final all = [parse(20), parse(40)];
        await Future<void>.delayed(const Duration(milliseconds: 100));
        expect(started, isFirst ? isEmpty : [20, 40]);
        expect(debugFreePlaces, 1);
        started.clear();
        (isFirst ? smallest : first).complete();
        await until(() => started.isNotEmpty);
        all.add(parse(10));
        await Future<void>.delayed(const Duration(milliseconds: 100));
        expect(started, [-1]);
        expect(debugFreePlaces, 0);
        gate.complete();
        await Future.wait([again, ...all]);
      }, skip: kIsWeb);
    }

    /// Fails when only one place is free: each of the two waits for the other.
    Future<void> expectBothFree() async {
      final both = Completer<void>();
      var there = 0;
      Future<void> meet() {
        if (++there == 2) both.complete();
        return both.future;
      }

      debugSvgLoadTime = const Duration(seconds: 5);
      Future<void> parse() async {
        final share = SvgShare(icon.length);
        try {
          await parseSvgAway(icon, theme, share, (output) async {
            await meet();
            return CompiledSvg(output.bytes);
          });
        } finally {
          share.end();
        }
      }

      await Future.wait([parse(), parse()]);
      debugSvgLoadTime = null;
    }

    final pattern = svg(
      '<pattern id="p" width="900" height="900" patternUnits="userSpaceOnUse">'
      '<path d="M0 0h1v1z"/></pattern><path fill="url(#p)" d="M0 0h9v9z"/>',
    );
    final endless = svg('<?a?>' * 4000000);
    Future<CompiledSvg> take(SvgOutput output) async =>
        CompiledSvg(output.bytes);
    for (final (name, file, load, prepare) in [
      ('is not valid', svg('<path'), take, () {}),
      ('is past a limit', svg('<path stroke-dasharray="-1"/>'), take, () {}),
      (
        'is past a limit after the parsing',
        svg('<image width="9" height="9" href="data:image/png;base64,AAAA"/>'),
        take,
        () {},
      ),
      (
        'took too long',
        endless,
        take,
        () {
          debugSvgTime = const Duration(milliseconds: 200);
          debugMemoryInUse = () => 0;
          // Each is parsed. To remember it takes a debug build on the web
          // long.
          svgRefusals = _Watched(onStart: (_) {}, onFail: () {});
        },
      ),
      // Twice, the second time with both places.
      if (!kIsWeb)
        (
          'took too much memory',
          endless,
          take,
          () {
            var inUse = 0;
            debugMemoryInUse = () => inUse += 1024 * 1024 * 1024;
          },
        ),
      (
        'cannot be loaded',
        icon,
        (SvgOutput _) async => throw const FormatException('not an image'),
        () {},
      ),
      (
        'throws at once when it is loaded',
        icon,
        (SvgOutput _) => throw const FormatException('not an image'),
        () {},
      ),
      (
        'is not loaded in time',
        icon,
        (SvgOutput _) => Completer<CompiledSvg>().future,
        () => debugSvgLoadTime = const Duration(milliseconds: 200),
      ),
      (
        'is too much together with others',
        pattern,
        take,
        () {
          final others = SvgShare(0)
            ..start()
            ..expect((memory: maxPixels * 4 * 4, work: 0))
            ..shown = 1;
          addTearDown(others.end);
        },
      ),
    ]) {
      test('each is free again after an SVG that $name', () async {
        prepare();
        await Future.wait([
          for (var i = 0; i < 5; i++)
            expectLater(() async {
              final share = SvgShare(file.length);
              try {
                await parseSvgAway(file, theme, share, load);
              } finally {
                share.end();
              }
            }(), throwsA(anything)),
        ]);
        debugSvgTime = null;
        debugMemoryInUse = null;
        svgRefusals = SvgRefusals();
        await expectBothFree();
      });
    }

    test('each is free again after an SVG that nobody takes', () async {
      final images = await Future.wait([
        for (var i = 0; i < 5; i++) svgFormat.parse(pattern),
      ]);
      await expectBothFree();
      for (final image in images) {
        image.dispose();
      }
    });
  });

  // In real time from here on: another isolate, or a worker, does the work.
  test('stops after the time, which starts with the parsing', () async {
    const time = Duration(milliseconds: 300);
    final watch = Stopwatch()..start();
    final failed = <Duration>[];
    svgRefusals = _Watched(
      // The icon has the usual time: a busy computer takes long for it too.
      onStart: (bytes) => debugSvgTime = identical(bytes, icon) ? null : time,
      onFail: () => failed.add(watch.elapsed),
    );
    // Two at once on the web too.
    debugMaxSmallest = null;
    // Only the time ends an SVG here, not the memory of the process.
    debugMemoryInUse = () => 0;
    // Takes much longer to parse than it has.
    final endless = svg('<?a?>' * 4000000);
    final ended = <int>[];
    await Future.wait([
      for (var i = 0; i < 4; i++)
        expectLater(
          compileAway(endless, theme).whenComplete(() => ended.add(i)),
          failsWith('was not parsed in'),
        ),
      // Waits behind all of them.
      compileAway(icon, theme).whenComplete(() => ended.add(4)),
    ]);
    expect(ended, hasLength(5));
    expect(ended.first, isIn([0, 1]));
    expect(failed, hasLength(4));
    expect(failed.first, greaterThanOrEqualTo(time));
    // Two at once: the third had all of its time after the first one failed,
    // however long it waited before.
    expect(failed[2] - failed[0], greaterThanOrEqualTo(time));
  });

  group('the images in an SVG', () {
    Future<CompiledSvg> load(Future<CompiledSvg> image) async {
      final share = SvgShare(icon.length);
      try {
        return await parseSvgAway(icon, theme, share, (_) => image);
      } finally {
        share.end();
      }
    }

    test('that are not decoded in time do not stop the others', () async {
      debugSvgLoadTime = const Duration(milliseconds: 200);
      final images = [for (var i = 0; i < 3; i++) Completer<CompiledSvg>()];
      await Future.wait([
        for (final image in images)
          expectLater(load(image.future), failsWith('were not decoded in')),
        // Waits behind all of them.
        compileAway(icon, theme),
      ]);
      // One that comes later is not lost. It can be parsed again.
      final late = CompiledSvg(icon);
      images.first.complete(late);
      await Future<void>.delayed(Duration.zero);
      expect(late.isDisposed, isTrue);
      await compileAway(icon, theme);
    });

    test('have their time also when the app was stopped', () async {
      debugSvgLoadTime = const Duration(milliseconds: 1300);
      final image = Completer<CompiledSvg>();
      final loaded = load(image.future);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      final watch = Stopwatch()..start();
      while (watch.elapsedMilliseconds < 1500) {}
      await Future<void>.delayed(const Duration(milliseconds: 20));
      image.complete(CompiledSvg(icon));
      expect((await loaded).isDisposed, isFalse);
    });
  });

  group('memory', () {
    const gigabyte = 1024 * 1024 * 1024;

    test('is known, except on the web', () {
      expect(memoryInUse(), kIsWeb ? 0 : greaterThan(1024 * 1024));
    });

    test('one that takes too much is parsed again, on its own', () async {
      final started = Completer<void>();
      var inUse = 0;
      var asked = 0;
      debugMemoryInUse = () {
        asked++;
        if (!started.isCompleted) started.complete();
        return inUse;
      };
      final ended = <String>[];
      final first = compileAway(slow(), theme);
      await started.future;
      // Something else in the app takes it, and keeps it.
      inUse = gigabyte;
      final longer = compileAway(slow(id: 1), theme);
      await Future.wait([
        first.whenComplete(() => ended.add('again')),
        longer
            .then((_) {
              ended.add('longer');
              // One of the same size.
              return compileAway(slow(id: 2), theme);
            })
            .whenComplete(() => ended.add('next')),
      ]);
      expect(ended, ['longer', 'again', 'next']);
      expect(asked, greaterThan(3));
    });

    test('one that takes too much twice fails, for now', () async {
      var asked = 0;
      // Each of the two parsings has a start and a tick.
      debugMemoryInUse = () => const [0, 1, 1, 2][asked++] * gigabyte;
      await expectLater(
        compileAway(slow(), theme),
        failsWith('too much memory'),
      );
      expect(asked, 4);
      debugMemoryInUse = null;
      expect(await compileAway(slow(), theme), isNotEmpty);
    });

    test('may grow by 512 MB, and not by more', () async {
      const most = 512 * 1024 * 1024;
      var asked = 0;
      var grown = most;
      // Nothing at the start of a parsing, [grown] at its first tick.
      debugMemoryInUse = () => (asked++).isEven ? 0 : grown;
      expect(await compileAway(slow(), theme), isNotEmpty);
      // At the start, and at least once after it.
      expect(asked, greaterThan(1));
      asked = 0;
      grown = most + 1;
      await expectLater(
        compileAway(slow(id: 1), theme),
        failsWith('too much memory'),
      );
    });

    test('that becomes free is not used for the SVG', () async {
      var asked = 0;
      debugMemoryInUse = () => const [4, 2, 3, 3, 1, 2][asked++] * gigabyte;
      debugSvgMemory = gigabyte ~/ 2;
      await expectLater(
        compileAway(slow(), theme),
        failsWith('too much memory'),
      );
      expect(asked, 6);
    });
  });

  // The images are in the memory of the process on these platforms only.
  test('photos that the app opens meanwhile do not stop an SVG', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final photo = await _photo(4000, 3000);
    // The memory of the process, read before and after the photos, and given
    // to the parsing at fixed points: how busy the computer is changes nothing.
    final before = memoryInUse();
    final photos = await Future.wait([
      for (var i = 0; i < 6; i++) decodeImageFromList(photo),
    ]);
    final after = memoryInUse();
    // The photos need more than this.
    debugSvgMemory = 120 * 1024 * 1024;
    expect(after - before, greaterThan(debugSvgMemory!));
    var asked = 0;
    // They come after the start of the parsing, and stay.
    debugMemoryInUse = () => asked++ == 0 ? before : after;
    expect(await compileAway(slow(), theme), isNotEmpty);
    // The first parsing was stopped, and there was another one.
    expect(asked, greaterThan(2));
    for (final photo in photos) {
      photo.dispose();
    }
  }, skip: kIsWeb);

  group('an SVG that failed is not parsed again', () {
    var parsed = 0;
    var now = Duration.zero;
    setUp(() {
      parsed = 0;
      now = Duration.zero;
      svgRefusals = _Refusals(() => now, onAdd: () => parsed++);
    });
    final broken = svg('<path');

    test('for some minutes', () async {
      Object? error;
      try {
        await compileAway(broken, theme);
      } on SvgFormatException catch (e) {
        error = e;
      }
      expect(parsed, 1);
      now = const Duration(minutes: 5) - const Duration(milliseconds: 1);
      await expectLater(
        compileAway(Uint8List.fromList(broken), theme),
        failsWith((error! as SvgFormatException).message),
      );
      expect(parsed, 1);
      now = const Duration(minutes: 5);
      await expectLater(compileAway(broken, theme), throwsA(anything));
      expect(parsed, 2);
    });

    test('for less long when it took too long', () async {
      debugSvgTime = Duration.zero;
      final late = slow();
      await expectLater(
        compileAway(late, theme),
        failsWith('was not parsed in'),
      );
      debugSvgTime = null;
      parsed = 0;
      now = const Duration(milliseconds: 29999);
      await expectLater(
        compileAway(late, theme),
        failsWith('was not parsed in'),
      );
      expect(parsed, 0);
      now = const Duration(seconds: 30);
      expect(await compileAway(late, theme), isNotEmpty);
    });

    test('also when it is only seen after the parsing', () async {
      final image = svg(
        '<image width="9" height="9" href="data:image/png;base64,AAAA"/>',
      );
      // A trusted one is remembered apart from the others.
      for (final (isTrusted, count) in [(false, 1), (true, 2)]) {
        for (var i = 0; i < 2; i++) {
          await expectLater(
            compileAway(image, theme, isTrusted: isTrusted),
            failsWith('size of an image'),
          );
          expect(parsed, count);
        }
      }
    });

    test('also when the same one waits already', () async {
      await Future.wait([
        for (var i = 0; i < 10; i++)
          expectLater(compileAway(broken, theme), throwsA(anything)),
      ]);
      expect(parsed, lessThanOrEqualTo(2));
    });

    test('but others are, also with the same size or theme', () async {
      await expectLater(compileAway(broken, theme), throwsA(anything));
      final other = Uint8List.fromList(broken)..last = 0x20;
      await expectLater(compileAway(other, theme), throwsA(anything));
      const larger = SvgTheme(fontSize: 20);
      await expectLater(compileAway(broken, larger), throwsA(anything));
      expect(parsed, 3);
      final third = Uint8List.fromList(broken)..last = 0x0a;
      for (var i = 0; i < 2; i++) {
        await expectLater(compileAway(third, larger), throwsA(anything));
        expect(parsed, 4);
      }
    });
  });

  group('SvgRefusals', () {
    const time = Duration(minutes: 1);

    test('reads all of a large file', () async {
      final refusals = SvgRefusals();
      final file = Uint8List(600 * 1024 + 7);
      await refusals.add(file, theme, 'failed', time);
      expect(
        await refusals.messageFor(Uint8List.fromList(file), theme),
        'failed',
      );
      for (final i in [0, 128 * 1024, file.length - 1]) {
        final other = Uint8List.fromList(file)..[i] = 1;
        expect(await refusals.messageFor(other, theme), isNull, reason: '$i');
      }
    });

    test('remembers the last 100', () async {
      final refusals = SvgRefusals();
      Uint8List file(int i) => Uint8List.fromList([i]);
      for (var i = 0; i < 100; i++) {
        await refusals.add(file(i), theme, '$i', time);
      }
      // Again: it is the last one now.
      await refusals.add(file(1), theme, 'again', time);
      await refusals.add(file(100), theme, '100', time);
      await refusals.add(file(101), theme, '101', time);
      final messages = [
        for (final i in [0, 1, 2, 3, 100, 101])
          await refusals.messageFor(file(i), theme),
      ];
      expect(messages, [null, 'again', null, '3', '100', '101']);
    });
  });

  // The last one: what still loads when a widget test ends is never done, and
  // counts in `svgNeeds`.
  testWidgets('does not wait for a widget test that does not', (tester) async {
    for (var i = 0; i < 3; i++) {
      unawaited(compileAway(icon, theme));
    }
    final compiled = await tester.runAsync(() => compileAway(icon, theme));
    expect(compiled, compileSvg(icon, theme));
  });
}
