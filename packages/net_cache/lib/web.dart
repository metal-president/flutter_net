/// A persistent store for the web: [IndexedDbStore] keeps the cache in the
/// browser's IndexedDB, so that it survives reloads.
///
/// ```dart
/// final cache = NetCache(store: IndexedDbStore(maxBytes: 50 * 1024 * 1024));
/// ```
///
/// For the web only (JavaScript and WebAssembly); use `DiskStore` from
/// `package:net_cache/io.dart` on other platforms.
library;

export 'src/web/indexed_db_store.dart' show IndexedDbStore;
