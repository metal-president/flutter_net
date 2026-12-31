@TestOn('browser')
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:net_svg/net_svg.dart';
import 'package:web/web.dart';

void main() {
  test('the worker starts on a page with Trusted Types', () async {
    // For the rest of this page, which is only for this file.
    document.head!.append(
      HTMLMetaElement()
        ..httpEquiv = 'Content-Security-Policy'
        ..content = "require-trusted-types-for 'script'; trusted-types net_svg",
    );
    final icon = utf8.encode('<svg xmlns="http://www.w3.org/2000/svg"/>');
    (await svgFormat.parse(icon)).dispose();
  });
}
