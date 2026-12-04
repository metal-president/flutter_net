import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:net_http/testing.dart';
import 'package:net_http_example/main.dart';

void main() {
  tearDown(() => overrideNativeHttpClient(null));

  testWidgets('shows the client', (tester) async {
    overrideNativeHttpClient(
      (_) => MockClient((_) async => http.Response('ok', 200)),
    );
    await tester.pumpWidget(const ExampleApp());
    expect(find.textContaining('Client:'), findsOneWidget);
  });
}
