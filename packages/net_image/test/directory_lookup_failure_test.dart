// The default disk cache where a binding of Flutter exists and the lookup
// of its directory fails: only a failure that tells that the platform
// gives no such directory means that nothing is stored there. After
// another one (a PlatformException, for example), a sign-out looks again,
// and tells it as not done when the directory is still not found.
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:net_cache/io.dart';
import 'package:net_image/net_image.dart';
import 'package:net_image/src/global.dart';
import 'package:net_image/src/store_io.dart';
import 'package:path_provider/path_provider.dart';

final url = Uri.parse('https://example.com/me.png');
final open = Uri.parse('https://example.com/open.png');

void main() {
  late Directory root;
  late List<Object> told;

  /// Whether the lookup of the directory fails now, and with what.
  Object? failure;

  String directory() => '${root.path}${Platform.pathSeparator}net_image';

  /// Stores, as an earlier run did, a response of user A and one that no
  /// credentials fetched.
  Future<void> earlierRun() async {
    final earlier = NetCache(
      store: DiskStore(Directory(directory()), maxBytes: 1 << 20),
      logLevel: LogLevel.none,
      client: MockClient(
        (request) async => http.Response(
          'of ${request.headers['authorization']}',
          200,
          headers: {'cache-control': 'max-age=600'},
        ),
      ),
    );
    await earlier.get(url, headers: {'authorization': 'Bearer A'});
    await earlier.get(open);
    await earlier.flush();
    await earlier.close();
  }

  /// The URLs of the entries that the next run finds in the directory.
  Future<List<String>> nextRunFinds() async {
    final next = DiskStore(Directory(directory()), maxBytes: 1 << 20);
    try {
      return [for (final entry in await next.entries()) '${entry.url}'];
    } finally {
      await next.close();
    }
  }

  List<NetCacheStoreException> incomplete() => [
    for (final error in told)
      if (error is NetCacheStoreException && error.incompleteClear != null)
        error,
  ];

  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    root = Directory.systemTemp.createTempSync('net_image_lookup');
    told = [];
    failure = null;
    debugApplicationCacheDirectory = () async {
      final now = failure;
      if (now != null) throw now;
      return root;
    };
    NetImage.configure(
      logLevel: LogLevel.none,
      onCacheError: (error, _) => told.add(error),
    );
  });

  tearDown(() async {
    await NetImageGlobals.reset();
    NetImage.resetConfiguration();
    debugApplicationCacheDirectory = null;
    root.deleteSync(recursive: true);
  });

  test('after a lookup that failed for a reason that may pass, a sign-out '
      'looks again, and removes what an earlier run stored for the user '
      'from the directory it finds', () async {
    await earlierRun();
    failure = PlatformException(code: 'busy');
    expect(await NetImage.defaultCache.count(), 0);
    expect(await NetImage.isDiskAvailable(), isFalse);
    // The failed lookup, once.
    expect(told, [isA<PlatformException>()]);
    failure = null;
    expect(await NetImage.clearAuthorized(), 1);
    expect(await NetImage.isDiskAvailable(), isTrue);
    expect(incomplete(), isEmpty);
    await NetImageGlobals.reset();
    expect(await nextRunFinds(), ['$open']);
  });

  test('when the lookup fails again at the sign-out, the sign-out is told '
      'as not done, and the directory is emptied once it is found', () async {
    await earlierRun();
    failure = PlatformException(code: 'busy');
    expect(await NetImage.defaultCache.count(), 0);
    told.clear();
    expect(await NetImage.clearAuthorized(), 0);
    expect(incomplete().map((error) => error.incompleteClear), [
      CacheClearScope.authorized,
    ]);
    expect(incomplete().single.cause, isA<PlatformException>());
    // Nothing was removed there yet.
    expect(await nextRunFinds(), unorderedEquals(['$url', '$open']));
    told.clear();
    // Found at the next sign-out: emptied before it is used.
    failure = null;
    await NetImage.clearAuthorized();
    expect(await NetImage.isDiskAvailable(), isTrue);
    expect(incomplete(), isEmpty);
    await NetImageGlobals.reset();
    expect(await nextRunFinds(), isEmpty);
  });

  test('when it is found only when the cache closes, the close empties '
      'it', () async {
    await earlierRun();
    failure = PlatformException(code: 'busy');
    expect(await NetImage.defaultCache.count(), 0);
    await NetImage.clearAuthorized();
    told.clear();
    failure = null;
    await NetImageGlobals.reset();
    expect(incomplete(), isEmpty);
    expect(await nextRunFinds(), isEmpty);
  });

  test('when it is still not found when the cache closes, the close tells '
      'it as not done once', () async {
    await earlierRun();
    failure = PlatformException(code: 'busy');
    expect(await NetImage.defaultCache.count(), 0);
    await NetImage.clearAuthorized();
    told.clear();
    await NetImageGlobals.reset();
    expect(incomplete().map((error) => error.incompleteClear), [
      CacheClearScope.all,
    ]);
    expect(incomplete().single.cause, isA<PlatformException>());
    expect(await nextRunFinds(), unorderedEquals(['$url', '$open']));
  });

  for (final noDirectory in [
    MissingPluginException('No directory in this test'),
    MissingPlatformDirectoryException('No directory in this test'),
  ]) {
    test('a ${noDirectory.runtimeType} tells that nothing was stored there: '
        'no sign-out is told as not done', () async {
      failure = noDirectory;
      expect(await NetImage.defaultCache.count(), 0);
      expect(told, [same(noDirectory)]);
      expect(await NetImage.clearAuthorized(), 0);
      await NetImage.clearAll();
      await NetImageGlobals.reset();
      expect(told, [same(noDirectory)]);
    });
  }
}
