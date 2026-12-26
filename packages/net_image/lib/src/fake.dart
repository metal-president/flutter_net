import 'dart:async';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:net_cache/net_cache.dart';
import 'package:net_cache/testing.dart';

/// Replaces the network and the caches of every `NetImage` in tests. Set
/// it with `NetImage.debugOverride = FakeNetImage()`, and set
/// `NetImage.debugOverride = null` when the test ends. Use a new fake for
/// each test; it holds nothing that needs closing.
///
/// Images are answered from memory: no file, timer or real request is
/// left behind, so `pumpAndSettle` finishes. An image arrives as from a
/// network, in parts of 64 KB at most, which the cache stores with no
/// timer, whatever its size ([chunkedImage] sends the parts you ask for:
/// keep each under 512 KB, or see Testing in the README). Decoding an
/// image needs real time, which widget tests do not give by default: let
/// it run with `tester.runAsync` (see the README). A client given to
/// `NetImage.configure`, or to a widget, answers its requests instead of
/// [network]: leave it out in tests that use a fake.
class FakeNetImage {
  /// Creates a fake. URLs without a response get 404.
  FakeNetImage() {
    cache = NetCache(
      store: MemoryStore(),
      client: network,
      clock: clock.now,
      freshness: FreshnessOptions.images,
      logLevel: LogLevel.none,
    );
  }

  /// The fake network behind [cache]; use it for detailed control, such as
  /// [FakeNetwork.latency] or a handler that inspects request headers.
  final network = FakeNetwork();

  /// The clock of [cache].
  final clock = FakeClock();

  /// The cache that every `NetImage` uses while this fake is set.
  late final NetCache cache;

  /// A 1 × 1 transparent PNG.
  static final Uint8List transparentPng = solidPng(1, 1, color: 0x00000000);

  /// A PNG of [width] × [height] pixels in one [color] (0xAARRGGBB), for
  /// tests that check the decoded size.
  static Uint8List solidPng(int width, int height, {int color = 0xff808080}) {
    final rgba = [
      (color >> 16) & 0xff,
      (color >> 8) & 0xff,
      color & 0xff,
      (color >> 24) & 0xff,
    ];
    final raw = BytesBuilder(copy: false);
    final row = Uint8List(1 + width * 4);
    for (var x = 0; x < width; x++) {
      row.setRange(1 + x * 4, 5 + x * 4, rgba);
    }
    for (var y = 0; y < height; y++) {
      raw.add(row);
    }
    final header = ByteData(13)
      ..setUint32(0, width)
      ..setUint32(4, height)
      ..setUint8(8, 8) // Bit depth.
      ..setUint8(9, 6); // RGBA.
    return (BytesBuilder(copy: false)
          ..add(const [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a])
          ..add(_pngChunk('IHDR', header.buffer.asUint8List()))
          ..add(_pngChunk('IDAT', _zlibStored(raw.takeBytes())))
          ..add(_pngChunk('IEND', Uint8List(0))))
        .takeBytes();
  }

  /// Answers [url] with [bytes] (by default [transparentPng]). [headers]
  /// are response headers; by default the image may be cached for a day.
  void image(
    String url, {
    List<int>? bytes,
    Map<String, String>? headers,
    Duration? delay,
  }) {
    network.on(url, (_) async {
      if (delay != null) await Future<void>.delayed(delay);
      return FakeResponse(
        200,
        body: bytes ?? transparentPng,
        headers: headers ?? const {'cache-control': 'max-age=86400'},
      );
    });
  }

  /// Answers [url] with [bytes] split into [chunks] parts, for progress.
  /// A part of 512 KB or more is stored on timers, which the test then has
  /// to run or turn off (see Testing in the README).
  void chunkedImage(String url, List<int> bytes, {int chunks = 4}) {
    network.on(url, (_) {
      final size = (bytes.length / chunks).ceil();
      return FakeResponse(
        200,
        body: Stream.fromIterable([
          for (var i = 0; i < bytes.length; i += size)
            bytes.sublist(i, i + size > bytes.length ? bytes.length : i + size),
        ]),
        contentLength: bytes.length,
        headers: const {'cache-control': 'max-age=86400'},
      );
    });
  }

  /// Answers [url] with [statusCode] and no image.
  void status(String url, int statusCode) {
    network.on(url, (_) => FakeResponse(statusCode, body: 'error'));
  }

  /// Makes requests for [url] fail as if the network were down.
  void networkError(String url) {
    network.on(
      url,
      (request) => throw http.ClientException('Connection failed', request.url),
    );
  }

  /// Makes requests for [url] wait until [response] completes.
  void pending(String url, Future<FakeResponse> response) {
    network.on(url, (_) => response);
  }

  /// When true, every request fails as if offline.
  bool get offline => network.offline;

  set offline(bool value) => network.offline = value;

  /// The number of requests for [url], or for all URLs.
  int requests([String? url]) => network.count(url);
}

Uint8List _pngChunk(String type, Uint8List data) {
  final typeBytes = type.codeUnits;
  final out = ByteData(12 + data.length)..setUint32(0, data.length);
  final bytes = out.buffer.asUint8List()
    ..setRange(4, 8, typeBytes)
    ..setRange(8, 8 + data.length, data);
  out.setUint32(8 + data.length, _crc32(bytes, 4, 8 + data.length));
  return bytes;
}

/// Wraps [data] in a zlib stream of uncompressed deflate blocks.
Uint8List _zlibStored(Uint8List data) {
  final out = BytesBuilder(copy: false)..add(const [0x78, 0x01]);
  var offset = 0;
  do {
    final length = data.length - offset > 0xffff
        ? 0xffff
        : data.length - offset;
    final last = offset + length >= data.length;
    out
      ..addByte(last ? 1 : 0)
      ..addByte(length & 0xff)
      ..addByte(length >> 8)
      ..addByte(~length & 0xff)
      ..addByte((~length >> 8) & 0xff)
      ..add(Uint8List.sublistView(data, offset, offset + length));
    offset += length;
  } while (offset < data.length);
  var a = 1, b = 0;
  for (final byte in data) {
    a = (a + byte) % 65521;
    b = (b + a) % 65521;
  }
  final adler = (b << 16) | a;
  out.add([
    adler >> 24 & 0xff,
    adler >> 16 & 0xff,
    adler >> 8 & 0xff,
    adler & 0xff,
  ]);
  return out.takeBytes();
}

final _crcTable = List<int>.generate(256, (n) {
  var c = n;
  for (var k = 0; k < 8; k++) {
    c = (c & 1) != 0 ? 0xedb88320 ^ (c >> 1) : c >> 1;
  }
  return c;
});

int _crc32(Uint8List bytes, int start, int end) {
  var crc = 0xffffffff;
  for (var i = start; i < end; i++) {
    crc = _crcTable[(crc ^ bytes[i]) & 0xff] ^ (crc >> 8);
  }
  return crc ^ 0xffffffff;
}
