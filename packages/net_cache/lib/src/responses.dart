import 'dart:async';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'cache_info.dart';

/// A streamed response with its [cacheInfo].
class CachedStreamedResponse extends http.StreamedResponse
    implements http.BaseResponseWithUrl {
  /// Creates a streamed response.
  CachedStreamedResponse(
    super.stream,
    super.statusCode, {
    required this.cacheInfo,
    required this.url,
    super.contentLength,
    super.request,
    super.headers,
    super.isRedirect,
    super.persistentConnection,
    super.reasonPhrase,
  });

  /// Where the response came from and how fresh it is.
  final CacheInfo cacheInfo;

  /// The URL of the response: the final URL after redirects when the HTTP
  /// client reports it, otherwise the requested URL.
  @override
  final Uri url;
}

/// A response with its [cacheInfo].
class CachedResponse extends http.Response implements http.BaseResponseWithUrl {
  /// Creates a response.
  CachedResponse(
    Uint8List super.bodyBytes,
    super.statusCode, {
    required this.cacheInfo,
    required this.url,
    super.request,
    super.headers,
    super.isRedirect,
    super.persistentConnection,
    super.reasonPhrase,
  }) : super.bytes();

  /// Reads the whole body of [response].
  static Future<CachedResponse> fromStream(
    CachedStreamedResponse response,
  ) async {
    final body = await readAllBytes(response.stream);
    return CachedResponse(
      body,
      response.statusCode,
      cacheInfo: response.cacheInfo,
      url: response.url,
      request: response.request,
      headers: response.headers,
      isRedirect: response.isRedirect,
      persistentConnection: response.persistentConnection,
      reasonPhrase: response.reasonPhrase,
    );
  }

  /// Where the response came from and how fresh it is.
  final CacheInfo cacheInfo;

  /// The URL of the response: the final URL after redirects when the HTTP
  /// client reports it, otherwise the requested URL.
  @override
  final Uri url;
}

/// Collects [stream] into one list. Faster than `ByteStream.toBytes` for
/// large bodies: chunks are joined once instead of byte by byte.
Future<Uint8List> readAllBytes(Stream<List<int>> stream) {
  // Not `await for`: on the web, its end can be scheduled in the root
  // zone, which a test's fake time does not run.
  final completer = Completer<Uint8List>();
  final builder = BytesBuilder(copy: false);
  stream.listen(
    builder.add,
    onError: completer.completeError,
    onDone: () => completer.complete(builder.takeBytes()),
    cancelOnError: true,
  );
  return completer.future;
}
