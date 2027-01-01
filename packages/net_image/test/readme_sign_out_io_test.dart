// The steps of a sign-out that the README of net_cache tells, in an app that
// shows its images with this package: one with a cache for each user, and the
// call when the app starts and no user is signed in, also one that fails.
@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:net_cache/io.dart';
import 'package:net_cache/net_cache.dart' show NetCacheCancelledException;
import 'package:net_image/net_image.dart';
import 'package:net_image/src/global.dart';
import 'package:net_image/testing.dart';

import 'readme_per_user.dart';

/// The sizes of the images of each user, and of nobody.
const _sizes = {'A': 8, 'B': 16, null: 32};

String _url(int image) => 'https://example.com/me/$image.png';

/// Puts the directory that the example names below [root].
base class _Directories extends IOOverrides {
  _Directories(this.root);

  final Directory root;

  @override
  Directory createDirectory(String path) =>
      super.createDirectory(path.replaceFirst('/path/to/cache', root.path));
}

/// Deletes [entity]. (On Windows, a file can stay open for a moment after the
/// cache has closed.)
Future<void> _delete(FileSystemEntity entity) async {
  for (var i = 0; entity.existsSync(); i++) {
    try {
      entity.deleteSync(recursive: true);
    } on FileSystemException {
      if (i == 50) rethrow;
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
  }
}

/// The server, and the HTTP clients of an app.
class _Net {
  /// Whether each client keeps the credentials of the user it was made for,
  /// and does not send those of the user who is signed in (as a browser does).
  var ownCredentials = false;

  /// Who is signed in.
  String? user;

  /// Who asked for an image, in turn, and for which.
  final sent = <String?>[];
  final urls = <String>[];

  /// Whether the server refuses, or keeps waiting, the requests of A.
  var refuses = false;
  var waits = false;

  /// Whether the cache asks the server for an image that it has, after it has
  /// returned it.
  var stale = false;
  final answer = Completer<void>();

  /// The user of each client that keeps its own cookies.
  final _owners = <http.Client, String?>{};

  http.Client client() {
    late final http.Client client;
    client = FakeNetwork(
      fallback: (request) {
        urls.add('${request.url}');
        return _respond(ownCredentials ? _owners[client] : user);
      },
    );
    return client;
  }

  /// The server signs [user] in with [client].
  Future<String?> signIn(http.Client client, String user) async =>
      this.user = _owners[client] = user;

  Future<FakeResponse> _respond(String? by) async {
    sent.add(by);
    if (by == 'A' && refuses) return FakeResponse(503);
    if (by == 'A' && waits) await answer.future;
    final size = _sizes[by]!;
    return FakeResponse(
      200,
      body: FakeNetImage.solidPng(size, size),
      headers: {
        'cache-control': stale
            ? 'max-age=0, stale-while-revalidate=600'
            : 'max-age=600',
        'content-type': 'image/png',
      },
    );
  }
}

/// The widths of the images that are shown, 0 for an error.
List<int> _shown(WidgetTester tester) => [
  for (final image in tester.widgetList<RawImage>(find.byType(RawImage)))
    ?image.image?.width,
  for (final _ in find.text('error').evaluate()) 0,
];

/// Pumps until [condition] holds (2,000 turns at most).
Future<void> _until(WidgetTester tester, bool Function() condition) async {
  for (var i = 0; !condition() && i < 2000; i++) {
    await tester.pump(const Duration(milliseconds: 10));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 1)),
    );
  }
  expect(condition(), isTrue);
}

/// Pumps until the images of [user], and no others, are shown, with none of
/// another user on the way. (A load that ended can show an error for a moment.)
Future<void> _untilShown(WidgetTester tester, String user) async {
  await _until(tester, () {
    final shown = _shown(tester);
    expect(shown, everyElement(anyOf(0, _sizes[user], _sizes[null])));
    return shown.length == _images &&
        shown.every((width) => width == _sizes[user]);
  });
}

/// Waits for [future] while the test's fake clock runs.
Future<T> _completed<T>(WidgetTester tester, Future<T> future) async {
  var done = false;
  future.whenComplete(() => done = true).ignore();
  await _until(tester, () => done);
  return future;
}

const _images = 8;

Future<void> _show(WidgetTester tester, {NetImageMode? mode}) =>
    tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Wrap(
          children: [
            for (var i = 0; i < _images; i++)
              NetImage(
                _url(i),
                mode: mode,
                width: 20,
                height: 20,
                resize: NetImageResize.none,
                errorBuilder: (_, _, _) => const Text('error'),
              ),
          ],
        ),
      ),
    );

void main() {
  final root = Directory.systemTemp.createTempSync('net_image_steps');
  late _Net net;

  setUp(() => net = _Net());

  tearDownAll(() => root.deleteSync(recursive: true));

  tearDown(() async {
    DiskStore.debugBeforeFileOperation = null;
    imageCache
      ..clear()
      ..clearLiveImages();
    // The caches of a test that passes are closed: nothing to wait for.
    NetImageGlobals.reset().ignore();
    NetImage.resetConfiguration();
    for (final left in root.listSync()) {
      await _delete(left);
    }
  });

  /// The app starts (again, when one ran before).
  Future<void> start(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await _completed(tester, cache.close());
    await _completed(tester, NetImageGlobals.reset());
    imageCache
      ..clear()
      ..clearLiveImages();
    net.user = null;
    // (Of the zone of this test.)
    last = Future.value();
    client = http.Client();
    openCaches(null);
  }

  Future<void> signInAs(WidgetTester tester, String user) => _completed(
    tester,
    signIn((client) {
      // No request of the user before can go out during this one.
      expectSync(cache.isClosed && NetImage.memoryCache.isClosed, isTrue);
      return net.signIn(client, user);
    }),
  );

  Future<bool> out(WidgetTester tester) {
    net.user = null;
    return _completed(tester, signOut());
  }

  void testApp(
    String name,
    Future<void> Function(WidgetTester tester) body, {
    bool ownCredentials = false,
  }) => testWidgets(name, (tester) async {
    net.ownCredentials = ownCredentials;
    await http.runWithClient(
      () => IOOverrides.runWithIOOverrides(() async {
        await start(tester);
        await body(tester);
        await tester.pumpWidget(const SizedBox());
        await _completed(tester, last);
        await _completed(tester, cache.close());
      }, _Directories(root)),
      net.client,
    );
  });

  for (final signsOut in [true, false]) {
    for (final state in ['shown', 'loading', 'to be tried again']) {
      for (final (ownCredentials, mode) in [
        (false, null),
        (true, null),
        (false, NetImageMode.memory),
        (true, NetImageMode.memory),
      ]) {
        testApp('images that are $state on a screen that stays, and another '
            'user ${signsOut ? 'after' : 'without'} a sign-out'
            '${ownCredentials ? ', with a client for each user' : ''}'
            '${mode == null ? '' : ', in memory'}', (tester) async {
          net
            ..waits = state == 'loading'
            ..refuses = state == 'to be tried again';
          await signInAs(tester, 'A');
          await _show(tester, mode: mode);
          await _until(
            tester,
            () => state == 'shown'
                ? _shown(tester).length == _images
                : net.sent.isNotEmpty,
          );
          if (state == 'shown') {
            expect(_shown(tester), List.filled(_images, _sizes['A']));
          }

          if (signsOut) expect(await out(tester), isTrue);
          net.sent.removeWhere((user) => user == 'A');
          await signInAs(tester, 'B');
          await tester.pump();
          if (!net.answer.isCompleted) net.answer.complete();
          if (signsOut && state != 'shown' && mode != null) {
            // An image that was loading at the sign-out can stay an error: the
            // app shows it anew.
            await _until(tester, () => _shown(tester).length == _images);
            expect(_shown(tester), everyElement(anyOf(0, _sizes['B'])));
            await tester.pumpWidget(const SizedBox());
            await _show(tester, mode: mode);
          }
          await _untilShown(tester, 'B');
          await tester.pump(const Duration(minutes: 1));
          await _completed(tester, cache.flush());
          expect(_shown(tester), List.filled(_images, _sizes['B']));
          // What was waiting for A is not sent. (Nobody asked for some while
          // no user was signed in.)
          expect(net.sent, isNot(contains('A')));
          // Nor is one of another user in the cache, or decoded.
          await tester.pumpWidget(const SizedBox());
          await _show(tester, mode: mode);
          await _untilShown(tester, 'B');
        }, ownCredentials: ownCredentials);
      }
    }
  }

  for (final mode in [null, NetImageMode.memory]) {
    testApp('requests of the app that wait while another user comes, without a '
        'sign-out${mode == null ? '' : ', in memory'}', (tester) async {
      net.waits = true;
      await signInAs(tester, 'A');
      await _show(tester, mode: mode);
      await _until(tester, () => net.sent.length == 6);
      final waiting = [
        for (final method in ['PUT', 'POST', 'GET'])
          (mode == null ? cache : NetImage.memoryCache)
              .send(http.Request(method, Uri.parse(_url(20))))
              .then<Object>((response) => response.statusCode)
              .onError<Object>((error, _) => error),
      ];
      await tester.pump();
      net.sent.clear();
      expect(net.urls, isNot(contains(_url(20))));
      await signInAs(tester, 'B');
      expect(
        await _completed(tester, waiting.wait),
        everyElement(isA<NetCacheCancelledException>()),
      );
      await _untilShown(tester, 'B');
      expect(net.urls, isNot(contains(_url(20))));
      net.answer.complete();
    });
  }

  // An image that no widget waits for, and one that is shown while the server
  // confirms it.
  for (final mode in [null, NetImageMode.memory]) {
    for (final how in ['prefetch', 'precache', 'confirmed in the background']) {
      for (final signsOut in [true, false]) {
        testApp(
          'an image on the way ($how${mode == null ? '' : ', in memory'}), '
          'and another user ${signsOut ? 'after' : 'without'} a sign-out',
          (tester) async {
            final ends = <Future<void>>[];
            await signInAs(tester, 'A');
            if (how == 'confirmed in the background') {
              net.stale = true;
              await _show(tester, mode: mode);
              await _until(tester, () => _shown(tester).length == _images);
              expect(_shown(tester), List.filled(_images, _sizes['A']));
              await tester.pumpWidget(const SizedBox());
              imageCache
                ..clear()
                ..clearLiveImages();
              net
                ..waits = true
                ..sent.clear();
              await _show(tester, mode: mode);
              await _until(tester, () => net.sent.isNotEmpty);
            } else {
              net.waits = true;
              await tester.pumpWidget(const SizedBox());
              for (var i = 0; i < _images; i++) {
                ends.add(
                  (how == 'prefetch'
                          ? NetImage.prefetch(_url(i), mode: mode)
                          : NetImage.precache(
                              tester.element(find.byType(SizedBox)),
                              _url(i),
                              mode: mode,
                            ))
                      .then((_) {}, onError: (_) {}),
                );
              }
              await _until(tester, () => net.sent.isNotEmpty);
            }
            await tester.pumpWidget(const SizedBox());

            if (signsOut) expect(await out(tester), isTrue);
            await signInAs(tester, 'B');
            net.answer.complete();
            // The answers to A have arrived before B looks at the images.
            await _completed(tester, ends.wait);
            await tester.pump(const Duration(seconds: 1));
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 50)),
            );
            await tester.pump(const Duration(seconds: 1));
            await _show(tester, mode: mode);
            await _untilShown(tester, 'B');
          },
        );
      }
    }
  }

  testApp('a sign-out that fails first', (tester) async {
    await signInAs(tester, 'A');
    await _show(tester);
    await _until(tester, () => _shown(tester).length == _images);
    DiskStore.debugBeforeFileOperation = (_, path) async {
      throw FileSystemException('In use', path);
    };
    expect(await out(tester), isFalse);
    expect(await out(tester), isFalse);
    DiskStore.debugBeforeFileOperation = null;
    expect(await out(tester), isTrue);
    await signInAs(tester, 'B');
    await _untilShown(tester, 'B');
  });

  testApp('a sign-out that leaves a file that getFile returned', (
    tester,
  ) async {
    await signInAs(tester, 'A');
    final file = (await _completed(
      tester,
      cache.getFile(Uri.parse(_url(0))),
    )).file;
    DiskStore.debugBeforeFileOperation = (operation, path) async {
      if (operation == 'delete' && file.path.startsWith(path)) {
        throw FileSystemException('In use', path);
      }
    };
    // The calls do not throw then: onError gets it.
    expect(await out(tester), isFalse);
    expect(file.existsSync(), isTrue);
    DiskStore.debugBeforeFileOperation = null;
    expect(await out(tester), isTrue);
    expect(file.existsSync(), isFalse);
  });

  testApp('a directory that cannot be used when the app starts', (
    tester,
  ) async {
    await _completed(tester, cache.close());
    // Another app has it, for example.
    final other = NetCache(
      store: DiskStore(
        Directory('${root.path}/users/${nameOf(null)}'),
        maxBytes: 1 << 20,
      ),
    );
    await _completed(tester, other.open());
    openCaches(null);
    expect(await out(tester), isFalse);
    await _completed(tester, other.close());
    expect(await out(tester), isTrue);
    await signInAs(tester, 'A');
    await _show(tester);
    await _untilShown(tester, 'A');
  });

  testApp('an app that starts again, with the same user and another', (
    tester,
  ) async {
    for (final (user, asked) in [
      ('A', _images),
      ('A', 0),
      ('B', _images),
      ('B', 0),
      ('A', _images),
    ]) {
      await start(tester);
      await net.signIn(client, user);
      await _completed(tester, signedIn(user));
      net.sent.clear();
      await _show(tester);
      await _untilShown(tester, user);
      expect(net.sent, List.filled(asked, user));
      await _completed(tester, cache.flush());
    }
  });

  // The cache that NetImage makes, which the app has not used yet.
  for (final how in ['clearAuthorized', 'clearAll']) {
    testWidgets('an app that starts, and calls NetImage.$how() before its '
        'first image: the cache that NetImage makes', (tester) async {
      final byClient = how == 'clearAll';
      String? user = 'A';
      var incomplete = false;
      Future<void> note(bool value) async => incomplete = value;
      var failed = false;
      void configure() => NetImage.configure(
        cacheDirectory: root.path,
        client: FakeNetwork(
          fallback: (request) {
            final size =
                _sizes[byClient ? user : request.headers['authorization']];
            return FakeResponse(
              200,
              body: FakeNetImage.solidPng(size!, size),
              headers: {
                'cache-control': 'max-age=600',
                'content-type': 'image/png',
              },
            );
          },
        ),
        onCacheError: (error, _) {
          if (error is NetCacheStoreException &&
              error.incompleteClear != null) {
            failed = true;
            note(true).ignore();
          }
        },
      );
      Future<List<int>> shown() async {
        await tester.pumpWidget(
          NetImage(
            _url(0),
            headers: byClient ? null : {'authorization': user!},
            width: 20,
            height: 20,
            resize: NetImageResize.none,
            errorBuilder: (_, _, _) => const SizedBox(),
          ),
        );
        await _until(tester, () => _shown(tester).isNotEmpty);
        final widths = _shown(tester);
        await tester.pumpWidget(const SizedBox());
        return widths;
      }

      Future<void> ends() async {
        await _completed(tester, NetImage.defaultCache.flush());
        await _completed(tester, NetImageGlobals.reset());
        imageCache
          ..clear()
          ..clearLiveImages();
        configure();
      }

      Future<bool> signOut() async {
        final again = incomplete;
        failed = false;
        try {
          await note(true);
          await (byClient || again
              ? NetImage.clearAll()
              : NetImage.clearAuthorized());
          if (!failed) await note(false);
        } catch (_) {
          failed = true;
        }
        return !failed;
      }

      configure();
      expect(await shown(), [_sizes['A']]);
      await ends();

      DiskStore.debugBeforeFileOperation = (_, path) async {
        throw FileSystemException('In use', path);
      };
      expect(await _completed(tester, signOut()), isFalse);
      DiskStore.debugBeforeFileOperation = null;
      expect(await _completed(tester, signOut()), isTrue);
      user = 'B';
      expect(await shown(), [_sizes['B']]);
      await ends();
    });
  }
}
