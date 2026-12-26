// What happens to an image of an authorized request when the user signs
// out (`NetImage.clearAuthorized`), by the state of its load at that
// moment. The groups follow the list in the documentation of
// `SignOutWatch` (lib/src/provider.dart):
//
// 1. the headers are not built yet
// 2. the load waits for the response
// 3. it reads the body
// 4. it parses the body
// 5. it decodes its first frame
// 6. the image is shown
// 7. the image is kept in the ImageCache only
//
// In every state: the next user never gets the image of the user who
// signed out, and nothing of it stays in the ImageCache or among the
// parsed images. A load that ends for the sign-out gives its listeners an
// empty image (1 × 1) and no error; a `NetImage` loads again, after the
// frame that follows the sign-out.
import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:net_cache/net_cache.dart';
import 'package:net_image/net_image.dart';
import 'package:net_image/src/global.dart';
import 'package:net_image/src/registry.dart';
import 'package:net_image/testing.dart';

import 'animated_gif.dart';

const url = 'https://example.com/a.png';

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
  // Not for ever: a test that waits for what never comes fails.
  for (var i = 0; !done && i < 200; i++) {
    await tester.pump(Duration.zero);
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  }
  if (!done) fail('What the test waits for did not complete.');
  return future;
}

Widget app(Widget child, {double devicePixelRatio = 1}) => Directionality(
  textDirection: TextDirection.ltr,
  child: MediaQuery(
    data: MediaQueryData(
      size: const Size(400, 800),
      devicePixelRatio: devicePixelRatio,
    ),
    child: Center(child: child),
  ),
);

/// The widths of the images shown, in the order of the widgets.
List<int?> widths(WidgetTester tester) => [
  for (final element in find.byType(RawImage).evaluate())
    (element.widget as RawImage).image?.width,
];

/// A format for bodies that start with `TEST w`: a box of w × w pixels,
/// whose parsing waits for [gate] when it is set.
class GatedFormat extends NetImageFormat {
  Completer<void>? gate;
  final started = <Completer<void>>[];
  var parses = 0;
  final parsed = <GatedImage>[];

  /// Whether parsing fails, once [gate] is over.
  var fail = false;

  /// Called when a parsed image is rasterized.
  void Function()? onRaster;

  @override
  String get name => 'test';

  @override
  bool canDecode(String? contentType, Uint8List head, {Uri? url}) =>
      head.length >= 4 && latin1.decode(head.sublist(0, 4)) == 'TEST';

  @override
  Future<ParsedNetImage> parse(
    Uint8List bytes, {
    List<NetImageFormatOptions> options = const [],
  }) async {
    parses++;
    final gate = this.gate;
    if (gate != null) {
      final waiting = Completer<void>()..complete();
      started.add(waiting);
      await gate.future;
    }
    if (fail) throw const FormatException('Not an image.');
    final side = double.parse(ascii.decode(bytes).split(' ')[1]);
    final image = GatedImage(Size(side, side), onRaster);
    parsed.add(image);
    return image;
  }
}

class GatedImage extends ParsedNetImage {
  GatedImage(this.size, this.onRaster);

  @override
  final Size size;
  final void Function()? onRaster;
  var disposed = false;

  @override
  Widget build(BuildContext context) => const SizedBox();

  @override
  ui.Image toImage(int width, int height) {
    onRaster?.call();
    final recorder = ui.PictureRecorder();
    Canvas(recorder).drawRect(
      Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
      Paint()..color = const Color(0xff00ff00),
    );
    final picture = recorder.endRecording();
    final image = picture.toImageSync(width, height);
    picture.dispose();
    return image;
  }

  @override
  void dispose() => disposed = true;
}

/// What a listener that uses the provider itself, as `precacheImage` or a
/// `DecorationImage` does, got.
final class Direct {
  Direct(NetImageProvider provider) {
    stream = provider.resolve(ImageConfiguration.empty);
    listener = ImageStreamListener(
      (info, _) {
        images.add(info.image.width);
        info.dispose();
      },
      onChunk: chunks.add,
      onError: (error, _) => errors.add(error),
    );
    stream.addListener(listener);
  }

  late final ImageStream stream;
  late final ImageStreamListener listener;

  /// The widths of the images it got: 1 is the empty image of a load
  /// that ended for a sign-out.
  final images = <int>[];
  final chunks = <ImageChunkEvent>[];
  final errors = <Object>[];

  void close() => stream.removeListener(listener);
}

void main() {
  const png = {'cache-control': 'max-age=3600', 'content-type': 'image/png'};
  // The image of the user who signs out, and that of the next user.
  final ofA = FakeNetImage.solidPng(8, 8);
  final ofB = FakeNetImage.solidPng(16, 16);
  late FakeNetImage images;

  /// The `Authorization` headers of the requests that were sent.
  late List<String?> sent;

  /// The token of the user who is signed in, for a `headersBuilder`.
  late String token;
  Future<Map<String, String>> tokenHeaders() async => {'authorization': token};

  setUp(() {
    images = FakeNetImage();
    NetImage.debugOverride = images;
    // The keys that the tests before noted as authorized are forgotten.
    NetImageRegistry.takeAuthorized();
    NetImageRegistry.debugRequestedWithCredentials.clear();
    sent = [];
    token = 'Bearer a';
  });

  tearDown(() {
    NetImage.debugOverride = null;
    NetImage.resetConfiguration();
  });

  /// Answers each request with the image of its user: [ofA] comes when
  /// [responseOfA] completes, with [headers].
  void serve({
    Future<void>? responseOfA,
    Map<String, String> headers = png,
    Object? bodyOfA,
    Object? bodyOfB,
  }) {
    images.network.on(url, (request) async {
      final user = request.headers['authorization'];
      sent.add(user);
      if (user == 'Bearer a') {
        await responseOfA;
        return FakeResponse(200, body: bodyOfA ?? ofA, headers: headers);
      }
      return FakeResponse(200, body: bodyOfB ?? ofB, headers: headers);
    });
  }

  Future<int> signOut(WidgetTester tester) {
    token = 'Bearer b';
    return completed(tester, NetImage.clearAuthorized());
  }

  /// Checks that the next user, with a screen of their own, gets their
  /// own image with a request of their own.
  Future<void> expectNextUserGetsOwnImage(WidgetTester tester) async {
    await tester.pumpWidget(app(const SizedBox()));
    await tester.pump();
    await tester.pumpWidget(
      app(const NetImage(url, headers: {'authorization': 'Bearer b'})),
    );
    await load(tester);
    await tester.pumpAndSettle();
    // Their image, from the network or from what a request of this user
    // stored.
    expect(widths(tester), [16]);
    expect(sent.where((user) => user == 'Bearer b'), isNotEmpty);
  }

  group('1. the headers are not built yet:', () {
    testWidgets('the request of the user who signed out is not sent, and '
        'the widget loads again for the next user', (tester) async {
      serve();
      final building = Completer<void>();
      await tester.pumpWidget(
        app(
          NetImage(
            url,
            headersBuilder: () async {
              // The token is read before the user signs out.
              final mine = token;
              await building.future;
              return {'authorization': mine};
            },
          ),
        ),
      );
      await tester.pump();
      await signOut(tester);
      building.complete();
      await load(tester);
      await tester.pumpAndSettle();
      expect(sent, ['Bearer b']);
      expect(widths(tester), [16]);
      expect(find.byType(ErrorWidget), findsNothing);
    });
  });

  group('1. the headers are not built yet, for a listener of the provider '
      'itself:', () {
    testWidgets('it gets the empty image, which is not kept, and a '
        'listener that comes later loads the image of the next user', (
      tester,
    ) async {
      serve();
      final building = Completer<void>();
      final direct = Direct(
        NetImageProvider(
          url,
          headersBuilder: () async {
            await building.future;
            return {'authorization': 'Bearer a'};
          },
        ),
      );
      addTearDown(direct.close);
      await tester.pump();
      await signOut(tester);
      building.complete();
      await load(tester);
      expect(sent, isEmpty);
      expect(direct.images, [1]);
      expect(direct.errors, isEmpty);
      // Neither the load that ended nor the empty image is left in the
      // ImageCache for the listener that comes next.
      final status = PaintingBinding.instance.imageCache.statusForKey(
        const NetImageProvider(url).keyFor(ImageConfiguration.empty),
      );
      expect(status.pending, isFalse);
      expect(status.keepAlive, isFalse);
      final later = Direct(
        const NetImageProvider(url, headers: {'authorization': 'Bearer b'}),
      );
      addTearDown(later.close);
      await load(tester);
      expect(later.images, [16]);
      expect(sent, ['Bearer b']);
    });
  });

  group('2. the load waits for the response:', () {
    for (final builder in [false, true]) {
      testWidgets('the image that arrives afterwards is shown to nobody and '
          'is not kept, with ${builder ? 'a headersBuilder' : 'headers'}', (
        tester,
      ) async {
        final response = Completer<void>();
        serve(responseOfA: response.future);
        await tester.pumpWidget(
          app(
            builder
                ? NetImage(url, headersBuilder: tokenHeaders)
                : const NetImage(url, headers: {'authorization': 'Bearer a'}),
          ),
        );
        await tester.pump();
        expect(sent, ['Bearer a']);
        await signOut(tester);
        // The screen of the user who signed out goes.
        await tester.pumpWidget(app(const SizedBox()));
        await tester.pump();
        response.complete();
        await load(tester);
        // Nothing of the user who signed out is kept. (With the builder,
        // the widget loaded again for the next user before it went.)
        final cache = PaintingBinding.instance.imageCache;
        expect(cache.liveImageCount, 0);
        if (!builder) expect(cache.currentSize, 0);
        await expectNextUserGetsOwnImage(tester);
      });
    }

    testWidgets('a widget of the next user that is made before the response '
        'arrives does not get the image', (tester) async {
      final response = Completer<void>();
      serve(responseOfA: response.future);
      await tester.pumpWidget(
        app(
          NetImage(url, key: const ValueKey(1), headersBuilder: tokenHeaders),
        ),
      );
      await tester.pump();
      await signOut(tester);
      await tester.pumpWidget(
        app(
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              NetImage(
                url,
                key: const ValueKey(1),
                headersBuilder: tokenHeaders,
              ),
              NetImage(
                url,
                key: const ValueKey(2),
                headersBuilder: tokenHeaders,
              ),
            ],
          ),
        ),
      );
      await tester.pump();
      response.complete();
      await load(tester);
      await tester.pumpAndSettle();
      expect(widths(tester), [16, 16]);
      expect(sent, ['Bearer a', 'Bearer b']);
    });

    testWidgets('a listener of the provider itself gets the empty image, '
        'and the body is not read', (tester) async {
      final response = Completer<void>();
      final body = StreamController<List<int>>();
      var bodyCancelled = false;
      body.onCancel = () => bodyCancelled = true;
      serve(responseOfA: response.future, bodyOfA: body.stream);
      const provider = NetImageProvider(
        url,
        headers: {'authorization': 'Bearer a'},
      );
      final direct = Direct(provider);
      addTearDown(direct.close);
      await tester.pump();
      await signOut(tester);
      // A listener that comes after the sign-out starts a load of its own.
      final later = Direct(
        const NetImageProvider(url, headers: {'authorization': 'Bearer b'}),
      );
      addTearDown(later.close);
      response.complete();
      await load(tester);
      expect(bodyCancelled, isTrue);
      expect(direct.images, [1]);
      expect(direct.errors, isEmpty);
      expect(later.images, [16]);
      expect(later.errors, isEmpty);
      unawaited(body.close());
    });
  });

  group('3. the load reads the body:', () {
    testWidgets('the widget loads again for the next user, and a listener '
        'of the provider itself gets the empty image; the body is not '
        'parsed', (tester) async {
      final format = GatedFormat();
      NetImage.configure(formats: [format]);
      final body = StreamController<List<int>>();
      serve(bodyOfA: body.stream, bodyOfB: utf8.encode('TEST 16'));
      final direct = Direct(
        NetImageProvider(
          url,
          headersBuilder: () async {
            return {'authorization': 'Bearer a'};
          },
        ),
      );
      addTearDown(direct.close);
      await tester.pumpWidget(app(NetImage(url, headersBuilder: tokenHeaders)));
      await tester.pump();
      body.add(utf8.encode('TEST'));
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      // The body is being read.
      expect(direct.chunks, hasLength(1));
      // The response of the next user is another version than this one.
      images.clock.advance(const Duration(seconds: 1));
      await signOut(tester);
      body.add(utf8.encode(' 8'));
      unawaited(body.close());
      await load(tester);
      await tester.pumpAndSettle();
      expect(direct.images, [1]);
      expect(direct.errors, isEmpty);
      // Only the image of the next user was parsed, from its own request.
      expect(format.parsed.map((image) => image.size.width), [16]);
      expect(sent, ['Bearer a', 'Bearer b']);
    });
  });

  group('4. the load parses the body:', () {
    testWidgets('the parsed image is given to nobody and is not kept for '
        'the next loads', (tester) async {
      final format = GatedFormat()..gate = Completer<void>();
      NetImage.configure(formats: [format]);
      serve(bodyOfA: utf8.encode('TEST 8'), bodyOfB: utf8.encode('TEST 16'));
      final direct = Direct(
        const NetImageProvider(url, headers: {'authorization': 'Bearer a'}),
      );
      addTearDown(direct.close);
      await load(tester);
      expect(format.started, hasLength(1));
      await signOut(tester);
      format.gate!.complete();
      format.gate = null;
      await load(tester);
      expect(direct.images, [1]);
      expect(direct.errors, isEmpty);
      expect(format.parsed.single.disposed, isTrue);
      // The next user: parsed anew, from a request of their own.
      await tester.pumpWidget(
        app(const NetImage(url, headers: {'authorization': 'Bearer b'})),
      );
      await load(tester);
      await tester.pumpAndSettle();
      expect(sent, ['Bearer a', 'Bearer b']);
      expect(format.parsed.map((image) => image.size.width), [8, 16]);
      expect(format.parsed.last.disposed, isFalse);
    });
  });

  group('5. the load decodes its first frame:', () {
    testWidgets('the frame is given to nobody: the listener gets the '
        'empty image', (tester) async {
      serve();
      const provider = NetImageProvider(
        url,
        headers: {'authorization': 'Bearer a'},
      );
      // The decoder of the platform, whose first frame waits.
      final frame = Completer<void>();
      final decoding = Completer<void>();
      final key = provider.keyFor(ImageConfiguration.empty);
      final got = <int>[];
      final errors = <Object>[];
      late _HeldCodec held;
      final completer = provider.loadImage(key, (
        buffer, {
        getTargetSize,
      }) async {
        final codec = await ui.instantiateImageCodecFromBuffer(buffer);
        return held = _HeldCodec(codec, frame.future, decoding);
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
      await signOut(tester);
      frame.complete();
      await load(tester);
      expect(got, [1]);
      expect(errors, isEmpty);
      // The frame of the user who signed out is disposed: nothing holds
      // its image.
      expect(held.last!.image.debugGetOpenHandleStackTraces(), isEmpty);
    });
  });

  group('6. the image is shown:', () {
    for (final (name, headers) in [
      ('stored', png),
      ('not stored (no-store)', {...png, 'cache-control': 'no-store'}),
    ]) {
      for (final builder in [false, true]) {
        testWidgets('an image that is $name is loaded again, with '
            '${builder ? 'a headersBuilder' : 'headers'}', (tester) async {
          serve(headers: headers);
          await tester.pumpWidget(
            app(
              builder
                  ? NetImage(url, headersBuilder: tokenHeaders)
                  : const NetImage(url, headers: {'authorization': 'Bearer a'}),
            ),
          );
          await load(tester);
          await tester.pumpAndSettle();
          expect(widths(tester), [8]);
          await signOut(tester);
          // Fixed headers: the app gives the widget those of the next user
          // after the call (those it had before are not sent again).
          if (!builder) {
            await tester.pumpWidget(
              app(const NetImage(url, headers: {'authorization': 'Bearer b'})),
            );
          }
          await load(tester);
          await tester.pumpAndSettle();
          // With the headers of the next user.
          expect(sent, ['Bearer a', 'Bearer b']);
          expect(widths(tester), [16]);
        });
      }
    }
  });

  group('7. the image is kept in the ImageCache only:', () {
    for (final (name, headers) in [
      ('stored', png),
      ('not stored (no-store)', {...png, 'cache-control': 'no-store'}),
      ('not stored (Vary: *)', {...png, 'vary': '*'}),
    ]) {
      for (final builder in [false, true]) {
        testWidgets('an image that was $name is not shown to the next user, '
            'with ${builder ? 'a headersBuilder' : 'headers'}', (tester) async {
          serve(headers: headers);
          await tester.pumpWidget(
            app(
              builder
                  ? NetImage(url, headersBuilder: tokenHeaders)
                  : const NetImage(url, headers: {'authorization': 'Bearer a'}),
            ),
          );
          await load(tester);
          await tester.pumpAndSettle();
          expect(widths(tester), [8]);
          await tester.pumpWidget(app(const SizedBox()));
          await tester.pump();
          expect(PaintingBinding.instance.imageCache.currentSize, 1);
          await signOut(tester);
          expect(PaintingBinding.instance.imageCache.currentSize, 0);
          await expectNextUserGetsOwnImage(tester);
          expect(sent, ['Bearer a', 'Bearer b']);
        });
      }
    }
  });

  group('6. the image is shown, and only its response told that it was '
      'authorized:', () {
    testWidgets('an image shown from a response that an authorized request '
        'stored before, without the builder being asked, is not shown any '
        'more once the cache no longer has it', (tester) async {
      serve();
      // Stored by an authorized request that did not come from a widget,
      // as one of an earlier run of the app.
      await tester.runAsync(
        () => images.cache.getBytes(
          Uri.parse(url),
          headers: {'authorization': 'Bearer a'},
        ),
      );
      await completed(tester, images.cache.flush());
      expect(sent, ['Bearer a']);
      var built = 0;
      await tester.pumpWidget(
        app(
          NetImage(
            url,
            headersBuilder: () async {
              built++;
              return {'authorization': token};
            },
          ),
        ),
      );
      await load(tester);
      await tester.pumpAndSettle();
      // From the cache: no request, and the builder was not asked.
      expect(widths(tester), [8]);
      expect(sent, ['Bearer a']);
      expect(built, 0);
      // The cache drops the response (evicted, or removed), which does
      // not load the widget again: at the sign-out the cache does not
      // know the image, and nothing but its response told that it came
      // from an authorized request.
      await completed(tester, images.cache.remove(url));
      await load(tester);
      await tester.pumpAndSettle();
      expect(widths(tester), [8]);
      expect(sent, ['Bearer a']);
      expect(await signOut(tester), 0);
      await load(tester);
      await tester.pumpAndSettle();
      // The widget was told: it shows the image of the next user.
      expect(widths(tester), [16]);
      expect(sent, ['Bearer a', 'Bearer b']);
    });
  });

  group('what a sign-out leaves alone:', () {
    testWidgets('an image without credentials that is loading is not loaded '
        'again', (tester) async {
      final response = Completer<FakeResponse>();
      var requests = 0;
      images.network.on(url, (request) {
        requests++;
        return response.future;
      });
      await tester.pumpWidget(app(const NetImage(url)));
      await tester.pump();
      await signOut(tester);
      response.complete(FakeResponse(200, body: ofA, headers: png));
      await load(tester);
      await tester.pumpAndSettle();
      expect(requests, 1);
      expect(widths(tester), [8]);
      // Nor is it downloaded again for the next widget: its response
      // stays stored. (Its decoded image left the ImageCache with every
      // other one, so it is decoded again.)
      await tester.pumpWidget(app(const SizedBox()));
      await tester.pumpWidget(app(const NetImage(url)));
      await load(tester);
      await tester.pumpAndSettle();
      expect(widths(tester), [8]);
      expect(requests, 1);
    });

    testWidgets('an image whose headersBuilder gives no credentials stays '
        'stored, and is not downloaded again', (tester) async {
      var requests = 0;
      images.network.on(url, (request) {
        requests++;
        return FakeResponse(200, body: ofA, headers: png);
      });
      Future<Map<String, String>> plain() async => {'accept': 'image/png'};
      await tester.pumpWidget(app(NetImage(url, headersBuilder: plain)));
      await load(tester);
      await tester.pumpAndSettle();
      await tester.pumpWidget(app(const SizedBox()));
      await tester.pump();
      expect(await signOut(tester), 0);
      // Decoded again, from the stored response.
      await tester.pumpWidget(app(NetImage(url, headersBuilder: plain)));
      await load(tester);
      await tester.pumpAndSettle();
      expect(widths(tester), [8]);
      expect(requests, 1);
    });

    testWidgets('after two sign-outs in a row, the image of the first user '
        'is shown to nobody', (tester) async {
      final response = Completer<void>();
      serve(responseOfA: response.future);
      await tester.pumpWidget(app(NetImage(url, headersBuilder: tokenHeaders)));
      await tester.pump();
      await signOut(tester);
      await signOut(tester);
      response.complete();
      await load(tester);
      await tester.pumpAndSettle();
      // Each sign-out loads the image again: after the first one, it is
      // an image of the next user, which the second one evicts as well.
      expect(sent, ['Bearer a', 'Bearer b', 'Bearer b']);
      expect(widths(tester), [16]);
    });
  });

  group('a load that ends for a sign-out, for a listener that uses the '
      'provider itself:', () {
    const provider = NetImageProvider(
      url,
      headers: {'authorization': 'Bearer a'},
    );

    /// Runs [body] and returns what it reported to `FlutterError.onError`.
    Future<List<FlutterErrorDetails>> reportsOf(
      Future<void> Function() body,
    ) async {
      final reported = <FlutterErrorDetails>[];
      final previous = FlutterError.onError;
      FlutterError.onError = reported.add;
      try {
        await body();
      } finally {
        FlutterError.onError = previous;
      }
      return reported;
    }

    for (final withBuilder in [false, true]) {
      testWidgets('an Image ${withBuilder ? 'with' : 'without'} an '
          'errorBuilder shows no error and reports none: it shows the '
          'empty image', (tester) async {
        final response = Completer<void>();
        serve(responseOfA: response.future);
        final reported = await reportsOf(() async {
          await tester.pumpWidget(
            app(
              Image(
                image: provider,
                errorBuilder: withBuilder
                    ? (context, error, stack) => const Text('ERROR')
                    : null,
              ),
            ),
          );
          await tester.pump();
          expect(sent, ['Bearer a']);
          await signOut(tester);
          response.complete();
          await load(tester);
        });
        expect(reported, isEmpty);
        expect(tester.takeException(), isNull);
        expect(find.text('ERROR'), findsNothing);
        // Neither the image of the user who signed out (8) nor the debug
        // view of an error (which has no RawImage).
        expect(widths(tester), [1]);
      });
    }

    for (final withOnError in [false, true]) {
      testWidgets('precacheImage ${withOnError ? 'with' : 'without'} onError '
          'completes, with no error given or reported', (tester) async {
        final response = Completer<void>();
        serve(responseOfA: response.future);
        late BuildContext context;
        await tester.pumpWidget(
          app(
            Builder(
              builder: (c) {
                context = c;
                return const SizedBox();
              },
            ),
          ),
        );
        final errors = <Object>[];
        var done = false;
        final reported = await reportsOf(() async {
          unawaited(
            precacheImage(
              provider,
              context,
              onError: withOnError ? (error, _) => errors.add(error) : null,
            ).then((_) => done = true),
          );
          await tester.pump();
          expect(sent, ['Bearer a']);
          await signOut(tester);
          expect(done, isFalse);
          response.complete();
          await load(tester);
        });
        expect(done, isTrue);
        expect(errors, isEmpty);
        expect(reported, isEmpty);
        expect(tester.takeException(), isNull);
        // Nothing was precached.
        final cache = PaintingBinding.instance.imageCache;
        expect(cache.currentSize, 0);
        expect(cache.liveImageCount, 0);
      });
    }

    testWidgets('NetImage.precache returns false, and precaches nothing', (
      tester,
    ) async {
      final response = Completer<void>();
      serve(responseOfA: response.future);
      late BuildContext context;
      await tester.pumpWidget(
        app(
          Builder(
            builder: (c) {
              context = c;
              return const SizedBox();
            },
          ),
        ),
      );
      bool? precached;
      unawaited(
        NetImage.precache(
          context,
          url,
          headers: const {'authorization': 'Bearer a'},
        ).then((ok) => precached = ok),
      );
      await tester.pump();
      expect(sent, ['Bearer a']);
      await signOut(tester);
      response.complete();
      await load(tester);
      expect(precached, isFalse);
      final cache = PaintingBinding.instance.imageCache;
      expect(cache.currentSize, 0);
      expect(cache.liveImageCount, 0);
      await expectNextUserGetsOwnImage(tester);
    });

    testWidgets('the empty image is not given to a widget that is made '
        'afterwards', (tester) async {
      serve();
      final building = Completer<void>();
      // A load that the sign-out does not know of: it evicts itself.
      final direct = Direct(
        NetImageProvider(
          url,
          headersBuilder: () async {
            await building.future;
            return {'authorization': 'Bearer a'};
          },
        ),
      );
      addTearDown(direct.close);
      await tester.pump();
      await signOut(tester);
      building.complete();
      await load(tester);
      expect(direct.images, [1]);
      // The listener is still there: its load is not joined.
      await tester.pumpWidget(
        app(const NetImage(url, headers: {'authorization': 'Bearer b'})),
      );
      await load(tester);
      await tester.pumpAndSettle();
      expect(widths(tester), [16]);
      expect(direct.images, [1]);
    });

    testWidgets('an animation whose first frame came after the sign-out '
        'gives the empty image once, and decodes no further frame', (
      tester,
    ) async {
      serve();
      final frame = Completer<void>();
      final decoding = Completer<void>();
      final key = provider.keyFor(ImageConfiguration.empty);
      final got = <int>[];
      final errors = <Object>[];
      late _HeldCodec held;
      final completer = provider.loadImage(key, (
        buffer, {
        getTargetSize,
      }) async {
        final codec = await ui.instantiateImageCodecFromBuffer(buffer);
        return held = _HeldCodec(codec, frame.future, decoding, frames: 2);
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
      await signOut(tester);
      frame.complete();
      for (var i = 0; i < 10; i++) {
        await load(tester);
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(got, [1]);
      expect(errors, isEmpty);
      expect(held.decoded, 1);
      expect(held.disposed, isTrue);
    });

    testWidgets('a parsed image whose first frame came after the sign-out '
        'is given to nobody and is disposed, while the listener stays', (
      tester,
    ) async {
      final format = GatedFormat();
      NetImage.configure(formats: [format]);
      serve(bodyOfA: utf8.encode('TEST 8'), bodyOfB: utf8.encode('TEST 16'));
      Future<int>? signingOut;
      // The user signs out when the image is parsed, before its first
      // frame.
      format.onRaster = () {
        token = 'Bearer b';
        signingOut ??= NetImage.clearAuthorized();
      };
      final direct = Direct(provider);
      addTearDown(direct.close);
      await load(tester);
      expect(signingOut, isNotNull);
      format.onRaster = null;
      await completed(tester, signingOut!);
      await load(tester);
      expect(direct.images, [1]);
      expect(direct.errors, isEmpty);
      expect(format.parsed.single.disposed, isTrue);
      final cache = PaintingBinding.instance.imageCache;
      expect(cache.currentSize, 0);
      // Nothing of the response stays with the completer either.
      final completer = direct.stream.completer! as NetImageStreamCompleter;
      expect(completer.parsed, isNull);
      expect(completer.cacheInfo, isNull);
    });

    testWidgets('a stored body that cannot be decoded is not downloaded '
        'again for the user who signed out, and nothing is removed from '
        'the cache for it', (tester) async {
      final format = GatedFormat()..gate = Completer<void>();
      NetImage.configure(formats: [format]);
      serve(bodyOfA: utf8.encode('TEST 8'), bodyOfB: utf8.encode('TEST 16'));
      await tester.runAsync(
        () => images.cache.getBytes(
          Uri.parse(url),
          headers: {'authorization': 'Bearer a'},
        ),
      );
      await completed(tester, images.cache.flush());
      expect(sent, ['Bearer a']);
      final direct = Direct(provider);
      addTearDown(direct.close);
      await load(tester);
      // From the cache: it is being parsed.
      expect(format.started, hasLength(1));
      expect(sent, ['Bearer a']);
      await signOut(tester);
      // The response of the next user is stored under the same key.
      await tester.runAsync(
        () => images.cache.getBytes(
          Uri.parse(url),
          headers: {'authorization': 'Bearer b'},
        ),
      );
      await completed(tester, images.cache.flush());
      expect(sent, ['Bearer a', 'Bearer b']);
      format
        ..fail = true
        ..gate!.complete();
      await load(tester);
      expect(direct.images, [1]);
      expect(direct.errors, isEmpty);
      // No second request with the credentials of the user who signed
      // out, and the response of the next user is still stored.
      expect(sent, ['Bearer a', 'Bearer b']);
      expect(await completed(tester, images.cache.count()), 1);
    });
  });

  group('the widgets load again after the frame that follows the '
      'sign-out:', () {
    /// Keeps the widgets waiting, as a second `clearAuthorized` that has
    /// not ended does, until the function it returns is called (or the
    /// test ends).
    void Function() hold() {
      var held = true;
      void end() {
        if (!held) return;
        held = false;
        NetImageRegistry.signOutEnded();
      }

      NetImageRegistry.signOutStarted();
      addTearDown(end);
      return end;
    }

    testWidgets('an app that awaits clearAuthorized and then changes its '
        'token sends no request with the old one (headersBuilder)', (
      tester,
    ) async {
      serve();
      await tester.pumpWidget(app(NetImage(url, headersBuilder: tokenHeaders)));
      await load(tester);
      await tester.pumpAndSettle();
      expect(widths(tester), [8]);
      // await NetImage.clearAuthorized(); token = ...;
      await completed(
        tester,
        NetImage.clearAuthorized().then((_) => token = 'Bearer b'),
      );
      await load(tester);
      await tester.pumpAndSettle();
      expect(sent, ['Bearer a', 'Bearer b']);
      expect(widths(tester), [16]);
    });

    testWidgets('an app that awaits clearAuthorized and then builds its '
        'screen with other headers sends no request with the old ones '
        '(headers)', (tester) async {
      serve();
      var headers = const {'authorization': 'Bearer a'};
      late StateSetter rebuild;
      await tester.pumpWidget(
        app(
          StatefulBuilder(
            builder: (context, setState) {
              rebuild = setState;
              return NetImage(url, headers: headers);
            },
          ),
        ),
      );
      await load(tester);
      await tester.pumpAndSettle();
      expect(widths(tester), [8]);
      await completed(
        tester,
        NetImage.clearAuthorized().then((_) {
          rebuild(() => headers = const {'authorization': 'Bearer b'});
        }),
      );
      await load(tester);
      await tester.pumpAndSettle();
      // With the headers that the widget has after the frame.
      expect(sent, ['Bearer a', 'Bearer b']);
      expect(widths(tester), [16]);
    });

    testWidgets('an app that awaits clearAuthorized and then removes its '
        'screen sends no request', (tester) async {
      serve();
      var shown = true;
      late StateSetter rebuild;
      await tester.pumpWidget(
        app(
          StatefulBuilder(
            builder: (context, setState) {
              rebuild = setState;
              return shown
                  ? const NetImage(url, headers: {'authorization': 'Bearer a'})
                  : const SizedBox();
            },
          ),
        ),
      );
      await load(tester);
      await tester.pumpAndSettle();
      await completed(
        tester,
        NetImage.clearAuthorized().then((_) => rebuild(() => shown = false)),
      );
      await load(tester);
      await tester.pumpAndSettle();
      expect(sent, ['Bearer a']);
      expect(PaintingBinding.instance.imageCache.currentSize, 0);
    });

    testWidgets('fixed headers with credentials that a widget had before '
        'the call are not sent again, also a key of the app: the widget '
        'shows its errorBuilder, calls no onError, and loads once it gets '
        'other headers (a widget made anew loads with any)', (tester) async {
      serve();
      final errors = <NetImageLoadException>[];
      final shown = <NetImageLoadException>[];
      late VoidCallback retry;
      var loads = 0;
      Widget image(String user) => NetImage(
        url,
        headers: {'authorization': user},
        onError: errors.add,
        onLoad: (_) => loads++,
        errorBuilder: (context, error, again) {
          shown.add(error);
          retry = again;
          return const Text('ERROR');
        },
      );
      await tester.pumpWidget(app(image('Bearer a')));
      await load(tester);
      await tester.pumpAndSettle();
      await completed(tester, NetImage.clearAuthorized());
      await load(tester);
      await tester.pumpAndSettle();
      expect(sent, ['Bearer a']);
      expect(widths(tester), isEmpty);
      expect(find.text('ERROR'), findsOneWidget);
      expect(shown.last, isA<NetImageCancelledException>());
      // Trying again with the same headers loads nothing; another
      // cancellation is worth trying again.
      expect(shown.last.isTransient, isFalse);
      expect(NetImageCancelledException(Uri.parse(url)).isTransient, isTrue);
      expect(errors, isEmpty);
      // Not by its retry, an eviction, a hot reload, or a build with the
      // same headers in another map.
      retry();
      await completed(tester, NetImage.evict(url));
      unawaited(tester.binding.reassembleApplication());
      await tester.pumpWidget(app(image('Bearer a')));
      await load(tester);
      await tester.pumpAndSettle();
      expect(sent, ['Bearer a']);
      expect(widths(tester), isEmpty);
      expect(errors, isEmpty);
      // Other headers load as usual, and from then on, the widget is as
      // any other: other headers alone do not load it again.
      await tester.pumpWidget(app(image('Bearer b')));
      await load(tester);
      await tester.pumpAndSettle();
      expect(sent, ['Bearer a', 'Bearer b']);
      expect(widths(tester), [16]);
      final loadsWithB = loads;
      await tester.pumpWidget(app(image('Bearer c')));
      await load(tester);
      await tester.pumpAndSettle();
      expect(sent, ['Bearer a', 'Bearer b']);
      expect(loads, loadsWithB);
      expect(widths(tester), [16]);
      // A widget made after a sign-out loads with the headers it gets.
      await completed(tester, NetImage.clearAuthorized());
      await tester.pumpWidget(app(const SizedBox()));
      await tester.pumpWidget(app(image('Bearer a')));
      await load(tester);
      await tester.pumpAndSettle();
      expect(sent, ['Bearer a', 'Bearer b', 'Bearer a']);
      expect(widths(tester), [8]);
      expect(errors, isEmpty);
    });

    testWidgets('without an errorBuilder, such a widget shows its '
        'placeholder, and nothing of the user who signed out', (tester) async {
      serve();
      Widget image() => const NetImage(
        url,
        headers: {'authorization': 'Bearer a'},
        placeholder: Text('PLACEHOLDER'),
      );
      await tester.pumpWidget(app(image()));
      await load(tester);
      await tester.pumpAndSettle();
      expect(widths(tester), [8]);
      await completed(tester, NetImage.clearAuthorized());
      await load(tester);
      await tester.pumpAndSettle();
      expect(sent, ['Bearer a']);
      expect(widths(tester), isEmpty);
      expect(find.text('PLACEHOLDER'), findsOneWidget);
    });

    for (final method in ['clearAll', 'clearAuthorized with cache']) {
      testWidgets('$method counts as a sign-out for such a widget too', (
        tester,
      ) async {
        serve();
        await tester.pumpWidget(
          app(const NetImage(url, headers: {'authorization': 'Bearer a'})),
        );
        await load(tester);
        await tester.pumpAndSettle();
        await completed(
          tester,
          method == 'clearAll'
              ? NetImage.clearAll()
              : NetImage.clearAuthorized(cache: images.cache),
        );
        await load(tester);
        await tester.pumpAndSettle();
        expect(sent, ['Bearer a']);
        expect(widths(tester), isEmpty);
      });
    }

    testWidgets('a widget whose fixed headers change before the call does '
        'not load with them after it (they are of before the call); one '
        'whose headers change right after the call loads with them', (
      tester,
    ) async {
      const second = 'https://example.com/second.png';
      serve();
      final sentSecond = <String?>[];
      images.network.on(second, (request) {
        final user = request.headers['authorization'];
        sentSecond.add(user);
        return FakeResponse(
          200,
          body: user == 'Bearer a' ? ofA : ofB,
          headers: png,
        );
      });
      final userOfFirst = ValueNotifier('Bearer a');
      final userOfSecond = ValueNotifier('Bearer a');
      addTearDown(userOfFirst.dispose);
      addTearDown(userOfSecond.dispose);
      Widget image(String target, ValueNotifier<String> user) =>
          ValueListenableBuilder<String>(
            valueListenable: user,
            builder: (context, value, _) => NetImage(
              target,
              key: ValueKey(target),
              headers: {'authorization': value},
            ),
          );
      List<int?> widthsOf(String target) => [
        for (final element
            in find
                .descendant(
                  of: find.byKey(ValueKey(target)),
                  matching: find.byType(RawImage),
                )
                .evaluate())
          (element.widget as RawImage).image?.width,
      ];
      await tester.pumpWidget(
        app(
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [image(url, userOfFirst), image(second, userOfSecond)],
          ),
        ),
      );
      await load(tester);
      await tester.pumpAndSettle();
      expect(widthsOf(url), [8]);
      expect(widthsOf(second), [8]);
      // The first one gets the headers of the next user before the call.
      userOfFirst.value = 'Bearer b';
      await tester.pump();
      await completed(
        tester,
        // The second one right after it, before the next frame.
        NetImage.clearAuthorized().then((_) => userOfSecond.value = 'Bearer b'),
      );
      await load(tester);
      await tester.pumpAndSettle();
      expect(sent, ['Bearer a']);
      expect(widthsOf(url), isEmpty);
      expect(sentSecond, ['Bearer a', 'Bearer b']);
      expect(widthsOf(second), [16]);
    });

    for (final (before, after) in [(null, 100.0), (100.0, null)]) {
      testWidgets('a widget whose size is ${before == null ? '' : 'no '}'
          'longer known after the call loads nothing with the same headers '
          '(its view is not made anew)', (tester) async {
        serve();
        var size = before;
        late StateSetter rebuild;
        await tester.pumpWidget(
          app(
            StatefulBuilder(
              builder: (context, setState) {
                rebuild = setState;
                return SizedBox(
                  width: 100,
                  height: 100,
                  child: NetImage(
                    url,
                    width: size,
                    height: size,
                    headers: const {'authorization': 'Bearer a'},
                  ),
                );
              },
            ),
          ),
        );
        await load(tester);
        await tester.pumpAndSettle();
        await completed(tester, NetImage.clearAuthorized());
        await load(tester);
        await tester.pumpAndSettle();
        expect(sent, ['Bearer a']);
        // With a size, NetImage needs no LayoutBuilder; without one, it
        // does.
        rebuild(() => size = after);
        await load(tester);
        await tester.pumpAndSettle();
        expect(sent, ['Bearer a']);
        expect(widths(tester), isEmpty);
      });
    }

    for (final changed in ['before', 'after']) {
      testWidgets('a map of headers that the app changes in place (the same '
          'map) $changed the call keeps the mark of before: it loads nothing '
          'after the call; made anew, it loads', (tester) async {
        serve();
        var headers = {'authorization': 'Bearer a'};
        Key? key;
        late StateSetter rebuild;
        await tester.pumpWidget(
          app(
            StatefulBuilder(
              builder: (context, setState) {
                rebuild = setState;
                return NetImage(url, key: key, headers: headers);
              },
            ),
          ),
        );
        await load(tester);
        await tester.pumpAndSettle();
        expect(sent, ['Bearer a']);
        // A token of the same user that the app refreshed in the map
        // before the call, without a build: also a credential of the user
        // who signs out.
        if (changed == 'before') headers['authorization'] = 'Bearer a2';
        await completed(tester, NetImage.clearAuthorized());
        await load(tester);
        await tester.pumpAndSettle();
        expect(sent, ['Bearer a']);
        rebuild(() {
          if (changed == 'after') headers['authorization'] = 'Bearer b';
        });
        await load(tester);
        await tester.pumpAndSettle();
        expect(sent, ['Bearer a']);
        expect(widths(tester), isEmpty);
        // What it got through that map counts as the headers of before,
        // also when the app passes them in a new map.
        rebuild(() => headers = Map.of(headers));
        await load(tester);
        await tester.pumpAndSettle();
        expect(sent, ['Bearer a']);
        rebuild(() {
          key = const ValueKey('b');
          headers = {'authorization': 'Bearer b'};
        });
        await load(tester);
        await tester.pumpAndSettle();
        expect(sent, ['Bearer a', 'Bearer b']);
        expect(widths(tester), [16]);
      });
    }

    testWidgets('a map of headers that the app changes in place before the '
        'call, and passes in a new map after it (no build in between), loads '
        'nothing after the call', (tester) async {
      serve();
      final headers = {'authorization': 'Bearer a'};
      var given = headers;
      late StateSetter rebuild;
      await tester.pumpWidget(
        app(
          StatefulBuilder(
            builder: (context, setState) {
              rebuild = setState;
              return NetImage(url, headers: given);
            },
          ),
        ),
      );
      await load(tester);
      await tester.pumpAndSettle();
      expect(sent, ['Bearer a']);
      headers['authorization'] = 'Bearer a2';
      await completed(tester, NetImage.clearAuthorized());
      await load(tester);
      await tester.pumpAndSettle();
      rebuild(() => given = Map.of(headers));
      await load(tester);
      await tester.pumpAndSettle();
      expect(sent, ['Bearer a']);
      expect(widths(tester), isEmpty);
    });

    for (final build in ['no build', 'a build']) {
      testWidgets('a held widget whose map the app empties in place after '
          'the call ($build in between), then given the headers of before '
          'in a new map, loads nothing with them', (tester) async {
        serve();
        final headers = {'authorization': 'Bearer a'};
        var given = headers;
        late StateSetter rebuild;
        await tester.pumpWidget(
          app(
            StatefulBuilder(
              builder: (context, setState) {
                rebuild = setState;
                return NetImage(url, headers: given);
              },
            ),
          ),
        );
        await load(tester);
        await tester.pumpAndSettle();
        await completed(tester, NetImage.clearAuthorized());
        await load(tester);
        await tester.pumpAndSettle();
        expect(widths(tester), isEmpty);
        headers.remove('authorization');
        if (build == 'a build') {
          // Without credentials now, it loads as such a widget does.
          rebuild(() {});
          await load(tester);
          await tester.pumpAndSettle();
          expect(sent, ['Bearer a', null]);
          expect(widths(tester), [16]);
        }
        rebuild(() => given = {'authorization': 'Bearer a'});
        await load(tester);
        await tester.pumpAndSettle();
        await completed(tester, NetImage.evict(url));
        await load(tester);
        await tester.pumpAndSettle();
        expect(sent, build == 'a build' ? ['Bearer a', null] : ['Bearer a']);
        expect(widths(tester), isEmpty);
      });
    }

    /// A widget with fixed [headers] (or the map that [given] returns),
    /// that [rebuild] builds again.
    Future<StateSetter> pumpShared(
      WidgetTester tester,
      Map<String, String> Function() given,
    ) async {
      late StateSetter rebuild;
      await tester.pumpWidget(
        app(
          StatefulBuilder(
            builder: (context, setState) {
              rebuild = setState;
              return NetImage(url, headers: given());
            },
          ),
        ),
      );
      await load(tester);
      await tester.pumpAndSettle();
      return rebuild;
    }

    Future<void> settle(WidgetTester tester) async {
      await load(tester);
      await tester.pumpAndSettle();
    }

    for (final build in ['no build', 'a build']) {
      testWidgets('a token that the app refreshed in place before the call '
          '(a build in between), then removed in place after it ($build in '
          'between) and gave again in a new map, loads nothing', (
        tester,
      ) async {
        serve();
        final headers = {'authorization': 'Bearer a'};
        var given = headers;
        final rebuild = await pumpShared(tester, () => given);
        // The token of the same user, refreshed in the shared map.
        headers['authorization'] = 'Bearer a2';
        rebuild(() {});
        await settle(tester);
        await completed(tester, NetImage.clearAuthorized());
        await settle(tester);
        expect(widths(tester), isEmpty);
        headers.remove('authorization');
        if (build == 'a build') {
          rebuild(() {});
          await settle(tester);
        }
        rebuild(() => given = {'authorization': 'Bearer a2'});
        await settle(tester);
        await completed(tester, NetImage.evict(url));
        await settle(tester);
        expect(sent, build == 'a build' ? ['Bearer a', null] : ['Bearer a']);
        expect(widths(tester), isEmpty);
      });
    }

    testWidgets('a token that the app refreshed in place twice before the '
        'call (builds in between), given in a new map after it with the '
        'token of between, loads nothing', (tester) async {
      serve();
      final headers = {'authorization': 'Bearer a'};
      var given = headers;
      final rebuild = await pumpShared(tester, () => given);
      for (final refreshed in ['Bearer a2', 'Bearer a3']) {
        headers['authorization'] = refreshed;
        rebuild(() {});
        await settle(tester);
      }
      await completed(tester, NetImage.clearAuthorized());
      await settle(tester);
      rebuild(() => given = {'authorization': 'Bearer a2'});
      await settle(tester);
      await completed(tester, NetImage.evict(url));
      await settle(tester);
      expect(sent, ['Bearer a']);
      expect(widths(tester), isEmpty);
    });

    testWidgets('the first token of a map that the app refreshed in place '
        'many times before the call (builds in between), given in a new map '
        'after it, loads nothing', (tester) async {
      serve();
      final headers = {'authorization': 'Bearer a'};
      var given = headers;
      final rebuild = await pumpShared(tester, () => given);
      for (var i = 2; i < 11; i++) {
        headers['authorization'] = 'Bearer a$i';
        rebuild(() {});
        await settle(tester);
      }
      await completed(tester, NetImage.clearAuthorized());
      await settle(tester);
      rebuild(() => given = {'authorization': 'Bearer a'});
      await settle(tester);
      await completed(tester, NetImage.evict(url));
      await settle(tester);
      expect(sent, ['Bearer a']);
      expect(widths(tester), isEmpty);
    });

    testWidgets('a token that the app refreshed in place before the call '
        'and that a load sent (no build in between), given in a new map '
        'after the call, loads nothing', (tester) async {
      serve();
      final headers = {'authorization': 'Bearer a'};
      var given = headers;
      final rebuild = await pumpShared(tester, () => given);
      headers['authorization'] = 'Bearer a2';
      await completed(tester, NetImage.evict(url));
      await settle(tester);
      expect(sent, ['Bearer a', 'Bearer a2']);
      await completed(tester, NetImage.clearAuthorized());
      await settle(tester);
      headers.remove('authorization');
      rebuild(() => given = {'authorization': 'Bearer a2'});
      await settle(tester);
      await completed(tester, NetImage.evict(url));
      await settle(tester);
      expect(sent, ['Bearer a', 'Bearer a2']);
      expect(widths(tester), isEmpty);
    });

    testWidgets('a map that the app changed in place before it gave the '
        'headers of before in a new map (no build in between) keeps what it '
        'held: given in a new map after the call, that loads nothing', (
      tester,
    ) async {
      serve();
      final headers = {'authorization': 'Bearer a'};
      var given = headers;
      final rebuild = await pumpShared(tester, () => given);
      headers['authorization'] = 'Bearer a2';
      rebuild(() => given = {'authorization': 'Bearer a'});
      await settle(tester);
      await completed(tester, NetImage.clearAuthorized());
      await settle(tester);
      rebuild(() => given = {'authorization': 'Bearer a2'});
      await settle(tester);
      await completed(tester, NetImage.evict(url));
      await settle(tester);
      expect(sent, ['Bearer a']);
      expect(widths(tester), isEmpty);
    });

    for (final build in ['no build', 'a build']) {
      testWidgets('a token that the app refreshed in place before the call '
          '(no build, no load in between), removed in place after it '
          '($build in between) and gave again in a new map, loads nothing', (
        tester,
      ) async {
        serve();
        final headers = {'authorization': 'Bearer a'};
        var given = headers;
        final rebuild = await pumpShared(tester, () => given);
        // The widget sees the token of the same user first when the call
        // holds it.
        headers['authorization'] = 'Bearer a2';
        await completed(tester, NetImage.clearAuthorized());
        await settle(tester);
        expect(widths(tester), isEmpty);
        headers.remove('authorization');
        if (build == 'a build') {
          rebuild(() {});
          await settle(tester);
        }
        rebuild(() => given = {'authorization': 'Bearer a2'});
        await settle(tester);
        await completed(tester, NetImage.evict(url));
        await settle(tester);
        expect(sent, build == 'a build' ? ['Bearer a', null] : ['Bearer a']);
        expect(widths(tester), isEmpty);
      });
    }

    testWidgets('a token that the app refreshed in place after the call '
        '(no build), that a retry held, removed in place and gave again in a '
        'new map, loads nothing', (tester) async {
      serve();
      final headers = {'authorization': 'Bearer a'};
      var given = headers;
      final rebuild = await pumpShared(tester, () => given);
      await completed(tester, NetImage.clearAuthorized());
      await settle(tester);
      headers['authorization'] = 'Bearer a2';
      NetImage.retryAll();
      await settle(tester);
      expect(widths(tester), isEmpty);
      headers.remove('authorization');
      rebuild(() => given = {'authorization': 'Bearer a2'});
      await settle(tester);
      await completed(tester, NetImage.evict(url));
      await settle(tester);
      expect(sent, ['Bearer a']);
      expect(widths(tester), isEmpty);
    });

    for (final after in ['a new map', 'the map']) {
      testWidgets('a token that the app refreshed in place before the call '
          '(a build in between), before other headers in a new map, given '
          'again in $after after the call, loads nothing', (tester) async {
        serve();
        final headers = {'authorization': 'Bearer a'};
        var given = headers;
        final rebuild = await pumpShared(tester, () => given);
        headers['authorization'] = 'Bearer a2';
        rebuild(() {});
        await settle(tester);
        rebuild(() => given = {'authorization': 'Bearer c'});
        await settle(tester);
        await completed(tester, NetImage.clearAuthorized());
        await settle(tester);
        rebuild(
          () => given = after == 'the map'
              ? headers
              : {'authorization': 'Bearer a2'},
        );
        await settle(tester);
        await completed(tester, NetImage.evict(url));
        await settle(tester);
        // The image for the other headers came from the cache.
        expect(sent, ['Bearer a']);
        expect(widths(tester), isEmpty);
      });
    }

    testWidgets('the headers that the widget got first in a new map, given '
        'again after the call with other headers in a new map in between, '
        'load nothing (also when the app refreshed that map in place)', (
      tester,
    ) async {
      serve();
      final headers = {'authorization': 'Bearer a'};
      var given = headers;
      final rebuild = await pumpShared(tester, () => given);
      headers['authorization'] = 'Bearer a2';
      rebuild(() {});
      await settle(tester);
      rebuild(() => given = {'authorization': 'Bearer c'});
      await settle(tester);
      await completed(tester, NetImage.clearAuthorized());
      await settle(tester);
      rebuild(() => given = {'authorization': 'Bearer a'});
      await settle(tester);
      await completed(tester, NetImage.evict(url));
      await settle(tester);
      expect(sent, ['Bearer a']);
      expect(widths(tester), isEmpty);
    });

    for (final back in ['a new map', 'the map']) {
      testWidgets('a token that the app refreshed in place before the call '
          '(a build in between), before no fixed headers and other headers '
          'in a new map, given again in $back after the call, loads '
          'nothing', (tester) async {
        serve();
        final headers = {'authorization': 'Bearer a'};
        Map<String, String>? given = headers;
        late StateSetter rebuild;
        await tester.pumpWidget(
          app(
            StatefulBuilder(
              builder: (context, setState) {
                rebuild = setState;
                return NetImage(url, headers: given);
              },
            ),
          ),
        );
        await settle(tester);
        headers['authorization'] = 'Bearer a2';
        rebuild(() {});
        await settle(tester);
        rebuild(() => given = null);
        await settle(tester);
        rebuild(() => given = {'authorization': 'Bearer c'});
        await settle(tester);
        final before = sent.length;
        await completed(tester, NetImage.clearAuthorized());
        await settle(tester);
        rebuild(
          () => given = back == 'the map'
              ? headers
              : {'authorization': 'Bearer a2'},
        );
        await settle(tester);
        await completed(tester, NetImage.evict(url));
        await settle(tester);
        expect(sent.skip(before), isEmpty);
        expect(widths(tester), isEmpty);
      });

      testWidgets('a token that the app refreshed in place before the call '
          '(a build in between), given again in $back after other headers '
          'that the widget got after the call, loads nothing', (tester) async {
        serve();
        final headers = {'authorization': 'Bearer a'};
        var given = headers;
        final rebuild = await pumpShared(tester, () => given);
        headers['authorization'] = 'Bearer a2';
        rebuild(() {});
        await settle(tester);
        await completed(tester, NetImage.clearAuthorized());
        await settle(tester);
        rebuild(() => given = {'authorization': 'Bearer c'});
        await settle(tester);
        expect(sent, ['Bearer a', 'Bearer c']);
        expect(widths(tester), [16]);
        rebuild(
          () => given = back == 'the map'
              ? headers
              : {'authorization': 'Bearer a2'},
        );
        await settle(tester);
        await completed(tester, NetImage.evict(url));
        await settle(tester);
        expect(sent, ['Bearer a', 'Bearer c']);
        expect(widths(tester), isEmpty);
        await expectNextUserGetsOwnImage(tester);
      });
    }

    testWidgets('headers that the widget did not have before the call load '
        'after it: other headers in a new map, those refreshed in place, '
        'and the next ones in a new map', (tester) async {
      serve();
      final headers = {'authorization': 'Bearer a'};
      var given = headers;
      final rebuild = await pumpShared(tester, () => given);
      headers['authorization'] = 'Bearer a2';
      rebuild(() {});
      await settle(tester);
      await completed(tester, NetImage.clearAuthorized());
      await settle(tester);
      final other = {'authorization': 'Bearer c'};
      rebuild(() => given = other);
      await settle(tester);
      other['authorization'] = 'Bearer c2';
      rebuild(() {});
      await completed(tester, NetImage.evict(url));
      await settle(tester);
      rebuild(() => given = {'authorization': 'Bearer b'});
      await settle(tester);
      await completed(tester, NetImage.evict(url));
      await settle(tester);
      expect(sent, ['Bearer a', 'Bearer c', 'Bearer c2', 'Bearer b']);
      expect(widths(tester), [16]);
    });

    testWidgets('a token that the app refreshed in place seven times before '
        'the call (builds in between), the map emptied in place after it: '
        'the second token given in a new map loads nothing (headers without '
        'credentials take no place among the last seven)', (tester) async {
      serve();
      final headers = {'authorization': 'Bearer a'};
      var given = headers;
      final rebuild = await pumpShared(tester, () => given);
      for (var i = 2; i < 9; i++) {
        headers['authorization'] = 'Bearer a$i';
        rebuild(() {});
        await settle(tester);
      }
      await completed(tester, NetImage.clearAuthorized());
      await settle(tester);
      headers.remove('authorization');
      rebuild(() {});
      await settle(tester);
      rebuild(() => given = {'authorization': 'Bearer a2'});
      await settle(tester);
      await completed(tester, NetImage.evict(url));
      await settle(tester);
      expect(sent.where((user) => user == 'Bearer a2'), isEmpty);
      expect(widths(tester), isEmpty);
    });

    testWidgets('the first token, seen again in place after another one, '
        'stays of before when seven more come: given again in a new map '
        'after the call, it loads nothing', (tester) async {
      serve();
      final headers = {'authorization': 'Bearer a'};
      var given = headers;
      final rebuild = await pumpShared(tester, () => given);
      for (final next in [
        'a2',
        'a',
        'a3',
        'a4',
        'a5',
        'a6',
        'a7',
        'a8',
        'a9',
      ]) {
        headers['authorization'] = 'Bearer $next';
        rebuild(() {});
        await settle(tester);
      }
      await completed(tester, NetImage.clearAuthorized());
      await settle(tester);
      final before = sent.length;
      rebuild(() => given = {'authorization': 'Bearer a'});
      await settle(tester);
      await completed(tester, NetImage.evict(url));
      await settle(tester);
      expect(sent.skip(before), isEmpty);
      expect(widths(tester), isEmpty);
    });

    testWidgets('a token refreshed in place and back to the first one, built '
        'again several times: the second one given in a new map after the '
        'call loads nothing (the first one seen again takes no place among '
        'the last seven)', (tester) async {
      serve();
      final headers = {'authorization': 'Bearer a'};
      var given = headers;
      final rebuild = await pumpShared(tester, () => given);
      headers['authorization'] = 'Bearer a2';
      rebuild(() {});
      await settle(tester);
      headers['authorization'] = 'Bearer a';
      for (var i = 0; i < 7; i++) {
        rebuild(() {});
        await settle(tester);
      }
      await completed(tester, NetImage.clearAuthorized());
      await settle(tester);
      final before = sent.length;
      rebuild(() => given = {'authorization': 'Bearer a2'});
      await settle(tester);
      await completed(tester, NetImage.evict(url));
      await settle(tester);
      expect(sent.skip(before), isEmpty);
      expect(widths(tester), isEmpty);
    });

    testWidgets('other headers in a new map after the call, changed in place '
        'to a token of before, load nothing', (tester) async {
      serve();
      final headers = {'authorization': 'Bearer a'};
      var given = headers;
      final rebuild = await pumpShared(tester, () => given);
      headers['authorization'] = 'Bearer a2';
      rebuild(() {});
      await settle(tester);
      await completed(tester, NetImage.clearAuthorized());
      await settle(tester);
      final other = {'authorization': 'Bearer c'};
      rebuild(() => given = other);
      await settle(tester);
      expect(sent, ['Bearer a', 'Bearer c']);
      other['authorization'] = 'Bearer a2';
      rebuild(() {});
      await settle(tester);
      await completed(tester, NetImage.evict(url));
      await settle(tester);
      expect(sent, ['Bearer a', 'Bearer c']);
      expect(widths(tester), isEmpty);
    });

    testWidgets('the headers of before with names in another case, in a new '
        'map after the call, load nothing', (tester) async {
      serve();
      var given = {'Authorization': 'Bearer a'};
      final rebuild = await pumpShared(tester, () => given);
      expect(sent, ['Bearer a']);
      await completed(tester, NetImage.clearAuthorized());
      await settle(tester);
      rebuild(() => given = {'authorization': 'Bearer a'});
      await settle(tester);
      rebuild(() => given = {'AUTHORIZATION': 'Bearer a'});
      await settle(tester);
      await completed(tester, NetImage.evict(url));
      await settle(tester);
      expect(sent, ['Bearer a']);
      expect(widths(tester), isEmpty);
      rebuild(() => given = {'authorization': 'Bearer b'});
      await settle(tester);
      expect(sent, ['Bearer a', 'Bearer b']);
      expect(widths(tester), [16]);
    });

    testWidgets('the headers of before in another order, in a new map after '
        'the call, load nothing', (tester) async {
      serve();
      var given = {'authorization': 'Bearer a', 'accept': 'image/png'};
      final rebuild = await pumpShared(tester, () => given);
      expect(sent, ['Bearer a']);
      await completed(tester, NetImage.clearAuthorized());
      await settle(tester);
      rebuild(
        () => given = {'accept': 'image/png', 'authorization': 'Bearer a'},
      );
      await settle(tester);
      await completed(tester, NetImage.evict(url));
      await settle(tester);
      expect(sent, ['Bearer a']);
      expect(widths(tester), isEmpty);
      rebuild(
        () => given = {'accept': 'image/png', 'authorization': 'Bearer b'},
      );
      await settle(tester);
      expect(sent, ['Bearer a', 'Bearer b']);
      expect(widths(tester), [16]);
    });

    testWidgets('a new map after the call with the headers of before, that '
        'the app then refreshes in place with another token, loads nothing', (
      tester,
    ) async {
      serve();
      var given = {'authorization': 'Bearer a'};
      final rebuild = await pumpShared(tester, () => given);
      await completed(tester, NetImage.clearAuthorized());
      await settle(tester);
      final again = {'authorization': 'Bearer a'};
      rebuild(() => given = again);
      await settle(tester);
      again['authorization'] = 'Bearer a2';
      rebuild(() {});
      await settle(tester);
      await completed(tester, NetImage.evict(url));
      await settle(tester);
      expect(sent, ['Bearer a']);
      expect(widths(tester), isEmpty);
    });

    testWidgets('a widget built many times with the same headers before the '
        'call is held after it, and logs why once', (tester) async {
      serve();
      final logs = <NetLogRecord>[];
      NetImage.configure(logLevel: LogLevel.info, onLog: logs.add);
      final given = {'authorization': 'Bearer a'};
      final rebuild = await pumpShared(tester, () => given);
      // Each build notes the headers again: what the widget keeps of them
      // does not grow.
      for (var i = 0; i < 40; i++) {
        rebuild(() {});
        await tester.pump();
      }
      await settle(tester);
      expect(sent, ['Bearer a']);
      await completed(tester, NetImage.clearAuthorized());
      await settle(tester);
      for (var i = 0; i < 3; i++) {
        rebuild(() {});
        await settle(tester);
        await completed(tester, NetImage.evict(url));
        await settle(tester);
      }
      expect(sent, ['Bearer a']);
      expect(widths(tester), isEmpty);
      final held = [
        for (final record in logs)
          if (record.message.contains('is not loaded')) record,
      ];
      expect(held, hasLength(1));
      expect(held.single.level, LogLevel.info);
      expect(held.single.message, isNot(contains('Bearer')));
    });

    for (final again in ['seen again', 'not seen again']) {
      final outcome = again == 'seen again'
          ? 'loads nothing'
          : 'loads (beyond the last seven different ones)';
      testWidgets('a token that the app refreshed in place many times before '
          'the call ($again at a later build), given in a new map after it, '
          '$outcome', (tester) async {
        serve();
        final headers = {'authorization': 'Bearer a'};
        var given = headers;
        final rebuild = await pumpShared(tester, () => given);
        for (var i = 2; i < 9; i++) {
          headers['authorization'] = 'Bearer a$i';
          rebuild(() {});
          await settle(tester);
        }
        if (again == 'seen again') {
          headers['authorization'] = 'Bearer a2';
          rebuild(() {});
          await settle(tester);
        }
        headers['authorization'] = 'Bearer a9';
        rebuild(() {});
        await settle(tester);
        await completed(tester, NetImage.clearAuthorized());
        await settle(tester);
        headers.remove('authorization');
        rebuild(() => given = {'authorization': 'Bearer a2'});
        await settle(tester);
        await completed(tester, NetImage.evict(url));
        await settle(tester);
        // Beyond the last seven, a token is forgotten (see the docs).
        expect(sent.contains('Bearer a2'), again == 'not seen again');
      });
    }

    testWidgets('the token before the last of a map that the app refreshed '
        'in place many times before the call (builds in between), given in '
        'a new map after it, loads nothing', (tester) async {
      serve();
      final headers = {'authorization': 'Bearer a'};
      var given = headers;
      final rebuild = await pumpShared(tester, () => given);
      for (var i = 2; i < 11; i++) {
        headers['authorization'] = 'Bearer a$i';
        rebuild(() {});
        await settle(tester);
      }
      await completed(tester, NetImage.clearAuthorized());
      await settle(tester);
      headers.remove('authorization');
      rebuild(() => given = {'authorization': 'Bearer a9'});
      await settle(tester);
      await completed(tester, NetImage.evict(url));
      await settle(tester);
      expect(sent, ['Bearer a']);
      expect(widths(tester), isEmpty);
    });

    testWidgets('the first token of a widget whose first URL is not valid, '
        'refreshed in place before the call, loads nothing when given in a '
        'new map after it', (tester) async {
      serve();
      final headers = {'authorization': 'Bearer a'};
      var given = headers;
      var target = 'not a url';
      late StateSetter rebuild;
      await tester.pumpWidget(
        app(
          StatefulBuilder(
            builder: (context, setState) {
              rebuild = setState;
              return NetImage(target, headers: given);
            },
          ),
        ),
      );
      await settle(tester);
      headers['authorization'] = 'Bearer a2';
      rebuild(() => target = url);
      await settle(tester);
      await completed(tester, NetImage.clearAuthorized());
      await settle(tester);
      headers.remove('authorization');
      rebuild(() => given = {'authorization': 'Bearer a'});
      await settle(tester);
      await completed(tester, NetImage.evict(url));
      await settle(tester);
      expect(sent, ['Bearer a2']);
      expect(widths(tester), isEmpty);
    });

    testWidgets('fixed headers without credentials load as before after '
        'a call', (tester) async {
      serve();
      await tester.pumpWidget(
        app(const NetImage(url, headers: {'x-app': 'one'})),
      );
      await load(tester);
      await tester.pumpAndSettle();
      await completed(tester, NetImage.clearAuthorized());
      await completed(tester, NetImage.evict(url));
      await load(tester);
      await tester.pumpAndSettle();
      expect(sent, [null, null]);
      expect(widths(tester), [16]);
    });

    testWidgets('such a widget that still showed an image (one decoded for '
        'a widget without credentials) shows it no more once it would load '
        'again', (tester) async {
      serve();
      Widget screen({required bool second}) => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const NetImage(url),
          if (second)
            NetImage(
              url,
              headers: const {'authorization': 'Bearer a'},
              errorBuilder: (context, error, retry) => const Text('ERROR'),
            ),
        ],
      );
      await tester.pumpWidget(app(screen(second: false)));
      await load(tester);
      await tester.pumpAndSettle();
      // The second one finds the image decoded: it loads nothing, and does
      // not count as one of an authorized request.
      await tester.pumpWidget(app(screen(second: true)));
      await load(tester);
      await tester.pumpAndSettle();
      expect(sent, [null]);
      expect(widths(tester), [16, 16]);
      await completed(tester, NetImage.clearAuthorized());
      await load(tester);
      await tester.pumpAndSettle();
      expect(widths(tester), [16, 16]);
      // A refresh loads both again, keeping what they show meanwhile: the
      // second one does not load, and keeps nothing.
      await completed(tester, NetImage.refresh(url));
      await load(tester);
      await tester.pumpAndSettle();
      expect(sent, [null, null]);
      expect(widths(tester), [16]);
      expect(find.text('ERROR'), findsOneWidget);
    });

    testWidgets('the thumbnail of such a widget is not loaded either', (
      tester,
    ) async {
      serve();
      const thumbnail = 'https://example.com/a-small.png';
      final sentForThumbnail = <String?>[];
      images.network.on(thumbnail, (request) async {
        sentForThumbnail.add(request.headers['authorization']);
        return FakeResponse(200, body: ofA, headers: png);
      });
      const otherThumbnail = 'https://example.com/a-smaller.png';
      images.network.on(otherThumbnail, (request) async {
        sentForThumbnail.add(request.headers['authorization']);
        return FakeResponse(200, body: ofA, headers: png);
      });
      Widget image(String thumbnailUrl) => NetImage(
        url,
        thumbnailUrl: thumbnailUrl,
        headers: const {'authorization': 'Bearer a'},
      );
      await tester.pumpWidget(app(image(thumbnail)));
      await load(tester);
      await tester.pumpAndSettle();
      expect(sentForThumbnail, ['Bearer a']);
      await completed(tester, NetImage.clearAuthorized());
      await load(tester);
      await tester.pumpAndSettle();
      // Also when only its thumbnail changes.
      await tester.pumpWidget(app(image(otherThumbnail)));
      await load(tester);
      await tester.pumpAndSettle();
      expect(sent, ['Bearer a']);
      expect(sentForThumbnail, ['Bearer a']);
      expect(widths(tester), isEmpty);
    });

    testWidgets('not while another clearAuthorized is in progress, and '
        'with a frame of its own once the last one ended', (tester) async {
      serve();
      await tester.pumpWidget(app(NetImage(url, headersBuilder: tokenHeaders)));
      await load(tester);
      await tester.pumpAndSettle();
      // A second call that has not ended.
      final end = hold();
      await completed(
        tester,
        NetImage.clearAuthorized().then((_) => token = 'Bearer b'),
      );
      await load(tester);
      await tester.pumpAndSettle();
      // The first one ended, and frames came: nothing is loaded yet, and
      // nothing of the user who signed out is shown.
      expect(sent, ['Bearer a']);
      expect(widths(tester), isEmpty);
      // Nor by what loads a widget again otherwise: an eviction, a hot
      // reload, a change of what it depends on.
      await completed(tester, NetImage.evict(url));
      unawaited(tester.binding.reassembleApplication());
      await tester.pump();
      await tester.pumpWidget(
        app(NetImage(url, headersBuilder: tokenHeaders), devicePixelRatio: 2),
      );
      await load(tester);
      await tester.pumpAndSettle();
      expect(sent, ['Bearer a']);
      expect(widths(tester), isEmpty);
      expect(tester.binding.hasScheduledFrame, isFalse);
      end();
      // No frame was due: one is asked for.
      expect(tester.binding.hasScheduledFrame, isTrue);
      expect(sent, ['Bearer a']);
      await load(tester);
      await tester.pumpAndSettle();
      expect(sent, ['Bearer a', 'Bearer b']);
      expect(widths(tester), [16]);
    });

    testWidgets('not before clearAuthorized ended, however many frames '
        'come while it clears a slow cache', (tester) async {
      serve();
      // A cache of its own: the fake would take the place of it.
      NetImage.debugOverride = null;
      final store = _GatedStore();
      final slow = NetCache(
        store: store,
        client: images.network,
        clock: images.clock.now,
        logLevel: LogLevel.none,
      );
      addTearDown(slow.close);
      await tester.pumpWidget(
        app(NetImage(url, cache: slow, headersBuilder: tokenHeaders)),
      );
      await load(tester);
      await tester.pumpAndSettle();
      expect(widths(tester), [8]);
      await completed(tester, slow.flush());
      store.gate = Completer<void>();
      // Whatever happens, the store is let go before the test ends: a
      // cache that waits for it cannot be closed.
      try {
        var ended = false;
        final signingOut = NetImage.clearAuthorized(cache: slow)
            .then((removed) {
              ended = true;
              token = 'Bearer b';
              return removed;
            });
        await load(tester);
        await tester.pumpAndSettle();
        // The cache is not cleared yet: no request, and nothing shown.
        expect(ended, isFalse);
        expect(sent, ['Bearer a']);
        expect(widths(tester), isEmpty);
        store.gate!.complete();
        expect(await completed(tester, signingOut), 1);
        await load(tester);
        await tester.pumpAndSettle();
        expect(sent, ['Bearer a', 'Bearer b']);
        expect(widths(tester), [16]);
      } finally {
        store.release();
        await load(tester);
      }
    });

    for (final builder in [true, false]) {
      testWidgets('a parsed image that is kept is not given, during the '
          'call, to a load that may send credentials '
          '(${builder ? 'a headersBuilder' : 'headers'})', (tester) async {
        final format = GatedFormat();
        NetImage.configure(formats: [format]);
        images.network.on(url, (request) {
          sent.add(request.headers['authorization']);
          return FakeResponse(200, body: utf8.encode('TEST 8'), headers: png);
        });
        // A cache of its own: the fake would take the place of it.
        NetImage.debugOverride = null;
        final store = _GatedStore();
        final slow = NetCache(
          store: store,
          client: images.network,
          clock: images.clock.now,
          logLevel: LogLevel.none,
        );
        addTearDown(slow.close);
        // An image without credentials: its parsed image is kept, and stays
        // at the sign-out.
        await tester.pumpWidget(app(NetImage(url, cache: slow)));
        await load(tester);
        await tester.pumpAndSettle();
        await completed(tester, slow.flush());
        await tester.pumpWidget(app(const SizedBox()));
        await tester.pump();
        expect(sent, [null]);
        store.gate = Completer<void>();
        // Whatever happens, the store is let go before the test ends: a
        // cache that waits for it cannot be closed.
        try {
          final signingOut = NetImage.clearAuthorized(cache: slow);
          await load(tester);
          expect(format.parsed.single.disposed, isFalse);
          final direct = Direct(
            builder
                ? NetImageProvider(
                    url,
                    cache: slow,
                    headersBuilder: tokenHeaders,
                  )
                : NetImageProvider(
                    url,
                    cache: slow,
                    headers: const {'authorization': 'Bearer a'},
                  ),
          );
          addTearDown(direct.close);
          await load(tester);
          // Not from the parsed image either: the load waits.
          expect(direct.images, isEmpty);
          store.gate!.complete();
          await completed(tester, signingOut);
          await load(tester);
          expect(direct.errors, isEmpty);
          expect(direct.images, [1], reason: 'the empty image');
          expect(sent, [null]);
        } finally {
          store.release();
          await load(tester);
        }
      });
    }

    testWidgets('with no sign-out in progress, a load with a '
        'headersBuilder is given the parsed image that is kept at once, as '
        'before', (tester) async {
      final format = GatedFormat();
      NetImage.configure(formats: [format]);
      serve(bodyOfA: utf8.encode('TEST 8'), bodyOfB: utf8.encode('TEST 16'));
      var built = 0;
      Future<Map<String, String>> counted() async {
        built++;
        return {'authorization': token};
      }

      await tester.pumpWidget(app(NetImage(url, headersBuilder: counted)));
      await load(tester);
      await tester.pumpAndSettle();
      await tester.pumpWidget(app(const SizedBox()));
      await tester.pump();
      PaintingBinding.instance.imageCache
        ..clear()
        ..clearLiveImages();
      expect(sent, ['Bearer a']);
      expect(built, 1);
      final direct = Direct(NetImageProvider(url, headersBuilder: counted));
      addTearDown(direct.close);
      // In the same run: no request, and the builder is not asked.
      expect(direct.images, [8]);
      expect(sent, ['Bearer a']);
      expect(built, 1);
    });

    testWidgets('a load without headers that read the stored response of '
        'an authorized request before the call, and is still decoding when '
        'the call ends, gives its image to nobody', (tester) async {
      final format = GatedFormat();
      NetImage.configure(formats: [format]);
      serve(bodyOfA: utf8.encode('TEST 8'), bodyOfB: utf8.encode('TEST 16'));
      // Two caches of their own (the fake would take the place of them):
      // the default one, which is cleared slowly, and one of the app's
      // own, which has the image.
      NetImage.debugOverride = null;
      final store = _GatedStore();
      NetCache make(CacheStore store) => NetCache(
        store: store,
        client: images.network,
        clock: images.clock.now,
        logLevel: LogLevel.none,
      );
      NetImageGlobals.diskCache = make(store);
      addTearDown(NetImageGlobals.reset);
      final own = make(MemoryStore());
      addTearDown(own.close);
      final first = Direct(
        NetImageProvider(
          url,
          cache: own,
          headers: const {'authorization': 'Bearer a'},
        ),
      );
      await load(tester);
      expect(first.images, [8]);
      first.close();
      await completed(tester, own.flush());
      expect(sent, ['Bearer a']);
      store.gate = Completer<void>();
      // Whatever happens, the store is let go before the test ends: a
      // cache that waits for it cannot be closed.
      try {
        // No headers: its cache answers with the response of the user,
        // which is being parsed when the call starts. (A load that starts
        // during the call waits for its cache to remove it.) What the
        // first load decoded is forgotten, so that it loads.
        PaintingBinding.instance.imageCache
          ..clear()
          ..clearLiveImages();
        NetImageRegistry.evictVariants(NetCache.keyOf(url));
        format.gate = Completer<void>();
        final direct = Direct(NetImageProvider(url, cache: own));
        addTearDown(direct.close);
        await load(tester);
        expect(format.started, hasLength(1), reason: 'it is being parsed');
        expect(sent, ['Bearer a']);
        final signingOut = NetImage.clearAuthorized();
        await load(tester);
        store.gate!.complete();
        await completed(tester, signingOut);
        format.gate!.complete();
        await load(tester);
        expect(direct.errors, isEmpty);
        expect(direct.images, [1], reason: 'the empty image');
      } finally {
        store.release();
        final parsing = format.gate;
        if (parsing != null && !parsing.isCompleted) parsing.complete();
        await load(tester);
      }
    });

    testWidgets('a widget that waits is not loaded earlier by '
        'NetImage.refresh, called between the end of the sign-out and the '
        'next frame', (tester) async {
      serve(
        headers: const {
          'cache-control': 'no-store',
          'content-type': 'image/png',
        },
      );
      await tester.pumpWidget(app(NetImage(url, headersBuilder: tokenHeaders)));
      await load(tester);
      await tester.pumpAndSettle();
      expect(sent, ['Bearer a']);
      // The call ends with no frame in between.
      var ended = false;
      unawaited(NetImage.clearAuthorized().then((_) => ended = true));
      for (var i = 0; !ended && i < 200; i++) {
        await tester.idle();
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      }
      expect(ended, isTrue);
      // The app has not changed its token yet.
      unawaited(NetImage.refresh(url));
      for (var i = 0; i < 5; i++) {
        await tester.idle();
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      }
      expect(sent, ['Bearer a']);
      token = 'Bearer b';
      await load(tester);
      await tester.pumpAndSettle();
      expect(sent, ['Bearer a', 'Bearer b']);
      expect(widths(tester), [16]);
    });

    testWidgets('a widget that is given another URL while it waits loads '
        'that one, after the sign-out ended', (tester) async {
      const other = 'https://example.com/other.png';
      serve();
      final sentOther = <String?>[];
      images.network.on(other, (request) {
        sentOther.add(request.headers['authorization']);
        return FakeResponse(
          200,
          body: FakeNetImage.solidPng(12, 12),
          headers: png,
        );
      });
      await tester.pumpWidget(app(NetImage(url, headersBuilder: tokenHeaders)));
      await load(tester);
      await tester.pumpAndSettle();
      final end = hold();
      await completed(tester, NetImage.clearAuthorized());
      await tester.pumpWidget(
        app(NetImage(other, headersBuilder: tokenHeaders)),
      );
      await load(tester);
      await tester.pumpAndSettle();
      expect(sentOther, isEmpty);
      expect(widths(tester), isEmpty);
      token = 'Bearer b';
      end();
      await load(tester);
      await tester.pumpAndSettle();
      expect(sentOther, ['Bearer b']);
      expect(sent, ['Bearer a']);
      expect(widths(tester), [12]);
    });

    testWidgets('while it waits, the widget shows its placeholder: not the '
        'image it kept from the URL before', (tester) async {
      const before = 'https://example.com/before.png';
      images.network.on(
        before,
        (request) => FakeResponse(200, body: ofB, headers: png),
      );
      final response = Completer<void>();
      serve(responseOfA: response.future);
      Widget image(String target) => NetImage(
        target,
        headers: const {'authorization': 'Bearer a'},
        keepOldImageOnUrlChange: true,
        placeholder: const Text('PLACEHOLDER'),
        placeholderDelay: Duration.zero,
      );
      await tester.pumpWidget(app(image(before)));
      await load(tester);
      await tester.pumpAndSettle();
      expect(widths(tester), [16]);
      // The next URL loads: the image of the URL before stays meanwhile.
      await tester.pumpWidget(app(image(url)));
      await load(tester);
      expect(sent, ['Bearer a']);
      expect(widths(tester), [16]);
      expect(find.text('PLACEHOLDER'), findsNothing);
      hold();
      await completed(tester, NetImage.clearAuthorized());
      await tester.pump();
      expect(widths(tester), isEmpty);
      expect(find.text('PLACEHOLDER'), findsOneWidget);
      response.complete();
    });

    testWidgets('while it waits, the widget shows its placeholder in place '
        'of the image it showed', (tester) async {
      serve();
      await tester.pumpWidget(
        app(
          const NetImage(
            url,
            headers: {'authorization': 'Bearer a'},
            placeholder: Text('PLACEHOLDER'),
            placeholderDelay: Duration.zero,
          ),
        ),
      );
      await load(tester);
      await tester.pumpAndSettle();
      expect(widths(tester), [8]);
      expect(find.text('PLACEHOLDER'), findsNothing);
      hold();
      await completed(tester, NetImage.clearAuthorized());
      await tester.pump();
      expect(widths(tester), isEmpty);
      expect(find.text('PLACEHOLDER'), findsOneWidget);
    });

    testWidgets('an animation that is shown stops at the call: no frame of '
        'the user who signed out comes while the widget waits', (tester) async {
      serve(bodyOfA: Uint8List.fromList(animatedGif));
      await tester.pumpWidget(app(NetImage(url, headersBuilder: tokenHeaders)));
      await load(tester);
      expect(widths(tester), [4]);
      final end = hold();
      await completed(tester, NetImage.clearAuthorized());
      for (var i = 0; i < 3; i++) {
        await tester.pump(const Duration(milliseconds: 150));
        await load(tester);
        expect(widths(tester), isEmpty);
      }
      token = 'Bearer b';
      end();
      await load(tester);
      await tester.pumpAndSettle();
      expect(widths(tester), [16]);
    });

    testWidgets('two calls of clearAuthorized, the second before the '
        'frame that follows the first: the widget loads again once', (
      tester,
    ) async {
      serve();
      await tester.pumpWidget(app(NetImage(url, headersBuilder: tokenHeaders)));
      await load(tester);
      await tester.pumpAndSettle();
      // No frame between the two calls, nor before both ended.
      final first = NetImage.clearAuthorized();
      final second = NetImage.clearAuthorized();
      var ended = 0;
      unawaited(first.then((_) => ended++));
      unawaited(second.then((_) => ended++));
      for (var i = 0; i < 50 && ended < 2; i++) {
        await tester.idle();
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      }
      expect(ended, 2);
      expect(sent, ['Bearer a']);
      token = 'Bearer b';
      await load(tester);
      await tester.pumpAndSettle();
      expect(sent, ['Bearer a', 'Bearer b']);
      expect(widths(tester), [16]);
    });

    testWidgets('with a cache given to clearAuthorized', (tester) async {
      serve();
      await tester.pumpWidget(app(NetImage(url, headersBuilder: tokenHeaders)));
      await load(tester);
      await tester.pumpAndSettle();
      await completed(
        tester,
        NetImage.clearAuthorized(cache: images.cache)
            .then((_) => token = 'Bearer b'),
      );
      await load(tester);
      await tester.pumpAndSettle();
      expect(sent, ['Bearer a', 'Bearer b']);
      expect(widths(tester), [16]);
    });

    testWidgets('a widget whose load ended for the sign-out later (its '
        'headers were not built yet) loads again after the next frame, '
        'and not when another provider is given to it meanwhile', (
      tester,
    ) async {
      serve();
      final building = Completer<void>();
      Future<Map<String, String>> held() async {
        final mine = token;
        await building.future;
        return {'authorization': mine};
      }

      await tester.pumpWidget(app(NetImage(url, headersBuilder: held)));
      await tester.pump();
      await signOut(tester);
      building.complete();
      // The load ends: the widget is told, with no frame in between.
      await tester.idle();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.idle();
      expect(sent, isEmpty);
      await load(tester);
      await tester.pumpAndSettle();
      expect(sent, ['Bearer b']);
      expect(widths(tester), [16]);
    });
  });

  group('the thumbnail:', () {
    const thumbUrl = 'https://example.com/a-small.png';
    late List<String?> sentThumb;

    setUp(() {
      sentThumb = [];
      images.network.on(thumbUrl, (request) {
        final user = request.headers['authorization'];
        sentThumb.add(user);
        return FakeResponse(
          200,
          body: FakeNetImage.solidPng(
            user == 'Bearer a' ? 4 : 12,
            user == 'Bearer a' ? 4 : 12,
          ),
          headers: png,
        );
      });
    });

    testWidgets('the thumbnail of the user who signed out is not shown '
        'while the image of the next user loads, or fails', (tester) async {
      final response = Completer<void>();
      images.network.on(url, (request) async {
        final user = request.headers['authorization'];
        sent.add(user);
        if (user == 'Bearer a') {
          await response.future;
          return FakeResponse(200, body: ofA, headers: png);
        }
        return FakeResponse(403);
      });
      await tester.pumpWidget(
        app(
          NetImage(url, thumbnailUrl: thumbUrl, headersBuilder: tokenHeaders),
        ),
      );
      await load(tester);
      await tester.pumpAndSettle();
      expect(widths(tester), [4]);
      await signOut(tester);
      await tester.pump();
      expect(widths(tester), isNot(contains(4)));
      await load(tester);
      await tester.pumpAndSettle();
      // The image of the next user failed: their thumbnail stays.
      expect(sent, ['Bearer a', 'Bearer b']);
      expect(sentThumb, ['Bearer a', 'Bearer b']);
      expect(widths(tester), [12]);
      response.complete();
    });

    testWidgets('a thumbnail whose load ended for the sign-out later is '
        'not shown: the widget loads again', (tester) async {
      serve();
      final building = [Completer<void>(), Completer<void>()];
      var calls = 0;
      await tester.pumpWidget(
        app(
          NetImage(
            url,
            thumbnailUrl: thumbUrl,
            headersBuilder: () async {
              final mine = token;
              // Neither the headers of the image nor those of the
              // thumbnail are built before the sign-out.
              final call = calls++;
              if (call < 2) await building[call].future;
              return {'authorization': mine};
            },
          ),
        ),
      );
      await tester.pump();
      expect(calls, 2);
      await signOut(tester);
      // The headers of the thumbnail come: its load ends.
      building[1].complete();
      await load(tester);
      await tester.pumpAndSettle();
      expect(sentThumb, ['Bearer b']);
      expect(sent, ['Bearer b']);
      expect(widths(tester), [16]);
      building[0].complete();
      await load(tester);
      expect(sent, ['Bearer b']);
    });

    testWidgets('an animated thumbnail that is shown stops at the call', (
      tester,
    ) async {
      const animatedUrl = 'https://example.com/a-moving.gif';
      images.network.on(
        animatedUrl,
        (request) => FakeResponse(
          200,
          body: Uint8List.fromList(animatedGif),
          headers: {...png, 'content-type': 'image/gif'},
        ),
      );
      // The image itself does not come.
      final response = Completer<void>();
      serve(responseOfA: response.future);
      await tester.pumpWidget(
        app(
          const NetImage(
            url,
            thumbnailUrl: animatedUrl,
            headers: {'authorization': 'Bearer a'},
          ),
        ),
      );
      await load(tester);
      expect(widths(tester), [4]);
      // As a second clearAuthorized that has not ended: the widget waits.
      NetImageRegistry.signOutStarted();
      addTearDown(NetImageRegistry.signOutEnded);
      await completed(tester, NetImage.clearAuthorized());
      for (var i = 0; i < 3; i++) {
        await tester.pump(const Duration(milliseconds: 150));
        await load(tester);
        expect(widths(tester), isEmpty);
      }
      response.complete();
    });

    testWidgets('a widget whose thumbnail alone is known as authorized at '
        'the sign-out drops it too', (tester) async {
      serve();
      final building = Completer<void>();
      var calls = 0;
      await tester.pumpWidget(
        app(
          NetImage(
            url,
            thumbnailUrl: thumbUrl,
            headersBuilder: () async {
              final mine = token;
              // The headers of the image are not built before the
              // sign-out; those of the thumbnail are.
              if (calls++ == 0) await building.future;
              return {'authorization': mine};
            },
          ),
        ),
      );
      await load(tester);
      await tester.pumpAndSettle();
      expect(sentThumb, ['Bearer a']);
      expect(sent, isEmpty);
      expect(widths(tester), [4]);
      await signOut(tester);
      await tester.pump();
      expect(widths(tester), isNot(contains(4)));
      await load(tester);
      await tester.pumpAndSettle();
      expect(sentThumb, ['Bearer a', 'Bearer b']);
      expect(sent, ['Bearer b']);
      expect(widths(tester), [16]);
      building.complete();
      await load(tester);
      expect(sent, ['Bearer b']);
    });
  });

  group('what clearAuthorized evicts:', () {
    const provider = NetImageProvider(
      url,
      headers: {'authorization': 'Bearer a'},
    );

    testWidgets('the decoded images are gone at the call, before the '
        'caches are cleared', (tester) async {
      serve();
      await tester.pumpWidget(
        app(const NetImage(url, headers: {'authorization': 'Bearer a'})),
      );
      await load(tester);
      await tester.pumpAndSettle();
      await tester.pumpWidget(app(const SizedBox()));
      await tester.pump();
      final cache = PaintingBinding.instance.imageCache;
      expect(cache.currentSize, 1);
      final signingOut = NetImage.clearAuthorized();
      expect(cache.currentSize, 0);
      await completed(tester, signingOut);
    });

    testWidgets('the parsed images of the keys are gone at the call too', (
      tester,
    ) async {
      final format = GatedFormat();
      NetImage.configure(formats: [format]);
      serve(bodyOfA: utf8.encode('TEST 8'), bodyOfB: utf8.encode('TEST 16'));
      await tester.pumpWidget(
        app(const NetImage(url, headers: {'authorization': 'Bearer a'})),
      );
      await load(tester);
      await tester.pumpAndSettle();
      await tester.pumpWidget(app(const SizedBox()));
      await tester.pump();
      // Kept, to be shown at once the next time.
      expect(format.parsed.single.disposed, isFalse);
      final signingOut = NetImage.clearAuthorized();
      // Not only when the cache tells that its responses are gone.
      expect(format.parsed.single.disposed, isTrue);
      await completed(tester, signingOut);
    });

    testWidgets('an image whose key only the cache knows at the sign-out '
        '(the registry forgot its note) is not shown any more', (tester) async {
      serve();
      await tester.pumpWidget(app(NetImage(url, headersBuilder: tokenHeaders)));
      await load(tester);
      await tester.pumpAndSettle();
      expect(widths(tester), [8]);
      await completed(tester, images.cache.flush());
      // The notes of the registry are gone.
      NetImageRegistry.takeAuthorized();
      expect(await signOut(tester), 1);
      await load(tester);
      await tester.pumpAndSettle();
      expect(sent, ['Bearer a', 'Bearer b']);
      expect(widths(tester), [16]);
    });

    // The two tests below evict with NetImage.evict, which goes by the
    // keys that the registry records (a sign-out empties the ImageCache
    // whatever is recorded).
    testWidgets('NetImage.evict: an image whose load made the registry '
        'forget keys', (tester) async {
      serve();
      addTearDown(() => NetImageRegistry.debugPruneAt = 256);
      // The note that the request is authorized, which comes inside the
      // load, is the one that makes the registry forget keys.
      NetImageRegistry.debugPruneAt = NetImageRegistry.debugRecorded + 1;
      final direct = Direct(provider);
      await load(tester);
      expect(direct.images, [8]);
      direct.close();
      final cache = PaintingBinding.instance.imageCache;
      expect(cache.currentSize, 1);
      token = 'Bearer b';
      await completed(tester, NetImage.evict(url));
      expect(cache.currentSize, 0);
      final later = Direct(
        const NetImageProvider(url, headers: {'authorization': 'Bearer b'}),
      );
      addTearDown(later.close);
      await load(tester);
      expect(later.images, [16]);
      expect(sent, ['Bearer a', 'Bearer b']);
    });

    testWidgets('NetImage.evict: an image whose key the registry forgot '
        'before its load started', (tester) async {
      serve();
      addTearDown(() => NetImageRegistry.debugPruneAt = 256);
      // The key is made first, and the load starts later, as when a list
      // is flung.
      NetImageRegistry.debugPruneAt = NetImageRegistry.debugRecorded;
      final key = await provider.obtainKey(ImageConfiguration.empty);
      await tester.pump();
      expect(NetImageRegistry.variantsOf(key.cacheKey), isEmpty);
      final got = <int>[];
      final listener = ImageStreamListener((info, _) {
        got.add(info.image.width);
        info.dispose();
      });
      final stream = ImageStream()..addListener(listener);
      // What a widget does once the fling is over.
      // ignore: invalid_use_of_protected_member
      provider.resolveStreamForKey(
        ImageConfiguration.empty,
        stream,
        key,
        (_, _) {},
      );
      await load(tester);
      expect(got, [8]);
      stream.removeListener(listener);
      final cache = PaintingBinding.instance.imageCache;
      expect(cache.statusForKey(key).keepAlive, isTrue);
      token = 'Bearer b';
      await completed(tester, NetImage.evict(url));
      expect(cache.statusForKey(key).tracked, isFalse);
      final later = Direct(
        const NetImageProvider(url, headers: {'authorization': 'Bearer b'}),
      );
      addTearDown(later.close);
      await load(tester);
      expect(later.images, [16]);
      expect(sent, ['Bearer a', 'Bearer b']);
    });

    testWidgets('an image that NetImage.put stored for the user who '
        'signed out, under a URL that was loaded with credentials', (
      tester,
    ) async {
      serve();
      await tester.pumpWidget(app(NetImage(url, headersBuilder: tokenHeaders)));
      await load(tester);
      await tester.pumpAndSettle();
      expect(widths(tester), [8]);
      await completed(
        tester,
        NetImage.put(
          url,
          FakeNetImage.solidPng(12, 12),
          freshFor: const Duration(hours: 1),
          contentType: 'image/png',
        ),
      );
      await load(tester);
      await tester.pumpAndSettle();
      expect(widths(tester), [12]);
      await tester.pumpWidget(app(const SizedBox()));
      await tester.pump();
      // The entry that put stored is counted.
      expect(await signOut(tester), 1);
      await tester.pumpWidget(app(NetImage(url, headersBuilder: tokenHeaders)));
      await load(tester);
      await tester.pumpAndSettle();
      expect(widths(tester), [16]);
      expect(sent, ['Bearer a', 'Bearer b']);
    });

    testWidgets('the entry of the next load of the key stays when an older '
        'load ends for the sign-out', (tester) async {
      serve();
      final building = Completer<void>();
      await tester.pumpWidget(
        app(
          NetImage(
            url,
            headersBuilder: () async {
              await building.future;
              return {'authorization': 'Bearer a'};
            },
          ),
        ),
      );
      await tester.pump();
      await signOut(tester);
      await tester.pumpWidget(app(const SizedBox()));
      await tester.pump();
      // The next user's widget starts its load, then the old one ends.
      await tester.pumpWidget(
        app(const NetImage(url, headers: {'authorization': 'Bearer b'})),
      );
      await tester.pump();
      building.complete();
      await load(tester);
      await tester.pumpAndSettle();
      expect(widths(tester), [16]);
      expect(sent, ['Bearer b']);
      await tester.pumpWidget(app(const SizedBox()));
      await tester.pump();
      // Still in the ImageCache for the next widget.
      expect(PaintingBinding.instance.imageCache.currentSize, 1);
    });
  });

  group('clearAll does all that clearAuthorized does:', () {
    const provider = NetImageProvider(
      url,
      headers: {'authorization': 'Bearer a'},
    );

    testWidgets('an Image whose load started before it shows the empty '
        'image, and no error', (tester) async {
      final response = Completer<void>();
      serve(responseOfA: response.future);
      await tester.pumpWidget(
        app(
          Image(
            image: provider,
            errorBuilder: (context, error, stack) => const Text('ERROR'),
          ),
        ),
      );
      await tester.pump();
      expect(sent, ['Bearer a']);
      await completed(tester, NetImage.clearAll());
      response.complete();
      await load(tester);
      expect(find.text('ERROR'), findsNothing);
      expect(widths(tester), [1]);
      final cache = PaintingBinding.instance.imageCache;
      expect(cache.currentSize, 0);
    });

    testWidgets('NetImage.precache of an image that was loading returns '
        'false', (tester) async {
      final response = Completer<void>();
      serve(responseOfA: response.future);
      late BuildContext context;
      await tester.pumpWidget(
        app(
          Builder(
            builder: (c) {
              context = c;
              return const SizedBox();
            },
          ),
        ),
      );
      bool? precached;
      unawaited(
        NetImage.precache(
          context,
          url,
          headers: const {'authorization': 'Bearer a'},
        ).then((ok) => precached = ok),
      );
      await tester.pump();
      await completed(tester, NetImage.clearAll());
      response.complete();
      await load(tester);
      expect(precached, isFalse);
      expect(PaintingBinding.instance.imageCache.currentSize, 0);
    });

    testWidgets('an app that awaits it and then changes its token sends no '
        'request with the old one (headersBuilder)', (tester) async {
      serve();
      await tester.pumpWidget(app(NetImage(url, headersBuilder: tokenHeaders)));
      await load(tester);
      await tester.pumpAndSettle();
      expect(widths(tester), [8]);
      // As a second call that has not ended: nothing is loaded again
      // before the token changes, whatever the order of the microtasks.
      NetImageRegistry.signOutStarted();
      var ended = false;
      addTearDown(() {
        if (!ended) NetImageRegistry.signOutEnded();
      });
      await completed(tester, NetImage.clearAll());
      await load(tester);
      expect(sent, ['Bearer a']);
      expect(widths(tester), isEmpty);
      token = 'Bearer b';
      ended = true;
      NetImageRegistry.signOutEnded();
      await load(tester);
      await tester.pumpAndSettle();
      expect(sent, ['Bearer a', 'Bearer b']);
      expect(widths(tester), [16]);
    });

    testWidgets('an app that awaits it and then builds its screen with '
        'other headers: no request with the old ones, and nothing of the '
        'user who signed out is stored again (headers)', (tester) async {
      serve();
      var headers = const {'authorization': 'Bearer a'};
      late StateSetter rebuild;
      await tester.pumpWidget(
        app(
          StatefulBuilder(
            builder: (context, setState) {
              rebuild = setState;
              return NetImage(url, headers: headers);
            },
          ),
        ),
      );
      await load(tester);
      await tester.pumpAndSettle();
      expect(widths(tester), [8]);
      await completed(
        tester,
        NetImage.clearAll().then((_) {
          rebuild(() => headers = const {'authorization': 'Bearer b'});
        }),
      );
      await load(tester);
      await tester.pumpAndSettle();
      expect(sent, ['Bearer a', 'Bearer b']);
      expect(widths(tester), [16]);
      // The next user's new widget gets their image too.
      await tester.pumpWidget(app(const SizedBox()));
      await tester.pumpWidget(
        app(
          const NetImage(
            url,
            key: ValueKey(2),
            headers: {'authorization': 'Bearer b'},
          ),
        ),
      );
      await load(tester);
      await tester.pumpAndSettle();
      expect(widths(tester), [16]);
      expect(sent.where((user) => user == 'Bearer a'), hasLength(1));
    });

    testWidgets('an app that awaits it and then removes its screen sends '
        'no request, and nothing is stored again', (tester) async {
      serve();
      var shown = true;
      late StateSetter rebuild;
      await tester.pumpWidget(
        app(
          StatefulBuilder(
            builder: (context, setState) {
              rebuild = setState;
              return shown
                  ? const NetImage(url, headers: {'authorization': 'Bearer a'})
                  : const SizedBox();
            },
          ),
        ),
      );
      await load(tester);
      await tester.pumpAndSettle();
      await completed(
        tester,
        NetImage.clearAll().then((_) => rebuild(() => shown = false)),
      );
      await load(tester);
      await tester.pumpAndSettle();
      expect(sent, ['Bearer a']);
      expect(await completed(tester, images.cache.count()), 0);
      expect(PaintingBinding.instance.imageCache.currentSize, 0);
      await expectNextUserGetsOwnImage(tester);
      expect(sent, ['Bearer a', 'Bearer b']);
    });

    testWidgets('an image without credentials loads again at once, as '
        'before', (tester) async {
      var requests = 0;
      images.network.on(url, (request) {
        requests++;
        return FakeResponse(200, body: ofA, headers: png);
      });
      await tester.pumpWidget(app(const NetImage(url)));
      await load(tester);
      await tester.pumpAndSettle();
      expect(requests, 1);
      // Not held by a sign-out in progress, which holds the images of
      // authorized requests.
      NetImageRegistry.signOutStarted();
      addTearDown(NetImageRegistry.signOutEnded);
      await completed(tester, NetImage.clearAll());
      await load(tester);
      await tester.pumpAndSettle();
      expect(requests, 2);
      expect(widths(tester), [8]);
    });
  });

  group('a cache of the app\'s own, with clearAuthorized or clearAll called '
      'without it:', () {
    const other = 'https://example.com/public.png';

    /// A cache that the app gives to its images; the default cache is
    /// another one.
    NetCache ownCache() {
      // Not the fake, which would take the place of every cache.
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
      images.network.on(
        other,
        (request) => FakeResponse(200, body: ofB, headers: png),
      );
      return own;
    }

    for (final method in ['clearAuthorized', 'clearAll']) {
      testWidgets('$method: the widget that stays and a new one show the '
          'image of the next user, and the response of the user who signed '
          'out is gone from the cache', (tester) async {
        serve();
        final own = ownCache();
        await tester.pumpWidget(
          app(
            Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                NetImage(url, cache: own, headersBuilder: tokenHeaders),
                // An image without credentials, in the same cache.
                NetImage(other, cache: own),
              ],
            ),
          ),
        );
        await load(tester);
        await tester.pumpAndSettle();
        expect(widths(tester), [8, 16]);
        await completed(tester, own.flush());
        expect(await completed(tester, own.count()), 2);
        token = 'Bearer b';
        if (method == 'clearAll') {
          await completed(tester, NetImage.clearAll());
        } else {
          // The response of the cache of its own is counted.
          expect(await completed(tester, NetImage.clearAuthorized()), 1);
        }
        // The response without credentials stays, also with clearAll,
        // which empties the default caches only.
        expect(await completed(tester, own.contains(other)), isTrue);
        await load(tester);
        await tester.pumpAndSettle();
        // The response of the user who signed out is gone from the cache:
        // the request of the next user went to the network.
        expect(sent, ['Bearer a', 'Bearer b']);
        expect(widths(tester), [16, 16]);
        // A new widget of the next user.
        await tester.pumpWidget(app(const SizedBox()));
        await tester.pumpWidget(
          app(
            NetImage(
              url,
              key: const ValueKey(2),
              cache: own,
              headersBuilder: tokenHeaders,
            ),
          ),
        );
        await load(tester);
        await tester.pumpAndSettle();
        expect(widths(tester), [16]);
        expect(sent.where((user) => user == 'Bearer a'), hasLength(1));
      });
    }

    testWidgets('a provider used directly notes its cache too', (tester) async {
      serve();
      final own = ownCache();
      final direct = Direct(
        NetImageProvider(
          url,
          cache: own,
          headers: const {'authorization': 'Bearer a'},
        ),
      );
      await load(tester);
      expect(direct.images, [8]);
      direct.close();
      await completed(tester, own.flush());
      expect(await completed(tester, own.count()), 1);
      expect(await completed(tester, NetImage.clearAuthorized()), 1);
      expect(await completed(tester, own.count()), 0);
    });

    testWidgets('a cache that was closed meanwhile is passed over, with no '
        'error', (tester) async {
      serve();
      final own = ownCache();
      final logs = <NetLogRecord>[];
      NetImage.configure(logLevel: LogLevel.debug, onLog: logs.add);
      await tester.pumpWidget(
        app(NetImage(url, cache: own, headersBuilder: tokenHeaders)),
      );
      await load(tester);
      await tester.pumpAndSettle();
      await tester.pumpWidget(app(const SizedBox()));
      await tester.pump();
      await completed(tester, own.close());
      expect(await completed(tester, NetImage.clearAuthorized()), 0);
      expect(
        logs.where(
          (record) =>
              record.level == LogLevel.warning ||
              record.level == LogLevel.error,
        ),
        isEmpty,
      );
      expect(PaintingBinding.instance.imageCache.currentSize, 0);
    });

    testWidgets('with a cache given to the call, the other caches are left '
        'alone', (tester) async {
      serve();
      final own = ownCache();
      final given = NetCache(
        store: MemoryStore(),
        client: images.network,
        clock: images.clock.now,
        logLevel: LogLevel.none,
      );
      addTearDown(given.close);
      await tester.pumpWidget(
        app(NetImage(url, cache: own, headersBuilder: tokenHeaders)),
      );
      await load(tester);
      await tester.pumpAndSettle();
      await completed(tester, own.flush());
      expect(
        await completed(tester, NetImage.clearAuthorized(cache: given)),
        0,
      );
      expect(await completed(tester, own.count()), 1);
    });
  });

  group('requests that the cache does not store:', () {
    for (final builder in [false, true]) {
      testWidgets('an image loaded with a Cookie and not stored (no-store) '
          'is not shown to the next user, with '
          '${builder ? 'a headersBuilder' : 'headers'}', (tester) async {
        var cookie = 'session=a';
        final cookies = <String?>[];
        images.network.on(url, (request) {
          final user = request.headers['cookie'];
          cookies.add(user);
          return FakeResponse(
            200,
            body: user == 'session=a' ? ofA : ofB,
            headers: {...png, 'cache-control': 'no-store'},
          );
        });
        Widget image() => builder
            ? NetImage(url, headersBuilder: () async => {'cookie': cookie})
            : NetImage(url, headers: {'cookie': cookie});
        await tester.pumpWidget(app(image()));
        await load(tester);
        await tester.pumpAndSettle();
        expect(widths(tester), [8]);
        await tester.pumpWidget(app(const SizedBox()));
        await tester.pump();
        expect(PaintingBinding.instance.imageCache.currentSize, 1);
        cookie = 'session=b';
        await completed(tester, NetImage.clearAuthorized());
        expect(PaintingBinding.instance.imageCache.currentSize, 0);
        await tester.pumpWidget(app(image()));
        await load(tester);
        await tester.pumpAndSettle();
        expect(widths(tester), [16]);
        expect(cookies, ['session=a', 'session=b']);
      });

      testWidgets('an image that is too large for its cache is not shown '
          'to the next user, with '
          '${builder ? 'a headersBuilder' : 'headers'}', (tester) async {
        serve();
        // A cache of its own: the fake would take the place of it.
        NetImage.debugOverride = null;
        expect(ofA.length, greaterThan(64));
        final small = NetCache(
          store: MemoryStore(maxBytes: 64),
          client: images.network,
          clock: images.clock.now,
          logLevel: LogLevel.none,
        );
        addTearDown(small.close);
        final loaded = <NetImageLoadInfo>[];
        Widget image() => builder
            ? NetImage(
                url,
                cache: small,
                headersBuilder: tokenHeaders,
                onLoad: loaded.add,
              )
            : NetImage(
                url,
                cache: small,
                headers: {'authorization': token},
                onLoad: loaded.add,
              );
        await tester.pumpWidget(app(image()));
        await load(tester);
        await tester.pumpAndSettle();
        expect(widths(tester), [8]);
        expect(
          loaded.single.cacheInfo!.notStoredReason,
          NotStoredReason.tooLarge,
        );
        expect(await completed(tester, small.count()), 0);
        await tester.pumpWidget(app(const SizedBox()));
        await tester.pump();
        expect(PaintingBinding.instance.imageCache.currentSize, 1);
        token = 'Bearer b';
        expect(
          await completed(tester, NetImage.clearAuthorized(cache: small)),
          0,
        );
        expect(PaintingBinding.instance.imageCache.currentSize, 0);
        await tester.pumpWidget(app(image()));
        await load(tester);
        await tester.pumpAndSettle();
        expect(widths(tester), [16]);
        expect(sent, ['Bearer a', 'Bearer b']);
      });
    }
  });
}

/// A store in memory whose list of entries waits for [gate].
final class _GatedStore extends CacheStore {
  final inner = MemoryStore();
  Completer<void>? gate;

  /// Ends the wait of [entries]: a test that fails while it holds the
  /// store does not leave the cache waiting when it is closed.
  void release() {
    final gate = this.gate;
    if (gate != null && !gate.isCompleted) gate.complete();
  }

  @override
  int get maxBytes => inner.maxBytes;

  @override
  int? get maxEntries => inner.maxEntries;

  @override
  Duration? get maxUnusedAge => inner.maxUnusedAge;

  @override
  Future<List<CacheEntry>> variants(String key) => inner.variants(key);

  @override
  Future<CacheEntry?> get(String id) => inner.get(id);

  @override
  Future<List<CacheEntry>> entries() async {
    await gate?.future;
    return inner.entries();
  }

  @override
  Future<StoredResponse?> openRead(CacheEntry entry) => inner.openRead(entry);

  @override
  Future<CacheWriter> openWrite(CacheEntry entry) => inner.openWrite(entry);

  @override
  Future<void> update(CacheEntry entry) => inner.update(entry);

  @override
  Future<void> touch(String id, DateTime time) => inner.touch(id, time);

  @override
  Future<void> remove(String id) => inner.remove(id);

  @override
  Future<void> clear() => inner.clear();

  @override
  Future<int> totalBytes() => inner.totalBytes();

  @override
  Future<void> flush() => inner.flush();

  @override
  Future<void> close() => inner.close();
}

/// A codec whose first frame waits for [frame]; with [frames], an
/// animation of that many frames, which repeats for ever.
final class _HeldCodec implements ui.Codec {
  _HeldCodec(this.inner, this.frame, this.decoding, {this.frames});

  final ui.Codec inner;
  final Future<void> frame;
  final Completer<void> decoding;
  final int? frames;

  /// The frames decoded so far, and the last of them.
  var decoded = 0;
  ui.FrameInfo? last;
  var disposed = false;

  @override
  int get frameCount => frames ?? inner.frameCount;

  @override
  int get repetitionCount => frames == null ? inner.repetitionCount : -1;

  @override
  Future<ui.FrameInfo> getNextFrame() async {
    decoded++;
    final next = last = await inner.getNextFrame();
    if (!decoding.isCompleted) decoding.complete();
    await frame;
    return next;
  }

  @override
  void dispose() {
    disposed = true;
    inner.dispose();
  }
}
