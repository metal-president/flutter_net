import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';
import 'package:net_http/net_http.dart';

void main() {
  // Every http.Client() in the app is now the native client of the
  // platform, with its own HTTP cache off.
  http.runWithClient(() => runApp(const ExampleApp()), nativeHttpClient);
}

class ExampleApp extends StatelessWidget {
  const ExampleApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'net_http',
      theme: ThemeData(colorSchemeSeed: Colors.teal),
      home: const RequestPage(),
    );
  }
}

class RequestPage extends StatefulWidget {
  const RequestPage({super.key});

  @override
  State<RequestPage> createState() => _RequestPageState();
}

class _RequestPageState extends State<RequestPage> {
  final _client = http.Client();
  String _result = 'Not sent yet';
  bool _sending = false;

  @override
  void dispose() {
    _client.close();
    super.dispose();
  }

  Future<void> _send() async {
    setState(() => _sending = true);
    try {
      final response = await _client.get(Uri.https('httpbin.org', '/cache/60'));
      _result =
          'HTTP ${response.statusCode}\n'
          'cache-control: ${response.headers['cache-control']}\n'
          '${response.body.length} bytes';
    } on Object catch (error) {
      _result = 'Failed: $error';
    }
    if (mounted) setState(() => _sending = false);
  }

  @override
  Widget build(BuildContext context) {
    final client = _client;
    final implementation = client is NativeHttpClient
        ? client.implementation.name
        : client.runtimeType.toString();
    return Scaffold(
      appBar: AppBar(title: const Text('net_http')),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Client: $implementation'),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: _sending ? null : _send,
              child: const Text('Send a request'),
            ),
            const SizedBox(height: 16),
            Text(_result),
          ],
        ),
      ),
    );
  }
}
