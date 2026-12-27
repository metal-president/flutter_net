// The default disk cache first used before a binding of Flutter exists,
// where the lookup of its directory needs one: it works in memory until a
// binding exists, and then uses the disk. A sign-out that came meanwhile
// empties the directory before anything of it is read. The binding is made
// in the test (a file of its own: a binding stays).
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:net_cache/io.dart';
import 'package:net_image/net_image.dart';
import 'package:net_image/src/global.dart';
import 'package:net_image/src/store_io.dart';

final url = Uri.parse('https://example.com/me.png');

void main() {
  late Directory root;

  String directory() => '${root.path}${Platform.pathSeparator}net_image';

  NetCache onDisk() => NetCache(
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

  /// Stores, as an earlier run did, a response of user A.
  Future<void> earlierRun() async {
    final earlier = onDisk();
    await earlier.get(url, headers: {'authorization': 'Bearer A'});
    await earlier.flush();
    await earlier.close();
  }

  /// How many entries the next run finds in the directory.
  Future<int> nextRunFinds() async {
    final next = DiskStore(Directory(directory()), maxBytes: 1 << 20);
    try {
      return (await next.entries()).length;
    } finally {
      await next.close();
    }
  }

  setUp(() {
    root = Directory.systemTemp.createTempSync('net_image_binding_later');
    // The lookup of the platform, which needs the binding.
    debugApplicationCacheDirectory = () async {
      ServicesBinding.instance;
      return root;
    };
    NetImage.configure(logLevel: LogLevel.none);
  });

  tearDown(() async {
    await NetImageGlobals.reset();
    NetImage.resetConfiguration();
    debugApplicationCacheDirectory = null;
    root.deleteSync(recursive: true);
  });

  test('a sign-out before the binding exists empties the directory once the '
      'cache finds it', () async {
    await earlierRun();
    final told = <Object>[];
    NetImage.configure(onCacheError: (error, _) => told.add(error));
    // No binding yet: the directory is not found.
    expect(await NetImage.clearAuthorized(), 0);
    expect(await NetImage.isDiskAvailable(), isFalse);
    // What the README asks an app to note.
    expect(
      told.whereType<NetCacheStoreException>().where(
        (error) => error.incompleteClear == CacheClearScope.authorized,
      ),
      hasLength(1),
    );
    expect(await nextRunFinds(), 1);
    TestWidgetsFlutterBinding.ensureInitialized();
    // Found now, and emptied before it is used.
    expect(await NetImage.isDiskAvailable(), isTrue);
    expect(await NetImage.defaultCache.count(), 0);
    // That removal is written: its mark is gone.
    final mark = File('${directory()}${Platform.pathSeparator}pending-clear');
    expect(mark.existsSync(), isFalse);
    await NetImageGlobals.reset();
    expect(await nextRunFinds(), 0);
  });
}
