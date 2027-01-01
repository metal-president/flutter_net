@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:net_cache/net_cache.dart';
import 'package:net_cache/proxy.dart';
import 'package:net_cache/testing.dart';
import 'package:test/test.dart';

void main() {
  for (final headers in [
    const <String, String>{},
    const {'authorization': 'a'},
  ]) {
    test('a sign-out while the proxy takes the connection over ends the URL, '
        'made ${headers.isEmpty ? 'without' : 'with'} headers', () async {
      final asked = <Uri>[];
      final cache = NetCache(
        client: FakeNetwork(
          fallback: (request) {
            asked.add(request.url);
            return FakeResponse.ok('a body');
          },
        ),
      );
      addTearDown(cache.close);
      // Called when the proxy has the connection, before it goes on.
      void Function()? taken;
      final proxy = await runZoned(
        () => NetCacheProxy.start(cache: cache),
        zoneSpecification: ZoneSpecification(
          runUnary: <R, T>(self, parent, zone, action, argument) {
            if (argument is Socket &&
                '${argument.runtimeType}'.contains('Detached')) {
              taken?.call();
              taken = null;
            }
            return parent.runUnary(zone, action, argument);
          },
        ),
      );
      addTearDown(proxy.close);

      Future<String> get(Uri url) async {
        final socket = await Socket.connect(url.host, url.port);
        addTearDown(socket.destroy);
        socket.write(
          'GET ${url.path} HTTP/1.1\r\n'
          'host: ${url.host}:${url.port}\r\nconnection: close\r\n\r\n',
        );
        return (await utf8.decoder.bind(socket).join()).split('\r\n').first;
      }

      final url = Uri.parse('https://example.com/a');
      expect(await get(proxy.urlFor(url, headers: headers)), contains('200'));
      expect(asked, [url]);
      Future<void>? signedOut;
      taken = () => signedOut = cache.clearAuthorized();
      expect(await get(proxy.urlFor(url, headers: headers)), contains('403'));
      expect(signedOut, isNotNull);
      await signedOut;
      expect(asked, [url]);
      expect(await get(proxy.urlFor(url, headers: headers)), contains('200'));
    });
  }
}
