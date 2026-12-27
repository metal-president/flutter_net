// A removal that is called and not waited for, right before `close` in
// the same turn: the close waits for it (within its 5 seconds) before it
// closes the store.
import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:net_cache/net_cache.dart';
import 'package:test/test.dart';

import 'held_store.dart';

void main() {
  final url = Uri.parse('https://example.com/me');
  final api = Uri.parse('https://example.com/api/session');
  late HeldStore store;
  late NetCache cache;
  late List<NetLogRecord> logs;

  NetCache open() {
    final opened = NetCache(
      store: store,
      memoryMaxBytes: 0,
      logLevel: LogLevel.debug,
      onLog: logs.add,
      client: MockClient((request) async {
        if (request.url == api) {
          // What a sign-out reads first: the session has ended.
          return http.Response(
            'signed out',
            401,
            headers: {'cache-control': 'max-age=600'},
          );
        }
        return http.Response(
          'of ${request.headers['accept-language'] ?? 'anyone'}',
          200,
          headers: {
            'cache-control': 'max-age=600',
            if (request.url.path.endsWith('/varies')) 'vary': 'accept-language',
          },
        );
      }),
    );
    addTearDown(opened.close);
    return opened;
  }

  setUp(() {
    store = HeldStore();
    logs = [];
    cache = open();
  });

  Iterable<NetLogRecord> warned(String text) => logs.where(
    (record) =>
        record.level == LogLevel.warning && record.message.contains(text),
  );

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

    test('removeWhere removes before the close that follows it in the same '
        'turn', () async {
      final removing = cache.removeWhere((entry) => true);
      final closing = cache.close();
      expect(await removing, 1);
      await closing;
      expect(store.events, hasLength(2));
      expect(store.events.first, startsWith('remove '));
      expect(store.events.last, 'close');
    });

    test(
      'a remove called once the close has started fails as closed',
      () async {
        final closing = cache.close();
        await expectLater(cache.remove(url), throwsStateError);
        await expectLater(cache.removeWhere((entry) => true), throwsStateError);
        await closing;
        expect(store.events, ['close']);
      },
    );
  });

  test('remove removes, once the body that is being stored is stored, '
      'before the close that follows it in the same turn', () async {
    store.committing[0] = Completer<void>();
    await cache.get(url);
    final removing = cache.remove(url);
    final closing = cache.close();
    store.releaseAll();
    expect(await removing, 1);
    await closing;
    expect(store.events, hasLength(2));
    expect(store.events.first, startsWith('remove '));
    expect(store.events.last, 'close');
  });

  test('a sign-out that reads a response and right after, without waiting, '
      'removes another URL and closes: the removal comes before the '
      'close', () async {
    await cache.get(url);
    await cache.flush();
    final id = (await cache.entries()).single.id;
    store.events.clear();
    // The body of the response that it reads is still being stored.
    store.committing[1] = Completer<void>();
    final read = await cache.get(api);
    expect(read.statusCode, 401);
    final removing = cache.remove(url);
    final closing = cache.close();
    store.releaseAll();
    expect(await removing, 1);
    await closing;
    expect(store.events, hasLength(2));
    expect(store.events.first, 'remove $id');
    expect(store.events.last, 'close');
  });

  test('remove of a URL with several responses removes them all before the '
      'close that follows it in the same turn', () async {
    final varies = url.replace(path: '/me/varies');
    for (final language in ['en', 'fr', 'ja']) {
      await cache.get(varies, headers: {'accept-language': language});
    }
    await cache.get(varies, cacheKey: 'avatar');
    await cache.flush();
    expect(await cache.count(), 4);
    store.events.clear();
    final removing = cache.remove(varies);
    final closing = cache.close();
    expect(await removing, 4);
    await closing;
    expect(store.events.where((e) => e.startsWith('remove ')), hasLength(4));
    expect(store.events.last, 'close');
  });

  test('a removeWhere of many entries removes them all before the close '
      'that follows it in the same turn', () async {
    for (var i = 0; i < 300; i++) {
      await cache.get(url.replace(path: '/item/$i'));
    }
    await cache.flush();
    store.events.clear();
    final removing = cache.removeWhere((entry) => true);
    final closing = cache.close();
    expect(await removing, 300);
    await closing;
    expect(store.events.where((e) => e.startsWith('remove ')), hasLength(300));
    expect(store.events.last, 'close');
  });

  test('with a store that never ends a removal, the close returns after its '
      '5 seconds, with a warning, and the removal returns what it '
      'removed', () {
    fakeAsync((async) {
      store = HeldStore();
      logs = [];
      final cache = open();
      int? count;
      var returned = false;
      var closed = false;
      () async {
        await cache.get(url);
        await cache.flush();
        store.events.clear();
        store.removing = Completer<void>();
        unawaited(
          cache.remove(url).then((n) {
            count = n;
            returned = true;
          }),
        );
        unawaited(cache.close().then((_) => closed = true));
      }();
      async.elapse(const Duration(seconds: 4));
      expect(closed, isFalse);
      async.elapse(const Duration(milliseconds: 1100));
      expect(closed, isTrue);
      expect(store.events, ['close']);
      expect(warned('close did not wait longer than 5 s'), hasLength(1));
      expect(warned('for the removals'), hasLength(1));
      // The removal, which the store ends later, returns (it does not
      // fail as closed).
      store.removing!.complete();
      async.flushMicrotasks();
      expect(returned, isTrue);
      // The store, closed by then, did not remove the entry: not counted.
      expect(count, 0);
      expect(store.events, ['close']);
    });
  });
}
