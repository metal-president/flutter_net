@TestOn('vm')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  // So that the tests of these files test what the README shows.
  for (final (file, start) in [
    ('size_limited_client.dart', 'class SizeLimitedClient'),
    ('web/reload_once.dart', '/// Loads the page again'),
  ]) {
    test('the README has the code of $file', () {
      final code = File('test/$file').readAsStringSync();
      // Git can change the ends of the lines on Windows.
      String lines(String text) => text.replaceAll('\r\n', '\n');
      expect(
        lines(File('README.md').readAsStringSync()),
        contains(lines(code.substring(code.indexOf(start)))),
      );
    });
  }
}
