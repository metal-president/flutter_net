@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:net_svg/net_svg.dart';
import 'package:net_svg/src/svg_queue.dart';
import 'package:net_svg/src/svg_refusals.dart';

/// Files with references to [url] in many places.
List<String> filesWith(String url) {
  String svg(String content) =>
      '<svg xmlns="http://www.w3.org/2000/svg" '
      'xmlns:xlink="http://www.w3.org/1999/xlink" viewBox="0 0 9 9">'
      '$content</svg>';
  const path = 'd="M0 0h9v9z"';
  final inner = base64.encode(utf8.encode(svg('<image href="$url"/>')));
  return [
    for (final content in [
      '<image href="$url" width="9" height="9"/>',
      '<image xlink:href="$url" width="9" height="9"/>',
      '<image href="${url.substring('http:'.length)}" width="9" height="9"/>',
      '<image href="data:image/svg+xml;base64,$inner" width="9" height="9"/>',
      '<use href="$url#a"/>',
      '<use xlink:href="$url#a"/>',
      '<filter id="f"><feImage href="$url"/></filter>'
          '<path filter="url(#f)" $path/>',
      '<path fill="url($url#a)" $path/>',
      '<path clip-path="url($url#a)" $path/>',
      '<path mask="url($url#a)" $path/>',
      '<path filter="url($url#a)" $path/>',
      '<linearGradient id="g" href="$url#a"/><path fill="url(#g)" $path/>',
      '<pattern id="p" href="$url#a" width="1" height="1"/>'
          '<path fill="url(#p)" $path/>',
      '<style>@import url($url); path { fill: url($url) } '
          '@font-face { font-family: a; src: url($url) }</style>'
          '<text font-family="a">a</text>',
      '<script href="$url"/>',
      '<foreignObject><img src="$url"/><iframe src="$url"/></foreignObject>',
      '<a href="$url"><path $path/></a>',
      '<textPath href="$url#a">a</textPath>',
    ])
      svg(content),
    for (final head in [
      '<?xml-stylesheet href="$url"?>',
      '<!DOCTYPE svg SYSTEM "$url">',
      '<!DOCTYPE svg [<!ENTITY a SYSTEM "$url"><!ENTITY % b SYSTEM "$url">%b;]>',
    ])
      head + svg('<path $path/>'),
  ];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    debugCompileAway = false;
    svgRefusals = SvgRefusals();
  });

  test('an SVG makes no requests of its own', () async {
    // Real connections here: the other tests refuse them.
    final overrides = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = overrides);
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(server.close);
    var connections = 0;
    server.listen((socket) {
      connections++;
      socket.listen((_) {
        socket.write('HTTP/1.1 204 No Content\r\nConnection: close\r\n\r\n');
        socket.close();
      });
    });
    final url = 'http://127.0.0.1:${server.port}/a';

    var shown = 0;
    final files = filesWith(url);
    for (final isAway in [false, true]) {
      debugCompileAway = isAway;
      for (final file in files) {
        try {
          (await svgFormat.parse(utf8.encode(file))).dispose();
          shown++;
        } on SvgFormatException {
          // Some of them are refused.
        }
      }
    }
    expect(shown, greaterThan(files.length));

    // A request is seen here. It comes after those of the parsing, if there
    // were any.
    final client = HttpClient();
    addTearDown(() => client.close(force: true));
    final response = await (await client.getUrl(Uri.parse(url))).close();
    expect(response.statusCode, 204);
    expect(connections, 1);
  });
}
