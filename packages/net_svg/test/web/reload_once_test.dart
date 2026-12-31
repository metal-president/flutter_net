@TestOn('browser')
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:web/web.dart' as web;

import 'reload_once.dart';

void main() {
  test('a page that was loaded again is not loaded again', () {
    final storage = web.window.sessionStorage;
    const key = 'reloaded 1.0.0';
    addTearDown(() => storage.removeItem(key));
    storage.setItem(key, 'true');
    expect(reloadOnce(), isFalse);
  });
}
