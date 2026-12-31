// Random SVG files are parsed, or refused, in a short time, with little
// memory and a small result, and have no more dashes than the checks counted.
// "Random SVG files" in docs/development.md tells how to run many others.
@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:net_svg/net_svg.dart';
import 'package:net_svg/src/compile_svg.dart';
import 'package:net_svg/src/svg_dashes.dart';
import 'package:net_svg/src/svg_limits.dart';
import 'package:vector_graphics_compiler/vector_graphics_compiler.dart';
import 'package:xml/xml_events.dart';

import 'random_svg.dart';

const _svgs = int.fromEnvironment('svgs', defaultValue: 600);
const _seed = int.fromEnvironment('seed', defaultValue: 1);

void main() {
  test('random SVG files', () {
    var parsed = 0;
    for (var i = 0; i < _svgs; i++) {
      final seed = _seed * 1000000 + i;
      final svg = utf8.encode(RandomSvg(seed).next());
      final memory = ProcessInfo.maxRss;
      final watch = Stopwatch()..start();
      try {
        final compiled = _quietly(() => compileSvg(svg, const SvgTheme()));
        parsed++;
        expect(compiled.length, lessThan(16 << 20), reason: 'seed $seed');
      } on SvgFormatException {
        // Refused, or not an SVG that can be drawn.
      }
      expect(watch.elapsedMilliseconds, lessThan(4000), reason: 'seed $seed');
      final growth = ProcessInfo.maxRss - memory;
      expect(growth, lessThan(512 << 20), reason: 'seed $seed');
    }
    // Most are past the checks: the checks are not all that is tested.
    expect(parsed, greaterThan(_svgs ~/ 2));
  }, timeout: Timeout.none);

  test('random SVG files have no more dashes than counted', () {
    var compared = 0;
    var copied = true;
    for (var i = 0; i < _svgs; i++) {
      final seed = _seed * 1000000 + i;
      final svg = RandomSvg(seed).next();
      final int most;
      final int drawn;
      try {
        final dashed = checkSvgLimits(svg, const SvgTheme()).dashed;
        if (dashed == null) continue;
        // The parser reads all other values itself, in both copies.
        final elements = _elementsOf(svg);
        copied =
            copied &&
            '${_elementsOf(dashed.counted)}' == '$elements' &&
            '${_elementsOf(dashed.drawn)}' == '$elements';
        checkDashes(dashed, const SvgTheme());
        final counted = countAllDashes(dashed, const SvgTheme()).dashes;
        // The copy without dashes has the other commands of the lines.
        most = _strokeCommands(dashed.counted) + counted.ceil();
        drawn = _strokeCommands(svg);
      } on Object {
        // Refused, or not an SVG that can be drawn.
        continue;
      }
      compared++;
      expect(copied, isTrue, reason: 'seed $seed');
      expect(drawn, lessThanOrEqualTo(most), reason: 'seed $seed');
    }
    expect(compared, greaterThan(_svgs ~/ 50));
  }, timeout: Timeout.none);
}

/// The elements of [svg] with their attributes, but for those that
/// [checkSvgLimits] writes. A `style` is a list of attributes.
List<(String, List<(String, String)>)> _elementsOf(String svg) => [
  for (final event in parseEvents(svg))
    if (event is XmlStartElementEvent)
      (
        event.name,
        [
          for (final attribute in event.attributes)
            if (attribute.localName == 'style')
              for (final part in attribute.value.split(';'))
                (part.split(':').first.trim(), part)
            else
              (attribute.localName, attribute.value),
        ].where((attribute) => !_written.contains(attribute.$1)).toList(),
      ),
];

const _written = {'stroke-dasharray', 'stroke-miterlimit'};

/// The commands of all lines that `flutter_svg` draws for [svg]. Each dash
/// is one or two of them.
int _strokeCommands(String svg) {
  final drawing = _quietly(() => parseWithoutOptimizers(svg));
  var commands = 0;
  for (final command in drawing.commands) {
    if (command.type != DrawCommandType.path) continue;
    if (drawing.paints[command.paintId!].stroke == null) continue;
    commands += drawing.paths[command.objectId!].commands.length;
  }
  return commands;
}

/// Without the messages about what is not supported.
T _quietly<T>(T Function() run) =>
    runZoned(run, zoneSpecification: ZoneSpecification(print: (_, _, _, _) {}));
