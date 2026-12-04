import 'package:net_cache/net_cache.dart';
import 'package:net_cache/web.dart';

/// Creates the store of the default "disk" cache on the web, with
/// `webPersistentCache`: an [IndexedDbStore].
CacheStore createDiskStore({
  required int maxBytes,
  required int memoryBytes,
  required void Function(Object error, StackTrace stack) onError,
  String? directory,
}) => IndexedDbStore(name: 'net_image', maxBytes: maxBytes, onError: onError);

/// Whether disk stores are available.
const bool diskStoresAvailable = false;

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
