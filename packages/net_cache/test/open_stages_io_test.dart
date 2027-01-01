// The stages of the open of a `DiskStore` (the owner file, the
// directories, what earlier runs left, the index and the parts of
// interrupted downloads): each one ends before the first read or write of
// the store, the index and the parts are read while the others run, and an
// open whose stage fails ends as it did when the reads did not run at the
// same time: with the error of the same stage, and nothing changed by the
// stages after it.
@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:net_cache/io.dart';
import 'package:net_cache/net_cache.dart';
import 'package:test/test.dart';

import 'continue_downloads.dart';

final _time = DateTime.utc(2026);

/// The part of an interrupted download of [id]: 3 of 10 bytes.
CacheEntry _part(String id) => CacheEntry(
  id: id,
  key: 'https://example.com/$id',
  url: Uri.parse('https://example.com/$id'),
  statusCode: 200,
  headers: const {
    'etag': '"v1"',
    'accept-ranges': 'bytes',
    'content-length': '10',
  },
  requestTime: _time,
  responseTime: _time,
  storedAt: _time,
  lastAccessedAt: _time,
  size: 3,
);

CacheEntry _entry(String id, int size) => CacheEntry(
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
);

void main() {
  late Directory root;

  setUp(() async {
    // Resolved, as a DiskStore takes it for the paths of its files (on
    // macOS the temporary directory is behind a link).
    root = Directory(
      (await Directory.systemTemp.createTemp('net_cache_open_stages'))
          .resolveSymbolicLinksSync(),
    );
  });

  tearDown(() async {
    DiskStore.debugBeforeFileOperation = null;
    try {
      await root.delete(recursive: true);
    } on FileSystemException {
      // Already gone.
    }
  });

  Directory dir() => Directory('${root.path}${Platform.pathSeparator}cache');

  String inDir(String name) =>
      '${dir().path}${Platform.pathSeparator}'
      '${name.replaceAll('/', Platform.pathSeparator)}';

  DiskStore store({
    bool fallbackToMemory = true,
    List<Object>? errors,
    List<NetLogRecord>? logs,
  }) => DiskStore(
    dir(),
    maxBytes: 1 << 20,
    fallbackToMemory: fallbackToMemory,
    flushDelay: Duration.zero,
    onError: errors == null ? null : (error, _) => errors.add(error),
    logLevel: logs == null ? LogLevel.none : LogLevel.warning,
    onLog: logs?.add,
  );

  Future<void> write(DiskStore s, String id, String body) async {
    final bytes = Uint8List.fromList(body.codeUnits);
    final writer = await s.openWrite(_entry(id, bytes.length));
    writer.add(bytes);
    await writer.commit(_entry(id, bytes.length));
  }

  Future<String?> read(DiskStore s, String id) async {
    final entry = await s.get(id);
    if (entry == null) return null;
    final stored = await s.openRead(entry);
    if (stored == null) return null;
    final bytes = <int>[];
    await for (final chunk in stored.body) {
      bytes.addAll(chunk);
    }
    return String.fromCharCodes(bytes);
  }

  /// Two entries, stored by an earlier run.
  Future<void> earlierRun() async {
    final s = store(fallbackToMemory: false);
    await write(s, 'a', 'body of a');
    await write(s, 'b', 'body of b');
    await s.flush();
    await s.close();
  }

  /// Keeps the part of an interrupted download of [id] (3 of 10 bytes).
  Future<void> keepPart(DiskStore s, String id) async {
    final part = _part(id);
    final writer = await s.openWrite(part);
    writer.add([1, 2, 3]);
    expect(await s.keepPartial(writer, part), isTrue);
  }

  /// The files in the directory of parts.
  List<String> partFiles() {
    final d = Directory(inDir('partial'));
    if (!d.existsSync()) return const [];
    return [
      for (final f in d.listSync())
        if (f is File) f.path,
    ]..sort();
  }

  /// The files that earlier runs left in the directory, and the
  /// content of each one: the index and the files of the entries.
  Future<Map<String, String>> stored() async {
    final out = <String, String>{};
    final index = File(inDir('index'));
    if (index.existsSync()) out['index'] = (await index.readAsBytes()).join();
    for (final name in ['data', 'headers']) {
      final d = Directory(inDir(name));
      if (!d.existsSync()) continue;
      await for (final item in d.list()) {
        if (item is File) {
          out[item.path] = (await item.readAsBytes()).join();
        }
      }
    }
    return out;
  }

  // What the directory holds instead of what a stage needs.
  final obstacles = <String, Future<void> Function(String Function(String))>{
    'the owner file cannot be written': (inDir) async {
      await File(inDir('owner')).delete();
      await Directory(inDir('owner')).create();
    },
    'the directory of bodies cannot be made': (inDir) async {
      await Directory(inDir('data')).delete(recursive: true);
      await File(inDir('data')).writeAsString('not a directory');
    },
    'the directory of headers cannot be made': (inDir) async {
      await Directory(inDir('headers')).delete(recursive: true);
      await File(inDir('headers')).writeAsString('not a directory');
    },
    'the directory of parts cannot be made': (inDir) async {
      final partial = Directory(inDir('partial'));
      if (partial.existsSync()) await partial.delete(recursive: true);
      await File(inDir('partial')).writeAsString('not a directory');
    },
  };
  final failingPaths = {
    'the owner file cannot be written': 'owner',
    'the directory of bodies cannot be made': 'data',
    'the directory of headers cannot be made': 'headers',
    'the directory of parts cannot be made': 'partial',
  };

  Matcher failedAt(String name) => isA<FileSystemException>().having(
    (e) => e.path,
    'path',
    endsWith('${Platform.pathSeparator}$name'),
  );

  group('each stage of the open ends before', () {
    // One of the stages is held; the first operation of the store does
    // not end before it is let go, and finds it done.
    final stages = <String, _Stage>{
      'the owner file is written': _Stage(
        hold: (inDir, gate) => IOOverrides.runZoned(
          gate.body,
          createFile: (path) {
            final file = Zone.root.run(() => File(path));
            return path == inDir('owner') && !gate.released
                ? _HeldFile(file, gate, writes: true)
                : file;
          },
        ),
        done: (inDir, before) async =>
            await File(inDir('owner')).readAsString() != before['owner'],
      ),
      'the index is read': _Stage(
        hold: (inDir, gate) => IOOverrides.runZoned(
          gate.body,
          createFile: (path) {
            final file = Zone.root.run(() => File(path));
            return path == inDir('index') && !gate.released
                ? _HeldFile(file, gate, writes: false)
                : file;
          },
        ),
        done: (inDir, before) async => true,
      ),
      'the directory of bodies is made': _Stage(
        hold: (inDir, gate) {
          // Not in the override: inDir makes a directory.
          final data = inDir('data');
          return IOOverrides.runZoned(
            gate.body,
            createDirectory: (path) {
              final d = Zone.root.run(() => Directory(path));
              return path == data && !gate.released
                  ? _HeldDirectory(d, gate)
                  : d;
            },
          );
        },
        done: (inDir, before) async => Directory(inDir('data')).existsSync(),
      ),
      'the parts of interrupted downloads are read': _Stage(
        hold: (inDir, gate) {
          // Not in the override: inDir makes a directory.
          final partial = inDir('partial');
          return IOOverrides.runZoned(
            gate.body,
            createDirectory: (path) {
              final d = Zone.root.run(() => Directory(path));
              return path == partial && !gate.released
                  ? _HeldDirectory(d, gate, lists: true)
                  : d;
            },
          );
        },
        done: (inDir, before) async => true,
      ),
      'tmp is emptied': _Stage.deleting(
        'tmp',
        done: (inDir, _) async => !File(inDir('tmp/left')).existsSync(),
      ),
      'files is emptied': _Stage.deleting(
        'files',
        done: (inDir, _) async => !File(inDir('files/left')).existsSync(),
      ),
      'a new index that an earlier run left is deleted': _Stage.deleting(
        'index.0123abcd.tmp',
        done: (inDir, _) async =>
            !File(inDir('index.0123abcd.tmp')).existsSync(),
      ),
      'a damaged part of an interrupted download is deleted': _Stage.deleting(
        'partial/left.json',
        done: (inDir, _) async =>
            !File(inDir('partial/left.json')).existsSync(),
      ),
    };

    for (final MapEntry(key: name, value: stage) in stages.entries) {
      for (final writes in [false, true]) {
        test('${writes ? 'a write' : 'a read'}: $name', () async {
          await earlierRun();
          for (final left in [
            'tmp/left',
            'files/left',
            'index.0123abcd.tmp',
            'partial/left.json',
          ]) {
            final file = File(inDir(left));
            await file.parent.create(recursive: true);
            await file.writeAsString('left by an earlier run');
          }
          final before = {'owner': await File(inDir('owner')).readAsString()};
          final s = store(fallbackToMemory: false);
          addTearDown(s.close);
          final gate = _Gate();
          var ended = false;
          gate.body = () {
            final operation = writes
                ? write(s, 'c', 'body of c').then((_) => read(s, 'c'))
                : read(s, 'a');
            return operation.whenComplete(() => ended = true);
          };
          final operation = stage.hold(inDir, gate);
          await gate.reached.future.timeout(const Duration(seconds: 10));
          // Long enough for the other stages and the operation to end.
          await Future<void>.delayed(const Duration(milliseconds: 200));
          expect(ended, isFalse);
          gate.release();
          expect(await operation, writes ? 'body of c' : 'body of a');
          expect(await stage.done(inDir, before), isTrue);
          expect(await read(s, 'b'), 'body of b');
        });
      }
    }
  });

  test('nothing changes in the directory before the owner file is '
      'written', () async {
    await earlierRun();
    final left = [
      'tmp/left',
      'files/left',
      'index.0123abcd.tmp',
      'partial/left.json',
    ];
    for (final name in left) {
      final file = File(inDir(name));
      await file.parent.create(recursive: true);
      await file.writeAsString('left by an earlier run');
    }
    await Directory(inDir('headers')).delete(recursive: true);
    final before = await stored();
    final owner = inDir('owner');
    final gate = _Gate();
    final s = store(fallbackToMemory: false);
    addTearDown(s.close);
    gate.body = () async => '${(await s.entries()).length}';
    final entries = IOOverrides.runZoned(
      gate.body,
      createFile: (path) {
        final file = Zone.root.run(() => File(path));
        return path == owner && !gate.released
            ? _HeldFile(file, gate, writes: true)
            : file;
      },
    );
    await gate.reached.future.timeout(const Duration(seconds: 10));
    await Future<void>.delayed(const Duration(milliseconds: 200));
    for (final name in left) {
      expect(File(inDir(name)).existsSync(), isTrue, reason: name);
    }
    expect(Directory(inDir('headers')).existsSync(), isFalse);
    expect(await stored(), before);
    gate.release();
    expect(await entries, '2');
    for (final name in left) {
      expect(File(inDir(name)).existsSync(), isFalse, reason: name);
    }
    expect(Directory(inDir('headers')).existsSync(), isTrue);
  });

  group('an open whose stage fails', () {
    for (final MapEntry(key: name, value: obstacle) in obstacles.entries) {
      test('$name: works in memory, and keeps the index and the stored '
          'entries', () async {
        await earlierRun();
        await obstacle(inDir);
        final before = await stored();
        final errors = <Object>[];
        final logs = <NetLogRecord>[];
        final s = store(errors: errors, logs: logs);
        expect(await s.entries(), isEmpty);
        expect(s.isUsingMemoryFallback, isTrue);
        await write(s, 'c', 'body of c');
        expect(await read(s, 'c'), 'body of c');
        final warnings = logs.where((r) => r.level == LogLevel.warning);
        expect(warnings, hasLength(1));
        expect(warnings.single.message, contains('working in memory'));
        expect(warnings.single.error, failedAt(failingPaths[name]!));
        // The directory and its lock are given up: the next store fails
        // at the same stage, not at the lock.
        final next = store(fallbackToMemory: false);
        await expectLater(
          next.entries(),
          throwsA(failedAt(failingPaths[name]!)),
        );
        await next.close();
        await s.flush();
        await s.close();
        expect(await stored(), before);
        expect(errors.whereType<NetCacheStoreCorruptedException>(), isEmpty);
      });

      test('$name: each operation throws its error, when the store does '
          'not fall back to memory', () async {
        await earlierRun();
        await obstacle(inDir);
        final before = await stored();
        final errors = <Object>[];
        final s = store(fallbackToMemory: false, errors: errors);
        await expectLater(
          s.entries(),
          throwsA(
            allOf(
              failedAt(failingPaths[name]!),
              // The error of the same step as before.
              isA<FileSystemException>().having(
                (e) => e.message,
                'message',
                name == 'the owner file cannot be written'
                    ? 'Cannot open file'
                    : 'Creation failed',
              ),
            ),
          ),
        );
        await expectLater(
          write(s, 'c', 'body of c'),
          throwsA(failedAt(failingPaths[name]!)),
        );
        await s.close();
        expect(await stored(), before);
        expect(errors, isEmpty);
      });
    }

    for (final name in [
      'the owner file cannot be written',
      'the directory of bodies cannot be made',
      'the directory of headers cannot be made',
    ]) {
      test('$name: an index that is not valid is neither told nor '
          'discarded', () async {
        await earlierRun();
        await obstacles[name]!(inDir);
        await File(inDir('index')).writeAsString('not an index');
        final before = await stored();
        final errors = <Object>[];
        final s = store(errors: errors);
        expect(await s.entries(), isEmpty);
        expect(s.isUsingMemoryFallback, isTrue);
        await s.close();
        expect(await stored(), before);
        expect(errors.whereType<NetCacheStoreCorruptedException>(), isEmpty);
      });
    }

    for (final name in [
      'the owner file cannot be written',
      'the directory of bodies cannot be made',
      'the directory of headers cannot be made',
    ]) {
      test(
        '$name: nothing that earlier runs left is emptied or deleted',
        () async {
          await earlierRun();
          await obstacles[name]!(inDir);
          final left = [
            'tmp/left',
            'files/left',
            'index.0123abcd.tmp',
            'partial/left.json',
          ];
          for (final name in left) {
            final file = File(inDir(name));
            await file.parent.create(recursive: true);
            await file.writeAsString('left by an earlier run');
          }
          final s = store();
          expect(await s.entries(), isEmpty);
          expect(s.isUsingMemoryFallback, isTrue);
          await s.close();
          for (final name in left) {
            expect(File(inDir(name)).existsSync(), isTrue, reason: name);
          }
        },
      );
    }

    for (final (first, second) in [
      (
        'the owner file cannot be written',
        'the directory of parts cannot be made',
      ),
      (
        'the directory of bodies cannot be made',
        'the directory of headers cannot be made',
      ),
      (
        'the directory of headers cannot be made',
        'the directory of parts cannot be made',
      ),
    ]) {
      test('$first, and $second: the error is that of the first', () async {
        await earlierRun();
        await obstacles[first]!(inDir);
        await obstacles[second]!(inDir);
        final before = await stored();
        final logs = <NetLogRecord>[];
        final s = store(logs: logs);
        expect(await s.entries(), isEmpty);
        expect(s.isUsingMemoryFallback, isTrue);
        final warning = logs.singleWhere((r) => r.level == LogLevel.warning);
        expect(warning.error, failedAt(failingPaths[first]!));
        final strict = store(fallbackToMemory: false);
        await s.close();
        await expectLater(
          strict.entries(),
          throwsA(failedAt(failingPaths[first]!)),
        );
        await strict.close();
        expect(await stored(), before);
      });
    }
  });

  group('the reads that run with the stages', () {
    /// An earlier run: the entries of [earlierRun], the part of an
    /// interrupted download of `p0`, and that of `p1`, whose metadata file
    /// is damaged. Returns the path of that file.
    Future<String> earlierRunWithParts() async {
      await earlierRun();
      final s = store(fallbackToMemory: false);
      await keepPart(s, 'p0');
      await keepPart(s, 'p1');
      await s.flush();
      await s.close();
      final metadata = File(
        partFiles().singleWhere(
          (path) =>
              path.endsWith('.json') &&
              File(path).readAsStringSync().contains(_part('p1').key),
        ),
      );
      await metadata.writeAsString('damaged');
      return metadata.path;
    }

    test('a first open, in a new directory, tells nothing', () async {
      final errors = <Object>[];
      final logs = <NetLogRecord>[];
      final s = store(fallbackToMemory: false, errors: errors, logs: logs);
      addTearDown(s.close);
      await write(s, 'a', 'body of a');
      expect(await read(s, 'a'), 'body of a');
      expect(errors, isEmpty);
      expect(logs, isEmpty);
    });

    test('the parts are taken, and a damaged one deleted', () async {
      continueDownloads();
      final damaged = await earlierRunWithParts();
      final s = store(fallbackToMemory: false);
      addTearDown(s.close);
      final parts = await s.partialBodies();
      expect(parts, hasLength(1));
      expect(File(damaged).existsSync(), isFalse);
      expect(partFiles(), hasLength(2));
    });

    test(
      'an index that is not valid is discarded once the parts are read',
      () async {
        await earlierRunWithParts();
        await File(inDir('index')).writeAsString('not an index');
        final errors = <Object>[];
        final s = store(errors: errors);
        addTearDown(s.close);
        final gate = _Gate();
        gate.body = () async => '${(await s.entries()).length}';
        final partial = inDir('partial');
        final entries = IOOverrides.runZoned(
          gate.body,
          createDirectory: (path) {
            final d = Zone.root.run(() => Directory(path));
            return path == partial && !gate.released
                ? _HeldDirectory(d, gate, lists: true)
                : d;
          },
        );
        await gate.reached.future.timeout(const Duration(seconds: 10));
        await Future<void>.delayed(const Duration(milliseconds: 200));
        expect(errors, isEmpty);
        expect(Directory(inDir('data')).listSync(), hasLength(2));
        gate.release();
        expect(await entries, '0');
        expect(errors.single, isA<NetCacheStoreCorruptedException>());
        expect(Directory(inDir('data')).listSync(), isEmpty);
        expect(await s.partialBodies(), isEmpty);
        expect(partFiles(), isEmpty);
      },
    );

    test('an index that is not valid, and parts whose files cannot be '
        'deleted: one warning for each file', () async {
      await earlierRunWithParts();
      await File(inDir('index')).writeAsString('not an index');
      final files = partFiles();
      expect(files, hasLength(4));
      // And one that no part names.
      final stray = inDir('partial/left.json');
      await File(stray).writeAsString('damaged');
      files
        ..add(stray)
        ..sort();
      var refuse = true;
      final tried = <String>[];
      // A delete that fails is not retried at once, on Windows either.
      DiskStore.debugRetryOnNoPlatform = true;
      addTearDown(() => DiskStore.debugRetryOnNoPlatform = false);
      DiskStore.debugBeforeFileOperation = (operation, path) async {
        if (refuse && operation == 'delete' && files.contains(path)) {
          tried.add(path);
          throw FileSystemException('Refused', path);
        }
      };
      final logs = <NetLogRecord>[];
      final s = store(logs: logs);
      addTearDown(s.close);
      expect(await s.partialBodies(), isEmpty);
      refuse = false;
      final warned = [
        for (final record in logs)
          if (record.message.startsWith('A cache file could not be deleted'))
            record.message.substring(record.message.indexOf(': ') + 2),
      ]..sort();
      expect(warned, files);
      // Each one tried once.
      expect(tried..sort(), files);
    });

    for (final read in ['the index is read', 'the parts are read']) {
      test('the owner file cannot be written: the directory is held until '
          '$read', () async {
        await earlierRun();
        await obstacles['the owner file cannot be written']!(inDir);
        var released = false;
        DiskStore.debugBeforeLockRelease = () async => released = true;
        addTearDown(() => DiskStore.debugBeforeLockRelease = null);
        final s = store();
        addTearDown(s.close);
        final gate = _Gate();
        gate.body = () async => '${(await s.entries()).length}';
        final index = inDir('index');
        final partial = inDir('partial');
        final entries = IOOverrides.runZoned(
          gate.body,
          createFile: (path) {
            final file = Zone.root.run(() => File(path));
            return read == 'the index is read' &&
                    path == index &&
                    !gate.released
                ? _HeldFile(file, gate, writes: false)
                : file;
          },
          createDirectory: (path) {
            final d = Zone.root.run(() => Directory(path));
            return read == 'the parts are read' &&
                    path == partial &&
                    !gate.released
                ? _HeldDirectory(d, gate, lists: true)
                : d;
          },
        );
        await gate.reached.future.timeout(const Duration(seconds: 10));
        await Future<void>.delayed(const Duration(milliseconds: 200));
        expect(released, isFalse);
        // A store of this isolate cannot open the directory meanwhile.
        final other = store(fallbackToMemory: false);
        await expectLater(
          other.entries(),
          throwsA(isA<NetCacheStoreLockedException>()),
        );
        await other.close();
        gate.release();
        expect(await entries, '0');
        expect(s.isUsingMemoryFallback, isTrue);
        expect(released, isTrue);
      });
    }

    test('the directory of parts cannot be made, and the index is not '
        'valid: the index is told and discarded first, and the error is '
        'that of the discard', () async {
      await earlierRun();
      await File(inDir('index')).writeAsString('not an index');
      await obstacles['the directory of parts cannot be made']!(inDir);
      final errors = <Object>[];
      final s = store(fallbackToMemory: false, errors: errors);
      await expectLater(s.entries(), throwsA(failedAt('partial')));
      expect(errors.single, isA<NetCacheStoreCorruptedException>());
      expect(Directory(inDir('data')).listSync(), isEmpty);
      await s.close();
    });

    test('the directory of parts cannot be listed: the open throws that '
        'error, once the index is taken', () async {
      await earlierRunWithParts();
      final partial = inDir('partial');
      final errors = <Object>[];
      final s = store(fallbackToMemory: false, errors: errors);
      final entries = IOOverrides.runZoned(
        s.entries,
        createDirectory: (path) {
          final d = Zone.root.run(() => Directory(path));
          return path == partial ? _Unlistable(d) : d;
        },
      );
      await expectLater(
        entries,
        throwsA(
          isA<FileSystemException>()
              .having((e) => e.path, 'path', partial)
              .having((e) => e.message, 'message', 'Directory listing failed'),
        ),
      );
      await s.close();
      expect(errors, isEmpty);
    });

    test('empty tmp and files are neither deleted nor made again', () async {
      await earlierRun();
      final deleted = <String>[];
      DiskStore.debugBeforeFileOperation = (operation, path) async {
        if (operation == 'delete') deleted.add(path);
      };
      final s = store();
      addTearDown(s.close);
      expect(await s.entries(), hasLength(2));
      expect(deleted, isNot(contains(inDir('tmp'))));
      expect(deleted, isNot(contains(inDir('files'))));
    });

    test('tmp and files cannot be emptied: the error is that of tmp', () async {
      await earlierRun();
      for (final name in ['tmp', 'files']) {
        final d = Directory(inDir(name));
        if (d.existsSync()) await d.delete(recursive: true);
        await File(inDir(name)).writeAsString('not a directory');
      }
      final refused = {inDir('tmp'), inDir('files')};
      DiskStore.debugBeforeFileOperation = (operation, path) async {
        if (operation == 'delete' && refused.contains(path)) {
          throw FileSystemException('Refused', path);
        }
      };
      final s = store(fallbackToMemory: false);
      await expectLater(s.entries(), throwsA(failedAt('tmp')));
      await s.close();
    });
  });
}

/// Holds a stage of the open of a store until [release].
final class _Gate {
  final reached = Completer<void>();
  final _released = Completer<void>();
  bool get released => _released.isCompleted;

  /// What runs where the stage is held.
  late Future<String?> Function() body;

  Future<void> hold() async {
    if (!reached.isCompleted) reached.complete();
    await _released.future;
  }

  void release() => _released.complete();
}

/// A stage that [hold] holds with a [_Gate] while it runs the gate's body,
/// and whether it was [done] once the first operation ended.
final class _Stage {
  _Stage({required this.hold, required this.done});

  /// A stage that deletes [path]: held at that delete.
  _Stage.deleting(String path, {required this.done})
    : hold = ((inDir, gate) {
        DiskStore.debugBeforeFileOperation = (operation, at) async {
          if (operation == 'delete' && at == inDir(path) && !gate.released) {
            await gate.hold();
          }
        };
        return gate.body();
      });

  final Future<String?> Function(String Function(String) inDir, _Gate gate)
  hold;
  final Future<bool> Function(
    String Function(String) inDir,
    Map<String, String> before,
  )
  done;
}

/// A file whose first read or write ([writes]) waits for its gate.
final class _HeldFile implements File {
  _HeldFile(this._file, this._gate, {required this.writes});

  final File _file;
  final _Gate _gate;
  final bool writes;

  @override
  String get path => _file.path;

  @override
  Uri get uri => _file.uri;

  @override
  File get absolute => _file.absolute;

  @override
  Future<File> writeAsString(
    String contents, {
    FileMode mode = FileMode.write,
    Encoding encoding = utf8,
    bool flush = false,
  }) async {
    if (writes) await _gate.hold();
    return _file.writeAsString(
      contents,
      mode: mode,
      encoding: encoding,
      flush: flush,
    );
  }

  @override
  Future<String> readAsString({Encoding encoding = utf8}) =>
      _file.readAsString(encoding: encoding);

  @override
  Future<int> length() async {
    if (!writes) await _gate.hold();
    return _file.length();
  }

  @override
  Future<Uint8List> readAsBytes() => _file.readAsBytes();

  @override
  Future<RandomAccessFile> open({FileMode mode = FileMode.read}) =>
      _file.open(mode: mode);

  @override
  Object? noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('${invocation.memberName} in this test');
}

/// A directory whose creation waits for its gate.
final class _HeldDirectory implements Directory {
  _HeldDirectory(this._dir, this._gate, {this.lists = false});

  final Directory _dir;
  final _Gate _gate;

  /// Whether its listing waits for the gate, instead of its creation.
  final bool lists;

  @override
  String get path => _dir.path;

  @override
  Uri get uri => _dir.uri;

  @override
  Future<Directory> create({bool recursive = false}) async {
    if (!lists) await _gate.hold();
    return _dir.create(recursive: recursive);
  }

  @override
  Stream<FileSystemEntity> list({
    bool recursive = false,
    bool followLinks = true,
  }) async* {
    if (lists) await _gate.hold();
    yield* _dir.list(recursive: recursive, followLinks: followLinks);
  }

  @override
  Object? noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('${invocation.memberName} in this test');
}

/// A directory whose listing fails, as one that cannot be read.
final class _Unlistable implements Directory {
  _Unlistable(this._dir);

  final Directory _dir;

  @override
  String get path => _dir.path;

  @override
  Uri get uri => _dir.uri;

  @override
  Future<Directory> create({bool recursive = false}) =>
      _dir.create(recursive: recursive);

  @override
  Stream<FileSystemEntity> list({
    bool recursive = false,
    bool followLinks = true,
  }) => Stream.error(
    FileSystemException(
      'Directory listing failed',
      _dir.path,
      const OSError('Permission denied', 13),
    ),
  );

  @override
  Object? noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('${invocation.memberName} in this test');
}
