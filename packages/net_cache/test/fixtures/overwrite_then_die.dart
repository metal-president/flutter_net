// Stores a body under one id, writes the index, stores another body of the
// same size under the same id, prints "ready", and waits to be killed:
// like an app that ends before the index is written.
import 'dart:convert';
import 'dart:io';

import 'package:net_cache/io.dart';
import 'package:net_cache/net_cache.dart';
import 'package:net_cache/src/keys.dart';

Future<void> main(List<String> args) async {
  final store = DiskStore(
    Directory(args.single),
    maxBytes: 1 << 20,
    flushDelay: const Duration(hours: 1),
  );
  const key = 'https://example.com/a';
  Future<void> write(String etag, String body) async {
    final time = DateTime.now();
    final entry = CacheEntry(
      id: entryId(key, const {}),
      key: key,
      url: Uri.parse(key),
      statusCode: 200,
      headers: {'etag': etag},
      varyValues: const {},
      requestTime: time,
      responseTime: time,
      storedAt: time,
      lastAccessedAt: time,
    );
    final writer = await store.openWrite(entry);
    writer.add(utf8.encode(body));
    await writer.commit(entry.copyWith(size: body.length));
  }

  await write('"1"', 'old!');
  await store.flush();
  await write('"2"', 'new!');
  stdout.writeln('ready');
  await stdin.drain<void>();
}
