// A read of a body file that is let go before its end closes its file a
// moment later (later still where closing a file takes longer): flush and
// close wait for that, within a limit, so that the file of an entry
// removed meanwhile is gone when they return.
@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:net_cache/io.dart';
import 'package:net_cache/net_cache.dart';
import 'package:net_cache/testing.dart';
import 'package:test/test.dart';

import 'continue_downloads.dart';

final _t0 = DateTime.utc(2026);

const _size = 2 << 20;

CacheEntry _entry(String id) => CacheEntry(
  id: id,
  key: 'https://example.com/$id',
  url: Uri.parse('https://example.com/$id'),
  statusCode: 200,
  headers: const {},
  requestTime: _t0,
  responseTime: _t0,
  storedAt: _t0,
  lastAccessedAt: _t0,
  size: _size,
  digest: '0000000000000001',
);

void main() {
  late Directory root;
  late List<NetLogRecord> logs;

  setUp(() async {
    // Resolved, as a DiskStore takes it for the paths of its files (on
    // macOS the temporary directory is behind a link).
    root = Directory(
      (await Directory.systemTemp.createTemp('net_cache_let_go'))
          .resolveSymbolicLinksSync(),
    );
    logs = [];
  });

  tearDown(() async {
    DiskStore.debugBeforeReadClose = null;
    try {
      await root.delete(recursive: true);
    } on FileSystemException {
      // Already gone.
    }
  });

  DiskStore store({StoreCipher? cipher}) => DiskStore(
    Directory('${root.path}${Platform.pathSeparator}cache'),
    maxBytes: 64 << 20,
    flushDelay: const Duration(hours: 1),
    cipher: cipher,
    onLog: logs.add,
  );

  Future<CacheEntry> put(DiskStore s, String id) async {
    final writer = await s.openWrite(_entry(id));
    writer.add(Uint8List(_size));
    return writer.commit(_entry(id));
  }

  /// Starts a read of the body of [entry], and returns its subscription
  /// once the first bytes arrived.
  Future<StreamSubscription<List<int>>> startRead(
    DiskStore s,
    CacheEntry entry,
  ) async {
    final stored = await s.openRead(entry);
    final first = Completer<void>();
    final subscription = stored!.body.listen((_) {
      if (!first.isCompleted) first.complete();
    });
    await first.future;
    return subscription;
  }

  /// Holds each read that closes its file until [release] is called.
  ({void Function() release}) holdClosing() {
    final gate = Completer<void>();
    DiskStore.debugBeforeReadClose = (_) => gate.future;
    return (
      release: () {
        if (!gate.isCompleted) gate.complete();
      },
    );
  }

  Iterable<String> warnings() =>
      logs.where((r) => r.level == LogLevel.warning).map((r) => r.message);

  Future<void> waitUntilGone(File file) async {
    final watch = Stopwatch()..start();
    while (file.existsSync() && watch.elapsed < const Duration(seconds: 10)) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
  }

  /// Waits until no read of [s] waits for a file slot, and checks that
  /// none still has its request recorded.
  Future<void> slotRequestsEnd(DiskStore s) async {
    final watch = Stopwatch()..start();
    while (!s.debugState.endsWith('slot requests of reads 0') &&
        watch.elapsed < const Duration(seconds: 5)) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(s.debugState, endsWith('slot requests of reads 0'));
  }

  /// Calls [call] ('flush', 'clear' or 'close') on [s].
  Future<void> calling(DiskStore s, String call) => switch (call) {
    'flush' => s.flush(),
    'clear' => s.clear(),
    _ => s.close(),
  };

  for (final (call, encrypted) in [
    ('flush', false),
    ('clear', false),
    ('close', false),
    ('flush', true),
    ('close', true),
  ]) {
    test('$call waits for a read that was let go to close its file, and '
        'the file of the entry removed meanwhile is gone when it returns'
        '${encrypted ? ' (encrypted body)' : ''}', () async {
      final s = store(
        cipher: encrypted ? InsecureTestCipher(frameBytes: 1024) : null,
      );
      final entry = await put(s, 'a');
      final file = s.fileOf(entry)!;
      final hold = holdClosing();
      final reading = await startRead(s, entry);
      reading.pause();
      // (A clear removes it itself.)
      if (call != 'clear') await s.remove(entry.id);
      expect(file.existsSync(), isTrue, reason: 'the read still uses it');
      // Let go right after its next bytes, while it reads the bytes after
      // them (where a decryption hears of the cancel at its next chunk,
      // not before), and the call follows at once.
      final next = Completer<void>();
      reading
        ..onData((_) {
          if (!next.isCompleted) next.complete();
        })
        ..resume();
      await next.future;
      unawaited(reading.cancel());
      final timer = Timer(const Duration(milliseconds: 300), hold.release);
      addTearDown(timer.cancel);
      await calling(s, call);
      expect(file.existsSync(), isFalse);
      expect(s.debugFilesInUse, 0, reason: 'the read gave the file back');
      expect(warnings(), isEmpty);
      if (call != 'close') await s.close();
    });
  }

  test('close waits for an encrypted read that was let go before its first '
      'bytes', () async {
    final s = store(cipher: InsecureTestCipher(frameBytes: 1024));
    final entry = await put(s, 'a');
    final file = s.fileOf(entry)!;
    final hold = holdClosing();
    final stored = await s.openRead(entry);
    await s.remove(entry.id);
    final timer = Timer(const Duration(milliseconds: 300), hold.release);
    addTearDown(timer.cancel);
    unawaited(stored!.body.listen(null).cancel());
    await s.close();
    expect(file.existsSync(), isFalse);
    expect(s.debugFilesInUse, 0, reason: 'the read gave the file back');
    expect(warnings(), isEmpty);
  });

  for (final (call, encrypted) in [
    ('flush', false),
    ('clear', false),
    ('close', false),
    ('flush', true),
  ]) {
    test('$call waits 1 s at most for a read that was let go, with a '
        'warning${encrypted ? ' (encrypted body)' : ''}', () async {
      final s = store(
        cipher: encrypted ? InsecureTestCipher(frameBytes: 1024) : null,
      );
      final entry = await put(s, 'a');
      final file = s.fileOf(entry)!;
      final hold = holdClosing();
      addTearDown(hold.release);
      final reading = await startRead(s, entry);
      unawaited(reading.cancel());
      if (call != 'clear') await s.remove(entry.id);
      final watch = Stopwatch()..start();
      await calling(s, call);
      expect(watch.elapsed, greaterThanOrEqualTo(const Duration(seconds: 1)));
      expect(watch.elapsed, lessThan(const Duration(seconds: 5)));
      final String then;
      if (call != 'close') {
        then = 'goes when the read ends, or when the store is opened next';
      } else if (Platform.isWindows) {
        then = 'stays until the store is opened next';
      } else {
        then = 'is deleted all the same, unless something else still uses';
      }
      // One read, also where the cancel reached it twice (a decryption).
      expect(warnings(), [
        allOf(
          contains(
            '$call did not wait longer than 1 s for the end of 1 read that '
            'was let go: ',
          ),
          contains(then),
        ),
      ]);
      if (call != 'close') {
        // Kept while the read still uses it, and deleted once it does
        // not.
        expect(file.existsSync(), isTrue);
        hold.release();
        await waitUntilGone(file);
        expect(file.existsSync(), isFalse);
        await s.close();
      } else if (!Platform.isWindows) {
        // Where a file that is open can be deleted, it is deleted as the
        // store closes, which waits for the read no longer.
        expect(file.existsSync(), isFalse);
      }
    });
  }

  test('a flush writes and syncs the index before it waits for a read that '
      'was let go', () async {
    final s = store();
    final entry = await put(s, 'a');
    await s.flush();
    final hold = holdClosing();
    addTearDown(hold.release);
    final reading = await startRead(s, entry);
    unawaited(reading.cancel());
    await s.remove(entry.id);
    // The warnings logged when the index is synced: none yet.
    final atSync = <int>[];
    DiskStore.debugBeforeFileOperation = (operation, path) async {
      if (operation == 'sync') atSync.add(warnings().length);
    };
    addTearDown(() => DiskStore.debugBeforeFileOperation = null);
    final watch = Stopwatch()..start();
    await s.flush();
    expect(watch.elapsed, greaterThanOrEqualTo(const Duration(seconds: 1)));
    expect(atSync, [0]);
    expect(warnings(), [contains('flush did not wait longer than 1 s')]);
    hold.release();
    await s.close();
  });

  test('a sign-out whose flush waits for a read that was let go lets its '
      'mark go, also when a response is stored during that wait', () async {
    final s = store();
    final entry = await put(s, 'a');
    await s.flush();
    final hold = holdClosing();
    addTearDown(hold.release);
    final reading = await startRead(s, entry);
    unawaited(reading.cancel());
    await s.beforeClear(CacheClearScope.authorized);
    final mark = File(
      '${root.path}${Platform.pathSeparator}cache'
      '${Platform.pathSeparator}pending-clear',
    );
    expect(mark.existsSync(), isTrue);
    await s.remove(entry.id);
    final flushing = s.flush();
    // Within the wait: the index is written and synced by now.
    await Future<void>.delayed(const Duration(milliseconds: 300));
    await put(s, 'b');
    hold.release();
    await flushing;
    await s.clearsDone();
    expect(mark.existsSync(), isFalse);
    await s.close();
  });

  test('a flush of a store that moved to memory waits for a read that was '
      'let go, and deletes the file of the store that it used', () async {
    final s = store();
    final entry = await put(s, 'a');
    await s.flush();
    final file = s.fileOf(entry)!;
    final hold = holdClosing();
    addTearDown(hold.release);
    final reading = await startRead(s, entry);
    unawaited(reading.cancel());
    // The store deletes the files that it wrote there, once no read uses
    // them.
    await s.debugTakenByAnotherStore();
    expect(file.existsSync(), isTrue);
    unawaited(
      Future<void>.delayed(const Duration(milliseconds: 300), hold.release),
    );
    await s.flush();
    expect(file.existsSync(), isFalse);
    await s.close();
  });

  test('close leaves the file of an entry that was not removed, also when '
      'a read of it that was let go did not end', () async {
    var s = store();
    final entry = await put(s, 'a');
    final hold = holdClosing();
    addTearDown(hold.release);
    final reading = await startRead(s, entry);
    unawaited(reading.cancel());
    await s.close();
    hold.release();
    DiskStore.debugBeforeReadClose = null;
    s = store();
    final stored = await s.openRead((await s.entries()).single);
    expect(await stored!.body.fold<int>(0, (n, c) => n + c.length), _size);
    await s.close();
  });

  test(
    'a decryption that fails before it reads the file holds no flush',
    () async {
      final s = store(cipher: _DecryptFails());
      final entry = await put(s, 'a');
      final stored = await s.openRead(entry);
      await stored!.body.drain<void>().then((_) {}, onError: (Object _) {});
      final watch = Stopwatch()..start();
      await s.flush();
      await s.flush();
      expect(watch.elapsed, lessThan(const Duration(milliseconds: 900)));
      expect(warnings().where((m) => m.contains('did not wait')), isEmpty);
      await s.close();
    },
  );

  test('a flush does not wait for a read that goes on', () async {
    final s = store();
    final entry = await put(s, 'a');
    final file = s.fileOf(entry)!;
    holdClosing();
    final reading = await startRead(s, entry);
    reading.pause();
    await s.remove(entry.id);
    final watch = Stopwatch()..start();
    await s.flush();
    expect(watch.elapsed, lessThan(const Duration(milliseconds: 500)));
    expect(file.existsSync(), isTrue, reason: 'the read still uses it');
    expect(warnings(), isEmpty);
    DiskStore.debugBeforeReadClose = null;
    await reading.cancel();
    await waitUntilGone(file);
    expect(file.existsSync(), isFalse);
    await s.close();
  });

  test('close leaves the file of a read that was let go when something '
      'else holds the file too', () async {
    final s = store();
    final entry = await put(s, 'a');
    final file = s.fileOf(entry)!;
    final hold = holdClosing();
    addTearDown(hold.release);
    final held = s.holdFile(file);
    addTearDown(held);
    final reading = await startRead(s, entry);
    unawaited(reading.cancel());
    await s.remove(entry.id);
    await s.close();
    expect(file.existsSync(), isTrue);
  });

  for (final encrypted in [false, true]) {
    test(
      'a read let go while it waits for a file slot holds no flush'
      '${encrypted ? ' (encrypted body: it gives its file back once it '
                'has a slot)' : ', and gives its file back at once'}',
      () async {
        final s = DiskStore(
          Directory('${root.path}${Platform.pathSeparator}cache'),
          maxBytes: 64 << 20,
          flushDelay: const Duration(hours: 1),
          maxOpenFiles: 1,
          cipher: encrypted ? InsecureTestCipher(frameBytes: 1024) : null,
          onLog: logs.add,
        );
        final a = await put(s, 'a');
        final b = await put(s, 'b');
        final fileB = s.fileOf(b)!;
        // Holds the one slot.
        final first = await startRead(s, a);
        first.pause();
        final stored = await s.openRead(b);
        final waiting = stored!.body.listen(null);
        await Future<void>.delayed(const Duration(milliseconds: 20));
        unawaited(waiting.cancel());
        await s.remove(b.id);
        final watch = Stopwatch()..start();
        await s.flush();
        expect(watch.elapsed, lessThan(const Duration(milliseconds: 900)));
        expect(warnings().where((m) => m.contains('did not wait')), isEmpty);
        if (encrypted) {
          // The decryption hears of the cancel once the read has bytes:
          // kept until a slot is free.
          expect(fileB.existsSync(), isTrue);
          await first.cancel();
          await waitUntilGone(fileB);
        } else {
          expect(s.debugFilesInUse, 1, reason: 'the read that goes on');
          await first.cancel();
        }
        expect(fileB.existsSync(), isFalse);
        await slotRequestsEnd(s);
        await s.close();
      },
    );
  }

  test('the cancel of an encrypted body that waited for a file slot ends '
      'without an error when its file went meanwhile', () async {
    final s = DiskStore(
      Directory('${root.path}${Platform.pathSeparator}cache'),
      maxBytes: 64 << 20,
      flushDelay: const Duration(hours: 1),
      maxOpenFiles: 1,
      cipher: InsecureTestCipher(frameBytes: 1024),
      onLog: logs.add,
    );
    final a = await put(s, 'a');
    final b = await put(s, 'b');
    final fileB = s.fileOf(b)!;
    final first = await startRead(s, a);
    first.pause();
    final stored = await s.openRead(b);
    final waiting = stored!.body.listen(null);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    final cancelling = waiting.cancel();
    await s.remove(b.id);
    await s.close();
    if (!Platform.isWindows) {
      // Deleted as the store closed (see close).
      expect(fileB.existsSync(), isFalse);
    }
    await first.cancel();
    // The read then has a slot, and finds no file.
    await expectLater(cancelling, completes);
  });

  for (final memory in [false, true]) {
    test('a sign-out deletes at once the file of an authorized response '
        'whose reader left while its read waited for a file slot'
        '${memory ? ', with the memory layer' : ''}', () async {
      final client = MockClient(
        (request) async => http.Response.bytes(
          Uint8List(_size),
          200,
          headers: {'cache-control': 'max-age=3600'},
          request: request,
        ),
      );
      final directory = Directory('${root.path}${Platform.pathSeparator}cache');
      DiskStore open() => DiskStore(
        directory,
        maxBytes: 64 << 20,
        flushDelay: const Duration(hours: 1),
        maxOpenFiles: 1,
        onLog: logs.add,
      );
      final public = Uri.parse('https://example.com/public');
      final private = Uri.parse('https://example.com/private');
      http.Request authorized() =>
          http.Request('GET', private)..headers['authorization'] = 'Bearer one';
      // Stored by an earlier cache, so that both bodies are read from disk
      // (the memory layer keeps those of up to 4 MB once read).
      final earlier = NetCache(
        store: open(),
        client: client,
        memoryMaxBytes: 0,
        logLevel: LogLevel.none,
      );
      await (await earlier.send(http.Request('GET', public))).stream
          .drain<void>();
      await (await earlier.send(authorized())).stream.drain<void>();
      await earlier.close();
      final store = open();
      final cache = memory
          ? NetCache(store: store, client: client, logLevel: LogLevel.none)
          : NetCache(
              store: store,
              client: client,
              memoryMaxBytes: 0,
              logLevel: LogLevel.none,
            );
      addTearDown(cache.close);
      final file = store.fileOf(
        (await store.entries()).singleWhere((e) => e.url == private),
      )!;
      // A reader of the public response holds the one slot.
      final first = await cache.send(http.Request('GET', public));
      expect(first.cacheInfo.source, CacheSource.cache);
      final firstBytes = Completer<void>();
      final reading = first.stream.listen((_) {
        if (!firstBytes.isCompleted) firstBytes.complete();
      });
      await firstBytes.future;
      reading.pause();
      final second = await cache.send(authorized());
      expect(second.cacheInfo.source, CacheSource.cache);
      final waiting = second.stream.listen(null);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final cancelled = waiting.cancel();
      final watch = Stopwatch()..start();
      await cache.clearAuthorized();
      expect(watch.elapsed, lessThan(const Duration(milliseconds: 900)));
      expect(file.existsSync(), isFalse);
      await reading.cancel();
      await cancelled;
      // The read that waited has its slot a moment later, and ends.
      await slotRequestsEnd(store);
    });
  }

  for (final how in ['its reader left in the step it listened', 'getFile']) {
    test('a sign-out deletes at once the file of an authorized response '
        'read from disk through the memory layer, after $how', () async {
      final client = MockClient(
        (request) async => http.Response.bytes(
          Uint8List(_size),
          200,
          headers: {'cache-control': 'max-age=3600'},
          request: request,
        ),
      );
      final directory = Directory('${root.path}${Platform.pathSeparator}cache');
      DiskStore open() => DiskStore(
        directory,
        maxBytes: 64 << 20,
        flushDelay: const Duration(hours: 1),
        onLog: logs.add,
      );
      final private = Uri.parse('https://example.com/private');
      const signedIn = {'authorization': 'Bearer one'};
      // Stored by an earlier cache with no memory layer, so that the body
      // is read from disk.
      final earlier = NetCache(
        store: open(),
        client: client,
        memoryMaxBytes: 0,
        logLevel: LogLevel.none,
      );
      await (await earlier.send(
        http.Request('GET', private)..headers.addAll(signedIn),
      )).stream.drain<void>();
      await earlier.close();
      final store = open();
      final cache = NetCache(
        store: store,
        client: client,
        logLevel: LogLevel.none,
      );
      addTearDown(cache.close);
      final file = store.fileOf((await store.entries()).single)!;
      if (how == 'getFile') {
        final got = await cache.getFile(private, headers: signedIn);
        expect(got.info.source, CacheSource.cache);
      } else {
        final response = await cache.send(
          http.Request('GET', private)..headers.addAll(signedIn),
        );
        expect(response.cacheInfo.source, CacheSource.cache);
        unawaited(response.stream.listen(null).cancel());
      }
      await cache.clearAuthorized();
      expect(file.existsSync(), isFalse);
      expect(store.debugFilesInUse, 0, reason: store.debugState);
    });
  }

  test(
    'a sign-out deletes at once the part of an authorized download whose '
    'continuation was let go while its read waited for a file slot',
    () async {
      continueDownloads();
      const mb = 1 << 20;
      const headers = {
        'cache-control': 'max-age=3600',
        'etag': '"1"',
        'accept-ranges': 'bytes',
      };
      final public = Uri.parse('https://example.com/public');
      final private = Uri.parse('https://example.com/private');
      // A download of 2 MB that stops after 1 MB, then its rest.
      final first = StreamController<List<int>>();
      final rest = StreamController<List<int>>();
      addTearDown(() => unawaited(rest.close()));
      var requests = 0;
      final client = MockClient.streaming((request, _) async {
        if (request.url == public) {
          return http.StreamedResponse(
            Stream.value(Uint8List(_size)),
            200,
            contentLength: _size,
            headers: const {'cache-control': 'max-age=3600'},
            request: request,
          );
        }
        return ++requests == 1
            ? http.StreamedResponse(
                first.stream,
                200,
                contentLength: 2 * mb,
                headers: headers,
                request: request,
              )
            : http.StreamedResponse(
                rest.stream,
                206,
                contentLength: mb,
                headers: {
                  ...headers,
                  'content-range': 'bytes $mb-${2 * mb - 1}/${2 * mb}',
                },
                request: request,
              );
      });
      final directory = Directory('${root.path}${Platform.pathSeparator}cache');
      final store = DiskStore(
        directory,
        maxBytes: 64 << 20,
        flushDelay: const Duration(hours: 1),
        maxOpenFiles: 1,
        onLog: logs.add,
      );
      final cache = NetCache(
        store: store,
        client: client,
        memoryMaxBytes: 0,
        logLevel: LogLevel.none,
      );
      addTearDown(cache.close);
      http.Request authorized() =>
          http.Request('GET', private)..headers['authorization'] = 'Bearer one';
      List<File> parts() => [
        for (final f in directory.listSync(recursive: true).whereType<File>())
          if (f.lengthSync() == mb) f,
      ];
      await (await cache.send(http.Request('GET', public))).stream
          .drain<void>();
      final cut = await cache.send(authorized());
      final failed = cut.stream.drain<void>().then<Object?>(
        (_) => null,
        onError: (Object error) => error,
      );
      for (var i = 0; i < 16; i++) {
        first.add(Uint8List(64 << 10));
        await Future<void>.delayed(Duration.zero);
      }
      first.addError(const FormatException('cut'));
      expect(await failed, isNotNull);
      await first.close();
      await cache.flush();
      final part = parts().single;
      // A reader of the public response holds the one slot.
      final reader = await cache.send(http.Request('GET', public));
      expect(reader.cacheInfo.source, CacheSource.cache);
      final firstBytes = Completer<void>();
      final reading = reader.stream.listen((_) {
        if (!firstBytes.isCompleted) firstBytes.complete();
      });
      await firstBytes.future;
      reading.pause();
      final again = await cache.send(authorized());
      expect(again.cacheInfo.resumedFrom, mb);
      final waiting = again.stream.listen(null);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final cancelled = waiting.cancel();
      final watch = Stopwatch()..start();
      await cache.clearAuthorized();
      expect(watch.elapsed, lessThan(const Duration(milliseconds: 900)));
      expect(part.existsSync(), isFalse);
      await reading.cancel();
      await cancelled;
      await slotRequestsEnd(store);
    },
  );
}

/// Encrypts as [InsecureTestCipher], and fails to decrypt before it reads
/// anything (as when its key cannot be loaded).
final class _DecryptFails extends StoreCipher {
  final _cipher = InsecureTestCipher(frameBytes: 1024);

  @override
  String get id => _cipher.id;

  @override
  List<int> get nameKey => _cipher.nameKey;

  @override
  Uint8List encrypt(Uint8List data) => _cipher.encrypt(data);

  @override
  Uint8List decrypt(Uint8List data) => _cipher.decrypt(data);

  @override
  Stream<List<int>> encryptStream(Stream<List<int>> body) =>
      _cipher.encryptStream(body);

  @override
  Stream<List<int>> decryptStream(Stream<List<int>> encrypted) =>
      Stream.error(StateError('the key cannot be loaded'));
}
