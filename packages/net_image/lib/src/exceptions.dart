import 'package:net_cache/net_cache.dart';

/// Why a `NetImage` could not show its image. Passed to `errorBuilder` and
/// `onError`; never thrown into the app or reported to `FlutterError`.
sealed class NetImageLoadException implements Exception {
  const NetImageLoadException(this.url);

  /// The URL of the image, if it was known.
  final Uri? url;

  /// A description of the problem.
  String get message;

  /// Whether retrying may help (network errors, timeouts and some HTTP
  /// statuses).
  bool get isTransient;

  @override
  String toString() => '$runtimeType: $message';
}

/// The server answered with a status other than 2xx.
final class NetImageHttpStatusException extends NetImageLoadException {
  /// Creates an HTTP error.
  const NetImageHttpStatusException(
    this.statusCode, {
    Uri? url,
    this.reasonPhrase,
    this.cause,
  }) : super(url);

  /// The status code.
  final int statusCode;

  /// The `net_cache` error, when the status came from `NetCache.getFile`
  /// or a similar call.
  final Object? cause;

  /// The reason phrase, if any.
  final String? reasonPhrase;

  @override
  String get message =>
      'HTTP $statusCode${reasonPhrase == null ? '' : ' $reasonPhrase'}'
      '${url == null ? '' : ' for $url'}';

  @override
  bool get isTransient =>
      const {408, 429, 500, 502, 503, 504}.contains(statusCode);
}

/// The server could not be reached (offline, DNS failure, connection
/// reset), or the browser blocked the request (CORS).
final class NetImageNetworkException extends NetImageLoadException {
  /// Creates a network error.
  const NetImageNetworkException(super.url, {this.cause});

  /// The underlying error.
  final Object? cause;

  @override
  String get message =>
      'Network error${url == null ? '' : ' for $url'}'
      '${cause == null ? '' : ': $cause'}';

  @override
  bool get isTransient => true;
}

/// The response or its body did not arrive in time.
final class NetImageTimeoutException extends NetImageLoadException {
  /// Creates a timeout error.
  const NetImageTimeoutException(super.url, {this.cause});

  /// The underlying error.
  final Object? cause;

  @override
  String get message => 'Timed out${url == null ? '' : ' loading $url'}';

  @override
  bool get isTransient => true;
}

/// The bytes are not an image that the platform can decode.
final class NetImageDecodeException extends NetImageLoadException {
  /// Creates a decode error.
  const NetImageDecodeException(
    super.url, {
    this.cause,
    this.contentType,
    this.hint,
  });

  /// The error of the decoder.
  final Object? cause;

  /// The `Content-Type` of the response, if any.
  final String? contentType;

  /// How to fix the error, when known: for example, for an SVG image, how
  /// to add SVG support.
  final String? hint;

  @override
  String get message =>
      'Could not decode the image${url == null ? '' : ' at $url'}'
      '${contentType == null ? '' : ' ($contentType)'}'
      '${hint == null ? '' : '. $hint'}';

  @override
  bool get isTransient => false;
}

/// The URL is null, empty or not an absolute http(s) URL.
final class NetImageInvalidUrlException extends NetImageLoadException {
  /// Creates an invalid-URL error for [value].
  const NetImageInvalidUrlException(this.value) : super(null);

  /// The value given as the URL.
  final String? value;

  @override
  String get message => value == null || value!.isEmpty
      ? 'No image URL'
      : 'Not a valid image URL: "$value"';

  @override
  bool get isTransient => false;
}

/// The load was cancelled (for example because no widget shows the image
/// anymore), or was not started: a `NetImage` loads nothing with fixed
/// `headers` with credentials that it got before a sign-out, or before a
/// clear of the cache that it has them with (see `NetImage.clearAuthorized`).
final class NetImageCancelledException extends NetImageLoadException {
  /// Creates a cancellation error.
  const NetImageCancelledException(super.url, {this.cause});

  /// The `net_cache` error, when the cancellation came from `net_cache`.
  final Object? cause;

  @override
  String get message => 'Cancelled${url == null ? '' : ' loading $url'}';

  /// True, except for a load that was not started for the headers of
  /// before a sign-out, or before a clear of the cache that the widget has
  /// them with: trying again with the same headers loads nothing.
  @override
  bool get isTransient => !identical(cause, heldForSignOut);
}

/// The [NetImageCancelledException.cause] of a load that a `NetImage` did
/// not start: its fixed headers with credentials are of before a sign-out,
/// or before a clear of the cache that it has them with.
const Object heldForSignOut = _HeldForSignOut();

final class _HeldForSignOut {
  const _HeldForSignOut();

  @override
  String toString() =>
      'Not started: fixed headers with credentials given before a sign-out, '
      'or before a clear of the cache that the widget has them with';
}

/// Converts an error of `net_cache` or of the HTTP client.
NetImageLoadException convertLoadError(Object error, Uri? url) =>
    switch (error) {
      NetImageLoadException() => error,
      NetCacheHttpStatusException() => NetImageHttpStatusException(
        error.statusCode,
        url: url,
        reasonPhrase: error.reasonPhrase,
        cause: error,
      ),
      NetCacheTimeoutException() => NetImageTimeoutException(url, cause: error),
      NetCacheCancelledException() => NetImageCancelledException(
        url,
        cause: error,
      ),
      _ => NetImageNetworkException(url, cause: error),
    };
