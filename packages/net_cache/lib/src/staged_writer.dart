import 'package:meta/meta.dart';

import 'cache_entry.dart';
import 'store.dart';

/// A [CacheWriter] that can finish writing its files before it is
/// committed (or aborted, or kept as a partial body).
///
/// A store that limits the files it keeps open may wait for one before
/// the bytes are written. The cache calls [finishWriting] (or
/// [prepareCommit], which also makes the files of the entry ready) before
/// it takes its write lock, so that a commit under the lock never waits for
/// a file that another write holds until it gets the lock.
@internal
abstract interface class StagedCacheWriter implements CacheWriter {
  /// Completes once the bytes added so far are written and the writer is
  /// ready to commit. Errors are reported by the commit. Can be called
  /// more than once; no bytes may be added after it.
  Future<void> finishWriting();

  /// Finishes writing (see [finishWriting]) and makes the files of [entry]
  /// ready, so that the commit of the same entry, which the cache does
  /// under its write lock, only has to record it. Errors are reported by
  /// the commit. The commit may be given [entry] with another eviction
  /// time; the writer may also be aborted instead.
  Future<void> prepareCommit(CacheEntry entry);
}

/// Calls [StagedCacheWriter.finishWriting] when [writer] is one.
@internal
Future<void> finishWriting(CacheWriter writer) async {
  if (writer is StagedCacheWriter) await writer.finishWriting();
}

/// Calls [StagedCacheWriter.prepareCommit] when [writer] is one.
@internal
Future<void> prepareCommit(CacheWriter writer, CacheEntry entry) async {
  if (writer is StagedCacheWriter) await writer.prepareCommit(entry);
}
