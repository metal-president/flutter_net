// The images of a user when the HTTP client adds the credentials (a cookie
// jar), as the README of net_cache says: their bytes come from that client, and
// Image.memory shows them. The app goes on, with no new page.
import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:net_image/testing.dart';

final _url = Uri.parse('https://example.com/me.png');

/// The width of the image of each user.
const _sizes = {'A': 4, 'B': 6, null: 8};

/// A client with a cookie jar: the requests of two users look the same.
class _Client extends http.BaseClient {
  String? cookie = 'A';
  final sent = <String?>[];

  /// What the responses to A wait for.
  Future<void>? wait;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final user = cookie;
    sent.add(user);
    if (user == 'A') await wait;
    return http.StreamedResponse(
      Stream.value(FakeNetImage.solidPng(_sizes[user]!, _sizes[user]!)),
      200,
      request: request,
      headers: {'content-type': 'image/png', 'cache-control': 'no-store'},
    );
  }
}

class _Picture extends StatefulWidget {
  const _Picture(this.client, {super.key});

  final http.Client client;

  @override
  State<_Picture> createState() => _PictureState();
}

class _PictureState extends State<_Picture> {
  late final Future<Uint8List> _bytes = widget.client.readBytes(_url);

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: _bytes,
    builder: (_, bytes) =>
        bytes.hasData ? Image.memory(bytes.data!) : const SizedBox(),
  );
}

void main() {
  late _Client client;
  var turn = 0;

  setUp(() => client = _Client());

  /// The bytes go with the widget when the user changes.
  Widget app() => Directionality(
    textDirection: TextDirection.ltr,
    child: Center(child: _Picture(client, key: ValueKey(turn))),
  );

  /// The widths that the frames show, until one shows [last].
  Future<Set<int>> shown(WidgetTester tester, int last) async {
    final widths = <int>{};
    await tester.pumpWidget(app());
    for (var i = 0; !widths.contains(last) && i < 1000; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 1)),
      );
      await tester.pump();
      for (final image in tester.widgetList<RawImage>(find.byType(RawImage))) {
        if (image.image case final image?) widths.add(image.width);
      }
    }
    return widths;
  }

  testWidgets('users who follow each other', (tester) async {
    for (final user in ['A', 'B', null, 'A', 'B']) {
      client.cookie = user;
      turn++;
      expect(await shown(tester, _sizes[user]!), {_sizes[user]});
    }
    expect(client.sent, ['A', 'B', null, 'A', 'B']);
  });

  testWidgets('bytes that arrive after the user changed', (tester) async {
    final answer = Completer<void>();
    client.wait = answer.future;
    turn++;
    await tester.pumpWidget(app());
    client.cookie = 'B';
    turn++;
    expect(await shown(tester, 6), {6});
    answer.complete();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
    expect(await shown(tester, 6), {6});
    expect(client.sent, ['A', 'B']);
  });
}
