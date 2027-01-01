// Images on a page whose caches keep nothing of a user, whose cookies belong to
// the browser. (Without a mode, images use NetImage.memoryCache there.)
@TestOn('browser')
library;

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:net_cache/net_cache.dart';
import 'package:net_cache/web.dart';
import 'package:net_image/net_image.dart';
import 'package:net_image/src/global.dart';
import 'package:net_image/testing.dart';

const _url = 'https://example.com/me.png';

/// The width of the image of each user.
const _sizes = {'A': 4, 'B': 6, null: 8};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  /// The user of the cookies of the browser: another tab can change it.
  String? cookie;
  late List<String?> sent;
  late Completer<void>? answer;

  // Each cache has its own client, and NetImage.configure none (see
  // no_network_web.dart).
  setUp(() {
    NetImage.resetConfiguration();
    cookie = 'A';
    sent = [];
    answer = null;
  });

  /// The page is gone.
  Future<void> unload() async {
    await NetImage.defaultCache.close();
    await NetImage.memoryCache.close();
    await NetImageGlobals.reset();
    imageCache
      ..clear()
      ..clearLiveImages();
  }

  tearDown(unload);

  final network = FakeNetwork(
    fallback: (_) async {
      final user = cookie;
      sent.add(user);
      if (user == 'A') await answer?.future;
      return FakeResponse(
        200,
        body: FakeNetImage.solidPng(_sizes[user]!, _sizes[user]!),
        // Also when the server does not send `no-store`.
        headers: {'cache-control': 'max-age=600', 'content-type': 'image/png'},
      );
    },
  );

  NetCache open(CacheStore store) => NetCache(
    client: network,
    store: store,
    isAuthorized: (_) => true,
    storeAuthorizedResponses: AuthorizedStorage.none,
  );

  /// The page loads.
  void load() {
    NetImage.defaultCache = open(MemoryStore());
    NetImage.memoryCache = open(MemoryStore());
  }

  Future<int> stored() async =>
      await NetImage.defaultCache.count() + await NetImage.memoryCache.count();

  Future<int?> shown(WidgetTester tester, [NetImageMode? mode]) async {
    await tester.pumpWidget(
      NetImage(_url, mode: mode, resize: NetImageResize.none),
    );
    int? width() => tester
        .widgetList<RawImage>(find.byType(RawImage))
        .firstOrNull
        ?.image
        ?.width;
    for (var i = 0; width() == null && i < 1000; i++) {
      await tester.pump(const Duration(milliseconds: 10));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 1)),
      );
    }
    final found = width();
    await tester.pumpWidget(const SizedBox());
    return found;
  }

  for (final mode in [null, NetImageMode.memory, NetImageMode.disk]) {
    testWidgets('users who follow each other, each with a page '
        '(${mode?.name ?? 'without a mode'})', (tester) async {
      for (final user in ['A', 'B', null, 'A']) {
        cookie = user;
        load();
        expect(await shown(tester, mode), _sizes[user]);
        await tester.runAsync(() async {
          expect(await stored(), 0);
          await unload();
        });
      }
      expect(sent, ['A', 'B', null, 'A']);
    });
  }

  test('images that an earlier version of the app kept in the browser '
      '(webPersistentCache)', () async {
    /// The image that a NetImage without a mode gets.
    Future<List<int>> loaded() async {
      final cache = NetImageGlobals.cacheFor(null, null);
      return (await cache.get(Uri.parse(_url))).bodyBytes;
    }

    Future<void> clearsOld() async {
      final old = NetCache(store: IndexedDbStore(name: 'net_image'));
      await old.clear();
      expect(await old.count(), 0);
      await old.close();
    }

    addTearDown(clearsOld);
    NetImage.configure(client: network, webPersistentCache: true);
    expect(await NetImage.prefetch(_url), isTrue);
    expect(await loaded(), FakeNetImage.solidPng(4, 4));
    expect(await NetImage.defaultCache.count(), 1);
    await unload();
    NetImage.resetConfiguration();
    cookie = 'B';

    // The setting alone does not remove what is there.
    NetImage.memoryCache = open(IndexedDbStore(name: 'net_image'));
    expect(await loaded(), FakeNetImage.solidPng(4, 4));
    await unload();

    load();
    await clearsOld();
    expect(await loaded(), FakeNetImage.solidPng(6, 6));
    expect(sent, ['A', 'B']);
  });

  for (final how in ['prefetch', 'get']) {
    test('an image on the way ($how) when the page loads again', () async {
      answer = Completer();
      load();
      final Future<Object?> asked = how == 'prefetch'
          ? NetImage.prefetch(_url)
          : NetImage.memoryCache.get(Uri.parse(_url));
      final ended = asked.then((got) => got == false, onError: (_) => true);
      while (sent.isEmpty) {
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }
      await unload();
      cookie = 'B';
      load();
      answer!.complete();
      expect(await ended, isTrue);
      final got = await NetImage.memoryCache.get(Uri.parse(_url));
      expect(got.bodyBytes, FakeNetImage.solidPng(6, 6));
      expect(await stored(), 0);
      expect(sent, ['A', 'B']);
    });
  }
}
