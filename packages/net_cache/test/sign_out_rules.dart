// What a sign-out promises, as tests that run with each kind of store
// (test/sign_out_rules_test.dart: in memory; sign_out_rules_io_test.dart:
// a DiskStore; sign_out_rules_web_test.dart: an IndexedDbStore):
//
// 1. Once clearAuthorized or clear has returned, nothing that was stored
//    for a request of the user who signed out is returned or continued,
//    whatever would have used it: a fresh hit, a revalidation, an answer
//    with a stale response, a download that goes on from a kept part,
//    the memory layer, a lookup, a prefetch, getFile, another tab, and
//    the store when it is opened next (after a close, or by an app that
//    was killed right after the call).
// 2. A request that starts while the call runs gets nothing of it either.
// 3. The count that a removal returns is what that call removed.
// 4. The store holds the credentials of a request nowhere, as they are:
//    not while the user is signed in, not afterwards.
//
// What other tests hold: a download in progress when the sign-out comes
// (sign_out_test.dart), a store that cannot remove
// (sign_out_leftovers_test.dart), a clear that fails
// (clear_failure_test.dart), the proxy (proxy_test.dart, "a sign-out").
//
// Each way of use is first shown to return the response of the user
// before when there is no sign-out, so that a rule that holds does not
// hold for want of a stored response.
import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:net_cache/net_cache.dart';
import 'package:net_cache/testing.dart';
import 'package:test/test.dart';

import 'helpers.dart' show httpDate, settle;

/// The store that the rules are checked with.
abstract class RulesPlatform {
  /// Tells the store in the names of the tests.
  String get name;

  /// Whether a store opened later holds what an earlier one stored.
  bool get persists => false;

  /// Whether the store keeps the part of a download that broke off.
  bool get keepsParts => false;

  /// Whether [afterKill] gives a store.
  bool get showsAKill => false;

  /// Whether [beside] gives a store.
  bool get hasTabs => false;

  /// Whether [holding] looks at what the store wrote.
  bool get scans => false;

  /// Whether [fileOf] gives files.
  bool get hasFiles => false;

  /// Whether the cache puts a memory layer before the store, and keeps the
  /// responses of authorized requests in memory when it is told to (not
  /// before a `MemoryStore`, which is in memory itself).
  bool get layered => true;

  /// Whether what the store wrote of a removed entry stays until it
  /// writes it anew (the index file of a `DiskStore`, to which records are
  /// added).
  bool get keepsRemovedRecords => false;

  Future<void> setUp() async {}

  /// Opens the store: the first one of a test, or the next one, once the
  /// one before closed.
  CacheStore open();

  /// A store over what the open one has written by now: what an app that
  /// is killed in this moment finds when it starts again.
  Future<CacheStore> afterKill() => throw UnsupportedError('afterKill');

  /// Another store over the same data as the open one, at the same time:
  /// what another tab of the site has.
  CacheStore beside() => throw UnsupportedError('beside');

  /// The places (files, records) in which the store holds [text] now, as
  /// it is.
  Future<List<String>> holding(String text) async => const [];

  /// What the file of `getFile` of [url] holds, from what [cache] stored
  /// (`CachePolicy.cacheOnly`), for a request with [headers]; null when
  /// it gives no file. [stored] is called with whether the file is the
  /// store's own (not a temporary copy).
  Future<String?> fileOf(
    NetCache cache,
    Uri url,
    Map<String, String> headers, {
    void Function(bool stored)? stored,
  }) async => null;

  Future<void> tearDown() async {}
}

/// A test that fails until [work]: skipped meanwhile
/// (`dart test --run-skipped` runs it). No test is left with it when the
/// version is published.
String? pending(String work) => 'Fails until $work';

/// The skip of the tests that fail until the values of Vary are stored
/// hashed.
final _hashed = pending('the values of Vary are stored hashed');

const _a = 'Bearer secret-of-A';
const _b = 'Bearer secret-of-B';

/// The length of every body: the letter of its user (the last one of the
/// credentials), this many times.
const _length = 2000;

String _bodyOf(String? credentials) =>
    (credentials == null ? 'n' : credentials[credentials.length - 1]) * _length;

/// What a body of the user before has, and no other body or record.
final _bytesOfA = 'A' * 64;

/// A way in which the cache would use, for the next user, what it stored
/// for the user before.
final class _Use {
  const _Use(
    this.id,
    this.name,
    this.cacheControl, {
    this.vary,
    this.later = Duration.zero,
    this.offline = false,
    this.failing = false,
    this.breaksOff = false,
  });

  /// The path of its URL.
  final String id;
  final String name;

  /// The `Cache-Control` of the responses of its URL.
  final String cacheControl;

  /// Their `Vary`.
  final String? vary;

  /// How much later the next user asks.
  final Duration later;

  /// Whether the network is down then.
  final bool offline;

  /// Whether the server answers 500 then.
  final bool failing;

  /// Whether the download of the user before broke off, half way.
  final bool breaksOff;

  Uri get url => Uri.parse('https://example.com/$id');

  /// Whether the next user gets an answer from the network.
  bool get answered => !offline && !failing;
}

const _checked = _Use('checked', 'a response that is revalidated', 'no-cache');

/// A response that is not one of the next user's as long as the
/// credentials differ.
const _varying = _Use(
  'varying',
  'a response that varies by the credentials',
  'max-age=600',
  vary: 'authorization',
);

const _uses = [
  _Use('fresh', 'a fresh response', 'max-age=600'),
  _checked,
  _Use(
    'revalidated',
    'a stale response that is returned while it is revalidated',
    'max-age=1, stale-while-revalidate=600',
    later: Duration(seconds: 10),
  ),
  _Use(
    'offline',
    'a stale response that is returned while the network is down',
    'max-age=1',
    later: Duration(seconds: 10),
    offline: true,
  ),
  _Use(
    'error',
    'a stale response that is returned for a server error',
    'max-age=1, stale-if-error=600',
    later: Duration(seconds: 10),
    failing: true,
  ),
  _Use(
    'part',
    'the part of a download that broke off',
    'max-age=600',
    breaksOff: true,
  ),
];

/// Where the cache keeps what it stored.
final class _Layers {
  const _Layers(this.name, {this.memoryMaxBytes = 0, this.storage});

  final String name;
  final int memoryMaxBytes;
  final AuthorizedStorage? storage;

  /// Whether the store holds the responses of authorized requests.
  bool get stores => storage == null;
}

const _layers = [
  _Layers('the store alone'),
  _Layers('a memory layer before the store', memoryMaxBytes: 1 << 20),
  _Layers(
    'authorized responses in memory',
    storage: AuthorizedStorage.memoryOnly,
  ),
];

/// A sign-out.
final class _SignOut {
  const _SignOut(this.name, this.run, this.holds, this.partHolds);

  final String name;
  final Future<void> Function(NetCache cache) run;

  /// The operations of the store that it calls, in order, when the store
  /// holds a response of an authorized request.
  final List<String> holds;

  /// The same, when the store holds the part of a download instead.
  final List<String> partHolds;
}

final _signOuts = [
  _SignOut(
    'clearAuthorized',
    (cache) => cache.clearAuthorized(),
    ['beforeClear', 'partialBodies', 'findIds', 'remove', 'flush'],
    ['beforeClear', 'partialBodies', 'removePartial', 'findIds', 'flush'],
  ),
  _SignOut(
    'clear',
    (cache) => cache.clear(),
    ['beforeClear', 'clear'],
    ['beforeClear', 'clear'],
  ),
];

/// A cache of [platform], its network and its clock.
final class _World {
  _World(this.platform, this.layers);

  final RulesPlatform platform;
  final _Layers layers;
  final clock = FakeClock(DateTime.utc(2026, 3, 1, 12));
  final errors = <Object>[];

  /// Every request that the server got, with its headers.
  final requests = <http.BaseRequest>[];

  late final network = FakeNetwork(fallback: _answer);
  late NetCache cache;

  /// The store of [cache] behind the gates of a test, when it was opened
  /// so (see [open]).
  _Held? _held;

  _Held get store => _held!;

  /// Whether the server answers 500.
  var failing = false;

  FakeResponse _answer(http.BaseRequest request) {
    requests.add(request);
    final date = {'date': httpDate(clock.now())};
    if (failing) return FakeResponse(500, headers: date);
    final use = [..._uses, _varying].firstWhere((u) => u.url == request.url);
    final credentials = request.headers['authorization'];
    final headers = {
      ...date,
      'cache-control': use.cacheControl,
      // The same for every user, as a version number is: a 304 to the
      // next user would return the body stored for the user before.
      'etag': '"v1"',
      'accept-ranges': 'bytes',
      'vary': ?use.vary,
    };
    if (request.headers['if-none-match'] == '"v1"') {
      return FakeResponse(304, headers: headers);
    }
    final body = utf8.encode(_bodyOf(credentials));
    if (request.headers['range'] case final range?) {
      // The rest of a body whose first bytes the cache kept.
      final from = int.parse(RegExp(r'^bytes=(\d+)-$').firstMatch(range)![1]!);
      return FakeResponse(
        206,
        body: body.sublist(from),
        headers: {
          ...headers,
          'content-range': 'bytes $from-${_length - 1}/$_length',
        },
      );
    }
    if (use.breaksOff && credentials == _a) {
      return FakeResponse(
        200,
        body: _half(body),
        contentLength: _length,
        headers: headers,
      );
    }
    return FakeResponse(200, body: body, headers: headers);
  }

  static Stream<List<int>> _half(List<int> body) async* {
    yield body.sublist(0, _length ~/ 2);
    throw http.ClientException('Connection reset');
  }

  /// Opens the cache: over a store of [platform], or over [over]; with
  /// [held], behind the gates of a test ([store]). Not otherwise: the cache
  /// treats a `DiskStore` and a `MemoryStore` that it gets as such in
  /// ways that it does not for another store (the files of `getFile`, the
  /// memory layer).
  void open({CacheStore? over, bool held = false}) {
    final opened = over ?? platform.open();
    _held = held ? _Held(opened) : null;
    cache = NetCache(
      store: _held ?? opened,
      client: network,
      clock: clock.now,
      retry: RetryOptions.none,
      // Also in a browser, where a cache sends none unless it is told to.
      conditionalRequests: true,
      memoryMaxBytes: layers.memoryMaxBytes,
      storeAuthorizedResponses: layers.storage ?? AuthorizedStorage.store,
      resume: const ResumeOptions(minBytes: 1),
      logLevel: LogLevel.none,
      onError: (error, _) {
        // A prefetch that the network does not answer tells it here.
        if (error is NetCacheNetworkException ||
            error is NetCacheHttpStatusException) {
          return;
        }
        errors.add(error);
      },
    );
    addTearDown(cache.close);
  }

  /// The user before asks for the URL of [use], and its response is
  /// stored (or the part of it that arrived).
  Future<void> storeForA(_Use use) async {
    try {
      final response = await cache.get(use.url, headers: {'authorization': _a});
      expect(response.body, _bodyOf(_a));
    } on NetCacheNetworkException {
      if (!use.breaksOff) rethrow;
    }
    await cache.flush();
  }

  /// The time passes and the network changes as [use] has it when the
  /// next user asks.
  void arrive(_Use use) {
    clock.advance(use.later);
    network.offline = use.offline;
    failing = use.failing;
  }

  /// What a request with [credentials] gets for the URL of [use]: the
  /// body of a 200, or null (another status, or a failure of the
  /// request).
  Future<String?> ask(
    _Use use, {
    String? credentials = _b,
    CachePolicy policy = CachePolicy.standard,
  }) async {
    try {
      final response = await cache.get(
        use.url,
        headers: {'authorization': ?credentials},
        policy: policy,
      );
      return response.statusCode == 200 ? response.body : null;
    } on NetCacheException {
      return null;
    }
  }

  /// Checks that the cache has nothing of the user before for [use]:
  /// not for the next user, not for a request without credentials, not
  /// in a lookup. [stored] tells that a response of the next user may be
  /// stored by now.
  Future<void> expectNothingOfA(_Use use, {bool stored = false}) async {
    expect(
      await ask(use, policy: CachePolicy.cacheOnly),
      stored ? anyOf(isNull, _bodyOf(_b)) : isNull,
      reason: 'cacheOnly',
    );
    if (!stored) {
      expect(await cache.peek(use.url), isNull, reason: 'peek');
      expect(
        (await cache.entries()).where((entry) => entry.authorized),
        isEmpty,
        reason: 'entries',
      );
    }
    if (platform.hasFiles) {
      expect(
        await platform.fileOf(cache, use.url, {'authorization': _b}),
        stored ? anyOf(isNull, _bodyOf(_b)) : isNull,
        reason: 'getFile',
      );
    }
    // The first request of the next user is a prefetch: it goes to the
    // network (also when the network is down), neither with a validator
    // nor from a byte on, unless a response of the next user is stored.
    final sent = network.requests.length;
    expect(
      await cache.prefetch(use.url, headers: {'authorization': _b}),
      stored ? isA<bool>() : use.answered,
      reason: 'prefetch',
    );
    if (!stored) {
      final sentNow = network.requests.skip(sent).toList();
      expect(sentNow, isNotEmpty, reason: 'the prefetch of the next user');
      expect(
        sentNow.first.headers.keys,
        isNot(anyOf(contains('range'), contains('if-none-match'))),
        reason: 'the request of the next user',
      );
    }
    expect(
      await ask(use),
      use.answered ? _bodyOf(_b) : isNull,
      reason: 'the next user',
    );
    // A request without credentials: the response of the next user (the
    // user who is signed in now) or of the network, not of the user
    // before.
    expect(
      await ask(use, credentials: null),
      anyOf(isNull, isNot(contains('A'))),
      reason: 'no credentials',
    );
  }
}

/// A store that passes everything on to [inner], and waits in one of its
/// operations while a test holds it there.
final class _Held extends CacheStore {
  _Held(this.inner);

  final CacheStore inner;
  String? _at;
  Completer<void>? _reached;
  Completer<void>? _gate;

  /// Makes the next call of [operation] wait, before it does anything,
  /// until [release]. Completes when that call came. Released at the end
  /// of the test as well, before the cache closes (when the test failed
  /// before it released).
  Future<void> holdAt(String operation) {
    _at = operation;
    _gate = Completer<void>();
    addTearDown(release);
    return (_reached = Completer<void>()).future;
  }

  void release() {
    _at = null;
    final gate = _gate;
    if (gate != null && !gate.isCompleted) gate.complete();
  }

  Future<void> _pass(String operation) async {
    if (_at != operation) return;
    _at = null;
    _reached!.complete();
    await _gate!.future;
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
  Future<List<String>> findIds(bool Function(EntrySummary entry) test) async {
    await _pass('findIds');
    return inner.findIds(test);
  }

  @override
  Future<StoredResponse?> openRead(CacheEntry entry) => inner.openRead(entry);

  @override
  Future<StoredResponse?> openReadRange(CacheEntry entry, int start, int end) =>
      inner.openReadRange(entry, start, end);

  @override
  Future<Map<String, String>?> readHeaders(CacheEntry entry) =>
      inner.readHeaders(entry);

  @override
  Future<CacheWriter> openWrite(CacheEntry entry) => inner.openWrite(entry);

  @override
  Future<void> update(CacheEntry entry) => inner.update(entry);

  @override
  Future<void> touch(String id, DateTime time) => inner.touch(id, time);

  @override
  Future<void> remove(String id) async {
    await _pass('remove');
    await inner.remove(id);
  }

  @override
  Future<void> clear() async {
    await _pass('clear');
    await inner.clear();
  }

  @override
  Future<void> beforeClear(CacheClearScope scope) async {
    await _pass('beforeClear');
    await inner.beforeClear(scope);
  }

  @override
  Future<int> totalBytes() => inner.totalBytes();

  @override
  Future<int> entryCount() => inner.entryCount();

  @override
  Future<List<EvictionCandidate>> evictionCandidates({
    required int count,
    required DateTime now,
    Set<String> skip = const {},
  }) => inner.evictionCandidates(count: count, now: now, skip: skip);

  @override
  bool get keepsEvictionOrder => inner.keepsEvictionOrder;

  @override
  bool get keepsPartialBodies => inner.keepsPartialBodies;

  @override
  Future<bool> keepPartial(CacheWriter writer, CacheEntry partial) =>
      inner.keepPartial(writer, partial);

  @override
  Future<CacheEntry?> partialBody(String key) => inner.partialBody(key);

  @override
  Future<List<CacheEntry>> partialBodies() async {
    await _pass('partialBodies');
    return inner.partialBodies();
  }

  @override
  Future<Stream<List<int>>?> openReadPartial(CacheEntry partial) =>
      inner.openReadPartial(partial);

  @override
  Future<CacheWriter> openWriteAfterPartial(
    CacheEntry entry,
    CacheEntry partial,
  ) => inner.openWriteAfterPartial(entry, partial);

  @override
  Future<void> removePartial(String key) async {
    await _pass('removePartial');
    await inner.removePartial(key);
  }

  @override
  Future<void> flush() async {
    await _pass('flush');
    await inner.flush();
  }

  @override
  Future<void> close() => inner.close();
}

/// Defines the tests of the rules with the store of [platform].
void defineSignOutRules(RulesPlatform platform) {
  setUp(platform.setUp);
  tearDown(platform.tearDown);

  for (final layers in platform.layered ? _layers : _layers.take(1)) {
    group('${platform.name}, ${layers.name}:', () {
      late _World world;

      // Each test opens it (see _World.open).
      setUp(() => world = _World(platform, layers));

      for (final use in _uses) {
        // The part of a download is kept by a store that keeps parts, for
        // a response that goes to the store.
        if (use.breaksOff && !(platform.keepsParts && layers.stores)) continue;

        test('without a sign-out, ${use.name} of the user before goes to '
            'the next user', () async {
          world.open();
          await world.storeForA(use);
          // (A response that is always revalidated gives no file without
          // the network.)
          if (platform.hasFiles && !use.breaksOff && use != _checked) {
            bool? stored;
            expect(
              await platform.fileOf(world.cache, use.url, {
                'authorization': _b,
              }, stored: (value) => stored = value),
              _bodyOf(_a),
            );
            // The file of the store itself, where it has the response.
            expect(stored, layers.stores, reason: 'the file of the store');
          }
          world.arrive(use);
          expect(await world.ask(use), contains('A'));
        });

        if (platform.persists && layers.stores) {
          test('without a sign-out, ${use.name} of the user before goes to '
              'the next user also once the store is opened again', () async {
            world.open();
            await world.storeForA(use);
            await world.cache.close();
            world.open();
            world.arrive(use);
            expect(await world.ask(use), contains('A'));
          });
        }

        if (platform.showsAKill && layers.stores) {
          test('without a sign-out, ${use.name} of the user before goes to '
              'the next user also in an app that was killed', () async {
            world.open();
            await world.storeForA(use);
            final next = _World(platform, layers)
              ..open(over: await platform.afterKill());
            next.arrive(use);
            expect(await next.ask(use), contains('A'));
          });
        }

        for (final signOut in _signOuts) {
          final rule = '${use.name} of the user before, and ${signOut.name}:';

          test('$rule once the call has returned, the next user gets '
              'nothing of it, and the store holds none of its '
              'bytes', () async {
            world.open();
            await world.storeForA(use);
            if (platform.scans) {
              // With the responses of authorized requests in memory, the
              // store never has them.
              expect(
                await platform.holding(_bytesOfA),
                layers.stores ? isNotEmpty : isEmpty,
              );
              // Nor the credentials, while the user is signed in (only a
              // response that varies by them could make the store hold
              // them: see below).
              expect(await platform.holding('secret-of-A'), isEmpty);
            }
            await signOut.run(world.cache);
            if (platform.scans) {
              expect(await platform.holding(_bytesOfA), isEmpty);
            }
            world.arrive(use);
            await world.expectNothingOfA(use);
            expect(world.errors, isEmpty);
          });

          // The calls of the store that come: with the responses of
          // authorized requests in memory, the cache does not ask the
          // store for them.
          final holds = !layers.stores
              ? ['beforeClear']
              : use.breaksOff
              ? signOut.partHolds
              : signOut.holds;
          for (final hold in holds) {
            // What holds today: a response that is revalidated (its 304
            // waits for the removal, and the request then asks again), a
            // request that comes when the removal of the responses is done,
            // and the part of a download once it is removed.
            final holdsToday =
                use == _checked ||
                hold == 'flush' ||
                (use.breaksOff && hold == 'findIds');
            test(
              '$rule a request that the next user starts while the call '
              'waits for the store ($hold) gets nothing of it',
              () async {
                world.open(held: true);
                await world.storeForA(use);
                final reached = world.store.holdAt(hold);
                final signingOut = signOut.run(world.cache);
                await reached.timeout(
                  const Duration(seconds: 10),
                  onTimeout: () => fail('The call did not come to $hold'),
                );
                world.arrive(use);
                final sent = world.network.requests.length;
                final asked = world.ask(use);
                await settle();
                // While the call waits: a response that is always
                // revalidated asks the network first.
                if (use == _checked) {
                  expect(
                    world.network.requests.length,
                    greaterThan(sent),
                    reason:
                        'the request of the next user, while the call '
                        'waits',
                  );
                }
                world.store.release();
                expect(await asked, use.answered ? _bodyOf(_b) : isNull);
                await signingOut;
                await world.expectNothingOfA(use, stored: true);
                expect(world.errors, isEmpty);
              },
              skip: holdsToday
                  ? null
                  : pending(
                      'requests that start during a sign-out wait for it',
                    ),
            );
          }

          if (platform.hasTabs && layers.stores) {
            test(
              '$rule another tab that had read it gets nothing of it once '
              'the call has returned',
              () async {
                world.open();
                await world.storeForA(use);
                final tab = _World(platform, layers)
                  ..open(over: platform.beside());
                expect(await tab.ask(use, credentials: _a), _bodyOf(_a));
                // Read from the store (a response that is always
                // revalidated asks the network once, which answers 304).
                expect(
                  tab.network.requests,
                  hasLength(use == _checked ? 1 : 0),
                  reason: 'the requests of the other tab',
                );
                await signOut.run(world.cache);
                tab.arrive(use);
                await tab.expectNothingOfA(use);
                expect(world.errors, isEmpty);
                expect(tab.errors, isEmpty);
              },
              // What holds today: without a memory layer, the other tab
              // finds no body in the database (a lookup still tells of a
              // response that it would revalidate).
              skip: layers.memoryMaxBytes == 0 && use != _checked
                  ? null
                  : pending(
                      'a sign-out reaches the other tabs of an IndexedDbStore',
                    ),
            );
          }

          if (platform.hasTabs && !layers.stores) {
            test(
              '$rule another tab that holds it in its memory gets nothing '
              'of it once the call has returned',
              () async {
                world.open();
                final tab = _World(platform, layers)
                  ..open(over: platform.beside());
                await tab.storeForA(use);
                expect(tab.network.requests, isNotEmpty);
                await signOut.run(world.cache);
                tab.arrive(use);
                await tab.expectNothingOfA(use);
                expect(world.errors, isEmpty);
                expect(tab.errors, isEmpty);
              },
              skip: pending(
                'a sign-out reaches the other tabs of an IndexedDbStore',
              ),
            );
          }

          // (With the responses of authorized requests in memory, the
          // store never has them.)
          if (!platform.persists || !layers.stores) continue;

          test('$rule the store has nothing of it when it is opened '
              'next', () async {
            world.open();
            await world.storeForA(use);
            await signOut.run(world.cache);
            await world.cache.close();
            world.open();
            world.arrive(use);
            await world.expectNothingOfA(use);
            expect(world.errors, isEmpty);
          });

          if (!platform.showsAKill) continue;

          test('$rule an app that is killed right after the call finds '
              'nothing of it when it starts again', () async {
            world.open();
            await world.storeForA(use);
            await signOut.run(world.cache);
            final next = _World(platform, layers)
              ..open(over: await platform.afterKill());
            next.arrive(use);
            await next.expectNothingOfA(use);
            expect(world.errors, isEmpty);
            expect(next.errors, isEmpty);
          });
        }
      }
    });
  }

  group('${platform.name}, the count that a removal returns:', () {
    late _World world;
    final urls = [for (final use in _uses.take(3)) use.url];
    final overlap = pending('removals that overlap are handled');

    setUp(() async {
      world = _World(platform, _layers.first)..open();
      for (final use in _uses.take(3)) {
        await world.storeForA(use);
      }
      // And one that no sign-out removes.
      await world.cache.get(_uses[3].url);
      await world.cache.flush();
    });

    /// The counts of [first] and [second], which run at once, together,
    /// once the cache has [left] responses (by default the one that no
    /// sign-out removes).
    Future<int> both(
      Future<int> first,
      Future<int> second, {
      int left = 1,
    }) async {
      final counts = await Future.wait([first, second]);
      expect(await world.cache.count(), left, reason: 'left');
      return counts[0] + counts[1];
    }

    test('clearAuthorized returns the number of responses of authorized '
        'requests, and 0 when it is called again', () async {
      expect(await world.cache.clearAuthorized(), 3);
      expect(await world.cache.clearAuthorized(), 0);
      expect(await world.cache.count(), 1);
    });

    test('two calls of clearAuthorized at once count each response '
        'once', () async {
      final cache = world.cache;
      expect(await both(cache.clearAuthorized(), cache.clearAuthorized()), 3);
    });

    test('clearAuthorized and a remove at once count each response '
        'once', () async {
      final cache = world.cache;
      expect(await both(cache.clearAuthorized(), cache.remove(urls[0])), 3);
    });

    test('a remove and clearAuthorized at once count each response '
        'once', () async {
      final cache = world.cache;
      expect(await both(cache.remove(urls[0]), cache.clearAuthorized()), 3);
    });

    test('two calls of remove at once for a URL count its response '
        'once', () async {
      final cache = world.cache;
      expect(
        await both(cache.remove(urls[0]), cache.remove(urls[0]), left: 3),
        1,
      );
    }, skip: overlap);

    test('two calls of removeWhere at once count each response '
        'once', () async {
      final cache = world.cache;
      bool authorized(CacheEntry entry) => entry.authorized;
      expect(
        await both(
          cache.removeWhere(authorized),
          cache.removeWhere(authorized),
        ),
        3,
      );
    }, skip: overlap);

    test('a removeWhere and a remove at once count each response '
        'once', () async {
      final cache = world.cache;
      expect(
        await both(
          cache.removeWhere((entry) => entry.authorized),
          cache.remove(urls[1]),
        ),
        3,
      );
    });
  });

  group('${platform.name}, the credentials of a request whose response '
      'varies by them:', () {
    late _World world;
    const secret = 'secret-of-A';

    setUp(() async {
      world = _World(platform, _layers.first)..open();
      await world.storeForA(_varying);
    });

    test('the response goes to a request with the same credentials, and '
        'not to one with others, also once the store is opened '
        'again', () async {
      expect(await world.ask(_varying, credentials: _a), _bodyOf(_a));
      expect(world.requests, hasLength(1));
      expect(await world.ask(_varying), _bodyOf(_b));
      expect(world.requests, hasLength(2));
      if (!platform.persists) return;
      await world.cache.close();
      world.open();
      expect(await world.ask(_varying), _bodyOf(_b));
      expect(world.requests, hasLength(2));
      expect(await world.ask(_varying, credentials: _a), _bodyOf(_a));
      expect(world.requests, hasLength(2));
    });

    test('the entries do not tell them', () async {
      final entries = await world.cache.entries();
      expect(entries, hasLength(1));
      expect('${entries.single.varyValues}', isNot(contains(secret)));
      expect('${entries.single}', isNot(contains(secret)));
    }, skip: _hashed);

    if (!platform.scans) return;

    test('the store holds them nowhere while the user is signed '
        'in', () async {
      expect(await platform.holding(secret), isEmpty);
    }, skip: _hashed);

    for (final signOut in _signOuts) {
      test(
        'the store holds them nowhere once ${signOut.name} has '
        'returned',
        () async {
          await signOut.run(world.cache);
          expect(await platform.holding(secret), isEmpty);
          // What holds today: a store that removes its records (an
          // IndexedDbStore), and a clear, after which a DiskStore writes its
          // index anew.
        },
        skip: signOut.name == 'clear' || !platform.keepsRemovedRecords
            ? null
            : _hashed,
      );
    }
  });
}
