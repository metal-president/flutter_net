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
    root = await Directory.systemTemp.createTemp('net_cache_proxy');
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
  });

  group('disconnects', () {
    test('cancel the fetch, which continues where it stopped', () async {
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
  });
}

extension on String {
  String withTag(String tag) => '$tag$this';
}
