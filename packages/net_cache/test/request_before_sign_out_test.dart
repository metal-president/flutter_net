// A request that is still in progress when a user signs out, and whose URL
// has the response to a request of the next user, or none, by the time it
// would return a stored one: it ends with a NetCacheCancelledException,
// whichever store keeps the responses, and is not sent again.
// (request_before_sign_out_web_test.dart: an IndexedDbStore.)
@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:net_cache/io.dart';
import 'package:net_cache/net_cache.dart';
import 'package:net_cache/testing.dart';
import 'package:test/test.dart';

import 'held_store.dart';
import 'helpers.dart';
import 'request_before_sign_out.dart';
import 'same_moment_versions.dart';

void main() {
  group('MemoryStore:', () {
    testRequestsBeforeSignOut(() => MemoryStore(maxBytes: 1 << 20));
    late CacheStore kept;
    setUp(() => kept = HeldStore()..staysOpen = true);
    testRequestsOfNextRun(() => kept);
  });

  group('DiskStore:', () {
    late Directory root;
    var stores = 0;
    setUp(() async {
      root = await Directory.systemTemp.createTemp('net_cache_before');
    });
    tearDown(() => root.delete(recursive: true));

    testRequestsBeforeSignOut(
      () => DiskStore(Directory('${root.path}/${stores++}'), maxBytes: 1 << 20),
    );
    testRequestsOfNextRun(() => DiskStore(root, maxBytes: 1 << 20));
  });

  for (final disk in [false, true]) {
    for (final MapEntry(key: how, value: signOut) in signOuts.entries) {
      test('$how: nor does a getFile return the file of a response stored '
          'after it, from a ${disk ? 'DiskStore' : 'MemoryStore'}', () async {
        final root = await Directory.systemTemp.createTemp('net_cache_before');
        addTearDown(() => root.delete(recursive: true));
        final world = SameMoment(
          disk
              ? DiskStore(root, maxBytes: 1 << 20)
              : MemoryStore(maxBytes: 1 << 20),
        );
        addTearDown(world.cache.close);
        final cache = world.cache;
        await world.read(user: 'a');
        final before = world.holdNextRevalidation();
        final request = world.request(user: 'a');
        final first = expectLater(
          cache.getFile(request.url, headers: request.headers),
          throwsA(isA<NetCacheCancelledException>()),
        );
        await before.arrived;
        await signOut(cache);
        await world.read(user: 'b', policy: CachePolicy.reload);
        before.release();
        await first;
        expect(world.downloads, 2);
      });
    }
  }

  // A store that takes its time.
  test('nor does a request whose stored response is still being opened '
      'when a user signs out', () async {
    final store = HeldStore();
    final world = SameMoment(store, cacheControl: 'max-age=600');
    addTearDown(world.cache.close);
    final cache = world.cache;
    await world.read(user: 'a');
    final opening = store.reading[store.reads] = Completer<void>();
    final first = expectLater(
      world.body(cache.send(world.request(user: 'a'))),
      throwsA(isA<NetCacheCancelledException>()),
    );
    await pumpEventQueue();
    await cache.clearAuthorized();
    await world.read(user: 'b', policy: CachePolicy.reload);
    opening.complete();
    await first;
  });

  for (final user in ['b', null]) {
    for (final builder in [false, true]) {
      test('nor does a request that still looks for a stored response when a '
          'user signs out find one stored after that, of a request '
          '${user == null ? 'without' : 'with'} credentials'
          '${builder ? ' (its headers are not built yet)' : ''}', () async {
        final store = HeldStore();
        final world = SameMoment(store, cacheControl: 'max-age=600');
        addTearDown(world.cache.close);
        final cache = world.cache;
        final finding = store.finding[store.finds] = Completer<void>();
        final request = world.request(user: builder ? null : 'a');
        final first = expectLater(
          world.body(
            cache.send(
              request,
              headersBuilder: builder
                  ? () async => {'authorization': 'a'}
                  : null,
            ),
          ),
          throwsA(isA<NetCacheCancelledException>()),
        );
        await pumpEventQueue();
        await cache.clearAuthorized();
        await world.read(user: user, policy: CachePolicy.reload);
        await cache.flush();
        finding.complete();
        await first;
        expect(world.downloads, 1);
      });
    }
  }

  test('nor one stored before that the sign-out is not for', () async {
    final store = HeldStore();
    final world = SameMoment(store, cacheControl: 'max-age=600');
    addTearDown(world.cache.close);
    final cache = world.cache;
    await world.read(user: 'a');
    await cache.flush();
    final finding = store.finding[store.finds] = Completer<void>();
    final first = expectLater(
      world.body(cache.send(world.request(user: 'a'))),
      throwsA(isA<NetCacheCancelledException>()),
    );
    await pumpEventQueue();
    await cache.removeWhere((entry) => false, forSignOut: true);
    finding.complete();
    await first;
    expect(world.downloads, 1);
  });

  test('nor is a request sent again with the headers that its builder gives '
      'by then', () async {
    final store = HeldStore();
    final world = SameMoment(store, cacheControl: 'max-age=600');
    addTearDown(world.cache.close);
    await world.read(user: 'a');
    final opening = store.reading[store.reads] = Completer<void>();
    var user = 'a';
    final first = expectLater(
      world.body(
        world.cache.send(
          world.request(),
          headersBuilder: () async => {'authorization': user},
        ),
      ),
      throwsA(isA<NetCacheCancelledException>()),
    );
    await pumpEventQueue();
    await world.cache.clearAuthorized();
    user = 'b';
    opening.complete();
    await first;
    expect(world.downloads, 1);
  });

  // The cache answers with it at once, without the store.
  for (final status in [404, 410]) {
    for (final MapEntry(key: how, value: signOut) in signOuts.entries) {
      for (final way in ['get', 'get of a range', 'getFile']) {
        test('$how: nor does a $way that waits for the body of another request '
            'return the $status of the next user, which the cache '
            'remembers', () async {
          for (final clientAdds in [false, true]) {
            var user = 'a';
            final rest = Completer<void>();
            Stream<List<int>> body() async* {
              yield utf8.encode('of ');
              await rest.future;
              yield utf8.encode('a');
            }

            final cache = NetCache(
              store: MemoryStore(maxBytes: 1 << 20),
              isAuthorized: clientAdds ? (_) => true : hasCredentialHeaders,
              client: FakeNetwork(
                fallback: (_) => user == 'a'
                    ? FakeResponse.ok(
                        body(),
                        headers: {'cache-control': 'max-age=600'},
                      )
                    : FakeResponse(status, body: 'b has none'),
              ),
              logLevel: LogLevel.none,
            );
            addTearDown(cache.close);
            final url = Uri.parse('https://example.com/me');
            Map<String, String> headers() => {
              if (!clientAdds) 'authorization': user,
            };
            final range = {
              ...headers(),
              if (way == 'get of a range') 'range': 'bytes=0-1',
            };
            final first = await cache.send(
              http.Request('GET', url)..headers.addAll(range),
            );
            final read = first.stream.drain<void>();
            await settle();
            final second = expectLater(
              way == 'getFile'
                  ? cache.getFile(url, headers: headers())
                  : cache.get(url, headers: range),
              throwsA(isA<NetCacheCancelledException>()),
            );
            await settle();
            await signOut(cache);
            user = 'b';
            expect(
              (await cache.get(url, headers: headers())).statusCode,
              status,
            );
            rest.complete();
            await read;
            await second;
          }
        });
      }
    }
  }

  for (final MapEntry(key: how, value: signOut) in signOuts.entries) {
    for (final user in ['a', null]) {
      test('$how: nor with the headers that a 304 for the next user gives a '
          'response without credentials, while the request waits for the store, '
          'where it found one ${user == null ? 'without' : 'with'}', () async {
        final store = HeldStore();
        final world = SameMoment(
          store,
          cacheControl: 'max-age=600',
          userIn304: true,
        );
        final cache = world.cache;
        addTearDown(cache.close);
        await world.read(user: user);
        final openings = [
          for (var i = 0; i < 2; i++)
            store.reading[store.reads + i] = Completer<void>(),
        ];
        final first = expectLater(
          world.body(cache.send(world.request(user: 'a'))),
          throwsA(isA<NetCacheCancelledException>()),
        );
        await pumpEventQueue();
        await world.read(policy: CachePolicy.reload);
        openings.first.complete();
        await pumpEventQueue();
        await signOut(cache);
        final next = world.body(
          cache.send(world.request(user: 'b'), policy: CachePolicy.revalidate),
        );
        await pumpEventQueue();
        openings.last.complete();
        await first;
        expect((await next).user, 'b');
      });
    }
  }

  test('a request that ends when the server fails lets go of that '
      'answer', () async {
    final arrived = Completer<void>();
    final answers = Completer<void>();
    final letGo = Completer<void>();
    final url = Uri.parse('https://example.com/me');
    final cache = NetCache(
      store: MemoryStore(maxBytes: 1 << 20),
      memoryMaxBytes: 0,
      conditionalRequests: true,
      maxConnections: 1,
      client: FakeNetwork(
        fallback: (request) async {
          if (!request.headers.containsKey('if-none-match')) {
            return FakeResponse.ok(
              'of ${request.headers['authorization']}',
              headers: {
                'etag': '"1"',
                'cache-control': 'max-age=0, stale-if-error=600',
              },
            );
          }
          arrived.complete();
          await answers.future;
          // Its body does not end.
          // ignore: close_sinks
          final body = StreamController<List<int>>(onCancel: letGo.complete)
            ..add([1]);
          return FakeResponse(503, body: body.stream);
        },
      ),
      logLevel: LogLevel.none,
    );
    addTearDown(cache.close);
    Future<CachedResponse> read(String user) =>
        cache.get(url, headers: {'authorization': user}, maxRetries: 0);

    await read('a');
    await cache.flush();
    final first = expectLater(
      read('a'),
      throwsA(isA<NetCacheCancelledException>()),
    );
    await arrived.future;
    await cache.clearAuthorized();
    answers.complete();
    await first;
    // The only connection is free again.
    expect((await read('b')).body, 'of b');
    await letGo.future;
  });

  for (final replaced in [false, true]) {
    final then = replaced ? 'with what is stored' : 'and is sent again';
    test('in a shared cache, whose responses are for everyone, a request '
        'without credentials goes on after a clear $then', () async {
      final world = SameMoment(
        MemoryStore(maxBytes: 1 << 20),
        cacheControl: 'public, max-age=0',
        shared: true,
      );
      addTearDown(world.cache.close);
      final cache = world.cache;
      await world.body(cache.send(world.request()));
      final before = world.holdNextRevalidation();
      final first = world.body(cache.send(world.request()));
      await before.arrived;
      await cache.clear();
      if (replaced) await world.read(user: 'b');
      before.release();
      expect((await first).user, replaced ? 'b' : null);
      expect(world.downloads, 2);
    });
  }

  for (final MapEntry(key: how, value: signOut) in signOuts.entries) {
    // For a retry, for a connection, or for the headers of its builder.
    for (final wait in ['retry', 'connection', 'headers']) {
      test('$how: in a shared cache too, an authorized request that waits '
          '($wait) is not sent with the credentials that the client adds '
          'by then', () async {
        var signedIn = 'a';
        final sent = <String>[];
        final letGo = Completer<void>();
        final cache = NetCache(
          store: MemoryStore(maxBytes: 1 << 20),
          shared: true,
          isAuthorized: (_) => true,
          maxConnections: wait == 'connection' ? 1 : 6,
          retry: const RetryOptions(maxRetries: 1),
          client: FakeNetwork(
            fallback: (request) async {
              sent.add('${request.url.path} of $signedIn');
              if (request.url.path == '/first') await letGo.future;
              if (wait == 'retry' && sent.length == 1) {
                throw http.ClientException('The connection was reset.');
              }
              return FakeResponse(200, body: 'of $signedIn');
            },
          ),
          logLevel: LogLevel.none,
        );
        addTearDown(cache.close);
        Uri url(String path) => Uri.parse('https://example.com/$path');
        if (wait == 'connection') cache.get(url('first')).ignore();
        await pumpEventQueue();
        final waiting = expectLater(
          cache.get(
            url('me'),
            headersBuilder: wait == 'headers'
                ? () async {
                    await letGo.future;
                    return const {};
                  }
                : null,
          ),
          throwsA(isA<NetCacheCancelledException>()),
        );
        await pumpEventQueue();
        final before = [...sent];
        await signOut(cache);
        signedIn = 'b';
        letGo.complete();
        await waiting;
        expect(sent, before);
        expect((await cache.get(url('me'))).body, 'of b');
      });
    }
  }

  for (final MapEntry(key: how, value: signOut) in {
    'clear': (NetCache cache) => cache.clear(),
    'clearAuthorized': (NetCache cache) => cache.clearAuthorized(),
  }.entries) {
    test('nor does a getFile with credentials there go on ($how)', () async {
      final store = HeldStore();
      final world = SameMoment(
        store,
        cacheControl: 'public, max-age=600',
        shared: true,
      );
      addTearDown(world.cache.close);
      await world.read(user: 'a');
      final opening = store.reading[store.reads] = Completer<void>();
      final request = world.request(user: 'a');
      final first = expectLater(
        world.cache.getFile(request.url, headers: request.headers),
        throwsA(isA<NetCacheCancelledException>()),
      );
      await pumpEventQueue();
      await signOut(world.cache);
      opening.complete();
      await first;
      expect(world.downloads, 1);
    });
  }

  test('nor is it sent there after a clear, when it waited for a '
      'connection', () async {
    final sent = <String>[];
    final answers = Completer<void>();
    final cache = NetCache(
      store: MemoryStore(maxBytes: 1 << 20),
      shared: true,
      maxConnections: 1,
      client: FakeNetwork(
        fallback: (request) async {
          sent.add(request.url.path);
          await answers.future;
          return FakeResponse.ok('body');
        },
      ),
      logLevel: LogLevel.none,
    );
    addTearDown(cache.close);
    Uri url(String path) => Uri.parse('https://example.com/$path');
    final first = cache.get(url('first'));
    await pumpEventQueue();
    final waiting = expectLater(
      cache.getFile(url('file'), headers: {'authorization': 'a'}),
      throwsA(isA<NetCacheCancelledException>()),
    );
    final public = cache.get(url('public'));
    await pumpEventQueue();
    expect(sent, ['/first']);
    await cache.clear();
    answers.complete();
    await first;
    await waiting;
    await public;
    expect(sent, ['/first', '/public']);
  });

  for (final MapEntry(key: how, value: signOut) in signOuts.entries) {
    test('$how: what the server itself answers to a request that was sent '
        'before still arrives', () async {
      for (final (method, condition, status) in [
        ('GET', null, 200),
        ('GET', null, 404),
        ('GET', null, 503),
        ('GET', '"0"', 304),
        ('HEAD', null, 200),
        ('PUT', null, 200),
      ]) {
        for (final headers in [
          const <String, String>{},
          {'authorization': 'a'},
        ]) {
          final arrived = Completer<void>();
          final answers = Completer<void>();
          final cache = NetCache(
            store: MemoryStore(maxBytes: 1 << 20),
            client: FakeNetwork(
              fallback: (request) async {
                arrived.complete();
                await answers.future;
                return FakeResponse(status, headers: {'x-own': 'yes'});
              },
            ),
            logLevel: LogLevel.none,
          );
          addTearDown(cache.close);
          final request = http.Request(method, Uri.parse('https://a.example/'))
            ..headers.addAll({...headers, 'if-none-match': ?condition});
          final response = cache.send(request, maxRetries: 0);
          await arrived.future;
          await signOut(cache);
          answers.complete();
          final got = await response;
          await got.stream.drain<void>();
          expect(got.statusCode, status);
          expect(got.headers['x-own'], 'yes');
        }
      }
    });

    // What a request waits for before it is sent: the headers or the URL that
    // they give then are those of the next user.
    for (final wait in ['the store', 'its headers', 'its URL']) {
      // The cache reads no store for one that it passes through.
      for (final conditional in [false, if (wait != 'the store') true]) {
        test(
          '$how: nor is a request sent for the first time that waits for '
          '$wait${conditional ? ' (one that the cache passes through)' : ''}',
          () async {
            final store = HeldStore();
            final world = SameMoment(store);
            addTearDown(world.cache.close);
            final held = Completer<void>();
            if (wait == 'the store') store.finding[0] = held;
            var user = 'a';
            final request = world.request();
            if (conditional) request.headers['if-none-match'] = '"0"';
            final first = expectLater(
              world.body(
                world.cache.send(
                  request,
                  cacheKey: 'picture',
                  headersBuilder: () async {
                    if (wait == 'its headers') await held.future;
                    return {'authorization': user};
                  },
                  resolveUrl: () async {
                    if (wait == 'its URL') await held.future;
                    return request.url;
                  },
                ),
              ),
              throwsA(isA<NetCacheCancelledException>()),
            );
            await pumpEventQueue();
            user = 'b';
            await signOut(world.cache);
            held.complete();
            await first;
            expect(world.downloads, 0);
          },
        );
      }
    }

    // The cache asks the builder for them before it knows whether the request
    // needs the server.
    for (final what in ['Vary', 'a POST']) {
      test('$how: a request whose headers are built to look for its stored '
          'response ($what) is not sent again when that one is gone', () async {
        final store = HeldStore();
        final asked = <String>[];
        final url = Uri.parse('https://example.com/me');
        final cache = NetCache(
          store: store,
          memoryMaxBytes: 0,
          client: FakeNetwork(
            fallback: (request) {
              asked.add('${request.headers['authorization']}');
              return FakeResponse.ok(
                'me',
                headers: {
                  'cache-control': 'max-age=600',
                  if (what == 'Vary') 'vary': 'accept-language',
                },
              );
            },
          ),
        );
        addTearDown(cache.close);
        Future<CachedResponse> ask() {
          Future<Map<String, String>> build() async => {
            'authorization': 'a',
            'accept-language': 'en',
          };
          return what == 'Vary'
              ? cache.get(url, headersBuilder: build)
              : cache.post(
                  url,
                  body: 'q',
                  headersBuilder: build,
                  cachePost: const CachePost(freshFor: Duration(minutes: 9)),
                );
        }

        await ask();
        await cache.flush();
        final opening = store.reading[store.reads] = Completer<void>();
        final first = expectLater(
          ask(),
          throwsA(isA<NetCacheCancelledException>()),
        );
        await pumpEventQueue();
        await signOut(cache);
        opening.complete();
        await first;
        expect(asked, ['a']);
      });
    }

    for (final file in [false, true]) {
      test('$how: nor is ${file ? 'a getFile' : 'one'} without known '
          'credentials sent again that found the response of an authorized '
          'request, as the client may add them', () async {
        final store = HeldStore();
        final world = SameMoment(
          store,
          cacheControl: 'max-age=600',
          clientAdds: true,
        )..signedIn = 'a';
        addTearDown(world.cache.close);
        await world.read();
        final opening = store.reading[store.reads] = Completer<void>();
        final first = expectLater(
          file
              ? world.cache.getFile(world.request().url)
              : world.body(world.cache.send(world.request())),
          throwsA(isA<NetCacheCancelledException>()),
        );
        await pumpEventQueue();
        world.signedIn = 'b';
        await signOut(world.cache);
        opening.complete();
        await first;
        expect(world.downloads, 1);
      });
    }

    test('$how: a request with a builder of headers without credentials ends '
        'as well', () async {
      final store = HeldStore();
      final world = SameMoment(store, cacheControl: 'max-age=600');
      addTearDown(world.cache.close);
      await world.read();
      final opening = store.reading[store.reads] = Completer<void>();
      final first = expectLater(
        world.body(
          world.cache.send(
            world.request(),
            headersBuilder: () async => {'accept': 'image/*'},
          ),
        ),
        throwsA(isA<NetCacheCancelledException>()),
      );
      await pumpEventQueue();
      await signOut(world.cache);
      opening.complete();
      await first;
      expect(world.downloads, 1);
    });

    if (how == 'clear') continue;

    // Both count as requests without credentials when the second one joins.
    for (final forFile in [false, true]) {
      test('$how: a request made after it gets its response when it shared '
          'the ${forFile ? 'getFile' : 'request'} of the user before, which '
          'ends', () async {
        final world = SameMoment(
          MemoryStore(maxBytes: 1 << 20),
          clientAdds: !forFile,
        );
        addTearDown(world.cache.close);
        await world.read();
        world.signedIn = 'a';
        final before = world.holdNextRevalidation();
        Future<Map<String, String>> build() async => {'accept': 'image/*'};
        final first = expectLater(
          forFile
              ? world.cache.getFile(world.request().url, headersBuilder: build)
              : world.body(
                  world.cache.send(world.request(), headersBuilder: build),
                ),
          throwsA(isA<NetCacheCancelledException>()),
        );
        await before.arrived;
        world.signedIn = 'b';
        await signOut(world.cache);
        final next = world.body(
          world.cache.send(world.request(), headersBuilder: build),
        );
        await pumpEventQueue();
        before.release(FakeResponse(304, headers: {'etag': '"2"'}));
        await first;
        final got = await next;
        expect(got.user, isNull);
        expect(got.bytes, world.bytes);
      });
    }
  }

  for (final builder in [false, true]) {
    test('the log tells no other download of a request that ends'
        '${builder ? ' (its headers are not built yet)' : ''}', () async {
      final messages = <String>[];
      final store = HeldStore();
      final cache = NetCache(
        store: store,
        memoryMaxBytes: 0,
        client: FakeNetwork(fallback: (_) => FakeResponse.ok('me')),
        logLevel: LogLevel.warning,
        onLog: (record) => messages.add(record.message),
      );
      addTearDown(cache.close);
      final url = Uri.parse('https://example.com/me');
      final headers = {'authorization': 'a'};
      await cache.put(url, [1], freshFor: const Duration(minutes: 1));
      final opening = store.reading[store.reads] = Completer<void>();
      final first = expectLater(
        cache.get(
          url,
          headers: builder ? null : headers,
          headersBuilder: builder ? () async => headers : null,
        ),
        throwsA(isA<NetCacheCancelledException>()),
      );
      await pumpEventQueue();
      await cache.clear();
      opening.complete();
      await first;
      expect(messages, isEmpty);
    });
  }

  // What tells a request of the user who signs out from one of the next.
  const moments = [
    'during the first',
    'during the first, which returned a moment before',
    'after the first',
    'and both',
  ];
  for (final (first, second, leavesPublic) in [
    // The steps of a layer.
    ('clear', 'clearAuthorizedKeys', [moments[0], moments[2]]),
    (
      'clearAuthorizedKeys',
      'removeWhere with forSignOut',
      [moments[0], moments[1], moments[2]],
    ),
    // Two sign-outs.
    ('clear', 'removeWhere with forSignOut', const <String>[]),
    ('clearAuthorized', 'removeWhere with forSignOut', const <String>[]),
    ('clear', 'clearAuthorized', const <String>[]),
    ('clearAuthorized', 'clearAuthorizedKeys', const <String>[]),
    ('clearAuthorizedKeys', 'clearAuthorizedKeys', const <String>[]),
    ('clearAuthorizedKeys', 'clear', const <String>[]),
    (
      'removeWhere with forSignOut',
      'removeWhere with forSignOut',
      const <String>[],
    ),
    ('removeWhere with forSignOut', 'clearAuthorizedKeys', const <String>[]),
  ]) {
    for (final (made, authorized) in [
      for (final made in moments)
        for (final authorized in [true, false]) (made, authorized),
    ]) {
      final goesOn = !authorized && leavesPublic.contains(made);
      test(
        '$first, then $second: ${authorized ? 'an authorized' : 'a public'} '
        'request made $made${made == 'and both' ? ' called at once' : ''} '
        '${goesOn ? 'gets its response' : 'ends with an exception'}',
        () async {
          final world = SameMoment(MemoryStore(maxBytes: 1 << 20));
          final cache = world.cache;
          addTearDown(cache.close);
          final building = Completer<Map<String, String>>();
          Future<({String? user, List<int> bytes})> ask() => world.body(
            cache.send(world.request(), headersBuilder: () => building.future),
          );
          final signsOut = signOuts[first]!(cache);
          final Future<({String? user, List<int> bytes})> response;
          switch (made) {
            case 'during the first':
              response = ask();
              await signsOut;
              await signOuts[second]!(cache);
            case 'during the first, which returned a moment before':
              response = ask();
              await signsOut;
              await Future<void>.delayed(Duration.zero);
              await signOuts[second]!(cache);
            case 'after the first':
              await signsOut;
              response = ask();
              await signOuts[second]!(cache);
            default:
              response = ask();
              await signOuts[second]!(cache);
              await signsOut;
          }
          final expected = goesOn
              ? expectLater(response.then((got) => got.user), completion(null))
              : expectLater(
                  response,
                  throwsA(isA<NetCacheCancelledException>()),
                );
          // The headers of the user who is signed in by now.
          building.complete({if (authorized) 'authorization': 'c'});
          await expected;
          expect(world.downloads, goesOn ? 1 : 0);
        },
      );
    }
  }

  test('a removal that fails after a clear in another tab ends no request made '
      'after that clear', () async {
    final store = HeldStore();
    final world = SameMoment(store);
    final cache = world.cache;
    addTearDown(cache.close);
    await world.read();
    final removing = store.removing = Completer<void>();
    store.elsewhere.add(CacheClearScope.all);
    await pumpEventQueue();
    final response = world.body(cache.send(world.request(user: 'b')));
    store.failRemovals = true;
    removing.complete();
    expect((await response).user, 'b');
    expect(store.removeCalls, isNotEmpty);
  });

  for (final user in ['b', null]) {
    test('a request ends as well when another cache on the store stored a '
        'response ${user == null ? 'without' : 'with'} credentials after a '
        'sign-out', () async {
      final store = HeldStore()..staysOpen = true;
      final world = SameMoment(store, cacheControl: 'max-age=0');
      final other = SameMoment(store, cacheControl: 'max-age=0');
      addTearDown(world.cache.close);
      addTearDown(other.cache.close);
      await world.read(user: 'a');
      final before = world.holdNextRevalidation();
      final first = expectLater(
        world.body(world.cache.send(world.request(user: 'a'))),
        throwsA(isA<NetCacheCancelledException>()),
      );
      await before.arrived;
      await world.cache.clearAuthorized();
      for (final clock in [world.clock, other.clock]) {
        clock.advance(const Duration(seconds: 1));
      }
      await other.read(user: user, policy: CachePolicy.reload);
      before.release();
      await first;
    });
  }

  for (final disk in [false, true]) {
    for (final (how, signOut, steps) in [
      for (final MapEntry(:key, :value) in signOuts.entries)
        (key, value, false),
      for (final MapEntry(:key, :value) in stepsOfLayer.entries)
        ('$key, one after the other', value, true),
    ]) {
      test('$how: a getFile made after the call, which nothing waits for, gets '
          'its file${steps ? ', or ends, and one made after the last gets it' : ''}'
          ', from a ${disk ? 'DiskStore' : 'MemoryStore'}', () async {
        for (final ownBodies in [false, true]) {
          final root = await Directory.systemTemp.createTemp(
            'net_cache_before',
          );
          addTearDown(() => root.delete(recursive: true));
          final world = SameMoment(
            disk
                ? DiskStore(root, maxBytes: 1 << 20)
                : MemoryStore(maxBytes: 1 << 20),
            ownBodies: ownBodies,
          );
          final cache = world.cache;
          addTearDown(cache.close);
          await world.read(user: 'a');
          final ended = signOut(cache);
          final request = world.request(user: 'b');
          Future<List<Object>> files() => [
            for (final file in [
              cache.getFile(request.url, headers: request.headers),
              cache.getFile(
                request.url,
                headersBuilder: () async {
                  await Future<void>.delayed(const Duration(milliseconds: 5));
                  return request.headers;
                },
              ),
            ])
              file.then<Object>((file) {
                expect(file.info.etag, ownBodies ? '"b"' : '"1"');
                return file.file.readAsBytes();
              }, onError: (Object error) => error),
          ].wait;
          final ofB = equals(world.bytesOf('b'));
          expect(
            await files(),
            everyElement(
              steps ? anyOf(ofB, isA<NetCacheCancelledException>()) : ofB,
            ),
          );
          await ended;
          expect(await files(), everyElement(ofB));
        }
      });
    }
  }

  test('so does one for the store alone', () async {
    final store = HeldStore();
    final world = SameMoment(store, cacheControl: 'max-age=600');
    addTearDown(world.cache.close);
    await world.read(user: 'a');
    final opening = store.reading[store.reads] = Completer<void>();
    final first = expectLater(
      world.cache.send(world.request(user: 'a'), policy: CachePolicy.cacheOnly),
      throwsA(isA<NetCacheCancelledException>()),
    );
    await pumpEventQueue();
    await world.cache.clearAuthorized();
    opening.complete();
    await first;
  });

  test('a request that ends lets go of the file that it opened', () async {
    final root = await Directory.systemTemp.createTemp('net_cache_before');
    addTearDown(() => root.delete(recursive: true));
    final world = SameMoment(
      DiskStore(root, maxBytes: 1 << 20),
      userIn304: true,
    );
    addTearDown(world.cache.close);
    bool stored() => root
        .listSync(recursive: true)
        .whereType<File>()
        .map((file) => file.readAsStringSync(encoding: latin1))
        .any((text) => text.contains(latin1.decode(world.bytes)));
    await world.read();
    final before = world.holdNextRevalidation();
    final first = expectLater(
      world.body(world.cache.send(world.request(user: 'a'))),
      throwsA(isA<NetCacheCancelledException>()),
    );
    await before.arrived;
    await world.cache.clearAuthorized();
    // Its 304 makes the stored response one of b.
    await world.read(user: 'b');
    before.release();
    await first;
    expect(stored(), isTrue);
    await world.cache.clearAuthorized();
    expect(stored(), isFalse);
  });

  test('a request made after a sign-out shares nothing with one without '
      'credentials made before it', () async {
    final h = Harness();
    addTearDown(h.close);
    final asked = Completer<void>();
    final arrives = Completer<void>();
    h.serve((request) async {
      switch (h.requests) {
        case 1:
          return FakeResponse(
            200,
            body: 'public',
            headers: {'cache-control': 'no-cache', 'etag': '"1"'},
          );
        case 2:
          asked.complete();
          await arrives.future;
          throw http.ClientException('no network');
        default:
          return FakeResponse(304, headers: {'etag': '"1"'});
      }
    });
    await h.get();
    await h.cache.flush();
    final first = expectLater(
      h.get(policy: CachePolicy.revalidate),
      throwsA(isA<NetCacheException>()),
    );
    await asked.future;
    await h.cache.clearAuthorized();
    final next = await h.get(policy: CachePolicy.revalidate);
    expect(next.body, 'public');
    expect(h.requests, 3);
    arrives.complete();
    await first;
    expect(h.requests, 3);
  });

  // Every request that shares one learns what its response tells.
  test('requests to which the client adds the credentials, and that share a '
      'request that fails in the end, are not sent again after a '
      'sign-out', () async {
    var user = 'a';
    final asked = <String?>[];
    final downloads = Completer<void>();
    final fails = Completer<void>();
    final cache = NetCache(
      store: MemoryStore(maxBytes: 1 << 20),
      memoryMaxBytes: 0,
      client: AddingClient(
        FakeNetwork(
          fallback: (request) async {
            asked.add(request.headers['authorization']);
            switch (asked.length) {
              case 1:
                return FakeResponse(
                  200,
                  body: 'public',
                  headers: {'cache-control': 'max-age=0', 'etag': '"1"'},
                );
              case 2:
                // Another version: it is downloaded.
                return FakeResponse(304, headers: {'etag': '"2"'});
              case 3:
                downloads.complete();
                await fails.future;
                throw http.ClientException('no network');
              default:
                return FakeResponse(200, body: 'of $user');
            }
          },
        ),
        () => asked.isEmpty ? null : user,
      ),
      logLevel: LogLevel.none,
    );
    addTearDown(cache.close);
    final url = Uri.parse('https://example.com/me');
    await cache.get(url);
    await cache.flush();
    final waiting = [
      for (var i = 0; i < 3; i++)
        expectLater(
          cache.get(url, maxRetries: 0),
          throwsA(isA<NetCacheCancelledException>()),
        ),
    ];
    await downloads.future;
    user = 'b';
    await cache.clear();
    fails.complete();
    await waiting.wait;
    expect(asked, [null, 'a', 'a']);
  });

  // A sign-out with a cache for each user, for a client that adds the
  // credentials.
  for (final wait in ['a connection', 'a retry']) {
    for (final inHeader in [false, true]) {
      test('a cache closed at a sign-out, and made anew, sends no request of '
          'the user before that still waits for $wait, with the credentials '
          '${inHeader ? 'in a header' : 'of the client'}', () async {
        final root = await Directory.systemTemp.createTemp('net_cache_before');
        addTearDown(() => root.delete(recursive: true));
        final url = Uri.parse('https://example.com/me');
        final other = Uri.parse('https://example.com/other');
        var user = 'a';
        final asked = <String?>[];
        final held = Completer<void>();
        final arrived = Completer<void>();
        final network = FakeNetwork(
          fallback: (request) async {
            if (request.url == other) {
              arrived.complete();
              await held.future;
              return FakeResponse(200, body: 'other');
            }
            final by = inHeader ? request.headers['authorization'] : user;
            asked.add(by);
            if (by == 'a') {
              arrived.complete();
              return FakeResponse(503);
            }
            return FakeResponse(200, body: 'of $by');
          },
        );
        NetCache open() => NetCache(
          store: DiskStore(root, maxBytes: 1 << 20),
          client: network,
          maxConnections: 1,
          retry: const RetryOptions(maxRetries: 1),
          isAuthorized: (_) => true,
          logLevel: LogLevel.none,
        );
        Future<String> read(NetCache cache) async {
          final headers = inHeader ? {'authorization': user} : null;
          return (await cache.get(url, headers: headers)).body;
        }

        var cache = open();
        final waitsForConnection = wait == 'a connection';
        if (waitsForConnection) cache.get(other).ignore();
        final first = expectLater(
          read(cache),
          throwsA(isA<NetCacheCancelledException>()),
        );
        await arrived.future;
        await pumpEventQueue();

        await cache.close();
        user = 'b';
        cache = open();
        addTearDown(cache.close);
        await cache.clear();
        await first;
        held.complete();
        expect(await read(cache), 'of b');
        // Longer than the wait for the retry.
        await Future<void>.delayed(const Duration(milliseconds: 1200));
        expect(asked, [if (!waitsForConnection) 'a', 'b']);
      });
    }
  }
}
