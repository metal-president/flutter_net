## 0.1.1

- `pubspec.yaml` declares the supported platforms, so that pub.dev lists
  Android, iOS, macOS, Windows, Linux and the web (it listed 0.1.0 for the
  web only). No change in the code.

## 0.1.0

- First release: `nativeHttpClient()` returns NSURLSession on iOS and
  macOS and Cronet on Android, each with its own HTTP cache turned off, and
  `http.Client()` elsewhere.
- `NativeHttpOptions`, and `package:net_http/cupertino.dart` and
  `package:net_http/cronet.dart` for your own configuration.
- `package:net_http/testing.dart` to replace the client in tests.
- `NetHttpLog` (`level`, `onLog`) for the warnings `net_http` logs.
