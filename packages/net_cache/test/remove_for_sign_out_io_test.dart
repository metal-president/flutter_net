// A removeWhere that is part of a sign-out (forSignOut): with a DiskStore,
// it marks a removal of all before it removes, and the mark goes once the
// removal is written. When it cannot end (a close that does not wait
// longer, a store that fails), or the mark cannot be written, onError is
// told once, and the mark stays: the next start empties the store.
@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';

import 'package:net_cache/io.dart';
import 'package:net_cache/net_cache.dart';
import 'package:test/test.dart';

final _ofUser = Uri.parse('https://example.com/of-user');
final _other = Uri.parse('https://example.com/other');
final _authorized = Uri.parse('https://example.com/authorized');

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

  setUp(() {
    root = Directory.systemTemp.createTempSync('net_cache_sign_out_removal');
    directory = Directory('${root.path}${Platform.pathSeparator}cache');
    errors = [];
    events = [];
    failing = {};
    once = false;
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

  @override
  int get maxBytes => inner.maxBytes;

  @override
  int? get maxEntries => inner.maxEntries;

  @override
  Duration? get maxUnusedAge => inner.maxUnusedAge;

  @override
  Future<List<CacheEntry>> variants(String key) => inner.variants(key);

  @override
  Future<CacheEntry?> get(String id) => inner.get(id);

  @override
  Future<List<CacheEntry>> entries() => inner.entries();

  @override
  Future<List<String>> findIds(bool Function(EntrySummary entry) test) {
    if (refuseFindIds) throw const FileSystemException('Refused by the test');
    return inner.findIds(test);
  }

  @override
  Future<StoredResponse?> openRead(CacheEntry entry) => inner.openRead(entry);

  @override
  Future<CacheWriter> openWrite(CacheEntry entry) => inner.openWrite(entry);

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
  Future<void> beforeClear(CacheClearScope scope) => inner.beforeClear(scope);

  @override
  Future<void> clearsDone() => inner.clearsDone();

  @override
  Future<int> totalBytes() => inner.totalBytes();

  @override
  Future<void> flush() => inner.flush();

  @override
  Future<void> close() => inner.close();
}
