// Opens a DiskStore in the directory given as the argument, prints
// "ready", and keeps the store open until stdin closes.
import 'dart:convert';
import 'dart:io';

import 'package:net_cache/io.dart';

Future<void> main(List<String> args) async {
  final store = DiskStore(Directory(args.single), maxBytes: 1 << 20);
  await store.entries();
  stdout.writeln('ready');
  await stdin.transform(utf8.decoder).drain<void>();
  await store.close();
}
