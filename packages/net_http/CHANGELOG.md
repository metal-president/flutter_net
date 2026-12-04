## 0.1.0

- First release: `nativeHttpClient()` returns NSURLSession on iOS and
  macOS and Cronet on Android, each with its own HTTP cache turned off, and
  `http.Client()` elsewhere.
- `NativeHttpOptions`, and `package:net_http/cupertino.dart` and
  `package:net_http/cronet.dart` for your own configuration.
- `package:net_http/testing.dart` to replace the client in tests.
- `logLevel` and `onLog` for the warnings `net_http` logs.
