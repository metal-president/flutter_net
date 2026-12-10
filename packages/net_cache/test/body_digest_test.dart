import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:net_cache/net_cache.dart';
import 'package:net_cache/src/body_digest.dart';
import 'package:test/test.dart';

import 'helpers.dart';

/// [n] bytes from a fixed sequence (its values stay far below 2^53, so
/// that the bytes are the same on the web).
Uint8List bytesOf(int n) {
  final bytes = Uint8List(n);
  var x = 1;
  for (var i = 0; i < n; i++) {
    x = (x * 75 + 74) % 65537;
    bytes[i] = x & 0xff;
  }
  return bytes;
}

void main() {
  test('has fixed values, on every platform', () {
    const expected = {
      0: 'dbef7e397158df4e',
      1: '0d10ababc4a40608',
      2: '530b804fbdade5bc',
      3: '2a7a901dc4a830db',
      4: 'be5e77e016ca047e',
      5: 'c4883e7eded9acea',
      7: 'b8239282c76f363b',
      8: '14d6c0ee653c619b',
      63: 'cc8fa4888ace91c7',
      64: 'ef7ad22b9e0c54d5',
      65: '8218775705673693',
      1000: 'a5a78b1ae7d7178f',
      1 << 20: 'f7ef7907d8667915',
    };
    for (final MapEntry(key: length, value: digest) in expected.entries) {
      expect(bodyDigest(bytesOf(length)), digest, reason: '$length bytes');
    }
  });

  test('does not depend on the chunks of the body, nor on their offsets in '
      'their buffers', () {
    final body = bytesOf(1000);
    final whole = bodyDigest(body);
    for (final step in [1, 2, 3, 4, 5, 7, 13, 64, 999]) {
      final digest = BodyDigest();
      for (var i = 0; i < body.length; i += step) {
        final end = i + step < body.length ? i + step : body.length;
        // A view at an odd offset of a larger buffer.
        final buffer = Uint8List(end - i + 3)
          ..setRange(1, end - i + 1, body, i);
        digest.add(Uint8List.sublistView(buffer, 1, end - i + 1));
      }
      expect(digest.close(), whole, reason: 'chunks of $step bytes');
    }
    expect(bodyDigest(List<int>.of(body)), whole);
  });

  test('tells bodies of the same length and of other lengths apart', () {
    final digests = {
      bodyDigest(const []),
      bodyDigest(const [0]),
      bodyDigest(const [0, 0]),
      bodyDigest(const [0, 0, 0, 0]),
      bodyDigest(const [1, 0, 0, 0]),
      bodyDigest(const [0, 0, 0, 1]),
      bodyDigest(Uint8List(4096)),
      bodyDigest(Uint8List(4097)),
    };
    expect(digests, hasLength(8));
    for (final digest in digests) {
      expect(digest, matches(RegExp(r'^[0-9a-f]{16}$')));
    }
  });

  for (final put in [false, true]) {
    test('is the digest of a body that the cache ${put ? 'puts' : 'downloads'} '
        'and stores', () async {
      final body = bytesOf(100000);
      final h = Harness(store: MemoryStore(maxBytes: 1 << 20));
      addTearDown(h.close);
      final CacheEntry? entry;
      if (put) {
        await h.cache.put(url, body, freshFor: const Duration(minutes: 1));
        entry = (await h.cache.entries()).single;
      } else {
        h.respond(200, body: body, headers: {'cache-control': 'max-age=60'});
        final response = await h.cache.send(http.Request('GET', uri));
        await response.stream.drain<void>();
        entry = await h.cache.entryOf(response);
      }
      expect(entry!.digest, bodyDigest(body));
    });
  }

  test('an entry stored by 0.1.0, with the start of a SHA-256 as its digest, '
      'is reported once as updated when the same content is stored '
      'again', () async {
    final body = bytesOf(1000);
    final store = MemoryStore(maxBytes: 1 << 20);
    final h = Harness(store: store);
    addTearDown(h.close);
    await h.cache.put(url, body, freshFor: const Duration(minutes: 1));
    // The entry as 0.1.0 stored it.
    final entry = (await store.entries()).single;
    final old = entry.copyWith(
      digest: sha256.convert(body).toString().substring(0, 16),
    );
    final writer = await store.openWrite(old);
    writer.add(body);
    await writer.commit(old);
    final types = <CacheChangeType>[];
    final subscription = h.cache.updates.listen(
      (change) => types.add(change.type),
    );
    addTearDown(subscription.cancel);
    await h.cache.put(url, body, freshFor: const Duration(minutes: 1));
    await h.cache.put(url, body, freshFor: const Duration(minutes: 1));
    await pumpEventQueue();
    expect(types, [CacheChangeType.updated, CacheChangeType.notModified]);
  });

  test('cannot be added to or closed again once closed', () {
    final digest = BodyDigest()..add(const [1]);
    digest.close();
    expect(() => digest.add(const [2]), throwsStateError);
    expect(digest.close, throwsStateError);
  });
}
