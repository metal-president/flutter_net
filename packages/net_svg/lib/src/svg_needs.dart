import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

import 'svg_exception.dart';
import 'svg_limits.dart';

/// The most that all parsed SVG images need, shown or kept by `net_image`.
const _most = (memory: maxPixels * 4 * 4, work: 2000000);

/// From this on, `net_image` keeps only the newest one of those that are not
/// shown.
const _much = (memory: maxPixels * 4, work: 1000000);

/// An SVG that needs less than this counts too, but is only refused past
/// twice the most.
const _little = (memory: 1024 * 1024, work: 10000);

/// How often the image cache of Flutter may be emptied.
const _clearInterval = Duration(minutes: 1);

/// Whether Flutter keeps all that an SVG needs as long as there is a raster
/// image of it, however small: with Skia, but not with Impeller. On the web,
/// Skwasm does, and CanvasKit does not. An app that was built with `--wasm`
/// runs with CanvasKit in a browser that cannot run the other.
var _rastersKeepSvgs = kIsWeb
    ? isSkwasm
    : !ui.ImageFilter.isShaderFilterSupported;

/// The memory of the SVG images that ended while a raster image of them was
/// in the image cache of Flutter, if it keeps that memory.
var _rasterMemory = 0;

/// How often the image cache was emptied for it, and when it was last.
var _clears = 0;
Duration? _lastClear;

final _watch = Stopwatch()..start();
Duration Function() _now = () => _watch.elapsed;

/// Replaces whether raster images keep what they were made of, and the
/// clock, in tests. Forgets the raster images of before.
@visibleForTesting
void debugRasters({required bool keepSvgs, Duration Function()? now}) {
  _rastersKeepSvgs = keepSvgs;
  _now = now ?? () => _watch.elapsed;
  _rasterMemory = 0;
  _lastClear = null;
}

/// The shares that did not end, in the order in which they started.
final _shares = <SvgShare>{};

/// What the SVG images need together that are parsed, or being parsed.
SvgNeeds get svgNeeds => _sum(_shares);

SvgNeeds _sum(Iterable<SvgShare> shares) {
  var memory = 0;
  var work = 0;
  for (final share in shares) {
    memory += share._needs.memory;
    work += share._needs.work;
  }
  return (memory: memory, work: work);
}

/// Whether the SVG images need so much that those that are not shown leave
/// the memory.
bool get areSvgNeedsHigh {
  final (:memory, :work) = svgNeeds;
  return memory > _much.memory || work > _much.work;
}

/// What one SVG needs of what all of them may need together. Must [start]
/// before it is parsed, and [end] when it fails or is disposed.
class SvgShare {
  /// What the result of a file of [bytes] bytes needs at least.
  SvgShare(int bytes, {this.isTrusted = false})
    : _needs = (memory: bytes * 2, work: 0);

  /// Counts from now on. One that waits does not yet: those that are parsed
  /// before it must have their place.
  void start() => _shares.add(this);

  /// Whether what a frame takes is not limited. It does not count for the
  /// others either.
  final bool isTrusted;

  SvgNeeds _needs;

  /// The widgets that show it.
  var shown = 0;

  /// Whether [take] found it a place. It is being loaded then, until it is
  /// kept or ends.
  var _isTaken = false;

  /// Whether [keep] found it a place.
  bool get isKept => _isKept;
  var _isKept = false;

  /// Whether nobody kept or ended it soon after the parsing.
  var isLate = false;

  /// Whether nobody uses it. It ends with its memory then, once the garbage
  /// collector finds it.
  bool get _isUnused => isLate && !_isKept && shown == 0;

  /// Completes once it is kept or ended.
  Future<void> get settled => _settled.future;
  final _settled = Completer<void>();

  /// The value of [_clears] when a raster image was made of it, or null.
  int? _drawn;

  /// Whether it is one of those that can need too much.
  bool get isLarge =>
      _needs.memory > _little.memory || _needs.work > _little.work;

  /// About what it needs, as counted before the parsing.
  void expect(SvgNeeds needs) =>
      _needs = isTrusted ? (memory: needs.memory, work: 0) : needs;

  /// What it [needs], before its images are decoded. Throws an
  /// [SvgFormatException] when that is too much with those that do not leave
  /// the memory for it, also with another one that is loaded at the same time.
  void take(SvgNeeds needs) {
    expect(needs);
    _check(
      _shares.where(
        (share) =>
            share.shown > 0 ||
            share._isUnused ||
            share._isTaken && !share._isKept,
      ),
    );
    _isTaken = true;
    if (!_rastersKeepSvgs || _rasterMemory == 0) return;
    final memory = _with(_shares).memory + _rasterMemory;
    if (memory <= _most.memory) return;
    final now = _now();
    if (_lastClear case final last? when now - last < _clearInterval) {
      if (_isTooMuch(memory, _most.memory)) throw _tooMuch;
      return;
    }
    _emptyImageCache();
    _lastClear = now;
    _clears++;
    _rasterMemory = 0;
  }

  /// Keeps it until it ends, once `net_image` has disposed those that are not
  /// shown. Throws an [SvgFormatException] when it is still too much with the
  /// others.
  void keep() {
    if (_isKept) return;
    // Those that started before it have their place already.
    final others = <SvgShare>[];
    var isBefore = true;
    for (final share in _shares) {
      if (identical(share, this)) {
        isBefore = false;
      } else if (share._isKept || isBefore) {
        others.add(share);
      }
    }
    _check(others);
    _isKept = true;
    _settle();
  }

  /// What it needs with [others]. Small ones are shown also while large ones
  /// that nobody uses wait for the garbage collector.
  SvgNeeds _with(Iterable<SvgShare> others) => _sum({
    for (final share in others)
      if (isLarge || !share._isUnused) share,
    this,
  });

  void _check(Iterable<SvgShare> others) {
    final (:memory, :work) = _with(others);
    if (_isTooMuch(memory, _most.memory)) throw _tooMuch;
    if (!isTrusted && _isTooMuch(work, _most.work)) throw _tooSlow;
  }

  /// Whether [all] is too much for this one, with [most] for the large ones.
  bool _isTooMuch(int all, int most) => all > (isLarge ? most : 2 * most);

  /// Tells that a raster image is made of it.
  void draw() => _drawn = _clears;

  /// Gives back what it needs. Nothing happens the second time.
  void end() {
    if (!_shares.remove(this)) return;
    if (_drawn == _clears) _rasterMemory += _needs.memory;
    _settle();
  }

  void _settle() {
    if (!_settled.isCompleted) _settled.complete();
  }
}

/// Removes the images from the image cache of Flutter, except those that are
/// shown, or being loaded: `ImageCache.clear` ends these.
void _emptyImageCache() {
  final cache = PaintingBinding.instance.imageCache;
  final most = cache.maximumSizeBytes;
  if (most == 0) return;
  cache
    ..maximumSizeBytes = 1
    ..maximumSizeBytes = most;
}

const _tooMuch = SvgFormatException(
  'The SVG images are too large together: they may have patterns and images '
  'of ${maxPixels * 4 ~/ (1024 * 1024)} x 1024 x 1024 pixels in '
  'all$onTheWeb. Show fewer of them at the same time, or convert them to PNG '
  'or WebP',
);

const _tooSlow = SvgFormatException(
  'The SVG takes too long to draw together with the others that are shown. '
  'Show fewer of them at the same time. $convertOrTrustIt',
);
