import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import 'blur_hash_codec.dart';

/// BlurHash: a short string that describes a blurred version of an image,
/// to show while the image loads (`NetImage(url, blurHash: ...)`), and
/// [encode] to make one from an image, for example when it is uploaded.
///
/// The algorithm is the published BlurHash algorithm: any BlurHash string
/// decodes here, and the strings made here decode with any BlurHash
/// decoder.
abstract final class BlurHash {
  /// The size of the side of the decoded image (32 pixels).
  static const decodedSize = 32;

  /// The largest width or height that [decode] takes (128 pixels).
  static const maxDecodedSize = 128;

  /// How many decoded images are kept in memory (200).
  static const maxCached = 200;

  static final _cache = <(String, double, int, int), BlurHashPixels>{};

  /// Whether [hash] is a valid BlurHash string.
  static bool isValid(String hash) => blurHashComponents(hash) != null;

  /// Decodes [hash] into [width] × [height] pixels (1 to [maxDecodedSize]
  /// each), with [punch] raising (above 1) or lowering the contrast.
  /// Returns null when [hash] is not a valid BlurHash. The result is kept in memory (the most recent
  /// [maxCached]).
  static BlurHashPixels? decode(
    String hash, {
    int width = decodedSize,
    int height = decodedSize,
    double punch = 1,
  }) {
    if (width < 1 ||
        width > maxDecodedSize ||
        height < 1 ||
        height > maxDecodedSize) {
      throw ArgumentError(
        'width and height must be 1 to $maxDecodedSize: $width × $height',
      );
    }
    if (!punch.isFinite || punch < 0) {
      throw ArgumentError.value(punch, 'punch', 'must be 0 or more');
    }
    final key = (hash, punch, width, height);
    final kept = _cache.remove(key);
    if (kept != null) return _cache[key] = kept;
    final argb = decodeBlurHash(hash, width, height, punch);
    if (argb == null) return null;
    final pixels = BlurHashPixels._(width, height, argb);
    _cache[key] = pixels;
    while (_cache.length > maxCached) {
      _cache.remove(_cache.keys.first);
    }
    return pixels;
  }

  /// The decoded size for an image of [aspectRatio] (width / height): the
  /// longer side is [decodedSize] pixels.
  static ({int width, int height}) sizeFor(double? aspectRatio) {
    if (aspectRatio == null || !aspectRatio.isFinite || aspectRatio <= 0) {
      return (width: decodedSize, height: decodedSize);
    }
    if (aspectRatio >= 1) {
      return (
        width: decodedSize,
        height: math.max(1, (decodedSize / aspectRatio).round()),
      );
    }
    return (
      width: math.max(1, (decodedSize * aspectRatio).round()),
      height: decodedSize,
    );
  }

  /// Removes the decoded images kept in memory.
  @visibleForTesting
  static void clearCache() => _cache.clear();

  /// Makes a BlurHash of [image] with [componentsX] × [componentsY]
  /// components (1 to 9 each; more keeps more detail and makes a longer
  /// string). The image is scaled down to at most 64 pixels a side first,
  /// and the computation runs in another isolate (on the web, in this
  /// one).
  static Future<String> encode(
    ui.Image image, {
    int componentsX = 4,
    int componentsY = 3,
  }) async {
    if (componentsX < 1 ||
        componentsX > 9 ||
        componentsY < 1 ||
        componentsY > 9) {
      throw ArgumentError('componentsX and componentsY must be 1 to 9');
    }
    const maxSide = 64;
    final scale = math.min(1.0, maxSide / math.max(image.width, image.height));
    final width = math.max(1, (image.width * scale).round());
    final height = math.max(1, (image.height * scale).round());
    final ui.Image small;
    if (width == image.width && height == image.height) {
      small = image;
    } else {
      final recorder = ui.PictureRecorder();
      Canvas(recorder).drawImageRect(
        image,
        Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
        Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
        Paint()..filterQuality = FilterQuality.medium,
      );
      final picture = recorder.endRecording();
      try {
        small = await picture.toImage(width, height);
      } finally {
        picture.dispose();
      }
    }
    final ByteData? data;
    try {
      data = await small.toByteData(format: ui.ImageByteFormat.rawStraightRgba);
    } finally {
      if (!identical(small, image)) small.dispose();
    }
    if (data == null) throw StateError('Could not read the pixels');
    final request = BlurHashEncodeRequest(
      data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
      width,
      height,
      componentsX,
      componentsY,
    );
    if (kIsWeb) return encodeBlurHash(request);
    return compute(encodeBlurHash, request, debugLabel: 'BlurHash.encode');
  }

  /// Makes a BlurHash of RGBA [pixels] of [width] × [height], for tests and
  /// for pixels that are already at hand. See [encode].
  @visibleForTesting
  static String encodeRgba(
    Uint8List pixels,
    int width,
    int height, {
    int componentsX = 4,
    int componentsY = 3,
  }) => encodeBlurHash(
    BlurHashEncodeRequest(pixels, width, height, componentsX, componentsY),
  );
}

/// The pixels decoded from a BlurHash.
@immutable
final class BlurHashPixels {
  BlurHashPixels._(this.width, this.height, this.argb);

  /// The width in pixels.
  final int width;

  /// The height in pixels.
  final int height;

  /// The colors, row by row, as 0xAARRGGBB.
  final Int32List argb;

  /// The color at ([x], [y]).
  Color colorAt(int x, int y) => Color(argb[y * width + x]);

  late final ui.Vertices _vertices = _mesh();

  /// A mesh with one vertex at the center of each pixel and a border of
  /// vertices on the edges, so that the colors blend smoothly between
  /// pixels when drawn larger and the outer half pixel keeps the edge
  /// colors.
  ui.Vertices _mesh() {
    final columns = width + 2;
    final rows = height + 2;
    double at(int i, int size) =>
        i == 0 ? 0 : (i == size + 1 ? size.toDouble() : i - 0.5);
    final positions = Float32List(columns * rows * 2);
    final colors = Int32List(columns * rows);
    for (var y = 0; y < rows; y++) {
      final source = (y - 1).clamp(0, height - 1) * width;
      for (var x = 0; x < columns; x++) {
        final v = y * columns + x;
        positions[v * 2] = at(x, width);
        positions[v * 2 + 1] = at(y, height);
        colors[v] = argb[source + (x - 1).clamp(0, width - 1)];
      }
    }
    final indices = Uint16List((columns - 1) * (rows - 1) * 6);
    var k = 0;
    for (var y = 0; y < rows - 1; y++) {
      for (var x = 0; x < columns - 1; x++) {
        final a = y * columns + x;
        final b = a + 1;
        final c = a + columns;
        final d = c + 1;
        indices
          ..[k++] = a
          ..[k++] = b
          ..[k++] = c
          ..[k++] = b
          ..[k++] = d
          ..[k++] = c;
      }
    }
    return ui.Vertices.raw(
      ui.VertexMode.triangles,
      positions,
      colors: colors,
      indices: indices,
    );
  }

  /// Paints the pixels stretched into [rect], with the colors blending
  /// smoothly between pixel centers.
  void paint(Canvas canvas, Rect rect) {
    if (rect.isEmpty || rect.hasNaN || !rect.isFinite) return;
    canvas
      ..save()
      ..clipRect(rect)
      ..translate(rect.left, rect.top)
      ..scale(rect.width / width, rect.height / height)
      // With no shader in the paint, BlendMode.dst keeps the vertex colors.
      ..drawVertices(_vertices, BlendMode.dst, Paint())
      ..restore();
  }
}

/// Draws [pixels] stretched like an image with [fit] and [alignment],
/// filling the space it is given (none when unbounded).
@internal
final class BlurHashView extends StatelessWidget {
  /// Draws [pixels].
  const BlurHashView({
    super.key,
    required this.pixels,
    required this.fit,
    required this.alignment,
    this.matchTextDirection = false,
  });

  /// The decoded pixels.
  final BlurHashPixels pixels;

  /// How the pixels are inscribed into the box. `BoxFit.none` and
  /// `BoxFit.scaleDown` are drawn as `BoxFit.contain`, since the size of
  /// the image is not known yet.
  final BoxFit fit;

  /// Where the pixels are placed in the box.
  final AlignmentGeometry alignment;

  /// Whether the pixels are mirrored in right-to-left text, as the image
  /// is with `Image.matchTextDirection`.
  final bool matchTextDirection;

  @override
  Widget build(BuildContext context) {
    final direction = Directionality.maybeOf(context);
    // Fills the bounded space, and takes none on an unbounded side.
    return LimitedBox(
      maxWidth: 0,
      maxHeight: 0,
      child: SizedBox.expand(
        child: CustomPaint(
          painter: _BlurHashPainter(
            pixels,
            fit,
            alignment.resolve(direction),
            flip: matchTextDirection && direction == TextDirection.rtl,
          ),
        ),
      ),
    );
  }
}

final class _BlurHashPainter extends CustomPainter {
  _BlurHashPainter(this.pixels, this.fit, this.alignment, {required this.flip});

  final BlurHashPixels pixels;
  final BoxFit fit;
  final Alignment alignment;
  final bool flip;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final source = Size(pixels.width.toDouble(), pixels.height.toDouble());
    final effective = switch (fit) {
      BoxFit.none || BoxFit.scaleDown => BoxFit.contain,
      _ => fit,
    };
    final fitted = applyBoxFit(effective, source, size);
    if (fitted.source.isEmpty || fitted.destination.isEmpty) return;
    final box = Offset.zero & size;
    final destination = alignment.inscribe(fitted.destination, box);
    // For cover, the part of the pixels outside the box is clipped.
    final scaleX = destination.width / fitted.source.width;
    final scaleY = destination.height / fitted.source.height;
    final full = Rect.fromLTWH(
      destination.left -
          (source.width - fitted.source.width) * scaleX * (alignment.x + 1) / 2,
      destination.top -
          (source.height - fitted.source.height) *
              scaleY *
              (alignment.y + 1) /
              2,
      source.width * scaleX,
      source.height * scaleY,
    );
    canvas
      ..save()
      ..clipRect(box);
    if (flip) {
      // Mirrors around the center of the box, as Image does.
      canvas
        ..translate(box.center.dx * 2, 0)
        ..scale(-1, 1);
    }
    pixels.paint(canvas, full);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_BlurHashPainter old) =>
      !identical(old.pixels, pixels) ||
      old.fit != fit ||
      old.alignment != alignment ||
      old.flip != flip;
}
