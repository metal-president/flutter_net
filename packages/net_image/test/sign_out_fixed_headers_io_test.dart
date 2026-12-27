// The screen of a user whose `NetImage` widgets send that user's
// credentials is still on screen when the app signs out: after the
// sign-out, nothing is requested with those credentials, and the screen
// of the next user shows no image of the user who signed out, in no
// frame, also after the app starts again. The flows of the check by
// hand: (a) sign out, then the next user signs in; (b) after (a), the app
// starts again without a network; (c) the app ends right after the
// sign-out, and starts again without a network. Both forms: fixed
// `headers` and `headersBuilder`. Both orders of the sign-out: that of
// the README, and that of the README of 0.2.0 (the check by hand), which
// awaits `evict` and the app's own cache after `clearAuthorized()`.
// Without the hold of fixed headers of before a sign-out, the order of
// 0.2.0 fails with fixed headers; that of the README passes as well, as
// the screen changes right after the call.
@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:net_cache/io.dart';
import 'package:net_image/testing.dart';
import 'package:net_image/net_image.dart';
import 'package:net_image/src/global.dart';
import 'package:net_image/src/registry.dart';

const _base = 'https://example.com/u';
final _urls = [for (var n = 1; n <= 6; n++) '$_base/img/$n.png', _avatar];
const _avatar = '$_base/avatar.png';
const _me = '$_base/me';

/// The width of the images of each user.
const _widthOfA = 8;
const _widthOfB = 16;

final _ofA = FakeNetImage.solidPng(_widthOfA, _widthOfA, color: 0xffff0000);
final _ofB = FakeNetImage.solidPng(_widthOfB, _widthOfB, color: 0xff0000ff);

enum _Form { fixedHeaders, headersBuilder }

/// The order of the sign-out: [readme] (the credentials, `evict` and the
/// app's own cache, `NetImage.clearAuthorized()` last, then the screen),
/// or [readmeOf020] (the credentials, `NetImage.clearAuthorized()`, `evict`
/// awaited, the app's own cache, then the screen).
enum _Order { readme, readmeOf020 }

void main() {
  late Directory root;
  late Directory directory;
  late FakeNetwork server;
  // Each request: its path and its `authorization`, and whether the
  // sign-out had started.
  late List<({String path, String? user, bool afterSignOut})> received;
  late bool signingOut;
  late NetCache images;
  late NetCache api;
  late String? token;
  late GlobalKey<NavigatorState> navigator;

  setUp(() {
    NetImageRegistry.takeAuthorized();
    NetImageRegistry.debugRequestedWithCredentials.clear();
    root = Directory.systemTemp.createTempSync('net_image_fixed_headers');
    directory = Directory('${root.path}${Platform.pathSeparator}images');
    received = [];
    signingOut = false;
    token = null;
    navigator = GlobalKey<NavigatorState>();
    server = FakeNetwork(
      fallback: (request) async {
        final user = request.headers['authorization'];
        received.add((
          path: request.url.path,
          user: user,
          afterSignOut: signingOut,
        ));
        const headers = {'cache-control': 'max-age=3600'};
        final name = switch (user) {
          'Bearer user-a' => 'A',
          'Bearer user-b' => 'B',
          _ => null,
        };
        if (name == null) {
          return FakeResponse(
            401,
            headers: const {'cache-control': 'no-store'},
          );
        }
        if (request.url.path == '/u/me') {
          return FakeResponse(
            200,
            body: jsonEncode({'user': name}),
            headers: {...headers, 'content-type': 'application/json'},
          );
        }
        return FakeResponse(
          200,
          body: name == 'A' ? _ofA : _ofB,
          headers: {...headers, 'content-type': 'image/png'},
        );
      },
    );
  });

  tearDown(() async {
    await NetImageGlobals.reset();
    NetImage.resetConfiguration();
    try {
      root.deleteSync(recursive: true);
    } on FileSystemException {
      // Left for the system.
    }
  });

  NetCache openImages({required bool online}) {
    server.offline = !online;
    return NetCache(
      store: DiskStore(
        directory,
        maxBytes: 16 << 20,
        fallbackToMemory: false,
        logLevel: LogLevel.none,
      ),
      client: server,
      logLevel: LogLevel.none,
    );
  }

  /// The widths of the images that the screen of [user] shows now.
  List<int?> shownBy(WidgetTester tester, String user) => [
    for (final element
        in find
            .descendant(
              of: find.byKey(ValueKey('screen of $user')),
              matching: find.byType(RawImage),
            )
            .evaluate())
      (element.widget as RawImage).image?.width,
  ];

  /// Whether any frame so far showed an image of A on the screen of B.
  var aOnScreenOfB = false;
  void look(WidgetTester tester) {
    if (shownBy(tester, 'user-b').contains(_widthOfA)) aOnScreenOfB = true;
  }

  /// Pumps frames, with real time for the disk between them, and looks at
  /// each frame.
  Future<void> frames(WidgetTester tester, {int count = 300}) async {
    for (var i = 0; i < count; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      look(tester);
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 1)),
      );
    }
    await tester.pump();
    look(tester);
  }

  /// Pumps frames as [frames] does until the screen of [user] shows all
  /// its images with [width], for 2,000 frames at most: on a slow machine
  /// they can take longer than the frames that [frames] pumps. It does not
  /// fail when they do not come: the expect after it does.
  Future<void> shown(WidgetTester tester, String user, int width) async {
    for (var i = 0; i < 2000; i++) {
      final now = shownBy(tester, user);
      if (now.length == _urls.length && now.every((w) => w == width)) return;
      await tester.pump(const Duration(milliseconds: 16));
      look(tester);
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 1)),
      );
    }
  }

  /// Waits for [future], with frames and real time meanwhile.
  Future<T> completed<T>(WidgetTester tester, Future<T> future) async {
    var done = false;
    future.whenComplete(() => done = true).ignore();
    for (var i = 0; !done && i < 2000; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      look(tester);
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 1)),
      );
    }
    if (!done) fail('What the test waits for did not complete.');
    return future;
  }

  Route<void> page(Widget child) => PageRouteBuilder<void>(
    transitionDuration: const Duration(milliseconds: 300),
    reverseTransitionDuration: const Duration(milliseconds: 300),
    pageBuilder: (context, _, _) => Center(child: child),
  );

  Widget screenOf(String user, _Form form) => Column(
    key: ValueKey('screen of $user'),
    mainAxisSize: MainAxisSize.min,
    children: [
      for (final url in _urls)
        switch (form) {
          _Form.fixedHeaders => NetImage(
            url,
            headers: {'authorization': 'Bearer $user'},
          ),
          _Form.headersBuilder => NetImage(
            url,
            headersBuilder: () async => {
              if (token != null) 'authorization': 'Bearer $token',
            },
          ),
        },
    ],
  );

  Widget host() => Directionality(
    textDirection: TextDirection.ltr,
    child: MediaQuery(
      data: const MediaQueryData(size: Size(400, 800)),
      child: Navigator(
        key: navigator,
        onGenerateRoute: (_) => page(const SizedBox(key: ValueKey('sign-in'))),
      ),
    ),
  );

  /// Starts the app with the image cache on [directory], and the cache of
  /// the app's own requests in memory.
  Future<void> start(WidgetTester tester, {required bool online}) async {
    images = openImages(online: online);
    NetImage.defaultCache = images;
    api = NetCache(
      store: MemoryStore(),
      client: server,
      logLevel: LogLevel.none,
    );
    await tester.pumpWidget(host());
  }

  /// Ends the app: its caches are closed, and nothing that it kept in
  /// memory stays for the next start.
  Future<void> end(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    if (!images.isClosed) await completed(tester, images.close());
    if (!api.isClosed) await completed(tester, api.close());
    PaintingBinding.instance.imageCache
      ..clear()
      ..clearLiveImages();
    NetImageRegistry.takeAuthorized();
    NetImageRegistry.debugRequestedWithCredentials.clear();
  }

  Future<void> signIn(WidgetTester tester, String user, _Form form) async {
    token = user;
    unawaited(
      navigator.currentState!.pushAndRemoveUntil(
        page(screenOf(user, form)),
        (_) => false,
      ),
    );
    await frames(tester);
    final response = await completed(
      tester,
      api.get(Uri.parse(_me), headers: {'authorization': 'Bearer $user'}),
    );
    expect(jsonDecode(response.body), {'user': user == 'user-a' ? 'A' : 'B'});
  }

  /// The sign-out in [order].
  Future<void> signOut(_Order order) async {
    // 1. The credentials.
    token = null;
    switch (order) {
      case _Order.readme:
        // 2. An image that NetImage.put stored for the user who signs
        //    out, and the responses of the app's own cache. A widget with
        //    the credentials of that user may load the image again: the
        //    call that follows removes it.
        await NetImage.evict(_avatar);
        await api.clearAuthorized();
        // 3. The stored and decoded images of the user who signs out.
        //    Set right before the call: with no latency, the fake network
        //    records a request in the run in which it is sent, and the
        //    call tells the widgets before its first wait, which stops a
        //    load of the evict above that has not sent yet.
        signingOut = true;
        await NetImage.clearAuthorized();
      case _Order.readmeOf020:
        signingOut = true;
        await NetImage.clearAuthorized();
        await NetImage.evict(_avatar);
        await api.clearAuthorized();
    }
    // 4. The screen of the next user (the sign-in screen first).
    unawaited(
      navigator.currentState!.pushAndRemoveUntil(
        page(const SizedBox(key: ValueKey('sign-in'))),
        (_) => false,
      ),
    );
  }

  /// What the user who signed out left: the requests sent with that
  /// user's credentials after the sign-out started, and whether an image
  /// of that user was on the screen of the next user in a frame.
  List<String> leaks() => [
    for (final request in received)
      if (request.afterSignOut && request.user == 'Bearer user-a')
        'sent with the credentials of A after the sign-out: ${request.path}',
    if (aOnScreenOfB) 'an image of A on the screen of B',
  ];

  for (final order in _Order.values) {
    for (final form in _Form.values) {
      group('${order.name}, ${form.name}:', () {
        testWidgets('(a) the next user who signs in sees none of the images '
            'of the user who signed out, and nothing is sent with the '
            'credentials of that user after the sign-out', (tester) async {
          aOnScreenOfB = false;
          try {
            await start(tester, online: true);
            await signIn(tester, 'user-a', form);
            await shown(tester, 'user-a', _widthOfA);
            expect(shownBy(tester, 'user-a'), List.filled(7, _widthOfA));
            await completed(tester, signOut(order));
            await frames(tester);
            await signIn(tester, 'user-b', form);
            await frames(tester);
            await shown(tester, 'user-b', _widthOfB);
            expect(leaks(), isEmpty);
            expect(shownBy(tester, 'user-b'), List.filled(7, _widthOfB));
          } finally {
            await end(tester);
          }
        });

        testWidgets('(b) after (a), the app starts again without a network: '
            'the next user sees none of the images of the user who signed '
            'out', (tester) async {
          aOnScreenOfB = false;
          try {
            await start(tester, online: true);
            await signIn(tester, 'user-a', form);
            await shown(tester, 'user-a', _widthOfA);
            expect(shownBy(tester, 'user-a'), List.filled(7, _widthOfA));
            await completed(tester, signOut(order));
            await frames(tester);
            await signIn(tester, 'user-b', form);
            await frames(tester);
            // Stored for the next start.
            await shown(tester, 'user-b', _widthOfB);
            expect(shownBy(tester, 'user-b'), List.filled(7, _widthOfB));
            await end(tester);
            await start(tester, online: false);
            token = 'user-b';
            unawaited(
              navigator.currentState!.pushAndRemoveUntil(
                page(screenOf('user-b', form)),
                (_) => false,
              ),
            );
            await frames(tester);
            await shown(tester, 'user-b', _widthOfB);
            expect(leaks(), isEmpty);
            // What was stored for the next user.
            expect(shownBy(tester, 'user-b'), List.filled(7, _widthOfB));
          } finally {
            await end(tester);
          }
        });

        testWidgets('(c) the app ends right after the sign-out, and starts '
            'again without a network: the next user sees none of the images '
            'of the user who signed out', (tester) async {
          aOnScreenOfB = false;
          try {
            await start(tester, online: true);
            await signIn(tester, 'user-a', form);
            await shown(tester, 'user-a', _widthOfA);
            expect(shownBy(tester, 'user-a'), List.filled(7, _widthOfA));
            await completed(tester, signOut(order));
            // A few frames of the change of screen, then the app ends.
            await frames(tester, count: 3);
            await end(tester);
            await start(tester, online: false);
            token = 'user-b';
            unawaited(
              navigator.currentState!.pushAndRemoveUntil(
                page(screenOf('user-b', form)),
                (_) => false,
              ),
            );
            await frames(tester);
            expect(leaks(), isEmpty);
            expect(shownBy(tester, 'user-b'), isNot(contains(_widthOfA)));
          } finally {
            await end(tester);
          }
        });
      });
    }
  }
}
