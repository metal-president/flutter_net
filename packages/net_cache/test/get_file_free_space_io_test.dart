// What the README says of freeing space while the app still uses files
// that getFile returned: removeWhere frees it and keeps those files until
// they are released; while the store is within its limits, trim frees
// nothing of what was used within maxUnusedAge.
@TestOn('vm')
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:net_cache/io.dart';
import 'package:net_cache/net_cache.dart';
import 'package:test/test.dart';

void main() {
  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('net_cache_free_space');
  });

  tearDown(() async {
    try {
      await root.delete(recursive: true);
    } on FileSystemException {
      // Already gone.
    }
  });

  NetCache cache() {
    final cache = NetCache(
      store: DiskStore(
        Directory('${root.path}${Platform.pathSeparator}cache'),
        maxBytes: 64 << 20,
      ),
      client: MockClient(
        (request) async => http.Response.bytes(
          Uint8List(1 << 20),
          200,
          headers: {
            'cache-control': 'max-age=3600',
            'content-type': 'video/mp4',
          },
          request: request,
        ),
      ),
      memoryMaxBytes: 0,
      logLevel: LogLevel.none,
    );
    addTearDown(cache.close);
    return cache;
  }

  test('removeWhere frees the space of the store and keeps a file that '
      'getFile returned until it is released', () async {
    final c = cache();
    final returned = await c.getFile(Uri.parse('https://example.com/a'));
    for (var i = 0; i < 3; i++) {
      await c.get(Uri.parse('https://example.com/$i'));
    }
    await c.flush();
    expect(await c.totalBytes(), 4 << 20);
    await c.removeWhere((entry) => true);
    await c.flush();
    expect(await c.totalBytes(), 0);
    expect(returned.file.existsSync(), isTrue);
    returned.release();
    await c.flush();
    expect(returned.file.existsSync(), isFalse);
  });

  test('trim frees nothing while the store is within its limits and its '
      'entries were used within maxUnusedAge', () async {
    final c = cache();
    final returned = await c.getFile(Uri.parse('https://example.com/a'));
    for (var i = 0; i < 3; i++) {
      await c.get(Uri.parse('https://example.com/$i'));
    }
    await c.flush();
    await c.trim();
    expect(await c.totalBytes(), 4 << 20);
    returned.release();
  });
}
