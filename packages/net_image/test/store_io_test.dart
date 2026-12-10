@TestOn('vm')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:net_cache/testing.dart';
import 'package:net_image/net_image.dart';
import 'package:net_image/src/global.dart';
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
        onError: (error, _, {required usingMemory}) => fail('$error'),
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

  test('what the disk store of the default cache reports is logged as an '
      'error of the store, which goes on using its directory', () async {
    if (Platform.isWindows) return;
    final root = await Directory.systemTemp.createTemp('net_image_store');
    final logs = <NetLogRecord>[];
    NetImage.configure(
      cacheDirectory: root.path,
      client: MockClient(
        (request) async => http.Response(
          'image',
          200,
          headers: {'cache-control': 'max-age=600'},
        ),
      ),
      onLog: logs.add,
    );
    addTearDown(() async {
      await NetImageGlobals.reset();
      NetImage.resetConfiguration();
      root.deleteSync(recursive: true);
    });
    expect(await NetImage.prefetch('https://example.com/a.png'), isTrue);
    await NetImageGlobals.diskCache.flush();
    // The store cannot read its owner file, and so cannot tell whose the
    // directory is: the flush that it starts by itself fails, and the
    // store reports that. It does not leave the directory.
    final owner = '${root.path}/owner';
    final token = File(owner).readAsStringSync();
    File(owner).deleteSync();
    Directory(owner).createSync();
    expect(await NetImage.prefetch('https://example.com/b.png'), isTrue);
    final watch = Stopwatch()..start();
    while (logs.isEmpty && watch.elapsed < const Duration(seconds: 10)) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    expect(logs.map((log) => (log.level, log.package, log.message)), [
      (
        LogLevel.warning,
        'net_image',
        'The image disk cache reported an error.',
      ),
    ]);
    expect(logs.single.error, isA<FileSystemException>());
    Directory(owner).deleteSync();
    File(owner).writeAsStringSync(token);
    expect(await storeUsesDisk(NetImageGlobals.diskCache.store), isTrue);
  });

  test('a disk store of the default cache that cannot use its directory '
      'is logged as working in memory', () async {
    final root = await Directory.systemTemp.createTemp('net_image_store');
    final logs = <NetLogRecord>[];
    // No directory can be made under a file.
    final file = File('${root.path}${Platform.pathSeparator}file')
      ..writeAsStringSync('x');
    NetImage.configure(
      cacheDirectory: '${file.path}${Platform.pathSeparator}cache',
      client: MockClient(
        (request) async => http.Response(
          'image',
          200,
          headers: {'cache-control': 'max-age=600'},
        ),
      ),
      onLog: logs.add,
    );
    addTearDown(() async {
      await NetImageGlobals.reset();
      NetImage.resetConfiguration();
      root.deleteSync(recursive: true);
    });
    expect(await NetImage.prefetch('https://example.com/a.png'), isTrue);
    expect(logs.map((log) => (log.level, log.package, log.message)), [
      (
        LogLevel.warning,
        'net_image',
        'The image disk cache is not available; using memory.',
      ),
    ]);
    expect(await storeUsesDisk(NetImageGlobals.diskCache.store), isFalse);
  });

  test('a default cache whose directory cannot be found is logged as '
      'working in memory', () async {
    // No directory is configured, and a test has no plugin that knows the
    // cache directory of the application.
    final logs = <NetLogRecord>[];
    NetImage.configure(
      client: MockClient(
        (request) async => http.Response(
          'image',
          200,
          headers: {'cache-control': 'max-age=600'},
        ),
      ),
      onLog: logs.add,
    );
    addTearDown(() async {
      await NetImageGlobals.reset();
      NetImage.resetConfiguration();
    });
    expect(await NetImage.prefetch('https://example.com/a.png'), isTrue);
    expect(logs.map((log) => (log.level, log.package, log.message)), [
      (
        LogLevel.warning,
        'net_image',
        'The image disk cache is not available; using memory.',
      ),
    ]);
    expect(await storeUsesDisk(NetImageGlobals.diskCache.store), isFalse);
  });
}
