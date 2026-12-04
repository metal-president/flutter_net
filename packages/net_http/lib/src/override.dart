import 'package:http/http.dart' as http;

import 'options.dart';

/// When set, `nativeHttpClient` returns the client this function creates.
http.Client Function(NativeHttpOptions options)? debugClientOverride;
