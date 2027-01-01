// Credentials in another header, with an IndexedDbStore: see
// readme_another_header.dart.
@TestOn('browser')
library;

import 'package:net_cache/net_cache.dart';
import 'package:net_cache/web.dart';
import 'package:test/test.dart';

import 'readme_another_header.dart';

var _databases = 0;

void main() {
  late String name;

  setUp(() {
    name = 'header_${DateTime.now().microsecondsSinceEpoch}_${_databases++}';
  });

  IndexedDbStore open(String directory) =>
      IndexedDbStore(name: '${name}_$directory');

  testAnotherHeader('IndexedDbStore', open, (directory) async {
    final cache = NetCache(store: open(directory));
    await cache.clear();
    await cache.close();
  });
}
