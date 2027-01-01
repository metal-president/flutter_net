import 'package:meta/meta.dart';

/// How a request uses the cache.
enum CachePolicy {
  /// Follows HTTP caching (RFC 9111): uses a fresh stored response,
  /// revalidates a stale one, and returns a stale one when the network is
  /// unreachable (unless the response forbids it). The default.
  standard,

  /// Always asks the server, with a conditional request when the stored
  /// response has a validator (and an unconditional one otherwise), even if
  /// the stored response is fresh or `immutable`. The result is stored.
  revalidate,

  /// Ignores the stored response and downloads again without conditions.
  /// The result is stored.
  reload,

  /// Never uses the network. Returns the stored response, even if it is
  /// stale (then [CacheInfo.isStale] is true and [CacheInfo.staleReason] is
  /// [StaleReason.cacheOnly]). Returns a 504 response with
  /// [CacheSource.cacheMiss] when nothing is stored, or when the stored
  /// response may not be used without asking the server (`no-cache`, or
  /// stale with `must-revalidate`); [CacheInfo.missReason] tells which.
  /// To read a stored body regardless, use the management API.
  cacheOnly,

  /// Uses the network only: does not read or write the cache.
  networkOnly,
}

/// Where the body of a response came from.
enum CacheSource {
  /// Downloaded from the network with an unconditional request.
  network,

  /// The server answered a conditional request with 304 Not Modified, and
  /// the stored body was returned. The content is known to be unchanged, so
  /// callers can skip parsing it again or rebuilding what shows it.
  revalidated,

  /// Returned from the cache without contacting the server, because it was
  /// fresh (or the request accepted it as it was).
  cache,

  /// A stale stored body was returned at once while the cache revalidates
  /// it in the background (`stale-while-revalidate`).
  staleWhileRevalidate,

  /// A stale stored body was returned because the server answered with an
  /// error or could not be reached (`stale-if-error`, or offline).
  staleIfError,

  /// The caller sent its own conditional request and the server's 304 was
  /// returned as it was.
  notModifiedPassthrough,

  /// The request did not allow the network (`CachePolicy.cacheOnly` or
  /// `only-if-cached`) and nothing usable was stored: a 504 response was
  /// returned. [CacheInfo.missReason] tells why.
  cacheMiss,
}

/// Why a request that did not allow the network got no stored response
/// ([CacheSource.cacheMiss]).
enum CacheMissReason {
  /// No matching response is stored.
  notStored,

  /// A response is stored but stale, and the request did not accept a
  /// stale response (`only-if-cached` without `max-stale`).
  stale,

  /// A response is stored, but HTTP forbids using it without asking the
  /// server: it has `no-cache`, or it is stale and has `must-revalidate`.
  /// The management API (`peek`, `getFile`) still reads it.
  revalidationRequired,
}

/// Why a response from the network was not stored
/// ([CacheInfo.notStoredReason]), or why a file from `getFile` is a
/// temporary copy.
enum NotStoredReason {
  /// The request or the response has `no-store`.
  noStore,

  /// The response may not be stored: its status needs explicit freshness
  /// that it does not have, or it has `Vary: *`. For a POST request with
  /// `CachePost`: the status is not 2xx, the response has `no-cache`, or
  /// the request has a `Range` or conditional header.
  notCacheable,

  /// The request was authorized (by default, it had an `Authorization` or
  /// `Cookie` header) and `storeAuthorizedResponses` is
  /// `AuthorizedStorage.none`, or, in a shared cache, the response has
  /// none of `public`, `s-maxage` and `must-revalidate`. Also when the
  /// user signed out (`NetCache.clearAuthorized`, `NetCache.clear`, or
  /// `NetCache.removeWhere` with `forSignOut` and a test that matches it)
  /// after the request was made and before its response arrived. For
  /// `NetCache.put` and `NetCache.putStream`: an entry with the mark of an
  /// authorized request, in the same cases, and an entry that a removal for
  /// a sign-out (`NetCache.removeWhere` with `forSignOut`) called after the
  /// put is for (see `NetCache.put`).
  authorized,

  /// The response has `Cache-Control: private`, and the cache is shared.
  private,

  /// The policy does not write to the cache (`CachePolicy.networkOnly`).
  policy,

  /// The request has `CachePost`, but its body is streamed, so it is not
  /// known in advance.
  streamedBody,

  /// The body is larger than the store's `maxBytes`.
  tooLarge,

  /// The store failed to keep the body (a write error, or the entry was
  /// removed before it could be read back).
  storeFailed,

  /// The response is stored, but only in memory (a `MemoryStore`, or
  /// `AuthorizedStorage.memoryOnly`), so a file is a temporary copy.
  memoryOnly,

  /// The response is stored as a file with another extension than the one
  /// asked for. The stored file is not renamed, because a path handed out
  /// earlier may be in use, so a file is a temporary copy.
  otherExtension,

  /// The response is stored encrypted (`DiskStore(cipher: ...)`), so a
  /// file is a decrypted temporary copy.
  encrypted,
}

/// Why a stale body was returned.
enum StaleReason {
  /// Within the response's `stale-while-revalidate` window.
  staleWhileRevalidate,

  /// The server answered with 500, 502, 503 or 504, within the
  /// `stale-if-error` window of the response or the request.
  staleIfError,

  /// The server could not be reached or did not answer in time, including
  /// a network error or timeout in `resolveUrl` or `headersBuilder` (see
  /// `serveStaleWhenOffline`).
  offline,

  /// The request accepted a stale response with `max-stale`.
  maxStale,

  /// The request used [CachePolicy.cacheOnly].
  cacheOnly,
}

/// The cache metadata of a response, available as `cacheInfo` on the
/// responses of a `CachingClient`.
@immutable
final class CacheInfo {
  /// Creates cache metadata.
  const CacheInfo({
    required this.source,
    required this.cacheKey,
    this.freshUntil,
    this.isStale = false,
    this.staleReason,
    this.requiresRevalidation = false,
    this.staleWhileRevalidateUntil,
    this.staleIfErrorUntil,
    this.age,
    this.storedAt,
    this.lastAccessedAt,
    this.etag,
    this.lastModified,
    this.isHeuristicFreshness = false,
    this.storedWithAuthorization = false,
    this.size,
    this.isStored = false,
    this.missReason,
    this.notStoredReason,
    this.resumedFrom,
  });

  /// Where the body came from.
  final CacheSource source;

  /// The cache key of the request.
  final String cacheKey;

  /// When the response stops being fresh, or null if it cannot be stored
  /// or its freshness cannot be computed.
  final DateTime? freshUntil;

  /// Whether the returned body was stale.
  final bool isStale;

  /// Why a stale body was returned, when [isStale] is true.
  final StaleReason? staleReason;

  /// Whether the response must be revalidated before every use
  /// (`no-cache`), or once it is stale (`must-revalidate`) and it is stale.
  final bool requiresRevalidation;

  /// The end of the `stale-while-revalidate` window, if any.
  final DateTime? staleWhileRevalidateUntil;

  /// The end of the `stale-if-error` window, if any.
  final DateTime? staleIfErrorUntil;

  /// The current age of the response (RFC 9111 4.2.3).
  final Duration? age;

  /// When the response was stored, in whole milliseconds. A cache gives no
  /// two responses that it stores the same time: when several arrive in
  /// the same millisecond, or while the clock stands still or goes back,
  /// each gets a millisecond after the one before. Another cache, such as
  /// the one of the next start or of another tab, takes its times from the
  /// clock anew.
  final DateTime? storedAt;

  /// When the stored response was last used before this request.
  final DateTime? lastAccessedAt;

  /// The `ETag` of the response.
  final String? etag;

  /// The `Last-Modified` of the response.
  final String? lastModified;

  /// Whether [freshUntil] was estimated heuristically because the response
  /// had no explicit freshness (`max-age` or `Expires`).
  final bool isHeuristicFreshness;

  /// Whether the response was stored from an authorized request (see
  /// `NetCache.isAuthorized`), so that `NetCache.clearAuthorized` removes
  /// it.
  final bool storedWithAuthorization;

  /// The size of the body in bytes, when known. For a part of a stored
  /// body (a 206 or 416 to a `Range` request), the size of the whole body.
  final int? size;

  /// Whether the response is (or is being) stored in the cache.
  final bool isStored;

  /// Why nothing was returned from the cache, when [source] is
  /// [CacheSource.cacheMiss].
  final CacheMissReason? missReason;

  /// Why a response from the network is not stored, when [isStored] is
  /// false and [source] is [CacheSource.network]; also why `NetCache.put`
  /// or `NetCache.putStream` did not store an entry
  /// ([NotStoredReason.authorized], with [source] [CacheSource.cache]: one
  /// with the mark of an authorized request, or one that a removal for a
  /// sign-out called after the put is for).
  final NotStoredReason? notStoredReason;

  /// For a download that continues an interrupted one, how many bytes of
  /// the body were received before: they come from the store and only the
  /// rest from the network. Null in this version, in which every download
  /// starts from the beginning (see `ResumeOptions`).
  final int? resumedFrom;

  /// Whether the response is fresh now.
  bool isFreshAt(DateTime now) =>
      !requiresRevalidation && freshUntil != null && now.isBefore(freshUntil!);

  @override
  String toString() =>
      'CacheInfo($source, key: $cacheKey'
      '${isStale ? ', stale: $staleReason' : ''}'
      '${missReason != null ? ', miss: $missReason' : ''}'
      '${notStoredReason != null ? ', not stored: $notStoredReason' : ''}'
      '${freshUntil != null ? ', freshUntil: $freshUntil' : ''})';
}

/// What happened to a cache entry; see `NetCache.updates`.
enum CacheChangeType {
  /// A response was stored for a key that had no matching entry.
  stored,

  /// A stored response was replaced by one with different content (for
  /// example after a background revalidation).
  updated,

  /// The server confirmed that the stored content is unchanged (304, or a
  /// new response with the same body). The freshness may have changed.
  notModified,

  /// The entry was removed because the resource changed or disappeared on
  /// the server, or because the caller removed it.
  invalidated,

  /// The entry was removed to keep the store within its limits.
  evicted,

  /// Many entries were removed at once by `NetCache.clear` or
  /// `NetCache.clearAuthorized`; [CacheChange.scope] tells which. Sent once
  /// instead of an event for each key, and [CacheChange.key] is null.
  cleared,
}

/// Which entries a [CacheChangeType.cleared] change removed.
enum CacheClearScope {
  /// Every entry (`NetCache.clear`).
  all,

  /// The entries stored from authorized requests
  /// (`NetCache.clearAuthorized`). None in a cache with `shared`: the change
  /// tells that the user signed out.
  authorized,
}

/// A change to a cache entry, delivered by `NetCache.updates`.
@immutable
final class CacheChange {
  /// Creates a change event.
  const CacheChange({
    required this.key,
    required this.type,
    this.info,
    this.scope,
  });

  /// The cache key, or null for [CacheChangeType.cleared].
  final String? key;

  /// What happened.
  final CacheChangeType type;

  /// The metadata of the entry after the change, or null when it was
  /// removed.
  final CacheInfo? info;

  /// Which entries were removed, for [CacheChangeType.cleared].
  final CacheClearScope? scope;

  @override
  String toString() =>
      'CacheChange($type, ${type == CacheChangeType.cleared ? scope : key})';
}

/// Counters of cache use; see `NetCache.stats`.
@immutable
final class CacheStats {
  /// Creates counters.
  const CacheStats({
    this.hits = 0,
    this.misses = 0,
    this.revalidations = 0,
    this.staleServed = 0,
    this.networkBytes = 0,
    this.cacheBytes = 0,
  });

  /// Responses returned from the cache without contacting the server.
  final int hits;

  /// Requests for which the body was downloaded.
  final int misses;

  /// Conditional requests answered with 304 Not Modified.
  final int revalidations;

  /// Stale responses returned (stale-while-revalidate, stale-if-error,
  /// offline, max-stale or cache-only).
  final int staleServed;

  /// Body bytes received from the network.
  final int networkBytes;

  /// Body bytes returned from the cache.
  final int cacheBytes;

  /// Returns a copy with the given counters increased.
  CacheStats add({
    int hits = 0,
    int misses = 0,
    int revalidations = 0,
    int staleServed = 0,
    int networkBytes = 0,
    int cacheBytes = 0,
  }) => CacheStats(
    hits: this.hits + hits,
    misses: this.misses + misses,
    revalidations: this.revalidations + revalidations,
    staleServed: this.staleServed + staleServed,
    networkBytes: this.networkBytes + networkBytes,
    cacheBytes: this.cacheBytes + cacheBytes,
  );

  @override
  String toString() =>
      'CacheStats(hits: $hits, misses: $misses, revalidations: '
      '$revalidations, staleServed: $staleServed, networkBytes: '
      '$networkBytes, cacheBytes: $cacheBytes)';
}
