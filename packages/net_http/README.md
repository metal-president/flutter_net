# net_http

The native HTTP client of each platform as an `http.Client`, set up for use
with an app-level cache: NSURLSession on iOS and macOS, Cronet on Android,
each with its own HTTP cache turned off. Use it with an app-level cache
such as `net_cache`: on its own, nothing is cached (to keep the
platform's own cache, use `cupertino_http` or `cronet_http` directly).
Add the package and `http`, then wrap `runApp`:

```sh
flutter pub add net_http http
```

<!-- no-check -->
```dart
import 'package:http/http.dart' as http;
import 'package:net_http/net_http.dart';

void main() {
  http.runWithClient(() => runApp(const MyApp()), nativeHttpClient);
}
```

Every `http.Client()` created in the app, including the default client of
[`net_cache`](https://pub.dev/packages/net_cache) and
[`net_image`](https://pub.dev/packages/net_image), is then the native
client. You can also pass it explicitly:

```dart
final client = nativeHttpClient();
print(client.implementation); // cupertino, cronet or standard
```

Native clients support HTTP/2 and HTTP/3, and follow the system proxy and
VPN settings. They trust certificates that the user installed on iOS and
macOS; on Android, only when the app's network security config trusts
`src="user"` (apps targeting Android 7.0 or later do not by default).

**Requirements:** Flutter 3.50 or later. iOS 15 or later, macOS 12 or
later, Android 7.0 (API 24) or later. No native code of its own: it uses
`cupertino_http` and `cronet_http`. A macOS app needs the
`com.apple.security.network.client` entitlement in
`macos/Runner/DebugProfile.entitlements` and `Release.entitlements` to
reach the network. A Flutter app for Android needs
`<uses-permission android:name="android.permission.INTERNET"/>` in
`android/app/src/main/AndroidManifest.xml` for release builds (Flutter's
template has it only in the debug and profile manifests).

> **Status:** 0.1.x. Breaking changes come with a new minor version
> (0.2.0).

## What you get

| Platform | Client | Settings |
| --- | --- | --- |
| iOS, macOS | `CupertinoClient` (NSURLSession) | No `URLCache`; a request cache policy that ignores cached data; `waitsForConnectivity` off, so requests fail at once when offline |
| Android | `CronetClient` (Cronet) | HTTP cache disabled; one `CronetEngine` for each set of options, built once and shared |
| Windows, Linux, web | `http.Client()` | Unchanged |

When Cronet is not available (for example on a device without Google Play
Services), `nativeHttpClient` logs a warning and returns `http.Client()`.

Why the native cache is turned off: a native cache answers requests
without the network and turns 304 responses into 200 responses, so an
app-level cache stores everything twice and cannot tell a revalidation
from a download.

## Options

```dart
final client = nativeHttpClient(
  options: const NativeHttpOptions(
    userAgent: 'MyApp/1.0',
    enableQuic: true, // Cronet
    enableBrotli: true, // Cronet
    allowsCellularAccess: true, // NSURLSession
    allowsConstrainedNetworkAccess: false, // NSURLSession: Low Data Mode
    maxConnectionsPerHost: 8, // NSURLSession, over HTTP/1.1
  ),
);
```

Unset options keep the platform defaults. Each option applies only to the
clients named in its documentation.

## Your own configuration

For full control, build the client from your own `URLSessionConfiguration`
or `CronetEngine` with `package:net_http/cupertino.dart` or
`package:net_http/cronet.dart`, and add `cupertino_http` or `cronet_http`
to your dependencies for their types. Import these only in code that runs
on those platforms; they do not compile for the web.

<!-- no-check -->
```dart
import 'package:cupertino_http/cupertino_http.dart';
import 'package:net_http/cupertino.dart';

final client = cupertinoHttpClient(
  configuration: URLSessionConfiguration.ephemeralSessionConfiguration()
    ..cache = null,
);
```

A warning is logged when the configuration has a `URLCache` or waits for
connectivity. A `CronetEngine`'s cache mode cannot be read, so build it
with `cacheMode: CacheMode.disabled` and pass it to
`cronetHttpClient(engine: ...)`; the first call in each isolate logs a
reminder, which `silenceCacheReminder: true` turns off. The common Cronet
settings are in `NativeHttpOptions`, so most apps need no engine of their
own.

## Logging

`net_http` logs only warnings: a fallback to `http.Client()`, a
configuration that keeps the native cache, and the `CronetEngine`
reminder. By default they go to `dart:developer` `log` at level 900 under
the name `net_http`. To send them elsewhere or turn them off, set
`NetHttpLog` in `main`, before creating clients:

```dart
NetHttpLog.level = NetHttpLogLevel.none; // or error, warning, info, debug
NetHttpLog.onLog = (record) => debugPrint(record.toString());
```

The settings are static, so they apply to the isolate that sets them:
set them in each isolate that creates clients. `net_http` does not depend
on `net_cache`, so it has its own settings, in the same form: the same
level names, and a record with the level, message, package name
(`net_http`), time, error and stack trace.

## Cronet without Google Play Services

By default Cronet comes from Google Play Services. To bundle Cronet with
the app instead, build with:

```sh
flutter build apk --dart-define=cronetHttpNoPlay=true
```

This makes the app larger. See the `cronet_http` documentation for
details.

## Notes

- A native client works only in the isolate that created it. Create one in
  each isolate that sends requests.
- Close a client created with `nativeHttpClient()` when it is no longer
  needed. Clients that `http.Client()` returns under `runWithClient` can
  be closed as usual, or left open. On iOS, macOS and Android, the clients with the same options
  share one session (or Cronet engine) for the life of the isolate, so
  they reuse its connections; closing a client leaves the session open.
  A session for your own `URLSessionConfiguration` is closed after the
  configuration and its clients are garbage collected.
- Timeouts and retries are left to the code that uses the client (such as
  `net_cache`), so they work the same on every platform.

## Testing

`package:net_http/testing.dart` makes `nativeHttpClient` return a client
of your choice, such as `MockClient` of `package:http/testing.dart`:

<!-- no-check -->
```dart
setUp(() => overrideNativeHttpClient(
      (_) => MockClient((request) async => http.Response('ok', 200)),
    ));
tearDown(() => overrideNativeHttpClient(null));
```

## Maintenance

The package supports the Flutter versions listed under Requirements and is
tested on stable and beta. Changes are listed in the
[changelog](CHANGELOG.md); versions follow semantic versioning.

## License

MIT
