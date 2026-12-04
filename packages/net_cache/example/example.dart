import 'dart:io';

import 'package:net_cache/io.dart';
import 'package:net_cache/net_cache.dart';

/// Downloads a URL twice: the second time the response comes from the
/// cache on disk (or is revalidated, depending on the server's headers).
Future<void> main(List<String> args) async {
  final url = Uri.parse(
    args.isEmpty ? 'https://httpbin.org/cache/60' : args.first,
  );
  final cache = NetCache(
    store: DiskStore(
      Directory('${Directory.systemTemp.path}/net_cache_example'),
      maxBytes: 50 * 1024 * 1024,
    ),
  );
  try {
    for (var i = 0; i < 2; i++) {
      final response = await cache.get(url);
      final info = response.cacheInfo;
      stdout.writeln(
        'HTTP ${response.statusCode}, ${response.bodyBytes.length} bytes, '
        'source: ${info.source.name}, fresh until: ${info.freshUntil}',
      );
    }
    stdout.writeln('Stored: ${await cache.count()} entries');
  } finally {
    await cache.close();
  }
}
