import 'package:cronet_http/cronet_http.dart';
import 'package:http/http.dart' as http;

import 'options.dart';
import 'logging.dart';

final _engines = <NativeHttpOptions, CronetEngine>{};
Object? _buildError;
var _warnedAboutEngine = false;

/// Creates a `CronetClient`.
///
/// Without [engine], uses a `CronetEngine` with its HTTP cache disabled,
/// built once for each distinct [options] and kept for the life of the
/// isolate. Throws when Cronet is not available (for example without
/// Google Play Services, unless the embedded Cronet is used); later calls
/// then throw at once.
///
/// An [engine] is used as given. Its cache mode cannot be read, so the
/// first call in each isolate logs a reminder to build it with
/// `CacheMode.disabled`, unless [silenceCacheReminder] is true.
http.Client createCronetClient(
  NativeHttpOptions options, {
  CronetEngine? engine,
  bool silenceCacheReminder = false,
}) {
  if (engine != null) {
    if (!_warnedAboutEngine && !silenceCacheReminder) {
      _warnedAboutEngine = true;
      log(
        NetHttpLogLevel.warning,
        'Build the CronetEngine with cacheMode: CacheMode.disabled. With '
        'the Cronet cache on, responses may come from that cache and cache '
        'metadata may be wrong.',
      );
    }
    return CronetClient.fromCronetEngine(engine);
  }
  final error = _buildError;
  if (error != null) throw error;
  try {
    final built = _engines[options] ??= CronetEngine.build(
      cacheMode: CacheMode.disabled,
      enableBrotli: options.enableBrotli,
      enableHttp2: options.enableHttp2,
      enableQuic: options.enableQuic,
      userAgent: options.userAgent,
    );
    return CronetClient.fromCronetEngine(built);
  } on Object catch (error) {
    _buildError = error;
    rethrow;
  }
}
