import 'dart:async';
import 'dart:typed_data';

import 'package:meta/meta.dart';

import 'cache_entry.dart';
import 'fake_clock.dart';
import 'keys.dart';
import 'store.dart';

/// Checks that [create] returns stores that behave as a `NetCache`
/// expects, and returns a report.
///
/// Each check runs in order on a new, empty store from [create] (which may
/// be asynchronous), and the store is closed afterwards. A check that does
/// not finish within [timeout] fails without stopping the others. Times
/// come from a fake clock, not from the system.
///
/// Checks that do not apply to every store run only when the store says
/// it supports them; otherwise they are reported as skipped:
///
/// - [reopen]: for a store that keeps its entries, returns a new store on
///   the data of the closed store it is given. Enables the persistence
///   checks.
/// - [CacheStore.keepsPartialBodies]: enables the checks of partial
///   bodies.
///
/// The report does not depend on a test framework:
///
/// ```dart
/// test('MyStore conforms', () async {
///   final report = await checkStoreConformance(() => MyStore());
///   expect(report.failures, isEmpty, reason: '$report');
/// });
/// ```
Future<StoreConformanceReport> checkStoreConformance(
  FutureOr<CacheStore> Function() create, {
  FutureOr<CacheStore> Function(CacheStore closed)? reopen,
  Duration timeout = const Duration(seconds: 30),
}) async {
  final passed = <String>[];
  final failures = <StoreConformanceFailure>[];
  final skipped = <StoreConformanceSkip>[];
  for (final check in _checks) {
    if (check.needsReopen && reopen == null) {
      skipped.add(
        StoreConformanceSkip._(
          check.name,
          'needs `reopen`, for stores that keep their entries',
        ),
      );
      continue;
    }
    final context = _Context(reopen);
    StoreConformanceFailure? failure;
    try {
      context.store = await Future.sync(create).timeout(timeout);
      if (check.needsPartial && !context.s.keepsPartialBodies) {
        skipped.add(
          StoreConformanceSkip._(
            check.name,
            'for stores that keep partial bodies (keepsPartialBodies)',
          ),
        );
        continue;
      }
      await Future.sync(() => check.run(context)).timeout(timeout);
    } on _Mismatch catch (e, stack) {
      failure = StoreConformanceFailure._(
        check.name,
        e.what,
        e.expected,
        e.actual,
        stack,
      );
    } on TimeoutException catch (_, stack) {
      failure = StoreConformanceFailure._(
        check.name,
        'the check finishes',
        'within $timeout',
        'still running',
        stack,
      );
    } on Object catch (e, stack) {
      failure = StoreConformanceFailure._(
        check.name,
        'no error',
        'no error',
        'threw $e',
        stack,
      );
    } finally {
      final store = context.store;
      if (store != null && !context.closed) {
        try {
          await store.close().timeout(timeout);
        } on Object catch (e, stack) {
          failure ??= StoreConformanceFailure._(
            check.name,
            'close() completes',
            'no error',
            'threw $e',
            stack,
          );
        }
      }
    }
    if (failure != null) {
      failures.add(failure);
    } else {
      passed.add(check.name);
    }
  }
  return StoreConformanceReport._(
    List.unmodifiable(passed),
    List.unmodifiable(failures),
    List.unmodifiable(skipped),
  );
}

/// The result of [checkStoreConformance].
@immutable
final class StoreConformanceReport {
  const StoreConformanceReport._(this.passed, this.failures, this.skipped);

  /// The names of the checks that passed.
  final List<String> passed;

  /// The checks that failed. Empty when the store conforms.
  final List<StoreConformanceFailure> failures;

  /// The checks that did not run, because the store does not support them.
  final List<StoreConformanceSkip> skipped;

  /// Whether no check failed.
  bool get conforms => failures.isEmpty;

  @override
  String toString() {
    final out = StringBuffer(
      'Store conformance: ${passed.length} passed, '
      '${failures.length} failed, ${skipped.length} skipped',
    );
    for (final failure in failures) {
      out
        ..writeln()
        ..write(failure);
    }
    for (final skip in skipped) {
      out
        ..writeln()
        ..write(skip);
    }
    return out.toString();
  }
}

/// A failed check of [checkStoreConformance].
@immutable
final class StoreConformanceFailure {
  const StoreConformanceFailure._(
    this.check,
    this.what,
    this.expected,
    this.actual,
    this.stackTrace,
  );

  /// The name of the check.
  final String check;

  /// What was checked, such as `totalBytes()`.
  final String what;

  /// The expected result.
  final String expected;

  /// The actual result.
  final String actual;

  /// Where the check failed.
  final StackTrace stackTrace;

  @override
  String toString() =>
      'FAILED $check\n'
      '  $what\n'
      '  expected: $expected\n'
      '  actual:   $actual';
}

/// A check of [checkStoreConformance] that did not run.
@immutable
final class StoreConformanceSkip {
  const StoreConformanceSkip._(this.check, this.reason);

  /// The name of the check.
  final String check;

  /// Why it did not run.
  final String reason;

  @override
  String toString() => 'SKIPPED $check: $reason';
}

// ---------------------------------------------------------------------------
// Checks
// ---------------------------------------------------------------------------

final class _Mismatch implements Exception {
  _Mismatch(this.what, this.expected, this.actual);

  final String what;
  final String expected;
  final String actual;
}

final class _Context {
  _Context(this._reopen);

  final FutureOr<CacheStore> Function(CacheStore closed)? _reopen;
  final clock = FakeClock(DateTime.utc(2026));
  CacheStore? store;
  bool closed = false;

  CacheStore get s => store!;

  /// Closes the store and opens a new one on its data.
  Future<void> reopen() async {
    final old = s;
    await old.flush();
    closed = true;
    await old.close();
    store = await _reopen!(old);
    closed = false;
  }

  CacheEntry entry(String path, {Map<String, String?> vary = const {}}) {
    final key = 'https://example.com/$path';
    final time = clock.now();
    return CacheEntry(
      id: entryId(key, vary),
      key: key,
      url: Uri.parse(key),
      statusCode: 200,
      headers: const {'content-type': 'text/plain'},
      varyValues: vary,
      requestTime: time,
      responseTime: time,
      storedAt: time,
      lastAccessedAt: time,
    );
  }

  Future<CacheEntry> write(CacheEntry entry, List<List<int>> chunks) async {
    final writer = await s.openWrite(entry);
    var size = 0;
    for (final chunk in chunks) {
      writer.add(chunk);
      size += chunk.length;
    }
    return writer.commit(entry.copyWith(size: size));
  }

  Future<List<int>?> read(CacheEntry entry) async {
    final stored = await s.openRead(entry);
    if (stored == null) return null;
    final builder = BytesBuilder(copy: false);
    await for (final chunk in stored.body) {
      builder.add(chunk);
    }
    return builder.takeBytes();
  }

  Future<List<String>> ids() async =>
      [for (final e in await s.entries()) e.id]..sort();

  /// Writes [chunks] and keeps them as the partial body of [entry].
  Future<bool> keepPartial(CacheEntry entry, List<List<int>> chunks) async {
    final writer = await s.openWrite(entry);
    var size = 0;
    for (final chunk in chunks) {
      writer.add(chunk);
      size += chunk.length;
    }
    return s.keepPartial(writer, entry.copyWith(size: size));
  }

  Future<List<int>?> readPartial(CacheEntry partial) async {
    final stream = await s.openReadPartial(partial);
    if (stream == null) return null;
    return [await for (final chunk in stream) ...chunk];
  }
}

void _equals(String what, Object? actual, Object? expected) {
  if (!_same(actual, expected)) {
    throw _Mismatch(what, _show(expected), _show(actual));
  }
}

/// Checks a total of stored bytes: [bodies] bytes of bodies, or more for a
/// store that keeps them encoded (such as encrypted).
void _atLeast(String what, int actual, int bodies) {
  if (actual < bodies) {
    throw _Mismatch(what, 'at least $bodies', _show(actual));
  }
}

bool _same(Object? a, Object? b) {
  if (a is List && b is List) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!_same(a[i], b[i])) return false;
    }
    return true;
  }
  if (a is Map && b is Map) {
    if (a.length != b.length) return false;
    for (final key in a.keys) {
      if (!b.containsKey(key) || !_same(a[key], b[key])) return false;
    }
    return true;
  }
  if (a is DateTime && b is DateTime) return a.isAtSameMomentAs(b);
  return a == b;
}

String _show(Object? value) {
  if (value is List<int> && value.length > 16) {
    return '${value.length} bytes starting with ${value.take(8).toList()}';
  }
  return '$value';
}

/// Writes entries for the eviction checks and returns their ids by name:
/// a, b and c used at different times, d1 and d2 due for eviction, and e
/// with an eviction time ahead.
Future<Map<String, String>> _fillForEviction(_Context c) async {
  final start = c.clock.now();
  final ids = <String, String>{};
  Future<void> add(
    String name, {
    required int accessedSeconds,
    int? evictAfterSeconds,
  }) async {
    final entry = c
        .entry('evict-$name')
        .copyWith(
          lastAccessedAt: start.add(Duration(seconds: accessedSeconds)),
          evictFirstAfter: evictAfterSeconds == null
              ? null
              : start.add(Duration(seconds: evictAfterSeconds)),
        );
    ids[name] = entry.id;
    await c.write(entry, [
      [1],
    ]);
  }

  await add('a', accessedSeconds: 3);
  await add('b', accessedSeconds: 1);
  await add('c', accessedSeconds: 2);
  await add('d1', accessedSeconds: 5, evictAfterSeconds: -60);
  await add('d2', accessedSeconds: 6, evictAfterSeconds: -120);
  await add('e', accessedSeconds: 4, evictAfterSeconds: 3600);
  c.clock.advance(const Duration(seconds: 10));
  return ids;
}

/// The names of the entries in the order of
/// [CacheStore.evictionCandidates].
Future<List<String>> _evictionOrder(
  _Context c,
  Map<String, String> names, {
  int count = 10,
  Set<String> skip = const {},
}) async {
  final byId = {for (final MapEntry(:key, :value) in names.entries) value: key};
  return [
    for (final entry in await c.s.evictionCandidates(
      count: count,
      now: c.clock.now(),
      skip: skip,
    ))
      byId[entry.id] ?? entry.id,
  ];
}

final class _Check {
  const _Check(
    this.name,
    this.run, {
    this.needsReopen = false,
    this.needsPartial = false,
  });

  final String name;
  final Future<void> Function(_Context c) run;
  final bool needsReopen;
  final bool needsPartial;
}

final List<_Check> _checks = [
  _Check('a new store is empty', (c) async {
    _equals('entries()', await c.ids(), <String>[]);
    _equals('totalBytes()', await c.s.totalBytes(), 0);
    _equals('entryCount()', await c.s.entryCount(), 0);
    _equals(
      'variants()',
      (await c.s.variants('https://example.com/')).length,
      0,
    );
  }),
  _Check('a committed entry can be read back', (c) async {
    final entry = c.entry('a');
    final stored = await c.write(entry, [
      [1, 2, 3],
      [4, 5],
    ]);
    _equals('size returned by commit()', stored.size, 5);
    _equals('key from get()', (await c.s.get(entry.id))?.key, entry.key);
    _equals(
      'ids from variants()',
      [for (final e in await c.s.variants(entry.key)) e.id],
      [entry.id],
    );
    _equals('ids from entries()', await c.ids(), [entry.id]);
    _equals('body from openRead()', await c.read(entry), [1, 2, 3, 4, 5]);
    _atLeast('totalBytes()', await c.s.totalBytes(), 5);
    _equals('entryCount()', await c.s.entryCount(), 1);
  }),
  _Check('an entry is not visible before commit', (c) async {
    final entry = c.entry('b');
    final writer = await c.s.openWrite(entry);
    writer.add([1, 2, 3]);
    _equals('get() before commit', await c.s.get(entry.id), null);
    _equals('entries() before commit', await c.ids(), <String>[]);
    await writer.commit(entry.copyWith(size: 3));
    _equals(
      'get() after commit finds it',
      await c.s.get(entry.id) != null,
      true,
    );
  }),
  _Check('an aborted write leaves nothing', (c) async {
    final entry = c.entry('c');
    final writer = await c.s.openWrite(entry);
    writer.add([1, 2, 3]);
    await writer.abort();
    _equals('get() after abort()', await c.s.get(entry.id), null);
    _equals('totalBytes() after abort()', await c.s.totalBytes(), 0);
    _equals('entryCount() after abort()', await c.s.entryCount(), 0);
  }),
  _Check('an aborted write keeps the previous entry', (c) async {
    final entry = c.entry('c2');
    await c.write(entry, [
      [1],
    ]);
    final writer = await c.s.openWrite(entry);
    writer.add([2, 2]);
    await writer.abort();
    _equals('body after abort()', await c.read(entry), [1]);
  }),
  _Check('committing the same id replaces the entry', (c) async {
    final entry = c.entry('d');
    await c.write(entry, [
      [1, 1, 1, 1],
    ]);
    final before = await c.s.totalBytes();
    await c.write(entry, [
      [2, 2],
    ]);
    _equals('number of entries', (await c.ids()).length, 1);
    _equals('body', await c.read(entry), [2, 2]);
    final after = await c.s.totalBytes();
    _atLeast('totalBytes()', after, 2);
    _equals(
      'totalBytes() went down with the smaller body',
      after < before,
      true,
    );
    _equals('entryCount()', await c.s.entryCount(), 1);
  }),
  _Check('variants of one key are kept apart', (c) async {
    final a = c.entry('e', vary: {'accept': 'a'});
    final b = c.entry('e', vary: {'accept': 'b'});
    await c.write(a, [
      [1],
    ]);
    await c.write(b, [
      [2],
    ]);
    _equals('number of variants', (await c.s.variants(a.key)).length, 2);
    _equals('body of variant a', await c.read(a), [1]);
    _equals('body of variant b', await c.read(b), [2]);
    await c.s.remove(a.id);
    _equals(
      'variants after remove(a)',
      [for (final e in await c.s.variants(a.key)) e.id],
      [b.id],
    );
  }),
  _Check('update() replaces the metadata and keeps the body', (c) async {
    final entry = c.entry('f');
    final stored = await c.write(entry, [
      [7, 8],
    ]);
    await c.s.update(stored.copyWith(headers: {'etag': '"x"'}));
    _equals('etag after update()', (await c.s.get(entry.id))?.etag, '"x"');
    _equals('body after update()', await c.read(entry), [7, 8]);
    final missing = c.entry('missing');
    await c.s.update(missing);
    _equals('update() of an unknown entry', await c.s.get(missing.id), null);
  }),
  _Check('touch() records the access time', (c) async {
    final entry = c.entry('g');
    await c.write(entry, [
      [1],
    ]);
    c.clock.advance(const Duration(days: 31));
    await c.s.touch(entry.id, c.clock.now());
    _equals(
      'lastAccessedAt after touch()',
      (await c.s.get(entry.id))?.lastAccessedAt,
      c.clock.now(),
    );
  }),
  _Check('remove() removes the entry and its body', (c) async {
    final entry = c.entry('h');
    await c.write(entry, [
      [1, 2],
    ]);
    await c.s.remove(entry.id);
    _equals('get() after remove()', await c.s.get(entry.id), null);
    _equals('openRead() after remove()', await c.s.openRead(entry), null);
    _equals('totalBytes() after remove()', await c.s.totalBytes(), 0);
    _equals('entryCount() after remove()', await c.s.entryCount(), 0);
    await c.s.remove(entry.id);
  }),
  _Check('clear() removes everything', (c) async {
    for (var i = 0; i < 5; i++) {
      await c.write(c.entry('$i'), [
        [i],
      ]);
    }
    await c.s.clear();
    _equals('entries() after clear()', await c.ids(), <String>[]);
    _equals('totalBytes() after clear()', await c.s.totalBytes(), 0);
    _equals('entryCount() after clear()', await c.s.entryCount(), 0);
    final entry = c.entry('after-clear');
    await c.write(entry, [
      [9],
    ]);
    _equals('body written after clear()', await c.read(entry), [9]);
  }),
  _Check('openRead() tells that the entry was stored again', (c) async {
    final first = await c.write(c.entry('again'), [
      [1],
    ]);
    c.clock.advance(const Duration(minutes: 1));
    final second = await c.write(c.entry('again'), [
      [2, 2],
    ]);
    for (final (name, read) in [
      ('openRead()', await c.s.openRead(first)),
      ('openReadRange()', await c.s.openReadRange(first, 0, 1)),
    ]) {
      await read?.body.drain<void>();
      _equals(
        '$name of the first version: replacedBy.storedAt',
        read?.replacedBy?.storedAt,
        second.storedAt,
      );
    }
    final current = await c.s.openRead(second);
    await current?.body.drain<void>();
    _equals(
      'openRead() of the version stored now: replacedBy',
      current?.replacedBy,
      null,
    );
  }),
  _Check('openRead() of an unknown entry returns null', (c) async {
    _equals('openRead()', await c.s.openRead(c.entry('unknown')), null);
  }),
  _Check('openReadRange() returns part of the body', (c) async {
    final entry = c.entry('range');
    final stored = await c.write(entry, [
      [0, 1, 2],
      [3, 4, 5, 6],
      [7, 8, 9],
    ]);
    for (final (start, end) in [(0, 10), (2, 5), (3, 7), (9, 10), (4, 4)]) {
      final read = await c.s.openReadRange(stored, start, end);
      final bytes = <int>[];
      if (read != null) {
        await for (final chunk in read.body) {
          bytes.addAll(chunk);
        }
      }
      _equals('openReadRange($start, $end)', bytes, [
        for (var i = start; i < end; i++) i,
      ]);
    }
    _equals(
      'openReadRange() of an unknown entry',
      await c.s.openReadRange(c.entry('unknown'), 0, 1),
      null,
    );
  }),
  _Check('a large body is stored intact', (c) async {
    final entry = c.entry('large');
    final chunks = [
      for (var i = 0; i < 64; i++)
        List<int>.generate(16 * 1024, (j) => (i ^ j) & 0xff),
    ];
    await c.write(entry, chunks);
    _equals('body', await c.read(entry), [
      for (final chunk in chunks) ...chunk,
    ]);
    await c.s.flush();
  }),
  _Check('entries keep their fields', (c) async {
    final entry = c
        .entry('fields', vary: {'accept': 'image/webp', 'x-absent': null})
        .copyWith(
          reasonPhrase: 'OK',
          headers: {'etag': '"1"', 'cache-control': 'max-age=60'},
          freshUntilOverride: c.clock.now().add(const Duration(hours: 1)),
          digest: '0123456789abcdef',
          fileExtension: 'webp',
          authorized: true,
        );
    await c.write(entry, [
      [1],
    ]);
    final read = await c.s.get(entry.id);
    _equals(
      'toJson() of the stored entry',
      read?.copyWith(size: 0, hasAllHeaders: true).toJson(),
      entry.toJson(),
    );
  }),
  _Check('findIds() gives the summaries of the entries', (c) async {
    final plain = c.entry('plain');
    final authorized = c.entry('authorized').copyWith(authorized: true);
    for (final entry in [plain, authorized]) {
      await c.write(entry, [
        [1],
      ]);
    }
    final found = <String, (String, String, bool)>{};
    final all = await c.s.findIds((e) {
      found[e.id] = (e.key, e.url, e.authorized);
      return true;
    });
    _equals(
      'findIds() of every entry',
      all.toList()..sort(),
      [plain.id, authorized.id]..sort(),
    );
    _equals('summary of ${plain.key}', found[plain.id], (
      plain.key,
      plain.url.toString(),
      false,
    ));
    _equals('summary of ${authorized.key}', found[authorized.id], (
      authorized.key,
      authorized.url.toString(),
      true,
    ));
    _equals(
      'findIds() of the authorized entries',
      await c.s.findIds((e) => e.authorized),
      [authorized.id],
    );
  }),
  _Check('all headers are kept with the body', (c) async {
    final headers = {
      'etag': '"h"',
      'cache-control': 'max-age=60',
      'x-custom': 'kept',
      'content-encoding': 'identity',
    };
    final entry = c.entry('headers').copyWith(headers: headers);
    await c.write(entry, [
      [1],
    ]);
    final read = (await c.s.get(entry.id))!;
    for (final MapEntry(:key, :value) in read.headers.entries) {
      _equals('header $key of get()', value, headers[key]);
    }
    if (read.hasAllHeaders) {
      _equals('headers of get()', read.headers, headers);
    } else {
      _equals('etag of get()', read.etag, '"h"');
    }
    _equals('readHeaders()', await c.s.readHeaders(read), headers);
    final opened = await c.s.openRead(read);
    _equals('headers of openRead()', opened?.headers, headers);
    await opened?.body.drain<void>();
    _equals(
      'readHeaders() of an unknown entry',
      await c.s.readHeaders(c.entry('unknown')),
      null,
    );
  }),
  _Check('update() with only the indexed headers keeps the others', (c) async {
    final entry = c
        .entry('partial')
        .copyWith(headers: {'etag': '"1"', 'x-custom': 'kept'});
    await c.write(entry, [
      [1],
    ]);
    await c.s.update(
      entry.copyWith(headers: {'etag': '"2"'}, hasAllHeaders: false),
    );
    _equals('readHeaders() after update()', await c.s.readHeaders(entry), {
      'x-custom': 'kept',
      'etag': '"2"',
    });
    await c.s.update(entry.copyWith(headers: {'etag': '"3"'}));
    _equals(
      'readHeaders() after a full update()',
      await c.s.readHeaders(entry),
      {'etag': '"3"'},
    );
  }),
  _Check('evictionCandidates() gives the eviction order', (c) async {
    final names = await _fillForEviction(c);
    Future<List<String>> order({int count = 10, Set<String> skip = const {}}) =>
        _evictionOrder(c, names, count: count, skip: skip);
    // Due first (the earliest first), then the least recently used; the
    // entry whose eviction time is ahead counts by its access time.
    _equals('the order', await order(), ['d2', 'd1', 'b', 'c', 'a', 'e']);
    _equals('the first 3', await order(count: 3), ['d2', 'd1', 'b']);
    _equals(
      'the order with skip',
      await order(skip: {names['d2']!, names['c']!}),
      ['d1', 'b', 'a', 'e'],
    );
    c.clock.advance(const Duration(minutes: 1));
    await c.s.touch(names['b']!, c.clock.now());
    _equals('the order after touch()', await order(), [
      'd2',
      'd1',
      'c',
      'a',
      'e',
      'b',
    ]);
    // An update that removes the eviction time.
    final d1 = await c.s.get(names['d1']!);
    await c.s.update(d1!.copyWith(clearEvictFirstAfter: true));
    _equals('the order after update()', await order(), [
      'd2',
      'c',
      'a',
      'e',
      'd1',
      'b',
    ]);
    await c.s.remove(names['d2']!);
    await c.s.remove(names['a']!);
    _equals('the order after remove()', await order(), ['c', 'e', 'd1', 'b']);
  }),
  _Check('a partial body is kept, read and continued', needsPartial: true, (
    c,
  ) async {
    final entry = c.entry('partial');
    _equals(
      'keepPartial()',
      await c.keepPartial(entry, [
        [0, 1, 2],
        [3, 4],
      ]),
      true,
    );
    final partial = await c.s.partialBody(entry.key);
    _equals('partialBody().size', partial?.size, 5);
    _equals('partialBody().id', partial?.id, entry.id);
    _equals('partialBodies()', (await c.s.partialBodies()).length, 1);
    _equals('entries()', await c.ids(), <String>[]);
    _equals('variants()', (await c.s.variants(entry.key)).length, 0);
    _equals('totalBytes()', await c.s.totalBytes(), 5);
    _equals('openReadPartial()', await c.readPartial(partial!), [
      0,
      1,
      2,
      3,
      4,
    ]);
    final read = c.readPartial(partial);
    final writer = await c.s.openWriteAfterPartial(entry, partial);
    writer
      ..add([5, 6])
      ..add([7]);
    _equals('openReadPartial() while continued', await read, [0, 1, 2, 3, 4]);
    await writer.commit(entry.copyWith(size: 8));
    _equals('body', await c.read(entry), [0, 1, 2, 3, 4, 5, 6, 7]);
    _equals(
      'partialBody() after commit',
      await c.s.partialBody(entry.key),
      null,
    );
    _equals('totalBytes() after commit', await c.s.totalBytes(), 8);
  }),
  _Check(
    'a partial body replaced by another is not read nor continued',
    needsPartial: true,
    (c) async {
      final entry = c.entry('replaced');
      await c.keepPartial(entry, [
        [1, 2, 3],
      ]);
      final first = (await c.s.partialBody(entry.key))!;
      c.clock.advance(const Duration(seconds: 1));
      await c.keepPartial(entry.copyWith(storedAt: c.clock.now()), [
        [7, 7, 7, 7],
      ]);
      _equals(
        'openReadPartial() of the one before',
        await c.readPartial(first),
        null,
      );
      var refused = false;
      try {
        await c.s.openWriteAfterPartial(entry, first);
      } on StateError {
        refused = true;
      }
      _equals('openWriteAfterPartial() of the one before', refused, true);
    },
  ),
  _Check('a continued partial body can be kept again', needsPartial: true, (
    c,
  ) async {
    final entry = c.entry('again');
    await c.keepPartial(entry, [
      [1, 2],
    ]);
    final first = (await c.s.partialBody(entry.key))!;
    await c.readPartial(first);
    final writer = await c.s.openWriteAfterPartial(entry, first);
    writer.add([3, 4, 5]);
    _equals(
      'keepPartial() of a continued body',
      await c.s.keepPartial(writer, entry.copyWith(size: 5)),
      true,
    );
    final second = await c.s.partialBody(entry.key);
    _equals('partialBody().size', second?.size, 5);
    _equals('openReadPartial()', await c.readPartial(second!), [1, 2, 3, 4, 5]);
    _equals('totalBytes()', await c.s.totalBytes(), 5);
    // Aborting a continued body removes it.
    await c.readPartial(second);
    await (await c.s.openWriteAfterPartial(entry, second)).abort();
    _equals(
      'partialBody() after abort',
      await c.s.partialBody(entry.key),
      null,
    );
    _equals('totalBytes() after abort', await c.s.totalBytes(), 0);
  }),
  _Check('a partial body replaces the one of its key', needsPartial: true, (
    c,
  ) async {
    final entry = c.entry('replace');
    await c.keepPartial(entry, [
      [1, 2, 3],
    ]);
    await c.keepPartial(entry, [
      [4, 5],
    ]);
    final partial = await c.s.partialBody(entry.key);
    _equals('partialBody().size', partial?.size, 2);
    _equals('openReadPartial()', await c.readPartial(partial!), [4, 5]);
    _equals('totalBytes()', await c.s.totalBytes(), 2);
  }),
  _Check(
    'removePartial() and clear() remove partial bodies',
    needsPartial: true,
    (c) async {
      final a = c.entry('a');
      final b = c.entry('b');
      await c.keepPartial(a, [
        [1],
      ]);
      await c.keepPartial(b, [
        [2, 3],
      ]);
      await c.s.removePartial(a.key);
      _equals(
        'partialBody() after removePartial()',
        await c.s.partialBody(a.key),
        null,
      );
      _equals('totalBytes() after removePartial()', await c.s.totalBytes(), 2);
      await c.s.clear();
      _equals(
        'partialBodies() after clear()',
        await c.s.partialBodies(),
        <CacheEntry>[],
      );
      _equals('totalBytes() after clear()', await c.s.totalBytes(), 0);
    },
  ),
  _Check(
    'partial bodies persist after reopening',
    needsReopen: true,
    needsPartial: true,
    (c) async {
      final entry = c.entry('kept');
      await c.keepPartial(entry, [
        [9, 8, 7],
      ]);
      await c.reopen();
      final partial = await c.s.partialBody(entry.key);
      _equals('partialBody().size', partial?.size, 3);
      _equals('openReadPartial()', await c.readPartial(partial!), [9, 8, 7]);
      _equals('totalBytes()', await c.s.totalBytes(), 3);
    },
  ),
  _Check('the eviction order persists after reopening', needsReopen: true, (
    c,
  ) async {
    final names = await _fillForEviction(c);
    await c.reopen();
    _equals('the order after reopening', await _evictionOrder(c, names), [
      'd2',
      'd1',
      'b',
      'c',
      'a',
      'e',
    ]);
  }),
  _Check('committed entries persist after reopening', needsReopen: true, (
    c,
  ) async {
    final a = c.entry('p1');
    final b = c.entry('p2', vary: {'accept': 'b'});
    await c.write(a, [
      [1, 2],
    ]);
    await c.write(b, [
      [3],
    ]);
    await c.reopen();
    _equals('entries() after reopening', await c.ids(), [a.id, b.id]..sort());
    _equals('body of a after reopening', await c.read(a), [1, 2]);
    _equals('body of b after reopening', await c.read(b), [3]);
    _atLeast('totalBytes() after reopening', await c.s.totalBytes(), 3);
    _equals('entryCount() after reopening', await c.s.entryCount(), 2);
  }),
  _Check('changes persist after reopening', needsReopen: true, (c) async {
    final kept = c.entry('q1');
    final removed = c.entry('q2');
    final stored = await c.write(kept, [
      [1],
    ]);
    await c.write(removed, [
      [2],
    ]);
    await c.s.update(stored.copyWith(headers: {'etag': '"y"'}));
    c.clock.advance(const Duration(days: 2));
    await c.s.touch(kept.id, c.clock.now());
    await c.s.remove(removed.id);
    await c.reopen();
    final read = await c.s.get(kept.id);
    _equals('etag after reopening', read?.etag, '"y"');
    _equals(
      'lastAccessedAt after reopening',
      read?.lastAccessedAt,
      c.clock.now(),
    );
    _equals('removed entry after reopening', await c.s.get(removed.id), null);
  }),
  _Check('clear() persists after reopening', needsReopen: true, (c) async {
    await c.write(c.entry('r'), [
      [1],
    ]);
    await c.s.clear();
    await c.reopen();
    _equals('entries() after reopening', await c.ids(), <String>[]);
    _equals('totalBytes() after reopening', await c.s.totalBytes(), 0);
    _equals('entryCount() after reopening', await c.s.entryCount(), 0);
  }),
  _Check('an aborted write is gone after reopening', needsReopen: true, (
    c,
  ) async {
    final entry = c.entry('s');
    final writer = await c.s.openWrite(entry);
    writer.add([1, 2, 3]);
    await writer.abort();
    await c.reopen();
    _equals('entries() after reopening', await c.ids(), <String>[]);
    _equals('totalBytes() after reopening', await c.s.totalBytes(), 0);
    _equals('entryCount() after reopening', await c.s.entryCount(), 0);
  }),
];
