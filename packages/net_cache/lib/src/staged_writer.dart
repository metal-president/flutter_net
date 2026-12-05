import 'package:meta/meta.dart';

import 'store.dart';

/// A [CacheWriter] that can finish writing its files before it is
/// committed (or aborted, or kept as a partial body).
///
/// A store that limits the files it keeps open may wait for one before
/// the bytes are written. The cache calls [finishWriting] before it takes
/// its write lock, so that a commit under the lock never waits for a file
/// that another write holds until it gets the lock.
@internal
abstract interface class StagedCacheWriter implements CacheWriter {
  /// Completes once the bytes added so far are written and the writer is
  /// ready to commit. Errors are reported by the commit. Can be called
  /// more than once; no bytes may be added after it.
  Future<void> finishWriting();
}

/// Calls [StagedCacheWriter.finishWriting] when [writer] is one.
@internal
Future<void> finishWriting(CacheWriter writer) async {
  if (writer is StagedCacheWriter) await writer.finishWriting();
}
