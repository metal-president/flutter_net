import 'package:net_cache/net_cache.dart';
import 'package:net_cache/web.dart';

/// Creates the store of the default "disk" cache on the web, with
/// `webPersistentCache`: an [IndexedDbStore]. [onError] receives what the
/// store reports, and whether the store works in memory then.
CacheStore createDiskStore({
  required int maxBytes,
  required int memoryBytes,
  required DiskStoreErrorHandler onError,
  String? directory,
}) {
  late final IndexedDbStore store;
  return store = IndexedDbStore(
    name: 'net_image',
    maxBytes: maxBytes,
    // A store that falls back has done so when it reports that. (The
    // tests cover that case alone: a store that reports while it goes on
    // using its database needs a damaged database, which a test of this
    // package cannot make without writing to IndexedDB itself. The same
    // choice is tested with the disk store: see store_io.dart.)
    onError: (error, stack) =>
        onError(error, stack, usingMemory: store.isUsingMemoryFallback),
  );
}

/// Receives an error that the store of the default disk cache reports;
/// [usingMemory] tells whether the store works in memory (it could not
/// use its database).
typedef DiskStoreErrorHandler = void Function(
  Object error,
  StackTrace stack, {
  required bool usingMemory,
});

/// Whether disk stores are available.
const bool diskStoresAvailable = false;

/// Whether [a] and [b] keep their entries in the same directory: never on
/// the web, which has none (two stores of one IndexedDB database can be
/// open at once).
bool sameDiskDirectory(CacheStore a, CacheStore b) => false;

/// Whether [store] keeps its entries on disk: an [IndexedDbStore] that
/// could open its database.
Future<bool> storeUsesDisk(CacheStore store) async {
  if (store is! IndexedDbStore) return false;
  try {
    return await store.isAvailable();
  } on Object {
    // Closed, for example.
    return false;
  }
}
