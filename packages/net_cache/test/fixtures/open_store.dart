// Opens a DiskStore in the directory given as the argument and prints
// "opened", or "locked" when a store of another process holds it.
import 'dart:io';

import 'package:net_cache/io.dart';
import 'package:net_cache/net_cache.dart';

Future<void> main(List<String> args) async {
  final store = DiskStore(Directory(args.single), maxBytes: 1 << 20);
  try {
    await store.entries();
    stdout.writeln('opened');
  } on NetCacheStoreLockedException {
    stdout.writeln('locked');
  } finally {
    await store.close();
  }
}
