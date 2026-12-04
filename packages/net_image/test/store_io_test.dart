@TestOn('vm')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:net_cache/testing.dart';
import 'package:net_image/src/store_io.dart';

void main() {
  test('the default disk store keeps partial bodies and conforms', () async {
    final root = await Directory.systemTemp.createTemp('net_image_store');
    addTearDown(() => root.delete(recursive: true));
    var counter = 0;
    final report = await checkStoreConformance(
      () => createDiskStore(
        maxBytes: 1 << 20,
        memoryBytes: 1 << 20,
        onError: (error, _) => fail('$error'),
        directory: '${root.path}/${counter++}',
      ),
    );
    expect(report.failures, isEmpty, reason: '$report');
    expect(
      report.skipped.map((s) => s.reason),
      isNot(contains(contains('partial'))),
      reason: '$report',
    );
  });
}
