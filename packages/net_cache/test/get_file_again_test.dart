// A getFile that finds the stored response of a request without credentials
// makes its request again when that response is removed or replaced before
// its file is written. Not after a sign-out: the headers it was given are
// those of the user who signed out.
@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:net_cache/io.dart';
import 'package:net_cache/net_cache.dart';
import 'package:net_cache/src/io/files.dart'
    show debugTemporaryFilesBase, resetTemporaryFileSweeps;
import 'package:net_cache/testing.dart';
import 'package:test/test.dart';

import 'held_store.dart';
import 'helpers.dart';

const _ofB = {'authorization': 'Bearer B'};

/// How the app gives the credentials of user A, and how the cache knows
/// them.
enum _Given {
  /// With the request.
  headers,

  /// By a builder, which is asked only when a request is sent.
  builder,

  /// With the request, for an app whose test looks the name up as it gives
  /// it.
  asGiven,

  /// With the request, for an app whose test compares the names itself, with
  /// one in lower case.
  otherCase,

  /// The same, with a name in lower case that is compared with one with
  /// capitals.
  lowerCase,

  /// With the request, for an app that tells whether a user is signed in.
  signedIn,

  /// With the request, for an app whose test throws for it.
  throws,
}

/// Why the cache starts a request over.
enum _StartsOver {
  /// The stored response that it found is gone.
  gone,

  /// The stored response that it found was replaced, by one that must be
  /// revalidated.
  replaced,

  /// The response to another request, whose download it waited for, was not
  /// stored.
  waited,
}

void main() {
  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('net_cache_get_file_again');
    debugTemporaryFilesBase = root.path;
    resetTemporaryFileSweeps();
  });

  tearDown(() async {
    debugTemporaryFilesBase = null;
    await root.delete(recursive: true);
  });

  final signOuts = <String, Future<void> Function(NetCache cache)>{
    'clearAuthorized': (cache) => cache.clearAuthorized(),
    'clearAuthorizedKeys': (cache) => cache.clearAuthorizedKeys(),
    'clear': (cache) => cache.clear(),
    'removeWhere with forSignOut': (cache) =>
        cache.removeWhere((_) => true, forSignOut: true),
  };

  for (final replaced in [false, true]) {
    final what = replaced ? 'replaced' : 'removed';

    /// A getFile of user A that found the stored response of a request
    /// without credentials, which is then removed or replaced; [between]
    /// runs before the getFile goes on.
    Future<(Harness, Future<CachedFile>)> found(
      Future<void> Function(NetCache cache) between, {
      _Given? given = _Given.headers,
      bool shared = false,
    }) async {
      final store = HeldStore();
      var signedIn = false;
      final h = Harness(
        store: store,
        shared: shared,
        isAuthorized: switch (given) {
          null || _Given.headers || _Given.builder => hasCredentialHeaders,
          _Given.asGiven => (headers) => headers.containsKey('Authorization'),
          _Given.otherCase => (headers) => headers.entries.any(
            (header) => header.key == 'authorization',
          ),
          _Given.lowerCase => (headers) => headers.entries.any(
            (header) => header.key == 'Authorization',
          ),
          _Given.signedIn => (_) => signedIn,
          _Given.throws =>
            (headers) =>
                headers['authorization'] == 'Bearer A' &&
                (throw StateError('no answer')),
        },
      );
      addTearDown(h.close);
      h.serve(
        (request) => FakeResponse(
          200,
          body: 'for ${request.headers['authorization']}',
          headers: {
            'date': httpDate(h.clock.now()),
            'cache-control': 'max-age=600',
          },
        ),
      );
      // A sign-out of before is nothing to this call.
      await h.cache.removeWhere((_) => true, forSignOut: true);
      await h.get();
      final gate = Completer<void>();
      final reached = Completer<void>();
      signedIn = true;
      final file = h.cache.getFile(
        uri,
        headers: switch (given) {
          null || _Given.builder => null,
          _Given.lowerCase => {'authorization': 'Bearer A'},
          _ => {'Authorization': 'Bearer A'},
        },
        headersBuilder: given == _Given.builder
            ? () async => {'Authorization': 'Bearer A'}
            : null,
        onProgress: (_) {
          if (reached.isCompleted) return;
          reached.complete();
          // What it reads next: the entry, or its body.
          if (replaced) {
            store.reading[store.reads] = gate;
          } else {
            store.getting[store.gets] = gate;
          }
        },
      );
      file.ignore();
      // Asked at the call: what is stored from here on is of nobody.
      signedIn = false;
      await reached.future;
      await settle();
      if (replaced) {
        h.clock.advance(const Duration(seconds: 1));
        await h.get(policy: CachePolicy.reload);
      } else {
        await h.cache.remove(uri);
      }
      await between(h.cache);
      gate.complete();
      return (h, file);
    }

    for (final MapEntry(key: how, value: signOut) in signOuts.entries) {
      for (final given in _Given.values) {
        test('$how: the request is not made again when the response found was '
            '$what (credentials: ${given.name})', () async {
          final (h, file) = await found(signOut, given: given);
          // Where the sign-out removes the version stored since too, there is
          // no body to open.
          await expectLater(
            file,
            throwsA(
              replaced && !how.startsWith('clearAuthorized')
                  ? isA<NetCacheStoreException>()
                  : isA<NetCacheCancelledException>(),
            ),
          );
          final sent = h.network.requests.map(
            (r) => r.headers['authorization'],
          );
          expect(sent, everyElement(isNull));
          expect(root.listSync(recursive: true).whereType<File>(), isEmpty);
          expect((await h.get(headers: _ofB)).body, isNot('for Bearer A'));
        });
      }
    }

    for (final MapEntry(key: how, value: signOut) in signOuts.entries) {
      test('$how: a request made again before it is still an authorized one, '
          'though the app no longer tells so, when the response found was '
          '$what', () async {
        final store = HeldStore();
        var signedIn = false;
        final h = Harness(store: store, isAuthorized: (_) => signedIn);
        addTearDown(h.close);
        final arrives = Completer<void>();
        h.serve((request) async {
          final user = request.headers['authorization'];
          if (user == 'Bearer A') await arrives.future;
          return FakeResponse(
            200,
            body: 'for $user',
            headers: {
              'date': httpDate(h.clock.now()),
              'cache-control': 'max-age=600',
            },
          );
        });
        await h.get();
        await h.cache.flush();
        final gate = Completer<void>();
        final reached = Completer<void>();
        signedIn = true;
        final file = h.cache.getFile(
          uri,
          headers: {'Authorization': 'Bearer A'},
          onProgress: (_) {
            if (reached.isCompleted) return;
            reached.complete();
            if (replaced) {
              store.reading[store.reads] = gate;
            } else {
              store.getting[store.gets] = gate;
            }
          },
        )..ignore();
        await reached.future;
        await settle();
        // The app forgets the user first, and signs out a little later.
        signedIn = false;
        if (replaced) {
          await h.get(policy: CachePolicy.reload);
          await h.cache.flush();
          h.clock.advance(const Duration(minutes: 11));
        } else {
          await h.cache.remove(uri);
        }
        gate.complete();
        await settle();
        expect(
          h.network.requests.last.headers['authorization'],
          'Bearer A',
          reason: 'the request was made again',
        );
        await signOut(h.cache);
        arrives.complete();
        await expectLater(file, throwsA(isA<NetCacheCancelledException>()));
        await h.cache.flush();
        signedIn = true;
        expect((await h.get(headers: _ofB)).body, 'for Bearer B');
        expect(root.listSync(recursive: true).whereType<File>(), isEmpty);
      });
    }

    for (final given in [null, _Given.headers, _Given.builder]) {
      test('in a shared cache, the request is '
          '${given == null ? '' : 'not '}made again after a clear when the '
          'response found was $what (credentials: '
          '${given?.name ?? 'none'})', () async {
        final (h, file) = await found(
          (cache) async {
            await cache.clear();
            if (replaced) await cache.get(uri);
            await cache.flush();
          },
          given: given,
          shared: true,
        );
        if (given == null) {
          expect(await (await file).file.readAsString(), 'for null');
        } else {
          await expectLater(file, throwsA(isA<NetCacheCancelledException>()));
        }
        final sent = h.network.requests.map((r) => r.headers['authorization']);
        expect(sent, everyElement(isNull));
      });
    }

    test('without a sign-out, the request is made again when the response '
        'found was $what', () async {
      final (h, file) = await found((_) async {});
      final got = await file;
      // The version stored now is used if it may be.
      expect(
        await got.file.readAsString(),
        replaced ? 'for null' : 'for Bearer A',
      );
      got.release();
      expect(h.errors, isEmpty);
    });
  }

  // The cache itself starts a request over when the response that it found
  // is gone or was replaced before it was read, or when it waited for the
  // download of another request whose response was not stored.
  group('a request that the cache would start over', () {
    const ofA = {'authorization': 'Bearer A'};

    /// Runs [between] while a getFile of user A is where it would start
    /// over, and returns its future.
    Future<(Harness, Future<CachedFile>)> startsOver(
      _StartsOver why,
      Future<void> Function(NetCache cache) between, {
      bool builder = false,
    }) async {
      final store = HeldStore();
      final h = Harness(store: store);
      addTearDown(h.close);
      addTearDown(store.releaseAll);
      final body = StreamController<List<int>>();
      h.serve(
        (request) => FakeResponse(
          200,
          body: why == _StartsOver.waited && h.requests == 1
              ? body.stream
              : 'for ${request.headers['authorization']}',
          headers: {
            'date': httpDate(h.clock.now()),
            // What it starts over for is not stored: nothing else tells
            // that it is of a user who signed out.
            'cache-control': h.requests == 1 ? 'max-age=60' : 'no-store',
          },
        ),
      );
      // With a builder, the response found is one of nobody.
      Future<CachedFile> getFile() => h.cache.getFile(
        uri,
        headers: builder ? null : ofA,
        headersBuilder: builder ? () async => ofA : null,
      );
      final found = builder ? null : ofA;
      final Future<CachedFile> file;
      switch (why) {
        case _StartsOver.gone:
          await h.get(headers: found);
          await h.cache.flush();
          final gate = store.reading[store.reads] = Completer<void>();
          file = getFile()..ignore();
          await settle();
          await store.inner.clear();
          await between(h.cache);
          gate.complete();
        case _StartsOver.replaced:
          await h.get(headers: found);
          await h.cache.flush();
          final gate = store.reading[store.reads] = Completer<void>();
          file = getFile()..ignore();
          await settle();
          final entry = (await store.inner.entries()).single;
          await store.inner.update(
            entry.copyWith(
              storedAt: entry.storedAt.add(const Duration(seconds: 1)),
              headers: {...entry.headers, 'cache-control': 'max-age=0'},
            ),
          );
          await between(h.cache);
          gate.complete();
        case _StartsOver.waited:
          final first = await h.cache.send(
            http.Request('GET', uri)..headers.addAll(ofA),
          );
          final read = first.stream.drain<void>();
          body.add([1]);
          await settle();
          file = getFile()..ignore();
          await settle();
          await between(h.cache);
          store.failCommits = true;
          await body.close();
          await read;
      }
      return (h, file);
    }

    for (final why in _StartsOver.values) {
      for (final builder in [false, true]) {
        final what =
            '(${why.name}, credentials by ${builder ? 'a builder' : 'headers'})';
        for (final MapEntry(key: how, value: signOut) in signOuts.entries) {
          test('$how: is not made again $what', () async {
            final (h, file) = await startsOver(why, signOut, builder: builder);
            await expectLater(file, throwsA(isA<NetCacheCancelledException>()));
            expect(h.requests, 1);
            expect(root.listSync(recursive: true).whereType<File>(), isEmpty);
          });
        }

        test('without a sign-out, it is made again $what', () async {
          final (h, file) = await startsOver(
            why,
            (_) async {},
            builder: builder,
          );
          final got = await file;
          expect(await got.file.readAsString(), 'for Bearer A');
          expect(h.requests, 2);
          got.release();
        });
      }
    }
  });

  test('a request that is made again is given all that the call was', () async {
    final h = Harness(
      store: DiskStore(
        Directory('${root.path}${Platform.pathSeparator}cache'),
        maxBytes: 2000,
      ),
    );
    addTearDown(h.close);
    final again = Completer<void>();
    final arrives = Completer<void>();
    var n = 0;
    h.serve((request) async {
      if (++n == 2) {
        again.complete();
        await arrives.future;
      }
      return FakeResponse(
        200,
        headers: {
          'date': httpDate(h.clock.now()),
          'cache-control': 'max-age=600',
        },
        body: () async* {
          for (var i = 0; i < 5; i++) {
            yield List.filled(1000, 1);
          }
        }(),
      );
    }, 'https://cdn.example.com/signed');
    final headers = {'x-given': 'first'};
    final progress = <int>[];
    var resolved = 0;
    var built = 0;
    final file = h.cache.getFile(
      uri,
      headers: headers,
      cacheKey: 'user-A/file',
      extension: 'mp4',
      resolveUrl: () async {
        resolved++;
        return Uri.parse('https://cdn.example.com/signed');
      },
      headersBuilder: () async => {'x-built': '${++built}'},
      temporaryFileLifetime: const Duration(minutes: 1),
      onProgress: (p) => progress.add(p.receivedBytes),
    );
    // The app may use its map for something else from here on.
    headers['x-given'] = 'second';
    await again.future;
    final before = progress.length;
    arrives.complete();
    final got = await file;
    expect(got.isTemporary, isTrue);
    expect(got.file.path, endsWith('.mp4'));
    expect(await got.file.length(), 5000);
    expect(got.info.cacheKey, 'user-A/file');
    expect(progress.length, greaterThan(before));
    expect((resolved, built), (2, 2));
    final sent = h.network.requests;
    expect(sent.map((r) => r.url.host), everyElement('cdn.example.com'));
    expect(sent.map((r) => r.headers['x-given']), ['first', 'first']);
    expect(sent.map((r) => r.headers['x-built']), ['1', '2']);
    // The next getFile that writes a file deletes those whose lifetime ended.
    h.clock.advance(const Duration(minutes: 2));
    final next = await h.cache.getFile(
      Uri.parse('https://cdn.example.com/signed'),
    );
    next.release();
    expect(got.file.existsSync(), isFalse);
  });

  test('a request that is made again keeps its policy', () async {
    final store = HeldStore();
    final h = Harness(store: store);
    addTearDown(h.close);
    var version = 1;
    h.serve((request) {
      final known = request.headers['if-none-match'] == '"$version"';
      return FakeResponse(
        known ? 304 : 200,
        body: known ? null : 'version $version',
        headers: {
          'date': httpDate(h.clock.now()),
          'cache-control': 'max-age=600',
          'etag': '"$version"',
        },
      );
    });
    await h.get();
    await h.cache.flush();
    final gate = Completer<void>();
    final reached = Completer<void>();
    final file = h.cache.getFile(
      uri,
      policy: CachePolicy.revalidate,
      onProgress: (_) {
        if (reached.isCompleted) return;
        reached.complete();
        store.reading[store.reads] = gate;
      },
    );
    await reached.future;
    await settle();
    h.clock.advance(const Duration(seconds: 1));
    version = 2;
    await h.get(policy: CachePolicy.reload);
    await h.cache.flush();
    expect(h.requests, 3);
    gate.complete();
    final got = await file;
    expect(await got.file.readAsString(), 'version 2');
    // The version stored now is fresh, and confirmed all the same.
    expect(h.requests, 4);
    got.release();
  });

  for (final MapEntry(key: how, value: signOut) in signOuts.entries) {
    test('$how: a request without credentials that found the response of an '
        'authorized one is not made again when that one is gone', () async {
      final store = HeldStore();
      final h = Harness(store: store);
      addTearDown(h.close);
      h.serve(
        (request) => FakeResponse(
          200,
          body: 'for ${request.headers['authorization']}',
          headers: {
            'date': httpDate(h.clock.now()),
            'cache-control': 'max-age=600',
          },
        ),
      );
      await h.get(headers: {'authorization': 'Bearer A'});
      await h.cache.flush();
      final gate = Completer<void>();
      final reached = Completer<void>();
      final file = h.cache.getFile(
        uri,
        onProgress: (_) {
          if (reached.isCompleted) return;
          reached.complete();
          store.getting[store.gets] = gate;
        },
      )..ignore();
      await reached.future;
      await settle();
      await signOut(h.cache);
      gate.complete();
      await expectLater(file, throwsA(isA<NetCacheCancelledException>()));
      expect(h.requests, 1);
      expect(root.listSync(recursive: true).whereType<File>(), isEmpty);
    });

    test('$how: a getFile of a part of an authorized response that is in '
        'progress fails', () async {
      final h = Harness(
        store: DiskStore(
          Directory('${root.path}${Platform.pathSeparator}cache'),
          maxBytes: 1 << 20,
        ),
      );
      addTearDown(h.close);
      final asked = Completer<void>();
      final arrives = Completer<void>();
      h.serve((_) async {
        final n = h.requests;
        if (n == 2) {
          asked.complete();
          await arrives.future;
        }
        return FakeResponse(
          200,
          body: 'response $n',
          headers: {
            'date': httpDate(h.clock.now()),
            'cache-control': 'max-age=0',
            'etag': '"$n"',
          },
        );
      });
      // The part is taken from the whole response that comes in place of this
      // stale one.
      await h.get(headers: {'authorization': 'Bearer A'});
      await h.cache.flush();
      final file = h.cache.getFile(
        uri,
        headers: {'authorization': 'Bearer A', 'range': 'bytes=0-1'},
      )..ignore();
      await asked.future;
      await signOut(h.cache);
      arrives.complete();
      await expectLater(file, throwsA(isA<NetCacheCancelledException>()));
      final files = Directory('${root.path}${Platform.pathSeparator}cache')
          .listSync(recursive: true)
          .whereType<File>();
      expect(
        files.where(
          (f) => f.readAsStringSync(encoding: latin1).contains('response 2'),
        ),
        isEmpty,
      );
    });
  }

  test('a request that is made again can still be aborted', () async {
    final h = Harness(
      store: DiskStore(
        Directory('${root.path}${Platform.pathSeparator}cache'),
        maxBytes: 2000,
      ),
    );
    addTearDown(h.close);
    final again = Completer<void>();
    var n = 0;
    h.serve((_) async {
      if (++n == 2) {
        again.complete();
        await Completer<void>().future;
      }
      return FakeResponse(
        200,
        headers: {
          'date': httpDate(h.clock.now()),
          'cache-control': 'max-age=600',
        },
        body: () async* {
          for (var i = 0; i < 5; i++) {
            yield List.filled(1000, 1);
          }
        }(),
      );
    });
    final stop = Completer<void>();
    final file = h.cache.getFile(uri, abortTrigger: stop.future)..ignore();
    await again.future;
    stop.complete();
    await expectLater(file, throwsA(isA<NetCacheCancelledException>()));
  });

  test('a request that is made again keeps its cacheKey: it shares nothing '
      'with that of another user', () async {
    final h = Harness(
      store: DiskStore(
        Directory('${root.path}${Platform.pathSeparator}cache'),
        maxBytes: 2000,
      ),
    );
    addTearDown(h.close);
    var user = 'A';
    var ofA = 0;
    final arrives = Completer<void>();
    final again = Completer<void>();
    h.serve((_) async {
      final asker = user;
      if (asker == 'A' && ++ofA == 2) {
        again.complete();
        await arrives.future;
      }
      return FakeResponse(
        200,
        headers: {
          'date': httpDate(h.clock.now()),
          'cache-control': 'max-age=600',
        },
        // Without a length: that it is too large for the store is known
        // once it arrived.
        body: () async* {
          for (var i = 0; i < 5; i++) {
            yield List.filled(1000, asker.codeUnitAt(0));
          }
        }(),
      );
    });
    final a = h.cache.getFile(uri, cacheKey: 'user-A/file');
    await again.future;
    user = 'B';
    final b = h.cache.getFile(uri, cacheKey: 'user-B/file');
    await settle();
    arrives.complete();
    expect(await (await a).file.readAsString(), 'A' * 5000);
    expect(await (await b).file.readAsString(), 'B' * 5000);
  });

  test('a request that is made again can get its URL again', () async {
    final h = Harness(
      store: DiskStore(
        Directory('${root.path}${Platform.pathSeparator}cache'),
        maxBytes: 2000,
      ),
    );
    addTearDown(h.close);
    h.serve(
      (_) => FakeResponse(
        200,
        headers: {
          'date': httpDate(h.clock.now()),
          'cache-control': 'max-age=600',
        },
        body: () async* {
          for (var i = 0; i < 5; i++) {
            yield List.filled(1000, 1);
          }
        }(),
      ),
    );
    var asked = 0;
    final got = await h.cache.getFile(
      uri,
      cacheKey: 'file',
      resolveUrl: () async {
        asked++;
        return uri;
      },
    );
    expect(await got.file.length(), 5000);
    expect(asked, 2);
  });
}
