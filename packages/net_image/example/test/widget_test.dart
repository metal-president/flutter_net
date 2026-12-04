import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:net_image/net_image.dart';
import 'package:net_image/testing.dart';
import 'package:net_image_example/main.dart';

void main() {
  late FakeNetImage images;

  setUp(() {
    images = FakeNetImage();
    for (var i = 0; i < 200; i++) {
      images.image(photoUrl(i));
    }
    NetImage.debugOverride = images;
  });

  tearDown(() => NetImage.debugOverride = null);

  testWidgets('shows the gallery', (tester) async {
    await tester.pumpWidget(const ExampleApp());
    for (var i = 0; i < 5; i++) {
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
    }
    await tester.pumpAndSettle();
    expect(find.byType(NetImage), findsWidgets);
    expect(find.byType(RawImage), findsWidgets);
    expect(images.requests(), greaterThan(0));
  });
}
