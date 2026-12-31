import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_svg/flutter_svg.dart' show BytesLoader, vg;
import 'package:net_image/net_image.dart';
import 'package:vector_graphics_codec/vector_graphics_codec.dart'
    show ImageFormatTypes;
import 'package:vector_graphics_compiler/vector_graphics_compiler.dart'
    as compiler;

import 'gunzip.dart';
import 'gzip_size.dart';
import 'svg_cost.dart';
import 'svg_exception.dart';
import 'svg_needs.dart';
import 'svg_parsing.dart';
import 'svg_queue.dart';

/// The SVG format with the default settings. Register it before `runApp`:
///
/// ```dart
/// NetImage.configure(formats: [svgFormat]);
/// ```
const svgFormat = SvgFormat();

/// SVG images for `NetImage` and `NetImageProvider`, drawn with
/// `flutter_svg`. Register it with `NetImage.configure(formats: [...])`.
///
/// A response is SVG when its `Content-Type` is `image/svg+xml` or its body
/// starts with an `<svg>` element (after an XML declaration, comments and a
/// DOCTYPE), whatever its URL. SVG images are parsed in another isolate in
/// profile and release builds, and in a web worker on the web, kept parsed
/// in memory so that they show in the first frame when displayed again, and
/// drawn as vectors by `NetImage`. `NetImageProvider` rasterizes them.
///
/// External references in an SVG (such as `<image href="https://...">`)
/// are not loaded.
///
/// Compressed SVG files (svgz: a gzip body without `Content-Encoding`) are
/// shown when the `Content-Type` is `image/svg+xml` or the path of the URL
/// ends in `.svgz`. They are decompressed with `dart:io` (in another
/// isolate for large files) or, on the web, with the browser's
/// `DecompressionStream`, and fail to decode once the decompressed body
/// grows past [maxBytes].
///
/// "Limits and errors" in the README lists what else makes an SVG fail to
/// decode.
@immutable
class SvgFormat extends NetImageFormat {
  /// Creates the SVG format.
  ///
  /// - [maxBytes]: larger bodies (decompressed, for svgz) are not parsed and
  ///   fail to decode (10 MB).
  /// - [maxCachedImages]: how many parsed SVG images are kept in memory
  ///   (100).
  /// - [options]: the settings of every SVG image. An image's own
  ///   `formatOptions` override the values they set.
  const SvgFormat({
    this.maxBytes = defaultMaxBytes,
    this._maxCachedImages = 100,
    this.options = const SvgOptions(),
  });

  /// The default [maxBytes] (10 MB).
  static const defaultMaxBytes = 10 * 1024 * 1024;

  /// The largest body that is parsed, in bytes.
  final int maxBytes;

  final int _maxCachedImages;

  /// How many parsed SVG images are kept in memory: only the newest one while
  /// they need much memory, or much time to draw.
  @override
  int get maxCachedImages => SvgParsing.isTaken && areSvgNeedsHigh
      ? math.min(_maxCachedImages, 1)
      : _maxCachedImages;

  /// The settings of every SVG image.
  final SvgOptions options;

  @override
  String get name => 'svg';

  @override
  bool canDecode(String? contentType, Uint8List head, {Uri? url}) {
    if (_isGzip(head)) {
      final type = contentType?.split(';').first.trim().toLowerCase();
      return type == 'image/svg+xml' ||
          (url?.path.toLowerCase().endsWith('.svgz') ?? false);
    }
    return NetImageFormat.looksLikeSvg(contentType, head);
  }

  @override
  Future<ParsedNetImage> parse(
    Uint8List bytes, {
    List<NetImageFormatOptions> options = const [],
  }) => SvgParsing(_parse(bytes, options));

  Future<ParsedNetImage> _parse(
    Uint8List bytes,
    List<NetImageFormatOptions> options,
  ) async {
    // One that has another size than it states fails in [_read].
    final size = _isGzip(bytes) ? statedSize(bytes) : bytes.length;
    if (size == null) throw wrongSize;
    if (size > maxBytes) {
      throw SvgFormatException(
        _isGzip(bytes)
            ? 'The compressed SVG states a size of $size bytes, more than '
                  'maxBytes ($maxBytes), or it is cut off'
            : 'The SVG has $size bytes, more than maxBytes ($maxBytes)',
      );
    }
    var settings = this.options;
    for (final own in options.whereType<SvgOptions>()) {
      settings = own._over(settings);
    }
    final fontSize = settings.fontSize ?? 14;
    final theme = compiler.SvgTheme(
      currentColor: compiler.Color(
        (settings.currentColor ?? const Color(0xFF000000)).toARGB32(),
      ),
      fontSize: fontSize,
      xHeight: fontSize / 2,
    );
    final share = SvgShare(size, isTrusted: settings.trusted ?? false);
    try {
      return await parseSvgAway(bytes, theme, share, size: size, read: _read, (
        output,
      ) async {
        final loader = _CompiledSvg(ByteData.sublistView(output.bytes));
        try {
          final isCutOff = settings.clipToViewBox ?? true;
          final info = await vg.loadPicture(
            loader,
            null,
            // At the size that the SVG states, which can be infinite.
            clipViewbox: isCutOff && output.size.isAsStated,
          );
          return _ParsedSvg(info.picture, output.size, share, isCutOff);
        } finally {
          loader.evictImages(output.images.length);
        }
      });
    } on Object {
      share.end();
      rethrow;
    }
  }

  /// The SVG in a body. One that waits is not decompressed before its turn.
  static Future<Uint8List> _read(Uint8List bytes) async {
    if (!_isGzip(bytes)) return _withDefaultSize(bytes);
    final svg = await gunzip(bytes, statedSize(bytes)!);
    final head = svg.length <= NetImageFormat.headBytes
        ? svg
        : Uint8List.sublistView(svg, 0, NetImageFormat.headBytes);
    if (!NetImageFormat.looksLikeSvg(null, head)) {
      throw const SvgFormatException('The decompressed body is not SVG');
    }
    return _withDefaultSize(svg);
  }

  static bool _isGzip(Uint8List bytes) =>
      bytes.length >= 2 && bytes[0] == 0x1f && bytes[1] == 0x8b;

  @override
  bool operator ==(Object other) =>
      other is SvgFormat &&
      other.maxBytes == maxBytes &&
      other._maxCachedImages == _maxCachedImages &&
      other.options == options;

  @override
  int get hashCode => Object.hash(maxBytes, _maxCachedImages, options);
}

/// Settings of SVG images: of every image with `SvgFormat(options: ...)`,
/// or of one image with `NetImage(url, formatOptions: [SvgOptions(...)])`
/// (also `NetImageProvider`). The values an image sets override those of
/// the format; null keeps them.
///
/// ```dart
/// NetImage(
///   'https://example.com/icon.svg',
///   formatOptions: const [SvgOptions(currentColor: Color(0xFF2962FF))],
/// )
/// ```
///
/// Images with other settings are parsed and kept in memory separately.
@immutable
class SvgOptions extends NetImageFormatOptions {
  /// Creates SVG settings.
  ///
  /// - [currentColor]: the color of `currentColor` in the SVG, for example
  ///   to draw an icon in the color of the text around it (black).
  /// - [fontSize]: the font size for `em` units, in logical pixels (14),
  ///   except in the position of a text, where it is that of the text. Text
  ///   without a size has 16.
  /// - [clipToViewBox]: whether drawing outside the `viewBox` is cut off
  ///   (true). Set it to false only for SVG images that you trust.
  /// - [trusted]: whether the app's author chose the SVG and trusts it, which
  ///   turns the drawing limits off (false). Read [SvgOptions.trusted] before
  ///   you set it.
  ///
  /// With more than one in `formatOptions`, the last value that is not null
  /// counts.
  const SvgOptions({
    this.currentColor,
    this.fontSize,
    this.clipToViewBox,
    this.trusted,
  });

  /// The color of `currentColor`.
  final Color? currentColor;

  /// The font size for `em` units, except in the position of a text.
  final double? fontSize;

  /// Whether drawing outside the `viewBox` is cut off. Set it to false only for
  /// SVG images that you trust.
  final bool? clipToViewBox;

  /// Whether the app's author chose this SVG and trusts it. Turns the drawing
  /// limits off. Never set it for files that users upload, even from your own
  /// server.
  ///
  /// A trusted SVG is drawn also when it is past a limit for layers, or takes
  /// long to draw. A file of somebody else can then use all of the memory of
  /// the device, or keep the app from responding.
  ///
  /// These stay for a trusted SVG too: the limits for parsing, the checks of
  /// patterns, embedded images, gradients and very wide lines that not every
  /// device can draw, the limit for the memory of all SVG images, and that it
  /// is cut off at its edges (see [clipToViewBox]). "Limits and errors" in the
  /// README has the details.
  ///
  /// It applies to the `thumbnailUrl` of the image too: never give such an image
  /// a `thumbnailUrl` that a user can choose.
  ///
  /// Null takes the value of [SvgFormat.options], which is for the whole app.
  /// Do not set it to true there.
  final bool? trusted;

  /// These settings, with the values they leave null taken from [base].
  SvgOptions _over(SvgOptions base) => SvgOptions(
    currentColor: currentColor ?? base.currentColor,
    fontSize: fontSize ?? base.fontSize,
    clipToViewBox: clipToViewBox ?? base.clipToViewBox,
    trusted: trusted ?? base.trusted,
  );

  @override
  bool operator ==(Object other) =>
      other is SvgOptions &&
      other.currentColor == currentColor &&
      other.fontSize == fontSize &&
      other.clipToViewBox == clipToViewBox &&
      other.trusted == trusted;

  @override
  int get hashCode =>
      Object.hash(currentColor, fontSize, clipToViewBox, trusted);

  @override
  String toString() =>
      'SvgOptions(currentColor: $currentColor, fontSize: $fontSize, '
      'clipToViewBox: $clipToViewBox, trusted: $trusted)';
}

/// An SVG in the format of `vector_graphics`.
class _CompiledSvg extends BytesLoader {
  const _CompiledSvg(this._bytes);

  final ByteData _bytes;

  @override
  Future<ByteData> loadBytes(BuildContext? context) =>
      SynchronousFuture(_bytes);

  /// Removes the [count] images in the SVG from the image cache of Flutter:
  /// `vector_graphics` decodes them there, with a key that nothing else has.
  /// The picture keeps what it needs of them.
  void evictImages(int count) {
    // An app without a binding can parse the others.
    if (count == 0) return;
    final cache = PaintingBinding.instance.imageCache;
    for (var id = 0; id < count; id++) {
      for (var format = 0; format < ImageFormatTypes.values.length; format++) {
        cache.evict(Object.hash(hashCode, id, format));
      }
    }
  }
}

final _quoted = RegExp(
  r'"[^"]*"|'
  "'[^']*'",
);
final _sizeAttribute = RegExp(r'\s(width|height|viewBox)\s*=');

/// The bytes searched for the root element.
const _rootSearchBytes = 64 * 1024;

/// [bytes] with `width="300" height="150"` added to the root element when
/// it has no `width`, `height` or `viewBox`, the size browsers use. Only
/// the head of the body is read: every character of the markup before the
/// root element's attributes is ASCII, so Latin-1 offsets are byte offsets.
Uint8List _withDefaultSize(Uint8List bytes) {
  final head = latin1.decode(
    bytes.length > _rootSearchBytes
        ? Uint8List.sublistView(bytes, 0, _rootSearchBytes)
        : bytes,
  );
  final name = _rootName(head);
  if (name == null) return bytes;
  // The end of the start tag, past '>' in quoted attribute values.
  var end = name.end;
  String? quote;
  while (end < head.length) {
    final c = head[end];
    if (quote != null) {
      if (c == quote) quote = null;
    } else if (c == '"' || c == "'") {
      quote = c;
    } else if (c == '>') {
      break;
    }
    end++;
  }
  // A start tag longer than the head: leave it as it is.
  if (end >= head.length) return bytes;
  final tag = head.substring(name.end, end).replaceAll(_quoted, '""');
  if (_sizeAttribute.hasMatch(tag)) return bytes;
  const size = ' width="300" height="150"';
  return Uint8List(bytes.length + size.length)
    ..setRange(0, name.end, bytes)
    ..setRange(name.end, name.end + size.length, size.codeUnits)
    ..setRange(
      name.end + size.length,
      bytes.length + size.length,
      bytes,
      name.end,
    );
}

/// The end of the name of the root `svg` element (with or without a
/// namespace prefix) in [text], after a byte order mark, white space,
/// processing instructions, comments and a DOCTYPE, or null.
({int end})? _rootName(String text) {
  // The UTF-8 byte order mark, as Latin-1.
  var i = text.startsWith('\u00ef\u00bb\u00bf') ? 3 : 0;
  while (i < text.length) {
    final c = text.codeUnitAt(i);
    if (c == 0x20 || c == 0x09 || c == 0x0a || c == 0x0d) {
      i++;
    } else if (text.startsWith('<?', i)) {
      final end = text.indexOf('?>', i + 2);
      if (end < 0) return null;
      i = end + 2;
    } else if (text.startsWith('<!--', i)) {
      final end = text.indexOf('-->', i + 4);
      if (end < 0) return null;
      i = end + 3;
    } else if (text.startsWith('<!DOCTYPE', i) ||
        text.startsWith('<!doctype', i)) {
      var depth = 0;
      var k = i + 9;
      while (k < text.length) {
        final d = text[k];
        if (d == '[') depth++;
        if (d == ']') depth--;
        if (d == '>' && depth <= 0) break;
        k++;
      }
      if (k >= text.length) return null;
      i = k + 1;
    } else if (c == 0x3c) {
      var end = i + 1;
      while (end < text.length && !_endsName(text.codeUnitAt(end))) {
        end++;
      }
      if (end >= text.length) return null;
      final name = text.substring(i + 1, end);
      return name == 'svg' || name.endsWith(':svg') ? (end: end) : null;
    } else {
      return null;
    }
  }
  return null;
}

bool _endsName(int c) =>
    c == 0x20 || c == 0x09 || c == 0x0a || c == 0x0d || c == 0x3e || c == 0x2f;

class _ParsedSvg extends ParsedNetImage {
  _ParsedSvg(this._picture, this._size, this._share, this._isCutOff) {
    _finalizer.attach(this, _share);
  }

  /// Ends the share of an image that nobody disposed, with its memory.
  static final _finalizer = Finalizer<SvgShare>((share) => share.end());

  /// The most pixels of a raster image, and of its sides. `net_image` makes
  /// none that is larger than the screen, once it knows its size. An 8K screen
  /// has fewer pixels (7680 × 4320), and no renderer has longer sides.
  static const _maxSide = 65536;
  static const _maxPixels = 32 * 1024 * 1024;

  final ui.Picture _picture;
  final SvgSize _size;
  final SvgShare _share;
  final bool _isCutOff;
  var _isDisposed = false;

  @override
  late final Size size = _size.layout;

  /// Draws it, cut off at [size]: the size in which it is laid out.
  void paint(Canvas canvas, Size size) {
    canvas.save();
    if (_isCutOff) {
      if (_size.isEmpty) {
        canvas.clipRect(Rect.zero);
      } else if (!_size.isAsStated || size != this.size) {
        // Otherwise the picture is cut off there already. To do it twice would
        // make the pixels at the edges lighter.
        canvas.clipRect(Offset.zero & size);
      }
    }
    canvas
      ..scale(_size.scale)
      ..drawPicture(_picture)
      ..restore();
  }

  @override
  Widget build(BuildContext context) => _SvgPicture(this);

  /// Fails when all SVG images together need too much: `net_image` calls it
  /// before it shows the image, once it disposed those that are not shown.
  @override
  ui.Image toImage(int width, int height) {
    if (_isDisposed) throw const SvgFormatException('The SVG is disposed');
    try {
      if (math.min(width, height) < 1 ||
          math.max(width, height) > _maxSide ||
          width * height > _maxPixels) {
        throw const SvgFormatException(
          'The SVG is too large, or too small, for an image of its size',
        );
      }
      _share.keep();
    } on SvgFormatException {
      // `net_image` does not keep it then. One that it keeps can be on the
      // screen.
      if (!_share.isKept) dispose();
      rethrow;
    }
    _share.draw();
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder)
      ..scale(width / size.width, height / size.height);
    paint(canvas, size);
    final scaled = recorder.endRecording();
    try {
      return scaled.toImageSync(width, height);
    } finally {
      scaled.dispose();
    }
  }

  @override
  void dispose() {
    if (_isDisposed) return;
    _isDisposed = true;
    _picture.dispose();
    _share.end();
  }
}

/// Draws [svg], and tells its share that it is shown.
class _SvgPicture extends StatefulWidget {
  const _SvgPicture(this.svg);

  final _ParsedSvg svg;

  @override
  State<_SvgPicture> createState() => _SvgPictureState();
}

class _SvgPictureState extends State<_SvgPicture> {
  @override
  void initState() {
    super.initState();
    widget.svg._share.shown++;
  }

  @override
  void didUpdateWidget(_SvgPicture oldWidget) {
    super.didUpdateWidget(oldWidget);
    oldWidget.svg._share.shown--;
    widget.svg._share.shown++;
  }

  @override
  void dispose() {
    widget.svg._share.shown--;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      CustomPaint(size: widget.svg.size, painter: _SvgPainter(widget.svg));
}

class _SvgPainter extends CustomPainter {
  _SvgPainter(this.svg);

  final _ParsedSvg svg;

  @override
  void paint(Canvas canvas, Size size) => svg.paint(canvas, size);

  @override
  bool shouldRepaint(_SvgPainter oldDelegate) =>
      !identical(oldDelegate.svg, svg);
}
