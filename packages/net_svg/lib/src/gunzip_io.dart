import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;

import 'gzip_size.dart';
import 'svg_exception.dart';

/// Decompresses the gzip [bytes] to the [size] that they state (their
/// [statedSize]). Fails with an [SvgFormatException] once the result grows past
/// it, or when it is not reached. Large bodies are decompressed in another
/// isolate.
Future<Uint8List> gunzip(Uint8List bytes, int size) async {
  if (bytes.length <= 64 * 1024 && size <= 1024 * 1024) {
    return _gunzip(bytes, size);
  }
  debugGunzipsInIsolate++;
  return Isolate.run(() => _gunzip(bytes, size));
}

/// How many bodies [gunzip] decompressed in another isolate.
@visibleForTesting
int debugGunzipsInIsolate = 0;

Uint8List _gunzip(Uint8List bytes, int size) {
  final out = _LimitedSink(size);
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
  } on Object catch (error) {
    throw SvgFormatException('The compressed SVG is damaged: $error');
  }
  if (out.builder.length != size) throw wrongSize;
  return out.builder.takeBytes();
}

final class _LimitedSink implements Sink<List<int>> {
  _LimitedSink(this.size);

  final int size;
  final builder = BytesBuilder(copy: false);

  @override
  void add(List<int> chunk) {
    if (builder.length + chunk.length > size) throw wrongSize;
    builder.add(chunk);
  }

  @override
  void close() {}
}
