// A randomized test of concurrent use: many operations at once on a cache
// whose network answers slowly, in random pieces, with errors, and whose
// responses change (see stress_core.dart). Each run follows a seed, so a
// failure can be run again with the same operations.
//
//     dart test -t stress                              # the default seeds
//     STRESS_SEED=1234 STRESS_OPS=600 dart test -t stress  # one seed
//     STRESS_SEEDS=200 STRESS_FIRST_SEED=1000 STRESS_OPS=600 \
//         dart test -t stress                          # longer runs
//     STRESS_STRICT_SIGN_OUT=1 dart test -t stress     # see below
//
// With STRESS_STRICT_SIGN_OUT, a response of a user who was signing out,
// for a request that started during the sign-out, fails the run; without
// it, it is counted (STRESS_VERBOSE=1 prints the count).
//
// See docs/development.md.
@TestOn('vm')
@Tags(['stress'])
library;

import 'dart:io';
import 'dart:math';

import 'package:net_cache/io.dart';
import 'package:net_cache/net_cache.dart';
import 'package:net_cache/testing.dart';
import 'package:test/test.dart';

import 'stress_core.dart';

final _env = Platform.environment;

int _setting(String name, int fallback) =>
    int.tryParse(_env[name] ?? '') ?? fallback;

/// A DiskStore in a new directory.
final class _Disk extends StressPlatform {
  _Disk({this.maxOpenFiles = 32, this.encrypted = false, this.faulty = false});

  final int maxOpenFiles;
  final bool encrypted;

  /// Whether deletes fail now and then, as files in use do on Windows, and
  /// renames wait.
  final bool faulty;

  late Directory root;

  @override
  bool get faults => faulty;

  StoreCipher? get _cipher => encrypted ? InsecureTestCipher() : null;

  @override
  Future<void> setUp(int seed) async {
    root = await Directory.systemTemp.createTemp('net_cache_stress');
    if (!faulty) return;
    DiskStore.debugRetryOnAllPlatforms = true;
    final faults = Random(seed + 3);
    DiskStore.debugBeforeFileOperation = (operation, path) async {
      if (operation == 'delete' && faults.nextInt(20) == 0) {
        throw FileSystemException('In use', path);
      }
      if (operation == 'rename' && faults.nextInt(4) == 0) {
        await Future<void>.delayed(
          Duration(microseconds: faults.nextInt(2000)),
        );
      }
    };
  }

  /// No file in use: every read ended (work in the background, such as a
  /// revalidation, may end a moment later).
  @override
  Future<void> checkIdle(
    CacheStore store,
    Never Function(String what) fail,
  ) async {
    if (store is! DiskStore) return;
    for (var i = 0; store.debugFilesInUse > 0; i++) {
      if (i == 100) fail('Files still in use: ${store.debugState}');
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }

  @override
  String describe(CacheStore store) =>
      store is DiskStore ? store.debugState : '$store';

  @override
  CacheStore openStore(Random random) => DiskStore(
    root,
    maxBytes: stressMaxBytes,
    maxOpenFiles: maxOpenFiles,
    flushDelay: Duration(milliseconds: random.nextInt(3)),
    cipher: _cipher,
  );

  /// One body and one headers file per entry, and no temporary file.
  @override
  Future<void> checkClosed(Never Function(String what) fail) async {
    final store = DiskStore(root, maxBytes: stressMaxBytes, cipher: _cipher);
    try {
      final entries = await store.entries();
      Future<List<String>> names(String dir) async {
        final directory = Directory('${root.path}/$dir');
        if (!directory.existsSync()) return [];
        return [
          await for (final f in directory.list()) f.uri.pathSegments.last,
        ];
      }

      for (var attempt = 0; ; attempt++) {
        // Files of versions before, and deletes that failed, go in the
        // background when the store opens and flushes.
        await store.flush();
        final data = await names('data');
        final headers = await names('headers');
        if (data.length == entries.length && headers.length == entries.length) {
          break;
        }
        if (attempt == 50) {
          fail('${entries.length} entries, files: $data, $headers');
        }
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      for (final entry in entries) {
        if (!store.fileOf(entry)!.existsSync()) {
          fail('No body file for ${entry.url}');
        }
      }
      final tmp = await names('tmp');
      if (tmp.isNotEmpty) fail('Temporary files: $tmp');
    } finally {
      await store.close();
    }
  }

  @override
  Future<void> tearDown() async {
    DiskStore.debugBeforeFileOperation = null;
    DiskStore.debugRetryOnAllPlatforms = false;
    await root.delete(recursive: true);
  }
}

void main() {
  final replay = _env['STRESS_SEED'];
  final first = _setting('STRESS_FIRST_SEED', 1);
  final operations = _setting('STRESS_OPS', 300);
  defineStressTests(
    [
      StressVariant('disk', _Disk.new),
      StressVariant('disk, one open file', () => _Disk(maxOpenFiles: 1)),
      StressVariant(
        'disk, two open files, encrypted',
        () => _Disk(maxOpenFiles: 2, encrypted: true),
      ),
      StressVariant(
        'disk, file faults',
        () => _Disk(encrypted: true, faulty: true),
      ),
      // Without a cipher, which keeps no parts of downloads: their removal
      // at a sign-out meets the faults too.
      StressVariant('disk, file faults, parts', () => _Disk(faulty: true)),
      StressVariant(
        'disk, authorized in memory',
        () => _Disk(maxOpenFiles: 2),
        memoryOnly: true,
      ),
      StressVariant('memory', MemoryStressPlatform.new),
      StressVariant(
        'disk, work without timers',
        _Disk.new,
        withoutTimers: true,
      ),
      StressVariant(
        'memory, work without timers',
        MemoryStressPlatform.new,
        withoutTimers: true,
      ),
    ],
    seeds: replay != null
        ? [int.parse(replay)]
        : [for (var i = 0; i < _setting('STRESS_SEEDS', 2); i++) first + i],
    operations: operations,
    replay: (seed, variant) =>
        'STRESS_SEED=$seed STRESS_OPS=$operations '
        'dart test -t stress -N "$variant"',
    verbose: _env['STRESS_VERBOSE'] != null,
    strictSignOut: _env['STRESS_STRICT_SIGN_OUT'] != null,
  );
}
