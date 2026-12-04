/// Test helpers for code that uses `net_http`.
///
/// ```dart
/// setUp(() => overrideNativeHttpClient((_) => MockClient(handler)));
/// tearDown(() => overrideNativeHttpClient(null));
/// ```
library;

import 'package:http/http.dart' as http;

import 'src/options.dart';
import 'src/override.dart';

export 'src/options.dart';

/// Makes `nativeHttpClient` return the client that [create] returns, with
/// [NativeHttpImplementation.standard], instead of a native one. Pass null
/// to end the override.
void overrideNativeHttpClient(
  http.Client Function(NativeHttpOptions options)? create,
) {
  debugClientOverride = create;
}
