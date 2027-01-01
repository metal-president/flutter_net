// An interrupted download starts from the beginning: nothing of it is kept,
// and nothing that an earlier version kept is used.
@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:net_cache/io.dart';
import 'package:net_cache/net_cache.dart';
import 'package:net_cache/src/resuming.dart';
import 'package:net_cache/testing.dart';
import 'package:test/test.dart';

import 'helpers.dart';
import 'interrupted_downloads.dart';

const _size = 10;
const _received = 7;

final _removals = <String, Future<Object?> Function(NetCache cache)>{
  'nothing': (_) async => null,
  'remove': (cache) => cache.remove(uri),
  'removeWhere': (cache) => cache.removeWhere((_) => true),
  'removeWhere for a sign-out': (cache) =>
      cache.removeWhere((_) => true, forSignOut: true),
  'clearAuthorized': (cache) => cache.clearAuthorized(),
  'clear': (cache) => cache.clear(),
};

void main() {
  late Directory root;
  var stores = 0;

  setUp(() async {
    root = Directory(
      (await Directory.systemTemp.createTemp('net_cache_interrupted'))
          .resolveSymbolicLinksSync(),
    );
  });
  tearDown(() => root.delete(recursive: true));

  DiskStore disk() =>
      DiskStore(root, maxBytes: 8 << 20, flushDelay: Duration.zero);

  /// The files of parts, and those that a writer left.
  List<String> files() => [
    for (final file in root.listSync(recursive: true))
      if (file is File &&
          (file.parent.path.endsWith('${Platform.pathSeparator}partial') ||
              file.parent.path.endsWith('${Platform.pathSeparator}tmp')))
        file.path.substring(root.path.length),
  ];

  /// Answers with a body of [letter], or the rest of one: with [breaks], its
  /// connection breaks after [_received] bytes once that completes. The
  /// `Range` headers of the requests go to [ranges].
  void serve(
    Harness h,
    String letter,
    List<String?> ranges, {
    Future<void>? breaks,
  }) {
    h.serve((request) {
      final range = request.headers['range'];
      ranges.add(range);
      final from = range == null
          ? 0
          : int.parse(range.substring(6, range.length - 1));
      final body = StreamController<List<int>>()
        ..add(
          List.filled(
            (breaks == null ? _size : _received) - from,
            letter.codeUnitAt(0),
          ),
        );
      if (breaks == null) {
        unawaited(body.close());
      } else {
        unawaited(
          breaks.then((_) {
            body.addError(http.ClientException('Connection reset'));
            return body.close();
          }),
        );
      }
      return FakeResponse(
        range == null ? 200 : 206,
        body: body.stream,
        contentLength: _size - from,
        headers: {
          'date': httpDate(h.clock.now()),
          'cache-control': 'max-age=600',
          'accept-ranges': 'bytes',
          'last-modified': 'Sat, 28 Feb 2026 12:00:00 GMT',
          if (range != null) 'content-range': 'bytes $from-${_size - 1}/$_size',
        },
      );
    });
  }

  final reads = <String, Future<void> Function(Harness h)>{
    'get': (h) => h.get(),
    'getFile': (h) async => (await h.cache.getFile(uri)).release(),
    'prefetch': (h) async {
      if (!await h.cache.prefetch(uri)) throw StateError('Not stored.');
    },
  };
  for (final MapEntry(key: how, value: read) in reads.entries) {
    test('$how: a download whose connection broke is not kept, and starts '
        'from the beginning', () async {
      final h = Harness(
        store: disk(),
        resume: const ResumeOptions(minBytes: 1),
      );
      addTearDown(h.close);
      final ranges = <String?>[];
      serve(h, 'A', ranges, breaks: Future.value());
      await expectLater(read(h), throwsA(anything));
      await settle();
      await h.cache.flush();
      expect(await h.cache.store.partialBodies(), isEmpty);
      expect(files(), isEmpty);
      serve(h, 'B', ranges);
      await read(h);
      final response = await h.get(policy: CachePolicy.cacheOnly);
      expect(response.body, 'B' * _size);
      expect(ranges, [null, null]);
    });
  }

  test('a download that the app cancelled is not kept, and starts from the '
      'beginning', () async {
    final h = Harness(store: disk(), resume: const ResumeOptions(minBytes: 1));
    addTearDown(h.close);
    final ranges = <String?>[];
    serve(h, 'A', ranges, breaks: Completer<void>().future);
    final response = await h.cache.send(http.Request('GET', uri));
    // The first bytes; the reader leaves then.
    expect(await response.stream.first, isNotEmpty);
    await settle();
    await h.cache.flush();
    expect(files(), isEmpty);
    serve(h, 'B', ranges);
    final again = await h.get();
    expect(again.body, 'B' * _size);
    expect(again.cacheInfo.resumedFrom, isNull);
    expect(ranges, [null, null]);
  });

  group('with a part that an earlier version left in the directory', () {
    setUp(() async {
      debugContinuesDownloads = true;
      try {
        final h = Harness(
          store: disk(),
          resume: const ResumeOptions(minBytes: 1),
        );
        serve(h, 'A', [], breaks: Future.value());
        for (final headers in <Map<String, String>>[
          {},
          {'authorization': 'Bearer A'},
        ]) {
          await expectLater(
            h.get(headers: headers, cacheKey: 'k${headers.length}'),
            throwsA(isA<NetCacheNetworkException>()),
          );
        }
        // A cache that closes drops a part that it does not hold yet.
        while ((await h.cache.store.partialBodies()).length < 2) {
          await settle();
        }
        await h.close();
      } finally {
        debugContinuesDownloads = false;
      }
      expect(files(), hasLength(4));
    });

    test('the store deletes its files as it opens, and the next download '
        'starts from the beginning', () async {
      final h = Harness(
        store: disk(),
        resume: const ResumeOptions(minBytes: 1),
      );
      addTearDown(h.close);
      expect(await h.cache.store.partialBodies(), isEmpty);
      expect(files(), isEmpty);
      final ranges = <String?>[];
      serve(h, 'B', ranges);
      expect((await h.get(cacheKey: 'k0')).body, 'B' * _size);
      expect(
        (await h.get(
          headers: {'authorization': 'Bearer B'},
          cacheKey: 'k1',
        )).body,
        'B' * _size,
      );
      expect(ranges, [null, null]);
    });

    test('a part whose files cannot be deleted is not continued, and they '
        'are deleted when they can be', () async {
      DiskStore.debugBeforeFileOperation = (operation, path) async {
        if (operation == 'delete' && path.contains('partial')) {
          throw FileSystemException('In use', path);
        }
      };
      addTearDown(() => DiskStore.debugBeforeFileOperation = null);
      var h = Harness(store: disk(), resume: const ResumeOptions(minBytes: 1));
      final ranges = <String?>[];
      serve(h, 'B', ranges);
      expect((await h.get(cacheKey: 'k0')).body, 'B' * _size);
      expect(ranges, [null]);
      expect(await h.cache.store.partialBodies(), isEmpty);
      await h.cache.flush();
      expect(files(), hasLength(4));
      // A sign-out and a clear tell that they are still there.
      await h.cache.clearAuthorized();
      final told = h.errors.single as NetCacheStoreException;
      expect(told.incompleteClear, CacheClearScope.authorized);
      expect(told.message, contains('4 files of partial bodies'));
      h.errors.clear();
      await h.cache.clear();
      expect(
        (h.errors.single as NetCacheStoreException).incompleteClear,
        CacheClearScope.all,
      );
      expect(files(), hasLength(4));
      await h.close();
      DiskStore.debugBeforeFileOperation = null;
      h = Harness(store: disk());
      addTearDown(h.close);
      await h.cache.open();
      expect(files(), isEmpty);
    });

    test('a sign-out deletes the files of a part that could not be deleted '
        'when the store opened', () async {
      DiskStore.debugBeforeFileOperation = (operation, path) async {
        if (operation == 'delete' && path.contains('partial')) {
          throw FileSystemException('In use', path);
        }
      };
      addTearDown(() => DiskStore.debugBeforeFileOperation = null);
      final h = Harness(store: disk());
      addTearDown(h.close);
      await h.cache.open();
      expect(files(), hasLength(4));
      DiskStore.debugBeforeFileOperation = null;
      await h.cache.clearAuthorized();
      expect(h.errors, isEmpty);
      expect(files(), isEmpty);
    });

    test(
      'a sign-out deletes its files when the store works in memory',
      () async {
        final holder = disk();
        // Before that store deletes them.
        DiskStore.debugBeforeFileOperation = (operation, path) async {
          if (operation == 'delete' && path.contains('partial')) {
            throw FileSystemException('In use', path);
          }
        };
        addTearDown(() => DiskStore.debugBeforeFileOperation = null);
        await holder.entries();
        final h = Harness(
          store: DiskStore(root, maxBytes: 8 << 20, fallbackToMemory: true),
        );
        addTearDown(h.close);
        await h.cache.entries();
        await holder.close();
        DiskStore.debugBeforeFileOperation = null;
        expect(files(), hasLength(4));
        await h.cache.clearAuthorized();
        expect(h.errors, isEmpty);
        expect(files(), isEmpty);
      },
    );
  });

  group('with a store of the app that keeps parts', () {
    for (final MapEntry(key: how, value: remove) in _removals.entries) {
      for (final refuses in [false, true]) {
        test('$how${refuses ? ', which it refuses' : ''}: the cache asks for '
            'none, and removes those that it holds', () async {
          final store = KeepingStore(disk())..refuses = refuses;
          // Two caches that use it, as an app may have them.
          final caches = [
            for (var i = 0; i < 2; i++)
              Harness(store: store, resume: const ResumeOptions(minBytes: 1)),
          ];
          addTearDown(() async {
            store.refuses = false;
            for (final h in caches) {
              await h.close();
            }
          });
          final now = caches.first.clock.now();
          store.parts[url] = CacheEntry(
            id: 'part',
            key: url,
            url: uri,
            statusCode: 200,
            headers: const {
              'content-length': '$_size',
              'last-modified': 'Sat, 28 Feb 2026 12:00:00 GMT',
              'accept-ranges': 'bytes',
            },
            requestTime: now,
            responseTime: now,
            storedAt: now,
            lastAccessedAt: now,
            size: _received,
          );
          // A download that breaks after the removal, in the other cache.
          final breaks = Completer<void>();
          final ranges = <String?>[];
          serve(caches.last, 'A', ranges, breaks: breaks.future);
          final read = expectLater(
            caches.last.get(),
            throwsA(isA<NetCacheNetworkException>()),
          );
          await settle();
          try {
            await remove(caches.first.cache);
          } on StateError {
            // A clear that the store refuses.
          }
          breaks.complete();
          await read;
          for (final h in caches) {
            serve(h, 'B', ranges);
            expect((await h.get(policy: CachePolicy.reload)).body, 'B' * _size);
          }
          expect(ranges, everyElement(isNull));
          expect(store.asked, isNot(contains('keepPartial')));
          expect(store.asked, isNot(contains('openReadPartial')));
          store.refuses = false;
          await caches.first.cache.trim();
          expect(store.parts, isEmpty);
        });
      }
    }
  });

  Directory another() =>
      Directory('${root.path}${Platform.pathSeparator}${stores++}');
  startsFromTheBeginning(
    'DiskStore',
    () => DiskStore(another(), maxBytes: 8 << 20, flushDelay: Duration.zero),
  );
  startsFromTheBeginning(
    'DiskStore that encrypts',
    () => DiskStore(
      another(),
      maxBytes: 8 << 20,
      flushDelay: Duration.zero,
      cipher: InsecureTestCipher(),
    ),
  );
  startsFromTheBeginning(
    'DiskStore that works in memory',
    () => DiskStore(
      // (Not a directory that it can make.)
      Directory('${(File('${another().path}.file')..createSync()).path}/none'),
      maxBytes: 8 << 20,
      fallbackToMemory: true,
    ),
  );
  startsFromTheBeginning(
    'a store of the app that keeps parts, with a DiskStore',
    () => KeepingStore(DiskStore(another(), maxBytes: 8 << 20)),
  );

  test('a DiskStore tells that it keeps no parts', () async {
    final report = await checkStoreConformance(
      () => DiskStore(
        Directory('${root.path}${Platform.pathSeparator}${stores++}'),
        maxBytes: 8 << 20,
      ),
      reopen: (closed) =>
          DiskStore((closed as DiskStore).directory, maxBytes: 8 << 20),
    );
    expect(report.failures, isEmpty, reason: '$report');
    expect(report.skipped, isNotEmpty);
    expect(
      report.skipped.map((skip) => skip.reason),
      everyElement(contains('keepsPartialBodies')),
    );
  });
}
