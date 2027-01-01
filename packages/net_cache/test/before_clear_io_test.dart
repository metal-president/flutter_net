// What a sign-out (`clearAuthorized`) and a `clear` of the cache do about
// what earlier runs stored in the directory of a `DiskStore` that could not
// open it: it works in memory since it opened (`fallbackToMemory`), or its
// operations throw. `CacheStore.beforeClear` deletes it, or the cache's
// `onError` gets a `NetCacheStoreException` with `incompleteClear`.
@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:net_cache/io.dart';
import 'package:net_cache/net_cache.dart';
import 'package:net_cache/src/resuming.dart';
import 'package:net_cache/testing.dart';
import 'package:test/test.dart';

import 'continue_downloads.dart';
import 'helpers.dart';

const _cacheable = {'cache-control': 'max-age=60'};
const _signedIn = {'authorization': 'Bearer one'};
const _privateUrl = 'https://example.com/private';
const _publicUrl = 'https://example.com/public';

void main() {
  late Directory root;

  setUp(() async {
    // Resolved, as a DiskStore takes it for the paths of its files (on
    // macOS the temporary directory is behind a link).
    root = Directory(
      (await Directory.systemTemp.createTemp('net_cache_before_clear'))
          .resolveSymbolicLinksSync(),
    );
  });

  tearDown(() async {
    DiskStore.debugBeforeFileOperation = null;
    DiskStore.debugRetryOnAllPlatforms = false;
    try {
      await root.delete(recursive: true);
    } on FileSystemException {
      // Already gone.
    }
  });

  Directory dir() => Directory('${root.path}${Platform.pathSeparator}cache');

  String inDir(String name) => '${dir().path}${Platform.pathSeparator}$name';

  DiskStore store({bool fallbackToMemory = true, List<Object>? errors}) =>
      DiskStore(
        dir(),
        maxBytes: 1 << 20,
        fallbackToMemory: fallbackToMemory,
        flushDelay: Duration.zero,
        onError: errors == null ? null : (error, _) => errors.add(error),
        logLevel: LogLevel.none,
      );

  /// Stores, as an earlier run did, the response of an authorized request
  /// and one of a request without credentials.
  Future<void> earlierRun() async {
    final h = Harness(store: store(fallbackToMemory: false))
      ..respond(200, body: 'private', headers: _cacheable, path: _privateUrl)
      ..respond(200, body: 'public', headers: _cacheable, path: _publicUrl);
    await h.get(path: _privateUrl, headers: _signedIn);
    await h.get(path: _publicUrl);
    await h.close();
  }

  /// The URLs that the next store to open the directory finds.
  Future<List<String>> nextRunFinds() async {
    final next = store(fallbackToMemory: false);
    try {
      return [for (final entry in await next.entries()) entry.key]..sort();
    } finally {
      await next.close();
    }
  }

  /// The files in the directories of bodies and headers.
  Future<List<String>> bodyFiles() async {
    final out = <String>[];
    for (final name in ['data', 'headers']) {
      final sub = Directory(inDir(name));
      if (!await sub.exists()) continue;
      await for (final item in sub.list()) {
        if (item is File) out.add(item.path);
      }
    }
    return out;
  }

  Iterable<NetCacheStoreException> incomplete(List<Object> errors) => errors
      .whereType<NetCacheStoreException>()
      .where((e) => e.incompleteClear != null);

  /// A store of this isolate that holds the directory.
  Future<DiskStore> holder() async {
    final other = store(fallbackToMemory: false);
    addTearDown(other.close);
    await other.entries();
    return other;
  }

  group('a store in memory since it opened', () {
    // The cache puts a store of its own in front of the store for these
    // settings: it passes the call on.
    for (final (layers, harness) in [
      ('', (DiskStore s) => Harness(store: s)),
      (
        ', behind the memory layer',
        (DiskStore s) => Harness(store: s, memoryMaxBytes: 1 << 20),
      ),
      (
        ', with authorized responses in memory only',
        (DiskStore s) => Harness(
          store: s,
          storeAuthorizedResponses: AuthorizedStorage.memoryOnly,
        ),
      ),
    ]) {
      test('deletes at a sign-out what earlier runs stored, once the '
          'directory is free$layers', () async {
        await earlierRun();
        final other = await holder();
        final errors = <Object>[];
        final s = store(errors: errors);
        final h = harness(s);
        addTearDown(h.close);
        expect(await s.isDiskAvailable(), isFalse);
        await other.close();
        expect(await h.cache.clearAuthorized(), 0);
        expect(incomplete(h.errors), isEmpty);
        expect(errors, [isA<NetCacheStoreLockedException>()]);
        expect(await bodyFiles(), isEmpty);
        await h.close();
        expect(await nextRunFinds(), isEmpty);
      });
    }

    test('a store of this isolate that opens the directory during the '
        'deletion waits for it, and uses the directory', () async {
      await earlierRun();
      final other = await holder();
      final s = store(errors: []);
      final h = Harness(store: s);
      addTearDown(h.close);
      await s.entries();
      await other.close();
      final reached = Completer<void>();
      final gate = Completer<void>();
      DiskStore.debugBeforeFileOperation = (operation, path) async {
        if (operation == 'delete' && path == inDir('index')) {
          if (!reached.isCompleted) reached.complete();
          await gate.future;
        }
      };
      final signingOut = h.cache.clearAuthorized();
      await reached.future;
      final fresh = store(fallbackToMemory: true);
      addTearDown(fresh.close);
      final opening = fresh.entries();
      await settle();
      gate.complete();
      await signingOut;
      expect(await opening, isEmpty);
      expect(fresh.isUsingMemoryFallback, isFalse);
      expect(incomplete(h.errors), isEmpty);
    });

    test('a sign-out that worked leaves the store in memory', () async {
      await earlierRun();
      final other = await holder();
      final errors = <Object>[];
      final s = store(errors: errors);
      final h = Harness(store: s);
      addTearDown(h.close);
      expect(await s.isDiskAvailable(), isFalse);
      await other.close();
      expect(await h.cache.clearAuthorized(), 0);
      expect(incomplete(h.errors), isEmpty);
      expect(errors, [isA<NetCacheStoreLockedException>()]);
      // Still in memory, until the app restarts.
      expect(s.isUsingMemoryFallback, isTrue);
      expect(await bodyFiles(), isEmpty);
      expect(File(inDir('index')).existsSync(), isFalse);
      await h.close();
      expect(await nextRunFinds(), isEmpty);
    });

    test('tells a sign-out while the directory is held, and deletes it when '
        'it closes once the directory is free', () async {
      await earlierRun();
      final other = await holder();
      final s = store(errors: []);
      final h = Harness(store: s);
      addTearDown(h.close);
      await h.cache.clearAuthorized();
      final error = incomplete(h.errors).single;
      expect(error.incompleteClear, CacheClearScope.authorized);
      expect(error.cause, isA<NetCacheStoreLockedException>());
      // Nothing of the store that holds it is deleted.
      expect(await other.entries(), hasLength(2));
      await other.close();
      await h.close();
      expect(await nextRunFinds(), isEmpty);
    });

    test('tells it when it closes while the directory is still held', () async {
      await earlierRun();
      final other = await holder();
      final errors = <Object>[];
      final s = store(errors: errors);
      final h = Harness(store: s);
      await h.cache.clearAuthorized();
      expect(incomplete(h.errors), hasLength(1));
      await h.close();
      expect(
        incomplete(errors).single.incompleteClear,
        CacheClearScope.authorized,
      );
      expect(await other.entries(), hasLength(2));
    });

    test('a sign-out that worked owes nothing at close', () async {
      await earlierRun();
      final other = await holder();
      final errors = <Object>[];
      final s = store(errors: errors);
      final h = Harness(store: s);
      addTearDown(h.close);
      await h.cache.clearAuthorized();
      await other.close();
      await h.cache.clearAuthorized();
      // Another store uses the directory again before the close.
      await earlierRun();
      final again = await holder();
      await h.close();
      expect(incomplete(errors), isEmpty);
      expect(await again.entries(), hasLength(2));
    });

    test('a clear deletes what earlier runs stored, and does not throw while '
        'the directory is held', () async {
      await earlierRun();
      final other = await holder();
      final s = store(errors: []);
      final h = Harness(store: s);
      addTearDown(h.close);
      await h.cache.clear();
      expect(incomplete(h.errors).single.incompleteClear, CacheClearScope.all);
      await other.close();
      h.errors.clear();
      await h.cache.clear();
      expect(incomplete(h.errors), isEmpty);
      await h.close();
      expect(await nextRunFinds(), isEmpty);
    });

    for (final ofEarlier in [false, true]) {
      test('deletes the parts of interrupted downloads of earlier runs'
          '${ofEarlier ? ' of an earlier version' : ''}', () async {
        continueDownloads();
        final first = store(fallbackToMemory: false);
        final time = DateTime.utc(2026);
        final partial = CacheEntry(
          id: 'p',
          key: _privateUrl,
          url: Uri.parse(_privateUrl),
          statusCode: 200,
          headers: const {'etag': '"1"'},
          requestTime: time,
          responseTime: time,
          storedAt: time,
          lastAccessedAt: time,
          size: 3,
          authorized: true,
        );
        final writer = await first.openWrite(partial);
        writer.add([1, 2, 3]);
        expect(await first.keepPartial(writer, partial), isTrue);
        await first.close();
        expect(Directory(inDir('partial')).listSync(), hasLength(2));
        if (ofEarlier) debugContinuesDownloads = false;
        final other = await holder();
        expect(await other.partialBodies(), hasLength(ofEarlier ? 0 : 1));
        final s = store(errors: []);
        final h = Harness(store: s);
        addTearDown(h.close);
        await s.entries();
        await other.close();
        await h.cache.clearAuthorized();
        expect(incomplete(h.errors), isEmpty);
        await h.close();
        final next = store(fallbackToMemory: false);
        addTearDown(next.close);
        expect(await next.partialBodies(), isEmpty);
        expect(Directory(inDir('partial')).listSync(), isEmpty);
      });
    }

    test('tells an index file that cannot be deleted, and deletes the bodies '
        'all the same', () async {
      await earlierRun();
      final other = await holder();
      final s = store(errors: []);
      final h = Harness(store: s);
      addTearDown(h.close);
      await s.entries();
      await other.close();
      DiskStore.debugBeforeFileOperation = (operation, path) async {
        if (operation == 'delete' && path == inDir('index')) {
          throw FileSystemException('In use', path);
        }
      };
      await h.cache.clearAuthorized();
      final error = incomplete(h.errors).single;
      expect(error.cause, isA<FileSystemException>());
      expect(await bodyFiles(), isEmpty);
      expect(File(inDir('index')).existsSync(), isTrue);
      DiskStore.debugBeforeFileOperation = null;
      // Tried again at the close.
      await h.close();
      expect(File(inDir('index')).existsSync(), isFalse);
      expect(await nextRunFinds(), isEmpty);
    });

    test('tells, once and with their number, body files that cannot be '
        'deleted, which no entry names any more', () async {
      await earlierRun();
      final other = await holder();
      final errors = <Object>[];
      final s = store(errors: errors);
      final h = Harness(store: s);
      addTearDown(h.close);
      await s.entries();
      await other.close();
      DiskStore.debugBeforeFileOperation = (operation, path) async {
        if (operation == 'delete' && path == inDir('data')) {
          throw FileSystemException('In use', path);
        }
      };
      await h.cache.clearAuthorized();
      DiskStore.debugBeforeFileOperation = null;
      expect(incomplete(h.errors), isEmpty);
      final told = errors.whereType<NetCacheStoreException>().single;
      expect(told.message, startsWith('2 files that earlier runs stored'));
      expect(told.incompleteClear, isNull);
      await h.close();
      // The next store does not find them, and deletes them (its close
      // waits for that).
      expect(await nextRunFinds(), isEmpty);
      expect(await bodyFiles(), isEmpty);
    });

    test('deletes what an encrypting store of an earlier run stored', () async {
      final cipher = InsecureTestCipher();
      DiskStore encrypting() => DiskStore(
        dir(),
        maxBytes: 1 << 20,
        cipher: cipher,
        logLevel: LogLevel.none,
      );
      final first = Harness(store: encrypting())
        ..respond(200, body: 'private', headers: _cacheable, path: _privateUrl);
      await first.get(path: _privateUrl, headers: _signedIn);
      await first.close();
      expect(await bodyFiles(), hasLength(2));
      final other = await holder();
      final s = store(errors: []);
      final h = Harness(store: s);
      addTearDown(h.close);
      await s.entries();
      await other.close();
      await h.cache.clearAuthorized();
      expect(incomplete(h.errors), isEmpty);
      expect(await bodyFiles(), isEmpty);
      await h.close();
      final next = encrypting();
      addTearDown(next.close);
      expect(await next.entries(), isEmpty);
    });

    test(
      'tries a delete again where the platform asks for that (Windows)',
      () async {
        DiskStore.debugRetryOnAllPlatforms = true;
        await earlierRun();
        final other = await holder();
        final s = store(errors: []);
        final h = Harness(store: s);
        addTearDown(h.close);
        await s.entries();
        await other.close();
        var refusals = 0;
        DiskStore.debugBeforeFileOperation = (operation, path) async {
          if (operation == 'delete' && path == inDir('index') && refusals < 2) {
            refusals++;
            throw FileSystemException('In use for a moment', path);
          }
        };
        await h.cache.clearAuthorized();
        expect(refusals, 2);
        expect(incomplete(h.errors), isEmpty);
        await h.close();
        expect(await nextRunFinds(), isEmpty);
      },
    );

    test('a close during the deletion waits for it', () async {
      await earlierRun();
      final other = await holder();
      final s = store(errors: []);
      final h = Harness(store: s);
      addTearDown(h.close);
      await s.entries();
      await other.close();
      final reached = Completer<void>();
      final gate = Completer<void>();
      DiskStore.debugBeforeFileOperation = (operation, path) async {
        if (operation == 'delete' && path == inDir('index')) {
          if (!reached.isCompleted) reached.complete();
          await gate.future;
        }
      };
      final signingOut = s.beforeClear(CacheClearScope.authorized);
      await reached.future;
      var closed = false;
      final closing = s.close().then((_) => closed = true);
      await settle();
      expect(closed, isFalse);
      gate.complete();
      await signingOut;
      await closing;
      expect(await nextRunFinds(), isEmpty);
    });

    test('tells a sign-out when the directory is not there, and leaves '
        'what has its name as it is', () async {
      final s = DiskStore(
        Directory('${dir().path}${Platform.pathSeparator}none'),
        maxBytes: 1 << 20,
        fallbackToMemory: true,
        logLevel: LogLevel.none,
      );
      // The directory cannot be made: a file has its name.
      await dir().create(recursive: true);
      await File(inDir('none')).writeAsString('a file');
      final h = Harness(store: s);
      addTearDown(h.close);
      await h.cache.clearAuthorized();
      expect(s.isUsingMemoryFallback, isTrue);
      // The directory may be on storage that comes back, with what earlier
      // runs stored there: the store cannot tell that nothing is there.
      expect(
        incomplete(h.errors).single.incompleteClear,
        CacheClearScope.authorized,
      );
      expect(await File(inDir('none')).readAsString(), 'a file');
    });

    test('a store of another process holds the directory', () async {
      await earlierRun();
      final process = await Process.start(Platform.resolvedExecutable, [
        'run',
        'test/fixtures/hold_lock.dart',
        dir().path,
      ]);
      addTearDown(process.kill);
      final ready = await process.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .first
          .timeout(const Duration(seconds: 60));
      expect(ready, 'ready');
      final s = store(errors: []);
      final h = Harness(store: s);
      addTearDown(h.close);
      await h.cache.clearAuthorized();
      expect(
        incomplete(h.errors).single.cause,
        isA<NetCacheStoreLockedException>(),
      );
      expect(await bodyFiles(), hasLength(4));
      await process.stdin.close();
      await process.exitCode;
      await h.cache.clearAuthorized();
      expect(incomplete(h.errors), hasLength(1));
      await h.close();
      expect(await nextRunFinds(), isEmpty);
    }, timeout: const Timeout(Duration(minutes: 2)));
  });

  group('a store whose operations throw since it opened', () {
    test('deletes at a sign-out what earlier runs stored, once the '
        'directory is free', () async {
      await earlierRun();
      final other = await holder();
      final s = store(fallbackToMemory: false);
      final h = Harness(store: s);
      addTearDown(h.close);
      expect(await s.isDiskAvailable(), isFalse);
      await h.cache.clearAuthorized();
      expect(
        incomplete(h.errors).single.incompleteClear,
        CacheClearScope.authorized,
      );
      expect(await other.entries(), hasLength(2));
      await other.close();
      h.errors.clear();
      await h.cache.clearAuthorized();
      expect(incomplete(h.errors), isEmpty);
      // Its operations still throw what opening threw.
      await expectLater(
        s.entries(),
        throwsA(isA<NetCacheStoreLockedException>()),
      );
      expect(await s.isDiskAvailable(), isFalse);
      await h.close();
      expect(await nextRunFinds(), isEmpty);
    });
  });

  // A store that could not open its directory, which is not there at the
  // sign-out (storage that is not mounted, a path that is a file): what
  // earlier runs stored there can come back with it.
  group('a store whose directory is not there at a sign-out', () {
    final moved = '${Platform.pathSeparator}moved';

    /// Stores as an earlier run did, then takes the directory away and puts
    /// a file with its name, so that the store cannot open it.
    Future<void> earlierRunTakenAway() async {
      await earlierRun();
      await dir().rename('${root.path}$moved');
      await File(dir().path).writeAsString('not a directory');
    }

    /// The errors whose `incompleteClear` is set because no directory was
    /// found at its path.
    Iterable<NetCacheStoreException> notFound(List<Object> errors) =>
        incomplete(errors).where(
          (e) =>
              e.message.contains('found no directory') &&
              e.cause is FileSystemException &&
              (e.cause! as FileSystemException).path == dir().path,
        );

    /// Puts the directory of the earlier run back.
    Future<void> putBack() async {
      if (await File(dir().path).exists()) await File(dir().path).delete();
      await Directory('${root.path}$moved').rename(dir().path);
    }

    for (final fallback in [true, false]) {
      for (final missing in [false, true]) {
        final how = missing ? 'missing' : 'a file';
        final settings = '(fallbackToMemory: $fallback, the path $how)';
        test('tells a sign-out, and deletes at the next one what came back '
            '$settings', () async {
          await earlierRunTakenAway();
          final s = store(fallbackToMemory: fallback, errors: []);
          final h = Harness(store: s);
          addTearDown(h.close);
          expect(await s.isDiskAvailable(), isFalse);
          if (missing) await File(dir().path).delete();
          await h.cache.clearAuthorized();
          expect(
            incomplete(h.errors).single.incompleteClear,
            CacheClearScope.authorized,
          );
          expect(notFound(h.errors), hasLength(1));
          await putBack();
          h.errors.clear();
          await h.cache.clearAuthorized();
          expect(incomplete(h.errors), isEmpty);
          await h.close();
          expect(await nextRunFinds(), isEmpty);
        });

        test('deletes what came back when it closes $settings', () async {
          await earlierRunTakenAway();
          final errors = <Object>[];
          final s = store(fallbackToMemory: fallback, errors: errors);
          final h = Harness(store: s);
          addTearDown(h.close);
          await s.isDiskAvailable();
          if (missing) await File(dir().path).delete();
          await h.cache.clearAuthorized();
          expect(incomplete(h.errors), hasLength(1));
          await putBack();
          await h.close();
          expect(incomplete(errors), isEmpty);
          expect(await nextRunFinds(), isEmpty);
        });

        test('tells it again when it closes while the directory is still '
            'not there $settings', () async {
          await earlierRunTakenAway();
          final errors = <Object>[];
          final s = store(fallbackToMemory: fallback, errors: errors);
          final h = Harness(store: s);
          await s.isDiskAvailable();
          if (missing) await File(dir().path).delete();
          await h.cache.clearAuthorized();
          expect(incomplete(h.errors), hasLength(1));
          await h.close();
          expect(
            incomplete(errors).single.incompleteClear,
            CacheClearScope.authorized,
          );
          expect(notFound(errors), hasLength(1));
          await putBack();
          // The app calls clearAuthorized at the next start, as the README
          // asks: the response of the user who signed out is not found
          // after it.
          final next = Harness(store: store(fallbackToMemory: false));
          addTearDown(next.close);
          await next.cache.clearAuthorized();
          await next.close();
          expect(await nextRunFinds(), [_publicUrl]);
        });
      }

      test(
        'tells a clear of the cache (fallbackToMemory: $fallback)',
        () async {
          await earlierRunTakenAway();
          final s = store(fallbackToMemory: fallback, errors: []);
          final h = Harness(store: s);
          addTearDown(h.close);
          await s.isDiskAvailable();
          if (fallback) {
            await h.cache.clear();
          } else {
            // Its clear throws what opening threw.
            await expectLater(h.cache.clear(), throwsA(anything));
          }
          expect(
            notFound(h.errors).single.incompleteClear,
            CacheClearScope.all,
          );
          await putBack();
          h.errors.clear();
          if (fallback) await h.cache.clear();
          await h.close();
          if (fallback) expect(await nextRunFinds(), isEmpty);
        },
      );
    }
  });

  group('a store that left its directory while it ran', () {
    test('deletes nothing of the store that uses the directory now', () async {
      final s = store(errors: []);
      final h = Harness(store: s)
        ..respond(200, body: 'private', headers: _cacheable, path: _privateUrl);
      addTearDown(h.close);
      await h.get(path: _privateUrl, headers: _signedIn);
      await s.debugTakenByAnotherStore();
      expect(s.isUsingMemoryFallback, isTrue);
      // Its own files are deleted when this returns.
      await s.flush();
      final other = await holder();
      final time = DateTime.utc(2026);
      final entry = CacheEntry(
        id: 'other',
        key: _publicUrl,
        url: Uri.parse(_publicUrl),
        statusCode: 200,
        headers: const {},
        requestTime: time,
        responseTime: time,
        storedAt: time,
        lastAccessedAt: time,
        size: 1,
      );
      final writer = await other.openWrite(entry);
      writer.add([1]);
      await writer.commit(entry);
      await other.flush();
      await h.cache.clearAuthorized();
      await h.cache.clear();
      expect(incomplete(h.errors), isEmpty);
      expect(await other.entries(), hasLength(1));
      expect(await bodyFiles(), hasLength(2));
    });

    test('deletes again at a sign-out the files of its own that it could '
        'not delete when it left', () async {
      final s = store(errors: []);
      final h = Harness(store: s)
        ..respond(200, body: 'private', headers: _cacheable, path: _privateUrl);
      addTearDown(h.close);
      await h.get(path: _privateUrl, headers: _signedIn);
      // Stored once the cache wrote what it read.
      await h.cache.flush();
      final files = await bodyFiles();
      expect(files, hasLength(2));
      DiskStore.debugBeforeFileOperation = (operation, path) async {
        if (operation == 'delete' && files.contains(path)) {
          throw FileSystemException('In use', path);
        }
      };
      await s.debugTakenByAnotherStore();
      await s.flush();
      expect(await bodyFiles(), hasLength(2));
      await h.cache.clearAuthorized();
      final error = incomplete(h.errors).single;
      expect(error.message, startsWith('2 files that this store wrote'));
      DiskStore.debugBeforeFileOperation = null;
      h.errors.clear();
      await h.cache.clearAuthorized();
      expect(incomplete(h.errors), isEmpty);
      expect(await bodyFiles(), isEmpty);
    });

    test('deletes them when it closes, also without a sign-out', () async {
      final errors = <Object>[];
      final s = store(errors: errors);
      final h = Harness(store: s)
        ..respond(200, body: 'private', headers: _cacheable, path: _privateUrl);
      addTearDown(h.close);
      await h.get(path: _privateUrl, headers: _signedIn);
      await h.cache.flush();
      final files = await bodyFiles();
      expect(files, hasLength(2));
      DiskStore.debugBeforeFileOperation = (operation, path) async {
        if (operation == 'delete' && files.contains(path)) {
          throw FileSystemException('In use', path);
        }
      };
      await s.debugTakenByAnotherStore();
      await s.flush();
      expect(await bodyFiles(), hasLength(2));
      DiskStore.debugBeforeFileOperation = null;
      await h.close();
      expect(await bodyFiles(), isEmpty);
      expect(incomplete(errors), isEmpty);
    });

    test(
      'deletes them when it closes after a sign-out that could not',
      () async {
        final errors = <Object>[];
        final s = store(errors: errors);
        final h = Harness(store: s)
          ..respond(
            200,
            body: 'private',
            headers: _cacheable,
            path: _privateUrl,
          );
        addTearDown(h.close);
        await h.get(path: _privateUrl, headers: _signedIn);
        // Stored once the cache wrote what it read.
        await h.cache.flush();
        final files = await bodyFiles();
        expect(files, hasLength(2));
        DiskStore.debugBeforeFileOperation = (operation, path) async {
          if (operation == 'delete' && files.contains(path)) {
            throw FileSystemException('In use', path);
          }
        };
        await s.debugTakenByAnotherStore();
        await s.flush();
        await h.cache.clearAuthorized();
        expect(incomplete(h.errors), hasLength(1));
        DiskStore.debugBeforeFileOperation = null;
        await h.close();
        expect(await bodyFiles(), isEmpty);
        expect(incomplete(errors), isEmpty);
      },
    );

    test('deletes them at the next flush once it can, also without a '
        'sign-out', () async {
      final s = store(errors: []);
      final h = Harness(store: s)
        ..respond(200, body: 'private', headers: _cacheable, path: _privateUrl);
      addTearDown(h.close);
      await h.get(path: _privateUrl, headers: _signedIn);
      await h.cache.flush();
      final files = await bodyFiles();
      expect(files, hasLength(2));
      DiskStore.debugBeforeFileOperation = (operation, path) async {
        if (operation == 'delete' && files.contains(path)) {
          throw FileSystemException('In use', path);
        }
      };
      await s.debugTakenByAnotherStore();
      await s.flush();
      expect(await bodyFiles(), hasLength(2));
      DiskStore.debugBeforeFileOperation = null;
      // Before the app closes the store.
      await s.flush();
      expect(await bodyFiles(), isEmpty);
    });

    test('deletes them at the next flush after a sign-out that could not, '
        'and the flush tells nothing', () async {
      final errors = <Object>[];
      final s = store(errors: errors);
      final h = Harness(store: s)
        ..respond(200, body: 'private', headers: _cacheable, path: _privateUrl);
      addTearDown(h.close);
      await h.get(path: _privateUrl, headers: _signedIn);
      await h.cache.flush();
      final files = await bodyFiles();
      expect(files, hasLength(2));
      var failing = true;
      DiskStore.debugBeforeFileOperation = (operation, path) async {
        if (failing && operation == 'delete' && files.contains(path)) {
          throw FileSystemException('In use', path);
        }
      };
      await s.debugTakenByAnotherStore();
      await h.cache.clearAuthorized();
      expect(incomplete(h.errors), hasLength(1));
      // The flush of the cache, as an app calls it.
      await h.cache.flush();
      expect(await bodyFiles(), hasLength(2));
      expect(incomplete(h.errors), hasLength(1));
      failing = false;
      await h.cache.flush();
      expect(await bodyFiles(), isEmpty);
      // Nothing is left: the next sign-out and the close tell nothing.
      await h.cache.clearAuthorized();
      await h.close();
      expect(incomplete(h.errors), hasLength(1));
      expect(incomplete(errors), isEmpty);
    });

    test('tells the files that it cannot delete again in one warning at '
        'each flush', () async {
      final logs = <NetLogRecord>[];
      final s = DiskStore(
        dir(),
        maxBytes: 1 << 20,
        fallbackToMemory: true,
        flushDelay: Duration.zero,
        onError: (_, _) {},
        logLevel: LogLevel.debug,
        onLog: logs.add,
      );
      final h = Harness(store: s)
        ..respond(200, body: 'private', headers: _cacheable, path: _privateUrl);
      addTearDown(h.close);
      await h.get(path: _privateUrl, headers: _signedIn);
      await h.cache.flush();
      final files = await bodyFiles();
      expect(files, hasLength(2));
      DiskStore.debugBeforeFileOperation = (operation, path) async {
        if (operation == 'delete' && files.contains(path)) {
          throw FileSystemException('In use', path);
        }
      };
      await s.debugTakenByAnotherStore();
      await s.flush();
      logs.clear();
      await s.flush();
      final warnings = logs.where((r) => r.level == LogLevel.warning);
      expect(warnings.map((r) => r.message), [
        startsWith('2 files that this store wrote'),
      ]);
      // A sign-out tells their number in its error, and its flush in one
      // warning: not one more for the try before the removal.
      logs.clear();
      await h.cache.clearAuthorized();
      expect(
        logs.where(
          (r) => r.level == LogLevel.warning && r.message.contains('again'),
        ),
        hasLength(1),
      );
      DiskStore.debugBeforeFileOperation = null;
      logs.clear();
      await s.flush();
      expect(await bodyFiles(), isEmpty);
      expect(logs.where((r) => r.level == LogLevel.warning), isEmpty);
    });

    test('deletes at the next flush a body file whose delete failed when '
        'the read that used it ended', () async {
      final s = store(errors: []);
      final h = Harness(store: s)
        ..respond(200, body: 'private', headers: _cacheable, path: _privateUrl);
      addTearDown(h.close);
      await h.get(path: _privateUrl, headers: _signedIn);
      await h.cache.flush();
      expect(await bodyFiles(), hasLength(2));
      final entry = (await s.entries()).single;
      final read = (await s.openRead(entry))!;
      final body = StreamIterator(read.body);
      await s.debugTakenByAnotherStore();
      await s.flush();
      // The body file stays for the read; the headers file went.
      final files = await bodyFiles();
      expect(files, hasLength(1));
      var failing = true;
      DiskStore.debugBeforeFileOperation = (operation, path) async {
        if (failing && operation == 'delete' && files.contains(path)) {
          throw FileSystemException('In use', path);
        }
      };
      final bytes = <int>[];
      while (await body.moveNext()) {
        bytes.addAll(body.current);
      }
      expect(utf8.decode(bytes), 'private');
      await s.flush();
      expect(await bodyFiles(), files);
      failing = false;
      await s.flush();
      expect(await bodyFiles(), isEmpty);
    });
  });

  group('a clear in a directory that cannot be locked again', () {
    // The owner and lock files went, and the lock file cannot be made
    // again (on a disk that became read-only, for example): the store
    // cannot tell whether the directory is still its own, so it empties
    // nothing there, works in memory, and deletes the files that it wrote.
    // (On Windows the lock file cannot be deleted while it is open.)
    Future<T> lockRefused<T>(Future<T> Function() body) => IOOverrides.runZoned(
      body,
      createFile: (path) {
        final file = Zone.root.run(() => File(path));
        return path == inDir('lock') ? _OpenRefused(file) : file;
      },
    );

    Future<DiskStore> stored(List<Object> errors) async {
      final s = store(fallbackToMemory: false, errors: errors);
      final h = Harness(store: s)
        ..respond(200, body: 'private', headers: _cacheable, path: _privateUrl);
      addTearDown(h.close);
      await h.get(path: _privateUrl, headers: _signedIn);
      await h.cache.flush();
      expect(await bodyFiles(), hasLength(2));
      await File(inDir('owner')).delete();
      await File(inDir('lock')).delete();
      return s;
    }

    /// Two entries stored, as [stored] does.
    Future<DiskStore> storedTwo(List<Object> errors) async {
      final s = store(fallbackToMemory: false, errors: errors);
      final h = Harness(store: s)
        ..respond(200, body: 'private', headers: _cacheable, path: _privateUrl)
        ..respond(200, body: 'public', headers: _cacheable, path: _publicUrl);
      addTearDown(h.close);
      await h.get(path: _privateUrl, headers: _signedIn);
      await h.get(path: _publicUrl);
      await h.cache.flush();
      expect(await bodyFiles(), hasLength(4));
      await File(inDir('owner')).delete();
      await File(inDir('lock')).delete();
      return s;
    }

    Future<NetCacheStoreException?> clearRefused(DiskStore s) =>
        lockRefused(() async {
          try {
            await s.clear();
          } on NetCacheStoreException catch (error) {
            return error;
          }
          return null;
        });

    test('says that the files it wrote are deleted once they are', () async {
      final errors = <Object>[];
      final s = await stored(errors);
      addTearDown(s.close);
      final thrown = await lockRefused(() async {
        try {
          await s.clear();
        } on NetCacheStoreException catch (error) {
          return error;
        }
        return null;
      });
      expect(thrown, isNotNull);
      expect(thrown!.incompleteClear, isNull);
      expect(thrown.message, contains('could not be locked again'));
      expect(thrown.message, contains('deleted the files that it wrote'));
      expect(s.isUsingMemoryFallback, isTrue);
      expect(await bodyFiles(), isEmpty);
      // What went to onError before the files were deleted says nothing of
      // them.
      for (final error in errors.whereType<NetCacheStoreException>()) {
        if (identical(error, thrown)) continue;
        expect(error.message, isNot(contains('are deleted')));
      }
    }, testOn: '!windows');

    test('counts apart a file that a read still uses, which goes when the '
        'read ends', () async {
      final errors = <Object>[];
      final s = await stored(errors);
      addTearDown(s.close);
      final entry = (await s.entries()).single;
      final read = (await s.openRead(entry))!;
      final body = StreamIterator(read.body);
      final thrown = await lockRefused(() async {
        try {
          await s.clear();
        } on NetCacheStoreException catch (error) {
          return error;
        }
        return null;
      });
      expect(thrown, isNotNull);
      expect(thrown!.incompleteClear, isNull);
      expect(
        thrown.message,
        contains(
          'deleted the files that it wrote there, except 1 that reads or '
          'writes still use',
        ),
      );
      expect(await bodyFiles(), hasLength(1));
      while (await body.moveNext()) {}
      await s.flush();
      expect(await bodyFiles(), isEmpty);
    }, testOn: '!windows');

    test('tells the files that it could not delete, as an incomplete clear '
        'of all, and deletes them at the next flush', () async {
      final errors = <Object>[];
      final s = await stored(errors);
      addTearDown(s.close);
      final files = await bodyFiles();
      var failing = true;
      DiskStore.debugBeforeFileOperation = (operation, path) async {
        if (failing && operation == 'delete' && files.contains(path)) {
          throw FileSystemException('In use', path);
        }
      };
      final thrown = await lockRefused(() async {
        try {
          await s.clear();
        } on NetCacheStoreException catch (error) {
          return error;
        }
        return null;
      });
      expect(thrown, isNotNull);
      expect(thrown!.incompleteClear, CacheClearScope.all);
      expect(thrown.message, contains('could not be locked again'));
      expect(
        thrown.message,
        contains(
          '2 files that it wrote there could '
          'not be deleted',
        ),
      );
      expect(await bodyFiles(), hasLength(2));
      failing = false;
      await s.flush();
      expect(await bodyFiles(), isEmpty);
    }, testOn: '!windows');

    test('counts a file that a read still uses apart from those that could '
        'not be deleted', () async {
      final s = await storedTwo([]);
      addTearDown(s.close);
      final entries = await s.entries();
      final read = (await s.openRead(entries[0]))!;
      final body = StreamIterator(read.body);
      final other = s.fileOf(entries[1])!.path;
      DiskStore.debugBeforeFileOperation = (operation, path) async {
        if (operation == 'delete' && path == other) {
          throw FileSystemException('In use', path);
        }
      };
      final thrown = await clearRefused(s);
      expect(thrown?.incompleteClear, CacheClearScope.all);
      expect(
        thrown!.message,
        allOf(
          contains('1 files that it wrote there could not be deleted'),
          contains('; 1 more that reads or writes still use go when'),
        ),
      );
      while (await body.moveNext()) {}
      DiskStore.debugBeforeFileOperation = null;
      await s.flush();
      expect(await bodyFiles(), isEmpty);
    }, testOn: '!windows');

    test('does not count a file of a read that ends while it tries again '
        'as one that could not be deleted', () async {
      final s = await storedTwo([]);
      addTearDown(s.close);
      final entries = await s.entries();
      final pinnedBody = s.fileOf(entries[0])!.path;
      final otherBody = s.fileOf(entries[1])!.path;
      final read = (await s.openRead(entries[0]))!;
      final body = StreamIterator(read.body);
      var otherCalls = 0;
      var pinnedCalls = 0;
      final reached = Completer<void>();
      final retrying = Completer<void>();
      final pinnedDelete = Completer<void>();
      addTearDown(() {
        if (!retrying.isCompleted) retrying.complete();
        if (!pinnedDelete.isCompleted) pinnedDelete.complete();
      });
      DiskStore.debugBeforeFileOperation = (operation, path) async {
        if (operation != 'delete') return;
        if (path == otherBody) {
          otherCalls++;
          // Fails when the store falls back, and works when it tries
          // again: held there until the read ended.
          if (otherCalls == 1) throw FileSystemException('In use', path);
          if (otherCalls == 2) {
            reached.complete();
            await retrying.future;
          }
        } else if (path == pinnedBody) {
          pinnedCalls++;
          // The delete that the end of the read starts, in the background.
          if (pinnedCalls == 1) await pinnedDelete.future;
        }
      };
      final clearing = clearRefused(s);
      await reached.future;
      while (await body.moveNext()) {}
      retrying.complete();
      // The clear waits for that delete before it counts. Ten turns of the
      // event loop, and no more: without that wait, it would count (and
      // throw) within them, since nothing else holds it.
      var counted = false;
      unawaited(clearing.whenComplete(() => counted = true));
      for (var i = 0; i < 10; i++) {
        await Future<void>.delayed(Duration.zero);
      }
      expect(counted, isFalse);
      pinnedDelete.complete();
      final thrown = await clearing;
      expect(thrown?.incompleteClear, isNull);
      expect(thrown!.message, contains('deleted the files that it wrote'));
      expect(await bodyFiles(), isEmpty);
    }, testOn: '!windows');

    test('does not count a writer that has no file yet', () async {
      final s = store(fallbackToMemory: false, errors: []);
      addTearDown(s.close);
      await s.entries();
      final time = DateTime.utc(2026);
      final entry = CacheEntry(
        id: 'w',
        key: _publicUrl,
        url: Uri.parse(_publicUrl),
        statusCode: 200,
        headers: const {},
        requestTime: time,
        responseTime: time,
        storedAt: time,
        lastAccessedAt: time,
        size: 1,
      );
      final writer = await s.openWrite(entry);
      addTearDown(writer.abort);
      await File(inDir('owner')).delete();
      await File(inDir('lock')).delete();
      final thrown = await clearRefused(s);
      expect(thrown?.incompleteClear, isNull);
      expect(
        thrown!.message,
        endsWith('deleted the files that it wrote there'),
      );
    }, testOn: '!windows');

    test('tells them again when it closes while they are left', () async {
      final errors = <Object>[];
      final s = await stored(errors);
      final files = await bodyFiles();
      DiskStore.debugBeforeFileOperation = (operation, path) async {
        if (operation == 'delete' && files.contains(path)) {
          throw FileSystemException('In use', path);
        }
      };
      final thrown = await lockRefused(() async {
        try {
          await s.clear();
        } on NetCacheStoreException catch (error) {
          return error;
        }
        return null;
      });
      expect(thrown?.incompleteClear, CacheClearScope.all);
      errors.clear();
      await s.close();
      expect(incomplete(errors).single.incompleteClear, CacheClearScope.all);
      expect(await bodyFiles(), hasLength(2));
    }, testOn: '!windows');

    test('through the cache, onError gets that incomplete clear '
        'once', () async {
      final errors = <Object>[];
      final s = store(fallbackToMemory: false, errors: []);
      final h = Harness(store: s)
        ..respond(200, body: 'private', headers: _cacheable, path: _privateUrl);
      addTearDown(h.close);
      await h.get(path: _privateUrl, headers: _signedIn);
      await h.cache.flush();
      final files = await bodyFiles();
      await File(inDir('owner')).delete();
      await File(inDir('lock')).delete();
      DiskStore.debugBeforeFileOperation = (operation, path) async {
        if (operation == 'delete' && files.contains(path)) {
          throw FileSystemException('In use', path);
        }
      };
      await lockRefused(() async {
        await expectLater(
          h.cache.clear(),
          throwsA(
            isA<NetCacheStoreException>().having(
              (e) => e.incompleteClear,
              'incompleteClear',
              CacheClearScope.all,
            ),
          ),
        );
      });
      errors.addAll(incomplete(h.errors));
      expect(errors, hasLength(1));
      expect(
        (errors.single as NetCacheStoreException).message,
        contains('could not be deleted'),
      );
    }, testOn: '!windows');
  });

  test(
    'a store that uses its directory deletes nothing before a removal',
    () async {
      await earlierRun();
      final s = store(fallbackToMemory: false);
      addTearDown(s.close);
      await s.beforeClear(CacheClearScope.all);
      expect(await s.entries(), hasLength(2));
    },
  );

  test('isDiskAvailable throws once the store is closed', () async {
    final s = store();
    await s.close();
    await expectLater(s.isDiskAvailable(), throwsStateError);
  });

  test('a mark that a change waiting to be written kept after a sign-out '
      'stays at a flush between the marking of the next sign-out and its '
      'removal: a run killed before that removal is written does not find '
      'what it removed', () async {
    final s = DiskStore(
      dir(),
      maxBytes: 1 << 20,
      flushDelay: const Duration(hours: 1),
      logLevel: LogLevel.none,
    );
    Future<CacheEntry> put(String name, {bool authorized = true}) async {
      final entry = _entry(name, authorized: authorized);
      final writer = await s.openWrite(entry);
      writer.add([1, 2, 3, 4]);
      return writer.commit(entry);
    }

    final one = await put('one');
    final two = await put('two');
    final open = await put('open', authorized: false);
    await s.flush();
    // The first sign-out is written; a removal of the response without
    // credentials waits to be written at its clearsDone, so that the mark
    // stays.
    await s.beforeClear(CacheClearScope.authorized);
    await s.remove(one.id);
    await s.flush();
    await s.remove(open.id);
    await s.clearsDone();
    expect(File(inDir('pending-clear')).existsSync(), isTrue);
    // The next sign-out marks the same scope; a flush of the app comes
    // before its removal.
    await s.beforeClear(CacheClearScope.authorized);
    await s.flush();
    expect(File(inDir('pending-clear')).existsSync(), isTrue);
    await s.remove(two.id);
    // Killed now: a copy of the directory as it is.
    final killed = Directory('${root.path}${Platform.pathSeparator}killed');
    await for (final item in dir().list(recursive: true)) {
      if (item is! File || item.uri.pathSegments.last == 'lock') continue;
      final copy = File(
        '${killed.path}${item.path.substring(dir().path.length)}',
      );
      await copy.parent.create(recursive: true);
      try {
        await item.copy(copy.path);
      } on PathNotFoundException {
        // Deleted meanwhile by the store, in the background (the files of
        // what it removed): not there when the app is killed either.
      }
    }
    await s.close();
    final next = DiskStore(killed, maxBytes: 1 << 20, logLevel: LogLevel.none);
    addTearDown(next.close);
    expect([for (final entry in await next.entries()) entry.key], isEmpty);
  });
}

/// An entry named [name], stored at a fixed time.
CacheEntry _entry(String name, {required bool authorized}) {
  final key = 'https://example.com/$name';
  final time = DateTime.utc(2026);
  return CacheEntry(
    id: sha256.convert(utf8.encode(key)).toString(),
    key: key,
    url: Uri.parse(key),
    statusCode: 200,
    headers: _cacheable,
    requestTime: time,
    responseTime: time,
    storedAt: time,
    lastAccessedAt: time,
    size: 4,
    digest: '0000000000000001',
    authorized: authorized,
  );
}

/// A file whose [open] is refused, as on a disk that became read-only.
final class _OpenRefused implements File {
  _OpenRefused(this._file);

  final File _file;

  @override
  String get path => _file.path;

  @override
  Uri get uri => _file.uri;

  @override
  Future<RandomAccessFile> open({FileMode mode = FileMode.read}) async =>
      throw FileSystemException('Read-only file system', path);

  @override
  Object? noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('${invocation.memberName} in this test');
}
