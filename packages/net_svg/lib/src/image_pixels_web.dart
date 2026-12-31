import 'dart:async';
import 'dart:js_interop';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:web/web.dart';

import 'image_header.dart';

/// The number of pixels of the image file [bytes], without decoding them:
/// the browser does that when it draws the image. `ImageDescriptor` has no
/// size on the web.
///
/// The size that the browser gives is the one in which a page shows the
/// image, and the metadata in the file can change it. The one in the header is
/// that of the pixels.
Future<int> imagePixels(Uint8List bytes) async {
  final url = URL.createObjectURL(Blob(<BlobPart>[bytes.toJS].toJS));
  final loaded = Completer<void>();
  final image = HTMLImageElement()
    ..onload = ((Event _) => loaded.complete()).toJS
    ..onerror = ((JSAny? _) {
      loaded.completeError(
        'the browser cannot load it. It is damaged, or the page does not allow '
        'it: see "On the web" in the README of net_svg',
      );
    }).toJS
    ..src = url;
  try {
    await loaded.future;
    return math.max(
      image.naturalWidth * image.naturalHeight,
      pixelsInHeader(bytes),
    );
  } finally {
    URL.revokeObjectURL(url);
  }
}
