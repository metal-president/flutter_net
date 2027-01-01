// The steps of a sign-out with a DiskStore, also those of the example in the
// README: with the requests that wait, and with an app that ends at any moment
// of them.
@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';

import 'package:net_cache/io.dart';
import 'package:net_cache/net_cache.dart';
import 'package:net_cache/testing.dart';
import 'package:test/test.dart';

import 'readme_sign_out.dart';

final _me = Uri.parse('https://example.com/me');

/// Deletes [entity]. (On Windows, a file can stay open for a moment after the
/// cache has closed.)
Future<void> _delete(FileSystemEntity entity) async {
  for (var i = 0; entity.existsSync(); i++) {
    try {
      entity.deleteSync(recursive: true);
    } on FileSystemException {
      if (i == 50) rethrow;
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
  }
}

void main() {
  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('net_cache_test');
  });

  tearDown(() async {
    DiskStore.debugBeforeFileOperation = null;
    await root.delete(recursive: true);
  });

  DiskStore users(String user, void Function(Object, StackTrace) onError) =>
      DiskStore(
        Directory('${root.path}/users/$user'),
        maxBytes: 1 << 20,
        onError: onError,
        logLevel: LogLevel.none,
      );

  testRequestsThatWait('DiskStore', users);

  testUsersApart('DiskStore', users);

  final stores = <String, StoreOf>{
    'a DiskStore': users,
    for (final fallbackToMemory in [false, true])
      'a DiskStore that cannot use its directory, fallbackToMemory: '
          '$fallbackToMemory': (user, onError) {
        // A file where the parent of the directory should be.
        File('${root.path}/parent').writeAsStringSync('');
        return DiskStore(
          Directory('${root.path}/parent/$user'),
          maxBytes: 1 << 20,
          fallbackToMemory: fallbackToMemory,
          onError: onError,
          logLevel: LogLevel.none,
        );
      },
    'a MemoryStore': (_, _) => MemoryStore(maxBytes: 1 << 20),
  };
  stores.forEach((name, store) {
    test('the files that getFile returned are deleted: $name', () async {
      final app = CookieApp(store);
      final file = (await app.cache.getFile(_me)).file;
      addTearDown(() {
        if (file.existsSync()) file.deleteSync();
      });
      expect(await file.readAsString(), 'of A');
      // One that cannot use its directory cannot tell what earlier runs stored
      // there: no sign-in, until the app goes on with another directory.
      expect(await app.signOut(), !name.contains('cannot'));
      expect(file.existsSync(), isFalse);
      app.store = users;
      await app.signedIn('B');
      expect(await (await app.cache.getFile(_me)).file.readAsString(), 'of B');
    });

    for (final cacheControl in ['max-age=600', 'no-store']) {
      test('a file that getFile returned, and that cannot be deleted at first '
          '($cacheControl): $name', () async {
        final app = CookieApp(store)..cacheControl = cacheControl;
        final file = (await app.cache.getFile(_me)).file;
        final parent = file.parent.path;
        addTearDown(() => Process.run('chmod', ['u+w', parent]));
        await Process.run('chmod', ['a-w', parent]);
        for (var i = 0; i < 3; i++) {
          expect(await app.signOut(), isFalse);
          expect(file.existsSync(), isTrue);
        }
        await Process.run('chmod', ['u+w', parent]);
        // One that cannot use its directory: as above.
        expect(await app.signOut(), !name.contains('cannot'));
        expect(file.existsSync(), isFalse);
      }, testOn: '!windows');
    }
  });

  for (final apart in [0, 1, 5]) {
    test('two sign-outs at the same time, $apart ms apart', () async {
      final app = CookieApp(users);
      expect(await app.ask('GET', _me), 'of A');
      final first = app.signOut();
      await Future<void>.delayed(Duration(milliseconds: apart));
      expect(await (first, app.signOut()).wait, (true, true));
      await app.signedIn('B');
      expect(await app.ask('GET', _me), 'of B');
      // The cache of the app is the only one that uses the directory.
      expect(await app.signOut(), isTrue);
      await app.signedIn('C');
      expect(await app.ask('GET', _me), 'of C');
    });
  }

  test('an app that ends at any moment of a sign-out: the next user gets '
      'nothing of it, and what is left is deleted', () async {
    final urls = [for (var i = 0; i < 8; i++) _me.replace(path: '/$i')];
    Future<Set<Object>> read(CookieApp app) async => {
      for (final url in urls) await app.ask('GET', url),
    };
    final app = CookieApp(users);
    expect(await read(app), {'of A'});
    await app.cache.flush();

    // What an app that ends now leaves.
    final directory = Directory('${root.path}/users');
    final left = <Directory>[];
    void ends() {
      final copy = Directory('${root.path}/${left.length}')..createSync();
      for (final file
          in directory.listSync(recursive: true).whereType<File>()) {
        if (file.uri.pathSegments.last == 'lock') continue;
        final target = File(
          '${copy.path}/users${file.path.substring(directory.path.length)}',
        );
        target.parent.createSync(recursive: true);
        file.copySync(target.path);
      }
      left.add(copy);
    }

    DiskStore.debugBeforeFileOperation = (_, _) async => ends();
    ends();
    expect(await app.signOut(), isTrue);
    ends();
    DiskStore.debugBeforeFileOperation = null;
    expect(left.length, greaterThan(5));

    for (final directory in left) {
      DiskStore open(String user, void Function(Object, StackTrace) onError) =>
          DiskStore(
            Directory('${directory.path}/users/$user'),
            maxBytes: 1 << 20,
            onError: onError,
            logLevel: LogLevel.none,
          );
      // One that starts with the next user signed in.
      final next = CookieApp(open);
      await next.signedIn('B');
      expect(await read(next), {'of B'});
      await next.cache.close();
      // One that starts when no user is signed in: no cache is open.
      await _delete(Directory('${directory.path}/users'));
      final again = CookieApp(open);
      expect(await read(again), {'of A'});
      expect(again.sent, hasLength(urls.length));
      await again.cache.close();
    }
  });

  test('an app that adds the credentials itself, starts, and cannot delete '
      'what the user before stored: no sign-in until it can', () async {
    var incomplete = false;
    // What outlasts the app, unless it cannot be written.
    var written = false;
    var isFull = false;
    Future<void> note(bool value) async {
      incomplete = value;
      try {
        await Future<void>.delayed(const Duration(milliseconds: 1));
        if (isFull) throw const FileSystemException('Full');
        written = value;
      } catch (_) {}
    }

    var failed = false;
    void Function()? whenFailed;
    void onError(Object error, StackTrace stackTrace) {
      if (error is NetCacheStoreException && error.incompleteClear != null) {
        failed = true;
        note(true);
        whenFailed?.call();
      }
    }

    NetCache start() => NetCache(
      store: DiskStore(
        Directory('${root.path}/cache'),
        maxBytes: 1 << 20,
        onError: onError,
        logLevel: LogLevel.none,
      ),
      client: FakeNetwork(
        fallback: (request) => FakeResponse.ok(
          'of ${request.headers['authorization']}',
          headers: {'cache-control': 'max-age=600'},
        ),
      ),
      onError: onError,
      logLevel: LogLevel.none,
    );
    Future<String> read(NetCache cache, String user) async =>
        (await cache.get(_me, headers: {'authorization': user})).body;
    final before = start();
    expect(await read(before, 'A'), 'of A');
    await before.close();

    final cache = start();
    addTearDown(cache.close);
    // What was written each time the call was about to change a file: the app
    // can end then.
    final atChange = <bool>[];
    // Whose credentials the app has, and whether it can remove them.
    String? credentials;
    var canRemove = true;
    Future<bool> takeSteps() async {
      final again = incomplete;
      failed = false;
      await note(true);
      try {
        if (!canRemove) throw const FileSystemException('Full');
        credentials = null;
      } catch (_) {
        failed = true;
      }
      try {
        await (again ? cache.clear() : cache.clearAuthorized());
      } catch (_) {
        failed = true;
      }
      if (!failed) await note(false);
      return !failed;
    }

    Future<bool>? running;
    Future<bool> signOut() =>
        running ??= takeSteps().whenComplete(() => running = null);

    DiskStore.debugBeforeFileOperation = (operation, path) async {
      atChange.add(written);
      throw FileSystemException('In use', path);
    };
    expect(await signOut(), isFalse);
    expect(await signOut(), isFalse);
    expect(written, isTrue);
    // The button again at the moment at which the call has failed, when nothing
    // holds the file any more: both get what the first call returns.
    expect(await read(cache, 'A'), 'of A');
    await cache.flush();
    var inUse = true;
    DiskStore.debugBeforeFileOperation = (operation, path) async {
      if (inUse) throw FileSystemException('In use', path);
    };
    Future<bool>? second;
    whenFailed = () {
      whenFailed = null;
      inUse = false;
      second = signOut();
    };
    expect(await signOut(), isFalse);
    expect(await second, isFalse);
    DiskStore.debugBeforeFileOperation = (operation, path) async {
      atChange.add(written);
    };
    expect(await signOut(), isTrue);
    expect(written, isFalse);
    DiskStore.debugBeforeFileOperation = null;
    expect(await read(cache, 'B'), 'of B');

    // A file that getFile returned, and that another program holds open.
    final file = (await cache.getFile(
      _me.replace(path: '/file'),
      headers: {'authorization': 'B'},
    )).file;
    DiskStore.debugBeforeFileOperation = (operation, path) async {
      atChange.add(written);
      // Also when it deletes the directory that the file is in.
      if (operation == 'delete' && file.path.startsWith(path)) {
        throw FileSystemException('In use', path);
      }
    };
    for (var i = 0; i < 3; i++) {
      expect(await signOut(), isFalse);
      expect(file.existsSync(), isTrue);
    }
    DiskStore.debugBeforeFileOperation = null;
    expect(await signOut(), isTrue);
    expect(file.existsSync(), isFalse);
    expect(atChange, isNotEmpty);
    expect(atChange, everyElement(isTrue));
    expect(await read(cache, 'C'), 'of C');

    // The note cannot be written: the call removes what is stored all the same.
    isFull = true;
    expect(await signOut(), isTrue);
    expect(await cache.count(), 0);
    isFull = false;

    // Nor can the credentials be removed: so does it, and no one signs in.
    expect(await read(cache, credentials = 'C'), 'of C');
    canRemove = false;
    expect(await signOut(), isFalse);
    expect(await cache.count(), 0);
    expect(written, isTrue);
    // The app ends, and starts with a sign-out that was not done.
    expect(await read(cache, 'C'), 'of C');
    canRemove = true;
    expect(await signOut(), isTrue);
    expect(credentials, isNull);
    expect(written, isFalse);
    expect(await read(cache, 'B'), 'of B');
  });

  test('an app that adds the credentials itself, ends at any moment of a '
      'sign-out, and signs out once more when it starts', () async {
    NetCache open(Directory directory) => NetCache(
      store: DiskStore(directory, maxBytes: 1 << 20, logLevel: LogLevel.none),
      client: FakeNetwork(
        fallback: (request) => FakeResponse.ok(
          'of ${request.headers['authorization']}',
          headers: {'cache-control': 'max-age=600'},
        ),
      ),
      logLevel: LogLevel.none,
    );
    final urls = [for (var i = 0; i < 8; i++) _me.replace(path: '/$i')];
    Future<Set<String>> read(NetCache cache, String user) async => {
      for (final url in urls)
        (await cache.get(url, headers: {'authorization': user})).body,
    };
    final directory = Directory('${root.path}/cache');
    final cache = open(directory);
    expect(await read(cache, 'A'), {'of A'});
    await cache.flush();

    // What an app that ends now leaves in the directory.
    final left = <Directory>[];
    void ends() {
      final copy = Directory('${root.path}/${left.length}')..createSync();
      for (final file
          in directory.listSync(recursive: true).whereType<File>()) {
        if (file.uri.pathSegments.last == 'lock') continue;
        final target = File(
          '${copy.path}${file.path.substring(directory.path.length)}',
        );
        target.parent.createSync(recursive: true);
        file.copySync(target.path);
      }
      left.add(copy);
    }

    DiskStore.debugBeforeFileOperation = (_, _) async => ends();
    ends();
    await cache.clearAuthorized();
    ends();
    DiskStore.debugBeforeFileOperation = null;
    await cache.close();
    expect(left.length, greaterThan(5));

    // Without the call when the app starts, the first ones return it.
    final first = open(left.first);
    expect(await read(first, 'B'), contains('of A'));
    await first.close();

    for (final directory in left) {
      final next = open(directory);
      await next.clearAuthorized();
      expect(await read(next, 'B'), {'of B'});
      await next.close();
    }
  });
}
