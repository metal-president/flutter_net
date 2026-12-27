// The default disk cache first used before a binding of Flutter exists,
// where the lookup of its directory needs one, and closed with no
// operation after the binding came: a sign-out that came before empties
// the directory when it closes. The binding is made in the test.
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

  /// Stores, as an earlier run did, a response of user A.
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
    // Resolved, as a DiskStore takes it for the paths of its files (on
    // macOS the temporary directory is behind a link).
    root = Directory(
      Directory.systemTemp
          .createTempSync('net_image_binding_later')
          .resolveSymbolicLinksSync(),
    );
    // The lookup of the platform, which needs the binding.
    debugApplicationCacheDirectory = () async {
      ServicesBinding.instance;
      return root;
    };
  });

  tearDown(() async {
    DiskStore.debugBeforeFileOperation = null;
    await NetImageGlobals.reset();
    NetImage.resetConfiguration();
    debugApplicationCacheDirectory = null;
    root.deleteSync(recursive: true);
  });

  test('a sign-out before the binding exists empties the directory when '
      'the cache closes', () async {
    await earlierRun();
    final logs = <NetLogRecord>[];
    NetImage.configure(logLevel: LogLevel.warning, onLog: logs.add);
    expect(await NetImage.clearAuthorized(), 0);
    TestWidgetsFlutterBinding.ensureInitialized();
    await NetImageGlobals.reset();
    expect(await nextRunFinds(), 0);
    // The lookup that failed, and the sign-out that was not done then.
    expect(logs, hasLength(2));
  });
}
