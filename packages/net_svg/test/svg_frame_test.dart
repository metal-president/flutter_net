// Random drawings are drawn in the time that was counted for them, at least
// about. "Random SVG files" in docs/development.md tells how to run others.
@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_svg/flutter_svg.dart' show BytesLoader, PictureInfo, vg;
import 'package:flutter_test/flutter_test.dart';
import 'package:net_svg/net_svg.dart';
import 'package:net_svg/src/compile_svg.dart';
import 'package:net_svg/src/svg_output.dart';
import 'package:vector_graphics_compiler/vector_graphics_compiler.dart'
    show SvgTheme;

import 'random_drawing.dart';

const _drawings = int.fromEnvironment('drawings', defaultValue: 24);
const _seed = int.fromEnvironment('seed', defaultValue: 1);

/// How much of the most that is allowed is drawn, to take less time: this
/// part of it, or one of a drawing that can be there fewer times.
const _part = 16;

/// How long a frame with the most may take. The tests draw without a GPU, so
/// it is much shorter on a device.
const _frame = Duration(seconds: 60);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('random drawings', () async {
    // The first one also starts the renderer.
    await _draw(_compile(RandomDrawing(0).file(1))!);
    var drawn = 0;
    for (var i = 0; i < _drawings; i++) {
      final seed = _seed * 1000000 + i;
      final drawing = RandomDrawing(seed);
      // The most of them that the limits allow.
      var most = 0;
      var tooMany = 1;
      while (tooMany < 1 << 16 && _compile(drawing.file(tooMany)) != null) {
        most = tooMany;
        tooMany *= 4;
      }
      while (tooMany - most > 1 + most ~/ 9) {
        final middle = (most + tooMany) ~/ 2;
        if (_compile(drawing.file(middle)) == null) {
          tooMany = middle;
        } else {
          most = middle;
        }
      }
      if (most < 4) continue;
      drawn++;
      final count = math.max(1, most ~/ _part);
      final compiled = _compile(drawing.file(count))!;
      final memory = ProcessInfo.maxRss;
      // Half of them fill the screen of a phone, which shows a part of them.
      final time = await _draw(compiled, fillsScreen: i.isOdd);
      final growth = ProcessInfo.maxRss - memory;
      printOnFailure('$seed: $most, $time, ${growth >> 20} MB');
      expect(time * (most / count), lessThan(_frame), reason: 'seed $seed');
      expect(growth, lessThan(256 << 20), reason: 'seed $seed');
    }
    expect(drawn, greaterThan(_drawings ~/ 5));
  }, timeout: Timeout.none);

  // The most that is allowed, with sides that are longer than images can be
  // and with sides that are not.
  for (final (width, height) in [
    (1, 2048),
    (3, 6144),
    (10, 20480),
    (49, 100351),
  ]) {
    for (final (w, h) in [(width, height), (height, width)]) {
      test('a pattern of $w × $h', () async {
        await _draw(
          _compile(
            '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100">'
            '<pattern id="p" patternUnits="userSpaceOnUse" width="$w" '
            'height="$h"><path d="M0 0h1v1H0z"/></pattern>'
            '<path fill="url(#p)" d="M0 0h100v100H0z"/></svg>',
          )!,
        );
      });
    }
  }
}

/// The compiled [svg], or null when it is refused.
Uint8List? _compile(String svg) {
  try {
    final compiled = compileSvg(utf8.encode(svg), const SvgTheme());
    countOutput(compiled);
    return compiled;
  } on SvgFormatException {
    return null;
  }
}

/// How long it takes to draw [compiled], all of it in 1,000 × 1,000 pixels or
/// its middle in as many on a screen that is 2.25 times as long as wide.
Future<Duration> _draw(Uint8List compiled, {bool fillsScreen = false}) async {
  final PictureInfo(:picture, :size) = await vg.loadPicture(
    _Bytes(compiled),
    null,
  );
  final screen = fillsScreen ? const Size(667, 1500) : const Size(1000, 1000);
  final fitted = applyBoxFit(
    fillsScreen ? BoxFit.cover : BoxFit.contain,
    size,
    screen,
  );
  final scale = fitted.destination.width / fitted.source.width;
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder)
    ..clipRect(Offset.zero & screen)
    ..translate(screen.width / 2, screen.height / 2)
    ..scale(scale)
    ..translate(-size.width / 2, -size.height / 2)
    ..clipRect(Offset.zero & size)
    ..drawPicture(picture);
  final frame = recorder.endRecording();
  final watch = Stopwatch()..start();
  final image = await frame.toImage(
    screen.width.toInt(),
    screen.height.toInt(),
  );
  await image.toByteData();
  final time = watch.elapsed;
  image.dispose();
  frame.dispose();
  picture.dispose();
  return time;
}

class _Bytes extends BytesLoader {
  const _Bytes(this.bytes);

  final Uint8List bytes;

  @override
  Future<ByteData> loadBytes(BuildContext? context) =>
      SynchronousFuture(ByteData.sublistView(bytes));
}
