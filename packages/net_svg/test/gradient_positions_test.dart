import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_svg/flutter_svg.dart' show BytesLoader, vg;
import 'package:flutter_test/flutter_test.dart';
import 'package:net_svg/src/svg_output.dart';
import 'package:vector_graphics_codec/vector_graphics_codec.dart';

/// The positions of a gradient are the only numbers that are not refused when
/// they are too large, or not a number: good SVG files have such ones. Then
/// the gradient is not seen, or the SVG fails, but it does not take longer.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const codec = VectorGraphicsCodec();
  const side = 100.0;
  final colors = Int32List.fromList([0xffff0000, 0xff00ff00, 0xff0000ff]);
  final identity = Float64List.fromList([
    for (var i = 0; i < 16; i++) i % 5 == 0 ? 1 : 0,
  ]);
  Float32List offsets(double at) => Float32List.fromList([0, at, 1]);

  final gradients = <String, int Function(VectorGraphicsBuffer, double)>{
    for (final (index, name) in ['start', 'end', 'offset'].indexed)
      'linear gradient with the $name': (buffer, number) =>
          codec.writeLinearGradient(
            buffer,
            fromX: index == 0 ? number : 0,
            fromY: 0,
            toX: index == 1 ? number : side,
            toY: side,
            colors: colors,
            offsets: offsets(index == 2 ? number : .5),
            tileMode: 1,
          ),
    for (final (index, name) in [
      'center',
      'radius',
      'focal point',
      'offset',
      'transform',
    ].indexed)
      'radial gradient with the $name': (buffer, number) =>
          codec.writeRadialGradient(
            buffer,
            centerX: index == 0 ? number : 50,
            centerY: 50,
            radius: index == 1 ? number : 50,
            focalX: index == 2 ? number : null,
            focalY: index == 2 ? 20 : null,
            colors: colors,
            offsets: offsets(index == 3 ? number : .5),
            transform: index == 4
                ? (Float64List.fromList(identity)..[0] = number)
                : null,
            tileMode: 1,
          ),
  };

  for (final MapEntry(key: name, value: write) in gradients.entries) {
    for (final number in [
      double.nan,
      double.infinity,
      double.negativeInfinity,
      3e38,
      -1e30,
      1e-38,
      0.0,
    ]) {
      test('a $name $number', timeout: _timeout, () async {
        final buffer = VectorGraphicsBuffer();
        codec.writeSize(buffer, side, side);
        final shader = write(buffer, number);
        final fill = codec.writeFill(buffer, 0xff000000, 0, shader);
        final line = codec.writeStroke(
          buffer,
          0xff000000,
          0,
          0,
          0,
          4,
          9,
          shader,
        );
        final green = codec.writeFill(buffer, 0xff00ff00, 0);
        final all = _rect(codec, buffer, 0, 0, side, side);
        final middle = _rect(codec, buffer, 40, 40, 20, 20);
        codec
          ..writeDrawPath(buffer, all, fill, null)
          ..writeDrawPath(buffer, all, line, null)
          ..writeDrawPath(buffer, middle, green, null);
        final bytes = Uint8List.sublistView(buffer.done());
        countOutput(bytes);

        // A debug build and CanvasKit do not take all of them.
        final errors = <Object>[];
        final picture = await runZonedGuarded(() async {
          try {
            return (await vg.loadPicture(_Bytes(bytes), null)).picture;
          } on Object catch (error) {
            errors.add(error);
            return null;
          }
        }, (error, _) => errors.add(error));
        if (number > 0 && number.isFinite) expect(errors, isEmpty);
        if (picture == null) return;
        final image = await picture.toImage(1000, 1000);
        final pixels = (await image.toByteData())!;
        expect(pixels.getUint32((50 * 1000 + 50) * 4), 0x00ff00ff);
        image.dispose();
        picture.dispose();
      });
    }
  }
}

/// Much more than any of them takes.
const _timeout = Timeout(Duration(seconds: 10));

int _rect(
  VectorGraphicsCodec codec,
  VectorGraphicsBuffer buffer,
  double x,
  double y,
  double width,
  double height,
) => codec.writePath(
  buffer,
  Uint8List.fromList([
    ControlPointTypes.moveTo,
    for (var i = 0; i < 3; i++) ControlPointTypes.lineTo,
    ControlPointTypes.close,
  ]),
  Float32List.fromList([
    x, y, x + width, y, x + width, y + height, x, y + height, //
  ]),
  0,
);

class _Bytes extends BytesLoader {
  const _Bytes(this.bytes);

  final Uint8List bytes;

  @override
  Future<ByteData> loadBytes(BuildContext? context) =>
      SynchronousFuture(ByteData.sublistView(bytes));
}
