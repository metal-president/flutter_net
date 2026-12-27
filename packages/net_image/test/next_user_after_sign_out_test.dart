// A widget of the next user that comes while an image of the user who
// signed out loads again without credentials (its widget is still on
// screen after the sign-out, and the app cleared the credentials first,
// so that its headersBuilder returns none) does not join that load: it
// loads with its own headers, and is not given the 401 of a request that
// sent none. What is shared otherwise stays shared.
import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:net_image/net_image.dart';
import 'package:net_image/src/registry.dart';
import 'package:net_image/testing.dart';

const url = 'https://example.com/me/avatar.png';

/// Lets the fake network, the cache and the real image decoder finish.
Future<void> load(WidgetTester tester) async {
  for (var i = 0; i < 5; i++) {
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
  }
  await tester.pump();
}

/// Waits for [future] while the test's fake clock runs.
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

/// Pumps until [condition] holds (200 turns at most).
Future<void> until(WidgetTester tester, bool Function() condition) async {
  for (var i = 0; !condition() && i < 200; i++) {
    await tester.pump(Duration.zero);
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  }
  expect(condition(), isTrue);
}

/// The widgets in a column, so that the first one stays where it is
/// when another one is added after it.
Widget column(List<Widget> children) =>
    Column(mainAxisSize: MainAxisSize.min, children: children);

Widget app(Widget child) => Directionality(
  textDirection: TextDirection.ltr,
  child: MediaQuery(
    data: const MediaQueryData(size: Size(400, 800)),
    child: Center(child: child),
  ),
);

/// The widths of the images shown, in the order of the widgets.
List<int?> widths(WidgetTester tester) => [
  for (final element in find.byType(RawImage).evaluate())
    (element.widget as RawImage).image?.width,
];

/// Whether the two images shown come from one load (the `ImageCache`
/// gave both widgets the image of one completer).
bool fromOneLoad(WidgetTester tester) {
  final [first!, second!] = [
    for (final element in find.byType(RawImage).evaluate())
      (element.widget as RawImage).image,
  ];
  return first.isCloneOf(second);
}

void main() {
  const png = {'cache-control': 'max-age=3600', 'content-type': 'image/png'};
  final ofA = FakeNetImage.solidPng(8, 8);
  final ofB = FakeNetImage.solidPng(16, 16);
  late FakeNetImage images;

  /// The `Authorization` headers of the requests that were sent.
  late List<String?> sent;

  /// Completes the answer to a request without credentials: a 401.
  late Completer<void> unauthorized;

  /// The token of the user who is signed in, if any.
  String? token;
  Future<Map<String, String>> tokenHeaders() async => {'authorization': ?token};

  /// The errors that the widgets of the test reported.
  late List<NetImageLoadException> errors;

  setUp(() {
    images = FakeNetImage();
    NetImage.debugOverride = images;
    NetImageRegistry.takeAuthorized();
    NetImageRegistry.debugRequestedWithCredentials.clear();
    sent = [];
    errors = [];
    token = 'Bearer a';
    unauthorized = Completer<void>();
    images.network.on(url, (request) async {
      final user = request.headers['authorization'];
      sent.add(user);
      if (user == null) {
        await unauthorized.future;
        return FakeResponse(401, body: 'Sign in first');
      }
      return FakeResponse(
        200,
        body: user == 'Bearer a' ? ofA : ofB,
        headers: png,
      );
    });
  });

  tearDown(() {
    NetImage.debugOverride = null;
    NetImage.resetConfiguration();
  });

  // (A size of their own: the key in the ImageCache, which holds the
  // decoded size, is the same wherever they are.)
  NetImage avatar(String key) => NetImage(
    url,
    key: ValueKey(key),
    headersBuilder: tokenHeaders,
    resize: NetImageResize.none,
    onError: errors.add,
  );

  NetImage public(String key) => NetImage(
    url,
    key: ValueKey(key),
    resize: NetImageResize.none,
    onError: errors.add,
  );

  /// User A is shown their image, signs out (the credentials cleared
  /// first), and the widget of their screen, still there, loads again
  /// without credentials: that request waits for its 401.
  Future<void> signedOutWhileShown(WidgetTester tester) async {
    await tester.pumpWidget(app(avatar('a')));
    await load(tester);
    expect(widths(tester), [8]);
    token = null;
    await completed(tester, NetImage.clearAuthorized());
    await until(tester, () => sent.length == 2);
    expect(sent, ['Bearer a', null]);
  }

  testWidgets('a widget of the next user that comes meanwhile loads with its '
      'own headers, and does not get the 401', (tester) async {
    await signedOutWhileShown(tester);
    // The next user signs in, and the app shows their screen.
    token = 'Bearer b';
    await tester.pumpWidget(app(avatar('b')));
    await load(tester);
    unauthorized.complete();
    await load(tester);
    await tester.pumpAndSettle();
    expect(widths(tester), [16]);
    expect(sent, ['Bearer a', null, 'Bearer b']);
    expect(errors, isEmpty);
  });

  testWidgets('a listener of a provider of the next user that comes while '
      'a provider loads without credentials loads with its own headers', (
    tester,
  ) async {
    // A screen without a user (a sign-in screen) loads the image.
    token = null;
    final first = _Listen(NetImageProvider(url, headersBuilder: tokenHeaders));
    addTearDown(first.close);
    await until(tester, () => sent.length == 1);
    // The next user signs in.
    token = 'Bearer b';
    final second = _Listen(NetImageProvider(url, headersBuilder: tokenHeaders));
    addTearDown(second.close);
    await load(tester);
    unauthorized.complete();
    await load(tester);
    expect(second.widths, [16]);
    expect(second.errors, isEmpty);
    expect(first.widths, isEmpty);
    expect(first.errors, [isA<NetImageHttpStatusException>()]);
    expect(sent, [null, 'Bearer b']);
  });

  testWidgets('so does a widget of the next user with fixed headers', (
    tester,
  ) async {
    await signedOutWhileShown(tester);
    await tester.pumpWidget(
      app(
        NetImage(
          url,
          key: const ValueKey('b'),
          headers: const {'authorization': 'Bearer b'},
          resize: NetImageResize.none,
          onError: errors.add,
        ),
      ),
    );
    await load(tester);
    unauthorized.complete();
    await load(tester);
    await tester.pumpAndSettle();
    expect(widths(tester), [16]);
    expect(sent, ['Bearer a', null, 'Bearer b']);
    expect(errors, isEmpty);
  });

  for (final (name, cacheOff) in [
    ('with an ImageCache that keeps nothing', true),
    ('after the ImageCache was cleared meanwhile', false),
  ]) {
    testWidgets('so does a widget of the next user $name', (tester) async {
      final imageCache = PaintingBinding.instance.imageCache;
      final size = imageCache.maximumSize;
      if (cacheOff) imageCache.maximumSize = 0;
      addTearDown(() => imageCache.maximumSize = size);
      await signedOutWhileShown(tester);
      // (The load in progress is only tracked as live then.)
      if (!cacheOff) imageCache.clear();
      token = 'Bearer b';
      await tester.pumpWidget(app(avatar('b')));
      await load(tester);
      unauthorized.complete();
      await load(tester);
      await tester.pumpAndSettle();
      expect(widths(tester), [16]);
      expect(sent, ['Bearer a', null, 'Bearer b']);
      expect(errors, isEmpty);
    });
  }

  testWidgets('the widget that loads without credentials still gets its '
      '401', (tester) async {
    await signedOutWhileShown(tester);
    unauthorized.complete();
    await load(tester);
    await tester.pumpAndSettle();
    expect(widths(tester), isEmpty);
    expect(errors, [
      isA<NetImageHttpStatusException>().having(
        (e) => e.statusCode,
        'statusCode',
        401,
      ),
    ]);
  });

  testWidgets('widgets that may send credentials still share a load that '
      'sends them', (tester) async {
    final response = Completer<void>();
    images.network.on(url, (request) async {
      sent.add(request.headers['authorization']);
      await response.future;
      return FakeResponse(200, body: ofB, headers: png);
    });
    token = 'Bearer b';
    await tester.pumpWidget(app(column([avatar('1')])));
    await until(tester, () => sent.length == 1);
    await tester.pumpWidget(app(column([avatar('1'), avatar('2')])));
    await tester.pump();
    response.complete();
    await load(tester);
    await tester.pumpAndSettle();
    expect(widths(tester), [16, 16]);
    expect(fromOneLoad(tester), isTrue);
    expect(sent, ['Bearer b']);
  });

  testWidgets('a widget without headers still shares a load whose builder '
      'returned no credentials', (tester) async {
    final response = Completer<void>();
    images.network.on(url, (request) async {
      sent.add(request.headers['authorization']);
      await response.future;
      return FakeResponse(200, body: ofB, headers: png);
    });
    token = null;
    await tester.pumpWidget(app(column([avatar('1')])));
    await until(tester, () => sent.length == 1);
    await tester.pumpWidget(app(column([avatar('1'), public('2')])));
    await tester.pump();
    response.complete();
    await load(tester);
    await tester.pumpAndSettle();
    expect(widths(tester), [16, 16]);
    expect(fromOneLoad(tester), isTrue);
    expect(sent, [null]);
  });

  testWidgets('a widget that may send credentials still shares a load in '
      'progress of a widget without a builder', (tester) async {
    final response = Completer<void>();
    images.network.on(url, (request) async {
      sent.add(request.headers['authorization']);
      await response.future;
      return FakeResponse(200, body: ofB, headers: png);
    });
    token = 'Bearer b';
    await tester.pumpWidget(app(column([public('1')])));
    await until(tester, () => sent.length == 1);
    await tester.pumpWidget(app(column([public('1'), avatar('2')])));
    await tester.pump();
    response.complete();
    await load(tester);
    await tester.pumpAndSettle();
    expect(widths(tester), [16, 16]);
    expect(fromOneLoad(tester), isTrue);
    expect(sent, [null]);
  });

  testWidgets('a widget that may send credentials still shows the image that '
      'a load without credentials brought', (tester) async {
    images.network.on(url, (request) async {
      sent.add(request.headers['authorization']);
      return FakeResponse(200, body: ofB, headers: png);
    });
    token = null;
    await tester.pumpWidget(app(column([avatar('1')])));
    await load(tester);
    token = 'Bearer b';
    await tester.pumpWidget(app(column([avatar('1'), avatar('2')])));
    await load(tester);
    await tester.pumpAndSettle();
    expect(widths(tester), [16, 16]);
    expect(fromOneLoad(tester), isTrue);
    expect(sent, [null]);
  });
}

/// Listens to the stream of a provider used directly.
final class _Listen {
  _Listen(NetImageProvider provider) {
    stream = provider.resolve(ImageConfiguration.empty);
    listener = ImageStreamListener((info, _) {
      widths.add(info.image.width);
      info.dispose();
    }, onError: (error, _) => errors.add(error));
    stream.addListener(listener);
  }

  late final ImageStream stream;
  late final ImageStreamListener listener;
  final widths = <int>[];
  final errors = <Object>[];

  void close() => stream.removeListener(listener);
}
