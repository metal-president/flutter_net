// Every request to a server goes through one place, which asks right before it
// whether the request may still be sent (after a sign-out, for example).
@TestOn('vm')
library;

import 'dart:io';

import 'package:test/test.dart';

void main() {
  test('one line of the package hands a request to the HTTP client', () {
    final sends = <String, List<String>>{};
    final others = <String>[];
    // Other ways to reach a server. (A call of the `http` package has its
    // prefix. The proxy is itself a server, and asks the cache.)
    final ways = RegExp(
      r'\bhttp\.(get|head|post|put|patch|delete|read|readBytes|runWithClient)\('
      r'|\bHttpClient\(|\.(getUrl|openUrl|postUrl|headUrl)\('
      r'|\bfetch\(|\bXMLHttpRequest\b|\bWebSocket\b|\bSocket\.connect\('
      r'|\bclient\.(?!send\(|close\()\w+\(',
    );
    for (final file in Directory('lib').listSync(recursive: true)) {
      if (file is! File || !file.path.endsWith('.dart')) continue;
      final name = file.uri.pathSegments.last;
      for (final line in file.readAsLinesSync()) {
        if (line.trimLeft().startsWith('//')) continue;
        for (final call in RegExp(r'([\w!?.]+)\.send\b').allMatches(line)) {
          (sends[name] ??= []).add(call.group(1)!);
        }
        if (ways.hasMatch(line)) others.add('$name: ${line.trim()}');
      }
    }
    expect(sends, {
      'network.dart': ['client'],
      // To the cache.
      'caching_client.dart': ['cache'],
      'proxy.dart': ['cache'],
      // To another isolate.
      'disk_store.dart': ['port.sendPort'],
    });
    // (The proxy tries its own port.)
    expect(others, ['proxy.dart: final socket = await Socket.connect(']);
  });
}
