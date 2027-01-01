// request_before_sign_out_test.dart, with an IndexedDbStore.
@TestOn('browser')
library;

import 'package:net_cache/web.dart';
import 'package:test/test.dart';

import 'request_before_sign_out.dart';

var _counter = 0;

void main() {
  testRequestsBeforeSignOut(
    () => IndexedDbStore(
      name:
          'net_cache_before_${DateTime.now().microsecondsSinceEpoch}_'
          '${_counter++}',
      maxBytes: 1 << 20,
      flushDelay: Duration.zero,
    ),
  );
  late String name;
  setUp(() {
    name =
        'net_cache_next_${DateTime.now().microsecondsSinceEpoch}_'
        '${_counter++}';
  });
  testRequestsOfNextRun(() => IndexedDbStore(name: name, maxBytes: 1 << 20));
}
