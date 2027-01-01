import 'dart:async';

import 'package:http/http.dart' as http;
import 'package:net_cache/net_cache.dart';
import 'package:net_cache/testing.dart';

const url = 'https://example.com/a';
final uri = Uri.parse(url);

/// Wraps the fake network before the cache uses it; other_client_test.dart
/// runs the specification tests through another client this way.
http.Client Function(FakeNetwork network) wrapNetwork = _same;

http.Client _same(FakeNetwork network) => network;

/// A cache with a fake clock and a fake network.
class Harness {
  Harness({
    FreshnessOptions freshness = const FreshnessOptions(),
    CacheStore? store,
    RetryOptions retry = RetryOptions.none,
    bool serveStaleWhenOffline = true,
    Duration? maxOfflineStaleness,
    AuthorizedStorage storeAuthorizedResponses = AuthorizedStorage.store,
    AuthorizedRequestTest isAuthorized = hasCredentialHeaders,
    bool storeSetCookie = false,
    bool conditionalRequests = true,
    Duration responseTimeout = const Duration(seconds: 30),
    Duration idleTimeout = const Duration(seconds: 30),
    int maxConnectionsPerHost = 6,
    int maxConnections = 12,
    int memoryMaxBytes = 0,
    bool shared = false,
    ResumeOptions resume = const ResumeOptions(),
    LogHandler? onLog,
    LogLevel? logLevel,
  }) {
    cache = NetCache(
      store: store,
      client: wrapNetwork(network),
      clock: clock.now,
      freshness: freshness,
      retry: retry,
      serveStaleWhenOffline: serveStaleWhenOffline,
      maxOfflineStaleness: maxOfflineStaleness,
      storeAuthorizedResponses: storeAuthorizedResponses,
      isAuthorized: isAuthorized,
      storeSetCookie: storeSetCookie,
      conditionalRequests: conditionalRequests,
      responseTimeout: responseTimeout,
      idleTimeout: idleTimeout,
      maxConnectionsPerHost: maxConnectionsPerHost,
      maxConnections: maxConnections,
      memoryMaxBytes: memoryMaxBytes,
      shared: shared,
      resume: resume,
      logLevel: logLevel ?? (onLog == null ? LogLevel.none : LogLevel.warning),
      onLog: onLog,
      onError: (error, _) => errors.add(error),
    );
  }

  final clock = FakeClock(DateTime.utc(2026, 3, 1, 12));
  final network = FakeNetwork();
  late final NetCache cache;
  final errors = <Object>[];

  /// Answers [path] with [handler].
  void serve(
    FutureOr<FakeResponse> Function(http.BaseRequest r) handler, [
    String path = url,
  ]) {
    network.on(path, handler);
  }

  /// Answers [path] with status [status], [body] and [headers]. The Date
  /// header is set to the clock's time unless given.
  void respond(
    int status, {
    Object body = 'body',
    Map<String, String> headers = const {},
    String path = url,
  }) {
    serve(
      (_) => FakeResponse(
        status,
        body: body,
        headers: {'date': httpDate(clock.now()), ...headers},
      ),
      path,
    );
  }

  Future<CachedResponse> get({
    String path = url,
    Map<String, String>? headers,
    CachePolicy policy = CachePolicy.standard,
    String? cacheKey,
  }) => cache.get(
    Uri.parse(path),
    headers: headers,
    policy: policy,
    cacheKey: cacheKey,
  );

  int get requests => network.count();

  Future<void> close() => cache.close();
}

String httpDate(DateTime time) {
  const days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  const months = [
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', //
    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
  ];
  final t = time.toUtc();
  String two(int n) => n.toString().padLeft(2, '0');
  return '${days[t.weekday - 1]}, ${two(t.day)} ${months[t.month - 1]} '
      '${t.year} ${two(t.hour)}:${two(t.minute)}:${two(t.second)} GMT';
}

/// Lets pending microtasks and timers of zero duration run.
Future<void> settle() async {
  for (var i = 0; i < 20; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}
