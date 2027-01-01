import 'package:net_cache/src/resuming.dart';
import 'package:test/test.dart';

/// For a test of an interrupted download that the cache continues, which it
/// does only in the tests of this package (see [debugContinuesDownloads]). Called
/// in the test, or in a `setUp`.
void continueDownloads() {
  debugContinuesDownloads = true;
  addTearDown(() => debugContinuesDownloads = false);
}
