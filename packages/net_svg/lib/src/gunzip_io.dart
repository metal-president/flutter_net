import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;

import 'svg_exception.dart';

/// Decompresses the gzip [bytes], failing with an [SvgFormatException]
/// once the result grows past [maxBytes] or when the body is cut off.
/// Large bodies are decompressed in another isolate.
Future<Uint8List> gunzip(Uint8List bytes, int maxBytes) async {
  final size = _declaredSize(bytes);
  if (size == null) {
    throw const SvgFormatException('The compressed SVG is cut off');
  }
  // A small body is decompressed here, as long as it inflates little: the
  // size in the trailer is the sender's word, so the output is limited
  // here and the rest goes to another isolate.
  if (bytes.length <= 64 * 1024 && size <= 1024 * 1024) {
    final budget = min(1024 * 1024, 100 * bytes.length);
    try {
      return _gunzip(bytes, maxBytes, budget: budget);
    } on _OverBudget {
      // Decompressed again in another isolate.
    }
  }
  debugGunzipsInIsolate++;
  return Isolate.run(() => _gunzip(bytes, maxBytes));
}

/// How many bodies [gunzip] decompressed in another isolate.
@visibleForTesting
int debugGunzipsInIsolate = 0;

/// The decompressed size (modulo 2^32) that the trailer of [bytes] states,
/// or null when the body is too short to have one.
int? _declaredSize(Uint8List bytes) {
  // A 10-byte header and an 8-byte trailer at least.
  if (bytes.length < 18) return null;
  final n = bytes.length;
  return bytes[n - 4] |
      (bytes[n - 3] << 8) |
      (bytes[n - 2] << 16) |
      (bytes[n - 1] << 24);
}

Uint8List _gunzip(Uint8List bytes, int maxBytes, {int? budget}) {
  final out = _LimitedSink(maxBytes, budget);
  try {
    // Small input steps, so that the limit stops a body that inflates a
    // lot before it takes much memory.
    final input = gzip.decoder.startChunkedConversion(out);
    for (var i = 0; i < bytes.length; i += 4096) {
      final end = i + 4096 < bytes.length ? i + 4096 : bytes.length;
      input.add(Uint8List.sublistView(bytes, i, end));
    }
    input.close();
  } on SvgFormatException {
    rethrow;
  } on _OverBudget {
    rethrow;
  } on Object catch (error) {
    throw SvgFormatException('The compressed SVG is damaged: $error');
  }
  // The trailer holds the size of the last member: a body that was cut
  // off ends with other bytes.
  if (out.builder.length % 0x100000000 != _declaredSize(bytes)) {
    throw const SvgFormatException('The compressed SVG is cut off');
  }
  return out.builder.takeBytes();
}

/// The output grew past the budget of the decompression on this isolate.
final class _OverBudget implements Exception {
  const _OverBudget();
}

final class _LimitedSink implements Sink<List<int>> {
  _LimitedSink(this.maxBytes, this.budget);

  final int maxBytes;

  /// The most bytes before [_OverBudget], if any.
  final int? budget;
  final builder = BytesBuilder(copy: false);

  @override
  void add(List<int> chunk) {
    final budget = this.budget;
    if (budget != null && builder.length + chunk.length > budget) {
      throw const _OverBudget();
    }
    if (builder.length + chunk.length > maxBytes) {
      throw SvgFormatException(
        'The decompressed SVG has more than maxBytes ($maxBytes) bytes',
      );
    }
    builder.add(chunk);
  }

  @override
  void close() {}
}
