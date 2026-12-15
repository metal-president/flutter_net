// Which caches a sign-out (`NetImage.clearAuthorized`, `NetImage.clearAll`)
// clears, and when: every cache that it knows is asked in the turn of the
// call, and a cache of the app's own that an image is first loaded
// through while the call runs is cleared as well, before that image
// reads it.
import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:net_cache/net_cache.dart';
import 'package:net_image/net_image.dart';
import 'package:net_image/src/global.dart';
import 'package:net_image/src/registry.dart';
import 'package:net_image/testing.dart';

const _url = 'https://example.com/a.png';
const _other = 'https://example.com/other.png';
const _a = 'Bearer a';

Future<void> _load(WidgetTester tester) async {
  for (var i = 0; i < 5; i++) {
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
  }
  await tester.pump();
}

Future<T> _completed<T>(WidgetTester tester, Future<T> future) async {
  var done = false;
  future.whenComplete(() => done = true).ignore();
  for (var i = 0; !done && i < 200; i++) {
    await tester.pump(Duration.zero);
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  }
  if (!done) fail('What the test waits for did not complete.');
  return future;
}

Widget _app(Widget child) => Directionality(
  textDirection: TextDirection.ltr,
  child: MediaQuery(
    data: const MediaQueryData(size: Size(400, 800)),
    child: Center(child: child),
  ),
);

/// The widths of the images that the widgets show: 8 for an image of the
/// user who signs out, 16 for one without credentials.
List<int?> _widths(WidgetTester tester) => [
  for (final element in find.byType(RawImage).evaluate())
    (element.widget as RawImage).image?.width,
];

/// A store whose listing of the entries, and whose clear, wait for
/// [gate], and whose removal of an entry waits for [removeGate]: a
/// sign-out that asks its cache lasts until then.
final class _GatedStore extends CacheStore {
  final _inner = MemoryStore();
  Completer<void>? gate;
  Completer<void>? removeGate;

  @override
  int get maxBytes => _inner.maxBytes;
  @override
  int? get maxEntries => _inner.maxEntries;
  @override
  Duration? get maxUnusedAge => _inner.maxUnusedAge;
  @override
  Future<List<CacheEntry>> variants(String key) => _inner.variants(key);
  @override
  Future<CacheEntry?> get(String id) => _inner.get(id);
  @override
  Future<List<CacheEntry>> entries() async {
    await gate?.future;
    return _inner.entries();
  }

  @override
  Future<StoredResponse?> openRead(CacheEntry entry) => _inner.openRead(entry);
  @override
  Future<CacheWriter> openWrite(CacheEntry entry) => _inner.openWrite(entry);
  @override
  Future<void> update(CacheEntry entry) => _inner.update(entry);
  @override
  Future<void> touch(String id, DateTime time) => _inner.touch(id, time);
  @override
  Future<void> remove(String id) async {
    await removeGate?.future;
    return _inner.remove(id);
  }

  @override
  Future<void> clear() async {
    await gate?.future;
    return _inner.clear();
  }

  @override
  Future<int> totalBytes() => _inner.totalBytes();
  @override
  Future<void> flush() => _inner.flush();
  @override
  Future<void> close() => _inner.close();
}

void main() {
  const png = {'cache-control': 'max-age=3600', 'content-type': 'image/png'};
  final ofA = FakeNetImage.solidPng(8, 8);
  final ofB = FakeNetImage.solidPng(16, 16);
  late FakeNetImage images;
  late _GatedStore defaultStore;

  NetCache make(CacheStore store) => NetCache(
    store: store,
    client: images.network,
    clock: images.clock.now,
    logLevel: LogLevel.none,
  );

  setUp(() {
    // Its network and its clock only: the caches are real ones.
    images = FakeNetImage();
    NetImage.debugOverride = null;
    NetImageRegistry.takeAuthorized();
    NetImageRegistry.debugRequestedWithCredentials.clear();
    for (final url in [_url, _other]) {
      images.network.on(url, (request) {
        final user = request.headers['authorization'];
        return FakeResponse(200, body: user == _a ? ofA : ofB, headers: png);
      });
    }
    defaultStore = _GatedStore();
    NetImageGlobals.diskCache = make(defaultStore);
    NetImageGlobals.memoryCache = make(MemoryStore());
  });

  tearDown(() async {
    for (final gate in [defaultStore.gate, defaultStore.removeGate]) {
      if (gate != null && !gate.isCompleted) gate.complete();
    }
    NetImage.resetConfiguration();
    await NetImageGlobals.reset();
  });

  /// A cache of the app's own that holds the response of a request of the
  /// app with the credentials of the user who signs out, at [_url]. With
  /// [known], an image was loaded through it before: the sign-out knows it.
  Future<NetCache> ownCache(WidgetTester tester, {required bool known}) async {
    final own = make(MemoryStore());
    addTearDown(own.close);
    await tester.runAsync(
      () => own.getBytes(Uri.parse(_url), headers: {'authorization': _a}),
    );
    if (known) {
      await tester.pumpWidget(_app(NetImage(_other, cache: own)));
      await _load(tester);
      await tester.pumpWidget(_app(const SizedBox()));
      await tester.pump();
    }
    await _completed(tester, own.flush());
    return own;
  }

  Future<void> expectNoneAuthorized(WidgetTester tester, NetCache own) async {
    final entries = await _completed(tester, own.entries());
    expect(entries.where((entry) => entry.authorized), isEmpty);
  }

  final signOuts = <String, Future<int> Function()>{
    'clearAuthorized': NetImage.clearAuthorized,
    'clearAll': () => NetImage.clearAll().then((_) => 0),
  };

  for (final MapEntry(key: name, value: signOut) in signOuts.entries) {
    testWidgets('$name: a request through the default memory cache that '
        'starts in the turn of the call does not get the response of the '
        'user who signs out, while the default disk cache is still '
        'being cleared', (tester) async {
      final memory = NetImageGlobals.memoryCache;
      await tester.runAsync(
        () => memory.getBytes(Uri.parse(_url), headers: {'authorization': _a}),
      );
      await _completed(tester, memory.flush());
      defaultStore.gate = Completer<void>();
      final call = signOut();
      final response = memory.get(Uri.parse(_url));
      await _load(tester);
      defaultStore.gate!.complete();
      await _completed(tester, call);
      expect((await _completed(tester, response)).bodyBytes, ofB);
      await expectNoneAuthorized(tester, memory);
    });

    testWidgets('$name: a request through a cache of the app\'s own that '
        'starts in the turn of the call does not get the response of the '
        'user who signs out, while a default cache is still being cleared', (
      tester,
    ) async {
      final own = await ownCache(tester, known: true);
      defaultStore.gate = Completer<void>();
      final call = signOut();
      final response = own.get(Uri.parse(_url));
      await _load(tester);
      defaultStore.gate!.complete();
      await _completed(tester, call);
      expect((await _completed(tester, response)).bodyBytes, ofB);
      await expectNoneAuthorized(tester, own);
    });

    testWidgets('$name: a cache of the app\'s own that an image is first '
        'loaded through once the call has returned keeps its responses of '
        'authorized requests', (tester) async {
      await _completed(tester, signOut());
      // Of the next user, stored by the app.
      final own = await ownCache(tester, known: false);
      await tester.pumpWidget(_app(NetImage(_other, cache: own)));
      await _load(tester);
      final entries = await _completed(tester, own.entries());
      expect(entries.where((entry) => entry.authorized), hasLength(1));
    });

    testWidgets('$name: a cache of the app\'s own that an image is first '
        'loaded through while the call runs loses its responses of '
        'authorized requests before that image reads it', (tester) async {
      final own = await ownCache(tester, known: false);
      defaultStore.gate = Completer<void>();
      final call = signOut();
      await _load(tester);
      // Made while the call waits for the default cache.
      await tester.pumpWidget(_app(NetImage(_url, cache: own)));
      final shown = <int?>[];
      for (var i = 0; i < 4; i++) {
        await _load(tester);
        shown.addAll(_widths(tester));
      }
      defaultStore.gate!.complete();
      await _completed(tester, call);
      await _load(tester);
      shown.addAll(_widths(tester));
      expect(shown, isNot(contains(8)));
      expect(_widths(tester), [16]);
      await expectNoneAuthorized(tester, own);
    });
  }

  for (final (step, holds) in [
    ('removals of the responses of authorized requests', false),
    ('removal of what put stored', true),
  ]) {
    testWidgets('clearAuthorized: a cache of the app\'s own that an image '
        'is first loaded through while the call waits for the $step loses '
        'what put stored there under a key of the sign-out, and it is '
        'counted', (tester) async {
      // A key of the sign-out: an image of the memory cache, loaded with
      // credentials. What put stored under it in the default disk cache,
      // and in a cache of the app's own that is not known yet.
      await tester.pumpWidget(
        _app(
          const NetImage(
            _url,
            mode: NetImageMode.memory,
            headers: {'authorization': _a},
          ),
        ),
      );
      await _load(tester);
      expect(_widths(tester), [8]);
      await tester.pumpWidget(_app(const SizedBox()));
      await tester.pump();
      await _completed(
        tester,
        NetImage.put(_url, ofA, freshFor: const Duration(hours: 1)),
      );
      await _completed(tester, NetImageGlobals.diskCache.flush());
      final own = make(MemoryStore());
      addTearDown(own.close);
      await _completed(
        tester,
        own.put(_url, ofA, freshFor: const Duration(hours: 1)),
      );
      await _completed(tester, own.flush());
      final gate = Completer<void>();
      if (holds) {
        defaultStore.removeGate = gate;
      } else {
        defaultStore.gate = gate;
      }
      final call = NetImage.clearAuthorized();
      await _load(tester);
      final prefetched = NetImage.prefetch(_other, cache: own);
      await _load(tester);
      gate.complete();
      // The response of the memory cache, and what put stored in the two
      // others.
      expect(await _completed(tester, call), 3);
      await _completed(tester, prefetched);
      final entries = await _completed(tester, own.entries());
      expect(entries.map((entry) => entry.key), [NetCache.keyOf(_other)]);
    });
  }

  for (final MapEntry(key: name, value: signOut)
      in <String, Future<void> Function(NetCache cache)>{
        'clearAuthorized': (cache) => NetImage.clearAuthorized(cache: cache),
        'clearAll': (cache) => NetImage.clearAll(cache: cache),
      }.entries) {
    testWidgets('$name with a cache: a cache of the app\'s own that an image '
        'is first loaded through while the call runs keeps its responses '
        'of authorized requests', (tester) async {
      final own = await ownCache(tester, known: false);
      defaultStore.gate = Completer<void>();
      final call = signOut(NetImageGlobals.diskCache);
      await _load(tester);
      await tester.pumpWidget(_app(NetImage(_other, cache: own)));
      await _load(tester);
      defaultStore.gate!.complete();
      await _completed(tester, call);
      final entries = await _completed(tester, own.entries());
      expect(entries.where((entry) => entry.authorized), hasLength(1));
    });
  }
}
