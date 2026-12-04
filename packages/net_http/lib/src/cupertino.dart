import 'package:cupertino_http/cupertino_http.dart';
import 'package:http/http.dart' as http;
import 'package:flutter/foundation.dart' show visibleForTesting;

import 'options.dart';
import 'logging.dart';

const _ignoreCache =
    NSURLRequestCachePolicy.NSURLRequestReloadIgnoringLocalCacheData;
const _ignoreAllCaches =
    NSURLRequestCachePolicy.NSURLRequestReloadIgnoringLocalAndRemoteCacheData;

/// Returns a `CupertinoClient` without the NSURLSession HTTP cache.
///
/// Without [configuration], one session is created for each [options] and
/// kept for the life of the isolate. With one, a session is created for
/// each [configuration] object and [options], and closed once neither the
/// configuration nor a client using it is reachable. Closing the returned
/// client leaves the session open.
///
/// Without [configuration], the default session configuration is used with
/// no `URLCache`, a request cache policy that ignores cached data, and
/// `waitsForConnectivity` off. A [configuration] is used as given, with a
/// warning when its cache or `waitsForConnectivity` is on. The
/// non-null [options] are applied to the configuration in both cases.
http.Client createCupertinoClient(
  NativeHttpOptions options, {
  URLSessionConfiguration? configuration,
}) => sharedCupertinoClient(
  configuration,
  options,
  () => _create(options, configuration),
);

final _defaultSessions = <NativeHttpOptions, http.Client>{};
final _configuredSessions = Expando<Map<NativeHttpOptions, http.Client>>();
final _closeUnused = Finalizer<http.Client>((client) => client.close());

/// The client that [build] creates for [configuration] and [options],
/// shared so that requests reuse the session's connections. Without a
/// configuration it is kept for the life of the isolate; with one, it is
/// closed after the configuration and the returned clients are garbage
/// collected. Closing the returned client does not close it.
@visibleForTesting
http.Client sharedCupertinoClient(
  Object? configuration,
  NativeHttpOptions options,
  http.Client Function() build,
) {
  if (configuration == null) {
    return _Shared(_defaultSessions[options] ??= build(), null);
  }
  final byOptions = _configuredSessions[configuration] ??= {};
  var client = byOptions[options];
  if (client == null) {
    client = byOptions[options] = build();
    _closeUnused.attach(configuration, client);
  }
  return _Shared(client, configuration);
}

/// A shared client that [close] leaves open.
final class _Shared extends http.BaseClient {
  _Shared(this._inner, this._configuration);

  final http.Client _inner;

  /// Kept reachable while this client is, so that the session stays open
  /// (the pragma keeps the compiler from removing the field, which is
  /// never read).
  @pragma('vm:entry-point')
  // ignore: unused_field
  final Object? _configuration;
  bool _closed = false;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    if (_closed) {
      throw http.ClientException('The client is closed.', request.url);
    }
    return _inner.send(request);
  }

  @override
  void close() => _closed = true;
}

http.Client _create(
  NativeHttpOptions options,
  URLSessionConfiguration? configuration,
) {
  final config =
      configuration ?? URLSessionConfiguration.defaultSessionConfiguration();
  if (configuration == null) {
    config
      ..cache = null
      ..requestCachePolicy = _ignoreCache
      ..waitsForConnectivity = false;
  } else {
    final policy = config.requestCachePolicy;
    if (config.cache != null &&
        policy != _ignoreCache &&
        policy != _ignoreAllCaches) {
      log(
        NetHttpLogLevel.warning,
        'The URLSessionConfiguration has a URLCache. Responses may come from '
        'the NSURLSession cache, and cache metadata may be wrong. Set its '
        'cache to null.',
      );
    }
    if (config.waitsForConnectivity) {
      log(
        NetHttpLogLevel.warning,
        'The URLSessionConfiguration waits for connectivity: requests made '
        'while offline do not fail until the connection returns.',
      );
    }
  }
  if (options.allowsCellularAccess case final value?) {
    config.allowsCellularAccess = value;
  }
  if (options.allowsConstrainedNetworkAccess case final value?) {
    config.allowsConstrainedNetworkAccess = value;
  }
  if (options.allowsExpensiveNetworkAccess case final value?) {
    config.allowsExpensiveNetworkAccess = value;
  }
  if (options.maxConnectionsPerHost case final value?) {
    config.httpMaximumConnectionsPerHost = value;
  }
  if (options.userAgent case final value?) {
    config.httpAdditionalHeaders = {
      ...?config.httpAdditionalHeaders,
      'User-Agent': value,
    };
  }
  return CupertinoClient.fromSessionConfiguration(config);
}
