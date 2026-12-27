// A removeWhere that is part of a sign-out (forSignOut): with a DiskStore,
// it marks a removal of all before it removes, and the mark goes once the
// removal is written. When it cannot end (a close that does not wait
// longer, a store that fails), or the mark cannot be written, onError is
// told once, and the mark stays: the next start empties the store.
@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:net_cache/io.dart';
import 'package:net_cache/net_cache.dart';
import 'package:net_cache/testing.dart';
import 'package:test/test.dart';

final _ofUser = Uri.parse('https://example.com/of-user');
final _other = Uri.parse('https://example.com/other');
final _authorized = Uri.parse('https://example.com/authorized');
final _other2 = Uri.parse('https://example.com/other-2');

typedef _Kind = ({String operation, String where});

const _writeMark = (operation: 'write', where: 'pending-clear');
const _appendIndex = (operation: 'append', where: 'index');
const _syncIndex = (operation: 'sync', where: 'index');

String _nameOf(_Kind kind) => switch (kind) {
  _writeMark => 'the write of the mark of the removal',
  _appendIndex => 'the write to the index file',
  _syncIndex => 'the sync of the index file',
  _ => '${kind.operation} of ${kind.where}',
};

void main() {
  late Directory root;
  late Directory directory;
  late List<Object> errors;
  late List<String> events;

  /// The kinds of file operation that fail now.
  var failing = <_Kind>{};

  /// Whether a kind fails once and then works.
  var once = false;

  /// The bodies that the server sends, by URL: what a test adds to each
  /// once the request was sent (see [openCache]).
  late Map<Uri, StreamController<List<int>>> bodies;

  setUp(() {
    // Resolved, as a DiskStore takes it for the paths of its files (on
    // macOS the temporary directory is behind a link).
    root = Directory(
      Directory.systemTemp
          .createTempSync('net_cache_sign_out_removal')
          .resolveSymbolicLinksSync(),
    );
    directory = Directory('${root.path}${Platform.pathSeparator}cache');
    errors = [];
    events = [];
    failing = {};
    once = false;
    bodies = {};
    DiskStore.debugRetryOnNoPlatform = true;
    Future<void> before(String operation, String path) async {
      if (!path.startsWith(directory.path)) return;
      final relative = path.substring(directory.path.length);
      final first = relative
          .split(Platform.pathSeparator)
          .firstWhere((part) => part.isNotEmpty, orElse: () => '');
      final kind = (operation: operation, where: first);
      if (kind == _writeMark) events.add('write mark');
      if (failing.contains(kind)) {
        if (once) failing = {...failing}..remove(kind);
        throw FileSystemException('Refused by the test', path);
      }
    }

    DiskStore.debugBeforeFileOperation = before;
    DiskStore.debugBeforeIndexAppend = (path) => before('append', path);
    addTearDown(() async {
      DiskStore.debugBeforeFileOperation = null;
      DiskStore.debugBeforeIndexAppend = null;
      DiskStore.debugRetryOnNoPlatform = false;
      try {
        await root.delete(recursive: true);
      } on FileSystemException {
        // Left for the system.
      }
    });
  });

  File markFile() =>
      File('${directory.path}${Platform.pathSeparator}pending-clear');

  _GateStore openStore() {
    final store = _GateStore(
      DiskStore(
        directory,
        maxBytes: 16 << 20,
        // The store writes its index when it is asked to.
        flushDelay: const Duration(hours: 1),
        logLevel: LogLevel.none,
        onError: (error, _) => errors.add(error),
      ),
      events,
    );
    return store;
  }

  NetCache openCache(CacheStore store) {
    final cache = NetCache(
      store: store,
      // The server answers with the body that the test sends for the URL.
      client: MockClient.streaming(
        (request, _) async => http.StreamedResponse(
          bodies[request.url]!.stream,
          200,
          headers: {'cache-control': 'max-age=3600'},
          request: request,
        ),
      ),
      retry: RetryOptions.none,
      memoryMaxBytes: 0,
      logLevel: LogLevel.none,
      onError: (error, _) => errors.add(error),
    );
    addTearDown(cache.close);
    return cache;
  }

  Future<NetCache> storeBoth(CacheStore store) async {
    final cache = openCache(store);
    for (final url in [_ofUser, _other]) {
      await cache.put(url, [1, 2, 3], freshFor: const Duration(hours: 1));
    }
    await cache.flush();
    events.clear();
    return cache;
  }

  /// Whether a cache opened anew on the directory returns the response of
  /// [url] from the store.
  Future<bool> foundAfterStart(Uri url) async {
    final cache = openCache(openStore());
    final response = await cache.get(url, policy: CachePolicy.cacheOnly);
    await cache.close();
    return response.statusCode == 200;
  }

  Iterable<NetCacheStoreException> incompleteClears() => errors
      .whereType<NetCacheStoreException>()
      .where((error) => error.incompleteClear != null);

  test('writes a mark of all before it removes, and lets it go once the '
      'removal is written; the next start keeps the other responses', () async {
    final cache = await storeBoth(openStore());
    final count = await cache.removeWhere(
      (entry) => entry.url == _ofUser,
      forSignOut: true,
    );
    expect(count, 1);
    expect(events, ['write mark', 'remove']);
    expect(markFile().existsSync(), isFalse);
    expect(errors, isEmpty);
    await cache.close();
    expect(await foundAfterStart(_ofUser), isFalse);
    expect(await foundAfterStart(_other), isTrue);
    expect(errors, isEmpty);
  });

  test('without forSignOut, writes no mark', () async {
    final cache = await storeBoth(openStore());
    expect(await cache.removeWhere((entry) => entry.url == _ofUser), 1);
    expect(events, ['remove']);
    expect(markFile().existsSync(), isFalse);
  });

  test('when a close does not wait longer for it: onError is told once, with '
      'a scope of all, the mark stays, and the next start empties the '
      'store', () async {
    final store = openStore();
    final cache = await storeBoth(store);
    store.holdRemove = Completer<void>();
    final removing = cache.removeWhere(
      (entry) => entry.url == _ofUser,
      forSignOut: true,
    );
    await store.removeReached.future;
    final watch = Stopwatch()..start();
    await cache.close();
    expect(watch.elapsed, greaterThan(const Duration(seconds: 4)));
    expect(incompleteClears(), hasLength(1));
    expect(incompleteClears().single.incompleteClear, CacheClearScope.all);
    expect(markFile().existsSync(), isTrue);
    store.holdRemove!.complete();
    await removing;
    expect(incompleteClears(), hasLength(1));
    expect(markFile().existsSync(), isTrue);
    expect(await foundAfterStart(_ofUser), isFalse);
    expect(await foundAfterStart(_other), isFalse);
    expect(markFile().existsSync(), isFalse);
  });

  test('when a close does not wait longer for it and the mark could not be '
      'written: onError is told once, that the store may return them when '
      'it is opened next', () async {
    final store = openStore();
    final cache = await storeBoth(store);
    store
      ..refuseBeforeClear = true
      ..holdRemove = Completer<void>();
    final removing = cache.removeWhere(
      (entry) => entry.url == _ofUser,
      forSignOut: true,
    );
    await store.removeReached.future;
    await cache.close();
    expect(incompleteClears(), hasLength(1));
    expect(incompleteClears().single.incompleteClear, CacheClearScope.all);
    expect(
      incompleteClears().single.message,
      allOf(
        contains('the mark of the removal may not be written'),
        contains('may return them when it is opened next'),
        isNot(contains('empties itself')),
      ),
    );
    store.holdRemove!.complete();
    await removing;
    expect(incompleteClears(), hasLength(1));
  });

  test('when a close does not wait longer for it while it writes the mark: '
      'onError is told that the store empties itself if the mark is written '
      'before it closes, and it is', () async {
    final store = openStore();
    final cache = await storeBoth(store);
    store.holdBeforeClear = Completer<void>();
    final removing = cache.removeWhere(
      (entry) => entry.url == _ofUser,
      forSignOut: true,
    );
    await pumpEventQueue();
    final closing = cache.close();
    while (incompleteClears().isEmpty) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    expect(
      incompleteClears().single.message,
      contains(
        'the mark of the removal was not written yet: a store that '
        'marks removals empties itself when it is opened next if it '
        'writes that mark before it closes',
      ),
    );
    store.holdBeforeClear!.complete();
    await closing;
    await removing;
    expect(incompleteClears(), hasLength(1));
    expect(markFile().existsSync(), isTrue);
    expect(await foundAfterStart(_ofUser), isFalse);
    expect(await foundAfterStart(_other), isFalse);
  });

  test('when the store fails to remove: onError is told once, with a scope '
      'of all, the mark stays at flush and close, and the next start '
      'empties the store', () async {
    final store = openStore();
    final cache = await storeBoth(store);
    store.refuseRemove = true;
    final count = await cache.removeWhere(
      (entry) => entry.url == _ofUser,
      forSignOut: true,
    );
    expect(count, 0);
    expect(incompleteClears(), hasLength(1));
    expect(incompleteClears().single.incompleteClear, CacheClearScope.all);
    expect(errors, hasLength(1));
    store.refuseRemove = false;
    // Neither a flush nor a sign-out lets the mark go.
    await cache.flush();
    await cache.clearAuthorized();
    expect(markFile().existsSync(), isTrue);
    await cache.close();
    expect(markFile().existsSync(), isTrue);
    expect(errors, hasLength(1));
    expect(await foundAfterStart(_ofUser), isFalse);
    expect(await foundAfterStart(_other), isFalse);
  });

  test('when the store fails to list the responses: onError is told once, '
      'with a scope of all, and the mark stays', () async {
    final store = openStore();
    final cache = await storeBoth(store);
    store.refuseFindIds = true;
    expect(
      await cache.removeWhere(
        (entry) => entry.url == _ofUser,
        forSignOut: true,
      ),
      0,
    );
    expect(incompleteClears(), hasLength(1));
    expect(errors, hasLength(1));
    store.refuseFindIds = false;
    await cache.close();
    expect(markFile().existsSync(), isTrue);
    expect(await foundAfterStart(_ofUser), isFalse);
  });

  test('when the test throws: the caller gets it, onError is told nothing, '
      'and the mark stays at flush and close, so that the next start '
      'empties the store', () async {
    final cache = await storeBoth(openStore());
    await expectLater(
      cache.removeWhere(
        (entry) => throw StateError('Thrown by the test'),
        forSignOut: true,
      ),
      throwsStateError,
    );
    expect(errors, isEmpty);
    await cache.flush();
    expect(markFile().existsSync(), isTrue);
    await cache.close();
    expect(markFile().existsSync(), isTrue);
    expect(await foundAfterStart(_other), isFalse);
  });

  test('when the test throws and the mark cannot be written: the caller '
      'gets the error of the test, and onError is told once that the mark '
      'may not be written', () async {
    final cache = await storeBoth(openStore());
    failing = {_writeMark};
    await expectLater(
      cache.removeWhere(
        (entry) => throw StateError('Thrown by the test'),
        forSignOut: true,
      ),
      throwsStateError,
    );
    expect(incompleteClears(), hasLength(1));
    expect(errors, hasLength(1));
    expect(incompleteClears().single.incompleteClear, CacheClearScope.all);
  });

  test('when the test matches nothing, a mark that cannot be written is not '
      'told: it was for nothing', () async {
    final cache = await storeBoth(openStore());
    failing = {_writeMark};
    expect(await cache.removeWhere((entry) => false, forSignOut: true), 0);
    failing = {};
    expect(errors, isEmpty);
    await cache.close();
    expect(await foundAfterStart(_other), isTrue);
  });

  test('when a close told that it did not wait longer for it, the removal '
      'tells nothing more when it ends with a failure before the store '
      'closes', () async {
    final store = openStore();
    final cache = await storeBoth(store);
    await cache.put(
      _authorized,
      [1, 2, 3],
      freshFor: const Duration(hours: 1),
      authorized: true,
    );
    await cache.flush();
    final entries = await store.entries();
    final ofUser = entries.firstWhere((entry) => entry.url == _ofUser).id;
    final authorized = entries.firstWhere((entry) => entry.authorized).id;
    // The removal of the user's entry fails once let go; a sign-out holds
    // the lock of the cache meanwhile, which the close then waits for
    // past its 5 seconds.
    final user = (
      gate: Completer<void>(),
      reached: Completer<void>(),
      fail: true,
    );
    final signOut = (
      gate: Completer<void>(),
      reached: Completer<void>(),
      fail: false,
    );
    store.holds[ofUser] = user;
    store.holds[authorized] = signOut;
    final removing = cache.removeWhere(
      (entry) => entry.id == ofUser,
      forSignOut: true,
    );
    await user.reached.future;
    final signingOut = cache.clearAuthorized();
    await signOut.reached.future;
    final closing = cache.close();
    await Future<void>.delayed(const Duration(milliseconds: 5300));
    expect(incompleteClears(), hasLength(1));
    user.gate.complete();
    expect(await removing, 0);
    signOut.gate.complete();
    await signingOut;
    await closing;
    expect(incompleteClears(), hasLength(1));
    expect(incompleteClears().single.incompleteClear, CacheClearScope.all);
    expect(markFile().existsSync(), isTrue);
  });

  test('a clear that works after such a failure lets the mark go', () async {
    final store = openStore();
    final cache = await storeBoth(store);
    store.refuseRemove = true;
    await cache.removeWhere((entry) => entry.url == _ofUser, forSignOut: true);
    store.refuseRemove = false;
    expect(markFile().existsSync(), isTrue);
    await cache.clear();
    expect(markFile().existsSync(), isFalse);
    await cache.close();
    expect(markFile().existsSync(), isFalse);
    expect(incompleteClears(), hasLength(1));
  });

  test('a response that it could not remove is not returned while the app '
      'runs, also after another sign-out that could not remove it, and its '
      'removal is tried again at the next flush', () async {
    final store = openStore();
    final cache = await storeBoth(store);
    store.refuseRemove = true;
    expect(
      await cache.removeWhere(
        (entry) => entry.url == _ofUser,
        forSignOut: true,
      ),
      0,
    );
    Future<int> status(Uri url) async =>
        (await cache.get(url, policy: CachePolicy.cacheOnly)).statusCode;
    expect(await status(_ofUser), 504);
    expect(await status(_other), 200);
    // Not counted again, and still not returned.
    expect(
      await cache.removeWhere(
        (entry) => entry.url == _ofUser,
        forSignOut: true,
      ),
      0,
    );
    await cache.clearAuthorized();
    expect(await status(_ofUser), 504);
    expect(incompleteClears(), isNotEmpty);
    Future<List<String>> stored() =>
        store.inner.findIds((entry) => entry.url == '$_ofUser');
    expect(await stored(), hasLength(1));
    store.refuseRemove = false;
    final told = errors.length;
    await cache.flush();
    expect(errors, hasLength(told));
    expect(await stored(), isEmpty);
    expect(await status(_other), 200);
  });

  Future<int> statusOf(NetCache cache, Uri url) async =>
      (await cache.get(url, policy: CachePolicy.cacheOnly)).statusCode;

  for (final where in ['data', 'headers']) {
    for (final authorized in [false, true]) {
      test('when the $where file of an entry that it removed '
          '(${authorized ? '' : 'not '}marked authorized) cannot be '
          'deleted: onError is told once, with a scope of all, and the next '
          'start deletes the file', () async {
        final store = openStore();
        final cache = openCache(store);
        for (final url in [_ofUser, _other]) {
          await cache.put(
            url,
            [1, 2, 3],
            freshFor: const Duration(hours: 1),
            authorized: authorized,
          );
        }
        await cache.flush();
        failing = {(operation: 'delete', where: where)};
        final count = await cache.removeWhere(
          (entry) => entry.url == _ofUser,
          forSignOut: true,
        );
        expect(count, 1);
        expect(incompleteClears(), hasLength(1));
        expect(incompleteClears().single.incompleteClear, CacheClearScope.all);
        expect(await statusOf(cache, _ofUser), 504);
        await cache.close();
        failing = {};
        expect(await foundAfterStart(_ofUser), isFalse);
        expect(await foundAfterStart(_other), isTrue);
        final left = Directory(
          '${directory.path}${Platform.pathSeparator}$where',
        ).listSync(recursive: true).whereType<File>();
        expect(left, hasLength(1));
        expect(incompleteClears(), hasLength(1));
      });
    }
  }

  /// Sends a request for [url], whose response the server sends once the
  /// test adds its body to the returned controller and closes it.
  StreamController<List<int>> request(NetCache cache, Uri url) {
    final body = bodies[url] = StreamController<List<int>>();
    unawaited(cache.get(url));
    return body;
  }

  Future<List<String>> storedOf(_GateStore store, Uri url) =>
      store.inner.findIds((entry) => entry.url == '$url');

  /// Waits until the store holds a response of [url].
  Future<void> untilStored(_GateStore store, Uri url) async {
    while ((await storedOf(store, url)).isEmpty) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
  }

  test('when the store cannot read an entry again when it is to remove it, '
      'the removal removes it as it read it', () async {
    final store = openStore();
    final cache = await storeBoth(store);
    final id = (await storedOf(store, _ofUser)).single;
    store.getCounts.clear();
    // The removal reads it, then reads it again under the lock of its id.
    store.refuseGetFrom[id] = 2;
    final count = await cache.removeWhere(
      (entry) => entry.url == _ofUser,
      forSignOut: true,
    );
    store.refuseGetFrom.clear();
    expect(count, 1);
    expect(await statusOf(cache, _ofUser), 504);
    await cache.flush();
    expect(await storedOf(store, _ofUser), isEmpty);
  });

  test('a beforeClear of authorized during the removal (that of a '
      'clearAuthorized) keeps the scope of all: the data file of an entry '
      'that the store dropped (not marked authorized) that cannot be '
      'deleted is told with a scope of all', () async {
    final store = openStore();
    await storeBoth(store);
    final id = (await storedOf(store, _ofUser)).single;
    final disk = store.inner;
    await disk.beforeClear(CacheClearScope.all);
    await disk.beforeClear(CacheClearScope.authorized);
    failing = {(operation: 'delete', where: 'data')};
    await disk.remove(id);
    await disk.flush();
    await expectLater(
      disk.clearsDone(),
      throwsA(
        isA<NetCacheStoreException>().having(
          (error) => error.incompleteClear,
          'incompleteClear',
          CacheClearScope.all,
        ),
      ),
    );
    failing = {};
  });

  for (final (how, refuse) in [
    ('read', (_GateStore store, bool on) => store.refuseGet = on),
    ('list', (_GateStore store, bool on) => store.refuseFindIds = on),
  ]) {
    test('when the store cannot $how the entries at the removal, what the '
        'test matches is not returned while the app runs, and the next '
        'flush removes it', () async {
      final store = openStore();
      final cache = await storeBoth(store);
      refuse(store, true);
      expect(
        await cache.removeWhere(
          (entry) => entry.url == _ofUser,
          forSignOut: true,
        ),
        0,
      );
      refuse(store, false);
      expect(incompleteClears(), hasLength(1));
      expect(incompleteClears().single.incompleteClear, CacheClearScope.all);
      expect(await statusOf(cache, _ofUser), 504);
      expect(await statusOf(cache, _other), 200);
      expect(await storedOf(store, _ofUser), hasLength(1));
      await cache.flush();
      expect(incompleteClears(), hasLength(1));
      expect(await storedOf(store, _ofUser), isEmpty);
      expect(await storedOf(store, _other), hasLength(1));
      expect(await statusOf(cache, _other), 200);
    });
  }

  test('a removal that fails while a flush tries again what a sign-out '
      'could not remove is not forgotten by that flush', () async {
    final store = openStore();
    final cache = await storeBoth(store);
    await cache.put(
      _authorized,
      [1, 2, 3],
      freshFor: const Duration(hours: 1),
      authorized: true,
    );
    await cache.flush();
    final entries = await store.entries();
    final ofUser = entries.firstWhere((entry) => entry.url == _ofUser).id;
    final authorized = entries.firstWhere((entry) => entry.authorized).id;
    ({Completer<void> gate, Completer<void> reached, bool fail}) failing() =>
        (gate: Completer<void>(), reached: Completer<void>(), fail: true);
    // The sign-out leaves the authorized response.
    final first = failing()..gate.complete();
    store.holds[authorized] = first;
    await cache.clearAuthorized();
    expect(await statusOf(cache, _authorized), 504);
    final user = failing();
    final again = failing();
    store.holds[ofUser] = user;
    store.holds[authorized] = again;
    final removing = cache.removeWhere(
      (entry) => entry.url == _ofUser,
      forSignOut: true,
    );
    await user.reached.future;
    // The flush tries the authorized response again, and the removal of
    // the user's response fails meanwhile.
    final flushing = cache.flush();
    await again.reached.future;
    user.gate.complete();
    expect(await removing, 0);
    again.gate.complete();
    await flushing;
    expect(await statusOf(cache, _ofUser), 504);
    expect(await statusOf(cache, _authorized), 504);
    expect(await statusOf(cache, _other), 200);
    store.holds.clear();
    await cache.flush();
    expect(await storedOf(store, _ofUser), isEmpty);
    expect(await statusOf(cache, _other), 200);
  });

  test('a response that the cache stores in place of one that the removal '
      'could not remove is returned, and is not removed again', () async {
    final store = openStore();
    final cache = await storeBoth(store);
    store.refuseRemove = true;
    await cache.removeWhere((entry) => entry.url == _ofUser, forSignOut: true);
    expect(await statusOf(cache, _ofUser), 504);
    // The next user's.
    await cache.put(_ofUser, [4, 5, 6], freshFor: const Duration(hours: 1));
    final response = await cache.get(_ofUser, policy: CachePolicy.cacheOnly);
    expect(response.statusCode, 200);
    expect(response.bodyBytes, [4, 5, 6]);
    store.refuseRemove = false;
    await cache.flush();
    expect(await storedOf(store, _ofUser), hasLength(1));
    expect(await statusOf(cache, _ofUser), 200);
    expect(incompleteClears(), hasLength(1));
  });

  test('a clearAuthorized tries again what the removal could not '
      'remove', () async {
    final store = openStore();
    final cache = await storeBoth(store);
    store.refuseRemove = true;
    await cache.removeWhere((entry) => entry.url == _ofUser, forSignOut: true);
    store.refuseRemove = false;
    await cache.clearAuthorized();
    expect(await storedOf(store, _ofUser), isEmpty);
    expect(await statusOf(cache, _other), 200);
    expect(incompleteClears(), hasLength(1));
  });

  test('a clearAuthorized that cannot remove it either tells so in an error '
      'of its own, and it is still not returned', () async {
    final store = openStore();
    final cache = await storeBoth(store);
    store.refuseRemove = true;
    await cache.removeWhere((entry) => entry.url == _ofUser, forSignOut: true);
    await cache.clearAuthorized();
    expect(incompleteClears(), hasLength(2));
    expect(incompleteClears().last.incompleteClear, CacheClearScope.all);
    expect(await statusOf(cache, _ofUser), 504);
    store.refuseRemove = false;
  });

  for (final (how, refuse) in [
    ('read', (_GateStore store, bool on) => store.refuseGet = on),
    ('list', (_GateStore store, bool on) => store.refuseFindIds = on),
  ]) {
    test('a flush that cannot $how the entries keeps it from being '
        'returned, and tells so', () async {
      final store = openStore();
      final cache = await storeBoth(store);
      store.refuseRemove = true;
      await cache.removeWhere(
        (entry) => entry.url == _ofUser,
        forSignOut: true,
      );
      store.refuseRemove = false;
      refuse(store, true);
      await cache.flush();
      refuse(store, false);
      expect(incompleteClears(), hasLength(2));
      expect(incompleteClears().last.incompleteClear, CacheClearScope.all);
      expect(await statusOf(cache, _ofUser), 504);
      await cache.flush();
      expect(await storedOf(store, _ofUser), isEmpty);
      expect(incompleteClears(), hasLength(2));
    });
  }

  test('a later removal for a sign-out tries it again first', () async {
    final store = openStore();
    final cache = await storeBoth(store);
    store.refuseRemove = true;
    await cache.removeWhere((entry) => entry.url == _ofUser, forSignOut: true);
    store.refuseRemove = false;
    expect(await cache.removeWhere((_) => false, forSignOut: true), 0);
    expect(await storedOf(store, _ofUser), isEmpty);
    expect(await statusOf(cache, _other), 200);
    expect(incompleteClears(), hasLength(1));
  });

  test('a removal that fails on what an earlier one left counts it '
      'once', () async {
    final store = openStore();
    final cache = await storeBoth(store);
    store.refuseRemove = true;
    bool ofUser(CacheEntry entry) => entry.url == _ofUser;
    await cache.removeWhere(ofUser, forSignOut: true);
    await cache.removeWhere(ofUser, forSignOut: true);
    expect(incompleteClears(), hasLength(2));
    expect(incompleteClears().last.message, contains('1 stored response'));
    // Also when the later one is for something else.
    await cache.removeWhere((_) => false, forSignOut: true);
    expect(incompleteClears(), hasLength(3));
    expect(incompleteClears().last.message, contains('1 stored response'));
    store.refuseRemove = false;
  });

  test('what the removal is for is not returned while it runs', () async {
    final store = openStore();
    final cache = await storeBoth(store);
    final entries = await store.entries();
    final other = entries.firstWhere((entry) => entry.url == _other).id;
    final hold = (
      gate: Completer<void>(),
      reached: Completer<void>(),
      fail: false,
    );
    store.holds[other] = hold;
    store.refuseRemove = true;
    final removing = cache.removeWhere(
      (entry) => entry.url == _ofUser || entry.url == _other,
      forSignOut: true,
    );
    await hold.reached.future;
    expect(await statusOf(cache, _ofUser), 504);
    expect(await statusOf(cache, _other), 504);
    hold.gate.complete();
    await removing;
    store.refuseRemove = false;
    expect(await statusOf(cache, _ofUser), 504);
    await cache.flush();
    expect(await storedOf(store, _ofUser), isEmpty);
  });

  test('what the removal is for is not returned while it waits for the '
      'lock either', () async {
    final store = openStore();
    final cache = await storeBoth(store);
    // An earlier removal for a sign-out holds the lock: the store has not
    // written its mark yet.
    store.holdBeforeClear = Completer<void>();
    final first = cache.removeWhere((_) => false, forSignOut: true);
    await pumpEventQueue();
    final removing = cache.removeWhere(
      (entry) => entry.url == _ofUser,
      forSignOut: true,
    );
    await pumpEventQueue();
    expect(await statusOf(cache, _ofUser), 504);
    expect(await statusOf(cache, _other), 200);
    store.holdBeforeClear!.complete();
    await first;
    await removing;
    expect(await storedOf(store, _ofUser), isEmpty);
    expect(incompleteClears(), isEmpty);
  });

  test(
    'when a clear works while the removal runs, the response that the '
    'next user stores after it is returned, also when the removal fails',
    () async {
      final store = openStore();
      final cache = await storeBoth(store);
      final entries = await store.entries();
      final ofUser = entries.firstWhere((entry) => entry.url == _ofUser).id;
      final hold = (
        gate: Completer<void>(),
        reached: Completer<void>(),
        fail: true,
      );
      store.holds[ofUser] = hold;
      final removing = cache.removeWhere(
        (entry) => entry.url == _ofUser,
        forSignOut: true,
      );
      await hold.reached.future;
      await cache.clear();
      // The next user's response, stored after the clear: its commit waits
      // for the removal of that id (see the group of a put of the next
      // user under the id of an entry whose removal the store has begun).
      final putting = cache.put(_ofUser, [
        4,
        5,
        6,
      ], freshFor: const Duration(hours: 1));
      await pumpEventQueue();
      hold.gate.complete();
      await removing;
      await putting;
      store.holds.clear();
      final response = await cache.get(_ofUser, policy: CachePolicy.cacheOnly);
      expect(response.statusCode, 200);
      expect(response.bodyBytes, [4, 5, 6]);
      await cache.flush();
      expect(await storedOf(store, _ofUser), hasLength(1));
    },
  );

  test('a write of the user who signs out that waits for the lock when '
      'the removal starts, and ends during it, is not returned when the '
      'removal cannot remove it, and goes at the next flush', () async {
    final store = openStore();
    final cache = await storeBoth(store);
    // An earlier removal for a sign-out holds the lock.
    store.holdBeforeClear = Completer<void>();
    final first = cache.removeWhere((_) => false, forSignOut: true);
    await pumpEventQueue();
    final putting = cache.put(_ofUser, [
      7,
      8,
      9,
    ], freshFor: const Duration(hours: 1));
    await pumpEventQueue();
    store.refuseRemove = true;
    final removing = cache.removeWhere(
      (entry) => entry.url == _ofUser,
      forSignOut: true,
    );
    await pumpEventQueue();
    store.holdBeforeClear!.complete();
    await first;
    await putting;
    await removing;
    expect(await statusOf(cache, _ofUser), 504);
    store.refuseRemove = false;
    await cache.flush();
    expect(await storedOf(store, _ofUser), isEmpty);
  });

  test('a write of the user who signs out that began before the removal '
      'and ends during it is not returned when the removal cannot remove '
      'it', () async {
    final store = openStore();
    final cache = await storeBoth(store);
    store.refuseRemove = true;
    final putting = cache.put(_ofUser, [
      7,
      8,
      9,
    ], freshFor: const Duration(hours: 1));
    final removing = cache.removeWhere(
      (entry) => entry.url == _ofUser,
      forSignOut: true,
    );
    await putting;
    await removing;
    expect(await statusOf(cache, _ofUser), 504);
    store.refuseRemove = false;
    await cache.flush();
    expect(await storedOf(store, _ofUser), isEmpty);
  });

  test('a response of a request that began before the removal and is '
      'stored after it listed the responses is removed by it, also when '
      'nothing fails', () async {
    final store = openStore();
    final cache = await storeBoth(store);
    final ofUser = (await store.entries())
        .firstWhere((entry) => entry.url == _ofUser)
        .id;
    final hold = (
      gate: Completer<void>(),
      reached: Completer<void>(),
      fail: false,
    );
    store.holds[ofUser] = hold;
    final body = request(cache, _authorized);
    await pumpEventQueue();
    final removing = cache.removeWhere(
      (entry) => entry.url == _ofUser || entry.url == _authorized,
      forSignOut: true,
    );
    await hold.reached.future;
    body.add([7, 8, 9]);
    unawaited(body.close());
    await untilStored(store, _authorized);
    expect(await statusOf(cache, _authorized), 504);
    hold.gate.complete();
    expect(await removing, 2);
    expect(await statusOf(cache, _authorized), 504);
    await cache.flush();
    expect(await storedOf(store, _authorized), isEmpty);
    expect(incompleteClears(), isEmpty);
  });

  test('such a response that a put of the next user replaced before the '
      'removal came to it is kept', () async {
    final store = openStore();
    final cache = await storeBoth(store);
    final ofUser = (await store.entries())
        .firstWhere((entry) => entry.url == _ofUser)
        .id;
    final hold = (
      gate: Completer<void>(),
      reached: Completer<void>(),
      fail: false,
    );
    store.holds[ofUser] = hold;
    final body = request(cache, _authorized);
    await pumpEventQueue();
    final removing = cache.removeWhere(
      (entry) => entry.url == _ofUser || entry.url == _authorized,
      forSignOut: true,
    );
    await hold.reached.future;
    body.add([7, 8, 9]);
    unawaited(body.close());
    await untilStored(store, _authorized);
    // The next user's, after the call.
    await cache.put(_authorized, [4, 5, 6], freshFor: const Duration(hours: 1));
    hold.gate.complete();
    expect(await removing, 1);
    final response = await cache.get(
      _authorized,
      policy: CachePolicy.cacheOnly,
    );
    expect(response.statusCode, 200);
    expect(response.bodyBytes, [4, 5, 6]);
  });

  group('a put of the next user under the id of an entry whose removal '
      'the store has begun, which waits for that removal and is then stored, '
      'neither removed nor counted:', () {
    /// Holds the removal of the entry of [url] in the store until the
    /// next user put [url], then lets it go; returns that put.
    Future<CacheInfo> putWhileRemoved(
      _GateStore store,
      NetCache cache,
      Uri url,
      ({Completer<void> gate, Completer<void> reached, bool fail}) hold,
    ) async {
      await hold.reached.future;
      final putting = cache.put(url, const [
        4,
        5,
        6,
      ], freshFor: const Duration(hours: 1));
      // The put waits for the removal, or (were it not to) is stored
      // before the store removes the entry.
      await Future.any([
        putting,
        Future<void>.delayed(const Duration(milliseconds: 300)),
      ]);
      hold.gate.complete();
      return putting;
    }

    ({Completer<void> gate, Completer<void> reached, bool fail}) newHold() =>
        (gate: Completer<void>(), reached: Completer<void>(), fail: false);

    Future<void> expectNext(NetCache cache, Uri url, CacheInfo info) async {
      expect(info.isStored, isTrue);
      final response = await cache.get(url, policy: CachePolicy.cacheOnly);
      expect(response.statusCode, 200);
      expect(response.bodyBytes, [4, 5, 6]);
    }

    test('in the removal of what the store listed', () async {
      final store = openStore();
      final cache = await storeBoth(store);
      final hold = newHold();
      store.holds[(await storedOf(store, _ofUser)).single] = hold;
      final removing = cache.removeWhere(
        (entry) => entry.url == _ofUser,
        forSignOut: true,
      );
      final info = await putWhileRemoved(store, cache, _ofUser, hold);
      expect(await removing, 1);
      await expectNext(cache, _ofUser, info);
    });

    test('in the removal of what the store listed, for a request of the '
        'next user', () async {
      final store = openStore();
      final cache = await storeBoth(store);
      final hold = newHold();
      store.holds[(await storedOf(store, _ofUser)).single] = hold;
      final removing = cache.removeWhere(
        (entry) => entry.url == _ofUser,
        forSignOut: true,
      );
      await hold.reached.future;
      final body = request(cache, _ofUser);
      body.add([4, 5, 6]);
      unawaited(body.close());
      // The response waits for the removal, or (were it not to) is stored
      // before the store removes the entry.
      await Future<void>.delayed(const Duration(milliseconds: 300));
      hold.gate.complete();
      expect(await removing, 1);
      // The response is stored once the removal let the id go.
      final watch = Stopwatch()..start();
      while ((await storedOf(store, _ofUser)).isEmpty &&
          watch.elapsed < const Duration(seconds: 5)) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      final response = await cache.get(_ofUser, policy: CachePolicy.cacheOnly);
      expect(response.statusCode, 200);
      expect(response.bodyBytes, [4, 5, 6]);
    });

    test('in the removal of what the store listed, when the removal comes '
        'to the id while the commit of that put holds it', () async {
      final store = openStore();
      final cache = await storeBoth(store);
      store.holdListing = Completer<void>();
      final removing = cache.removeWhere(
        (entry) => entry.url == _ofUser,
        forSignOut: true,
      );
      await store.listingReached.future;
      final commit = (gate: Completer<void>(), reached: Completer<void>());
      store.commitHolds[_ofUser.toString()] = commit;
      final putting = cache.put(_ofUser, const [
        4,
        5,
        6,
      ], freshFor: const Duration(hours: 1));
      await commit.reached.future;
      // The removal reads what the store listed, and waits for the id.
      store.holdListing!.complete();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      commit.gate.complete();
      final info = await putting;
      // What it listed was replaced by the next user's.
      expect(await removing, 0);
      await expectNext(cache, _ofUser, info);
    });

    test('in the removal of what a write that began before the call stored '
        'meanwhile', () async {
      final store = openStore();
      final cache = await storeBoth(store);
      store.holdListing = Completer<void>();
      final body = request(cache, _authorized);
      await pumpEventQueue();
      final removing = cache.removeWhere(
        (entry) => entry.url == _ofUser || entry.url == _authorized,
        forSignOut: true,
      );
      await store.listingReached.future;
      body.add([7, 8, 9]);
      unawaited(body.close());
      await untilStored(store, _authorized);
      final hold = newHold();
      store.holds[(await storedOf(store, _authorized)).single] = hold;
      store.holdListing!.complete();
      final info = await putWhileRemoved(store, cache, _authorized, hold);
      expect(await removing, 2);
      await expectNext(cache, _authorized, info);
    });

    test('in the removal of what a write that began before the call stored '
        'meanwhile, when the removal comes to the id while the commit of that '
        'put holds it', () async {
      final store = openStore();
      final cache = await storeBoth(store);
      store.holdListing = Completer<void>();
      final body = request(cache, _authorized);
      await pumpEventQueue();
      final removing = cache.removeWhere(
        (entry) => entry.url == _ofUser || entry.url == _authorized,
        forSignOut: true,
      );
      await store.listingReached.future;
      body.add([7, 8, 9]);
      unawaited(body.close());
      await untilStored(store, _authorized);
      final commit = (gate: Completer<void>(), reached: Completer<void>());
      store.commitHolds[_authorized.toString()] = commit;
      final putting = cache.put(_authorized, const [
        4,
        5,
        6,
      ], freshFor: const Duration(hours: 1));
      await commit.reached.future;
      // The removal reads what the write stored, and waits for the id.
      store.holdListing!.complete();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      commit.gate.complete();
      final info = await putting;
      expect(await removing, 1);
      await expectNext(cache, _authorized, info);
    });

    test('in the removal that a flush tries again, when the removal comes to '
        'the id while the commit of that put holds it', () async {
      final store = openStore();
      final cache = await storeBoth(store);
      store.refuseRemove = true;
      await cache.removeWhere(
        (entry) => entry.url == _ofUser,
        forSignOut: true,
      );
      store
        ..refuseRemove = false
        ..holdListing = Completer<void>();
      final flushing = cache.flush();
      await store.listingReached.future;
      final commit = (gate: Completer<void>(), reached: Completer<void>());
      store.commitHolds[_ofUser.toString()] = commit;
      final putting = cache.put(_ofUser, const [
        4,
        5,
        6,
      ], freshFor: const Duration(hours: 1));
      await commit.reached.future;
      store.holdListing!.complete();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      commit.gate.complete();
      final info = await putting;
      await flushing;
      await expectNext(cache, _ofUser, info);
    });

    test('in the removal that a flush tries again', () async {
      final store = openStore();
      final cache = await storeBoth(store);
      store.refuseRemove = true;
      await cache.removeWhere(
        (entry) => entry.url == _ofUser,
        forSignOut: true,
      );
      store.refuseRemove = false;
      final hold = newHold();
      store.holds[(await storedOf(store, _ofUser)).single] = hold;
      final flushing = cache.flush();
      final info = await putWhileRemoved(store, cache, _ofUser, hold);
      await flushing;
      await expectNext(cache, _ofUser, info);
    });
  });

  test('a request of the user who signs out that began before the call, '
      'whose response comes while the removal of its id runs, is removed '
      'once that response is stored', () async {
    final store = openStore();
    final cache = await storeBoth(store);
    final id = (await storedOf(store, _ofUser)).single;
    final body = bodies[_ofUser] = StreamController<List<int>>();
    final requesting = cache.get(_ofUser, policy: CachePolicy.reload);
    await pumpEventQueue();
    final hold = (
      gate: Completer<void>(),
      reached: Completer<void>(),
      fail: false,
    );
    store.holds[id] = hold;
    final removing = cache.removeWhere(
      (entry) => entry.url == _ofUser,
      forSignOut: true,
    );
    await hold.reached.future;
    final key = (await store.entries())
        .firstWhere((entry) => entry.id == id)
        .key;
    final queued = store.variantsReturned[key] = Completer<void>();
    body.add([9, 9, 9]);
    unawaited(body.close());
    await requesting;
    // Its store waits for the removal of the id.
    await queued.future;
    await pumpEventQueue();
    hold.gate.complete();
    await removing;
    expect(await statusOf(cache, _ofUser), 504);
    await cache.flush();
    expect(await storedOf(store, _ofUser), isEmpty);
  });

  test(
    'such a request whose response comes while a flush removes again '
    'what the call could not remove of its id is removed by that flush',
    () async {
      final store = openStore();
      final cache = await storeBoth(store);
      final id = (await storedOf(store, _ofUser)).single;
      final body = bodies[_ofUser] = StreamController<List<int>>();
      final requesting = cache.get(_ofUser, policy: CachePolicy.reload);
      await pumpEventQueue();
      store.refuseRemove = true;
      await cache.removeWhere(
        (entry) => entry.url == _ofUser,
        forSignOut: true,
      );
      store.refuseRemove = false;
      final hold = (
        gate: Completer<void>(),
        reached: Completer<void>(),
        fail: false,
      );
      store.holds[id] = hold;
      final flushing = cache.flush();
      await hold.reached.future;
      final key = (await store.entries())
          .firstWhere((entry) => entry.id == id)
          .key;
      final queued = store.variantsReturned[key] = Completer<void>();
      body.add([9, 9, 9]);
      unawaited(body.close());
      await requesting;
      // Its store waits for the removal of the id.
      await queued.future;
      await pumpEventQueue();
      hold.gate.complete();
      await flushing;
      expect(await statusOf(cache, _ofUser), 504);
      await cache.flush();
      expect(await storedOf(store, _ofUser), isEmpty);
    },
  );

  test('such a response that is stored after the flush that tries the '
      'removal again listed the responses is removed by that flush', () async {
    final store = openStore();
    final cache = await storeBoth(store);
    final body = request(cache, _authorized);
    await pumpEventQueue();
    store.refuseRemove = true;
    await cache.removeWhere(
      (entry) => entry.url == _ofUser || entry.url == _authorized,
      forSignOut: true,
    );
    store
      ..refuseRemove = false
      ..holdListing = Completer<void>();
    final flushing = cache.flush();
    await store.listingReached.future;
    body.add([7, 8, 9]);
    unawaited(body.close());
    await untilStored(store, _authorized);
    store.holdListing!.complete();
    await flushing;
    expect(await statusOf(cache, _authorized), 504);
    expect(await statusOf(cache, _ofUser), 504);
    await cache.flush();
    expect(await storedOf(store, _authorized), isEmpty);
  });

  for (final how in ['read', 'remove']) {
    test('when that flush cannot $how such a response, it keeps the test: '
        'that response is not returned, and goes at the next flush', () async {
      final store = openStore();
      final cache = await storeBoth(store);
      final body = request(cache, _authorized);
      await pumpEventQueue();
      store.refuseRemove = true;
      await cache.removeWhere(
        (entry) => entry.url == _ofUser || entry.url == _authorized,
        forSignOut: true,
      );
      store
        ..refuseRemove = false
        ..holdListing = Completer<void>();
      final flushing = cache.flush();
      await store.listingReached.future;
      body.add([7, 8, 9]);
      unawaited(body.close());
      await untilStored(store, _authorized);
      final id = (await storedOf(store, _authorized)).single;
      if (how == 'read') {
        store.refuseGetOf.add(id);
      } else {
        store.holds[id] = (
          gate: Completer<void>()..complete(),
          reached: Completer<void>(),
          fail: true,
        );
      }
      store.holdListing!.complete();
      await flushing;
      store
        ..refuseGetOf.clear()
        ..holds.clear();
      expect(await statusOf(cache, _authorized), 504);
      await cache.flush();
      expect(await storedOf(store, _authorized), isEmpty);
    });
  }

  test('a put of the user who signs out that began before the removal and '
      'ends while it runs stores nothing that it is for', () async {
    final store = openStore();
    final cache = await storeBoth(store);
    final ofUser = (await store.entries())
        .firstWhere((entry) => entry.url == _ofUser)
        .id;
    final hold = (
      gate: Completer<void>(),
      reached: Completer<void>(),
      fail: false,
    );
    store.holds[ofUser] = hold;
    final body = StreamController<List<int>>();
    final putting = cache.putStream(
      _authorized,
      body.stream,
      freshFor: const Duration(hours: 1),
    );
    await pumpEventQueue();
    final removing = cache.removeWhere(
      (entry) => entry.url == _ofUser || entry.url == _authorized,
      forSignOut: true,
    );
    await hold.reached.future;
    body.add([7, 8, 9]);
    unawaited(body.close());
    final info = await putting;
    expect(info.isStored, isFalse);
    expect(info.notStoredReason, NotStoredReason.authorized);
    hold.gate.complete();
    expect(await removing, 1);
    expect(await storedOf(store, _authorized), isEmpty);
  });

  test('a put of the user who signs out that began before the removal and '
      'ends after it returned stores nothing that it was for; a put of the '
      'next user meanwhile is stored', () async {
    final store = openStore();
    final cache = await storeBoth(store);
    final body = StreamController<List<int>>();
    final putting = cache.putStream(
      _authorized,
      body.stream,
      freshFor: const Duration(hours: 1),
    );
    await pumpEventQueue();
    expect(
      await cache.removeWhere(
        (entry) => entry.url == _ofUser || entry.url == _authorized,
        forSignOut: true,
      ),
      1,
    );
    // Kept for that put alone.
    expect(cache.debugTestsForPuts, 1);
    // The next user's, after the call, under another key (under the
    // same key: below, once that put ended).
    await cache.put(_other, [4, 5, 6], freshFor: const Duration(hours: 1));
    body.add([7, 8, 9]);
    unawaited(body.close());
    final info = await putting;
    expect(info.isStored, isFalse);
    expect(info.notStoredReason, NotStoredReason.authorized);
    expect(cache.debugTestsForPuts, 0);
    expect(await statusOf(cache, _authorized), 504);
    expect(await storedOf(store, _authorized), isEmpty);
    expect(await statusOf(cache, _other), 200);
    // Once that put ended, a put of the next user under that key is stored.
    await cache.put(_authorized, [4, 5, 6], freshFor: const Duration(hours: 1));
    expect(await statusOf(cache, _authorized), 200);
    expect(incompleteClears(), isEmpty);
  });

  for (final during in [true, false]) {
    test('a put of the user who signs out that began before the removal '
        'stores nothing that it was for when it ends after a clear that '
        'worked ${during ? 'while the removal ran' : 'after it returned'}, '
        'also after the app started again', () async {
      final store = openStore();
      final cache = await storeBoth(store);
      // The removal waits once the store listed the entries.
      if (during) store.holdListing = Completer<void>();
      final body = StreamController<List<int>>();
      final putting = cache.putStream(
        _authorized,
        body.stream,
        freshFor: const Duration(hours: 1),
      );
      await pumpEventQueue();
      final removing = cache.removeWhere(
        (entry) => entry.url == _ofUser || entry.url == _authorized,
        forSignOut: true,
      );
      if (during) {
        await store.listingReached.future;
        await cache.clear();
        store.holdListing!.complete();
        await removing;
      } else {
        expect(await removing, 1);
        await cache.clear();
      }
      expect(cache.debugTestsForPuts, 1);
      body.add([7, 8, 9]);
      unawaited(body.close());
      final info = await putting;
      expect(info.isStored, isFalse);
      expect(info.notStoredReason, NotStoredReason.authorized);
      expect(cache.debugTestsForPuts, 0);
      expect(await statusOf(cache, _authorized), 504);
      // A put of the next user, after the clear, is stored.
      await cache.put(_other, [4, 5, 6], freshFor: const Duration(hours: 1));
      expect(await statusOf(cache, _other), 200);
      await cache.close();
      expect(await foundAfterStart(_authorized), isFalse);
      expect(await foundAfterStart(_other), isTrue);
    });
  }

  test('a put of the user who signs out that began before a removal that '
      'left something stores nothing that it was for when it ends after a '
      'flush removed the rest', () async {
    final store = openStore();
    final cache = await storeBoth(store);
    final body = StreamController<List<int>>();
    final putting = cache.putStream(
      _authorized,
      body.stream,
      freshFor: const Duration(hours: 1),
    );
    await pumpEventQueue();
    store.refuseRemove = true;
    await cache.removeWhere(
      (entry) => entry.url == _ofUser || entry.url == _authorized,
      forSignOut: true,
    );
    expect(cache.debugTestsForPuts, 0);
    store.refuseRemove = false;
    // The flush removes what was left, and lets the test go: kept for
    // that put.
    await cache.flush();
    expect(cache.debugTestsForPuts, 1);
    expect(await storedOf(store, _ofUser), isEmpty);
    body.add([7, 8, 9]);
    unawaited(body.close());
    final info = await putting;
    expect(info.isStored, isFalse);
    expect(info.notStoredReason, NotStoredReason.authorized);
    expect(cache.debugTestsForPuts, 0);
    expect(await statusOf(cache, _authorized), 504);
  });

  test('the response that the next user stores after another flush let '
      'the test go is not removed by a flush that still runs', () async {
    final store = openStore();
    final cache = await storeBoth(store);
    store.refuseRemove = true;
    await cache.removeWhere((entry) => entry.url == _ofUser, forSignOut: true);
    store
      ..refuseRemove = false
      ..holdListing = Completer<void>();
    final hold = store.holdListing!;
    // This flush waits once it listed; the next one does not.
    final flushing = cache.flush();
    await store.listingReached.future;
    store.holdListing = null;
    await cache.flush();
    expect(await statusOf(cache, _ofUser), 504);
    await cache.put(_ofUser, [4, 5, 6], freshFor: const Duration(hours: 1));
    hold.complete();
    await flushing;
    final response = await cache.get(_ofUser, policy: CachePolicy.cacheOnly);
    expect(response.statusCode, 200);
    expect(response.bodyBytes, [4, 5, 6]);
  });

  group('a clear that works while the removal runs', () {
    test('the response that the next user stores after it under an id '
        'that the removal listed is neither removed nor counted', () async {
      final store = openStore();
      final cache = await storeBoth(store);
      store.holdListing = Completer<void>();
      final removing = cache.removeWhere(
        (entry) => entry.url == _ofUser,
        forSignOut: true,
      );
      await store.listingReached.future;
      await cache.clear();
      await cache.put(_ofUser, [4, 5, 6], freshFor: const Duration(hours: 1));
      store.holdListing!.complete();
      expect(await removing, 0);
      final response = await cache.get(_ofUser, policy: CachePolicy.cacheOnly);
      expect(response.statusCode, 200);
      expect(response.bodyBytes, [4, 5, 6]);
    });

    test('the response that the next user stores after it under the id of '
        'a request that began before the removal is neither removed nor '
        'counted', () async {
      final store = openStore();
      final cache = await storeBoth(store);
      final body = request(cache, _authorized);
      await pumpEventQueue();
      store.holdListing = Completer<void>();
      final removing = cache.removeWhere(
        (entry) => entry.url == _ofUser || entry.url == _authorized,
        forSignOut: true,
      );
      await store.listingReached.future;
      body.add([7, 8, 9]);
      unawaited(body.close());
      await untilStored(store, _authorized);
      await cache.clear();
      await cache.put(_authorized, [
        4,
        5,
        6,
      ], freshFor: const Duration(hours: 1));
      store.holdListing!.complete();
      expect(await removing, 0);
      final response = await cache.get(
        _authorized,
        policy: CachePolicy.cacheOnly,
      );
      expect(response.statusCode, 200);
      expect(response.bodyBytes, [4, 5, 6]);
    });

    test('the response that the next user stores after it is not removed '
        'by a flush that tries again what an earlier removal left', () async {
      final store = openStore();
      final cache = await storeBoth(store);
      store.refuseRemove = true;
      await cache.removeWhere(
        (entry) => entry.url == _ofUser,
        forSignOut: true,
      );
      store
        ..refuseRemove = false
        ..holdListing = Completer<void>();
      final flushing = cache.flush();
      await store.listingReached.future;
      await cache.clear();
      await cache.put(_ofUser, [4, 5, 6], freshFor: const Duration(hours: 1));
      store.holdListing!.complete();
      await flushing;
      final response = await cache.get(_ofUser, policy: CachePolicy.cacheOnly);
      expect(response.statusCode, 200);
      expect(response.bodyBytes, [4, 5, 6]);
    });

    test('a response of the next user that the store drops after it (as a '
        'trim does), whose body file cannot be deleted, is not told as left '
        'by the removal', () async {
      final store = openStore();
      final cache = await storeBoth(store);
      store.holdListing = Completer<void>();
      final removing = cache.removeWhere(
        (entry) => entry.url == _ofUser,
        forSignOut: true,
      );
      await store.listingReached.future;
      await cache.clear();
      await cache.put(_other2, [4, 5, 6], freshFor: const Duration(hours: 1));
      // Removed in the store, as a trim would: a remove of the cache
      // waits for the removal for the sign-out.
      final id = (await store.variants(NetCache.keyOf(_other2))).single.id;
      failing = {(operation: 'delete', where: 'data')};
      await store.inner.remove(id);
      store.holdListing!.complete();
      expect(await removing, 0);
      failing = {};
      expect(incompleteClears(), isEmpty);
    });

    test('a close that does not wait longer for the removal says that the '
        'store empties itself when it is opened next, and it does', () async {
      final store = openStore();
      final cache = await storeBoth(store);
      store.holdRemove = Completer<void>();
      final removing = cache.removeWhere(
        (entry) => entry.url == _ofUser,
        forSignOut: true,
      );
      await store.removeReached.future;
      await cache.clear();
      errors.clear();
      await cache.close();
      expect(incompleteClears(), hasLength(1));
      expect(
        incompleteClears().single.message,
        contains(
          'a store that marks removals empties itself when it is '
          'opened next',
        ),
      );
      store.holdRemove!.complete();
      await removing;
      expect(markFile().existsSync(), isTrue);
      expect(await foundAfterStart(_other), isFalse);
    });
  });

  test('a write of the next user that begins after the removal started '
      'is neither removed nor counted by it, also under the key of the user '
      'who signs out', () async {
    final store = openStore();
    final cache = await storeBoth(store);
    store.holdListing = Completer<void>();
    final removing = cache.removeWhere(
      (entry) => entry.url == _ofUser,
      forSignOut: true,
    );
    await store.listingReached.future;
    await cache.put(_ofUser, [4, 5, 6], freshFor: const Duration(hours: 1));
    store.holdListing!.complete();
    expect(await removing, 0);
    final response = await cache.get(_ofUser, policy: CachePolicy.cacheOnly);
    expect(response.statusCode, 200);
    expect(response.bodyBytes, [4, 5, 6]);
    await cache.flush();
    expect(await storedOf(store, _ofUser), hasLength(1));
  });

  test('a removal that ends without a failure leaves nothing kept: the '
      'next flush lists nothing', () async {
    final store = openStore();
    final cache = await storeBoth(store);
    await cache.removeWhere((entry) => entry.url == _ofUser, forSignOut: true);
    store.listings = 0;
    await cache.flush();
    expect(store.listings, 0);
    expect(await statusOf(cache, _other), 200);
  });

  test('a clear that works forgets what was kept: the next flush lists '
      'nothing', () async {
    final store = openStore();
    final cache = await storeBoth(store);
    store.refuseRemove = true;
    await cache.removeWhere((entry) => entry.url == _ofUser, forSignOut: true);
    store.refuseRemove = false;
    await cache.clear();
    store.listings = 0;
    await cache.flush();
    expect(store.listings, 0);
  });

  test('when a later removal for a sign-out cannot list what an earlier one '
      'left, its own test still removes it', () async {
    final store = openStore();
    final cache = await storeBoth(store);
    store.refuseRemove = true;
    bool ofUser(CacheEntry entry) => entry.url == _ofUser;
    await cache.removeWhere(ofUser, forSignOut: true);
    store.refuseRemove = false;
    // The first listing (of what the earlier one left) fails.
    store.refuseFindIdsTimes = 1;
    await cache.removeWhere(ofUser, forSignOut: true);
    expect(await storedOf(store, _ofUser), isEmpty);
  });

  test('a test that throws after a failure: the caller gets it, and what '
      'it matched, or throws for, is not returned and goes at the next '
      'flush', () async {
    final store = openStore();
    final cache = await storeBoth(store);
    store.refuseRemove = true;
    // It matches the first entry, whose removal fails, and throws for
    // every one after.
    var calls = 0;
    bool test(CacheEntry entry) {
      if (++calls == 1) return true;
      throw StateError('The test throws');
    }

    await expectLater(
      cache.removeWhere(test, forSignOut: true),
      throwsStateError,
    );
    store.refuseRemove = false;
    expect(await statusOf(cache, _ofUser), 504);
    expect(await statusOf(cache, _other), 504);
    await cache.flush();
    expect(await storedOf(store, _ofUser), isEmpty);
    expect(await storedOf(store, _other), isEmpty);
  });

  test('a test that throws, with no failure of the store: the caller gets '
      'it, and what it matched, or throws for, is not returned and goes at '
      'the next flush', () async {
    final store = openStore();
    final cache = await storeBoth(store);
    bool test(CacheEntry entry) {
      if (entry.url == _other) throw StateError('The test throws');
      return entry.url == _ofUser;
    }

    await expectLater(
      cache.removeWhere(test, forSignOut: true),
      throwsStateError,
    );
    expect(await statusOf(cache, _ofUser), 504);
    expect(await statusOf(cache, _other), 504);
    await cache.flush();
    expect(await storedOf(store, _ofUser), isEmpty);
    expect(await storedOf(store, _other), isEmpty);
    expect(errors, isEmpty);
  });

  test('a clear that works while the removal removes what writes that began '
      'before it stored meanwhile: the response that the next user stores '
      'then is neither removed nor counted', () async {
    final store = openStore();
    final cache = await storeBoth(store);
    final ofUser = (await store.entries())
        .firstWhere((entry) => entry.url == _ofUser)
        .id;
    final listed = (
      gate: Completer<void>(),
      reached: Completer<void>(),
      fail: false,
    );
    store.holds[ofUser] = listed;
    final first = request(cache, _authorized);
    final second = request(cache, _other2);
    await pumpEventQueue();
    final removing = cache.removeWhere(
      (entry) => const {
        'https://example.com/of-user',
        'https://example.com/authorized',
        'https://example.com/other-2',
      }.contains('${entry.url}'),
      forSignOut: true,
    );
    await listed.reached.future;
    first.add([7, 8, 9]);
    second.add([7, 8, 9]);
    unawaited(first.close());
    unawaited(second.close());
    await untilStored(store, _authorized);
    await untilStored(store, _other2);
    // The removal reads the first of the two again and waits; a clear
    // works meanwhile, and the next user stores under both ids.
    final ids = [
      (await storedOf(store, _authorized)).single,
      (await storedOf(store, _other2)).single,
    ];
    final meanwhile = (gate: Completer<void>(), reached: Completer<void>());
    store
      ..getHolds[ids[0]] = meanwhile
      ..getHolds[ids[1]] = meanwhile;
    listed.gate.complete();
    await meanwhile.reached.future;
    // (The other reads, the puts' too, do not wait.)
    store.getHolds.clear();
    await cache.clear();
    await cache.put(_other2, [4, 5, 6], freshFor: const Duration(hours: 1));
    await cache.put(_authorized, [4, 5, 6], freshFor: const Duration(hours: 1));
    meanwhile.gate.complete();
    // The user's entry only.
    expect(await removing, 1);
    for (final url in [_authorized, _other2]) {
      final response = await cache.get(url, policy: CachePolicy.cacheOnly);
      expect(response.statusCode, 200, reason: '$url');
      expect(response.bodyBytes, [4, 5, 6]);
    }
  });

  test('a response from the network in place of one that the removal could '
      'not remove is returned, and is not removed again', () async {
    final store = openStore();
    final network = FakeNetwork(
      fallback: (_) => FakeResponse(
        200,
        body: [7, 8, 9],
        headers: {'cache-control': 'max-age=3600'},
      ),
    );
    final cache = NetCache(
      store: store,
      client: network,
      memoryMaxBytes: 0,
      retry: RetryOptions.none,
      logLevel: LogLevel.none,
      onError: (error, _) => errors.add(error),
    );
    addTearDown(cache.close);
    await cache.put(_ofUser, [1, 2, 3], freshFor: const Duration(hours: 1));
    await cache.flush();
    store.refuseRemove = true;
    await cache.removeWhere((entry) => entry.url == _ofUser, forSignOut: true);
    expect(await statusOf(cache, _ofUser), 504);
    expect((await cache.get(_ofUser)).bodyBytes, [7, 8, 9]);
    store.refuseRemove = false;
    await cache.flush();
    final response = await cache.get(_ofUser, policy: CachePolicy.cacheOnly);
    expect(response.statusCode, 200);
    expect(response.bodyBytes, [7, 8, 9]);
  });

  test('a flush whose removal of what was left ends once close began tells '
      'nothing: close tries once more, and tells', () async {
    final store = openStore();
    final cache = await storeBoth(store);
    final entries = await store.entries();
    final ofUser = entries.firstWhere((entry) => entry.url == _ofUser).id;
    store.refuseRemove = true;
    await cache.removeWhere((entry) => entry.url == _ofUser, forSignOut: true);
    store.refuseRemove = false;
    final hold = (
      gate: Completer<void>(),
      reached: Completer<void>(),
      fail: true,
    );
    store.holds[ofUser] = hold;
    final flushing = cache.flush();
    await hold.reached.future;
    final closing = cache.close();
    hold.gate.complete();
    await flushing;
    await closing;
    expect(incompleteClears(), hasLength(2));
    expect(
      incompleteClears().last.message,
      contains('before the cache closed'),
    );
  });

  test('when close did not wait longer for the removal of what was left, '
      'that removal tells nothing more', () async {
    final store = openStore();
    final cache = await storeBoth(store);
    final entries = await store.entries();
    final ofUser = entries.firstWhere((entry) => entry.url == _ofUser).id;
    store.refuseRemove = true;
    await cache.removeWhere((entry) => entry.url == _ofUser, forSignOut: true);
    store.refuseRemove = false;
    expect(incompleteClears(), hasLength(1));
    // A sign-out holds the lock past the 5 seconds of close, and the
    // removal at close fails once let go.
    store.holdBeforeClear = Completer<void>();
    final signingOut = cache.clearAuthorized();
    final atClose = (
      gate: Completer<void>(),
      reached: Completer<void>(),
      fail: true,
    );
    store.holds[ofUser] = atClose;
    final closing = cache.close();
    await atClose.reached.future;
    await Future<void>.delayed(const Duration(milliseconds: 5300));
    expect(incompleteClears(), hasLength(2));
    expect(incompleteClears().last.message, contains('did not wait longer'));
    atClose.gate.complete();
    await Future<void>.delayed(const Duration(milliseconds: 100));
    store.holdBeforeClear!.complete();
    await signingOut;
    await closing;
    expect(incompleteClears(), hasLength(2));
  });

  test('when close does not come to the removal of what was left within '
      'its limit, it tells so', () async {
    final store = openStore();
    final cache = await storeBoth(store);
    final entries = await store.entries();
    final other = entries.firstWhere((entry) => entry.url == _other).id;
    store.refuseRemove = true;
    await cache.removeWhere((entry) => entry.url == _ofUser, forSignOut: true);
    store.refuseRemove = false;
    // A removal that does not end within the 5 seconds of close.
    final hold = (
      gate: Completer<void>(),
      reached: Completer<void>(),
      fail: false,
    );
    store.holds[other] = hold;
    final removing = cache.remove(_other);
    await hold.reached.future;
    final closing = cache.close();
    await Future<void>.delayed(const Duration(milliseconds: 5300));
    expect(incompleteClears(), hasLength(2));
    final told = incompleteClears().last;
    expect(told.incompleteClear, CacheClearScope.all);
    expect(told.message, contains('did not wait longer'));
    hold.gate.complete();
    await removing;
    await closing;
    expect(incompleteClears(), hasLength(2));
    expect(markFile().existsSync(), isTrue);
  });

  test('a close tries it again, and tells when it is still there; the next '
      'start empties the store', () async {
    final store = openStore();
    final cache = await storeBoth(store);
    store.refuseRemove = true;
    await cache.removeWhere((entry) => entry.url == _ofUser, forSignOut: true);
    await cache.close();
    expect(incompleteClears(), hasLength(2));
    final atClose = incompleteClears().last;
    expect(atClose.incompleteClear, CacheClearScope.all);
    expect(
      atClose.message,
      allOf(
        contains(
          'Removing again what a removal for a sign-out (removeWhere with '
          'forSignOut) could not remove',
        ),
        contains(
          'before the cache closed: a store that marks removals empties '
          'itself when it is opened next',
        ),
      ),
    );
    expect(markFile().existsSync(), isTrue);
    expect(await foundAfterStart(_ofUser), isFalse);
    expect(await foundAfterStart(_other), isFalse);
  });

  test('when the mark could not be written, the close says so', () async {
    final store = openStore();
    final cache = await storeBoth(store);
    store
      ..refuseBeforeClear = true
      ..refuseRemove = true;
    await cache.removeWhere((entry) => entry.url == _ofUser, forSignOut: true);
    store.refuseBeforeClear = false;
    await cache.close();
    expect(
      incompleteClears().last.message,
      contains(
        'before the cache closed, and the mark of the removal may not be '
        'written (the store failed before the removal): the store may '
        'return them when it is opened next',
      ),
    );
  });

  test('a close removes it when the store removes it then', () async {
    final store = openStore();
    final cache = await storeBoth(store);
    store.refuseRemove = true;
    await cache.removeWhere((entry) => entry.url == _ofUser, forSignOut: true);
    store.refuseRemove = false;
    events.clear();
    await cache.close();
    expect(events, ['remove']);
    expect(incompleteClears(), hasLength(1));
  });

  test('a removal that another sign-out runs at the same time does not let '
      'the mark of a forSignOut removal go before it is written', () async {
    final store = openStore();
    final cache = await storeBoth(store);
    store.holdRemove = Completer<void>();
    final removing = cache.removeWhere(
      (entry) => entry.url == _ofUser,
      forSignOut: true,
    );
    await store.removeReached.future;
    await cache.clearAuthorized();
    expect(markFile().existsSync(), isTrue);
    store.holdRemove!.complete();
    expect(await removing, 1);
    expect(markFile().existsSync(), isFalse);
    expect(errors, isEmpty);
  });

  // The mark could not be written (alone, or with each write of the index
  // after it), as in the table of sign_out_file_failures_test.dart: onError
  // is told once that the removal is not complete, and a start after the
  // call either does not find the response or the app was told.
  final rows = <(String, Set<_Kind>)>[
    (_nameOf(_writeMark), {_writeMark}),
    for (final kind in [_appendIndex, _syncIndex])
      ('${_nameOf(_writeMark)} and ${_nameOf(kind)}', {_writeMark, kind}),
  ];
  for (final (name, kinds) in rows) {
    for (final first in [true, false]) {
      final how = first ? 'fails once' : 'fails each time';
      test('when $name $how: onError is told once that the removal is not '
          'complete, with a scope of all', () async {
        final cache = await storeBoth(openStore());
        failing = kinds;
        once = first;
        await cache.removeWhere(
          (entry) => entry.url == _ofUser,
          forSignOut: true,
        );
        failing = {};
        expect(incompleteClears(), hasLength(1));
        expect(incompleteClears().single.incompleteClear, CacheClearScope.all);
        // Killed right after the call: what the next start finds.
        final told = incompleteClears().isNotEmpty;
        directory = _killedNow(directory, root);
        final found = await foundAfterStart(_ofUser);
        expect(!found || told, isTrue);
        if (kinds.length == 1) expect(found, isFalse);
      });
    }
  }
}

/// A copy of the files of [directory] as they are now, taken at once,
/// without its lock file, in [root]: what an app that is killed now
/// leaves.
Directory _killedNow(Directory directory, Directory root) {
  final copy = Directory('${root.path}${Platform.pathSeparator}killed');
  for (final file in directory.listSync(recursive: true).whereType<File>()) {
    if (file.uri.pathSegments.last == 'lock') continue;
    final target = File(
      '${copy.path}${file.path.substring(directory.path.length)}',
    );
    target.parent.createSync(recursive: true);
    try {
      file.copySync(target.path);
    } on PathNotFoundException {
      // Deleted meanwhile.
    }
  }
  return copy;
}

/// Passes everything on to a [DiskStore]; its removals and listings can
/// wait or fail.
final class _GateStore extends CacheStore {
  _GateStore(this.inner, this.events);

  final DiskStore inner;

  /// `remove` for each removal (also those that wait), with the mark's
  /// write noted by the test.
  final List<String> events;

  /// When set, [remove] waits for it; [removeReached] completes at the
  /// first such removal.
  Completer<void>? holdRemove;
  final removeReached = Completer<void>();

  /// What [remove] of an id waits for, completed when that removal comes
  /// ([reached]), and whether it fails once [gate] completes.
  final holds =
      <String, ({Completer<void> gate, Completer<void> reached, bool fail})>{};

  /// Whether [remove] fails.
  var refuseRemove = false;

  /// Whether [findIds] fails.
  var refuseFindIds = false;

  /// How many of the next [findIds] calls fail.
  var refuseFindIdsTimes = 0;

  /// How many times [findIds] was called.
  var listings = 0;

  /// When set, [findIds] waits for it once it listed; [listingReached]
  /// completes at the first such listing.
  Completer<void>? holdListing;
  final listingReached = Completer<void>();

  /// When set, [beforeClear] waits for it.
  Completer<void>? holdBeforeClear;

  /// Whether [beforeClear] fails (the mark is not written).
  var refuseBeforeClear = false;

  /// Whether [get] fails.
  var refuseGet = false;

  @override
  int get maxBytes => inner.maxBytes;

  @override
  int? get maxEntries => inner.maxEntries;

  @override
  Duration? get maxUnusedAge => inner.maxUnusedAge;

  /// Completed once a [variants] of a key here has returned. The commit of
  /// a response reads the variants of its key right before it waits for
  /// the lock of its id (behind a removal of that id that holds it): it
  /// waits there once the events that follow have run.
  final variantsReturned = <String, Completer<void>>{};

  @override
  Future<List<CacheEntry>> variants(String key) async {
    final variants = await inner.variants(key);
    variantsReturned.remove(key)?.complete();
    return variants;
  }

  /// The ids whose [get] fails.
  final refuseGetOf = <String>{};

  /// What [get] of an id waits for, completed when that read comes
  /// ([reached]).
  final getHolds =
      <String, ({Completer<void> gate, Completer<void> reached})>{};

  /// How many times [get] read each id.
  final getCounts = <String, int>{};

  /// For an id, the read ([getCounts]) from which [get] of it fails.
  final refuseGetFrom = <String, int>{};

  @override
  Future<CacheEntry?> get(String id) async {
    final count = getCounts[id] = (getCounts[id] ?? 0) + 1;
    if (refuseGetFrom[id] case final from? when count >= from) {
      throw const FileSystemException('Refused by the test');
    }
    if (getHolds[id] case final hold?) {
      if (!hold.reached.isCompleted) hold.reached.complete();
      await hold.gate.future;
    }
    if (refuseGet || refuseGetOf.contains(id)) {
      throw const FileSystemException('Refused by the test');
    }
    return inner.get(id);
  }

  @override
  Future<List<CacheEntry>> entries() => inner.entries();

  @override
  Future<List<String>> findIds(bool Function(EntrySummary entry) test) async {
    listings++;
    if (refuseFindIds) throw const FileSystemException('Refused by the test');
    if (refuseFindIdsTimes > 0) {
      refuseFindIdsTimes--;
      throw const FileSystemException('Refused by the test');
    }
    final ids = await inner.findIds(test);
    if (holdListing case final hold?) {
      if (!listingReached.isCompleted) listingReached.complete();
      await hold.future;
    }
    return ids;
  }

  @override
  Future<StoredResponse?> openRead(CacheEntry entry) => inner.openRead(entry);

  /// What the commit of a writer for a URL waits for, completed when that
  /// commit comes ([reached]): taken at the [openWrite] of that URL.
  final commitHolds =
      <String, ({Completer<void> gate, Completer<void> reached})>{};

  @override
  Future<CacheWriter> openWrite(CacheEntry entry) async {
    final writer = await inner.openWrite(entry);
    final hold = commitHolds.remove(entry.url.toString());
    return hold == null ? writer : _HeldCommit(writer, hold);
  }

  @override
  Future<void> update(CacheEntry entry) => inner.update(entry);

  @override
  Future<void> touch(String id, DateTime time) => inner.touch(id, time);

  @override
  Future<void> remove(String id) async {
    events.add('remove');
    if (holdRemove case final hold?) {
      if (!removeReached.isCompleted) removeReached.complete();
      await hold.future;
    }
    if (holds[id] case final hold?) {
      if (!hold.reached.isCompleted) hold.reached.complete();
      await hold.gate.future;
      if (hold.fail) throw const FileSystemException('Refused by the test');
    }
    if (refuseRemove) throw const FileSystemException('Refused by the test');
    await inner.remove(id);
  }

  @override
  Future<void> clear() => inner.clear();

  @override
  Future<void> beforeClear(CacheClearScope scope) async {
    await holdBeforeClear?.future;
    if (refuseBeforeClear) {
      throw const FileSystemException('Refused by the test');
    }
    await inner.beforeClear(scope);
  }

  @override
  Future<void> clearsDone() => inner.clearsDone();

  @override
  Future<int> totalBytes() => inner.totalBytes();

  @override
  Future<void> flush() => inner.flush();

  @override
  Future<void> close() => inner.close();
}

/// A writer whose commit waits for a gate (see `_GateStore.commitHolds`).
final class _HeldCommit implements CacheWriter {
  _HeldCommit(this._inner, this._hold);

  final CacheWriter _inner;
  final ({Completer<void> gate, Completer<void> reached}) _hold;

  @override
  void add(List<int> chunk) => _inner.add(chunk);

  @override
  Future<CacheEntry> commit(CacheEntry entry) async {
    if (!_hold.reached.isCompleted) _hold.reached.complete();
    await _hold.gate.future;
    return _inner.commit(entry);
  }

  @override
  Future<void> abort() => _inner.abort();
}
