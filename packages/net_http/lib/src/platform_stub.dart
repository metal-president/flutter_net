import 'package:http/http.dart' as http;

import 'options.dart';

/// Creates the client of a platform without `dart:io` (the web).
NativeHttpClient createPlatformClient(NativeHttpOptions options) =>
    NativeHttpClient(http.Client(), NativeHttpImplementation.standard);
