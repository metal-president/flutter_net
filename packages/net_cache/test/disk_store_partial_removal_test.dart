// A DiskStore whose files of the part of an interrupted download cannot be
// deleted: `removePartial` throws, so that the sign-out that asked for it
// tells it, and a later `removePartial` of the same key deletes what is
// left; a clear tells it as a sign-out that is not complete.
@TestOn('vm')
library;

import 'dart:io';

import 'package:net_cache/io.dart';
import 'package:net_cache/net_cache.dart';
import 'package:test/test.dart';

import 'continue_downloads.dart';

void main() {
  late Directory root;
  late Directory directory;
  late bool refused;
  late bool renameRefused;

  setUp(() {
    continueDownloads();
    // Resolved, as a DiskStore takes it for the paths of its files (on
    // macOS the temporary directory is behind a link).
    root = Directory(
      Directory.systemTemp
          .createTempSync('net_cache_part_removal')
          .resolveSymbolicLinksSync(),
    );
    directory = Directory('${root.path}${Platform.pathSeparator}cache');
    refused = false;
    renameRefused = false;
    DiskStore.debugRetryOnNoPlatform = true;
    DiskStore.debugBeforeFileOperation = (operation, path) async {
      final partial =
          '${directory.path}${Platform.pathSeparator}partial'
          '${Platform.pathSeparator}';
      if (refused && operation == 'delete' && path.startsWith(partial)) {
        throw FileSystemException('Refused by the test', path);
      }
      if (renameRefused &&
          operation == 'rename' &&
          RegExp(r'index\.[0-9a-f]+\.tmp$').hasMatch(path)) {
        throw FileSystemException('Refused by the test', path);
      }
    };
  });

  tearDown(() {
    DiskStore.debugBeforeFileOperation = null;
    DiskStore.debugRetryOnNoPlatform = false;
    try {
      root.deleteSync(recursive: true);
    } on FileSystemException {
      // Left to the system (a file still open on Windows).
    }
  });

  DiskStore store({List<Object>? errors}) {
    final s = DiskStore(
      directory,
      maxBytes: 1 << 20,
      flushDelay: const Duration(hours: 1),
      logLevel: LogLevel.none,
      onError: errors == null ? null : (error, _) => errors.add(error),
    );
    addTearDown(s.close);
    return s;
  }

  /// The files in the directory of the parts.
  List<String> partFiles() {
    final partial = Directory(
      '${directory.path}${Platform.pathSeparator}partial',
    );
    return partial.existsSync()
        ? [
            for (final item in partial.listSync())
              if (item is File) item.path,
          ]
        : const [];
  }

  test('a removePartial whose files cannot be deleted throws, and the part '
      'is not listed, nor read, while the store runs', () async {
    final s = store();
    final part = await _keepPart(s, 0);
    expect(partFiles(), isNotEmpty);
    refused = true;
    await expectLater(
      s.removePartial(part.key),
      throwsA(isA<NetCacheStoreException>()),
    );
    expect(partFiles(), isNotEmpty);
    expect(await s.partialBodies(), isEmpty);
    expect(await s.partialBody(part.key), isNull);
    expect(await s.openReadPartial(part), isNull);
  });

  test('a removePartial that comes once the files can be deleted deletes '
      'what an earlier one left, and returns', () async {
    final s = store();
    final part = await _keepPart(s, 0);
    refused = true;
    await expectLater(
      s.removePartial(part.key),
      throwsA(isA<NetCacheStoreException>()),
    );
    // Still refused: it throws again.
    await expectLater(
      s.removePartial(part.key),
      throwsA(isA<NetCacheStoreException>()),
    );
    refused = false;
    await s.removePartial(part.key);
    expect(partFiles(), isEmpty);
    // Nothing more to delete.
    await s.removePartial(part.key);
  });

  test('a removePartial after a clear that could neither delete the part '
      'nor put its index in place throws while the files of the part are '
      'left, and returns once they are deleted', () async {
    final s = store();
    final part = await _keepPart(s, 0);
    refused = true;
    await expectLater(
      s.removePartial(part.key),
      throwsA(isA<NetCacheStoreException>()),
    );
    // The clear forgets the part, but its files are still there.
    renameRefused = true;
    await expectLater(s.clear(), throwsA(isA<FileSystemException>()));
    renameRefused = false;
    await expectLater(
      s.removePartial(part.key),
      throwsA(isA<NetCacheStoreException>()),
    );
    refused = false;
    await s.removePartial(part.key);
    expect(partFiles().where((path) => path.endsWith('.json')), isEmpty);
  });

  test('a new part of a key keeps its metadata file after a flush, when '
      'the one of the part before could not be deleted', () async {
    var s = store();
    final part = await _keepPart(s, 0);
    refused = true;
    await expectLater(
      s.removePartial(part.key),
      throwsA(isA<NetCacheStoreException>()),
    );
    // A new download of the key is interrupted: its part is kept, under
    // the name of the metadata file of before.
    await _keepPart(s, 0);
    refused = false;
    await s.flush();
    await s.close();
    s = store();
    expect(await s.partialBodies(), hasLength(1));
  });

  test('a removePartial of a key without a part returns', () async {
    final s = store();
    await _keepPart(s, 0);
    refused = true;
    await s.removePartial('https://example.com/other');
  });

  test('a clear whose files of a part cannot be deleted tells onError that '
      'it is not complete', () async {
    final errors = <Object>[];
    final s = store(errors: errors);
    await _keepPart(s, 0);
    refused = true;
    await s.clear();
    expect(partFiles(), isNotEmpty);
    expect(errors, [
      isA<NetCacheStoreException>().having(
        (e) => e.incompleteClear,
        'incompleteClear',
        CacheClearScope.all,
      ),
    ]);
  });
}

/// Keeps a part of 3 bytes for the key `https://example.com/$i`, of an
/// authorized request.
Future<CacheEntry> _keepPart(DiskStore s, int i) async {
  final t0 = DateTime.utc(2026);
  final key = 'https://example.com/$i';
  final part = CacheEntry(
    id: 'id$i',
    key: key,
    url: Uri.parse(key),
    statusCode: 200,
    headers: const {
      'etag': '"v1"',
      'accept-ranges': 'bytes',
      'content-length': '10',
    },
    requestTime: t0,
    responseTime: t0,
    storedAt: t0,
    lastAccessedAt: t0,
    size: 3,
    authorized: true,
  );
  final writer = await s.openWrite(part);
  writer.add([1, 2, 3]);
  expect(await s.keepPartial(writer, part), isTrue);
  return part;
}
