// A directory that no store has used (it has no index file) and whose
// folders that a `DiskStore` empties hold something that is not the
// store's: the store does not open it, and deletes nothing there, also at
// a sign-out. A directory that a store used works as before.
@TestOn('vm')
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:net_cache/io.dart';
import 'package:net_cache/net_cache.dart';
import 'package:net_cache/testing.dart';
import 'package:test/test.dart';

final _time = DateTime.utc(2026);

CacheEntry _entry(String id, int size, {bool authorized = false}) => CacheEntry(
  id: id,
  key: 'https://example.com/$id',
  url: Uri.parse('https://example.com/$id'),
  statusCode: 200,
  headers: const {'content-type': 'text/plain'},
  requestTime: _time,
  responseTime: _time,
  storedAt: _time,
  lastAccessedAt: _time,
  size: size,
  authorized: authorized,
);

/// The folders that a store empties when it opens.
const _folders = ['data', 'headers', 'partial', 'tmp', 'files'];

void main() {
  late Directory root;

  setUp(() async {
    // Resolved, as a DiskStore takes it for the paths of its files (on
    // macOS the temporary directory is behind a link).
    root = Directory(
      (await Directory.systemTemp.createTemp('net_cache_foreign'))
          .resolveSymbolicLinksSync(),
    );
  });

  tearDown(() async {
    try {
      await root.delete(recursive: true);
    } on FileSystemException {
      // Already gone.
    }
  });

  String at(String name) =>
      '${root.path}${Platform.pathSeparator}'
      '${name.replaceAll('/', Platform.pathSeparator)}';

  Future<void> place(String name) async {
    final file = File(at(name));
    await file.parent.create(recursive: true);
    await file.writeAsString('kept');
  }

  DiskStore store({
    bool fallbackToMemory = false,
    StoreCipher? cipher,
    List<NetLogRecord>? logs,
    List<Object>? errors,
  }) => DiskStore(
    root,
    maxBytes: 1 << 20,
    fallbackToMemory: fallbackToMemory,
    flushDelay: Duration.zero,
    cipher: cipher,
    logLevel: logs == null ? LogLevel.none : LogLevel.warning,
    onLog: logs?.add,
    onError: errors == null ? null : (error, _) => errors.add(error),
  );

  /// Stores an entry whose id is of the form that `NetCache` gives (64 hex
  /// digits, [letter] repeated).
  Future<void> write(
    DiskStore s,
    String letter, {
    bool authorized = false,
  }) async {
    final bytes = Uint8List.fromList('body of $letter'.codeUnits);
    final entry = _entry(letter * 64, bytes.length, authorized: authorized);
    final writer = await s.openWrite(entry);
    writer.add(bytes);
    await writer.commit(entry);
  }

  /// The files under [name], by their paths below the directory.
  Future<List<String>> filesIn(String name) async {
    final dir = Directory(at(name));
    if (!await dir.exists()) return [];
    return [
      await for (final item in dir.list(recursive: true))
        if (item is File)
          item.path
              .substring(root.path.length + 1)
              .replaceAll(Platform.pathSeparator, '/'),
    ]..sort();
  }

  Matcher refusal(String folder) => isA<NetCacheStoreException>().having(
    (e) => e.message,
    'message',
    allOf(contains('"$folder"'), contains('Nothing there was deleted')),
  );

  group('a directory with no index', () {
    for (final folder in _folders) {
      test('is not opened when its $folder folder holds a file that is not '
          "the store's, and the file stays", () async {
        await place('$folder/notes.txt');
        final s = store();
        await expectLater(
          s.entries(),
          throwsA(
            allOf(
              refusal(folder),
              isA<NetCacheStoreException>().having(
                (e) => e.message,
                'message',
                contains(
                  'holds 1 item that is not the cache\'s (such as '
                  '"notes.txt")',
                ),
              ),
            ),
          ),
        );
        await s.close();
        expect(await filesIn(folder), ['$folder/notes.txt']);
        expect(File(at('index')).existsSync(), isFalse);
      });
    }

    test('is not opened when a folder holds a folder, also an empty one, '
        'and it stays', () async {
      await Directory(at('tmp/mine')).create(recursive: true);
      final s = store();
      await expectLater(s.entries(), throwsA(refusal('tmp')));
      await s.close();
      expect(Directory(at('tmp/mine')).existsSync(), isTrue);
    });

    test('is not opened when one of the names is a file', () async {
      await place('files');
      final s = store();
      await expectLater(
        s.entries(),
        throwsA(
          allOf(
            refusal('files'),
            isA<NetCacheStoreException>().having(
              (e) => e.message,
              'message',
              allOf(
                contains('"files" in it is not a folder'),
                endsWith('or move "files" away'),
              ),
            ),
          ),
        ),
      );
      await s.close();
      expect(File(at('files')).readAsStringSync(), 'kept');
    });

    test('is not opened with a cipher either', () async {
      await place('data/sub/deep.txt');
      final s = store(cipher: InsecureTestCipher());
      await expectLater(s.entries(), throwsA(refusal('data')));
      await s.close();
      expect(await filesIn('data'), ['data/sub/deep.txt']);
    });

    test('works in memory with fallbackToMemory, says why, and deletes '
        'nothing there', () async {
      await place('headers/notes.txt');
      final logs = <NetLogRecord>[];
      final s = store(fallbackToMemory: true, logs: logs);
      await write(s, 'a');
      expect(s.isUsingMemoryFallback, isTrue);
      expect(await s.entryCount(), 1);
      expect(logs.map((r) => '${r.error}'), contains(contains('"headers"')));
      await s.close();
      expect(await filesIn('headers'), ['headers/notes.txt']);
      expect(await filesIn('data'), isEmpty);
    });

    test('a sign-out deletes the files of an earlier run whose index went, '
        "and keeps the others", () async {
      final first = store();
      await write(first, 'a', authorized: true);
      await write(first, 'b');
      await first.close();
      final stored = await filesIn('data');
      expect(stored, hasLength(2));
      await File(at('index')).delete();
      await place('data/notes.txt');
      await Directory(at('partial/mine')).create(recursive: true);
      final errors = <Object>[];
      final s = store(fallbackToMemory: true, errors: errors);
      final cache = NetCache(store: s, logLevel: LogLevel.none);
      expect(await cache.clearAuthorized(), 0);
      await cache.close();
      // The open, and nothing of the sign-out.
      expect(errors, [refusal('data')]);
      expect(await filesIn('data'), ['data/notes.txt']);
      expect(await filesIn('headers'), isEmpty);
      expect(Directory(at('partial/mine')).existsSync(), isTrue);
    });

    test('is opened as before when it holds only files of the store '
        '(of an earlier run whose index went)', () async {
      final first = store();
      await write(first, 'a');
      await first.close();
      await File(at('index')).delete();
      final s = store();
      expect(await s.entries(), isEmpty);
      expect(s.isUsingMemoryFallback, isFalse);
      await write(s, 'b');
      await s.close();
      expect(await filesIn('data'), hasLength(1));
    });

    test('is opened as before when it holds only files of every form of '
        "the store's names", () async {
      final h = 'a' * 64;
      final names = [
        'data/$h-1',
        'data/$h-2.jpg',
        'headers/$h-1',
        'partial/$h.json',
        'partial/$h.json.tmp',
        'partial/$h-3.body',
        'tmp/1700000000000000-1f2e.part',
        'tmp/$h-4.1f2e.headers',
        'files/$h-a-1',
        'files/$h-a-2.jpg',
        // Being written.
        'files/$h-a-3.jpg.part',
        // Of a store with a cipher.
        'files/${'b' * 32}-a-4.mp4',
      ];
      for (final name in names) {
        await place(name);
      }
      final s = store();
      expect(await s.entries(), isEmpty);
      expect(s.isUsingMemoryFallback, isFalse);
      await s.close();
    });

    test('is opened when its folders hold only files that a system writes '
        'there, which go as the files of the store do', () async {
      final names = [
        'data/.DS_Store',
        'files/Thumbs.db',
        'headers/._${'a' * 64}-1',
        'tmp/desktop.ini',
        'partial/.DS_Store',
      ];
      for (final name in names) {
        await place(name);
      }
      final s = store();
      expect(await s.entries(), isEmpty);
      expect(s.isUsingMemoryFallback, isFalse);
      await write(s, 'a');
      expect(await s.entryCount(), 1);
      await s.flush();
      bool anyLeft() => names.any((name) => File(at(name)).existsSync());
      for (var i = 0; i < 100 && anyLeft(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      await s.close();
      expect([
        for (final name in names)
          if (File(at(name)).existsSync()) name,
      ], isEmpty);
    });

    test('is not opened when a folder holds a folder with the name of such '
        'a file, or a file whose name only starts with a dot', () async {
      await Directory(at('data/.DS_Store')).create(recursive: true);
      await place('headers/.hidden');
      final s = store();
      await expectLater(s.entries(), throwsA(refusal('data')));
      await s.close();
      await Directory(at('data/.DS_Store')).delete();
      final t = store();
      await expectLater(t.entries(), throwsA(refusal('headers')));
      await t.close();
      expect(Directory(at('data')).listSync(), isEmpty);
      expect(await filesIn('headers'), ['headers/.hidden']);
    });

    test('names the folder, how many items there are not the store\'s and '
        'one of them, and what to do', () async {
      await place('data/one.txt');
      await place('data/two.txt');
      await place('data/.DS_Store');
      final s = store();
      await expectLater(
        s.entries(),
        throwsA(
          isA<NetCacheStoreException>().having(
            (e) => e.message,
            'message',
            allOf(
              contains(
                'its folder "data" holds 2 items that are not the cache\'s '
                '(such as "',
              ),
              anyOf(contains('"one.txt"'), contains('"two.txt"')),
              contains(
                'Give the store a directory of its own, or empty the folder '
                '"data"',
              ),
            ),
          ),
        ),
      );
      await s.close();
      expect(await filesIn('data'), [
        'data/.DS_Store',
        'data/one.txt',
        'data/two.txt',
      ]);
    });

    test('is not opened when it has a folder named index', () async {
      await Directory(at('index')).create();
      await place('data/notes.txt');
      final s = store();
      await expectLater(s.entries(), throwsA(refusal('index')));
      await s.close();
      expect(await filesIn('data'), ['data/notes.txt']);
    });

    for (final (fallbackToMemory, link) in [
      (false, false),
      (true, false),
      (false, true),
    ]) {
      test('with only ${link ? 'a link' : 'a folder'} named index, is not '
          'opened, says to move it away, and its sign-out and close tell '
          'nothing else and delete nothing there (fallbackToMemory: '
          '$fallbackToMemory)', () async {
        final elsewhere = await Directory.systemTemp.createTemp(
          'net_cache_foreign_link',
        );
        addTearDown(() => elsewhere.delete(recursive: true));
        final target = File(
          '${elsewhere.path}${Platform.pathSeparator}page.html',
        );
        if (link) {
          await target.writeAsString('kept');
          await Link(at('index')).create(target.path);
        } else {
          await place('index/page.html');
        }
        await place('notes.txt');
        final errors = <Object>[];
        final s = store(fallbackToMemory: fallbackToMemory, errors: errors);
        final cacheErrors = <Object>[];
        final cache = NetCache(
          store: s,
          logLevel: LogLevel.none,
          onError: (error, _) => cacheErrors.add(error),
        );
        expect(await cache.clearAuthorized(), 0);
        await cache.close();
        // One error: the cache's, or with fallbackToMemory the store's.
        expect(
          [...errors, ...cacheErrors],
          allOf(
            hasLength(1),
            everyElement(
              isA<NetCacheStoreException>()
                  .having((e) => e.incompleteClear, 'incompleteClear', isNull)
                  .having(
                    (e) => e.message,
                    'message',
                    allOf(
                      contains('"index" in it is not a file'),
                      contains('move "index" away'),
                      contains('Nothing there was deleted'),
                    ),
                  ),
            ),
          ),
        );
        if (link) {
          expect(await Link(at('index')).target(), target.path);
          expect(await target.readAsString(), 'kept');
        } else {
          expect(await filesIn('index'), ['index/page.html']);
        }
        expect(File(at('notes.txt')).existsSync(), isTrue);
      }, skip: link && Platform.isWindows ? 'A link needs rights there' : null);
    }

    test('a sign-out keeps the files of other names in the folder of parts, '
        "and deletes the store's", () async {
      final h = 'c' * 64;
      for (final name in [
        'partial/$h.json',
        'partial/$h.json.tmp',
        'partial/$h-1.body',
        'partial/notes.json',
        'partial/notes.json.tmp',
      ]) {
        await place(name);
      }
      final s = store(fallbackToMemory: true);
      final cache = NetCache(store: s, logLevel: LogLevel.none);
      await cache.clearAuthorized();
      await cache.close();
      expect(await filesIn('partial'), [
        'partial/notes.json',
        'partial/notes.json.tmp',
      ]);
    });

    test('getFile of a cache whose store throws does not use its files '
        'folder, and deletes nothing there', () async {
      await place('files/notes.txt');
      final old = DateTime.now().subtract(const Duration(days: 2));
      await File(at('files/notes.txt')).setLastModified(old);
      final cache = NetCache(
        store: store(),
        client: MockClient(
          (request) async => http.Response(
            'body',
            200,
            headers: {'cache-control': 'max-age=60'},
            request: request,
          ),
        ),
        memoryMaxBytes: 0,
        logLevel: LogLevel.none,
        onError: (_, _) {},
      );
      final returned = await cache.getFile(Uri.parse('https://example.com/a'));
      expect(await returned.file.readAsString(), 'body');
      expect(returned.file.path, isNot(startsWith(root.path)));
      returned.release();
      await cache.close();
      expect(await filesIn('files'), ['files/notes.txt']);
    });

    test('is opened as before when only its other folders and files are '
        'not the store\'s, which stay', () async {
      await place('other/notes.txt');
      await place('notes.txt');
      final s = store();
      await write(s, 'a');
      expect(await s.entryCount(), 1);
      await s.close();
      expect(await filesIn('other'), ['other/notes.txt']);
      expect(File(at('notes.txt')).existsSync(), isTrue);
    });
  });

  test('a directory that a store used deletes, when it opens, the files in '
      'its folders that no entry names, as before', () async {
    final first = store();
    await write(first, 'a');
    await first.close();
    await place('data/notes.txt');
    final s = store();
    expect(await s.entryCount(), 1);
    await s.flush();
    for (var i = 0; i < 100 && File(at('data/notes.txt')).existsSync(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(File(at('data/notes.txt')).existsSync(), isFalse);
    await s.close();
  });
}
