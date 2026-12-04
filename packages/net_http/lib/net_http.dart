/// The native HTTP client of each platform, with its own HTTP cache turned
/// off, as an `http.Client`.
///
/// ```dart
/// void main() {
///   runWithClient(() => runApp(const MyApp()), nativeHttpClient);
/// }
/// ```
library;

import 'src/options.dart';
import 'src/override.dart';
import 'src/platform_stub.dart' if (dart.library.io) 'src/platform_io.dart';

export 'src/logging.dart'
    show NetHttpLog, NetHttpLogHandler, NetHttpLogLevel, NetHttpLogRecord;
export 'src/options.dart';

/// Returns the native HTTP client of the platform, with its HTTP cache
/// turned off:
///
/// - iOS and macOS: `CupertinoClient` (NSURLSession) without a `URLCache`,
///   with a request cache policy that ignores cached data and
///   `waitsForConnectivity` off, so requests fail at once when offline.
/// - Android: `CronetClient` with the Cronet HTTP cache disabled. The
///   `CronetEngine` is built once and shared. When Cronet is not
///   available, logs a warning and returns `http.Client()`.
/// - Windows, Linux and the web: `http.Client()`.
///
/// [NativeHttpClient.implementation] tells which one was chosen. The client
/// works only in the isolate that created it; create one in each isolate.
/// Close it when it is no longer needed.
///
/// Warnings are logged with the settings of [NetHttpLog].
NativeHttpClient nativeHttpClient({
  NativeHttpOptions options = const NativeHttpOptions(),
}) {
  final override = debugClientOverride;
  if (override != null) {
    return NativeHttpClient(
      override(options),
      NativeHttpImplementation.standard,
    );
  }
  return createPlatformClient(options);
}
