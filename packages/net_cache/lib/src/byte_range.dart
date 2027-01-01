import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'package:meta/meta.dart';

/// The range of a `Content-Range` header of a 206 (RFC 9110 14.4): the
/// first and last positions and the complete length (null for `*`), or
/// null when it is not a valid byte range.
@internal
({int first, int last, int? length})? parseContentRange(String? header) {
  if (header == null) return null;
  final match = RegExp(
    r'^\s*bytes\s+(\d{1,15})-(\d{1,15})/(\d{1,15}|\*)\s*$',
    caseSensitive: false,
  ).firstMatch(header);
  if (match == null) return null;
  final first = int.parse(match[1]!);
  final last = int.parse(match[2]!);
  final length = match[3] == '*' ? null : int.parse(match[3]!);
  if (last < first || (length != null && last >= length)) return null;
  return (first: first, last: last, length: length);
}

/// A single byte range of a `Range` header (RFC 9110 14.1.2).
@internal
final class ByteRange {
  const ByteRange._(this.first, this.last, this.suffix);

  /// Larger than any stored body. Positions with more digits than a body
  /// size can have mean this.
  static const _huge = 9007199254740991;

  /// The range of [header], or null for anything but one valid byte range
  /// (several ranges, another unit, or invalid syntax).
  ///
  /// Reads each character once, also those of a very long value.
  static ByteRange? parse(String header) {
    var at = 0;
    void skipSpaces() {
      while (at < header.length && _isSpace(header.codeUnitAt(at))) {
        at++;
      }
    }

    // Whether [char] comes next, after spaces. Goes on after it.
    bool skip(int char) {
      skipSpaces();
      if (at == header.length || header.codeUnitAt(at) != char) return false;
      at++;
      return true;
    }

    // The number that comes next, after spaces, if any. Goes on after it.
    int? number() {
      skipSpaces();
      final start = at;
      while (at < header.length && _isDigit(header.codeUnitAt(at))) {
        at++;
      }
      if (at == start) return null;
      return at - start > 15 ? _huge : int.parse(header.substring(start, at));
    }

    skipSpaces();
    final unit = at + 5;
    if (unit > header.length ||
        header.substring(at, unit).toLowerCase() != 'bytes') {
      return null;
    }
    at = unit;
    if (!skip(0x3D)) return null;
    final first = number();
    if (!skip(0x2D)) return null;
    final last = number();
    skipSpaces();
    if (at < header.length) return null;
    if (first == null) {
      return last == null ? null : ByteRange._(null, null, last);
    }
    if (last != null && last < first) return null;
    return ByteRange._(first, last, null);
  }

  static bool _isDigit(int char) => char >= 0x30 && char <= 0x39;

  /// Whether [char] is one of those that `\s` stands for in a [RegExp].
  static bool _isSpace(int char) => switch (char) {
    0x20 || >= 0x09 && <= 0x0D || 0xA0 || 0x1680 => true,
    >= 0x2000 && <= 0x200A || 0x2028 || 0x2029 || 0x202F => true,
    0x205F || 0x3000 || 0xFEFF => true,
    _ => false,
  };

  /// The first byte position, or null for a suffix range.
  final int? first;

  /// The last byte position, or null for an open or suffix range.
  final int? last;

  /// The length of a suffix range (`bytes=-n`).
  final int? suffix;

  /// The start (inclusive) and end (exclusive) of the range in a body of
  /// [length] bytes, or null when the range is outside it.
  (int, int)? within(int length) {
    final suffix = this.suffix;
    if (suffix != null) {
      if (suffix == 0 || length == 0) return null;
      return (max(0, length - suffix), length);
    }
    final first = this.first!;
    if (first >= length) return null;
    final last = this.last;
    return (first, last == null || last >= length ? length : last + 1);
  }
}

/// The bytes of [body] from [start] (inclusive) to [end] (exclusive).
///
/// Once [end] is reached the returned stream ends. [body] is then
/// cancelled, or, with [drainRest], read to its end and discarded (so that
/// a download that is being stored completes). Cancelling the returned
/// stream cancels [body].
@internal
Stream<List<int>> sliceBody(
  Stream<List<int>> body,
  int start,
  int end, {
  bool drainRest = false,
}) {
  late final StreamController<List<int>> controller;
  StreamSubscription<List<int>>? subscription;
  var offset = 0;
  var done = false;

  void finish() {
    if (done) return;
    done = true;
    unawaited(controller.close());
    if (!drainRest) {
      unawaited(subscription?.cancel());
    }
  }

  controller = StreamController<List<int>>(
    sync: true,
    onListen: () {
      if (start >= end) finish();
      subscription = body.listen(
        (chunk) {
          final chunkStart = offset;
          offset += chunk.length;
          if (done || offset <= start) return;
          final from = max(start - chunkStart, 0);
          final to = min(end - chunkStart, chunk.length);
          if (from == 0 && to == chunk.length) {
            controller.add(chunk);
          } else if (chunk is Uint8List) {
            controller.add(Uint8List.sublistView(chunk, from, to));
          } else {
            controller.add(chunk.sublist(from, to));
          }
          if (offset >= end) finish();
        },
        onError: (Object error, StackTrace stack) {
          if (!done) controller.addError(error, stack);
        },
        onDone: finish,
      );
      if (done && !drainRest) unawaited(subscription!.cancel());
    },
    onPause: () {
      if (!done) subscription?.pause();
    },
    onResume: () => subscription?.resume(),
    onCancel: () {
      final cancelled = !done;
      done = true;
      if (cancelled || !drainRest) return subscription?.cancel();
      return null;
    },
  );
  return controller.stream;
}
