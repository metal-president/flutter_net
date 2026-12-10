@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:net_cache/io.dart';
import 'package:net_cache/net_cache.dart';
import 'package:net_cache/src/keys.dart' show entryId, normalizeUrl;
import 'package:net_cache/testing.dart';
import 'package:test/test.dart';

import 'helpers.dart';

const cacheable = {'cache-control': 'max-age=60', 'x-secret': 'header-value'};

void main() {
  late Directory root;
  var counter = 0;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('net_cache_cipher');
  });

  tearDown(() async {
    DiskStore.decryptWholeBytes = 256 * 1024;
    try {
      await root.delete(recursive: true);
    } on FileSystemException {
      // Already gone.
    }
  });

  Directory dir([String name = 'cache']) =>
      Directory('${root.path}${Platform.pathSeparator}$name');

  DiskStore store({
    Directory? directory,
    StoreCipher? cipher,
    bool encrypted = true,
    int maxBytes = 1 << 20,
    List<NetLogRecord>? logs,
  }) => DiskStore(
    directory ?? dir(),
    maxBytes: maxBytes,
    flushDelay: Duration.zero,
    cipher: encrypted ? cipher ?? InsecureTestCipher(frameBytes: 1024) : null,
    onLog: logs?.add,
  );

  Harness harness(DiskStore s) {
    final h = Harness(store: s);
    addTearDown(h.close);
    return h;
  }

  Directory sub(String name) =>
      Directory('${dir().path}${Platform.pathSeparator}$name');

  Future<List<File>> files(String name) async => [
    await for (final item in sub(name).list())
      if (item is File) item,
  ];

  Future<File> onlyFile(String name) async {
    final all = await files(name);
    expect(all, hasLength(1));
    return all.single;
  }

  Future<void> flip(File file, int at) async {
    final bytes = await file.readAsBytes();
    bytes[at] ^= 0xff;
    await file.writeAsBytes(bytes);
  }

  final body = 'secret body ' * 300;

  group('InsecureTestCipher', () {
    test('round trips small data and detects changes', () {
      final cipher = InsecureTestCipher();
      final data = Uint8List.fromList(utf8.encode('hello world'));
      final sealed = cipher.encrypt(data);
      expect(
        utf8.decode(sealed, allowMalformed: true),
        isNot(contains('hello')),
      );
      expect(cipher.decrypt(sealed), data);
      sealed[13] ^= 1;
      expect(() => cipher.decrypt(sealed), throwsFormatException);
      expect(
        () => InsecureTestCipher(key: [1]).decrypt(cipher.encrypt(data)),
        throwsFormatException,
      );
    });

    test('round trips bodies in any chunks', () async {
      final cipher = InsecureTestCipher(frameBytes: 7);
      for (final length in [0, 1, 7, 8, 100]) {
        final data = List<int>.generate(length, (i) => i % 256);
        final chunks = [
          for (var i = 0; i < length; i += 3)
            data.sublist(i, i + 3 > length ? length : i + 3),
        ];
        final sealed = [
          for (final c
              in await cipher
                  .encryptStream(Stream.fromIterable(chunks))
                  .toList())
            ...c,
        ];
        final rechunked = [
          for (var i = 0; i < sealed.length; i += 5)
            sealed.sublist(i, i + 5 > sealed.length ? sealed.length : i + 5),
        ];
        final plain = [
          for (final c
              in await cipher
                  .decryptStream(Stream.fromIterable(rechunked))
                  .toList())
            ...c,
        ];
        expect(plain, data, reason: 'length $length');
      }
    });

    test('rejects cut off and changed bodies', () async {
      final cipher = InsecureTestCipher(frameBytes: 4);
      final sealed = [
        for (final c
            in await cipher
                .encryptStream(Stream.value(List.filled(10, 1)))
                .toList())
          ...c,
      ];
      Future<void> fails(List<int> bytes) => expectLater(
        cipher.decryptStream(Stream.value(bytes)).toList(),
        throwsFormatException,
      );
      await fails(sealed.sublist(0, sealed.length - 1));
      // Only the first frame.
      await fails(sealed.sublist(0, 4 + 12 + 5 + 4 + 16));
      await fails([...sealed]..[30] ^= 1);
      await fails([...sealed, ...sealed]);
    });
  });

  test('conforms to the store contract', () async {
    final report = await checkStoreConformance(
      () => store(directory: dir('c${counter++}')),
      reopen: (closed) => store(directory: (closed as DiskStore).directory),
    );
    expect(report.failures, isEmpty, reason: '$report');
    // The checks of partial bodies, which an encrypting store does not keep.
    expect(report.skipped, isNotEmpty);
    expect(
      report.skipped.map((s) => s.reason),
      everyElement(contains('partial')),
    );
  });

  test('stores encrypted and serves after a restart', () async {
    final h = harness(store());
    h.respond(200, body: body, headers: cacheable);
    expect((await h.get()).body, body);
    await h.close();

    // Nothing on disk shows the URL, the body or the headers.
    await for (final item in dir().list(recursive: true)) {
      expect(
        item.uri.pathSegments.last,
        isNot(contains('.')),
        reason: item.path,
      );
      if (item is! File || item.path.endsWith('lock')) continue;
      final text = latin1.decode(await item.readAsBytes());
      expect(text, isNot(contains('example.com')), reason: item.path);
      expect(text, isNot(contains('secret body')), reason: item.path);
      expect(text, isNot(contains('header-value')), reason: item.path);
    }
    final name = (await onlyFile('data')).uri.pathSegments.last;
    // The HMAC of the id, and the version of the files.
    expect(name, matches(RegExp(r'^[0-9a-f]{64}-[0-9a-z]+$')));
    expect((await onlyFile('headers')).uri.pathSegments.last, name);

    final again = harness(store());
    final r = await again.get();
    expect(r.body, body);
    expect(r.headers['x-secret'], 'header-value');
    expect(r.cacheInfo.source, CacheSource.cache);
    expect(again.requests, 0);
  });

  test('another cipher id empties the store', () async {
    final first = store(cipher: InsecureTestCipher(id: 'one'));
    final h = harness(first);
    h.respond(200, body: body, headers: cacheable);
    await h.get();
    await h.close();

    final other = store(cipher: InsecureTestCipher(id: 'two'));
    expect(await other.entryCount(), 0);
    expect(await files('data'), isEmpty);
    expect(await files('headers'), isEmpty);
    await other.close();

    final plain = harness(store(encrypted: false));
    plain.respond(200, body: 'plain', headers: cacheable);
    await plain.get();
    await plain.close();
    final encrypted = store();
    expect(await encrypted.entryCount(), 0);
    await encrypted.close();
  });

  test('the byte limit counts the encrypted sizes', () async {
    final s = store();
    final h = harness(s);
    h.respond(200, body: body, headers: cacheable);
    await h.get();
    await h.cache.flush();
    final size = await (await onlyFile('data')).length();
    expect(size, greaterThan(body.length));
    expect(await s.totalBytes(), size);
    final entry = (await s.entries()).single;
    expect(entry.size, body.length);
  });

  test('evicts down to the limit with encrypted sizes', () async {
    // Encryption adds a fixed number of bytes to each entry, which matters
    // for small bodies.
    final s = store(maxBytes: 4000);
    final h = harness(s);
    for (var i = 0; i < 60; i++) {
      h.respond(200, body: 'x' * 40, headers: cacheable, path: '$url$i');
      await h.get(path: '$url$i');
    }
    expect(await s.totalBytes(), lessThanOrEqualTo(4000));
  });

  for (final whole in [true, false]) {
    group(whole ? 'a small body' : 'a large body', () {
      setUp(() {
        if (!whole) DiskStore.decryptWholeBytes = 0;
      });

      test('serves ranges', () async {
        final h = harness(store());
        h.respond(200, body: body, headers: cacheable);
        await h.get();
        final r = await h.get(headers: {'range': 'bytes=1500-1999'});
        expect(r.statusCode, 206);
        expect(r.body, body.substring(1500, 2000));
      });

      test('that fails to decrypt is removed and logged', () async {
        final logs = <NetLogRecord>[];
        final s = store(logs: logs);
        final h = harness(s);
        h.respond(200, body: body, headers: cacheable);
        await h.get();
        await h.cache.flush();
        await flip(await onlyFile('data'), 2000);
        if (whole) {
          // A miss: fetched again.
          final r = await h.get();
          expect(r.body, body);
          expect(r.cacheInfo.source, CacheSource.network);
          expect(h.requests, 2);
        } else {
          final r = await h.cache.send(http.Request('GET', uri));
          await expectLater(
            r.stream.toBytes(),
            throwsA(isA<NetCacheStoreCorruptedException>()),
          );
          expect(await s.entryCount(), 0);
        }
        expect(
          logs.where((l) => l.level == LogLevel.warning).map((l) => l.message),
          contains(contains('could not be decrypted')),
        );
      });
    });
  }

  test('files swapped between two entries are not read as the other '
      'entry', () async {
    const other = 'https://example.com/other';
    final logs = <NetLogRecord>[];
    final h = harness(store(logs: logs));
    // Bodies of the same size, so that only the binding tells them apart.
    h.respond(200, body: 'A' * 3000, headers: cacheable);
    h.respond(200, body: 'B' * 3000, headers: cacheable, path: other);
    await h.get();
    await h.get(path: other);
    await h.cache.flush();
    for (final name in ['data', 'headers']) {
      final pair = await files(name);
      expect(pair, hasLength(2));
      final first = await pair[0].readAsBytes();
      final second = await pair[1].readAsBytes();
      await pair[0].writeAsBytes(second);
      await pair[1].writeAsBytes(first);
    }
    await h.close();

    final again = harness(store(logs: logs));
    again.respond(200, body: 'fresh A', headers: cacheable);
    again.respond(200, body: 'fresh B', headers: cacheable, path: other);
    expect((await again.get()).body, 'fresh A');
    expect((await again.get(path: other)).body, 'fresh B');
    expect(again.requests, 2);
    expect(logs.map((l) => l.message), contains(contains('decrypted')));
  });

  test('a body file swapped alone is not read as the other entry', () async {
    const other = 'https://example.com/other';
    final h = harness(store());
    h.respond(200, body: 'A' * 3000, headers: cacheable);
    h.respond(200, body: 'B' * 3000, headers: cacheable, path: other);
    await h.get();
    await h.get(path: other);
    await h.cache.flush();
    final pair = await files('data');
    final first = await pair[0].readAsBytes();
    final second = await pair[1].readAsBytes();
    await pair[0].writeAsBytes(second);
    await pair[1].writeAsBytes(first);
    await h.close();

    final again = harness(store());
    again.respond(200, body: 'fresh A', headers: cacheable);
    again.respond(200, body: 'fresh B', headers: cacheable, path: other);
    final a = await again.get();
    final b = await again.get(path: other);
    expect(a.body, isNot(contains('B')));
    expect(b.body, isNot(contains('A')));
  });

  test('an encrypted store of the previous format is emptied', () async {
    final h = harness(store());
    h.respond(200, body: body, headers: cacheable);
    await h.get();
    await h.close();
    final index = File('${dir().path}${Platform.pathSeparator}index');
    final bytes = await index.readAsBytes();
    final view = ByteData.sublistView(bytes);
    final length = view.getUint32(0, Endian.little);
    final header = jsonDecode(
      utf8.decode(bytes.sublist(8, 8 + length)),
    ) as Map<String, Object?>;
    expect(header['version'], greaterThan(6));
    header['version'] = 6;
    final payload = utf8.encode(jsonEncode(header));
    var hash = 0x811c9dc5;
    for (final byte in payload) {
      hash = ((hash ^ byte) * 0x01000193) & 0xffffffff;
    }
    final frame = ByteData(8)
      ..setUint32(0, payload.length, Endian.little)
      ..setUint32(4, hash, Endian.little);
    await index.writeAsBytes([
      ...frame.buffer.asUint8List(),
      ...payload,
      ...bytes.sublist(8 + length),
    ]);
    final again = store();
    addTearDown(again.close);
    expect(await again.entries(), isEmpty);
  });

  test('headers that fail to decrypt make a miss', () async {
    final logs = <NetLogRecord>[];
    final h = harness(store(logs: logs));
    h.respond(200, body: body, headers: cacheable);
    await h.get();
    await h.cache.flush();
    await flip(await onlyFile('headers'), 20);
    final r = await h.get();
    expect(r.cacheInfo.source, CacheSource.network);
    expect(logs.map((l) => l.message), contains(contains('decrypted')));
  });

  test('index records that fail to decrypt are discarded', () async {
    final h = harness(store());
    for (final path in ['${url}1', '${url}2']) {
      h.respond(200, body: body, headers: cacheable, path: path);
      await h.get(path: path);
    }
    await h.close();
    // Breaks the first record after the header, keeping its checksum
    // valid: only decryption tells.
    final index = File('${dir().path}${Platform.pathSeparator}index');
    final bytes = await index.readAsBytes();
    final view = ByteData.sublistView(bytes);
    final first = 8 + view.getUint32(0, Endian.little);
    final length = view.getUint32(first, Endian.little);
    bytes[first + 8 + 20] ^= 1;
    var hash = 0x811c9dc5;
    for (var i = first + 8; i < first + 8 + length; i++) {
      hash = ((hash ^ bytes[i]) * 0x01000193) & 0xffffffff;
    }
    view.setUint32(first + 4, hash, Endian.little);
    await index.writeAsBytes(bytes);

    final logs = <NetLogRecord>[];
    final s = store(logs: logs);
    expect(await s.entryCount(), 1);
    expect(logs.map((l) => l.message), contains(contains('decrypted')));
    await s.close();
  });

  test('reads a large index here with a cipher that fails in another '
      'isolate', () async {
    DiskStore.isolateIndexBytes = 0;
    addTearDown(() => DiskStore.isolateIndexBytes = 1024 * 1024);
    _globalCipher = InsecureTestCipher();
    addTearDown(() => _globalCipher = null);
    final h = harness(store(cipher: _GlobalCipher()));
    h.respond(200, body: body, headers: cacheable);
    await h.get();
    await h.close();
    final logs = <NetLogRecord>[];
    final again = harness(store(cipher: _GlobalCipher(), logs: logs));
    expect((await again.get()).body, body);
    expect(again.requests, 0);
    expect(logs, isEmpty);
  });

  for (final sendable in [true, false]) {
    test(
      sendable
          ? 'reads a large index in another isolate'
          : 'reads a large index here with a cipher that cannot be sent',
      () async {
        DiskStore.isolateIndexBytes = 0;
        addTearDown(() => DiskStore.isolateIndexBytes = 1024 * 1024);
        StoreCipher cipher() =>
            sendable ? InsecureTestCipher() : _UnsendableCipher();
        final h = harness(store(cipher: cipher()));
        for (var i = 0; i < 5; i++) {
          h.respond(200, body: 'b$i', headers: cacheable, path: '$url$i');
          await h.get(path: '$url$i');
        }
        await h.close();
        final again = harness(store(cipher: cipher()));
        for (var i = 0; i < 5; i++) {
          expect((await again.get(path: '$url$i')).body, 'b$i');
        }
        expect(again.requests, 0);
      },
    );
  }

  test('keeps entries through a compaction', () async {
    DiskStore.compactionSlack = 0;
    addTearDown(() => DiskStore.compactionSlack = 1000);
    final s = store();
    final h = harness(s);
    for (var i = 0; i < 20; i++) {
      h.respond(200, body: 'b$i', headers: cacheable, path: '$url$i');
      await h.get(path: '$url$i');
      await h.get(path: '$url$i');
    }
    await s.flush();
    await h.close();
    final again = harness(store());
    for (var i = 0; i < 20; i++) {
      expect((await again.get(path: '$url$i')).body, 'b$i');
    }
    expect(again.requests, 0);
  });

  test('removes files that no entry refers to', () async {
    final h = harness(store());
    h.respond(200, body: body, headers: cacheable);
    await h.get();
    await h.close();
    final stray = File(
      '${sub('data').path}${Platform.pathSeparator}${'0' * 64}',
    );
    await stray.writeAsString('stray');
    final s = store();
    final again = harness(s);
    expect((await again.get()).body, body);
    for (var i = 0; i < 100 && await stray.exists(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(await stray.exists(), isFalse);
    expect(await files('data'), hasLength(1));
  });

  test('does not keep partial bodies', () async {
    final s = store();
    expect(s.keepsPartialBodies, isFalse);
    final h = Harness(store: s, resume: const ResumeOptions(minBytes: 1));
    addTearDown(h.close);
    final controller = StreamController<List<int>>();
    h.serve(
      (_) => FakeResponse(
        200,
        body: controller.stream,
        headers: {...cacheable, 'content-length': '100', 'etag': '"a"'},
      ),
    );
    final response = await h.cache.send(http.Request('GET', uri));
    final reading = response.stream.toList();
    controller
      ..add(List.filled(50, 1))
      ..addError(const SocketException('lost'));
    unawaited(controller.close());
    await expectLater(reading, throwsA(anything));
    await settle();
    expect(await s.partialBodies(), isEmpty);
    expect(await files('partial'), isEmpty);
  });

  test('getFile gives a decrypted temporary copy', () async {
    final h = harness(store());
    h.respond(
      200,
      body: body,
      headers: {...cacheable, 'content-type': 'video/mp4'},
    );
    final file = await h.cache.getFile(uri);
    expect(file.isTemporary, isTrue);
    expect(file.notStoredReason, NotStoredReason.encrypted);
    expect(file.file.path, endsWith('.mp4'));
    expect(
      file.file.path,
      isNot(contains(entryId(normalizeUrl(uri), const {}))),
    );
    expect(await file.file.readAsString(), body);
    expect(file.info.isStored, isTrue);
    file.release();
  });
}

/// A cipher that cannot be sent to another isolate.
final class _UnsendableCipher extends StoreCipher {
  final _inner = InsecureTestCipher();
  final _port = RawReceivePort();

  @override
  String get id => _inner.id;

  @override
  List<int> get nameKey => _inner.nameKey;

  @override
  Uint8List encrypt(Uint8List data) {
    _port.hashCode;
    return _inner.encrypt(data);
  }

  @override
  Uint8List decrypt(Uint8List data) => _inner.decrypt(data);

  @override
  Stream<List<int>> encryptStream(Stream<List<int>> body) =>
      _inner.encryptStream(body);

  @override
  Stream<List<int>> decryptStream(Stream<List<int>> encrypted) =>
      _inner.decryptStream(encrypted);
}

/// Set on the isolate of the test only.
InsecureTestCipher? _globalCipher;

/// A cipher whose key is in a global variable, which another isolate does
/// not have.
final class _GlobalCipher extends StoreCipher {
  InsecureTestCipher get _inner =>
      _globalCipher ?? (throw StateError('no key in this isolate'));

  @override
  String get id => 'global';

  @override
  List<int> get nameKey => List.filled(32, 1);

  @override
  Uint8List encrypt(Uint8List data) => _inner.encrypt(data);

  @override
  Uint8List decrypt(Uint8List data) => _inner.decrypt(data);

  @override
  Stream<List<int>> encryptStream(Stream<List<int>> body) =>
      _inner.encryptStream(body);

  @override
  Stream<List<int>> decryptStream(Stream<List<int>> encrypted) =>
      _inner.decryptStream(encrypted);
}
