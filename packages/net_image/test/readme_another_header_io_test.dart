// Images whose credentials are in another header than `Authorization` and
// `Cookie`, as the README of net_cache says: both caches of NetImage get an
// isAuthorized that counts it, and another directory than before.
@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:net_cache/io.dart';
import 'package:net_cache/net_cache.dart';
import 'package:net_image/net_image.dart';
import 'package:net_image/src/global.dart';
import 'package:net_image/testing.dart';

/// The width of the image of each user.
const _sizes = {'A': 4, 'B': 6};

bool _isAuthorized(Map<String, String> headers) =>
    hasCredentialHeaders(headers) ||
    headers.keys.any((name) => name.toLowerCase() == 'x-api-key');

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

/// Waits for [future] while the fake clock of the test runs.
Future<void> _completed(WidgetTester tester, Future<void> future) async {
  var done = false;
  future.whenComplete(() => done = true).ignore();
  await _until(tester, () => done);
  await future;
}

void main() {
  late Directory root;
  late List<String?> sent;

  // Another one for each test: NetImage notes the URLs that were asked for
  // with credentials, as long as the app runs.
  late String url;
  var tests = 0;

  final network = FakeNetwork(
    fallback: (request) {
      final user = request.headers['x-api-key'];
      sent.add(user);
      return FakeResponse(
        200,
        body: FakeNetImage.solidPng(_sizes[user]!, _sizes[user]!),
        headers: {'cache-control': 'max-age=600', 'content-type': 'image/png'},
      );
    },
  );

  Directory at(String directory) => Directory('${root.path}/$directory');

  /// The app starts, with the caches that NetImage makes (in `old`).
  void start() {
    NetImage.resetConfiguration();
    NetImage.configure(client: network, cacheDirectory: at('old').path);
  }

  /// Sets both caches, with the disk store in [directory].
  void setBoth(String directory) {
    NetImage.defaultCache = NetCache(
      store: DiskStore(at(directory), maxBytes: 1 << 20),
      client: network,
      isAuthorized: _isAuthorized,
    );
    NetImage.memoryCache = NetCache(
      client: network,
      isAuthorized: _isAuthorized,
    );
  }

  /// The app ends.
  Future<void> end() async {
    await NetImageGlobals.reset();
    imageCache
      ..clear()
      ..clearLiveImages();
  }

  setUp(() {
    root = Directory.systemTemp.createTempSync('net_image_header');
    sent = [];
    url = 'https://example.com/${tests++}/me.png';
    start();
  });

  tearDown(() async {
    imageCache
      ..clear()
      ..clearLiveImages();
    // The caches of a test that passes are closed: nothing to wait for.
    NetImageGlobals.reset().ignore();
    NetImage.resetConfiguration();
    await _delete(root);
  });

  /// The width of the image that [user] sees.
  Future<int?> shown(
    WidgetTester tester,
    NetImageMode mode,
    String user,
  ) async {
    await tester.pumpWidget(
      NetImage(
        url,
        key: ValueKey(user),
        mode: mode,
        resize: NetImageResize.none,
        headersBuilder: () async => {'X-Api-Key': user},
      ),
    );
    int? width() => tester
        .widgetList<RawImage>(find.byType(RawImage))
        .firstOrNull
        ?.image
        ?.width;
    await _until(tester, () => width() != null);
    final found = width();
    await tester.pumpWidget(const SizedBox());
    return found;
  }

  for (final mode in [NetImageMode.disk, NetImageMode.memory]) {
    group('${mode.name}:', () {
      for (final both in [true, false]) {
        testWidgets(
          both
              ? 'both caches with an isAuthorized'
              : 'the caches that NetImage makes count the usual headers',
          (tester) async {
            if (both) setBoth('new');
            expect(await shown(tester, mode, 'A'), 4);
            await _completed(tester, NetImage.clearAuthorized());
            expect(await shown(tester, mode, 'B'), both ? 6 : 4);
            expect(sent, both ? ['A', 'B'] : ['A']);
            await _completed(tester, end());
          },
        );
      }
    });
  }

  // Why it takes another one: a mark is given when a response is stored.
  for (final directory in ['new', 'old']) {
    testWidgets('images that an earlier version stored in "old", and both '
        'caches set, the one on disk in "$directory"', (tester) async {
      expect(await shown(tester, NetImageMode.disk, 'A'), 4);
      await _completed(tester, NetImage.defaultCache.flush());
      await _completed(tester, end());

      start();
      if (directory == 'new') await tester.runAsync(() => _delete(at('old')));
      setBoth(directory);
      await _completed(tester, NetImage.clearAuthorized());
      expect(
        await shown(tester, NetImageMode.disk, 'B'),
        directory == 'new' ? 6 : 4,
      );
      expect(at('old').existsSync(), directory == 'old');
      await _completed(tester, end());
    });
  }
}
