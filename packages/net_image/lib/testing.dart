/// Test helpers for code that uses `net_image`.
///
/// ```dart
/// late FakeNetImage images;
///
/// setUp(() {
///   images = FakeNetImage()..image('https://example.com/a.png');
///   NetImage.debugOverride = images;
/// });
///
/// tearDown(() => NetImage.debugOverride = null);
/// ```
library;

export 'package:net_cache/testing.dart'
    show
        FakeClock,
        FakeNetwork,
        FakeResponse,
        runCacheWorkWithTimers,
        runCacheWorkWithoutTimers;

export 'src/fake.dart';
