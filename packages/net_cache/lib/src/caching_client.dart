import 'dart:async';

import 'package:http/http.dart' as http;
import 'package:meta/meta.dart';

import 'cache_info.dart';
import 'net_cache.dart';
import 'responses.dart';

/// An `http.Client` that sends requests through a [NetCache].
///
/// ```dart
/// final cache = NetCache(store: DiskStore(directory, maxBytes: 100 << 20));
/// final client = CachingClient(cache: cache);
/// final response = await client.get(url);
/// print(response.cacheInfo.source);
/// ```
///
/// [send] and [get] return responses with `cacheInfo`, and accept a
/// [CachePolicy] and the other options of [NetCache.send]. The other
/// methods of `http.Client` (such as `post`) work as usual; successful
/// unsafe requests invalidate the stored responses of their URL.
class CachingClient extends http.BaseClient {
  /// Creates a client.
  ///
  /// [inner] sends the requests; by default the cache's own client. [close]
  /// does not close it: close it yourself when it is no longer used.
  /// [cache] is the cache to use; by default a new [NetCache] with a memory
  /// store, which [close] closes.
  CachingClient({this.inner, NetCache? cache})
    : cache = cache ?? NetCache(),
      _ownsCache = cache == null;

  /// The client that sends the requests, or null to use the cache's.
  final http.Client? inner;

  /// The cache.
  final NetCache cache;

  final bool _ownsCache;
  bool _closed = false;

  /// Whether [close] was called.
  @internal
  bool get isClosed => _closed;

  /// Sends [request] through the cache; see [NetCache.send].
  @override
  Future<CachedStreamedResponse> send(
    http.BaseRequest request, {
    CachePolicy policy = CachePolicy.standard,
    String? cacheKey,
    UrlResolver? resolveUrl,
    HeadersBuilder? headersBuilder,
    Future<void>? abortTrigger,
    int? maxRetries,
  }) {
    if (_closed) {
      throw http.ClientException('The client is closed.', request.url);
    }
    return cache.send(
      request,
      policy: policy,
      cacheKey: cacheKey,
      resolveUrl: resolveUrl,
      headersBuilder: headersBuilder,
      abortTrigger: abortTrigger,
      client: inner,
      maxRetries: maxRetries,
    );
  }

  /// Sends a GET request through the cache; see [NetCache.send].
  @override
  Future<CachedResponse> get(
    Uri url, {
    Map<String, String>? headers,
    CachePolicy policy = CachePolicy.standard,
    String? cacheKey,
    UrlResolver? resolveUrl,
    HeadersBuilder? headersBuilder,
    Future<void>? abortTrigger,
    int? maxRetries,
  }) async {
    final request = http.Request('GET', url);
    if (headers != null) request.headers.addAll(headers);
    final response = await send(
      request,
      policy: policy,
      cacheKey: cacheKey,
      resolveUrl: resolveUrl,
      headersBuilder: headersBuilder,
      abortTrigger: abortTrigger,
      maxRetries: maxRetries,
    );
    return CachedResponse.fromStream(response);
  }

  /// Closes this client and, if this client created its cache, the cache.
  /// [inner] stays open.
  @override
  void close() {
    if (_closed) return;
    _closed = true;
    if (_ownsCache) unawaited(cache.close());
  }
}
