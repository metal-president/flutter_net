// `NetImage.evict` that is not waited for, right before the default cache
// is replaced (which closes the cache before).
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:net_cache/net_cache.dart';
import 'package:net_image/net_image.dart';
import 'package:net_image/src/global.dart';

NetCache _cache({bool serves = true}) => NetCache(
  store: MemoryStore(maxBytes: 1 << 20),
  logLevel: LogLevel.none,
  client: MockClient(
    (request) async => serves
        ? http.Response('image', 200, headers: {'cache-control': 'max-age=600'})
        : http.Response('', 500),
  ),
);

void main() {
  tearDown(() async {
    await NetImageGlobals.reset();
    NetImage.resetConfiguration();
  });

  test('evict does not fail as closed when a new default cache is set in '
      'the same turn, and the cache before tells of the removal', () async {
    const url = 'https://example.com/me.png';
    final first = _cache();
    NetImage.defaultCache = first;
    NetImage.memoryCache = _cache(serves: false);
    await first.get(Uri.parse(url));
    await first.flush();
    final changes = <CacheChange>[];
    final listening = first.updates.listen(changes.add);
    addTearDown(listening.cancel);

    final evicting = NetImage.evict(url);
    NetImage.defaultCache = _cache(serves: false);
    await evicting;
    await pumpEventQueue();
    expect(
      changes.where((change) => change.type == CacheChangeType.invalidated),
      hasLength(1),
    );
  });
}
