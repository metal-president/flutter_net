// An interrupted download starts from the beginning, with the stores that run
// on each platform, and no app can have it continued.
import 'package:net_cache/net_cache.dart';
import 'package:net_cache/src/resuming.dart';
import 'package:test/test.dart';

import 'interrupted_downloads.dart';

void main() {
  startsFromTheBeginning('MemoryStore', () => MemoryStore(maxBytes: 8 << 20));
  startsFromTheBeginning(
    'a store of the app that keeps parts',
    () => KeepingStore(MemoryStore(maxBytes: 8 << 20)),
  );

  test('the switch is off', () {
    expect(debugContinuesDownloads, isFalse);
    expect(continuesDownloads, isFalse);
  });
}
