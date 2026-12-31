import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:vector_graphics_compiler/vector_graphics_compiler.dart'
    show SvgTheme;
import 'package:xml/xml.dart' show XmlException;
import 'package:xml/xml_events.dart';

import 'svg_dashes.dart';
import 'svg_exception.dart';
import 'svg_work.dart';

/// What an SVG needs as long as it is parsed: [memory] in bytes, and [work]
/// for a frame that shows it.
typedef SvgNeeds = ({int memory, int work});

/// Whether the code runs in a browser, also in the worker.
const _isWeb = bool.fromEnvironment('dart.library.js_interop');

/// The most pixels (4 bytes each) of the patterns and the images of an SVG.
/// All of them are in memory as long as it is, on the web several times.
const maxPixels = (_isWeb ? 6 : 16) * 1024 * 1024;

/// For the errors: the limits are lower there.
const onTheWeb = _isWeb ? ' on the web' : '';

/// Why an SVG with more than [maxPixels] is refused.
const tooManyPixels = SvgFormatException(
  'The images and patterns in the SVG are too large: they may have '
  '${maxPixels ~/ (1024 * 1024)} x 1024 x 1024 pixels in all$onTheWeb. '
  '$convertIt',
);

/// The pixels of a photo for each of its bytes.
const _pixelsPerByte = 10;

/// The most layers that one filter may draw.
const _maxLayers = 16;

/// The longest number in a `transform`.
const _maxNumberLength = 1000;

/// The longest color that is written as a function, such as `rgb(1, 2, 3)`.
const _maxColorLength = 200;

/// The most bytes of a text or a `font-family`, and color stops of a
/// gradient. The compiled SVG has 16 bits for their number.
const _maxLength = 65535;

/// Throws an [SvgFormatException] when [svg]
///
/// - has a negative value in a `stroke-dasharray`, an error in SVG,
/// - has a filter with more than 16 layers (the images that it merges),
/// - has a `transform` that is not a list of functions,
/// - has an `rgb` or `hsl` color of more than 200 characters,
/// - has a text, a `font-family` or a gradient that is too long for the
///   compiled SVG, or
/// - takes too much work, because it has very many elements, or draws the
///   same ones many times (see [maxWork]).
///
/// Returns the dashes in it for [checkDashes], or null when it has none, and
/// about what it needs, before it is parsed.
///
/// Reads the elements and attributes the way `vector_graphics_compiler`
/// 1.3.10 does. Throws the error of the XML parser, which says where, when
/// [svg] is not XML. Takes time in proportion to the length of [svg].
({DashedSvg? dashed, SvgNeeds needs}) checkSvgLimits(
  String svg,
  SvgTheme theme,
) {
  final reader = _SvgReader(svg, theme);
  try {
    reader.read();
  } on XmlException {
    // The parser would read all of it again, and fail at the same place.
    // When it ends before, it only gets what is checked below.
    if (!reader._isEnded) rethrow;
  }
  final (:work, :pixels) = checkWork(reader._drawing);
  final needed = pixels + reader._imagePixels;
  return (
    dashed: reader._dashedSvg(),
    needs: (
      // Also when a number is not a number.
      memory: (needed <= maxPixels ? needed.ceil() : maxPixels) * 4,
      work: work,
    ),
  );
}

class _SvgReader {
  _SvgReader(this._svg, this._theme)
    : _events = parseEvents(_svg, withLocation: true).iterator;

  final String _svg;
  final SvgTheme _theme;
  final Iterator<XmlEvent> _events;

  final _drawing = SvgDrawing();

  /// The attributes of the start tag that [_next] read last.
  var _attributes = const <String, String>{};

  /// The open groups.
  final _open = <SvgElement>[];

  /// The references (`url(#id)`) of the patterns that were read.
  final _patterns = <String>{};

  /// The size of the root element, and about how many pixels the images have.
  var _width = 0.0;
  var _height = 0.0;
  var _imagePixels = 0.0;

  /// The two texts of [_dashedSvg], up to [_copied].
  final _counted = StringBuffer();
  final _drawn = StringBuffer();
  var _copied = 0;

  /// The values of `stroke-dasharray` that were read.
  final _dashes = <Dashes>[];

  DashedSvg? _dashedSvg() {
    if (_dashes.isEmpty) return null;
    final rest = _svg.substring(_copied);
    return (counted: '$_counted$rest', drawn: '$_drawn$rest', dashes: _dashes);
  }

  /// The number of open elements. The parser ends when it is less than none,
  /// but this reads on.
  var _depth = 0;
  var _isEnded = false;

  /// The next event, or null at the end.
  XmlEvent? _next() {
    if (!_events.moveNext()) return null;
    final event = _events.current;
    if (event is XmlEndElementEvent) {
      if (--_depth < 0) _isEnded = true;
    } else if (event is XmlDeclarationEvent) {
      _drawing.count(event.attributes.length);
    } else if (event is XmlStartElementEvent) {
      if (!event.isSelfClosing) _depth++;
      _attributes = _attributesOf(event);
      // Also one that is skipped: the XML parser keeps it until its end tag,
      // with all its attributes, the same one more than once too.
      _drawing.count(5 + math.max(event.attributes.length, _attributes.length));
      _checkDashes(event);
    }
    return event;
  }

  /// The next event of an element that is drawn, or null at the end. Skips
  /// hidden elements.
  XmlEvent? _nextVisible() {
    while (true) {
      final event = _next();
      if (event is! XmlStartElementEvent) return event;
      if (_attributes['display'] != 'none' &&
          _attributes['visibility'] != 'hidden') {
        _checkTransform(_attributes['transform']);
        _checkTransform(_attributes['gradientTransform']);
        return event;
      }
      if (!event.isSelfClosing) _skipContent();
    }
  }

  void read() {
    while (true) {
      final event = _nextVisible();
      if (event == null) return;
      if (event is XmlEndElementEvent) {
        // An element is closed only by its own name.
        if (_open.isNotEmpty && _open.last.name == event.name) {
          _open.removeLast();
        }
      } else if (event is XmlTextEvent) {
        _readText(event.value);
      } else if (event is XmlCDATAEvent) {
        _readText(event.value);
      } else if (event is XmlStartElementEvent) {
        _readElement(event);
      }
    }
  }

  void _readText(String text) {
    if (_open.isEmpty) return;
    final name = _open.last.name;
    if ((name == 'text' || name == 'tspan') && text.trim().isNotEmpty) {
      // The parser can put a space before it.
      _checkLength('text', ' ${text.trim()}');
      _drawing.count(5 + _attributes.length);
      _open.last.children.add(
        _drawing.add(
          SvgElement(
            '#text',
            SvgKind.words,
            _attributes,
            segments: text.length,
          ),
        ),
      );
    }
  }

  void _readElement(XmlStartElementEvent event) {
    final name = event.name;
    final empty = event.isSelfClosing;
    switch (name) {
      case 'svg':
        final element = _group(name, attached: false);
        // `flutter_svg` draws the first one. What is in the others is only
        // drawn by reference.
        if (_drawing.root == null) {
          final size = _viewBox ?? (_sizeOf('width'), _sizeOf('height'));
          _width = size.$1;
          _height = size.$2;
          _drawing.root = element;
          _define(element);
        }
      case 'g' || 'a' || 'text' || 'tspan':
        if (!empty) _define(_group(name, attached: true));
      case 'defs':
        if (!empty) _define(_group(name, attached: false));
      case 'symbol' || 'mask':
        // These stay open without an end tag.
        _define(_group(name, attached: false));
      case 'pattern':
        if (empty) return;
        _patterns.add(_reference);
        final element = _group(name, attached: false);
        final (
          width,
          height,
        ) = _attributes['width'] == null || _attributes['height'] == null
            ? _viewBox ?? (0.0, 0.0)
            : (_sizeOf('width', _width), _sizeOf('height', _height));
        element.pixels = (width * height).abs();
        _define(element);
      case 'use':
        final target = _attributes['href'];
        if (target == null || target.isEmpty) return;
        final element = _element(name, SvgKind.use)..target = 'url($target)';
        if ('#${_attributes['id']}' != target) _define(element);
        _attach(element);
      case 'image':
        final data = _attributes['href'];
        if (data == null || !_isDrawnImage(data)) return;
        // Clips, masks and patterns do not apply to an image.
        final element = _drawing.add(
          SvgElement(
            name,
            SvgKind.image,
            _attributes,
            bytes: data.length * 3 ~/ 4,
          ),
        );
        _imagePixels += _pixelsOfData(data);
        _define(element);
        _attach(element);
      case 'filter':
        if (!empty) _readFilter(_reference);
      case 'linearGradient' || 'radialGradient':
        _readGradient(empty: empty);
      case 'clipPath':
        _readClipPath(_reference);
      default:
        final segments = _segmentsOf(name, _attributes);
        if (segments != null) {
          final element = _element(name, SvgKind.shape, segments);
          _define(element);
          _attach(element);
        } else if (!empty) {
          _skipContent();
        }
    }
  }

  /// The size in the `viewBox` of the element that was read last, or null.
  (double, double)? get _viewBox {
    final parts = _attributes['viewBox']?.split(_viewBoxSeparator);
    if (parts == null || parts.length < 4) return null;
    return (_number(parts[2]) ?? 0, _number(parts[3]) ?? 0);
  }

  /// The `width` or `height` ([name]) of the element that was read last. One
  /// in percent, or less than 1, is a part of [whole].
  double _sizeOf(String name, [double whole = 0]) {
    final text = _attributes[name] ?? '';
    final value = _number(text) ?? 0;
    if (text.contains('%')) return value / 100 * whole;
    return text.startsWith('0.') ? value * whole : value;
  }

  /// The reference to the element that was read last. An element without an
  /// id has one too, as in `vector_graphics_compiler`.
  String get _reference => 'url(#${_attributes['id']})';

  SvgElement _element(String name, SvgKind kind, [int segments = 0]) {
    final fill = _attributes['fill'];
    final stroke = _attributes['stroke'];
    return _drawing.add(
      SvgElement(name, kind, _attributes, segments: segments)
        ..pattern = _patterns.contains(fill)
            ? fill
            : _patterns.contains(stroke)
            ? stroke
            : null
        ..mask = _attributes['mask']
        ..clip = _attributes['clip-path'],
    );
  }

  /// Opens a group, which is drawn in the group around it if [attached].
  SvgElement _group(String name, {required bool attached}) {
    final element = _element(name, SvgKind.group);
    if (attached) _attach(element);
    _open.add(element);
    return element;
  }

  void _attach(SvgElement element) {
    if (_open.isNotEmpty) _open.last.children.add(element);
  }

  void _define(SvgElement element) {
    if (_reference != 'url(#)') {
      _drawing.define(_reference, element);
    }
  }

  /// Reads the content of a `clipPath` and its end tag. One without content
  /// (`<clipPath/>`) takes what follows it, up to the end tag of the element
  /// around it.
  void _readClipPath(String reference) {
    final paths = <SvgElement>[];
    var depth = 1;
    while (depth > 0) {
      final event = _nextVisible();
      if (event == null) break;
      if (event is XmlEndElementEvent) {
        depth--;
      } else if (event is XmlStartElementEvent) {
        final name = event.name;
        if (name == 'use') {
          paths.add(
            _drawing.add(SvgElement(name, SvgKind.use, _attributes))
              ..target = 'url(${_attributes['href']})',
          );
        } else if (_segmentsOf(name, _attributes) case final segments?) {
          paths.add(
            _drawing.add(
              SvgElement(name, SvgKind.shape, _attributes, segments: segments),
            ),
          );
        }
        if (!event.isSelfClosing) depth++;
      }
    }
    _drawing.defineClip(reference, paths);
  }

  /// Reads the content of a gradient and its end tag. Every element in it
  /// counts as a color stop.
  void _readGradient({required bool empty}) {
    final gradient = SvgGradient(empty ? _attributes['href'] : null);
    _drawing.defineGradient(_reference, gradient);
    var depth = empty ? 0 : 1;
    while (depth > 0) {
      final event = _nextVisible();
      if (event == null) break;
      if (event is XmlEndElementEvent) {
        depth--;
      } else if (event is XmlStartElementEvent) {
        if (++gradient.stops > _maxLength) {
          throw const SvgFormatException(
            'The SVG has a gradient with more than $_maxLength color stops. '
            '$convertIt',
          );
        }
        if (!event.isSelfClosing) depth++;
      }
    }
  }

  /// Reads the content of a filter and its end tag, and keeps the number of
  /// its layers for [reference].
  void _readFilter(String reference) {
    final primitives = <String, _Primitive>{};
    String? last;
    var unnamed = 0;
    // The `feMerge` that is open.
    String? merge;
    var mergeInputs = <String>[];
    var supported = true;
    var depth = 1;
    while (depth > 0) {
      final event = _nextVisible();
      if (event == null) break;
      if (event is XmlEndElementEvent) {
        depth--;
        if (event.localName == 'feMerge' && merge != null) {
          primitives[last = merge] = _Primitive(mergeInputs);
          merge = null;
        }
        continue;
      }
      if (event is! XmlStartElementEvent) continue;
      final name = event.localName;
      final input = _attributes['in'] ?? last ?? _sourceGraphic;
      switch (name) {
        case 'feGaussianBlur' || 'feOffset' || 'feMerge':
          final result =
              _attributes['result'] ?? 'implicit_result_${unnamed++}';
          if (name == 'feMerge') {
            if (event.isSelfClosing) {
              primitives[last = result] = _Primitive(const []);
            } else {
              merge = result;
              mergeInputs = [];
            }
          } else if (name == 'feOffset' || _isBlur(_attributes)) {
            primitives[last = result] = _Primitive([input]);
          }
        case 'feMergeNode':
          if (merge != null) mergeInputs.add(input);
        default:
          // `flutter_svg` ignores a filter with another primitive.
          supported = false;
          if (!event.isSelfClosing) _skipContent();
          continue;
      }
      if (!event.isSelfClosing) depth++;
    }
    if (!supported || last == null) return;
    final layers = _countLayers(primitives, last);
    if (layers > (_drawing.layers[reference] ?? 1)) {
      _drawing.layers[reference] = layers;
    }
  }

  /// Reads up to the end tag of the element whose start tag was read last.
  void _skipContent() {
    var depth = 1;
    while (depth > 0) {
      final event = _next();
      if (event == null) return;
      if (event is XmlEndElementEvent) {
        depth--;
      } else if (event is XmlStartElementEvent && !event.isSelfClosing) {
        depth++;
      }
    }
  }

  /// Checks the dashes of the element that starts with [event], and writes
  /// it to the copies: with the number of its dashes in [_dashes], and with
  /// their lengths. The parser gets no length that was not counted here.
  void _checkDashes(XmlStartElementEvent event) {
    final value = _attributes['stroke-dasharray'];
    if (value == null && _attributes['stroke-miterlimit'] == null) return;
    int? number;
    String? written;
    if (value == 'none') {
      number = 0;
      written = value;
    } else if (value != null && value.isNotEmpty) {
      final dashes = [
        for (final dash in value.split(_dashSeparator))
          if (dash.isNotEmpty) dash,
      ];
      if (dashes.any((dash) => (_number(dash) ?? 0) < 0)) {
        throw const SvgFormatException(
          'The SVG has a negative value in a stroke-dasharray',
        );
      }
      final lengths = [for (final dash in dashes) _length(dash)];
      // Otherwise the dashes of the group around it apply.
      if (lengths.any((length) => length > 0)) {
        _dashes.add(Dashes(lengths));
        number = _dashes.length;
        written = [
          for (final (i, dash) in dashes.indexed)
            _isLength(dash) ? lengths[i] : 'invalid',
        ].join(' ');
      }
    }
    final before = _svg.substring(_copied, event.start);
    _counted
      ..write(before)
      ..write(
        _without(
          event,
          {'stroke-dasharray', 'stroke-miterlimit'},
          {if (number != null) 'stroke-miterlimit': '$number'},
        ),
      );
    _drawn
      ..write(before)
      ..write(
        value == null
            ? _svg.substring(event.start!, event.stop)
            : _without(
                event,
                {'stroke-dasharray'},
                {'stroke-dasharray': ?written},
              ),
      );
    _copied = event.stop!;
  }

  /// Whether the parser takes [dash]. It fails with another one.
  bool _isLength(String dash) => _number(dash) != null && !dash.endsWith('%');

  /// The length of a [dash], or 0 when it has none.
  double _length(String dash) {
    final number = _number(dash) ?? 0;
    // In the order of `vector_graphics_compiler`.
    if (dash.contains('pt')) return number * (96 / 72);
    // `em` and `rem`.
    if (dash.contains('em')) return number * _theme.fontSize;
    return dash.contains('ex') ? number * _theme.xHeight : number;
  }
}

/// The start tag [event] without the attributes [names], also in its
/// `style`, and with [others].
XmlStartElementEvent _without(
  XmlStartElementEvent event,
  Set<String> names,
  Map<String, String> others,
) => XmlStartElementEvent(event.name, [
  for (final attribute in event.attributes)
    if (attribute.localName == 'style')
      XmlEventAttribute(
        attribute.name,
        attribute.value
            .split(';')
            .where((part) => !names.contains(part.split(':').first.trim()))
            .join(';'),
        attribute.attributeType,
      )
    else if (!names.contains(attribute.localName))
      attribute,
  for (final MapEntry(:key, :value) in others.entries)
    XmlEventAttribute(key, value, XmlAttributeType.DOUBLE_QUOTE),
], event.isSelfClosing);

const _sourceGraphic = 'SourceGraphic';

/// A blur, an offset or a merge of a filter.
class _Primitive {
  _Primitive(this.inputs);

  final List<String> inputs;

  /// How many of [inputs] are in [layers].
  var counted = 0;
  var layers = 0;
  var state = _Count.none;
}

enum _Count { none, started, done }

/// The layers of the result [last]: 1 for the source, the sum of its inputs
/// for a merge, and those of its input for the others. 1 when
/// `flutter_svg` ignores the filter because an input is missing or needs
/// itself.
int _countLayers(Map<String, _Primitive> primitives, String last) {
  // Not a recursive function: a filter can have any number of primitives.
  final all = _Primitive([last]);
  final path = [all];
  while (path.isNotEmpty) {
    final primitive = path.last;
    if (primitive.counted == primitive.inputs.length) {
      // An empty merge takes the work of one layer.
      if (primitive.layers == 0) primitive.layers = 1;
      primitive.state = _Count.done;
      path.removeLast();
      continue;
    }
    final name = primitive.inputs[primitive.counted];
    final int layers;
    if (name == _sourceGraphic || name == 'SourceAlpha') {
      layers = 1;
    } else {
      final input = primitives[name];
      if (input == null || input.state == _Count.started) return 1;
      if (input.state == _Count.none) {
        input.state = _Count.started;
        path.add(input);
        continue;
      }
      layers = input.layers;
    }
    primitive.counted++;
    primitive.layers += layers;
    if (primitive.layers > _maxLayers) {
      throw const SvgFormatException(
        'The SVG has a filter with more than $_maxLayers layers. $convertIt',
      );
    }
  }
  return all.layers;
}

/// The attributes of [event] by their local names. The declarations of a
/// `style` attribute count as attributes, and the last value counts.
Map<String, String> _attributesOf(XmlStartElementEvent event) {
  final attributes = <String, String>{};
  void add(String name, String value) {
    if (value.length > _maxColorLength && _isColorFunction(value)) {
      throw const SvgFormatException(
        'The SVG has a color of more than $_maxColorLength characters',
      );
    }
    if (name == 'font-family') _checkLength(name, value);
    if (value != 'inherit') attributes[name] = value;
  }

  for (final attribute in event.attributes) {
    final value = attribute.value.trim();
    if (attribute.localName == 'style') {
      for (final declaration in value.split(';')) {
        final parts = declaration.split(':');
        if (parts.length > 1) add(parts[0].trim(), parts[1].trim());
      }
    } else {
      add(attribute.localName, value);
    }
  }
  return attributes;
}

/// Throws when [value], a [name], is too long for the compiled SVG.
void _checkLength(String name, String value) {
  // A character is up to 3 bytes. Most values are not encoded for it.
  if (value.length * 3 > _maxLength && utf8.encode(value).length > _maxLength) {
    throw SvgFormatException(
      'The SVG has a $name of more than $_maxLength bytes',
    );
  }
}

bool _isColorFunction(String value) {
  final start = value.substring(0, 3).toLowerCase();
  return start == 'rgb' || start == 'hsl';
}

/// Throws when [transform] is not a list of functions, which `flutter_svg`
/// fails to draw too, or has a number that is too long.
void _checkTransform(String? transform) {
  if (transform == null) return;
  var i = 0;
  while (i < transform.length) {
    final open = transform.indexOf('(', i);
    // A comma can separate two functions.
    final name = open < 0 ? '' : transform.substring(i, open);
    final close = open < 0 ? -1 : transform.indexOf(')', open + 1);
    if (name.isEmpty || close < 0) {
      throw const SvgFormatException(
        'The SVG has a transform that is not a list of functions',
      );
    }
    // The end of a number is a space, a comma or a minus sign, but not
    // after an `e`.
    var start = open + 1;
    for (var k = start; k < close; k++) {
      final c = transform.codeUnitAt(k);
      if ((c == _space || c == _comma || c == _minus) &&
          transform.codeUnitAt(k - 1) | 0x20 != _e) {
        start = k;
      } else if (k - start > _maxNumberLength) {
        throw const SvgFormatException(
          'The SVG has a transform with a number of more than '
          '$_maxNumberLength characters',
        );
      }
    }
    i = close + 1;
  }
}

const _space = 0x20;
const _comma = 0x2c;
const _minus = 0x2d;
const _e = 0x65;

/// Whether the parser draws an image with this `href`. It leaves out one of
/// another type as if the element was not there: the next element with its id
/// gets the id.
bool _isDrawnImage(String href) {
  if (!href.startsWith('data:')) return false;
  final start = href.indexOf('/') + 1;
  final end = href.indexOf(';');
  // The parser fails then.
  if (end < start) return true;
  return _imageTypes.contains(
    href.substring(start, end).replaceAll(_whiteSpace, '').toLowerCase(),
  );
}

const _imageTypes = {'png', 'jpeg', 'jpg', 'webp', 'gif', 'bmp'};

final _whiteSpace = RegExp(r'\s');

/// About how many pixels the image in a `data:` URL has: those in the header
/// of a PNG file, or as many as a photo of its size.
double _pixelsOfData(String data) {
  final start = data.indexOf(',') + 1;
  // The width and the height are in the first 24 bytes.
  final head = data.substring(start, math.min(start + 32, data.length));
  if (head.length == 32 && head.startsWith('iVBORw0KGgo')) {
    try {
      final bytes = ByteData.sublistView(base64.decode(head));
      return bytes.getUint32(16) * bytes.getUint32(20).toDouble();
    } on FormatException {
      // With white space in it.
    }
  }
  return data.length * 3 / 4 * _pixelsPerByte;
}

/// The number of path segments that `flutter_svg` draws for an element, or
/// a few more. Null when it is not a shape.
int? _segmentsOf(String name, Map<String, String> attributes) => switch (name) {
  'path' => pathSegments(attributes['d'] ?? ''),
  'polygon' || 'polyline' => switch (attributes['points'] ?? '') {
    '' => null,
    final points => pathSegments('M$points') + 1,
  },
  'rect' => attributes['rx'] == null && attributes['ry'] == null ? 5 : 10,
  'circle' || 'ellipse' => 6,
  'line' => 2,
  _ => null,
};

/// The number of segments of the path [data], or a few more.
int pathSegments(String data) {
  var segments = 0;
  var numbers = 0;
  // The numbers of one segment, and the segments that they make.
  var arity = 2;
  var made = 1;
  var inNumber = false;
  var hasPoint = false;
  void end() {
    segments += (numbers * made / arity).ceil();
    numbers = 0;
    inNumber = false;
  }

  for (var i = 0; i < data.length; i++) {
    final c = data.codeUnitAt(i);
    if (c >= 0x30 && c <= 0x39) {
      if (!inNumber) {
        numbers++;
        inNumber = true;
        hasPoint = false;
      }
    } else if (c == 0x2e) {
      // A second point starts a number.
      if (!inNumber || hasPoint) numbers++;
      inNumber = hasPoint = true;
    } else if (c | 0x20 == _e && inNumber) {
      // An exponent, with its sign.
      if (i + 1 < data.length && (data[i + 1] == '-' || data[i + 1] == '+')) {
        i++;
      }
      hasPoint = true;
    } else if (c == _minus || c == 0x2b || c <= _space || c == _comma) {
      inNumber = false;
    } else {
      end();
      (arity, made) = switch (c | 0x20) {
        // An arc is up to 4 curves. Its two flags can be written together
        // with the number after them.
        0x61 => (5, 4),
        0x63 => (6, 1),
        0x73 || 0x71 => (4, 1),
        0x68 || 0x76 => (1, 1),
        _ => (2, 1),
      };
      // `z` has no numbers.
      if (c | 0x20 == 0x7a) segments++;
    }
  }
  end();
  return segments;
}

final _dashSeparator = RegExp('[ ,]');

final _viewBoxSeparator = RegExp('[ ,]+');

final _deviationSeparator = RegExp(r'[\s,]');

/// Whether the `stdDeviation` of a `feGaussianBlur` is one that
/// `flutter_svg` blurs with.
bool _isBlur(Map<String, String> attributes) {
  final deviations = [
    for (final part in (attributes['stdDeviation'] ?? '').split(
      _deviationSeparator,
    ))
      if (part.isNotEmpty) part,
  ];
  // The first two count: the x and the y direction.
  return deviations.take(2).every((part) => (_number(part) ?? -1) >= 0);
}

/// The number in [value] without its unit, or null.
double? _number(String value) {
  for (final unit in const ['rem', 'em', 'ex', 'px', 'pt', '%']) {
    value = value.replaceFirst(unit, '');
  }
  return double.tryParse(value.trim());
}
