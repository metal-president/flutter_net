import 'dart:convert';
import 'dart:typed_data';

import 'package:vector_graphics_compiler/vector_graphics_compiler.dart';

import 'doctype.dart';
import 'svg_dashes.dart';
import 'svg_exception.dart';
import 'svg_limits.dart';

/// The SVG file [bytes] in the format of `vector_graphics`, as `flutter_svg`
/// makes it, after the checks before the parsing. Fails with an
/// [SvgFormatException], unless the memory is not enough.
///
/// Calls [onChecked] with about what it needs before the parsing.
///
/// Runs in another isolate or, on the web, in a worker. Must not import
/// Flutter, because the worker is compiled without it.
Uint8List compileSvg(
  Uint8List bytes,
  SvgTheme theme, {
  void Function(SvgNeeds needs)? onChecked,
}) {
  try {
    return _compile(bytes, theme, onChecked);
  } on SvgFormatException {
    rethrow;
  } on OutOfMemoryError {
    rethrow;
  } on Object catch (error, stackTrace) {
    // Not all of a long text of the SVG in it.
    var text = '$error';
    if (text.length > 300) text = '${text.substring(0, 300)}...';
    Error.throwWithStackTrace(
      SvgFormatException('The SVG cannot be parsed: $text'),
      stackTrace,
    );
  }
}

Uint8List _compile(
  Uint8List bytes,
  SvgTheme theme,
  void Function(SvgNeeds needs)? onChecked,
) {
  var svg = withoutInternalSubset(utf8.decode(bytes, allowMalformed: true));
  final (:dashed, :needs) = checkSvgLimits(svg, theme);
  onChecked?.call((
    // The result is in memory too, as in `needsOf`.
    memory: needs.memory + bytes.length * 2,
    work: needs.work,
  ));
  if (dashed != null) {
    checkDashes(dashed, theme);
    svg = dashed.drawn;
  }
  return encodeSvg(
    xml: svg,
    theme: theme,
    debugName: 'Svg loader',
    enableClippingOptimizer: false,
    enableMaskingOptimizer: false,
    enableOverdrawOptimizer: false,
  );
}
