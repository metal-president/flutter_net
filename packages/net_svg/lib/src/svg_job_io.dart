import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:vector_graphics_compiler/vector_graphics_compiler.dart'
    show SvgTheme;

import 'compile_svg.dart';
import 'svg_limits.dart';
import 'svg_output.dart';

/// The memory that the app uses, in bytes, or 0 when it is not known.
int memoryInUse() {
  try {
    return ProcessInfo.currentRss;
  } on Object {
    return 0;
  }
}

/// An SVG that is compiled in another isolate.
class SvgJob {
  SvgJob._(this._isolate, this.result);

  /// Starts to compile [bytes]. Calls [onChecked] with about what the SVG
  /// needs, before it is parsed.
  static Future<SvgJob> start(
    Uint8List bytes,
    SvgTheme theme,
    void Function(SvgNeeds needs) onChecked, {
    bool isTrusted = false,
  }) async {
    final port = ReceivePort();
    final result = _resultOf(port, onChecked);
    try {
      final isolate = await Isolate.spawn(
        _compile,
        (port.sendPort, bytes, theme, isTrusted),
        onError: port.sendPort,
        onExit: port.sendPort,
        debugName: 'net_svg',
      );
      return SvgJob._(isolate, result);
    } on Object {
      result.ignore();
      port.close();
      rethrow;
    }
  }

  final Isolate _isolate;

  /// The compiled SVG or an error, or null when it ended without them.
  final Future<SvgOutput?> result;

  /// Ends the isolate, also in the middle of a loop.
  void stop() => _isolate.kill(priority: Isolate.immediate);

  static Future<SvgOutput?> _resultOf(
    ReceivePort port,
    void Function(SvgNeeds needs) onChecked,
  ) async {
    await for (final message in port) {
      switch (message) {
        case final SvgNeeds needs:
          onChecked(needs);
        case final SvgOutput output:
          return output;
        case (final Object error, final StackTrace stackTrace):
          Error.throwWithStackTrace(error, stackTrace);
        // From `onError`: an error that cannot be sent as it is.
        case [final String error, final String? stackTrace]:
          throw RemoteError(error, stackTrace ?? '');
        default:
          return null;
      }
    }
    return null;
  }

  static void _compile((SendPort, Uint8List, SvgTheme, bool) job) {
    final (port, bytes, theme, isTrusted) = job;
    Object result;
    try {
      // Without what the parser prints: it can have values of the SVG, which
      // do not belong in the log of a release build.
      result = runZoned(
        // Counted here too, so that the app can draw frames meanwhile.
        () => countOutput(
          compileSvg(bytes, theme, onChecked: port.send),
          isTrusted: isTrusted,
        ),
        zoneSpecification: ZoneSpecification(print: (_, _, _, _) {}),
      );
    } on Object catch (error, stackTrace) {
      result = (error, stackTrace);
    }
    Isolate.exit(port, result);
  }
}
