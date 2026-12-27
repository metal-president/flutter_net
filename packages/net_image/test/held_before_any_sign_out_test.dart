// In its own file: the test needs an isolate in which no sign-out was
// made yet (NetImageRegistry.signOuts is 0).

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:net_cache/testing.dart';
import 'package:net_image/net_image.dart';
import 'package:net_image/src/registry.dart';
import 'package:net_image/testing.dart';

const url = 'https://example.com/a.png';

void main() {
  testWidgets('a widget held by a clear of its cache itself (not a '
      'sign-out), with no sign-out ever, loads with another cache that was '
      'not cleared, and is held again back on the first one', (tester) async {
    expect(NetImageRegistry.signOuts, 0);
    final sent = <String?>[];
    NetCache cache() => NetCache(
      store: MemoryStore(),
      client: FakeNetwork(
        fallback: (request) {
          sent.add(request.headers['authorization']);
          return FakeResponse(
            200,
            body: FakeNetImage.solidPng(8, 8),
            headers: const {
              'cache-control': 'max-age=3600',
              'content-type': 'image/png',
            },
          );
        },
      ),
      retry: RetryOptions.none,
      logLevel: LogLevel.none,
    );
    final own = cache();
    final two = cache();
    addTearDown(own.close);
    addTearDown(two.close);
    final headers = {'authorization': 'Bearer a'};
    var through = own;
    late StateSetter rebuild;
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: StatefulBuilder(
          builder: (context, setState) {
            rebuild = setState;
            return NetImage(
              url,
              width: 8,
              height: 8,
              headers: headers,
              cache: through,
            );
          },
        ),
      ),
    );
    Future<void> settle() async {
      for (var i = 0; i < 5; i++) {
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
      }
      await tester.pumpAndSettle();
    }

    await settle();
    expect(sent, ['Bearer a']);
    await tester.runAsync(own.clearAuthorized);
    await settle();
    expect(sent, ['Bearer a']);
    rebuild(() => through = two);
    await settle();
    rebuild(() {});
    await settle();
    expect(sent, ['Bearer a', 'Bearer a']);
    rebuild(() => through = own);
    await settle();
    expect(sent, ['Bearer a', 'Bearer a']);
    expect(find.byType(RawImage), findsNothing);
    expect(NetImageRegistry.signOuts, 0);
  });
}
