// More of get_file_sign_out_test.dart: a sign-out that another tab (a
// store of the same storage) started, a sign-out while the cache reads
// the store for a getFile, a step of the sign-out that fails, and a
// getFile without credentials that ends during a clear.
@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:net_cache/io.dart';
import 'package:net_cache/net_cache.dart';
import 'package:net_cache/src/io/files.dart'
    show debugTemporaryFilesBase, resetTemporaryFileSweeps;
import 'package:net_cache/testing.dart';
import 'package:test/test.dart';

import 'helpers.dart';

const _cacheable = {'cache-control': 'max-age=60', 'content-type': 'video/mp4'};
const _noStore = {'cache-control': 'no-store', 'content-type': 'video/mp4'};
const _credentials = {'authorization': 'Bearer secret-of-A'};

void main() {
  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('net_cache_get_file_more');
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

  Harness harness([CacheStore? store]) {
    final h = Harness(
      store:
          store ??
          DiskStore(dir(), maxBytes: 1 << 20, flushDelay: Duration.zero),
    );
    addTearDown(h.close);
    return h;
  }

  /// A getFile of [url] with [headers], and when it got its first bytes.
  (Future<CachedFile>, Future<void>) started(
    Harness h, {
    Uri? url,
    Map<String, String>? headers,
    void Function()? onFirst,
  }) {
    final received = Completer<void>();
    final file = h.cache.getFile(
      url ?? uri,
      headers: headers,
      onProgress: (_) {
        if (received.isCompleted) return;
        onFirst?.call();
        received.complete();
      },
    );
    return (file, received.future);
  }

  group('a sign-out that another store of the same storage started', () {
    test('deletes a temporary file of an authorized request', () async {
      final store = _Store();
      addTearDown(store.elsewhere.close);
      final h = harness(store);
      h.respond(200, body: 'of A', headers: _noStore);
      final mine = await h.cache.getFile(uri, headers: _credentials);

      final cleared = h.cache.updates.firstWhere(
        (change) => change.type == CacheChangeType.cleared,
      );
      store.elsewhere.add(CacheClearScope.authorized);
      await cleared;

      expect(mine.file.existsSync(), isFalse);
    });

    test('stops a write in progress for an authorized request', () async {
      final store = _Store();
      addTearDown(store.elsewhere.close);
      final h = harness(store);
      final body = StreamController<List<int>>();
      addTearDown(body.close);
      h.serve((_) => FakeResponse(200, body: body.stream, headers: _noStore));
      final (file, received) = started(h, headers: _credentials);
      final failed = expectLater(
        file,
        throwsA(isA<NetCacheCancelledException>()),
      );
      body.add('of A'.codeUnits);
      await received;

      store.elsewhere.add(CacheClearScope.authorized);

      await failed;
    });
  });

  test('a sign-out while the cache finds a stored authorized response for '
      'getFile makes it fail, without downloading it again', () async {
    final store = _Store();
    addTearDown(store.elsewhere.close);
    final h = harness(store);
    h.respond(200, body: 'of A', headers: _cacheable);
    (await h.cache.getFile(uri, headers: _credentials)).release();
    expect(h.requests, 1);
    final gate = Completer<void>();
    // From the store: the next read of the store, after the progress, is
    // the one that finds the stored response again.
    final (file, _) = started(
      h,
      headers: _credentials,
      onFirst: () => store.holdNextGet = gate,
    );
    final failed = expectLater(
      file,
      throwsA(isA<NetCacheCancelledException>()),
    );
    await store.reached.future;

    await h.cache.clearAuthorized();
    gate.complete();

    await failed;
    expect(h.requests, 1);
  });

  test(
    'a step of the sign-out that fails is told as incompleteClear',
    () async {
      final h = harness();
      h.respond(200, body: 'of A', headers: _noStore);
      final mine = await h.cache.getFile(uri, headers: _credentials);
      final path = mine.file.path;

      await IOOverrides.runZoned(
        () => h.cache.clearAuthorized(),
        createFile: (p) {
          final real = Zone.root.run(() => File(p));
          return p == path ? _Throwing(real) : real;
        },
      );

      expect(h.errors, [
        isA<NetCacheStoreException>().having(
          (e) => e.incompleteClear,
          'incompleteClear',
          CacheClearScope.authorized,
        ),
      ]);
    },
  );

  test('a getFile without credentials that ends during a clear keeps its '
      'file', () async {
    final h = harness();
    final bodyA = StreamController<List<int>>();
    final bodyB = StreamController<List<int>>();
    addTearDown(bodyA.close);
    const other = 'https://example.com/b';
    h.serve((_) => FakeResponse(200, body: bodyA.stream, headers: _noStore));
    h.serve(
      (_) => FakeResponse(200, body: bodyB.stream, headers: _noStore),
      other,
    );
    // The write of the authorized request holds the clear when the clear
    // deletes what it wrote, until the gate opens.
    final gate = Completer<void>();
    final reached = Completer<void>();
    final gotA = Completer<void>();
    final fileA = IOOverrides.runZoned(
      () => h.cache.getFile(
        uri,
        headers: _credentials,
        onProgress: (_) {
          if (!gotA.isCompleted) gotA.complete();
        },
      ),
      createFile: (p) {
        final real = Zone.root.run(() => File(p));
        if (!p.endsWith('.part')) return real;
        return _HeldDelete(real, () async {
          if (!reached.isCompleted) reached.complete();
          await gate.future;
        });
      },
    );
    final failedA = expectLater(
      fileA,
      throwsA(isA<NetCacheCancelledException>()),
    );
    final (fileB, gotB) = started(h, url: Uri.parse(other));
    bodyA.add('of A'.codeUnits);
    bodyB.add('public'.codeUnits);
    await gotA.future;
    await gotB;

    final clearing = h.cache.clear();
    await reached.future;
    await bodyB.close();
    final b = await fileB;
    gate.complete();
    await clearing;
    await failedA;

    expect(b.file.existsSync(), isTrue);
    b.release();
  });
}

/// A store over a [MemoryStore] whose next `get` can wait, and which is
/// told of the sign-outs of another store of the same storage.
final class _Store extends CacheStore {
  final _inner = MemoryStore(maxBytes: 1 << 20);

  /// Closed by the tests.
  // ignore: close_sinks
  final elsewhere = StreamController<CacheClearScope>.broadcast();

  /// The next get waits for it, once.
  Completer<void>? holdNextGet;

  /// Completes when a get waits.
  final reached = Completer<void>();

  @override
  Stream<CacheClearScope> get clearedElsewhere => elsewhere.stream;

  @override
  int get maxBytes => _inner.maxBytes;

  @override
  int? get maxEntries => _inner.maxEntries;

  @override
  Duration? get maxUnusedAge => _inner.maxUnusedAge;

  @override
  Future<List<CacheEntry>> variants(String key) => _inner.variants(key);

  @override
  Future<CacheEntry?> get(String id) async {
    final hold = holdNextGet;
    if (hold != null) {
      holdNextGet = null;
      if (!reached.isCompleted) reached.complete();
      await hold.future;
    }
    return _inner.get(id);
  }

  @override
  Future<List<CacheEntry>> entries() => _inner.entries();

  @override
  Future<StoredResponse?> openRead(CacheEntry entry) => _inner.openRead(entry);

  @override
  Future<CacheWriter> openWrite(CacheEntry entry) => _inner.openWrite(entry);

  @override
  Future<void> update(CacheEntry entry) => _inner.update(entry);

  @override
  Future<void> touch(String id, DateTime time) => _inner.touch(id, time);

  @override
  Future<void> remove(String id) => _inner.remove(id);

  @override
  Future<void> clear() => _inner.clear();

  @override
  Future<int> totalBytes() => _inner.totalBytes();

  @override
  Future<void> flush() => _inner.flush();

  @override
  Future<void> close() => _inner.close();
}

/// A file whose delete throws an error that is not of the file system.
final class _Throwing implements File {
  _Throwing(this._real);

  final File _real;

  @override
  String get path => _real.path;

  @override
  Future<FileSystemEntity> delete({bool recursive = false}) async =>
      throw StateError('Not a failure of the file system');

  @override
  Object? noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('${invocation.memberName} in this test');
}

/// A `.part` file whose delete waits for [_wait] first.
final class _HeldDelete implements File {
  _HeldDelete(this._real, this._wait);

  final File _real;
  final Future<void> Function() _wait;

  @override
  String get path => _real.path;

  @override
  Uri get uri => _real.uri;

  @override
  IOSink openWrite({
    FileMode mode = FileMode.write,
    Encoding encoding = utf8,
  }) => Zone.root.run(() => _real.openWrite(mode: mode, encoding: encoding));

  @override
  Future<File> rename(String newPath) =>
      Zone.root.run(() => _real.rename(newPath));

  @override
  Future<FileSystemEntity> delete({bool recursive = false}) async {
    await _wait();
    return Zone.root.run(_real.delete);
  }

  @override
  Object? noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('${invocation.memberName} in this test');
}
