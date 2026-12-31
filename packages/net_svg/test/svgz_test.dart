// The sizes that compressed SVG files state, which can be wrong.
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:net_svg/net_svg.dart';
import 'package:net_svg/src/gunzip.dart';
import 'package:net_svg/src/gzip_size.dart';
import 'package:net_svg/src/svg_needs.dart';
import 'package:net_svg/src/svg_queue.dart';
import 'package:net_svg/src/svg_refusals.dart';

/// The CRC-32 of [bytes].
int _crc(List<int> bytes) {
  var crc = 0xffffffff;
  for (final byte in bytes) {
    crc ^= byte;
    for (var i = 0; i < 8; i++) {
      crc = crc.isOdd ? (crc >>> 1) ^ 0xedb88320 : crc >>> 1;
    }
  }
  return crc ^ 0xffffffff;
}

/// [body] as a gzip file. It is not made smaller: that works on the web too.
Uint8List _gzip(List<int> body) {
  final file = BytesBuilder()..add([0x1f, 0x8b, 8, 0, 0, 0, 0, 0, 0, 3]);
  const most = 0xffff;
  for (var start = 0; start == 0 || start < body.length; start += most) {
    final end = math.min(start + most, body.length);
    final length = end - start;
    file
      ..addByte(end == body.length ? 1 : 0)
      ..add([length & 0xff, length >> 8, ~length & 0xff, ~length >> 8 & 0xff])
      ..add(body.sublist(start, end));
  }
  final end = ByteData(8)
    ..setUint32(0, _crc(body), Endian.little)
    ..setUint32(4, body.length, Endian.little);
  file.add(end.buffer.asUint8List());
  return file.takeBytes();
}

/// A copy of the gzip [file] that states [size].
Uint8List _stating(int size, Uint8List file) {
  final copy = Uint8List.fromList(file);
  ByteData.sublistView(copy).setUint32(copy.length - 4, size, Endian.little);
  return copy;
}

Uint8List _svg(int size) {
  const start = '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 9 9">';
  const end = '<path d="M0 0h9v9z"/></svg>';
  final rest = size - start.length - end.length;
  return utf8.encode('$start${' ' * rest}$end');
}

const _wrong = 'does not have the size that it states';

Matcher _failsWith(Matcher message) => throwsA(
  isA<SvgFormatException>().having((e) => e.message, 'message', message),
);

void main() {
  tearDown(() {
    debugCompileAway = false;
    svgRefusals = SvgRefusals();
  });

  final small = _svg(1000);
  final large = _svg(10000000);
  final smallFile = _gzip(small);
  final largeFile = _gzip(large);

  for (final (name, body, file) in [
    ('small', small, smallFile),
    ('large', large, largeFile),
  ]) {
    test('a $name one is parsed when it states its size', () async {
      expect(statedSize(file), body.length);
      expect(await gunzip(file, body.length), body);
      (await svgFormat.parse(file)).dispose();
      // Not one byte more or less.
      for (final size in [0, 1, body.length - 1, body.length + 1]) {
        await expectLater(gunzip(file, size), _failsWith(contains(_wrong)));
      }
    });

    for (final (what, size) in [
      ('nothing', 0),
      ('100 bytes', 100),
      ('one byte less', body.length - 1),
      ('one byte more', body.length + 1),
      ('4 GB', 0xffffffff),
    ]) {
      test('a $name one that states $what fails', () async {
        debugCompileAway = true;
        await expectLater(
          svgFormat.parse(_stating(size, file)),
          _failsWith(
            // Decompressors compare the size too, at the end.
            size == 0xffffffff
                ? contains('more than maxBytes')
                : anyOf(contains(_wrong), contains('is damaged')),
          ),
        );
        // The next ones do not wait for it, and it takes nothing from them.
        while (debugFreePlaces < 2) {
          await Future<void>.delayed(const Duration(milliseconds: 1));
        }
        expect(svgNeeds.memory, 0);
      });
    }
  }

  test('one that has more than it states is not read to its end', () async {
    // What comes later is damaged, and nobody sees it.
    final file = _stating(1000, largeFile)..fillRange(5000000, 6000000, 0xff);
    await expectLater(gunzip(file, 1000), _failsWith(contains(_wrong)));
    await expectLater(
      gunzip(file, large.length),
      _failsWith(contains('is damaged')),
    );
  });

  test('two files in one fail', () async {
    for (final file in [
      [...smallFile, ...smallFile],
      [...largeFile, ...smallFile],
      [...smallFile, ...largeFile],
      [...smallFile, ..._stating(2 * small.length, smallFile)],
    ]) {
      await expectLater(
        svgFormat.parse(Uint8List.fromList(file)),
        throwsA(isA<SvgFormatException>()),
      );
    }
  });

  test('one that is cut off fails', () async {
    final file = smallFile;
    for (var length = 2; length < file.length; length++) {
      await expectLater(
        svgFormat.parse(Uint8List.sublistView(file, 0, length)),
        throwsA(isA<SvgFormatException>()),
        reason: '$length of ${file.length} bytes',
      );
    }
  });

  test('one with other data behind it fails', () async {
    final size = Uint8List(4)
      ..buffer.asByteData().setUint32(0, small.length, Endian.little);
    for (final other in [
      [0],
      [1, 2, 3, 4],
      List.filled(1000, 0),
      // The size at its end is right.
      size,
      [1, 2, 3, 4, ...size],
    ]) {
      await expectLater(
        svgFormat.parse(Uint8List.fromList([...smallFile, ...other])),
        throwsA(isA<SvgFormatException>()),
        reason: '${other.length} bytes',
      );
    }
  });
}
