// The default disk cache first used before a binding of Flutter exists,
// where the lookup of its directory needs one, whose directory cannot be
// emptied when it is found after a sign-out: it stays in memory, and the
// next sign-out tries again. The binding is made in the test.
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

  test('a directory that cannot be emptied once it is found is not used, '
      'and the next sign-out empties it', () async {
    await earlierRun();
    final logs = <NetLogRecord>[];
    NetImage.configure(logLevel: LogLevel.warning, onLog: logs.add);
    expect(await NetImage.clearAuthorized(), 0);
    expect(logs, hasLength(2));
    TestWidgetsFlutterBinding.ensureInitialized();
    // The empty index of the clear cannot be written.
    DiskStore.debugBeforeFileOperation = (operation, path) async {
      if (operation == 'rename' && path.contains('index.')) {
        throw FileSystemException('Denied', path);
      }
    };
    expect(await NetImage.isDiskAvailable(), isFalse);
    expect(await NetImage.defaultCache.count(), 0);
    // The switch that failed, once.
    final told = logs
        .skip(2)
        .map((l) => l.error)
        .whereType<NetCacheStoreException>();
    expect(told.where((e) => e.incompleteClear != null), hasLength(1));
    DiskStore.debugBeforeFileOperation = null;
    logs.clear();
    expect(await NetImage.clearAuthorized(), 0);
    expect(await NetImage.isDiskAvailable(), isTrue);
    expect(logs, isEmpty);
    await NetImageGlobals.reset();
    expect(await nextRunFinds(), 0);
  });
}
