/// A `CronetClient` built from your own `CronetEngine`, for Android. Import
/// this library only in code that runs there: it does not compile for the
/// web.
library;

import 'package:cronet_http/cronet_http.dart';

import 'src/cronet.dart';
import 'src/options.dart';

/// Returns a `CronetClient` for [engine], or for the shared engine of
/// `nativeHttpClient` when it is null.
///
/// Prefer the [options] (HTTP/2, QUIC, Brotli, User-Agent) without an
/// [engine]: then net_http builds the engine with its cache disabled.
///
/// Build an [engine] with `cacheMode: CacheMode.disabled`: its cache mode
/// cannot be read, so the first call in each isolate logs a reminder. Pass
/// [silenceCacheReminder] when the engine is built that way. Unlike
/// `nativeHttpClient`, this throws when Cronet is not available.
///
/// The reminder is logged with the settings of `NetHttpLog`.
NativeHttpClient cronetHttpClient({
  CronetEngine? engine,
  NativeHttpOptions options = const NativeHttpOptions(),
  bool silenceCacheReminder = false,
}) => NativeHttpClient(
  createCronetClient(
    options,
    engine: engine,
    silenceCacheReminder: silenceCacheReminder,
  ),
  NativeHttpImplementation.cronet,
);
