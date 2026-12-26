// A sign-out whose DiskStore cannot delete the body files of the responses
// that it removed: no entry names them, so none is returned, and the next
// start deletes them; the cache's onError gets one incompleteClear for
// them (a clear: the store's onError).
@TestOn('vm')
library;

import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:net_cache/io.dart';
import 'package:net_cache/net_cache.dart';
import 'package:test/test.dart';

const _a = 'Bearer secret-of-A';

void main() {
  late Directory root;
  late Directory directory;
  late List<Object> errors;
  late List<Object> storeErrors;
  late bool refused;
  late bool refusedOnce;

  String data() =>
      '${directory.path}${Platform.pathSeparator}data'
      '${Platform.pathSeparator}';

  setUp(() {
    // Resolved, as a DiskStore takes it for the paths of its files (on
    // macOS the temporary directory is behind a link).
    root = Directory(
      Directory.systemTemp
          .createTempSync('net_cache_bodies_left')
          .resolveSymbolicLinksSync(),
    );
    directory = Directory('${root.path}${Platform.pathSeparator}cache');
    errors = [];
    storeErrors = [];
    refused = false;
    refusedOnce = false;
    DiskStore.debugRetryOnNoPlatform = true;
    DiskStore.debugBeforeFileOperation = (operation, path) async {
      // The files of the bodies, and their directory (which a clear
      // deletes first).
      final inData =
          path.startsWith(data()) || '$path${Platform.pathSeparator}' == data();
      if ((refused || refusedOnce) && operation == 'delete' && inData) {
        refusedOnce = false;
        throw FileSystemException('Refused by the test', path);
      }
    };
  });

  tearDown(() {
    DiskStore.debugBeforeFileOperation = null;
    DiskStore.debugRetryOnNoPlatform = false;
    try {
      root.deleteSync(recursive: true);
    } on FileSystemException {
      // Left to the system (a file still open on Windows).
    }
  });

  DiskStore diskStore() => DiskStore(
    directory,
    maxBytes: 1 << 20,
    flushDelay: const Duration(hours: 1),
    logLevel: LogLevel.none,
    onError: (error, _) => storeErrors.add(error),
  );

  NetCache open(DiskStore store) {
    final cache = NetCache(
      store: store,
      memoryMaxBytes: 0,
      retry: RetryOptions.none,
      logLevel: LogLevel.none,
      onError: (error, _) => errors.add(error),
      client: MockClient(
        (request) async => http.Response(
          'body of ${request.url.path} for '
          '${request.headers['authorization'] ?? 'anyone'}',
          200,
          headers: {'cache-control': 'max-age=600'},
          request: request,
        ),
      ),
    );
    addTearDown(cache.close);
    return cache;
  }

  /// Stores 3 responses of user A and 1 public one.
  Future<NetCache> withA() async {
    final cache = open(diskStore());
    for (final path in ['/a1', '/a2', '/a3']) {
      await cache.get(
        Uri.parse('https://example.com$path'),
        headers: {'authorization': _a},
      );
    }
    await cache.get(Uri.parse('https://example.com/public'));
    await cache.flush();
    return cache;
  }

  List<NetCacheStoreException> incomplete(List<Object> from) => [
    for (final error in from)
      if (error is NetCacheStoreException && error.incompleteClear != null)
        error,
  ];

  List<String> bodyFiles() {
    final dir = Directory(data());
    return dir.existsSync()
        ? [
            for (final item in dir.listSync())
              if (item is File) item.path,
          ]
        : const [];
  }

  test('a sign-out whose body files cannot be deleted tells it once, '
      'returns the number of the responses it removed, and returns none of '
      'them', () async {
    final cache = await withA();
    refused = true;
    expect(await cache.clearAuthorized(), 3);
    expect(incomplete(errors), hasLength(1));
    final error = incomplete(errors).single;
    expect(error.incompleteClear, CacheClearScope.authorized);
    expect(error.message, contains('3 files'));
    expect(incomplete(storeErrors), isEmpty);
    final response = await cache.get(
      Uri.parse('https://example.com/a1'),
      headers: {'authorization': 'Bearer B'},
      policy: CachePolicy.cacheOnly,
    );
    expect(response.statusCode, 504);
    // Not told again while they are left.
    await cache.flush();
    await cache.clearAuthorized();
    expect(incomplete(errors), hasLength(1));
    // The mark of the removal goes: nothing names those files.
    expect(
      File('${directory.path}${Platform.pathSeparator}pending-clear')
          .existsSync(),
      isFalse,
    );
  });

  test('the next start deletes the body files that a sign-out left', () async {
    final cache = await withA();
    refused = true;
    await cache.clearAuthorized();
    expect(bodyFiles(), hasLength(4));
    await cache.close();
    refused = false;
    final next = open(diskStore());
    expect(await next.count(), 1);
    // Deleted in the background once the store is open.
    for (var i = 0; i < 200 && bodyFiles().length > 1; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(bodyFiles(), hasLength(1));
  });

  test('a sign-out whose body files are deleted at the second try tells '
      'nothing', () async {
    final cache = await withA();
    refusedOnce = true;
    expect(await cache.clearAuthorized(), 3);
    expect(errors, isEmpty);
    expect(storeErrors, isEmpty);
    expect(bodyFiles(), hasLength(1));
  });

  test('the body file of a public response that is removed during the '
      'sign-out is not counted as one of the sign-out', () async {
    final store = diskStore();
    final cache = open(store);
    for (final path in ['/a1', '/a2', '/a3']) {
      await cache.get(
        Uri.parse('https://example.com$path'),
        headers: {'authorization': _a},
      );
    }
    await cache.get(Uri.parse('https://example.com/public'));
    await cache.flush();
    final public = (await store.entries()).singleWhere(
      (entry) => entry.key.contains('/public'),
    );
    refused = true;
    final refuse = DiskStore.debugBeforeFileOperation!;
    var removed = false;
    DiskStore.debugBeforeFileOperation = (operation, path) async {
      // Before the mark of the sign-out is written: the store watches what
      // it removes from then on.
      if (!removed && operation == 'write' && path.endsWith('pending-clear')) {
        removed = true;
        await store.remove(public.id);
      }
      await refuse(operation, path);
    };
    expect(await cache.clearAuthorized(), 3);
    expect(removed, isTrue);
    expect(incomplete(errors).single.message, contains('3 files'));
  });

  test('a clear whose body files cannot be deleted tells it once, to the '
      'onError of the store', () async {
    final cache = await withA();
    refused = true;
    await cache.clear();
    expect(incomplete(storeErrors), hasLength(1));
    expect(incomplete(storeErrors).single.incompleteClear, CacheClearScope.all);
    expect(incomplete(errors), isEmpty);
    expect(await cache.count(), 0);
  });
}
