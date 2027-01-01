/// An HTTP cache for `package:http` clients that follows RFC 9111.
///
/// Create a [NetCache] (or use [NetCache.instance]) and send requests with
/// [NetCache.send], [NetCache.get] or a [CachingClient]. Responses carry
/// [CacheInfo]. Keep responses on disk with `DiskStore` from
/// `package:net_cache/io.dart`.
library;

export 'src/cache_entry.dart' show CacheEntry, EvictionCandidate;
export 'src/cache_info.dart';
export 'src/cache_post.dart';
export 'src/caching_client.dart';
export 'src/errors.dart';
export 'src/freshness.dart' show FreshnessOptions;
export 'src/logging.dart' show LogHandler, LogLevel, NetLogRecord;
export 'src/memory_store.dart';
export 'src/net_cache.dart'
    show
        AuthorizedRequestTest,
        AuthorizedStorage,
        HeadersBuilder,
        NetCache,
        UrlResolver,
        hasCredentialHeaders;
export 'src/network.dart' show RetryOptions;
export 'src/responses.dart' hide readAllBytes;
export 'src/resume_options.dart';
export 'src/store.dart' hide SignOutTellingStore;
export 'src/store_cipher.dart';
