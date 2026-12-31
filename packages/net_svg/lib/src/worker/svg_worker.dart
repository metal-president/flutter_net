// The web worker that compiles SVG files. After a change here, in the code
// that it imports or in the versions in `pubspec.lock`, compile it again with
// `tool/build_svg_worker.dart` (in the root of the repository).
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:vector_graphics_compiler/vector_graphics_compiler.dart';
import 'package:web/web.dart';

import '../compile_svg.dart';
import '../svg_exception.dart';
import 'worker_version.dart';

void main() {
  final scope = globalContext as DedicatedWorkerGlobalScope;
  scope.onmessage = ((MessageEvent event) {
    final [bytes, color, fontSize, xHeight] =
        (event.data! as JSArray<JSAny>).toDart;
    final theme = SvgTheme(
      currentColor: Color((color as JSNumber).toDartInt),
      fontSize: (fontSize as JSNumber).toDartDouble,
      xHeight: (xHeight as JSNumber).toDartDouble,
    );
    try {
      final compiled = compileSvg(
        (bytes as JSArrayBuffer).toDart.asUint8List(),
        theme,
        // The page gets it at once, before the result.
        onChecked: (needs) =>
            scope.postMessage([needs.memory.toJS, needs.work.toJS].toJS),
      );
      // Moves the result to the page.
      final result = Uint8List.fromList(compiled).buffer.toJS;
      scope.postMessage(result, <JSObject>[result].toJS);
    } on SvgFormatException catch (error) {
      scope.postMessage(error.message.toJS);
    } on Object catch (error) {
      scope.postMessage('$error'.toJS);
    }
  }).toJS;
  // Tells the page that it runs.
  scope.postMessage(workerVersion.toJS);
}
