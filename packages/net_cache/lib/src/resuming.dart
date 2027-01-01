import 'package:meta/meta.dart';

/// Has the cache keep the received part of an interrupted download, and
/// continue it at the next request: for the tests of this package of the code
/// that does it.
@internal
@visibleForTesting
bool debugContinuesDownloads = false;

/// Whether the cache does that: no (see `ResumeOptions`), but with
/// [debugContinuesDownloads], where assertions are checked. The one place that
/// decides it, for each store and each cache.
@internal
bool get continuesDownloads {
  var continues = false;
  assert(() {
    continues = debugContinuesDownloads;
    return true;
  }(), '');
  return continues;
}
