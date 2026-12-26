import 'dart:async';
import 'dart:io';

/// Runs the declarations of the tests, [testMain], where every `HttpClient`
/// refuses real connections: its requests fail at once with a
/// [SocketException]. Set again once they are declared, as the
/// `TestWidgetsFlutterBinding` that a `testWidgets` starts sets its own
/// client (which answers 400) when it starts.
Future<void> withoutNetwork(FutureOr<void> Function() testMain) async {
  HttpOverrides.global = _NoNetwork();
  await testMain();
  HttpOverrides.global = _NoNetwork();
}

final class _NoNetwork extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      super.createHttpClient(context)
        ..connectionFactory = (url, proxyHost, proxyPort) => Future.error(
          SocketException(
            'A test made a real connection to $url: tests use fake clients '
            'only.',
          ),
        );
}
