// A default cache that `NetImage.defaultCache` replaced is kept open, and
// is not used for images any more, until the next
// `NetImage.clearAuthorized()` or `NetImage.clearAll()` without a cache
// clears it; then it is closed. What it stored for the user who signed out
// is not found by a cache that opens its directory later (at the next
// start, for example). When the new cache uses the same directory, the one
// before is closed at once, as the directory can have one store only.
@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:net_cache/io.dart';
import 'package:net_cache/net_cache.dart';
import 'package:net_image/net_image.dart';
import 'package:net_image/src/global.dart';
import 'package:net_image/src/registry.dart';
import 'package:net_image/src/store_io.dart';

const _url = 'https://example.com/me.png';
const _plain = 'https://example.com/plain.png';
const _ofA = {'authorization': 'Bearer A'};
const _ofB = {'authorization': 'Bearer B'};

/// A store in memory whose removals fail while [failing] is true: `remove`
/// (a removal of responses of authorized requests) and `clear`. What it
/// keeps can be read after it closes.
final class _FailingStore extends CacheStore {
  final inner = MemoryStore(maxBytes: 1 << 20);
  var failing = true;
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
  Future<StoredResponse?> openRead(CacheEntry entry) => inner.openRead(entry);
  @override
  Future<CacheWriter> openWrite(CacheEntry entry) => inner.openWrite(entry);
  @override
  Future<void> update(CacheEntry entry) => inner.update(entry);
  @override
  Future<void> touch(String id, DateTime time) => inner.touch(id, time);
  @override
  Future<void> remove(String id) async {
    if (failing) throw const FileSystemException('Refused', 'data');
    await inner.remove(id);
  }

  @override
  Future<void> clear() async {
    if (failing) throw const FileSystemException('Refused', 'data');
    await inner.clear();
  }

  @override
  Future<int> totalBytes() => inner.totalBytes();
  @override
  Future<void> flush() => inner.flush();
  @override
  Future<void> close() async {}
}

/// The server of every cache of this test (also of the default ones,
/// through `NetImage.configure`).
final _client = MockClient(
  (request) async => http.Response(
    'of ${request.headers['authorization']}',
    200,
    headers: {'cache-control': 'max-age=600'},
  ),
);

/// The body of the response of [_slow] that [_busyClient] is sending.
StreamController<List<int>>? _slowBody;

const _slow = 'https://example.com/slow.png';

/// Answers as [_client] does, and [_slow] with a body that it keeps
/// sending (until [_slowBody] is closed).
final _busyClient = MockClient.streaming((request, _) async {
  if (request.url.toString() == _slow) {
    // Closed by the test that started the download.
    // ignore: close_sinks
    final body = _slowBody = StreamController<List<int>>();
    body.add(List.filled(64 * 1024, 1));
    return http.StreamedResponse(
      body.stream,
      200,
      headers: {'cache-control': 'max-age=600'},
    );
  }
  return http.StreamedResponse(
    Stream.value(utf8.encode('of ${request.headers['authorization']}')),
    200,
    headers: {'cache-control': 'max-age=600'},
  );
});

NetCache _over(
  CacheStore store, {
  void Function(Object error, StackTrace stack)? onError,
}) => NetCache(
  store: store,
  memoryMaxBytes: 0,
  logLevel: LogLevel.none,
  onError: onError ?? (_, _) {},
  client: _client,
);

DiskStore _disk(Directory directory) => DiskStore(
  directory,
  maxBytes: 1 << 20,
  fallbackToMemory: false,
  logLevel: LogLevel.none,
);

/// Whether [cache] answers a request of user B, from what it stored, with
/// the response of user A.
Future<bool> _servesA(NetCache cache, [String url = _url]) async {
  final response = await cache.get(
    Uri.parse(url),
    headers: _ofB,
    policy: CachePolicy.cacheOnly,
  );
  return response.statusCode == 200 && response.body == 'of Bearer A';
}

void main() {
  late Directory root;

  Directory dir(String name) =>
      Directory('${root.path}${Platform.pathSeparator}$name');

  setUp(() {
    NetImage.configure(client: _client);
    root = Directory.systemTemp.createTempSync('net_image_replaced');
  });

  tearDown(() async {
    debugApplicationCacheDirectory = null;
    await NetImageGlobals.reset();
    NetImage.resetConfiguration();
    NetImageRegistry.takeAuthorized();
    NetImageRegistry.debugRequestedWithCredentials.clear();
    try {
      root.deleteSync(recursive: true);
    } on FileSystemException {
      // Left for the system.
    }
  });

  for (final how in ['clearAuthorized', 'clearAll']) {
    Future<void> signOut() => how == 'clearAuthorized'
        ? NetImage.clearAuthorized()
        : NetImage.clearAll();

    testWidgets('$how: a default cache that was replaced is cleared by the '
        'next NetImage.$how(), then closed: a cache that opens its directory '
        'again does not give the image of the user who signed out', (
      tester,
    ) async {
      await tester.runAsync(() async {
        final replaced = _over(_disk(dir('before')));
        NetImage.defaultCache = replaced;
        expect(await NetImage.prefetch(_url, headers: _ofA), isTrue);
        expect(await NetImage.prefetch(_plain), isTrue);
        NetImage.defaultCache = _over(_disk(dir('after')));
        // Kept open until then.
        expect(replaced.isClosed, isFalse);

        await signOut();
        expect(replaced.isClosed, isTrue);
        // Waits for the close that the sign-out started.
        await replaced.close();

        // The next start, on the directory of the replaced cache.
        final next = _over(_disk(dir('before')));
        addTearDown(next.close);
        expect(await _servesA(next), isFalse);
        // What no credentials fetched stays, unless all was cleared.
        expect(await next.count(), how == 'clearAuthorized' ? 1 : 0);
      });
    });

    testWidgets('$how: a replaced default cache whose removal fails reports '
        'an incompleteClear to its onError', (tester) async {
      await tester.runAsync(() async {
        final errors = <Object>[];
        final store = _FailingStore();
        final replaced = _over(store, onError: (error, _) => errors.add(error));
        addTearDown(() async {
          store.failing = false;
          if (!replaced.isClosed) await replaced.close();
        });
        NetImage.defaultCache = replaced;
        expect(await NetImage.prefetch(_url, headers: _ofA), isTrue);
        NetImage.defaultCache = _over(MemoryStore(maxBytes: 1 << 20));

        if (how == 'clearAuthorized') {
          await NetImage.clearAuthorized();
        } else {
          await expectLater(
            NetImage.clearAll(),
            throwsA(isA<FileSystemException>()),
          );
        }
        expect(
          errors,
          contains(
            isA<NetCacheStoreException>().having(
              (e) => e.incompleteClear,
              'incompleteClear',
              how == 'clearAuthorized'
                  ? CacheClearScope.authorized
                  : CacheClearScope.all,
            ),
          ),
        );
        if (how == 'clearAuthorized') {
          // Cleared as far as it could be: closed (the call waited for
          // that), which tried the removal again, and told it again.
          expect(replaced.isClosed, isTrue);
          expect(
            errors.where(
              (e) =>
                  e is NetCacheStoreException &&
                  e.incompleteClear == CacheClearScope.authorized,
            ),
            hasLength(greaterThanOrEqualTo(2)),
          );
        } else {
          // Kept for the next try, and the response of A is not returned
          // meanwhile.
          expect(replaced.isClosed, isFalse);
          expect(await _servesA(replaced), isFalse);
        }
      });
    });
  }

  testWidgets('clearAll: a replaced default cache that could not be cleared '
      'stays open, and the next NetImage.clearAll() clears it, then closes '
      'it', (tester) async {
    await tester.runAsync(() async {
      final store = _FailingStore();
      final replaced = _over(store);
      addTearDown(() async {
        store.failing = false;
        if (!replaced.isClosed) await replaced.close();
      });
      NetImage.defaultCache = replaced;
      expect(await NetImage.prefetch(_url, headers: _ofA), isTrue);
      expect(await NetImage.prefetch(_plain), isTrue);
      NetImage.defaultCache = _over(MemoryStore(maxBytes: 1 << 20));
      await expectLater(
        NetImage.clearAll(),
        throwsA(isA<FileSystemException>()),
      );
      expect(replaced.isClosed, isFalse);
      expect(await store.inner.entries(), hasLength(2));

      store.failing = false;
      await NetImage.clearAll();
      expect(await store.inner.entries(), isEmpty);
      expect(replaced.isClosed, isTrue);
    });
  });

  testWidgets('a replaced default cache that a sign-out cleared is closed '
      'once no other sign-out of all the caches runs', (tester) async {
    await tester.runAsync(() async {
      final replaced = _over(MemoryStore(maxBytes: 1 << 20));
      NetImage.defaultCache = replaced;
      expect(await NetImage.prefetch(_url, headers: _ofA), isTrue);
      NetImage.defaultCache = _over(MemoryStore(maxBytes: 1 << 20));
      // Another such sign-out runs.
      void other(NetCache _) {}
      NetImageGlobals.signOutsOfAll.add(other);
      await NetImage.clearAuthorized();
      expect(replaced.isClosed, isFalse);
      expect(await _servesA(replaced), isFalse);
      // It ends.
      NetImageGlobals.signOutsOfAll.remove(other);
      await NetImageGlobals.closeClearedReplaced(
        const [],
        const [],
        ofAll: true,
      );
      expect(replaced.isClosed, isTrue);
    });
  });

  testWidgets('a replaced default cache is not used for images any more', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final replaced = _over(_disk(dir('before')));
      final current = _over(MemoryStore(maxBytes: 1 << 20));
      NetImage.defaultCache = replaced;
      expect(await NetImage.prefetch(_plain), isTrue);
      NetImage.defaultCache = current;
      expect(await NetImage.prefetch(_url, headers: _ofB), isTrue);
      expect(await current.count(), 1);
      expect(await replaced.count(), 1);
      expect(replaced.isClosed, isFalse);
    });
  });

  testWidgets('the default caches that were replaced one after the other are '
      'each cleared by the next NetImage.clearAuthorized(), and closed; one '
      'that is set again is the current one, and stays open', (tester) async {
    await tester.runAsync(() async {
      final first = _over(_disk(dir('first')));
      final second = _over(_disk(dir('second')));
      final third = _over(_disk(dir('third')));
      for (final cache in [first, second, third]) {
        NetImage.defaultCache = cache;
        expect(await NetImage.prefetch(_url, headers: _ofA), isTrue);
      }
      // The first one again: the second and the third are kept.
      NetImage.defaultCache = first;
      await NetImage.clearAuthorized();
      expect(
        [first.isClosed, second.isClosed, third.isClosed],
        [false, true, true],
      );
      await second.close();
      await third.close();
      for (final name in ['second', 'third']) {
        final next = _over(_disk(dir(name)));
        expect(await _servesA(next), isFalse, reason: name);
        await next.close();
      }
      expect(await _servesA(first), isFalse);
    });
  });

  testWidgets('a new default cache on the directory of a cache replaced '
      'before closes that one at once, and keeps the one that it replaces', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final first = _over(_disk(dir('first')));
      final second = _over(_disk(dir('second')));
      NetImage.defaultCache = first;
      expect(await NetImage.prefetch(_url, headers: _ofA), isTrue);
      NetImage.defaultCache = second;
      expect(await NetImage.prefetch(_url, headers: _ofA), isTrue);
      final again = _over(_disk(dir('first')));
      NetImage.defaultCache = again;
      expect([first.isClosed, second.isClosed], [true, false]);
      await first.close();
      expect(await NetImage.prefetch(_plain), isTrue);
      expect(await NetImage.isDiskAvailable(), isTrue);
      await NetImage.clearAuthorized();
      expect(second.isClosed, isTrue);
      expect(await _servesA(again), isFalse);
    });
  });

  testWidgets('a replaced default cache that the app closes itself is no '
      'longer cleared: the next NetImage.clearAuthorized() logs that at the '
      'info level, once', (tester) async {
    await tester.runAsync(() async {
      final logs = <NetLogRecord>[];
      NetImage.configure(logLevel: LogLevel.info, onLog: logs.add);
      final replaced = _over(_disk(dir('before')));
      NetImage.defaultCache = replaced;
      expect(await NetImage.prefetch(_url, headers: _ofA), isTrue);
      NetImage.defaultCache = _over(_disk(dir('after')));
      await replaced.close();

      await NetImage.clearAuthorized();
      await NetImage.clearAuthorized();
      final told = logs.where(
        (log) =>
            log.level == LogLevel.info &&
            log.message.contains('NetImage.memoryCache replaced'),
      );
      expect(told, hasLength(1));
      expect(told.single.message, contains('clearAuthorized'));
    });
  });

  testWidgets('the clear of a replaced default cache advances the count of '
      'clears, also when no image was loaded through it', (tester) async {
    await tester.runAsync(() async {
      final replaced = _over(MemoryStore(maxBytes: 1 << 20));
      NetImageGlobals.diskCache = replaced;
      NetImage.defaultCache = _over(MemoryStore(maxBytes: 1 << 20));
      final clears = NetImageRegistry.clears;
      await NetImage.clearAuthorized();
      await pumpEventQueue();
      expect(NetImageRegistry.clearedSince(replaced, clears), isTrue);
    });
  });

  testWidgets('a replaced default cache that images were loaded through as '
      'the cache of the app is cleared and stays open', (tester) async {
    await tester.runAsync(() async {
      final replaced = _over(MemoryStore(maxBytes: 1 << 20));
      NetImage.defaultCache = replaced;
      expect(
        await NetImage.prefetch(_url, headers: _ofA, cache: replaced),
        isTrue,
      );
      NetImage.defaultCache = _over(MemoryStore(maxBytes: 1 << 20));
      await NetImage.clearAuthorized();
      expect(replaced.isClosed, isFalse);
      expect(await _servesA(replaced), isFalse);
      // Still cleared as one of the app's own.
      expect(
        await NetImage.prefetch(_url, headers: _ofA, cache: replaced),
        isTrue,
      );
      await NetImage.clearAuthorized();
      expect(await _servesA(replaced), isFalse);
      await replaced.close();
    });
  });

  testWidgets('a replaced default cache that the app clears through '
      'NetImage before it closes it logs nothing at the next sign-out', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final logs = <NetLogRecord>[];
      NetImage.configure(logLevel: LogLevel.info, onLog: logs.add);
      final replaced = _over(_disk(dir('before')));
      NetImage.defaultCache = replaced;
      expect(await NetImage.prefetch(_url, headers: _ofA), isTrue);
      NetImage.defaultCache = _over(_disk(dir('after')));
      await NetImage.clearAuthorized(cache: replaced);
      await replaced.close();
      await NetImage.clearAuthorized();
      expect(
        logs.where(
          (log) => log.message.contains('NetImage.memoryCache replaced'),
        ),
        isEmpty,
      );
      final next = _over(_disk(dir('before')));
      addTearDown(next.close);
      expect(await _servesA(next), isFalse);
    });
  });

  testWidgets('a replaced default cache that images were loaded through as '
      'the cache of the app, which a sign-out cleared, is closed by a new '
      'default cache on its directory', (tester) async {
    await tester.runAsync(() async {
      final replaced = _over(_disk(dir('first')));
      NetImage.defaultCache = replaced;
      expect(
        await NetImage.prefetch(_url, headers: _ofA, cache: replaced),
        isTrue,
      );
      NetImage.defaultCache = _over(_disk(dir('second')));
      await NetImage.clearAuthorized();
      expect(replaced.isClosed, isFalse);
      final current = _over(_disk(dir('first')));
      NetImage.defaultCache = current;
      expect(replaced.isClosed, isTrue);
      await replaced.close();
      expect(await NetImage.prefetch(_plain), isTrue);
      expect(await current.count(), 1);
    });
  });

  testWidgets('a replaced default cache of the app\'s own that the app '
      'closed after a sign-out cleared it does not make a lock failure of a '
      'later default cache read as caused by a kept cache', (tester) async {
    await tester.runAsync(() async {
      final logs = <NetLogRecord>[];
      NetImage.configure(client: _client, onLog: logs.add);
      debugApplicationCacheDirectory = () async => root;
      final replaced = _over(MemoryStore(maxBytes: 1 << 20));
      NetImage.defaultCache = replaced;
      expect(
        await NetImage.prefetch(_url, headers: _ofA, cache: replaced),
        isTrue,
      );
      final second = _over(MemoryStore(maxBytes: 1 << 20));
      NetImage.defaultCache = second;
      await NetImage.clearAuthorized();
      expect(replaced.isClosed, isFalse);
      await replaced.close();
      await second.close();
      // A store of the app holds the directory of the default store.
      final holder = _over(_disk(dir('net_image')));
      addTearDown(holder.close);
      await holder.count();
      NetImage.defaultCache = NetImage.createCache();
      expect(await NetImage.prefetch(_plain), isTrue);
      expect(await NetImage.isDiskAvailable(), isFalse);
      expect(
        logs.where(
          (log) => log.message.contains('kept open until the next sign-out'),
        ),
        isEmpty,
      );
    });
  });

  testWidgets('NetImage.clearAuthorized() returns once the replaced default '
      'caches that it closed are closed: a store on such a directory opens '
      'right after it', (tester) async {
    await tester.runAsync(() async {
      final replaced = _over(_disk(dir('first')));
      NetImage.defaultCache = replaced;
      expect(await NetImage.prefetch(_url, headers: _ofA), isTrue);
      NetImage.defaultCache = _over(_disk(dir('second')));
      await NetImage.clearAuthorized();
      // No wait for the close of the one before.
      final current = _over(_disk(dir('first')));
      NetImage.defaultCache = current;
      expect(await NetImage.prefetch(_plain), isTrue);
      expect(await current.count(), 1);
      expect(await _servesA(current), isFalse);
    });
    // A store that waits for the directory fails the test, not the run.
  }, timeout: const Timeout(Duration(seconds: 30)));

  testWidgets('a replaced default cache that a sign-out cleared while another '
      'such sign-out runs, set again before that one ends, stays open', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final replaced = _over(MemoryStore(maxBytes: 1 << 20));
      NetImage.defaultCache = replaced;
      expect(await NetImage.prefetch(_url, headers: _ofA), isTrue);
      NetImage.defaultCache = _over(MemoryStore(maxBytes: 1 << 20));
      void other(NetCache _) {}
      NetImageGlobals.signOutsOfAll.add(other);
      await NetImage.clearAuthorized();
      NetImage.defaultCache = replaced;
      NetImageGlobals.signOutsOfAll.remove(other);
      await NetImageGlobals.closeClearedReplaced(
        const [],
        const [],
        ofAll: true,
      );
      expect(replaced.isClosed, isFalse);
      expect(await NetImage.prefetch(_plain), isTrue);
    });
  });

  testWidgets('a default cache that is set again while it is the current one '
      'stays open at the next sign-out', (tester) async {
    await tester.runAsync(() async {
      final current = _over(MemoryStore(maxBytes: 1 << 20));
      NetImage.defaultCache = current;
      NetImage.defaultCache = current;
      expect(await NetImage.prefetch(_url, headers: _ofA), isTrue);
      await NetImage.clearAuthorized();
      expect(current.isClosed, isFalse);
      expect(NetImageGlobals.replacedCaches, isEmpty);
    });
  });

  testWidgets('a new default cache that cannot have its directory while a '
      'replaced one is kept tells why, and what to do, in the log and to '
      'onCacheError', (tester) async {
    await tester.runAsync(() async {
      final logs = <NetLogRecord>[];
      final errors = <Object>[];
      NetImage.configure(
        client: _client,
        onLog: logs.add,
        onCacheError: (error, _) => errors.add(error),
      );
      debugApplicationCacheDirectory = () async => root;
      // A disk store of the app in the directory of the default store,
      // which a default store that did not look up the directory yet
      // cannot tell.
      final replaced = _over(_disk(dir('net_image')));
      NetImage.defaultCache = replaced;
      expect(await NetImage.prefetch(_url, headers: _ofA), isTrue);
      NetImage.defaultCache = NetImage.createCache();
      expect(replaced.isClosed, isFalse);
      expect(await NetImage.prefetch(_plain), isTrue);
      expect(await NetImage.isDiskAvailable(), isFalse);
      expect(
        logs.where(
          (log) =>
              log.level == LogLevel.warning &&
              log.message.contains('kept open until the next sign-out'),
        ),
        hasLength(1),
      );
      expect(
        errors,
        contains(
          isA<NetCacheStoreException>()
              .having(
                (e) => e.cause,
                'cause',
                isA<NetCacheStoreLockedException>(),
              )
              .having(
                (e) => e.message,
                'message',
                allOf(
                  contains('NetImage.clearAuthorized(cache: ...)'),
                  contains('and close it'),
                ),
              ),
        ),
      );
      await NetImage.clearAuthorized();
      expect(replaced.isClosed, isTrue);
      final next = _over(_disk(dir('net_image')));
      addTearDown(next.close);
      expect(await _servesA(next), isFalse);
    });
  });

  testWidgets('a new default cache on the directory of a replaced one that '
      'NetImage cannot tell has it once the app cleared the replaced one '
      'through NetImage and closed it, as the log says', (tester) async {
    await tester.runAsync(() async {
      final errors = <Object>[];
      NetImage.configure(
        client: _client,
        onCacheError: (error, _) => errors.add(error),
      );
      debugApplicationCacheDirectory = () async => root;
      final replaced = _over(_disk(dir('net_image')));
      NetImage.defaultCache = replaced;
      expect(await NetImage.prefetch(_url, headers: _ofA), isTrue);
      NetImage.defaultCache = NetImage.createCache();
      await NetImage.clearAuthorized(cache: replaced);
      await replaced.close();
      expect(await NetImage.prefetch(_plain), isTrue);
      expect(await NetImage.isDiskAvailable(), isTrue);
      expect(errors, isEmpty);
      expect(await _servesA(NetImage.defaultCache), isFalse);
    });
  });

  testWidgets('a default store with a directory of its own that was used '
      'does not tell where the default stores without one look: one with '
      'its own directory, replaced by one that did not look up the '
      'application cache directory yet, is kept and cleared', (tester) async {
    await tester.runAsync(() async {
      debugApplicationCacheDirectory = () async => root;
      NetImage.configure(cacheDirectory: dir('own').path);
      final replaced = NetImage.createCache();
      NetImage.defaultCache = replaced;
      expect(await NetImage.prefetch(_url, headers: _ofA), isTrue);
      // A default store that looks up the application cache directory.
      NetImageGlobals.cacheDirectory = null;
      NetImage.defaultCache = NetImage.createCache();
      expect(replaced.isClosed, isFalse);
      await NetImage.clearAuthorized();
      expect(replaced.isClosed, isTrue);
      final next = _over(_disk(dir('own')));
      addTearDown(next.close);
      expect(await _servesA(next), isFalse);
    });
  });

  group('a memory cache that NetImage.memoryCache replaced, set again', () {
    for (final signedOut in [true, false]) {
      testWidgets(
        signedOut
            ? 'after a sign-out: it is emptied before it is used'
            : 'without a sign-out since: it keeps what it holds',
        (tester) async {
          await tester.runAsync(() async {
            final before = _over(MemoryStore(maxBytes: 1 << 20));
            addTearDown(before.close);
            NetImage.memoryCache = before;
            expect(
              await NetImage.prefetch(
                _url,
                headers: _ofA,
                mode: NetImageMode.memory,
              ),
              isTrue,
            );
            expect(
              await NetImage.prefetch(_plain, mode: NetImageMode.memory),
              isTrue,
            );
            NetImage.memoryCache = _over(MemoryStore(maxBytes: 1 << 20));
            if (signedOut) await NetImage.clearAuthorized();
            NetImage.memoryCache = before;
            expect(await _servesA(before), !signedOut);
            expect(await before.count(), signedOut ? 0 : 2);
          });
        },
      );
    }

    testWidgets('after a sign-out, it is emptied once: set again as it is, '
        'it keeps what was stored in it since', (tester) async {
      await tester.runAsync(() async {
        final before = _over(MemoryStore(maxBytes: 1 << 20));
        addTearDown(before.close);
        NetImage.memoryCache = before;
        expect(
          await NetImage.prefetch(
            _url,
            headers: _ofA,
            mode: NetImageMode.memory,
          ),
          isTrue,
        );
        NetImage.memoryCache = _over(MemoryStore(maxBytes: 1 << 20));
        await NetImage.clearAuthorized();
        NetImage.memoryCache = before;
        // (A request waits for the clear; a count does not.)
        expect(await _servesA(before), isFalse);
        expect(await before.count(), 0);
        expect(
          await NetImage.prefetch(_plain, mode: NetImageMode.memory),
          isTrue,
        );
        NetImage.memoryCache = before;
        await pumpEventQueue();
        expect(await before.count(), 1);
      });
    });

    testWidgets('without a sign-out since, then set again as it is after a '
        'later sign-out: it keeps what was stored in it since', (tester) async {
      await tester.runAsync(() async {
        final before = _over(MemoryStore(maxBytes: 1 << 20));
        addTearDown(before.close);
        NetImage.memoryCache = before;
        NetImage.memoryCache = _over(MemoryStore(maxBytes: 1 << 20));
        NetImage.memoryCache = before;
        // The sign-out clears it as the memory cache.
        await NetImage.clearAuthorized();
        expect(
          await NetImage.prefetch(_plain, mode: NetImageMode.memory),
          isTrue,
        );
        expect(await before.count(), 1);
        NetImage.memoryCache = before;
        await pumpEventQueue();
        expect(await before.count(), 1);
      });
    });

    testWidgets('let go before a sign-out that found the new one when it '
        'started, and set again before that sign-out ended: it is emptied '
        'before it is used', (tester) async {
      await tester.runAsync(() async {
        final before = _over(MemoryStore(maxBytes: 1 << 20));
        addTearDown(before.close);
        NetImage.memoryCache = before;
        expect(
          await NetImage.prefetch(
            _url,
            headers: _ofA,
            mode: NetImageMode.memory,
          ),
          isTrue,
        );
        final other = _over(MemoryStore(maxBytes: 1 << 20));
        addTearDown(other.close);
        NetImage.memoryCache = other;
        final signOut = NetImage.clearAuthorized();
        NetImage.memoryCache = before;
        await signOut;
        expect(await _servesA(before), isFalse);
      });
    });

    testWidgets('closed by the app, after a sign-out: it is not cleared, and '
        'no failure of a clear is logged', (tester) async {
      await tester.runAsync(() async {
        final logs = <NetLogRecord>[];
        NetImage.configure(client: _client, onLog: logs.add);
        final before = _over(MemoryStore(maxBytes: 1 << 20));
        NetImage.memoryCache = before;
        NetImage.memoryCache = _over(MemoryStore(maxBytes: 1 << 20));
        await before.close();
        await NetImage.clearAuthorized();
        NetImage.memoryCache = before;
        await pumpEventQueue();
        NetImage.memoryCache = _over(MemoryStore(maxBytes: 1 << 20));
        expect(
          logs.where((log) => log.message.contains('memoryCache let go')),
          isEmpty,
        );
      });
    });
  });

  group('a memory cache that NetImage.memoryCache replaced, used again', () {
    for (final how in ['as the cache of an image', 'as the default cache']) {
      for (final signedOut in [true, false]) {
        testWidgets(
          '$how ${signedOut ? 'after a sign-out: it is emptied before it is '
                    'used' : 'without a sign-out since: it keeps what it '
                    'holds'}',
          (tester) async {
            await tester.runAsync(() async {
              final before = _over(MemoryStore(maxBytes: 1 << 20));
              addTearDown(before.close);
              NetImage.memoryCache = before;
              expect(
                await NetImage.prefetch(
                  _url,
                  headers: _ofA,
                  mode: NetImageMode.memory,
                ),
                isTrue,
              );
              expect(
                await NetImage.prefetch(_plain, mode: NetImageMode.memory),
                isTrue,
              );
              NetImage.memoryCache = _over(MemoryStore(maxBytes: 1 << 20));
              if (signedOut) await NetImage.clearAuthorized();
              if (how == 'as the default cache') {
                NetImage.defaultCache = before;
              } else {
                NetImageGlobals.cacheFor(before, null);
              }
              expect(await _servesA(before), !signedOut);
              expect(await before.count(), signedOut ? 0 : 2);
            });
          },
        );
      }
    }
  });

  testWidgets('a replaced default cache of the app\'s own that a sign-out '
      'cleared and kept, set as the default cache again, stays open and is '
      'used', (tester) async {
    await tester.runAsync(() async {
      final replaced = _over(_disk(dir('first')));
      NetImage.defaultCache = replaced;
      expect(
        await NetImage.prefetch(_url, headers: _ofA, cache: replaced),
        isTrue,
      );
      NetImage.defaultCache = _over(_disk(dir('second')));
      await NetImage.clearAuthorized();
      expect(replaced.isClosed, isFalse);
      NetImage.defaultCache = replaced;
      expect(replaced.isClosed, isFalse);
      expect(await NetImage.prefetch(_plain), isTrue);
      expect(await replaced.count(), 1);
    });
  });

  testWidgets('a replaced default cache that NetImage cleared, set as the '
      'default cache again and replaced again, then closed by the app, is '
      'told at the next sign-out', (tester) async {
    await tester.runAsync(() async {
      final logs = <NetLogRecord>[];
      NetImage.configure(logLevel: LogLevel.info, onLog: logs.add);
      final first = _over(_disk(dir('first')));
      final second = _over(_disk(dir('second')));
      NetImage.defaultCache = first;
      expect(await NetImage.prefetch(_url, headers: _ofA), isTrue);
      NetImage.defaultCache = second;
      await NetImage.clearAuthorized(cache: first);
      NetImage.defaultCache = first;
      expect(await NetImage.prefetch(_url, headers: _ofA), isTrue);
      NetImage.defaultCache = second;
      await first.close();
      await NetImage.clearAuthorized();
      expect(
        logs.where(
          (log) =>
              log.level == LogLevel.info &&
              log.message.contains('NetImage.memoryCache replaced'),
        ),
        hasLength(1),
      );
    });
  });

  testWidgets('a replaced default cache that NetImage.clearAll() failed to '
      'clear, then closed by the app, is told at the next sign-out', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final logs = <NetLogRecord>[];
      NetImage.configure(logLevel: LogLevel.info, onLog: logs.add);
      final store = _FailingStore();
      final replaced = _over(store);
      NetImage.defaultCache = replaced;
      expect(await NetImage.prefetch(_url, headers: _ofA), isTrue);
      NetImage.defaultCache = _over(MemoryStore(maxBytes: 1 << 20));
      await expectLater(
        NetImage.clearAll(),
        throwsA(isA<FileSystemException>()),
      );
      expect(replaced.isClosed, isFalse);
      await replaced.close();
      await NetImage.clearAuthorized();
      expect(
        logs.where(
          (log) =>
              log.level == LogLevel.info &&
              log.message.contains('NetImage.memoryCache replaced'),
        ),
        hasLength(1),
      );
    });
  });

  testWidgets('a default cache that no image used, replaced by one on its '
      'directory by another path, is closed at once, also when the directory '
      'does not exist yet, which the compare creates as the store does', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final replaced = _over(_disk(dir('images')));
      NetImageGlobals.diskCache = replaced;
      NetImage.defaultCache = _over(
        _disk(
          Directory(
            '${root.path}${Platform.pathSeparator}other'
            '${Platform.pathSeparator}..${Platform.pathSeparator}images',
          ),
        ),
      );
      expect(dir('images').existsSync(), isTrue);
      expect(replaced.isClosed, isTrue);
    });
  });

  testWidgets('a default cache that no image used, replaced by one on its '
      'directory written with a doubled separator, is closed at once, also '
      'when the directory does not exist yet, which the compare creates as '
      'the store does', (tester) async {
    await tester.runAsync(() async {
      final replaced = _over(_disk(dir('images')));
      NetImageGlobals.diskCache = replaced;
      final separator = Platform.pathSeparator;
      NetImage.defaultCache = _over(
        _disk(Directory('${root.path}$separator${separator}images$separator')),
      );
      expect(dir('images').existsSync(), isTrue);
      expect(replaced.isClosed, isTrue);
    });
  });

  for (final tail in ['.', 'sub/..']) {
    testWidgets('a default cache that no image used, replaced by one on its '
        'directory written with `/$tail` at its end, is closed at once, also '
        'when the directory does not exist yet, which the compare creates as '
        'the store does', (tester) async {
      await tester.runAsync(() async {
        final replaced = _over(_disk(dir('images')));
        NetImageGlobals.diskCache = replaced;
        final separator = Platform.pathSeparator;
        NetImage.defaultCache = _over(
          _disk(
            Directory(
              '${dir('images').path}$separator'
              '${tail.replaceAll('/', separator)}',
            ),
          ),
        );
        expect(dir('images').existsSync(), isTrue);
        expect(replaced.isClosed, isTrue);
      });
    });
  }

  testWidgets('the compare creates no directory for the cache that is '
      'replaced: one that no image used, whose directory does not exist, is '
      'kept, and the new one has its directory', (tester) async {
    await tester.runAsync(() async {
      final replaced = _over(_disk(dir('never')));
      NetImageGlobals.diskCache = replaced;
      final current = _over(_disk(dir('images')));
      addTearDown(current.close);
      NetImage.defaultCache = current;
      expect(dir('images').existsSync(), isTrue);
      expect(dir('never').existsSync(), isFalse);
      expect(replaced.isClosed, isFalse);
      expect(NetImageGlobals.replacedCaches, [replaced]);
    });
  });

  testWidgets('a default cache replaced by one whose path goes through a '
      'directory that does not exist yet and `..`, then a link and `..` (to '
      'another directory) is kept and cleared by the next sign-out', (
    tester,
  ) async {
    if (Platform.isWindows) return;
    await tester.runAsync(() async {
      Directory('${root.path}/deep/sub').createSync(recursive: true);
      Link(dir('alias').path).createSync('${root.path}/deep/sub');
      final replaced = _over(_disk(dir('x')));
      NetImage.defaultCache = replaced;
      expect(await NetImage.prefetch(_url, headers: _ofA), isTrue);
      NetImage.defaultCache = _over(
        _disk(Directory('${root.path}/new/../alias/../x')),
      );
      expect(replaced.isClosed, isFalse);
      await NetImage.clearAuthorized();
      expect(replaced.isClosed, isTrue);
      final next = _over(_disk(dir('x')));
      addTearDown(next.close);
      expect(await _servesA(next), isFalse);
    });
  });

  testWidgets('a default cache replaced by one whose path goes through a '
      'link and then `..` to a directory that does not exist yet (the '
      'parent of where the link points to, another directory) is kept and '
      'cleared by the next sign-out', (tester) async {
    if (Platform.isWindows) return;
    await tester.runAsync(() async {
      Directory('${root.path}/deep/sub').createSync(recursive: true);
      Link(dir('alias').path).createSync('${root.path}/deep/sub');
      final replaced = _over(_disk(dir('x')));
      NetImage.defaultCache = replaced;
      expect(await NetImage.prefetch(_url, headers: _ofA), isTrue);
      NetImage.defaultCache = _over(
        _disk(Directory('${root.path}/alias/../x')),
      );
      expect(replaced.isClosed, isFalse);
      await NetImage.clearAuthorized();
      expect(replaced.isClosed, isTrue);
      await replaced.close();
      // The default cache of the next start, on the directory of before.
      final next = _over(_disk(dir('x')));
      addTearDown(next.close);
      expect(await _servesA(next), isFalse);
      expect(Directory('${root.path}/deep/x').existsSync(), isTrue);
    });
  });

  for (final (name, make) in <(String, String Function())>[
    (
      'a link to nothing',
      () {
        Link('${root.path}/via').createSync('${root.path}/nowhere/a');
        return '${root.path}/via';
      },
    ),
    (
      'a loop of links',
      () {
        Link('${root.path}/via').createSync('${root.path}/other');
        Link('${root.path}/other').createSync('${root.path}/via');
        return '${root.path}/via';
      },
    ),
    (
      'a file',
      () {
        File('${root.path}/via').writeAsStringSync('');
        return '${root.path}/via';
      },
    ),
    ('a name that is too long', () => '${root.path}/${'a' * 300}'),
    (
      'a directory that cannot be created',
      () => '/proc/net_image_test/../..${root.path}/sub',
    ),
  ]) {
    testWidgets('a default cache replaced by one whose path goes through '
        '$name and then `..` to its directory (a path that the system does '
        'not follow) is kept and cleared by the next sign-out', (tester) async {
      if (Platform.isWindows) return;
      if (name.contains('created') && !Platform.isLinux) return;
      await tester.runAsync(() async {
        final via = make();
        final replaced = _over(_disk(dir('x')));
        NetImage.defaultCache = replaced;
        expect(await NetImage.prefetch(_url, headers: _ofA), isTrue);
        // It cannot open that path, and works in memory.
        final unusable = _over(
          DiskStore(
            Directory('$via/../x'),
            maxBytes: 1 << 20,
            fallbackToMemory: true,
            logLevel: LogLevel.none,
          ),
        );
        addTearDown(unusable.close);
        NetImage.defaultCache = unusable;
        expect(replaced.isClosed, isFalse);
        await NetImage.clearAuthorized();
        expect(replaced.isClosed, isTrue);
        final next = _over(_disk(dir('x')));
        addTearDown(next.close);
        expect(await _servesA(next), isFalse);
      });
    });
  }

  testWidgets('a default cache replaced by one on its directory whose '
      'resolved path has U+FFFD (which Windows gives for a name that it '
      'cannot convert, so that two such directories can resolve the same) is '
      'kept and cleared by the next sign-out', (tester) async {
    await tester.runAsync(() async {
      final replaced = _over(_disk(dir('x\u{FFFD}')));
      NetImage.defaultCache = replaced;
      expect(await NetImage.prefetch(_url, headers: _ofA), isTrue);
      // The directory of before, which the replaced one holds: it works in
      // memory.
      final again = _over(
        DiskStore(
          dir('x\u{FFFD}'),
          maxBytes: 1 << 20,
          fallbackToMemory: true,
          logLevel: LogLevel.none,
        ),
      );
      addTearDown(again.close);
      NetImage.defaultCache = again;
      expect(NetImage.defaultCache, same(again));
      expect(replaced.isClosed, isFalse);
      await NetImage.clearAuthorized();
      expect(replaced.isClosed, isTrue);
      final next = _over(_disk(dir('x\u{FFFD}')));
      addTearDown(next.close);
      expect(await _servesA(next), isFalse);
    });
  });

  testWidgets('a default cache replaced by one on its directory by a path '
      'that the compare cannot read (as some on Windows): the replacement '
      'goes on, and the replaced one is kept and cleared by the next '
      'sign-out', (tester) async {
    await tester.runAsync(() async {
      debugCanonicalFails = (path) => path.contains('refused');
      addTearDown(() => debugCanonicalFails = null);
      final replaced = _over(_disk(dir('x')));
      NetImage.defaultCache = replaced;
      expect(await NetImage.prefetch(_url, headers: _ofA), isTrue);
      final separator = Platform.pathSeparator;
      // The directory of before, which the replaced one holds: it works in
      // memory.
      final refused = _over(
        DiskStore(
          Directory('${root.path}${separator}refused$separator..${separator}x'),
          maxBytes: 1 << 20,
          fallbackToMemory: true,
          logLevel: LogLevel.none,
        ),
      );
      addTearDown(refused.close);
      NetImage.defaultCache = refused;
      expect(NetImage.defaultCache, same(refused));
      expect(replaced.isClosed, isFalse);
      await NetImage.clearAuthorized();
      expect(replaced.isClosed, isTrue);
      final next = _over(_disk(dir('x')));
      addTearDown(next.close);
      expect(await _servesA(next), isFalse);
    });
  });

  for (final how in ['`sub/..`', 'a link']) {
    testWidgets('a default store whose cacheDirectory goes through $how, '
        'replaced by a disk store of the app on that directory, is closed at '
        'once', (tester) async {
      if (Platform.isWindows) return;
      await tester.runAsync(() async {
        final String path;
        if (how == 'a link') {
          dir('images').createSync();
          Link(dir('alias').path).createSync(dir('images').path);
          path = dir('alias').path;
        } else {
          path = '${root.path}/sub/../images';
        }
        NetImage.configure(cacheDirectory: path);
        final replaced = NetImage.createCache();
        NetImage.defaultCache = replaced;
        expect(await NetImage.prefetch(_url, headers: _ofA), isTrue);
        final current = _over(_disk(dir('images')));
        addTearDown(current.close);
        NetImage.defaultCache = current;
        expect(replaced.isClosed, isTrue);
        expect(NetImageGlobals.replacedCaches, isEmpty);
        // Waits for the close that the setter started: until it ends, the
        // store can still work in the directory, which the tear-down
        // deletes (and tell a later test of what it then cannot list).
        await replaced.close();
      });
    });
  }

  testWidgets('a default cache that no image used, replaced by another '
      'default one before any of them looked up the application cache '
      'directory, is closed at once', (tester) async {
    await tester.runAsync(() async {
      debugApplicationCacheDirectory = () async => root;
      final replaced = NetImage.createCache();
      NetImageGlobals.diskCache = replaced;
      NetImage.defaultCache = NetImage.createCache();
      expect(replaced.isClosed, isTrue);
    });
  });

  group('a new default cache on the directory of the one it replaces, '
      'used before the one replaced has closed:', () {
    for (final (name, make) in <(String, NetCache Function())>[
      ('a disk store of the app', () => _over(_disk(dir('images')))),
      ('the default store', NetImage.createCache),
    ]) {
      for (final (first, busy) in [
        ('a sign-out', false),
        ('an image', false),
        ('a sign-out, while the one before downloads', true),
        ('an image, while the one before downloads', true),
      ]) {
        testWidgets('$name, $first first: the new one uses the disk, and the '
            'sign-out clears what the one before stored there', (tester) async {
          await tester.runAsync(() async {
            final errors = <Object>[];
            NetImage.configure(
              client: busy ? _busyClient : _client,
              cacheDirectory: dir('images').path,
              onCacheError: (error, _) => errors.add(error),
            );
            addTearDown(() => _slowBody = null);
            final replaced = make();
            NetImage.defaultCache = replaced;
            expect(await NetImage.prefetch(_url, headers: _ofA), isTrue);
            Future<bool>? download;
            if (busy) {
              // The one before writes a body that is still coming when it
              // is replaced: its close stops that download first.
              download = NetImage.prefetch(_slow);
              while (_slowBody == null) {
                await Future<void>.delayed(const Duration(milliseconds: 5));
              }
              await Future<void>.delayed(const Duration(milliseconds: 50));
            }
            final current = make();
            NetImage.defaultCache = current;
            // At once: the one replaced is still closing.
            if (first.startsWith('an image')) {
              expect(await NetImage.prefetch(_plain), isTrue);
            }
            await NetImage.clearAuthorized();
            // Before an expect that can fail: the body ends (not awaited:
            // the download that the close stopped no longer reads it).
            _slowBody?.close().ignore();
            await download;
            expect(errors, isEmpty);
            expect(await NetImage.isDiskAvailable(), isTrue);
            expect(await _servesA(current), isFalse);
            expect(await current.count(), first.startsWith('an image') ? 1 : 0);
          });
        });
      }

      testWidgets('$name, replaced again while the second one waits for the '
          'first to close, both used at once: the third one waits for the '
          'second too, uses the disk, and the sign-out clears what the first '
          'stored there', (tester) async {
        await tester.runAsync(() async {
          final errors = <Object>[];
          NetImage.configure(
            client: _client,
            cacheDirectory: dir('images').path,
            onCacheError: (error, _) => errors.add(error),
          );
          final first = make();
          NetImage.defaultCache = first;
          expect(await NetImage.prefetch(_url, headers: _ofA), isTrue);
          // The first one releases the directory once the third one waits
          // for it too.
          final reached = Completer<void>();
          final release = Completer<void>();
          DiskStore.debugBeforeLockRelease = () {
            if (reached.isCompleted) return Future<void>.value();
            reached.complete();
            return release.future;
          };
          addTearDown(() {
            DiskStore.debugBeforeLockRelease = null;
            if (!release.isCompleted) release.complete();
          });
          final second = make();
          NetImage.defaultCache = second;
          // Its store waits for the first one; the replacement below
          // cancels this load.
          final secondLoad = NetImage.prefetch(_plain);
          await reached.future;
          final current = make();
          NetImage.defaultCache = current;
          final load = NetImage.prefetch(_plain);
          await Future<void>.delayed(const Duration(milliseconds: 50));
          release.complete();
          await secondLoad;
          expect(await load, isTrue);
          await NetImage.clearAuthorized();
          expect(errors, isEmpty);
          expect(await NetImage.isDiskAvailable(), isTrue);
          expect(await _servesA(current), isFalse);
          expect(await current.count(), 1);
        });
      });

      testWidgets('$name, replaced three times in a row, each new one while '
          'the one before waits for the closes before it, all used at once: '
          'the last one waits for each, uses the disk, and the sign-out '
          'clears what the first stored there', (tester) async {
        await tester.runAsync(() async {
          final errors = <Object>[];
          NetImage.configure(
            client: _client,
            cacheDirectory: dir('images').path,
            onCacheError: (error, _) => errors.add(error),
          );
          final first = make();
          NetImage.defaultCache = first;
          expect(await NetImage.prefetch(_url, headers: _ofA), isTrue);
          // The first one releases the directory once the last one waits
          // too.
          final reached = Completer<void>();
          final release = Completer<void>();
          DiskStore.debugBeforeLockRelease = () {
            if (reached.isCompleted) return Future<void>.value();
            reached.complete();
            return release.future;
          };
          addTearDown(() {
            DiskStore.debugBeforeLockRelease = null;
            if (!release.isCompleted) release.complete();
          });
          // Each store waits for the ones before; the replacement that
          // follows cancels its load.
          final waiting = <Future<bool>>[];
          for (var i = 0; i < 2; i++) {
            NetImage.defaultCache = make();
            waiting.add(NetImage.prefetch(_plain));
            if (i == 0) await reached.future;
            await Future<void>.delayed(const Duration(milliseconds: 20));
          }
          final current = make();
          NetImage.defaultCache = current;
          final load = NetImage.prefetch(_plain);
          await Future<void>.delayed(const Duration(milliseconds: 50));
          release.complete();
          await Future.wait(waiting);
          expect(await load, isTrue);
          await NetImage.clearAuthorized();
          expect(errors, isEmpty);
          expect(await NetImage.isDiskAvailable(), isTrue);
          expect(await _servesA(current), isFalse);
          expect(await current.count(), 1);
        });
      });
    }
  });

  testWidgets('a default store that finds its directory once its cache '
      'started to close, as a new default cache on that directory replaced '
      'it: the new one uses the disk', (tester) async {
    await tester.runAsync(() async {
      final errors = <Object>[];
      NetImage.configure(
        client: _busyClient,
        onCacheError: (error, _) => errors.add(error),
      );
      addTearDown(() => _slowBody = null);
      final found = Completer<void>();
      debugApplicationCacheDirectory = () async {
        await found.future;
        return root;
      };
      final replaced = NetImage.createCache();
      NetImage.defaultCache = replaced;
      // Its store looks for the directory while the image waits.
      final download = NetImage.prefetch(_slow);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      final current = NetImage.createCache();
      NetImage.defaultCache = current;
      expect(replaced.isClosed, isTrue);
      found.complete();
      // The store of the one replaced opens the directory for the request
      // that waited: its lock file is made once it holds the directory.
      final lock = File(
        '${root.path}${Platform.pathSeparator}net_image'
        '${Platform.pathSeparator}lock',
      );
      for (var i = 0; i < 500 && !lock.existsSync(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(lock.existsSync(), isTrue);
      expect(await NetImage.prefetch(_plain), isTrue);
      _slowBody?.close().ignore();
      await download;
      expect(errors, isEmpty);
      expect(await NetImage.isDiskAvailable(), isTrue);
    });
  });

  group('a new default cache on the directory of the one it replaces:', () {
    Future<void> uses(
      NetCache Function() before,
      NetCache Function() after,
    ) async {
      final replaced = before();
      NetImage.defaultCache = replaced;
      expect(await NetImage.prefetch(_url, headers: _ofA), isTrue);
      final current = after();
      NetImage.defaultCache = current;
      // Closed at once, as before: the new one can have the directory.
      expect(replaced.isClosed, isTrue);
      await replaced.close();
      expect(await NetImage.prefetch(_plain), isTrue);
      expect(await NetImage.isDiskAvailable(), isTrue);
      expect(await current.count(), 2);
      // Its clear clears what the one before stored there.
      await NetImage.clearAuthorized();
      expect(await _servesA(current), isFalse);
    }

    testWidgets('a disk store of the app', (tester) async {
      await tester.runAsync(
        () => uses(
          () => _over(_disk(dir('images'))),
          () => _over(_disk(dir('images'))),
        ),
      );
    });

    testWidgets('a disk store of the app, on the same directory by another '
        'path', (tester) async {
      await tester.runAsync(() async {
        dir('images').createSync();
        await uses(
          () => _over(_disk(dir('images'))),
          () => _over(
            _disk(
              Directory(
                '${root.path}${Platform.pathSeparator}other'
                '${Platform.pathSeparator}..${Platform.pathSeparator}images',
              ),
            ),
          ),
        );
      });
    });

    testWidgets('a disk store of the app, on the same directory through a '
        'link', (tester) async {
      if (Platform.isWindows) return;
      await tester.runAsync(() async {
        dir('images').createSync();
        Link(dir('alias').path).createSync(dir('images').path);
        await uses(
          () => _over(_disk(dir('images'))),
          () => _over(_disk(dir('alias'))),
        );
      });
    });

    testWidgets('the default store with the cacheDirectory of configure', (
      tester,
    ) async {
      await tester.runAsync(() async {
        NetImage.configure(cacheDirectory: dir('images').path);
        await uses(NetImage.createCache, NetImage.createCache);
      });
    });

    testWidgets('the default store in the application cache directory', (
      tester,
    ) async {
      await tester.runAsync(() async {
        debugApplicationCacheDirectory = () async => root;
        await uses(NetImage.createCache, NetImage.createCache);
      });
    });

    testWidgets('the default store, and a disk store of the app in its '
        'directory', (tester) async {
      await tester.runAsync(() async {
        debugApplicationCacheDirectory = () async => root;
        await uses(NetImage.createCache, () => _over(_disk(dir('net_image'))));
      });
    });
  });

  group('a new default cache on the directory of the one it replaces, set '
      'while a sign-out runs, before the store of that one opened:', () {
    // A store that works in memory when it cannot use its directory.
    NetCache onDisk(Directory directory) =>
        _over(DiskStore(directory, maxBytes: 1 << 20, logLevel: LogLevel.none));

    /// Awaits [signingOut], a call of [call], and expects that [current],
    /// set on [images] while it ran, then serves no image of user A that a
    /// run before stored there, nor the cache of the next start, while
    /// [load] went on.
    Future<void> cleared(
      String call,
      Future<void> signingOut,
      Directory images,
      NetCache current,
      Future<bool> load,
    ) async {
      try {
        try {
          await signingOut;
        } on NetCacheStoreLockedException {
          // The clear of the cache replaced opens its store, which can find
          // the directory taken by the new one first: `clearAll` throws
          // that failure, once it cleared the new one all the same.
          if (!call.startsWith('NetImage.clearAll')) rethrow;
        }
        expect(NetImageGlobals.signOutsOfAll, isEmpty);
        expect(NetImageGlobals.signOutsOfCache, isEmpty);
        expect(await _servesA(current), isFalse);
        expect(await load, isTrue);
      } finally {
        // Closed in runAsync also when an expect failed: a tear-down that
        // closes it would wait until the time limit.
        await current.close();
      }
      // The cache of the next start.
      final later = _over(_disk(images));
      addTearDown(later.close);
      expect(await _servesA(later), isFalse);
    }

    for (final (name, replacing) in <(String, NetCache Function(Directory))>[
      ('a disk store of the app', onDisk),
      (
        'the default store',
        (directory) {
          NetImage.configure(client: _client, cacheDirectory: directory.path);
          return NetImage.createCache();
        },
      ),
    ]) {
      for (final (setter, set, mode)
          in <(String, void Function(NetCache), NetImageMode)>[
            (
              'NetImage.defaultCache',
              (cache) => NetImage.defaultCache = cache,
              NetImageMode.disk,
            ),
            (
              'NetImage.memoryCache',
              (cache) => NetImage.memoryCache = cache,
              NetImageMode.memory,
            ),
          ]) {
        for (final (call, signOut)
            in <(String, Future<void> Function(NetCache))>[
              ('NetImage.clearAuthorized()', (_) => NetImage.clearAuthorized()),
              ('NetImage.clearAll()', (_) => NetImage.clearAll()),
              (
                'NetImage.clearAuthorized(cache:)',
                (replaced) => NetImage.clearAuthorized(cache: replaced),
              ),
              (
                'NetImage.clearAll(cache:)',
                (replaced) => NetImage.clearAll(cache: replaced),
              ),
            ]) {
          testWidgets('$name, as $setter, $call: the sign-out clears the new '
              'one too, which then gives no image that a run before stored '
              'there', (tester) async {
            await tester.runAsync(() async {
              final images = dir('images')..createSync();
              final before = _over(_disk(images));
              await before.get(Uri.parse(_url), headers: _ofA);
              await before.close();
              final replaced = replacing(images);
              if (mode == NetImageMode.memory) {
                // The default cache on another directory: one that its
                // getter made would be on this one too.
                final other = _over(_disk(dir('other')));
                addTearDown(other.close);
                NetImage.defaultCache = other;
              }
              set(replaced);
              final signingOut = signOut(replaced);
              final current = onDisk(images);
              addTearDown(current.close);
              set(current);
              final load = NetImage.prefetch(_plain, mode: mode);
              await cleared(call, signingOut, images, current, load);
            });
          });
        }
      }

      for (final (call, signOut) in <(String, Future<void> Function(NetCache))>[
        (
          'NetImage.clearAuthorized(cache:)',
          (replaced) => NetImage.clearAuthorized(cache: replaced),
        ),
        (
          'NetImage.clearAll(cache:)',
          (replaced) => NetImage.clearAll(cache: replaced),
        ),
      ]) {
        testWidgets('$name, $call, then two new ones on that directory one '
            'after the other: the sign-out clears the last one too, which '
            'then gives no image that a run before stored there', (
          tester,
        ) async {
          await tester.runAsync(() async {
            final images = dir('images')..createSync();
            final before = _over(_disk(images));
            await before.get(Uri.parse(_url), headers: _ofA);
            await before.close();
            final replaced = replacing(images);
            NetImage.defaultCache = replaced;
            final signingOut = signOut(replaced);
            // The first closes the one replaced, the second the first.
            final first = onDisk(images);
            addTearDown(first.close);
            NetImage.defaultCache = first;
            final current = onDisk(images);
            addTearDown(current.close);
            NetImage.defaultCache = current;
            final load = NetImage.prefetch(_plain);
            await cleared(call, signingOut, images, current, load);
          });
        });

        testWidgets('$name, kept as on another directory, $call, then a new '
            'one on its directory: the sign-out clears the new one too, which '
            'then gives no image that a run before stored there', (
          tester,
        ) async {
          await tester.runAsync(() async {
            final images = dir('images')..createSync();
            final before = _over(_disk(images));
            await before.get(Uri.parse(_url), headers: _ofA);
            await before.close();
            final replaced = replacing(images);
            NetImage.defaultCache = replaced;
            final other = _over(_disk(dir('other')));
            addTearDown(other.close);
            NetImage.defaultCache = other;
            expect(NetImageGlobals.replacedCaches, [replaced]);
            final signingOut = signOut(replaced);
            // It closes the one kept, which has its directory.
            final current = onDisk(images);
            addTearDown(current.close);
            NetImage.defaultCache = current;
            final load = NetImage.prefetch(_plain);
            await cleared(call, signingOut, images, current, load);
          });
        });

        for (final (setter, set, mode)
            in <(String, void Function(NetCache), NetImageMode)>[
              (
                'NetImage.defaultCache',
                (cache) => NetImage.defaultCache = cache,
                NetImageMode.disk,
              ),
              (
                'NetImage.memoryCache',
                (cache) => NetImage.memoryCache = cache,
                NetImageMode.memory,
              ),
            ]) {
          testWidgets('$name, as $setter, $call, closed by the app as the '
              'call starts, then a new one on its directory: the sign-out '
              'clears the new one too, which then gives no image that a run '
              'before stored there', (tester) async {
            await tester.runAsync(() async {
              final images = dir('images')..createSync();
              final before = _over(_disk(images));
              await before.get(Uri.parse(_url), headers: _ofA);
              await before.close();
              final replaced = replacing(images);
              if (mode == NetImageMode.memory) {
                // The default cache on another directory: one that its
                // getter made would be on this one too.
                final other = _over(_disk(dir('other')));
                addTearDown(other.close);
                NetImage.defaultCache = other;
              }
              set(replaced);
              final signingOut = signOut(replaced);
              final closing = replaced.close();
              final current = onDisk(images);
              addTearDown(current.close);
              set(current);
              final load = NetImage.prefetch(_plain, mode: mode);
              await closing;
              await cleared(call, signingOut, images, current, load);
            });
          });
        }

        for (final (setter, set, mode)
            in <(String, void Function(NetCache), NetImageMode)>[
              (
                'NetImage.defaultCache',
                (cache) => NetImage.defaultCache = cache,
                NetImageMode.disk,
              ),
              (
                'NetImage.memoryCache',
                (cache) => NetImage.memoryCache = cache,
                NetImageMode.memory,
              ),
            ]) {
          testWidgets('$name, as NetImage.defaultCache, $call, closed by the '
              'app as the call starts, then a new one on another directory, '
              'and one on its directory as $setter: the sign-out clears that '
              'one too, which then gives no image that a run before stored '
              'there', (tester) async {
            await tester.runAsync(() async {
              final images = dir('images')..createSync();
              final before = _over(_disk(images));
              await before.get(Uri.parse(_url), headers: _ofA);
              await before.close();
              final replaced = replacing(images);
              NetImage.defaultCache = replaced;
              final signingOut = signOut(replaced);
              final closing = replaced.close();
              final other = _over(_disk(dir('other')));
              addTearDown(other.close);
              NetImage.defaultCache = other;
              final current = onDisk(images);
              addTearDown(current.close);
              set(current);
              final load = NetImage.prefetch(_plain, mode: mode);
              await closing;
              await cleared(call, signingOut, images, current, load);
            });
          });

          testWidgets('$name, never a default cache, $call, closed by the app '
              'as the call starts, then a new one on its directory as '
              '$setter: the sign-out clears the new one too, which then gives '
              'no image that a run before stored there', (tester) async {
            await tester.runAsync(() async {
              final images = dir('images')..createSync();
              final before = _over(_disk(images));
              await before.get(Uri.parse(_url), headers: _ofA);
              await before.close();
              final replaced = replacing(images);
              if (mode == NetImageMode.memory) {
                // The default cache on another directory: one that its
                // getter made would be on this one too.
                final other = _over(_disk(dir('other')));
                addTearDown(other.close);
                NetImage.defaultCache = other;
              }
              final signingOut = signOut(replaced);
              final closing = replaced.close();
              final current = onDisk(images);
              addTearDown(current.close);
              set(current);
              final load = NetImage.prefetch(_plain, mode: mode);
              await closing;
              await cleared(call, signingOut, images, current, load);
            });
          });
        }

        testWidgets('$name, never a default cache, $call, closed by the app '
            'as the call starts, then the default cache that '
            'NetImage.defaultCache makes on its directory: the sign-out clears '
            'that one too, which then gives no image that a run before stored '
            'there', (tester) async {
          await tester.runAsync(() async {
            final images = dir('images')..createSync();
            final before = _over(_disk(images));
            await before.get(Uri.parse(_url), headers: _ofA);
            await before.close();
            NetImage.configure(client: _client, cacheDirectory: images.path);
            final replaced = replacing(images);
            final signingOut = signOut(replaced);
            final closing = replaced.close();
            final current = NetImage.defaultCache;
            final load = NetImage.prefetch(_plain);
            await closing;
            await cleared(call, signingOut, images, current, load);
          });
        });

        testWidgets('$name, never a default cache, $call, closed by the app '
            'as the call starts, then a cache of the app\'s own on its '
            'directory that an image is first loaded through: the sign-out '
            'clears that one too, which then gives no image that a run before '
            'stored there', (tester) async {
          await tester.runAsync(() async {
            final images = dir('images')..createSync();
            final before = _over(_disk(images));
            await before.get(Uri.parse(_url), headers: _ofA);
            await before.close();
            final replaced = replacing(images);
            final signingOut = signOut(replaced);
            final closing = replaced.close();
            final current = onDisk(images);
            final load = NetImage.prefetch(_plain, cache: current);
            await closing;
            await cleared(call, signingOut, images, current, load);
          });
        });

        for (final (first, second, mode) in <(String, String, NetImageMode)>[
          (
            'NetImage.defaultCache',
            'NetImage.memoryCache',
            NetImageMode.memory,
          ),
          ('NetImage.memoryCache', 'NetImage.defaultCache', NetImageMode.disk),
        ]) {
          testWidgets('$name, as $first, $call, closed by the app as the call '
              'starts, then a new one on its directory as $second: the '
              'sign-out clears the new one too, which then gives no image that '
              'a run before stored there', (tester) async {
            await tester.runAsync(() async {
              final images = dir('images')..createSync();
              final before = _over(_disk(images));
              await before.get(Uri.parse(_url), headers: _ofA);
              await before.close();
              void set(String setter, NetCache cache) =>
                  setter == 'NetImage.defaultCache'
                  ? NetImage.defaultCache = cache
                  : NetImage.memoryCache = cache;
              final replaced = replacing(images);
              set(first, replaced);
              final signingOut = signOut(replaced);
              final closing = replaced.close();
              final current = onDisk(images);
              addTearDown(current.close);
              set(second, current);
              final load = NetImage.prefetch(_plain, mode: mode);
              await closing;
              await cleared(call, signingOut, images, current, load);
            });
          });
        }

        testWidgets('$name, $call, closed by the app as the call starts, then '
            'a new one on another directory: the sign-out does not ask the '
            'new one', (tester) async {
          await tester.runAsync(() async {
            final images = dir('images')..createSync();
            final elsewhere = dir('elsewhere')..createSync();
            final before = _over(_disk(elsewhere));
            await before.get(Uri.parse(_url), headers: _ofA);
            await before.close();
            final replaced = replacing(images);
            NetImage.defaultCache = replaced;
            final signingOut = signOut(replaced);
            final closing = replaced.close();
            final current = onDisk(elsewhere);
            addTearDown(current.close);
            NetImage.defaultCache = current;
            await closing;
            await signingOut;
            expect(NetImageGlobals.signOutsOfCache, isEmpty);
            expect(await _servesA(current), isTrue);
          });
        });

        testWidgets('$name, never a default cache, $call, closed by the app '
            'as the call starts, then the default cache that '
            'NetImage.defaultCache makes on another directory: the sign-out '
            'does not ask it', (tester) async {
          await tester.runAsync(() async {
            final images = dir('images')..createSync();
            final elsewhere = dir('elsewhere')..createSync();
            final before = _over(_disk(elsewhere));
            await before.get(Uri.parse(_url), headers: _ofA);
            await before.close();
            final replaced = replacing(images);
            // After `replacing`, which may configure the directory of its own
            // default store: a store keeps the directory that it had when it
            // was made.
            NetImage.configure(client: _client, cacheDirectory: elsewhere.path);
            final signingOut = signOut(replaced);
            final closing = replaced.close();
            final current = NetImage.defaultCache;
            await closing;
            await signingOut;
            expect(NetImageGlobals.signOutsOfCache, isEmpty);
            expect(await _servesA(current), isTrue);
          });
        });

        testWidgets('$name, never a default cache, $call, closed by the app '
            'as the call starts, then a cache of the app\'s own on another '
            'directory that an image is first loaded through: the sign-out '
            'does not ask it', (tester) async {
          await tester.runAsync(() async {
            final images = dir('images')..createSync();
            final elsewhere = dir('elsewhere')..createSync();
            final before = _over(_disk(elsewhere));
            await before.get(Uri.parse(_url), headers: _ofA);
            await before.close();
            final replaced = replacing(images);
            final signingOut = signOut(replaced);
            final closing = replaced.close();
            final current = onDisk(elsewhere);
            try {
              final load = NetImage.prefetch(_plain, cache: current);
              await closing;
              await signingOut;
              await load;
              expect(NetImageGlobals.signOutsOfCache, isEmpty);
              expect(await _servesA(current), isTrue);
            } finally {
              // Closed here: a tear-down runs outside runAsync, where a close
              // that waits for the files would wait until the time limit.
              await current.close();
            }
          });
        });

        testWidgets('$name, kept as on another directory, $call, closed by '
            'the app as the call starts, then a new one on its directory: the '
            'sign-out clears the new one too, which then gives no image that '
            'a run before stored there', (tester) async {
          await tester.runAsync(() async {
            final images = dir('images')..createSync();
            final before = _over(_disk(images));
            await before.get(Uri.parse(_url), headers: _ofA);
            await before.close();
            final replaced = replacing(images);
            NetImage.defaultCache = replaced;
            final other = _over(_disk(dir('other')));
            addTearDown(other.close);
            NetImage.defaultCache = other;
            final signingOut = signOut(replaced);
            final closing = replaced.close();
            final current = onDisk(images);
            addTearDown(current.close);
            NetImage.defaultCache = current;
            final load = NetImage.prefetch(_plain);
            await closing;
            await cleared(call, signingOut, images, current, load);
          });
        });

        testWidgets('$name, $call, then a new one on its directory, the one '
            'replaced set again (closed), and another new one there: the '
            'sign-out clears the last one too, which then gives no image that '
            'a run before stored there', (tester) async {
          await tester.runAsync(() async {
            final images = dir('images')..createSync();
            final before = _over(_disk(images));
            await before.get(Uri.parse(_url), headers: _ofA);
            await before.close();
            final replaced = replacing(images);
            NetImage.defaultCache = replaced;
            final signingOut = signOut(replaced);
            // It closes the one replaced.
            final first = onDisk(images);
            addTearDown(first.close);
            NetImage.defaultCache = first;
            expect(replaced.isClosed, isTrue);
            NetImage.defaultCache = replaced;
            final current = onDisk(images);
            addTearDown(current.close);
            NetImage.defaultCache = current;
            final load = NetImage.prefetch(_plain);
            await cleared(call, signingOut, images, current, load);
          });
        });
      }
    }

    // A directory whose resolved path has U+FFFD, as Windows gives for a
    // name that it cannot convert: the compare cannot tell it from another
    // such one, and keeps the cache replaced (see sameDiskDirectory).
    for (final (name, replacing) in <(String, NetCache Function(Directory))>[
      ('a disk store of the app', onDisk),
      (
        'the default store',
        (directory) {
          NetImage.configure(client: _client, cacheDirectory: directory.path);
          return NetImage.createCache();
        },
      ),
    ]) {
      for (final (call, signOut) in <(String, Future<void> Function(NetCache))>[
        (
          'NetImage.clearAuthorized(cache:)',
          (replaced) => NetImage.clearAuthorized(cache: replaced),
        ),
        (
          'NetImage.clearAll(cache:)',
          (replaced) => NetImage.clearAll(cache: replaced),
        ),
      ]) {
        testWidgets('$name, on a directory whose resolved path has U+FFFD, '
            '$call, then a new one on another such directory: the sign-out '
            'does not ask the new one', (tester) async {
          if (Platform.isWindows) return;
          await tester.runAsync(() async {
            final opened = <NetCache>[];
            try {
              final images = dir('im\u{FFFD}ages')..createSync();
              final elsewhere = dir('else\u{FFFD}where')..createSync();
              final before = _over(_disk(elsewhere));
              await before.get(Uri.parse(_url), headers: _ofA);
              await before.close();
              final replaced = replacing(images);
              opened.add(replaced);
              NetImage.defaultCache = replaced;
              final signingOut = signOut(replaced);
              final current = onDisk(elsewhere);
              opened.add(current);
              NetImage.defaultCache = current;
              await signingOut;
              expect(NetImageGlobals.signOutsOfCache, isEmpty);
              expect(await _servesA(current), isTrue);
            } finally {
              // Closed here: a tear-down runs outside runAsync, where a close
              // that waits for the files would wait until the time limit.
              for (final cache in opened.reversed) {
                await cache.close();
              }
            }
          });
        });
      }
    }

    testWidgets('a cache that is closed already is not asked: the sign-out '
        'logs no warning', (tester) async {
      final logs = <NetLogRecord>[];
      NetImage.configure(
        client: _client,
        logLevel: LogLevel.warning,
        onLog: logs.add,
      );
      await tester.runAsync(() async {
        // The default cache before: one that its getter made would not
        // find the directory of the app on the VM, and log that.
        final current = _over(_disk(dir('current')));
        addTearDown(current.close);
        NetImage.defaultCache = current;
        final closed = _over(_disk(dir('closed')));
        await closed.close();
        final signingOut = NetImage.clearAuthorized();
        NetImage.defaultCache = closed;
        await signingOut;
        expect(logs, isEmpty);
      });
    });

    testWidgets('a new default cache compares no directory with a sign-out '
        'that runs, when no cache of that sign-out is closed, nor with a '
        'closed cache that no sign-out runs with', (tester) async {
      await tester.runAsync(() async {
        final compared = <String>[];
        debugCanonicalFails = (path) {
          compared.add(path);
          return false;
        };
        addTearDown(() => debugCanonicalFails = null);
        final closed = _over(_disk(dir('closed')));
        NetImage.defaultCache = closed;
        await closed.close();
        final first = _over(_disk(dir('first')));
        addTearDown(first.close);
        NetImage.defaultCache = first;
        final open = _over(_disk(dir('open')));
        addTearDown(open.close);
        final signingOut = NetImage.clearAuthorized(cache: open);
        final second = _over(_disk(dir('second')));
        addTearDown(second.close);
        NetImage.memoryCache = second;
        await signingOut;
        expect(compared, isEmpty);
        expect(dir('first').existsSync(), isFalse);
        expect(dir('second').existsSync(), isFalse);
      });
    });

    testWidgets('a new default cache compares the directory of a cache kept '
        'open on another one only once, when no sign-out that runs has that '
        'cache', (tester) async {
      await tester.runAsync(() async {
        final compared = <String>[];
        debugCanonicalFails = (path) {
          compared.add(path);
          return false;
        };
        addTearDown(() => debugCanonicalFails = null);
        final kept = _over(_disk(dir('kept')));
        addTearDown(kept.close);
        NetImage.defaultCache = kept;
        final replaced = _over(_disk(dir('replaced')));
        addTearDown(replaced.close);
        NetImage.defaultCache = replaced;
        expect(NetImageGlobals.replacedCaches, [kept]);
        final own = _over(_disk(dir('own')));
        addTearDown(own.close);
        final signingOut = NetImage.clearAuthorized(cache: own);
        compared.clear();
        final current = _over(_disk(dir('current')));
        addTearDown(current.close);
        NetImage.defaultCache = current;
        await signingOut;
        // Once with each cache that it replaces or keeps, to tell whether
        // to close it.
        expect(
          compared..sort(),
          [
            dir('current').path,
            dir('current').path,
            dir('kept').path,
            dir('replaced').path,
          ]..sort(),
        );
      });
    });
  });

  group('a cache whose directory has another path since it opened:', () {
    final sep = Platform.pathSeparator;

    /// Replaces [replaced], which loaded an image of user A in [opened], by
    /// [current] after [move] changed where the path of [replaced] leads;
    /// expects [replaced] to be kept as on another directory, and cleared
    /// and closed by the next sign-out, so that a cache that opens [opened]
    /// later does not find what it stored.
    Future<void> keeps(
      NetCache replaced,
      Directory opened,
      void Function() move,
      NetCache Function() current,
    ) async {
      NetImage.defaultCache = replaced;
      expect(await NetImage.prefetch(_url, headers: _ofA), isTrue);
      move();
      final next = current();
      addTearDown(next.close);
      NetImage.defaultCache = next;
      // Another directory than the one that it opened: kept, not closed
      // without a clear.
      expect(replaced.isClosed, isFalse);
      expect(NetImageGlobals.replacedCaches, [replaced]);
      expect(await replaced.count(), 1);
      await NetImage.clearAuthorized();
      expect(replaced.isClosed, isTrue);
      expect(NetImageGlobals.replacedCaches, isEmpty);
      // The cache of the next start, on the directory that it opened.
      final later = _over(_disk(opened));
      addTearDown(later.close);
      expect(await _servesA(later), isFalse);
    }

    testWidgets('a link on the way that leads elsewhere now', (tester) async {
      if (Platform.isWindows) return;
      await tester.runAsync(() async {
        dir('a').createSync();
        dir('b').createSync();
        final link = Link(dir('alias').path)..createSync(dir('a').path);
        await keeps(
          _over(_disk(dir('alias'))),
          dir('a'),
          () => link.updateSync(dir('b').path),
          () => _over(_disk(dir('alias'))),
        );
      });
    });

    testWidgets('the default store, with a link on the way that leads '
        'elsewhere now', (tester) async {
      if (Platform.isWindows) return;
      await tester.runAsync(() async {
        dir('a').createSync();
        dir('b').createSync();
        final link = Link(dir('alias').path)..createSync(dir('a').path);
        NetImage.configure(client: _client, cacheDirectory: dir('alias').path);
        await keeps(
          NetImage.createCache(),
          dir('a'),
          () => link.updateSync(dir('b').path),
          () => _over(_disk(dir('alias'))),
        );
      });
    });

    testWidgets('a relative path, and the current directory changed', (
      tester,
    ) async {
      await tester.runAsync(() async {
        final before = Directory.current;
        addTearDown(() => Directory.current = before);
        dir('one').createSync();
        dir('two').createSync();
        Directory.current = dir('one');
        await keeps(
          _over(_disk(Directory('images'))),
          Directory('${dir('one').path}${sep}images'),
          () => Directory.current = dir('two'),
          () => _over(_disk(Directory('images'))),
        );
      });
    });

    testWidgets('a link on the way that leads elsewhere now, and the new '
        'one on the directory that the link led to when it opened: kept, '
        'as its path leads elsewhere now', (tester) async {
      if (Platform.isWindows) return;
      await tester.runAsync(() async {
        dir('a').createSync();
        dir('b').createSync();
        final link = Link(dir('alias').path)..createSync(dir('a').path);
        final replaced = _over(_disk(dir('alias')));
        NetImage.defaultCache = replaced;
        expect(await NetImage.prefetch(_url, headers: _ofA), isTrue);
        link.updateSync(dir('b').path);
        // Stored after the change: in the directory that it opened.
        for (var i = 0; i < 2; i++) {
          await NetImage.prefetch(_plain, headers: _ofA);
          await replaced.flush();
        }
        expect(dir('b').listSync(), isEmpty);
        final next = _over(_disk(dir('a')));
        addTearDown(next.close);
        NetImage.defaultCache = next;
        expect(replaced.isClosed, isFalse);
        expect(NetImageGlobals.replacedCaches, [replaced]);
        await NetImage.clearAuthorized();
        expect(replaced.isClosed, isTrue);
        expect(NetImageGlobals.replacedCaches, isEmpty);
        await next.close();
        // The caches of the next start, through the link and on a.
        for (final directory in [dir('alias'), dir('a')]) {
          final later = _over(_disk(directory));
          addTearDown(later.close);
          expect(await _servesA(later), isFalse);
          expect(await _servesA(later, _plain), isFalse);
        }
      });
    });

    /// A copy of what [directory] holds on disk now: what an app that ends
    /// now leaves for its next start.
    Directory endsNow(Directory directory) {
      final copy = dir('ended');
      for (final item in directory.listSync(recursive: true)) {
        if (item is! File || item.uri.pathSegments.last == 'lock') continue;
        final target = File(
          '${copy.path}${item.path.substring(directory.path.length)}',
        );
        target.parent.createSync(recursive: true);
        item.copySync(target.path);
      }
      return copy;
    }

    for (final how in ['a link on the way', 'a relative path']) {
      for (final writes in [0, 2]) {
        for (final method in ['clearAuthorized', 'clearAll']) {
          testWidgets('$how that leads elsewhere now, $writes writes since, '
              'and the new one on the directory that it opened, which the '
              'app does not close: $method leaves nothing of the user there '
              'for the next start, and nothing elsewhere', (tester) async {
            final link = how == 'a link on the way';
            if (link && Platform.isWindows) return;
            await tester.runAsync(() async {
              final before = Directory.current;
              addTearDown(() => Directory.current = before);
              final Directory opened;
              final Directory elsewhere;
              final NetCache replaced;
              final void Function() move;
              if (link) {
                opened = dir('a')..createSync();
                elsewhere = dir('b')..createSync();
                final alias = Link(dir('alias').path)..createSync(opened.path);
                replaced = _over(_disk(dir('alias')));
                move = () => alias.updateSync(elsewhere.path);
              } else {
                dir('one').createSync();
                dir('two').createSync();
                Directory.current = dir('one');
                opened = Directory('${dir('one').path}${sep}images');
                elsewhere = Directory('${dir('two').path}${sep}images');
                replaced = _over(_disk(Directory('images')));
                move = () => Directory.current = dir('two');
              }
              addTearDown(replaced.close);
              NetImage.defaultCache = replaced;
              expect(await NetImage.prefetch(_url, headers: _ofA), isTrue);
              await replaced.flush();
              move();
              for (var i = 0; i < writes; i++) {
                await NetImage.prefetch(_plain, headers: _ofA);
                await replaced.flush();
              }
              final next = _over(
                DiskStore(
                  opened,
                  maxBytes: 1 << 20,
                  fallbackToMemory: true,
                  logLevel: LogLevel.none,
                ),
              );
              addTearDown(next.close);
              NetImage.defaultCache = next;
              expect(NetImageGlobals.replacedCaches, [replaced]);
              await (method == 'clearAuthorized'
                  ? NetImage.clearAuthorized()
                  : NetImage.clearAll());
              expect(replaced.isClosed, isTrue);
              expect(next.isClosed, isFalse);
              final later = _over(_disk(endsNow(opened)));
              addTearDown(later.close);
              expect(await _servesA(later), isFalse);
              expect(await _servesA(later, _plain), isFalse);
              expect(
                !elsewhere.existsSync() || elsewhere.listSync().isEmpty,
                isTrue,
              );
            });
          });
        }
      }
    }

    testWidgets('a link that leads elsewhere, then back, and the new one on '
        'the directory that it opened: nothing of the user is in the other '
        'directory after the sign-out', (tester) async {
      if (Platform.isWindows) return;
      await tester.runAsync(() async {
        dir('a').createSync();
        dir('b').createSync();
        final link = Link(dir('alias').path)..createSync(dir('a').path);
        final replaced = _over(_disk(dir('alias')));
        addTearDown(replaced.close);
        NetImage.defaultCache = replaced;
        expect(await NetImage.prefetch(_url, headers: _ofA), isTrue);
        await replaced.flush();
        link.updateSync(dir('b').path);
        for (var i = 0; i < 2; i++) {
          await NetImage.prefetch(_plain, headers: _ofA);
          await replaced.flush();
        }
        link.updateSync(dir('a').path);
        final next = _over(_disk(dir('a')));
        addTearDown(next.close);
        NetImage.defaultCache = next;
        // The same directory as the one that it opened, and as the one
        // where its path leads now.
        expect(replaced.isClosed, isTrue);
        expect(NetImageGlobals.replacedCaches, isEmpty);
        await NetImage.clearAuthorized();
        final inB = dir('b').listSync();
        await next.close();
        for (final directory in [dir('b'), dir('a')]) {
          final later = _over(_disk(directory));
          addTearDown(later.close);
          expect(await _servesA(later), isFalse);
          expect(await _servesA(later, _plain), isFalse);
          await later.close();
        }
        expect(inB, isEmpty);
      });
    });

    testWidgets('one that has not opened its directory yet: its path is '
        'resolved at the replacement, as before', (tester) async {
      if (Platform.isWindows) return;
      await tester.runAsync(() async {
        dir('a').createSync();
        dir('b').createSync();
        final link = Link(dir('alias').path)..createSync(dir('a').path);
        final replaced = _over(_disk(dir('alias')));
        NetImage.defaultCache = replaced;
        link.updateSync(dir('b').path);
        final current = _over(_disk(dir('b')));
        addTearDown(current.close);
        NetImage.defaultCache = current;
        // Where its path leads now: the directory of the new one, which
        // the new one can use.
        expect(replaced.isClosed, isTrue);
        expect(NetImageGlobals.replacedCaches, isEmpty);
        expect(await current.count(), 0);
        expect(await NetImage.isDiskAvailable(), isTrue);
      });
    });
  });

  group('a cache that is not in memory, replaced as NetImage.memoryCache:', () {
    Future<bool> loadsA() =>
        NetImage.prefetch(_url, headers: _ofA, mode: NetImageMode.memory);

    for (final how in ['clearAuthorized', 'clearAll']) {
      testWidgets('$how: it is kept, used for no image, and cleared by the '
          'next sign-out, then closed: a cache that opens its directory '
          'later does not find what it stored', (tester) async {
        await tester.runAsync(() async {
          final replaced = _over(_disk(dir('x')));
          NetImage.memoryCache = replaced;
          expect(await loadsA(), isTrue);
          final current = _over(MemoryStore(maxBytes: 1 << 20));
          addTearDown(current.close);
          NetImage.memoryCache = current;
          expect(replaced.isClosed, isFalse);
          expect(NetImageGlobals.replacedCaches, [replaced]);
          expect(
            await NetImage.prefetch(_plain, mode: NetImageMode.memory),
            isTrue,
          );
          expect(await replaced.count(), 1);
          await (how == 'clearAuthorized'
              ? NetImage.clearAuthorized()
              : NetImage.clearAll());
          expect(replaced.isClosed, isTrue);
          expect(NetImageGlobals.replacedCaches, isEmpty);
          // The cache of the next start, on the directory of before.
          final next = _over(_disk(dir('x')));
          addTearDown(next.close);
          expect(await _servesA(next), isFalse);
        });
      });
    }

    testWidgets('one with the default store (made by NetImage.createCache) '
        'is kept, and cleared by the next sign-out, then closed: a cache '
        'that opens its directory later does not find what it stored', (
      tester,
    ) async {
      await tester.runAsync(() async {
        NetImage.configure(client: _client, cacheDirectory: dir('x').path);
        final replaced = NetImage.createCache();
        NetImage.memoryCache = replaced;
        expect(await loadsA(), isTrue);
        final current = _over(MemoryStore(maxBytes: 1 << 20));
        addTearDown(current.close);
        NetImage.memoryCache = current;
        expect(replaced.isClosed, isFalse);
        expect(NetImageGlobals.replacedCaches, [replaced]);
        await NetImage.clearAuthorized();
        expect(replaced.isClosed, isTrue);
        expect(NetImageGlobals.replacedCaches, isEmpty);
        // The cache of the next start, on the directory of before.
        final next = _over(_disk(dir('x')));
        addTearDown(next.close);
        expect(await _servesA(next), isFalse);
      });
    });

    testWidgets('a store of the app\'s own (one that keeps its entries in '
        'memory too) is kept and cleared by the next sign-out', (tester) async {
      await tester.runAsync(() async {
        final store = _FailingStore()..failing = false;
        final replaced = _over(store);
        NetImage.memoryCache = replaced;
        expect(await loadsA(), isTrue);
        NetImage.memoryCache = _over(MemoryStore(maxBytes: 1 << 20));
        expect(NetImageGlobals.replacedCaches, [replaced]);
        await NetImage.clearAuthorized();
        expect(replaced.isClosed, isTrue);
        expect(await store.inner.entries(), isEmpty);
      });
    });

    testWidgets('a new one on its directory closes it at once: the new one '
        'has the directory, and its clears remove what the one before '
        'stored there', (tester) async {
      await tester.runAsync(() async {
        final replaced = _over(_disk(dir('x')));
        NetImage.memoryCache = replaced;
        expect(await loadsA(), isTrue);
        final current = _over(_disk(dir('x')));
        addTearDown(current.close);
        NetImage.memoryCache = current;
        expect(replaced.isClosed, isTrue);
        expect(NetImageGlobals.replacedCaches, isEmpty);
        await replaced.close();
        expect(
          await NetImage.prefetch(_plain, mode: NetImageMode.memory),
          isTrue,
        );
        expect(await current.count(), 2);
        await NetImage.clearAuthorized();
        expect(await _servesA(current), isFalse);
      });
    });

    for (final first in ['memoryCache', 'defaultCache']) {
      final then = first == 'memoryCache' ? 'defaultCache' : 'memoryCache';
      testWidgets('one replaced as NetImage.$first is closed at once by a '
          'new NetImage.$then on its directory', (tester) async {
        await tester.runAsync(() async {
          final replaced = _over(_disk(dir('x')));
          final other = _over(MemoryStore(maxBytes: 1 << 20));
          addTearDown(other.close);
          if (first == 'memoryCache') {
            NetImage.memoryCache = replaced;
            NetImage.memoryCache = other;
          } else {
            NetImage.defaultCache = replaced;
            NetImage.defaultCache = other;
          }
          expect(NetImageGlobals.replacedCaches, [replaced]);
          final current = _over(_disk(dir('x')));
          addTearDown(current.close);
          if (then == 'memoryCache') {
            NetImage.memoryCache = current;
          } else {
            NetImage.defaultCache = current;
          }
          expect(replaced.isClosed, isTrue);
          expect(NetImageGlobals.replacedCaches, isEmpty);
        });
      });
    }

    for (final again in ['memoryCache', 'defaultCache']) {
      testWidgets('one that is set again as NetImage.$again before a '
          'sign-out is no longer kept: it is used, and the sign-out clears '
          'it and leaves it open', (tester) async {
        await tester.runAsync(() async {
          final replaced = _over(_disk(dir('x')));
          addTearDown(replaced.close);
          NetImage.memoryCache = replaced;
          expect(await loadsA(), isTrue);
          final other = _over(MemoryStore(maxBytes: 1 << 20));
          addTearDown(other.close);
          NetImage.memoryCache = other;
          if (again == 'memoryCache') {
            NetImage.memoryCache = replaced;
          } else {
            NetImage.defaultCache = replaced;
          }
          expect(NetImageGlobals.replacedCaches, isEmpty);
          await NetImage.clearAuthorized();
          expect(replaced.isClosed, isFalse);
          expect(await _servesA(replaced), isFalse);
          expect(
            await NetImage.prefetch(
              _plain,
              mode: again == 'memoryCache'
                  ? NetImageMode.memory
                  : NetImageMode.disk,
            ),
            isTrue,
          );
          expect(await replaced.count(), 1);
        });
      });
    }

    testWidgets('one that is the default cache too is not kept: it stays '
        'open and in use as the default cache', (tester) async {
      await tester.runAsync(() async {
        final both = _over(_disk(dir('x')));
        addTearDown(both.close);
        NetImage.defaultCache = both;
        NetImage.memoryCache = both;
        expect(await loadsA(), isTrue);
        final other = _over(MemoryStore(maxBytes: 1 << 20));
        addTearDown(other.close);
        NetImage.memoryCache = other;
        expect(NetImageGlobals.replacedCaches, isEmpty);
        await NetImage.clearAuthorized();
        expect(both.isClosed, isFalse);
        expect(await _servesA(both), isFalse);
        expect(await NetImage.prefetch(_plain), isTrue);
      });
    });

    testWidgets('one that was the default cache too, and that '
        'NetImage.defaultCache replaced before, is kept once', (tester) async {
      await tester.runAsync(() async {
        final both = _over(_disk(dir('x')));
        NetImage.defaultCache = both;
        NetImage.memoryCache = both;
        final other = _over(MemoryStore(maxBytes: 1 << 20));
        addTearDown(other.close);
        NetImage.defaultCache = other;
        final memory = _over(MemoryStore(maxBytes: 1 << 20));
        addTearDown(memory.close);
        NetImage.memoryCache = memory;
        expect(NetImageGlobals.replacedCaches, [both]);
        await NetImage.clearAuthorized();
        expect(both.isClosed, isTrue);
      });
    });

    testWidgets('one that images were loaded through as a cache of the '
        'app\'s own is cleared by the sign-out and left open', (tester) async {
      await tester.runAsync(() async {
        final replaced = _over(_disk(dir('x')));
        addTearDown(replaced.close);
        NetImage.memoryCache = replaced;
        expect(await loadsA(), isTrue);
        final other = _over(MemoryStore(maxBytes: 1 << 20));
        addTearDown(other.close);
        NetImage.memoryCache = other;
        expect(await NetImage.prefetch(_plain, cache: replaced), isTrue);
        await NetImage.clearAuthorized();
        expect(replaced.isClosed, isFalse);
        expect(await _servesA(replaced), isFalse);
      });
    });

    testWidgets('a memory cache that it replaces is let go, as before: it is '
        'not kept for a sign-out', (tester) async {
      await tester.runAsync(() async {
        final replaced = _over(MemoryStore(maxBytes: 1 << 20));
        addTearDown(replaced.close);
        NetImage.memoryCache = replaced;
        expect(await loadsA(), isTrue);
        final other = _over(MemoryStore(maxBytes: 1 << 20));
        addTearDown(other.close);
        NetImage.memoryCache = other;
        expect(NetImageGlobals.replacedCaches, isEmpty);
        await NetImage.clearAuthorized();
        expect(replaced.isClosed, isFalse);
      });
    });
  });
}
