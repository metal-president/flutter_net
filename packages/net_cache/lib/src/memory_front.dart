import 'dart:async';
import 'dart:typed_data';

import 'cache_entry.dart';
import 'cache_info.dart';
import 'staged_writer.dart' as staged;
import 'staged_writer.dart' show StagedCacheWriter;
import 'store.dart';

/// Keeps small bodies of [inner] in memory, so that they are served without
/// reading the store: the memory layer of `NetCache` (`memoryMaxBytes`).
///
/// Bodies of up to 1/8 of [memoryMaxBytes] are kept, least recently used
/// first out, up to [memoryMaxBytes] in total. Everything else, including
/// the limits, comes from [inner].
final class MemoryFrontStore extends CacheStore
    implements CloseAwareStore, SignOutTellingStore {
  /// Creates a memory layer of [memoryMaxBytes] over [inner].
  MemoryFrontStore(this.inner, {required this.memoryMaxBytes})
    : assert(memoryMaxBytes > 0, 'memoryMaxBytes must be positive');

  /// The store behind the memory layer.
  final CacheStore inner;

  /// The most bytes of bodies kept in memory.
  final int memoryMaxBytes;

  final _bodies = <String, _Body>{};
  int _bytes = 0;

  /// The bytes of bodies kept in memory.
  int get memoryBytes => _bytes;

  int get _largest => memoryMaxBytes ~/ 8;

  @override
  int get maxBytes => inner.maxBytes;

  @override
  int? get maxEntries => inner.maxEntries;

  @override
  Duration? get maxUnusedAge => inner.maxUnusedAge;

  void _keep(CacheEntry entry, Map<String, String> headers, Uint8List bytes) {
    if (bytes.length > _largest || bytes.length != entry.size) return;
    _forget(entry.id);
    _bodies[entry.id] = _Body(entry, headers, bytes);
    _bytes += bytes.length;
    while (_bytes > memoryMaxBytes && _bodies.isNotEmpty) {
      _forget(_bodies.keys.first);
    }
  }

  void _forget(String id) {
    final body = _bodies.remove(id);
    if (body != null) _bytes -= body.bytes.length;
  }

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
  Future<StoredResponse?> openRead(CacheEntry entry) async {
    final kept = _bodies.remove(entry.id);
    if (kept != null) {
      // The body of the same version only.
      if (kept.isOf(entry)) {
        _bodies[entry.id] = kept;
        return StoredResponse(kept.headers, Stream.value(kept.bytes));
      }
      _bytes -= kept.bytes.length;
    }
    final stored = await inner.openRead(entry);
    if (stored == null || stored.replacedBy != null || entry.size > _largest) {
      return stored;
    }
    return StoredResponse(
      stored.headers,
      _keepWhileReading(stored.body, entry, stored.headers),
    );
  }

  @override
  Future<StoredResponse?> openReadRange(
    CacheEntry entry,
    int start,
    int end,
  ) async {
    final kept = _bodies.remove(entry.id);
    if (kept != null) {
      if (kept.isOf(entry)) {
        _bodies[entry.id] = kept;
        return StoredResponse(
          kept.headers,
          Stream.value(Uint8List.sublistView(kept.bytes, start, end)),
        );
      }
      _bytes -= kept.bytes.length;
    }
    return inner.openReadRange(entry, start, end);
  }

  @override
  Future<Map<String, String>?> readHeaders(CacheEntry entry) async {
    final kept = _bodies[entry.id];
    if (kept != null && kept.isOf(entry)) return kept.headers;
    return inner.readHeaders(entry);
  }

  // Not an async* with await for, which passes a cancel on to the read
  // when the next chunk comes (a read that waits for a file slot would keep
  // its file until it has one), nor with yield*, which does not listen to
  // the read when the cancel comes in the step of the listen (nothing would
  // tell the read that it was let go). The transform listens to the read
  // when the body is listened to, and passes a cancel on at once.
  Stream<List<int>> _keepWhileReading(
    Stream<List<int>> stream,
    CacheEntry entry,
    Map<String, String> headers,
  ) {
    final builder = BytesBuilder(copy: false);
    var failed = false;
    return stream.transform(
      StreamTransformer.fromHandlers(
        handleData: (chunk, sink) {
          builder.add(chunk);
          sink.add(chunk);
        },
        handleError: (error, stackTrace, sink) {
          failed = true;
          sink.addError(error, stackTrace);
        },
        handleDone: (sink) {
          if (!failed) _keep(entry, headers, builder.takeBytes());
          sink.close();
        },
      ),
    );
  }

  @override
  Future<CacheWriter> openWrite(CacheEntry entry) async =>
      _FrontWriter(this, await inner.openWrite(entry));

  // Partial bodies are kept by the inner store only.

  @override
  bool get keepsPartialBodies => inner.keepsPartialBodies;

  @override
  Future<bool> keepPartial(CacheWriter writer, CacheEntry partial) =>
      writer is _FrontWriter
      ? inner.keepPartial(writer._inner, partial)
      : super.keepPartial(writer, partial);

  @override
  Future<CacheEntry?> partialBody(String key) => inner.partialBody(key);

  @override
  Future<List<CacheEntry>> partialBodies() => inner.partialBodies();

  @override
  Future<Stream<List<int>>?> openReadPartial(CacheEntry partial) =>
      inner.openReadPartial(partial);

  @override
  Future<CacheWriter> openWriteAfterPartial(
    CacheEntry entry,
    CacheEntry partial,
  ) async => _FrontWriter(
    this,
    await inner.openWriteAfterPartial(entry, partial),
    // The bytes of the partial body are not added: not kept in memory.
    keepInMemory: false,
  );

  @override
  Future<void> removePartial(String key) => inner.removePartial(key);

  @override
  Future<void> update(CacheEntry entry) async {
    await inner.update(entry);
    // A 304 keeps the body (the stored time, the size and the digest) and
    // may change the headers. A body kept of another version goes.
    final kept = _bodies[entry.id];
    if (kept != null && !kept.isOf(entry)) {
      _forget(entry.id);
    } else if (kept != null) {
      final headers = entry.hasAllHeaders
          ? entry.headers
          : {
              for (final MapEntry(:key, :value) in kept.headers.entries)
                if (!CacheEntry.indexedHeaders.contains(key)) key: value,
              ...entry.headers,
            };
      _bodies[entry.id] = _Body(entry, headers, kept.bytes);
    }
  }

  @override
  Future<void> touch(String id, DateTime time) => inner.touch(id, time);

  @override
  Future<void> remove(String id) async {
    _forget(id);
    await inner.remove(id);
  }

  @override
  Future<void> clear() async {
    _bodies.clear();
    _bytes = 0;
    await inner.clear();
  }

  @override
  Future<void> beforeClear(CacheClearScope scope) => inner.beforeClear(scope);

  @override
  void closeStarted() {
    if (inner case final CloseAwareStore inner) inner.closeStarted();
  }

  @override
  Future<void> tellSignOut() async {
    if (inner case final SignOutTellingStore inner) await inner.tellSignOut();
  }

  @override
  Future<void> clearsDone() => inner.clearsDone();

  /// Those of [inner]; the bodies of their scope that this layer keeps are
  /// forgotten first.
  @override
  Stream<CacheClearScope> get clearedElsewhere =>
      inner.clearedElsewhere.map((scope) {
        for (final MapEntry(key: id, value: body) in _bodies.entries.toList()) {
          if (scope == CacheClearScope.all || body.authorized) {
            _forget(id);
          }
        }
        return scope;
      });

  @override
  bool get keepsEvictionOrder => inner.keepsEvictionOrder;

  @override
  Future<List<EvictionCandidate>> evictionCandidates({
    required int count,
    required DateTime now,
    Set<String> skip = const {},
  }) => inner.evictionCandidates(count: count, now: now, skip: skip);

  @override
  Future<int> totalBytes() => inner.totalBytes();

  @override
  Future<int> entryCount() => inner.entryCount();

  @override
  Future<void> flush() => inner.flush();

  @override
  Future<void> close() async {
    _bodies.clear();
    _bytes = 0;
    await inner.close();
  }
}

final class _Body {
  _Body(CacheEntry entry, this.headers, this.bytes)
    : storedAt = entry.storedAt.millisecondsSinceEpoch,
      digest = entry.digest,
      authorized = entry.authorized;

  /// The version of the entry that the body is of: when it was stored (to
  /// the millisecond, as the stores keep it), and the digest of the body.
  final int storedAt;
  final String? digest;

  /// Whether the entry is of an authorized request.
  final bool authorized;
  final Map<String, String> headers;
  final Uint8List bytes;

  /// Whether this is the body of the version of [entry].
  bool isOf(CacheEntry entry) =>
      storedAt == entry.storedAt.millisecondsSinceEpoch &&
      digest == entry.digest &&
      bytes.length == entry.size;
}

final class _FrontWriter implements StagedCacheWriter {
  _FrontWriter(this._front, this._inner, {bool keepInMemory = true})
    : _small = keepInMemory ? BytesBuilder() : null;

  final MemoryFrontStore _front;
  final CacheWriter _inner;

  /// The body, while it is small enough for the memory layer: a copy of
  /// its chunks, as [CacheWriter.add] asks of a store that keeps them. The
  /// chunks may be lists that an app goes on using (those given to
  /// `NetCache.put` and `putStream`).
  BytesBuilder? _small;
  int _size = 0;

  @override
  void add(List<int> chunk) {
    _size += chunk.length;
    if (_size > _front._largest) {
      _small = null;
    } else {
      _small?.add(chunk);
    }
    _inner.add(chunk);
  }

  @override
  Future<CacheEntry> commit(CacheEntry entry) async {
    final committed = await _inner.commit(entry);
    final small = _small;
    if (small != null) {
      _front._keep(committed, entry.headers, small.takeBytes());
    } else {
      _front._forget(committed.id);
    }
    return committed;
  }

  @override
  Future<void> finishWriting() => staged.finishWriting(_inner);

  @override
  Future<void> prepareCommit(CacheEntry entry) =>
      staged.prepareCommit(_inner, entry);

  @override
  Future<void> abort() => _inner.abort();
}
