// The default disk cache first used before a binding of Flutter exists,
// where the lookup of its directory needs one, whose directory is found
// after a sign-out and cannot have the mark of that removal written (see
// DiskStore.beforeClear): it is emptied all the same. The binding is made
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

  test('a directory found after a sign-out whose removal cannot be marked '
      'there is emptied all the same, and the failure is told', () async {
    await earlierRun();
    final logs = <NetLogRecord>[];
    NetImage.configure(logLevel: LogLevel.warning, onLog: logs.add);
    expect(await NetImage.clearAuthorized(), 0);
    expect(logs, hasLength(2));
    TestWidgetsFlutterBinding.ensureInitialized();
    DiskStore.debugBeforeFileOperation = (operation, path) async {
      if (path.endsWith('pending-clear') && operation != 'delete') {
        throw FileSystemException('Denied', path);
      }
    };
    expect(await NetImage.isDiskAvailable(), isTrue);
    expect(await NetImage.defaultCache.count(), 0);
    final told = logs.skip(2).toList();
    expect(told, hasLength(1));
    expect(told.single.message, 'The image disk cache reported an error.');
    expect(
      (told.single.error! as NetCacheStoreException).incompleteClear,
      CacheClearScope.all,
    );
    DiskStore.debugBeforeFileOperation = null;
    await NetImageGlobals.reset();
    expect(await nextRunFinds(), 0);
  });
}
