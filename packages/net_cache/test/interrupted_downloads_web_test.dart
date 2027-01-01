// An interrupted download starts from the beginning, with an IndexedDbStore.
@TestOn('browser')
library;

import 'package:net_cache/web.dart';
import 'package:test/test.dart';

import 'interrupted_downloads.dart';

void main() {
  var stores = 0;
  final run = DateTime.now().microsecondsSinceEpoch;
  startsFromTheBeginning(
    'IndexedDbStore',
    () => IndexedDbStore(
      name: 'net_cache_interrupted_${run}_${stores++}',
      maxBytes: 8 << 20,
      flushDelay: Duration.zero,
    ),
  );
}
