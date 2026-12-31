import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:net_image/net_image.dart';
import 'package:net_svg/net_svg.dart';

import 'size_limited_client.dart';

const _url = 'https://example.com/picture.svg';
const _chunk = 1024;
const _maxBytes = 8 * _chunk;

void main() {
  /// Shows an image with [body], and returns the error, or null when it shows.
  Future<NetImageLoadException?> show(
    WidgetTester tester,
    NetCache cache,
  ) async {
    final ended = Completer<NetImageLoadException?>();
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: NetImage(
            _url,
            key: UniqueKey(),
            cache: cache,
            onLoad: (info) => ended.complete(null),
            onError: ended.complete,
            errorBuilder: (_, _, _) => const Text('failed'),
          ),
        ),
      ),
    );
    while (!ended.isCompleted) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      // Also the timers of the client run.
      await tester.pump(const Duration(milliseconds: 5));
    }
    final error = await ended.future;
    await tester.pump();
    expect(find.text('failed'), error == null ? findsNothing : findsOneWidget);
    return error;
  }

  /// An empty cache, with a client for all images that asks [handler].
  NetCache cacheWith(MockClientStreamHandler handler) {
    NetImage.configure(
      client: SizeLimitedClient(
        MockClient.streaming(handler),
        maxBytes: _maxBytes,
      ),
      formats: [svgFormat],
    );
    final cache = NetCache();
    addTearDown(cache.close);
    return cache;
  }

  for (final (name, stated, most) in [
    ('a file that does not end', null, _maxBytes ~/ _chunk + 1),
    ('a file that states more', _maxBytes + 1, 1),
  ]) {
    testWidgets('$name is not received to its end', (tester) async {
      var requests = 0;
      var sent = 0;
      final stopped = Completer<void>();
      final cache = cacheWith((request, _) async {
        requests++;
        Stream<List<int>> body() async* {
          try {
            while (true) {
              sent++;
              yield Uint8List(_chunk)..fillRange(0, _chunk, 0x20);
              // Lets the one who reads it stop.
              await Future<void>.delayed(Duration.zero);
            }
          } finally {
            stopped.complete();
          }
        }

        return http.StreamedResponse(
          body(),
          200,
          contentLength: stated,
          request: request,
          headers: {
            'content-type': 'image/svg+xml',
            'cache-control': 'max-age=60',
            'etag': '"a"',
          },
        );
      });
      final error = await show(tester, cache);
      // On the web, the browser does not load it either: that would show it.
      expect(
        error,
        isA<NetImageHttpStatusException>().having(
          (error) => error.statusCode,
          'statusCode',
          413,
        ),
      );
      expect(stopped.isCompleted, isTrue);
      expect(sent, lessThanOrEqualTo(most + 1));
      expect(requests, 1);
      expect(await tester.runAsync(() => cache.peek(Uri.parse(_url))), isNull);
    });
  }

  testWidgets('a smaller file shows, and is stored', (tester) async {
    var requests = 0;
    final cache = cacheWith((request, _) async {
      requests++;
      final svg = utf8.encode(
        '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 9 9">'
                '<path d="M0 0h9v9z"/></svg>'
            .padRight(_maxBytes),
      );
      return http.StreamedResponse(
        Stream.value(svg),
        200,
        contentLength: svg.length,
        request: request,
        headers: {
          'content-type': 'image/svg+xml',
          'cache-control': 'max-age=60',
        },
      );
    });
    for (var i = 0; i < 2; i++) {
      expect(await show(tester, cache), isNull);
    }
    expect(requests, 1);
  });
}
