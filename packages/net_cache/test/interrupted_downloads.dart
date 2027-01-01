// An interrupted download starts from the beginning, whatever the store, the
// options and the caches that use it.
import 'dart:async';

import 'package:http/http.dart' as http;
import 'package:net_cache/net_cache.dart';
import 'package:net_cache/testing.dart';
import 'package:test/test.dart';

import 'helpers.dart';

/// A store as an app may have written it: it keeps the parts of interrupted
/// downloads. Tells what the cache asks of them.
final class KeepingStore extends CacheStore {
  KeepingStore(this.inner);

  final CacheStore inner;
  final asked = <String>[];

  /// The parts that it holds, by their keys.
  final parts = <String, CacheEntry>{};

  /// Whether it refuses to remove a part.
  var refuses = false;

  @override
  bool get keepsPartialBodies => true;

  @override
  Future<List<CacheEntry>> partialBodies() async => [...parts.values];

  @override
  Future<CacheEntry?> partialBody(String key) async {
    asked.add('partialBody');
    return parts[key];
  }

  @override
  Future<bool> keepPartial(CacheWriter writer, CacheEntry partial) async {
    asked.add('keepPartial');
    await writer.abort();
    parts[partial.key] = partial;
    return true;
  }

  @override
  Future<Stream<List<int>>?> openReadPartial(CacheEntry partial) async {
    asked.add('openReadPartial');
    return Stream.value(List.filled(partial.size, 65));
  }

  @override
  Future<CacheWriter> openWriteAfterPartial(
    CacheEntry entry,
    CacheEntry partial,
  ) async {
    asked.add('openWriteAfterPartial');
    throw StateError('Not a part.');
  }

  @override
  Future<void> removePartial(String key) async {
    if (refuses) throw StateError('Refused.');
    parts.remove(key);
  }

  @override
  int get maxBytes => inner.maxBytes;
  @override
  int? get maxEntries => inner.maxEntries;
  @override
  Duration? get maxUnusedAge => inner.maxUnusedAge;
  @override
  Future<List<CacheEntry>> variants(String key) => inner.variants(key);
  @override
  Future<CacheEntry?> get(String id) => inner.get(id);
  @override
  Future<List<CacheEntry>> entries() => inner.entries();
  @override
  Future<StoredResponse?> openRead(CacheEntry entry) => inner.openRead(entry);
  @override
  Future<CacheWriter> openWrite(CacheEntry entry) => inner.openWrite(entry);
  @override
  Future<void> update(CacheEntry entry) => inner.update(entry);
  @override
  Future<void> touch(String id, DateTime time) => inner.touch(id, time);
  @override
  Future<void> remove(String id) => inner.remove(id);
  @override
  Future<void> clear() async {
    await inner.clear();
    if (refuses) throw StateError('Refused.');
    parts.clear();
  }

  @override
  Future<int> totalBytes() => inner.totalBytes();
  @override
  Future<void> flush() => inner.flush();
  @override
  Future<void> close() => inner.close();
}

/// Tests that nothing of an interrupted download is kept, read or continued
/// with the stores that [open] opens, called [name].
void startsFromTheBeginning(String name, CacheStore Function() open) {
  const length = 100000;
  const received = 60000;

  for (final caches in [1, 2]) {
    for (final authorized in [true, false]) {
      test('$name, $caches cache${caches == 1 ? '' : 's'}, '
          '${authorized ? 'authorized' : 'not authorized'}: an interrupted '
          'download starts from the beginning', () async {
        for (final (resume, storage, memory, shared, how) in [
          for (final resume in const [
            ResumeOptions(),
            ResumeOptions(minBytes: 0, maxAge: Duration(days: 3650)),
            ResumeOptions.none,
          ])
            for (final how in ['breaks', 'cancelled'])
              for (final (storage, memory, shared) in const [
                (AuthorizedStorage.store, 0, false),
                (AuthorizedStorage.store, 1 << 20, false),
                (AuthorizedStorage.memoryOnly, 1 << 20, false),
                (AuthorizedStorage.none, 0, false),
                (AuthorizedStorage.store, 0, true),
              ])
                (resume, storage, memory, shared, how),
        ]) {
          final reason =
              '$how, minBytes ${resume.minBytes}, ${storage.name}, memory '
              '$memory, shared $shared';
          final store = open();
          Harness harness() => Harness(
            store: store,
            resume: resume,
            storeAuthorizedResponses: storage,
            memoryMaxBytes: memory,
            shared: shared,
          );
          final one = harness();
          final two = caches == 1 ? one : harness();
          final headers = authorized
              ? const {'authorization': 'Bearer A'}
              : const <String, String>{};
          final asked = <String?>[];
          FakeResponse answer(http.BaseRequest request, Object body) {
            asked
              ..add(request.headers['range'])
              ..add(request.headers['if-range']);
            return FakeResponse(
              200,
              body: body,
              contentLength: length,
              headers: {
                'date': httpDate(one.clock.now()),
                'cache-control': 'max-age=600',
                'accept-ranges': 'bytes',
                'etag': '"1"',
              },
            );
          }

          final body = StreamController<List<int>>()
            ..add(List.filled(received, 65));
          one.serve((request) => answer(request, body.stream));
          if (how == 'breaks') {
            body.addError(http.ClientException('Connection reset'));
            unawaited(body.close());
            await expectLater(
              one.get(headers: headers),
              throwsA(isA<NetCacheNetworkException>()),
              reason: reason,
            );
          } else {
            final request = http.Request('GET', uri)..headers.addAll(headers);
            final response = await one.cache.send(request);
            expect(await response.stream.first, isNotEmpty, reason: reason);
            unawaited(body.close());
          }
          await settle();
          await one.cache.flush();
          expect(await store.partialBodies(), isEmpty, reason: reason);

          for (final h in {two, one}) {
            h.serve((request) => answer(request, List.filled(length, 66)));
            final again = await h.get(
              headers: headers,
              policy: CachePolicy.reload,
            );
            expect(again.bodyBytes, hasLength(length), reason: reason);
            expect(again.bodyBytes.toSet(), {66}, reason: reason);
            expect(again.cacheInfo.resumedFrom, isNull, reason: reason);
          }
          expect(asked, everyElement(isNull), reason: reason);
          if (store is KeepingStore) {
            expect(store.asked, isEmpty, reason: reason);
          }
          expect([...one.errors, ...two.errors], isEmpty, reason: reason);
          await one.close();
          if (caches == 2) await two.close();
        }
      });
    }
  }
}
