// A removal that is called and not waited for, right before `close` in
// the same turn.
import 'dart:async';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:net_cache/net_cache.dart';
import 'package:test/test.dart';

import 'held_store.dart';

void main() {
  final url = Uri.parse('https://example.com/me');
  late HeldStore store;
  late NetCache cache;

  setUp(() {
    store = HeldStore();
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
    addTearDown(cache.close);
  });

  group('with no body that waits to be stored', () {
    setUp(() async {
      await cache.get(url);
      await cache.flush();
      store.events.clear();
    });

    for (final target in <Object>[url, '$url']) {
      test('remove of a ${target is Uri ? 'Uri' : 'String'} removes before '
          'the close that follows it in the same turn', () async {
        final removing = cache.remove(target);
        final closing = cache.close();
        expect(await removing, 1);
        await closing;
        expect(store.events, hasLength(2));
        expect(store.events.first, startsWith('remove '));
        expect(store.events.last, 'close');
      });
    }

    test('removeWhere fails as closed and removes nothing when a close '
        'follows it in the same turn', () async {
      final removing = cache.removeWhere((entry) => true);
      final closing = cache.close();
      await expectLater(removing, throwsStateError);
      await closing;
      expect(store.events, ['close']);
    });
  });

  test('remove fails as closed when the cache closes while it waits for a '
      'body that is being stored', () async {
    store.committing[0] = Completer<void>();
    await cache.get(url);
    final removing = cache.remove(url);
    final closing = cache.close();
    store.releaseAll();
    await expectLater(removing, throwsStateError);
    await closing;
    expect(store.events, ['close']);
  });
}
