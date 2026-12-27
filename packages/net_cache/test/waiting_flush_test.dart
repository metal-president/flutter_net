// A flush of a DiskStore that waited for another flush, whose write of
// the index failed, writes the index anew itself before it returns, or
// throws: a sign-out whose write waited so tells the failure, and an app
// killed right after it does not find what it removed. A close that
// comes while a sign-out writes its removal keeps the mark of that
// removal until it is written.
@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:net_cache/io.dart';
import 'package:net_cache/net_cache.dart';
import 'package:test/test.dart';

const _credentials = 'Bearer secret-of-A';
final _ofA = Uri.parse('https://example.com/of-a');
final _public = Uri.parse('https://example.com/public');

void main() {
  late Directory root;
  late Directory directory;
  late List<Object> storeErrors;
  late List<Object> cacheErrors;
  late DiskStore store;
  late NetCache cache;
  var copies = 0;
  // What the hook of the store refuses.
  var renameRefused = false;

  (DiskStore, NetCache) open(Directory directory) {
    final store = DiskStore(
      directory,
      maxBytes: 16 << 20,
      flushDelay: const Duration(hours: 1),
      logLevel: LogLevel.none,
      onError: (error, _) => storeErrors.add(error),
    );
    final cache = NetCache(
      store: store,
      memoryMaxBytes: 0,
      retry: RetryOptions.none,
      logLevel: LogLevel.none,
      onError: (error, _) => cacheErrors.add(error),
      client: MockClient(
        (request) async => http.Response(
          'of ${request.headers['authorization']}',
          200,
          headers: {'cache-control': 'max-age=600'},
          request: request,
        ),
      ),
    );
    addTearDown(cache.close);
    return (store, cache);
  }

  /// The directory as an app that is killed now leaves it; [withoutMark]:
  /// without the mark of a removal that the store had not written
  /// (`pending-clear`), for what the index file holds.
  Directory killedNow({bool withoutMark = true}) {
    final copy = Directory(
      '${root.path}${Platform.pathSeparator}killed${copies++}',
    );
    for (final file in directory.listSync(recursive: true).whereType<File>()) {
      final name = file.uri.pathSegments.last;
      if (name == 'lock' || (withoutMark && name == 'pending-clear')) {
        continue;
      }
      final target = File(
        '${copy.path}${file.path.substring(directory.path.length)}',
      );
      target.parent.createSync(recursive: true);
      file.copySync(target.path);
    }
    return copy;
  }

  /// The URLs that the next start of an app killed now lists.
  Future<List<Uri>> listedAtNextStart({bool withoutMark = true}) async {
    final (_, next) = open(killedNow(withoutMark: withoutMark));
    return [for (final entry in await next.entries()) entry.url];
  }

  /// Holds the next write of records to the index file until the
  /// returned function is called; that write then fails, as on a full
  /// disk, unless [fails] is false. [held] completes once it holds.
  void Function() holdNextAppend(Completer<void> held, {bool fails = true}) {
    final released = Completer<void>();
    var armed = true;
    DiskStore.debugBeforeIndexAppend = (path) async {
      if (!armed) return;
      armed = false;
      held.complete();
      await released.future;
      if (fails) throw FileSystemException('No space left on device', path);
    };
    addTearDown(() => DiskStore.debugBeforeIndexAppend = null);
    return released.complete;
  }

  /// Completes once the next flush waits for the lock of the index file
  /// (behind the one that holds it).
  Future<void> nextFlushWaits() {
    final waits = Completer<void>();
    DiskStore.debugFlushWaitsForIndexLock = () async {
      DiskStore.debugFlushWaitsForIndexLock = null;
      waits.complete();
    };
    addTearDown(() => DiskStore.debugFlushWaitsForIndexLock = null);
    return waits.future;
  }

  setUp(() async {
    // Resolved, as a DiskStore takes it for the paths of its files (on
    // macOS the temporary directory is behind a link).
    root = Directory(
      Directory.systemTemp
          .createTempSync('net_cache_waiting_flush')
          .resolveSymbolicLinksSync(),
    );
    directory = Directory('${root.path}${Platform.pathSeparator}cache');
    storeErrors = [];
    cacheErrors = [];
    renameRefused = false;
    DiskStore.debugRetryOnNoPlatform = true;
    DiskStore.debugBeforeFileOperation = (operation, path) async {
      if (!path.startsWith(directory.path)) return;
      final name = path.substring(path.lastIndexOf(Platform.pathSeparator) + 1);
      if (operation == 'rename' && renameRefused && name.startsWith('index.')) {
        throw FileSystemException('Refused by the test', path);
      }
    };
    addTearDown(() {
      DiskStore.debugBeforeFileOperation = null;
      DiskStore.debugRetryOnNoPlatform = false;
    });
    addTearDown(() async {
      // The stores of the test closed first (their tear-downs ran).
      if (root.existsSync()) await root.delete(recursive: true);
    });
    (store, cache) = open(directory);
    await cache.get(_ofA, headers: {'authorization': _credentials});
    await cache.get(_public);
    await cache.flush();
  });

  group('a flush that waited for another flush whose write of the index '
      'failed', () {
    test('writes the index anew before it returns: an app killed right '
        'after it does not find what was removed', () async {
      final [entry] = await store.entries().then(
        (all) => all.where((e) => e.url == _public).toList(),
      );
      await store.remove(entry.id);
      final held = Completer<void>();
      final release = holdNextAppend(held);
      final first = store.flush();
      await held.future;
      final waits = nextFlushWaits();
      final second = store.flush();
      await waits;
      release();
      await expectLater(first, throwsA(isA<FileSystemException>()));
      await second;
      expect(await listedAtNextStart(), [_ofA]);
      expect(storeErrors, isEmpty);
    });

    test('throws when the index cannot be written anew either', () async {
      final [entry] = await store.entries().then(
        (all) => all.where((e) => e.url == _public).toList(),
      );
      await store.remove(entry.id);
      final held = Completer<void>();
      final release = holdNextAppend(held);
      final first = store.flush();
      await held.future;
      final waits = nextFlushWaits();
      final second = store.flush();
      await waits;
      renameRefused = true;
      release();
      await expectLater(first, throwsA(isA<FileSystemException>()));
      await expectLater(
        second,
        throwsA(
          isA<NetCacheStoreException>().having(
            (e) => e.message,
            'message',
            contains('could not be written again'),
          ),
        ),
      );
    });

    test('a removal that reaches the store while a flush writes is written '
        'by that flush too', () async {
      final held = Completer<void>();
      final release = holdNextAppend(held, fails: false);
      // Something for the flush to write.
      await cache.put('https://example.com/put', [
        1,
        2,
        3,
      ], freshFor: const Duration(hours: 1));
      final flushing = store.flush();
      await held.future;
      final [entry] = await store.entries().then(
        (all) => all.where((e) => e.url == _public).toList(),
      );
      await store.remove(entry.id);
      release();
      await flushing;
      expect(
        await listedAtNextStart(),
        unorderedEquals([_ofA, Uri.parse('https://example.com/put')]),
      );
    });
  });

  group('a sign-out while the app flushes the store itself, and that write '
      'fails', () {
    /// Starts a flush of the app whose write fails, and a sign-out whose
    /// write waits for it; [beforeTheFailure] runs once both wait.
    Future<(Future<void>, Future<int>)> signOutBehindAFailure({
      void Function()? beforeTheFailure,
    }) async {
      // Something for the flush of the app to write.
      await cache.put('https://example.com/put', [
        1,
        2,
        3,
      ], freshFor: const Duration(hours: 1));
      final held = Completer<void>();
      final release = holdNextAppend(held);
      final ofTheApp = store.flush();
      await held.future;
      final waits = nextFlushWaits();
      final signOut = cache.clearAuthorized();
      await waits;
      beforeTheFailure?.call();
      release();
      return (ofTheApp, signOut);
    }

    test('writes its removal before it returns: an app killed right after '
        'it does not find the responses of the user', () async {
      final (ofTheApp, signOut) = await signOutBehindAFailure();
      // The app gets the failure of its own call.
      await expectLater(ofTheApp, throwsA(isA<FileSystemException>()));
      expect(await signOut, 1);
      expect(await listedAtNextStart(), isNot(contains(_ofA)));
      expect([...storeErrors, ...cacheErrors], isEmpty);
    });

    test('when the index cannot be written anew either, the onError of the '
        'cache gets that failure, and the next start removes the responses '
        'of the user again', () async {
      final (ofTheApp, signOut) = await signOutBehindAFailure(
        beforeTheFailure: () => renameRefused = true,
      );
      await expectLater(ofTheApp, throwsA(isA<FileSystemException>()));
      expect(await signOut, 1);
      expect(cacheErrors, [
        isA<NetCacheStoreException>().having(
          (e) => e.message,
          'message',
          contains('could not be written again'),
        ),
      ]);
      expect(storeErrors, isEmpty);
      // The index file still names the response of the user; the mark of
      // the removal has the next start remove it again.
      expect(await listedAtNextStart(), contains(_ofA));
      expect(await listedAtNextStart(withoutMark: false), [_public]);
    });

    test('whose removal the failed write carried, writes it anew before it '
        'returns: an app killed right after it does not find the responses '
        'of the user', () async {
      final held = Completer<void>();
      final release = holdNextAppend(held);
      Future<void>? ofTheApp;
      var flushes = 0;
      DiskStore.debugFlushWaitsForIndexLock = () async {
        if (flushes++ > 0) return;
        // The sign-out has removed, and its flush is about to wait for
        // the index. The app flushes the store first: that write takes
        // the removal of the sign-out.
        ofTheApp = store.flush();
        await held.future;
      };
      addTearDown(() => DiskStore.debugFlushWaitsForIndexLock = null);
      final signOut = cache.clearAuthorized();
      await held.future;
      release();
      await expectLater(ofTheApp, throwsA(isA<FileSystemException>()));
      expect(await signOut, 1);
      expect(await listedAtNextStart(), [_public]);
      expect([...storeErrors, ...cacheErrors], isEmpty);
    });
  });

  group('a close while a sign-out writes its removal', () {
    File mark() =>
        File('${directory.path}${Platform.pathSeparator}pending-clear');

    test('keeps the mark of the removal when that write fails, and the '
        'index cannot be written anew: the next start removes the '
        'responses of the user again', () async {
      final held = Completer<void>();
      final release = holdNextAppend(held);
      final signOut = cache.clearAuthorized();
      await held.future;
      expect(mark().existsSync(), isTrue);
      // The flush of the close waits for the write of the sign-out.
      final waits = nextFlushWaits();
      final closing = cache.close();
      await waits;
      expect(mark().existsSync(), isTrue);
      renameRefused = true;
      release();
      expect(await signOut, 1);
      await closing;
      expect(mark().existsSync(), isTrue);
      // The index file still names the response of the user.
      expect(await listedAtNextStart(), contains(_ofA));
      expect(await listedAtNextStart(withoutMark: false), [_public]);
    });

    test('lets the mark go once that write worked', () async {
      final held = Completer<void>();
      final release = holdNextAppend(held, fails: false);
      final signOut = cache.clearAuthorized();
      await held.future;
      final waits = nextFlushWaits();
      final closing = cache.close();
      await waits;
      release();
      expect(await signOut, 1);
      await closing;
      expect(mark().existsSync(), isFalse);
      expect(await listedAtNextStart(), [_public]);
      expect([...storeErrors, ...cacheErrors], isEmpty);
    });
  });
}
