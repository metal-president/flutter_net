// Removals at the same time count each entry once, and tell each removal
// once: what one of them removes while another one is at work.
import 'dart:async';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:net_cache/net_cache.dart';
import 'package:test/test.dart';

import 'held_store.dart';

void main() {
  final urls = [
    for (final name in ['a', 'b', 'c']) Uri.parse('https://example.com/$name'),
  ];
  const auth = {'authorization': 'Bearer A'};
  late HeldStore store;
  late NetCache cache;
  late List<CacheChange> changes;

  setUp(() async {
    store = HeldStore();
    changes = [];
    cache = NetCache(
      store: store,
      memoryMaxBytes: 0,
      logLevel: LogLevel.none,
      client: MockClient(
        (request) async => http.Response(
          'body',
          200,
          headers: {'cache-control': 'max-age=600'},
        ),
      ),
    );
    addTearDown(() async {
      store.releaseAll();
      await cache.close();
    });
    for (final url in urls) {
      await cache.get(url, headers: auth);
    }
    await cache.flush();
    final listening = cache.updates.listen(changes.add);
    addTearDown(listening.cancel);
  });

  Future<String> idOf(Uri url) async =>
      (await cache.entries()).singleWhere((e) => e.url == url).id;

  /// Waits until the store was asked to remove [id].
  Future<void> askedToRemove(String id) async {
    for (var i = 0; !store.removeCalls.contains(id); i++) {
      if (i > 500) fail('$id was not removed');
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
  }

  Iterable<CacheChange> invalidated() =>
      changes.where((change) => change.type == CacheChangeType.invalidated);

  test('clearAuthorized does not count a response that a remove removed '
      'while it removed another one', () async {
    final [first, _, last] = [for (final url in urls) await idOf(url)];
    store.removeGates[first] = Completer<void>();
    final clearing = cache.clearAuthorized();
    await askedToRemove(first);
    // The remove ends while clearAuthorized waits for its first removal.
    expect(await cache.remove(urls.last), 1);
    expect(store.removeCalls, [first, last]);
    store.removeGates[first]!.complete();
    expect(await clearing, 2);
    expect(await cache.count(), 0);
  });

  test('two calls of remove at once for a URL tell one change', () async {
    final both = await Future.wait([
      cache.remove(urls.first),
      cache.remove(urls.first),
    ]);
    expect(both[0] + both[1], 1);
    await pumpEventQueue();
    expect(invalidated(), hasLength(1));
  });

  test('two calls of removeWhere at once tell one change for each '
      'response', () async {
    final both = await Future.wait([
      cache.removeWhere((_) => true),
      cache.removeWhere((_) => true),
    ]);
    expect(both[0] + both[1], 3);
    await pumpEventQueue();
    expect(invalidated(), hasLength(3));
  });
}
