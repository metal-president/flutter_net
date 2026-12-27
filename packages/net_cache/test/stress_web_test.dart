// The randomized concurrency test (see stress_core.dart) with IndexedDB
// and memory stores, in a browser. The seeds are fixed here; longer runs
// use the VM (stress_test.dart).
@TestOn('browser')
@Tags(['stress'])
library;

import 'dart:async';
import 'dart:js_interop';
import 'dart:math';

import 'package:net_cache/net_cache.dart';
import 'package:net_cache/testing.dart';
import 'package:net_cache/web.dart';
import 'package:test/test.dart';
import 'package:web/web.dart' as web;

import 'stress_core.dart';

var _databases = 0;

/// An IndexedDbStore in a new database.
final class _IndexedDb extends StressPlatform {
  _IndexedDb({this.encrypted = false});

  final bool encrypted;
  late String name;

  StoreCipher? get _cipher => encrypted ? InsecureTestCipher() : null;

  @override
  Future<void> setUp(int seed) async {
    name =
        'net_cache_stress_${DateTime.now().microsecondsSinceEpoch}_'
        '${_databases++}';
  }

  @override
  CacheStore openStore(Random random, {LogHandler? onLog}) => IndexedDbStore(
    name: name,
    maxBytes: stressMaxBytes,
    flushDelay: Duration(milliseconds: random.nextInt(3)),
    cipher: _cipher,
    onLog: onLog,
  );

  /// The store opens again with the same entries.
  @override
  Future<void> checkClosed(Never Function(String what) fail) async {
    final store = openStore(Random(0));
    try {
      for (final entry in await store.entries()) {
        final read = await store.openRead(entry);
        if (read == null) fail('No body for ${entry.url}');
        final length = await read.body.fold<int>(0, (n, c) => n + c.length);
        if (length != entry.size) {
          fail('${entry.url}: $length bytes of ${entry.size}');
        }
      }
    } finally {
      await store.close();
    }
  }

  @override
  Future<void> tearDown() {
    final done = Completer<void>();
    final request = web.window.indexedDB.deleteDatabase(name);
    void end(web.Event _) {
      if (!done.isCompleted) done.complete();
    }

    request
      ..onsuccess = end.toJS
      ..onerror = end.toJS
      ..onblocked = end.toJS;
    return done.future;
  }
}

void main() {
  defineStressTests(
    [
      StressVariant('IndexedDB', _IndexedDb.new),
      StressVariant('IndexedDB, encrypted', () => _IndexedDb(encrypted: true)),
      StressVariant(
        'IndexedDB, authorized in memory',
        _IndexedDb.new,
        memoryOnly: true,
      ),
      StressVariant('memory', MemoryStressPlatform.new),
    ],
    seeds: const [1, 2],
    operations: 150,
    replay: (seed, variant) =>
        'dart test -p chrome test/stress_web_test.dart -N "$variant" '
        '(the seeds are fixed on the web)',
  );
}
