import 'package:http/http.dart' as http;

/// The HTTP client implementation chosen by `nativeHttpClient`.
enum NativeHttpImplementation {
  /// `CupertinoClient` of `package:cupertino_http` (NSURLSession), on iOS
  /// and macOS.
  cupertino,

  /// `CronetClient` of `package:cronet_http` (Cronet), on Android.
  cronet,

  /// `http.Client()`: `IOClient` on Windows and Linux (and where the native
  /// client could not be created), `BrowserClient` on the web.
  standard,
}

/// Options of `nativeHttpClient`. Each option applies only to the
/// implementations named in its description; the others ignore it.
final class NativeHttpOptions {
  /// Creates options. Every option keeps the platform default when null.
  const NativeHttpOptions({
    this.userAgent,
    this.enableHttp2,
    this.enableQuic,
    this.enableBrotli,
    this.allowsCellularAccess,
    this.allowsConstrainedNetworkAccess,
    this.allowsExpensiveNetworkAccess,
    this.maxConnectionsPerHost,
  });

  /// The `User-Agent` header (Cronet, NSURLSession and `dart:io`; browsers
  /// do not allow it). A `User-Agent` header set on a request takes
  /// precedence.
  final String? userAgent;

  /// Whether HTTP/2 may be used (Cronet). NSURLSession always allows it.
  final bool? enableHttp2;

  /// Whether HTTP/3 (QUIC) may be used (Cronet). NSURLSession decides by
  /// itself.
  final bool? enableQuic;

  /// Whether Brotli compression may be used (Cronet).
  final bool? enableBrotli;

  /// Whether requests may use a cellular network (NSURLSession).
  final bool? allowsCellularAccess;

  /// Whether requests may be sent when Low Data Mode is on (NSURLSession).
  final bool? allowsConstrainedNetworkAccess;

  /// Whether requests may use an expensive network, such as cellular or a
  /// personal hotspot (NSURLSession).
  final bool? allowsExpensiveNetworkAccess;

  /// The most connections to one host at a time (NSURLSession), over
  /// HTTP/1.1: HTTP/2 and later ignore it. 6 by default.
  final int? maxConnectionsPerHost;

  @override
  bool operator ==(Object other) =>
      other is NativeHttpOptions &&
      other.userAgent == userAgent &&
      other.enableHttp2 == enableHttp2 &&
      other.enableQuic == enableQuic &&
      other.enableBrotli == enableBrotli &&
      other.allowsCellularAccess == allowsCellularAccess &&
      other.allowsConstrainedNetworkAccess == allowsConstrainedNetworkAccess &&
      other.allowsExpensiveNetworkAccess == allowsExpensiveNetworkAccess &&
      other.maxConnectionsPerHost == maxConnectionsPerHost;

  @override
  int get hashCode => Object.hash(
    userAgent,
    enableHttp2,
    enableQuic,
    enableBrotli,
    allowsCellularAccess,
    allowsConstrainedNetworkAccess,
    allowsExpensiveNetworkAccess,
    maxConnectionsPerHost,
  );
}

/// The client returned by `nativeHttpClient`: a [http.Client] that sends
/// every request through [inner] and tells which implementation it is.
final class NativeHttpClient extends http.BaseClient {
  /// Wraps [inner], an instance of [implementation].
  NativeHttpClient(this.inner, this.implementation);

  /// The client that sends the requests, such as a `CupertinoClient`.
  final http.Client inner;

  /// The implementation of [inner].
  final NativeHttpImplementation implementation;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      inner.send(request);

  @override
  void close() => inner.close();

  @override
  String toString() => 'NativeHttpClient(${implementation.name})';
}
