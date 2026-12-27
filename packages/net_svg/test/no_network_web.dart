import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:net_cache/testing.dart';
import 'package:net_image/net_image.dart';

/// Runs the declarations of the tests, [testMain], where an image request
/// that a test gives no fake client fails at once: before each test, the
/// client of `NetImage.configure` is [_noNetwork] (a test that configures
/// a client of its own replaces it).
Future<void> withoutNetwork(FutureOr<void> Function() testMain) async {
  setUp(() => NetImage.configure(client: _noNetwork));
  await testMain();
}

/// Sends a request to the network of the [FakeNetImage] that is set, as a
/// client of `NetImage.configure` is given every image request, also those
/// through the cache of the fake. Without a fake, it answers 400 at once:
/// a failed request would be a network error, and a widget without headers
/// then shows its image with an `<img>` element, which the browser loads
/// from the network itself.
final _noNetwork = FakeNetwork(
  fallback: (request) async {
    final fake = NetImage.debugOverride;
    if (fake == null) {
      return FakeResponse(
        400,
        reasonPhrase:
            'A test made a real request to ${request.url}: tests use fake '
            'clients only.',
      );
    }
    final response = await fake.network.send(request);
    return FakeResponse(
      response.statusCode,
      body: response.stream,
      headers: response.headers,
      reasonPhrase: response.reasonPhrase,
      contentLength: response.contentLength,
    );
  },
);
