// What the next user is shown while the screen of the user who signed out is
// still there, and its image still loads: never that image, also when the
// requests of both users are the same. The HTTP client adds the credentials
// by itself, for an app that tells its cache with isAuthorized that its
// requests are authorized. (net_cache: sign_out_shared_fetch_test.dart.)
import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:net_image/net_image.dart';
import 'package:net_image/src/registry.dart';
import 'package:net_image/testing.dart';

const _url = 'https://example.com/a.png';

/// The widths of the images of the user who signs out and of the next one.
const _ofFirst = 8;
const _ofNext = 16;

/// How an app loads an image.
enum _Way {
  netImage('NetImage'),
  precacheImage('precacheImage'),
  imageStream('an ImageStream'),
  prefetch('NetImage.prefetch');

  const _Way(this.label);
  final String label;
}

/// Where the load of the user who signs out is at the call.
enum _State {
  response('that waits for its response'),
  body('that waits for the rest of its body'),
  shown('that shows its image');

  const _State(this.label);
  final String label;
}

/// Lets the fake network, the cache and the real image decoder go on.
Future<void> _load(WidgetTester tester) async {
  for (var i = 0; i < 5; i++) {
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
  }
  await tester.pump();
}

/// A screen with [images].
Widget _app(List<Widget> images) => Directionality(
  textDirection: TextDirection.ltr,
  child: Column(children: images),
);

List<int> _widths(WidgetTester tester) => [
  for (final element in find.byType(RawImage).evaluate())
    ?(element.widget as RawImage).image?.width,
];

void main() {
  final first = FakeNetImage.solidPng(_ofFirst, _ofFirst);
  final next = FakeNetImage.solidPng(_ofNext, _ofNext);

  // The fake clock of these tests would not run the timers that the cache
  // starts between two steps of its work.
  setUp(runCacheWorkWithoutTimers);
  tearDown(runCacheWorkWithTimers);

  tearDown(() {
    imageCache
      ..clear()
      ..clearLiveImages();
    NetImageRegistry.takeAuthorized();
    NetImageRegistry.debugRequestedWithCredentials.clear();
    NetImage.resetConfiguration();
  });

  void check(_Way way, _Way nextWay, _State state, {required bool all}) {
    testWidgets('${all ? 'clearAll' : 'clearAuthorized'}: the next user gets '
        'their image with ${nextWay.label}, after ${way.label} of the user '
        'before ${state.label}', (tester) async {
      final network = FakeNetwork();
      final cache = NetCache(client: network, isAuthorized: (_) => true);
      NetImage.defaultCache = cache;
      final answer = Completer<void>();
      var signedOut = false;
      network.on(_url, (_) async {
        final body = signedOut ? next : first;
        final waits = !signedOut;
        if (waits && state == _State.response) await answer.future;
        Stream<List<int>> parts() async* {
          yield body.sublist(0, 20);
          if (waits && state == _State.body) await answer.future;
          yield body.sublist(20);
        }

        return FakeResponse(
          200,
          body: parts(),
          headers: {
            'cache-control': 'max-age=3600',
            'content-type': 'image/png',
          },
        );
      });

      // What listeners of a provider got after the call.
      final got = <int>[];
      final streams = <(ImageStream, ImageStreamListener)>[];
      final others = <Future<void>>[];
      Future<Widget> start(_Way way, String key) async {
        switch (way) {
          case _Way.netImage:
            return NetImage(_url, key: ValueKey(key));
          case _Way.precacheImage:
            final context = tester.element(find.byType(Column));
            others.add(
              precacheImage(
                const NetImageProvider(_url),
                context,
                onError: (_, _) {},
              ),
            );
          case _Way.imageStream:
            final stream = const NetImageProvider(_url)
                .resolve(ImageConfiguration.empty);
            final listener = ImageStreamListener((info, _) {
              if (signedOut) got.add(info.image.width);
              info.dispose();
            }, onError: (_, _) {});
            stream.addListener(listener);
            streams.add((stream, listener));
          case _Way.prefetch:
            others.add(NetImage.prefetch(_url).then((_) {}));
        }
        return SizedBox(key: ValueKey(key));
      }

      await tester.pumpWidget(_app(const []));
      final screen = [await start(way, 'first')];
      await tester.pumpWidget(_app(screen));
      await _load(tester);
      expect(network.count(_url), 1);
      if (state == _State.shown) expect(_widths(tester), [_ofFirst]);

      // The user signs out, and another signs in. The first screen stays.
      signedOut = true;
      var returned = false;
      final call = all ? NetImage.clearAll() : NetImage.clearAuthorized();
      call.whenComplete(() => returned = true).ignore();
      for (var i = 0; !returned; i++) {
        expect(i, lessThan(200), reason: 'the call does not return');
        await _load(tester);
        expect(_widths(tester), isNot(contains(_ofFirst)));
      }
      await call;
      screen.add(await start(nextWay, 'next'));
      await tester.pumpWidget(_app(screen));
      for (var i = 0; i < 4; i++) {
        if (i == 2 && !answer.isCompleted) answer.complete();
        await _load(tester);
        expect(_widths(tester), isNot(contains(_ofFirst)));
        expect(got, isNot(contains(_ofFirst)));
      }
      if (nextWay == _Way.imageStream) expect(got, contains(_ofNext));

      // And a screen that comes after that.
      screen.add(const NetImage(_url, key: ValueKey('last')));
      await tester.pumpWidget(_app(screen));
      await _load(tester);
      await tester.pumpAndSettle();
      final widths = _widths(tester);
      expect(widths, isNotEmpty);
      expect(widths, everyElement(_ofNext));

      for (final (stream, listener) in streams) {
        stream.removeListener(listener);
      }
      await tester.pumpWidget(const SizedBox());
      var ended = false;
      Future.wait([...others, cache.close()])
          .whenComplete(() => ended = true)
          .ignore();
      for (var i = 0; !ended; i++) {
        expect(i, lessThan(200), reason: 'a load or the close does not end');
        await _load(tester);
      }
    });
  }

  for (final all in [false, true]) {
    for (final nextWay in _Way.values) {
      for (final way in _Way.values) {
        check(way, nextWay, _State.response, all: all);
      }
      check(_Way.netImage, nextWay, _State.body, all: all);
      check(_Way.netImage, nextWay, _State.shown, all: all);
    }
  }
}
