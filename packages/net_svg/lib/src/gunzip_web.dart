import 'dart:js_interop';
import 'dart:typed_data';

import 'gzip_size.dart';
import 'svg_exception.dart';

/// Decompresses the gzip [bytes] with the browser's `DecompressionStream`, to
/// the [size] that they state (their [statedSize]). Fails with an
/// [SvgFormatException] once the result grows past it, or when it is not
/// reached.
Future<Uint8List> gunzip(Uint8List bytes, int size) async {
  final _Reader reader;
  try {
    reader = _Blob(<JSAny>[bytes.toJS].toJS)
        .stream()
        .pipeThrough(_DecompressionStream('gzip'))
        .getReader();
  } on Object catch (error) {
    throw SvgFormatException('The browser cannot decompress the SVG: $error');
  }
  final builder = BytesBuilder(copy: false);
  for (;;) {
    final _ReadResult result;
    try {
      result = await reader.read().toDart;
    } on Object catch (error) {
      throw SvgFormatException('The compressed SVG is damaged: $error');
    }
    if (result.done) break;
    final chunk = result.value?.toDart;
    if (chunk == null) continue;
    if (builder.length + chunk.length > size) {
      reader.cancel().toDart.ignore();
      throw wrongSize;
    }
    builder.add(chunk);
  }
  if (builder.length != size) throw wrongSize;
  return builder.takeBytes();
}

@JS('Blob')
extension type _Blob._(JSObject _) implements JSObject {
  external factory _Blob(JSArray<JSAny> parts);

  external _ReadableStream stream();
}

@JS('DecompressionStream')
extension type _DecompressionStream._(JSObject _) implements JSObject {
  external factory _DecompressionStream(String format);
}

extension type _ReadableStream._(JSObject _) implements JSObject {
  external _ReadableStream pipeThrough(JSObject transform);

  external _Reader getReader();
}

extension type _Reader._(JSObject _) implements JSObject {
  external JSPromise<_ReadResult> read();

  external JSPromise<JSAny?> cancel();
}

extension type _ReadResult._(JSObject _) implements JSObject {
  external bool get done;

  external JSUint8Array? get value;
}
