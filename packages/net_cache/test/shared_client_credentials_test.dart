// A shared cache whose HTTP client adds the credentials of a user, with
// `isAuthorized: (_) => true`: the requests that wait at a sign-out end.
import 'dart:async';

import 'package:http/http.dart' as http;
import 'package:net_cache/net_cache.dart';
import 'package:test/test.dart';

import 'helpers.dart';

final class _Client extends http.BaseClient {
  _Client(this.answer);

  final Future<http.StreamedResponse> Function(http.BaseRequest request) answer;
  int sent = 0;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    sent++;
    return answer(request);
  }
}

void main() {
  late String signedIn;

  // An answer that shows the credentials that the client added.
  http.StreamedResponse answer(
    http.BaseRequest request,
    int status, {
    Map<String, String> headers = const {},
  }) => http.StreamedResponse(
    Stream.value('for $signedIn'.codeUnits),
    status,
    headers: headers,
    request: http.Request(request.method, request.url)
      ..headers['authorization'] = signedIn,
  );

  setUp(() => signedIn = 'A');

  for (final how in ['clear', 'clearAuthorized']) {
    Future<void> signOut(NetCache cache) {
      signedIn = 'B';
      return how == 'clear' ? cache.clear() : cache.clearAuthorized();
    }

    test('$how ends a request that waits for a retry', () async {
      late final _Client client;
      client = _Client(
        (request) async => answer(request, client.sent == 1 ? 503 : 200),
      );
      final cache = NetCache(
        shared: true,
        isAuthorized: (_) => true,
        client: client,
        logLevel: LogLevel.none,
        retry: const RetryOptions(
          maxRetries: 1,
          // Much longer than it takes until the call below.
          baseDelay: Duration(seconds: 5),
        ),
      );
      addTearDown(cache.close);
      final ended = expectLater(
        cache.get(uri),
        throwsA(isA<NetCacheCancelledException>()),
      );
      while (client.sent == 0) {
        await settle();
      }
      await settle();
      await signOut(cache);
      await ended;
      expect(client.sent, 1);
      expect((await cache.get(uri)).body, 'for B');
    });

    test('$how ends the same requests that wait for a 304', () async {
      final gate = Completer<void>();
      const headers = {'etag': '"1"', 'cache-control': 'public, max-age=0'};
      final client = _Client((request) async {
        if (!request.headers.containsKey('if-none-match')) {
          return answer(request, 200, headers: headers);
        }
        await gate.future;
        return answer(request, 304, headers: headers);
      });
      final cache = NetCache(
        shared: true,
        isAuthorized: (_) => true,
        conditionalRequests: true,
        client: client,
        logLevel: LogLevel.none,
      );
      addTearDown(cache.close);
      await cache.get(uri);
      await cache.flush();
      final ended = [
        for (var i = 0; i < 2; i++)
          expectLater(
            cache.get(uri),
            throwsA(isA<NetCacheCancelledException>()),
          ),
      ];
      await settle();
      expect(client.sent, 2);
      await signOut(cache);
      gate.complete();
      await Future.wait(ended);
      expect(client.sent, 2);
    });
  }
}
