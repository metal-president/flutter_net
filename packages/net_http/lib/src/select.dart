import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:http/http.dart' as http;

import 'options.dart';
import 'logging.dart';

/// The implementations whose fallback was logged, so that it is logged
/// once per isolate.
final _warned = <NativeHttpImplementation>{};

/// Forgets which fallbacks were logged.
@visibleForTesting
void resetFallbackWarnings() => _warned.clear();

/// Creates the client of one implementation, or throws when it cannot.
typedef ClientBuilder = http.Client Function(NativeHttpOptions options);

/// Chooses the implementation for [operatingSystem] (a value of
/// `Platform.operatingSystem`) and creates its client. When the native
/// client cannot be created, logs a warning (once per isolate) and returns
/// [standard]'s.
NativeHttpClient selectClient({
  required String operatingSystem,
  required NativeHttpOptions options,
  required ClientBuilder cupertino,
  required ClientBuilder cronet,
  required ClientBuilder standard,
}) {
  final (
    ClientBuilder? builder,
    NativeHttpImplementation implementation,
  ) = switch (operatingSystem) {
    'ios' || 'macos' => (cupertino, NativeHttpImplementation.cupertino),
    'android' => (cronet, NativeHttpImplementation.cronet),
    _ => (null, NativeHttpImplementation.standard),
  };
  if (builder != null) {
    try {
      return NativeHttpClient(builder(options), implementation);
    } on Object catch (error, stackTrace) {
      if (_warned.add(implementation)) {
        log(
          NetHttpLogLevel.warning,
          'The ${implementation.name} client could not be created; '
          'using http.Client() instead.',
          error: error,
          stackTrace: stackTrace,
        );
      }
    }
  }
  return NativeHttpClient(standard(options), NativeHttpImplementation.standard);
}
