@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:net_cache/io.dart';
import 'package:net_cache/net_cache.dart';
import 'package:net_cache/proxy.dart';
import 'package:test/test.dart';

import 'continue_downloads.dart';

/// 2 MB with a pattern, so that misplaced bytes show.
final media = Uint8List.fromList([
  for (var i = 0; i < 2 * 1024 * 1024; i++) (i * 7 + i ~/ 256) & 255,
]);

/// A server with a media file that supports ranges, playlists, and a log
/// of the requests it received.
final class Origin {
  Origin({this.host = '127.0.0.1'});

  /// The host name in [base].
  final String host;

  late final HttpServer server;
  final requests = <HttpRequest>[];
  final routes = <String, Future<void> Function(HttpRequest request)>{};

  Uri get base => Uri.parse('http://$host:${server.port}');

  Future<void> start() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      requests.add(request);
      final route = routes[request.uri.path];
      if (route == null) {
        request.response.statusCode = 404;
      } else {
        try {
          await route(request);
        } on Object {
          // The client disconnected.
        }
      }
      try {
        await request.response.close();
      } on Object {
        // The client disconnected.
      }
    });
    routes['/movie.mp4'] = serveMedia;
  }

  Future<void> serveMedia(HttpRequest request) async {
    // Closed by the server's handler.
    // ignore: close_sinks
    final response = request.response;
    response.headers
      ..set('content-type', 'video/mp4')
      ..set('cache-control', 'max-age=600')
      ..set('etag', '"m1"')
      ..set('accept-ranges', 'bytes');
    var start = 0;
    var end = media.length;
    final range = request.headers.value('range');
    if (range != null) {
      final match = RegExp(r'^bytes=(\d*)-(\d*)$').firstMatch(range)!;
      if (match[1]!.isEmpty) {
        start = media.length - int.parse(match[2]!);
      } else {
        start = int.parse(match[1]!);
        if (match[2]!.isNotEmpty) end = int.parse(match[2]!) + 1;
      }
      if (start >= media.length) {
        response
          ..statusCode = 416
          ..headers.set('content-range', 'bytes */${media.length}');
        return;
      }
      response
        ..statusCode = 206
        ..headers.set(
          'content-range',
          'bytes $start-${end - 1}/${media.length}',
        );
    }
    response.contentLength = end - start;
    for (var at = start; at < end; at += 64 * 1024) {
      response.add(media.sublist(at, (at + 64 * 1024).clamp(at, end)));
      await response.flush();
      // Slow enough for a client to disconnect in the middle.
      await Future<void>.delayed(const Duration(milliseconds: 15));
    }
  }

  void text(
    String path,
    String body, {
    String contentType = 'application/vnd.apple.mpegurl',
    String cacheControl = 'max-age=600',
  }) {
    routes[path] = (request) async {
      request.response.headers
        ..set('content-type', contentType)
        ..set('cache-control', cacheControl);
      request.response.add(utf8.encode(body));
    };
  }

  int count(String path) => requests.where((r) => r.uri.path == path).length;

  Future<void> close() => server.close(force: true);
}

void main() {
  late Directory root;
  late Origin origin;
  late NetCache cache;
  late NetCacheProxy proxy;
  late HttpClient player;
  late List<String> logs;

  setUp(() async {
    // Resolved, as a DiskStore takes it for the paths of its files (on
    // macOS the temporary directory is behind a link).
    root = Directory(
      (await Directory.systemTemp.createTemp('net_cache_proxy'))
          .resolveSymbolicLinksSync(),
    );
    origin = Origin();
    await origin.start();
    logs = [];
    cache = NetCache(
      logLevel: LogLevel.debug,
      onLog: (record) => logs.add(record.message),
      store: DiskStore(root, maxBytes: 64 << 20, flushDelay: Duration.zero),
      memoryMaxBytes: 0,
    );
    proxy = await NetCacheProxy.start(cache: cache);
    player = HttpClient();
  });

  tearDown(() async {
    player.close(force: true);
    await proxy.close();
    await cache.close();
    await origin.close();
    await root.delete(recursive: true);
  });

  Future<(HttpClientResponse, Uint8List)> fetch(
    Uri url, {
    String? range,
    String method = 'GET',
  }) async {
    final request = await player.openUrl(method, url);
    if (range != null) request.headers.set('range', range);
    final response = await request.close();
    final builder = BytesBuilder(copy: false);
    await response.forEach(builder.add);
    return (response, builder.takeBytes());
  }

  Uri movie() => proxy.urlFor(origin.base.resolve('/movie.mp4'));

  /// Waits until the response for [path] is stored, which can finish
  /// after the player received the whole body.
  Future<void> stored(String path) async {
    final url = origin.base.resolve(path);
    for (var i = 0; i < 500 && !await cache.contains(url); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  test('passes the first chunk on before it is written and digested', () async {
    // A first chunk of 32 MB, as when bytes piled up in the socket, to a
    // store that takes 1 ms for each write (512 ms for the chunk, written
    // 64 KB at a time). The player behind the proxy gets its first byte
    // long before the chunk is written: by then, less than three quarters
    // of it is (the player and the store share the event loop, so a busy
    // machine lets a few slices of writes run first). A chunk written
    // before it is passed on would be written whole.
    final first = Uint8List(32 << 20);
    final store = _SlowStore();
    final local = NetCache(
      store: store,
      client: MockClient.streaming(
        (request, _) async => http.StreamedResponse(
          () async* {
            yield first;
            yield Uint8List(1024);
          }(),
          200,
          contentLength: first.length + 1024,
          headers: {'cache-control': 'max-age=60'},
        ),
      ),
      memoryMaxBytes: 0,
      logLevel: LogLevel.none,
    );
    addTearDown(local.close);
    final localProxy = await NetCacheProxy.start(cache: local);
    addTearDown(localProxy.close);
    final client = HttpClient();
    addTearDown(() => client.close(force: true));
    final request = await client.getUrl(
      localProxy.urlFor(Uri.parse('https://example.com/big')),
    );
    final response = await request.close();
    final writtenAtFirstByte = Completer<int>();
    final subscription = response.listen((_) {
      if (!writtenAtFirstByte.isCompleted) {
        writtenAtFirstByte.complete(store.written);
      }
    });
    final written = await writtenAtFirstByte.future.timeout(
      const Duration(seconds: 30),
    );
    await subscription.cancel();
    expect(written, lessThan(first.length * 3 ~/ 4));
  });

  group('security', () {
    test('listens on 127.0.0.1 with a token in the URL', () {
      final url = movie();
      expect(url.host, '127.0.0.1');
      expect(url.port, proxy.port);
      expect(url.pathSegments.first, hasLength(43));
      expect(url.path, endsWith('/movie.mp4'));
    });

    test('refuses requests without the token or with another one', () async {
      final url = movie();
      final segments = url.pathSegments.skip(1).join('/');
      for (final path in ['/$segments', '/${'A' * 43}/$segments', '/']) {
        final (response, _) = await fetch(url.replace(path: path));
        expect(response.statusCode, 403, reason: path);
      }
      expect(origin.requests, isEmpty);
    });

    test('refuses origins that were not registered', () async {
      final url = movie();
      final token = url.pathSegments.first;
      final (response, _) = await fetch(url.replace(path: '/$token/7/x'));
      expect(response.statusCode, 403);
      expect(origin.requests, isEmpty);
    });

    test('refuses other methods', () async {
      final (response, _) = await fetch(movie(), method: 'POST');
      expect(response.statusCode, 405);
      expect(origin.requests, isEmpty);
    });

    test('sends the headers of urlFor, which are not in the URL', () async {
      origin.text('/a.m3u8', '#EXTM3U\n');
      final url = proxy.urlFor(
        origin.base.resolve('/a.m3u8?x=1'),
        headers: {'Authorization': 'Bearer secret'},
      );
      expect(url.toString(), isNot(contains('secret')));
      expect(url.query, 'x=1');
      await fetch(url);
      expect(
        origin.requests.single.headers.value('authorization'),
        'Bearer secret',
      );
      expect(origin.requests.single.uri.query, 'x=1');
    });

    test('rejects URLs that are not http or https, or have credentials', () {
      expect(
        () => proxy.urlFor(Uri.parse('file:///movie.mp4')),
        throwsArgumentError,
      );
      expect(
        () => proxy.urlFor(Uri.parse('https://user:pass@example.com/a.mp4')),
        throwsArgumentError,
      );
    });
  });

  group('ranges', () {
    test('streams the whole body and stores it', () async {
      final (response, body) = await fetch(movie());
      expect(response.statusCode, 200);
      expect(response.contentLength, media.length);
      expect(body, media);
      await stored('/movie.mp4');
      final (again, second) = await fetch(movie());
      expect(again.statusCode, 200);
      expect(second, media);
      expect(origin.count('/movie.mp4'), 1);
    });

    test('bytes=0- is the whole body, returned as a 206', () async {
      final (response, body) = await fetch(movie(), range: 'bytes=0-');
      expect(response.statusCode, 206);
      expect(
        response.headers.value('content-range'),
        'bytes 0-${media.length - 1}/${media.length}',
      );
      expect(body, media);
      expect(origin.requests.single.headers.value('range'), isNull);
      // Stored.
      await stored('/movie.mp4');
      await fetch(movie(), range: 'bytes=0-');
      expect(origin.count('/movie.mp4'), 1);
    });

    test('a range to the end of a known length is the whole body', () async {
      // A probe, as players send first: to the server, not stored.
      final (probe, probeBody) = await fetch(movie(), range: 'bytes=0-1');
      expect(probe.statusCode, 206);
      expect(probeBody, media.sublist(0, 2));
      final (response, body) = await fetch(
        movie(),
        range: 'bytes=0-${media.length - 1}',
      );
      expect(response.statusCode, 206);
      expect(
        response.headers.value('content-range'),
        'bytes 0-${media.length - 1}/${media.length}',
      );
      expect(body, media);
      expect(origin.requests.last.headers.value('range'), isNull);
      await stored('/movie.mp4');
      await fetch(movie(), range: 'bytes=0-${media.length - 1}');
      expect(origin.count('/movie.mp4'), 2);
    });

    test('other ranges come from a stored body', () async {
      await fetch(movie());
      await stored('/movie.mp4');
      final (middle, middleBody) = await fetch(
        movie(),
        range: 'bytes=1000-1999',
      );
      expect(middle.statusCode, 206);
      expect(middleBody, media.sublist(1000, 2000));
      final (tail, tailBody) = await fetch(movie(), range: 'bytes=-100');
      expect(tail.statusCode, 206);
      expect(tailBody, media.sublist(media.length - 100));
      final (outside, _) = await fetch(
        movie(),
        range: 'bytes=${media.length}-',
      );
      expect(outside.statusCode, 416);
      expect(outside.headers.value('content-range'), 'bytes */${media.length}');
      expect(origin.count('/movie.mp4'), 1);
    });

    test('other ranges go to the server when nothing is stored', () async {
      final (response, body) = await fetch(movie(), range: 'bytes=10-19');
      expect(response.statusCode, 206);
      expect(body, media.sublist(10, 20));
      expect(origin.requests.single.headers.value('range'), 'bytes=10-19');
      expect(await cache.contains(origin.base.resolve('/movie.mp4')), isFalse);
    });

    test('HEAD returns the headers', () async {
      final (response, body) = await fetch(movie(), method: 'HEAD');
      expect(response.statusCode, 200);
      expect(body, isEmpty);
      expect(response.headers.contentType?.mimeType, 'video/mp4');
    });

    test('requests with HEAD give their connections back', () async {
      // More than the cache makes to a host at a time, one after the other.
      for (var i = 0; i < 14; i++) {
        final (response, _) = await fetch(movie(), method: 'HEAD');
        expect(response.statusCode, 200);
      }

      origin.text('/text', 'a text', contentType: 'text/plain');
      final text = await cache
          .get(origin.base.resolve('/text'))
          .timeout(const Duration(seconds: 10));
      expect(text.body, 'a text');
      expect((await fetch(movie())).$2, media);
    });

    test('requests with HEAD whose player leaves give them back too', () async {
      final bodies = <StreamController<List<int>>>[];
      final other = NetCache(
        client: MockClient.streaming((request, _) async {
          if (request.method != 'HEAD') {
            return http.StreamedResponse(Stream.value([1]), 200);
          }
          // Of a client that does not end the body.
          final body = StreamController<List<int>>();
          bodies.add(body);
          return http.StreamedResponse(
            body.stream,
            200,
            headers: {'content-type': 'video/mp4'},
          );
        }),
      );
      addTearDown(other.close);
      final its = await NetCacheProxy.start(cache: other);
      addTearDown(its.close);
      final url = Uri.parse('https://example.com/movie.mp4');
      for (var i = 0; i < 14; i++) {
        final target = its.urlFor(url);
        final socket = await Socket.connect(target.host, target.port);
        socket.write(
          'HEAD ${target.path} HTTP/1.1\r\n'
          'host: ${target.host}:${target.port}\r\n\r\n',
        );
        if (i.isEven) {
          // Once it has the answer.
          expect(ascii.decode(await socket.first), contains('200 OK'));
        } else {
          while (bodies.length <= i) {
            await Future<void>.delayed(const Duration(milliseconds: 1));
          }
        }
        socket.destroy();
      }
      final response = await other
          .get(url)
          .timeout(const Duration(seconds: 10));
      expect(response.bodyBytes, [1]);
      expect(bodies, hasLength(14));
      while (bodies.any((body) => body.hasListener)) {
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }
    });

    test('a request with HEAD ends with its answer, also when the client does '
        'not end the body', () async {
      final other = NetCache(
        client: MockClient.streaming(
          (_, _) async => http.StreamedResponse(
            StreamController<List<int>>().stream,
            200,
            headers: {'content-type': 'video/mp4'},
          ),
        ),
      );
      addTearDown(other.close);
      final its = await NetCacheProxy.start(cache: other);
      addTearDown(its.close);
      final target = its.urlFor(Uri.parse('https://example.com/movie.mp4'));
      // As many as the cache makes to a host at a time, and more.
      for (var i = 0; i < 8; i++) {
        final socket = await Socket.connect(target.host, target.port);
        addTearDown(socket.destroy);
        socket.write(
          'HEAD ${target.path} HTTP/1.1\r\n'
          'host: ${target.host}:${target.port}\r\n\r\n',
        );
        // A player that waits until the proxy closes the connection.
        final answer = await ascii.decoder
            .bind(socket)
            .join()
            .timeout(const Duration(seconds: 10));
        expect(answer, startsWith('HTTP/1.1 200 OK'));
      }
    });

    test('requests with HEAD at the same time are all answered', () async {
      final answers = await Future.wait([
        for (var i = 0; i < 30; i++) fetch(movie(), method: 'HEAD'),
      ]).timeout(const Duration(seconds: 10));
      for (final (response, body) in answers) {
        expect(response.statusCode, 200);
        expect(response.headers.contentLength, media.length);
        expect(body, isEmpty);
      }
    });
  });

  group('disconnects', () {
    test('cancel the fetch, which starts from the beginning', () async {
      final socket = await Socket.connect(
        InternetAddress.loopbackIPv4,
        proxy.port,
      );
      final url = movie();
      socket.write(
        'GET ${url.path} HTTP/1.1\r\nHost: 127.0.0.1\r\n'
        'Range: bytes=0-\r\n\r\n',
      );
      var received = 0;
      final enough = Completer<void>();
      final subscription = socket.listen((data) {
        received += data.length;
        if (received > 900 * 1024 && !enough.isCompleted) enough.complete();
      });
      await enough.future;
      await subscription.cancel();
      socket.destroy();

      final (response, body) = await fetch(url, range: 'bytes=0-');
      expect(response.statusCode, 206);
      expect(body, media);
      for (final request in origin.requests) {
        expect(request.headers.value('range'), anyOf(isNull, 'bytes=0-'));
        expect(request.headers.value('if-range'), isNull);
      }
      expect(logs, isNot(contains(startsWith('Kept'))));
    });

    test('cancel the fetch, which continues where it stopped', () async {
      continueDownloads();
      final socket = await Socket.connect(
        InternetAddress.loopbackIPv4,
        proxy.port,
      );
      final url = movie();
      socket.write(
        'GET ${url.path} HTTP/1.1\r\nHost: 127.0.0.1\r\n'
        'Range: bytes=0-\r\n\r\n',
      );
      var received = 0;
      final enough = Completer<void>();
      final subscription = socket.listen((data) {
        received += data.length;
        if (received > 900 * 1024 && !enough.isCompleted) enough.complete();
      });
      await enough.future;
      await subscription.cancel();
      socket.destroy();
      // The fetch was cancelled, and the part received kept.
      for (var i = 0; i < 500 && !logs.any((l) => l.startsWith('Kept')); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(logs, contains(startsWith('Kept')));

      final (response, body) = await fetch(url, range: 'bytes=0-');
      expect(response.statusCode, 206);
      expect(body, media);
      final continued = origin.requests.last.headers.value('range');
      expect(continued, startsWith('bytes='));
      expect(continued, isNot('bytes=0-'));
      expect(origin.requests.last.headers.value('if-range'), '"m1"');
    });

    test('a player that stops reading stops the download', () async {
      const total = 192 * 1024 * 1024;
      var sent = 0;
      origin.routes['/big.mp4'] = (request) async {
        // Closed by the server's handler.
        // ignore: close_sinks
        final response = request.response;
        response.headers
          ..set('content-type', 'video/mp4')
          ..set('cache-control', 'max-age=600');
        response.contentLength = total;
        final chunk = Uint8List(256 * 1024);
        while (sent < total) {
          response.add(chunk);
          await response.flush();
          sent += chunk.length;
        }
      };
      final socket = await Socket.connect(
        InternetAddress.loopbackIPv4,
        proxy.port,
      );
      addTearDown(socket.destroy);
      final url = proxy.urlFor(origin.base.resolve('/big.mp4'));
      socket.write('GET ${url.path} HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n');
      var received = 0;
      final started = Completer<void>();
      final subscription = socket.listen((data) {
        received += data.length;
        if (received > 1024 * 1024 && !started.isCompleted) started.complete();
      });
      await started.future;
      // The player buffered enough and stops reading.
      subscription.pause();
      await Future<void>.delayed(const Duration(seconds: 2));
      // What waits in the cache (about 4 MB) and in the socket buffers,
      // not the whole body.
      expect(sent, lessThan(total ~/ 2));
      await subscription.cancel();
    });

    test('players that stop reading do not hold the connections of their '
        'host', () async {
      const total = 64 * 1024 * 1024;
      final chunk = Uint8List(256 * 1024);
      Future<void> big(HttpRequest request) async {
        // Closed by the server's handler.
        // ignore: close_sinks
        final response = request.response;
        response.headers
          ..set('content-type', 'video/mp4')
          ..set('cache-control', 'max-age=600')
          ..set('etag', '"b1"')
          ..set('accept-ranges', 'bytes');
        var start = 0;
        final range = request.headers.value('range');
        if (range != null) {
          start = int.parse(RegExp(r'bytes=(\d+)-').firstMatch(range)![1]!);
          response
            ..statusCode = 206
            ..headers.set('content-range', 'bytes $start-${total - 1}/$total');
        }
        response.contentLength = total - start;
        for (var at = start; at < total; at += chunk.length) {
          response.add(
            at + chunk.length <= total ? chunk : chunk.sublist(0, total - at),
          );
          await response.flush();
        }
      }

      origin.text('/small.txt', 'small', contentType: 'text/plain');
      final sockets = <Socket>[];
      addTearDown(() {
        for (final socket in sockets) {
          socket.destroy();
        }
      });
      for (var i = 0; i < 6; i++) {
        origin.routes['/big$i.mp4'] = big;
        final socket = await Socket.connect(
          InternetAddress.loopbackIPv4,
          proxy.port,
        );
        sockets.add(socket);
        final url = proxy.urlFor(origin.base.resolve('/big$i.mp4'));
        socket.write('GET ${url.path} HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n');
        final started = Completer<void>();
        // Ended by destroying the socket in the tear-down.
        // ignore: cancel_subscriptions
        late final StreamSubscription<Uint8List> subscription;
        subscription = socket.listen((data) {
          if (!started.isCompleted) {
            started.complete();
            // The player buffered enough and stops reading.
            subscription.pause();
          }
        });
        await started.future;
      }
      final response = await cache
          .send(http.Request('GET', origin.base.resolve('/small.txt')))
          .timeout(const Duration(seconds: 10));
      expect(await response.stream.bytesToString(), 'small');
    }, timeout: const Timeout(Duration(seconds: 60)));

    test('close stops the requests in progress', () async {
      final request = await player.openUrl('GET', movie());
      final response = await request.close();
      final done = response.drain<void>().then<Object?>(
        (_) => null,
        onError: (Object e) => e,
      );
      await proxy.close();
      expect(await done, isNotNull);
      expect(() => proxy.urlFor(origin.base), throwsStateError);
    });
  });

  group('HLS', () {
    test('keeps keys away from the proxy in a playlist that a relative '
        'redirect led to', () async {
      // The URIs of the playlist are resolved against the URL the redirect
      // led to. A relative one there (as the client of http 1.6.0 gave)
      // left the key relative, and the player fetched it through the proxy.
      origin.routes['/hls/start.m3u8'] = (request) async {
        request.response
          ..statusCode = 302
          ..headers.set('location', 'main.m3u8?sig=1');
      };
      origin.text(
        '/hls/main.m3u8',
        [
          '#EXTM3U',
          '#EXT-X-KEY:METHOD=AES-128,URI="key.bin",IV=0x1',
          '#EXTINF:4.0,',
          'segment1.ts',
          '',
        ].join('\n'),
      );
      final url = proxy.urlFor(origin.base.resolve('/hls/start.m3u8'));
      final (response, body) = await fetch(url);
      expect(response.statusCode, 200);
      final lines = utf8.decode(body).split('\n');
      final prefix = 'http://127.0.0.1:${proxy.port}/${url.pathSegments[0]}/';
      expect(lines[1], contains('URI="${origin.base}/hls/key.bin"'));
      expect(lines[3], '${prefix}0/hls/segment1.ts');
    });

    test('rewrites absolute URLs and keeps keys away from the proxy', () async {
      final other = Origin(host: 'localhost');
      await other.start();
      addTearDown(other.close);
      other.text('/other.ts', 'segment', contentType: 'video/mp2t');
      final playlist = [
        '#EXTM3U',
        '#EXT-X-VERSION:7',
        '#EXT-X-KEY:METHOD=AES-128,URI="key.bin",IV=0x1',
        '#EXT-X-SESSION-KEY:METHOD=AES-128,URI="https://keys.example/k"',
        '#EXT-X-MAP:URI="init.mp4"',
        '#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",NAME="en",URI="audio/en.m3u8"',
        '#EXT-X-I-FRAME-STREAM-INF:BANDWIDTH=1,URI="${other.base}/i.m3u8"',
        '# a comment with URI="x"',
        '#EXTINF:4.0,',
        'segment1.ts',
        '#EXTINF:4.0,',
        '${origin.base}/hls/segment2.ts?sig=abc',
        '#EXTINF:4.0,',
        '${other.base}/other.ts',
        '',
      ].join('\r\n');
      origin.text('/hls/main.m3u8', playlist);
      final url = proxy.urlFor(
        origin.base.resolve('/hls/main.m3u8'),
        headers: {'authorization': 'token'},
      );
      final (response, body) = await fetch(url);
      expect(response.statusCode, 200);
      expect(response.contentLength, body.length);
      final lines = utf8.decode(body).split('\r\n');
      final prefix = 'http://127.0.0.1:${proxy.port}/${url.pathSegments[0]}/';
      // Keys: absolute, to the server.
      expect(lines[2], contains('URI="${origin.base}/hls/key.bin"'));
      expect(lines[3], contains('URI="https://keys.example/k"'));
      // Other URIs: to the proxy.
      expect(lines[4], 'URI="${prefix}0/hls/init.mp4"'.withTag('#EXT-X-MAP:'));
      expect(lines[5], contains('URI="${prefix}0/hls/audio/en.m3u8"'));
      expect(lines[6], contains('URI="$prefix'));
      expect(lines[6], endsWith('/i.m3u8"'));
      expect(lines[7], '# a comment with URI="x"');
      expect(lines[9], '${prefix}0/hls/segment1.ts');
      expect(lines[11], '${prefix}0/hls/segment2.ts?sig=abc');
      expect(lines[13], startsWith(prefix));
      expect(lines[13], isNot(startsWith('${prefix}0/')));

      // The segment of the other host is fetched without the headers.
      final (segment, segmentBody) = await fetch(Uri.parse(lines[13]));
      expect(segment.statusCode, 200);
      expect(utf8.decode(segmentBody), 'segment');
      expect(other.requests.single.headers.value('authorization'), isNull);

      // The original playlist is stored; it is rewritten each time.
      await stored('/hls/main.m3u8');
      final original = await cache.get(origin.base.resolve('/hls/main.m3u8'));
      expect(original.body, playlist);
      final (_, again) = await fetch(url);
      expect(again, body);
      expect(origin.count('/hls/main.m3u8'), 1);
    });

    test('relative URLs go through the proxy with the headers', () async {
      origin
        ..text('/hls/main.m3u8', '#EXTM3U\n#EXTINF:4,\nsegment1.ts\n')
        ..text('/hls/segment1.ts', 'one', contentType: 'video/mp2t');
      final url = proxy.urlFor(
        origin.base.resolve('/hls/main.m3u8'),
        headers: {'authorization': 'token'},
      );
      final (_, body) = await fetch(url);
      final segmentUrl = Uri.parse(utf8.decode(body).split('\n')[2]);
      // The player resolves a relative URL the same way.
      expect(segmentUrl, url.resolve('segment1.ts'));
      final (_, segment) = await fetch(url.resolve('segment1.ts'));
      expect(utf8.decode(segment), 'one');
      expect(origin.requests.last.headers.value('authorization'), 'token');
    });

    test('recognizes a playlist by its body', () async {
      origin.text(
        '/list',
        '\uFEFF#EXTM3U\nhttp://127.0.0.1:1/a.ts\n',
        contentType: 'text/plain',
      );
      final (_, body) = await fetch(proxy.urlFor(origin.base.resolve('/list')));
      expect(body.sublist(0, 3), [0xEF, 0xBB, 0xBF]);
      final text = utf8.decode(body.sublist(3));
      expect(text, startsWith('#EXTM3U\n'));
      expect(text, contains('http://127.0.0.1:${proxy.port}/'));
    });

    test('headersForOtherHosts sends them to other hosts', () async {
      await proxy.close();
      proxy = await NetCacheProxy.start(
        cache: cache,
        headersForOtherHosts: true,
      );
      final other = Origin(host: 'localhost');
      await other.start();
      addTearDown(other.close);
      other.text('/b.ts', 'b', contentType: 'video/mp2t');
      origin.text('/main.m3u8', '#EXTM3U\n${other.base}/b.ts\n');
      final (_, body) = await fetch(
        proxy.urlFor(
          origin.base.resolve('/main.m3u8'),
          headers: {'authorization': 'token'},
        ),
      );
      await fetch(Uri.parse(utf8.decode(body).split('\n')[1]));
      expect(other.requests.single.headers.value('authorization'), 'token');
    });

    test('the headers go to the same scheme, host and port only', () async {
      // The same host on another port is another origin.
      final other = Origin();
      await other.start();
      addTearDown(other.close);
      other.text('/b.ts', 'b', contentType: 'video/mp2t');
      origin.text('/a.ts', 'a', contentType: 'video/mp2t');
      origin.text(
        '/main.m3u8',
        '#EXTM3U\n${other.base}/b.ts\n${origin.base}/a.ts\n',
      );
      final (_, body) = await fetch(
        proxy.urlFor(
          origin.base.resolve('/main.m3u8'),
          headers: {'authorization': 'token'},
        ),
      );
      final lines = utf8.decode(body).split('\n');
      await fetch(Uri.parse(lines[1]));
      await fetch(Uri.parse(lines[2]));
      expect(other.requests.single.headers.value('authorization'), isNull);
      expect(origin.requests.last.headers.value('authorization'), 'token');
    });

    test('a reason phrase with line breaks adds no header', () async {
      final injecting = NetCache(
        client: MockClient(
          (request) async => http.Response(
            'x',
            200,
            reasonPhrase: 'OK\r\nx-injected: 1',
            headers: {'content-type': 'video/mp4'},
          ),
        ),
        memoryMaxBytes: 0,
      );
      addTearDown(injecting.close);
      final other = await NetCacheProxy.start(cache: injecting);
      addTearDown(other.close);
      final (response, body) = await fetch(
        other.urlFor(Uri.parse('https://example.com/a.mp4')),
      );
      expect(utf8.decode(body), 'x');
      expect(response.headers.value('x-injected'), isNull);
    });

    test('keeps a limited number of origins, the most recently used', () async {
      final first = movie();
      final stale = proxy.urlFor(
        origin.base.resolve('/movie.mp4'),
        headers: {'authorization': 'stale'},
      );
      for (var i = 0; i < 1100; i++) {
        proxy.urlFor(
          origin.base.resolve('/movie.mp4'),
          headers: {'authorization': 'token $i'},
        );
        // Used, so it stays.
        if (i % 100 == 0) expect(movie(), first);
      }
      expect(proxy.originCount, lessThanOrEqualTo(1024));
      expect((await fetch(stale)).$1.statusCode, 403);
      final (response, body) = await fetch(first);
      expect(response.statusCode, 200);
      expect(body, media);
    });

    test('does not rewrite other bodies', () async {
      origin.text('/a.mpd', '<MPD>http://x/</MPD>', contentType: 'text/xml');
      final (_, body) = await fetch(
        proxy.urlFor(origin.base.resolve('/a.mpd')),
      );
      expect(utf8.decode(body), '<MPD>http://x/</MPD>');
    });
  });

  group('a sign-out', () {
    const a = {'authorization': 'Bearer a'};
    late Uri mine;

    setUp(() {
      // What the user who asks may see.
      origin.routes['/mine'] = (request) async {
        request.response.headers
          ..set('content-type', 'video/mp4')
          ..set('cache-control', 'max-age=600');
        request.response.add(
          utf8.encode('of ${request.headers.value('authorization')}'),
        );
      };
      mine = origin.base.resolve('/mine');
    });

    for (final call in ['clearAuthorized', 'clear']) {
      Future<void> signOut() =>
          call == 'clear' ? cache.clear() : cache.clearAuthorized();

      test('refuses the URLs made with headers once it has returned '
          '($call): nothing is sent with the headers of the user who '
          'signed out, and nothing of that user is stored again', () async {
        final play = proxy.urlFor(mine, headers: a);
        final (first, body) = await fetch(play);
        expect(first.statusCode, 200);
        expect(utf8.decode(body), 'of Bearer a');
        await stored('/mine');

        await signOut();

        final (after, _) = await fetch(play);
        expect(after.statusCode, 403);
        expect((await fetch(play, method: 'HEAD')).$1.statusCode, 403);
        expect((await fetch(play, range: 'bytes=0-')).$1.statusCode, 403);
        expect((await fetch(play, range: 'bytes=3-5')).$1.statusCode, 403);
        expect(origin.count('/mine'), 1);
        await cache.flush();
        expect(await cache.contains(mine), isFalse);
        // Another path of the same origin, which was never asked for.
        final (other, _) = await fetch(play.resolve('/movie.mp4'));
        expect(other.statusCode, 403);
        expect(origin.count('/movie.mp4'), 0);
      });

      test('refuses the URLs made before it without headers too ($call): '
          'the proxy takes a new token, and a URL made anew works', () async {
        final play = movie();
        expect((await fetch(play)).$1.statusCode, 200);
        await stored('/movie.mp4');
        expect(origin.count('/movie.mp4'), 1);

        await signOut();

        expect((await fetch(play)).$1.statusCode, 403);
        expect((await fetch(play, method: 'HEAD')).$1.statusCode, 403);
        expect((await fetch(play, range: 'bytes=0-')).$1.statusCode, 403);
        expect((await fetch(play, range: 'bytes=3-5')).$1.statusCode, 403);
        expect(origin.count('/movie.mp4'), 1);
        final again = movie();
        expect(again.pathSegments.first, hasLength(43));
        expect(again.pathSegments.first, isNot(play.pathSegments.first));
        // The same origin, with the same number: only the token changed.
        expect(again.pathSegments.skip(1), play.pathSegments.skip(1));
        final (response, body) = await fetch(again);
        expect(response.statusCode, 200);
        expect(body, media);
        // Each sign-out takes a new one.
        await signOut();
        final third = movie();
        expect(third.pathSegments.first, isNot(again.pathSegments.first));
        expect(third.pathSegments.first, isNot(play.pathSegments.first));
        expect((await fetch(again)).$1.statusCode, 403);
        expect((await fetch(third)).$1.statusCode, 200);
      });

      test('ends the requests in progress for the URLs made with headers '
          '($call), and not the others: nothing of what was cut is '
          'kept', () async {
        // A body whose second half the server does not send before the
        // test has seen the cut: the sign-out comes while the download is
        // in progress, whatever the speed of the machine.
        final rest = Completer<void>();
        final half = media.length ~/ 2;
        origin.routes['/held.mp4'] = (request) async {
          // Closed by the server's handler.
          // ignore: close_sinks
          final response = request.response;
          response.headers
            ..set('content-type', 'video/mp4')
            ..set('cache-control', 'max-age=600')
            ..set('etag', '"h1"')
            ..set('accept-ranges', 'bytes');
          response.contentLength = media.length;
          response.add(Uint8List.sublistView(media, 0, half));
          await response.flush();
          await rest.future;
          response.add(Uint8List.sublistView(media, half));
        };
        final url = origin.base.resolve('/held.mp4');
        final withHeaders = await player.getUrl(proxy.urlFor(url, headers: a));
        final cut = await withHeaders.close();
        // Half of the body: more than a download needs to have for its
        // part to be kept when it is interrupted.
        var received = 0;
        final gotHalf = Completer<void>();
        final end = cut
            .forEach((chunk) {
              received += chunk.length;
              if (received >= half && !gotHalf.isCompleted) gotHalf.complete();
            })
            .then<Object?>((_) => 'the whole body', onError: (Object e) => e);
        // One with other bytes in its URL, so that it is a download of its
        // own.
        final whole = fetch(
          proxy.urlFor(origin.base.resolve('/movie.mp4?plain')),
        );
        await gotHalf.future;
        // In progress: the proxy took it with the token from before the
        // sign-out (one that came after the call would be refused).
        while (origin.count('/movie.mp4') == 0) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }

        await signOut();

        // Cut: an error, with half of the body. (Not cut, the body would
        // not end: the server still holds its second half.)
        final ended = await Future.any([
          end,
          Future<Object?>.delayed(const Duration(seconds: 5), () => 'not cut'),
        ]);
        expect(ended, isA<HttpException>());
        expect(received, half);
        rest.complete();
        final (response, body) = await whole;
        expect(response.statusCode, 200);
        expect(body, media);
        // The request was sent before the sign-out: the cache keeps no part
        // of its body, and the next request downloads the whole body.
        await cache.flush();
        expect(await cache.store.partialBodies(), isEmpty);
        expect(await cache.contains(url), isFalse);
        final next = await cache.get(url);
        expect(next.bodyBytes, media);
        final last = origin.requests.lastWhere(
          (r) => '${r.uri}' == '/held.mp4',
        );
        expect(last.headers.value('range'), isNull);
        expect(last.headers.value('authorization'), isNull);
      });
    }

    test('is not a removal: remove and removeWhere leave the URLs made '
        'with headers', () async {
      final play = proxy.urlFor(mine, headers: a);
      final plain = movie();
      await fetch(play);
      await stored('/mine');
      expect(await cache.remove(mine), 1);
      await cache.removeWhere((entry) => true);
      final (response, body) = await fetch(play);
      expect(response.statusCode, 200);
      expect(utf8.decode(body), 'of Bearer a');
      expect(origin.count('/mine'), 2);
      // The token stays.
      expect(movie(), plain);
      expect((await fetch(plain)).$1.statusCode, 200);
    });

    test('headers given again afterwards make a new URL, which works: the '
        'one made before stays refused', () async {
      final before = proxy.urlFor(mine, headers: a);
      await cache.clearAuthorized();
      final again = proxy.urlFor(mine, headers: a);
      expect(again, isNot(before));
      // Another URL, since the cache would answer with what it stored for
      // the first one.
      const b = {'authorization': 'Bearer b'};
      final next = proxy.urlFor(mine.replace(query: 'next'), headers: b);
      expect(utf8.decode((await fetch(again)).$2), 'of Bearer a');
      expect(utf8.decode((await fetch(next)).$2), 'of Bearer b');
      expect((await fetch(before)).$1.statusCode, 403);
    });

    for (final call in ['clearAuthorized', 'clear']) {
      for (final during in [false, true]) {
        test('forgets the lengths of the bodies of earlier responses ($call'
            '${during ? ', one that arrives during the sign-out' : ''}): a '
            'range of the next user is not taken for the whole body by the '
            'length of the body of the user who signed out', () async {
          // A body of each user, of another length: 80 bytes for a.
          const aLength = 80;
          final held = Completer<void>();
          origin.routes['/own.mp4'] = (request) async {
            // Closed by the server's handler.
            // ignore: close_sinks
            final response = request.response;
            final user = request.headers.value('authorization')!;
            final ofA = user.endsWith('a');
            if (ofA && during) await held.future;
            final body = utf8.encode(user * (ofA ? 10 : 30));
            response.headers
              ..set('content-type', 'video/mp4')
              ..set('accept-ranges', 'bytes');
            var start = 0;
            var end = body.length;
            final range = request.headers.value('range');
            if (range != null) {
              final match = RegExp(r'^bytes=(\d+)-(\d*)$').firstMatch(range)!;
              start = int.parse(match[1]!);
              if (match[2]!.isNotEmpty) end = int.parse(match[2]!) + 1;
              response
                ..statusCode = 206
                ..headers.set(
                  'content-range',
                  'bytes $start-${end - 1}/${body.length}',
                );
            }
            response
              ..contentLength = end - start
              ..add(body.sublist(start, end));
          };
          final own = origin.base.resolve('/own.mp4');
          Future<void> signOut() =>
              call == 'clear' ? cache.clear() : cache.clearAuthorized();
          const b = {'authorization': 'Bearer b'};
          if (during) {
            // Sent before the sign-out; its response reaches the player
            // once the sign-out began, and a URL of the next user was
            // made, and before the sign-out ends the requests of that
            // user (its store waits until then).
            final head = Completer<void>();
            var holding = false;
            DiskStore.debugBeforeFileOperation = (_, _) async {
              if (holding) await head.future;
            };
            addTearDown(() {
              DiskStore.debugBeforeFileOperation = null;
              if (!head.isCompleted) head.complete();
            });
            final request = await player.openUrl(
              'GET',
              proxy.urlFor(own, headers: a),
            );
            final responding = request.close();
            while (origin.count('/own.mp4') == 0) {
              await Future<void>.delayed(const Duration(milliseconds: 5));
            }
            holding = true;
            final signingOut = signOut();
            proxy.urlFor(own, headers: b);
            held.complete();
            final first = await responding;
            expect(first.statusCode, 200);
            holding = false;
            head.complete();
            await first.drain<void>().then((_) {}, onError: (Object _) {});
            await signingOut;
          } else {
            final (first, firstBody) = await fetch(
              proxy.urlFor(own, headers: a),
            );
            expect(first.statusCode, 200);
            expect(firstBody, hasLength(aLength));
            await signOut();
          }

          final (response, body) = await fetch(
            proxy.urlFor(own, headers: b),
            range: 'bytes=0-${aLength - 1}',
          );
          expect(response.statusCode, 206);
          expect(
            response.headers.value('content-range'),
            startsWith('bytes 0-${aLength - 1}/'),
          );
          expect(body, hasLength(aLength));
        });
      }
    }

    for (final call in ['clearAuthorized', 'clear']) {
      test('a URL made after it answers with the range that is asked for '
          '($call)', () async {
        // The file changes meanwhile.
        var version = 1;
        final held = Completer<void>();
        origin.routes['/file.mp4'] = (request) async {
          // Closed by the server's handler.
          // ignore: close_sinks
          final response = request.response;
          final body = utf8.encode('$version' * (version == 1 ? 80 : 240));
          if (version == 1) await held.future;
          response.headers.set('content-type', 'video/mp4');
          final range = request.headers.value('range');
          if (range == null) {
            response
              ..contentLength = body.length
              ..add(body);
            return;
          }
          expect(range, 'bytes=0-79');
          response
            ..statusCode = 206
            ..headers.set('content-range', 'bytes 0-79/${body.length}')
            ..contentLength = 80
            ..add(body.sublist(0, 80));
        };
        final file = origin.base.resolve('/file.mp4');
        final before = fetch(proxy.urlFor(file));
        while (origin.count('/file.mp4') == 0) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }

        call == 'clear' ? await cache.clear() : await cache.clearAuthorized();
        version = 2;
        final after = proxy.urlFor(file);
        held.complete();
        expect((await before).$2, hasLength(80));

        final (response, body) = await fetch(after, range: 'bytes=0-79');
        expect(response.statusCode, 206);
        expect(response.headers.value('content-range'), 'bytes 0-79/240');
        expect(utf8.decode(body), '2' * 80);
      });
    }

    test('the origins of the user who signed out no longer count', () async {
      final plain = movie();
      for (var i = 0; i < 5; i++) {
        proxy.urlFor(mine, headers: {'authorization': 'token $i'});
      }
      expect(proxy.originCount, 6);
      await cache.clearAuthorized();
      expect(proxy.originCount, 1);
      // As many as the limit can be made again, and the one without
      // headers, used meanwhile, is still there (with the new token).
      final anew = movie();
      expect(anew.pathSegments.skip(1), plain.pathSegments.skip(1));
      for (var i = 0; i < 1023; i++) {
        proxy.urlFor(mine, headers: {'authorization': 'next $i'});
        if (i % 100 == 0) expect(movie(), anew);
      }
      expect(proxy.originCount, 1024);
      expect((await fetch(anew)).$1.statusCode, 200);

      await cache.clear();
      // The change of a clear comes after the call returned.
      await Future<void>.delayed(Duration.zero);
      expect(proxy.originCount, 1);
    });

    test('a closed proxy no longer listens to its cache', () async {
      final other = await NetCacheProxy.start(cache: cache);
      other.urlFor(mine, headers: a);
      await other.close();
      await cache.clearAuthorized();
      expect(other.originCount, 1);
    });

    test('each proxy of the cache takes a new token', () async {
      final second = await NetCacheProxy.start(cache: cache);
      addTearDown(second.close);
      Uri secondMovie() => second.urlFor(origin.base.resolve('/movie.mp4'));
      final one = movie();
      final two = secondMovie();
      await cache.clearAuthorized();
      expect((await fetch(one)).$1.statusCode, 403);
      expect((await fetch(two)).$1.statusCode, 403);
      expect((await fetch(movie())).$1.statusCode, 200);
      expect((await fetch(secondMovie())).$1.statusCode, 200);
    });

    test('of a shared cache: clearAuthorized, which does nothing there, '
        'keeps the token, and clear takes a new one', () async {
      final shared = NetCache(
        shared: true,
        store: MemoryStore(maxBytes: 64 << 20),
        memoryMaxBytes: 0,
        logLevel: LogLevel.none,
      );
      addTearDown(shared.close);
      final sharedProxy = await NetCacheProxy.start(cache: shared);
      addTearDown(sharedProxy.close);
      Uri play() => sharedProxy.urlFor(origin.base.resolve('/movie.mp4'));
      final before = play();
      await shared.clearAuthorized();
      expect(play(), before);
      expect((await fetch(before)).$1.statusCode, 200);

      await shared.clear();

      expect((await fetch(before)).$1.statusCode, 403);
      final after = play();
      expect(after.pathSegments.first, isNot(before.pathSegments.first));
      expect((await fetch(after)).$1.statusCode, 200);
    });

    test('the URLs of a playlist for another host: both are refused, '
        'since the token changed; with the new token, the one made without '
        'the headers works, and the one made with them stays '
        'refused', () async {
      final other = Origin(host: 'localhost');
      await other.start();
      addTearDown(other.close);
      other.text('/b.ts', 'b', contentType: 'video/mp2t');
      origin.text('/main.m3u8', '#EXTM3U\n${other.base}/b.ts\n');
      final playlist = origin.base.resolve('/main.m3u8');
      // The headers of the playlist do not go to the other host.
      final (_, body) = await fetch(proxy.urlFor(playlist, headers: a));
      final plain = Uri.parse(utf8.decode(body).split('\n')[1]);
      // A proxy that sends them there.
      final sending = await NetCacheProxy.start(
        cache: cache,
        headersForOtherHosts: true,
      );
      addTearDown(sending.close);
      final (_, sent) = await fetch(sending.urlFor(playlist, headers: a));
      final withHeaders = Uri.parse(utf8.decode(sent).split('\n')[1]);

      await cache.clearAuthorized();

      expect((await fetch(plain)).$1.statusCode, 403);
      expect((await fetch(withHeaders)).$1.statusCode, 403);
      expect(other.requests, isEmpty);
      // The same URLs with the current token, as a player that has it
      // could make them.
      Uri withToken(Uri url, NetCacheProxy of) => url.replace(
        pathSegments: [
          of.urlFor(origin.base).pathSegments.first,
          ...url.pathSegments.skip(1),
        ],
      );
      final (response, segment) = await fetch(withToken(plain, proxy));
      expect(response.statusCode, 200);
      expect(utf8.decode(segment), 'b');
      expect(other.requests.single.headers.value('authorization'), isNull);
      expect((await fetch(withToken(withHeaders, sending))).$1.statusCode, 403);
      expect(other.requests, hasLength(1));
    });

    test('the cache takes a request that it is given right before a '
        'sign-out, with no wait between, for one of the user who signs '
        'out: it is not sent, and nothing of it is stored', () async {
      // What the proxy counts on when it looks at the number of sign-outs
      // right before it sends.
      final request = http.Request('GET', mine)..headers.addAll(a);
      final sent = expectLater(
        cache.send(request),
        throwsA(isA<NetCacheCancelledException>()),
      );
      await cache.clearAuthorized();
      await sent;
      expect(origin.count(mine.path), 0);
      await cache.flush();
      expect(await cache.contains(mine), isFalse);
    });

    group('that is at work', () {
      late _GatedStore store;
      late NetCache local;
      late NetCacheProxy localProxy;

      setUp(() async {
        store = _GatedStore();
        local = NetCache(
          store: store,
          memoryMaxBytes: 0,
          logLevel: LogLevel.none,
        );
        localProxy = await NetCacheProxy.start(cache: local);
      });

      tearDown(() async {
        final gate = store.gate;
        if (gate != null && !gate.isCompleted) gate.complete();
        await localProxy.close();
        await local.close();
      });

      /// Starts a sign-out, which waits in the store until the gate of
      /// the store is completed.
      Future<Future<Object?>> signOutHeld(String call) async {
        store.gate = Completer<void>();
        final Future<Object?> done = call == 'clear'
            ? local.clear()
            : local.clearAuthorized();
        await store.reached.future;
        return done;
      }

      for (final call in ['clearAuthorized', 'clear']) {
        test('refuses a request for a URL made with headers ($call): '
            'nothing is sent with the headers of the user who signs '
            'out', () async {
          final play = localProxy.urlFor(mine, headers: a);
          await fetch(play);
          // One that was never requested: nothing is stored for it, so a
          // request for it would reach the server.
          final unused = localProxy.urlFor(
            mine.replace(query: 'unused'),
            headers: a,
          );
          // One without headers, never requested either.
          final plain = localProxy.urlFor(mine.replace(query: 'plain'));
          int sent(String uri) =>
              origin.requests.where((r) => '${r.uri}' == uri).length;
          expect(sent('/mine'), 1);

          final signOut = await signOutHeld(call);
          expect((await fetch(play)).$1.statusCode, 403);
          expect((await fetch(unused)).$1.statusCode, 403);
          // Whatever the request: the stored response would answer these.
          expect((await fetch(play, method: 'HEAD')).$1.statusCode, 403);
          expect((await fetch(play, range: 'bytes=0-')).$1.statusCode, 403);
          expect((await fetch(play, range: 'bytes=3-5')).$1.statusCode, 403);
          expect((await fetch(unused, method: 'HEAD')).$1.statusCode, 403);
          // Made with the earlier token.
          expect((await fetch(plain)).$1.statusCode, 403);
          // The next user already has URLs that work, also with the same
          // headers: they name another origin of the proxy. Their
          // answers come once the removal ended (nothing of the user who
          // signs out is read before).
          final again = localProxy.urlFor(
            mine.replace(query: 'again'),
            headers: a,
          );
          expect(again.pathSegments[1], isNot(play.pathSegments[1]));
          expect(again.pathSegments.first, isNot(play.pathSegments.first));
          final plainAgain = localProxy.urlFor(mine.replace(query: 'plain'));
          expect(plainAgain.pathSegments.skip(1), plain.pathSegments.skip(1));
          expect(plainAgain.pathSegments.first, again.pathSegments.first);
          final fetchedAgain = fetch(again);
          var answered = false;
          unawaited(
            fetchedAgain.then<void>(
              (_) => answered = true,
              onError: (Object _) {},
            ),
          );
          await Future<void>.delayed(const Duration(milliseconds: 100));
          expect(answered, isFalse, reason: 'it waits for the removal');

          store.gate!.complete();
          await signOut;
          expect(utf8.decode((await fetchedAgain).$2), 'of Bearer a');
          expect((await fetch(play)).$1.statusCode, 403);
          expect(utf8.decode((await fetch(again)).$2), 'of Bearer a');
          expect(utf8.decode((await fetch(plainAgain)).$2), 'of null');
          // Nothing was sent for the refused requests (those that were
          // sent above came after them).
          expect(sent('/mine'), 1);
          expect(sent('/mine?unused'), 0);
          expect(sent('/mine?plain'), 1);
        });

        test('a playlist that was requested before it, and arrives '
            'meanwhile, makes no URL that sends the headers ($call)', () async {
          final release = Completer<void>();
          origin.routes['/hls/live.m3u8'] = (request) async {
            await release.future;
            request.response.headers
              ..set('content-type', 'application/vnd.apple.mpegurl')
              ..set('cache-control', 'max-age=600');
            request.response.add(utf8.encode('#EXTM3U\n#EXTINF:4,\nnext.ts\n'));
          };
          origin.text('/hls/next.ts', 'next', contentType: 'video/mp2t');
          final play = localProxy.urlFor(
            origin.base.resolve('/hls/live.m3u8'),
            headers: a,
          );
          final playlist = fetch(play);
          while (origin.count('/hls/live.m3u8') == 0) {
            await Future<void>.delayed(const Duration(milliseconds: 5));
          }

          final signOut = await signOutHeld(call);
          release.complete();
          final (response, body) = await playlist;
          expect(response.statusCode, 200);
          final segment = Uri.parse(utf8.decode(body).split('\n')[2]);
          expect(segment.path, endsWith('/hls/next.ts'));
          store.gate!.complete();
          await signOut;

          expect((await fetch(segment)).$1.statusCode, 403);
          expect(origin.count('/hls/next.ts'), 0);
        });

        test('a playlist without headers that was requested before it, '
            'and arrives meanwhile, makes URLs with the earlier token, '
            'which are refused ($call)', () async {
          final release = Completer<void>();
          origin.routes['/open/live.m3u8'] = (request) async {
            await release.future;
            request.response.headers.set(
              'content-type',
              'application/vnd.apple.mpegurl',
            );
            request.response.add(utf8.encode('#EXTM3U\n#EXTINF:4,\nnext.ts\n'));
          };
          origin.text('/open/next.ts', 'next', contentType: 'video/mp2t');
          final url = origin.base.resolve('/open/live.m3u8');
          final play = localProxy.urlFor(url);
          final playlist = fetch(play);
          while (origin.count('/open/live.m3u8') == 0) {
            await Future<void>.delayed(const Duration(milliseconds: 5));
          }

          final signOut = await signOutHeld(call);
          release.complete();
          final (response, body) = await playlist;
          expect(response.statusCode, 200);
          final segment = Uri.parse(utf8.decode(body).split('\n')[2]);
          expect(segment.path, endsWith('/open/next.ts'));
          expect(segment.pathSegments.first, play.pathSegments.first);
          store.gate!.complete();
          await signOut;

          expect((await fetch(segment)).$1.statusCode, 403);
          expect(origin.count('/open/next.ts'), 0);
          // The playlist through a URL made anew gives URLs that work.
          final (_, anew) = await fetch(localProxy.urlFor(url));
          final next = Uri.parse(utf8.decode(anew).split('\n')[2]);
          expect(next.pathSegments.first, isNot(play.pathSegments.first));
          expect(utf8.decode((await fetch(next)).$2), 'next');
        });
      }

      for (final scope in CacheClearScope.values) {
        test('a sign-out that another store of the same storage started '
            '(${scope.name}) takes a new token in its call', () async {
          final play = localProxy.urlFor(mine.replace(query: 'plain'));
          expect((await fetch(play)).$1.statusCode, 200);
          final cleared = local.updates.firstWhere(
            (change) => change.type == CacheChangeType.cleared,
          );
          // The removal waits in the store: the token changed before it.
          store.gate = Completer<void>();
          store.elsewhere.add(scope);
          await store.reached.future;
          expect((await fetch(play)).$1.statusCode, 403);
          final again = localProxy.urlFor(mine.replace(query: 'plain'));
          expect(again.pathSegments.first, isNot(play.pathSegments.first));

          store.gate!.complete();
          await cleared;
          expect((await fetch(play)).$1.statusCode, 403);
          expect((await fetch(again)).$1.statusCode, 200);
        });
      }

      test('of a shared cache: a sign-out that another store told keeps '
          'the token, and a clear that it told takes a new one', () async {
        final sharedStore = _GatedStore();
        final shared = NetCache(
          shared: true,
          store: sharedStore,
          memoryMaxBytes: 0,
          logLevel: LogLevel.none,
        );
        addTearDown(shared.close);
        final sharedProxy = await NetCacheProxy.start(cache: shared);
        addTearDown(sharedProxy.close);
        Uri plain() => sharedProxy.urlFor(mine.replace(query: 'plain'));
        final before = plain();
        sharedStore.elsewhere.add(CacheClearScope.authorized);
        // The stream delivers it in a microtask: by this timer, the cache
        // was told (and does nothing, since it is shared).
        await Future<void>.delayed(Duration.zero);
        expect(plain(), before);
        expect((await fetch(before)).$1.statusCode, 200);

        final cleared = shared.updates.firstWhere(
          (change) => change.type == CacheChangeType.cleared,
        );
        sharedStore.elsewhere.add(CacheClearScope.all);
        await cleared;
        expect((await fetch(before)).$1.statusCode, 403);
        expect(plain().pathSegments.first, isNot(before.pathSegments.first));
      });
    });
  });

  group('start', () {
    test(
      'that cannot listen leaves nothing that listens to the cache',
      () async {
        final other = NetCache(memoryMaxBytes: 0, logLevel: LogLevel.none);
        addTearDown(other.close);
        await expectLater(
          IOOverrides.runZoned(
            () => NetCacheProxy.start(cache: other),
            serverSocketBind: (
              address,
              port, {
              backlog = 0,
              v6Only = false,
              shared = false,
            }) async => throw const SocketException('No port for the test'),
          ),
          throwsA(isA<SocketException>()),
        );
        expect(other.debugListensToUpdates, isFalse);
      },
    );

    test(
      'that listens follows the changes of the cache until it closes',
      () async {
        final other = NetCache(memoryMaxBytes: 0, logLevel: LogLevel.none);
        addTearDown(other.close);
        final started = await NetCacheProxy.start(cache: other);
        expect(other.debugListensToUpdates, isTrue);
        await started.close();
        await pumpEventQueue();
        expect(other.debugListensToUpdates, isFalse);
      },
    );
  });

  group('ensureRunning', () {
    test('does nothing while the proxy listens', () async {
      final port = proxy.port;
      await proxy.ensureRunning();
      expect(proxy.port, port);
    });

    test('listens again, on the same port when it is free', () async {
      final url = movie();
      await proxy.debugStopListening();
      await expectLater(fetch(url), throwsA(isA<SocketException>()));
      await proxy.ensureRunning();
      final (response, body) = await fetch(url);
      expect(response.statusCode, 200);
      expect(body, media);
    });

    test('listens on another port when the port is taken', () async {
      final ports = <int>[];
      await proxy.close();
      proxy = await NetCacheProxy.start(cache: cache, onRestart: ports.add);
      final url = movie();
      final previous = proxy.port;
      await proxy.debugStopListening();
      final blocker = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        previous,
      );
      addTearDown(blocker.close);
      await proxy.ensureRunning();
      expect(proxy.port, isNot(previous));
      expect(ports, [proxy.port]);
      // The token and the origins stay.
      final moved = url.replace(port: proxy.port);
      expect(movie(), moved);
      final (response, _) = await fetch(moved);
      expect(response.statusCode, 200);
    });

    test('keeps the token of the last sign-out on another port', () async {
      await cache.clearAuthorized();
      final url = movie();
      final previous = proxy.port;
      await proxy.debugStopListening();
      final blocker = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        previous,
      );
      addTearDown(blocker.close);
      await proxy.ensureRunning();
      expect(proxy.port, isNot(previous));
      final moved = url.replace(port: proxy.port);
      expect(movie(), moved);
      expect((await fetch(moved)).$1.statusCode, 200);
    });
  });
}

extension on String {
  String withTag(String tag) => '$tag$this';
}

/// A [MemoryStore] whose writers take 1 ms for each chunk.
final class _SlowStore extends CacheStore {
  final inner = MemoryStore(maxBytes: 256 << 20);

  /// The bytes written so far, by every writer.
  var written = 0;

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
  Future<CacheWriter> openWrite(CacheEntry entry) async =>
      _SlowWriter(this, await inner.openWrite(entry));

  @override
  Future<void> update(CacheEntry entry) => inner.update(entry);

  @override
  Future<void> touch(String id, DateTime time) => inner.touch(id, time);

  @override
  Future<void> remove(String id) => inner.remove(id);

  @override
  Future<void> clear() => inner.clear();

  @override
  Future<int> totalBytes() => inner.totalBytes();

  @override
  Future<void> flush() => inner.flush();

  @override
  Future<void> close() => inner.close();
}

final class _SlowWriter implements CacheWriter {
  _SlowWriter(this.store, this.inner);

  final _SlowStore store;
  final CacheWriter inner;

  @override
  void add(List<int> chunk) {
    final watch = Stopwatch()..start();
    while (watch.elapsedMicroseconds < 1000) {}
    inner.add(chunk);
    store.written += chunk.length;
  }

  @override
  Future<CacheEntry> commit(CacheEntry entry) => inner.commit(entry);

  @override
  Future<void> abort() => inner.abort();
}

/// A [MemoryStore] whose listing of entries and whose clear wait for
/// [gate], when one is set: a sign-out lists the entries or clears the
/// store, so it lasts until then.
final class _GatedStore extends CacheStore {
  final inner = MemoryStore(maxBytes: 64 << 20);

  /// When set, a listing or a clear waits for it.
  Completer<void>? gate;

  /// Completed when a listing or a clear waits for [gate].
  final reached = Completer<void>();

  /// The sign-outs and clears of another store of the same storage.
  final elsewhere = StreamController<CacheClearScope>.broadcast();

  @override
  Stream<CacheClearScope> get clearedElsewhere => elsewhere.stream;

  Future<void> _held() async {
    final gate = this.gate;
    if (gate == null || gate.isCompleted) return;
    if (!reached.isCompleted) reached.complete();
    await gate.future;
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
  Future<List<CacheEntry>> entries() async {
    await _held();
    return inner.entries();
  }

  @override
  Future<List<String>> findIds(bool Function(EntrySummary entry) test) async {
    await _held();
    return inner.findIds(test);
  }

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
    await _held();
    return inner.clear();
  }

  @override
  Future<int> totalBytes() => inner.totalBytes();

  @override
  Future<void> flush() => inner.flush();

  @override
  Future<void> close() async {
    await elsewhere.close();
    await inner.close();
  }
}
