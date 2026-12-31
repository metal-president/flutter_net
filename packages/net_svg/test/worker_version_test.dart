@TestOn('vm')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:net_svg/src/worker/worker_version.dart';

void main() {
  // So that a page never takes a worker of another version for its own.
  test('the worker has the version of the package', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    expect(pubspec, contains('\nversion: $workerVersion\n'));
    // `tool/build_svg_worker.dart` compiles it again.
    final script = File('lib/src/worker/svg_worker.js').readAsStringSync();
    expect(script, contains('postMessage("$workerVersion")'));
  });
}
