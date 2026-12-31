import 'dart:typed_data';
import 'dart:ui';

/// The number of pixels of the image file [bytes], without decoding them.
Future<int> imagePixels(Uint8List bytes) async {
  final buffer = await ImmutableBuffer.fromUint8List(bytes);
  try {
    final image = await ImageDescriptor.encoded(buffer);
    final pixels = image.width * image.height;
    image.dispose();
    return pixels;
  } finally {
    buffer.dispose();
  }
}
