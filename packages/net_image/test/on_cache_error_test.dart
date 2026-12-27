// NetImage.configure(onCacheError:): the errors of the default caches that
// fail no load, from their NetCache and from the store of the default disk
// cache, each once. The binding is made in each test (it stays).
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:net_cache/io.dart';
// Both libraries export these types: no name clashes for an app that
// imports both.
// ignore: unnecessary_import
import 'package:net_cache/net_cache.dart'
    show CacheClearScope, NetCacheException, NetCacheStoreException;
import 'package:net_image/net_image.dart';
import 'package:net_image/src/global.dart';
import 'package:net_image/src/store_io.dart';

final url = Uri.parse('https://example.com/me.png');

void main() {
  late Directory root;
  late List<(Object, StackTrace)> told;
  late List<NetLogRecord> logs;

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

  /// Refuses [operation] on the files whose path ends with [ending].
  void refuse(String operation, String ending) {
    DiskStore.debugBeforeFileOperation = (op, path) async {
      if (op == operation && path.endsWith(ending)) {
        throw FileSystemException('Refused by the test', path);
      }
    };
  }

  /// The failures at the root of [errors]: the cause of a store error, or
  /// the error itself.
  List<Object> roots(Iterable<Object> errors) => [
    for (final error in errors)
      if (error is NetCacheStoreException && error.cause != null)
        error.cause!
      else
        error,
  ];

  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    // Resolved, as a DiskStore takes it for the paths of its files (on
    // macOS the temporary directory is behind a link).
    root = Directory(
      Directory.systemTemp
          .createTempSync('net_image_on_cache_error')
          .resolveSymbolicLinksSync(),
    );
    debugApplicationCacheDirectory = () async => root;
    told = [];
    logs = [];
    NetImage.configure(
      logLevel: LogLevel.warning,
      onLog: logs.add,
      onCacheError: (error, stack) => told.add((error, stack)),
    );
  });

  tearDown(() async {
    DiskStore.debugBeforeFileOperation = null;
    await NetImageGlobals.reset();
    NetImage.resetConfiguration();
    debugApplicationCacheDirectory = null;
    root.deleteSync(recursive: true);
  });

  test('a sign-out that cannot mark its removal tells it before it '
      'returns, with incompleteClear, and logs it', () async {
    await earlierRun();
    refuse('write', 'pending-clear');
    expect(await NetImage.clearAuthorized(), 1);
    expect(told, hasLength(1));
    final error = told.single.$1;
    expect(error, isA<NetCacheException>());
    expect(
      (error as NetCacheStoreException).incompleteClear,
      CacheClearScope.authorized,
    );
    expect(logs.map((record) => record.error), contains(same(error)));
  });

  test('the store of the default disk cache tells what it reports: a '
      'directory that the platform does not give', () async {
    final failure = MissingPluginException('No directory in this test');
    debugApplicationCacheDirectory = () async => throw failure;
    expect(await NetImage.isDiskAvailable(), isFalse);
    expect(told.map((t) => t.$1), [same(failure)]);
  });

  test('a setting made after the default cache exists applies to it', () async {
    await earlierRun();
    await NetImage.defaultCache.count();
    final later = <Object>[];
    NetImage.configure(onCacheError: (error, _) => later.add(error));
    refuse('write', 'pending-clear');
    await NetImage.clearAuthorized();
    expect(told, isEmpty);
    expect(later, hasLength(1));
  });

  test('without onCacheError the errors are only logged', () async {
    NetImage.resetConfiguration();
    NetImage.configure(logLevel: LogLevel.warning, onLog: logs.add);
    await earlierRun();
    refuse('write', 'pending-clear');
    expect(await NetImage.clearAuthorized(), 1);
    expect(
      logs.map((record) => record.error).whereType<NetCacheStoreException>(),
      hasLength(1),
    );
  });

  test('an error that onCacheError throws is logged, and the call goes '
      'on', () async {
    NetImage.configure(onCacheError: (_, _) => throw StateError('hook'));
    await earlierRun();
    refuse('write', 'pending-clear');
    expect(await NetImage.clearAuthorized(), 1);
    final threw = logs.where(
      (record) => record.message == 'NetImage onCacheError threw',
    );
    expect(threw, hasLength(1));
    expect(threw.single.level, LogLevel.error);
    expect(threw.single.error, isA<StateError>());
  });

  test('a failed load goes to onError, and not to onCacheError', () async {
    final failed = <NetImageLoadException>[];
    NetImage.configure(
      client: MockClient((_) async => http.Response('', 404)),
      onError: failed.add,
    );
    expect(await NetImage.prefetch(url.toString()), isFalse);
    expect(failed, hasLength(1));
    expect(told, isEmpty);
  });

  test('a cache of your own keeps its errors to its own onError', () async {
    final own = <Object>[];
    final cache = NetCache(
      store: DiskStore(Directory(directory()), maxBytes: 1 << 20),
      logLevel: LogLevel.none,
      onError: (error, _) => own.add(error),
      client: MockClient(
        (request) async => http.Response(
          'of ${request.headers['authorization']}',
          200,
          headers: {'cache-control': 'max-age=600'},
        ),
      ),
    );
    addTearDown(cache.close);
    await cache.get(url, headers: {'authorization': 'Bearer A'});
    refuse('write', 'pending-clear');
    await NetImage.clearAuthorized(cache: cache);
    expect(own, hasLength(1));
    expect(told, isEmpty);
  });

  // Each failure of a file operation of the disk store during a sign-out
  // or a clear reaches onCacheError at most once: by the cache or by its
  // store, never both (one that the call throws, exactly once).
  for (final (operation, ending) in [
    ('write', 'pending-clear'),
    ('sync', 'index'),
    ('rename', '.tmp'),
    ('delete', '.json'),
  ]) {
    for (final all in [false, true]) {
      test('a ${all ? 'clearAll' : 'clearAuthorized'} whose $operation of '
          '*$ending fails tells each failure once', () async {
        await earlierRun();
        await NetImage.defaultCache.count();
        refuse(operation, ending);
        Object? thrown;
        try {
          all ? await NetImage.clearAll() : await NetImage.clearAuthorized();
        } on Object catch (error) {
          thrown = error;
        }
        await NetImageGlobals.reset();
        final errors = told.map((t) => t.$1).toList();
        final found = roots(errors);
        for (final failure in found) {
          expect(
            found.where((other) => identical(other, failure)),
            hasLength(1),
            reason: '$failure in $errors',
          );
        }
        if (thrown != null) {
          // What the call throws reaches onCacheError as well, once, as an
          // incomplete clear of all.
          final root = roots([thrown]).single;
          final same = [
            for (final error in errors)
              if (identical(roots([error]).single, root)) error,
          ];
          expect(same, [
            isA<NetCacheStoreException>().having(
              (error) => error.incompleteClear,
              'incompleteClear',
              CacheClearScope.all,
            ),
          ]);
        }
      });
    }
  }
}
