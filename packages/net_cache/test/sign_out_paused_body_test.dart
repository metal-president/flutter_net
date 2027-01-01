// A body that nobody reads for a while gives up its connection, and asks the
// server for the rest once it is read on (see backpressure_test.dart). That is
// one more request: when the user signed out in between, it is not sent, and
// the body ends with an exception, whoever asked for it.
@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:net_cache/io.dart';
import 'package:net_cache/net_cache.dart';
import 'package:test/test.dart';

import 'files_left.dart';

const _length = 12 << 20;

/// The calls that sign a user out.
final _signOuts = <String, Future<void> Function(NetCache cache)>{
  'clearAuthorized': (cache) => cache.clearAuthorized(),
  'clearAuthorizedKeys': (cache) => cache.clearAuthorizedKeys(),
  'clear': (cache) => cache.clear(),
  'removeWhere with forSignOut': (cache) =>
      cache.removeWhere((_) => true, forSignOut: true),
};

/// A server whose body is full of the first letter of the user, with the same
/// ETag for each of them.
final class _Server extends http.BaseClient {
  /// The user whose credentials the client adds, if it does.
  String? signedIn;

  /// Holds the answers, when set.
  Completer<void>? held;

  /// What was asked: the user, and the range.
  final asked = <String>[];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final user = signedIn ?? request.headers['authorization'] ?? '-';
    final range = request.headers['range'];
    asked.add('$user $range');
    await held?.future;
    final start = range == null
        ? 0
        : int.parse(RegExp(r'bytes=(\d+)-').firstMatch(range)!.group(1)!);
    final chunk = Uint8List(1 << 16)
      ..fillRange(0, 1 << 16, user.codeUnits.first);
    Stream<List<int>> body() async* {
      for (var at = start; at < _length; at += chunk.length) {
        yield at + chunk.length <= _length
            ? chunk
            : Uint8List.sublistView(chunk, 0, _length - at);
        await Future<void>.delayed(Duration.zero);
      }
    }

    return http.StreamedResponse(
      request.url.path == '/small' ? Stream.value([1]) : body(),
      start > 0 ? 206 : 200,
      contentLength: request.url.path == '/small' ? 1 : _length - start,
      headers: {
        'cache-control': 'max-age=600',
        'etag': '"1"',
        'accept-ranges': 'bytes',
        if (start > 0) 'content-range': 'bytes $start-${_length - 1}/$_length',
      },
      request: request,
    );
  }
}

/// A body that is asked for, and not read on until its connection is given
/// up.
final class _Film {
  _Film._(Stream<List<int>> body) {
    reader = body.listen(
      (chunk) {
        _first ??= chunk.first;
        for (final byte in chunk) {
          if (byte != _first) others++;
        }
      },
      onError: ended.complete,
      onDone: () => ended.complete(null),
      cancelOnError: true,
    )..pause();
    addTearDown(() => reader.cancel());
  }

  static final url = Uri.parse('https://example.com/film');

  static Future<_Film> start(
    NetCache cache,
    Map<String, String> headers,
  ) async {
    final response = await cache.send(
      http.Request('GET', url)..headers.addAll(headers),
    );
    final film = _Film._(response.stream);
    await Future<void>.delayed(const Duration(milliseconds: 2600));
    return film;
  }

  late final StreamSubscription<List<int>> reader;
  int? _first;

  /// How many of its bytes are not of the user of the first one.
  int others = 0;

  /// What ended it: null at its end.
  final ended = Completer<Object?>();
}

/// Has [call] run while a [_Film] waits, and reads it on. Returns what ended
/// it, and how many of its bytes are of another user.
Future<(Object?, int)> _readAround(
  NetCache cache,
  Map<String, String> headers,
  Future<void> Function() call,
) async {
  final film = await _Film.start(cache, headers);
  await call();
  film.reader.resume();
  return (await film.ended.future, film.others);
}

void main() {
  for (final (kind, shared) in [
    ('with credentials', false),
    ('whose client adds them', false),
    ('public', false),
    ('with credentials', true),
    ('whose client adds them', true),
  ]) {
    test(
      'a body ($kind) that was not read for a while ends at a sign-out, and '
      'nothing more is sent for it${shared ? ' (a shared cache)' : ''}',
      () async {
        Future<void> check(
          Future<void> Function(NetCache cache) signOut,
        ) async {
          final server = _Server();
          final adds = kind == 'whose client adds them';
          if (adds) server.signedIn = 'a';
          final cache = NetCache(
            client: server,
            shared: shared,
            maxConnectionsPerHost: 1,
            isAuthorized: adds ? (_) => true : hasCredentialHeaders,
            logLevel: LogLevel.none,
          );
          addTearDown(cache.close);
          final (error, others) = await _readAround(
            cache,
            {if (kind == 'with credentials') 'authorization': 'a'},
            () {
              if (adds) server.signedIn = 'b';
              return signOut(cache);
            },
          );
          expect(server.asked, hasLength(1));
          expect(error, isA<NetCacheCancelledException>());
          expect(others, 0);
          // The connection is free for the next request.
          final next = await cache.get(Uri.parse('https://example.com/small'));
          expect(next.bodyBytes, [1]);
        }

        await Future.wait([
          for (final MapEntry(key: how, value: signOut) in _signOuts.entries)
            expectLater(check(signOut), completes, reason: how),
        ]);
      },
    );
  }

  test('so does one that is read on before the sign-out, and waits for a '
      'connection when it comes', () async {
    final server = _Server();
    final cache = NetCache(
      client: server,
      maxConnectionsPerHost: 1,
      logLevel: LogLevel.none,
    );
    addTearDown(cache.close);
    final film = await _Film.start(cache, {'authorization': 'a'});
    server.held = Completer<void>();
    final small = Uri.parse('https://example.com/small');
    final other = cache.get(small);
    await pumpEventQueue();
    film.reader.resume();
    await pumpEventQueue();
    await cache.clearAuthorized();
    server.held!.complete();
    await other;
    expect(await film.ended.future, isA<NetCacheCancelledException>());
    expect(server.asked, ['a null', '- null']);
    expect((await cache.get(small)).bodyBytes, [1]);
  });

  test('in a shared cache, one without credentials goes on', () async {
    await Future.wait([
      for (final MapEntry(key: how, value: signOut) in _signOuts.entries)
        () async {
          final server = _Server();
          final cache = NetCache(
            client: server,
            shared: true,
            logLevel: LogLevel.none,
          );
          addTearDown(cache.close);
          final read = await _readAround(cache, {}, () => signOut(cache));
          expect(read, (null, 0), reason: how);
          expect(server.asked, hasLength(2), reason: how);
        }(),
    ]);
  });

  test('it goes on when nobody signed out, also after a removeWhere without '
      'forSignOut', () async {
    final server = _Server();
    final cache = NetCache(client: server, logLevel: LogLevel.none);
    addTearDown(cache.close);
    expect(
      await _readAround(cache, {'authorization': 'a'}, () async {
        await cache.removeWhere((_) => true);
      }),
      (null, 0),
    );
    expect(server.asked, ['a null', matches(r'^a bytes=\d+-$')]);
  });

  for (final kind in ['MemoryStore', 'DiskStore']) {
    test(
      'nothing of a body that ended so is stored or used again ($kind)',
      () async {
        final root = await Directory.systemTemp.createTemp('net_cache_paused');
        addTearDown(() => root.delete(recursive: true));
        Future<void> check(
          String how,
          Future<void> Function(NetCache cache) signOut, {
          required bool public,
        }) async {
          final place = Directory('${root.path}/$how $public');
          CacheStore open() => kind == 'DiskStore'
              ? DiskStore(place, maxBytes: 1 << 26)
              : MemoryStore(maxBytes: 1 << 26);
          final server = _Server();
          final cache = NetCache(
            store: open(),
            client: server,
            logLevel: LogLevel.none,
          );
          addTearDown(cache.close);
          Map<String, String> of(String user) => {
            if (!public) 'authorization': user,
          };
          final (error, _) = await _readAround(
            cache,
            of('a'),
            () => signOut(cache),
          );
          expect(error, isA<NetCacheCancelledException>());
          await cache.flush();
          expect(await cache.entries(), isEmpty);
          if (kind == 'DiskStore') {
            List<String> large() => [
              for (final file in place.listSync(recursive: true))
                if (file is File && file.lengthSync() >= 1 << 16) file.path,
            ];
            // The files of authorized responses are gone when a sign-out
            // returns. The others are deleted in the background, also those
            // of a removeWhere.
            if (public || how.startsWith('removeWhere')) {
              await untilGone(large, flush: cache.flush);
            } else {
              expect(large(), isEmpty);
            }
          }
          // The next user gets the whole body from the server.
          final next = await cache.get(_Film.url, headers: of('b'));
          expect(next.bodyBytes, hasLength(_length));
          expect(
            next.bodyBytes.toSet(),
            (public ? '-' : 'b').codeUnits.toSet(),
          );
          expect(next.cacheInfo.source, CacheSource.network);
          expect(server.asked, hasLength(2));
          expect(server.asked.last, endsWith(' null'));
        }

        await Future.wait([
          for (final MapEntry(key: how, value: signOut) in _signOuts.entries)
            for (final public in [false, true])
              expectLater(
                check(how, signOut, public: public),
                completes,
                reason: '$how, public: $public',
              ),
        ]);
      },
    );
  }
}
