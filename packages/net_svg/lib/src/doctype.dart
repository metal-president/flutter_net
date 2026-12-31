import 'svg_exception.dart';

/// [svg] without the internal subset (`[...]`) of its DOCTYPE.
///
/// `flutter_svg` does not use the declarations in it.
///
/// Throws an [SvgFormatException] when the internal subset does not end, or
/// when another DOCTYPE has one. The parser reads a DOCTYPE anywhere, so all
/// of [svg] is searched. A DOCTYPE in a comment or in CDATA counts too, which
/// can change a text that is drawn or make the SVG fail. Takes time in
/// proportion to the length of [svg].
String withoutInternalSubset(String svg) {
  final start = _internalSubset(svg);
  if (start == null) return svg;
  final end = _endOfSubset(svg, start + 1);
  if (end == null) {
    throw const SvgFormatException(
      'The declarations in the DOCTYPE of the SVG do not end',
    );
  }
  final rest = svg.replaceRange(start, end, '');
  if (_internalSubset(rest) != null) {
    throw const SvgFormatException(
      'The SVG has more than one DOCTYPE with declarations',
    );
  }
  return rest;
}

/// The index of the first `[` that starts the internal subset of a DOCTYPE
/// anywhere in [svg] (also in a comment or CDATA), or null.
int? _internalSubset(String svg) {
  const doctype = '<!DOCTYPE';
  for (
    var at = svg.indexOf(doctype);
    at >= 0;
    at = svg.indexOf(doctype, at + doctype.length)
  ) {
    // Past the name and the quoted identifiers.
    var i = at + doctype.length;
    while (i < svg.length) {
      final c = svg.codeUnitAt(i);
      if (c == _leftBracket) return i;
      if (c == _less || c == _greater) break;
      if (c == _quote || c == _apostrophe) {
        i = svg.indexOf(c == _quote ? '"' : "'", i + 1);
        if (i < 0) break;
      }
      i++;
    }
  }
  return null;
}

/// The index after the `]` of the internal subset whose content starts at
/// [i] of [svg], or null when it does not end. A `]` in a comment, in a
/// processing instruction or in a declaration is content.
int? _endOfSubset(String svg, int i) {
  var inDeclaration = false;
  while (i < svg.length) {
    final c = svg.codeUnitAt(i);
    if (inDeclaration) {
      if (c == _greater) {
        inDeclaration = false;
      } else if (c == _quote || c == _apostrophe) {
        i = svg.indexOf(c == _quote ? '"' : "'", i + 1);
        if (i < 0) return null;
      }
    } else if (c == _rightBracket) {
      return i + 1;
    } else if (svg.startsWith('<!--', i)) {
      final end = svg.indexOf('-->', i + 4);
      if (end < 0) return null;
      i = end + 2;
    } else if (svg.startsWith('<?', i)) {
      final end = svg.indexOf('?>', i + 2);
      if (end < 0) return null;
      i = end + 1;
    } else if (svg.startsWith('<!', i)) {
      inDeclaration = true;
    }
    i++;
  }
  return null;
}

const _quote = 0x22;
const _apostrophe = 0x27;
const _less = 0x3c;
const _greater = 0x3e;
const _leftBracket = 0x5b;
const _rightBracket = 0x5d;
