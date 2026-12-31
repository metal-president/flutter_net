import 'dart:math' as math;

import 'svg_exception.dart';

/// How much work an SVG may take: to read its elements, and to draw them, as
/// often as it does.
///
/// One unit is about one path segment, or one color stop of a gradient,
/// that `flutter_svg` reads for one shape. It takes about a microsecond and
/// up to 200 bytes.
const maxWork = 1000000;

/// The number of references that `vector_graphics_compiler` follows before
/// it fails.
const _maxReferences = 1000;

/// What an element draws.
enum SvgKind {
  /// Draws its children: `g`, `svg`, `text`, `mask`, ...
  group,

  /// Draws another element.
  use,

  /// Draws a path.
  shape,

  /// Draws an embedded image.
  image,

  /// Text in a `text` or `tspan`.
  words,
}

/// What [checkWork] needs to know of an element.
class SvgElement {
  /// An element with the [name] and [attributes].
  SvgElement(
    this.name,
    this.kind,
    Map<String, String> attributes, {
    this.segments = 0,
    this.bytes = 0,
  }) : _attributes = attributes.length,
       _characters = _charactersOf(attributes),
       _fill = attributes['fill'],
       _stroke = attributes['stroke'],
       _filter = attributes['filter'],
       _isEvenOdd = attributes['clip-rule'] == 'evenodd';

  /// The name in the tag.
  final String name;

  /// What it draws.
  final SvgKind kind;

  /// The number of attributes.
  final int _attributes;

  /// The characters in the values of its attributes, without those of the
  /// data that [segments] and [bytes] count.
  final int _characters;
  final String? _fill;
  final String? _stroke;
  final String? _filter;
  final bool _isEvenOdd;

  /// The reference (`url(#id)`) to the pattern that fills it.
  String? pattern;

  /// The reference to its mask.
  String? mask;

  /// The reference to its clip path.
  String? clip;

  /// The element that a `use` draws.
  String? target;

  /// The segments of the path of a shape, or the characters of text.
  final int segments;

  /// The size of an image.
  final int bytes;

  /// About how many pixels an image or a pattern has.
  var pixels = 0.0;

  /// The elements in a group.
  final children = <SvgElement>[];

  /// The work to read its data. Its start tag counts on its own.
  int get _readWork => 2 * segments + bytes ~/ 32;

  /// The work to read it as the child of an element with [parentAttributes].
  /// Its values and the inherited ones have [characters].
  int _visitWork(int parentAttributes, int characters) =>
      5 + (parentAttributes + _attributes) ~/ 8 + characters ~/ 16;

  /// The work to draw it with gradients of [stops].
  int _drawWork(int stops) => 1 + segments + stops + bytes ~/ 32;
}

int _charactersOf(Map<String, String> attributes) {
  var characters = 0;
  attributes.forEach((name, value) {
    if (name != 'd' && name != 'points' && name != 'href') {
      characters += value.length;
    }
  });
  return characters;
}

/// The color stops of a gradient.
class SvgGradient {
  /// A gradient that refers to another one, or to none (null).
  SvgGradient(this._href);

  /// The gradient whose stops it has when it has none.
  final String? _href;

  /// The number of its own color stops.
  var stops = 0;
}

/// The elements of an SVG and what they refer to, by `url(#id)`.
///
/// `vector_graphics_compiler` takes the first element with an id. All of them
/// are here, and count at least as much as the heaviest one: an element that
/// it leaves out cannot hide another one with the same id.
class SvgDrawing {
  /// The element that is drawn.
  SvgElement? root;

  /// The elements that `use`, patterns and masks can draw.
  final _elements = <String, List<SvgElement>>{};

  /// The shapes and `use` elements of each `clipPath`.
  final _clips = <String, List<List<SvgElement>>>{};

  /// The gradients.
  final _gradients = <String, List<SvgGradient>>{};

  /// Adds an [element] with a [reference].
  void define(String reference, SvgElement element) =>
      (_elements[reference] ??= []).add(element);

  /// Adds the [content] of a `clipPath`.
  void defineClip(String reference, List<SvgElement> content) =>
      (_clips[reference] ??= []).add(content);

  /// Adds a [gradient].
  void defineGradient(String reference, SvgGradient gradient) =>
      (_gradients[reference] ??= []).add(gradient);

  /// The layers of the filters with more than one.
  final layers = <String, int>{};

  var _readWork = 0;

  /// Counts work to read the file. Throws an [SvgFormatException] when it is
  /// more than [maxWork].
  void count(int work) {
    if ((_readWork += work) > maxWork) throw _tooMuch;
  }

  /// Counts the work to read [element].
  SvgElement add(SvgElement element) {
    count(element._readWork);
    return element;
  }
}

/// The work to draw [drawing], and about how many pixels its patterns have,
/// each as often as it is drawn. Throws an [SvgFormatException] when it is
/// more than [maxWork].
///
/// Follows references in the order of `vector_graphics_compiler` 1.3.10.
/// Every step that it takes counts as work, so that it ends soon too.
({int work, double pixels}) checkWork(SvgDrawing drawing) {
  final count = _WorkCount(drawing);
  if (drawing.root case final root?) count.run(root);
  return (work: maxWork - count._left, pixels: count._pixels);
}

/// The parts of drawing an element, in the order in which they are read.
enum _Part { pattern, mask, clip, content, leave }

class _Step {
  _Step(
    this.part,
    this.element, {
    this.attributes = 0,
    this.characters = 0,
    this.stops = 0,
    this.reads = 1,
    this.draws = 1,
    this.filter,
    this.active,
  });

  final _Part part;
  final SvgElement element;

  /// The attributes of the element around it.
  final int attributes;

  /// The characters in the values that it can inherit: those of all elements
  /// around it.
  final int characters;

  /// The color stops of the gradients that it inherits.
  final int stops;

  /// How often it is read and drawn. A filter does both for each of its
  /// layers. A clip draws again for each of its paths.
  final int reads;
  final int draws;

  /// The filter of the `use` that draws it.
  final String? filter;

  /// The reference that [_Part.leave] ends.
  final (_Part, String)? active;

  _Step next(_Part part, {int? draws}) => _Step(
    part,
    element,
    attributes: attributes,
    characters: characters,
    stops: stops,
    reads: reads,
    draws: draws ?? this.draws,
    filter: filter,
  );
}

const _tooMuch = SvgFormatException(
  'The SVG has too many elements, or draws them too many times. $convertIt',
);

class _WorkCount {
  _WorkCount(this._drawing);

  final SvgDrawing _drawing;

  /// The work that is left before the SVG is refused.
  int _left = maxWork;

  var _pixels = 0.0;

  /// The references that `vector_graphics_compiler` follows too: it follows
  /// fewer once two elements had the same id.
  var _references = 0;
  var _hadSameId = false;

  /// The references that are being drawn. One that needs itself ends there.
  final _active = <(_Part, String)>{};

  final _steps = <_Step>[];

  /// The work and the number of paths of the clips that were used.
  final _clips = <String, ({int work, int paths})>{};

  void _count(int work) {
    if ((_left -= work) < 0) throw _tooMuch;
  }

  void run(SvgElement root) {
    // The filter of the root is not applied.
    _steps.add(_Step(_Part.content, root, filter: ''));
    while (_steps.isNotEmpty) {
      final step = _steps.removeLast();
      switch (step.part) {
        case _Part.pattern:
          _drawWith(step, step.element.pattern, _Part.mask);
        case _Part.mask:
          _drawWith(step, step.element.mask, _Part.clip);
        case _Part.clip:
          _clip(step);
        case _Part.content:
          _draw(step);
        case _Part.leave:
          _active.remove(step.active);
      }
      // `vector_graphics_compiler` fails here.
      if (_references > _maxReferences) return;
    }
  }

  /// The elements with the reference [id].
  List<SvgElement> _elementsWith(String id) {
    final elements = _drawing._elements[id] ?? const [];
    if (elements.length > 1) _hadSameId = true;
    return elements;
  }

  /// Starts to draw [id] as a part of [step]. False when it is being drawn.
  bool _enter(_Step step, String id) {
    if (!_hadSameId) _references++;
    final active = (step.part, id);
    if (!_active.add(active)) return false;
    _steps.add(_Step(_Part.leave, step.element, active: active));
    return true;
  }

  /// Draws the pattern or mask [id] of an element, after the element.
  void _drawWith(_Step step, String? id, _Part next) {
    if (id != null) {
      _count(step.reads + 4 * step.draws);
      if (_enter(step, id)) {
        for (final element in _elementsWith(id)) {
          if (step.part == _Part.pattern) {
            _pixels += step.draws * element.pixels;
          }
          _steps.add(
            _Step(_Part.content, element, reads: step.reads, draws: step.draws),
          );
        }
      }
    }
    _steps.add(step.next(next));
  }

  void _clip(_Step step) {
    var draws = step.draws;
    if (step.element.clip case final id?) {
      final clip = _clips[id] ??= _readClips(_drawing._clips[id] ?? const []);
      _count(step.reads + clip.work * (step.reads + draws));
      // Draws the element for each of the paths.
      if (clip.paths > 1) draws *= clip.paths;
    }
    _steps.add(step.next(_Part.content, draws: draws));
  }

  void _draw(_Step step) {
    final element = step.element;
    // The filter of a `use` is that of its target.
    final own = element.kind == SvgKind.use ? null : element._filter;
    final layers = _drawing.layers[step.filter ?? own] ?? 1;
    final stops = step.stops + _stops(element._fill) + _stops(element._stroke);
    final reads = step.reads * layers;
    final draws = step.draws * layers;
    final characters = step.characters + element._characters;
    _count(
      reads *
              (element._visitWork(step.attributes, characters) +
                  element.segments) +
          draws * element._drawWork(stops),
    );
    switch (element.kind) {
      case SvgKind.shape || SvgKind.image || SvgKind.words:
        return;
      case SvgKind.use:
        final id = element.target!;
        if (_enter(step, id)) {
          for (final target in _elementsWith(id)) {
            _steps.add(
              _Step(
                _Part.content,
                target,
                attributes: element._attributes,
                characters: characters,
                stops: stops,
                reads: reads,
                draws: draws,
                filter: element._filter,
              ),
            );
          }
        }
      case SvgKind.group:
        for (final child in element.children.reversed) {
          _steps.add(
            _Step(
              _Part.pattern,
              child,
              attributes: element._attributes,
              characters: characters,
              stops: stops,
              reads: reads,
              draws: draws,
            ),
          );
        }
    }
  }

  /// The work of the [clips] with the same id, and the most paths of one.
  ({int work, int paths}) _readClips(List<List<SvgElement>> clips) {
    var work = 0;
    var paths = 0;
    for (final clip in clips.map(_readClip)) {
      if ((work += clip.work) > _left) throw _tooMuch;
      paths = math.max(paths, clip.paths);
    }
    return (work: work, paths: paths);
  }

  /// Counts the elements of a clip, and the paths that it makes of them: one
  /// more each time that the `clip-rule` changes.
  ({int work, int paths}) _readClip(List<SvgElement> elements) {
    var work = 0;
    var paths = 0;
    bool? isEvenOdd;
    final active = <String>{};
    // An element, or the reference of a `use` that ends.
    final steps = <Object>[...elements.reversed];
    var references = 0;
    while (steps.isNotEmpty) {
      final element = steps.removeLast();
      if (element is! SvgElement) {
        active.remove(element);
        continue;
      }
      if ((work += 1 + element.segments) > _left) throw _tooMuch;
      switch (element.kind) {
        case SvgKind.shape:
          if (element._isEvenOdd != isEvenOdd) {
            isEvenOdd = element._isEvenOdd;
            paths++;
          }
        case SvgKind.use:
          final id = element.target!;
          if (!_hadSameId && ++references > _maxReferences) break;
          if (active.add(id)) {
            steps
              ..add(id)
              ..addAll(_elementsWith(id));
          }
        case SvgKind.group:
          steps.addAll(element.children.reversed);
        case SvgKind.image || SvgKind.words:
      }
    }
    return (work: work, paths: paths);
  }

  /// The number of color stops of the gradient [id].
  int _stops(String? id) => _stopsOf[id] ?? 0;

  /// The most color stops that a gradient with each id has: its own, or those
  /// of the gradient that it refers to.
  late final Map<String?, int> _stopsOf = () {
    final gradients = <(String, SvgGradient)>[
      for (final MapEntry(:key, :value) in _drawing._gradients.entries)
        for (final gradient in value) (key, gradient),
    ]..sort((a, b) => b.$2.stops - a.$2.stops);
    final heirs = <String, List<String>>{};
    for (final (id, gradient) in gradients) {
      if (gradient._href case final href?) {
        (heirs['url($href)'] ??= []).add(id);
      }
    }
    final stops = <String?, int>{};
    for (final (id, gradient) in gradients) {
      final ids = [id];
      while (ids.isNotEmpty) {
        final id = ids.removeLast();
        if (stops.containsKey(id)) continue;
        stops[id] = gradient.stops;
        ids.addAll(heirs[id] ?? const []);
      }
    }
    return stops;
  }();
}
