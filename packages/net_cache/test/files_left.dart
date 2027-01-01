// What is left in the directory of a store, for the tests of every OS.
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

/// The files below [directory] that hold [text]. Not the lock file, which
/// holds none, and which Windows does not let another handle read while the
/// store holds its lock.
List<String> filesHolding(Directory directory, String text) => [
  for (final file in directory.listSync(recursive: true).whereType<File>())
    if (file.uri.pathSegments.last != 'lock' &&
        latin1.decode(file.readAsBytesSync()).contains(text))
      file.path,
];

/// Waits until [files] finds none, for files that are deleted in the
/// background. Calls [flush] before each look, which tries a delete that
/// failed again. Fails when a file stays.
Future<void> untilGone(
  List<String> Function() files, {
  required Future<void> Function() flush,
}) async {
  final waited = Stopwatch()..start();
  while (true) {
    await flush();
    Object left;
    try {
      final found = files();
      if (found.isEmpty) return;
      left = found;
    } on FileSystemException catch (error) {
      // One of them went between the list and the look at it.
      left = error;
    }
    if (waited.elapsed > const Duration(seconds: 10)) fail('Left: $left');
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}
