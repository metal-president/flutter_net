import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_svg/flutter_svg.dart' show BytesLoader, vg;
import 'package:net_image/net_image.dart';
import 'package:vector_graphics_compiler/vector_graphics_compiler.dart'
    as compiler;

import 'compile_svg.dart';
import 'gunzip.dart';
import 'svg_exception.dart';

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
/// DOCTYPE), whatever its URL. SVG images are parsed away from the main
/// isolate in profile and release builds, kept parsed in memory so that
/// they show in the first frame when displayed again, and drawn as
/// vectors by `NetImage`. `NetImageProvider` rasterizes them.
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
    this.maxCachedImages = 100,
    this.options = const SvgOptions(),
  });

  /// The default [maxBytes] (10 MB).
  static const defaultMaxBytes = 10 * 1024 * 1024;

  /// The largest body that is parsed, in bytes.
  final int maxBytes;

  @override
  final int maxCachedImages;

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
  }) async {
    if (_isGzip(bytes)) {
      bytes = await gunzip(bytes, maxBytes);
      final head = bytes.length <= NetImageFormat.headBytes
          ? bytes
          : Uint8List.sublistView(bytes, 0, NetImageFormat.headBytes);
      if (!NetImageFormat.looksLikeSvg(null, head)) {
        throw const SvgFormatException('The decompressed body is not SVG');
      }
    } else if (bytes.length > maxBytes) {
      throw SvgFormatException(
        'The SVG has ${bytes.length} bytes, more than maxBytes ($maxBytes)',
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
    final sized = _withDefaultSize(bytes);
    // Not away in debug builds: a widget test then needs no `runAsync`.
    final compiled = kDebugMode
        ? compileSvg(sized, theme)
        : await compute((job) => compileSvg(job.$1, job.$2), (sized, theme));
    final info = await vg.loadPicture(
      _CompiledSvg(ByteData.sublistView(compiled)),
      null,
      clipViewbox: settings.clipToViewBox ?? true,
    );
    return _ParsedSvg(info.picture, info.size);
  }

  static bool _isGzip(Uint8List bytes) =>
      bytes.length >= 2 && bytes[0] == 0x1f && bytes[1] == 0x8b;

  @override
  bool operator ==(Object other) =>
      other is SvgFormat &&
      other.maxBytes == maxBytes &&
      other.maxCachedImages == maxCachedImages &&
      other.options == options;

  @override
  int get hashCode => Object.hash(maxBytes, maxCachedImages, options);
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
  /// - [fontSize]: the font size for `em` units and text without a size,
  ///   in logical pixels (14).
  /// - [clipToViewBox]: whether drawing outside the `viewBox` is cut off
  ///   (true).
  const SvgOptions({this.currentColor, this.fontSize, this.clipToViewBox});

  /// The color of `currentColor`.
  final Color? currentColor;

  /// The font size for `em` units and text without a size.
  final double? fontSize;

  /// Whether drawing outside the `viewBox` is cut off.
  final bool? clipToViewBox;

  /// These settings, with the values they leave null taken from [base].
  SvgOptions _over(SvgOptions base) => SvgOptions(
    currentColor: currentColor ?? base.currentColor,
    fontSize: fontSize ?? base.fontSize,
    clipToViewBox: clipToViewBox ?? base.clipToViewBox,
  );

  @override
  bool operator ==(Object other) =>
      other is SvgOptions &&
      other.currentColor == currentColor &&
      other.fontSize == fontSize &&
      other.clipToViewBox == clipToViewBox;

  @override
  int get hashCode => Object.hash(currentColor, fontSize, clipToViewBox);

  @override
  String toString() =>
      'SvgOptions(currentColor: $currentColor, fontSize: $fontSize, '
      'clipToViewBox: $clipToViewBox)';
}

/// An SVG in the format of `vector_graphics`.
class _CompiledSvg extends BytesLoader {
  const _CompiledSvg(this._bytes);

  final ByteData _bytes;

  @override
  Future<ByteData> loadBytes(BuildContext? context) =>
      SynchronousFuture(_bytes);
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
  _ParsedSvg(this._picture, this.size);

  final ui.Picture _picture;

  @override
  final Size size;

  @override
  Widget build(BuildContext context) =>
      CustomPaint(size: size, painter: _PicturePainter(_picture));

  @override
  ui.Image toImage(int width, int height) {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    final w = size.width > 0 ? size.width : 300.0;
    final h = size.height > 0 ? size.height : 150.0;
    canvas
      ..scale(width / w, height / h)
      ..drawPicture(_picture);
    final scaled = recorder.endRecording();
    try {
      return scaled.toImageSync(width, height);
    } finally {
      scaled.dispose();
    }
  }

  @override
  void dispose() => _picture.dispose();
}

class _PicturePainter extends CustomPainter {
  _PicturePainter(this.picture);

  final ui.Picture picture;

  @override
  void paint(Canvas canvas, Size size) => canvas.drawPicture(picture);

  @override
  bool shouldRepaint(_PicturePainter oldDelegate) =>
      !identical(oldDelegate.picture, picture);
}
