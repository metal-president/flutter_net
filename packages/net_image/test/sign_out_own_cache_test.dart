// NetImage.clearAuthorized and NetImage.clearAll also ask a cache of the app's
// own that an image is first loaded through while they run. The public images
// that load through it by then are shown, however long the other caches take.
import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:net_image/net_image.dart';
import 'package:net_image/src/global.dart';
import 'package:net_image/testing.dart';

import 'sign_out_cases_test.dart' show GatedStore;

void main() {
  tearDown(NetImageGlobals.reset);

  for (final MapEntry(key: how, value: signOut) in {
    'clearAuthorized': NetImage.clearAuthorized,
    'clearAll': NetImage.clearAll,
  }.entries) {
    testWidgets('$how: a cache first used while it runs', (tester) async {
      final answers = Completer<void>();
      final removed = Completer<void>();
      FakeResponse image() => FakeResponse(
        200,
        body: FakeNetImage.solidPng(8, 8),
        headers: {'content-type': 'image/png', 'cache-control': 'max-age=600'},
      );
      NetCache cache(
        CacheStore store,
        FutureOr<FakeResponse> Function(Object) answer,
      ) => NetCache(
        store: store,
        logLevel: LogLevel.none,
        client: FakeNetwork(fallback: answer),
      );
      final first = cache(
        GatedStore()
          ..gate = removed
          ..clearing = removed,
        (_) => image(),
      );
      final own = cache(MemoryStore(maxBytes: 1 << 20), (_) async {
        await answers.future;
        return image();
      });
      NetImage.defaultCache = first;
      Future<void> settle() async {
        for (var i = 0; i < 40; i++) {
          await tester.pump(const Duration(milliseconds: 1));
          await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        }
      }

      final errors = <Object>[];
      // An image of the user who signs out.
      await tester.pumpWidget(
        const NetImage(
          'https://example.com/me',
          headers: {'authorization': 'a'},
        ),
      );
      await settle();
      await tester.pumpWidget(const SizedBox());
      final call = signOut();
      await settle();
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Wrap(
            children: [
              // More than load at once: some wait for a connection.
              for (var i = 0; i < 12; i++)
                NetImage(
                  'https://example.com/$i',
                  cache: own,
                  width: 8,
                  height: 8,
                  onError: errors.add,
                ),
            ],
          ),
        ),
      );
      await settle();
      removed.complete();
      await settle();
      answers.complete();
      await settle();
      await call;
      await settle();
      expect(errors, isEmpty);
      expect([
        for (final shown in tester.widgetList<RawImage>(find.byType(RawImage)))
          shown.image,
      ], allOf(hasLength(12), everyElement(isNotNull)));
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(first.close);
      await tester.runAsync(own.close);
    });
  }
}
