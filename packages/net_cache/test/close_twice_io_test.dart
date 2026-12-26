// A later `close` returns once the first one ended: an app that awaits it,
// and then opens the same directory, finds the directory free. A close
// whose store fails when it is told of the close closes it all the same.
@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';

import 'package:fake_async/fake_async.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:net_cache/io.dart';
import 'package:net_cache/net_cache.dart';
import 'package:test/test.dart';

final _url = Uri.parse('https://example.com/a');

void main() {
  late Directory root;
  // The warnings of the caches and stores of a test.
  final logs = <NetLogRecord>[];

  setUp(() async {
    logs.clear();
    root = await Directory.systemTemp.createTemp('net_cache_close_twice');
  });

  tearDown(() async {
    DiskStore.debugBeforeLockRelease = null;
    try {
      await root.delete(recursive: true);
    } on FileSystemException {
      // Already gone.
    }
  });

  Directory dir() => Directory('${root.path}${Platform.pathSeparator}cache');

  DiskStore store({bool fallbackToMemory = true}) => DiskStore(
    dir(),
    maxBytes: 1 << 20,
    fallbackToMemory: fallbackToMemory,
    logLevel: LogLevel.warning,
    onLog: logs.add,
  );

  NetCache cacheOf(CacheStore store) => NetCache(
    store: store,
    logLevel: LogLevel.warning,
    onLog: logs.add,
    client: MockClient(
      (request) async =>
          http.Response('body', 200, headers: {'cache-control': 'max-age=600'}),
    ),
  );

  /// Whether a store of this isolate can open the directory now: not while
  /// another one holds it.
  Future<bool> directoryFree() async {
    final other = store(fallbackToMemory: false);
    try {
      await other.entries();
      return true;
    } on NetCacheStoreLockedException {
      return false;
    } finally {
      await other.close();
    }
  }

  /// Holds the release of the lock of the next store that closes, until
  /// the returned function is called. [reached] completes when the close
  /// reaches the release.
  ({Future<void> reached, void Function() release}) holdLockRelease() {
    final reached = Completer<void>();
    final gate = Completer<void>();
    DiskStore.debugBeforeLockRelease = () {
      DiskStore.debugBeforeLockRelease = null;
      reached.complete();
      return gate.future;
    };
    return (reached: reached.future, release: gate.complete);
  }

  group('a second close of a NetCache', () {
    test('returns once the first one ended', () async {
      final cache = cacheOf(store());
      expect((await cache.get(_url)).body, 'body');
      final hold = holdLockRelease();
      var firstDone = false;
      final first = cache.close().then((_) => firstDone = true);
      await hold.reached;
      var secondDone = false;
      final second = cache.close().then((_) => secondDone = true);
      await pumpEventQueue();
      expect(firstDone, isFalse);
      expect(secondDone, isFalse, reason: 'the first close has not ended');
      hold.release();
      await second;
      expect(firstDone, isTrue);
      await first;
      expect(logs, isEmpty);
    });

    test('leaves the directory free when it returns', () async {
      final cache = cacheOf(store());
      expect((await cache.get(_url)).body, 'body');
      final hold = holdLockRelease();
      final first = cache.close();
      await hold.reached;
      final second = cache.close();
      // Released in a later turn than the one in which the second close
      // could return without waiting.
      unawaited(pumpEventQueue().then((_) => hold.release()));
      await second;
      expect(await directoryFree(), isTrue);
      await first;
      expect(logs, isEmpty);
    });

    test('called in the same turn as the first one waits for it too', () async {
      final cache = cacheOf(store());
      expect((await cache.get(_url)).body, 'body');
      final hold = holdLockRelease();
      var firstDone = false;
      final first = cache.close().then((_) => firstDone = true);
      var secondDone = false;
      final second = cache.close().then((_) => secondDone = true);
      await hold.reached;
      await pumpEventQueue();
      expect(secondDone, isFalse);
      hold.release();
      await second;
      expect(firstDone, isTrue);
      await first;
      expect(logs, isEmpty);
    });

    test('made outside the zone of a first one that ended returns at once '
        '(as a tear-down after a test under a fake clock)', () async {
      final cache = cacheOf(MemoryStore(maxBytes: 1 << 20));
      var firstDone = false;
      FakeAsync().run((fake) {
        cache.close().then((_) => firstDone = true);
        fake.elapse(const Duration(seconds: 1));
      });
      expect(firstDone, isTrue);
      var secondDone = false;
      FakeAsync().run((fake) {
        cache.close().then((_) => secondDone = true);
        fake.flushMicrotasks();
      });
      expect(secondDone, isTrue);
      await cache.close();
      expect(logs, isEmpty);
    });

    test('waits 10 s at most for a first one that does not end, with a '
        'warning', () async {
      final cache = NetCache(
        store: MemoryStore(maxBytes: 1 << 20),
        logLevel: LogLevel.warning,
        onLog: logs.add,
      );
      // Under a fake clock that no longer runs: its microtasks never run,
      // so the first close does not end.
      FakeAsync().run((_) => unawaited(cache.close()));
      var secondDone = false;
      FakeAsync().run((fake) {
        cache.close().then((_) => secondDone = true);
        fake.elapse(const Duration(milliseconds: 9999));
        expect(secondDone, isFalse);
        expect(logs, isEmpty);
        fake.elapse(const Duration(milliseconds: 1));
      });
      expect(secondDone, isTrue);
      expect(logs.map((record) => record.message), [
        'close did not wait longer than 10 s for the close called before it, '
            'which goes on',
      ]);
    });

    test('waits for a first one that takes longer than 5 s (a store that '
        'takes 7 s to close), and tells nothing', () async {
      final slow = _Closing((closeInner) async {
        await Future<void>.delayed(const Duration(seconds: 7));
        await closeInner();
      });
      final cache = cacheOf(slow);
      var firstDone = false;
      var secondDone = false;
      FakeAsync().run((fake) {
        cache.close().then((_) => firstDone = true);
        cache.close().then((_) => secondDone = true);
        fake.elapse(const Duration(milliseconds: 6999));
        expect(secondDone, isFalse);
        fake.elapse(const Duration(milliseconds: 1));
        expect(firstDone, isTrue);
        expect(secondDone, isTrue);
        expect(fake.pendingTimers, isEmpty);
      });
      expect(slow.innerClosed, isTrue);
      expect(logs, isEmpty);
    });

    test('made from within the first one (by a store that closes its cache '
        'when it closes) returns at once, and tells nothing', () async {
      late NetCache cache;
      var innerDone = false;
      final closing = _Closing((closeInner) async {
        await cache.close();
        innerDone = true;
        await closeInner();
      });
      cache = cacheOf(closing);
      var firstDone = false;
      FakeAsync().run((fake) {
        cache.close().then((_) => firstDone = true);
        fake.flushMicrotasks();
        expect(innerDone, isTrue);
        expect(firstDone, isTrue);
        expect(fake.pendingTimers, isEmpty);
      });
      expect(logs, isEmpty);
    });

    test('made from within the first one of another cache that the first '
        'one closes returns at once (two caches with a store whose close '
        'closes both)', () {
      final shared = _Shared();
      final a = cacheOf(shared);
      final b = cacheOf(shared);
      shared.caches.addAll([a, b]);
      var done = false;
      FakeAsync().run((fake) {
        a.close().then((_) => done = true);
        fake.flushMicrotasks();
        expect(done, isTrue);
        expect(fake.pendingTimers, isEmpty);
      });
      expect(logs, isEmpty);
    });

    test('that gave up does not keep the first one from ending', () {
      final slow = _Closing((closeInner) async {
        await Future<void>.delayed(const Duration(seconds: 12));
        await closeInner();
      });
      final cache = cacheOf(slow);
      var firstDone = false;
      var secondDone = false;
      FakeAsync().run((fake) {
        cache.close().then((_) => firstDone = true);
        cache.close().then((_) => secondDone = true);
        fake.elapse(const Duration(seconds: 10));
        expect(secondDone, isTrue);
        expect(firstDone, isFalse);
        fake.elapse(const Duration(seconds: 2));
        expect(firstDone, isTrue);
      });
      expect(slow.innerClosed, isTrue);
      expect(logs.map((record) => record.message), [
        'close did not wait longer than 10 s for the close called before it, '
            'which goes on',
      ]);
    });

    test('leaves no timer once the first one ended', () async {
      final cache = cacheOf(MemoryStore(maxBytes: 1 << 20));
      FakeAsync().run((fake) {
        var done = 0;
        cache.close().then((_) => done++);
        cache.close().then((_) => done++);
        fake.flushMicrotasks();
        expect(done, 2);
        expect(fake.pendingTimers, isEmpty);
      });
      expect(logs, isEmpty);
    });

    test('returns at the 10 s also when the log of the warning throws', () {
      final cache = NetCache(
        store: MemoryStore(maxBytes: 1 << 20),
        logLevel: LogLevel.warning,
        onLog: (_) => throw StateError('A log that throws, for the test'),
      );
      FakeAsync().run((_) => unawaited(cache.close()));
      final errors = <Object>[];
      var secondDone = false;
      runZonedGuarded(() {
        FakeAsync().run((fake) {
          cache.close().then((_) => secondDone = true);
          fake.elapse(const Duration(seconds: 10));
        });
      }, (error, _) => errors.add(error));
      expect(secondDone, isTrue);
      expect(errors, [isA<StateError>()]);
    });

    test('after the first one ended returns at once', () async {
      final cache = cacheOf(store());
      expect((await cache.get(_url)).body, 'body');
      await cache.close();
      var secondDone = false;
      FakeAsync().run((fake) {
        cache.close().then((_) => secondDone = true);
        fake.flushMicrotasks();
      });
      expect(secondDone, isTrue);
      expect(await directoryFree(), isTrue);
      expect(logs, isEmpty);
    });
  });

  group('a second close of a DiskStore', () {
    test('returns once the first one ended', () async {
      final disk = store();
      await disk.entries();
      final hold = holdLockRelease();
      var firstDone = false;
      final first = disk.close().then((_) => firstDone = true);
      await hold.reached;
      var secondDone = false;
      final second = disk.close().then((_) => secondDone = true);
      await pumpEventQueue();
      expect(secondDone, isFalse, reason: 'the first close has not ended');
      hold.release();
      await second;
      expect(firstDone, isTrue);
      await first;
      expect(await directoryFree(), isTrue);
      expect(logs, isEmpty);
    });

    test('waits 10 s at most for a first one that does not end, with a '
        'warning', () async {
      final disk = DiskStore(
        dir(),
        maxBytes: 1 << 20,
        logLevel: LogLevel.warning,
        onLog: logs.add,
      );
      await disk.entries();
      final hold = holdLockRelease();
      final first = disk.close();
      await hold.reached;
      var secondDone = false;
      FakeAsync().run((fake) {
        disk.close().then((_) => secondDone = true);
        fake.elapse(const Duration(milliseconds: 9999));
        expect(secondDone, isFalse);
        fake.elapse(const Duration(milliseconds: 1));
      });
      expect(secondDone, isTrue);
      expect(logs.map((record) => record.message), [
        'close did not wait longer than 10 s for the close called before it, '
            'which goes on',
      ]);
      hold.release();
      await first;
    });

    test('after the first one ended returns at once', () async {
      final disk = store();
      await disk.entries();
      await disk.close();
      var secondDone = false;
      FakeAsync().run((fake) {
        disk.close().then((_) => secondDone = true);
        fake.flushMicrotasks();
      });
      expect(secondDone, isTrue);
      expect(logs, isEmpty);
    });

    test(
      'returns at the 10 s also when the log of the warning throws',
      () async {
        final disk = DiskStore(
          dir(),
          maxBytes: 1 << 20,
          logLevel: LogLevel.warning,
          onLog: (_) => throw StateError('A log that throws, for the test'),
        );
        await disk.entries();
        final hold = holdLockRelease();
        final first = disk.close();
        await hold.reached;
        final errors = <Object>[];
        var secondDone = false;
        runZonedGuarded(() {
          FakeAsync().run((fake) {
            disk.close().then((_) => secondDone = true);
            fake.elapse(const Duration(seconds: 10));
          });
        }, (error, _) => errors.add(error));
        expect(secondDone, isTrue);
        expect(errors, [isA<StateError>()]);
        hold.release();
        await first;
      },
    );

    test('made from within the first one returns at once', () async {
      final disk = store();
      await disk.entries();
      var innerDone = false;
      DiskStore.debugBeforeLockRelease = () async {
        DiskStore.debugBeforeLockRelease = null;
        unawaited(disk.close().then((_) => innerDone = true));
        await pumpEventQueue();
        expect(innerDone, isTrue);
      };
      await disk.close();
      expect(innerDone, isTrue);
      expect(await directoryFree(), isTrue);
      expect(logs, isEmpty);
    });

    test('leaves no timer once the first one ended', () async {
      final disk = store();
      await disk.entries();
      late FakeAsync fake;
      var done = 0;
      FakeAsync().run((f) {
        fake = f;
        disk.close().then((_) => done++);
        disk.close().then((_) => done++);
        f.flushMicrotasks();
      });
      // The file work of the close runs in real time; its continuations in
      // the fake zone run when the test lets them.
      for (var i = 0; i < 500 && done < 2; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        fake.flushMicrotasks();
      }
      expect(done, 2);
      expect(fake.pendingTimers, isEmpty);
      expect(logs, isEmpty);
    });

    test('called in the same turn as the first one waits for it too', () async {
      final disk = store();
      await disk.entries();
      final hold = holdLockRelease();
      var firstDone = false;
      final first = disk.close().then((_) => firstDone = true);
      var secondDone = false;
      final second = disk.close().then((_) => secondDone = true);
      await hold.reached;
      await pumpEventQueue();
      expect(secondDone, isFalse);
      hold.release();
      await second;
      expect(firstDone, isTrue);
      await first;
      expect(await directoryFree(), isTrue);
      expect(logs, isEmpty);
    });
  });

  test('a close whose store fails when it is told of the close reports '
      'that, and closes the store all the same', () async {
    final errors = <Object>[];
    final failing = _FailsWhenTold();
    final cache = NetCache(
      store: failing,
      logLevel: LogLevel.warning,
      onLog: logs.add,
      onError: (error, _) => errors.add(error),
      client: MockClient((request) async => http.Response('body', 200)),
    );
    await cache.close();
    expect(failing.closed, isTrue);
    expect(errors, [
      isA<NetCacheStoreException>().having(
        (e) => e.cause,
        'cause',
        isA<StateError>(),
      ),
    ]);
  });
}

/// A store over memory whose [closeStarted] throws.
final class _FailsWhenTold extends CacheStore implements CloseAwareStore {
  final _inner = MemoryStore(maxBytes: 1 << 20);

  /// Whether [close] was called.
  var closed = false;

  @override
  int get maxBytes => _inner.maxBytes;

  @override
  void closeStarted() => throw StateError('closeStarted in this test');

  @override
  Future<void> close() {
    closed = true;
    return _inner.close();
  }

  @override
  Object? noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('${invocation.memberName} in this test');
}

/// A store whose [close] runs [onClose], which closes the store in memory
/// that it passes on to (with [closeInner]).
final class _Closing extends CacheStore {
  _Closing(this.onClose);

  final _inner = MemoryStore(maxBytes: 1 << 20);

  final Future<void> Function(Future<void> Function() closeInner) onClose;

  /// Whether [onClose] closed the store in memory.
  var innerClosed = false;

  @override
  int get maxBytes => _inner.maxBytes;

  @override
  Future<void> close() => onClose(() {
    innerClosed = true;
    return _inner.close();
  });

  @override
  Object? noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('${invocation.memberName} in this test');
}

/// One store over memory that several caches share; its [close] closes
/// every cache in [caches] first.
final class _Shared extends CacheStore {
  final _inner = MemoryStore(maxBytes: 1 << 20);

  final caches = <NetCache>[];

  @override
  int get maxBytes => _inner.maxBytes;

  @override
  Future<void> close() async {
    for (final cache in caches) {
      await cache.close();
    }
    await _inner.close();
  }

  @override
  Object? noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('${invocation.memberName} in this test');
}
