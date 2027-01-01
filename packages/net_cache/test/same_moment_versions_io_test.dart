// Two responses for one URL that arrived at the same moment (see
// same_moment_versions_test.dart), in a DiskStore, whose entries keep
// only some headers in memory (`readHeaders` gives those of the version
// stored now): a 304 for one, or a body kept in memory once read, does
// not leave the response of the user who signed out marked as one without
// credentials, which the sign-out would leave; nor does a 304 for a
// response read before a 304 of an authorized request marked it. And the
// response that such a 304 confirms is returned with headers of its own.
@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:net_cache/io.dart';
import 'package:net_cache/net_cache.dart';
import 'package:net_cache/testing.dart';
import 'package:test/test.dart';

import 'same_moment_versions.dart';

void main() {
  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('net_cache_same_moment');
  });
  tearDown(() => root.delete(recursive: true));

  /// Whether a response that the store marks as one without credentials
  /// tells a user.
  Future<void> expectNoUserUnmarked(NetCache cache) async {
    for (final entry in await cache.entries()) {
      if (entry.authorized) continue;
      expect((await cache.store.readHeaders(entry))?['x-user'], isNull);
    }
  }

  test('a 304 for a response without credentials does not mark an '
      'authorized response that replaced it meanwhile as one without: '
      'the sign-out removes it', () async {
    final world = SameMoment(DiskStore(root, maxBytes: 1 << 20));
    addTearDown(world.cache.close);
    final cache = world.cache;
    await world.read();
    final before = world.holdNextRevalidation();
    final first = cache.send(world.request());
    await before.arrived;
    await world.read(user: 'a', policy: CachePolicy.reload);
    before.release();
    await world.body(first);
    await cache.flush();
    await expectNoUserUnmarked(cache);
    await cache.clearAuthorized();
    // Revalidated, a response that the sign-out left would be returned.
    final (:user, :bytes) = await world.body(cache.send(world.request()));
    expect(user, isNull);
    expect(bytes, world.bytes);
  });

  test('nor when the version stored now is another one without '
      'credentials, stored after the sign-out', () async {
    final store = _HeldHeaders(DiskStore(root, maxBytes: 1 << 20));
    final world = SameMoment(store);
    addTearDown(world.cache.close);
    final cache = world.cache;
    await world.read();
    final before = world.holdNextRevalidation();
    // Made before the sign-out, it returns nothing of the store after it.
    final first = expectLater(
      world.body(cache.send(world.request())),
      throwsA(isA<NetCacheCancelledException>()),
    );
    await before.arrived;
    await world.read(user: 'a', policy: CachePolicy.reload);
    // The 304 reads the headers of the response of a.
    final read = store.holdNextRead();
    before.release();
    await read.arrived;
    await cache.clearAuthorized();
    await world.read(policy: CachePolicy.reload);
    read.release();
    await first;
    await cache.flush();
    await expectNoUserUnmarked(cache);
    expect((await world.body(cache.send(world.request()))).user, isNull);
  });

  for (final user in [null, 'a']) {
    for (final other in ['b', if (user != null) null]) {
      for (final signsOut in [false, true]) {
        test(
          'a response ${user == null ? 'without credentials' : 'of a user'} '
          'whose 304 comes once one ${other == null ? 'without' : 'of b'} '
          'took its place '
          '${signsOut ? 'after a sign-out is not returned' : 'is returned with '
                    'its own headers'}',
          () async {
            final store = _HeldHeaders(DiskStore(root, maxBytes: 1 << 20));
            // The cache keeps up to 8 bodies of that size in memory.
            final world = SameMoment(
              store,
              memoryMaxBytes: 8 * 29,
              cacheControl: 'max-age=0',
            );
            addTearDown(world.cache.close);
            await expectOwnHeaders(
              world,
              user: user,
              other: other,
              signsOut: signsOut,
              confirm: (revalidation, read) async {
                // The 304 has read the headers of the version stored now, when
                // a read of the first version ends, which keeps its body in
                // memory.
                final headers = store.holdNextRead();
                revalidation.release();
                await headers.arrived;
                await read();
                headers.release();
              },
            );
          },
        );
      }
    }
  }

  test('a response whose headers cannot be read when its 304 comes is '
      'returned with those that come with its body, and stays stored with '
      'all of them', () async {
    final store = _HeldHeaders(DiskStore(root, maxBytes: 1 << 20));
    final world = SameMoment(store, cacheControl: 'max-age=0');
    addTearDown(world.cache.close);
    final cache = world.cache;
    await world.read(user: 'a');
    store.failsNextRead = true;
    for (var i = 0; i < 2; i++) {
      final got = await world.body(cache.send(world.request(user: 'a')));
      expect(store.failsNextRead, isFalse);
      expect(got.user, 'a');
      expect(got.bytes, world.bytes);
      await cache.flush();
    }
    expect(world.revalidations, 2);
    expect(world.downloads, 1);
  });

  test('a response whose headers are gone from the disk when its 304 comes '
      'is downloaded again', () async {
    final world = SameMoment(
      DiskStore(root, maxBytes: 1 << 20),
      cacheControl: 'max-age=0',
    );
    addTearDown(world.cache.close);
    final cache = world.cache;
    await world.read(user: 'a');
    await for (final file in root.list(recursive: true)) {
      if (file is File && file.path.contains('headers')) await file.delete();
    }
    for (var i = 0; i < 2; i++) {
      final got = await world.body(cache.send(world.request(user: 'a')));
      expect(got.user, 'a');
      expect(got.bytes, world.bytes);
      await cache.flush();
    }
    expect(world.downloads, 2);
  });

  for (final (name, memoryMaxBytes, storage) in [
    ('', 0, AuthorizedStorage.store),
    (', with bodies in memory', 1 << 16, AuthorizedStorage.store),
    (
      ', with authorized responses in memory only',
      0,
      AuthorizedStorage.memoryOnly,
    ),
  ]) {
    test('a 304 for a response without credentials, read before a 304 of '
        'an authorized request marked it, does not take the mark off, nor '
        'leave the headers of that 304 to the next user$name', () async {
      final world = SameMoment(
        DiskStore(root, maxBytes: 1 << 20),
        memoryMaxBytes: memoryMaxBytes,
        storeAuthorizedResponses: storage,
        userIn304: true,
      );
      addTearDown(world.cache.close);
      await expectMarkKept(world);
      await world.cache.flush();
      await expectNoUserUnmarked(world.cache);
    });
  }

  for (final cacheControl in ['max-age=600', 'no-cache']) {
    test('a read of the response of the user who signed out that ends '
        'after the call leaves nothing of it in memory for the response '
        'stored after it (responses with $cacheControl)', () async {
      // The cache keeps up to 8 bodies of that size in memory.
      var world = SameMoment(
        DiskStore(root, maxBytes: 1 << 20),
        memoryMaxBytes: 8 * 29,
        cacheControl: cacheControl,
      );
      var cache = world.cache;
      addTearDown(cache.close);
      expect(world.bytes, hasLength(29));
      await world.read(user: 'a');
      await world.readOthers();
      // Started before the sign-out; its body is read after it.
      final first = await cache.send(world.request());
      expect(first.headers['x-user'], 'a');
      await cache.clearAuthorized();
      await world.read(policy: CachePolicy.reload);
      await first.stream.drain<void>();
      expect((await world.body(cache.send(world.request()))).user, isNull);
      await cache.flush();
      await expectNoUserUnmarked(cache);
      await cache.close();
      // Nor in the files, for the next start.
      world = SameMoment(DiskStore(root, maxBytes: 1 << 20));
      cache = world.cache;
      addTearDown(cache.close);
      expect((await world.body(cache.send(world.request()))).user, isNull);
    });
  }

  test('a 304 to a request whose credentials the client added, for a '
      'response without: its headers are not kept when the user signs out '
      'while those of the response are read, also when isAuthorized answers '
      'by the state of the app', () async {
    String? user = 'a';
    final store = _HeldHeaders(DiskStore(root, maxBytes: 1 << 20));
    final cache = NetCache(
      store: store,
      memoryMaxBytes: 0,
      client: _AddsCredentials(
        FakeNetwork(
          fallback: (request) async => FakeResponse(
            request.headers.containsKey('if-none-match') ? 304 : 200,
            body: 'body',
            headers: {
              'cache-control': 'max-age=600',
              'etag': '"1"',
              'x-user': ?request.headers['authorization'],
            },
          ),
        ),
        () => user,
      ),
      isAuthorized: (headers) =>
          user != null && headers.containsKey('authorization'),
      logLevel: LogLevel.none,
    );
    addTearDown(cache.close);
    final url = Uri.parse('https://example.com/me');
    user = null;
    await cache.get(url);
    await cache.flush();
    user = 'a';
    final read = store.holdNextRead();
    final first = expectLater(
      cache.get(url, policy: CachePolicy.revalidate),
      throwsA(isA<NetCacheCancelledException>()),
    );
    await read.arrived;
    user = null;
    await cache.clearAuthorized();
    read.release();
    await first;
    await cache.flush();
    expect((await cache.get(url)).headers['x-user'], isNull);
    await expectNoUserUnmarked(cache);
  });
}

/// Adds the credentials of the user to each request, as an HTTP client of
/// the app may.
final class _AddsCredentials extends http.BaseClient {
  _AddsCredentials(this._inner, this._user);

  final http.Client _inner;
  final String? Function() _user;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) => _inner.send(
    http.Request(request.method, request.url)
      ..headers.addAll({...request.headers, 'authorization': ?_user()}),
  );
}

/// A read of the headers that [_HeldHeaders] holds until [release].
final class _HeldRead {
  final _arrived = Completer<void>();
  final _released = Completer<void>();

  /// Completes when the headers were read.
  Future<void> get arrived => _arrived.future;

  void release() => _released.complete();
}

/// A [DiskStore] whose next `readHeaders` waits, once it read them, for
/// the test, or fails.
final class _HeldHeaders extends CacheStore {
  _HeldHeaders(this.inner);

  final DiskStore inner;
  _HeldRead? _held;

  /// Whether the next `readHeaders` fails.
  var failsNextRead = false;

  _HeldRead holdNextRead() => _held = _HeldRead();

  @override
  Future<Map<String, String>?> readHeaders(CacheEntry entry) async {
    if (failsNextRead) {
      failsNextRead = false;
      throw const FileSystemException('cannot read the headers');
    }
    final headers = await inner.readHeaders(entry);
    final held = _held;
    if (held != null) {
      _held = null;
      held._arrived.complete();
      await held._released.future;
    }
    return headers;
  }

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
  Future<List<String>> findIds(bool Function(EntrySummary entry) test) =>
      inner.findIds(test);

  @override
  Future<StoredResponse?> openRead(CacheEntry entry) => inner.openRead(entry);

  @override
  Future<CacheWriter> openWrite(CacheEntry entry) => inner.openWrite(entry);

  @override
  Future<void> update(CacheEntry entry) => inner.update(entry);

  @override
  Future<void> touch(String id, DateTime time) => inner.touch(id, time);

  @override
  Future<void> remove(String id) => inner.remove(id);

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
