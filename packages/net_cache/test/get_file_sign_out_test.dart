// The files that getFile returned, and a sign-out: clearAuthorized deletes
// those of authorized requests (temporary files, and the stored files
// that getFile keeps from deletion), clear deletes them all, a getFile of
// an authorized request in progress at the sign-out fails without a
// file, and a file that cannot be deleted is told and tried again.
@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';

import 'package:http/retry.dart';
import 'package:net_cache/io.dart';
import 'package:net_cache/net_cache.dart';
import 'package:net_cache/src/io/files.dart'
    show debugReturnedFiles, debugTemporaryFilesBase, resetTemporaryFileSweeps;
import 'package:net_cache/testing.dart';
import 'package:test/test.dart';

import 'helpers.dart';

const _cacheable = {'cache-control': 'max-age=60', 'content-type': 'video/mp4'};
const _noStore = {'cache-control': 'no-store', 'content-type': 'video/mp4'};
const _credentials = {'authorization': 'Bearer secret-of-A'};

void main() {
  late Directory root;

  setUp(() async {
    // Resolved, as a DiskStore takes it for the paths of its files (on
    // macOS the temporary directory is behind a link).
    root = Directory(
      (await Directory.systemTemp.createTemp('net_cache_get_file'))
          .resolveSymbolicLinksSync(),
    );
    // The directory of temporary files without a DiskStore: one of the
    // test on Linux (elsewhere the system's, shared by the tests).
    debugTemporaryFilesBase = root.path;
    resetTemporaryFileSweeps();
  });

  tearDown(() async {
    debugTemporaryFilesBase = null;
    try {
      await root.delete(recursive: true);
    } on FileSystemException {
      // Left to the system (a file still open on Windows).
    }
  });

  Directory dir() => Directory('${root.path}${Platform.pathSeparator}cache');

  Harness harness({
    CacheStore? store,
    AuthorizedStorage storage = AuthorizedStorage.store,
  }) {
    final h = Harness(
      store:
          store ??
          DiskStore(dir(), maxBytes: 1 << 20, flushDelay: Duration.zero),
      storeAuthorizedResponses: storage,
    );
    addTearDown(h.close);
    return h;
  }

  /// A getFile of [uri] with [headers], and when it got its first bytes
  /// (it writes them to its file then).
  (Future<CachedFile>, Future<void>) started(
    Harness h, [
    Map<String, String>? headers,
  ]) {
    final received = Completer<void>();
    final file = h.cache.getFile(
      uri,
      headers: headers,
      onProgress: (_) {
        if (!received.isCompleted) received.complete();
      },
    );
    return (file, received.future);
  }

  /// The files in the directory of the temporary files of a DiskStore.
  List<String> transientFiles() {
    final files = Directory('${dir().path}${Platform.pathSeparator}files');
    if (!files.existsSync()) return const [];
    return [for (final f in files.listSync()) f.path];
  }

  group('clearAuthorized', () {
    test(
      'deletes the temporary file of an authorized response that was '
      'not stored, and leaves that of a response without credentials',
      () async {
        final h = harness();
        h.respond(200, body: 'of A', headers: _noStore);
        final mine = await h.cache.getFile(uri, headers: _credentials);
        expect(mine.isTemporary, isTrue);
        final public = await h.cache.getFile(uri);
        expect(public.isTemporary, isTrue);

        await h.cache.clearAuthorized();

        expect(mine.file.existsSync(), isFalse);
        expect(public.file.existsSync(), isTrue);
        expect(h.errors, isEmpty);
        // release does nothing more.
        mine.release();
        public.release();
        await _until(() => !public.file.existsSync());
      },
    );

    test('deletes the temporary copy of an authorized response kept in '
        'memory only', () async {
      final h = harness(storage: AuthorizedStorage.memoryOnly);
      h.respond(200, body: 'of A', headers: _cacheable);
      final first = await h.cache.getFile(uri, headers: _credentials);
      expect(first.isTemporary, isTrue);
      // From the memory: copied into another temporary file.
      final copy = await h.cache.getFile(uri, headers: _credentials);
      expect(copy.isTemporary, isTrue);
      expect(copy.notStoredReason, NotStoredReason.memoryOnly);
      expect(h.requests, 1);

      await h.cache.clearAuthorized();

      expect(first.file.existsSync(), isFalse);
      expect(copy.file.existsSync(), isFalse);
    });

    test('deletes the stored file of an authorized response that getFile '
        'kept, and leaves that of a response without credentials', () async {
      final h = harness();
      h.respond(200, body: 'of A', headers: _cacheable);
      final mine = await h.cache.getFile(uri, headers: _credentials);
      expect(mine.isTemporary, isFalse);
      h.respond(200, body: 'public', headers: _cacheable, path: '$url/p');
      final public = await h.cache.getFile(Uri.parse('$url/p'));
      expect(public.isTemporary, isFalse);

      await h.cache.clearAuthorized();

      expect(mine.file.existsSync(), isFalse);
      expect(public.file.existsSync(), isTrue);
      expect(await public.file.readAsString(), 'public');
      expect(h.errors, isEmpty);
      mine.release();
      public.release();
    });

    test('deletes, without a DiskStore, the temporary file of an authorized '
        'response', () async {
      final h = harness(store: MemoryStore());
      h.respond(200, body: 'of A', headers: _noStore);
      final mine = await h.cache.getFile(uri, headers: _credentials);
      final public = await h.cache.getFile(uri);

      await h.cache.clearAuthorized();

      expect(mine.file.existsSync(), isFalse);
      expect(public.file.existsSync(), isTrue);
      public.release();
    });

    test('deletes the temporary file of an authorized request that went to '
        'the server as it was (with a validator of its own)', () async {
      final h = harness();
      h.respond(200, body: 'of A', headers: _cacheable);
      // The store opens before (it empties its directory of temporary
      // files as it opens), as this request does not read it.
      await h.cache.count();
      final mine = await h.cache.getFile(
        uri,
        headers: {..._credentials, 'if-none-match': '"other"'},
      );
      expect(mine.isTemporary, isTrue);

      await h.cache.clearAuthorized();

      expect(mine.file.existsSync(), isFalse);
    });

    test('makes a getFile of an authorized request whose body is being '
        'written to a temporary file fail, with no file left', () async {
      final h = harness();
      final body = StreamController<List<int>>();
      h.serve((_) => FakeResponse(200, body: body.stream, headers: _noStore));
      final (file, received) = started(h, _credentials);
      final failed = expectLater(
        file,
        throwsA(isA<NetCacheCancelledException>()),
      );
      body.add('of A, first part'.codeUnits);
      await received;

      await h.cache.clearAuthorized();
      expect(transientFiles(), isEmpty);

      body.add('of A, second part'.codeUnits);
      await body.close();
      await failed;
      await settle();
      expect(transientFiles(), isEmpty);
      expect(h.requests, 1);
    });

    for (final MapEntry(key: how, value: headers) in {
      'to a temporary file': _noStore,
      'to the store': _cacheable,
    }.entries) {
      test('makes a getFile fail whose request the HTTP client sent again '
          'with credentials, and whose body is being written $how', () async {
        final asBefore = wrapNetwork;
        addTearDown(() => wrapNetwork = asBefore);
        wrapNetwork = (network) => RetryClient(
          network,
          when: (response) => response.statusCode == 401,
          delay: (_) => Duration.zero,
          onRetry: (request, _, _) => request.headers.addAll(_credentials),
        );
        final h = harness();
        final body = StreamController<List<int>>();
        h.serve(
          (request) => request.headers.containsKey('authorization')
              ? FakeResponse(200, body: body.stream, headers: headers)
              : FakeResponse(401),
        );
        final (file, received) = started(h);
        final failed = expectLater(
          file,
          throwsA(isA<NetCacheCancelledException>()),
        );
        body.add('of A, first part'.codeUnits);
        await received;

        await h.cache.clearAuthorized();
        body.add('of A, second part'.codeUnits);
        await body.close();
        await failed;
        await settle();
        expect(h.requests, 2);
        expect(transientFiles(), isEmpty);
        expect(await h.cache.count(), 0);
      });
    }

    test('makes a getFile fail whose request the cache passes through, and '
        'the HTTP client sent again with credentials', () async {
      final asBefore = wrapNetwork;
      addTearDown(() => wrapNetwork = asBefore);
      wrapNetwork = (network) => RetryClient(
        network,
        when: (response) => response.statusCode == 401,
        delay: (_) => Duration.zero,
        onRetry: (request, _, _) => request.headers.addAll(_credentials),
      );
      final h = harness();
      final body = StreamController<List<int>>();
      h.serve(
        (request) => request.headers.containsKey('authorization')
            ? FakeResponse(200, body: body.stream, headers: _cacheable)
            : FakeResponse(401),
      );
      final (file, received) = started(h, {'if-match': '"1"'});
      final failed = expectLater(
        file,
        throwsA(isA<NetCacheCancelledException>()),
      );
      body.add('of A, first part'.codeUnits);
      await received;

      await h.cache.clearAuthorized();
      body.add('of A, second part'.codeUnits);
      await body.close();
      await failed;
      await settle();
      expect(h.requests, 2);
      expect(transientFiles(), isEmpty);
    });

    test('makes a getFile of an authorized request whose body is being '
        'stored fail, without downloading it again', () async {
      final h = harness();
      final body = StreamController<List<int>>();
      h.serve((_) => FakeResponse(200, body: body.stream, headers: _cacheable));
      final received = Completer<void>();
      final file = h.cache.getFile(
        uri,
        headers: _credentials,
        onProgress: (_) {
          if (!received.isCompleted) received.complete();
        },
      );
      final failed = expectLater(
        file,
        throwsA(isA<NetCacheCancelledException>()),
      );
      body.add('of A, first part'.codeUnits);
      // The body is being stored, and getFile reads it.
      await received.future;

      await h.cache.clearAuthorized();

      // Without waiting for the end of the body.
      body.add('of A, second part'.codeUnits);
      await failed;
      await body.close();
      await settle();
      expect(h.requests, 1);
      expect(transientFiles(), isEmpty);
      expect(await h.cache.count(), 0);
    });

    test('makes a getFile of an authorized request whose body arrived and '
        'did not end yet fail, without downloading it again', () async {
      final h = harness();
      final body = StreamController<List<int>>();
      h.serve((_) => FakeResponse(200, body: body.stream, headers: _cacheable));
      final received = Completer<void>();
      final file = h.cache.getFile(
        uri,
        headers: _credentials,
        onProgress: (_) {
          if (!received.isCompleted) received.complete();
        },
      );
      final failed = expectLater(
        file,
        throwsA(isA<NetCacheCancelledException>()),
      );
      body.add('of A, all of it'.codeUnits);
      await received.future;

      await h.cache.clearAuthorized();
      await body.close();

      await failed;
      await settle();
      expect(h.requests, 1);
      expect(transientFiles(), isEmpty);
    });

    test('lets a getFile without credentials in progress end with its '
        'file', () async {
      final h = harness();
      final body = StreamController<List<int>>();
      h.serve((_) => FakeResponse(200, body: body.stream, headers: _noStore));
      final (file, received) = started(h);
      body.add('public, '.codeUnits);
      await received;

      await h.cache.clearAuthorized();

      body.add('all of it'.codeUnits);
      await body.close();
      final got = await file;
      expect(await got.file.readAsString(), 'public, all of it');
      got.release();
    });

    for (final copy in [false, true]) {
      test(
        'makes a getFile of an authorized request fail when it comes '
        'while the temporary file is made ready '
        '(${copy ? 'a copy of a response kept in memory' : 'not stored'})',
        () async {
          final h = harness(
            storage: copy
                ? AuthorizedStorage.memoryOnly
                : AuthorizedStorage.store,
          );
          h.respond(200, body: 'of A', headers: copy ? _cacheable : _noStore);
          if (copy) {
            // The first call writes the response; the second copies it.
            (await h.cache.getFile(uri, headers: _credentials)).release();
          } else {
            // Open, so that its directory of temporary files is made at the
            // call, as for a store in use.
            await h.cache.count();
          }
          final reached = Completer<void>();
          final gate = Completer<void>();
          final file = IOOverrides.runZoned(
            () => h.cache.getFile(uri, headers: _credentials),
            createDirectory: (path) {
              final real = Zone.root.run(() => Directory(path));
              if (!path.endsWith('${Platform.pathSeparator}files')) return real;
              return _HeldCreate(real, () async {
                if (!reached.isCompleted) reached.complete();
                await gate.future;
              });
            },
          );
          final failed = expectLater(
            file,
            throwsA(isA<NetCacheCancelledException>()),
          );
          await reached.future;

          await h.cache.clearAuthorized();
          gate.complete();

          await failed;
          expect(transientFiles(), isEmpty);
        },
      );
    }

    test('makes a getFile of a stored authorized response fail when it comes '
        'while the stored file is found', () async {
      final h = harness();
      h.respond(200, body: 'of A', headers: _cacheable);
      (await h.cache.getFile(uri, headers: _credentials)).release();
      final reached = Completer<void>();
      final gate = Completer<void>();
      final file = IOOverrides.runZoned(
        () => h.cache.getFile(uri, headers: _credentials),
        createFile: (path) {
          final real = Zone.root.run(() => File(path));
          final data = '${dir().path}${Platform.pathSeparator}data';
          if (!path.startsWith(data)) return real;
          return _HeldLength(real, () async {
            if (!reached.isCompleted) reached.complete();
            await gate.future;
          });
        },
      );
      final failed = expectLater(
        file,
        throwsA(isA<NetCacheCancelledException>()),
      );
      await reached.future;

      final signOut = h.cache.clearAuthorized();
      gate.complete();
      await signOut;

      await failed;
      expect(await h.cache.count(), 0);
    });

    test('deletes a temporary file that release could not delete', () async {
      final h = harness();
      h.respond(200, body: 'of A', headers: _noStore);
      var refuse = false;
      final mine = await IOOverrides.runZoned(
        () => h.cache.getFile(uri, headers: _credentials),
        createFile: (path) {
          final real = Zone.root.run(() => File(path));
          return path.endsWith('.mp4') ? _Refusing(real, () => refuse) : real;
        },
      );
      refuse = true;
      mine.release();
      await settle();
      expect(mine.file.existsSync(), isTrue);
      refuse = false;

      await h.cache.clearAuthorized();

      expect(mine.file.existsSync(), isFalse);
      expect(h.errors, isEmpty);
    });

    test(
      'stops a write at two sign-outs in a row, with nothing told',
      () async {
        final h = harness();
        final body = StreamController<List<int>>();
        h.serve((_) => FakeResponse(200, body: body.stream, headers: _noStore));
        final (file, received) = started(h, _credentials);
        final failed = expectLater(
          file,
          throwsA(isA<NetCacheCancelledException>()),
        );
        body.add('of A'.codeUnits);
        await received;

        await Future.wait([
          h.cache.clearAuthorized(),
          h.cache.clearAuthorized(),
        ]);

        await failed;
        await body.close();
        expect(transientFiles(), isEmpty);
        expect(h.errors, isEmpty);
      },
    );

    test('tells a temporary file that it cannot delete, and tries again at '
        'flush', () async {
      final h = harness();
      h.respond(200, body: 'of A', headers: _noStore);
      final mine = await h.cache.getFile(uri, headers: _credentials);
      var refuse = true;
      await IOOverrides.runZoned(
        () => h.cache.clearAuthorized(),
        createFile: (path) => _file(path, mine.file.path, refuse),
      );
      expect(mine.file.existsSync(), isTrue);
      expect(h.errors, [
        isA<NetCacheStoreException>().having(
          (e) => e.incompleteClear,
          'incompleteClear',
          CacheClearScope.authorized,
        ),
      ]);

      // Still refused at a flush: told again.
      await IOOverrides.runZoned(
        () => h.cache.flush(),
        createFile: (path) => _file(path, mine.file.path, refuse),
      );
      expect(mine.file.existsSync(), isTrue);
      expect(h.errors, hasLength(2));

      refuse = false;
      await h.cache.flush();
      expect(mine.file.existsSync(), isFalse);
      expect(h.errors, hasLength(2));
      await h.cache.flush();
      expect(h.errors, hasLength(2));
    });
  });

  test(
    'close tells a file that a sign-out could not delete, once more',
    () async {
      final h = harness();
      h.respond(200, body: 'of A', headers: _noStore);
      final mine = await h.cache.getFile(uri, headers: _credentials);
      await IOOverrides.runZoned(() async {
        await h.cache.clearAuthorized();
        await h.cache.close();
      }, createFile: (path) => _file(path, mine.file.path, true));
      expect(mine.file.existsSync(), isTrue);
      expect(h.errors, hasLength(2));
      expect(
        (h.errors.last as NetCacheStoreException).message,
        contains('before the cache closed'),
      );
    },
  );

  group('clear', () {
    test('deletes every file that getFile returned', () async {
      final h = harness();
      h.respond(200, body: 'public', headers: _noStore);
      final temporary = await h.cache.getFile(uri);
      h.respond(200, body: 'stored', headers: _cacheable, path: '$url/s');
      final stored = await h.cache.getFile(Uri.parse('$url/s'));
      expect(stored.isTemporary, isFalse);

      await h.cache.clear();

      expect(temporary.file.existsSync(), isFalse);
      expect(stored.file.existsSync(), isFalse);
      temporary.release();
      stored.release();
    });

    test('makes a getFile of an authorized request in progress fail, with '
        'no file left', () async {
      final h = harness();
      final body = StreamController<List<int>>();
      h.serve((_) => FakeResponse(200, body: body.stream, headers: _noStore));
      final (file, received) = started(h, _credentials);
      final failed = expectLater(
        file,
        throwsA(isA<NetCacheCancelledException>()),
      );
      body.add('first part'.codeUnits);
      await received;

      await h.cache.clear();
      expect(transientFiles(), isEmpty);

      await body.close();
      await failed;
      expect(transientFiles(), isEmpty);
    });
  });

  // An app that never calls release: what getFile notes for the sign-outs
  // does not grow without end. A stored file is no longer noted once its
  // protection ended (the sign-out deletes it with its entry then), and a
  // temporary file once its lifetime passed and it is deleted.
  group('a file that is not released', () {
    const lasting = {
      'cache-control': 'max-age=86400',
      'content-type': 'video/mp4',
    };
    const minute = Duration(minutes: 1);
    const hour = Duration(hours: 1);

    test('is no longer noted once the protection of a stored file ended, '
        'at the next getFile', () async {
      final h = harness();
      h.respond(200, body: 'body', headers: lasting);
      for (var i = 0; i < 3; i++) {
        final file = await h.cache.getFile(uri, protectFor: minute);
        expect(file.isTemporary, isFalse);
      }
      expect(debugReturnedFiles(h.cache), 3);

      h.clock.advance(const Duration(minutes: 2));
      final last = await h.cache.getFile(uri, protectFor: minute);

      expect(debugReturnedFiles(h.cache), 1);
      expect(last.file.existsSync(), isTrue);
      last.release();
      expect(debugReturnedFiles(h.cache), 0);
    });

    test('is no longer noted once the protection of a stored file ended, '
        'at the next trim', () async {
      final h = harness();
      h.respond(200, body: 'body', headers: lasting);
      final file = await h.cache.getFile(uri, protectFor: minute);
      expect(debugReturnedFiles(h.cache), 1);

      h.clock.advance(const Duration(minutes: 2));
      await h.cache.trim();

      expect(debugReturnedFiles(h.cache), 0);
      // Still stored: only the note is gone.
      expect(await file.file.readAsString(), 'body');
    });

    test(
      'is still deleted by clearAuthorized with its entry, when it is the '
      'stored file of an authorized request whose protection ended',
      () async {
        final h = harness();
        h.respond(200, body: 'of A', headers: lasting);
        final mine = await h.cache.getFile(
          uri,
          headers: _credentials,
          protectFor: minute,
        );
        h.clock.advance(const Duration(minutes: 2));
        await h.cache.trim();
        expect(debugReturnedFiles(h.cache), 0);

        await h.cache.clearAuthorized();

        expect(mine.file.existsSync(), isFalse);
        expect(await h.cache.count(), 0);
        expect(h.errors, isEmpty);
      },
    );

    for (final disk in [true, false]) {
      test('is deleted and no longer noted once the lifetime of a temporary '
          'file passed, at the next getFile that writes one'
          '${disk ? '' : ', without a DiskStore'}', () async {
        final h = disk ? harness() : harness(store: MemoryStore());
        h.respond(200, body: 'body', headers: _noStore);
        final files = [
          for (var i = 0; i < 3; i++)
            await h.cache.getFile(uri, temporaryFileLifetime: hour),
        ];
        for (final file in files) {
          expect(file.isTemporary, isTrue);
        }
        expect(debugReturnedFiles(h.cache), 3);

        h.clock.advance(const Duration(hours: 2));
        final last = await h.cache.getFile(uri, temporaryFileLifetime: hour);

        expect(debugReturnedFiles(h.cache), 1);
        for (final file in files) {
          expect(file.file.existsSync(), isFalse);
        }
        expect(await last.file.readAsString(), 'body');
        last.release();
      });
    }

    for (final lifetime in [
      const Duration(days: 100000000),
      const Duration(microseconds: 0x7fffffffffffffff),
      const Duration(microseconds: -0x8000000000000000),
    ]) {
      test('of an authorized request, with a lifetime past the range of '
          'DateTime ($lifetime), is returned, noted, and deleted by '
          'clearAuthorized', () async {
        final h = harness();
        h.respond(200, body: 'of A', headers: _noStore);
        final mine = await h.cache.getFile(
          uri,
          headers: _credentials,
          temporaryFileLifetime: lifetime,
        );
        expect(mine.isTemporary, isTrue);
        expect(debugReturnedFiles(h.cache), 1);

        await h.cache.clearAuthorized();

        expect(mine.file.existsSync(), isFalse);
        expect(debugReturnedFiles(h.cache), 0);
        expect(h.errors, isEmpty);
      });
    }

    for (final lifetime in [
      const Duration(days: 100000000),
      const Duration(microseconds: 0x7fffffffffffffff),
    ]) {
      test('of an authorized request, with a lifetime past the range of '
          'DateTime ($lifetime), stays noted when a later getFile looks for '
          'files whose lifetime passed', () async {
        final h = harness();
        h.respond(200, body: 'of A', headers: _noStore);
        final mine = await h.cache.getFile(
          uri,
          headers: _credentials,
          temporaryFileLifetime: lifetime,
        );
        h.clock.advance(const Duration(days: 3650));
        final other = Uri.parse('$url/other');
        h.respond(200, body: 'public', headers: _noStore, path: '$other');
        final public = await h.cache.getFile(
          other,
          temporaryFileLifetime: hour,
        );
        expect(mine.file.existsSync(), isTrue);
        expect(debugReturnedFiles(h.cache), 2);

        await h.cache.clearAuthorized();

        expect(mine.file.existsSync(), isFalse);
        expect(public.file.existsSync(), isTrue);
        expect(debugReturnedFiles(h.cache), 1);
        expect(h.errors, isEmpty);
        public.release();
      });
    }

    // The clock has microseconds, which DateTime.add counts: lifetimes
    // within 2 ms of either end of the range of DateTime, where the end
    // of the lifetime is just in or just out of it.
    const maxMicroseconds = 8640000000000000000;
    for (final (end, clock, now) in [
      ('last', '', DateTime.fromMicrosecondsSinceEpoch(1767225600000999)),
      ('first', '', DateTime.fromMicrosecondsSinceEpoch(999)),
      (
        'first',
        ', with a clock before 1970',
        DateTime.fromMicrosecondsSinceEpoch(-1001),
      ),
      (
        'first',
        ', with a clock on a whole millisecond',
        DateTime.fromMicrosecondsSinceEpoch(-2000),
      ),
    ]) {
      test('of an authorized request, with a lifetime that ends near the '
          '$end time of DateTime$clock, is returned, noted, and deleted by '
          'clearAuthorized', () async {
        final h = harness(store: MemoryStore());
        h.clock.set(now.toUtc());
        h.respond(200, body: 'of A', headers: _noStore);
        final edge = end == 'last' ? maxMicroseconds : -maxMicroseconds;
        final files = <CachedFile>[];
        for (final offset in [
          -2001, -2000, -1999, -1001, -1000, -999, -1, 0, //
          1, 999, 1000, 1001, 1999, 2000, 2001,
        ]) {
          final lifetime = Duration(
            microseconds: edge - now.microsecondsSinceEpoch + offset,
          );
          files.add(
            await h.cache.getFile(
              uri,
              headers: _credentials,
              temporaryFileLifetime: lifetime,
            ),
          );
          expect(debugReturnedFiles(h.cache), files.length);
        }

        await h.cache.clearAuthorized();

        for (final file in files) {
          expect(file.file.existsSync(), isFalse);
        }
        expect(debugReturnedFiles(h.cache), 0);
        expect(h.errors, isEmpty);
      });
    }

    test(
      'of an authorized request, kept from deletion, and a copy of it '
      'with another extension, are both deleted by clearAuthorized',
      () async {
        final h = harness();
        h.respond(200, body: 'of A', headers: lasting);
        final stored = await h.cache.getFile(uri, headers: _credentials);
        // The copy is the first temporary file: its getFile looks for the
        // temporary files whose lifetime passed, and leaves the note of the
        // stored file, which has no lifetime.
        final copy = await h.cache.getFile(
          uri,
          headers: _credentials,
          extension: 'mov',
        );
        expect(stored.isTemporary, isFalse);
        expect(copy.isTemporary, isTrue);

        await h.cache.clearAuthorized();

        expect(stored.file.existsSync(), isFalse);
        expect(copy.file.existsSync(), isFalse);
        expect(h.errors, isEmpty);
      },
    );

    test('is not noted when a clock set back comes before the last look: '
        'the next getFile that writes one looks again', () async {
      final h = harness(store: MemoryStore());
      h.respond(200, body: 'body', headers: _noStore);
      final start = h.clock.now();
      h.clock.set(start.add(const Duration(days: 365)));
      await h.cache.getFile(uri, temporaryFileLifetime: hour);
      h.clock.set(start);
      final files = [
        for (var i = 0; i < 3; i++)
          await h.cache.getFile(uri, temporaryFileLifetime: hour),
      ];

      h.clock.advance(const Duration(hours: 2));
      await h.cache.getFile(uri, temporaryFileLifetime: hour);

      // That of the year ahead, whose lifetime has not passed, and the last.
      expect(debugReturnedFiles(h.cache), 2);
      for (final file in files) {
        expect(file.file.existsSync(), isFalse);
      }
    });

    test('makes a getFile of an authorized request whose write waits for the '
        'delete of an expired file fail at a sign-out meanwhile, with no '
        'file', () async {
      final h = harness();
      h.respond(200, body: 'old', headers: _noStore, path: '$url/old');
      final old = await h.cache.getFile(
        Uri.parse('$url/old'),
        temporaryFileLifetime: hour,
      );
      h.clock.advance(const Duration(hours: 2));
      h.respond(200, body: 'of A', headers: _noStore);
      final deleting = Completer<void>();
      final go = Completer<void>();
      final mine = IOOverrides.runZoned(
        () => h.cache.getFile(
          uri,
          headers: _credentials,
          temporaryFileLifetime: hour,
        ),
        createFile: (path) {
          final file = Zone.root.run(() => File(path));
          return path == old.file.path
              ? _HeldDelete(file, deleting, go.future)
              : file;
        },
      );
      await deleting.future;

      await h.cache.clearAuthorized();
      go.complete();

      await expectLater(mine, throwsA(isA<NetCacheCancelledException>()));
      expect(transientFiles(), isEmpty);
      expect(debugReturnedFiles(h.cache), 0);
      expect(h.errors, isEmpty);
    });

    test('stays noted when it is a temporary file that cannot be deleted '
        'once its lifetime passed, and clearAuthorized deletes it', () async {
      final h = harness();
      h.respond(200, body: 'of A', headers: _noStore);
      final mine = await h.cache.getFile(
        uri,
        headers: _credentials,
        temporaryFileLifetime: hour,
      );
      h.clock.advance(const Duration(hours: 2));
      h.respond(200, body: 'public', headers: _noStore, path: '$url/p');
      final public = await IOOverrides.runZoned(
        () => h.cache.getFile(Uri.parse('$url/p'), temporaryFileLifetime: hour),
        createFile: (path) => _file(path, mine.file.path, true),
      );
      expect(mine.file.existsSync(), isTrue);
      expect(debugReturnedFiles(h.cache), 2);

      await h.cache.clearAuthorized();

      expect(mine.file.existsSync(), isFalse);
      expect(await public.file.readAsString(), 'public');
      expect(h.errors, isEmpty);
      public.release();
    });
  });
}

/// Waits until [done], within about 30 seconds: for a file that release
/// deletes in the background, which gives nothing to wait for.
Future<void> _until(bool Function() done) async {
  for (var i = 0; i < 3000; i++) {
    if (done()) return;
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  fail('Did not happen in time');
}

/// A file whose delete fails while [_refuse] says so.
final class _Refusing implements File {
  _Refusing(this._real, this._refuse);

  final File _real;
  final bool Function() _refuse;

  @override
  String get path => _real.path;

  @override
  Uri get uri => _real.uri;

  @override
  Future<FileSystemEntity> delete({bool recursive = false}) async {
    if (_refuse()) throw FileSystemException('Refused by the test', path);
    return Zone.root.run(_real.delete);
  }

  @override
  bool existsSync() => _real.existsSync();

  @override
  Object? noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('${invocation.memberName} in this test');
}

/// A directory whose create waits for [_wait] first.
final class _HeldCreate implements Directory {
  _HeldCreate(this._real, this._wait);

  final Directory _real;
  final Future<void> Function() _wait;

  @override
  String get path => _real.path;

  @override
  Uri get uri => _real.uri;

  @override
  Future<Directory> create({bool recursive = false}) async {
    await _wait();
    return Zone.root.run(() => _real.create(recursive: recursive));
  }

  @override
  Stream<FileSystemEntity> list({
    bool recursive = false,
    bool followLinks = true,
  }) => Zone.root.run(
    () => _real.list(recursive: recursive, followLinks: followLinks),
  );

  @override
  Object? noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('${invocation.memberName} in this test');
}

/// A stored body file whose length waits for [_wait] first.
final class _HeldLength implements File {
  _HeldLength(this._real, this._wait);

  final File _real;
  final Future<void> Function() _wait;

  @override
  String get path => _real.path;

  @override
  Uri get uri => _real.uri;

  @override
  Future<int> length() async {
    await _wait();
    return Zone.root.run(_real.length);
  }

  @override
  Object? noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('${invocation.memberName} in this test');
}

/// The file at [path], or one that cannot be deleted while [refused].
File _file(String path, String refusedPath, bool refused) {
  final file = Zone.root.run(() => File(path));
  return refused && path == refusedPath ? _Undeletable(file) : file;
}

/// A file whose delete waits for [_go] (after it tells [_deleting]), and
/// then deletes the file. Every other use of the file is not supported.
final class _HeldDelete implements File {
  _HeldDelete(this._real, this._deleting, this._go);

  final File _real;
  final Completer<void> _deleting;
  final Future<void> _go;

  @override
  String get path => _real.path;

  @override
  Uri get uri => _real.uri;

  @override
  Future<FileSystemEntity> delete({bool recursive = false}) async {
    if (!_deleting.isCompleted) _deleting.complete();
    await _go;
    // The file itself, in this zone, so that its errors stay in the test.
    return _real.delete(recursive: recursive);
  }

  @override
  bool existsSync() => _real.existsSync();

  @override
  Object? noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('${invocation.memberName} in this test');
}

/// A file that cannot be deleted, as one that a player holds open on
/// Windows. Every other use of the file is not supported.
final class _Undeletable implements File {
  _Undeletable(this._file);

  final File _file;

  @override
  String get path => _file.path;

  @override
  Uri get uri => _file.uri;

  @override
  Future<FileSystemEntity> delete({bool recursive = false}) async =>
      throw FileSystemException('Refused by the test', path);

  @override
  Object? noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('${invocation.memberName} in this test');
}
