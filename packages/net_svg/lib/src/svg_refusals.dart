import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:vector_graphics_compiler/vector_graphics_compiler.dart'
    show SvgTheme;

/// How many SVG files are remembered. The oldest is forgotten first.
const _maxRefusals = 100;

/// How much of a file is hashed before the app can draw a frame.
const _chunk = 128 * 1024;

typedef _Key = (SvgTheme theme, bool isTrusted, int length, Digest digest);

/// The SVG files that failed a short while ago, by the hash of their
/// content: they fail again without being parsed.
class SvgRefusals {
  /// [now] replaces the clock, in tests.
  SvgRefusals([Duration Function()? now]) : _now = now ?? _elapsed;

  static final _watch = Stopwatch()..start();
  static Duration _elapsed() => _watch.elapsed;

  final Duration Function() _now;
  final _refusals = <_Key, ({String message, Duration end})>{};

  /// Remembers for [time] that [bytes] failed with [message].
  Future<void> add(
    Uint8List bytes,
    SvgTheme theme,
    String message,
    Duration time, {
    bool isTrusted = false,
  }) async {
    final key = (theme, isTrusted, bytes.length, await _digestOf(bytes));
    // Behind the others.
    _refusals.remove(key);
    if (_refusals.length >= _maxRefusals) {
      _refusals.remove(_refusals.keys.first);
    }
    _refusals[key] = (message: message, end: _now() + time);
  }

  /// The message that [bytes] failed with, or null.
  Future<String?> messageFor(
    Uint8List bytes,
    SvgTheme theme, {
    bool isTrusted = false,
  }) async {
    final now = _now();
    _refusals.removeWhere((_, refusal) => refusal.end <= now);
    // Only a file that can be one of them is hashed.
    final maybe = _refusals.keys.any(
      (key) => key.$1 == theme && key.$2 == isTrusted && key.$3 == bytes.length,
    );
    if (!maybe) return null;
    final digest = await _digestOf(bytes);
    return _refusals[(theme, isTrusted, bytes.length, digest)]?.message;
  }
}

Future<Digest> _digestOf(Uint8List bytes) async {
  late final Digest digest;
  final sink = sha256.startChunkedConversion(
    ChunkedConversionSink.withCallback((digests) => digest = digests.single),
  );
  for (var start = 0; start < bytes.length; start += _chunk) {
    if (start > 0) await Future<void>.delayed(Duration.zero);
    final end = math.min(start + _chunk, bytes.length);
    sink.add(Uint8List.sublistView(bytes, start, end));
  }
  sink.close();
  return digest;
}
