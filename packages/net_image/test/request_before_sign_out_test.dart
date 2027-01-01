// A load of an image that is still waiting for the server when a user signs
// out, and whose URL has the image of the next user by the time the server
// confirms the stored one: it does not give the image of the next user. (A
// widget that is still there loads the image of the user now.) And a load of
// the next user while it waits: it does not get the image of the user before.
import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:net_cache/net_cache.dart' show NetCacheCancelledException;
import 'package:net_image/net_image.dart';
import 'package:net_image/testing.dart';

const _url = 'https://example.com/me/avatar.png';

/// The sizes of the images of each user. The empty image is neither.
const _sizes = {'a': 8, 'b': 16};

/// What a load ended with.
enum _Got { imageOfA, imageOfB, emptyImage, cancelled }

/// Tells what [got], an image or an error, is: by the size of the image and
/// by its first pixel.
Future<_Got> _whatIs(WidgetTester tester, Object got) async {
  if (got is NetImageCancelledException) return _Got.cancelled;
  final image = got as ui.Image;
  final alpha = (await tester.runAsync(image.toByteData))!.getUint8(3);
  return switch ((image.width, image.height, alpha)) {
    (8, 8, 255) => _Got.imageOfA,
    (16, 16, 255) => _Got.imageOfB,
    (1, 1, 0) => _Got.emptyImage,
    final other => fail('Neither of them: $other'),
  };
}

/// Pumps until [condition] holds (200 turns at most).
Future<void> _until(WidgetTester tester, bool Function() condition) async {
  for (var i = 0; !condition() && i < 200; i++) {
    await tester.pump(Duration.zero);
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  }
  expect(condition(), isTrue);
}

/// Waits for [future] while the test's fake clock runs.
Future<T> _completed<T>(WidgetTester tester, Future<T> future) async {
  var done = false;
  future.whenComplete(() => done = true).ignore();
  await _until(tester, () => done);
  return future;
}

/// A server of images that knows the user by a header, or by [user] when
/// the client adds the credentials. It answers the first request that comes
/// once [hold] was called when [release] is.
final class _Server {
  _Server({required this.clientAdds}) {
    cache = NetCache(
      logLevel: LogLevel.none,
      isAuthorized: (headers) =>
          clientAdds || headers.containsKey('authorization'),
      conditionalRequests: true,
      client: FakeNetwork(
        fallback: (request) async {
          final asker = clientAdds ? user : request.headers['authorization'];
          requests.add(asker);
          if (_holds) {
            _holds = false;
            _held.complete();
            await _released.future;
          }
          final headers = {
            'cache-control': 'max-age=0',
            'content-type': 'image/png',
            'etag': '"$asker"',
          };
          if (request.headers['if-none-match'] == '"$asker"') {
            return FakeResponse(304, headers: headers);
          }
          final size = _sizes[asker]!;
          return FakeResponse(
            200,
            body: FakeNetImage.solidPng(size, size),
            headers: headers,
          );
        },
      ),
    );
  }

  final bool clientAdds;
  late final NetCache cache;
  var user = 'a';
  final requests = <String?>[];
  var _holds = false;
  final _held = Completer<void>();
  final _released = Completer<void>();

  void hold() => _holds = true;
  Future<void> get held => _held.future;
  void release() => _released.complete();

  Map<String, String>? headersOf(String user) =>
      clientAdds ? null : {'authorization': user};

  Future<void> read(String user) async {
    await cache.get(Uri.parse(_url), headers: headersOf(user));
    await cache.flush();
  }

  /// Loads the image for [user]. The list gets the image or the error.
  List<Object> load(String user) {
    final got = <Object>[];
    NetImageProvider(_url, headers: headersOf(user), cache: cache)
        .resolve(ImageConfiguration.empty)
        .addListener(
          ImageStreamListener(
            (image, _) => got.add(image.image),
            onError: (error, _) => got.add(error),
          ),
        );
    return got;
  }
}

void main() {
  tearDown(() => imageCache.clear());

  final signOuts = <String, Future<void> Function(NetCache cache)>{
    'NetImage.clearAuthorized': (cache) =>
        NetImage.clearAuthorized(cache: cache),
    'NetImage.clearAll': (cache) => NetImage.clearAll(cache: cache),
    'clearAuthorized of the cache': (cache) => cache.clearAuthorized(),
    'clear of the cache': (cache) => cache.clear(),
  };

  for (final MapEntry(key: how, value: signOut) in signOuts.entries) {
    for (final clientAdds in [false, true]) {
      final where = clientAdds ? 'of the client' : 'in a header';
      testWidgets('$how: a load of the user before, with the credentials '
          '$where', (tester) async {
        final server = _Server(clientAdds: clientAdds);
        addTearDown(server.cache.close);
        await _completed(tester, server.read('a'));
        server.hold();
        final got = server.load('a');
        await _completed(tester, server.held);

        await _completed(tester, signOut(server.cache));
        server.user = 'b';
        await _completed(tester, server.read('b'));
        server.release();
        await _until(tester, () => got.isNotEmpty);

        // Cancelled, or the empty image that a load of before a sign-out
        // ends with.
        expect(
          await _whatIs(tester, got.single),
          clientAdds ? _Got.cancelled : _Got.emptyImage,
        );
        expect(server.requests, ['a', 'a', 'b']);
      });

      for (final prefetch in [false, true]) {
        testWidgets('$how: a load of the next user, during a '
            '${prefetch ? 'prefetch' : 'load'} of the user before, with the '
            'credentials $where', (tester) async {
          final server = _Server(clientAdds: clientAdds)..hold();
          addTearDown(server.cache.close);
          if (prefetch) {
            NetImage.prefetch(
              _url,
              headers: server.headersOf('a'),
              cache: server.cache,
            ).ignore();
          } else {
            server.load('a');
          }
          await _completed(tester, server.held);

          await _completed(tester, signOut(server.cache));
          server.user = 'b';
          final got = server.load('b');
          await _until(tester, () => got.isNotEmpty);
          expect(await _whatIs(tester, got.single), _Got.imageOfB);
          expect(server.requests, ['a', 'b']);

          server.release();
          await _completed(tester, server.cache.flush());
          imageCache.clear();
          final later = server.load('b');
          await _until(tester, () => later.isNotEmpty);
          expect(await _whatIs(tester, later.single), _Got.imageOfB);
        });
      }
    }
  }

  for (final MapEntry(key: how, value: signOut) in signOuts.entries) {
    testWidgets('$how: a widget of the user before, with the credentials of '
        'the client, shows the image of the user now', (tester) async {
      final server = _Server(clientAdds: true);
      addTearDown(server.cache.close);
      await _completed(tester, server.read('a'));
      server.hold();
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: NetImage(
            _url,
            cache: server.cache,
            resize: NetImageResize.none,
            errorBuilder: (context, error, retry) => const Text('error'),
          ),
        ),
      );
      await _completed(tester, server.held);
      server.user = 'b';
      await _completed(tester, signOut(server.cache));
      server.release();

      ui.Image? shown() => find
          .byType(RawImage)
          .evaluate()
          .map((image) => (image.widget as RawImage).image)
          .nonNulls
          .firstOrNull;
      bool failed() => find.text('error').evaluate().isNotEmpty;
      await _until(tester, () => failed() || shown() != null);
      // The others tell the widget, which loads again.
      expect(failed(), how == 'clearAuthorized of the cache');
      if (failed()) {
        expect(shown(), isNull);
        NetImage.retryAll();
      }
      await _until(tester, () => shown() != null);
      expect(await _whatIs(tester, shown()!), _Got.imageOfB);
      expect(failed(), isFalse);
      await tester.pumpWidget(const SizedBox());
    });
  }

  for (final MapEntry(key: how, value: signOut) in signOuts.entries) {
    for (final clientAdds in [false, true]) {
      testWidgets('$how, which nothing waits for: what is loaded right after '
          'the call, with the credentials '
          '${clientAdds ? 'of the client' : 'in a header'}', (tester) async {
        final server = _Server(clientAdds: clientAdds);
        addTearDown(server.cache.close);
        await _completed(tester, server.read('a'));
        server.user = 'b';
        final ended = signOut(server.cache);
        final cache = server.cache;
        // The widget shows its image. A request with the cache itself can end:
        // the call signs out in steps.
        final inSteps = !how.contains('of the cache');
        List<Future<Object>> ask() => [
          for (final response in [
            cache.get(Uri.parse(_url), headers: server.headersOf('b')),
            cache.get(Uri.parse('$_url?2'), headers: server.headersOf('b')),
            cache.get(
              Uri.parse(_url),
              headersBuilder: () async {
                await Future<void>.delayed(Duration.zero);
                return {...?server.headersOf('b')};
              },
            ),
          ])
            response.then<Object>(
              (response) => switch (response.headers['etag']) {
                '"b"' => response.bodyBytes,
                final other => 'the headers of $other',
              },
              onError: (Object error) => error,
            ),
        ];
        final asked = ask();
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: NetImage(
              _url,
              headers: server.headersOf('b'),
              cache: cache,
              resize: NetImageResize.none,
            ),
          ),
        );
        final ofB = equals(FakeNetImage.solidPng(16, 16));
        expect(
          await _completed(tester, asked.wait),
          everyElement(
            inSteps ? anyOf(ofB, isA<NetCacheCancelledException>()) : ofB,
          ),
        );
        await _completed(tester, ended);
        expect(await _completed(tester, ask().wait), everyElement(ofB));
        ui.Image? shown() => find
            .byType(RawImage)
            .evaluate()
            .map((image) => (image.widget as RawImage).image)
            .nonNulls
            .firstOrNull;
        await _until(tester, () => shown() != null);
        expect(await _whatIs(tester, shown()!), _Got.imageOfB);
        await tester.pumpWidget(const SizedBox());
      });
    }
  }

  testWidgets('a load goes on at a removeWhere of everything', (tester) async {
    final server = _Server(clientAdds: true);
    addTearDown(server.cache.close);
    await _completed(tester, server.read('a'));
    server.hold();
    final got = server.load('a');
    await _completed(tester, server.held);
    await _completed(tester, server.cache.removeWhere((_) => true));
    server.release();
    await _until(tester, () => got.isNotEmpty);
    expect(await _whatIs(tester, got.single), _Got.imageOfA);
  });
}
