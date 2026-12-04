/// Stores the response to a POST request that only reads data, such as a
/// GraphQL query or a search API (see `NetCache.send` and `NetCache.post`).
///
/// Only requests that pass it are stored: there is no setting that stores
/// every POST, so that a POST that changes data is never stored by
/// mistake.
///
/// - The response is stored under the method, the URL, the SHA-256 of the
///   body, the `Content-Type` and the [keyHeaders]. With a `cacheKey`, it
///   is stored under that key alone, whatever the body.
/// - It stays fresh for [freshFor], or for its `max-age` (or `Expires`)
///   when that is shorter. Only 2xx responses are stored, and never with
///   `no-store` or `no-cache`.
/// - It is not revalidated: once it is stale, the POST is sent again. A
///   stale response is still returned offline and after a server error,
///   and `CachePolicy.cacheOnly` returns it, as for GET.
/// - A successful POST, PUT, PATCH or DELETE to the same URL without
///   [CachePost] removes the stored POST responses of that URL, together
///   with its GET response. With an API that reads and writes through one
///   URL (GraphQL, for example), each write clears the stored reads. A
///   response stored under a `cacheKey` is not removed this way, since its
///   key is not the URL: remove it with `NetCache.remove`.
/// - A request whose body is streamed (not an `http.Request`, so the body
///   is not known in advance) is sent without being stored.
final class CachePost {
  /// Creates the settings for one POST request.
  const CachePost({required this.freshFor, this.keyHeaders = const []});

  /// How long the stored response is used without sending the request.
  /// Must be positive.
  final Duration freshFor;

  /// The names of request headers whose values are part of the key, in
  /// addition to `Content-Type` (none by default). For example a header
  /// that selects the language of the answer.
  final List<String> keyHeaders;
}
