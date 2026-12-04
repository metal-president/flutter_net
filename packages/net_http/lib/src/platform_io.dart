import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

import 'cronet.dart';
import 'cupertino.dart';
import 'options.dart';
import 'select.dart';

/// Creates the client of a platform with `dart:io`.
NativeHttpClient createPlatformClient(NativeHttpOptions options) =>
    selectClient(
      operatingSystem: Platform.operatingSystem,
      options: options,
      cupertino: createCupertinoClient,
      cronet: createCronetClient,
      standard: createStandardClient,
    );

/// Creates `http.Client()`, or an `IOClient` with the User-Agent of
/// [options].
http.Client createStandardClient(NativeHttpOptions options) {
  final userAgent = options.userAgent;
  if (userAgent == null) return http.Client();
  return IOClient(HttpClient()..userAgent = userAgent);
}
