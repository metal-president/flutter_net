import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:meta/meta.dart';

import 'byte_range.dart';
import 'cache_control.dart';
import 'cache_entry.dart';
import 'cache_info.dart';
import 'cache_post.dart';
import 'caching_client.dart';
import 'errors.dart';
import 'freshness.dart';
import 'http_date.dart';
import 'keys.dart';
import 'logging.dart';
import 'memory_front.dart';
import 'memory_store.dart';
import 'network.dart';
import 'responses.dart';
import 'resume_options.dart';
import 'slices.dart';
import 'split_store.dart';
import 'staged_writer.dart';
import 'store.dart';

/// Builds headers for a request when it has to go to the network, for
/// example to add a fresh authentication token.
typedef HeadersBuilder = Future<Map<String, String>> Function();

/// Returns the URL to download from when a request has to go to the
/// network, for example a signed URL that changes on every call.
typedef UrlResolver = Future<Uri> Function();

/// Tells whether a request carries credentials, from the headers it is
/// sent with. Header names are matched without regard to case.
typedef AuthorizedRequestTest = bool Function(Map<String, String> headers);

/// The default [AuthorizedRequestTest]: a request is authorized when it has
/// an `Authorization` or a `Cookie` header.
bool hasCredentialHeaders(Map<String, String> headers) =>
    headers.keys.any((name) {
      final lower = name.toLowerCase();
      return lower == 'authorization' || lower == 'cookie';
    });

/// Where responses to authorized requests (see `NetCache.isAuthorized`)
/// are kept.
enum AuthorizedStorage {
  /// In the cache's store, like other responses (on disk with a
  /// `DiskStore`).
  store,

  /// Only in memory, so that they are never written to the device. They
  /// are gone when the app ends. A stored response that an authorized
  /// request revalidates moves to memory. One too large for memory stays
  /// as it was, unless it was stored for an authorized request (with
  /// [store]): that one is removed, and a GET that revalidated it downloads
  /// it again. An authorized download keeps no partial body; partial
  /// bodies kept with [store] are removed when their download would
  /// continue, and by [NetCache.trim].
  memoryOnly,

  /// Not stored. A stored response that an authorized request revalidates
  /// stays as it was, and an authorized download keeps no partial body.
  none,
}

const _hopByHop = {
  'connection',
  'keep-alive',
  'te',
  'transfer-encoding',
  'upgrade',
  'proxy-authenticate',
  'proxy-authorization',
  'proxy-connection',
  'trailer',
};

/// Headers of a 304 response that do not replace the stored ones.
const _notUpdatedBy304 = {
  'content-length',
  'content-encoding',
  'content-range',
  'content-type',
  'transfer-encoding',
};

const _conditionalHeaders = [
  'if-none-match',
  'if-modified-since',
  'if-match',
  'if-unmodified-since',
  'if-range',
];

const _safeMethods = {'GET', 'HEAD', 'OPTIONS', 'TRACE'};

/// The largest body of a 404/410 response remembered in memory.
const _maxRememberedErrorBody = 64 * 1024;

/// An HTTP cache (RFC 9111) in front of a `package:http` client.
///
/// A cache behaves like a browser's private cache: it stores GET responses
/// in a [CacheStore], answers from the store while a response is fresh,
/// revalidates stale responses with conditional requests, and returns a
/// stale response when the network is unreachable. Every response carries
/// [CacheInfo].
///
/// ```dart
/// final cache = NetCache();
/// final response = await cache.get(Uri.parse('https://example.com/data'));
/// print(response.cacheInfo.source);
/// ```
///
/// To use it as an `http.Client`, use [client] or create a [CachingClient].
///
/// Create as many caches as needed; [instance] is a default one created on
/// first use. Close a cache with [close] when it is no longer needed: this
/// stops its background work and closes its store.
class NetCache {
  /// Creates a cache.
  ///
  /// - [store]: where responses are kept. Use `DiskStore` from
  ///   `package:net_cache/io.dart` to keep them on disk. Without a store, a
  ///   [MemoryStore] of [memoryMaxBytes] is used (of 32 MB when
  ///   [memoryMaxBytes] is 0).
  /// - [memoryMaxBytes]: the memory layer in front of [store] (32 MB):
  ///   bodies of up to 1/8 of it are also kept in memory, so they are served
  ///   without reading the store. 0 turns it off. Not used in front of a
  ///   [MemoryStore]. To send requests without storing anything, use
  ///   [CachePolicy.networkOnly].
  /// - `client`: the HTTP client that sends requests. By default
  ///   `http.Client()`, created on first use (so it follows `runWithClient`).
  ///   A client passed here is not closed by [close].
  /// - [clock]: the current time, for tests.
  /// - [freshness]: heuristic freshness and overrides; see
  ///   [FreshnessOptions].
  /// - [retry]: retries of failed requests; none by default.
  /// - [responseTimeout], [idleTimeout]: how long to wait for the response
  ///   headers, and for each part of the body. 30 seconds each.
  /// - [maxConnectionsPerHost], [maxConnections]: how many requests run at
  ///   the same time; the others wait in order.
  /// - [serveStaleWhenOffline]: whether to return a stale response when the
  ///   server cannot be reached (unless the response has `must-revalidate`
  ///   or `no-cache`). [maxOfflineStaleness] limits how stale it may be.
  /// - [conditionalRequests]: whether to revalidate with `If-None-Match` and
  ///   `If-Modified-Since`. True by default, except on the web, where the
  ///   browser's own cache revalidates and the extra headers can fail CORS
  ///   preflight checks.
  /// - [storeAuthorizedResponses]: where responses to authorized requests
  ///   are kept: in the store like other responses (the default; this is a
  ///   private cache), only in memory, or not at all. They are marked, so
  ///   that [clearAuthorized] can remove them when the user signs out.
  /// - [isAuthorized]: tells whether a request is authorized, from the
  ///   headers the cache sends. By default, a request with an
  ///   `Authorization` or `Cookie` header is. Pass your own test for
  ///   credentials in other headers, such as `X-Api-Key`. Headers added
  ///   inside the injected client are not seen: add credentials with
  ///   `headers`, `headersBuilder` or a wrapper around the cache.
  /// - [storeSetCookie]: whether `Set-Cookie` headers are stored (never in a
  ///   [shared] cache). False by default.
  /// - [logLevel], `onLog`: logging. Each message is a [NetLogRecord] with
  ///   its level, package name, time and error. With no `onLog`, messages go
  ///   to `dart:developer` `log` (level 1000 for errors, 900 for warnings,
  ///   800 for info, 500 for debug).
  /// - [onError]: called for errors that do not fail a request, such as a
  ///   failed write to the store or a failed background revalidation.
  /// - [shared]: whether the cache is a shared cache (RFC 9111), for
  ///   server-side Dart that answers many users (an API gateway, for
  ///   example). False by default: a private cache, as in an app. A shared
  ///   cache prefers `s-maxage`, treats `proxy-revalidate` as
  ///   `must-revalidate`, never stores `private` responses, and stores a
  ///   response to an authorized request (see [isAuthorized]) only when it
  ///   has `public`, `s-maxage` or `must-revalidate`. Since a stored
  ///   response is returned to anyone, [storeAuthorizedResponses] and
  ///   [clearAuthorized] do not apply.
  /// - [resume]: how an interrupted download continues where it stopped,
  ///   with a store that keeps partial bodies (such as `DiskStore`); see
  ///   [ResumeOptions]. On by default.
  NetCache({
    CacheStore? store,
    this._client,
    DateTime Function()? clock,
    this.freshness = const FreshnessOptions(),
    this.retry = RetryOptions.none,
    this.responseTimeout = const Duration(seconds: 30),
    this.idleTimeout = const Duration(seconds: 30),
    int maxConnectionsPerHost = 6,
    int maxConnections = 12,
    this.serveStaleWhenOffline = true,
    this.maxOfflineStaleness,
    bool? conditionalRequests,
    this.storeAuthorizedResponses = AuthorizedStorage.store,
    this.isAuthorized = hasCredentialHeaders,
    this.storeSetCookie = false,
    this.logLevel = LogLevel.warning,
    this._onLog,
    this.onError,
    this.memoryMaxBytes = 32 * 1024 * 1024,
    this.shared = false,
    this.resume = const ResumeOptions(),
    Random? random,
  }) : assert(memoryMaxBytes >= 0, 'memoryMaxBytes must not be negative'),
       store =
           store ??
           MemoryStore(
             maxBytes: memoryMaxBytes > 0 ? memoryMaxBytes : 32 * 1024 * 1024,
           ),
       _clock = clock ?? DateTime.now,
       conditionalRequests = conditionalRequests ?? !isWebPlatform,
       _random = random ?? Random(),
       _limiter = ConcurrencyLimiter(
         maxPerHost: maxConnectionsPerHost,
         maxTotal: maxConnections,
       );

  static NetCache? _instance;

  /// The default cache, created on first use with the default settings.
  ///
  /// Assign another cache to replace it. In tests, call [resetInstance] in
  /// `tearDown` so that no state is carried over.
  static NetCache get instance => _instance ??= NetCache();

  static set instance(NetCache cache) => _instance = cache;

  /// Closes the default cache, if one was created, and forgets it. The next
  /// use of [instance] creates a new one.
  static Future<void> resetInstance() async {
    final old = _instance;
    _instance = null;
    await old?.close();
  }

  /// Where responses are kept.
  final CacheStore store;

  /// The most bytes of the memory layer in front of [store]; 0 when it is
  /// off.
  final int memoryMaxBytes;

  /// How freshness is computed.
  final FreshnessOptions freshness;

  /// Retries of failed requests.
  final RetryOptions retry;

  /// How long to wait for response headers.
  final Duration responseTimeout;

  /// How long the body may stall.
  final Duration idleTimeout;

  /// Whether a stale response is returned when the server cannot be
  /// reached.
  final bool serveStaleWhenOffline;

  /// How stale a response returned while offline may be, or null for no
  /// limit (any stored response that the headers allow).
  final Duration? maxOfflineStaleness;

  /// Whether stale responses are revalidated with conditional requests.
  final bool conditionalRequests;

  /// Where responses to authorized requests are kept. Not used by a
  /// [shared] cache.
  final AuthorizedStorage storeAuthorizedResponses;

  /// Whether this is a shared cache (RFC 9111) instead of a private one.
  final bool shared;

  /// How interrupted downloads continue.
  final ResumeOptions resume;

  /// Tells whether a request is authorized.
  final AuthorizedRequestTest isAuthorized;

  /// Whether `Set-Cookie` headers are stored.
  final bool storeSetCookie;

  /// How much is logged.
  final LogLevel logLevel;

  /// Called for errors that do not fail a request.
  final void Function(Object error, StackTrace stackTrace)? onError;

  /// The store that requests use: [store] behind the memory layer, with
  /// the responses to authorized requests only in memory for
  /// [AuthorizedStorage.memoryOnly].
  late final CacheStore _store = () {
    if (store is MemoryStore) return store;
    final front = memoryMaxBytes > 0
        ? MemoryFrontStore(store, memoryMaxBytes: memoryMaxBytes)
        : store;
    if (shared || storeAuthorizedResponses != AuthorizedStorage.memoryOnly) {
      return front;
    }
    return SplitStore(
      front,
      clock: now,
      onEvicted: (entry) =>
          _emit(CacheChange(key: entry.key, type: CacheChangeType.evicted)),
    );
  }();

  /// Increased by [clearAuthorized], so that authorized requests that
  /// started before it do not store their responses.
  int _authorizedGeneration = 0;

  final LogHandler? _onLog;
  final DateTime Function() _clock;
  final Random _random;
  final ConcurrencyLimiter _limiter;
  http.Client? _client;
  bool _ownsClient = false;
  CachingClient? _cachingClient;

  final _inFlight = <String, _SharedFetch>{};
  final _revalidating = <String>{};

  /// The keys whose partial bodies are being continued, which eviction and
  /// trimming leave.
  final _resuming = <String>{};
  final _negative = <String, _RememberedError>{};
  final _protected = <String, DateTime>{};
  final _changes = StreamController<CacheChange>.broadcast();
  final _writeLock = _Lock();

  /// The cancellation signals of requests that may be in progress.
  final _aborts = <WeakReference<Completer<void>>>{};
  static final _abortOwners = Expando<Completer<void>>();
  int _pruneAbortsAt = 256;
  CacheStats _stats = const CacheStats();
  DateTime? _firstUse;
  DateTime? _lastTrim;
  Future<void>? _trimming;
  bool _closed = false;

  /// Whether the store is being closed or closed: what fails then is not
  /// reported.
  bool _storeClosing = false;

  /// The current time of this cache's clock.
  DateTime now() => _clock().toUtc();

  /// The HTTP client used for requests.
  http.Client get httpClient {
    var client = _client;
    if (client == null) {
      client = http.Client();
      _client = client;
      _ownsClient = true;
    }
    return client;
  }

  /// An `http.Client` that sends requests through this cache. Closing it
  /// does not close the cache; the next use of this getter gives a new
  /// client.
  CachingClient get client {
    final current = _cachingClient;
    if (current != null && !current.isClosed) return current;
    return _cachingClient = CachingClient(cache: this);
  }

  /// Changes to entries: responses stored, replaced, confirmed unchanged,
  /// invalidated or evicted, and one change for each [clear] or
  /// [clearAuthorized]. Delivered asynchronously.
  Stream<CacheChange> get updates => _changes.stream;

  /// Counters of cache use since the cache was created or [resetStats] was
  /// called.
  CacheStats get stats => _stats;

  /// Resets [stats] to zero.
  void resetStats() => _stats = const CacheStats();

  /// Whether [close] was called.
  bool get isClosed => _closed;

  void _checkOpen() {
    if (_closed) throw StateError('The NetCache is closed.');
  }

  // ---------------------------------------------------------------------
  // Requests
  // ---------------------------------------------------------------------

  /// Sends [request] through the cache.
  ///
  /// - [policy]: how the cache is used; see [CachePolicy]. A `Cache-Control`
  ///   header on the request is also followed.
  /// - [cacheKey]: the key to store the response under, instead of the URL. Use
  ///   it for URLs that change while the content does not, such as signed URLs.
  /// - [resolveUrl]: returns the URL to download from. Called only when the
  ///   request has to go to the network, so a fresh stored response is
  ///   returned without calling it. Requires [cacheKey] (an [ArgumentError]
  ///   otherwise), since the URL that is downloaded is not the key.
  /// - [headersBuilder]: adds headers when the request has to go to the network
  ///   (for example an access token). Not called for fresh stored responses.
  /// - [abortTrigger]: completing it cancels the request; the response stream
  ///   then ends with [NetCacheCancelledException]. An `http.Abortable`
  ///   request's own trigger works too.
  /// - [client]: sends this request instead of [httpClient].
  /// - [maxRetries]: overrides [RetryOptions.maxRetries] for this request.
  /// - [fileExtension]: the extension of the body file in a disk store, instead
  ///   of the one derived from `Content-Type` or the URL.
  /// - [cachePost]: stores the response to a POST request that only reads
  ///   data; see [CachePost]. Only for POST (an [ArgumentError] otherwise).
  ///   [headersBuilder] is then called before the cache is read, since the
  ///   headers it adds can be part of the key.
  ///
  /// Throws [NetCacheNetworkException], [NetCacheTimeoutException] or
  /// [NetCacheCancelledException] when there is no response to return. Error
  /// statuses are returned as responses.
  Future<CachedStreamedResponse> send(
    http.BaseRequest request, {
    CachePolicy policy = CachePolicy.standard,
    String? cacheKey,
    UrlResolver? resolveUrl,
    HeadersBuilder? headersBuilder,
    Future<void>? abortTrigger,
    http.Client? client,
    int? maxRetries,
    String? fileExtension,
    CachePost? cachePost,
  }) => _send(
    request,
    policy: policy,
    cacheKey: cacheKey,
    resolveUrl: resolveUrl,
    headersBuilder: headersBuilder,
    abortTrigger: abortTrigger,
    client: client,
    maxRetries: maxRetries,
    fileExtension: fileExtension,
    cachePost: cachePost,
  );

  Future<CachedStreamedResponse> _send(
    http.BaseRequest request, {
    CachePolicy policy = CachePolicy.standard,
    String? cacheKey,
    UrlResolver? resolveUrl,
    HeadersBuilder? headersBuilder,
    Future<void>? abortTrigger,
    http.Client? client,
    int? maxRetries,
    String? fileExtension,
    CachePost? cachePost,
    bool lowPriority = false,
  }) async {
    _checkOpen();
    if (resolveUrl != null && cacheKey == null) {
      throw ArgumentError.value(
        resolveUrl,
        'resolveUrl',
        'needs a cacheKey to store the response under',
      );
    }
    final method = request.method.toUpperCase();
    if (cachePost != null && method != 'POST') {
      throw ArgumentError.value(
        cachePost,
        'cachePost',
        'is only for POST requests, not $method',
      );
    }
    if (cachePost != null && cachePost.freshFor <= Duration.zero) {
      throw ArgumentError.value(
        cachePost.freshFor,
        'cachePost.freshFor',
        'must be positive',
      );
    }
    final abort = _combineAbort([
      abortTrigger,
      if (request is http.Abortable) request.abortTrigger,
    ]);
    final key = cacheKey != null
        ? normalizeKey(cacheKey)
        : normalizeUrl(request.url);
    _maybeTrim();
    final context =
        _Request(
            original: request,
            method: method,
            url: request.url,
            key: key,
            headers: _headerMap(request.headers),
            policy: policy,
            resolveUrl: resolveUrl,
            headersBuilder: headersBuilder,
            client: client ?? httpClient,
            abort: abort,
            maxRetries: maxRetries,
            fileExtension: fileExtension,
          )
          ..authorizedGeneration = _authorizedGeneration
          ..lowPriority = lowPriority;
    if (method == 'GET') return _get(context);
    if (cachePost != null) {
      if (request is! http.Request) {
        return _passThrough(
          context,
          invalidate: false,
          notStoredReason: NotStoredReason.streamedBody,
        );
      }
      // The built headers can be part of the key.
      if (headersBuilder != null) {
        await _callerStep(context, context.buildHeaders);
      }
      final body = request.bodyBytes;
      final digest = _postDigest(
        body,
        context.networkHeaders,
        cachePost.keyHeaders,
      );
      context.post = _Post(
        body: body,
        digest: digest,
        marker: cacheKey != null ? '' : digest,
        freshFor: cachePost.freshFor,
      );
      return _get(context);
    }
    return _passThrough(context);
  }

  /// The SHA-256, in hex, of a POST request for its key: the method, the
  /// `Content-Type` and [keyHeaders] values, and [body].
  String _postDigest(
    Uint8List body,
    Map<String, String> headers,
    List<String> keyHeaders,
  ) {
    final names = {
      'content-type',
      for (final name in keyHeaders) name.trim().toLowerCase(),
    }.toList()..sort();
    final lines = StringBuffer('POST\n');
    for (final name in names) {
      lines
        ..write(name)
        ..write(':')
        ..write(_normalizeHeaderValue(headers[name]) ?? '\u0000')
        ..write('\n');
    }
    lines.write('\n');
    final out = _DigestSink();
    sha256.startChunkedConversion(out)
      ..add(utf8.encode(lines.toString()))
      ..add(body)
      ..close();
    return out.value.toString();
  }

  /// Sends a GET request for [url]; see [send].
  Future<CachedResponse> get(
    Uri url, {
    Map<String, String>? headers,
    CachePolicy policy = CachePolicy.standard,
    String? cacheKey,
    UrlResolver? resolveUrl,
    HeadersBuilder? headersBuilder,
    Future<void>? abortTrigger,
    http.Client? client,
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
      client: client,
      maxRetries: maxRetries,
    );
    return CachedResponse.fromStream(response);
  }

  /// Sends a POST request for [url] with [body] (a [String], a `List<int>`
  /// or a `Map<String, String>` of form fields, as with `http.post`); see
  /// [send]. The response is stored only with [cachePost].
  Future<CachedResponse> post(
    Uri url, {
    Map<String, String>? headers,
    Object? body,
    Encoding? encoding,
    CachePost? cachePost,
    CachePolicy policy = CachePolicy.standard,
    String? cacheKey,
    HeadersBuilder? headersBuilder,
    Future<void>? abortTrigger,
    http.Client? client,
    int? maxRetries,
  }) async {
    final request = http.Request('POST', url);
    if (headers != null) request.headers.addAll(headers);
    if (encoding != null) request.encoding = encoding;
    switch (body) {
      case null:
        break;
      case final String text:
        request.body = text;
      case final List<int> bytes:
        request.bodyBytes = bytes;
      case final Map<String, String> fields:
        request.bodyFields = fields;
      default:
        throw ArgumentError.value(body, 'body', 'has an unsupported type');
    }
    final response = await send(
      request,
      policy: policy,
      cacheKey: cacheKey,
      headersBuilder: headersBuilder,
      abortTrigger: abortTrigger,
      client: client,
      maxRetries: maxRetries,
      cachePost: cachePost,
    );
    return CachedResponse.fromStream(response);
  }

  /// Returns the body of a successful (2xx) GET response for [url]; see
  /// [send]. Throws [NetCacheHttpStatusException] for other statuses.
  Future<Uint8List> getBytes(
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
    if (response.statusCode < 200 || response.statusCode > 299) {
      unawaited(response.stream.drain<void>().catchError((Object _) {}));
      throw NetCacheHttpStatusException(
        response.statusCode,
        uri: url,
        reasonPhrase: response.reasonPhrase,
        cacheInfo: response.cacheInfo,
      );
    }
    return readAllBytes(response.stream);
  }

  /// Downloads [url] into the cache without returning the body, so that a
  /// later request is answered from the store. Waits behind other requests
  /// for a connection. With [CachePolicy.revalidate], a stored response is
  /// confirmed with the server even when it is fresh.
  ///
  /// Returns true when a usable 2xx response is stored or was already
  /// fresh, and false otherwise. Never throws: the error goes to [onError]
  /// and the log (a cancellation goes nowhere).
  Future<bool> prefetch(
    Uri url, {
    Map<String, String>? headers,
    CachePolicy policy = CachePolicy.standard,
    String? cacheKey,
    UrlResolver? resolveUrl,
    HeadersBuilder? headersBuilder,
    Future<void>? abortTrigger,
    http.Client? client,
  }) async {
    try {
      await prefetchWithInfo(
        url,
        headers: headers,
        policy: policy,
        cacheKey: cacheKey,
        resolveUrl: resolveUrl,
        headersBuilder: headersBuilder,
        abortTrigger: abortTrigger,
        client: client,
      );
      return true;
    } on NetCacheCancelledException {
      return false;
    } on Object catch (error, stack) {
      _log(
        LogLevel.info,
        'Prefetch of $url failed',
        error: error,
        stackTrace: stack,
      );
      _callOnError(error, stack);
      return false;
    }
  }

  /// Like [prefetch] (and with the same low priority), but returns the
  /// cache metadata and throws like [getBytes], for callers that handle
  /// the errors themselves.
  Future<CacheInfo> prefetchWithInfo(
    Uri url, {
    Map<String, String>? headers,
    CachePolicy policy = CachePolicy.standard,
    String? cacheKey,
    UrlResolver? resolveUrl,
    HeadersBuilder? headersBuilder,
    Future<void>? abortTrigger,
    http.Client? client,
  }) async {
    final request = http.Request('GET', url);
    if (headers != null) request.headers.addAll(headers);
    final response = await _send(
      lowPriority: true,
      request,
      policy: policy,
      cacheKey: cacheKey,
      resolveUrl: resolveUrl,
      headersBuilder: headersBuilder,
      abortTrigger: abortTrigger,
      client: client,
    );
    await response.stream.drain<void>();
    if (response.statusCode < 200 || response.statusCode > 299) {
      throw NetCacheHttpStatusException(
        response.statusCode,
        uri: url,
        reasonPhrase: response.reasonPhrase,
        cacheInfo: response.cacheInfo,
      );
    }
    return response.cacheInfo;
  }

  Future<CachedStreamedResponse> _get(
    _Request r, {
    bool skipCoalescing = false,
  }) async {
    final headers = r.headers;
    var requestCc = CacheControl.parse(headers['cache-control']);
    if (requestCc.isEmpty &&
        (headers['pragma'] ?? '').toLowerCase().contains('no-cache')) {
      requestCc = CacheControl.parse('no-cache');
    }
    r.requestCc = requestCc;

    final rangeHeader = headers['range'];
    if (rangeHeader != null && r.post == null) {
      // A single byte range is answered from a usable stored body;
      // anything else goes to the server as it is.
      final range = ByteRange.parse(rangeHeader);
      if (range == null) return _passThroughGet(r);
      r.range = range;
    }
    if ((rangeHeader != null && r.post != null) ||
        _conditionalHeaders.any(headers.containsKey)) {
      if (r.post != null) {
        return _passThrough(
          r,
          invalidate: false,
          notStoredReason: NotStoredReason.notCacheable,
        );
      }
      return _passThroughGet(r);
    }

    final policy = r.policy;
    final readAllowed =
        !requestCc.noStore &&
        (policy == CachePolicy.standard ||
            policy == CachePolicy.revalidate ||
            policy == CachePolicy.cacheOnly);
    r.writeAllowed =
        !requestCc.noStore &&
        (policy == CachePolicy.standard ||
            policy == CachePolicy.revalidate ||
            policy == CachePolicy.reload);
    final networkAllowed =
        policy != CachePolicy.cacheOnly && !requestCc.onlyIfCached;
    final forceRevalidate =
        policy == CachePolicy.revalidate || requestCc.noCache;

    final post = r.post?.marker;
    if (readAllowed && !forceRevalidate && post == null) {
      final remembered = _rememberedError(r.key);
      if (remembered != null) return _serveRemembered(r, remembered);
    }

    // When the entry found was stored again before its body was read.
    Future<CachedStreamedResponse> lookUpAgain() =>
        _get(r, skipCoalescing: skipCoalescing);

    CacheEntry? entry;
    if (readAllowed) {
      final variants = await _guardStore(
        () => _store.variants(r.key),
        const <CacheEntry>[],
        'read the cache',
      );
      entry = _select(variants, headers, post);
      if (entry == null &&
          r.headersBuilder != null &&
          variants.any(
            (v) => v.varyValues.keys.any((name) => !headers.containsKey(name)),
          )) {
        await _callerStep(r, r.buildHeaders);
        entry = _select(variants, r.networkHeaders, post);
      }
    }

    var missReason = CacheMissReason.notStored;
    if (entry != null) {
      final fr = _freshnessOf(entry, now());
      missReason = !fr.isFresh && fr.forbidsStale
          ? CacheMissReason.revalidationRequired
          : CacheMissReason.stale;
      if (policy == CachePolicy.cacheOnly) {
        // HTTP forbids using no-cache entries, and stale must-revalidate
        // entries, without asking the server.
        if (missReason == CacheMissReason.revalidationRequired) {
          return _cacheMiss(r, missReason);
        }
        return _serveStored(
          r,
          entry,
          fr,
          CacheSource.cache,
          fr.isFresh ? null : StaleReason.cacheOnly,
          lookUpAgain: lookUpAgain,
        );
      }
      if (!forceRevalidate) {
        if (fr.isFresh && _acceptsFresh(requestCc, fr)) {
          return _serveStored(
            r,
            entry,
            fr,
            CacheSource.cache,
            null,
            lookUpAgain: lookUpAgain,
          );
        }
        if (!fr.forbidsStale && requestCc.hasMaxStale) {
          final limit = requestCc.maxStale;
          if (limit == null || fr.staleness <= Duration(seconds: limit)) {
            return _serveStored(
              r,
              entry,
              fr,
              CacheSource.cache,
              fr.isFresh ? null : StaleReason.maxStale,
              lookUpAgain: lookUpAgain,
            );
          }
        }
        final swr = fr.staleWhileRevalidate;
        // A stored POST response is never revalidated.
        if (networkAllowed &&
            policy == CachePolicy.standard &&
            post == null &&
            swr != null &&
            !fr.forbidsStale &&
            !fr.isFresh &&
            fr.staleness <= swr) {
          _revalidateInBackground(r, entry);
          return _serveStored(
            r,
            entry,
            fr,
            CacheSource.staleWhileRevalidate,
            StaleReason.staleWhileRevalidate,
            lookUpAgain: lookUpAgain,
          );
        }
      }
    }

    if (!networkAllowed) return _cacheMiss(r, missReason);

    final conditionalEntry =
        entry != null &&
            conditionalRequests &&
            entry.hasValidators &&
            post == null
        ? entry
        : null;
    // A stored response is revalidated (or replaced) whole, and the range
    // answered from it; with nothing stored the range goes to the server.
    final fetched = r.range != null && entry != null
        ? r.copyWith(withoutRange: true)
        : r;
    final result = await _fetch(
      fetched,
      entry: entry,
      conditionalEntry: conditionalEntry,
      skipCoalescing: skipCoalescing,
    );
    return result;
  }

  /// Joins or starts the network fetch for [r] and turns its outcome into
  /// a response.
  Future<CachedStreamedResponse> _fetch(
    _Request r, {
    required CacheEntry? entry,
    required CacheEntry? conditionalEntry,
    bool skipCoalescing = false,
  }) async {
    if (r.headersBuilder != null) {
      // Built first, so that requests with other headers (such as another
      // user's token) do not share a fetch.
      try {
        await _callerStep(r, r.buildHeaders);
      } on Object catch (error, stack) {
        if (error is NetCacheNetworkException ||
            error is NetCacheTimeoutException) {
          final stale = await _staleOnError(r, entry, error);
          if (stale != null) return stale;
        }
        Error.throwWithStackTrace(error, stack);
      }
    }
    // With the version revalidated: a request that holds another version
    // of the entry does not take the 304 of this one.
    String keyFor(CacheEntry? conditional) => [
      r.key,
      r.post?.digest ?? '-',
      _signature(r.networkHeaders),
      identityHashCode(r.client),
      if (conditional == null) '-' else _versionOf(conditional),
      r.policy.name,
      r.maxRetries ?? '-',
    ].join('\u0000');
    final coalesceKey = keyFor(conditionalEntry);

    var shared = skipCoalescing ? null : _inFlight[coalesceKey];
    if (shared != null && shared.isAborted) shared = null;
    if (shared != null && shared.bodyStarted) {
      // Too late to share the body: wait for it to be stored, then start
      // over (normally answered from the store).
      try {
        await shared.done.timeout(responseTimeout + idleTimeout);
      } on Object {
        // Ignore: the request starts over below.
      }
      _checkOpenOrCancel(r);
      return _get(r, skipCoalescing: true);
    }
    final isLeader = shared == null;
    if (shared == null) {
      shared = _SharedFetch(coalesceKey)
        ..readStored = (entry, start) => _guardStore(
          () => _store.openReadRange(entry, start, entry.size),
          null,
          'read the cache',
        );
      if (!skipCoalescing) {
        _inFlight[coalesceKey] = shared;
        if (conditionalEntry != null) {
          shared.unconditionalKey = keyFor(null);
        }
      }
    }
    final fetch = shared;
    final participant = fetch.join(r.abort, r.url);
    if (!r.lowPriority) fetch.promote();
    // The stored response that stands in when the network fails: not the
    // one that a 304 removed from the store.
    CacheEntry? fallback() {
      final removed = fetch.removedEntry;
      return removed != null &&
              entry != null &&
              entry.storedAt == removed.storedAt &&
              entry.digest == removed.digest
          ? null
          : entry;
    }

    if (isLeader) {
      // A failure that a stale response can stand in for is not retried:
      // the stale response is returned at once.
      final leader = r.copyWith()
        ..keepsFailure = (failure) =>
            _staleReason(r, fallback(), failure) != null;
      unawaited(_runShared(fetch, leader, conditionalEntry));
    }

    final _Outcome outcome;
    try {
      outcome = await participant.outcome;
    } on Object catch (error, stack) {
      if (error is NetCacheNetworkException ||
          error is NetCacheTimeoutException) {
        final stale = await _staleOnError(r, fallback(), error);
        if (stale != null) return stale;
      }
      Error.throwWithStackTrace(error, stack);
    }

    switch (outcome) {
      case _NotModified(:final updated):
        participant.leave();
        final fr = _freshnessOf(updated, now());
        final served = await _serveStored(
          r,
          updated,
          fr,
          CacheSource.revalidated,
          null,
          countAsHit: false,
          onMissingBody: () => _get(
            r.copyWith(policy: CachePolicy.reload),
            skipCoalescing: true,
          ),
        );
        return served;
      case _Body(:final response, :final info):
        final status = response.statusCode;
        final stored = fallback();
        if (stored != null && const {500, 502, 503, 504}.contains(status)) {
          final stale = await _staleOnError(r, stored, status);
          if (stale != null) {
            participant.leave();
            return stale;
          }
        }
        final range = r.range;
        final length = response.headers.containsKey('content-encoding')
            ? null
            : response.contentLength;
        if (range != null && status == 200 && length != null) {
          final part = _rangeOfNetwork(
            r,
            participant,
            response,
            info,
            range,
            length,
          );
          if (part.statusCode == 206) _entryOfResponse[part] = shared.stored;
          return part;
        }
        final result = CachedStreamedResponse(
          participant.stream,
          status,
          cacheInfo: info,
          url: response is http.BaseResponseWithUrl
              ? (response as http.BaseResponseWithUrl).url
              : r.url,
          contentLength: response.contentLength,
          request: r.original,
          headers: response.headers,
          isRedirect: response.isRedirect,
          persistentConnection: response.persistentConnection,
          reasonPhrase: response.reasonPhrase,
        );
        _entryOfResponse[result] = shared.stored;
        return result;
    }
  }

  /// The part of a 200 [response] that the Range request [r] asks for,
  /// while the whole body is still received (and stored).
  CachedStreamedResponse _rangeOfNetwork(
    _Request r,
    _Participant participant,
    http.StreamedResponse response,
    CacheInfo info,
    ByteRange range,
    int length,
  ) {
    final part = range.within(length);
    final url = response is http.BaseResponseWithUrl
        ? (response as http.BaseResponseWithUrl).url
        : r.url;
    if (part == null) {
      unawaited(participant.stream.drain<void>().catchError((Object _) {}));
      return CachedStreamedResponse(
        const Stream<List<int>>.empty(),
        416,
        cacheInfo: info,
        url: url,
        contentLength: 0,
        request: r.original,
        headers: {
          'content-range': 'bytes */$length',
          'content-length': '0',
          'date': ?response.headers['date'],
        },
        reasonPhrase: 'Range Not Satisfiable',
      );
    }
    final (start, end) = part;
    return CachedStreamedResponse(
      sliceBody(participant.stream, start, end, drainRest: true),
      206,
      cacheInfo: info,
      url: url,
      contentLength: end - start,
      request: r.original,
      headers: {
        ...response.headers,
        'content-length': '${end - start}',
        'content-range': 'bytes $start-${end - 1}/$length',
      },
      persistentConnection: response.persistentConnection,
      reasonPhrase: 'Partial Content',
    );
  }

  /// Runs [callback], a header builder or URL resolver of the caller.
  /// Its failures count as network failures, so a stored response can
  /// still be served (for example when a download URL cannot be fetched
  /// offline).
  Future<T> _callerStep<T>(_Request r, Future<T> Function() callback) async {
    try {
      return await callback();
    } on Object catch (error, stack) {
      Error.throwWithStackTrace(convertNetworkError(error, r.url), stack);
    }
  }

  void _checkOpenOrCancel(_Request r) {
    if (_closed) throw NetCacheCancelledException(r.url);
  }

  /// Runs the network part of a shared fetch: sends the request, handles a
  /// 304, stores the body while it is passed to the participants.
  Future<void> _runShared(
    _SharedFetch shared,
    _Request r,
    CacheEntry? conditionalEntry,
  ) async {
    var resuming = false;
    try {
      await _callerStep(r, r.buildHeaders);
      final resolve = r.resolveUrl;
      final url = resolve != null ? await _callerStep(r, resolve) : r.url;
      r.resolvedUrl = url;
      var conditional = conditionalEntry;
      // The received part of an interrupted download, continued with a
      // Range request.
      var partial = conditional == null ? await _resumablePartial(r) : null;
      if (partial != null && _resuming.add(r.key)) resuming = true;
      for (;;) {
        final sent = _headerMap(r.networkHeaders);
        if (conditional != null) {
          final etag = conditional.etag;
          final lastModified = conditional.lastModified;
          if (etag != null) sent['if-none-match'] = etag;
          if (lastModified != null) sent['if-modified-since'] = lastModified;
        }
        if (partial != null) {
          sent['range'] = 'bytes=${partial.size}-';
          sent['if-range'] = _strongValidator(partial.headers)!;
        }
        final post = r.post;
        final network = await fetchFromNetwork(
          client: r.client,
          build: (trigger) => post != null
              ? _buildPost(r.original, url, sent, post.body, trigger)
              : _buildGet(r.original, url, sent, trigger),
          url: url,
          replayable: post == null || _mayRetry('POST', r.original),
          settings: _networkSettings,
          limiter: _limiter,
          clock: now,
          random: _random,
          abort: shared.abortTrigger,
          maxRetries: r.maxRetries,
          isFinal: r.keepsFailure,
          lowPriority: r.lowPriority,
          promote: shared.promoteTrigger,
        );
        if (network.statusCode == 304 && conditional != null) {
          final etag = network.headers['etag'];
          if (etag != null &&
              conditional.etag != null &&
              !_weakEtagEquals(etag, conditional.etag!)) {
            // The server answered for another version: download it.
            network.cancel();
            _log(LogLevel.debug, 'ETag mismatch on 304 for ${r.key}');
            conditional = null;
            continue;
          }
          network.cancel();
          final updated = await _applyNotModified(r, conditional, network);
          if (updated == null) {
            // Removed from the store: downloaded again for every
            // participant (the removed version no longer stands in when
            // that fails), and shared with requests that come meanwhile
            // and find no stored response, unless another fetch has them.
            shared.removedEntry = conditional;
            final alias = shared.unconditionalKey;
            final existing = alias == null ? null : _inFlight[alias];
            if (alias != null &&
                !shared.isAborted &&
                (existing == null || existing.isAborted)) {
              _inFlight[alias] = shared;
            }
            conditional = null;
            continue;
          }
          shared.complete(_NotModified(updated));
          return;
        }
        if (partial != null) {
          final status = network.statusCode;
          if (status == 206) {
            final resumed = await _resumedResponse(network, partial);
            if (resumed != null) {
              await _deliverBody(shared, r, resumed, sent, resumed: partial);
              return;
            }
          }
          if (status == 206 || status == 416) {
            // Not the rest of the partial body: download it all again.
            network.cancel();
            _log(
              LogLevel.debug,
              'Partial body of ${r.key} not continued ($status); '
              'downloading again',
            );
            unawaited(_removePartialIfSame(partial));
            partial = null;
            continue;
          }
          // A 200 replaces the partial body; another status leaves it
          // (a 404 or 410 removes it with the key).
          // Not waited for: it waits for the write lock, which a trim may
          // hold a while (and comes before this download's own keep).
          if (status == 200) unawaited(_removePartialIfSame(partial));
        }
        await _deliverBody(shared, r, network, sent);
        return;
      }
    } on Object catch (error, stack) {
      shared.fail(error, stack);
    } finally {
      if (resuming) _resuming.remove(r.key);
      if (identical(_inFlight[shared.key], shared)) {
        _inFlight.remove(shared.key);
      }
      final alias = shared.unconditionalKey;
      if (alias != null && identical(_inFlight[alias], shared)) {
        _inFlight.remove(alias);
      }
      shared.finish();
    }
  }

  /// The partial body to continue for [r], or null. Removes one that is
  /// too old.
  Future<CacheEntry?> _resumablePartial(_Request r) async {
    final sent = _headerMap(r.networkHeaders);
    if (!resume.enabled ||
        !_store.keepsPartialBodies ||
        !r.writeAllowed ||
        r.post != null ||
        sent.containsKey('range') ||
        // The response of an authorized request may not go where the
        // partial body is.
        (storeAuthorizedResponses != AuthorizedStorage.store &&
            isAuthorized(sent))) {
      return null;
    }
    final partial = await _guardStore(
      () => _store.partialBody(r.key),
      null,
      'read the cache',
    );
    if (partial == null) return null;
    // An authorized partial body (kept with AuthorizedStorage.store, before
    // the setting changed) is not continued into an entry kept otherwise.
    if (partial.authorized &&
        storeAuthorizedResponses != AuthorizedStorage.store) {
      unawaited(_removePartialIfSame(partial));
      return null;
    }
    if (!now().isBefore(partial.lastAccessedAt.add(resume.maxAge))) {
      unawaited(_removePartialIfSame(partial));
      return null;
    }
    if (_strongValidator(partial.headers) == null) {
      // Cannot be continued.
      unawaited(_removePartialIfSame(partial));
      return null;
    }
    if (!_matches(partial, r.networkHeaders)) return null;
    return partial;
  }

  /// The whole response for a 206 that continues [partial]: a 200 with the
  /// headers of the first response updated by the 206, whose body is the
  /// partial body followed by the 206's body. Null when the 206 is not the
  /// rest of [partial] (another range, length or validator).
  Future<NetworkResponse?> _resumedResponse(
    NetworkResponse network,
    CacheEntry partial,
  ) async {
    final headers = network.headers;
    final range = parseContentRange(headers['content-range']);
    final length = int.tryParse(partial.headers['content-length'] ?? '');
    final validator = _strongValidator(partial.headers);
    final etag = headers['etag'];
    final lastModified = headers['last-modified'];
    if (range == null ||
        length == null ||
        range.first != partial.size ||
        range.last != length - 1 ||
        (range.length != null && range.length != length) ||
        headers.containsKey('content-encoding') ||
        (etag != null && etag != partial.etag) ||
        (etag == null &&
            lastModified != null &&
            lastModified != partial.lastModified) ||
        validator == null) {
      return null;
    }
    final merged = {
      ...partial.headers,
      for (final MapEntry(:key, :value) in headers.entries)
        if (key != 'content-range' && key != 'content-length') key: value,
      'content-length': '$length',
    };
    // Opened before the writer continues the partial body.
    final stored = await _guardStore(
      () => _store.openReadPartial(partial),
      null,
      'read the cache',
    );
    if (stored == null) return null;
    final rest = network.body;
    Stream<List<int>> body() async* {
      yield* stored;
      yield* rest;
    }

    final whole = body();
    return network.replace(
      response: http.StreamedResponse(
        whole,
        200,
        contentLength: length,
        request: network.response.request,
        headers: merged,
        isRedirect: network.response.isRedirect,
        persistentConnection: network.response.persistentConnection,
        reasonPhrase: 'OK',
      ),
      body: whole,
    );
  }

  /// The strong validator of a response with [headers] (RFC 9110 8.8.2.2):
  /// its `ETag` unless weak, or else its `Last-Modified` when it is at
  /// least one second before its `Date`. Null when it has none.
  static String? _strongValidator(Map<String, String> headers) =>
      strongValidator(headers);

  Future<void> _removePartial(String key) =>
      _guardStore(() => _store.removePartial(key), null, 'update the cache');

  /// Removes [partial] unless another download kept another partial body
  /// for its key meanwhile. Under the write lock, like keeping one, so that
  /// none is kept between the check and the removal.
  Future<void> _removePartialIfSame(CacheEntry partial) =>
      _writeLock.run(() async {
        final kept = await _guardStore(
          () => _store.partialBody(partial.key),
          null,
          'read the cache',
        );
        if (kept == null ||
            kept.storedAt.millisecondsSinceEpoch !=
                partial.storedAt.millisecondsSinceEpoch ||
            kept.size != partial.size ||
            kept.etag != partial.etag ||
            kept.lastModified != partial.lastModified) {
          return;
        }
        await _removePartial(partial.key);
      });

  NetworkSettings get _networkSettings => NetworkSettings(
    responseTimeout: responseTimeout,
    idleTimeout: idleTimeout,
    retry: retry,
  );

  http.BaseRequest _buildGet(
    http.BaseRequest original,
    Uri url,
    Map<String, String> headers,
    Future<void> trigger,
  ) {
    final request = http.AbortableRequest('GET', url, abortTrigger: trigger);
    request.headers.addAll(headers);
    request
      ..followRedirects = original.followRedirects
      ..maxRedirects = original.maxRedirects
      ..persistentConnection = original.persistentConnection;
    return request;
  }

  http.BaseRequest _buildPost(
    http.BaseRequest original,
    Uri url,
    Map<String, String> headers,
    Uint8List body,
    Future<void> trigger,
  ) {
    final request = http.AbortableRequest('POST', url, abortTrigger: trigger);
    request.headers.addAll(headers);
    request
      ..bodyBytes = body
      ..followRedirects = original.followRedirects
      ..maxRedirects = original.maxRedirects
      ..persistentConnection = original.persistentConnection;
    return request;
  }

  /// Applies a 304 to the stored [entry]. Returns the updated entry, or
  /// null when the entry was removed from the store instead (see
  /// [AuthorizedStorage.memoryOnly]) and has to be downloaded again.
  Future<CacheEntry?> _applyNotModified(
    _Request r,
    CacheEntry entry,
    NetworkResponse network,
  ) async {
    // The age now counts from this validation: only the 304's own Age
    // (from a proxy) applies, not the one stored with the first response.
    final stored = entry.hasAllHeaders
        ? entry.headers
        : {
            ...?await _guardStore(
              () => _store.readHeaders(entry),
              null,
              'read the cache',
            ),
            ...entry.headers,
          };
    final headers = Map<String, String>.of(stored)..remove('age');
    for (final MapEntry(:key, :value) in network.headers.entries) {
      final name = key.toLowerCase();
      if (_notUpdatedBy304.contains(name) ||
          _hopByHop.contains(name) ||
          (name == 'set-cookie' && !_keepsSetCookie)) {
        continue;
      }
      headers[name] = value;
    }
    // Headers sent with authorization mark the entry, so that
    // clearAuthorized removes it. A shared cache marks it only when the
    // new headers do not allow anyone to get it, and then no longer
    // returns it (see _sharedForbids).
    final sentAuthorized = isAuthorized(_headerMap(r.networkHeaders));
    final authorized =
        entry.authorized ||
        (sentAuthorized &&
            (!shared ||
                _sharedRule(
                      CacheControl.parse(headers['cache-control']),
                      true,
                    ) !=
                    null));
    final updated = entry.copyWith(
      headers: headers,
      requestTime: network.requestTime,
      responseTime: network.responseTime,
      lastAccessedAt: now(),
      clearFreshUntilOverride: true,
      authorized: authorized,
    );
    // Without storing authorized responses, an authorized 304 leaves the
    // stored entry as it was.
    var kept =
        authorized &&
        !shared &&
        storeAuthorizedResponses == AuthorizedStorage.none;
    // With AuthorizedStorage.memoryOnly, an authorized entry moves to
    // memory with its body, read here, outside the write lock: reading
    // may wait for a file. One too large for memory stays as it was,
    // unless it was stored as authorized (by AuthorizedStorage.store):
    // SplitStore.update removes that one, and the caller downloads it
    // again.
    final store = _store;
    final moving = !kept && authorized && store is SplitStore
        ? await _guardStore(
            () => store.readToMove(entry),
            null,
            'read the cache',
          )
        : null;
    if (!kept && authorized && store is SplitStore && moving == null) {
      // In memory already, it is updated there; otherwise it stays as it
      // was.
      final current = await _guardStore(
        () => store.get(entry.id),
        null,
        'read the cache',
      );
      kept = current == null || !current.authorized;
    }
    var removed = false;
    final updatedInStore =
        !kept &&
        await _writeLock.run(() async {
          if (_closed || _signedOutSince(r, authorized)) return false;
          // Unless the entry was replaced meanwhile by another version.
          final current = await _guardStore(
            () => _store.get(entry.id),
            null,
            'read the cache',
          );
          if (current == null ||
              current.storedAt != entry.storedAt ||
              current.digest != entry.digest) {
            return false;
          }
          await _guardStore(
            () => moving != null && store is SplitStore
                ? store.move(_withEvictionTime(updated), moving)
                : _store.update(_withEvictionTime(updated)),
            null,
            'update the cache',
          );
          // A memoryOnly store removes an authorized entry that stays on
          // disk, and may have had no room for one that moved.
          final stillStored =
              await _guardStore(
                () => _store.get(entry.id),
                null,
                'read the cache',
              ) !=
              null;
          removed = !stillStored;
          return stillStored;
        });
    _stats = _stats.add(revalidations: 1);
    if (updatedInStore) {
      final fr = _freshnessOf(updated, now());
      _emit(
        CacheChange(
          key: updated.key,
          type: CacheChangeType.notModified,
          info: _infoFor(updated, fr, CacheSource.revalidated),
        ),
      );
    }
    _log(LogLevel.debug, '304 Not Modified: ${r.key}');
    return removed ? null : updated;
  }

  /// Classifies a full response, then passes its body to the participants
  /// of [shared] while writing it to the store. With [resumed], [network]
  /// is the whole response made from that partial body and the rest of
  /// it (see [_resumedResponse]).
  Future<void> _deliverBody(
    _SharedFetch shared,
    _Request r,
    NetworkResponse network,
    Map<String, String> sentHeaders, {
    CacheEntry? resumed,
  }) async {
    final response = network.response;
    final status = response.statusCode;
    final headers = response.headers;
    final responseCc = CacheControl.parse(headers['cache-control']);
    final requestCc = r.requestCc;

    final post = r.post;
    if ((status == 404 || status == 410) && r.writeAllowed) {
      if (post == null) {
        await _removeKey(r.key, CacheChangeType.invalidated);
      } else {
        await _removePostVariants(r.key, sentHeaders, post.marker);
      }
    }

    // A body continued from the partial body of an authorized request is
    // authorized too.
    final authorized =
        isAuthorized(sentHeaders) || (resumed?.authorized ?? false);
    final unstorable = r.writeAllowed
        ? _whyNotStorable(
            status,
            headers,
            responseCc,
            requestCc,
            authorized,
            post: post != null,
          )
        : requestCc.noStore
        ? NotStoredReason.noStore
        : NotStoredReason.policy;
    final storable = unstorable == null;
    final encoded = headers.containsKey('content-encoding');
    final declaredLength = encoded ? null : response.contentLength;
    final tooLarge = declaredLength != null && declaredLength > _largestBody;

    final varyValues = {
      ..._varyValues(headers['vary'], sentHeaders),
      if (post != null) CacheEntry.postRequest: post.marker,
    };
    final id = entryId(r.key, varyValues);
    final url = r.resolvedUrl ?? r.url;
    var entry = CacheEntry(
      id: id,
      key: r.key,
      url: url,
      statusCode: status,
      reasonPhrase: response.reasonPhrase,
      headers: _storedHeaders(headers),
      varyValues: varyValues,
      requestTime: network.requestTime,
      responseTime: network.responseTime,
      storedAt: network.responseTime,
      lastAccessedAt: network.responseTime,
      fileExtension: fileExtension(
        preferred: r.fileExtension,
        contentType: headers['content-type'],
        url: url,
      ),
      authorized: authorized && !this.shared,
    );
    if (post != null) {
      // freshFor, or the response's own lifetime when it is shorter.
      var until = network.responseTime.add(post.freshFor);
      if (hasExplicitFreshness(headers, responseCc, shared: this.shared)) {
        final own = _freshnessOf(entry, now()).freshUntil;
        if (own.isBefore(until)) until = own;
      }
      entry = entry.copyWith(freshUntilOverride: until);
    }

    CacheWriter? writer;
    if (storable && !tooLarge) {
      writer = await _guardStore<CacheWriter?>(
        () async {
          if (resumed == null) return _store.openWrite(entry);
          try {
            return await _store.openWriteAfterPartial(entry, resumed);
          } on StateError {
            // The partial body was removed meanwhile (cleared, for
            // example): the body is passed on, and not stored.
            return null;
          }
        },
        null,
        'write to the cache',
      );
    }
    // Whether the received part is kept when the download is interrupted.
    final resumable =
        writer != null &&
        resume.enabled &&
        _store.keepsPartialBodies &&
        post == null &&
        status == 200 &&
        declaredLength != null &&
        _strongValidator(headers) != null &&
        splitHeaderList(headers['accept-ranges'] ?? '')
            .any((unit) => unit.trim().toLowerCase() == 'bytes') &&
        // Not for a range the caller asked for.
        (resumed != null || !sentHeaders.containsKey('range'));
    // The bytes of the partial body, already in the writer.
    final skip = resumed?.size ?? 0;
    final rememberError =
        r.writeAllowed &&
        post == null &&
        !storable &&
        !(authorized &&
            (this.shared ||
                storeAuthorizedResponses == AuthorizedStorage.none)) &&
        !(this.shared && responseCc.has('private')) &&
        (status == 404 || status == 410) &&
        !responseCc.noStore &&
        !requestCc.noStore &&
        freshness.errorCacheDuration > Duration.zero;

    final fr = _freshnessOf(entry, now());
    final info = CacheInfo(
      source: CacheSource.network,
      cacheKey: r.key,
      freshUntil: storable ? fr.freshUntil : null,
      requiresRevalidation: storable && fr.noCache,
      staleWhileRevalidateUntil: storable ? fr.staleWhileRevalidateUntil : null,
      staleIfErrorUntil: storable ? _staleIfErrorUntil(fr, requestCc) : null,
      age: fr.currentAge,
      storedAt: writer != null ? entry.storedAt : null,
      etag: headers['etag'],
      lastModified: headers['last-modified'],
      isHeuristicFreshness: storable && fr.heuristic,
      storedWithAuthorization: writer != null && authorized && !this.shared,
      size: declaredLength,
      isStored: writer != null,
      notStoredReason: writer != null
          ? null
          : unstorable ??
                (tooLarge
                    ? NotStoredReason.tooLarge
                    : NotStoredReason.storeFailed),
      resumedFrom: resumed?.size,
    );
    _stats = _stats.add(misses: 1);

    final digestSink = _DigestSink();
    final digest = sha256.startChunkedConversion(digestSink);
    final remembered = rememberError ? BytesBuilder(copy: false) : null;
    var received = 0;
    var writing = writer != null;
    shared.storing = writing;
    final completer = Completer<void>();
    StreamSubscription<List<int>>? subscription;
    // Ends the write of an interrupted download: keeps the received part
    // when the download can continue later, or else discards it.
    Future<void> interrupted() {
      writing = false;
      // The bytes of a resumed partial body are in the writer already,
      // even those not passed on yet.
      final have = max(received, skip);
      if (!resumable || have < resume.minBytes || have >= declaredLength) {
        return _abortWriter(writer!);
      }
      return _keepPartial(
        writer!,
        entry.copyWith(
          size: have,
          headers: {...entry.headers, 'content-length': '$declaredLength'},
          storedAt: now(),
          lastAccessedAt: now(),
        ),
        r,
      );
    }

    CacheEntry? stored;
    shared.onAbandoned = () {
      // Every participant left: stop the download.
      network.cancel();
      subscription?.cancel().ignore();
      if (writing) unawaited(interrupted());
      if (!completer.isCompleted) completer.complete();
    };
    shared.complete(_Body(response, info));
    shared.bodyStarted = true;
    if (completer.isCompleted) return;
    var paused = false;
    shared.onFlowChanged = () {
      final sub = subscription;
      if (sub == null) return;
      final wants = shared.wantsData;
      if (!wants && !paused) {
        paused = true;
        sub.pause();
      } else if (wants && paused) {
        paused = false;
        sub.resume();
      }
    };
    subscription = network.body.listen(
      (chunk) {
        final before = received;
        received += chunk.length;
        // The bytes of a partial body came from the store.
        final fromNetwork = received <= skip
            ? 0
            : before >= skip
            ? chunk.length
            : received - skip;
        _stats = _stats.add(networkBytes: fromNetwork);
        if (writing) {
          if (received > _largestBody) {
            writing = false;
            shared.stopStoring();
            unawaited(_abortWriter(writer!));
          } else {
            try {
              if (fromNetwork == chunk.length) {
                writer!.add(chunk);
              } else if (fromNetwork > 0) {
                writer!.add(chunk.sublist(chunk.length - fromNetwork));
              }
              digest.add(chunk);
            } on Object catch (error, stack) {
              writing = false;
              shared.stopStoring();
              _reportError(
                NetCacheStoreException('Writing to the cache failed', error),
                stack,
              );
              unawaited(_abortWriter(writer!));
            }
          }
        }
        if (remembered != null && received <= _maxRememberedErrorBody) {
          remembered.add(chunk);
        }
        shared.add(chunk);
      },
      onError: (Object error, StackTrace stack) {
        if (writing) unawaited(interrupted());
        shared.addError(error, stack);
        if (!completer.isCompleted) completer.complete();
      },
      onDone: () async {
        try {
          if (writing) {
            writing = false;
            final complete =
                declaredLength == null || declaredLength == received;
            if (!complete) {
              _log(
                LogLevel.warning,
                'Incomplete body for ${r.key}: $received of $declaredLength '
                'bytes; not stored',
              );
              writing = true;
              await interrupted();
            } else {
              digest.close();
              entry = entry.copyWith(
                size: received,
                digest: _digestOf(digestSink.value),
              );
              stored = await _commit(writer!, entry, r);
            }
          }
          if (remembered != null && !_signedOutSince(r, authorized)) {
            // A larger body is remembered as empty: the status is what
            // saves the requests.
            _rememberError(
              r.key,
              response,
              received <= _maxRememberedErrorBody
                  ? remembered.takeBytes()
                  : Uint8List(0),
              authorized: authorized,
            );
          }
        } finally {
          shared.close(stored: stored);
          if (!completer.isCompleted) completer.complete();
        }
      },
      cancelOnError: true,
    );
    await completer.future;
  }

  /// Keeps what [writer] wrote as the partial body [partial], so that the
  /// next request for its key continues the download.
  Future<void> _keepPartial(
    CacheWriter writer,
    CacheEntry partial,
    _Request r,
  ) async {
    // Before the lock: the writer may wait for a file (see
    // StagedCacheWriter).
    await finishWriting(writer);
    return _writeLock.run(() async {
      if (_closed || _signedOutSince(r, partial.authorized)) {
        await _abortWriter(writer);
        return;
      }
      try {
        if (await _store.keepPartial(writer, partial)) {
          _log(
            LogLevel.debug,
            'Kept ${partial.size} B of ${partial.key} to continue later',
          );
          await _enforceLimits(protect: const {}, keepPartial: partial.key);
        }
      } on Object catch (error, stack) {
        _reportError(
          NetCacheStoreException(
            'Keeping the partial body of ${partial.key} failed',
            error,
          ),
          stack,
        );
      }
    });
  }

  Future<void> _abortWriter(CacheWriter writer) async {
    try {
      await writer.abort();
    } on Object catch (error, stack) {
      _reportError(
        NetCacheStoreException('Discarding a cache write failed', error),
        stack,
      );
    }
  }

  /// Commits [writer] as [entry]; returns the stored entry, or null when it
  /// was not stored.
  Future<CacheEntry?> _commit(
    CacheWriter writer,
    CacheEntry entry,
    _Request r,
  ) async {
    // Before the lock: the writer may wait for a file (see
    // StagedCacheWriter).
    await finishWriting(writer);
    return _writeLock.run(() async {
      if (_closed || _signedOutSince(r, entry.authorized)) {
        await _abortWriter(writer);
        return null;
      }
      try {
        final previous = await _store.get(entry.id);
        final siblings = await _store.variants(entry.key);
        final committed = await writer.commit(_withEvictionTime(entry));
        // Remove other variants that this request would have selected:
        // the new response supersedes them.
        for (final sibling in siblings) {
          if (sibling.id != committed.id &&
              _matches(sibling, r.networkHeaders, r.post?.marker)) {
            await _store.remove(sibling.id);
          }
        }
        final type = previous == null
            ? CacheChangeType.stored
            : _sameDigest(previous.digest, committed.digest)
            ? CacheChangeType.notModified
            : CacheChangeType.updated;
        await _enforceLimits(protect: {committed.id});
        final fr = _freshnessOf(committed, now());
        _emit(
          CacheChange(
            key: committed.key,
            type: type,
            info: _infoFor(committed, fr, CacheSource.network),
          ),
        );
        _log(LogLevel.debug, 'Stored ${committed.key} (${committed.size} B)');
        return committed;
      } on NetCacheStoreFullException catch (error) {
        // Expected when the browser's storage is used up: not an error.
        _log(LogLevel.info, 'Not stored: ${entry.key} ($error)');
        await _abortWriter(writer);
      } on Object catch (error, stack) {
        _reportError(
          NetCacheStoreException('Storing ${entry.key} failed', error),
          stack,
        );
        await _abortWriter(writer);
      }
      return null;
    });
  }

  void _revalidateInBackground(_Request r, CacheEntry entry) {
    // One at a time for each version of the entry.
    final version = _versionOf(entry);
    if (!_revalidating.add(version)) return;
    final background = r.copyWith(
      policy: CachePolicy.revalidate,
      abort: _combineAbort(const []),
      withoutRange: true,
    )..lowPriority = true;
    unawaited(() async {
      try {
        final response = await _fetch(
          background,
          entry: entry,
          conditionalEntry: conditionalRequests && entry.hasValidators
              ? entry
              : null,
        );
        await response.stream.drain<void>();
        if (response.statusCode >= 400) {
          throw NetCacheHttpStatusException(
            response.statusCode,
            uri: r.url,
            reasonPhrase: response.reasonPhrase,
            cacheInfo: response.cacheInfo,
          );
        }
      } on Object catch (error, stack) {
        // Not returned to any caller: logged, and passed to onError.
        if (error is! NetCacheCancelledException) {
          _log(
            LogLevel.info,
            'Background revalidation of ${r.key} failed',
            error: error,
            stackTrace: stack,
          );
          _callOnError(error, stack);
        }
      } finally {
        _revalidating.remove(version);
      }
    }());
  }

  /// Returns a stale response for [entry] after the network failed with
  /// [failure] (an error or a status code), if the response and the
  /// request allow it.
  Future<CachedStreamedResponse?> _staleOnError(
    _Request r,
    CacheEntry? entry,
    Object failure,
  ) async {
    final reason = _staleReason(r, entry, failure);
    if (reason == null || entry == null) return null;
    _log(LogLevel.info, 'Returning a stale response for ${r.key} ($reason)');
    try {
      return await _serveStored(
        r,
        entry,
        _freshnessOf(entry, now()),
        CacheSource.staleIfError,
        reason,
        staleReasonFor: (replacement) => _staleReason(r, replacement, failure),
      );
    } on _NoStandIn {
      // Stored again meanwhile, as a response that cannot stand in.
      return null;
    }
  }

  /// Why [entry] can be returned stale after the network failed with
  /// [failure] (a network error, a timeout or a server error status), or
  /// null if it cannot.
  StaleReason? _staleReason(_Request r, CacheEntry? entry, Object failure) {
    if (entry == null || r.policy != CachePolicy.standard) return null;
    final StaleReason reason;
    switch (failure) {
      case NetCacheTimeoutException() || NetCacheNetworkException():
        reason = StaleReason.offline;
      case 500 || 502 || 503 || 504:
        reason = StaleReason.staleIfError;
      default:
        return null;
    }
    final fr = _freshnessOf(entry, now());
    if (fr.forbidsStale) return null;
    final staleness = fr.staleness;
    final sie = _maxDuration(
      fr.staleIfError,
      r.requestCc.staleIfError == null
          ? null
          : Duration(seconds: r.requestCc.staleIfError!),
    );
    final withinStaleIfError = sie != null && staleness <= sie;
    final offline = reason == StaleReason.offline;
    final withinOffline =
        offline &&
        serveStaleWhenOffline &&
        (maxOfflineStaleness == null || staleness <= maxOfflineStaleness!);
    if (!withinStaleIfError && !withinOffline) return null;
    return reason;
  }

  Future<CachedStreamedResponse> _serveStored(
    _Request r,
    CacheEntry entry,
    Freshness fr,
    CacheSource source,
    StaleReason? staleReason, {
    bool countAsHit = true,
    Future<CachedStreamedResponse> Function()? onMissingBody,
    StaleReason? Function(CacheEntry replacement)? staleReasonFor,
    Future<CachedStreamedResponse> Function()? lookUpAgain,
  }) async {
    // A Range request gets part of a stored 200 response (RFC 9110 14).
    final range = r.range;
    final (int, int)? part;
    if (range != null && entry.statusCode == 200) {
      part = range.within(entry.size);
      if (part == null) {
        return _unsatisfiable(
          r,
          entry,
          fr,
          source,
          staleReason,
          countAsHit: countAsHit,
        );
      }
    } else {
      part = null;
    }
    final stored = await _guardStore<StoredResponse?>(
      () => part == null
          ? _store.openRead(entry)
          : _store.openReadRange(entry, part.$1, part.$2),
      null,
      'read the cache',
    );
    final replacement = stored?.replacedBy;
    if (stored != null && replacement != null) {
      // Replaced meanwhile (by another tab or request, for example):
      // served as the entry it now is, when it can be served without
      // asking the server, and otherwise looked up again.
      unawaited(stored.body.listen(null).cancel());
      // Found by a lookup: looked up again, for the request's directives.
      if (lookUpAgain != null) return lookUpAgain();
      final current = _freshnessOf(replacement, now());
      var reason = current.isFresh ? null : staleReason;
      if (!current.isFresh && staleReasonFor != null) {
        // Standing in for a failed request: only if it may itself.
        reason = staleReasonFor(replacement);
        if (reason == null) throw const _NoStandIn();
      }
      if (!current.isFresh && current.forbidsStale) {
        if (onMissingBody != null) return onMissingBody();
        return _get(r, skipCoalescing: true);
      }
      return _serveStored(
        r,
        replacement,
        current,
        // A fresh replacement is not served stale.
        current.isFresh && staleReason != null ? CacheSource.cache : source,
        reason,
        countAsHit: countAsHit,
        onMissingBody: onMissingBody,
        staleReasonFor: staleReasonFor,
      );
    }
    if (stored == null) {
      _log(LogLevel.warning, 'The body of ${entry.key} is missing; refetching');
      await _guardStore(
        () => _store.remove(entry.id),
        null,
        'update the cache',
      );
      if (onMissingBody != null) return onMissingBody();
      if (r.policy == CachePolicy.cacheOnly) {
        return _cacheMiss(r, CacheMissReason.notStored);
      }
      return _get(r.copyWith(policy: CachePolicy.reload), skipCoalescing: true);
    }
    final accessed = now();
    unawaited(
      _guardStore(
        () => _store.touch(entry.id, accessed),
        null,
        'update the cache',
      ),
    );
    final length = part == null ? entry.size : part.$2 - part.$1;
    if (staleReason != null) {
      _stats = _stats.add(staleServed: 1, cacheBytes: length);
    } else if (countAsHit) {
      _stats = _stats.add(hits: 1, cacheBytes: length);
    } else {
      _stats = _stats.add(cacheBytes: length);
    }
    final info = _infoFor(
      entry,
      fr,
      source,
      staleReason: staleReason,
      requestCc: r.requestCc,
    );
    final response = CachedStreamedResponse(
      _abortable(stored.body, r.abort, r.url),
      part == null ? entry.statusCode : 206,
      cacheInfo: info,
      url: entry.url,
      contentLength: length,
      request: r.original,
      headers: {
        // The entry's own headers are the latest when it holds only some.
        ...stored.headers,
        ...entry.headers,
        'content-length': '$length',
        if (part != null)
          'content-range': 'bytes ${part.$1}-${part.$2 - 1}/${entry.size}',
        // Served without asking the server: the cache states the age
        // (RFC 9111 4 and 5.1). After a 304, the headers stay as the server
        // and any proxy sent them.
        if (source != CacheSource.revalidated)
          'age': '${_ageSeconds(fr.currentAge)}',
      },
      reasonPhrase: entry.reasonPhrase,
    );
    _entryOfResponse[response] = Future.value(entry);
    return response;
  }

  /// A 416 for a Range request outside the stored body of [entry].
  CachedStreamedResponse _unsatisfiable(
    _Request r,
    CacheEntry entry,
    Freshness fr,
    CacheSource source,
    StaleReason? staleReason, {
    required bool countAsHit,
  }) {
    unawaited(
      _guardStore(
        () => _store.touch(entry.id, now()),
        null,
        'update the cache',
      ),
    );
    if (staleReason != null) {
      _stats = _stats.add(staleServed: 1);
    } else if (countAsHit) {
      _stats = _stats.add(hits: 1);
    }
    return CachedStreamedResponse(
      const Stream<List<int>>.empty(),
      416,
      cacheInfo: _infoFor(
        entry,
        fr,
        source,
        staleReason: staleReason,
        requestCc: r.requestCc,
      ),
      url: entry.url,
      contentLength: 0,
      request: r.original,
      headers: {
        'content-range': 'bytes */${entry.size}',
        'content-length': '0',
        'date': ?entry.headers['date'],
      },
      reasonPhrase: 'Range Not Satisfiable',
    );
  }

  CachedStreamedResponse _cacheMiss(_Request r, CacheMissReason reason) {
    return CachedStreamedResponse(
      const Stream<List<int>>.empty(),
      504,
      cacheInfo: CacheInfo(
        source: CacheSource.cacheMiss,
        cacheKey: r.key,
        missReason: reason,
      ),
      url: r.url,
      contentLength: 0,
      request: r.original,
      headers: const {'content-length': '0'},
      reasonPhrase: 'Gateway Timeout',
    );
  }

  Future<CachedStreamedResponse> _passThroughGet(_Request r) async {
    await _callerStep(r, r.buildHeaders);
    final resolve = r.resolveUrl;
    final url = resolve != null ? await _callerStep(r, resolve) : r.url;
    final sent = r.networkHeaders;
    final network = await fetchFromNetwork(
      client: r.client,
      build: (trigger) => _buildGet(r.original, url, sent, trigger),
      url: url,
      replayable: true,
      settings: _networkSettings,
      limiter: _limiter,
      clock: now,
      random: _random,
      abort: r.abort,
      maxRetries: r.maxRetries,
    );
    final response = network.response;
    final notModified = response.statusCode == 304;
    _stats = _stats.add(misses: notModified ? 0 : 1);
    return CachedStreamedResponse(
      _counted(network.body),
      response.statusCode,
      cacheInfo: CacheInfo(
        source: notModified
            ? CacheSource.notModifiedPassthrough
            : CacheSource.network,
        cacheKey: r.key,
        etag: response.headers['etag'],
        lastModified: response.headers['last-modified'],
      ),
      url: response is http.BaseResponseWithUrl
          ? (response as http.BaseResponseWithUrl).url
          : url,
      contentLength: response.contentLength,
      request: r.original,
      headers: response.headers,
      isRedirect: response.isRedirect,
      persistentConnection: response.persistentConnection,
      reasonPhrase: response.reasonPhrase,
    );
  }

  /// Sends a request other than GET. Successful unsafe requests invalidate
  /// the stored responses of their URL (RFC 9111 4.4), unless not to
  /// [invalidate] (a POST with `CachePost`, which only reads).
  Future<CachedStreamedResponse> _passThrough(
    _Request r, {
    bool invalidate = true,
    NotStoredReason? notStoredReason,
  }) async {
    final original = r.original;
    final replayable = _mayRetry(r.method, original);
    final network = await fetchFromNetwork(
      client: r.client,
      build: (trigger) =>
          copyRequest(
            original,
            url: original.url,
            headers: original.headers,
            abortTrigger: trigger,
          ) ??
          original,
      url: original.url,
      replayable: replayable,
      settings: _networkSettings,
      limiter: _limiter,
      clock: now,
      random: _random,
      abort: r.abort,
      maxRetries: r.maxRetries,
    );
    final response = network.response;
    final status = response.statusCode;
    if (invalidate &&
        !_safeMethods.contains(r.method) &&
        status >= 200 &&
        status < 400) {
      await _invalidateAfterUnsafe(original.url, response.headers);
    } else if (r.method == 'HEAD' && status == 200) {
      await _applyHead(r, network);
    }
    return CachedStreamedResponse(
      _counted(network.body),
      status,
      cacheInfo: CacheInfo(
        source: CacheSource.network,
        cacheKey: r.key,
        notStoredReason: notStoredReason,
      ),
      url: response is http.BaseResponseWithUrl
          ? (response as http.BaseResponseWithUrl).url
          : original.url,
      contentLength: response.contentLength,
      request: original,
      headers: response.headers,
      isRedirect: response.isRedirect,
      persistentConnection: response.persistentConnection,
      reasonPhrase: response.reasonPhrase,
    );
  }

  /// Whether a request other than GET may be sent again (see
  /// [RetryOptions.maxRetries]).
  bool _mayRetry(String method, http.BaseRequest request) {
    // A streamed body cannot be sent again.
    if (request is! http.Request) return false;
    return switch (method) {
      'HEAD' || 'OPTIONS' => true,
      'PUT' || 'DELETE' => retry.retryPutAndDelete,
      'POST' || 'PATCH' =>
        retry.retryWithIdempotencyKey &&
            request.headers.keys.any(
              (name) => name.toLowerCase() == 'idempotency-key',
            ),
      _ => false,
    };
  }

  Stream<List<int>> _counted(Stream<List<int>> body) => body.map((chunk) {
    _stats = _stats.add(networkBytes: chunk.length);
    return chunk;
  });

  /// Uses a HEAD response to refresh the headers of the stored GET response
  /// with the same validators, or invalidates it when they differ
  /// (RFC 9111 4.3.5).
  Future<void> _applyHead(_Request r, NetworkResponse network) async {
    final variants = await _guardStore(
      () => _store.variants(r.key),
      const <CacheEntry>[],
      'read the cache',
    );
    final entry = _select(variants, r.headers);
    if (entry == null) return;
    final etag = network.headers['etag'];
    final lastModified = network.headers['last-modified'];
    final sameEtag = etag != null && entry.etag != null
        ? _strongEtagEquals(etag, entry.etag!)
        : null;
    final sameLastModified = etag == null && lastModified != null
        ? lastModified == entry.lastModified
        : null;
    final matches = sameEtag ?? sameLastModified;
    if (matches == null) return;
    if (matches) {
      await _applyNotModified(r, entry, network);
    } else {
      await _guardStore(
        () => _store.remove(entry.id),
        null,
        'update the cache',
      );
      _emit(CacheChange(key: entry.key, type: CacheChangeType.invalidated));
    }
  }

  /// Removes the stored responses to the POST requests of [key] that
  /// [headers] and [marker] select.
  Future<void> _removePostVariants(
    String key,
    Map<String, String> headers,
    String marker,
  ) async {
    final variants = await _guardStore(
      () => _store.variants(key),
      const <CacheEntry>[],
      'read the cache',
    );
    var removed = false;
    for (final variant in variants) {
      if (!_matches(variant, headers, marker)) continue;
      await _guardStore(
        () => _store.remove(variant.id),
        null,
        'update the cache',
      );
      removed = true;
    }
    if (removed) {
      _emit(CacheChange(key: key, type: CacheChangeType.invalidated));
    }
  }

  Future<void> _invalidateAfterUnsafe(
    Uri url,
    Map<String, String> headers,
  ) async {
    final targets = <String>{normalizeUrl(url)};
    for (final name in const ['location', 'content-location']) {
      final value = headers[name];
      if (value == null) continue;
      final target = Uri.tryParse(value.trim());
      if (target == null) continue;
      final resolved = url.resolveUri(target);
      if (resolved.scheme == url.scheme &&
          resolved.host == url.host &&
          resolved.port == url.port) {
        targets.add(normalizeUrl(resolved));
      }
    }
    for (final key in targets) {
      _negative.remove(key);
      await _removeKey(key, CacheChangeType.invalidated);
    }
  }

  // ---------------------------------------------------------------------
  // Management
  // ---------------------------------------------------------------------

  /// The cache key for [target]: a [Uri], an `http.BaseRequest` or a [String]
  /// that is an absolute http(s) URL gives the normalized URL (lower-case
  /// scheme and host, no default port or fragment); any other string is a key
  /// as it is. [CacheChange.key] and [CacheEntry.key] use the same form.
  static String keyOf(Object target) => keyFor(target);

  /// The cache metadata of the stored response for [target], without
  /// using the network. [target] is a key, a URL ([String] or [Uri]) or an
  /// `http.BaseRequest` (whose headers select among `Vary` variants).
  /// Returns null when nothing is stored. A key or URL whose only stored
  /// responses answer POST requests (see [CachePost]) gives the newest of
  /// them; a request gives only a response to GET.
  Future<CacheInfo?> peek(Object target) async {
    _checkOpen();
    final entry = await _lookup(target);
    if (entry == null) return null;
    return _infoFor(entry, _freshnessOf(entry, now()), CacheSource.cache);
  }

  /// Whether a response for [target] is stored (fresh or not); see [peek].
  Future<bool> contains(Object target) async => await peek(target) != null;

  /// The stored entry that [response] (from [send]) was served from or
  /// stored as, while it is still stored unchanged; null otherwise. For a
  /// response from the network, call it after reading the body.
  @internal
  Future<CacheEntry?> entryOf(CachedStreamedResponse response) async {
    final entry = await _entryOfResponse[response];
    if (entry == null) return null;
    final current = await _guardStore(
      () => _store.get(entry.id),
      null,
      'read the cache',
    );
    if (current == null ||
        current.storedAt.millisecondsSinceEpoch !=
            entry.storedAt.millisecondsSinceEpoch) {
      return null;
    }
    return current;
  }

  /// The stored body of [entry] and the entry it belongs to ([entry], or
  /// the one stored again with its id meanwhile), or null when it is gone.
  @internal
  Future<(Stream<List<int>>, CacheEntry)?> openStoredBody(
    CacheEntry entry,
  ) async {
    final stored = await _store.openRead(entry);
    if (stored == null) return null;
    return (stored.body, stored.replacedBy ?? entry);
  }

  /// All stored response headers of [entry] (the entries of [entries] may
  /// hold only some, see [CacheEntry.hasAllHeaders]), or null when it is
  /// gone.
  Future<Map<String, String>?> storedHeaders(CacheEntry entry) async {
    _checkOpen();
    if (entry.hasAllHeaders) return entry.headers;
    return _guardStore(() => _store.readHeaders(entry), null, 'read the cache');
  }

  /// The stored entries.
  ///
  /// Builds every entry and holds them all in memory, which takes time in
  /// proportion to the number of entries. A `DiskStore` returns to the
  /// event loop between slices meanwhile, but with tens of thousands of
  /// entries the garbage collector may still pause the isolate for
  /// several milliseconds. Use [count] for the number alone, and
  /// [remove], [removeWhere] or [clearAuthorized] to remove entries.
  Future<List<CacheEntry>> entries() async {
    _checkOpen();
    return _store.entries();
  }

  /// The cache metadata of a stored [entry].
  CacheInfo infoFor(CacheEntry entry) =>
      _infoFor(entry, _freshnessOf(entry, now()), CacheSource.cache);

  /// The total size of the stored bodies in bytes.
  Future<int> totalBytes() async {
    _checkOpen();
    return _store.totalBytes();
  }

  /// The number of stored entries.
  Future<int> count() async {
    _checkOpen();
    return _store.entryCount();
  }

  /// Removes the stored responses for [target]: every variant of its key
  /// and, when [target] is a URL, the entries downloaded from that URL
  /// under another key. Returns how many entries were removed.
  Future<int> remove(Object target) async {
    _checkOpen();
    final key = keyFor(target);
    _negative.remove(key);
    var removed = await _removeKey(key, CacheChangeType.invalidated);
    final url = switch (target) {
      Uri() => target,
      http.BaseRequest() => target.url,
      String() => parseRequestUrl(target),
      _ => null,
    };
    if (url != null) {
      // The entries stored under another key (with a cacheKey).
      final text = url.toString();
      final normalized = normalizeUrl(url);
      removed += (await _removeMatching((entry) {
        if (entry.url == text || entry.key == normalized) return true;
        // Stored under the key of its own URL, which is not [normalized].
        if (entry.url == entry.key) return false;
        try {
          return normalizeUrl(Uri.parse(entry.url)) == normalized;
        } on FormatException {
          return false;
        }
      }, emitEach: true)).length;
    }
    return removed;
  }

  /// Removes every entry for which [test] returns true. Returns how many
  /// were removed.
  ///
  /// The entries are tested a slice at a time, returning to the event loop
  /// between slices.
  Future<int> removeWhere(bool Function(CacheEntry entry) test) async {
    _checkOpen();
    final ids = await _guardStore(
      () => _store.findIds((_) => true),
      const <String>[],
      'read the cache',
    );
    var removed = 0;
    final watch = Stopwatch()..start();
    for (final id in ids) {
      if (watch.elapsedMicroseconds > 500) {
        await yieldSlice(watch);
        watch.reset();
      }
      final entry = await _guardStore(
        () => _store.get(id),
        null,
        'read the cache',
      );
      if (entry == null || !test(entry)) continue;
      await _removeEntry(entry.id, entry.key, emit: true);
      removed++;
    }
    endSlice(watch);
    return removed;
  }

  /// Removes the entries for which [test] returns true, and returns their
  /// keys (one per entry).
  Future<List<String>> _removeMatching(
    bool Function(EntrySummary entry) test, {
    required bool emitEach,
  }) async {
    final keys = <String, String>{};
    final ids = await _guardStore(
      () => _store.findIds((entry) {
        if (!test(entry)) return false;
        keys[entry.id] = entry.key;
        return true;
      }),
      const <String>[],
      'read the cache',
    );
    final removed = <String>[];
    for (final id in ids) {
      final key = keys[id]!;
      await _removeEntry(id, key, emit: emitEach);
      removed.add(key);
    }
    return removed;
  }

  Future<void> _removeEntry(String id, String key, {required bool emit}) async {
    await _guardStore(() => _store.remove(id), null, 'update the cache');
    _negative.remove(key);
    if (emit) {
      _emit(CacheChange(key: key, type: CacheChangeType.invalidated));
    }
  }

  /// Removes the responses stored from authorized requests (see
  /// [isAuthorized]). Returns how many entries were removed. [updates]
  /// receives one [CacheChangeType.cleared] change with
  /// [CacheClearScope.authorized].
  ///
  /// Call it when the user signs out or switches accounts, so that a
  /// response for the previous user is not returned for the same URL (a
  /// server that sends `Vary: Authorization` keeps them apart on its own,
  /// but many do not). Authorized requests still in progress do not store
  /// their responses.
  ///
  /// Does nothing in a [shared] cache, which stores only responses that
  /// may be returned to anyone.
  Future<int> clearAuthorized() async => (await clearAuthorizedKeys()).length;

  /// Like [clearAuthorized], but returns the keys of the removed entries
  /// (one per entry), for layers that keep their own data by key, such as
  /// decoded images.
  Future<List<String>> clearAuthorizedKeys() async {
    _checkOpen();
    if (shared) return const [];
    _authorizedGeneration++;
    _negative.removeWhere((_, e) => e.authorized);
    final removed = await _writeLock.run(() async {
      for (final partial in await _guardStore(
        _store.partialBodies,
        const <CacheEntry>[],
        'read the cache',
      )) {
        if (partial.authorized) await _removePartial(partial.key);
      }
      return _removeMatching((entry) => entry.authorized, emitEach: false);
    });
    _emit(
      const CacheChange(
        key: null,
        type: CacheChangeType.cleared,
        scope: CacheClearScope.authorized,
      ),
    );
    return removed;
  }

  /// The version of [entry]: an entry stored again with the same id is
  /// another version.
  static String _versionOf(CacheEntry entry) =>
      '${entry.id} ${entry.storedAt.millisecondsSinceEpoch} ${entry.digest}';

  /// Whether [clearAuthorized] or [clear] ran after the request [r] was
  /// sent, for a response from an authorized request.
  bool _signedOutSince(_Request r, bool authorized) =>
      authorized && r.authorizedGeneration != _authorizedGeneration;

  /// Removes every entry, including the files of a disk store. [updates]
  /// receives one [CacheChangeType.cleared] change with
  /// [CacheClearScope.all]. As with [clearAuthorized], authorized requests
  /// still in progress do not store their responses.
  Future<void> clear() async {
    _checkOpen();
    // Like clearAuthorized: authorized requests in progress do not store.
    _authorizedGeneration++;
    _negative.clear();
    _protected.clear();
    await _writeLock.run(_store.clear);
    _emit(
      const CacheChange(
        key: null,
        type: CacheChangeType.cleared,
        scope: CacheClearScope.all,
      ),
    );
  }

  /// Stores [bytes] as the response for [target] (a key or a URL), for example
  /// an image just uploaded, so that it is not downloaded again.
  ///
  /// It is stored as a [statusCode] (200) response with `Date` (now) and
  /// `Cache-Control: max-age` set to [freshFor] (whole seconds, rounded down);
  /// there is no default, since no server headers say how long it stays valid.
  /// `Duration.zero` stores it but revalidates it before each use. [headers]
  /// are stored as response headers too, such as `content-type`, or `etag` and
  /// `last-modified` for a later revalidation (a `cache-control` in them is
  /// replaced). [url] is the URL to record when [target] is a key. Throws an
  /// [ArgumentError] when the body is larger than 90% of the store's
  /// `maxBytes`, and a [NetCacheStoreFullException] when the store has no
  /// room for it (a full browser storage, for example).
  Future<CacheInfo> put(
    Object target,
    List<int> bytes, {
    required Duration freshFor,
    Map<String, String>? headers,
    int statusCode = 200,
    Uri? url,
  }) => putStream(
    target,
    Stream.value(bytes),
    freshFor: freshFor,
    headers: headers,
    statusCode: statusCode,
    url: url,
  );

  /// Like [put], with the body given as a stream. [fileExtension] sets the
  /// extension of the body file in a disk store: 1 to 10 letters or digits
  /// (another value is ignored).
  Future<CacheInfo> putStream(
    Object target,
    Stream<List<int>> body, {
    required Duration freshFor,
    Map<String, String>? headers,
    int statusCode = 200,
    Uri? url,
    String? fileExtension,
  }) async {
    _checkOpen();
    final key = keyFor(target);
    final recordedUrl =
        url ??
        switch (target) {
          Uri() => target,
          http.BaseRequest() => target.url,
          String() => parseRequestUrl(target),
          _ => null,
        } ??
        Uri(scheme: 'net-cache', path: key);
    final time = now();
    final stored = _headerMap(headers ?? const {});
    stored['date'] = formatHttpDate(time);
    stored['cache-control'] =
        'max-age=${freshFor.isNegative ? 0 : freshFor.inSeconds}';
    var entry = CacheEntry(
      id: entryId(key, const {}),
      key: key,
      url: recordedUrl,
      statusCode: statusCode,
      headers: {
        for (final MapEntry(:key, :value) in stored.entries)
          key.toLowerCase(): value,
      },
      requestTime: time,
      responseTime: time,
      storedAt: time,
      lastAccessedAt: time,
      fileExtension:
          plainFileExtension(fileExtension) ??
          fileExtensionFor(stored['content-type'], recordedUrl),
    );
    final writer = await _store.openWrite(entry);
    final digestSink = _DigestSink();
    final digest = sha256.startChunkedConversion(digestSink);
    var size = 0;
    try {
      await for (final chunk in body) {
        size += chunk.length;
        if (size > _largestBody) {
          throw ArgumentError(
            'The body is larger than 90% of the store '
            '($_largestBody of ${_store.maxBytes} bytes)',
          );
        }
        writer.add(chunk);
        digest.add(chunk);
      }
    } on Object {
      await _abortWriter(writer);
      rethrow;
    }
    digest.close();
    entry = entry.copyWith(size: size, digest: _digestOf(digestSink.value));
    late CacheEntry committed;
    // Before the lock: the writer may wait for a file (see
    // StagedCacheWriter).
    await finishWriting(writer);
    await _writeLock.run(() async {
      final CacheEntry? previous;
      try {
        _checkOpen();
        previous = await _store.get(entry.id);
        committed = await writer.commit(_withEvictionTime(entry));
      } on Object {
        await _abortWriter(writer);
        rethrow;
      }
      await _enforceLimits(protect: {committed.id});
      final fr = _freshnessOf(committed, now());
      _negative.remove(key);
      _emit(
        CacheChange(
          key: key,
          type: previous == null
              ? CacheChangeType.stored
              : _sameDigest(previous.digest, committed.digest)
              ? CacheChangeType.notModified
              : CacheChangeType.updated,
          info: _infoFor(committed, fr, CacheSource.cache),
        ),
      );
    });
    return _infoFor(
      committed,
      _freshnessOf(committed, now()),
      CacheSource.cache,
    );
  }

  /// The file extension used for a body with [contentType] from [url].
  @internal
  String? fileExtensionFor(String? contentType, Uri? url) =>
      fileExtension(contentType: contentType, url: url);

  /// Removes entries not used for the store's `maxUnusedAge`, then the
  /// least recently used entries until the store is within its limits.
  /// Runs automatically in small steps (first a minute after the cache is
  /// first used, then every few hours); call it to run it now.
  Future<void> trim() async {
    _checkOpen();
    final running = _trimming;
    if (running != null) return running;
    final future = _writeLock.run(_trimNow);
    _trimming = future;
    try {
      await future;
    } finally {
      _trimming = null;
    }
  }

  Future<void> _trimNow() async {
    _lastTrim = now();
    final time = now();
    _protected.removeWhere((_, until) => !until.isAfter(time));
    _releaseDue(time);
    _negative.removeWhere((_, e) => !e.until.isAfter(time));
    // Partial bodies whose download was not continued in time (all of
    // them when downloads are not continued).
    for (final partial in await _guardStore(
      _store.partialBodies,
      const <CacheEntry>[],
      'read the cache',
    )) {
      // An authorized one kept with AuthorizedStorage.store is not kept
      // once the setting changed.
      if ((!resume.enabled ||
              !time.isBefore(partial.lastAccessedAt.add(resume.maxAge)) ||
              (partial.authorized &&
                  storeAuthorizedResponses != AuthorizedStorage.store)) &&
          !_resuming.contains(partial.key)) {
        await _removePartial(partial.key);
      }
    }
    final maxUnused = _store.maxUnusedAge;
    if (maxUnused != null) {
      // The least recently used first, a few at a time: the store keeps
      // them in this order, so this stops at the first entry still in use
      // without reading the others.
      final cutoff = time.subtract(maxUnused);
      final skip = {..._protected.keys};
      final watch = Stopwatch()..start();
      Future<void> yieldIfLong() async {
        if (watch.elapsedMicroseconds > _sliceMicroseconds) {
          await yieldSlice(watch);
          watch.reset();
        }
      }

      batches:
      for (;;) {
        await yieldIfLong();
        final batch = await _guardStore(
          () => _store.evictionCandidates(
            // A store that sorts for each call gives everything at once.
            count: _store.keepsEvictionOrder ? 64 : 1 << 30,
            // Before every eviction time: only the order of use.
            now: _beforeAnyTime,
            skip: skip,
          ),
          const <CacheEntry>[],
          'read the cache',
        );
        if (batch.isEmpty) break;
        for (final entry in batch) {
          if (_closed) return;
          if (!entry.lastAccessedAt.isBefore(cutoff)) break batches;
          skip.add(entry.id);
          // Protected meanwhile.
          if (_protected.containsKey(entry.id)) continue;
          final removed = await _guardStore(
            () async {
              await _store.remove(entry.id);
              return true;
            },
            false,
            'update the cache',
          );
          if (removed) {
            _emit(CacheChange(key: entry.key, type: CacheChangeType.evicted));
          }
          if (watch.elapsedMicroseconds > _sliceMicroseconds) {
            await yieldSlice(watch);
            watch.reset();
            // Entries may have been used meanwhile: take new candidates.
            continue batches;
          }
        }
      }
      endSlice(watch);
    }
    await _enforceLimits(protect: const {});
  }

  /// The freshness of [entry] at [time], for this kind of cache.
  Freshness _freshnessOf(CacheEntry entry, DateTime time) =>
      computeFreshness(entry, time, freshness, shared: shared);

  /// The longest stretch of eviction work before it returns to the event
  /// loop (0.5 ms; one step of the store can take as long again).
  static const _sliceMicroseconds = 500;

  /// The earliest time there is.
  static final _beforeAnyTime = DateTime.fromMillisecondsSinceEpoch(
    -8640000000000000,
    isUtc: true,
  );

  void _maybeTrim() {
    final time = now();
    final first = _firstUse ??= time;
    final last = _lastTrim;
    final due = last == null
        ? time.difference(first) >= const Duration(minutes: 1)
        : time.difference(last) >= const Duration(hours: 6);
    if (!due || _trimming != null || _closed) return;
    _lastTrim = time;
    unawaited(
      trim().catchError((Object error, StackTrace stack) {
        _reportError(
          NetCacheStoreException('Trimming the cache failed', error),
          stack,
        );
      }),
    );
  }

  /// The size eviction goes down to, 90% of `maxBytes`: going below the
  /// limit leaves room for the next writes, so that eviction does not run
  /// on every write once the store is full. A body larger than this is not
  /// stored, since the store could not get back below it.
  int get _largestBody => _store.maxBytes - _store.maxBytes ~/ 10;

  /// Sets [CacheEntry.evictFirstAfter] of [entry], if it has no
  /// validators: when it becomes stale, or now for `no-cache` (it can never
  /// be used without asking the server, and cannot be revalidated).
  CacheEntry _withEvictionTime(CacheEntry entry) {
    // A stored POST response is never revalidated, validators or not.
    if (entry.hasValidators && entry.method == 'GET') {
      return entry.copyWith(clearEvictFirstAfter: true);
    }
    final time = now();
    final fr = _freshnessOf(entry, time);
    return entry.copyWith(evictFirstAfter: fr.noCache ? time : fr.freshUntil);
  }

  /// Removes entries until the store is within 90% of its byte and entry
  /// limits: first the entries past [CacheEntry.evictFirstAfter], then the
  /// least recently used. The store gives them a few at a time in that
  /// order, so nothing sorts every entry, and the work returns to the event
  /// loop about every half millisecond. Must run inside [_writeLock].
  Future<void> _enforceLimits({
    required Set<String> protect,
    String? keepPartial,
  }) async {
    final maxBytes = _store.maxBytes;
    final maxEntries = _store.maxEntries;
    var total = await _store.totalBytes();
    // Counting may read every entry of a custom store: only with a limit,
    // or once eviction is needed.
    final counted = maxEntries == null ? null : await _store.entryCount();
    if (total <= maxBytes && (counted == null || counted <= maxEntries!)) {
      return;
    }
    var count = counted ?? await _store.entryCount();
    final targetBytes = _largestBody;
    final targetEntries = maxEntries == null
        ? null
        : maxEntries - maxEntries ~/ 10;
    bool over() =>
        total > targetBytes || (targetEntries != null && count > targetEntries);
    final skip = {...protect, ..._protected.keys};
    final watch = Stopwatch()..start();
    // Partial bodies go after the entries past their eviction time and
    // before the others.
    var partialsEvicted = false;
    Future<void> evictPartials() async {
      partialsEvicted = true;
      // Reading the partial bodies waits for the disk: the slice so far
      // ends here, and the next one starts once they are read.
      endSlice(watch);
      final partials = [
        ...await _guardStore(
          _store.partialBodies,
          const <CacheEntry>[],
          'read the cache',
        ),
      ];
      watch.reset();
      partials.sort((a, b) => a.lastAccessedAt.compareTo(b.lastAccessedAt));
      for (final partial in partials) {
        if (!over()) return;
        if (partial.key == keepPartial || _resuming.contains(partial.key)) {
          continue;
        }
        await _removePartial(partial.key);
        total -= partial.size;
      }
    }

    while (over()) {
      if (watch.elapsedMicroseconds > _sliceMicroseconds) {
        await yieldSlice(watch);
        watch.reset();
      }
      final batch = await _store.evictionCandidates(
        count: _evictionBatch(total, targetBytes, count, targetEntries),
        now: now(),
        skip: skip,
      );
      if (batch.isEmpty) {
        if (!partialsEvicted) {
          await evictPartials();
          continue;
        }
        break;
      }
      for (final entry in batch) {
        if (!over()) break;
        final due = entry.evictFirstAfter;
        if (!partialsEvicted && (due == null || due.isAfter(now()))) {
          await evictPartials();
          if (!over()) break;
        }
        // Protected meanwhile.
        if (_protected.containsKey(entry.id)) {
          skip.add(entry.id);
          continue;
        }
        await _store.remove(entry.id);
        skip.add(entry.id);
        total -= entry.size;
        count--;
        _emit(CacheChange(key: entry.key, type: CacheChangeType.evicted));
        if (watch.elapsedMicroseconds > _sliceMicroseconds) {
          await yieldSlice(watch);
          watch.reset();
          // Entries may have been used meanwhile: take new candidates.
          break;
        }
      }
      // The sizes subtracted are those of the bodies; a store may count
      // more for them (such as encrypted sizes), so that the total would
      // stay too high.
      if (over()) total = await _store.totalBytes();
    }
    endSlice(watch);
  }

  /// How many candidates to ask the store for: about as many as still have
  /// to go (estimated from the average size for the byte limit), at least
  /// 32, and at most 64 from a store that keeps the order (each candidate
  /// takes some work), or all at once from a store that sorts every entry
  /// for each request (see [CacheStore.keepsEvictionOrder]).
  int _evictionBatch(
    int total,
    int targetBytes,
    int count,
    int? targetEntries,
  ) {
    var needed = targetEntries == null ? 0 : count - targetEntries;
    if (total > targetBytes && count > 0) {
      final average = max(1, total ~/ count);
      needed = max(needed, (total - targetBytes) ~/ average + 1);
    }
    return _store.keepsEvictionOrder ? needed.clamp(32, 64) : max(32, needed);
  }

  /// Writes pending metadata (such as access times) to the store.
  Future<void> flush() async {
    if (_closed) return;
    await _guardStore(_store.flush, null, 'write the cache');
  }

  /// Protects the entry with [id] from eviction until [until].
  @internal
  void protect(String id, DateTime until) {
    final current = _protected[id];
    if (current == null || until.isAfter(current)) _protected[id] = until;
  }

  /// Ends the protection of the entry with [id].
  @internal
  void unprotect(String id) => _protected.remove(id);

  /// Calls [release] once [until] passed: when a later call of this or
  /// [trim] finds that it did. Returns a function that calls it at once
  /// (and not later).
  @internal
  void Function() releaseBy(DateTime until, void Function() release) {
    _releaseDue(now());
    final item = _Release(until, release);
    _releases.add(item);
    return () {
      if (_releases.remove(item)) release();
    };
  }

  /// The releases of [releaseBy] still to call.
  final _releases = <_Release>{};

  void _releaseDue(DateTime time) {
    final due = [
      for (final item in _releases)
        if (!item.until.isAfter(time)) item,
    ];
    for (final item in due) {
      _releases.remove(item);
      item.release();
    }
  }

  /// Cancels every request in progress, stops background work, and closes
  /// the store and the HTTP client this cache created. Requests in
  /// progress fail with [NetCacheCancelledException].
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    for (final ref in _aborts) {
      final completer = ref.target;
      if (completer != null && !completer.isCompleted) completer.complete();
    }
    _aborts.clear();
    _limiter.failWaiting(NetCacheCancelledException());
    final pending = [for (final shared in _inFlight.values) shared.done];
    await Future.wait(pending)
        .timeout(const Duration(seconds: 5), onTimeout: () => const []);
    await _writeLock.run(() async {
      _storeClosing = true;
      try {
        await _store.close();
      } on Object catch (error, stack) {
        _reportError(
          NetCacheStoreException('Closing the store failed', error),
          stack,
        );
      }
    });
    await _changes.close();
    if (_ownsClient) _client?.close();
    _client = null;
  }

  // ---------------------------------------------------------------------
  // Helpers
  // ---------------------------------------------------------------------

  Future<CacheEntry?> _lookup(Object target) async {
    final key = keyFor(target);
    final variants = await _guardStore(
      () => _store.variants(key),
      const <CacheEntry>[],
      'read the cache',
    );
    if (variants.isEmpty) return null;
    final headers = target is http.BaseRequest
        ? _headerMap(target.headers)
        : _headerMap(const {});
    return _select(variants, headers) ??
        (target is http.BaseRequest ? null : _newest(variants));
  }

  /// The newest of [variants], preferring responses to GET.
  CacheEntry? _newest(List<CacheEntry> variants) {
    CacheEntry? best;
    for (final v in variants) {
      if (_sharedForbids(v)) continue;
      final better =
          best == null ||
          (best.method != 'GET' && v.method == 'GET') ||
          (best.method == v.method &&
              v.responseTime.isAfter(best.responseTime));
      if (better) best = v;
    }
    return best;
  }

  /// The newest of [variants] that a request with [headers] selects: a
  /// GET request, or a POST request with `CachePost` identified by [post]
  /// (see [CacheEntry.postRequest]).
  CacheEntry? _select(
    List<CacheEntry> variants,
    Map<String, String> headers, [
    String? post,
  ]) {
    CacheEntry? best;
    for (final variant in variants) {
      if (!_matches(variant, headers, post) || _sharedForbids(variant)) {
        continue;
      }
      if (best == null || variant.responseTime.isAfter(best.responseTime)) {
        best = variant;
      }
    }
    return best;
  }

  bool _matches(CacheEntry entry, Map<String, String> headers, [String? post]) {
    final vary = entry.headers['vary'];
    if (vary != null && splitHeaderList(vary).any((v) => v.trim() == '*')) {
      return false;
    }
    if (entry.varyValues[CacheEntry.postRequest] != post) return false;
    for (final MapEntry(:key, :value) in entry.varyValues.entries) {
      if (key == CacheEntry.postRequest) continue;
      if (_normalizeHeaderValue(headers[key]) != value) return false;
    }
    return true;
  }

  bool _acceptsFresh(CacheControl requestCc, Freshness fr) {
    final maxAge = requestCc.maxAge;
    if (maxAge != null && fr.currentAge > Duration(seconds: maxAge)) {
      return false;
    }
    final minFresh = requestCc.minFresh;
    if (minFresh != null && fr.remaining < Duration(seconds: minFresh)) {
      return false;
    }
    return true;
  }

  /// Why a shared cache may not store a response with [cc] to a request
  /// that is [authorized] or not (RFC 9111 3 and 3.5), or null when it may.
  static NotStoredReason? _sharedRule(CacheControl cc, bool authorized) {
    if (cc.has('private')) return NotStoredReason.private;
    if (authorized &&
        !cc.has('public') &&
        !cc.has('s-maxage') &&
        !cc.mustRevalidate) {
      return NotStoredReason.authorized;
    }
    return null;
  }

  /// Whether a shared cache may not return [entry], which a private cache
  /// may have stored.
  bool _sharedForbids(CacheEntry entry) =>
      shared &&
      _sharedRule(
            CacheControl.parse(entry.headers['cache-control']),
            entry.authorized,
          ) !=
          null;

  /// Whether `Set-Cookie` headers are stored (never in a shared cache).
  bool get _keepsSetCookie => storeSetCookie && !shared;

  /// Why a response may not be stored, or null when it may.
  NotStoredReason? _whyNotStorable(
    int status,
    Map<String, String> headers,
    CacheControl responseCc,
    CacheControl requestCc,
    bool authorized, {
    bool post = false,
  }) {
    if (requestCc.noStore || responseCc.noStore) return NotStoredReason.noStore;
    if (status < 200 || status == 206 || status == 304) {
      return NotStoredReason.notCacheable;
    }
    // A stored POST response is never revalidated, so no-cache would make
    // it useless.
    if (post && (status > 299 || responseCc.noCache)) {
      return NotStoredReason.notCacheable;
    }
    if (shared) {
      final reason = _sharedRule(responseCc, authorized);
      if (reason != null) return reason;
    } else if (authorized &&
        storeAuthorizedResponses == AuthorizedStorage.none) {
      return NotStoredReason.authorized;
    }
    final vary = headers['vary'];
    if (vary != null && splitHeaderList(vary).any((v) => v.trim() == '*')) {
      return NotStoredReason.notCacheable;
    }
    if (post ||
        hasExplicitFreshness(headers, responseCc, shared: shared) ||
        heuristicFreshnessStatuses.contains(status)) {
      return null;
    }
    return NotStoredReason.notCacheable;
  }

  Map<String, String?> _varyValues(
    String? vary,
    Map<String, String> requestHeaders,
  ) {
    if (vary == null) return const {};
    return {
      for (final name in splitHeaderList(vary))
        if (name.trim().isNotEmpty && name.trim() != '*')
          name.trim().toLowerCase(): _normalizeHeaderValue(
            requestHeaders[name.trim()],
          ),
    };
  }

  Map<String, String> _storedHeaders(Map<String, String> headers) {
    final connectionListed = <String>{
      for (final name in splitHeaderList(headers['connection'] ?? ''))
        name.trim().toLowerCase(),
    };
    return {
      for (final MapEntry(:key, :value) in headers.entries)
        if (!_hopByHop.contains(key.toLowerCase()) &&
            !connectionListed.contains(key.toLowerCase()) &&
            key.toLowerCase() != 'content-encoding' &&
            key.toLowerCase() != 'content-length' &&
            (_keepsSetCookie || key.toLowerCase() != 'set-cookie'))
          key.toLowerCase(): value,
    };
  }

  CacheInfo _infoFor(
    CacheEntry entry,
    Freshness fr,
    CacheSource source, {
    StaleReason? staleReason,
    CacheControl? requestCc,
  }) => CacheInfo(
    source: source,
    cacheKey: entry.key,
    freshUntil: fr.freshUntil,
    isStale: staleReason != null,
    staleReason: staleReason,
    requiresRevalidation: fr.noCache || (fr.mustRevalidate && !fr.isFresh),
    staleWhileRevalidateUntil: fr.staleWhileRevalidateUntil,
    staleIfErrorUntil: _staleIfErrorUntil(fr, requestCc),
    age: fr.currentAge,
    storedAt: entry.storedAt,
    lastAccessedAt: entry.lastAccessedAt,
    etag: entry.etag,
    lastModified: entry.lastModified,
    isHeuristicFreshness: fr.heuristic,
    storedWithAuthorization: entry.authorized,
    size: entry.size,
    isStored: true,
  );

  DateTime? _staleIfErrorUntil(Freshness fr, CacheControl? requestCc) {
    if (fr.forbidsStale) return null;
    final fromRequest = requestCc?.staleIfError;
    final sie = _maxDuration(
      fr.staleIfError,
      fromRequest == null ? null : Duration(seconds: fromRequest),
    );
    return sie == null ? null : fr.freshUntil.add(sie);
  }

  Future<int> _removeKey(String key, CacheChangeType type) async {
    final variants = await _guardStore(
      () => _store.variants(key),
      const <CacheEntry>[],
      'read the cache',
    );
    for (final variant in variants) {
      await _guardStore(
        () => _store.remove(variant.id),
        null,
        'update the cache',
      );
    }
    await _removePartial(key);
    if (variants.isNotEmpty) _emit(CacheChange(key: key, type: type));
    return variants.length;
  }

  _RememberedError? _rememberedError(String key) {
    final remembered = _negative[key];
    if (remembered == null) return null;
    if (!remembered.until.isAfter(now())) {
      _negative.remove(key);
      return null;
    }
    return remembered;
  }

  void _rememberError(
    String key,
    http.BaseResponse response,
    Uint8List body, {
    required bool authorized,
  }) {
    _negative.remove(key);
    _negative[key] = _RememberedError(
      statusCode: response.statusCode,
      reasonPhrase: response.reasonPhrase,
      headers: _storedHeaders(response.headers),
      body: body,
      storedAt: now(),
      until: now().add(freshness.errorCacheDuration),
      authorized: authorized,
    );
    while (_negative.length > 256) {
      _negative.remove(_negative.keys.first);
    }
  }

  CachedStreamedResponse _serveRemembered(
    _Request r,
    _RememberedError remembered,
  ) {
    _stats = _stats.add(hits: 1, cacheBytes: remembered.body.length);
    return CachedStreamedResponse(
      Stream.value(remembered.body),
      remembered.statusCode,
      cacheInfo: CacheInfo(
        source: CacheSource.cache,
        cacheKey: r.key,
        freshUntil: remembered.until,
        size: remembered.body.length,
      ),
      url: r.url,
      contentLength: remembered.body.length,
      request: r.original,
      headers: {
        ...remembered.headers,
        'content-length': '${remembered.body.length}',
        'age': '${_ageSeconds(now().difference(remembered.storedAt))}',
      },
      reasonPhrase: remembered.reasonPhrase,
    );
  }

  Future<T> _guardStore<T>(
    Future<T> Function() operation,
    T fallback,
    String action,
  ) async {
    try {
      return await operation();
    } on Object catch (error, stack) {
      if (_storeClosing) {
        // Work that ends after close finds the store closed: expected.
        _log(LogLevel.debug, 'After close: could not $action ($error)');
        return fallback;
      }
      _reportError(
        error is NetCacheException
            ? error
            : NetCacheStoreException('Could not $action', error),
        stack,
      );
      return fallback;
    }
  }

  void _reportError(Object error, StackTrace stack) {
    _log(LogLevel.warning, error.toString(), error: error, stackTrace: stack);
    _callOnError(error, stack);
  }

  void _callOnError(Object error, StackTrace stack) {
    final handler = onError;
    if (handler == null) return;
    try {
      handler(error, stack);
    } on Object catch (e, s) {
      _log(LogLevel.error, 'onError threw', error: e, stackTrace: s);
    }
  }

  void _log(
    LogLevel level,
    String message, {
    Object? error,
    StackTrace? stackTrace,
  }) {
    logMessage(
      enabled: logLevel,
      handler: _onLog,
      package: 'net_cache',
      level: level,
      message: message,
      time: _clock(),
      error: error,
      stackTrace: stackTrace,
    );
  }

  void _emit(CacheChange change) {
    if (!_changes.isClosed) _changes.add(change);
  }

  /// A cancellation signal for one request: it completes when one of
  /// [triggers] completes or the cache closes.
  ///
  /// The cache holds the signal only weakly, so a finished request leaves
  /// nothing behind (a listener on a long-lived future would).
  Future<void> _combineAbort(List<Future<void>?> triggers) {
    final completer = Completer<void>();
    void done(void _) {
      if (!completer.isCompleted) completer.complete();
    }

    // The request holds the future; the future keeps the completer alive.
    _abortOwners[completer.future] = completer;
    _aborts.add(WeakReference(completer));
    if (_aborts.length >= _pruneAbortsAt) {
      _aborts.removeWhere((ref) {
        final target = ref.target;
        return target == null || target.isCompleted;
      });
      _pruneAbortsAt = max(256, _aborts.length * 2);
    }
    for (final trigger in triggers) {
      trigger?.then(done, onError: (Object _) => done(null));
    }
    return completer.future;
  }
}

/// A request in progress, with the values the steps share.
final class _Request {
  _Request({
    required this.original,
    required this.method,
    required this.url,
    required this.key,
    required this.headers,
    required this.policy,
    required this.client,
    required this.abort,
    this.resolveUrl,
    this.headersBuilder,
    this.maxRetries,
    this.fileExtension,
  });

  final http.BaseRequest original;
  final String method;
  final Uri url;
  final String key;
  final Map<String, String> headers;
  final CachePolicy policy;
  final UrlResolver? resolveUrl;
  final HeadersBuilder? headersBuilder;
  final http.Client client;
  final Future<void> abort;
  final int? maxRetries;
  final String? fileExtension;

  /// Whether a failed attempt (an exception or a status code) is returned
  /// without the retries, because a stale response stands in for it.
  bool Function(Object failure)? keepsFailure;

  CacheControl requestCc = CacheControl.empty;
  bool writeAllowed = false;

  /// The value of `_authorizedGeneration` when the request was made.
  int authorizedGeneration = 0;

  /// Whether the request waits behind normal requests for a connection (a
  /// prefetch or a background revalidation).
  bool lowPriority = false;
  Uri? resolvedUrl;
  Map<String, String>? _built;

  /// Set for a POST request with `CachePost`.
  _Post? post;

  /// The byte range of a `Range` request that a stored body can answer.
  ByteRange? range;

  /// The headers sent to the network: the request's own and those of
  /// [headersBuilder] once built.
  Map<String, String> get networkHeaders {
    final built = _built;
    if (built == null || built.isEmpty) return headers;
    return _headerMap({...headers, ...built});
  }

  Future<void> buildHeaders() async {
    if (_built != null) return;
    final builder = headersBuilder;
    _built = builder == null ? const {} : await builder();
  }

  /// A copy of the request, with [withoutRange] also without its `Range`
  /// header (the range to answer from a stored body stays).
  _Request copyWith({
    CachePolicy? policy,
    Future<void>? abort,
    bool withoutRange = false,
  }) {
    final copy = _Request(
      original: original,
      method: method,
      url: url,
      key: key,
      headers: withoutRange ? (_headerMap(headers)..remove('range')) : headers,
      policy: policy ?? this.policy,
      client: client,
      abort: abort ?? this.abort,
      resolveUrl: resolveUrl,
      headersBuilder: headersBuilder,
      maxRetries: maxRetries,
      fileExtension: fileExtension,
    );
    copy
      .._built = _built
      ..keepsFailure = keepsFailure
      ..requestCc = requestCc
      ..writeAllowed = writeAllowed
      ..resolvedUrl = resolvedUrl
      ..authorizedGeneration = authorizedGeneration
      ..lowPriority = lowPriority
      ..post = post
      ..range = range;
    return copy;
  }
}

/// A POST request whose response is stored (see `CachePost`).
final class _Post {
  _Post({
    required this.body,
    required this.digest,
    required this.marker,
    required this.freshFor,
  });

  final Uint8List body;

  /// The SHA-256 of the method, the headers of the key and [body].
  final String digest;

  /// The value of [CacheEntry.postRequest]: [digest], or empty with a
  /// `cacheKey`.
  final String marker;

  final Duration freshFor;
}

/// What a shared fetch produced.
sealed class _Outcome {}

final class _NotModified extends _Outcome {
  _NotModified(this.updated);

  final CacheEntry updated;
}

final class _Body extends _Outcome {
  _Body(this.response, this.info);

  final http.StreamedResponse response;
  final CacheInfo info;
}

/// The entry that a response of [NetCache.send] was served from, or (for
/// a response from the network) is stored as.
final _entryOfResponse = Expando<Future<CacheEntry?>>();

/// A release that [NetCache.releaseBy] calls when its time passed.
final class _Release {
  _Release(this.until, this.release);

  final DateTime until;
  final void Function() release;
}

/// Thrown by [NetCache._serveStored] when a stored response that was to
/// stand in for a failed request was stored again as one that cannot.
final class _NoStandIn {
  const _NoStandIn();
}

/// One network fetch shared by the identical requests that arrive before
/// its response headers.
final class _SharedFetch {
  _SharedFetch(this.key);

  final String key;
  final _participants = <_Participant>{};
  final _abort = Completer<void>();
  final _done = Completer<void>();
  _Outcome? _outcome;
  Object? _error;
  StackTrace? _stack;
  bool bodyStarted = false;
  bool _closed = false;
  void Function()? onAbandoned;

  /// The stored response that the fetch revalidated, once a 304 removed
  /// it from the store (see [AuthorizedStorage.memoryOnly]): it no longer
  /// stands in when the network fails.
  CacheEntry? removedEntry;

  /// The key of the same fetch without a stored response to revalidate,
  /// under which it is also shared once [removedEntry] is set, unless it
  /// was aborted or another fetch runs under it.
  String? unconditionalKey;

  /// Called when [wantsData] may have changed.
  void Function()? onFlowChanged;

  /// Reads the stored body of [entry] from [start], for a participant that
  /// fell behind the others.
  Future<StoredResponse?> Function(CacheEntry entry, int start)? readStored;

  /// Whether a participant takes more of the body: one that has less than
  /// [_maxWaitingBytes] waiting for its reader. Otherwise the download
  /// pauses, so that a reader that stopped reading (a player that buffered
  /// enough, for example) does not fill the memory. A participant that
  /// fell behind (see [_Participant._add]) wants the download to finish,
  /// once its reader took what waited.
  bool get wantsData => _participants.any((p) => p._waiting < _maxWaitingBytes);

  /// Whether the body is being stored, so that a participant that falls
  /// behind can read the rest from the store.
  bool storing = false;

  /// The body is no longer stored: the participants that fell behind have
  /// nothing to read the rest from, and fail now.
  void stopStoring() {
    storing = false;
    for (final p in _participants.toList()) {
      if (p._behind) p._failUnstored();
    }
  }

  /// Whether a participant other than [participant] keeps the download
  /// going (see [wantsData]).
  bool _readOnWithout(_Participant participant) => _participants.any(
    (p) => !identical(p, participant) && p._waiting < _maxWaitingBytes,
  );

  void _flowChanged() => onFlowChanged?.call();

  Future<void> get abortTrigger => _abort.future;

  final _promote = Completer<void>();

  /// Completes when a normal request joins, so that a low priority fetch
  /// stops waiting behind other requests.
  Future<void> get promoteTrigger => _promote.future;

  /// Gives the fetch normal priority.
  void promote() {
    if (!_promote.isCompleted) _promote.complete();
  }

  /// Whether every participant left and the fetch was aborted.
  bool get isAborted => _abort.isCompleted;

  /// Completes when the fetch ended (stored, failed or abandoned).
  Future<void> get done => _done.future;

  final _stored = Completer<CacheEntry?>();

  /// The entry that the body was stored as, or null when it was not
  /// stored. Completes when the body ended.
  Future<CacheEntry?> get stored => _stored.future;

  void _setStored(CacheEntry? entry) {
    if (!_stored.isCompleted) _stored.complete(entry);
  }

  _Participant join(Future<void> abort, Uri url) {
    final participant = _Participant(this, url);
    _participants.add(participant);
    abort.then((_) => participant.cancel());
    return participant;
  }

  void complete(_Outcome outcome) {
    _outcome = outcome;
    for (final p in _participants.toList()) {
      p._deliver(outcome);
    }
  }

  void fail(Object error, StackTrace stack) {
    _error = error;
    _stack = stack;
    for (final p in _participants.toList()) {
      p._fail(error, stack);
    }
    _participants.clear();
  }

  void add(List<int> chunk) {
    // A participant may leave while it takes the chunk.
    for (final p in _participants.toList()) {
      p._add(chunk);
    }
    _flowChanged();
  }

  void addError(Object error, StackTrace stack) {
    _setStored(null);
    for (final p in _participants.toList()) {
      p._addError(error, stack);
    }
    _participants.clear();
  }

  void close({CacheEntry? stored}) {
    _setStored(stored);
    if (_closed) return;
    _closed = true;
    for (final p in _participants.toList()) {
      p._close();
    }
    _participants.clear();
  }

  void finish() {
    _setStored(null);
    if (!_done.isCompleted) _done.complete();
  }

  void _left(_Participant participant) {
    _participants.remove(participant);
    if (_participants.isEmpty && !_closed && _outcome is! _NotModified) {
      if (!_abort.isCompleted) _abort.complete();
      onAbandoned?.call();
    } else {
      _flowChanged();
    }
  }

  @override
  String toString() => '_SharedFetch($key, error: $_error, $_stack)';
}

final class _Participant {
  _Participant(this._shared, this._url) {
    _controller = StreamController<List<int>>(
      onCancel: () {
        _rest?.cancel().ignore();
        _rest = null;
        if (!_finished) {
          _finished = true;
          _shared._left(this);
        }
      },
    );
  }

  /// Whether this participant fell behind the others: it takes no more
  /// chunks of the download, and reads the rest from the store.
  bool _behind = false;

  /// The bytes of the body added so far.
  int _added = 0;

  /// The rest of the body, read from the store when [_behind].
  StreamSubscription<List<int>>? _rest;
  bool _readingRest = false;

  final _SharedFetch _shared;
  final Uri _url;
  final _outcome = Completer<_Outcome>();
  late final StreamController<List<int>> _controller;
  bool _finished = false;

  /// The bytes added and not delivered to the reader yet.
  int _waiting = 0;

  Future<_Outcome> get outcome => _outcome.future;

  late final Stream<List<int>> stream = _controller.stream.map((chunk) {
    if (_readingRest) return chunk;
    final before = _waiting;
    _waiting -= chunk.length;
    if (before >= _maxWaitingBytes && _waiting < _maxWaitingBytes) {
      _shared._flowChanged();
    }
    if (_behind && _waiting == 0) unawaited(_readRest());
    return chunk;
  });

  /// Once the reader of a participant that fell behind took what waited:
  /// reads the rest of the body from the store after it is stored, or
  /// fails when it is not.
  Future<void> _readRest() async {
    if (_readingRest || _finished) return;
    _readingRest = true;
    final entry = await _shared.stored;
    if (_finished) return;
    final stored = entry == null || entry.size <= _added
        ? null
        : await _shared.readStored?.call(entry, _added);
    if (_finished) {
      stored?.body.listen(null).cancel().ignore();
      return;
    }
    if (stored == null || stored.replacedBy != null) {
      stored?.body.listen(null).cancel().ignore();
      _finished = true;
      if (entry != null && entry.size == _added) {
        unawaited(_controller.close());
        return;
      }
      _controller.addError(
        NetCacheNetworkException(
          'The reader fell behind the other readers of a response that is '
          'not stored',
          _url,
        ),
      );
      unawaited(_controller.close());
      return;
    }
    // Cancelled with the participant, or done at the end of the body.
    // ignore: cancel_subscriptions
    final rest = stored.body.listen(null);
    _rest = rest;
    _controller
      ..onPause = rest.pause
      ..onResume = rest.resume;
    if (_controller.isPaused) rest.pause();
    rest
      ..onData(_controller.add)
      ..onError(_controller.addError)
      ..onDone(() {
        _rest = null;
        if (_finished) return;
        _finished = true;
        unawaited(_controller.close());
      });
  }

  void _deliver(_Outcome outcome) {
    if (!_outcome.isCompleted) _outcome.complete(outcome);
  }

  void _fail(Object error, StackTrace stack) {
    _finished = true;
    if (!_outcome.isCompleted) _outcome.completeError(error, stack);
    unawaited(_controller.close());
  }

  void _add(List<int> chunk) {
    if (_finished || _behind) return;
    if (_waiting > 0 &&
        _waiting + chunk.length > 2 * _maxWaitingBytes &&
        _shared._readOnWithout(this)) {
      // The others keep the download going while this reader stopped (it
      // pauses when every reader has [_maxWaitingBytes] waiting): it stops
      // taking chunks, and reads the rest from the store. A reader that
      // took everything, or whose download pauses for it (no other reader
      // wants data), gets the next chunk, however large.
      if (!_shared.storing) {
        _failUnstored();
        return;
      }
      _behind = true;
      return;
    }
    _waiting += chunk.length;
    _added += chunk.length;
    if (_waiting > _largestWaiting) _largestWaiting = _waiting;
    _controller.add(chunk);
  }

  /// Fails this participant, which fell behind (or would) while the body
  /// is not stored: it has nothing to read the rest from. It leaves, so
  /// that the download goes at the pace of the readers left.
  void _failUnstored() {
    if (_finished) return;
    _finished = true;
    _rest?.cancel().ignore();
    _rest = null;
    _controller.addError(
      NetCacheNetworkException(
        'The reader fell behind the other readers of a response that is '
        'not stored',
        _url,
      ),
    );
    unawaited(_controller.close());
    _shared._left(this);
  }

  void _addError(Object error, StackTrace stack) {
    // A participant that fell behind finds that nothing was stored.
    if (_finished || _behind) return;
    _finished = true;
    _controller.addError(error, stack);
    unawaited(_controller.close());
  }

  void _close() {
    // A participant that fell behind reads the rest from the store.
    if (_finished || _behind) return;
    _finished = true;
    unawaited(_controller.close());
  }

  /// Leaves without an error (the caller uses another response).
  void leave() {
    if (_finished) return;
    _finished = true;
    unawaited(_controller.close());
    _shared._left(this);
  }

  /// Cancels this participant's request.
  void cancel() {
    if (_finished) {
      if (!_outcome.isCompleted) {
        _outcome.completeError(NetCacheCancelledException(_url));
      }
      return;
    }
    _finished = true;
    _rest?.cancel().ignore();
    _rest = null;
    if (!_outcome.isCompleted) {
      _outcome.completeError(NetCacheCancelledException(_url));
    } else {
      _controller.addError(NetCacheCancelledException(_url));
    }
    unawaited(_controller.close());
    _shared._left(this);
  }
}

/// The most bytes of a shared download that wait for a reader before the
/// download pauses (when no other reader takes more).
const _maxWaitingBytes = 4 * 1024 * 1024;

/// The most bytes that waited for a reader of a shared download, since
/// the last [debugResetLargestWaitingBytes].
@visibleForTesting
int get debugLargestWaitingBytes => _largestWaiting;
int _largestWaiting = 0;

/// Resets [debugLargestWaitingBytes].
@visibleForTesting
void debugResetLargestWaitingBytes() => _largestWaiting = 0;

final class _RememberedError {
  _RememberedError({
    required this.statusCode,
    required this.reasonPhrase,
    required this.headers,
    required this.body,
    required this.storedAt,
    required this.until,
    required this.authorized,
  });

  final DateTime storedAt;
  final bool authorized;
  final int statusCode;
  final String? reasonPhrase;
  final Map<String, String> headers;
  final Uint8List body;
  final DateTime until;
}

final class _DigestSink implements Sink<Digest> {
  Digest? value;

  @override
  void add(Digest data) => value = data;

  @override
  void close() {}
}

/// Runs asynchronous operations one at a time.
final class _Lock {
  Future<void> _last = Future.value();

  Future<T> run<T>(Future<T> Function() operation) {
    final previous = _last;
    final completer = Completer<void>();
    _last = completer.future;
    return previous.then((_) => operation()).whenComplete(completer.complete);
  }
}

/// A case-insensitive header map, like the one of `http.BaseRequest`.
Map<String, String> _headerMap(Map<String, String> source) {
  final map = LinkedHashMap<String, String>(
    equals: (a, b) => a.toLowerCase() == b.toLowerCase(),
    hashCode: (key) => key.toLowerCase().hashCode,
  );
  map.addAll(source);
  return map;
}

/// A header value for Vary matching: trimmed, with the values of repeated
/// fields (already joined with commas) separated by single spaces.
String? _normalizeHeaderValue(String? value) {
  if (value == null) return null;
  return splitHeaderList(value).map((v) => v.trim()).join(', ');
}

String _signature(Map<String, String> headers) {
  final names = headers.keys.map((k) => k.toLowerCase()).toList()..sort();
  return names.map((n) => '$n:${headers[n]}').join('\n');
}

bool _weakEtagEquals(String a, String b) => _opaque(a) == _opaque(b);

bool _strongEtagEquals(String a, String b) =>
    !a.trim().startsWith('W/') &&
    !b.trim().startsWith('W/') &&
    a.trim() == b.trim();

String _opaque(String etag) {
  final t = etag.trim();
  return t.startsWith('W/') ? t.substring(2) : t;
}

Duration? _maxDuration(Duration? a, Duration? b) {
  if (a == null) return b;
  if (b == null) return a;
  return a > b ? a : b;
}

/// Ends [body] with [NetCacheCancelledException] when [abort] completes.
Stream<List<int>> _abortable(
  Stream<List<int>> body,
  Future<void> abort,
  Uri url,
) {
  late final StreamController<List<int>> controller;
  StreamSubscription<List<int>>? subscription;
  var done = false;
  controller = StreamController<List<int>>(
    onListen: () {
      subscription = body.listen(
        controller.add,
        onError: controller.addError,
        onDone: () {
          done = true;
          unawaited(controller.close());
        },
      );
      abort.then((_) {
        if (done) return;
        done = true;
        subscription?.cancel().ignore();
        controller.addError(NetCacheCancelledException(url));
        unawaited(controller.close());
      });
    },
    onPause: () => subscription?.pause(),
    onResume: () => subscription?.resume(),
    // The cancel future of the source is not returned: it may belong to the
    // root zone, which would delay events in a fake-time zone.
    onCancel: () => subscription?.cancel().ignore(),
  );
  return controller.stream;
}

/// Encodes [value] as UTF-8; used by stores that persist JSON.
@internal
List<int> encodeUtf8(String value) => utf8.encode(value);

/// An `Age` header value: whole seconds, never negative.
int _ageSeconds(Duration age) => age.isNegative ? 0 : age.inSeconds;

/// Whether two body digests match. A store may keep only the start of a
/// digest (a `DiskStore` keeps 64 bits), so a prefix matches.
bool _sameDigest(String? a, String? b) => a != null && a == b;

/// The first 64 bits of [digest] in hex: the value of `CacheEntry.digest`.
String? _digestOf(Digest? digest) => digest?.toString().substring(0, 16);
