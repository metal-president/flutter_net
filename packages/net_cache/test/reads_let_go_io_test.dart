// A read of a body file that is let go before its end closes its file a
// moment later (later still where closing a file takes longer): flush and
// close wait for that, within a limit, so that the file of an entry
// removed meanwhile is gone when they return.
@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:net_cache/io.dart';
import 'package:net_cache/net_cache.dart';
import 'package:net_cache/testing.dart';
import 'package:test/test.dart';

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
    root = await Directory.systemTemp.createTemp('net_cache_let_go');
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

  test('a read let go while it waits for a file slot gives its file back '
      'once it has one', () async {
    final s = DiskStore(
      Directory('${root.path}${Platform.pathSeparator}cache'),
      maxBytes: 64 << 20,
      flushDelay: const Duration(hours: 1),
      maxOpenFiles: 1,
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
    expect(watch.elapsed, lessThan(const Duration(seconds: 5)));
    // Kept until the read that waits gives it back, which it does once a
    // slot is free.
    expect(fileB.existsSync(), isTrue);
    await first.cancel();
    await waitUntilGone(fileB);
    expect(fileB.existsSync(), isFalse);
    await s.close();
  });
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
