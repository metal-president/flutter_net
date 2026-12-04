/// The parts of `net_cache` that need `dart:io`: [DiskStore], and
/// [NetCacheFiles.getFile] and [NetCacheFiles.download] for responses as
/// files. Not available on the web.
library;

export 'src/io/disk_store.dart' show DiskStore;
export 'src/io/files.dart' show CachedFile, DownloadProgress, NetCacheFiles;
