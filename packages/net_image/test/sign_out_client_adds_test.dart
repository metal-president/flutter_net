// An app whose HTTP client adds the credentials (isAuthorized: (_) => true)
// that stays on the same screen: with NetImage.clearAuthorized or
// NetImage.clearAll, and then another key for the screen, as the README says,
// every image on it loads again, whether it was shown or still loading at the
// sign-out, also when more of them wait than the cache has connections, and
// when the server is slow.
import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:net_image/net_image.dart';
import 'package:net_image/src/global.dart';
import 'package:net_image/testing.dart';

/// Pumps, [step] at a time, until [condition] holds (400 turns at most).
Future<void> _until(
  WidgetTester tester,
  bool Function() condition, {
  Duration step = const Duration(milliseconds: 1),
}) async {
  for (var i = 0; !condition() && i < 400; i++) {
    await tester.pump(step);
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  }
  expect(condition(), isTrue);
}

/// Waits for [future] while the test's fake clock runs.
Future<void> _completed(WidgetTester tester, Future<void> future) async {
  var done = false;
  future.whenComplete(() => done = true).ignore();
  await _until(tester, () => done);
  return future;
}

/// The images below a key that [again] replaces.
class _Screen extends StatefulWidget {
  const _Screen(this.urls, {super.key});

  final List<String> urls;

  @override
  State<_Screen> createState() => _ScreenState();
}

class _ScreenState extends State<_Screen> {
  Key _images = UniqueKey();

  void again() => setState(() => _images = UniqueKey());

  @override
  Widget build(BuildContext context) => Directionality(
    textDirection: TextDirection.ltr,
    child: KeyedSubtree(
      key: _images,
      child: Wrap(
        children: [
          for (final url in widget.urls)
            NetImage(
              url,
              width: 20,
              height: 20,
              resize: NetImageResize.none,
              errorBuilder: (_, _, _) => const Text('error'),
            ),
        ],
      ),
    ),
  );
}

void main() {
  tearDown(() {
    NetImageGlobals.reset();
    imageCache.clear();
  });

  var run = 0;
  for (final (count, seconds) in [(1, 0), (14, 0), (14, 5), (30, 20)]) {
    for (final shown in [false, true]) {
      for (final newCache in [false, true]) {
        for (final (all, retryAll) in [
          (false, false),
          (true, false),
          (true, true),
        ]) {
          testWidgets('$count ${shown ? 'shown' : 'loading'}, a server that '
              'answers after $seconds s, '
              '${newCache ? 'a new cache' : 'the same cache'}, '
              '${all ? 'clearAll' : 'clearAuthorized'}, '
              '${retryAll ? 'retryAll once they show it' : 'a new key'}', (
            tester,
          ) async {
            // URLs of their own: an image that was loaded with credentials
            // before waits for the end of the sign-out by itself.
            final at = 'https://example.com/run${run++}';
            var user = 'a';
            var slow = false;
            final asked = <String>[];
            NetCache open() => NetCache(
              isAuthorized: (_) => true,
              logLevel: LogLevel.none,
              client: FakeNetwork(
                fallback: (request) async {
                  final who = user;
                  asked.add('$who ${request.url.pathSegments.last}');
                  await Future<void>.delayed(
                    Duration(seconds: slow ? seconds : 0, milliseconds: 20),
                  );
                  final size = who == 'a' ? 8 : 16;
                  return FakeResponse(
                    200,
                    body: FakeNetImage.solidPng(size, size),
                    headers: {
                      'cache-control': 'max-age=600',
                      'content-type': 'image/png',
                    },
                  );
                },
              ),
            );
            var cache = open();
            NetImage.defaultCache = cache;
            slow = !shown;
            final screen = GlobalKey<_ScreenState>();
            await tester.pumpWidget(
              _Screen(key: screen, [for (var i = 0; i < count; i++) '$at/$i']),
            );
            int widths(int width) => find
                .byType(RawImage)
                .evaluate()
                .where((e) => (e.widget as RawImage).image?.width == width)
                .length;
            int errors() => find.text('error').evaluate().length;
            if (shown) await _until(tester, () => widths(8) == count);
            user = 'b';
            slow = true;
            Future<void> signOut() async {
              if (newCache) {
                await cache.close();
                NetImage.defaultCache = cache = open();
              }
              await (all ? NetImage.clearAll() : NetImage.clearAuthorized());
              if (!retryAll) screen.currentState!.again();
            }

            await _completed(tester, signOut());
            final step = Duration(milliseconds: 1 + seconds * 20);
            if (retryAll) {
              await _until(
                tester,
                () => widths(16) + errors() == count,
                step: step,
              );
              NetImage.retryAll();
            }
            await _until(tester, () => widths(16) == count, step: step);
            expect(errors(), 0);
            expect(asked.where((one) => one.startsWith('b ')).length, count);
            await tester.pumpWidget(const SizedBox());
            await _completed(tester, cache.close());
          });
        }
      }
    }
  }
}
