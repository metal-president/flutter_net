import 'package:meta/meta.dart';

/// What eviction needs to know about an entry; see
/// `CacheStore.evictionCandidates`. A [CacheEntry] is one.
abstract interface class EvictionCandidate {
  /// See [CacheEntry.id].
  String get id;

  /// See [CacheEntry.key].
  String get key;

  /// See [CacheEntry.size].
  int get size;

  /// See [CacheEntry.lastAccessedAt].
  DateTime get lastAccessedAt;

  /// See [CacheEntry.evictFirstAfter].
  DateTime? get evictFirstAfter;
}

/// The stored metadata of one cached response (one variant of a cache key).
///
/// Stores keep a [CacheEntry] next to the response body. Header names are
/// in lower case, and repeated fields are joined with commas, as in
/// `package:http`.
@immutable
final class CacheEntry implements EvictionCandidate {
  /// Creates an entry.
  const CacheEntry({
    required this.id,
    required this.key,
    required this.url,
    required this.statusCode,
    required this.headers,
    required this.requestTime,
    required this.responseTime,
    required this.storedAt,
    required this.lastAccessedAt,
    this.reasonPhrase,
    this.varyValues = const {},
    this.size = 0,
    this.freshUntilOverride,
    this.digest,
    this.fileExtension,
    this.authorized = false,
    this.hasAllHeaders = true,
    this.evictFirstAfter,
  });

  /// The response headers that caching decisions use: freshness, validators,
  /// `Vary` and the content type. A store may keep only these in memory
  /// (see [hasAllHeaders]).
  static const indexedHeaders = {
    'age',
    'cache-control',
    'content-type',
    'date',
    'etag',
    'expires',
    'last-modified',
    'pragma',
    'vary',
  };

  /// Reads an entry written by [toJson]. Throws a [FormatException] when
  /// [json] is not a valid entry.
  factory CacheEntry.fromJson(Map<String, Object?> json) {
    T field<T>(String name) {
      final value = json[name];
      if (value is! T) {
        throw FormatException('invalid cache entry field "$name"');
      }
      return value;
    }

    DateTime time(String name) =>
        DateTime.fromMillisecondsSinceEpoch(field<int>(name), isUtc: true);

    DateTime? optionalTime(String name) {
      final value = json[name];
      if (value == null) return null;
      if (value is! int) {
        throw FormatException('invalid cache entry field "$name"');
      }
      return DateTime.fromMillisecondsSinceEpoch(value, isUtc: true);
    }

    final headers = field<Map<String, Object?>>('headers');
    final vary = json['vary'] ?? const <String, Object?>{};
    if (vary is! Map<String, Object?>) {
      throw const FormatException('invalid cache entry field "vary"');
    }
    return CacheEntry(
      id: field<String>('id'),
      key: field<String>('key'),
      url: Uri.parse(field<String>('url')),
      statusCode: field<int>('status'),
      reasonPhrase: json['reason'] as String?,
      headers: {
        for (final MapEntry(:key, :value) in headers.entries)
          if (value is String) key: value,
      },
      varyValues: {
        for (final MapEntry(:key, :value) in vary.entries)
          key: value is String ? value : null,
      },
      requestTime: time('requestTime'),
      responseTime: time('responseTime'),
      storedAt: time('storedAt'),
      lastAccessedAt: time('lastAccessedAt'),
      size: field<int>('size'),
      freshUntilOverride: optionalTime('freshUntil'),
      digest: json['digest'] as String?,
      fileExtension: json['ext'] as String?,
      authorized: json['auth'] == true,
      hasAllHeaders: json['partialHeaders'] != true,
      evictFirstAfter: optionalTime('evictFirst'),
    );
  }

  /// A unique identifier of this variant, derived from [key] and the
  /// values of the request headers whose hashes [varyValues] holds (not
  /// from the hashes), and from the mark of a response to a POST request
  /// ([postRequest]). Stores use it as the file name of the body.
  @override
  final String id;

  /// The cache key: the normalized URL, or the key the caller gave.
  @override
  final String key;

  /// The URL the response was requested from (before redirects).
  final Uri url;

  /// The status code of the stored response.
  final int statusCode;

  /// The reason phrase of the stored response.
  final String? reasonPhrase;

  /// The stored response headers, without hop-by-hop fields. Names are in
  /// lower case. When [hasAllHeaders] is false, only the [indexedHeaders].
  final Map<String, String> headers;

  /// Whether [headers] holds every stored response header. A `DiskStore`
  /// keeps only the [indexedHeaders] in memory, so its entries have this
  /// false; `CacheStore.openRead` and `CacheStore.readHeaders` give all of
  /// them.
  final bool hasAllHeaders;

  /// What the cache keeps of the values of the request headers named by
  /// the response's `Vary` field (the secondary key): the SHA-256 of each
  /// value, normalized (its list items trimmed and joined with `, `), as
  /// UTF-8, in base64url without padding. The values themselves, which
  /// with `Vary: Authorization` or `Vary: Cookie` are credentials, are
  /// kept nowhere; a request matches when the hashes of its values are
  /// the same. Null means the header was absent. For a response to a POST
  /// request (see `CachePost`), [postRequest] identifies the request body.
  ///
  /// Versions before 0.2.1 kept the values themselves. A `DiskStore` and
  /// an `IndexedDbStore` replace them with their hashes when they open
  /// what such a version wrote; a store of your own keeps them until each
  /// entry is stored again or removed, and no request matches such an
  /// entry meanwhile.
  final Map<String, String?> varyValues;

  /// The name in [varyValues] that marks a stored response to a POST
  /// request (see `CachePost`). Its value is the SHA-256 of the method,
  /// the body and the headers of the key, in hex, or empty when the
  /// response is stored under a `cacheKey`. A header name cannot contain
  /// a colon, so it never clashes with a `Vary` header.
  static const postRequest = ':post';

  /// The method of the request the response answers: `POST` for a response
  /// stored with `CachePost`, otherwise `GET`.
  String get method => varyValues.containsKey(postRequest) ? 'POST' : 'GET';

  /// When the request that produced the response was sent.
  final DateTime requestTime;

  /// When the response headers were received.
  final DateTime responseTime;

  /// When the entry was first stored.
  final DateTime storedAt;

  /// When the entry was last used.
  @override
  final DateTime lastAccessedAt;

  /// The size of the body in bytes.
  @override
  final int size;

  /// A freshness lifetime set by the caller (see `NetCache.put`) that
  /// replaces the one computed from the headers.
  final DateTime? freshUntilOverride;

  /// A 64-bit hash of the body, as 16 lower-case hex digits, used to tell
  /// versions of a body apart and whether a new response has the same
  /// content. It is not a cryptographic hash: nothing checks a body against
  /// it. Every store keeps exactly this value, so that digests can be
  /// compared across stores.
  final String? digest;

  /// When the entry stops being of use: it is then stale and has no
  /// validators to revalidate it with, so it is evicted before the least
  /// recently used entries. Null for an entry that can be revalidated.
  /// The cache sets it when it stores or updates an entry.
  @override
  final DateTime? evictFirstAfter;

  /// The file extension of the body file, without the dot.
  final String? fileExtension;

  /// Whether the response was stored from a request with an
  /// `Authorization` header. `NetCache.clearAuthorized` removes these.
  final bool authorized;

  /// The value of the response header [name] (lower case).
  String? header(String name) => headers[name];

  /// The `ETag` of the stored response.
  String? get etag => headers['etag'];

  /// The `Last-Modified` of the stored response.
  String? get lastModified => headers['last-modified'];

  /// Whether the stored response has a validator for a conditional request.
  bool get hasValidators => etag != null || lastModified != null;

  /// Returns a copy with the given fields replaced.
  CacheEntry copyWith({
    String? id,
    String? key,
    Uri? url,
    int? statusCode,
    String? reasonPhrase,
    Map<String, String>? headers,
    Map<String, String?>? varyValues,
    DateTime? requestTime,
    DateTime? responseTime,
    DateTime? storedAt,
    DateTime? lastAccessedAt,
    int? size,
    DateTime? freshUntilOverride,
    bool clearFreshUntilOverride = false,
    String? digest,
    String? fileExtension,
    bool? authorized,
    bool? hasAllHeaders,
    DateTime? evictFirstAfter,
    bool clearEvictFirstAfter = false,
  }) => CacheEntry(
    id: id ?? this.id,
    key: key ?? this.key,
    url: url ?? this.url,
    statusCode: statusCode ?? this.statusCode,
    reasonPhrase: reasonPhrase ?? this.reasonPhrase,
    headers: headers ?? this.headers,
    varyValues: varyValues ?? this.varyValues,
    requestTime: requestTime ?? this.requestTime,
    responseTime: responseTime ?? this.responseTime,
    storedAt: storedAt ?? this.storedAt,
    lastAccessedAt: lastAccessedAt ?? this.lastAccessedAt,
    size: size ?? this.size,
    freshUntilOverride: clearFreshUntilOverride
        ? null
        : freshUntilOverride ?? this.freshUntilOverride,
    digest: digest ?? this.digest,
    fileExtension: fileExtension ?? this.fileExtension,
    authorized: authorized ?? this.authorized,
    // New headers replace all of them.
    hasAllHeaders: hasAllHeaders ?? (headers != null || this.hasAllHeaders),
    evictFirstAfter: clearEvictFirstAfter
        ? null
        : evictFirstAfter ?? this.evictFirstAfter,
  );

  /// The entry as JSON, for stores that persist metadata.
  Map<String, Object?> toJson() => {
    'id': id,
    'key': key,
    'url': url.toString(),
    'status': statusCode,
    if (reasonPhrase != null) 'reason': reasonPhrase,
    'headers': headers,
    if (varyValues.isNotEmpty) 'vary': varyValues,
    'requestTime': requestTime.millisecondsSinceEpoch,
    'responseTime': responseTime.millisecondsSinceEpoch,
    'storedAt': storedAt.millisecondsSinceEpoch,
    'lastAccessedAt': lastAccessedAt.millisecondsSinceEpoch,
    'size': size,
    if (freshUntilOverride != null)
      'freshUntil': freshUntilOverride!.millisecondsSinceEpoch,
    if (digest != null) 'digest': digest,
    if (fileExtension != null) 'ext': fileExtension,
    if (authorized) 'auth': true,
    if (!hasAllHeaders) 'partialHeaders': true,
    if (evictFirstAfter != null)
      'evictFirst': evictFirstAfter!.millisecondsSinceEpoch,
  };

  @override
  String toString() => 'CacheEntry($key, $statusCode, $size bytes)';
}
