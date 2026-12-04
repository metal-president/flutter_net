/// A local HTTP proxy that lets video and audio players load media through
/// a `NetCache`: [NetCacheProxy]. Needs `dart:io`, so not available on the
/// web.
library;

export 'src/io/proxy.dart' show NetCacheProxy;
