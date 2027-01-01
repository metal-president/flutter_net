// Credentials in another header, with a DiskStore: see
// readme_another_header.dart.
@TestOn('vm')
library;

import 'dart:io';

import 'package:net_cache/io.dart';
import 'package:test/test.dart';

import 'readme_another_header.dart';

/// Deletes [entity]. (On Windows, a file can stay open for a moment after the
/// cache has closed.)
Future<void> _delete(FileSystemEntity entity) async {
  for (var i = 0; entity.existsSync(); i++) {
    try {
      entity.deleteSync(recursive: true);
    } on FileSystemException {
      if (i == 50) rethrow;
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
  }
}

void main() {
  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('net_cache_test');
  });

  tearDown(() => _delete(root));

  Directory at(String directory) => Directory('${root.path}/$directory');

  testAnotherHeader(
    'DiskStore',
    (directory) => DiskStore(at(directory), maxBytes: 1 << 20),
    (directory) => _delete(at(directory)),
  );
}
