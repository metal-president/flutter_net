// Run by switches_io_test.dart, with assertions and, as an app in release
// mode is, without.
import 'package:net_cache/src/resuming.dart';

void main() {
  debugContinuesDownloads = true;
  // ignore: avoid_print
  print('continues: $continuesDownloads');
}
