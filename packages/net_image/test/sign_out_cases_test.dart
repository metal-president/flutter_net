// More cases of a sign-out (`NetImage.clearAuthorized`, `NetImage.clearAll`),
// beside those of sign_out_test.dart: what starts while the call is in
// progress, a call made while the tree builds, a call that fails, and
// the ways a load can end around it.
import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:net_cache/net_cache.dart';
import 'package:net_image/net_image.dart';
import 'package:net_image/src/global.dart';
import 'package:net_image/src/registry.dart';
import 'package:net_image/testing.dart';

const url = 'https://example.com/a.png';
const other = 'https://example.com/other.png';

Future<void> load(WidgetTester tester) async {
  for (var i = 0; i < 5; i++) {
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
  }
  await tester.pump();
}

Future<T> completed<T>(WidgetTester tester, Future<T> future) async {
  var done = false;
  future.whenComplete(() => done = true).ignore();
  for (var i = 0; !done && i < 200; i++) {
    await tester.pump(Duration.zero);
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  }
  if (!done) fail('What the test waits for did not complete.');
  return future;
}

/// Pumps until [store] listed its entries [times] times (a sign-out that
/// is held at that listing), for about 2 s of real time at most. Each
/// pump elapses no time but runs the timers of zero duration: under load,
/// the cache returns to the event loop between slices of its work (a
/// timer of zero duration, which a pump without a duration does not run).
Future<void> listedTimes(
  WidgetTester tester,
  GatedStore store,
  int times,
) async {
  for (var i = 0; i < 200 && store.listed < times; i++) {
    await tester.pump(Duration.zero);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
  }
  if (store.listed < times) fail('The store was listed ${store.listed} times');
  await load(tester);
}

Widget app(Widget child) => Directionality(
  textDirection: TextDirection.ltr,
  child: MediaQuery(
    data: const MediaQueryData(size: Size(400, 800)),
    child: Center(child: child),
  ),
);

List<int?> widths(WidgetTester tester) => [
  for (final element in find.byType(RawImage).evaluate())
    (element.widget as RawImage).image?.width,
];

final class Direct {
  Direct(ImageProvider provider) {
    stream = provider.resolve(ImageConfiguration.empty);
    listener = ImageStreamListener((info, _) {
      images.add(info.image.width);
      info.dispose();
    }, onError: (error, _) => errors.add(error));
    stream.addListener(listener);
  }

  late final ImageStream stream;
  late final ImageStreamListener listener;
  final images = <int>[];
  final errors = <Object>[];

  void close() => stream.removeListener(listener);
}

/// A store whose `entries` waits for [gate] (every time, or only the
/// [gateAt]th time), whose `remove` waits for [removing], whose
/// `openWrite` waits for [writing] and whose `clear` waits for [clearing].
final class GatedStore extends CacheStore {
  final inner = MemoryStore();
  Completer<void>? gate;
  int? gateAt;
  Completer<void>? removing;
  Completer<void>? writing;
  Completer<void>? clearing;
  Completer<void>? flushing;

  /// How many times the entries were listed.
  var listed = 0;

  /// How many times the store was asked for the entries of a key.
  var reads = 0;

  /// Ends the waits: a test that fails while it holds the store does not
  /// leave the cache waiting when it is closed.
  void release() {
    for (final held in [gate, removing, writing, clearing, flushing]) {
      if (held != null && !held.isCompleted) held.complete();
    }
  }

  @override
  int get maxBytes => inner.maxBytes;
  @override
  int? get maxEntries => inner.maxEntries;
  @override
  Duration? get maxUnusedAge => inner.maxUnusedAge;
  @override
  Future<List<CacheEntry>> variants(String key) {
    reads++;
    return inner.variants(key);
  }

  @override
  Future<CacheEntry?> get(String id) {
    reads++;
    return inner.get(id);
  }

  @override
  Future<List<CacheEntry>> entries() async {
    listed++;
    if (gateAt == null || listed == gateAt) await gate?.future;
    return inner.entries();
  }

  @override
  Future<StoredResponse?> openRead(CacheEntry entry) => inner.openRead(entry);
  @override
  Future<CacheWriter> openWrite(CacheEntry entry) async {
    await writing?.future;
    return inner.openWrite(entry);
  }

  @override
  Future<void> update(CacheEntry entry) => inner.update(entry);
  @override
  Future<void> touch(String id, DateTime time) => inner.touch(id, time);
  @override
  Future<void> remove(String id) async {
    await removing?.future;
    return inner.remove(id);
  }

  @override
  Future<void> clear() async {
    await clearing?.future;
    return inner.clear();
  }

  @override
  Future<int> totalBytes() => inner.totalBytes();
  @override
  Future<void> flush() async {
    await flushing?.future;
    return inner.flush();
  }

  @override
  Future<void> close() => inner.close();
}

class CallsInInitState extends StatefulWidget {
  const CallsInInitState(this.onError, {super.key});
  final void Function(Object error) onError;
  @override
  State<CallsInInitState> createState() => _CallsInInitState();
}

class _CallsInInitState extends State<CallsInInitState> {
  @override
  void initState() {
    super.initState();
    NetImage.clearAuthorized().then((_) {}, onError: widget.onError);
  }

  @override
  Widget build(BuildContext context) => const SizedBox();
}

void main() {
  const png = {'cache-control': 'max-age=3600', 'content-type': 'image/png'};
  final ofA = FakeNetImage.solidPng(8, 8);
  final ofB = FakeNetImage.solidPng(16, 16);
  late FakeNetImage images;
  late List<String?> sent;
  late List<String?> sentOther;
  late String token;
  Future<Map<String, String>> tokenHeaders() async => {'authorization': token};

  setUp(() {
    images = FakeNetImage();
    NetImage.debugOverride = images;
    NetImageRegistry.takeAuthorized();
    NetImageRegistry.debugRequestedWithCredentials.clear();
    sent = [];
    sentOther = [];
    token = 'Bearer a';
  });

  tearDown(() {
    NetImage.debugOverride = null;
    NetImage.resetConfiguration();
  });

  void serve({Future<void>? responseOfA, Map<String, String> headers = png}) {
    for (final (target, log) in [(url, sent), (other, sentOther)]) {
      images.network.on(target, (request) async {
        final user = request.headers['authorization'];
        log.add(user);
        if (user == 'Bearer a') {
          await responseOfA;
          return FakeResponse(200, body: ofA, headers: headers);
        }
        return FakeResponse(200, body: ofB, headers: headers);
      });
    }
  }

  for (final method in ['clearAuthorized', 'clearAll']) {
    testWidgets('$method: headers not built yet, the app awaits the call '
        'and then changes its token: no request with the old token', (
      tester,
    ) async {
      serve();
      final building = Completer<void>();
      var calls = 0;
      Future<Map<String, String>> held() async {
        final mine = token;
        if (calls++ == 0) await building.future;
        return {'authorization': mine};
      }

      await tester.pumpWidget(app(NetImage(url, headersBuilder: held)));
      await tester.pump();
      final call = method == 'clearAll'
          ? NetImage.clearAll()
          : NetImage.clearAuthorized();
      await completed(tester, call.then((_) => token = 'Bearer b'));
      building.complete();
      await load(tester);
      await tester.pumpAndSettle();
      expect(sent, ['Bearer b']);
      expect(widths(tester), [16]);
    });

    testWidgets('$method: an image that put stored, shown by a widget '
        'with a headersBuilder: no request with the old token, and the '
        'image goes (the widget may send credentials)', (tester) async {
      serve();
      await completed(
        tester,
        NetImage.put(
          url,
          FakeNetImage.solidPng(12, 12),
          freshFor: const Duration(hours: 1),
          contentType: 'image/png',
        ),
      );
      await tester.pumpWidget(app(NetImage(url, headersBuilder: tokenHeaders)));
      await load(tester);
      await tester.pumpAndSettle();
      expect(widths(tester), [12]);
      expect(sent, isEmpty);
      final call = method == 'clearAll'
          ? NetImage.clearAll()
          : NetImage.clearAuthorized();
      await completed(tester, call.then((_) => token = 'Bearer b'));
      await load(tester);
      await tester.pumpAndSettle();
      expect(sent.where((user) => user == 'Bearer a'), isEmpty);
      // Not marked, and its URL was never requested with credentials, but
      // the cache answered a widget that may send them: removed, and the
      // widget loads again.
      expect(sent, ['Bearer b']);
      expect(widths(tester), [16]);
    });
  }

  group('a load that starts while clearAuthorized clears a slow cache', () {
    late GatedStore store;
    late NetCache slow;

    void slowCache() {
      NetImage.debugOverride = null;
      store = GatedStore();
      slow = NetCache(
        store: store,
        client: images.network,
        clock: images.clock.now,
        logLevel: LogLevel.none,
      );
      addTearDown(slow.close);
    }

    testWidgets('a widget of another URL built meanwhile, with the old '
        'token: its image is not left for the next user', (tester) async {
      serve(
        headers: const {
          'cache-control': 'no-store',
          'content-type': 'image/png',
        },
      );
      slowCache();
      Widget screen({required bool both, Key? key}) => app(
        Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            NetImage(
              url,
              cache: slow,
              headersBuilder: tokenHeaders,
              resize: NetImageResize.none,
            ),
            if (both)
              NetImage(
                other,
                key: key,
                cache: slow,
                headersBuilder: tokenHeaders,
                resize: NetImageResize.none,
              ),
          ],
        ),
      );
      await tester.pumpWidget(screen(both: false));
      await load(tester);
      await tester.pumpAndSettle();
      expect(widths(tester), [8]);
      store.gate = Completer<void>();
      // Whatever happens, the store is let go before the test ends: a
      // cache that waits for it cannot be closed.
      try {
        var ended = false;
        // await NetImage.clearAuthorized(...); token = ...;
        final signingOut = NetImage.clearAuthorized(cache: slow).then((_) {
          ended = true;
          token = 'Bearer b';
        });
        await load(tester);
        // Meanwhile the screen builds another image (a list that scrolls).
        await tester.pumpWidget(screen(both: true));
        await load(tester);
        await tester.pumpAndSettle();
        expect(ended, isFalse);
        // It waits for the end of the call: no request with the old token.
        expect(sentOther, isEmpty);
        store.gate!.complete();
        await completed(tester, signingOut);
        await load(tester);
        await tester.pumpAndSettle();
        // The next user, with a screen of their own.
        await tester.pumpWidget(app(const SizedBox()));
        await tester.pump();
        await tester.pumpWidget(
          screen(both: true, key: const ValueKey('next')),
        );
        await load(tester);
        await tester.pumpAndSettle();
        expect(widths(tester), [16, 16], reason: 'the images of the next user');
        expect(sentOther, ['Bearer b']);
      } finally {
        store.release();
        await load(tester);
      }
    });

    // The two tests below tell the two moments apart at which the
    // ImageCache is emptied: the first fails without the one at the end
    // of the call, the second without the one at the call.
    testWidgets('a provider wrapped in ResizeImage whose load starts during '
        'the call: the empty image is not kept in the ImageCache', (
      tester,
    ) async {
      serve();
      slowCache();
      store.gate = Completer<void>();
      // Whatever happens, the store is let go before the test ends: a
      // cache that waits for it cannot be closed.
      try {
        final signingOut = NetImage.clearAuthorized(cache: slow);
        await load(tester);
        ImageProvider wrapped(String user) => ResizeImage(
          NetImageProvider(url, cache: slow, headers: {'authorization': user}),
          width: 4,
        );
        final during = Direct(wrapped('Bearer a'));
        addTearDown(during.close);
        await load(tester);
        expect(during.images, isEmpty);
        store.gate!.complete();
        await completed(tester, signingOut);
        await load(tester);
        expect(during.images, [1], reason: 'the empty image');
        final later = Direct(wrapped('Bearer b'));
        addTearDown(later.close);
        await load(tester);
        expect(later.images, [4], reason: 'the image of the next user');
        expect(sent, ['Bearer b']);
      } finally {
        store.release();
        await load(tester);
      }
    });

    testWidgets('a decoded image of a provider wrapped in ResizeImage is '
        'not given to a listener that comes during the call', (tester) async {
      serve();
      slowCache();
      ImageProvider wrapped() => ResizeImage(
        NetImageProvider(
          url,
          cache: slow,
          headers: const {'authorization': 'Bearer a'},
        ),
        width: 4,
      );
      final first = Direct(wrapped());
      await load(tester);
      expect(first.images, [4]);
      first.close();
      expect(PaintingBinding.instance.imageCache.currentSize, 1);
      store.gate = Completer<void>();
      // Whatever happens, the store is let go before the test ends: a
      // cache that waits for it cannot be closed.
      try {
        final signingOut = NetImage.clearAuthorized(cache: slow);
        await load(tester);
        final during = Direct(wrapped());
        addTearDown(during.close);
        await load(tester);
        expect(during.images, isEmpty, reason: 'nothing during the call');
        store.gate!.complete();
        await completed(tester, signingOut);
        await load(tester);
        expect(during.images, [1], reason: 'the empty image');
        expect(sent, ['Bearer a']);
      } finally {
        store.release();
        await load(tester);
      }
    });

    testWidgets('a listener of the provider that came meanwhile gets no '
        'image of the user who signed out after the call ended', (
      tester,
    ) async {
      final response = Completer<void>();
      serve(responseOfA: response.future);
      slowCache();
      // The key is known as authorized.
      final first = Direct(
        NetImageProvider(
          url,
          cache: slow,
          headers: const {'authorization': 'Bearer a'},
        ),
      );
      await load(tester);
      first.close();
      store.gate = Completer<void>();
      // Whatever happens, the store is let go before the test ends: a
      // cache that waits for it cannot be closed.
      try {
        final signingOut = NetImage.clearAuthorized(cache: slow);
        await load(tester);
        final during = Direct(
          NetImageProvider(
            url,
            cache: slow,
            headers: const {'authorization': 'Bearer a'},
          ),
        );
        addTearDown(during.close);
        await load(tester);
        store.gate!.complete();
        await completed(tester, signingOut);
        // The response of the user who signed out arrives after the call.
        response.complete();
        await load(tester);
        expect(during.errors, isEmpty);
        expect(during.images, isNot(contains(8)));
      } finally {
        store.release();
        await load(tester);
      }
    });
  });

  testWidgets('clearAuthorized called while the tree builds (initState of '
      'a sign-in page) does not fail, and the widget loads again', (
    tester,
  ) async {
    serve();
    final errors = <Object>[];
    var signIn = false;
    late StateSetter rebuild;
    final user = ValueNotifier('Bearer a');
    addTearDown(user.dispose);
    await tester.pumpWidget(
      app(
        Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ValueListenableBuilder<String>(
              valueListenable: user,
              builder: (context, value, _) =>
                  NetImage(url, headers: {'authorization': value}),
            ),
            // Another part of the tree, which builds on its own (another
            // route, for example).
            StatefulBuilder(
              builder: (context, setState) {
                rebuild = setState;
                return signIn ? CallsInInitState(errors.add) : const SizedBox();
              },
            ),
          ],
        ),
      ),
    );
    await load(tester);
    await tester.pumpAndSettle();
    expect(widths(tester), [8]);
    // As a call that has not ended, to see the widget while it waits. It
    // ends with the test at the latest.
    var held = true;
    void end() {
      if (held) NetImageRegistry.signOutEnded();
      held = false;
    }

    NetImageRegistry.signOutStarted();
    addTearDown(end);
    rebuild(() => signIn = true);
    await tester.pump();
    await tester.pump();
    expect(errors, isEmpty);
    expect(tester.takeException(), isNull);
    // Its image is gone, though it could not be marked for a rebuild in
    // the frame in which the sign-out was called.
    expect(widths(tester), isEmpty);
    end();
    await load(tester);
    await tester.pumpAndSettle();
    expect(errors, isEmpty);
    expect(tester.takeException(), isNull);
    // Not loaded again with the fixed headers it had before the call.
    expect(sent, ['Bearer a']);
    expect(widths(tester), isEmpty);
    // It is not left waiting: given the headers of the next user, it
    // loads with them, and again when asked to.
    user.value = 'Bearer b';
    await load(tester);
    await tester.pumpAndSettle();
    expect(sent, ['Bearer a', 'Bearer b']);
    expect(widths(tester), [16]);
    await completed(tester, NetImage.evict(url));
    await load(tester);
    await tester.pumpAndSettle();
    expect(sent, ['Bearer a', 'Bearer b', 'Bearer b']);
    expect(widths(tester), [16]);
  });

  testWidgets('clearAuthorized called during a build that is not part of a '
      'frame, after a NetImage with headers of an authorized request was '
      'built: the call fails as the dartdoc says, once the images of '
      'authorized requests are removed from the cache', (tester) async {
    serve();
    // Another image of the user, stored and not shown.
    await completed(
      tester,
      images.cache.get(
        Uri.parse(other),
        headers: {'authorization': 'Bearer a'},
      ),
    );
    final errors = <Object>[];
    var signIn = false;
    late StateSetter rebuild;
    final user = ValueNotifier('Bearer a');
    addTearDown(user.dispose);
    await tester.pumpWidget(
      app(
        Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ValueListenableBuilder<String>(
              valueListenable: user,
              builder: (context, value, _) =>
                  NetImage(url, headers: {'authorization': value}),
            ),
            StatefulBuilder(
              builder: (context, setState) {
                rebuild = setState;
                return signIn ? CallsInInitState(errors.add) : const SizedBox();
              },
            ),
          ],
        ),
      ),
    );
    await load(tester);
    await tester.pumpAndSettle();
    expect(widths(tester), [8]);
    Future<int> stored() async => (await completed(
      tester,
      images.cache.get(Uri.parse(other), policy: CachePolicy.cacheOnly),
    )).statusCode;
    expect(await stored(), 200);
    rebuild(() => signIn = true);
    // A build outside a frame, as the first build of an app is: the
    // widget of the image cannot be told (a state changed during a build).
    tester.binding.buildOwner!.buildScope(tester.binding.rootElement!);
    for (var i = 0; errors.isEmpty && i < 200; i++) {
      await tester.pump(Duration.zero);
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    }
    expect(errors, [
      isA<FlutterError>(),
    ], reason: 'what the call reported within 200 turns: $errors');
    expect(await stored(), 504);
    // No sign-out is left in progress, and the next one works: the widget,
    // given the headers of the next user, loads with them.
    expect(NetImageRegistry.signingOut, isFalse);
    await completed(tester, NetImage.clearAuthorized());
    user.value = 'Bearer b';
    await load(tester);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(widths(tester), [16]);
  });

  testWidgets('clearAll, with a cache of the app\'s own in use: headers '
      'not built yet, the app awaits the call and then changes its token: '
      'no request with the old token', (tester) async {
    serve();
    NetImage.debugOverride = null;
    NetCache make() => NetCache(
      store: MemoryStore(),
      client: images.network,
      clock: images.clock.now,
      logLevel: LogLevel.none,
    );
    NetImageGlobals.diskCache = make();
    addTearDown(NetImageGlobals.reset);
    final own = make();
    addTearDown(own.close);
    final building = Completer<void>();
    var calls = 0;
    Future<Map<String, String>> held() async {
      final mine = token;
      if (calls++ == 0) await building.future;
      return {'authorization': mine};
    }

    await tester.pumpWidget(
      app(
        Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            NetImage(url, headersBuilder: held),
            // An image through the cache of the app's own.
            NetImage(other, cache: own),
          ],
        ),
      ),
    );
    await tester.pump();
    await completed(
      tester,
      NetImage.clearAll().then((_) => token = 'Bearer b'),
    );
    building.complete();
    await load(tester);
    await tester.pumpAndSettle();
    // The next user, with a screen of their own.
    await tester.pumpWidget(app(const SizedBox()));
    await tester.pump();
    await tester.pumpWidget(
      app(
        Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            NetImage(url, key: const ValueKey('next'), headersBuilder: held),
          ],
        ),
      ),
    );
    await load(tester);
    await tester.pumpAndSettle();
    expect(sent, ['Bearer b']);
    expect(widths(tester), [16]);
  });

  testWidgets('with the ImageCache switched off (maximumSize 0), the '
      'empty image is not given to a listener that comes later', (
    tester,
  ) async {
    final imageCache = PaintingBinding.instance.imageCache;
    final size = imageCache.maximumSize;
    imageCache.maximumSize = 0;
    addTearDown(() => imageCache.maximumSize = size);
    final response = Completer<void>();
    serve(responseOfA: response.future);
    final direct = Direct(
      const NetImageProvider(url, headers: {'authorization': 'Bearer a'}),
    );
    addTearDown(direct.close);
    await load(tester);
    token = 'Bearer b';
    await completed(tester, NetImage.clearAuthorized());
    response.complete();
    await load(tester);
    expect(direct.images, [1]);
    final later = Direct(
      const NetImageProvider(url, headers: {'authorization': 'Bearer b'}),
    );
    addTearDown(later.close);
    await load(tester);
    expect(later.images, [16]);
  });

  testWidgets('a listener of the next user that comes after the sign-out, '
      'while an old load (headers not built yet) is still pending, gets the '
      'image of the next user', (tester) async {
    serve();
    final building = Completer<void>();
    final old = Direct(
      NetImageProvider(
        url,
        headersBuilder: () async {
          await building.future;
          return {'authorization': 'Bearer a'};
        },
      ),
    );
    addTearDown(old.close);
    await tester.pump();
    token = 'Bearer b';
    await completed(tester, NetImage.clearAuthorized());
    // A new listener, made after the sign-out, for the next user.
    final next = Direct(
      const NetImageProvider(url, headers: {'authorization': 'Bearer b'}),
    );
    addTearDown(next.close);
    await tester.pump();
    building.complete();
    await load(tester);
    expect(old.images, [1]);
    expect(next.images, [16]);
    // The old load, which ended meanwhile, left the load of the next user
    // in the ImageCache: one more listener joins it, with no request.
    expect(PaintingBinding.instance.imageCache.currentSize, 1);
    final third = Direct(
      const NetImageProvider(url, headers: {'authorization': 'Bearer b'}),
    );
    addTearDown(third.close);
    await load(tester);
    expect(third.images, [16]);
    expect(sent, ['Bearer b']);
  });

  testWidgets('a first frame that cannot be decoded, after the sign-out: '
      'no error for the listeners', (tester) async {
    serve();
    const provider = NetImageProvider(
      url,
      headers: {'authorization': 'Bearer a'},
    );
    final frame = Completer<void>();
    final decoding = Completer<void>();
    final key = provider.keyFor(ImageConfiguration.empty);
    final got = <int>[];
    final errors = <Object>[];
    final reported = <FlutterErrorDetails>[];
    final previous = FlutterError.onError;
    FlutterError.onError = reported.add;
    addTearDown(() => FlutterError.onError = previous);
    final completer = provider.loadImage(key, (buffer, {getTargetSize}) async {
      final codec = await ui.instantiateImageCodecFromBuffer(buffer);
      return FailingCodec(codec, frame.future, decoding);
    });
    final listener = ImageStreamListener((info, _) {
      got.add(info.image.width);
      info.dispose();
    }, onError: (error, _) => errors.add(error));
    completer.addListener(listener);
    addTearDown(() => completer.removeListener(listener));
    for (var i = 0; i < 20 && !decoding.isCompleted; i++) {
      await load(tester);
    }
    expect(decoding.isCompleted, isTrue);
    token = 'Bearer b';
    await completed(tester, NetImage.clearAuthorized());
    frame.complete();
    await load(tester);
    FlutterError.onError = previous;
    expect(errors, isEmpty);
    expect(got, [1]);
  });

  testWidgets('the image kept from the URL before (of an authorized '
      'request) is not shown after the sign-out, while the next URL, which '
      'is not known as authorized, loads', (tester) async {
    serve();
    final response = Completer<void>();
    images.network.on('https://example.com/public.png', (request) async {
      await response.future;
      return FakeResponse(
        200,
        body: FakeNetImage.solidPng(12, 12),
        headers: png,
      );
    });
    Widget image(String target, Map<String, String>? headers) => NetImage(
      target,
      headers: headers,
      keepOldImageOnUrlChange: true,
      placeholder: const Text('PLACEHOLDER'),
      placeholderDelay: Duration.zero,
    );
    await tester.pumpWidget(
      app(image(url, const {'authorization': 'Bearer a'})),
    );
    await load(tester);
    await tester.pumpAndSettle();
    expect(widths(tester), [8]);
    // The next URL loads: the image of the URL before stays meanwhile.
    await tester.pumpWidget(app(image('https://example.com/public.png', null)));
    await load(tester);
    expect(widths(tester), [8]);
    token = 'Bearer b';
    await completed(tester, NetImage.clearAuthorized());
    await load(tester);
    expect(widths(tester), isEmpty);
    response.complete();
    await load(tester);
    await tester.pumpAndSettle();
  });

  for (final where in ['transient', 'postFrame', 'microtask']) {
    testWidgets('clearAuthorized called in a $where callback of a frame '
        '(for microtask: in a microtask of the frame), then the token '
        'changes: no request with the old token', (tester) async {
      serve();
      await tester.pumpWidget(app(NetImage(url, headersBuilder: tokenHeaders)));
      await load(tester);
      await tester.pumpAndSettle();
      expect(widths(tester), [8]);
      void call() {
        NetImage.clearAuthorized().then((_) => token = 'Bearer b');
      }

      if (where == 'transient') {
        tester.binding.scheduleFrameCallback((_) => call());
      } else if (where == 'postFrame') {
        tester.binding.addPostFrameCallback((_) => call());
        tester.binding.scheduleFrame();
      } else {
        // In a microtask of the frame, between its callbacks.
        tester.binding.scheduleFrameCallback((_) => scheduleMicrotask(call));
      }
      await tester.pump();
      await load(tester);
      await tester.pumpAndSettle();
      expect(sent, ['Bearer a', 'Bearer b']);
      expect(widths(tester), [16]);
    });
  }

  testWidgets('clearAuthorized called while the tree is laid out (a '
      'LayoutBuilder), then the token changes: no error, and no request '
      'with the old token', (tester) async {
    serve();
    var signIn = false;
    var called = false;
    late StateSetter rebuild;
    await tester.pumpWidget(
      app(
        Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            NetImage(url, headersBuilder: tokenHeaders),
            StatefulBuilder(
              builder: (context, setState) {
                rebuild = setState;
                if (!signIn) return const SizedBox();
                return LayoutBuilder(
                  builder: (context, constraints) {
                    if (!called) {
                      called = true;
                      NetImage.clearAuthorized().then(
                        (_) => token = 'Bearer b',
                      );
                    }
                    return const SizedBox();
                  },
                );
              },
            ),
          ],
        ),
      ),
    );
    await load(tester);
    await tester.pumpAndSettle();
    expect(widths(tester), [8]);
    rebuild(() => signIn = true);
    await tester.pump();
    expect(called, isTrue);
    expect(tester.takeException(), isNull);
    await load(tester);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(sent, ['Bearer a', 'Bearer b']);
    expect(widths(tester), [16]);
  });

  testWidgets('clearAll, default caches only (no fake): headers not '
      'built yet, the app awaits the call and then changes its token', (
    tester,
  ) async {
    serve();
    NetImage.debugOverride = null;
    NetCache make() => NetCache(
      store: MemoryStore(),
      client: images.network,
      clock: images.clock.now,
      logLevel: LogLevel.none,
    );
    NetImageGlobals.diskCache = make();
    NetImageGlobals.memoryCache = make();
    addTearDown(NetImageGlobals.reset);
    final building = Completer<void>();
    var calls = 0;
    Future<Map<String, String>> held() async {
      final mine = token;
      if (calls++ == 0) await building.future;
      return {'authorization': mine};
    }

    await tester.pumpWidget(app(NetImage(url, headersBuilder: held)));
    await tester.pump();
    await completed(
      tester,
      NetImage.clearAll().then((_) => token = 'Bearer b'),
    );
    building.complete();
    await load(tester);
    await tester.pumpAndSettle();
    expect(sent, ['Bearer b']);
  });

  testWidgets('a clearAll that throws (a closed cache) still lets the '
      'widgets load again', (tester) async {
    serve();
    await tester.pumpWidget(app(NetImage(url, headersBuilder: tokenHeaders)));
    await load(tester);
    await tester.pumpAndSettle();
    expect(widths(tester), [8]);
    final closed = NetCache(logLevel: LogLevel.none);
    await completed(tester, closed.close());
    Object? thrown;
    await completed(
      tester,
      NetImage.clearAll(cache: closed).then(
        (_) {},
        onError: (Object e) {
          thrown = e;
        },
      ),
    );
    expect(thrown, isStateError);
    await load(tester);
    await tester.pumpAndSettle();
    expect(sent, ['Bearer a']);
    expect(widths(tester), [8]);
  });

  group('with a cache of its own (no fake):', () {
    late GatedStore store;
    late NetCache own;
    late List<NetLogRecord> logs;

    /// A cache over a store that the test can hold or fail, given to the
    /// images; the default cache is another one.
    void ownCache() {
      NetImage.debugOverride = null;
      NetCache make(CacheStore store) => NetCache(
        store: store,
        client: images.network,
        clock: images.clock.now,
        logLevel: LogLevel.none,
      );
      NetImageGlobals.diskCache = make(MemoryStore());
      addTearDown(NetImageGlobals.reset);
      store = GatedStore();
      own = make(store);
      addTearDown(own.close);
      logs = [];
      NetImage.configure(logLevel: LogLevel.debug, onLog: logs.add);
    }

    Iterable<NetLogRecord> warnings() => logs.where(
      (record) =>
          record.level == LogLevel.warning || record.level == LogLevel.error,
    );

    testWidgets('a stored body that cannot be decoded, the sign-out while '
        'it is removed: no second request with the old headers', (
      tester,
    ) async {
      ownCache();
      images.network.on(url, (request) {
        sent.add(request.headers['authorization']);
        // Not an image.
        return FakeResponse(200, body: 'no image'.codeUnits, headers: png);
      });
      await tester.runAsync(
        () => own.getBytes(
          Uri.parse(url),
          headers: {'authorization': 'Bearer a'},
        ),
      );
      await completed(tester, own.flush());
      expect(sent, ['Bearer a']);
      store.removing = Completer<void>();
      // Whatever happens, the store is let go before the test ends: a
      // cache that waits for it cannot be closed.
      try {
        final direct = Direct(
          NetImageProvider(
            url,
            cache: own,
            headers: const {'authorization': 'Bearer a'},
          ),
        );
        addTearDown(direct.close);
        // The stored body does not decode: it is being removed, to be
        // downloaded once more.
        await load(tester);
        await load(tester);
        expect(sent, ['Bearer a']);
        expect(direct.images, isEmpty);
        final signingOut = NetImage.clearAuthorized();
        await load(tester);
        store.removing!.complete();
        await completed(tester, signingOut);
        await load(tester);
        expect(direct.images, [1]);
        expect(direct.errors, isEmpty);
        expect(sent, ['Bearer a']);
      } finally {
        store.release();
        await load(tester);
      }
    });

    testWidgets('nothing is listed a second time when no image of an '
        'authorized request is known', (tester) async {
      ownCache();
      images.network.on(
        url,
        (request) => FakeResponse(200, body: ofA, headers: png),
      );
      await tester.pumpWidget(app(NetImage(url, cache: own)));
      await load(tester);
      await tester.pumpAndSettle();
      await completed(tester, own.flush());
      final before = store.listed;
      expect(await completed(tester, NetImage.clearAuthorized()), 0);
      // Once, for the responses of authorized requests.
      expect(store.listed, before + 1);
      expect(await completed(tester, own.count()), 1);
    });

    testWidgets('a cache that is closed while the others are cleared '
        'still loses its responses of authorized requests: the call asked '
        'it in its turn, and its close waits for that', (tester) async {
      serve();
      ownCache();
      final second = NetCache(
        store: MemoryStore(),
        client: images.network,
        clock: images.clock.now,
        logLevel: LogLevel.none,
      );
      await tester.pumpWidget(
        app(
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              NetImage(url, cache: own, headersBuilder: tokenHeaders),
              NetImage(other, cache: second, headersBuilder: tokenHeaders),
            ],
          ),
        ),
      );
      await load(tester);
      await tester.pumpAndSettle();
      await completed(tester, own.flush());
      await tester.pumpWidget(app(const SizedBox()));
      await tester.pump();
      // The first cache is being cleared when the second one closes.
      store.gate = Completer<void>();
      // Whatever happens, the store is let go before the test ends: a
      // cache that waits for it cannot be closed.
      try {
        final signingOut = NetImage.clearAuthorized();
        await load(tester);
        await completed(tester, second.close());
        store.gate!.complete();
        // The responses of both caches are counted, and nothing is
        // thrown. (What put stored under their URLs is not looked for in
        // the closed one: a warning is logged for it.)
        expect(await completed(tester, signingOut), 2);
        expect(warnings(), isNotEmpty);
        expect(PaintingBinding.instance.imageCache.currentSize, 0);
      } finally {
        store.release();
        await load(tester);
      }
    });

    testWidgets('a widget is told at the call and at its end: the delay '
        'of its placeholder runs from the call', (tester) async {
      serve();
      ownCache();
      await tester.pumpWidget(
        app(
          NetImage(
            url,
            cache: own,
            headers: const {'authorization': 'Bearer a'},
            placeholder: const Text('PLACEHOLDER'),
          ),
        ),
      );
      await load(tester);
      await tester.pumpAndSettle();
      await completed(tester, own.flush());
      // As another call that has not ended: nothing is loaded again.
      NetImageRegistry.signOutStarted();
      addTearDown(NetImageRegistry.signOutEnded);
      store.gate = Completer<void>();
      // Whatever happens, the store is let go before the test ends: a
      // cache that waits for it cannot be closed.
      try {
        final signingOut = NetImage.clearAuthorized();
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.text('PLACEHOLDER'), findsNothing);
        store.gate!.complete();
        await completed(tester, signingOut);
        // 150 ms after the call, not after its end.
        await tester.pump(const Duration(milliseconds: 60));
        expect(find.text('PLACEHOLDER'), findsOneWidget);
      } finally {
        store.release();
        await load(tester);
      }
    });

    testWidgets('headers whose credentials are known only from the fixed '
        'ones and the built ones together count as authorized', (tester) async {
      // A cache that takes a request for authorized when it has both.
      NetImage.debugOverride = null;
      final both = NetCache(
        store: MemoryStore(),
        client: images.network,
        clock: images.clock.now,
        logLevel: LogLevel.none,
        isAuthorized: (headers) =>
            headers.containsKey('x-app') && headers.containsKey('x-user'),
      );
      addTearDown(both.close);
      final response = Completer<void>();
      images.network.on(url, (request) async {
        sent.add(request.headers['x-user']);
        if (request.headers['x-user'] == 'a') await response.future;
        return FakeResponse(
          200,
          body: request.headers['x-user'] == 'a' ? ofA : ofB,
          headers: const {
            'cache-control': 'no-store',
            'content-type': 'image/png',
          },
        );
      });
      var user = 'a';
      NetImageProvider image() => NetImageProvider(
        url,
        cache: both,
        // Names in capitals: the cache is asked with lower-case names.
        headers: const {'X-App': '1'},
        headersBuilder: () async => {'X-User': user},
      );
      // The request is known as an authorized one when it is sent: the
      // user signs out before its response comes.
      final direct = Direct(image());
      addTearDown(direct.close);
      await load(tester);
      expect(sent, ['a']);
      user = 'b';
      await completed(tester, NetImage.clearAuthorized(cache: both));
      response.complete();
      await load(tester);
      expect(direct.errors, isEmpty);
      expect(direct.images, [1], reason: 'the empty image');
      final next = Direct(image());
      addTearDown(next.close);
      await load(tester);
      expect(next.images, [16]);
      expect(sent, ['a', 'b']);
    });
  });

  group('a provider wrapped in ResizeImage', () {
    testWidgets('the empty image is not kept in the ImageCache', (
      tester,
    ) async {
      final response = Completer<void>();
      serve(responseOfA: response.future);
      final direct = Direct(
        ResizeImage(
          const NetImageProvider(url, headers: {'authorization': 'Bearer a'}),
          width: 4,
        ),
      );
      await load(tester);
      token = 'Bearer b';
      await completed(tester, NetImage.clearAuthorized());
      response.complete();
      await load(tester);
      expect(direct.images, [1]);
      direct.close();
      final later = Direct(
        ResizeImage(
          const NetImageProvider(url, headers: {'authorization': 'Bearer b'}),
          width: 4,
        ),
      );
      addTearDown(later.close);
      await load(tester);
      expect(later.images, [4], reason: 'the image of the next user');
    });

    testWidgets('a decoded image is evicted by clearAuthorized', (
      tester,
    ) async {
      serve();
      final direct = Direct(
        ResizeImage(
          const NetImageProvider(url, headers: {'authorization': 'Bearer a'}),
          width: 4,
        ),
      );
      await load(tester);
      expect(direct.images, [4]);
      direct.close();
      token = 'Bearer b';
      await completed(tester, NetImage.clearAuthorized());
      expect(PaintingBinding.instance.imageCache.currentSize, 0);
      final later = Direct(
        ResizeImage(
          const NetImageProvider(url, headers: {'authorization': 'Bearer b'}),
          width: 4,
        ),
      );
      addTearDown(later.close);
      await load(tester);
      expect(sent, ['Bearer a', 'Bearer b']);
    });
  });

  testWidgets('the images that are shown stay on screen, also those of '
      'other providers, while the ImageCache is emptied', (tester) async {
    serve();
    await tester.pumpWidget(
      app(
        Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Not an image of this package.
            Image.memory(FakeNetImage.solidPng(4, 4)),
            const NetImage(other),
            NetImage(url, headersBuilder: tokenHeaders),
          ],
        ),
      ),
    );
    await load(tester);
    await tester.pumpAndSettle();
    expect(widths(tester), [4, 16, 8]);
    final cache = PaintingBinding.instance.imageCache;
    expect(cache.currentSize, greaterThan(0));
    // As a call that has not ended: nothing is loaded again yet.
    NetImageRegistry.signOutStarted();
    addTearDown(NetImageRegistry.signOutEnded);
    await completed(tester, NetImage.clearAuthorized());
    await tester.pump();
    // Nothing is kept or tracked, and only the image of the authorized
    // request left the screen.
    expect(cache.currentSize, 0);
    expect(cache.liveImageCount, 0);
    expect(cache.pendingImageCount, 0);
    expect(widths(tester), [4, 16]);
    expect(sentOther, hasLength(1));
  });

  group('a widget whose route leaves when the user signs out:', () {
    Route<void> page(Widget child) => PageRouteBuilder<void>(
      transitionDuration: const Duration(milliseconds: 300),
      reverseTransitionDuration: const Duration(milliseconds: 300),
      pageBuilder: (context, _, _) => Center(child: child),
    );
    Widget fixed(String user) =>
        NetImage(url, headers: {'authorization': user});
    Widget host(GlobalKey<NavigatorState> navigator, {Widget? beside}) =>
        Directionality(
          textDirection: TextDirection.ltr,
          child: MediaQuery(
            data: const MediaQueryData(size: Size(400, 800)),
            child: Column(
              children: [
                if (beside != null) SizedBox(height: 50, child: beside),
                Expanded(
                  child: Navigator(
                    key: navigator,
                    onGenerateRoute: (_) => page(const SizedBox()),
                  ),
                ),
              ],
            ),
          ),
        );

    for (final leave in ['pushReplacement', 'pop', 'pushAndRemoveUntil']) {
      testWidgets('$leave: it is not loaded again with its fixed headers, '
          'and the image of the user who signed out is not stored again', (
        tester,
      ) async {
        serve();
        final navigator = GlobalKey<NavigatorState>();
        await tester.pumpWidget(host(navigator));
        unawaited(navigator.currentState!.push(page(fixed('Bearer a'))));
        await load(tester);
        await tester.pumpAndSettle();
        expect(sent, ['Bearer a']);
        // The order of the README: the credentials, the call, the screen.
        await completed(
          tester,
          NetImage.clearAuthorized().then((_) {
            final state = navigator.currentState!;
            switch (leave) {
              case 'pushReplacement':
                unawaited(state.pushReplacement(page(fixed('Bearer b'))));
              case 'pop':
                state.pop();
              case 'pushAndRemoveUntil':
                unawaited(
                  state.pushAndRemoveUntil(
                    page(fixed('Bearer b')),
                    (route) => false,
                  ),
                );
            }
          }),
        );
        await load(tester);
        await tester.pumpAndSettle();
        // No second request with the headers of the user who signed out:
        // nothing of that user is stored again.
        expect(sent.where((user) => user == 'Bearer a'), hasLength(1));
        // A widget of the next user that is made later shows their image.
        unawaited(navigator.currentState!.push(page(fixed('Bearer b'))));
        await load(tester);
        await tester.pumpAndSettle();
        expect(sent.where((user) => user == 'Bearer a'), hasLength(1));
        expect(widths(tester).last, 16);
      });
    }

    for (final leave in ['pushReplacement', 'pop']) {
      testWidgets('$leave: a widget with a headersBuilder is not loaded '
          'again, also when the app clears its credentials only later', (
        tester,
      ) async {
        serve();
        final navigator = GlobalKey<NavigatorState>();
        await tester.pumpWidget(host(navigator));
        unawaited(
          navigator.currentState!.push(
            page(NetImage(url, headersBuilder: tokenHeaders)),
          ),
        );
        await load(tester);
        await tester.pumpAndSettle();
        expect(sent, ['Bearer a']);
        // The screen changes right after the call; the token of the user
        // who signed out is cleared only later.
        await completed(
          tester,
          NetImage.clearAuthorized().then((_) {
            final state = navigator.currentState!;
            if (leave == 'pop') {
              state.pop();
            } else {
              unawaited(state.pushReplacement(page(const SizedBox())));
            }
          }),
        );
        await load(tester);
        await tester.pumpAndSettle();
        token = 'none';
        expect(sent, ['Bearer a']);
        expect(widths(tester), isEmpty);
      });
    }

    testWidgets('a widget of a route that stays does not load again with '
        'its fixed headers (also a key that all users share), also under a '
        'route that covers it, nor when its route changes afterwards', (
      tester,
    ) async {
      serve();
      final navigator = GlobalKey<NavigatorState>();
      await tester.pumpWidget(host(navigator));
      unawaited(navigator.currentState!.push(page(fixed('Bearer a'))));
      await load(tester);
      await tester.pumpAndSettle();
      // Another route covers it.
      unawaited(navigator.currentState!.push(page(const SizedBox())));
      await tester.pumpAndSettle();
      expect(sent, ['Bearer a']);
      await completed(tester, NetImage.clearAuthorized());
      await load(tester);
      await tester.pumpAndSettle();
      expect(sent, ['Bearer a']);
      // Its route comes to the top again, then is covered again: the
      // widget is built again, and loads nothing.
      navigator.currentState!.pop();
      await load(tester);
      await tester.pumpAndSettle();
      expect(widths(tester), isEmpty);
      unawaited(navigator.currentState!.push(page(const SizedBox())));
      await load(tester);
      await tester.pumpAndSettle();
      expect(sent, ['Bearer a']);
    });

    testWidgets('a widget outside of the routes does not load again with '
        'its fixed headers', (tester) async {
      serve();
      final navigator = GlobalKey<NavigatorState>();
      await tester.pumpWidget(host(navigator, beside: fixed('Bearer a')));
      await load(tester);
      await tester.pumpAndSettle();
      await completed(
        tester,
        NetImage.clearAuthorized().then((_) {
          unawaited(
            navigator.currentState!.pushReplacement(page(const SizedBox())),
          );
        }),
      );
      await load(tester);
      await tester.pumpAndSettle();
      expect(sent, ['Bearer a']);
      expect(widths(tester), isEmpty);
    });
  });

  testWidgets('a header name in capitals counts (Authorization): the '
      'request is known as an authorized one when it is sent', (tester) async {
    final response = Completer<void>();
    serve(
      responseOfA: response.future,
      headers: const {'cache-control': 'no-store', 'content-type': 'image/png'},
    );
    final direct = Direct(
      const NetImageProvider(url, headers: {'Authorization': 'Bearer a'}),
    );
    addTearDown(direct.close);
    await load(tester);
    expect(sent, ['Bearer a']);
    // The user signs out before the response comes.
    await completed(tester, NetImage.clearAuthorized());
    response.complete();
    await load(tester);
    expect(direct.errors, isEmpty);
    expect(direct.images, [1], reason: 'the empty image');
    final next = Direct(
      const NetImageProvider(url, headers: {'Authorization': 'Bearer b'}),
    );
    addTearDown(next.close);
    await load(tester);
    expect(next.images, [16]);
    expect(sent, ['Bearer a', 'Bearer b']);
  });

  testWidgets('under the fake of a test, a cache of the app\'s own that '
      'was noted before is left alone', (tester) async {
    serve();
    // Noted without the fake.
    NetImage.debugOverride = null;
    final own = NetCache(
      store: MemoryStore(),
      client: images.network,
      clock: images.clock.now,
      logLevel: LogLevel.none,
    );
    addTearDown(own.close);
    NetImageGlobals.cacheFor(own, null);
    await tester.runAsync(
      () =>
          own.getBytes(Uri.parse(url), headers: {'authorization': 'Bearer a'}),
    );
    await completed(tester, own.flush());
    expect(await completed(tester, own.count()), 1);
    // The fake stands for every cache.
    NetImage.debugOverride = images;
    expect(await completed(tester, NetImage.clearAuthorized()), 0);
    expect(await completed(tester, own.count()), 1);
  });

  testWidgets('one widget whose reload fails does not leave the others '
      'waiting', (tester) async {
    serve();
    final reported = <FlutterErrorDetails>[];
    Widget screen({required bool broken}) => app(
      Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          NetImage(
            broken ? 'not a url' : url,
            key: const ValueKey(1),
            headersBuilder: tokenHeaders,
            // A callback of the app that throws.
            onError: (error) => throw StateError('from the app'),
          ),
          NetImage(other, key: const ValueKey(2), headersBuilder: tokenHeaders),
        ],
      ),
    );
    await tester.pumpWidget(screen(broken: false));
    await load(tester);
    await tester.pumpAndSettle();
    expect(widths(tester), [8, 8]);
    // As a call that has not ended: the widgets wait.
    NetImageRegistry.signOutStarted();
    var ended = false;
    addTearDown(() {
      if (!ended) NetImageRegistry.signOutEnded();
    });
    await completed(tester, NetImage.clearAuthorized());
    token = 'Bearer b';
    await tester.pumpWidget(screen(broken: true));
    final previous = FlutterError.onError;
    FlutterError.onError = reported.add;
    try {
      ended = true;
      NetImageRegistry.signOutEnded();
      await load(tester);
      await tester.pumpAndSettle();
    } finally {
      FlutterError.onError = previous;
    }
    expect(reported.single.exception, isStateError);
    expect(sentOther, ['Bearer a', 'Bearer b']);
    expect(widths(tester), contains(16));
  });

  group('a load that may send credentials and starts while a sign-out is '
      'in progress sends nothing:', () {
    late GatedStore store;
    late NetCache slow;

    void slowCache() {
      NetImage.debugOverride = null;
      store = GatedStore();
      slow = NetCache(
        store: store,
        client: images.network,
        clock: images.clock.now,
        logLevel: LogLevel.none,
      );
      addTearDown(slow.close);
    }

    /// Starts `clearAuthorized` on [slow], held while it lists the
    /// entries of its store, until the test lets the store go.
    Future<Future<int>> heldCall(WidgetTester tester) async {
      store.gate = Completer<void>();
      final signingOut = NetImage.clearAuthorized(cache: slow);
      await load(tester);
      return signingOut;
    }

    // The moments at which the response of such a load came, before it
    // was decided that the load sends nothing: stored during the call,
    // or still on its way when the call ended.
    for (final phase in ['stored', 'no headers yet', 'body', 'commit']) {
      for (final direct in [false, true]) {
        testWidgets('started after the cache removed its responses, by '
            '${direct ? 'a listener of the provider' : 'a widget'} '
            '(the response would be: $phase)', (tester) async {
          slowCache();
          final responseOfOther = Completer<void>();
          final body = StreamController<List<int>>();
          images.network.on(url, (request) {
            final user = request.headers['authorization'];
            sent.add(user);
            return FakeResponse(
              200,
              body: user == 'Bearer a' ? ofA : ofB,
              headers: png,
            );
          });
          images.network.on(other, (request) async {
            final user = request.headers['authorization'];
            sentOther.add(user);
            if (user != 'Bearer a') {
              return FakeResponse(200, body: ofB, headers: png);
            }
            if (phase == 'no headers yet') await responseOfOther.future;
            return FakeResponse(
              200,
              body: phase == 'body' ? body.stream : ofA,
              headers: png,
            );
          });
          Widget screen({required bool both, Key? key}) => app(
            Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                NetImage(
                  url,
                  cache: slow,
                  headersBuilder: tokenHeaders,
                  resize: NetImageResize.none,
                ),
                if (both)
                  NetImage(
                    other,
                    key: key,
                    cache: slow,
                    headersBuilder: tokenHeaders,
                    resize: NetImageResize.none,
                  ),
              ],
            ),
          );
          await tester.pumpWidget(screen(both: false));
          await load(tester);
          await tester.pumpAndSettle();
          expect(widths(tester), [8]);
          await completed(tester, slow.flush());
          // Held once the cache has removed its responses of authorized
          // requests: at the second listing, that of the removal by key.
          final heldAt = store.listed + 2;
          store
            ..gateAt = heldAt
            ..gate = Completer<void>();
          try {
            // await NetImage.clearAuthorized(...); token = ...;
            final signingOut = NetImage.clearAuthorized(cache: slow).then((_) {
              token = 'Bearer b';
            });
            await listedTimes(tester, store, heldAt);
            expect(store.listed, heldAt);
            if (phase == 'commit') store.writing = Completer<void>();
            Direct? listener;
            if (direct) {
              listener = Direct(
                NetImageProvider(
                  other,
                  cache: slow,
                  headersBuilder: tokenHeaders,
                ),
              );
              addTearDown(listener.close);
            } else {
              await tester.pumpWidget(
                screen(both: true, key: const ValueKey('during')),
              );
            }
            await load(tester);
            if (phase == 'body') {
              body.add(ofA.sublist(0, ofA.length ~/ 2));
              await load(tester);
            }
            // No request with the credentials of the user who signs out.
            expect(sentOther, isEmpty);
            store.gate!.complete();
            await completed(tester, signingOut);
            if (phase == 'no headers yet') responseOfOther.complete();
            if (phase == 'body') {
              body.add(ofA.sublist(ofA.length ~/ 2));
              unawaited(body.close());
            }
            if (phase == 'commit') store.writing!.complete();
            await load(tester);
            await tester.pumpAndSettle();
            if (listener != null) {
              expect(listener.errors, isEmpty);
              expect(listener.images, [1], reason: 'the empty image');
            }
            // The next user, with a screen of their own.
            await tester.pumpWidget(app(const SizedBox()));
            await tester.pump();
            await tester.pumpWidget(
              screen(both: true, key: const ValueKey('next')),
            );
            for (var i = 0; i < 2; i++) {
              await load(tester);
              await tester.pumpAndSettle();
            }
            expect(widths(tester), [16, 16]);
            expect(sentOther, ['Bearer b']);
          } finally {
            store.release();
            if (!responseOfOther.isCompleted) responseOfOther.complete();
            await load(tester);
          }
        });
      }
    }

    testWidgets('a widget with fixed headers of an authorized request '
        'shows its placeholder until the call ends, and does not load with '
        'those headers then (they may be those of the user who signs out): '
        'with the headers it gets afterwards', (tester) async {
      serve();
      slowCache();
      Widget image(String user) => NetImage(
        url,
        cache: slow,
        headers: {'authorization': user},
        placeholder: const Text('PLACEHOLDER'),
      );
      try {
        final signingOut = await heldCall(tester);
        await tester.pumpWidget(app(image('Bearer a')));
        await load(tester);
        await tester.pump(const Duration(milliseconds: 200));
        expect(sent, isEmpty);
        expect(widths(tester), isEmpty);
        expect(find.text('PLACEHOLDER'), findsOneWidget);
        store.gate!.complete();
        await completed(tester, signingOut);
        await load(tester);
        await tester.pumpAndSettle();
        expect(sent, isEmpty);
        expect(widths(tester), isEmpty);
        expect(find.text('PLACEHOLDER'), findsOneWidget);
        await tester.pumpWidget(app(image('Bearer b')));
        await load(tester);
        await tester.pumpAndSettle();
        expect(sent, ['Bearer b']);
        expect(widths(tester), [16]);
      } finally {
        store.release();
        await load(tester);
      }
    });

    testWidgets('the thumbnail of a widget', (tester) async {
      serve();
      slowCache();
      try {
        final signingOut = await heldCall(tester);
        await tester.pumpWidget(
          app(
            NetImage(
              url,
              thumbnailUrl: other,
              cache: slow,
              headersBuilder: tokenHeaders,
            ),
          ),
        );
        await load(tester);
        await tester.pumpAndSettle();
        expect(sent, isEmpty);
        expect(sentOther, isEmpty);
        token = 'Bearer b';
        store.gate!.complete();
        await completed(tester, signingOut);
        await load(tester);
        await tester.pumpAndSettle();
        expect(sent, ['Bearer b']);
        expect(sentOther, ['Bearer b']);
      } finally {
        store.release();
        await load(tester);
      }
    });

    testWidgets('NetImage.precache returns false, when the call has ended', (
      tester,
    ) async {
      serve();
      slowCache();
      await tester.pumpWidget(app(const SizedBox()));
      try {
        final signingOut = await heldCall(tester);
        bool? precached;
        final precaching = NetImage.precache(
          tester.element(find.byType(SizedBox)),
          url,
          headers: const {'authorization': 'Bearer a'},
          cache: slow,
        ).then((ok) => precached = ok);
        await load(tester);
        expect(sent, isEmpty);
        expect(precached, isNull);
        store.gate!.complete();
        await completed(tester, signingOut);
        await completed(tester, precaching);
        expect(precached, isFalse);
        expect(sent, isEmpty);
      } finally {
        store.release();
        await load(tester);
      }
    });

    for (final again in ['NetImage.retryAll', 'NetImage.refresh']) {
      testWidgets('a widget that is loaded again during the call '
          '($again), and was not known to load with credentials', (
        tester,
      ) async {
        slowCache();
        var fail = again == 'NetImage.retryAll';
        // Not stored, so that each load is a request.
        const notStored = {
          'cache-control': 'no-store',
          'content-type': 'image/png',
        };
        images.network.on(url, (request) {
          sent.add(request.headers['authorization']);
          return FakeResponse(
            200,
            body: fail ? 'no image'.codeUnits : ofB,
            headers: notStored,
          );
        });
        // No credentials so far: the widget is not told at the call.
        String? user;
        await tester.pumpWidget(
          app(
            NetImage(
              url,
              cache: slow,
              headersBuilder: () async => {'authorization': ?user},
              errorBuilder: (context, error, retry) => const Text('ERROR'),
            ),
          ),
        );
        await load(tester);
        await tester.pumpAndSettle();
        expect(sent, [null]);
        expect(find.text('ERROR'), fail ? findsOneWidget : findsNothing);
        fail = false;
        try {
          final signingOut = await heldCall(tester);
          user = 'Bearer a';
          if (again == 'NetImage.retryAll') {
            NetImage.retryAll();
          } else {
            unawaited(NetImage.refresh(url, cache: slow));
          }
          await load(tester);
          await tester.pumpAndSettle();
          // Nothing is sent during the call.
          expect(sent, [null]);
          user = 'Bearer b';
          store.gate!.complete();
          await completed(tester, signingOut);
          await load(tester);
          await tester.pumpAndSettle();
          expect(sent, [null, 'Bearer b']);
          expect(widths(tester), [16]);
        } finally {
          store.release();
          await load(tester);
        }
      });
    }

    testWidgets('a widget whose headersBuilder returns no credentials '
        'waits as well, and loads once the call has ended', (tester) async {
      serve();
      slowCache();
      try {
        final signingOut = await heldCall(tester);
        var built = 0;
        await tester.pumpWidget(
          app(
            NetImage(
              url,
              cache: slow,
              headersBuilder: () async {
                built++;
                return const {};
              },
            ),
          ),
        );
        await load(tester);
        await tester.pumpAndSettle();
        // The builder is not asked during the call.
        expect(built, 0);
        expect(sent, isEmpty);
        store.gate!.complete();
        await completed(tester, signingOut);
        await load(tester);
        await tester.pumpAndSettle();
        expect(built, 1);
        expect(sent, [null]);
        expect(widths(tester), [16]);
      } finally {
        store.release();
        await load(tester);
      }
    });

    for (final (name, headers) in [
      ('no headers and no headersBuilder', null),
      ('fixed headers without credentials', {'accept': 'image/png'}),
    ]) {
      testWidgets('an image with $name loads during the call, once its '
          'cache has removed the responses', (tester) async {
        serve();
        slowCache();
        try {
          // The call is held while it lists the entries, then while it
          // writes the removal.
          store.flushing = Completer<void>();
          final signingOut = await heldCall(tester);
          await tester.pumpWidget(
            app(NetImage(url, cache: slow, headers: headers)),
          );
          await load(tester);
          await tester.pumpAndSettle();
          // Its cache reads nothing before the removal has ended (see the
          // Signing out section of the net_cache README).
          expect(sent, isEmpty);
          expect(widths(tester), isEmpty);
          store.gate!.complete();
          await load(tester);
          await tester.pumpAndSettle();
          expect(sent, [null]);
          expect(widths(tester), [16]);
          store.flushing!.complete();
          await completed(tester, signingOut);
          await load(tester);
          await tester.pumpAndSettle();
          // Not loaded again.
          expect(sent, [null]);
          expect(widths(tester), [16]);
        } finally {
          store.release();
          await load(tester);
        }
      });
    }

    testWidgets('a listener of the provider: its builder and its cache '
        'are never asked, also after the call', (tester) async {
      serve();
      slowCache();
      try {
        final signingOut = await heldCall(tester);
        var built = 0;
        final listener = Direct(
          NetImageProvider(
            url,
            cache: slow,
            headersBuilder: () async {
              built++;
              return {'authorization': token};
            },
          ),
        );
        addTearDown(listener.close);
        await load(tester);
        final asked = store.reads;
        expect(listener.images, isEmpty);
        store.gate!.complete();
        await completed(tester, signingOut);
        await load(tester);
        expect(listener.errors, isEmpty);
        expect(listener.images, [1], reason: 'the empty image');
        expect(built, 0);
        expect(store.reads, asked);
        expect(sent, isEmpty);
      } finally {
        store.release();
        await load(tester);
      }
    });

    testWidgets('with two sign-outs in progress, the load waits for the '
        'end of both', (tester) async {
      serve();
      // A second call that has not ended.
      NetImageRegistry.signOutStarted();
      var held = true;
      void end() {
        if (held) NetImageRegistry.signOutEnded();
        held = false;
      }

      addTearDown(end);
      final listener = Direct(
        const NetImageProvider(url, headers: {'authorization': 'Bearer a'}),
      );
      addTearDown(listener.close);
      await load(tester);
      // One call ends: the other one is still in progress.
      await completed(tester, NetImage.clearAuthorized());
      await load(tester);
      expect(listener.images, isEmpty);
      expect(sent, isEmpty);
      end();
      await load(tester);
      expect(listener.errors, isEmpty);
      expect(listener.images, [1], reason: 'the empty image');
      expect(sent, isEmpty);
    });

    testWidgets('when the call fails, a provider wrapped in ResizeImage '
        'that waited: the empty image is not kept in the ImageCache', (
      tester,
    ) async {
      serve();
      // clearAll clears the first default cache, slowly, and fails at the
      // second one, which is closed.
      slowCache();
      final closed = NetCache(logLevel: LogLevel.none);
      await completed(tester, closed.close());
      NetImageGlobals.diskCache = slow;
      NetImageGlobals.memoryCache = closed;
      addTearDown(NetImageGlobals.reset);
      store.clearing = Completer<void>();
      try {
        Object? thrown;
        final clearing = NetImage.clearAll().then(
          (_) {},
          onError: (Object error) {
            thrown = error;
          },
        );
        await load(tester);
        ImageProvider wrapped(String user) => ResizeImage(
          NetImageProvider(url, headers: {'authorization': user}),
          width: 4,
        );
        final listener = Direct(wrapped('Bearer a'));
        addTearDown(listener.close);
        await load(tester);
        store.clearing!.complete();
        await completed(tester, clearing);
        expect(thrown, isStateError);
        await load(tester);
        expect(listener.images, [1], reason: 'the empty image');
        // The ImageCache was emptied at the end of the call that failed
        // too: the next listener starts a load of its own.
        final next = Direct(wrapped('Bearer b'));
        addTearDown(next.close);
        await load(tester);
        expect(next.images, [4], reason: 'the image of the next user');
        expect(sent, ['Bearer b']);
      } finally {
        store.release();
        await load(tester);
      }
    });

    testWidgets('when telling a widget fails, the sign-out still ends: a '
        'load that waited ends, and later loads are not held up', (
      tester,
    ) async {
      serve();
      final key = NetCache.keyOf(url);
      final failing = FailingClient(images.cache, key);
      NetImageRegistry.attach(failing, key);
      addTearDown(() {
        NetImageRegistry.detach(failing, key, images.cache);
        // Should the test fail, the tests after it are not left waiting.
        while (NetImageRegistry.signingOut) {
          NetImageRegistry.signOutEnded();
        }
      });
      NetImageRegistry.markAuthorized(key);
      Object? thrown;
      await completed(
        tester,
        NetImage.clearAuthorized().then(
          (_) {},
          onError: (Object error) {
            thrown = error;
          },
        ),
      );
      expect(thrown, isStateError);
      expect(failing.told, 2, reason: 'at the call and at its end');
      expect(NetImageRegistry.signingOut, isFalse);
      final later = Direct(
        const NetImageProvider(other, headers: {'authorization': 'Bearer b'}),
      );
      addTearDown(later.close);
      await load(tester);
      expect(later.images, [16]);
    });

    // NetImage.prefetch is the one entrance with headers that is not a
    // load: it follows the same rule.
    testWidgets('NetImage.prefetch with the headers of an authorized '
        'request sends nothing, and returns false when the call has '
        'ended', (tester) async {
      serve();
      slowCache();
      try {
        final signingOut = await heldCall(tester);
        bool? prefetched;
        final prefetching = NetImage.prefetch(
          url,
          headers: const {'authorization': 'Bearer a'},
          cache: slow,
        ).then((ok) => prefetched = ok);
        await load(tester);
        expect(sent, isEmpty);
        expect(prefetched, isNull);
        store.gate!.complete();
        await completed(tester, signingOut);
        await completed(tester, prefetching);
        expect(prefetched, isFalse);
        expect(sent, isEmpty);
        expect(await completed(tester, slow.count()), 0);
      } finally {
        store.release();
        await load(tester);
      }
    });

    for (final (moment, listing) in [
      ('right after the call starts', 1),
      ('after the cache removed its responses', 2),
    ]) {
      testWidgets('NetImage.prefetch with the headers of an authorized '
          'request, called $moment: nothing is stored for the next user', (
        tester,
      ) async {
        serve();
        slowCache();
        Widget first() => NetImage(
          url,
          cache: slow,
          headersBuilder: tokenHeaders,
          resize: NetImageResize.none,
        );
        await tester.pumpWidget(app(first()));
        await load(tester);
        await tester.pumpAndSettle();
        expect(widths(tester), [8]);
        await completed(tester, slow.flush());
        final heldAt = store.listed + listing;
        store
          ..gateAt = heldAt
          ..gate = Completer<void>();
        try {
          // await NetImage.clearAuthorized(...); token = ...;
          final signingOut = NetImage.clearAuthorized(cache: slow).then((_) {
            token = 'Bearer b';
          });
          await listedTimes(tester, store, heldAt);
          expect(store.listed, heldAt);
          final prefetching = NetImage.prefetch(
            other,
            headers: const {'authorization': 'Bearer a'},
            cache: slow,
          );
          await load(tester);
          // No request with the credentials of the user who signs out.
          expect(sentOther, isEmpty);
          store.gate!.complete();
          await completed(tester, signingOut);
          expect(await completed(tester, prefetching), isFalse);
          await load(tester);
          await tester.pumpAndSettle();
          // The next user, with a screen of their own.
          await tester.pumpWidget(app(const SizedBox()));
          await tester.pump();
          await tester.pumpWidget(
            app(
              Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  first(),
                  NetImage(
                    other,
                    cache: slow,
                    headersBuilder: tokenHeaders,
                    resize: NetImageResize.none,
                  ),
                ],
              ),
            ),
          );
          for (var i = 0; i < 2; i++) {
            await load(tester);
            await tester.pumpAndSettle();
          }
          expect(widths(tester), [16, 16]);
          expect(sentOther, ['Bearer b']);
        } finally {
          store.release();
          await load(tester);
        }
      });
    }

    for (final (name, headers) in [
      ('no headers', null),
      ('headers without credentials', {'accept': 'image/png'}),
    ]) {
      testWidgets('NetImage.prefetch with $name sends its request during '
          'the call, once its cache has removed the responses, and returns '
          'true', (tester) async {
        serve();
        slowCache();
        try {
          store.flushing = Completer<void>();
          final signingOut = await heldCall(tester);
          bool? prefetched;
          final prefetching = NetImage.prefetch(
            url,
            headers: headers,
            cache: slow,
          ).then((ok) => prefetched = ok);
          await load(tester);
          expect(sent, isEmpty);
          store.gate!.complete();
          await load(tester);
          expect(sent, [null]);
          await completed(tester, prefetching);
          expect(prefetched, isTrue);
          store.flushing!.complete();
          await completed(tester, signingOut);
          expect(sent, [null]);
        } finally {
          store.release();
          await load(tester);
        }
      });
    }

    testWidgets('NetImage.prefetch: when the call fails, it returns false '
        'all the same, with no request', (tester) async {
      serve();
      slowCache();
      final closed = NetCache(logLevel: LogLevel.none);
      await completed(tester, closed.close());
      NetImageGlobals.diskCache = slow;
      NetImageGlobals.memoryCache = closed;
      addTearDown(NetImageGlobals.reset);
      store.clearing = Completer<void>();
      try {
        Object? thrown;
        final clearing = NetImage.clearAll().then(
          (_) {},
          onError: (Object error) {
            thrown = error;
          },
        );
        await load(tester);
        bool? prefetched;
        final prefetching = NetImage.prefetch(
          url,
          headers: const {'authorization': 'Bearer a'},
        ).then((ok) => prefetched = ok);
        await load(tester);
        expect(sent, isEmpty);
        expect(prefetched, isNull);
        store.clearing!.complete();
        await completed(tester, clearing);
        expect(thrown, isStateError);
        await completed(tester, prefetching);
        expect(prefetched, isFalse);
        expect(sent, isEmpty);
      } finally {
        store.release();
        await load(tester);
      }
    });

    testWidgets('NetImage.prefetch: with two sign-outs in progress, it '
        'waits for the end of both', (tester) async {
      serve();
      // A second call that has not ended.
      NetImageRegistry.signOutStarted();
      var held = true;
      void end() {
        if (held) NetImageRegistry.signOutEnded();
        held = false;
      }

      addTearDown(end);
      bool? prefetched;
      final prefetching = NetImage.prefetch(
        url,
        headers: const {'authorization': 'Bearer a'},
      ).then((ok) => prefetched = ok);
      await load(tester);
      // One call ends: the other one is still in progress.
      await completed(tester, NetImage.clearAuthorized());
      await load(tester);
      expect(prefetched, isNull);
      expect(sent, isEmpty);
      end();
      await completed(tester, prefetching);
      expect(prefetched, isFalse);
      expect(sent, isEmpty);
    });

    for (final arrives in ['during the call', 'after the call']) {
      testWidgets('NetImage.prefetch with the headers of an authorized '
          'request, called before the sign-out, whose response comes '
          '$arrives: not stored, and it returns false', (tester) async {
        final response = Completer<void>();
        serve(responseOfA: response.future);
        slowCache();
        bool? prefetched;
        final prefetching = NetImage.prefetch(
          url,
          headers: const {'authorization': 'Bearer a'},
          cache: slow,
        ).then((ok) => prefetched = ok);
        await load(tester);
        expect(sent, ['Bearer a']);
        try {
          final signingOut = await heldCall(tester);
          if (arrives == 'during the call') {
            response.complete();
            await completed(tester, prefetching);
            expect(prefetched, isFalse);
          }
          store.gate!.complete();
          await completed(tester, signingOut);
          if (!response.isCompleted) response.complete();
          await completed(tester, prefetching);
          expect(prefetched, isFalse);
          expect(await completed(tester, slow.count()), 0);
        } finally {
          store.release();
          await load(tester);
        }
      });
    }

    testWidgets('NetImage.prefetch with no headers, called before the '
        'sign-out, whose response comes after it: true, as before', (
      tester,
    ) async {
      final response = Completer<void>();
      images.network.on(url, (request) async {
        sent.add(request.headers['authorization']);
        await response.future;
        return FakeResponse(200, body: ofB, headers: png);
      });
      slowCache();
      bool? prefetched;
      final prefetching = NetImage.prefetch(
        url,
        cache: slow,
      ).then((ok) => prefetched = ok);
      await load(tester);
      expect(sent, [null]);
      await completed(tester, NetImage.clearAuthorized(cache: slow));
      response.complete();
      await completed(tester, prefetching);
      expect(prefetched, isTrue);
      expect(await completed(tester, slow.count()), 1);
    });

    testWidgets('NetImage.prefetch with a cache that keeps no responses of '
        'authorized requests, and no sign-out: true, as before', (
      tester,
    ) async {
      serve();
      NetImage.debugOverride = null;
      final none = NetCache(
        store: MemoryStore(),
        client: images.network,
        clock: images.clock.now,
        logLevel: LogLevel.none,
        storeAuthorizedResponses: AuthorizedStorage.none,
      );
      addTearDown(none.close);
      expect(
        await completed(
          tester,
          NetImage.prefetch(
            url,
            headers: const {'authorization': 'Bearer a'},
            cache: none,
          ),
        ),
        isTrue,
      );
      expect(sent, ['Bearer a']);
      expect(await completed(tester, none.count()), 0);
    });

    testWidgets('NetImage.prefetch with the headers of an authorized '
        'request and no sign-out returns true, as before', (tester) async {
      serve();
      slowCache();
      expect(
        await completed(
          tester,
          NetImage.prefetch(
            url,
            headers: const {'authorization': 'Bearer a'},
            cache: slow,
          ),
        ),
        isTrue,
      );
      expect(sent, ['Bearer a']);
      expect(await completed(tester, slow.count()), 1);
    });

    testWidgets('when the call fails, the load ends in the same way: the '
        'empty image, and no request', (tester) async {
      serve();
      // clearAll clears the first default cache, slowly, and fails at the
      // second one, which is closed.
      slowCache();
      final closed = NetCache(logLevel: LogLevel.none);
      await completed(tester, closed.close());
      NetImageGlobals.diskCache = slow;
      NetImageGlobals.memoryCache = closed;
      addTearDown(NetImageGlobals.reset);
      store.clearing = Completer<void>();
      try {
        Object? thrown;
        final clearing = NetImage.clearAll().then(
          (_) {},
          onError: (Object error) {
            thrown = error;
          },
        );
        await load(tester);
        final listener = Direct(
          const NetImageProvider(url, headers: {'authorization': 'Bearer a'}),
        );
        addTearDown(listener.close);
        await load(tester);
        expect(sent, isEmpty);
        expect(listener.images, isEmpty);
        store.clearing!.complete();
        await completed(tester, clearing);
        expect(thrown, isStateError);
        await load(tester);
        expect(listener.errors, isEmpty);
        expect(listener.images, [1], reason: 'the empty image');
        expect(sent, isEmpty);
      } finally {
        store.release();
        await load(tester);
      }
    });
  });

  testWidgets('a widget that showed the image of an authorized request '
      'before, and shows one without credentials now (the image of the URL '
      'before is gone), is left alone by a sign-out', (tester) async {
    serve();
    Widget screen({required bool second}) => app(
      second
          ? const NetImage(other, keepOldImageOnUrlChange: true)
          : NetImage(
              url,
              headersBuilder: tokenHeaders,
              keepOldImageOnUrlChange: true,
            ),
    );
    await tester.pumpWidget(screen(second: false));
    await load(tester);
    await tester.pumpAndSettle();
    await tester.pumpWidget(screen(second: true));
    await load(tester);
    await tester.pumpAndSettle();
    // The image of the URL before is no longer under the new one.
    await tester.pump(const Duration(seconds: 2));
    expect(widths(tester), [16]);
    expect(sentOther, [null]);
    // As a call that has not ended: nothing is loaded again yet.
    var held = true;
    void end() {
      if (held) NetImageRegistry.signOutEnded();
      held = false;
    }

    NetImageRegistry.signOutStarted();
    addTearDown(end);
    await completed(tester, NetImage.clearAuthorized());
    await tester.pump();
    expect(widths(tester), [16]);
    end();
    await load(tester);
    await tester.pumpAndSettle();
    expect(widths(tester), [16]);
    expect(sentOther, [null]);
  });

  testWidgets('after a sign-out, a widget that stops listening to its old '
      'load leaves the newer load of the same image in the ImageCache', (
    tester,
  ) async {
    final response = Completer<void>();
    var requests = 0;
    images.network.on(url, (request) async {
      requests++;
      await response.future;
      return FakeResponse(200, body: ofB, headers: png);
    });
    Widget screen({required bool a, required bool b}) => app(
      Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (a)
            const NetImage(
              url,
              key: ValueKey('a'),
              resize: NetImageResize.none,
            ),
          if (b)
            const NetImage(
              url,
              key: ValueKey('b'),
              resize: NetImageResize.none,
            ),
        ],
      ),
    );
    // An image without credentials is loading: the sign-out empties the
    // ImageCache, and the load goes on for its widget.
    await tester.pumpWidget(screen(a: true, b: false));
    await tester.pump();
    await completed(tester, NetImage.clearAuthorized());
    // A second widget of the same image: a new load, tracked by the
    // ImageCache.
    await tester.pumpWidget(screen(a: true, b: true));
    await tester.pump();
    final cache = PaintingBinding.instance.imageCache;
    expect(cache.pendingImageCount, 1);
    // The first widget goes: it does not evict the load of the second.
    await tester.pumpWidget(screen(a: false, b: true));
    await tester.pump();
    expect(cache.pendingImageCount, 1);
    response.complete();
    await load(tester);
    await tester.pumpAndSettle();
    expect(widths(tester), [16]);
    expect(cache.currentSize, 1);
    expect(cache.liveImageCount, 1);
    expect(requests, 1);
  });

  group('a widget that waits after a sign-out does not load when its '
      'dependencies change, or on a hot reload:', () {
    Widget host(Widget child, {double devicePixelRatio = 1}) => Directionality(
      textDirection: TextDirection.ltr,
      child: MediaQuery(
        data: MediaQueryData(
          size: const Size(400, 800),
          devicePixelRatio: devicePixelRatio,
        ),
        child: Center(child: child),
      ),
    );

    // A widget with no headers and no headersBuilder, which shows the
    // stored response of an authorized request: it waits as the others
    // do, and its load would not wait for the end of the sign-out (it
    // sends no credentials). While the cache has not removed the response
    // yet, a load would show the image of the user who signs out again.
    for (final change in ['the device pixel ratio changes', 'a hot reload']) {
      testWidgets('during the call, $change: a widget without headers '
          'does not show the stored image of the user who signs out '
          'again', (tester) async {
        serve();
        NetImage.debugOverride = null;
        final store = GatedStore();
        final slow = NetCache(
          store: store,
          client: images.network,
          clock: images.clock.now,
          logLevel: LogLevel.none,
        );
        addTearDown(slow.close);
        await tester.runAsync(
          () => slow.getBytes(
            Uri.parse(url),
            headers: {'authorization': 'Bearer a'},
          ),
        );
        await completed(tester, slow.flush());
        await tester.pumpWidget(host(NetImage(url, cache: slow)));
        await load(tester);
        await tester.pumpAndSettle();
        expect(widths(tester), [8]);
        expect(sent, ['Bearer a']);
        store.gate = Completer<void>();
        // Whatever happens, the store is let go before the test ends: a
        // cache that waits for it cannot be closed.
        try {
          final signingOut = NetImage.clearAuthorized(cache: slow);
          await load(tester);
          expect(widths(tester), isEmpty);
          if (change == 'a hot reload') {
            unawaited(tester.binding.reassembleApplication());
            await tester.pump();
          } else {
            await tester.pumpWidget(
              host(NetImage(url, cache: slow), devicePixelRatio: 2),
            );
          }
          await load(tester);
          await tester.pump(const Duration(milliseconds: 200));
          await load(tester);
          // The response is still stored: nothing reads it for the
          // widget.
          expect(widths(tester), isEmpty);
          expect(PaintingBinding.instance.imageCache.pendingImageCount, 0);
          expect(PaintingBinding.instance.imageCache.liveImageCount, 0);
          store.gate!.complete();
          expect(await completed(tester, signingOut), 1);
          await load(tester);
          await tester.pumpAndSettle();
          // Loaded again once the call has ended, with no credentials.
          expect(sent, ['Bearer a', null]);
          expect(widths(tester), [16]);
        } finally {
          store.release();
          await load(tester);
        }
      });
    }

    testWidgets('during the call, a widget without headers that waits is '
        'given another URL: it loads that one once the call has ended', (
      tester,
    ) async {
      serve();
      NetImage.debugOverride = null;
      final store = GatedStore();
      final slow = NetCache(
        store: store,
        client: images.network,
        clock: images.clock.now,
        logLevel: LogLevel.none,
      );
      addTearDown(slow.close);
      await tester.runAsync(
        () => slow.getBytes(
          Uri.parse(url),
          headers: {'authorization': 'Bearer a'},
        ),
      );
      await completed(tester, slow.flush());
      await tester.pumpWidget(host(NetImage(url, cache: slow)));
      await load(tester);
      await tester.pumpAndSettle();
      expect(widths(tester), [8]);
      store.gate = Completer<void>();
      // Whatever happens, the store is let go before the test ends: a
      // cache that waits for it cannot be closed.
      try {
        final signingOut = NetImage.clearAuthorized(cache: slow);
        await load(tester);
        expect(widths(tester), isEmpty);
        await tester.pumpWidget(host(NetImage(other, cache: slow)));
        await load(tester);
        await tester.pump(const Duration(milliseconds: 200));
        await load(tester);
        // Not loaded by the change of the widget: by the reload that
        // follows the sign-out, with the widget of that moment.
        expect(sentOther, isEmpty);
        expect(widths(tester), isEmpty);
        store.gate!.complete();
        await completed(tester, signingOut);
        await load(tester);
        await tester.pumpAndSettle();
        expect(sent, ['Bearer a']);
        expect(sentOther, [null]);
        expect(widths(tester), [16]);
      } finally {
        store.release();
        await load(tester);
      }
    });

    testWidgets('a hot reload between the end of the call and the next '
        'frame, when the app has asked for the screen of the next user: a '
        'widget with fixed headers is not loaded with the headers it had', (
      tester,
    ) async {
      serve();
      var user = 'Bearer a';
      late StateSetter rebuild;
      await tester.pumpWidget(
        host(
          StatefulBuilder(
            builder: (context, setState) {
              rebuild = setState;
              return NetImage(url, headers: {'authorization': user});
            },
          ),
        ),
      );
      await load(tester);
      await tester.pumpAndSettle();
      expect(widths(tester), [8]);
      // await NetImage.clearAuthorized(); setState(...): with no frame in
      // between.
      var ended = false;
      unawaited(
        NetImage.clearAuthorized().then((_) {
          ended = true;
          rebuild(() => user = 'Bearer b');
        }),
      );
      for (var i = 0; !ended && i < 200; i++) {
        await tester.idle();
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      }
      expect(ended, isTrue);
      expect(sent, ['Bearer a']);
      // The hot reload comes before that frame.
      unawaited(tester.binding.reassembleApplication());
      await load(tester);
      await tester.pumpAndSettle();
      expect(sent, ['Bearer a', 'Bearer b']);
      expect(widths(tester), [16]);
    });
  });

  group('fixed headers with credentials of before a sign-out:', () {
    String item(int i) => 'https://example.com/list/$i.png';

    testWidgets('a widget whose load a fast scroll deferred before the '
        'call shows its errorBuilder after it, and loads nothing', (
      tester,
    ) async {
      var afterCall = false;
      final sentBefore = <int>{};
      final sentAfter = <int>{};
      final builtBefore = <int>{};
      final errors = <NetImageLoadException>[];
      final controller = ScrollController();
      addTearDown(controller.dispose);
      for (var i = 0; i < 200; i++) {
        images.network.on(item(i), (request) async {
          final user = request.headers['authorization'];
          if (user == 'Bearer a') (afterCall ? sentAfter : sentBefore).add(i);
          return FakeResponse(200, body: ofA, headers: png);
        });
      }
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: MediaQuery(
            data: const MediaQueryData(size: Size(400, 800)),
            child: ListView.builder(
              controller: controller,
              itemCount: 200,
              itemExtent: 50,
              itemBuilder: (context, i) {
                if (!afterCall) builtBefore.add(i);
                return NetImage(
                  item(i),
                  key: ValueKey(i),
                  width: 50,
                  height: 50,
                  headers: const {'authorization': 'Bearer a'},
                  onError: errors.add,
                  errorBuilder: (context, error, retry) =>
                      Text('HELD', textDirection: TextDirection.ltr),
                );
              },
            ),
          ),
        ),
      );
      controller.jumpTo(8000);
      await load(tester);
      await tester.pumpAndSettle();
      builtBefore.clear();
      sentBefore.clear();
      // A fast fling toward the end: the items built meanwhile defer
      // their loads (they are not told by the sign-out: nothing of theirs
      // was requested yet).
      await tester.fling(find.byType(ListView), const Offset(0, -600), 30000);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      final deferred = builtBefore.difference(sentBefore);
      expect(deferred, isNotEmpty);
      afterCall = true;
      await completed(tester, NetImage.clearAuthorized());
      await tester.pumpAndSettle();
      await load(tester);
      await tester.pumpAndSettle();
      expect(sentAfter.intersection(builtBefore), isEmpty);
      final shown = [
        for (final i in deferred)
          if (find.byKey(ValueKey(i)).evaluate().isNotEmpty) i,
      ];
      expect(shown, isNotEmpty);
      for (final i in shown) {
        expect(
          find.descendant(
            of: find.byKey(ValueKey(i)),
            matching: find.text('HELD'),
          ),
          findsOneWidget,
          reason: 'item $i',
        );
      }
      expect(errors, isEmpty);
    });

    testWidgets('a load that a fast scroll deferred before the call does '
        'not start after it, and the next user gets none of those images', (
      tester,
    ) async {
      var afterCall = false;
      final sentAfter = <int>{};
      final builtBefore = <int>{};
      final controller = ScrollController();
      addTearDown(controller.dispose);
      for (var i = 0; i < 200; i++) {
        images.network.on(item(i), (request) async {
          final user = request.headers['authorization'];
          if (afterCall && user == 'Bearer a') sentAfter.add(i);
          return FakeResponse(
            200,
            body: user == 'Bearer a' ? ofA : ofB,
            headers: png,
          );
        });
      }
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: MediaQuery(
            data: const MediaQueryData(size: Size(400, 800)),
            child: ListView.builder(
              controller: controller,
              itemCount: 200,
              itemExtent: 50,
              itemBuilder: (context, i) {
                if (!afterCall) builtBefore.add(i);
                return NetImage(
                  item(i),
                  width: 50,
                  height: 50,
                  headers: const {'authorization': 'Bearer a'},
                );
              },
            ),
          ),
        ),
      );
      // The user who signs out saw every image once: each is stored.
      for (var offset = 0.0; offset <= 9200; offset += 400) {
        controller.jumpTo(offset);
        await load(tester);
      }
      controller.jumpTo(8000);
      await load(tester);
      await tester.pumpAndSettle();
      // Nothing decoded is kept (after a memory warning, say): the items
      // built during the fast scroll defer their loads.
      PaintingBinding.instance.imageCache
        ..clear()
        ..clearLiveImages();
      builtBefore.clear();
      await tester.fling(find.byType(ListView), const Offset(0, -600), 30000);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      expect(builtBefore, isNotEmpty);
      afterCall = true;
      await completed(tester, NetImage.clearAuthorized());
      await tester.pumpAndSettle();
      await load(tester);
      await tester.pumpAndSettle();
      expect(sentAfter.intersection(builtBefore), isEmpty);
      // The next user, on a screen of their own.
      await tester.pumpWidget(const SizedBox());
      for (final i in builtBefore) {
        await tester.pumpWidget(
          app(
            NetImage(
              item(i),
              key: ValueKey(i),
              width: 50,
              height: 50,
              headers: const {'authorization': 'Bearer b'},
            ),
          ),
        );
        await load(tester);
        expect(widths(tester), [16], reason: 'item $i');
      }
    });

    group('a clear of their cache that the app makes:', () {
      late NetCache own;
      setUp(() {
        NetImage.debugOverride = null;
        own = NetCache(
          store: MemoryStore(),
          client: images.network,
          logLevel: LogLevel.none,
        );
        addTearDown(own.close);
      });

      for (final clear in ['clearAuthorized', 'clear']) {
        testWidgets('$clear: they load nothing after it; those of the next '
            'user load', (tester) async {
          serve();
          var user = 'Bearer a';
          late StateSetter rebuild;
          await tester.pumpWidget(
            app(
              StatefulBuilder(
                builder: (context, setState) {
                  rebuild = setState;
                  return NetImage(
                    url,
                    cache: own,
                    headers: {'authorization': user},
                  );
                },
              ),
            ),
          );
          await load(tester);
          await tester.pumpAndSettle();
          expect(sent, ['Bearer a']);
          await completed(
            tester,
            clear == 'clear' ? own.clear() : own.clearAuthorized(),
          );
          await load(tester);
          await tester.pumpAndSettle();
          expect(sent, ['Bearer a']);
          rebuild(() => user = 'Bearer b');
          await load(tester);
          await tester.pumpAndSettle();
          expect(sent, ['Bearer a', 'Bearer b']);
          expect(widths(tester), [16]);
        });
      }
    });
  });
}

/// A displayed image whose `signedOut` fails.
final class FailingClient implements NetImageClient {
  FailingClient(this.imageCache, this.imageKey);

  @override
  final NetCache imageCache;
  @override
  final String imageKey;

  /// How many times it was told that the user signed out.
  var told = 0;

  @override
  Iterable<String> get otherKeys => const [];
  @override
  bool get autoUpdate => false;
  @override
  CacheInfo? get shownInfo => null;
  @override
  bool get hasError => false;
  @override
  void reload({bool revalidate = false, bool keepShown = true}) {}
  @override
  void signedOut() {
    told++;
    throw StateError('A widget that fails.');
  }

  @override
  void reloadAfterSignOut() {}
}

final class FailingCodec implements ui.Codec {
  FailingCodec(this.inner, this.frame, this.decoding);
  final ui.Codec inner;
  final Future<void> frame;
  final Completer<void> decoding;

  @override
  int get frameCount => inner.frameCount;
  @override
  int get repetitionCount => inner.repetitionCount;
  @override
  Future<ui.FrameInfo> getNextFrame() async {
    if (!decoding.isCompleted) decoding.complete();
    await frame;
    throw StateError('The frame is damaged.');
  }

  @override
  void dispose() => inner.dispose();
}
