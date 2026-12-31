import 'package:http/http.dart' as http;
import 'package:net_cache/net_cache.dart';

// The one in the README: readme_test.dart compares them.

class SizeLimitedClient extends http.BaseClient {
  SizeLimitedClient(this._client, {required this.maxBytes});

  final http.Client _client;
  final int maxBytes;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final response = await _client.send(request);
    final isTooLarge = (response.contentLength ?? 0) > maxBytes;
    var received = 0;
    return http.StreamedResponse(
      response.stream.map((chunk) {
        received += chunk.length;
        if (!isTooLarge && received <= maxBytes) return chunk;
        throw NetCacheHttpStatusException(413, uri: request.url);
      }),
      response.statusCode,
      contentLength: response.contentLength,
      request: response.request,
      headers: response.headers,
      isRedirect: response.isRedirect,
      reasonPhrase: response.reasonPhrase,
    );
  }

  @override
  void close() => _client.close();
}
