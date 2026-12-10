// A DiskStore in the directory given as the argument, driven by lines on
// stdin, for tests of two processes using one directory:
// - `write <id> <body>` stores an entry and prints `written` (or `error`
//   and the error);
// - `read <id>` prints the body of the entry, or `missing`;
// - `quit` closes the store.
// Prints `ready` once the store is open.
import 'dart:convert';
import 'dart:io';

import 'package:net_cache/io.dart';
import 'package:net_cache/net_cache.dart';

Future<void> main(List<String> args) async {
  final store = DiskStore(
    Directory(args.single),
    maxBytes: 1 << 20,
    flushDelay: Duration.zero,
  );
  await store.entries();
  stdout.writeln('ready');
  await for (final line
      in stdin.transform(utf8.decoder).transform(const LineSplitter())) {
    final parts = line.split(' ');
    switch (parts.first) {
      case 'write':
        final bytes = utf8.encode(parts[2]);
        final time = DateTime.utc(2026);
        final entry = CacheEntry(
          id: parts[1],
          key: 'https://example.com/${parts[1]}',
          url: Uri.parse('https://example.com/${parts[1]}'),
          statusCode: 200,
          headers: const {},
          requestTime: time,
          responseTime: time,
          storedAt: time,
          lastAccessedAt: time,
          size: bytes.length,
          digest: bytes.length.toRadixString(16).padLeft(16, '0'),
        );
        try {
          final writer = await store.openWrite(entry);
          writer.add(bytes);
          await writer.commit(entry);
          await store.flush();
          stdout.writeln('written');
        } on Object catch (error) {
          // The test fails with it, instead of waiting for a reply.
          stdout.writeln('error $error');
        }
      case 'read':
        final entry = await store.get(parts[1]);
        final read = entry == null ? null : await store.openRead(entry);
        if (read == null) {
          stdout.writeln('missing');
        } else {
          try {
            final body = await read.body.expand((c) => c).toList();
            stdout.writeln(utf8.decode(body));
          } on Object {
            stdout.writeln('missing');
          }
        }
      case 'quit':
        await store.close();
        exit(0);
    }
  }
}
