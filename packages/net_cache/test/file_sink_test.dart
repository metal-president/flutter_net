@TestOn('vm')
library;

import 'dart:io';

import 'package:net_cache/src/io/file_sink.dart';
import 'package:test/test.dart';

void main() {
  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('net_cache_file_sink');
  });

  tearDown(() => root.delete(recursive: true));

  test('a file that fails to open before its first bytes gives the error '
      'to close, not to the zone', () async {
    final sink = openFileSink(File('${root.path}/missing/file.part'));
    // The file's open fails meanwhile.
    await Future<void>.delayed(const Duration(milliseconds: 50));
    sink.add([1, 2, 3]);
    await expectLater(
      closeFileSink(sink),
      throwsA(isA<PathNotFoundException>()),
    );
  });

  test(
    'a file that fails to open, without bytes, gives the error to close',
    () async {
      final sink = openFileSink(File('${root.path}/missing/file.part'));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await expectLater(
        closeFileSink(sink),
        throwsA(isA<PathNotFoundException>()),
      );
    },
  );

  test('the bytes added are written', () async {
    final file = File('${root.path}/file');
    final sink = openFileSink(file);
    await Future<void>.delayed(const Duration(milliseconds: 10));
    sink
      ..add([1, 2])
      ..add([3]);
    await closeFileSink(sink);
    expect(await file.readAsBytes(), [1, 2, 3]);
  });
}
