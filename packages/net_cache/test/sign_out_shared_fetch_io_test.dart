// sign_out_shared_fetch_test.dart for what works with files and sockets:
// getFile, download and NetCacheProxy. A getFile of an authorized request
// made before a sign-out ends without a file.
@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:net_cache/io.dart';
import 'package:net_cache/net_cache.dart';
import 'package:net_cache/proxy.dart';
import 'package:net_cache/src/io/files.dart'
    show debugTemporaryFilesBase, resetTemporaryFileSweeps;
import 'package:net_cache/testing.dart';
import 'package:test/test.dart';

import 'helpers.dart';

void main() {
  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('net_cache_shared_fetch');
    debugTemporaryFilesBase = '${root.path}${Platform.pathSeparator}tmp';
    Directory(debugTemporaryFilesBase!).createSync();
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

  final signOuts = <String, Future<void> Function(NetCache cache)>{
    'clearAuthorized': (cache) => cache.clearAuthorized(),
    'clearAuthorizedKeys': (cache) => cache.clearAuthorizedKeys(),
    'clear': (cache) => cache.clear(),
    'removeWhere with forSignOut': (cache) =>
        cache.removeWhere((_) => true, forSignOut: true),
  };
  final stores = <String, CacheStore Function()>{
    'MemoryStore': () => MemoryStore(maxBytes: 1 << 20),
    'DiskStore': () => DiskStore(
      Directory('${root.path}${Platform.pathSeparator}cache'),
      maxBytes: 1 << 20,
      flushDelay: Duration.zero,
    ),
  };

  /// A cache whose HTTP client adds the credentials by itself, and a server
  /// that waits for [answer] with its first response: before its headers, or
  /// in the middle of its [body]. The body of each response is its number.
  Harness harness(CacheStore store, Completer<void> answer, {bool? body}) {
    final h = Harness(store: store, isAuthorized: (_) => true);
    addTearDown(h.close);
    addTearDown(() {
      if (!answer.isCompleted) answer.complete();
    });
    var requests = 0;
    h.serve((_) async {
      final n = ++requests;
      if (n == 1 && body == false) await answer.future;
      Stream<List<int>> parts() async* {
        yield utf8.encode('response');
        if (n == 1 && body == true) await answer.future;
        yield utf8.encode(' $n');
      }

      return FakeResponse(
        200,
        body: parts(),
        headers: {
          'date': httpDate(h.clock.now()),
          'cache-control': 'max-age=600',
        },
      );
    });
    return h;
  }

  /// Waits until [h] sent [count] requests, and then for what it does next.
  Future<void> sent(Harness h, int count) async {
    final waited = Stopwatch()..start();
    while (h.requests < count) {
      if (waited.elapsed > const Duration(seconds: 5)) {
        fail('${h.requests} requests were sent, and not $count.');
      }
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
    await settle();
  }

  /// The files that hold the body of the response with the number 1.
  List<String> filesOfFirst() => [
    for (final file in root.listSync(recursive: true).whereType<File>())
      if (utf8
          .decode(file.readAsBytesSync(), allowMalformed: true)
          .contains('response 1'))
        file.path,
  ];

  final files = <String, Future<CachedFile> Function(NetCache cache)>{
    'getFile': (cache) => cache.getFile(uri),
    'download': (cache) async => (await cache.download(uri).last).file!,
  };

  for (final MapEntry(key: how, value: signOut) in signOuts.entries) {
    for (final MapEntry(key: name, value: store) in stores.entries) {
      for (final body in [false, true]) {
        final what = body ? 'body' : 'response';
        for (final MapEntry(key: way, value: getFile) in files.entries) {
          test('$how, $name: a $way made after it shares nothing with one '
              'that waits for its $what, which leaves no file', () async {
            final answer = Completer<void>();
            final h = harness(store(), answer, body: body);
            final before = getFile(h.cache);
            before.ignore();
            await sent(h, 1);
            await signOut(h.cache);
            final next = getFile(h.cache)..ignore();
            await sent(h, 2);
            final after = await next;
            expect(await after.file.readAsString(), 'response 2');
            answer.complete();
            await expectLater(
              before,
              throwsA(isA<NetCacheCancelledException>()),
            );
            // Nor is it asked for again.
            expect(h.requests, 2);
            await h.cache.flush();
            expect(filesOfFirst(), isEmpty);
            expect(await after.file.readAsString(), 'response 2');
            after.release();
            expect((await h.get()).body, 'response 2');
            expect(h.requests, 2);
          });
        }
      }
    }

    test('$how: a request through a NetCacheProxy made after it shares '
        'nothing with one made before it', () async {
      final answer = Completer<void>();
      final h = harness(MemoryStore(), answer, body: false);
      final proxy = await NetCacheProxy.start(cache: h.cache);
      addTearDown(proxy.close);
      final client = HttpClient();
      addTearDown(() => client.close(force: true));
      Future<String> read() async {
        final request = await client.getUrl(proxy.urlFor(uri));
        return utf8.decodeStream(await request.close());
      }

      final before = read()..ignore();
      await sent(h, 1);
      await signOut(h.cache);
      final after = read()..ignore();
      await sent(h, 2);
      expect(await after, 'response 2');
      answer.complete();
      await before.then((_) {}, onError: (_) {});
      await h.cache.flush();
      expect(await read(), 'response 2');
      expect(h.requests, 2);
    });
  }

  test('a sign-out of a shared cache writes and removes no file', () async {
    final h = Harness(store: stores['DiskStore']!(), shared: true);
    addTearDown(h.close);
    h.serve(
      (_) => FakeResponse(
        200,
        body: 'of anyone',
        headers: {'cache-control': 'public, max-age=600'},
      ),
    );
    Map<String, (int, DateTime)> files() => {
      for (final file in root.listSync(recursive: true).whereType<File>())
        file.path: (file.lengthSync(), file.lastModifiedSync()),
    };

    await h.cache.get(uri, headers: {'authorization': 'Bearer A'});
    await h.cache.flush();
    final before = files();
    expect(before, isNotEmpty);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(await h.cache.clearAuthorized(), 0);
    expect(await h.cache.clearAuthorizedKeys(), isEmpty);
    await h.cache.flush();
    expect(files(), before);
    final kept = await h.cache.get(uri, policy: CachePolicy.cacheOnly);
    expect(kept.body, 'of anyone');
  });
}
