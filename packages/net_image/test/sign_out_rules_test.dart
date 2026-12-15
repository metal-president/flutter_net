// What a sign-out promises for the images, as a table: each way in which
// an image of the user before came to be kept, each sign-out
// (`NetImage.clearAuthorized`, `NetImage.clearAll`) and each way in which
// the next user looks at the same URL. Once the call has returned, the
// next user gets its own image, no request is sent with the credentials
// of the user before, and neither the cache nor Flutter's ImageCache
// keeps the image of the user before.
//
// What other tests hold: what starts while the call is in progress, a
// call that fails, and the ways a load can end around it
// (sign_out_test.dart, sign_out_cases_test.dart).
import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:net_image/net_image.dart';
import 'package:net_image/src/registry.dart';
import 'package:net_image/testing.dart';

const _url = 'https://example.com/a.png';
const _a = 'Bearer a';
const _b = 'Bearer b';

/// A test that fails until [work]: skipped meanwhile
/// (`flutter test --run-skipped` runs it). No test is left with it when
/// the version is published.
String _pending(String work) => 'Fails until $work';

/// Lets the fake network, the cache and the image decoder finish: until
/// [done] (by default, until each image widget shows an image), for at
/// least 5 rounds and at most 300. In real time, because the decoder of
/// Flutter works outside the fake clock of the test: a slow machine takes
/// more rounds, and a check that comes after a load that did not finish
/// fails, rather than passes.
Future<void> _load(WidgetTester tester, {bool Function()? done}) async {
  final finished =
      done ?? () => _widths(tester).every((width) => width != null);
  for (var i = 0; i < 300 && (i < 5 || !finished()); i++) {
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
  }
  await tester.pumpAndSettle();
}

/// [future], once it completed: pumps frames and lets real time pass
/// meanwhile, 10 ms at a time, for 3 seconds at most. In real time, for
/// the reason that [_load] tells (a precache waits for the decoder): a
/// slow machine takes more rounds.
Future<T> _completed<T>(WidgetTester tester, Future<T> future) async {
  var done = false;
  future.whenComplete(() => done = true).ignore();
  for (var i = 0; !done && i < 300; i++) {
    await tester.pump(Duration.zero);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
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
/// user before, 16 for one of the next user.
List<int?> _widths(WidgetTester tester) => [
  for (final element in find.byType(RawImage).evaluate())
    (element.widget as RawImage).image?.width,
];

void main() {
  const png = {'cache-control': 'max-age=3600', 'content-type': 'image/png'};
  final ofA = FakeNetImage.solidPng(8, 8);
  final ofB = FakeNetImage.solidPng(16, 16);
  late FakeNetImage images;
  late List<String?> sent;
  late String token;
  Future<Map<String, String>> tokenHeaders() async => {'authorization': token};

  setUp(() {
    images = FakeNetImage();
    NetImage.debugOverride = images;
    NetImageRegistry.takeAuthorized();
    NetImageRegistry.debugRequestedWithCredentials.clear();
    sent = [];
    token = _a;
    images.network.on(_url, (request) {
      final user = request.headers['authorization'];
      sent.add(user);
      return FakeResponse(200, body: user == _a ? ofA : ofB, headers: png);
    });
  });

  tearDown(() {
    NetImage.debugOverride = null;
    NetImage.resetConfiguration();
  });

  Widget withBuilder() => _app(NetImage(_url, headersBuilder: tokenHeaders));

  // How the image of the user before came to be kept. Each leaves a widget
  // that shows it.
  final origins = <String, Future<void> Function(WidgetTester tester)>{
    'a widget whose headersBuilder gave the credentials': (tester) async {
      await tester.pumpWidget(withBuilder());
      await _load(tester);
    },
    'a widget with the credentials in its headers': (tester) async {
      await tester.pumpWidget(
        _app(NetImage(_url, headers: const {'authorization': _a})),
      );
      await _load(tester);
    },
    'NetImage.prefetch with the credentials': (tester) async {
      expect(
        await _completed(
          tester,
          NetImage.prefetch(_url, headers: {'authorization': _a}),
        ),
        isTrue,
      );
      await tester.pumpWidget(withBuilder());
      await _load(tester);
    },
    'NetImage.precache with the credentials': (tester) async {
      await tester.pumpWidget(_app(const SizedBox()));
      expect(
        await _completed(
          tester,
          NetImage.precache(
            tester.element(find.byType(SizedBox)),
            _url,
            headers: {'authorization': _a},
          ),
        ),
        isTrue,
      );
      await tester.pumpWidget(withBuilder());
      await _load(tester);
    },
    'NetImage.put, for a widget that sends credentials': (tester) async {
      await _completed(
        tester,
        NetImage.put(
          _url,
          ofA,
          freshFor: const Duration(hours: 1),
          contentType: 'image/png',
        ),
      );
      await tester.pumpWidget(withBuilder());
      await _load(tester);
      expect(sent, isEmpty);
    },
  };

  final signOuts = <String, Future<void> Function()>{
    'clearAuthorized': NetImage.clearAuthorized,
    'clearAll': NetImage.clearAll,
  };

  for (final MapEntry(key: origin, value: keep) in origins.entries) {
    testWidgets('$origin, without a sign-out: the cache and the ImageCache '
        'keep the image, and a widget that the next user builds shows '
        'it', (tester) async {
      await keep(tester);
      expect(_widths(tester), [8]);
      final imageCache = PaintingBinding.instance.imageCache;
      // (Two for precache: the one it made, and the widget's.)
      expect(imageCache.currentSize, greaterThan(0));
      final stored = await _completed(
        tester,
        images.cache.get(Uri.parse(_url), policy: CachePolicy.cacheOnly),
      );
      expect(stored.statusCode, 200);
      await tester.pumpWidget(_app(const SizedBox()));
      sent.clear();
      token = _b;
      await tester.pumpWidget(withBuilder());
      await _load(tester);
      expect(_widths(tester), [8]);
      expect(sent, isEmpty);
    });

    for (final MapEntry(key: name, value: signOut) in signOuts.entries) {
      // What does not hold today: an image that `put` stored is not
      // marked, and `clearAuthorized` leaves it.
      final skip =
          origin.startsWith('NetImage.put') && name == 'clearAuthorized'
          ? _pending('the images of put are removed at a sign-out')
          : null;

      /// The image of the user before is kept and shown; the app replaces
      /// the credentials and signs out.
      Future<void> signedOut(
        WidgetTester tester, {
        required bool widgetStays,
      }) async {
        await keep(tester);
        expect(_widths(tester), [8]);
        sent.clear();
        token = _b;
        if (!widgetStays) {
          await tester.pumpWidget(_app(const SizedBox()));
        } else if (origin == 'a widget with the credentials in its headers') {
          // Credentials in the headers of a widget are replaced by the
          // app, before the call like the others: a request with those
          // of the user before, from the call on, is one of the next
          // user for the cache.
          await tester.pumpWidget(withBuilder());
        }
        await _completed(tester, signOut());
      }

      void expectNothingOfA() {
        expect(sent, isNot(contains(_a)));
      }

      group('$origin, then $name:', skip: skip, () {
        testWidgets('the cache and the ImageCache keep '
            'nothing of the user before once the call has returned', (
          tester,
        ) async {
          await signedOut(tester, widgetStays: false);
          final stored = await _completed(
            tester,
            images.cache.get(Uri.parse(_url), policy: CachePolicy.cacheOnly),
          );
          expect(stored.statusCode, 504);
          final imageCache = PaintingBinding.instance.imageCache;
          expect(imageCache.currentSize, 0);
          expect(imageCache.liveImageCount, 0);
          expectNothingOfA();
        });

        testWidgets('a widget that the next user builds '
            'afterwards shows the image of the next user', (tester) async {
          await signedOut(tester, widgetStays: false);
          await tester.pumpWidget(withBuilder());
          await _load(tester);
          expect(_widths(tester), [16]);
          expect(sent, [_b]);
        });

        testWidgets('the widget that stays shows the '
            'image of the next user', (tester) async {
          await signedOut(tester, widgetStays: true);
          await _load(tester, done: () => _widths(tester).contains(16));
          expect(_widths(tester), [16]);
          expectNothingOfA();
        });

        testWidgets('a provider of the next user gets '
            'the image of the next user', (tester) async {
          await signedOut(tester, widgetStays: false);
          final widths = <int>[];
          final errors = <Object>[];
          final stream = const NetImageProvider(
            _url,
            headers: {'authorization': _b},
          ).resolve(ImageConfiguration.empty);
          final listener = ImageStreamListener((info, _) {
            widths.add(info.image.width);
            info.dispose();
          }, onError: (error, _) => errors.add(error));
          stream.addListener(listener);
          await _load(
            tester,
            done: () => widths.isNotEmpty || errors.isNotEmpty,
          );
          stream.removeListener(listener);
          expect(errors, isEmpty);
          expect(widths, [16]);
          expect(sent, [_b]);
        });
      });
    }
  }
}
