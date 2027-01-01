// An app with a cache for each user, whose HTTP client keeps the cookies.
@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:net_cache/io.dart';
import 'package:net_cache/net_cache.dart';
import 'package:test/test.dart';

import 'readme_per_user.dart';
import 'readme_session.dart';

final _me = Uri.parse('https://example.com/me');

/// Puts the directory that the app names below [root].
base class _Directories extends IOOverrides {
  _Directories(this.root);

  final Directory root;

  @override
  Directory createDirectory(String path) =>
      super.createDirectory(path.replaceFirst('/path/to/cache', root.path));
}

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

/// A cache whose close fails, once it has closed.
class _FailsToClose implements NetCache {
  _FailsToClose(this._cache);

  final NetCache _cache;

  @override
  CacheStore get store => _cache.store;

  @override
  Future<void> clear() => _cache.clear();

  @override
  Future<void> close() async {
    await _cache.close();
    throw StateError('Not closed');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  final root = Directory.systemTemp.createTempSync('net_cache_test');
  final shared = Directory('${root.path}/net_cache');
  final nobody = Directory('${root.path}/users/${nameOf(null)}');

  var server = SessionServer();

  /// The cookies of the client that the app made last.
  var cookies = Cookies();

  /// A test of an app that starts, with nothing on the disk.
  void testApp(String name, Future<void> Function() body, {String? testOn}) =>
      test(name, testOn: testOn, () async {
        server = SessionServer();
        await http.runWithClient(
          () => IOOverrides.runWithIOOverrides(() async {
            client = http.Client();
            reopenCache(null);
            noted = null;
            await body();
            if (!server.answer.isCompleted) server.answer.complete();
            await last;
            await closeCache();
          }, _Directories(root)),
          () => server.client(cookies = Cookies()),
        );
        for (final left in root.listSync()) {
          await _delete(left);
        }
      });

  tearDownAll(() => root.deleteSync(recursive: true));

  /// An app that starts again, without a call before, with the cookies that it
  /// has kept.
  Future<void> restart() async {
    final kept = cookies;
    await closeCache();
    client = server.client(kept);
    reopenCache(null);
  }

  Future<String> ask(String path) async =>
      utf8.decode((await cache.get(_me.replace(path: path))).bodyBytes);

  /// The names in [directory], once what [others] tells is gone: at the next
  /// call at the latest on Windows, where a file can stay open for a moment
  /// after the cache has closed.
  Future<List<String>> names(
    Directory directory, {
    required bool Function(String name) others,
  }) async {
    for (var i = 0; ; i++) {
      final names = [
        if (directory.existsSync())
          for (final entity in directory.listSync())
            entity.uri.pathSegments.lastWhere((part) => part.isNotEmpty),
      ];
      if (!Platform.isWindows || !names.any(others) || i == 50) return names;
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await deleteOthers(cacheUser);
    }
  }

  /// Whether nothing is left but what [user] has.
  Future<bool> onlyOf(String? user) async => [
    ...await names(users, others: (name) => name != nameOf(user)),
    ...await names(root, others: (name) => name != 'users'),
  ].every((name) => name == nameOf(user) || name == 'users');

  testApp('users who follow each other', () async {
    expect(await signOut(), isTrue);
    for (final id in ['A', 'B', 'A']) {
      await signIn(id);
      expect(await ask('/me'), 'of $id');
      expect(await ask('/me'), 'of $id');
      final waiting = [
        for (var i = 0; i < 8; i++)
          ask('/slow$i')
              .then((_) {})
              .catchError(
                (Object error) =>
                    expect(error, isA<NetCacheCancelledException>()),
              ),
      ];
      expect(await signOut(), isTrue);
      expect(await onlyOf(null), isTrue);
      expect(await ask('/me'), 'of null');
      server.answer.complete();
      await waiting.wait;
      server.answer = Completer();
    }
    // What nobody was given is not for the next user.
    await signIn('B');
    expect(await ask('/me'), 'of B');
  });

  final ids = [
    '/',
    '..',
    '../nobody',
    '/etc/a',
    r'C:\a',
    'user',
    'User',
    'USER',
    'nobody',
    '',
    ' ',
    'a\u0000b',
    'con',
    'é',
    'e\u0301',
    'x' * 5000,
  ];
  testApp(
    'ids that are no names of a directory, or that differ little',
    () async {
      final names = {for (final id in ids) nameOf(id)};
      expect(names, hasLength(ids.length));
      expect(names, everyElement(matches(RegExp(r'^[0-9a-f]{64}$'))));
      expect(names, isNot(contains(nameOf(null))));
      for (final id in ids) {
        // Without a sign-out before.
        await signIn(id);
        expect(await ask('/me'), 'of $id');
        await cache.flush();
        expect(await onlyOf(id), isTrue);
      }
      expect(await signOut(), isTrue);
      expect(await ask('/me'), 'of null');
      expect(await onlyOf(null), isTrue);
    },
  );

  testApp('calls that overlap', () async {
    for (final apart in [0, 1, 3, 10]) {
      Future<void> pause() =>
          Future<void>.delayed(Duration(milliseconds: apart));
      await signIn('A');
      expect(await ask('/me'), 'of A');
      // Pressed twice.
      final first = signOut();
      await pause();
      expect(await (first, signOut()).wait, (true, true));
      expect(await ask('/me'), 'of null');

      // A sign-in, or two, while the sign-out runs.
      await signIn('A');
      expect(await ask('/me'), 'of A');
      final out = signOut();
      await pause();
      final b = signIn('B');
      await pause();
      final c = signIn('C');
      expect(await out, isTrue);
      await (b, c).wait;
      expect(await ask('/me'), 'of C');
      expect(await ask('/me'), 'of C');

      // A sign-out while the sign-in runs.
      final a = signIn('A');
      await pause();
      expect(await signOut(), isTrue);
      await a;
      expect(await ask('/me'), 'of null');
      expect(cacheUser, isNull);
      expect(await signOut(), isTrue);
    }
  });

  testApp(
    'a request that waits to write while another user signs in',
    () async {
      await signIn('A');
      final reads = [
        for (var i = 0; i < 6; i++)
          cache
              .get(_me.replace(path: '/slow$i'))
              .then<Object>((response) => response)
              .onError<Object>((error, _) => error),
      ];
      while (server.sent.length < 6) {
        await pumpEventQueue();
      }
      final write = cache
          .send(http.Request('PUT', _me))
          .then<Object>((response) => response.statusCode)
          .onError<Object>((error, _) => error);
      await pumpEventQueue();
      server.onSession = (_) {
        server.answer.complete();
        return pumpEventQueue();
      };
      await signIn('B');
      expect(
        await [...reads, write].wait,
        everyElement(isA<NetCacheCancelledException>()),
      );
      expect(server.sent.where((what) => what.contains('PUT')), isEmpty);
      expect(await ask('/me'), 'of B');
    },
  );

  testApp('a response that comes after the clear', () async {
    await signIn('A');
    final asked = cache
        .get(_me.replace(path: '/slow'))
        .then<Object>((response) => response)
        .onError<Object>((error, _) => error);
    while (server.sent.isEmpty) {
      await pumpEventQueue();
    }
    expect(await cleared(), isTrue);
    server.answer.complete();
    await asked;
    await cache.flush();
    expect(await cache.count(), 0);
  });

  testApp('a session that the server does not say it has ended', () async {
    await signIn('A');
    expect(await ask('/me'), 'of A');
    server.sent.clear();
    // Refused.
    server.fails = 'before';
    expect(await signOut(), isFalse);
    // The cookies were not sent: a 401.
    final other = client;
    client = server.client();
    server.onSession = (request) {
      if (request.method == 'DELETE') client = other;
    };
    expect(await signOut(), isFalse);
    // No answer to any request.
    server
      ..onSession = null
      ..isDown = true;
    expect(await signOut(), isFalse);
    server.isDown = false;
    // The user is still signed in.
    expect(await whoIsSignedIn(), 'A');
    expect(await ask('/me'), 'of A');
    expect(server.sent, isEmpty);

    // It has ended, but the answer is lost.
    server.fails = 'after';
    expect(await signOut(), isTrue);
    await signIn('B');
    expect(await ask('/me'), 'of B');
  });

  testApp('an app that ends once the session has ended', () async {
    await signIn('A');
    expect(await ask('/me'), 'of A');
    await cache.flush();
    server.sessions.clear();
    await restart();
    reopenCache('A');
    expect(await signOut(), isTrue);
    expect(await onlyOf(null), isTrue);
    await signIn('B');
    expect(await ask('/me'), 'of B');
  });

  testApp('a session that has expired, and can be renewed', () async {
    await signIn('A');
    server.sessions.clear();
    cookies.renews = true;
    expect(await signOut(), isFalse);
    expect(await whoIsSignedIn(), 'A');
    expect(cacheUser, 'A');
    expect(await signOut(), isTrue);
  });

  for (final signsOut in [true, false]) {
    testApp('a sign-in that fails, or gets no answer, '
        '${signsOut ? 'after' : 'without'} a sign-out', () async {
      for (final (fails, then) in [('before', null), ('after', 'B')]) {
        await signIn('A');
        expect(await ask('/me'), 'of A');
        if (signsOut) expect(await signOut(), isTrue);
        server.fails = fails;
        expect(await signIn('B'), then);
        expect(cacheUser, then);
        expect(await ask('/me'), 'of $then');

        // The server does not say who is signed in, either.
        await signIn('A');
        if (signsOut) expect(await signOut(), isTrue);
        server.isDown = true;
        await expectLater(signIn('B'), throwsA(isA<http.ClientException>()));
        server.sent.clear();
        await expectLater(ask('/me'), throwsStateError);
        expect(server.sent, isEmpty);
        server.isDown = false;
        expect(await goOn(), isNull);
        expect(await ask('/me'), 'of null');
      }
    });
  }

  testApp('who is signed in, as an app that ends during a sign-in has noted '
      'it', () async {
    for (final (fails, then) in [
      (null, 'B'),
      ('before', null),
      ('after', 'B'),
    ]) {
      await signIn('A');
      expect(noted, 'A');
      String? atRequest = 'not asked';
      server
        ..fails = fails
        ..onSession = (request) {
          if (request.method == 'POST' && request.url == session) {
            atRequest = noted;
          }
          // Also when the app asks who it is after that.
          expect(noted, isNull);
        };
      expect(await signIn('B'), then);
      server.onSession = null;
      expect(atRequest, isNull);
      expect(noted, then);
    }
    // It cannot be written: no request.
    await signIn('A');
    final write = writeNote;
    writeNote = () async => throw const FileSystemException('Full');
    server.onSession = (_) => fail('Sent');
    await expectLater(signIn('B'), throwsA(isA<FileSystemException>()));
    server.onSession = null;
    writeNote = write;
    expect(noted, 'A');
    expect(cacheUser, 'A');
    expect(await ask('/me'), 'of A');
    // The server does not say who is signed in.
    server.isDown = true;
    await expectLater(signIn('B'), throwsA(isA<http.ClientException>()));
    expect(noted, isNull);
    server.isDown = false;
    await goOn();
    expect(noted, cacheUser);
    await signIn('B');
    expect(await signOut(), isTrue);
    expect(noted, isNull);
  });

  testApp('a sign-in whose answer comes too late', () async {
    for (final says in [true, false]) {
      server.fails = 'late';
      if (says) {
        expect(await signIn('B'), isNull);
      } else {
        server.onSession = (request) {
          if (request.method == 'GET') throw http.ClientException('No answer');
        };
        await expectLater(signIn('B'), throwsA(isA<http.ClientException>()));
        server.onSession = null;
        expect(await goOn(), isNull);
      }
      expect(cacheUser, isNull);
      server.comesLate();
      expect(await ask('/me'), 'of null');
      expect(await signOut(), isTrue);
    }
  });

  testApp('a close that fails', () async {
    await signIn('A');
    expect(await ask('/me'), 'of A');
    cache = _FailsToClose(cache);
    expect(await signOut(), isTrue);
    expect(await ask('/me'), 'of null');
    cache = _FailsToClose(cache);
    await signIn('B');
    expect(await ask('/me'), 'of B');
    cache = _FailsToClose(cache);
    // Without a sign-out before.
    await signIn('C');
    expect(await ask('/me'), 'of C');
  });

  testApp('a sign-out that fails first', () async {
    await signIn('A');
    expect(await ask('/me'), 'of A');
    DiskStore.debugBeforeFileOperation = (_, path) async {
      throw FileSystemException('In use', path);
    };
    addTearDown(() => DiskStore.debugBeforeFileOperation = null);
    expect(await signOut(), isFalse);
    expect(await signOut(), isFalse);
    DiskStore.debugBeforeFileOperation = null;
    expect(await signOut(), isTrue);
    await signIn('B');
    expect(await ask('/me'), 'of B');
  });

  testApp('a sign-out that leaves a file that getFile returned', () async {
    await signIn('A');
    final file = (await cache.getFile(_me)).file;
    expect(file.readAsStringSync(), 'of A');
    DiskStore.debugBeforeFileOperation = (operation, path) async {
      if (operation == 'delete' && file.path.startsWith(path)) {
        throw FileSystemException('In use', path);
      }
    };
    addTearDown(() => DiskStore.debugBeforeFileOperation = null);
    // The call does not throw then: onError gets it.
    await cache.clear();
    expect(incomplete, isTrue);
    expect(await signOut(), isFalse);
    expect(file.existsSync(), isTrue);
    DiskStore.debugBeforeFileOperation = null;
    expect(await signOut(), isTrue);
    expect(file.existsSync(), isFalse);
    await signIn('B');
    expect(await ask('/me'), 'of B');
  });

  testApp('a directory that cannot be used when the app starts', () async {
    // Another app has it, or the disk is full, for example.
    final other = NetCache(store: DiskStore(nobody, maxBytes: 1 << 20));
    await other.open();
    expect(await signOut(), isFalse);
    expect(await signOut(), isFalse);
    await other.close();
    expect(await signOut(), isTrue);
    await signIn('A');
    expect(await ask('/me'), 'of A');
    expect(await signOut(), isTrue);
    expect(await ask('/me'), 'of null');
  });

  testApp(
    'a directory that cannot be used while a user is signed in',
    () async {
      final other = NetCache(
        store: DiskStore(
          Directory('${nobody.parent.path}/${nameOf('A')}'),
          maxBytes: 1 << 20,
        ),
      );
      await other.open();
      await signIn('A');
      final file = (await cache.getFile(_me)).file;
      expect(file.readAsStringSync(), 'of A');
      expect(await signOut(), isFalse);
      await other.close();
      expect(await signOut(), isTrue);
      // The cache that made it was closed, and another one signed out.
      expect(file.existsSync(), isFalse);
      await signIn('B');
      expect(await ask('/me'), 'of B');
    },
  );

  testApp('an app that starts deletes what others left', () async {
    // The version before: one cache for all users.
    final old = NetCache(
      store: DiskStore(shared, maxBytes: 1 << 20),
      client: server.client(Cookies()),
    );
    await old.get(_me);
    await old.close();
    expect(shared.existsSync(), isTrue);

    await signIn('A');
    expect(await onlyOf('A'), isTrue);
    expect(shared.existsSync(), isFalse);
    expect(await ask('/me'), 'of A');

    // The same user, also without a network: the cache is still there.
    await restart();
    server.isDown = true;
    await signedIn('A');
    server.sent.clear();
    expect(await ask('/me'), 'of A');
    expect(server.sent, isEmpty);
    server.isDown = false;

    // Another user, without a sign-out.
    await restart();
    await signIn('B');
    expect(await onlyOf('B'), isTrue);
    expect(await ask('/me'), 'of B');

    // Nobody.
    await restart();
    expect(await signOut(), isTrue);
    expect(await onlyOf(null), isTrue);
  });

  testApp(
    'a directory that cannot be deleted yet',
    testOn: '!windows',
    () async {
      await signIn('A');
      expect(await ask('/me'), 'of A');
      await cache.flush();
      final data = '${users.path}/${nameOf('A')}/data';
      await Process.run('chmod', ['a-w', data]);
      addTearDown(() => Process.run('chmod', ['u+w', data]));
      await signIn('B');
      expect(await ask('/me'), 'of B');
      expect(await onlyOf('B'), isFalse);
      await Process.run('chmod', ['u+w', data]);
      await restart();
      await signIn('B');
      expect(await onlyOf('B'), isTrue);
    },
  );
}
