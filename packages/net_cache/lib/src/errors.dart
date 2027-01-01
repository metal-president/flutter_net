import 'package:http/http.dart';

import 'cache_info.dart';

/// The errors of `net_cache`.
///
/// [NetCacheNetworkException], [NetCacheTimeoutException] and
/// [NetCacheCancelledException] are also [ClientException]s, so code that
/// catches the errors of `package:http` keeps working. Failures to write to the
/// store are not thrown to the caller of a request; they go to
/// `NetCache.onError`.
sealed class NetCacheException implements Exception {
  /// A description of the error.
  String get message;
}

/// The server could not be reached, or the connection failed while the
/// response was received.
final class NetCacheNetworkException extends ClientException
    implements NetCacheException {
  /// Creates a network error.
  NetCacheNetworkException(super.message, [super.uri, this.cause]);

  /// The error thrown by the HTTP client, if any.
  final Object? cause;

  @override
  String toString() =>
      'NetCacheNetworkException: $message${uri != null ? ', uri=$uri' : ''}';
}

/// Which wait timed out.
enum TimeoutPhase {
  /// Waiting for the response headers.
  response,

  /// Waiting for the next part of the body.
  idle,
}

/// The server did not answer in time. Treated like a network error when
/// deciding whether to return a stale response.
final class NetCacheTimeoutException extends ClientException
    implements NetCacheException {
  /// Creates a timeout error.
  NetCacheTimeoutException(this.phase, this.timeout, [Uri? uri])
    : super(
        phase == TimeoutPhase.response
            ? 'No response within $timeout'
            : 'The response body stalled for $timeout',
        uri,
      );

  /// Which wait timed out.
  final TimeoutPhase phase;

  /// The limit that was exceeded.
  final Duration timeout;

  @override
  String toString() =>
      'NetCacheTimeoutException: $message${uri != null ? ', uri=$uri' : ''}';
}

/// The request was cancelled by its abort trigger, the cache was closed, or
/// the user signed out while the request was in progress (see
/// `NetCache.clearAuthorized`, `NetCache.clear`, and `NetCache.removeWhere`
/// with `forSignOut`).
final class NetCacheCancelledException extends RequestAbortedException
    implements NetCacheException {
  /// Creates a cancellation error.
  NetCacheCancelledException([super.uri]);

  @override
  String toString() =>
      'NetCacheCancelledException${uri != null ? ': uri=$uri' : ''}';
}

/// A response with a status code that the operation does not accept, such
/// as 404 for `getBytes` or `getFile`. The `CachingClient` returns such
/// responses instead of throwing.
final class NetCacheHttpStatusException implements NetCacheException {
  /// Creates an HTTP status error.
  NetCacheHttpStatusException(
    this.statusCode, {
    this.uri,
    this.reasonPhrase,
    this.cacheInfo,
  });

  /// The status code of the response.
  final int statusCode;

  /// The requested URL.
  final Uri? uri;

  /// The reason phrase of the response.
  final String? reasonPhrase;

  /// The cache metadata of the response.
  final CacheInfo? cacheInfo;

  @override
  String get message =>
      'HTTP $statusCode${reasonPhrase != null ? ' $reasonPhrase' : ''}';

  @override
  String toString() =>
      'NetCacheHttpStatusException: $message${uri != null ? ', uri=$uri' : ''}';
}

/// Another instance (in this or another process) has the store's directory
/// open for writing.
final class NetCacheStoreLockedException implements NetCacheException {
  /// Creates a store-locked error.
  NetCacheStoreLockedException(this.path, [this.cause]);

  /// The directory of the store.
  final String path;

  /// The error of the file lock, if any.
  final Object? cause;

  @override
  String get message =>
      'The cache directory $path is in use by another instance';

  @override
  String toString() => 'NetCacheStoreLockedException: $message';
}

/// The store's data could not be read and was discarded.
final class NetCacheStoreCorruptedException implements NetCacheException {
  /// Creates a store-corrupted error.
  NetCacheStoreCorruptedException(this.message, [this.cause]);

  @override
  final String message;

  /// The underlying error, if any.
  final Object? cause;

  @override
  String toString() => 'NetCacheStoreCorruptedException: $message';
}

/// Reading or writing the store failed. The request still got its response
/// from the network; the response was not stored.
///
/// With [incompleteClear], a `NetCache.clearAuthorized`, a
/// `NetCache.clear` or a `NetCache.removeWhere` with `forSignOut` could
/// not remove everything that it removes.
final class NetCacheStoreException implements NetCacheException {
  /// Creates a store error.
  NetCacheStoreException(this.message, [this.cause]) : incompleteClear = null;

  /// Creates the error of a removal of [incompleteClear] that could not
  /// remove everything (see [incompleteClear]).
  NetCacheStoreException.incompleteClear(
    this.message,
    CacheClearScope this.incompleteClear, [
    this.cause,
  ]);

  @override
  final String message;

  /// The underlying error.
  final Object? cause;

  /// Set when a `NetCache.clearAuthorized` ([CacheClearScope.authorized])
  /// or a `NetCache.clear` ([CacheClearScope.all]) could not remove
  /// everything that it removes: the store may still keep responses of
  /// that scope (of a user who signed out), for the next start of the app
  /// at least. A `NetCache.clearAuthorized` returns all the same; a
  /// `NetCache.clear` whose store cannot be emptied throws as well (see
  /// `NetCache.clear`). What is left is tried again at a later
  /// `NetCache.flush`, `NetCache.clearAuthorized` or `NetCache.clear`, or
  /// when the store closes (which of them depends on what was left: see
  /// `NetCache.clearAuthorized`).
  /// Also set, with [CacheClearScope.authorized], on the error that
  /// `NetCache.flush` and `NetCache.close` report while responses that a
  /// sign-out could not remove are still there (see
  /// `NetCache.clearAuthorized`). Set, with [CacheClearScope.all], on the
  /// errors of a `NetCache.removeWhere` with `forSignOut` (a removal for a
  /// sign-out, which removes only what its test matches): when the store
  /// could not mark the removal, or could not list, read or remove what
  /// the test was to be given, and when `NetCache.close` did not wait
  /// longer for it; and on the error that `NetCache.flush`,
  /// `NetCache.clearAuthorized` and `NetCache.close` report while what
  /// such a removal could not remove is still there (see
  /// `NetCache.removeWhere`). Null for the other failures of the store.
  final CacheClearScope? incompleteClear;

  @override
  String toString() =>
      'NetCacheStoreException: $message${cause != null ? ' ($cause)' : ''}';
}

/// The store has no room for a response, even after removing old entries
/// (for example when the browser's storage quota is used up). The
/// response is returned without being stored.
final class NetCacheStoreFullException implements NetCacheException {
  /// Creates a store-full error.
  NetCacheStoreFullException(this.message, [this.cause]);

  @override
  final String message;

  /// The underlying error, if any.
  final Object? cause;

  @override
  String toString() =>
      'NetCacheStoreFullException: $message${cause != null ? ' ($cause)' : ''}';
}
