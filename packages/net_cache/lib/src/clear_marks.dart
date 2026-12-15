/// A store that marks, on its storage, a removal of the cache that is not
/// written there yet (`CacheStore.beforeClear` sets the mark), so that
/// the next start removes that scope again: `DiskStore`. Not part of the
/// API: behind a store of your own that wraps such a store, the mark
/// stays until the next start, which removes that scope again.
abstract interface class ClearMarks {
  /// Tells the store that every removal of the cache that set the mark has
  /// ended, that the cache had the store write it, and that the cache keeps
  /// nothing that it could not remove: the mark goes once the store has
  /// written and synced its index, and removed what it was told to remove
  /// again. A later `beforeClear` sets it again.
  Future<void> clearsDone();
}
