import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:net_image/net_image.dart' show ParsedNetImage;
import 'package:vector_graphics_compiler/vector_graphics_compiler.dart'
    show SvgTheme;

import 'compile_svg.dart';
import 'svg_exception.dart';
import 'svg_job.dart';
import 'svg_limits.dart';
import 'svg_needs.dart';
import 'svg_output.dart';
import 'svg_refusals.dart';

/// A place for an SVG file that is parsed. The others wait, so that each has
/// a processor for its time.
///
/// With one place for each order, an icon does not wait for all the large files
/// that came before it, and a large file does not wait for all the icons that
/// come after it.
enum _Place {
  /// Takes the file that has waited longest. On the web, in turn with the
  /// smallest one of the large files.
  first,

  /// Takes the smallest file, on the web only up to [_maxSmallest].
  smallest,
}

/// The largest file for [_Place.smallest], in bytes. On the web, large ones are
/// parsed one after the other: the workers share the memory of the page, and
/// nothing tells how much they use.
const int? _maxSmallest = kIsWeb ? 64 * 1024 : null;

/// The time is counted in ticks of a timer: it stops while the app does.
const _tick = Duration(milliseconds: 100);

/// The most that one tick counts: more has passed when the app was stopped.
/// Browsers slow the timers of hidden pages down, up to one tick in a minute:
/// the time is over later then.
const _maxTick = Duration(seconds: 1);

/// The time for any SVG, and for each megabyte of it.
const _baseTime = Duration(seconds: 5);
const _timePerMegabyte = Duration(seconds: 2);

/// The time to decode the images in an SVG: the others wait for it.
const _loadTime = Duration(seconds: 30);

/// The next SVG after a large one waits until `net_image` took that, and
/// disposed those that are not shown: at once, except in a widget test. An
/// app that calls `SvgFormat.parse` itself may never tell.
const _takeTime = Duration(milliseconds: 100);

/// How much the memory of the app may grow while an SVG is compiled.
const _maxMemory = 512 * 1024 * 1024;

/// How long an SVG that failed is not parsed again, and one that took too
/// long: the device can have been busy.
const _refusalTime = Duration(minutes: 5);
const _lateRefusalTime = Duration(seconds: 30);

/// Makes debug builds parse away from the main isolate too, in tests.
///
/// They parse on it otherwise, except on the web: a widget test then needs
/// no `runAsync`.
@visibleForTesting
bool debugCompileAway = false;

/// Replaces the time that an SVG has, in tests.
@visibleForTesting
Duration? debugSvgTime;

/// Replaces the time to decode the images in an SVG, in tests.
@visibleForTesting
Duration? debugSvgLoadTime;

/// Replaces how much the memory may grow, in tests.
@visibleForTesting
int? debugSvgMemory;

/// Replaces the memory that the app uses, in tests.
@visibleForTesting
int Function()? debugMemoryInUse;

/// Replaces the largest file for the place of the smallest one, in tests.
@visibleForTesting
int? debugMaxSmallest = _maxSmallest;

/// The SVG files that failed. Tests replace it.
@visibleForTesting
var svgRefusals = SvgRefusals();

final _freePlaces = {..._Place.values};

/// The SVG files that wait, in the order in which they came, each with its
/// [number] in it and its [size] in bytes. One that is parsed [alone] needs
/// both places.
final _waiting =
    <({int number, int size, bool alone, Completer<Set<_Place>> turn})>[];
var _number = 0;

/// The number of the last file that [_Place.first] took.
var _lastFirst = 0;

/// How many places are free.
@visibleForTesting
int get debugFreePlaces => _freePlaces.length;

/// How many SVG files wait for a place.
@visibleForTesting
int get debugWaitingSvgs => _waiting.length;

/// Makes an image of an SVG that [compileSvg] compiled.
typedef SvgLoader<T> = Future<T> Function(SvgOutput output);

/// [compileSvg] in another isolate or, on the web, in a worker, then [load].
/// Fails with an [SvgFormatException] when the SVG cannot be parsed or is
/// past a limit, also when it takes too long or, except on the web, too much
/// memory.
///
/// What the SVG needs is in [share] before `load`. The caller ends it.
///
/// When [bytes] are not the SVG itself, [read] makes it of them in its turn,
/// and [size] is about how many bytes it has.
Future<T> parseSvgAway<T extends ParsedNetImage>(
  Uint8List bytes,
  SvgTheme theme,
  SvgShare share,
  SvgLoader<T> load, {
  int? size,
  Future<Uint8List> Function(Uint8List bytes)? read,
}) async {
  if (kDebugMode && !kIsWeb && !debugCompileAway) {
    share.start();
    final svg = read == null ? bytes : await read(bytes);
    final output = countOutput(
      compileSvg(svg, theme, onChecked: share.expect),
      isTrusted: share.isTrusted,
    );
    share.take(await needsOf(output));
    return load(output);
  }
  final fileSize = size ?? bytes.length;
  Future<T> parse() async {
    share.start();
    final svg = read == null ? bytes : await read(bytes);
    return _parse(svg, theme, share, load);
  }

  // Not in the zone of a widget test: the time stands still in it, and the
  // test can end before the parsing. An error does not leave the root zone,
  // so it is a value there.
  final (result, error, stackTrace) = await Zone.root.run(() async {
    try {
      try {
        return (await _inTurn(fileSize, share, parse), null, null);
      } on _MemoryException {
        // The rest of the app can have taken the memory, or another SVG:
        // once more, without another one.
        return (await _inTurn(fileSize, share, parse, alone: true), null, null);
      }
    } on Object catch (error, stackTrace) {
      return (null, error, stackTrace);
    }
  });
  if (error != null) Error.throwWithStackTrace(error, stackTrace!);
  return result!;
}

Future<T> _parse<T extends ParsedNetImage>(
  Uint8List bytes,
  SvgTheme theme,
  SvgShare share,
  SvgLoader<T> load,
) async {
  final output = await _compile(bytes, theme, share);
  final SvgNeeds needs;
  try {
    needs = await needsOf(output);
  } on SvgFormatException catch (error) {
    await svgRefusals.add(
      bytes,
      theme,
      error.message,
      _refusalTime,
      isTrusted: share.isTrusted,
    );
    rethrow;
  }
  share.take(needs);
  final time = debugSvgLoadTime ?? _loadTime;
  final image = load(output);
  final late = Completer<T>();
  final timer = _startTicks((timer, used) {
    if (used < time) return;
    timer.cancel();
    image.then((image) => image.dispose()).ignore();
    late.completeError(
      SvgFormatException(
        'The images in the SVG were not decoded in ${time.inSeconds} s',
      ),
    );
  });
  try {
    return await Future.any([image, late.future]);
  } finally {
    timer.cancel();
  }
}

/// Calls [onTick] at each tick, with the time since the start that counts.
Timer _startTicks(void Function(Timer timer, Duration used) onTick) {
  final watch = Stopwatch()..start();
  var used = Duration.zero;
  return Timer.periodic(_tick, (timer) {
    final tick = watch.elapsed;
    watch.reset();
    used += tick < _maxTick ? tick : _maxTick;
    onTick(timer, used);
  });
}

/// Runs [run] for the SVG of [share], a file of [size] bytes, once there is a
/// place for it, or once no other SVG is parsed if [alone].
Future<T> _inTurn<T>(
  int size,
  SvgShare share,
  Future<T> Function() run, {
  bool alone = false,
}) async {
  final turn = Completer<Set<_Place>>();
  _waiting.add((number: _number++, size: size, alone: alone, turn: turn));
  _startNext();
  final places = await turn.future;
  try {
    return await run();
  } finally {
    void free() {
      _freePlaces.addAll(places);
      _startNext();
    }

    if (share.isLarge) {
      unawaited(
        share.settled
            .timeout(_takeTime, onTimeout: () => share.isLate = true)
            .whenComplete(free),
      );
    } else {
      free();
    }
  }
}

void _startNext() {
  final most = debugMaxSmallest;
  if (_freePlaces.contains(_Place.first) && _waiting.isNotEmpty) {
    var index = 0;
    // Only this place takes large files: the smallest of them, but then the
    // file that has waited longest, if that one passed it.
    if (most != null && _waiting.first.number > _lastFirst) {
      index = _smallest((size) => size > most) ?? 0;
    }
    final next = _waiting[index];
    // The other place gets no other file before.
    if (next.alone && _freePlaces.length < _Place.values.length) return;
    _lastFirst = next.number;
    _start(index, next.alone ? {..._Place.values} : {_Place.first});
  }
  if (!_freePlaces.contains(_Place.smallest)) return;
  final index = _smallest((size) => most == null || size <= most);
  if (index != null) _start(index, {_Place.smallest});
}

/// The first of the smallest files that wait, of those with such a size.
int? _smallest(bool Function(int size) isSuch) {
  int? smallest;
  for (final (i, file) in _waiting.indexed) {
    if (file.alone || !isSuch(file.size)) continue;
    if (smallest == null || file.size < _waiting[smallest].size) smallest = i;
  }
  return smallest;
}

void _start(int index, Set<_Place> places) {
  _freePlaces.removeAll(places);
  _waiting.removeAt(index).turn.complete(places);
}

Future<SvgOutput> _compile(
  Uint8List bytes,
  SvgTheme theme,
  SvgShare share,
) async {
  final message = await svgRefusals.messageFor(
    bytes,
    theme,
    isTrusted: share.isTrusted,
  );
  if (message != null) throw SvgFormatException(message);
  final time =
      debugSvgTime ??
      _baseTime + _timePerMegabyte * (bytes.length / (1024 * 1024));
  final inUse = debugMemoryInUse ?? memoryInUse;
  // The least since the start: memory of before can become free.
  var memory = inUse();
  final job = await SvgJob.start(
    bytes,
    theme,
    share.expect,
    isTrusted: share.isTrusted,
  );
  SvgFormatException? reason;
  final timer = _startTicks((timer, used) {
    final now = inUse();
    memory = math.min(memory, now);
    if (now - memory > (debugSvgMemory ?? _maxMemory)) {
      reason = const _MemoryException();
    } else if (used >= time) {
      reason = SvgFormatException(
        'The SVG was not parsed in ${time.inSeconds} s',
      );
    } else {
      return;
    }
    timer.cancel();
    job.stop();
  });
  final SvgOutput? result;
  try {
    // Without the timer once it ended: it must not stop another one then.
    result = await job.result.whenComplete(timer.cancel);
  } on SvgFormatException catch (error) {
    await svgRefusals.add(
      bytes,
      theme,
      error.message,
      _refusalTime,
      isTrusted: share.isTrusted,
    );
    rethrow;
  }
  if (result != null) return result;
  final error =
      reason ?? const SvgFormatException('The parser of the SVG ended');
  if (reason != null && reason is! _MemoryException) {
    await svgRefusals.add(
      bytes,
      theme,
      error.message,
      _lateRefusalTime,
      isTrusted: share.isTrusted,
    );
  }
  throw error;
}

/// Not remembered: what else the app does counts too.
class _MemoryException extends SvgFormatException {
  const _MemoryException() : super('The SVG took too much memory to parse');
}
