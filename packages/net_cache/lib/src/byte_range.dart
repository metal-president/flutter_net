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

  static final _pattern = RegExp(
    r'^\s*bytes\s*=\s*(\d*)\s*-\s*(\d*)\s*$',
    caseSensitive: false,
  );

  /// Larger than any stored body. Positions with more digits than a body
  /// size can have mean this.
  static const _huge = 9007199254740991;

  static int _number(String digits) =>
      digits.length > 15 ? _huge : int.parse(digits);

  /// The range of [header], or null for anything but one valid byte range
  /// (several ranges, another unit, or invalid syntax).
  static ByteRange? parse(String header) {
    final match = _pattern.firstMatch(header);
    if (match == null) return null;
    final firstText = match[1]!;
    final lastText = match[2]!;
    if (firstText.isEmpty) {
      if (lastText.isEmpty) return null;
      return ByteRange._(null, null, _number(lastText));
    }
    final first = _number(firstText);
    if (lastText.isEmpty) return ByteRange._(first, null, null);
    final last = _number(lastText);
    if (last < first) return null;
    return ByteRange._(first, last, null);
  }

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
