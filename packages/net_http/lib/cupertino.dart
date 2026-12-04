/// A `CupertinoClient` built from your own `URLSessionConfiguration`, for
/// iOS and macOS. Import this library only in code that runs there: it
/// does not compile for the web.
library;

import 'package:cupertino_http/cupertino_http.dart';

import 'src/cupertino.dart';
import 'src/options.dart';

/// Returns a `CupertinoClient` for [configuration], or for the default
/// configuration of `nativeHttpClient` when it is null.
///
/// The session is created once for each [configuration] object and
/// [options] and shared, so that requests reuse its connections; closing
/// the returned client leaves the session open. A session for a
/// [configuration] is closed after the configuration and the clients
/// using it are garbage collected; the default one lives as long as the
/// isolate. Change a [configuration] before the first call: later changes
/// are not seen.
///
/// A [configuration] is used as given, and a warning is logged when its
/// `URLCache` is set (with a request cache policy that uses it) or
/// `waitsForConnectivity` is on. The non-null [options] are applied to the
/// configuration. Warnings are logged with the settings of `NetHttpLog`.
NativeHttpClient cupertinoHttpClient({
  URLSessionConfiguration? configuration,
  NativeHttpOptions options = const NativeHttpOptions(),
}) => NativeHttpClient(
  createCupertinoClient(options, configuration: configuration),
  NativeHttpImplementation.cupertino,
);
