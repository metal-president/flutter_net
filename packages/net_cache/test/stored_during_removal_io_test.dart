// The case of stored_during_removal_test.dart with a DiskStore: a removal of
// many responses waits for the deletes of files that are slow, and the app
// loads some of the responses again meanwhile.
@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';

import 'package:net_cache/io.dart';
import 'package:net_cache/testing.dart';
import 'package:test/test.dart';

import 'helpers.dart';

const _a = {'authorization': 'Bearer A'};

void main() {
  test('a sign-out while a removal waits for deletes removes what was '
      'stored meanwhile', () async {
    final root = await Directory.systemTemp.createTemp('net_cache_meanwhile');
    final deletes = Completer<void>();
    addTearDown(() => root.delete(recursive: true));
    final h = Harness(
      store: DiskStore(root, maxBytes: 10 << 20, flushDelay: Duration.zero),
    );
    addTearDown(h.close);
    addTearDown(() {
      DiskStore.debugBeforeFileOperation = null;
      if (!deletes.isCompleted) deletes.complete();
    });
    // More than the files whose deletes a removal does not wait for.
    final urls = [for (var i = 0; i < 200; i++) 'https://example.com/me/$i'];
    for (final u in urls) {
      h.serve(
        (request) => FakeResponse(
          200,
          body: 'of ${request.headers['authorization']}',
          headers: {
            'date': httpDate(h.clock.now()),
            'cache-control': 'max-age=600',
          },
        ),
        u,
      );
    }
    await Future.wait([for (final u in urls) h.get(path: u, headers: _a)]);
    await h.cache.flush();
    expect(await h.cache.count(), urls.length);

    DiskStore.debugBeforeFileOperation = (operation, _) async {
      if (operation == 'delete') await deletes.future;
    };
    final removal = h.cache.removeWhere((entry) => entry.authorized);
    // Until the removal goes on no more: it waits for the deletes, its
    // last entry already gone from the store.
    Future<int> settledCount() async {
      var count = await h.cache.count();
      for (var same = 0; same < 10; same++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
        final now = await h.cache.count();
        if (now != count) same = 0;
        count = now;
      }
      return count;
    }

    expect(await settledCount(), inExclusiveRange(0, urls.length));
    await Future.wait([for (final u in urls) h.get(path: u, headers: _a)]);
    expect(await settledCount(), urls.length);
    // The deletes go on once the sign-out is at its removals too.
    final signOut = h.cache.clearAuthorized();
    for (var i = 0; i < 400 && await h.cache.count() == urls.length; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    deletes.complete();
    await removal;
    await signOut;

    expect(await h.cache.entries(), isEmpty);
    for (final u in urls) {
      final body = (await h.get(path: u, headers: {'authorization': 'B'})).body;
      expect(body, 'of B');
    }
  });
}
