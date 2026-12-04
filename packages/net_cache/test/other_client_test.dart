// Runs the specification tests with the network reached through another
// HTTP library, wrapped in a `BaseClient` as the README shows.
import 'dart:async';

import 'package:http/http.dart' as http;
import 'package:net_cache/net_cache.dart';
import 'package:net_cache/testing.dart';
import 'package:test/test.dart';

import 'helpers.dart';
import 'post_test.dart' as post;
import 'range_test.dart' as range;
import 'rfc9111_test.dart' as rfc9111;

void main() {
  setUpAll(() {
    wrapNetwork = (network) => OtherClientAdapter(OtherHttpClient(network));
  });
  tearDownAll(() => wrapNetwork = (network) => network);

  group('through another client', () {
    test('the harness of the specification tests uses it', () async {
      final h = Harness()..respond(200);
      final before = OtherHttpClient.fetched;
      await h.get();
      expect(OtherHttpClient.fetched, before + 1);
      await h.close();
    });

    test('requests and responses keep their fields', () async {
      final network = FakeNetwork()
        ..on(
          url,
          (r) => FakeResponse(
            201,
            body: 'created',
            headers: {'x-echo': r.headers['x-test'] ?? ''},
            reasonPhrase: 'Created',
          ),
        );
      final client = OtherClientAdapter(OtherHttpClient(network));
      final request = http.Request('POST', uri)
        ..headers['x-test'] = 'yes'
        ..body = 'payload';
      final response = await http.Response.fromStream(
        await client.send(request),
      );
      expect(response.statusCode, 201);
      expect(response.reasonPhrase, 'Created');
      expect(response.body, 'created');
      expect(response.headers['x-echo'], 'yes');
      final sent = network.last()! as http.Request;
      expect(sent.method, 'POST');
      expect(sent.body, 'payload');
      client.close();
      expect(network.isClosed, isTrue);
    });

    test('a failure of the other client is a network failure', () async {
      final network = FakeNetwork()..offline = true;
      final cache = NetCache(
        client: OtherClientAdapter(OtherHttpClient(network)),
        logLevel: LogLevel.none,
      );
      await expectLater(
        cache.get(uri),
        throwsA(isA<NetCacheNetworkException>()),
      );
      await cache.close();
    });

    test('a cancelled request stops the other client', () async {
      final network = FakeNetwork()
        ..on(url, (_) => Completer<FakeResponse>().future);
      final cancel = Completer<void>();
      final cache = NetCache(
        client: OtherClientAdapter(OtherHttpClient(network)),
        logLevel: LogLevel.none,
      );
      final pending = cache.get(uri, abortTrigger: cancel.future);
      await settle();
      cancel.complete();
      await expectLater(pending, throwsA(isA<NetCacheCancelledException>()));
      await cache.close();
    });
  });

  group('specification tests through another client', () {
    rfc9111.main();
    post.main();
    range.main();
  });
}

// ---------------------------------------------------------------------
// Another HTTP library, with its own request, response and error types.
// It reaches the fake network through package:http only to be testable.
// ---------------------------------------------------------------------

final class OtherRequest {
  OtherRequest(this.method, this.url, this.headers, this.body, {this.cancel});

  final String method;
  final Uri url;
  final Map<String, String> headers;
  final List<int> body;
  final Future<void>? cancel;
}

final class OtherResponse {
  OtherResponse(
    this.status,
    this.headers,
    this.body, {
    this.length,
    this.reason,
  });

  final int status;

  /// Each header with all its values, names as the server sent them.
  final Map<String, List<String>> headers;
  final Stream<List<int>> body;
  final int? length;
  final String? reason;
}

final class OtherNetworkError implements Exception {
  OtherNetworkError(this.message);

  final String message;
}

final class OtherCancelled implements Exception {}

final class OtherHttpClient {
  OtherHttpClient(this._transport);

  final http.Client _transport;

  /// The requests fetched by every client, for the test.
  static var fetched = 0;

  Future<OtherResponse> fetch(OtherRequest request) async {
    fetched++;
    final r =
        http.AbortableRequest(
            request.method,
            request.url,
            abortTrigger: request.cancel,
          )
          ..headers.addAll(request.headers)
          ..bodyBytes = request.body;
    try {
      final response = await _transport.send(r);
      return OtherResponse(
        response.statusCode,
        {
          for (final e in response.headers.entries)
            e.key.toUpperCase(): [e.value],
        },
        response.stream.handleError((Object error) {
          if (error is http.RequestAbortedException) throw OtherCancelled();
          throw OtherNetworkError('$error');
        }),
        length: response.contentLength,
        reason: response.reasonPhrase,
      );
    } on http.RequestAbortedException {
      throw OtherCancelled();
    } on http.ClientException catch (error) {
      throw OtherNetworkError(error.message);
    }
  }

  void close() => _transport.close();
}

// ---------------------------------------------------------------------
// The adapter of the README: the other client as a package:http client.
// ---------------------------------------------------------------------

class OtherClientAdapter extends http.BaseClient {
  OtherClientAdapter(this._client);

  final OtherHttpClient _client;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final OtherResponse response;
    try {
      response = await _client.fetch(
        OtherRequest(
          request.method,
          request.url,
          request.headers,
          await request.finalize().toBytes(),
          cancel: request is http.Abortable ? request.abortTrigger : null,
        ),
      );
    } on OtherCancelled {
      throw http.RequestAbortedException(request.url);
    } on OtherNetworkError catch (error) {
      throw http.ClientException(error.message, request.url);
    }
    return http.StreamedResponse(
      response.body.handleError((Object error) {
        if (error is OtherCancelled) {
          throw http.RequestAbortedException(request.url);
        }
        throw http.ClientException('$error', request.url);
      }),
      response.status,
      contentLength: response.length,
      reasonPhrase: response.reason,
      request: request,
      headers: {
        for (final e in response.headers.entries)
          e.key.toLowerCase(): e.value.join(', '),
      },
    );
  }

  @override
  void close() => _client.close();
}
