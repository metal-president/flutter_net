import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:meta/meta.dart';

import 'body_digest.dart';
import 'byte_range.dart';
import 'cache_control.dart';
import 'cache_entry.dart';
import 'cache_info.dart';
import 'cache_post.dart';
import 'caching_client.dart';
import 'errors.dart';
import 'freshness.dart';
import 'http_date.dart';
import 'keys.dart';
import 'logging.dart';
import 'memory_front.dart';
import 'memory_store.dart';
import 'network.dart';
import 'responses.dart';
import 'resume_options.dart';
import 'resuming.dart';
import 'slices.dart';
import 'split_store.dart';
import 'staged_writer.dart';
import 'store.dart';

/// Builds headers for a request when it has to go to the network, for
/// example to add a fresh authentication token.
typedef HeadersBuilder = Future<Map<String, String>> Function();

/// Returns the URL to download from when a request has to go to the
/// network, for example a signed URL that changes on every call.
typedef UrlResolver = Future<Uri> Function();

/// Whether the requests that one call makes (`getFile`, which may have to
/// make its request again) are authorized ones: null until the cache asked
/// for the first of them, and true for all from the first that is one. See
/// [NetCache.markWith].
@internal
final class AuthorizedMark {
  bool? authorized;
}

/// Tells whether a request carries credentials, from the headers it is
/// sent with. A lookup in the map (`containsKey`) finds a name in any case.
/// In a test that goes through the names itself, compare them with
/// `toLowerCase()`.
typedef AuthorizedRequestTest = bool Function(Map<String, String> headers);

/// The default [AuthorizedRequestTest]: a request is authorized when it has
/// an `Authorization` or a `Cookie` header.
bool hasCredentialHeaders(Map<String, String> headers) =>
    headers.keys.any((name) {
      final lower = name.toLowerCase();
      return lower == 'authorization' || lower == 'cookie';
    });

/// Where responses to authorized requests (see `NetCache.isAuthorized`)
/// are kept.
enum AuthorizedStorage {
  /// In the cache's store, like other responses (on disk with a
  /// `DiskStore`).
  store,

  /// Only in memory, so that they are never written to the device. They
  /// are gone when the app ends. A stored response that an authorized
  /// request revalidates moves to memory. One too large for memory stays
  /// as it was, unless it was stored for an authorized request (with
  /// [store]): that one is removed, and a GET that revalidated it downloads
  /// it again.
  memoryOnly,

  /// Not stored. A stored response that an authorized request revalidates
  /// stays as it was. What the store holds already is still returned: call
  /// [NetCache.clear] once when you change to this.
  none,
}

const _hopByHop = {
  'connection',
  'keep-alive',
  'te',
  'transfer-encoding',
  'upgrade',
  'proxy-authenticate',
  'proxy-authorization',
  'proxy-connection',
  'trailer',
};

/// Headers of a 304 response that do not replace the stored ones.
const _notUpdatedBy304 = {
  'content-length',
  'content-encoding',
  'content-range',
  'content-type',
  'transfer-encoding',
};

const _conditionalHeaders = [
  'if-none-match',
  'if-modified-since',
  'if-match',
  'if-unmodified-since',
  'if-range',
];

const _safeMethods = {'GET', 'HEAD', 'OPTIONS', 'TRACE'};

/// The largest body of a 404/410 response remembered in memory.
const _maxRememberedErrorBody = 64 * 1024;

/// An HTTP cache (RFC 9111) in front of a `package:http` client.
///
/// A cache behaves like a browser's private cache: it stores GET responses
/// in a [CacheStore], answers from the store while a response is fresh,
/// revalidates stale responses with conditional requests, and returns a
/// stale response when the network is unreachable. Every response carries
/// [CacheInfo].
///
/// ```dart
/// final cache = NetCache();
/// final response = await cache.get(Uri.parse('https://example.com/data'));
/// print(response.cacheInfo.source);
/// ```
///
/// To use it as an `http.Client`, use [client] or create a [CachingClient].
///
/// A response ends once its whole body arrived, and the body is stored
/// right after (see [flush]). The methods that read or change stored
/// responses, and the next request for the same response, wait for the
/// bodies that are not stored yet: each wait lasts [responseTimeout] +
/// [idleTimeout] at most ([close]: 5 seconds; a request for the same
/// response can wait twice, and its body once more for an older one of
/// its key), so that a store that does not end a write does not hold the
/// cache. When that time is exceeded, a response that was read before the
/// call may not be stored (the next request fetches it again): [remove],
/// [removeWhere], [put] and [putStream], and a response that invalidates
/// stored ones, keep the responses that are not stored yet from being
/// stored, so that nothing they removed comes back and nothing replaces
/// what was put. One write has no limit: when such a response is being
/// written to the store at that moment, a method that removes waits for
/// it to end, also when its own wait ended in time. [clear] and
/// [clearAuthorized] do not wait for the bodies: those not stored yet are
/// not stored (for [clearAuthorized], those of authorized requests). They
/// wait, for the same time at most, for the writes of authorized
/// downloads that they stop to be discarded.
///
/// Create as many caches as needed; [instance] is a default one created on
/// first use. Close a cache with [close] when it is no longer needed: this
/// stops its background work and closes its store.
class NetCache {
  /// Creates a cache.
  ///
  /// - [store]: where responses are kept. Use `DiskStore` from
  ///   `package:net_cache/io.dart` to keep them on disk. Without a store, a
  ///   [MemoryStore] of [memoryMaxBytes] is used (of 32 MB when
  ///   [memoryMaxBytes] is 0).
  /// - [memoryMaxBytes]: the memory layer in front of [store] (32 MB):
  ///   bodies of up to 1/8 of it are also kept in memory, so they are served
  ///   without reading the store. 0 turns it off. Not used in front of a
  ///   [MemoryStore]. To send requests without storing anything, use
  ///   [CachePolicy.networkOnly].
  /// - `client`: the HTTP client that sends requests. By default
  ///   `http.Client()`, created on first use (so it follows `runWithClient`).
  ///   A client passed here is not closed by [close].
  /// - [clock]: the current time, for tests.
  /// - [freshness]: heuristic freshness and overrides; see
  ///   [FreshnessOptions].
  /// - [retry]: retries of failed requests; none by default.
  /// - [responseTimeout], [idleTimeout]: how long to wait for the response
  ///   headers, and for each part of the body. 30 seconds each.
  /// - [maxConnectionsPerHost], [maxConnections]: how many requests run at
  ///   the same time; the others wait in order.
  /// - [serveStaleWhenOffline]: whether to return a stale response when the
  ///   server cannot be reached (unless the response has `must-revalidate`
  ///   or `no-cache`). [maxOfflineStaleness] limits how stale it may be.
  /// - [conditionalRequests]: whether to revalidate with `If-None-Match` and
  ///   `If-Modified-Since`. True by default, except on the web, where the
  ///   browser's own cache revalidates and the extra headers can fail CORS
  ///   preflight checks.
  /// - [storeAuthorizedResponses]: where responses to authorized requests
  ///   are kept: in the store like other responses (the default; this is a
  ///   private cache), only in memory, or not at all. They are marked, so
  ///   that [clearAuthorized] can remove them when the user signs out.
  /// - [isAuthorized]: tells whether a request is authorized, from the
  ///   headers the cache sends. By default, a request with an
  ///   `Authorization` or `Cookie` header is. Pass your own test for
  ///   credentials in other headers, such as `X-Api-Key`. Answer from the
  ///   headers, not from the state of the app (`user != null`), which can
  ///   change while a request is in progress. Headers added inside the
  ///   injected client are not seen (but for those that the `request` of its
  ///   response shows): add credentials with `headers`, `headersBuilder` or
  ///   a wrapper around the cache. Nor are the cookies that the client adds
  ///   by itself (a browser, or a client that keeps cookies of its own):
  ///   send the requests of a user without the cache then (see "Credentials
  ///   that the cache cannot see" in the README). It is asked when the app
  ///   makes a request, when its headers are built and when its response
  ///   arrives: a request for which it told true once, or threw, stays an
  ///   authorized one. The map it is given finds a name in any case
  ///   (`headers.containsKey('x-api-key')`). When it goes through the names
  ///   itself, compare them with `toLowerCase()`: it is asked with the names
  ///   as they were given, and when it did not tell true also in lower case
  ///   (`x-api-key`) and with capitals (`X-Api-Key`), but in no other
  ///   spelling.
  /// - [storeSetCookie]: whether `Set-Cookie` headers are stored (never in a
  ///   [shared] cache). False by default. A response to a request without
  ///   credentials is not marked for [clearAuthorized], also when it is
  ///   stored with such a header.
  /// - [logLevel], `onLog`: logging. Each message is a [NetLogRecord] with
  ///   its level, package name, time and error. With no `onLog`, messages go
  ///   to `dart:developer` `log` (level 1000 for errors, 900 for warnings,
  ///   800 for info, 500 for debug).
  /// - [onError]: called for errors that do not fail a request, such as a
  ///   failed write to the store or a failed background revalidation.
  /// - [shared]: whether the cache is a shared cache (RFC 9111), for
  ///   server-side Dart that answers many users (an API gateway, for example).
  ///   False by default: a private cache, as in an app. Keep it so in an app
  ///   whose users sign in. A shared cache prefers `s-maxage`, treats
  ///   `proxy-revalidate` as `must-revalidate`, never stores `private`
  ///   responses, and stores a response to an authorized request (see
  ///   [isAuthorized]) only when it has `public`, `s-maxage` or
  ///   `must-revalidate`. Since a stored response is returned to anyone,
  ///   [storeAuthorizedResponses] and [clearAuthorized] do not apply.
  /// - [resume]: has no effect in this version: an interrupted download
  ///   starts from the beginning (see [ResumeOptions]).
  NetCache({
    CacheStore? store,
    this._client,
    DateTime Function()? clock,
    this.freshness = const FreshnessOptions(),
    this.retry = RetryOptions.none,
    this.responseTimeout = const Duration(seconds: 30),
    this.idleTimeout = const Duration(seconds: 30),
    int maxConnectionsPerHost = 6,
    int maxConnections = 12,
    this.serveStaleWhenOffline = true,
    this.maxOfflineStaleness,
    bool? conditionalRequests,
    this.storeAuthorizedResponses = AuthorizedStorage.store,
    this.isAuthorized = hasCredentialHeaders,
    this.storeSetCookie = false,
    this.logLevel = LogLevel.warning,
    this._onLog,
    this.onError,
    this.memoryMaxBytes = 32 * 1024 * 1024,
    this.shared = false,
    this.resume = const ResumeOptions(),
    Random? random,
  }) : assert(memoryMaxBytes >= 0, 'memoryMaxBytes must not be negative'),
       store =
           store ??
           MemoryStore(
             maxBytes: memoryMaxBytes > 0 ? memoryMaxBytes : 32 * 1024 * 1024,
           ),
       _clock = clock ?? DateTime.now,
       conditionalRequests = conditionalRequests ?? !isWebPlatform,
       _random = random ?? Random(),
       _limiter = ConcurrencyLimiter(
         maxPerHost: maxConnectionsPerHost,
         maxTotal: maxConnections,
       ) {
    _clearsElsewhere = _store.clearedElsewhere.listen(
      _onClearedElsewhere,
      onError: (Object _, StackTrace _) {},
    );
  }

  static NetCache? _instance;

  /// The default cache, created on first use with the default settings.
  ///
  /// Assign another cache to replace it. In tests, call [resetInstance] in
  /// `tearDown` so that no state is carried over.
  static NetCache get instance => _instance ??= NetCache();

  static set instance(NetCache cache) => _instance = cache;

  /// Closes the default cache, if one was created, and forgets it. The next
  /// use of [instance] creates a new one.
  static Future<void> resetInstance() async {
    final old = _instance;
    _instance = null;
    await old?.close();
  }

  /// Where responses are kept. A response is stored after its body ended
  /// (see [flush]).
  final CacheStore store;

  /// The most bytes of the memory layer in front of [store]; 0 when it is
  /// off.
  final int memoryMaxBytes;

  /// How freshness is computed.
  final FreshnessOptions freshness;

  /// Retries of failed requests.
  final RetryOptions retry;

  /// How long to wait for response headers.
  final Duration responseTimeout;

  /// How long the body may stall.
  final Duration idleTimeout;

  /// Whether a stale response is returned when the server cannot be
  /// reached.
  final bool serveStaleWhenOffline;

  /// How stale a response returned while offline may be, or null for no
  /// limit (any stored response that the headers allow).
  final Duration? maxOfflineStaleness;

  /// Whether stale responses are revalidated with conditional requests.
  final bool conditionalRequests;

  /// Where responses to authorized requests are kept. Not used by a
  /// [shared] cache.
  final AuthorizedStorage storeAuthorizedResponses;

  /// Whether this is a shared cache (RFC 9111) instead of a private one.
  final bool shared;

  /// Has no effect in this version (see [ResumeOptions]).
  final ResumeOptions resume;

  /// Whether an interrupted download is continued (see [continuesDownloads]).
  bool get _resumes => continuesDownloads && resume.enabled;

  /// Tells whether a request is authorized.
  final AuthorizedRequestTest isAuthorized;

  /// Whether `Set-Cookie` headers are stored.
  final bool storeSetCookie;

  /// How much is logged.
  final LogLevel logLevel;

  /// Called for errors that do not fail a request.
  final void Function(Object error, StackTrace stackTrace)? onError;

  /// The store that requests use: [store] behind the memory layer, with
  /// the responses to authorized requests only in memory for
  /// [AuthorizedStorage.memoryOnly].
  late final CacheStore _store = () {
    if (store is MemoryStore) return store;
    final front = memoryMaxBytes > 0
        ? MemoryFrontStore(store, memoryMaxBytes: memoryMaxBytes)
        : store;
    if (shared || storeAuthorizedResponses != AuthorizedStorage.memoryOnly) {
      return front;
    }
    return SplitStore(
      front,
      clock: now,
      onEvicted: (entry) =>
          _emit(CacheChange(key: entry.key, type: CacheChangeType.evicted)),
    );
  }();

  /// Increased by [clearAuthorized], so that authorized requests that
  /// started before it do not store their responses.
  int _authorizedGeneration = 0;

  /// How many times the user signed out so far ([clearAuthorized],
  /// [clear]; in a [shared] cache [clear] alone, since [clearAuthorized]
  /// removes nothing there). It changes in the call itself, before the call
  /// waits for anything: what holds the credentials of a user (a
  /// `NetCacheProxy`) compares it with the number it read when it was
  /// given them, and passes no request with them to the cache once the
  /// two differ. A `NetCacheProxy` also takes a new token for all its
  /// URLs when it changes.
  @internal
  int get signOutCount => _authorizedGeneration;

  /// How many times the user signed out so far, for the requests in progress:
  /// the sign-outs of [signOutCount], [clearAuthorized] in a [shared] cache,
  /// the removals for a sign-out ([removeWhere] with `forSignOut`), and what
  /// another store of the same storage told (see [_signedOutElsewhere]). It
  /// changes in the call itself, and at each step of a sign-out in steps (see
  /// [_SignOut]). A request made when it was another number shares no fetch
  /// with those made since, and can end (see [endsSince]).
  @internal
  int get signOuts => _signOuts;
  int _signOuts = 0;

  /// The value of [_signOuts] since the last sign-out that ended every
  /// request made before it, not only the authorized ones (see
  /// [_noteSignOut]).
  int _endsBefore = 0;

  /// Whether a sign-out ends a request that was made when [signOuts] was
  /// [made] and that is an [authorized] one, or not. (In a [shared] cache,
  /// whose responses are for everyone, none ends the others.)
  @internal
  bool endsSince(int made, {required bool authorized}) =>
      authorized ? made < _signOuts : !shared && made < _endsBefore;

  /// Runs since the last of [_clearsRunning] ended (see
  /// [_signedOutElsewhere]).
  final _sinceSignOut = Stopwatch();

  /// Notes the call of the [step] of a sign-out, in the call itself. Returns
  /// that sign-out, for [_SignOut.returns].
  _SignOut _signOutStarts(_SignOutStep step) {
    final earlier = _SignOut.goesOn(this, step);
    // The last step can come in a later turn than the one before returned: a
    // layer calls it once all of its caches have answered.
    _noteSignOut(
      canBePart:
          earlier != null ||
          step == _SignOutStep.matching &&
              _lastStep == step.after &&
              _SignOut.canGoOn,
    );
    return earlier ?? _SignOut.starts();
  }

  /// The step of a sign-out that returned last.
  _SignOutStep? _lastStep;

  /// Notes a sign-out, or a step of one. Nothing tells one that [canBePart] of
  /// the one before from the sign-out of the next user soon after it. So it
  /// counts as one of its own, and ends the authorized requests made before
  /// it, but spares the others: they carry nothing of a user.
  void _noteSignOut({required bool canBePart}) {
    _signOuts++;
    if (!canBePart) _endsBefore = _signOuts;
  }

  /// Notes that one of [_clearsRunning] ended.
  void _clearEnds() {
    _clearsRunning--;
    _sinceSignOut
      ..reset()
      ..start();
  }

  /// Notes a sign-out that another store of the same storage told, and returns
  /// whether it can be a part of one that is noted: the other tab signs out in
  /// steps too (see [_SignOut]) and tells each, and another cache of this page
  /// on the same storage signs out together with this one.
  bool _signedOutElsewhere() {
    final canBePart =
        _clearsRunning > 0 ||
        (_sinceSignOut.isRunning &&
            _sinceSignOut.elapsed <= debugSameSignOutWithin);
    _noteSignOut(canBePart: canBePart);
    return canBePart;
  }

  /// The ids of the stored responses of authorized requests that a
  /// sign-out (or the removal after a [clear] that failed) could not
  /// remove, with their keys: they are not returned while the app runs,
  /// and their removal is tried again at the next [flush],
  /// [clearAuthorized], [clear] and [close]. At most [_leftoverLimit],
  /// with [_leftoverPartials].
  final _leftovers = <String, String>{};

  /// The keys of the parts of interrupted downloads of authorized requests
  /// that could not be removed: not continued, and removed again like
  /// [_leftovers].
  final _leftoverPartials = <String>{};

  /// Whether what to remove could not be listed, or more removals failed
  /// than [_leftoverLimit] ([_leftoversOverflowed]): then no stored
  /// response of an authorized request is returned, and no part of one is
  /// continued, until a removal of all of them works (after an overflow:
  /// until a [clear] works). The removals that failed are still kept in
  /// [_leftovers] (up to the limit), and tried again: a store may no longer
  /// list them.
  bool _authorizedUnreliable = false;

  /// Whether more removals failed at once than [_leftoverLimit]: the cache
  /// no longer knows each of them, so [_authorizedUnreliable] lasts until
  /// a [clear] works.
  bool _leftoversOverflowed = false;

  /// How many responses and parts [_leftovers] and [_leftoverPartials]
  /// hold at most.
  static const _leftoverLimit = 1000;

  /// How many [clearAuthorized] and [clear] calls are running: the mark
  /// of a removal on the storage of [store] goes only once none is (see
  /// [_clearsMayBeDone]).
  int _clearsRunning = 0;

  /// How many [removeWhere] calls with `forSignOut` are running: the mark
  /// of all that each had the store write stays while one runs, also when
  /// [close] did not wait longer for it (see [_clearsMayBeDone]).
  int _signOutRemovals = 0;

  /// Whether a [removeWhere] with `forSignOut` did not end (a [close] did
  /// not wait longer for it) or could not remove or list what it was to
  /// remove: the mark of all that it had the store write stays, so that
  /// the next start empties the store, until a [clear] worked (see
  /// [_clearsMayBeDone]).
  bool _signOutRemovalLeft = false;

  /// Whether [close] told [onError] that it did not wait longer for a
  /// [removeWhere] with `forSignOut`: such a call tells nothing more.
  bool _signOutRemovalToldAtClose = false;

  /// The tests of the [removeWhere] calls with `forSignOut` that run, and
  /// of those that could not remove all that they matched: the store
  /// could not list, read or remove what they were to test, or the call
  /// did not end ([close] did not wait longer for it); and one that
  /// matches all, after a clear in another tab that could not remove all
  /// (see [_removeAllListed]). A stored response that one of them matches
  /// is not returned while the app runs, unless the cache stored in its
  /// place a response whose request or put began after the test was kept
  /// (see [_storedAt]), and
  /// the removal with each test is tried again at the next [flush],
  /// [clearAuthorized], [removeWhere] with `forSignOut` and [close] (see
  /// [_removeForSignOutAgain]). A test goes once such a removal left
  /// nothing that it matched, and all of them once a [clear] emptied the
  /// store.
  final _signOutTests = <_SignOutTest>[];

  /// How many tests [_signOutTests] took so far: the number of the last
  /// one.
  int _signOutTestsKept = 0;

  /// The place of the test of the next [removeWhere] with `forSignOut`:
  /// each request holds the one of when it was made, and so the tests
  /// that came since, for as long as it needs them (see
  /// [_endedBySignOut]).
  var _nextSignOutTest = _SignOutTestPlace();

  /// The puts in progress, by the value of [_signOutTestsKept] when each
  /// was called (see [_storedAt]): how many there are of each.
  final _putsByKeptAt = <int, int>{};

  /// Tests that went from [_signOutTests] (see [_SignOutTest.gone]) while
  /// a put called before them was still in progress: such a put stores
  /// nothing that one of them matches (see [_putSignedOut]), also after a
  /// [clear] that worked. Each goes once no put called before it is in
  /// progress. Not those of a clear in another tab
  /// ([_SignOutTest.elsewhere]).
  final _testsForPuts = <_SignOutTest>[];

  /// Whether [close] told [onError] that it did not wait longer for the
  /// removal with the tests in [_signOutTests]: their removals tell
  /// nothing more.
  bool _signOutTestsToldAtClose = false;

  /// For each response that the cache stored while [_signOutTests] held a
  /// test, [_signOutTestsKept] when the request or the put that stored it
  /// began: the tests kept until then do not match it, since it replaced
  /// what they were to remove. A test kept after it began matches it, as
  /// what the removal was for: a write of the user who signs out that
  /// ends during the removal. Forgotten once [_signOutTests] is empty.
  final _storedAt = <String, int>{};

  /// The [remove] and [removeWhere] calls in progress, which [close] waits
  /// for before it closes the store (see [_startRemoval]).
  final _removalsInProgress = <Future<void>>{};

  /// The removals of single entries in progress, by id: another removal
  /// of the same entry waits for it (see [_removeOnce]).
  final _removingIds = <String, Future<void>>{};

  /// The commits of a response or a put, and the removals for a sign-out
  /// of an entry, in progress, by id: one at a time for each id (see
  /// [_withIdLock] and [_removeIfStill]).
  final _idLocks = <String, Future<void>>{};

  /// The commits under an id lock in progress, also those that wait for
  /// it (see [_commitUnderIdLock]): a removal for a sign-out waits for them
  /// before its tests go, so that what a write that began before the call
  /// stores once it waited for the removal of its id is removed too.
  final _idLockedCommits = <Future<void>>{};

  /// How many removals of single entries ended while a removal that counts
  /// ran ([remove], [removeWhere], [clearAuthorized]), and, for each entry
  /// that one of them removed, that number when it did: a removal that
  /// listed the entry before that does not count it (see [_removeOnce]).
  /// Forgotten once none of them runs.
  int _entryRemovals = 0;
  final _removedAt = <String, int>{};

  /// How many removals that count run (see [_entryRemovals]).
  int _countingRemovals = 0;

  /// How many versions of entries the cache made (see [_storedAtFor]), and
  /// the number of each one that it made while a removal that counts ran,
  /// by its id and its time of storing (see [_storedUntilNow]). Forgotten
  /// with [_removedAt].
  int _versionsMade = 0;
  final _madeAt = <(String, int), int>{};

  /// Tells [store] ([CacheStore.clearsDone]) that the removals of the
  /// cache ended and that the cache keeps nothing that it could not
  /// remove, so that a store that marks them on its storage (a
  /// `DiskStore`) lets the mark go once it wrote them: unless a
  /// [clearAuthorized] or [clear] is running ([closing] counts none: close
  /// waited for their removals), or a sign-out left something (see
  /// [_leftovers]), nor while a [removeWhere] with `forSignOut` runs (also
  /// at close: it did not wait longer for it) or after one left something
  /// (see [_signOutRemovalLeft]). (A `DiskStore` keeps the mark of a
  /// [clear] that failed until it emptied its entries.) Not once [close]
  /// began to close the store: that store is asked nothing more (a
  /// sign-out whose write of the store ends after that; [close] told the
  /// store before it closed it, or did not, when its limit was over).
  Future<void> _clearsMayBeDone({bool closing = false}) async {
    if (_storeClosing) return;
    if (!closing && _clearsRunning > 0) return;
    if (_hasLeftovers) return;
    if (_signOutRemovals > 0 || _signOutRemovalLeft) return;
    await _guardStore(_store.clearsDone, null, 'write the cache');
  }

  /// Whether a removal of the stored responses of authorized requests left
  /// something (see [_leftovers]).
  bool get _hasLeftovers =>
      _authorizedUnreliable ||
      _leftovers.isNotEmpty ||
      _leftoverPartials.isNotEmpty;

  /// Whether [entry] is a stored response that a sign-out could not
  /// remove, and that is not returned (see [_leftovers], [_signOutTests]).
  bool _isLeftover(CacheEntry entry) =>
      _isLeftoverId(entry.id, authorized: entry.authorized) ||
      _isSignOutLeftover(entry);

  /// Whether a test in [_signOutTests] matches [entry] (see [_storedAt]).
  bool _isSignOutLeftover(CacheEntry entry) {
    if (_signOutTests.isEmpty) return false;
    final storedAt = _storedAt[entry.id] ?? 0;
    for (final test in _signOutTests) {
      if (storedAt < test.number && test.matches(entry)) return true;
    }
    return false;
  }

  /// Notes that the cache stored the response with [id]: in place of one
  /// that a sign-out could not remove, if there was one (see [_leftovers]),
  /// by a request or a put that began when [_signOutTestsKept] was
  /// [keptAt] (see [_storedAt]).
  void _noteStored(String id, int keptAt) {
    _leftovers.remove(id);
    if (_signOutTests.isEmpty) return;
    _storedAt[id] = keptAt;
    // Of a write that began before these tests were kept: what their
    // removals were for (see _removeStoredMeanwhile).
    for (final test in _signOutTests) {
      if (keptAt < test.number) test.storedMeanwhile.add(id);
    }
  }

  /// Whether a put called before the test with [number] was kept is still
  /// in progress.
  bool _putBefore(int number) =>
      _putsByKeptAt.keys.any((keptAt) => keptAt < number);

  /// Lets [test] go, once it left nothing that it matched (see
  /// [_SignOutTest.gone]); kept for the puts called before it that are
  /// still in progress (see [_testsForPuts]).
  void _letGo(_SignOutTest test) {
    test.gone = true;
    if (!test.elsewhere && _putBefore(test.number)) _testsForPuts.add(test);
  }

  /// Whether a put called when [_signOutTestsKept] was [keptAt] stores
  /// [entry]: not when a removal for a sign-out called after it is for
  /// [entry] (its test matches), whether that removal runs, left
  /// something, or ended while the put was in progress, also when a
  /// [clear] worked since. The put is of the user who signs out (see
  /// [_storedAt]).
  bool _putSignedOut(int keptAt, CacheEntry entry) {
    for (final test in [..._signOutTests, ..._testsForPuts]) {
      // Not that of a clear in another tab: a put in progress at a clear
      // stores its entry (see clear).
      if (test.elsewhere) continue;
      if (keptAt < test.number && test.matches(entry)) return true;
    }
    return false;
  }

  /// Notes that a put called when [_signOutTestsKept] was [keptAt] ended
  /// (see [_putsByKeptAt]).
  void _putEnded(int keptAt) {
    final left = _putsByKeptAt[keptAt]! - 1;
    if (left == 0) {
      _putsByKeptAt.remove(keptAt);
    } else {
      _putsByKeptAt[keptAt] = left;
    }
    _testsForPuts.removeWhere((test) => !_putBefore(test.number));
  }

  /// [_isLeftover] for the entry with [id].
  bool _isLeftoverId(String id, {required bool authorized}) =>
      (_authorizedUnreliable && authorized) || _leftovers.containsKey(id);

  /// [entries] without those that are not returned (see [_leftovers],
  /// [_signOutTests]).
  List<CacheEntry> _withoutLeftovers(List<CacheEntry> entries) =>
      (!_hasLeftovers && _signOutTests.isEmpty) || entries.isEmpty
      ? entries
      : [
          for (final entry in entries)
            if (!_isLeftover(entry)) entry,
        ];

  final LogHandler? _onLog;
  final DateTime Function() _clock;
  final Random _random;
  final ConcurrencyLimiter _limiter;
  http.Client? _client;
  bool _ownsClient = false;
  CachingClient? _cachingClient;

  final _inFlight = <String, _SharedFetch>{};
  final _revalidating = <String>{};

  /// The keys whose partial bodies are being continued, which eviction and
  /// trimming leave.
  final _resuming = <String>{};
  final _negative = <String, _RememberedError>{};
  final _protected = <String, DateTime>{};
  final _changes = StreamController<CacheChange>.broadcast();
  final _writeLock = _Lock();

  /// The cancellation signals of requests that may be in progress.
  final _aborts = <WeakReference<Completer<void>>>{};
  static final _abortOwners = Expando<Completer<void>>();
  int _pruneAbortsAt = 256;
  CacheStats _stats = const CacheStats();
  DateTime? _firstUse;
  DateTime? _lastTrim;
  Future<void>? _trimming;
  bool _closed = false;

  /// Whether the store is being closed or closed: what fails then is not
  /// reported.
  bool _storeClosing = false;

  /// The current time of this cache's clock.
  DateTime now() => _clock().toUtc();

  /// The HTTP client used for requests.
  http.Client get httpClient {
    var client = _client;
    if (client == null) {
      client = http.Client();
      _client = client;
      _ownsClient = true;
    }
    return client;
  }

  /// An `http.Client` that sends requests through this cache. Closing it
  /// does not close the cache; the next use of this getter gives a new
  /// client.
  CachingClient get client {
    final current = _cachingClient;
    if (current != null && !current.isClosed) return current;
    return _cachingClient = CachingClient(cache: this);
  }

  /// Changes to entries: responses stored, replaced, confirmed unchanged,
  /// invalidated or evicted, and one change for each [clear] or
  /// [clearAuthorized], and for each sign-out or clear of another tab of
  /// the site that the store tells (with an `IndexedDbStore`: see
  /// `CacheStore.clearedElsewhere`), once the cache has removed what it
  /// keeps of it. (In a [shared] cache, one change for a [clear] and the
  /// other steps of the same sign-out: see [clearAuthorizedKeys].)
  /// Delivered asynchronously. A response is stored after its body ended:
  /// its change comes after that (call [flush] to wait for it, for example
  /// before subscribing in a test).
  Stream<CacheChange> get updates => _changes.stream;

  /// Whether something listens to [updates].
  @internal
  @visibleForTesting
  bool get debugListensToUpdates => _changes.hasListener;

  /// Counters of cache use since the cache was created or [resetStats] was
  /// called.
  CacheStats get stats => _stats;

  /// Resets [stats] to zero.
  void resetStats() => _stats = const CacheStats();

  /// Whether [close] was called.
  bool get isClosed => _closed;

  void _checkOpen() {
    if (_closed) throw StateError('The NetCache is closed.');
  }

  // ---------------------------------------------------------------------
  // Requests
  // ---------------------------------------------------------------------

  /// Sends [request] through the cache.
  ///
  /// - [policy]: how the cache is used; see [CachePolicy]. A `Cache-Control`
  ///   header on the request is also followed.
  /// - [cacheKey]: the key to store the response under, instead of the URL. Use
  ///   it for URLs that change while the content does not, such as signed URLs,
  ///   or to keep the responses of users apart: `cacheKey: 'user-$userId/me'`.
  ///   (A user added after the URL with a `#` does not separate them: a key
  ///   that is a URL is used without its `#` and what comes after it.)
  /// - [resolveUrl]: returns the URL to download from. Called only when the
  ///   request has to go to the network, so a fresh stored response is
  ///   returned without calling it. Requires [cacheKey] (an [ArgumentError]
  ///   otherwise), since the URL that is downloaded is not the key.
  /// - [headersBuilder]: adds headers when the request has to go to the network
  ///   (for example an access token). Not called for fresh stored responses, nor
  ///   for a request that is neither a GET nor a POST with [cachePost]: give
  ///   such a one its headers.
  /// - [abortTrigger]: completing it cancels the request; the response stream
  ///   then ends with [NetCacheCancelledException]. An `http.Abortable`
  ///   request's own trigger works too.
  /// - [client]: sends this request instead of [httpClient].
  /// - [maxRetries]: overrides [RetryOptions.maxRetries] for this request.
  /// - [fileExtension]: the extension of the body file in a disk store, instead
  ///   of the one derived from `Content-Type` or the URL.
  /// - [cachePost]: stores the response to a POST request that only reads
  ///   data; see [CachePost]. Only for POST (an [ArgumentError] otherwise).
  ///   [headersBuilder] is then called before the cache is read, since the
  ///   headers it adds can be part of the key.
  ///
  /// Throws [NetCacheNetworkException], [NetCacheTimeoutException] or
  /// [NetCacheCancelledException] when there is no response to return. Error
  /// statuses are returned as responses.
  ///
  /// The chunks of the response stream are those that the store writes,
  /// after the reader got them, and may keep: do not change them in place
  /// (the bytes that [get], [getBytes] and [post] return are the caller's
  /// own).
  Future<CachedStreamedResponse> send(
    http.BaseRequest request, {
    CachePolicy policy = CachePolicy.standard,
    String? cacheKey,
    UrlResolver? resolveUrl,
    HeadersBuilder? headersBuilder,
    Future<void>? abortTrigger,
    http.Client? client,
    int? maxRetries,
    String? fileExtension,
    CachePost? cachePost,
  }) => _send(
    request,
    policy: policy,
    cacheKey: cacheKey,
    resolveUrl: resolveUrl,
    headersBuilder: headersBuilder,
    abortTrigger: abortTrigger,
    client: client,
    maxRetries: maxRetries,
    fileExtension: fileExtension,
    cachePost: cachePost,
  );

  Future<CachedStreamedResponse> _send(
    http.BaseRequest request, {
    CachePolicy policy = CachePolicy.standard,
    String? cacheKey,
    UrlResolver? resolveUrl,
    HeadersBuilder? headersBuilder,
    Future<void>? abortTrigger,
    http.Client? client,
    int? maxRetries,
    String? fileExtension,
    CachePost? cachePost,
    bool lowPriority = false,
  }) async {
    _checkOpen();
    if (resolveUrl != null && cacheKey == null) {
      throw ArgumentError.value(
        resolveUrl,
        'resolveUrl',
        'needs a cacheKey to store the response under',
      );
    }
    final method = request.method.toUpperCase();
    if (cachePost != null && method != 'POST') {
      throw ArgumentError.value(
        cachePost,
        'cachePost',
        'is only for POST requests, not $method',
      );
    }
    if (cachePost != null && cachePost.freshFor <= Duration.zero) {
      throw ArgumentError.value(
        cachePost.freshFor,
        'cachePost.freshFor',
        'must be positive',
      );
    }
    final abort = _combineAbort([
      abortTrigger,
      if (request is http.Abortable) request.abortTrigger,
    ]);
    final key = cacheKey != null
        ? normalizeKey(cacheKey)
        : normalizeUrl(request.url);
    _maybeTrim();
    final mark = _authorizedMark[request];
    final context =
        _Request(
            original: request,
            method: method,
            url: request.url,
            key: key,
            headers: _headerMap(request.headers),
            policy: policy,
            resolveUrl: resolveUrl,
            headersBuilder: headersBuilder,
            client: client ?? httpClient,
            abort: abort,
            maxRetries: maxRetries,
            fileExtension: fileExtension,
          )
          // Taken before the first wait of this method: a caller that
          // compares `signOutCount` right before it calls this method (a
          // `NetCacheProxy`) counts on it, so that a request sent before
          // a sign-out is never taken for one of the next user.
          ..authorizedGeneration = _authorizedGeneration
          ..signOutTestsKept = _signOutTestsKept
          ..signOuts = _signOuts
          ..nextSignOutTest = _nextSignOutTest
          ..lowPriority = lowPriority
          ..writes = cachePost == null && !_safeMethods.contains(method)
          ..mark = mark ?? AuthorizedMark();
    // Asked at the call too (see [_isAuthorized]).
    context.authorized = _isAuthorized(context);
    try {
      final response = await _sendMade(context, request, cacheKey, cachePost);
      // The one place that every response passes. A sign-out from here on is
      // one of after the request: what it returns is decided.
      if (_endsAtSignOut(context) && !_isOwnAnswer(response)) {
        unawaited(response.stream.listen(null).cancel());
        throw NetCacheCancelledException(request.url);
      }
      return response;
    } finally {
      // The app may keep the response; its fetch has a copy of its own.
      context.nextSignOutTest = null;
    }
  }

  Future<CachedStreamedResponse> _sendMade(
    _Request context,
    http.BaseRequest request,
    String? cacheKey,
    CachePost? cachePost,
  ) async {
    if (context.method == 'GET') return _get(context);
    if (cachePost != null) {
      if (request is! http.Request) {
        return _passThrough(
          context,
          invalidate: false,
          notStoredReason: NotStoredReason.streamedBody,
        );
      }
      // The built headers can be part of the key.
      if (context.headersBuilder != null) {
        await _buildHeaders(context);
      }
      final body = request.bodyBytes;
      final digest = _postDigest(
        body,
        context.networkHeaders,
        cachePost.keyHeaders,
      );
      context.post = _Post(
        body: body,
        digest: digest,
        marker: cacheKey != null ? '' : digest,
        freshFor: cachePost.freshFor,
      );
      return _get(context);
    }
    return _passThrough(context);
  }

  /// The SHA-256, in hex, of a POST request for its key: the method, the
  /// `Content-Type` and [keyHeaders] values, and [body].
  String _postDigest(
    Uint8List body,
    Map<String, String> headers,
    List<String> keyHeaders,
  ) {
    final names = {
      'content-type',
      for (final name in keyHeaders) name.trim().toLowerCase(),
    }.toList()..sort();
    final lines = StringBuffer('POST\n');
    for (final name in names) {
      lines
        ..write(name)
        ..write(':')
        ..write(_normalizeHeaderValue(headers[name]) ?? '\u0000')
        ..write('\n');
    }
    lines.write('\n');
    final out = _DigestSink();
    sha256.startChunkedConversion(out)
      ..add(utf8.encode(lines.toString()))
      ..add(body)
      ..close();
    return out.value.toString();
  }

  /// Sends a GET request for [url]; see [send].
  Future<CachedResponse> get(
    Uri url, {
    Map<String, String>? headers,
    CachePolicy policy = CachePolicy.standard,
    String? cacheKey,
    UrlResolver? resolveUrl,
    HeadersBuilder? headersBuilder,
    Future<void>? abortTrigger,
    http.Client? client,
    int? maxRetries,
  }) async {
    final request = http.Request('GET', url);
    if (headers != null) request.headers.addAll(headers);
    final response = await send(
      request,
      policy: policy,
      cacheKey: cacheKey,
      resolveUrl: resolveUrl,
      headersBuilder: headersBuilder,
      abortTrigger: abortTrigger,
      client: client,
      maxRetries: maxRetries,
    );
    return CachedResponse.fromStream(response);
  }

  /// Sends a POST request for [url] with [body] (a [String], a `List<int>`
  /// or a `Map<String, String>` of form fields, as with `http.post`); see
  /// [send]. The response is stored only with [cachePost].
  Future<CachedResponse> post(
    Uri url, {
    Map<String, String>? headers,
    Object? body,
    Encoding? encoding,
    CachePost? cachePost,
    CachePolicy policy = CachePolicy.standard,
    String? cacheKey,
    HeadersBuilder? headersBuilder,
    Future<void>? abortTrigger,
    http.Client? client,
    int? maxRetries,
  }) async {
    final request = http.Request('POST', url);
    if (headers != null) request.headers.addAll(headers);
    if (encoding != null) request.encoding = encoding;
    switch (body) {
      case null:
        break;
      case final String text:
        request.body = text;
      case final List<int> bytes:
        request.bodyBytes = bytes;
      case final Map<String, String> fields:
        request.bodyFields = fields;
      default:
        throw ArgumentError.value(body, 'body', 'has an unsupported type');
    }
    final response = await send(
      request,
      policy: policy,
      cacheKey: cacheKey,
      headersBuilder: headersBuilder,
      abortTrigger: abortTrigger,
      client: client,
      maxRetries: maxRetries,
      cachePost: cachePost,
    );
    return CachedResponse.fromStream(response);
  }

  /// Returns the body of a successful (2xx) GET response for [url]; see
  /// [send]. Throws [NetCacheHttpStatusException] for other statuses.
  Future<Uint8List> getBytes(
    Uri url, {
    Map<String, String>? headers,
    CachePolicy policy = CachePolicy.standard,
    String? cacheKey,
    UrlResolver? resolveUrl,
    HeadersBuilder? headersBuilder,
    Future<void>? abortTrigger,
    int? maxRetries,
  }) async {
    final request = http.Request('GET', url);
    if (headers != null) request.headers.addAll(headers);
    final response = await send(
      request,
      policy: policy,
      cacheKey: cacheKey,
      resolveUrl: resolveUrl,
      headersBuilder: headersBuilder,
      abortTrigger: abortTrigger,
      maxRetries: maxRetries,
    );
    if (response.statusCode < 200 || response.statusCode > 299) {
      unawaited(response.stream.drain<void>().catchError((Object _) {}));
      throw NetCacheHttpStatusException(
        response.statusCode,
        uri: url,
        reasonPhrase: response.reasonPhrase,
        cacheInfo: response.cacheInfo,
      );
    }
    return readAllBytes(response.stream);
  }

  /// Downloads [url] into the cache without returning the body, so that a
  /// later request is answered from the store. Waits behind other requests
  /// for a connection. With [CachePolicy.revalidate], a stored response is
  /// confirmed with the server even when it is fresh.
  ///
  /// Returns true when the server answered with a 2xx response or a usable
  /// response was already stored, and false otherwise. A response that may
  /// be stored is stored when this returns: it waits for that, for about
  /// [responseTimeout] + [idleTimeout] at most. Never throws: the error
  /// goes to [onError] and the log (a cancellation goes nowhere).
  Future<bool> prefetch(
    Uri url, {
    Map<String, String>? headers,
    CachePolicy policy = CachePolicy.standard,
    String? cacheKey,
    UrlResolver? resolveUrl,
    HeadersBuilder? headersBuilder,
    Future<void>? abortTrigger,
    http.Client? client,
  }) async {
    try {
      await prefetchWithInfo(
        url,
        headers: headers,
        policy: policy,
        cacheKey: cacheKey,
        resolveUrl: resolveUrl,
        headersBuilder: headersBuilder,
        abortTrigger: abortTrigger,
        client: client,
      );
      return true;
    } on NetCacheCancelledException {
      return false;
    } on Object catch (error, stack) {
      _log(
        LogLevel.info,
        'Prefetch of $url failed',
        error: error,
        stackTrace: stack,
      );
      _callOnError(error, stack);
      return false;
    }
  }

  /// Like [prefetch] (and with the same low priority), but returns the
  /// cache metadata and throws like [getBytes], for callers that handle
  /// the errors themselves.
  Future<CacheInfo> prefetchWithInfo(
    Uri url, {
    Map<String, String>? headers,
    CachePolicy policy = CachePolicy.standard,
    String? cacheKey,
    UrlResolver? resolveUrl,
    HeadersBuilder? headersBuilder,
    Future<void>? abortTrigger,
    http.Client? client,
  }) async {
    final request = http.Request('GET', url);
    if (headers != null) request.headers.addAll(headers);
    final response = await _send(
      lowPriority: true,
      request,
      policy: policy,
      cacheKey: cacheKey,
      resolveUrl: resolveUrl,
      headersBuilder: headersBuilder,
      abortTrigger: abortTrigger,
      client: client,
    );
    await response.stream.drain<void>();
    // Returns once the body is stored.
    await _afterCommitsOf(response.cacheInfo.cacheKey, 'prefetch');
    if (response.statusCode < 200 || response.statusCode > 299) {
      throw NetCacheHttpStatusException(
        response.statusCode,
        uri: url,
        reasonPhrase: response.reasonPhrase,
        cacheInfo: response.cacheInfo,
      );
    }
    return response.cacheInfo;
  }

  Future<CachedStreamedResponse> _get(
    _Request r, {
    bool skipCoalescing = false,
  }) async {
    // A response for the same key that was read may still be being stored
    // (see _SharedFetch.closeReaders). Not again for a request that starts
    // over without sharing: it waited already, or reloads.
    if (!skipCoalescing && _pendingCommits.containsKey(r.key)) {
      var aborted = false;
      await Future.any([
        _afterCommitsOf(r.key, 'A request for ${r.key}'),
        r.abort.then((_) => aborted = true),
      ]);
      _checkOpenOrCancel(r);
      if (aborted && _pendingCommits.containsKey(r.key)) {
        throw NetCacheCancelledException(r.url);
      }
    }
    // Nothing of a user who signs out meanwhile is read. Without a
    // sign-out, no wait at all (not even a turn of the microtasks).
    if (_removals.isNotEmpty) await _afterRemovals(r);
    final headers = r.headers;
    var requestCc = CacheControl.parse(headers['cache-control']);
    if (requestCc.isEmpty &&
        (headers['pragma'] ?? '').toLowerCase().contains('no-cache')) {
      requestCc = CacheControl.parse('no-cache');
    }
    r.requestCc = requestCc;

    final rangeHeader = headers['range'];
    if (rangeHeader != null && r.post == null) {
      // A single byte range is answered from a usable stored body;
      // anything else goes to the server as it is.
      final range = ByteRange.parse(rangeHeader);
      if (range == null) return _passThroughGet(r);
      r.range = range;
    }
    if ((rangeHeader != null && r.post != null) ||
        _conditionalHeaders.any(headers.containsKey)) {
      if (r.post != null) {
        return _passThrough(
          r,
          invalidate: false,
          notStoredReason: NotStoredReason.notCacheable,
        );
      }
      return _passThroughGet(r);
    }

    final policy = r.policy;
    final readAllowed =
        !requestCc.noStore &&
        !r.skipsStore &&
        (policy == CachePolicy.standard ||
            policy == CachePolicy.revalidate ||
            policy == CachePolicy.cacheOnly);
    r.writeAllowed =
        !requestCc.noStore &&
        (policy == CachePolicy.standard ||
            policy == CachePolicy.revalidate ||
            policy == CachePolicy.reload);
    final networkAllowed =
        policy != CachePolicy.cacheOnly && !requestCc.onlyIfCached;
    final forceRevalidate =
        policy == CachePolicy.revalidate || requestCc.noCache;

    final post = r.post?.marker;
    if (readAllowed && !forceRevalidate && post == null) {
      final remembered = _rememberedError(r.key);
      if (remembered != null) return _serveRemembered(r, remembered);
    }

    // When the entry found was stored again before its body was read.
    Future<CachedStreamedResponse> lookUpAgain() =>
        _get(r, skipCoalescing: skipCoalescing);

    CacheEntry? entry;
    if (readAllowed) {
      final variants = _withoutLeftovers(
        await _guardStore(
          () => _store.variants(r.key),
          const <CacheEntry>[],
          'read the cache',
        ),
      );
      entry = _select(variants, headers, post);
      if (entry == null &&
          r.headersBuilder != null &&
          variants.any(
            (v) => v.varyValues.keys.any((name) => !headers.containsKey(name)),
          )) {
        await _buildHeaders(r);
        entry = _select(variants, r.networkHeaders, post);
      }
    }

    var missReason = CacheMissReason.notStored;
    if (entry != null) {
      final fr = _freshnessOf(entry, now());
      missReason = !fr.isFresh && fr.forbidsStale
          ? CacheMissReason.revalidationRequired
          : CacheMissReason.stale;
      if (policy == CachePolicy.cacheOnly) {
        // HTTP forbids using no-cache entries, and stale must-revalidate
        // entries, without asking the server.
        if (missReason == CacheMissReason.revalidationRequired) {
          return _cacheMiss(r, missReason);
        }
        return _serveStored(
          r,
          entry,
          fr,
          CacheSource.cache,
          fr.isFresh ? null : StaleReason.cacheOnly,
          lookUpAgain: lookUpAgain,
        );
      }
      if (!forceRevalidate) {
        if (fr.isFresh && _acceptsFresh(requestCc, fr)) {
          return _serveStored(
            r,
            entry,
            fr,
            CacheSource.cache,
            null,
            lookUpAgain: lookUpAgain,
          );
        }
        if (!fr.forbidsStale && requestCc.hasMaxStale) {
          final limit = requestCc.maxStale;
          if (limit == null || fr.staleness <= Duration(seconds: limit)) {
            return _serveStored(
              r,
              entry,
              fr,
              CacheSource.cache,
              fr.isFresh ? null : StaleReason.maxStale,
              lookUpAgain: lookUpAgain,
            );
          }
        }
        final swr = fr.staleWhileRevalidate;
        // A stored POST response is never revalidated.
        if (networkAllowed &&
            policy == CachePolicy.standard &&
            post == null &&
            swr != null &&
            !fr.forbidsStale &&
            !fr.isFresh &&
            fr.staleness <= swr) {
          _revalidateInBackground(r, entry);
          return _serveStored(
            r,
            entry,
            fr,
            CacheSource.staleWhileRevalidate,
            StaleReason.staleWhileRevalidate,
            lookUpAgain: lookUpAgain,
          );
        }
      }
    }

    if (!networkAllowed) return _cacheMiss(r, missReason);

    final conditionalEntry =
        entry != null &&
            conditionalRequests &&
            entry.hasValidators &&
            post == null
        ? entry
        : null;
    // A stored response is revalidated (or replaced) whole, and the range
    // answered from it; with nothing stored the range goes to the server.
    final fetched = r.range != null && entry != null
        ? r.copyWith(withoutRange: true)
        : r;
    try {
      return await _fetch(
        fetched,
        entry: entry,
        conditionalEntry: conditionalEntry,
        skipCoalescing: skipCoalescing,
      );
    } finally {
      // The app may keep the response; its fetch has a copy of its own.
      if (!identical(fetched, r)) fetched.nextSignOutTest = null;
    }
  }

  /// Joins or starts the network fetch for [r] and turns its outcome into
  /// a response.
  Future<CachedStreamedResponse> _fetch(
    _Request r, {
    required CacheEntry? entry,
    required CacheEntry? conditionalEntry,
    bool skipCoalescing = false,
  }) async {
    if (r.headersBuilder != null) {
      // Built first, so that requests with other headers (such as another
      // user's token) do not share a fetch.
      try {
        await _buildHeaders(r);
      } on Object catch (error, stack) {
        if (error is NetCacheNetworkException ||
            error is NetCacheTimeoutException) {
          final stale = await _staleOnError(r, entry, error);
          if (stale != null) return stale;
        }
        Error.throwWithStackTrace(error, stack);
      }
    }
    // With the version revalidated: a request that holds another version
    // of the entry does not take the 304 of this one. And no fetch is shared
    // with a request made before a sign-out (see [signOuts]).
    String keyFor(CacheEntry? conditional) => [
      r.key,
      r.post?.digest ?? '-',
      _signature(r.networkHeaders),
      r.signOuts,
      identityHashCode(r.client),
      if (conditional == null) '-' else _versionOf(conditional),
      r.policy.name,
      r.maxRetries ?? '-',
    ].join('\u0000');
    final coalesceKey = keyFor(conditionalEntry);

    var shared = skipCoalescing ? null : _inFlight[coalesceKey];
    if (shared != null && shared.isAborted) shared = null;
    if (shared != null && shared.bodyStarted) {
      // Too late to share the body: wait for it to be stored, then start
      // over (normally answered from the store).
      try {
        await shared.done.timeout(responseTimeout + idleTimeout);
      } on Object {
        // Ignore: the request starts over below.
      }
      _checkOpenOrCancel(r);
      return _get(r, skipCoalescing: true);
    }
    final isLeader = shared == null;
    // What the fetch stores is the response of an authorized request once one
    // of those that share it is.
    if (shared != null && r.authorized) shared.mark.authorized = true;
    if (shared == null) {
      shared = _SharedFetch(coalesceKey, r.mark)
        ..readStored = (entry, start) => _guardStore(
          () => _store.openReadRange(entry, start, entry.size),
          null,
          'read the cache',
        );
      if (!skipCoalescing) {
        _inFlight[coalesceKey] = shared;
        if (conditionalEntry != null) {
          shared.unconditionalKey = keyFor(null);
        }
      }
    }
    final fetch = shared;
    final participant = fetch.join(r.abort, r.url);
    if (!r.lowPriority) fetch.promote();
    // The stored response that stands in when the network fails: not the
    // one that a 304 removed from the store.
    CacheEntry? fallback() {
      final removed = fetch.removedEntry;
      return removed != null &&
              entry != null &&
              entry.storedAt == removed.storedAt &&
              entry.digest == removed.digest
          ? null
          : entry;
    }

    if (isLeader) {
      // A failure that a stale response can stand in for is not retried:
      // the stale response is returned at once.
      final leader = r.copyWith()
        ..keepsFailure = (failure) =>
            _staleReason(r, fallback(), failure) != null;
      unawaited(_runShared(fetch, leader, conditionalEntry));
    }

    final _Outcome outcome;
    try {
      outcome = await participant.outcome;
    } on Object catch (error, stack) {
      if (error is NetCacheNetworkException ||
          error is NetCacheTimeoutException) {
        final stale = await _staleOnError(r, fallback(), error);
        if (stale != null) return stale;
      }
      Error.throwWithStackTrace(error, stack);
    }

    switch (outcome) {
      case _NotModified(:final updated):
        participant.leave();
        final fr = _freshnessOf(updated, now());
        final served = await _serveStored(
          r,
          updated,
          fr,
          CacheSource.revalidated,
          null,
          countAsHit: false,
          onMissingBody: () => _reload(r),
        );
        return served;
      case _Body(:final response, :final info, :final authorized):
        final status = response.statusCode;
        final stored = fallback();
        if (stored != null && const {500, 502, 503, 504}.contains(status)) {
          final CachedStreamedResponse? stale;
          try {
            stale = await _staleOnError(r, stored, status);
          } on Object {
            participant.leave();
            rethrow;
          }
          if (stale != null) {
            participant.leave();
            return stale;
          }
        }
        final range = r.range;
        final length = response.headers.containsKey('content-encoding')
            ? null
            : response.contentLength;
        if (range != null && status == 200 && length != null) {
          final part = _rangeOfNetwork(
            r,
            participant,
            response,
            info,
            range,
            length,
          );
          if (part.statusCode == 206) _entryOfResponse[part] = shared.stored;
          _authorizedResponse[part] = authorized;
          return part;
        }
        final result = CachedStreamedResponse(
          participant.stream,
          status,
          cacheInfo: info,
          url: response is http.BaseResponseWithUrl
              ? (response as http.BaseResponseWithUrl).url
              : r.url,
          contentLength: response.contentLength,
          request: r.original,
          headers: response.headers,
          isRedirect: response.isRedirect,
          persistentConnection: response.persistentConnection,
          reasonPhrase: response.reasonPhrase,
        );
        _entryOfResponse[result] = shared.stored;
        _authorizedResponse[result] = authorized;
        return result;
    }
  }

  /// The part of a 200 [response] that the Range request [r] asks for,
  /// while the whole body is still received (and stored).
  CachedStreamedResponse _rangeOfNetwork(
    _Request r,
    _Participant participant,
    http.StreamedResponse response,
    CacheInfo info,
    ByteRange range,
    int length,
  ) {
    final part = range.within(length);
    final url = response is http.BaseResponseWithUrl
        ? (response as http.BaseResponseWithUrl).url
        : r.url;
    if (part == null) {
      unawaited(participant.stream.drain<void>().catchError((Object _) {}));
      return CachedStreamedResponse(
        const Stream<List<int>>.empty(),
        416,
        cacheInfo: info,
        url: url,
        contentLength: 0,
        request: r.original,
        headers: {
          'content-range': 'bytes */$length',
          'content-length': '0',
          'date': ?response.headers['date'],
        },
        reasonPhrase: 'Range Not Satisfiable',
      );
    }
    final (start, end) = part;
    return CachedStreamedResponse(
      sliceBody(participant.stream, start, end, drainRest: true),
      206,
      cacheInfo: info,
      url: url,
      contentLength: end - start,
      request: r.original,
      headers: {
        ...response.headers,
        'content-length': '${end - start}',
        'content-range': 'bytes $start-${end - 1}/$length',
      },
      persistentConnection: response.persistentConnection,
      reasonPhrase: 'Partial Content',
    );
  }

  /// Runs [callback], a header builder or URL resolver of the caller.
  /// Its failures count as network failures, so a stored response can
  /// still be served (for example when a download URL cannot be fetched
  /// offline).
  Future<T> _callerStep<T>(_Request r, Future<T> Function() callback) async {
    try {
      return await callback();
    } on Object catch (error, stack) {
      Error.throwWithStackTrace(convertNetworkError(error, r.url), stack);
    }
  }

  /// Builds the headers of [r], once, and asks with them whether it is an
  /// authorized request.
  Future<void> _buildHeaders(_Request r) async {
    if (r.headersBuilder == null || r._built != null) return;
    await _callerStep(r, r.buildHeaders);
    _isAuthorized(r);
  }

  void _checkOpenOrCancel(_Request r) {
    if (_closed) throw NetCacheCancelledException(r.url);
  }

  /// Runs the network part of a shared fetch: sends the request, handles a
  /// 304, stores the body while it is passed to the participants.
  Future<void> _runShared(
    _SharedFetch shared,
    _Request r,
    CacheEntry? conditionalEntry,
  ) async {
    var resuming = false;
    var delivers = false;
    try {
      await _buildHeaders(r);
      final resolve = r.resolveUrl;
      final url = resolve != null ? await _callerStep(r, resolve) : r.url;
      r.resolvedUrl = url;
      var conditional = conditionalEntry;
      // The received part of an interrupted download, continued with a
      // Range request.
      var partial = conditional == null ? await _resumablePartial(r) : null;
      if (partial != null && _resuming.add(r.key)) resuming = true;
      for (;;) {
        final sent = _headerMap(r.networkHeaders);
        if (conditional != null) {
          final etag = conditional.etag;
          final lastModified = conditional.lastModified;
          if (etag != null) sent['if-none-match'] = etag;
          if (lastModified != null) sent['if-modified-since'] = lastModified;
        }
        if (partial != null) {
          sent['range'] = 'bytes=${partial.size}-';
          sent['if-range'] = _strongValidator(partial.headers)!;
        }
        final post = r.post;
        final network = await fetchFromNetwork(
          client: r.client,
          beforeSending: () => _checkMaySend(r),
          build: (trigger) => post != null
              ? _buildPost(r.original, url, sent, post.body, trigger)
              : _buildGet(r.original, url, sent, trigger),
          url: url,
          replayable: post == null || _mayRetry('POST', r.original),
          settings: _networkSettings,
          limiter: _limiter,
          clock: now,
          random: _random,
          abort: shared.abortTrigger,
          maxRetries: r.maxRetries,
          isFinal: r.keepsFailure,
          lowPriority: r.lowPriority,
          promote: shared.promoteTrigger,
        );
        // Before anything is done with it.
        _isAuthorized(r, network.response);
        if (network.statusCode == 304 && conditional != null) {
          final etag = network.headers['etag'];
          if (etag != null &&
              conditional.etag != null &&
              !_weakEtagEquals(etag, conditional.etag!)) {
            // The server answered for another version: download it.
            network.cancel();
            _log(LogLevel.debug, 'ETag mismatch on 304 for ${r.key}');
            conditional = null;
            continue;
          }
          network.cancel();
          final updated = await _applyNotModified(r, conditional, network);
          if (updated == null) {
            // Removed from the store: downloaded again for every
            // participant (the removed version no longer stands in when
            // that fails), and shared with requests that come meanwhile
            // and find no stored response, unless another fetch has them.
            shared.removedEntry = conditional;
            final alias = shared.unconditionalKey;
            final existing = alias == null ? null : _inFlight[alias];
            if (alias != null &&
                !shared.isAborted &&
                (existing == null || existing.isAborted)) {
              _inFlight[alias] = shared;
            }
            conditional = null;
            continue;
          }
          shared.complete(_NotModified(updated));
          return;
        }
        if (partial != null) {
          final status = network.statusCode;
          if (status == 206) {
            final resumed = await _resumedResponse(network, partial);
            if (resumed != null) {
              delivers = true;
              await _deliverBody(shared, r, resumed, sent, resumed: partial);
              return;
            }
          }
          if (status == 206 || status == 416) {
            // Not the rest of the partial body: download it all again.
            network.cancel();
            _log(
              LogLevel.debug,
              'Partial body of ${r.key} not continued ($status); '
              'downloading again',
            );
            unawaited(_removePartialIfSame(partial));
            partial = null;
            continue;
          }
          // A 200 replaces the partial body; another status leaves it
          // (a 404 or 410 removes it with the key).
          // Not waited for: it waits for the write lock, which a trim may
          // hold a while (and comes before this download's own keep).
          if (status == 200) unawaited(_removePartialIfSame(partial));
        }
        delivers = true;
        await _deliverBody(shared, r, network, sent);
        return;
      }
    } on Object catch (error, stack) {
      shared.fail(error, stack);
    } finally {
      // Nothing more is kept, and the app may keep the response, or what
      // ends the request, and so the request. (_deliverBody does it once
      // what it writes has ended.)
      if (!delivers) r.nextSignOutTest = null;
      if (resuming) _resuming.remove(r.key);
      if (identical(_inFlight[shared.key], shared)) {
        _inFlight.remove(shared.key);
      }
      final alias = shared.unconditionalKey;
      if (alias != null && identical(_inFlight[alias], shared)) {
        _inFlight.remove(alias);
      }
      shared.finish();
    }
  }

  /// The partial body to continue for [r], or null. Removes one that is
  /// too old.
  Future<CacheEntry?> _resumablePartial(_Request r) async {
    final sent = _headerMap(r.networkHeaders);
    if (!_resumes ||
        !_store.keepsPartialBodies ||
        !r.writeAllowed ||
        r.skipsStore ||
        r.post != null ||
        sent.containsKey('range') ||
        // The response of an authorized request may not go where the
        // partial body is.
        (storeAuthorizedResponses != AuthorizedStorage.store &&
            _isAuthorized(r))) {
      return null;
    }
    final partial = await _guardStore(
      () => _store.partialBody(r.key),
      null,
      'read the cache',
    );
    if (partial == null) return null;
    // One that a sign-out could not remove is not continued.
    if ((_authorizedUnreliable && partial.authorized) ||
        _leftoverPartials.contains(partial.key)) {
      return null;
    }
    // An authorized partial body (kept with AuthorizedStorage.store, before
    // the setting changed) is not continued into an entry kept otherwise.
    if (partial.authorized &&
        storeAuthorizedResponses != AuthorizedStorage.store) {
      unawaited(_removePartialIfSame(partial));
      return null;
    }
    if (!now().isBefore(partial.lastAccessedAt.add(resume.maxAge))) {
      unawaited(_removePartialIfSame(partial));
      return null;
    }
    if (_strongValidator(partial.headers) == null) {
      // Cannot be continued.
      unawaited(_removePartialIfSame(partial));
      return null;
    }
    if (!_matches(partial, r.networkHeaders)) return null;
    return partial;
  }

  /// The whole response for a 206 that continues [partial]: a 200 with the
  /// headers of the first response updated by the 206, whose body is the
  /// partial body followed by the 206's body. Null when the 206 is not the
  /// rest of [partial] (another range, length or validator).
  Future<NetworkResponse?> _resumedResponse(
    NetworkResponse network,
    CacheEntry partial,
  ) async {
    final headers = network.headers;
    final range = parseContentRange(headers['content-range']);
    final length = int.tryParse(partial.headers['content-length'] ?? '');
    final validator = _strongValidator(partial.headers);
    final etag = headers['etag'];
    final lastModified = headers['last-modified'];
    if (range == null ||
        length == null ||
        range.first != partial.size ||
        range.last != length - 1 ||
        (range.length != null && range.length != length) ||
        headers.containsKey('content-encoding') ||
        (etag != null && etag != partial.etag) ||
        (etag == null &&
            lastModified != null &&
            lastModified != partial.lastModified) ||
        validator == null) {
      return null;
    }
    final merged = {
      ...partial.headers,
      for (final MapEntry(:key, :value) in headers.entries)
        if (key != 'content-range' && key != 'content-length') key: value,
      'content-length': '$length',
    };
    // Opened before the writer continues the partial body.
    final stored = await _guardStore(
      () => _store.openReadPartial(partial),
      null,
      'read the cache',
    );
    if (stored == null) return null;
    final part = _ListenedOnce(stored);
    final rest = network.body;
    Stream<List<int>> body() async* {
      yield* part;
      yield* rest;
    }

    final whole = body();
    return network.replace(
      // The store keeps the file of the partial body in use until its read
      // ends. A response that is cancelled before anything listened to
      // that read (every caller left in the moment it arrived, see
      // _deliverBodyWriting: its body is not listened to then) would leave
      // the file in use until the stream is collected, and a sign-out or a
      // removal meanwhile could not delete it. So the cancel ends the read
      // itself (the store gives the file back at the cancel, also while
      // the read still waits for a file slot).
      // Whether the read was listened to is asked of the read, and not of
      // the body made here, which can be listened to and given up before
      // it comes to the read.
      cancel: () {
        network.cancel();
        if (!part.listened) part.listen(null).cancel().ignore();
      },
      response: http.StreamedResponse(
        whole,
        200,
        contentLength: length,
        request: network.response.request,
        headers: merged,
        isRedirect: network.response.isRedirect,
        persistentConnection: network.response.persistentConnection,
        reasonPhrase: 'OK',
      ),
      body: whole,
    );
  }

  /// The strong validator of a response with [headers] (RFC 9110 8.8.2.2):
  /// its `ETag` unless weak, or else its `Last-Modified` when it is at
  /// least one second before its `Date`. Null when it has none.
  static String? _strongValidator(Map<String, String> headers) =>
      strongValidator(headers);

  Future<void> _removePartial(String key) =>
      _guardStore(() => _store.removePartial(key), null, 'update the cache');

  /// Removes [partial] unless another download kept another partial body
  /// for its key meanwhile. Under the write lock, like keeping one, so that
  /// none is kept between the check and the removal.
  Future<void> _removePartialIfSame(CacheEntry partial) =>
      _writeLock.run(() async {
        final kept = await _guardStore(
          () => _store.partialBody(partial.key),
          null,
          'read the cache',
        );
        if (kept == null ||
            kept.storedAt.millisecondsSinceEpoch !=
                partial.storedAt.millisecondsSinceEpoch ||
            kept.size != partial.size ||
            kept.etag != partial.etag ||
            kept.lastModified != partial.lastModified) {
          return;
        }
        await _removePartial(partial.key);
      });

  NetworkSettings get _networkSettings => NetworkSettings(
    responseTimeout: responseTimeout,
    idleTimeout: idleTimeout,
    retry: retry,
  );

  http.BaseRequest _buildGet(
    http.BaseRequest original,
    Uri url,
    Map<String, String> headers,
    Future<void> trigger,
  ) {
    final request = http.AbortableRequest('GET', url, abortTrigger: trigger);
    request.headers.addAll(headers);
    request
      ..followRedirects = original.followRedirects
      ..maxRedirects = original.maxRedirects
      ..persistentConnection = original.persistentConnection;
    return request;
  }

  http.BaseRequest _buildPost(
    http.BaseRequest original,
    Uri url,
    Map<String, String> headers,
    Uint8List body,
    Future<void> trigger,
  ) {
    final request = http.AbortableRequest('POST', url, abortTrigger: trigger);
    request.headers.addAll(headers);
    request
      ..bodyBytes = body
      ..followRedirects = original.followRedirects
      ..maxRedirects = original.maxRedirects
      ..persistentConnection = original.persistentConnection;
    return request;
  }

  /// The version stored now under the id of [entry].
  Future<CacheEntry?> _currentOf(CacheEntry entry) =>
      _guardStore(() => _store.get(entry.id), null, 'read the cache');

  /// Whether [current] (see [_currentOf]) is still [entry]: neither another
  /// version, nor marked by a 304 of an authorized request since [entry] was
  /// read.
  static bool _isStored(CacheEntry entry, CacheEntry? current) =>
      current != null &&
      current.storedAt == entry.storedAt &&
      current.digest == entry.digest &&
      current.authorized == entry.authorized;

  /// Applies a 304 to the stored [entry]. Returns the updated entry, or
  /// null when the entry was removed from the store instead (see
  /// [AuthorizedStorage.memoryOnly]) and has to be downloaded again.
  Future<CacheEntry?> _applyNotModified(
    _Request r,
    CacheEntry entry,
    NetworkResponse network,
  ) async {
    // The age now counts from this validation: only the 304's own Age
    // (from a proxy) applies, not the one stored with the first response.
    var stored = entry.headers;
    var complete = entry.hasAllHeaders;
    if (!complete) {
      final all = await _guardStore(
        () => _store.readHeaders(entry),
        null,
        'read the cache',
      );
      // The store reads by id: what is stored under it now, which may be
      // another version. Checked after the read: a version that was replaced
      // does not come back. The headers that [entry] lacks then come with
      // its body, or are those of the version returned in its place (see
      // _serveStored); so do those that could not be read.
      complete = all != null && _isStored(entry, await _currentOf(entry));
      if (complete) stored = {...all, ...entry.headers};
    }
    final headers = Map<String, String>.of(stored)..remove('age');
    for (final MapEntry(:key, :value) in network.headers.entries) {
      final name = key.toLowerCase();
      if (_notUpdatedBy304.contains(name) ||
          _hopByHop.contains(name) ||
          (name == 'set-cookie' && !_keepsSetCookie)) {
        continue;
      }
      headers[name] = value;
    }
    // Headers sent with authorization mark the entry, so that
    // clearAuthorized removes it. A shared cache marks it only when the
    // new headers do not allow anyone to get it, and then no longer
    // returns it (see _sharedForbids).
    final sentAuthorized = _isAuthorized(r, network.response);
    final authorized =
        entry.authorized ||
        (sentAuthorized &&
            (!shared ||
                _sharedRule(
                      CacheControl.parse(headers['cache-control']),
                      true,
                    ) !=
                    null));
    final updated = entry.copyWith(
      headers: headers,
      hasAllHeaders: complete,
      requestTime: network.requestTime,
      responseTime: network.responseTime,
      lastAccessedAt: now(),
      clearFreshUntilOverride: true,
      authorized: authorized,
    );
    // Without storing authorized responses, an authorized 304 leaves the
    // stored entry as it was; and one without all headers of its entry
    // leaves what is stored now.
    var kept =
        !complete ||
        (authorized &&
            !shared &&
            storeAuthorizedResponses == AuthorizedStorage.none);
    // With AuthorizedStorage.memoryOnly, an authorized entry moves to
    // memory with its body, read here, outside the write lock: reading
    // may wait for a file. One too large for memory stays as it was,
    // unless it was stored as authorized (by AuthorizedStorage.store):
    // SplitStore.update removes that one, and the caller downloads it
    // again.
    final store = _store;
    final moving = !kept && authorized && store is SplitStore
        ? await _guardStore(
            () => store.readToMove(entry),
            null,
            'read the cache',
          )
        : null;
    if (!kept && authorized && store is SplitStore && moving == null) {
      // In memory already, it is updated there; otherwise it stays as it
      // was.
      final current = await _guardStore(
        () => store.get(entry.id),
        null,
        'read the cache',
      );
      kept = current == null || !current.authorized;
    }
    var removed = false;
    final updatedInStore =
        !kept &&
        await _writeLock.run(() async {
          if (_closed) return false;
          // Unless the entry was replaced meanwhile by another version, or
          // marked by a 304 of an authorized request since it was read:
          // updated from what was read, it would lose the mark, and keep
          // the headers of that 304 where the store reads them from the
          // version stored now (see CacheStore.readHeaders).
          if (!_isStored(entry, await _currentOf(entry))) return false;
          // Right before the store gets it, with no wait in between.
          if (_endedBySignOut(r, updated)) return false;
          await _guardStore(
            () => moving != null && store is SplitStore
                ? store.move(_withEvictionTime(updated), moving)
                : _store.update(_withEvictionTime(updated)),
            null,
            'update the cache',
          );
          // A memoryOnly store removes an authorized entry that stays on
          // disk, and may have had no room for one that moved.
          final stillStored =
              await _guardStore(
                () => _store.get(entry.id),
                null,
                'read the cache',
              ) !=
              null;
          removed = !stillStored;
          return stillStored;
        });
    _stats = _stats.add(revalidations: 1);
    if (updatedInStore) {
      final fr = _freshnessOf(updated, now());
      _emit(
        CacheChange(
          key: updated.key,
          type: CacheChangeType.notModified,
          info: _infoFor(updated, fr, CacheSource.revalidated),
        ),
      );
    }
    _log(LogLevel.debug, '304 Not Modified: ${r.key}');
    return removed ? null : updated;
  }

  /// Classifies a full response, then passes its body to the participants
  /// of [shared] while writing it to the store. With [resumed], [network]
  /// is the whole response made from that partial body and the rest of
  /// it (see [_resumedResponse]).
  Future<void> _deliverBody(
    _SharedFetch shared,
    _Request r,
    NetworkResponse network,
    Map<String, String> sentHeaders, {
    CacheEntry? resumed,
  }) async {
    final write = _BodyWrite();
    _writes.add(write);
    try {
      await _deliverBodyWriting(
        write,
        shared,
        r,
        network,
        sentHeaders,
        resumed: resumed,
      );
    } finally {
      // Where the write leaves [_authorizedWrites], however the body
      // ended: once what the writer wrote is committed, kept or discarded,
      // also when the keep of a part or a discard goes on after the
      // delivery (see _BodyWrite). The one other place is a sign-out that
      // gave up on it (see _stopAuthorizedWrites).
      void ended() {
        _authorizedWrites.remove(write);
        _writes.remove(write);
        write.end();
        // The app may keep the response, and so the request.
        r.nextSignOutTest = null;
      }

      if (write.keeping == null && write.discarding == null) {
        ended();
      } else {
        unawaited(write.settled().whenComplete(ended));
      }
      final discarding = write.discarding;
      if (discarding == null) {
        write.opened();
      } else {
        unawaited(discarding.whenComplete(write.opened));
      }
    }
  }

  /// [_deliverBody], with [bodyWrite] in [_authorizedWrites] while the
  /// body of an authorized request is written.
  Future<void> _deliverBodyWriting(
    _BodyWrite bodyWrite,
    _SharedFetch shared,
    _Request r,
    NetworkResponse network,
    Map<String, String> sentHeaders, {
    CacheEntry? resumed,
  }) async {
    final response = network.response;
    final status = response.statusCode;
    final headers = response.headers;
    final responseCc = CacheControl.parse(headers['cache-control']);
    final requestCc = r.requestCc;

    final post = r.post;
    if ((status == 404 || status == 410) && r.writeAllowed) {
      await _afterCommitsOf(r.key, 'The $status for ${r.key}');
      if (post == null) {
        await _removeKey(r.key, CacheChangeType.invalidated);
      } else {
        await _removePostVariants(r.key, sentHeaders, post.marker);
      }
    } else if (post == null && r.writeAllowed) {
      _forgetError(r.key, status);
    }

    // A body continued from the partial body of an authorized request is
    // authorized too.
    final authorized =
        _isAuthorized(r, network.response) || (resumed?.authorized ?? false);
    final unstorable = r.writeAllowed
        ? _whyNotStorable(
            status,
            headers,
            responseCc,
            requestCc,
            authorized,
            post: post != null,
          )
        : requestCc.noStore
        ? NotStoredReason.noStore
        : NotStoredReason.policy;
    final storable = unstorable == null;
    final encoded = headers.containsKey('content-encoding');
    final declaredLength = encoded ? null : response.contentLength;
    final tooLarge = declaredLength != null && declaredLength > _largestBody;

    // The id comes from the values as they are, so that it stays the
    // one of the versions before; the entry keeps their hashes only.
    final sentVary = _varyValues(headers['vary'], sentHeaders);
    final varyValues = {
      for (final MapEntry(:key, :value) in sentVary.entries)
        key: value == null ? null : varyValueHash(value),
      if (post != null) CacheEntry.postRequest: post.marker,
    };
    final id = entryId(r.key, {
      ...sentVary,
      if (post != null) CacheEntry.postRequest: post.marker,
    });
    final url = r.resolvedUrl ?? r.url;
    var entry = CacheEntry(
      id: id,
      key: r.key,
      url: url,
      statusCode: status,
      reasonPhrase: response.reasonPhrase,
      headers: _storedHeaders(headers),
      varyValues: varyValues,
      requestTime: network.requestTime,
      responseTime: network.responseTime,
      storedAt: _storedAtFor(network.responseTime, id),
      lastAccessedAt: network.responseTime,
      fileExtension: fileExtension(
        preferred: r.fileExtension,
        contentType: headers['content-type'],
        url: url,
      ),
      authorized: authorized && !this.shared,
    );
    if (post != null) {
      // freshFor, or the response's own lifetime when it is shorter.
      var until = network.responseTime.add(post.freshFor);
      if (hasExplicitFreshness(headers, responseCc, shared: this.shared)) {
        final own = _freshnessOf(entry, now()).freshUntil;
        if (own.isBefore(until)) until = own;
      }
      entry = entry.copyWith(freshUntilOverride: until);
    }

    // The user signed out (see _signedOutSince) since the request was
    // sent: nothing of the body is written, not even to a temporary file.
    var signedOut = _endedBySignOut(r, entry);
    CacheWriter? writer;
    if (storable && !tooLarge && !signedOut) {
      // From before the writer opens, so that a sign-out meanwhile waits
      // for what it wrote to be discarded (see _stopAuthorizedWrites).
      if (entry.authorized) _authorizedWrites.add(bodyWrite);
      writer = await _guardStore<CacheWriter?>(
        () async {
          if (resumed == null) return _store.openWrite(entry);
          try {
            return await _store.openWriteAfterPartial(entry, resumed);
          } on StateError {
            // The partial body was removed meanwhile (cleared, for
            // example): the body is passed on, and not stored.
            return null;
          }
        },
        null,
        'write to the cache',
      );
      signedOut = _endedBySignOut(r, entry);
      if (signedOut && writer != null) {
        _log(
          LogLevel.debug,
          'Stopped storing ${r.key}: the user signed out, or the cache was '
          'cleared',
        );
        // Not awaited: the response goes on whatever time the store
        // takes to discard the writer. The sign-out waits for it (see
        // _BodyWrite.stopNow).
        unawaited(_discard(bodyWrite, writer).whenComplete(bodyWrite.opened));
        writer = null;
      } else {
        bodyWrite.opened();
      }
    }
    // Whether the received part is kept when the download is interrupted.
    final resumable =
        writer != null &&
        _resumes &&
        _store.keepsPartialBodies &&
        post == null &&
        status == 200 &&
        declaredLength != null &&
        _strongValidator(headers) != null &&
        splitHeaderList(headers['accept-ranges'] ?? '')
            .any((unit) => unit.trim().toLowerCase() == 'bytes') &&
        // Not for a range the caller asked for.
        (resumed != null || !sentHeaders.containsKey('range'));
    // The bytes of the partial body, already in the writer.
    final skip = resumed?.size ?? 0;
    final rememberError =
        r.writeAllowed &&
        post == null &&
        !storable &&
        !(authorized &&
            (this.shared ||
                storeAuthorizedResponses == AuthorizedStorage.none)) &&
        !(this.shared && responseCc.has('private')) &&
        (status == 404 || status == 410) &&
        !responseCc.noStore &&
        !requestCc.noStore &&
        freshness.errorCacheDuration > Duration.zero;

    final fr = _freshnessOf(entry, now());
    final info = CacheInfo(
      source: CacheSource.network,
      cacheKey: r.key,
      freshUntil: storable ? fr.freshUntil : null,
      requiresRevalidation: storable && fr.noCache,
      staleWhileRevalidateUntil: storable ? fr.staleWhileRevalidateUntil : null,
      staleIfErrorUntil: storable ? _staleIfErrorUntil(fr, requestCc) : null,
      age: fr.currentAge,
      storedAt: writer != null ? entry.storedAt : null,
      etag: headers['etag'],
      lastModified: headers['last-modified'],
      isHeuristicFreshness: storable && fr.heuristic,
      storedWithAuthorization: writer != null && authorized && !this.shared,
      size: declaredLength,
      isStored: writer != null,
      notStoredReason: writer != null
          ? null
          : unstorable ??
                (tooLarge
                    ? NotStoredReason.tooLarge
                    : signedOut
                    ? NotStoredReason.authorized
                    : NotStoredReason.storeFailed),
      resumedFrom: resumed?.size,
    );
    _stats = _stats.add(misses: 1);

    final digest = BodyDigest();
    final remembered = rememberError ? BytesBuilder(copy: false) : null;
    var received = 0;
    var writing = writer != null;
    shared.storing = writing;
    final completer = Completer<void>();
    StreamSubscription<List<int>>? subscription;

    // The chunks are written and digested after they are passed on, so that
    // a reader (a player behind the proxy) gets each chunk without waiting
    // for its digest; large chunks are digested in slices. Each queued
    // chunk comes with the number of its bytes from the network.
    final queued = Queue<(List<int>, int)>();
    var queuedBytes = 0;
    Future<void>? storing;
    var pausedForStore = false;

    void resumeIfDrained() {
      if (pausedForStore && queuedBytes <= _maxQueuedStoreBytes ~/ 2) {
        pausedForStore = false;
        subscription?.resume();
      }
    }

    // Ends the write of a body that is not stored after all, and discards
    // what was written: the readers that fell behind fail, the others get
    // the rest of the body.
    Future<void> discardWrite() {
      writing = false;
      queued.clear();
      queuedBytes = 0;
      shared.stopStoring();
      final discarded = _discard(bodyWrite, writer!);
      resumeIfDrained();
      return discarded;
    }

    void stopWriting(Object error, StackTrace stack) {
      unawaited(discardWrite());
      _reportError(
        NetCacheStoreException('Writing to the cache failed', error),
        stack,
      );
    }

    // The user signs out (see _stopAuthorizedWrites): not a failure, so
    // nothing goes to onError.
    bodyWrite.stop = () {
      final opened = writer;
      if (opened != null &&
          bodyWrite.discarding == null &&
          (writing || !bodyWrite.underLock)) {
        _log(
          LogLevel.debug,
          'Stopped storing ${r.key}: the user signed out, or the cache was '
          'cleared',
        );
        // A body that ended waits for its commit, or for the keep of its
        // part, which may be making its files ready: they are discarded
        // now, and not only when its turn comes under the lock. One that
        // passed its check under the lock is being stored, and the
        // removal that follows the sign-out removes it.
        return writing ? discardWrite() : _discard(bodyWrite, opened);
      }
      return bodyWrite.discarding ?? Future<void>.value();
    };

    // Passes the network bytes of [chunk] to the writer.
    void write(List<int> chunk, int fromNetwork) {
      try {
        if (fromNetwork == chunk.length) {
          writer!.add(chunk);
        } else if (fromNetwork > 0) {
          writer!.add(chunk.sublist(chunk.length - fromNetwork));
        }
      } on Object catch (error, stack) {
        stopWriting(error, stack);
      }
    }

    Future<void> store() async {
      // After the chunk reached the readers. A small body is stored after a
      // microtask, with no timer, which a test with a fake clock (as in
      // widget tests) would have to run; a large chunk after a return to
      // the event loop, so that the readers take it first.
      if (queuedBytes >= _storeSliceMinBytes) {
        await afterEventLoop();
      } else {
        await Future<void>.value();
      }
      final watch = Stopwatch()..start();
      var sliceBytes = 0;
      while (writing && queued.isNotEmpty) {
        final (queuedChunk, fromNetwork) = queued.first;
        final chunk = queuedChunk is Uint8List
            ? queuedChunk
            : Uint8List.fromList(queuedChunk);
        // A piece at a time, so that a large chunk does not hold up the event
        // loop. The bytes from the network are at the end of the chunk; the
        // others come from a resumed partial body, and are digested (the
        // digest is of the whole body) but not written.
        final end = min(_storePieceBytes, chunk.length);
        final piece = Uint8List.sublistView(chunk, 0, end);
        write(piece, max(0, end - (chunk.length - fromNetwork)));
        if (!writing) break;
        digest.add(piece);
        queuedBytes -= end;
        sliceBytes += end;
        if (end == chunk.length) {
          queued.removeFirst();
        } else {
          // The rest stays queued, for a partial body kept meanwhile (see
          // interrupted).
          queued
            ..removeFirst()
            ..addFirst((
              Uint8List.sublistView(chunk, end),
              min(fromNetwork, chunk.length - end),
            ));
        }
        resumeIfDrained();
        // Not after the last piece: nothing is left to wait for.
        if (queued.isNotEmpty &&
            sliceBytes >= _storeSliceMinBytes &&
            watch.elapsedMicroseconds > _sliceMicroseconds) {
          await yieldSlice(watch);
          watch.reset();
          sliceBytes = 0;
        }
      }
      endSlice(watch);
      storing = null;
      resumeIfDrained();
    }

    // Writes the chunks still queued, without their digest, for a partial
    // body kept when the download stops.
    void writeQueued() {
      while (writing && queued.isNotEmpty) {
        final (chunk, fromNetwork) = queued.removeFirst();
        queuedBytes -= chunk.length;
        write(chunk, fromNetwork);
      }
    }

    // The generations of the cache and of the key (see _supersededSince)
    // when the download ended.
    int? generationAtEnd;
    var keyGenerationAtEnd = 0;

    // Ends the write of an interrupted download: keeps the received part
    // when the download can continue later, or else discards it.
    Future<void> interrupted() {
      // A write that failed has ended the writer already.
      if (!writing) return Future<void>.value();
      // The bytes of a resumed partial body are in the writer already,
      // even those not passed on yet.
      final have = max(received, skip);
      if (!resumable || have < resume.minBytes || have >= declaredLength) {
        // Not kept: the chunks that wait are not written first.
        writing = false;
        queued.clear();
        queuedBytes = 0;
        return _discard(bodyWrite, writer!);
      }
      // Kept with every chunk received, also those not written yet.
      writeQueued();
      if (!writing) return Future<void>.value();
      writing = false;
      // Like the commit of a whole body: the next request for the key
      // waits for it (see _get), and continues from the part kept.
      final kept = Completer<void>();
      final keyGeneration = _trackCommit(r.key, entry.url, kept.future);
      bodyWrite.keeping = kept.future;
      return _keepPartial(
        writer!,
        entry.copyWith(
          size: have,
          headers: {...entry.headers, 'content-length': '$declaredLength'},
          storedAt: now(),
          lastAccessedAt: now(),
        ),
        r,
        generationAtEnd ??= _cacheGeneration,
        keyGeneration,
        bodyWrite,
      ).whenComplete(kept.complete);
    }

    CacheEntry? stored;
    // Whether the whole body arrived: it is stored even if every reader
    // leaves while it is written (see onDone).
    var ended = false;
    // The end of the body, from the network or (see onAbandoned) when
    // every reader left once it had every byte.
    Future<void> endOfBody() async {
      ended = true;
      generationAtEnd ??= _cacheGeneration;
      final complete = declaredLength == null || declaredLength == received;
      // Completes once a body to store is stored, or not.
      Completer<void>? storedNow;
      // The bodies of the key that ended before this one and are not
      // stored yet.
      var before = const <Future<void>>[];
      if (writing && complete) {
        // The readers have the whole body: their streams end now, and the
        // rest of its write, its digest and its commit come afterwards.
        // Readers that fell behind, requests for it that come meanwhile
        // (see _get) and the methods that read or change the store (see
        // _afterCommits) wait for it.
        shared.closeReaders();
        storedNow = Completer<void>();
        before = [...?_pendingCommits[r.key]?.commits.keys];
        keyGenerationAtEnd = _trackCommit(
          r.key,
          entry.url,
          storedNow.future,
          authorized: entry.authorized,
        );
      }
      try {
        // Every chunk written and digested, for a body to store. Not when
        // the store of the body stopped or the body is cut short: nothing
        // is left to do for a response that does not end before (the
        // write may be waiting for a timer; see store).
        if (storedNow != null) await storing;
        if (writing) {
          writing = false;
          if (!complete) {
            _log(
              LogLevel.warning,
              'Incomplete body for ${r.key}: $received of $declaredLength '
              'bytes; not stored',
            );
            writing = true;
            await interrupted();
          } else {
            entry = entry.copyWith(size: received, digest: digest.close());
            // The bodies of a key are committed in the order they ended,
            // whatever time the store takes to write and prepare each:
            // the one that ended last is the one that stays. (Requests
            // for one key that do not share a fetch: a reload, other
            // headers.) Those before never wait for this one.
            if (before.isNotEmpty && !await _settled(before)) {
              // One of them is still not stored, and may be stored
              // later: this body is not stored, so that the older body
              // never replaces it. The next request fetches it again.
              _log(
                LogLevel.debug,
                'Not stored: ${r.key} (a response for it that was read '
                'before is not stored yet)',
              );
              await _discard(bodyWrite, writer!);
            } else {
              stored = await _commit(
                writer!,
                entry,
                r,
                generationAtEnd!,
                keyGenerationAtEnd,
                bodyWrite,
              );
            }
          }
        }
        if (remembered != null && !_endedBySignOut(r, entry)) {
          // A larger body is remembered as empty: the status is what
          // saves the requests.
          _rememberError(
            r.key,
            response,
            received <= _maxRememberedErrorBody
                ? remembered.takeBytes()
                : Uint8List(0),
            authorized: authorized,
          );
        }
      } finally {
        shared.close(stored: stored);
        storedNow?.complete();
        if (!completer.isCompleted) completer.complete();
      }
    }

    shared.onAbandoned = () {
      // Every participant left: stop the download.
      network.cancel();
      subscription?.cancel().ignore();
      // Not once the stream ended: endOfBody ends the write then.
      if (writing && !ended) {
        if (declaredLength != null && received == declaredLength) {
          // Every byte arrived, before the end of the stream: a whole
          // body, stored as when the stream ends.
          unawaited(endOfBody());
          return;
        }
        unawaited(interrupted());
      }
      if (!completer.isCompleted) completer.complete();
    };
    shared.complete(_Body(response, info, authorized));
    shared.bodyStarted = true;
    // Every participant left before this point (the cache closed, or the
    // one reader went, in the moment the response arrived): nothing
    // called what stops the download, as it was not set yet.
    if (shared.isAborted && !completer.isCompleted) {
      shared.onAbandoned!();
      // Until what it started has ended: for a body whose every byte had
      // arrived (an empty one), that is the end of its write, which
      // completes this. The body of the cancelled response is not
      // listened to.
      await completer.future;
      return;
    }
    if (completer.isCompleted) return;
    var paused = false;
    shared.onFlowChanged = () {
      final sub = subscription;
      if (sub == null) return;
      final wants = shared.wantsData;
      if (!wants && !paused) {
        paused = true;
        sub.pause();
      } else if (wants && paused) {
        paused = false;
        sub.resume();
      }
    };
    subscription = network.body.listen(
      (chunk) {
        final before = received;
        received += chunk.length;
        // The bytes of a partial body came from the store.
        final fromNetwork = received <= skip
            ? 0
            : before >= skip
            ? chunk.length
            : received - skip;
        _stats = _stats.add(networkBytes: fromNetwork);
        if (remembered != null && received <= _maxRememberedErrorBody) {
          remembered.add(chunk);
        }
        if (writing) {
          if (received > _largestBody) {
            unawaited(discardWrite());
          } else if (_signedOutSince(r, entry.authorized)) {
            // A second defence: the sign-out stopped the write already
            // (see _stopAuthorizedWrites).
            unawaited(bodyWrite.stop!());
          } else {
            // Queued before it is passed on, so that a partial body kept
            // meanwhile (see interrupted) has it.
            queued.add((chunk, fromNetwork));
            queuedBytes += chunk.length;
          }
        }
        // Passed on first, then written and digested (see store).
        shared.add(chunk);
        if (writing && queued.isNotEmpty) {
          // Awaited by onDone; store() reports its own errors.
          storing ??= store()..ignore();
          // Not for the chunk alone: a body that arrives whole ends its
          // response, whatever its size.
          if (!pausedForStore &&
              queuedBytes - chunk.length > _maxQueuedStoreBytes) {
            pausedForStore = true;
            subscription?.pause();
          }
        }
      },
      onError: (Object error, StackTrace stack) {
        // The body may be more than the body of the network response: a
        // continued response reads the partial body first, and an error
        // of that read leaves the network body unlistened. The response
        // is cancelled, which gives the connection of that body back (a
        // network body that failed itself has ended: nothing to do then).
        network.cancel();
        if (writing) unawaited(interrupted());
        shared.addError(error, stack);
        if (!completer.isCompleted) completer.complete();
      },
      onDone: endOfBody,
      cancelOnError: true,
    );
    await completer.future;
  }

  /// Keeps what [writer] wrote as the partial body [partial], so that the
  /// next request for its key continues the download.
  Future<void> _keepPartial(
    CacheWriter writer,
    CacheEntry partial,
    _Request r,
    int generation,
    int keyGeneration,
    _BodyWrite write,
  ) async {
    // Before the lock: the writer may wait for a file (see
    // StagedCacheWriter).
    await finishWriting(writer);
    return _writeLock.run(() async {
      // Compared and written under the lock, like a commit (see
      // _afterSuperseding).
      if (_closed ||
          _endedBySignOut(r, partial) ||
          _supersededSince(partial.key, generation, keyGeneration)) {
        _log(
          LogLevel.debug,
          'Not kept to continue later: ${partial.key} (the cache was '
          'cleared or closes, the user signed out, or the response was '
          'removed or replaced, since the download stopped)',
        );
        await _discardUnderLock(write, writer);
        return;
      }
      write.underLock = true;
      try {
        if (await _store.keepPartial(writer, partial)) {
          // It replaced the part that a sign-out could not remove, if any.
          _leftoverPartials.remove(partial.key);
          _log(
            LogLevel.debug,
            'Kept ${partial.size} B of ${partial.key} to continue later',
          );
          await _enforceLimits(protect: const {}, keepPartial: partial.key);
        }
      } on Object catch (error, stack) {
        _reportError(
          NetCacheStoreException(
            'Keeping the partial body of ${partial.key} failed',
            error,
          ),
          stack,
        );
      }
    });
  }

  /// Discards [writer], the writer of [write]: once, whoever asks first
  /// (a write that failed, a commit that is dropped, a sign-out).
  Future<void> _discard(_BodyWrite write, CacheWriter writer) =>
      write.discarding ??= _abortWriter(writer);

  /// [_discard], under the write lock: for a commit or a keep that is
  /// dropped, or that failed. The lock is not held for a writer that does
  /// not end its abort, where another waits for the discard for a limited
  /// time: a discard that a sign-out started already is not awaited here
  /// (the sign-out waits for it), and neither is one of a cache that
  /// closes (its [close] waits for every write to end, before it closes
  /// the store).
  Future<void> _discardUnderLock(_BodyWrite write, CacheWriter writer) {
    if (write.discarding != null) return Future<void>.value();
    final discarding = _discard(write, writer);
    return _closed ? Future<void>.value() : discarding;
  }

  Future<void> _abortWriter(CacheWriter writer) async {
    try {
      await writer.abort();
    } on Object catch (error, stack) {
      _reportError(
        NetCacheStoreException('Discarding a cache write failed', error),
        stack,
      );
    }
  }

  /// Commits [writer] as [entry]; returns the stored entry, or null when it
  /// was not stored.
  Future<CacheEntry?> _commit(
    CacheWriter writer,
    CacheEntry entry,
    _Request r,
    int generation,
    int keyGeneration,
    _BodyWrite write,
  ) async {
    // A body that arrived whole is stored also while the cache closes
    // (close waits for it before it closes the store), unless the user
    // signed out, the cache was cleared, or its key was removed or stored
    // by a method that did not wait for it, since.
    bool dropped() =>
        _storeClosing ||
        _endedBySignOut(r, entry) ||
        _supersededSince(entry.key, generation, keyGeneration);
    // Before the lock: the writer may wait for a file, and makes its
    // files ready, so that the commit under the lock only records them
    // (see StagedCacheWriter). Not for a body that is not stored.
    if (dropped()) {
      await finishWriting(writer);
    } else {
      await prepareCommit(writer, entry);
    }
    // No change is reported, and what the writer prepared is deleted.
    Future<CacheEntry?> notStored() async {
      _log(
        LogLevel.debug,
        'Not stored: ${entry.key} (the cache was cleared or closes, the '
        'user signed out, or the response was removed or replaced, since '
        'it was read)',
      );
      await _discardUnderLock(write, writer);
      return null;
    }

    return _writeLock.run(() async {
      if (dropped()) return notStored();
      write.underLock = true;
      try {
        final stored = await _store.get(entry.id);
        // One that a sign-out could not remove is replaced, not updated.
        final previous = stored == null || _isLeftover(stored) ? null : stored;
        final siblings = await _store.variants(entry.key);
        // One at a time with a removal for a sign-out of that id (see
        // _removeIfStill).
        final committed = await _commitUnderIdLock(entry.id, () async {
          // Right before the store gets it, with no wait in between.
          if (_endedBySignOut(r, entry)) return null;
          final committed = await writer.commit(_withEvictionTime(entry));
          _noteStored(committed.id, r.signOutTestsKept);
          return committed;
        });
        if (committed == null) return await notStored();
        // Remove other variants that this request would have selected:
        // the new response supersedes them.
        for (final sibling in siblings) {
          // Not one that a sign-out could not remove (see removeWhere).
          if (sibling.id != committed.id &&
              !_isLeftover(sibling) &&
              _matches(sibling, r.networkHeaders, r.post?.marker)) {
            await _store.remove(sibling.id);
          }
        }
        final type = previous == null
            ? CacheChangeType.stored
            : _sameDigest(previous.digest, committed.digest)
            ? CacheChangeType.notModified
            : CacheChangeType.updated;
        await _enforceLimits(protect: {committed.id});
        final fr = _freshnessOf(committed, now());
        _emit(
          CacheChange(
            key: committed.key,
            type: type,
            info: _infoFor(committed, fr, CacheSource.network),
          ),
        );
        _log(LogLevel.debug, 'Stored ${committed.key} (${committed.size} B)');
        return committed;
      } on NetCacheStoreFullException catch (error) {
        // Expected when the browser's storage is used up: not an error.
        _log(LogLevel.info, 'Not stored: ${entry.key} ($error)');
        await _discardUnderLock(write, writer);
      } on Object catch (error, stack) {
        _reportError(
          NetCacheStoreException('Storing ${entry.key} failed', error),
          stack,
        );
        await _discardUnderLock(write, writer);
      }
      return null;
    });
  }

  void _revalidateInBackground(_Request r, CacheEntry entry) {
    // One at a time for each version of the entry, and since the last
    // sign-out: one from before it may end unsent (see [_checkMaySend]).
    final version = '${r.signOuts} ${_versionOf(entry)}';
    if (!_revalidating.add(version)) return;
    final background = r.copyWith(
      policy: CachePolicy.revalidate,
      abort: _combineAbort(const []),
      withoutRange: true,
    )..lowPriority = true;
    unawaited(() async {
      try {
        final response = await _fetch(
          background,
          entry: entry,
          conditionalEntry: conditionalRequests && entry.hasValidators
              ? entry
              : null,
        );
        await response.stream.drain<void>();
        if (response.statusCode >= 400) {
          throw NetCacheHttpStatusException(
            response.statusCode,
            uri: r.url,
            reasonPhrase: response.reasonPhrase,
            cacheInfo: response.cacheInfo,
          );
        }
      } on Object catch (error, stack) {
        // Not returned to any caller: logged, and passed to onError.
        if (error is! NetCacheCancelledException) {
          _log(
            LogLevel.info,
            'Background revalidation of ${r.key} failed',
            error: error,
            stackTrace: stack,
          );
          _callOnError(error, stack);
        }
      } finally {
        _revalidating.remove(version);
      }
    }());
  }

  /// Returns a stale response for [entry] after the network failed with
  /// [failure] (an error or a status code), if the response and the
  /// request allow it.
  Future<CachedStreamedResponse?> _staleOnError(
    _Request r,
    CacheEntry? entry,
    Object failure,
  ) async {
    final reason = _staleReason(r, entry, failure);
    if (reason == null || entry == null) return null;
    _log(LogLevel.info, 'Returning a stale response for ${r.key} ($reason)');
    try {
      return await _serveStored(
        r,
        entry,
        _freshnessOf(entry, now()),
        CacheSource.staleIfError,
        reason,
        staleReasonFor: (replacement) => _staleReason(r, replacement, failure),
      );
    } on _NoStandIn {
      // Stored again meanwhile, as a response that cannot stand in.
      return null;
    }
  }

  /// Why [entry] can be returned stale after the network failed with
  /// [failure] (a network error, a timeout or a server error status), or
  /// null if it cannot.
  StaleReason? _staleReason(_Request r, CacheEntry? entry, Object failure) {
    if (entry == null || r.policy != CachePolicy.standard) return null;
    final StaleReason reason;
    switch (failure) {
      case NetCacheTimeoutException() || NetCacheNetworkException():
        reason = StaleReason.offline;
      case 500 || 502 || 503 || 504:
        reason = StaleReason.staleIfError;
      default:
        return null;
    }
    final fr = _freshnessOf(entry, now());
    if (fr.forbidsStale) return null;
    final staleness = fr.staleness;
    final sie = _maxDuration(
      fr.staleIfError,
      r.requestCc.staleIfError == null
          ? null
          : Duration(seconds: r.requestCc.staleIfError!),
    );
    final withinStaleIfError = sie != null && staleness <= sie;
    final offline = reason == StaleReason.offline;
    final withinOffline =
        offline &&
        serveStaleWhenOffline &&
        (maxOfflineStaleness == null || staleness <= maxOfflineStaleness!);
    if (!withinStaleIfError && !withinOffline) return null;
    return reason;
  }

  Future<CachedStreamedResponse> _serveStored(
    _Request r,
    CacheEntry entry,
    Freshness fr,
    CacheSource source,
    StaleReason? staleReason, {
    bool countAsHit = true,
    Future<CachedStreamedResponse> Function()? onMissingBody,
    StaleReason? Function(CacheEntry replacement)? staleReasonFor,
    Future<CachedStreamedResponse> Function()? lookUpAgain,
  }) async {
    // A Range request gets part of a stored 200 response (RFC 9110 14).
    final range = r.range;
    final (int, int)? part;
    if (range != null && entry.statusCode == 200) {
      part = range.within(entry.size);
      if (part == null) {
        return _unsatisfiable(
          r,
          entry,
          fr,
          source,
          staleReason,
          countAsHit: countAsHit,
        );
      }
    } else {
      part = null;
    }
    final stored = await _guardStore<StoredResponse?>(
      () => part == null
          ? _store.openRead(entry)
          : _store.openReadRange(entry, part.$1, part.$2),
      null,
      'read the cache',
    );
    final replacement = stored?.replacedBy;
    if (stored != null && replacement != null) {
      // Replaced meanwhile (by another tab or request, for example):
      // served as the entry it now is, when it can be served without
      // asking the server, and otherwise looked up again.
      unawaited(stored.body.listen(null).cancel());
      // Found by a lookup: looked up again, for the request's directives.
      if (lookUpAgain != null) return lookUpAgain();
      final current = _freshnessOf(replacement, now());
      var reason = current.isFresh ? null : staleReason;
      if (!current.isFresh && staleReasonFor != null) {
        // Standing in for a failed request: only if it may itself.
        reason = staleReasonFor(replacement);
        if (reason == null) throw const _NoStandIn();
      }
      if (!current.isFresh && current.forbidsStale) {
        if (onMissingBody != null) return onMissingBody();
        return _get(r, skipCoalescing: true);
      }
      return _serveStored(
        r,
        replacement,
        current,
        // A fresh replacement is not served stale.
        current.isFresh && staleReason != null ? CacheSource.cache : source,
        reason,
        countAsHit: countAsHit,
        onMissingBody: onMissingBody,
        staleReasonFor: staleReasonFor,
      );
    }
    if (stored == null) {
      // It is not fetched again after a sign-out (see [_checkMaySend]).
      _checkMaySend(r);
      _log(LogLevel.warning, 'The body of ${entry.key} is missing; refetching');
      await _guardStore(
        () => _store.remove(entry.id),
        null,
        'update the cache',
      );
      if (onMissingBody != null) return onMissingBody();
      if (r.policy == CachePolicy.cacheOnly) {
        return _cacheMiss(r, CacheMissReason.notStored);
      }
      return _reload(r);
    }
    final accessed = now();
    unawaited(
      _guardStore(
        () => _store.touch(entry.id, accessed),
        null,
        'update the cache',
      ),
    );
    final length = part == null ? entry.size : part.$2 - part.$1;
    if (staleReason != null) {
      _stats = _stats.add(staleServed: 1, cacheBytes: length);
    } else if (countAsHit) {
      _stats = _stats.add(hits: 1, cacheBytes: length);
    } else {
      _stats = _stats.add(cacheBytes: length);
    }
    final info = _infoFor(
      entry,
      fr,
      source,
      staleReason: staleReason,
      requestCc: r.requestCc,
    );
    final response = CachedStreamedResponse(
      _abortable(stored.body, r.abort, r.url),
      part == null ? entry.statusCode : 206,
      cacheInfo: info,
      url: entry.url,
      contentLength: length,
      request: r.original,
      headers: {
        // The entry's own headers are the latest when it holds only some.
        ...stored.headers,
        ...entry.headers,
        'content-length': '$length',
        if (part != null)
          'content-range': 'bytes ${part.$1}-${part.$2 - 1}/${entry.size}',
        // Served without asking the server: the cache states the age
        // (RFC 9111 4 and 5.1). After a 304, the headers stay as the server
        // and any proxy sent them.
        if (source != CacheSource.revalidated)
          'age': '${_ageSeconds(fr.currentAge)}',
      },
      reasonPhrase: entry.reasonPhrase,
    );
    _entryOfResponse[response] = Future.value(entry);
    _authorizedResponse[response] = entry.authorized;
    return response;
  }

  /// Gets [r] from the server: the body of its stored response is gone.
  Future<CachedStreamedResponse> _reload(_Request r) async {
    final again = r.copyWith(policy: CachePolicy.reload);
    try {
      return await _get(again, skipCoalescing: true);
    } finally {
      // The app may keep the response; its fetch has a copy of its own.
      again.nextSignOutTest = null;
    }
  }

  /// A 416 for a Range request outside the stored body of [entry].
  CachedStreamedResponse _unsatisfiable(
    _Request r,
    CacheEntry entry,
    Freshness fr,
    CacheSource source,
    StaleReason? staleReason, {
    required bool countAsHit,
  }) {
    unawaited(
      _guardStore(
        () => _store.touch(entry.id, now()),
        null,
        'update the cache',
      ),
    );
    if (staleReason != null) {
      _stats = _stats.add(staleServed: 1);
    } else if (countAsHit) {
      _stats = _stats.add(hits: 1);
    }
    return CachedStreamedResponse(
      const Stream<List<int>>.empty(),
      416,
      cacheInfo: _infoFor(
        entry,
        fr,
        source,
        staleReason: staleReason,
        requestCc: r.requestCc,
      ),
      url: entry.url,
      contentLength: 0,
      request: r.original,
      headers: {
        'content-range': 'bytes */${entry.size}',
        'content-length': '0',
        'date': ?entry.headers['date'],
      },
      reasonPhrase: 'Range Not Satisfiable',
    );
  }

  CachedStreamedResponse _cacheMiss(_Request r, CacheMissReason reason) {
    return CachedStreamedResponse(
      const Stream<List<int>>.empty(),
      504,
      cacheInfo: CacheInfo(
        source: CacheSource.cacheMiss,
        cacheKey: r.key,
        missReason: reason,
      ),
      url: r.url,
      contentLength: 0,
      request: r.original,
      headers: const {'content-length': '0'},
      reasonPhrase: 'Gateway Timeout',
    );
  }

  Future<CachedStreamedResponse> _passThroughGet(_Request r) async {
    await _buildHeaders(r);
    final resolve = r.resolveUrl;
    final url = resolve != null ? await _callerStep(r, resolve) : r.url;
    final sent = r.networkHeaders;
    final network = await fetchFromNetwork(
      client: r.client,
      beforeSending: () => _checkMaySend(r),
      build: (trigger) => _buildGet(r.original, url, sent, trigger),
      url: url,
      replayable: true,
      settings: _networkSettings,
      limiter: _limiter,
      clock: now,
      random: _random,
      abort: r.abort,
      maxRetries: r.maxRetries,
    );
    final response = network.response;
    final notModified = response.statusCode == 304;
    _stats = _stats.add(misses: notModified ? 0 : 1);
    final result = CachedStreamedResponse(
      _counted(network.body),
      response.statusCode,
      cacheInfo: CacheInfo(
        source: notModified
            ? CacheSource.notModifiedPassthrough
            : CacheSource.network,
        cacheKey: r.key,
        etag: response.headers['etag'],
        lastModified: response.headers['last-modified'],
      ),
      url: response is http.BaseResponseWithUrl
          ? (response as http.BaseResponseWithUrl).url
          : url,
      contentLength: response.contentLength,
      request: r.original,
      headers: response.headers,
      isRedirect: response.isRedirect,
      persistentConnection: response.persistentConnection,
      reasonPhrase: response.reasonPhrase,
    );
    _authorizedResponse[result] = _isAuthorized(r, response);
    return result;
  }

  /// Sends a request other than GET. Successful unsafe requests invalidate
  /// the stored responses of their URL (RFC 9111 4.4), unless not to
  /// [invalidate] (a POST with `CachePost`, which only reads).
  Future<CachedStreamedResponse> _passThrough(
    _Request r, {
    bool invalidate = true,
    NotStoredReason? notStoredReason,
  }) async {
    final original = r.original;
    final replayable = _mayRetry(r.method, original);
    final network = await fetchFromNetwork(
      client: r.client,
      beforeSending: () => _checkMaySend(r),
      build: (trigger) =>
          copyRequest(
            original,
            url: original.url,
            headers: original.headers,
            abortTrigger: trigger,
          ) ??
          original,
      url: original.url,
      replayable: replayable,
      settings: _networkSettings,
      limiter: _limiter,
      clock: now,
      random: _random,
      abort: r.abort,
      maxRetries: r.maxRetries,
    );
    final response = network.response;
    final status = response.statusCode;
    if (invalidate &&
        !_safeMethods.contains(r.method) &&
        status >= 200 &&
        status < 400) {
      await _invalidateAfterUnsafe(original.url, response.headers);
    } else if (r.method == 'HEAD' && status == 200) {
      await _applyHead(r, network);
    }
    return CachedStreamedResponse(
      _counted(network.body),
      status,
      cacheInfo: CacheInfo(
        source: CacheSource.network,
        cacheKey: r.key,
        notStoredReason: notStoredReason,
      ),
      url: response is http.BaseResponseWithUrl
          ? (response as http.BaseResponseWithUrl).url
          : original.url,
      contentLength: response.contentLength,
      request: original,
      headers: response.headers,
      isRedirect: response.isRedirect,
      persistentConnection: response.persistentConnection,
      reasonPhrase: response.reasonPhrase,
    );
  }

  /// Whether a request other than GET may be sent again (see
  /// [RetryOptions.maxRetries]).
  bool _mayRetry(String method, http.BaseRequest request) {
    // A streamed body cannot be sent again.
    if (request is! http.Request) return false;
    return switch (method) {
      'HEAD' || 'OPTIONS' => true,
      'PUT' || 'DELETE' => retry.retryPutAndDelete,
      'POST' || 'PATCH' =>
        retry.retryWithIdempotencyKey &&
            request.headers.keys.any(
              (name) => name.toLowerCase() == 'idempotency-key',
            ),
      _ => false,
    };
  }

  Stream<List<int>> _counted(Stream<List<int>> body) => body.map((chunk) {
    _stats = _stats.add(networkBytes: chunk.length);
    return chunk;
  });

  /// Uses a HEAD response to refresh the headers of the stored GET response
  /// with the same validators, or invalidates it when they differ
  /// (RFC 9111 4.3.5).
  Future<void> _applyHead(_Request r, NetworkResponse network) async {
    _forgetError(r.key, network.response.statusCode);
    // Also applied to a response for it that is still being stored. One
    // that this does not see (the wait gave up, or it was read while this
    // waited) is not stored: its validators may be other ones.
    await _afterCommitsOf(r.key, 'The HEAD response for ${r.key}');
    await _afterSuperseding(_supersede(r.key));
    final variants = _withoutLeftovers(
      await _guardStore(
        () => _store.variants(r.key),
        const <CacheEntry>[],
        'read the cache',
      ),
    );
    final entry = _select(variants, r.headers);
    if (entry == null) return;
    final etag = network.headers['etag'];
    final lastModified = network.headers['last-modified'];
    final sameEtag = etag != null && entry.etag != null
        ? _strongEtagEquals(etag, entry.etag!)
        : null;
    final sameLastModified = etag == null && lastModified != null
        ? lastModified == entry.lastModified
        : null;
    final matches = sameEtag ?? sameLastModified;
    if (matches == null) return;
    if (matches) {
      await _applyNotModified(r, entry, network);
    } else {
      await _guardStore(
        () => _store.remove(entry.id),
        null,
        'update the cache',
      );
      _emit(CacheChange(key: entry.key, type: CacheChangeType.invalidated));
    }
  }

  /// Removes the stored responses to the POST requests of [key] that
  /// [headers] and [marker] select.
  Future<void> _removePostVariants(
    String key,
    Map<String, String> headers,
    String marker,
  ) async {
    await _afterSuperseding(_supersede(key));
    final variants = await _guardStore(
      () => _store.variants(key),
      const <CacheEntry>[],
      'read the cache',
    );
    var removed = false;
    // Not one that a sign-out could not remove (see removeWhere).
    for (final variant in _withoutLeftovers(variants)) {
      if (!_matches(variant, headers, marker)) continue;
      await _guardStore(
        () => _store.remove(variant.id),
        null,
        'update the cache',
      );
      removed = true;
    }
    if (removed) {
      _emit(CacheChange(key: key, type: CacheChangeType.invalidated));
    }
  }

  Future<void> _invalidateAfterUnsafe(
    Uri url,
    Map<String, String> headers,
  ) async {
    final targets = <String>{normalizeUrl(url)};
    for (final name in const ['location', 'content-location']) {
      final value = headers[name];
      if (value == null) continue;
      final target = Uri.tryParse(value.trim());
      if (target == null) continue;
      final resolved = url.resolveUri(target);
      if (resolved.scheme == url.scheme &&
          resolved.host == url.host &&
          resolved.port == url.port) {
        targets.add(normalizeUrl(resolved));
      }
    }
    for (final key in targets) {
      _negative.remove(key);
      // Not undone by a response for it that is still being stored.
      await _afterCommitsOf(key, 'The invalidation of $key');
      await _removeKey(key, CacheChangeType.invalidated);
    }
  }

  // ---------------------------------------------------------------------
  // Management
  // ---------------------------------------------------------------------

  /// The cache key for [target]: a [Uri], an `http.BaseRequest` or a [String]
  /// that is an absolute http(s) URL gives the normalized URL (lower-case
  /// scheme and host, no default port or fragment); any other string is a key
  /// as it is. [CacheChange.key] and [CacheEntry.key] use the same form.
  static String keyOf(Object target) => keyFor(target);

  /// The cache metadata of the stored response for [target], without
  /// using the network. [target] is a key, a URL ([String] or [Uri]) or an
  /// `http.BaseRequest` (whose headers select among `Vary` variants).
  /// Returns null when nothing is stored. A key or URL whose only stored
  /// responses answer POST requests (see [CachePost]) gives the newest of
  /// them; a request gives only a response to GET. During a
  /// [clearAuthorized] or a [clear], waits for its removal first, for
  /// [responseTimeout] + [idleTimeout] at most, and returns null after
  /// that time.
  Future<CacheInfo?> peek(Object target) async {
    _checkOpen();
    // All of them: a commit of another key may evict this one.
    await _afterCommits('peek');
    // Nothing of a user who signs out meanwhile is found (see
    // _afterRemovals): nothing, when that does not end in time.
    final ended = _removals.isEmpty || await _removalsEnded();
    // The cache may have closed meanwhile.
    _checkOpen();
    if (!ended) return null;
    final entry = await _lookup(target);
    if (entry == null) return null;
    return _infoFor(entry, _freshnessOf(entry, now()), CacheSource.cache);
  }

  /// Whether a response for [target] is stored (fresh or not); see [peek].
  Future<bool> contains(Object target) async => await peek(target) != null;

  /// Whether [response] (from [send]) is that of an authorized request:
  /// one sent with credentials (see [isAuthorized]), one that revalidated
  /// or continued what such a request stored, or one served from a stored
  /// response of such a request.
  @internal
  bool fromAuthorizedRequest(CachedStreamedResponse response) =>
      _authorizedResponse[response] ?? false;

  /// Gives [request], before it is passed to [send], the [mark] of the call
  /// that makes it: it is an authorized request when [mark] says so, whatever
  /// [isAuthorized] tells by now, and [mark] says so from then on when
  /// [isAuthorized] does.
  @internal
  void markWith(http.BaseRequest request, AuthorizedMark mark) =>
      _authorizedMark[request] = mark;

  /// Adds [step] to what [clearAuthorized] and [clear] do, as they start
  /// their removal (also for a sign-out that another store of the same
  /// storage started, see `CacheStore.clearedElsewhere`): it gets their
  /// scope, and returns how many of the
  /// things of that scope it could not delete, which it tries again at
  /// the next call. At [flush] and [close], it gets null: it tries again
  /// what it could not delete, and returns how many are still there. The
  /// cache tells these numbers to [onError] (see `NetCacheFiles.getFile`,
  /// whose files these are).
  @internal
  void addClearStep(Future<int> Function(CacheClearScope? scope) step) =>
      _clearSteps.add(step);

  final _clearSteps = <Future<int> Function(CacheClearScope? scope)>[];

  /// Runs [_clearSteps] with [scope] (null: at [flush], or at [close]
  /// when [closing]), and tells [onError] how many things they could not
  /// delete.
  Future<void> _runClearSteps(
    CacheClearScope? scope, {
    bool closing = false,
  }) async {
    if (_clearSteps.isEmpty) return;
    var left = 0;
    for (final step in _clearSteps.toList()) {
      try {
        left += await step(scope);
      } on Object catch (error, stack) {
        _reportError(
          NetCacheStoreException.incompleteClear(
            'Deleting the files that getFile returned or was writing failed: '
            'some may be left',
            scope ?? CacheClearScope.authorized,
            error,
          ),
          stack,
        );
      }
    }
    if (left == 0) return;
    final what = left == 1 ? '1 file' : '$left files';
    final when = switch (scope) {
      CacheClearScope.authorized => 'at a sign-out',
      CacheClearScope.all => 'at a clear',
      null => 'after a sign-out or a clear',
    };
    final then = closing
        ? 'before the cache closed: a DiskStore deletes them when it opens '
              'next; otherwise they go as other temporary files left over '
              'do (see getFile)'
        : 'deleting them is tried again at the next flush, clearAuthorized, '
              'clear and close';
    _reportError(
      NetCacheStoreException.incompleteClear(
        '$what that getFile returned or was writing could not be deleted '
        '$when; $then',
        scope ?? CacheClearScope.authorized,
      ),
      StackTrace.current,
    );
  }

  /// The stored entry that [response] (from [send]) was served from or
  /// stored as, while it is still stored unchanged; null otherwise. For a
  /// response from the network, call it after reading the body.
  @internal
  Future<CacheEntry?> entryOf(CachedStreamedResponse response) async {
    final entry = await _entryOfResponse[response];
    if (entry == null) return null;
    final current = await _guardStore(
      () => _store.get(entry.id),
      null,
      'read the cache',
    );
    if (current == null ||
        _isLeftover(current) ||
        current.storedAt.millisecondsSinceEpoch !=
            entry.storedAt.millisecondsSinceEpoch) {
      return null;
    }
    return current;
  }

  /// The stored body of [entry] and the entry it belongs to ([entry], or
  /// the one stored again with its id meanwhile), or null when it is gone.
  @internal
  Future<(Stream<List<int>>, CacheEntry)?> openStoredBody(
    CacheEntry entry,
  ) async {
    final stored = await _store.openRead(entry);
    if (stored == null) return null;
    return (stored.body, stored.replacedBy ?? entry);
  }

  /// All stored response headers of [entry] (the entries of [entries] may
  /// hold only some, see [CacheEntry.hasAllHeaders]), or null when it is
  /// gone (also when another version is stored in its place), or when the
  /// cache does not return it (a response that a sign-out could not remove,
  /// or one that a [removeWhere] with `forSignOut` is for, see [entries]).
  /// During a [clearAuthorized] or a [clear], waits for its removal first,
  /// as [peek] does, for [responseTimeout] + [idleTimeout] at most, and
  /// returns null after that time. An [entry] that holds all of them gives
  /// them at once.
  Future<Map<String, String>?> storedHeaders(CacheEntry entry) async {
    _checkOpen();
    if (entry.hasAllHeaders) return entry.headers;
    // Nothing of a user who signs out meanwhile is read (see
    // _afterRemovals): nothing, when that does not end in time.
    final ended = _removals.isEmpty || await _removalsEnded();
    // The cache may have closed meanwhile.
    _checkOpen();
    if (!ended) return null;
    // The store reads by id: what is stored under it now, which may be
    // another version than [entry] (that of another user).
    final current = await _guardStore(
      () => _store.get(entry.id),
      null,
      'read the cache',
    );
    _checkOpen();
    if (current == null ||
        _isLeftover(current) ||
        _isLeftover(entry) ||
        current.storedAt.millisecondsSinceEpoch !=
            entry.storedAt.millisecondsSinceEpoch) {
      return null;
    }
    return _guardStore(
      () => _store.readHeaders(current),
      null,
      'read the cache',
    );
  }

  /// The stored entries.
  ///
  /// Builds every entry and holds them all in memory, which takes time in
  /// proportion to the number of entries. A `DiskStore` returns to the
  /// event loop between slices meanwhile, but with tens of thousands of
  /// entries the garbage collector may still pause the isolate for
  /// several milliseconds. Use [count] for the number alone, and
  /// [remove], [removeWhere] or [clearAuthorized] to remove entries.
  ///
  /// During a [clearAuthorized] or a [clear], waits for its removal first,
  /// as [peek] does, for [responseTimeout] + [idleTimeout] at most, and
  /// returns none after that time.
  Future<List<CacheEntry>> entries() async {
    _checkOpen();
    await _afterCommits('entries');
    // Nothing of a user who signs out meanwhile is listed (see
    // _afterRemovals): nothing at all, when that does not end in time (a
    // clear removes the entries of requests without credentials too).
    final ended = _removals.isEmpty || await _removalsEnded();
    // The cache may have closed meanwhile.
    _checkOpen();
    if (!ended) return [];
    return _withoutLeftovers(await _store.entries());
  }

  /// The cache metadata of a stored [entry].
  CacheInfo infoFor(CacheEntry entry) =>
      _infoFor(entry, _freshnessOf(entry, now()), CacheSource.cache);

  /// The total size of the stored bodies in bytes. With those of the
  /// responses that a sign-out could not remove (see [clearAuthorized]).
  Future<int> totalBytes() async {
    _checkOpen();
    await _afterCommits('totalBytes');
    // The cache may have closed meanwhile.
    _checkOpen();
    return _store.totalBytes();
  }

  /// Starts opening the store now, and completes once it is open: a
  /// `DiskStore` reads its index then, and an `IndexedDbStore` opens its
  /// database. A request that comes later waits less for that, or not at
  /// all once it is done. It is never needed: without it, the store opens
  /// at the first call that uses it (a request, [count], [peek],
  /// [clearAuthorized], and so on).
  ///
  /// It asks the store for its number of entries
  /// ([CacheStore.entryCount]), which opens the stores of this package. A
  /// store of your own opens as it does at that call; by default that call
  /// lists every entry (see [CacheStore.entries]), so a store that can
  /// open in less time overrides it.
  ///
  /// It does not throw when the store cannot open: [onError] gets the error
  /// then, as at a request (a store that works in memory instead, such as
  /// a `DiskStore` with `fallbackToMemory`, tells of it itself). Throws a
  /// [StateError] once the cache is closed.
  Future<void> open() async {
    _checkOpen();
    await _guardStore(_store.entryCount, 0, 'open the store');
  }

  /// The number of stored entries. With the responses that a sign-out could
  /// not remove (see [clearAuthorized]), which [entries] leaves out.
  Future<int> count() async {
    _checkOpen();
    await _afterCommits('count');
    // The cache may have closed meanwhile.
    _checkOpen();
    return _store.entryCount();
  }

  /// Removes the stored responses for [target]: every variant of its key
  /// and, when [target] is a URL, the entries downloaded from that URL
  /// under another key. Returns how many entries this call removed: an
  /// entry that another removal ([remove], [removeWhere],
  /// [clearAuthorized]) removes at the same time counts in one of them
  /// only. A [close] that comes meanwhile, also right after the call in
  /// the same turn, waits for it (see [close]). (Called
  /// while a [clear] runs, the number returned and the number of changes
  /// that [updates] receives depend on how far the clear has come; the two
  /// calls together leave none of these entries.) A request for [target]
  /// whose body is still arriving stores its response when it ends: cancel
  /// it first, or call this again then.
  Future<int> remove(Object target) async {
    _checkOpen();
    final removal = _startRemoval();
    try {
      return await _remove(target);
    } finally {
      _endRemoval(removal);
    }
  }

  Future<int> _remove(Object target) async {
    // Only when a body waits to be stored: with nothing to wait for, the
    // removal starts in the turn of the call.
    if (_commitsWait) {
      // All of them: a URL removes the entries stored under other keys too.
      // A close that comes meanwhile waits for them, and then for this.
      await _afterCommits('remove');
    }
    final key = keyFor(target);
    final url = switch (target) {
      Uri() => target,
      http.BaseRequest() => target.url,
      String() => parseRequestUrl(target),
      _ => null,
    };
    _negative.remove(key);
    // The responses that are not stored yet, of the key and, for a URL, of
    // the other keys that it was downloaded under (with a cacheKey): one
    // pass of the lock for all of them.
    final ofKey = _supersede(key);
    final ofUrl = url != null && _supersedeUrl(url);
    await _afterSuperseding(ofKey || ofUrl);
    var removed = await _removeKey(
      key,
      CacheChangeType.invalidated,
      superseded: true,
    );
    if (url != null) {
      // The entries stored under another key.
      final text = url.toString();
      final normalized = normalizeUrl(url);
      removed += (await _removeMatching((entry) {
        if (entry.url == text || entry.key == normalized) return true;
        // Stored under the key of its own URL, which is not [normalized].
        if (entry.url == entry.key) return false;
        try {
          return normalizeUrl(Uri.parse(entry.url)) == normalized;
        } on FormatException {
          return false;
        }
      }, emitEach: true)).length;
    }
    return removed;
  }

  /// Removes every entry for which [test] returns true. Returns how many
  /// this call removed: an entry that another removal removes at the same
  /// time counts in one of them only (see [remove]), and with
  /// [forSignOut], what it removes again of what an earlier call with
  /// [forSignOut] left does not count (see below). A [close] that comes
  /// meanwhile, also right after the call in the same turn, waits for it
  /// (see [close]).
  ///
  /// It leaves out, and does not give [test], a stored response that a
  /// sign-out could not remove: such a response is not returned, and its
  /// removal is tried again at the next [flush] (see [clearAuthorized]).
  /// With [forSignOut], it gives [test] those that an earlier call with
  /// [forSignOut] could not remove (see below).
  ///
  /// The entries are tested a slice at a time, returning to the event loop
  /// between slices. What is stored while the call runs can be removed too:
  /// without [forSignOut], an entry that [test] matches, and in either case
  /// whatever takes the place of an entry that the call is removing. (When the
  /// store cannot read what is there now, it goes unread, and [onError] gets
  /// that.)
  ///
  /// With [forSignOut], the removal is part of a sign-out: that of the data
  /// that a layer over the cache stored itself for the user who signs out,
  /// after [clearAuthorized] (as `NetImage.clearAuthorized` removes the images
  /// that `NetImage.put` stored). It is no sign-out alone: call
  /// [clearAuthorized] or `NetImage.clearAuthorized` first.
  ///
  /// Before it removes anything, the cache has a store that marks removals on
  /// its storage (a `DiskStore`) write the mark of a removal of all
  /// ([CacheClearScope.all]), and the removal is written before this returns. A
  /// [put] called before the call stores nothing that [test] matches, also when
  /// it ends after the call returned or after a [clear], and neither does an
  /// authorized request that began before the call (but in a [shared] cache,
  /// which marks no response): its callers get their response, except one that
  /// [clearAuthorized] would end too, whatever [test] matches
  /// ([NetCacheCancelledException]), and a reader that had fallen behind the
  /// others and would have read the rest from the store, which gets an error.
  /// The response of another request that began
  /// before it is removed when it is stored while the call removes what [test]
  /// matches, but not when it is stored later, while the call writes the store
  /// at its end or after it returned. The mark goes once the removal is written
  /// and nothing of it was left. When the removal cannot end ([close] did not
  /// wait longer for it), or the store cannot list, read or remove what [test]
  /// is to be given, [onError] gets a [NetCacheStoreException] with
  /// [NetCacheStoreException.incompleteClear] set to [CacheClearScope.all],
  /// once for the call, and the mark stays until a [clear] worked: if the app
  /// ends before, the next start of the store empties it (the responses of
  /// other users and requests too: the cache downloads them again). When a
  /// `DiskStore` cannot delete the files of an entry that the call removed
  /// (marked authorized or not), [onError] gets such an error at the end of the
  /// call (unless a sign-out before it left something, or another one runs: the
  /// mark then stays), and the store deletes them when it opens next. A file
  /// that `getFile` returned for an entry that the call removes stays until it
  /// is released, as with [remove] (but for that of an authorized request,
  /// which [clearAuthorized] deleted): release the files of the user who signs
  /// out. A stored response that [test] matches is not returned while the call
  /// runs (but for such a response of a request, stored while the call writes
  /// the store at its end), nor after it when it left something (on the web: in
  /// this tab), unless the cache stored in its place a response whose request
  /// or [put] began after the call started (that of the next user, for the same
  /// request; one stored under the id of an entry that the call is removing
  /// waits for that removal, and is neither removed nor counted): the cache
  /// keeps [test], and the removal with it is tried again at the next [flush],
  /// [clearAuthorized], call with [forSignOut] and [close], until one leaves
  /// nothing that [test] matches, or a [clear] works. [test] is called at each
  /// read of the cache while the call runs and while the cache keeps it, and
  /// for the response of each authorized request that began before the call:
  /// keep it quick and free of side effects (one that throws counts as
  /// matching; when it throws during the call, the caller gets that error, and
  /// the cache keeps [test] as when the call left something). What is still
  /// left at a [flush], [clearAuthorized] or [close] is told to [onError] as
  /// such an error again. When the mark cannot be written and [test] matched an
  /// entry, [onError] gets such an error too, and the removal goes on: if the
  /// app ends before it is written, the next start may find what it removed. An
  /// `IndexedDbStore` marks nothing: it keeps what such a removal did not
  /// remove (call this again then); one that works in memory (see
  /// `IndexedDbStore.beforeClear`) empties its database before the removal and
  /// tells the stores of the other tabs a clear of all, as a [clear] does, so
  /// that those tabs empty their caches too.
  Future<int> removeWhere(
    bool Function(CacheEntry entry) test, {
    bool forSignOut = false,
  }) async {
    _checkOpen();
    final removal = _startRemoval();
    final signOut = forSignOut ? _signOutStarts(_SignOutStep.matching) : null;
    try {
      if (forSignOut) return await _removeWhereForSignOut(test);
      return await _removeWhere(test);
    } finally {
      signOut?.returns(this, _SignOutStep.matching);
      _endRemoval(removal);
    }
  }

  /// [removeWhere] with `forSignOut`.
  Future<int> _removeWhereForSignOut(
    bool Function(CacheEntry entry) test,
  ) async {
    _signOutRemovals++;
    // Kept from the start, also while the call waits for the lock, so
    // that what it is for is not returned meanwhile either; it goes at
    // the end when nothing was left (see _signOutTests).
    final kept = _SignOutTest(test, ++_signOutTestsKept)..running = true;
    _signOutTests.add(kept);
    _nextSignOutTest = (_nextSignOutTest..test = kept).next =
        _SignOutTestPlace();
    final int removed;
    try {
      (NetCacheStoreException, StackTrace)? before;
      // What the earlier ones could not remove, first: told with this
      // one.
      final again = _SignOutRemoval();
      final failures = _SignOutRemoval();
      var threw = false;
      try {
        // Under the lock, as before the removals of a sign-out.
        before = await _writeLock.run(() => _beforeClear(CacheClearScope.all));
        kept
          ..marked = before == null
          ..markTried = true;
        await _removeForSignOutAgain(again);
        var count = await _removeWhere(test, failures: failures, kept: kept);
        // What a write that began before the call stored once the store
        // listed the entries: until none is left, so that the test goes
        // (below) with none of them stored.
        do {
          count += await _removeStoredMeanwhile([kept], failures);
          // And what such a write stores once it waited for the removal
          // of its id (see _idLockedCommits).
          await _waitForIdLockedCommits();
        } while (kept.storedMeanwhile.isNotEmpty &&
            !failures.cut &&
            !_storeClosing);
        removed = count;
      } on Object {
        // [test] threw: the caller gets it, and the mark stays. The test
        // stays too, and matches what it throws for (see
        // _SignOutTest.matches).
        threw = true;
        _signOutRemovalLeft = true;
        // A failure to mark is told as when [test] matched (one that
        // throws counts as matching).
        if (before case (final error, final stack)?
            when !failures.cut &&
                !_storeClosing &&
                !_signOutRemovalToldAtClose) {
          _reportError(error, stack);
        }
        rethrow;
      } finally {
        _endSignOutTest(kept, left: failures.any || threw);
      }
      // Written before this returns, as the removal of a sign-out.
      if (!_storeClosing) {
        await _guardStore(_store.flush, null, 'write the cache');
      }
      _tellSignOutRemoval(failures..add(again), before);
    } finally {
      _signOutRemovals--;
    }
    await _clearsMayBeDone();
    return removed;
  }

  /// Tells [onError], once, what a [removeWhere] with `forSignOut` left,
  /// with the failure to mark it ([before]), and notes that the mark
  /// stays. Not once the store closes: [close] told that it did not wait
  /// longer for the removal, and kept the mark.
  void _tellSignOutRemoval(
    _SignOutRemoval failures,
    (NetCacheStoreException, StackTrace)? before,
  ) {
    if (failures.cut || _storeClosing || _signOutRemovalToldAtClose) return;
    if (!failures.any) {
      // Not when [test] matched nothing: the mark was for nothing.
      if (before case (final error, final stack)? when failures.matched > 0) {
        _reportError(error, stack);
      }
      return;
    }
    _signOutRemovalLeft = true;
    // (See _signOutTests.)
    const kept =
        'what the removal was for is not returned while the app runs, '
        'unless the cache stores in its place the response of a request or a '
        'put that starts after the removal, and the removal is '
        'tried again at the next flush, sign-out (clearAuthorized, '
        'removeWhere with forSignOut) and close';
    final then = before == null
        ? '$kept; the mark of the removal stays until a clear of the cache '
              'works: a store that marks removals empties itself when it is '
              'opened next'
        : '$kept; the store failed before the removal, so that its mark '
              'may not be written: the store may return them when it is '
              'opened next (call removeWhere again then, or clear the cache)';
    _reportError(
      NetCacheStoreException.incompleteClear(
        'At a removal for a sign-out (removeWhere with forSignOut), '
        '${failures.what}; $then',
        CacheClearScope.all,
        failures.firstError,
      ),
      failures.firstStack ?? StackTrace.current,
    );
  }

  /// Ends the removal for a sign-out with [test]: [test] stays in
  /// [_signOutTests] when the removal [left] something, and goes
  /// otherwise. Not back once a [clear] forgot it meanwhile: what was
  /// stored before the clear is gone, and what the cache stored since
  /// is in its place.
  void _endSignOutTest(_SignOutTest test, {required bool left}) {
    test.running = false;
    if (left) {
      _signOutRemovalLeft = true;
      return;
    }
    if (_signOutTests.remove(test)) _letGo(test);
    if (_signOutTests.isEmpty) _storedAt.clear();
  }

  /// Keeps a test that matches every entry in [_signOutTests]: for the
  /// removal of all after a clear in another tab, which could not list or
  /// remove all that the store keeps (see [_removeAllListed]). No mark of
  /// that removal is written.
  void _keepClearAll() {
    _signOutRemovalLeft = true;
    _signOutTests.add(
      _SignOutTest((_) => true, ++_signOutTestsKept, elsewhere: true),
    );
  }

  /// The removals that kept [tests], for a report: what they could not
  /// remove is what the report is about.
  static String _keptBy(Iterable<_SignOutTest> tests) {
    final own = tests.any((test) => !test.elsewhere);
    final elsewhere = tests.any((test) => test.elsewhere);
    if (own && elsewhere) {
      return 'a removal for a sign-out (removeWhere with forSignOut) and the '
          'removal after a clear in another tab';
    }
    if (elsewhere) return 'the removal after a clear in another tab';
    return 'a removal for a sign-out (removeWhere with forSignOut)';
  }

  /// [what], a report at [close] of what [tests] match, with what it
  /// says of the next start of the store: a store that marks removals
  /// empties itself when the mark of one of them was written (also when
  /// there is none: a clear forgot them once it worked), or may still be
  /// written (a removal that runs, and had not tried to write it).
  static String _whenOpenedNext(String what, Iterable<_SignOutTest> tests) {
    if (tests.isEmpty || tests.any((test) => test.marked)) {
      return '$what: a store that marks removals empties itself when it is '
          'opened next';
    }
    if (tests.any(
      (test) => test.running && !test.markTried && !test.elsewhere,
    )) {
      return '$what, and the mark of the removal was not written yet: a '
          'store that marks removals empties itself when it is opened next '
          'if it writes that mark before it closes, else it may return them '
          '(clear the cache then)';
    }
    final mark = tests.any((test) => test.elsewhere)
        ? 'no mark of the removal was written'
        : 'the mark of the removal may not be written (the store failed '
              'before the removal)';
    return '$what, and $mark: the store may return them when it is opened '
        'next (clear the cache then)';
  }

  /// Removes again what the tests in [_signOutTests] match (see
  /// [_isSignOutLeftover]), as a [removeWhere] with `forSignOut` removes,
  /// and notes the failures in [failures]. Then drops each test that
  /// matched nothing that could not be removed: none when the store could
  /// not list or read the entries, or closed meanwhile. Not the tests of
  /// the removals that still run (their calls tell what they leave), and
  /// a test kept meanwhile stays.
  Future<void> _removeForSignOutAgain(_SignOutRemoval failures) async {
    if (_signOutTests.isEmpty || _storeClosing) return;
    final tests = [
      for (final test in _signOutTests)
        if (!test.running) test,
    ];
    if (tests.isEmpty) return;
    final left = <_SignOutTest>{};
    var unread = false;
    final listedAt = _entryRemovals;
    final ids = await failures.attempt(
      () => _store.findIds((_) => true),
      const <String>[],
      closing: () => _storeClosing,
      listing: true,
    );
    final watch = Stopwatch()..start();
    for (final id in ids) {
      if (_storeClosing) {
        failures.cut = true;
        break;
      }
      if (watch.elapsedMicroseconds > 500) {
        await yieldSlice(watch);
        watch.reset();
        if (_storeClosing) {
          failures.cut = true;
          break;
        }
      }
      final failed = failures.failed;
      final entry = await failures.attempt(
        () => _store.get(id),
        null,
        closing: () => _storeClosing,
        id: id,
      );
      if (failures.failed > failed) unread = true;
      // Once a clear that worked (or another retry) let them go: what is
      // stored since is of the next user.
      if (tests.every((test) => test.gone)) return;
      if (entry == null) continue;
      final storedAt = _storedAt[entry.id] ?? 0;
      final matching = [
        for (final test in tests)
          if (!test.gone && storedAt < test.number && test.matches(entry)) test,
      ];
      if (matching.isEmpty) continue;
      failures.matched++;
      await _removeIfStill(
        entry.id,
        entry.key,
        listedAt,
        (now) => tests.any(
          (test) =>
              !test.gone &&
              (_storedAt[now.id] ?? 0) < test.number &&
              test.matches(now),
        ),
        failures: failures,
      );
      if (failures.failed > failed) left.addAll(matching);
    }
    endSlice(watch);
    if (failures.unlisted || failures.cut || unread || _storeClosing) return;
    // And what writes that began before the tests were kept stored since
    // (see _removeStoredMeanwhile), until none is left: the tests go
    // below, in the same turn as the last look.
    do {
      await _removeStoredMeanwhile(tests, failures, left: left);
      await _waitForIdLockedCommits();
    } while (tests.any((test) => test.storedMeanwhile.isNotEmpty) &&
        !failures.cut &&
        !_storeClosing);
    if (failures.cut || _storeClosing) return;
    _signOutTests.removeWhere((test) {
      if (!tests.contains(test) || left.contains(test)) return false;
      _letGo(test);
      return true;
    });
    if (_signOutTests.isEmpty) _storedAt.clear();
  }

  /// Removes, as a removal for a sign-out with [tests] removes, what
  /// writes (requests and puts) that began before those tests were kept
  /// stored while they were (see [_SignOutTest.storedMeanwhile]): the
  /// listing of the store that the removal went through could not include
  /// them, and the tests hide them only while they are kept. Not one that
  /// a write that began later stored again in its place (see [_storedAt]).
  /// Adds to [left] the tests of what it could not read or remove, and
  /// notes the failures in [failures]. Returns how many it removed.
  Future<int> _removeStoredMeanwhile(
    Iterable<_SignOutTest> tests,
    _SignOutRemoval failures, {
    Set<_SignOutTest>? left,
  }) async {
    final pending = <String, List<_SignOutTest>>{};
    for (final test in tests) {
      for (final id in test.storedMeanwhile) {
        (pending[id] ??= []).add(test);
      }
      test.storedMeanwhile.clear();
    }
    var removed = 0;
    final watch = Stopwatch()..start();
    for (final MapEntry(key: id, value: of) in pending.entries) {
      if (_storeClosing) {
        failures.cut = true;
        break;
      }
      if (watch.elapsedMicroseconds > 500) {
        await yieldSlice(watch);
        watch.reset();
        if (_storeClosing) {
          failures.cut = true;
          break;
        }
      }
      final listedAt = _entryRemovals;
      final failed = failures.failed;
      final entry = await failures.attempt(
        () => _store.get(id),
        null,
        closing: () => _storeClosing,
        id: id,
      );
      if (failures.failed > failed) left?.addAll(of);
      if (entry == null ||
          _isLeftoverId(entry.id, authorized: entry.authorized)) {
        continue;
      }
      final storedAt = _storedAt[entry.id] ?? 0;
      final matching = [
        for (final test in of)
          // Not once a clear that worked let it go (see _SignOutTest.gone).
          if (!test.gone && storedAt < test.number && test.matches(entry)) test,
      ];
      if (matching.isEmpty) continue;
      failures.matched++;
      if (await _removeIfStill(
        entry.id,
        entry.key,
        listedAt,
        (now) =>
            !_isLeftoverId(now.id, authorized: now.authorized) &&
            of.any(
              (test) =>
                  !test.gone &&
                  (_storedAt[now.id] ?? 0) < test.number &&
                  test.matches(now),
            ),
        failures: failures,
      )) {
        removed++;
      }
      if (failures.failed > failed) left?.addAll(matching);
    }
    endSlice(watch);
    return removed;
  }

  /// [_removeForSignOutAgain] at a [flush] or a [clearAuthorized], or
  /// when the cache closes ([closing]): what is still left is told to
  /// [onError].
  Future<void> _removeSignOutLeftoversAgain({required bool closing}) async {
    // Not at a flush or a sign-out that runs once [close] began: close
    // tries once more within its limit, or told that it did not wait
    // longer for the removals.
    if (!closing && _closing.isCompleted) return;
    // (The tests that the removal is about.)
    final tests = [
      for (final test in _signOutTests)
        if (!test.running) test,
    ];
    final failures = _SignOutRemoval();
    await _removeForSignOutAgain(failures);
    if (!failures.any || failures.cut || _storeClosing) return;
    // Nor when close began meanwhile (it tries once more), or told that
    // it did not wait longer for this.
    if (!closing && _closing.isCompleted) return;
    if (_signOutTestsToldAtClose) return;
    final then = closing
        ? _whenOpenedNext('before the cache closed', tests)
        : 'what those removals were for is not returned while the app runs, '
              'and the removal is tried again at the next flush, sign-out '
              '(clearAuthorized, removeWhere with forSignOut) and close';
    _reportError(
      NetCacheStoreException.incompleteClear(
        'Removing again what ${_keptBy(tests)} could not remove, '
        '${failures.what}; $then',
        CacheClearScope.all,
        failures.firstError,
      ),
      failures.firstStack ?? StackTrace.current,
    );
  }

  /// [removeWhere]; with [failures], for a sign-out: the failures of the
  /// store are noted there instead of going to [onError].
  Future<int> _removeWhere(
    bool Function(CacheEntry entry) test, {
    _SignOutRemoval? failures,
    _SignOutTest? kept,
  }) async {
    Future<T> guarded<T>(
      Future<T> Function() operation,
      T fallback,
      String action, {
      bool listing = false,
      String? id,
    }) {
      if (failures == null) return _guardStore(operation, fallback, action);
      return failures.attempt(
        operation,
        fallback,
        closing: () => _storeClosing,
        listing: listing,
        id: id,
      );
    }

    // A close that comes meanwhile waits for these, and then for this.
    if (!await _afterCommits('removeWhere')) {
      // None of the responses that it did not wait for is stored: [test]
      // cannot be asked about them.
      _cacheGeneration++;
      await _afterSuperseding(true);
    }
    final listedAt = _entryRemovals;
    final ids = await guarded(
      () => _store.findIds((_) => true),
      const <String>[],
      'read the cache',
      listing: true,
    );
    var removed = 0;
    final watch = Stopwatch()..start();
    for (final id in ids) {
      // Not once the store closes (a close that did not wait longer).
      if (_storeClosing) {
        failures?.cut = true;
        break;
      }
      if (watch.elapsedMicroseconds > 500) {
        await yieldSlice(watch);
        watch.reset();
        if (_storeClosing) {
          failures?.cut = true;
          break;
        }
      }
      final entry = await guarded(
        () => _store.get(id),
        null,
        'read the cache',
        id: id,
      );
      // For a removal for a sign-out whose test is [kept]: not once a
      // clear that worked let it go, which removed all that it was for;
      // what is stored since is of the next user (see _SignOutTest.gone).
      if (kept != null && kept.gone) break;
      // Not one that a sign-out could not remove: it is not returned, and
      // its removal is tried again at the next flush (see _leftovers). For
      // a sign-out, one that an earlier removal for a sign-out could not
      // remove is tested too (see _signOutTests).
      if (entry == null ||
          (failures == null
              ? _isLeftover(entry)
              : _isLeftoverId(entry.id, authorized: entry.authorized)) ||
          // For a removal for a sign-out whose test is [kept]: not a
          // response that a request or a put that began after the call
          // stored (that of the next user; see _storedAt).
          (kept != null && (_storedAt[entry.id] ?? 0) >= kept.number) ||
          !test(entry)) {
        continue;
      }
      failures?.matched++;
      final bool gone;
      if (kept == null) {
        gone = await _removeEntry(
          entry.id,
          entry.key,
          listedAt,
          emit: true,
          failures: failures,
          goes: test,
        );
      } else {
        gone = await _removeIfStill(
          entry.id,
          entry.key,
          listedAt,
          (now) =>
              !kept.gone &&
              !_isLeftoverId(now.id, authorized: now.authorized) &&
              (_storedAt[now.id] ?? 0) < kept.number &&
              test(now),
          failures: failures,
        );
      }
      if (gone) removed++;
    }
    endSlice(watch);
    return removed;
  }

  /// Removes the entries for which [test] returns true, and returns their
  /// keys (one per entry).
  Future<List<String>> _removeMatching(
    bool Function(EntrySummary entry) test, {
    required bool emitEach,
  }) async {
    final keys = <String, String>{};
    final listedAt = _entryRemovals;
    final goes = _storedUntilNow();
    final ids = await _guardStore(
      () => _store.findIds((entry) {
        // Not one that a sign-out could not remove (see removeWhere).
        if (_isLeftoverId(entry.id, authorized: entry.authorized) ||
            !test(entry)) {
          return false;
        }
        keys[entry.id] = entry.key;
        return true;
      }),
      const <String>[],
      'read the cache',
    );
    final removed = <String>[];
    for (final id in ids) {
      if (_storeClosing) break;
      final key = keys[id]!;
      if (await _removeEntry(id, key, listedAt, emit: emitEach, goes: goes)) {
        removed.add(key);
      }
    }
    return removed;
  }

  /// Removes the entry with [id] and [key], listed when [_entryRemovals]
  /// was [listedAt] ([goes]: see [_removeOnce]), and returns whether this
  /// removed it. Throws what [goes] throws: that is no failure of the store.
  Future<bool> _removeEntry(
    String id,
    String key,
    int listedAt, {
    required bool emit,
    _SignOutRemoval? failures,
    bool Function(CacheEntry now)? goes,
  }) async {
    (Object, StackTrace)? thrown;
    bool stillGoes(CacheEntry now) {
      try {
        return goes!(now);
      } on Object catch (error, stack) {
        thrown = (error, stack);
        return false;
      }
    }

    Future<bool> remove() =>
        _removeOnce(id, listedAt, goes: goes == null ? null : stillGoes);
    final removed = failures == null
        ? await _guardStore(remove, false, 'update the cache')
        : await failures.attempt(
            remove,
            false,
            closing: () => _storeClosing,
            id: id,
          );
    if (thrown case (final error, final stack)?) {
      Error.throwWithStackTrace(error, stack);
    }
    _negative.remove(key);
    if (removed && emit) {
      _emit(CacheChange(key: key, type: CacheChangeType.invalidated));
    }
    return removed;
  }

  /// Notes that a [remove] or a [removeWhere] runs (see
  /// [_removalsInProgress]): in the turn of the call, so that a [close]
  /// that follows it in the same turn waits for it.
  Completer<void> _startRemoval() {
    final removal = Completer<void>();
    _removalsInProgress.add(removal.future);
    _countingRemovals++;
    return removal;
  }

  void _endRemoval(Completer<void> removal) {
    _removalsInProgress.remove(removal.future);
    removal.complete();
    _endCountingRemoval();
  }

  void _endCountingRemoval() {
    if (--_countingRemovals > 0) return;
    _removedAt.clear();
    _madeAt.clear();
  }

  /// Removes the entry with [id] from the store, for a removal that
  /// listed it when [_entryRemovals] was [listedAt], and returns whether
  /// this removed it: not when another removal did since then (this waits
  /// for one that is at it), so that removals at the same time count each
  /// entry once. Throws what the store throws, and a [StateError] once the
  /// store closes.
  ///
  /// Another response may have been stored under the id while the other
  /// removal was at it, or since: with [goes], what is stored now is removed
  /// too when [goes] (which does not throw) tells so. When the store cannot
  /// tell what it is, it is removed as well, and [onError] gets that.
  Future<bool> _removeOnce(
    String id,
    int listedAt, {
    bool Function(CacheEntry now)? goes,
  }) async {
    for (;;) {
      var other = _removingIds[id];
      while (other != null) {
        await other;
        other = _removingIds[id];
      }
      if ((_removedAt[id] ?? -1) < listedAt) break;
      if (goes == null) return false;
      if (_storeClosing) throw StateError('The store is closed.');
      try {
        final now = await _storedNow(id);
        // Another removal began meanwhile.
        if (_removingIds.containsKey(id)) continue;
        if (now == null || !goes(now)) return false;
      } on Object catch (error, stack) {
        if (_removingIds.containsKey(id)) continue;
        if (!_storeClosing) {
          _reportError(
            NetCacheStoreException(
              'Could not read what is stored now for a response that is being '
              'removed: it is removed unread',
              error,
            ),
            stack,
          );
        }
      }
      break;
    }
    if (_storeClosing) throw StateError('The store is closed.');
    final removal = _store.remove(id);
    final ended = removal.then<void>((_) {}, onError: (Object _) {});
    _removingIds[id] = ended;
    try {
      await removal;
    } finally {
      if (identical(_removingIds[id], ended)) _removingIds.remove(id)?.ignore();
    }
    if (_countingRemovals > 0) _removedAt[id] = _entryRemovals++;
    return true;
  }

  /// What the store holds under [id]. Throws when it cannot tell, also when it
  /// does not answer for 5 seconds; then it is not asked until it did.
  Future<CacheEntry?> _storedNow(String id) async {
    if (_readUnanswered) throw TimeoutException('The store does not answer.');
    final read = _store.get(id);
    return read.timeout(
      const Duration(seconds: 5),
      onTimeout: () {
        _readUnanswered = true;
        read.whenComplete(() => _readUnanswered = false).ignore();
        throw TimeoutException('The store does not answer.');
      },
    );
  }

  /// See [_storedNow].
  bool _readUnanswered = false;

  /// Runs [action] once no other one for [id] runs (see [_idLocks]).
  Future<T> _withIdLock<T>(String id, Future<T> Function() action) async {
    for (var other = _idLocks[id]; other != null; other = _idLocks[id]) {
      await other;
    }
    final done = Completer<void>();
    _idLocks[id] = done.future;
    try {
      return await action();
    } finally {
      unawaited(_idLocks.remove(id));
      done.complete();
    }
  }

  /// [_withIdLock], for a commit (see [_idLockedCommits]).
  Future<T> _commitUnderIdLock<T>(String id, Future<T> Function() action) {
    final commit = _withIdLock(id, action);
    final ended = commit.then<void>((_) {}, onError: (Object _) {});
    _idLockedCommits.add(ended);
    unawaited(ended.whenComplete(() => _idLockedCommits.remove(ended)));
    return commit;
  }

  /// Waits for the commits under an id lock in progress now (see
  /// [_idLockedCommits]). (None while the lock of the writes is held:
  /// a commit takes an id lock under it.)
  Future<void> _waitForIdLockedCommits() async {
    if (_idLockedCommits.isEmpty) return;
    await Future.wait(_idLockedCommits.toList());
  }

  /// [_removeEntry], for a removal for a sign-out that read the entry with
  /// [id] and is to remove it: once no commit for that id runs, and only
  /// when what the store holds under it then still passes [check]. A
  /// commit of a write that began after the call (that of the next user)
  /// may have stored in its place since the entry was read: that one is
  /// neither removed nor counted, and a commit that comes while this
  /// removes waits for it. When the store cannot be read again, the entry
  /// is removed as it was read.
  Future<bool> _removeIfStill(
    String id,
    String key,
    int listedAt,
    bool Function(CacheEntry entry) check, {
    _SignOutRemoval? failures,
  }) {
    return _withIdLock(id, () async {
      var read = true;
      CacheEntry? now;
      try {
        now = await _store.get(id);
      } on Object {
        read = false;
      }
      if (read && (now == null || !check(now))) return false;
      return _removeEntry(
        id,
        key,
        listedAt,
        emit: true,
        failures: failures,
        goes: check,
      );
    });
  }

  /// Removes the responses stored from authorized requests (see
  /// [isAuthorized]). Returns how many entries it removed (not one that
  /// the store could not remove: see below, nor one that a [remove] or a
  /// [removeWhere] removed at the same time), with the responses of
  /// authorized requests that were read and are not stored yet (see
  /// [clearAuthorizedKeys]). [updates]
  /// receives one [CacheChangeType.cleared] change with
  /// [CacheClearScope.authorized].
  ///
  /// Call it when the user signs out or switches accounts, so that a
  /// response for the previous user is not returned for the same URL (a
  /// server that sends `Vary: Authorization` keeps them apart on its own,
  /// but many do not). Authorized requests still in progress do not store
  /// their responses. And no request still in progress, authorized or not,
  /// returns anything of the store after the call, or is sent any more: one
  /// that waited for the store, for its [HeadersBuilder], for a connection,
  /// for a retry, for the body of another request for the same response, or
  /// for the server to confirm its stored response throws
  /// [NetCacheCancelledException], and can be made again for the user who is
  /// signed in by then. What the server itself answers to a request that was
  /// sent before the call is still returned, but for the rest of a large body
  /// that was not read for 2 seconds or more: it can end with that exception
  /// when it is read on, since the cache would have to ask for the rest. (A
  /// request that writes at the server, such as a PUT, is sent all the same,
  /// and requests in a [shared] cache go on, but for the authorized ones.)
  /// Remove the credentials before the call, and save those of the next user
  /// and start their requests when it has returned. Call it as well when the
  /// app starts and no user is signed in, as the app can end during a sign-out
  /// (see Signing out in the README). A response of an authorized request that
  /// is stored while the call runs can be removed too, and so can any response
  /// that takes the place of one that the call is removing. (When the store
  /// cannot read what is there now, it goes unread, and [onError] gets that.)
  /// A request made with this cache during the call waits for the removal
  /// before it reads the store, for [responseTimeout] + [idleTimeout] at
  /// most; after that time, it reads nothing of the store and goes to the
  /// network. [peek], [contains], [entries] and [storedHeaders] (of an entry
  /// that holds only some of the headers) wait in the same way, and find
  /// nothing after that time.
  ///
  /// A body of such a request that is being downloaded, or that was read
  /// and is not stored yet, is no longer written from this call on, and
  /// what was written of it (a temporary file of a `DiskStore`) is deleted
  /// before this returns. Its readers get the rest of the body all the
  /// same, except one that fell behind the others and would have read the
  /// rest from the store: it fails. A file that a reader is still reading
  /// stays until the reader has read it, or let go of it (with a response
  /// whose body is never read and that the app still holds: until the
  /// store is opened next; closing the cache does not delete that file). A
  /// read whose stream was cancelled closes the file a moment later, later
  /// on Windows: this call, [flush] and [close] wait for that, 1 second at
  /// most. They do not wait for the read of an encrypted body that still waits
  /// for a file slot of a `DiskStore` (all `maxOpenFiles` in use): its file
  /// goes once that read has one, or as the store closes (on Windows, when the
  /// store is opened next). The files that `NetCacheFiles.getFile` returned for
  /// such requests are deleted, also a stored file that it protects, and a
  /// `getFile` of such a request in progress throws
  /// [NetCacheCancelledException] (see `getFile`). A response that starts to
  /// arrive after the call is not written at all: its [CacheInfo.isStored]
  /// is false, with [NotStoredReason.authorized]. If a store does not end
  /// the write of a body within [responseTimeout] + [idleTimeout], this goes
  /// on without it: the temporary file is then deleted when that write ends,
  /// or when the store is opened next. A [close] that comes meanwhile ends
  /// this wait at once, and waits for that write itself before it closes the
  /// store.
  ///
  /// First, it lets the store remove what it keeps that the removal of
  /// entries does not reach (`CacheStore.beforeClear`): a `DiskStore` that
  /// could not open its directory, or an `IndexedDbStore` that could not
  /// open its database, deletes there what earlier runs stored; a
  /// `DiskStore` that uses its directory deletes again the files of the
  /// parts of interrupted downloads that an earlier version kept there and
  /// that it could not delete when it opened (of any request); an
  /// `IndexedDbStore` that uses its database reads its index again, so that
  /// the call also removes what the other tabs of the site stored since, and
  /// tells the other open tabs, whose caches sign out as well (see On the web
  /// in the README).
  /// When that fails, [onError] gets a [NetCacheStoreException] with
  /// [NetCacheStoreException.incompleteClear], and the call goes on and
  /// returns (see "A sign-out while the store works in memory" in the
  /// README).
  ///
  /// When the store cannot remove some of these responses (a store of
  /// your own whose `remove` throws, or an `IndexedDbStore` whose database
  /// refuses), or cannot list them, the call does not throw either: those
  /// responses are not returned while the app runs (on the web: in this
  /// tab); their removal is tried again at the next
  /// [flush], call of this method, [clear] and [close]; and [onError] gets
  /// one [NetCacheStoreException] with
  /// [NetCacheStoreException.incompleteClear], with their number (the
  /// same error as a failure of `CacheStore.beforeClear` in the call, when
  /// there is one). Each [flush] and [close] at which some are still there
  /// tells it again ([close], also when it did not wait longer than its 5
  /// seconds for their removal, or when more than 1,000 could not be
  /// removed at once and no [clear] worked since), and [entries],
  /// [removeWhere] and [remove] leave them out ([count] and [totalBytes]
  /// do not). A response that the
  /// cache stores for the same request (for the next user), or a [put] for
  /// its key, takes the place of one of them. When they cannot be listed,
  /// no stored response of an authorized request is returned, nor what a
  /// [put] stored in place of one of them (it keeps the mark, see [put]),
  /// until a removal of all of them worked; when more than 1,000 cannot be
  /// removed at once, until a [clear] worked (the cache then removes the
  /// stored responses of authorized requests at each [flush]). Meanwhile,
  /// [entries], [removeWhere] and [remove] leave out every stored response
  /// of an authorized request.
  ///
  /// Before it returns, it has the store write what is pending
  /// (`CacheStore.flush`): a `DiskStore` writes its index, syncs it to
  /// the device (see the README for the limits after a power loss), and
  /// waits for the files of the removed entries to be deleted, so that an
  /// app that ends right afterwards does not find those responses at its
  /// next start. Body files that a `DiskStore` cannot delete then give
  /// [onError] one [NetCacheStoreException] with
  /// [NetCacheStoreException.incompleteClear], with their number (see
  /// `CacheStore.clearsDone`): no entry names them, and the store deletes
  /// them when it opens next. When the flush fails (a full disk, or a
  /// directory whose owner file cannot be read, for example), the error
  /// goes to [onError] like other failures of the store, also when any
  /// other flush met the failure first: a `DiskStore` then writes its
  /// index anew before this returns, and the failure of that write is the
  /// one told. The responses are not returned while the app runs all the
  /// same. A `DiskStore` then still deletes, by their names, the files of
  /// those entries and the files of the versions that were
  /// replaced and not yet deleted (those that those entries replaced, and
  /// a response of an authorized request that another response replaced),
  /// unless these cannot be deleted either. In that case (neither the
  /// index written nor the files deleted), the store writes its index at
  /// its next flush: it starts one by itself (after its `flushDelay`,
  /// then at intervals that double, of 1 second at least and 60 seconds
  /// at most, then when the store changes next), and [flush], another
  /// call of this method and [close] start one at once (a [close] flushes
  /// once, and once more when the index file fails during that flush;
  /// when it fails during the second one too, the store closes without
  /// its index written). An app that ends before one of them worked
  /// finds them at its next start, unless the store marked the removal:
  /// a `DiskStore` writes a file `pending-clear` in its directory before
  /// it, and deletes it once the removal is written and synced and the
  /// files of the parts that it removed are deleted; a start that finds
  /// it removes the responses of authorized requests (all of them after
  /// a [clear]) again before the store returns anything. When the store
  /// cannot write it, [onError] gets a [NetCacheStoreException] with
  /// [NetCacheStoreException.incompleteClear] (see Signing out in the
  /// README, also for a power loss). No part of an interrupted download is
  /// kept or used (see [ResumeOptions]); one of such a request that a store
  /// still holds from an earlier version is removed too.
  ///
  /// Removes nothing in a [shared] cache, which stores only responses that
  /// may be returned to anyone: there, the call only has the requests made
  /// after it share no download with those made before, also in the other tabs
  /// of a site once they learnt of it (see `CacheStore.clearedElsewhere`), and
  /// ends the authorized requests that wait (not a `NetCacheFiles.getFile`
  /// whose body is arriving). [updates] receive their change all the same.
  Future<int> clearAuthorized() async {
    final (_, count) = await _clearAuthorized(_SignOutStep.authorized);
    return count;
  }

  /// Like [clearAuthorized], but returns the keys of the entries that it
  /// tried to remove (one per entry), those that the store could not
  /// remove included, for layers that keep their own data by key, such as
  /// decoded images. Not the keys of what an earlier call could not remove
  /// and that the store no longer lists (this call removes it if it can):
  /// the earlier call returned them. A response of an authorized request
  /// that was read and is not stored yet (see [flush]) counts as an entry:
  /// its key is returned, and it is not stored.
  ///
  /// Such a layer signs out in steps, each made as soon as the one before
  /// has returned: a [clear], if it empties the cache, this, and a
  /// [removeWhere] with `forSignOut` for the keys. Each of them ends the
  /// authorized requests that wait, also one that was made since the step
  /// before: start those of the next user when the last step has returned.
  /// (A request without credentials that was made since the first step goes
  /// on.)
  Future<List<String>> clearAuthorizedKeys() async =>
      (await _clearAuthorized(_SignOutStep.keys)).$1;

  /// What [clearAuthorizedKeys] does: returns the keys, and what
  /// [clearAuthorized] returns.
  Future<(List<String>, int)> _clearAuthorized(_SignOutStep step) async {
    _checkOpen();
    // The [clear] that this goes on from told of the sign-out already.
    final told = _SignOut.goesOn(this, step) != null;
    final signOut = _signOutStarts(step);
    _clearsRunning++;
    if (shared) {
      // It stores only what is for everyone: there is nothing to remove, but a
      // request made from now on shares no fetch with those made before.
      // The caches of the other tabs do the same.
      try {
        if (!told) {
          if (_store case final SignOutTellingStore store) {
            await _guardStore(store.tellSignOut, null, 'tell the other tabs');
          }
          _emit(_signedOutChange);
        }
      } finally {
        _clearEnds();
        signOut.returns(this, step);
      }
      return (const <String>[], 0);
    }
    _countingRemovals++;
    try {
      final (List<String>, int) result;
      try {
        result = await _clearAuthorizedRunning();
      } finally {
        _clearEnds();
        _endCountingRemoval();
      }
      await _clearsMayBeDone();
      return result;
    } finally {
      signOut.returns(this, step);
    }
  }

  /// What [updates] receive at a sign-out.
  static const _signedOutChange = CacheChange(
    key: null,
    type: CacheChangeType.cleared,
    scope: CacheClearScope.authorized,
  );

  /// [_clearAuthorized] while [_clearsRunning] counts it.
  Future<(List<String>, int)> _clearAuthorizedRunning() async {
    final (removed, count) = await _asRemoval(_removeForSignOut);
    _emit(_signedOutChange);
    // Written before this returns: an app that ends right after it does
    // not find, at its next start, a response of the user who signed out
    // (one whose files could not be deleted yet, or the version before of
    // an entry that was stored again and is not written yet). A failure
    // goes to onError, like that of flush: the keys are still returned,
    // for the layers that remove their own data by key.
    await _guardStore(_store.flush, null, 'write the cache');
    return (removed, count);
  }

  /// The removal of [_clearAuthorizedRunning], one of [_removals]; with
  /// [elsewhere], that of a sign-out that another store of the same
  /// storage started (see [_onClearedElsewhere]): the store is not asked
  /// to prepare it ([_beforeClear]), which would tell the other stores
  /// again.
  Future<(List<String>, int)> _removeForSignOut({
    bool elsewhere = false,
  }) async {
    _authorizedGeneration++;
    _negative.removeWhere((_, e) => e.authorized);
    // The responses of authorized requests that were read and are not
    // stored yet, noted now: once they are dropped, nothing tells of them.
    final notStored = [..._pendingAuthorized.keys];
    // The bodies of authorized requests that are being downloaded are no
    // longer written. No commit to wait for: the bodies of authorized
    // requests that arrived and are not stored yet are not stored (see
    // _signedOutSince), and the removal comes after those that are being
    // stored, under the lock.
    final left = _Leftovers();
    var count = 0;
    final removed = await _afterStoppingWrites(
      // The files that getFile returned for authorized requests, and those
      // it is writing for them, are deleted (see addClearStep).
      first: CacheClearScope.authorized,
      () async {
        final before = elsewhere
            ? null
            : await _beforeClear(CacheClearScope.authorized);
        final counted = <String>{};
        final tried = await _removeAuthorized(left, counted: counted);
        final removed = tried.values.toList();
        // The entries removed (not those that another removal removed at
        // the same time), and the responses not stored yet of the keys that
        // have none of them (one per key, as in the keys returned).
        final removedKeys = <String>{};
        for (final MapEntry(key: id, value: key) in tried.entries) {
          if (left.ids.containsKey(id)) continue;
          removedKeys.add(key);
          if (counted.contains(id)) count++;
        }
        count += notStored.where((key) => !removedKeys.contains(key)).length;
        // What is left replaces what earlier removals left: this one tried
        // those again, and all that the store still lists.
        _keepLeftovers(left);
        // One error for the call, with the failure before the removal.
        _tellLeftovers(left, closing: false, before: before);
        // And what removals for a sign-out could not remove, once more (in
        // an error of its own when some is still left).
        await _removeSignOutLeftoversAgain(closing: false);
        // And the responses of authorized requests that were read and
        // were not stored yet: they are not stored (see _signedOutSince),
        // and their callers have them all the same.
        return [
          ...removed,
          for (final key in notStored)
            if (!removed.contains(key)) key,
        ];
      },
    );
    return (removed, count);
  }

  /// Removes the stored responses of authorized requests, and the parts of
  /// their interrupted downloads, under the write lock: unless
  /// [onlyLeftovers], those that the store lists, then those that earlier
  /// removals left (see [_leftovers]) and that it did not list (it
  /// removed them meanwhile, or it is a store that no longer lists one
  /// whose removal failed). Returns the keys of the listed responses that
  /// it tried to remove, by their ids, also of those that the store could
  /// not remove: these, and the parts and the leftovers that it could not
  /// remove, are noted in [left], with the first failure, instead of going
  /// to [onError]. The ids of the listed ones that it removed, and that
  /// no other removal removed at the same time (see [_removeOnce]), go to
  /// [counted].
  Future<Map<String, String>> _removeAuthorized(
    _Leftovers left, {
    bool onlyLeftovers = false,
    Set<String>? counted,
  }) async {
    final tried = <String, String>{};
    final triedParts = <String>{};
    // Not after the store closed (a close that did not wait longer for
    // this): here, and before each call of the store below.
    if (_storeClosing) return tried;
    if (!onlyLeftovers) {
      List<CacheEntry> partials;
      try {
        partials = await _store.partialBodies();
      } on Object catch (error, stack) {
        if (!_failedRemoval(left, error, stack)) return tried;
        left.unlisted = true;
        partials = const [];
      }
      for (final partial in partials) {
        if (_storeClosing) return tried;
        if (partial.authorized && triedParts.add(partial.key)) {
          await _removeLeftoverPartial(partial.key, left);
        }
      }
      if (_storeClosing) return tried;
      final keys = <String, String>{};
      var ids = const <String>[];
      final listedAt = _entryRemovals;
      try {
        ids = await _store.findIds((entry) {
          if (!entry.authorized) return false;
          keys[entry.id] = entry.key;
          return true;
        });
      } on Object catch (error, stack) {
        if (!_failedRemoval(left, error, stack)) return tried;
        left.unlisted = true;
      }
      for (final id in ids) {
        if (_storeClosing) return tried;
        final key = keys[id]!;
        if (await _removeLeftover(id, key, left, listedAt: listedAt)) {
          counted?.add(id);
        }
        tried[id] = key;
      }
    }
    // Those that the store did not list: not counted, their keys not
    // returned (an earlier removal returned them).
    for (final MapEntry<String, String>(key: id, value: key)
        in _leftovers.entries.toList()) {
      if (tried.containsKey(id)) continue;
      if (_storeClosing) return tried;
      await _removeLeftover(id, key, left);
      if (left.ids.containsKey(id)) left.unlistedIds.add(id);
    }
    for (final key in _leftoverPartials.toList()) {
      if (triedParts.contains(key)) continue;
      if (_storeClosing) return tried;
      await _removeLeftoverPartial(key, left);
      if (left.partialKeys.contains(key)) left.unlistedPartialKeys.add(key);
    }
    return tried;
  }

  /// Notes the failure of a removal in [left], and returns true; after
  /// the store closed, only logs it, and returns false.
  bool _failedRemoval(_Leftovers left, Object error, StackTrace stack) {
    if (_storeClosing) {
      // Work that ends after close finds the store closed: expected.
      _log(LogLevel.debug, 'After close: could not update the cache ($error)');
      return false;
    }
    left.firstError ??= error;
    left.firstStack ??= stack;
    return true;
  }

  /// Removes the entry with [id] and [key]. When the store fails to, notes
  /// it in [left]; when it does, it is no longer a leftover (see
  /// [_leftovers]). Returns whether this removed it: with [listedAt], when
  /// it was listed (see [_removeOnce]), not when another removal did since
  /// then.
  Future<bool> _removeLeftover(
    String id,
    String key,
    _Leftovers left, {
    int? listedAt,
  }) async {
    _negative.remove(key);
    final bool removed;
    try {
      removed = await _removeOnce(
        id,
        listedAt ?? _entryRemovals,
        // One that is tried again is of an earlier sign-out: what was stored
        // since stays.
        goes: listedAt == null ? null : (now) => now.authorized,
      );
    } on Object catch (error, stack) {
      if (_failedRemoval(left, error, stack)) left.ids[id] = key;
      return false;
    }
    _leftovers.remove(id);
    return removed;
  }

  /// Removes the part of an interrupted download for [key], like
  /// [_removeLeftover].
  Future<void> _removeLeftoverPartial(String key, _Leftovers left) async {
    try {
      await _store.removePartial(key);
    } on Object catch (error, stack) {
      if (_failedRemoval(left, error, stack)) {
        left.partialKeys.add(key);
      }
      return;
    }
    _leftoverPartials.remove(key);
  }

  /// Makes [left] what the removals of the stored responses of authorized
  /// requests left (see [_leftovers]).
  void _keepLeftovers(_Leftovers left) {
    _leftovers.clear();
    _leftoverPartials.clear();
    if (left.ids.length + left.partialKeys.length > _leftoverLimit) {
      _leftoversOverflowed = true;
    }
    _authorizedUnreliable = _leftoversOverflowed || left.unlisted;
    // Those known, up to the limit, in that case too: a store may no
    // longer list them, and they are tried again by their ids. First
    // those that the store did not list: the others are found again
    // while the store still lists them.
    bool room() =>
        _leftovers.length + _leftoverPartials.length < _leftoverLimit;
    for (final id in left.unlistedIds) {
      if (!room()) return;
      _leftovers[id] = left.ids[id]!;
    }
    for (final key in left.unlistedPartialKeys) {
      if (!room()) return;
      _leftoverPartials.add(key);
    }
    for (final MapEntry(key: id, value: key) in left.ids.entries) {
      if (!room()) return;
      _leftovers[id] = key;
    }
    for (final key in left.partialKeys) {
      if (!room()) return;
      _leftoverPartials.add(key);
    }
  }

  /// Forgets what sign-outs could not remove, once a [clear] emptied the
  /// store (but for the puts called before them, see [_testsForPuts]).
  void _forgetLeftovers() {
    _leftovers.clear();
    _leftoverPartials.clear();
    _leftoversOverflowed = false;
    _authorizedUnreliable = false;
    // Kept for the puts called before them still (see _testsForPuts):
    // those are of the user who signed out, also after the clear.
    for (final test in _signOutTests) {
      _letGo(test..storedMeanwhile.clear());
    }
    _signOutTests.clear();
    _storedAt.clear();
  }

  /// Tells [onError] what [left] holds, in one error: a
  /// [NetCacheStoreException] with
  /// [NetCacheStoreException.incompleteClear] set to
  /// [CacheClearScope.authorized], whose cause is the first failure. With
  /// [before], the failure of the store before the removal (see
  /// [_beforeClear]), in the same error, first; or alone, when nothing is
  /// left.
  void _tellLeftovers(
    _Leftovers left, {
    required bool closing,
    (NetCacheStoreException, StackTrace)? before,
  }) {
    // After close, by a removal that went on past its limit: close told
    // what was left (see close).
    if (_storeClosing) return;
    // At close after an overflow, the store may still keep some that the
    // cache no longer knows: told also when nothing that it knows is left.
    final unknown = closing && _leftoversOverflowed;
    if (!left.any && !unknown) {
      if (before case (final error, final stack)?) _reportError(error, stack);
      return;
    }
    final count = left.ids.length + left.partialKeys.length;
    final what = [
      if (unknown)
        'more than 1,000 stored responses of authorized requests could not '
            'be removed at a sign-out, and no clear of the cache worked since',
      if (left.unlisted)
        'the stored responses of authorized requests could not be listed',
      if (count == 1)
        '1 stored response (or part of a download) of an authorized request '
            'could not be removed'
      else if (count > 1)
        '$count stored responses (or parts of downloads) of authorized '
            'requests could not be removed',
    ].join(', and ');
    final String then;
    if (closing) {
      then =
          'before the cache closed: the store may return them when it is '
          'opened next (call clearAuthorized then, before anything reads '
          'the cache)';
    } else if (_leftoversOverflowed) {
      then =
          'no stored response of an authorized request is returned until a '
          'clear of the cache works (more than 1,000 could not be removed at '
          'once), and their removal is tried again at each flush, '
          'clearAuthorized and close';
    } else if (_authorizedUnreliable) {
      then =
          'no stored response of an authorized request is returned until '
          'they can be listed and removed, which is tried again at the next '
          'flush, clearAuthorized, clear and close';
    } else {
      then =
          'they are not returned while the app runs, and their removal is '
          'tried again at the next flush, clearAuthorized, clear and close';
    }
    final message = '${what[0].toUpperCase()}${what.substring(1)}; $then';
    if (before case (final error, final stack)?) {
      // The first failure of the removal, which the error does not carry.
      _log(
        LogLevel.debug,
        'The first removal that failed at the sign-out',
        error: left.firstError,
        stackTrace: left.firstStack,
      );
      _reportError(
        NetCacheStoreException.incompleteClear(
          '${error.message}. Also: $message',
          CacheClearScope.authorized,
          error.cause ?? error,
        ),
        stack,
      );
      return;
    }
    _reportError(
      NetCacheStoreException.incompleteClear(
        message,
        CacheClearScope.authorized,
        left.firstError,
      ),
      left.firstStack ?? StackTrace.current,
    );
  }

  /// Tries again to remove what earlier removals left (see [_leftovers]),
  /// under the write lock: at a [flush], or when the cache closes
  /// ([closing]). What is still left is told to [onError].
  Future<void> _removeLeftoversAgain({required bool closing}) async {
    if (shared || !_hasLeftovers) return;
    final left = _Leftovers();
    // When they are not known one by one, all of them.
    await _removeAuthorized(left, onlyLeftovers: !_authorizedUnreliable);
    _keepLeftovers(left);
    _tellLeftovers(left, closing: closing);
  }

  /// The writes in progress of the bodies of authorized requests.
  final _authorizedWrites = <_BodyWrite>{};

  /// The writes of bodies that have not ended, of every request: from
  /// the start of the delivery of the body until what its writer wrote is
  /// committed, kept as a part, or gone (see `_BodyWrite.ended`). [close]
  /// waits for them before it closes the store.
  final _writes = <_BodyWrite>{};

  /// Stops the writes of the bodies of authorized requests that are being
  /// downloaded, and waits for what they wrote to be discarded (a
  /// temporary file of a `DiskStore`). Their readers get the rest of each
  /// body all the same.
  ///
  /// Called right after [_authorizedGeneration] changed, with nothing
  /// awaited between (the clear steps of `_afterStoppingWrites` start in
  /// the same turn and are waited for with this): every write is stopped
  /// before another chunk arrives, and a chunk that came later would not
  /// be written either (see [_signedOutSince]). The wait is not longer than
  /// [_afterCommits] waits, so that a writer that never ends does not
  /// hold the sign-out: its temporary file then goes when the writer
  /// ends, or when the store is opened next.
  Future<void> _stopAuthorizedWrites() async {
    if (_authorizedWrites.isEmpty) return;
    // Those whose stop has not ended.
    final stopping = {..._authorizedWrites};
    final stopped = [
      for (final write in stopping.toList())
        write.stopNow().whenComplete(() => stopping.remove(write)),
    ];
    // Until the limit, or until the cache closes (see
    // _afterStoppingWrites). The timer of the limit ends with the wait.
    final limit = Completer<void>();
    final timer = Timer(responseTimeout + idleTimeout, limit.complete);
    final bool stoppedAll;
    try {
      stoppedAll = await _within(
        Future.any([limit.future, _closing.future]),
        Future.wait(stopped),
      );
    } finally {
      timer.cancel();
    }
    if (!stoppedAll && !_closing.isCompleted) {
      // Not waited for again by the next sign-out: what they wrote is
      // discarded when they end, or when the store is opened next.
      _authorizedWrites.removeAll(stopping);
      _log(
        LogLevel.warning,
        'A write of the body of an authorized request did not stop within '
        '${_limitText(responseTimeout + idleTimeout)}; what it wrote is '
        'discarded when it ends',
      );
    }
  }

  /// Completes when [close] starts. Synchronously: what waits for it does
  /// not depend on the microtasks of the zone the cache was made in
  /// (which no longer run when that zone was the fake clock of a test
  /// that ended).
  final _closing = Completer<void>.sync();

  /// The sign-outs that wait for the writes they stopped, and have not put
  /// their removal in the queue of the write lock yet.
  final _signOutsStarting = <Future<void>>{};

  /// The removals of the sign-outs in progress ([clearAuthorized] and
  /// [clear]): each from the moment its call stops the writes of
  /// authorized requests ([_authorizedGeneration] changes) to the end of
  /// what it removes (not of the write of that removal). A request that
  /// would read the store meanwhile waits for them (see [_afterRemovals]).
  final _removals = <Future<void>>{};

  /// Runs [removal] as one of [_removals]. Synchronously up to the first
  /// await of [removal]: a request that starts after the call of the
  /// sign-out, in the same turn, waits for it.
  Future<T> _asRemoval<T>(Future<T> Function() removal) async {
    final done = Completer<void>();
    final future = done.future;
    _removals.add(future);
    try {
      return await removal();
    } finally {
      _removals.remove(future);
      done.complete();
    }
  }

  /// Before [r] reads the store: waits for [_removals] (see
  /// [_removalsEnded]). When they did not end in time, [r] reads nothing
  /// of the store ([_Request.skipsStore]): it goes to the network, and
  /// its response is stored as usual. Throws when the cache closes, or
  /// [r] is aborted, meanwhile.
  Future<void> _afterRemovals(_Request r) async {
    var aborted = false;
    final ended = await _removalsEnded(r.abort.then((_) => aborted = true));
    _checkOpenOrCancel(r);
    if (aborted) throw NetCacheCancelledException(r.url);
    if (!ended) r.skipsStore = true;
  }

  /// The waits of [_removalsEnded] in progress, which [close] ends at
  /// once.
  final _removalWaits = <Completer<void>>{};

  /// Waits for [_removals], so that nothing of the user who signs out is
  /// found, also for those of a sign-out that starts meanwhile: for the
  /// time a sign-out waits for the writes that it stops at most
  /// (`responseTimeout` + `idleTimeout`), until [abort], or until the
  /// cache closes. Returns whether they ended.
  Future<bool> _removalsEnded([Future<void>? abort]) async {
    if (_removals.isEmpty) return true;
    if (_closed) return false;
    final limit = Completer<void>();
    _removalWaits.add(limit);
    final timer = Timer(responseTimeout + idleTimeout, () {
      if (!limit.isCompleted) limit.complete();
    });
    var stopped = false;
    final stop = Future.any<void>([limit.future, ?abort])
        .then((_) => stopped = true);
    try {
      while (_removals.isNotEmpty && !stopped) {
        await Future.any<void>([
          Future.wait([..._removals]),
          stop,
        ]);
      }
    } finally {
      timer.cancel();
      _removalWaits.remove(limit);
    }
    return _removals.isEmpty;
  }

  /// What [clearAuthorizedKeys] and [clear] do to the store: runs the
  /// clear steps of the scope [first] (see [addClearStep]), stops the
  /// writes of authorized downloads (see [_stopAuthorizedWrites]), then
  /// runs [removal] under the write lock.
  ///
  /// A [close] meanwhile ends the wait for the stopped writes at once, and
  /// waits until the removal is in the queue of the lock: it closes the
  /// store under the lock, so after the removal. A sign-out that was
  /// called before the cache closed removes what is stored (unless its
  /// removal is not in that queue within the limit of the close: see
  /// [close]). The close waits for what the stopped writers were
  /// discarding, in place of the sign-out.
  Future<T> _afterStoppingWrites<T>(
    Future<T> Function() removal, {
    CacheClearScope? first,
  }) async {
    final queued = Completer<void>();
    _signOutsStarting.add(queued.future);
    final Future<T> removing;
    try {
      // The clear steps of [first] (see addClearStep), started in the turn
      // in which the writes are stopped, and waited for with them: a close
      // that comes meanwhile waits for them.
      final steps = first != null && _clearSteps.isNotEmpty
          ? _runClearSteps(first)
          : null;
      await Future.wait([_stopAuthorizedWrites(), ?steps]);
      removing = _writeLock.run(removal);
    } finally {
      _signOutsStarting.remove(queued.future);
      queued.complete();
    }
    return removing;
  }

  /// The commits of bodies whose readers have them already (see
  /// [_SharedFetch.closeReaders]), by cache key.
  final _pendingCommits = <String, _PendingKey>{};

  /// The number of keys with a body that is not stored yet.
  @internal
  @visibleForTesting
  int get debugPendingKeys => _pendingCommits.length;

  /// The number of writes of bodies that have not ended.
  @internal
  @visibleForTesting
  int get debugWrites => _writes.length;

  /// How many responses and parts of downloads that a sign-out could not
  /// remove the cache knows one by one (see [_leftovers]).
  @internal
  @visibleForTesting
  int get debugLeftovers => _leftovers.length + _leftoverPartials.length;

  /// How many tests of removals for a sign-out that ended the cache keeps
  /// for the puts called before them (see [_testsForPuts]).
  @internal
  @visibleForTesting
  int get debugTestsForPuts => _testsForPuts.length;

  /// How many of [_pendingCommits] are bodies of authorized requests, by
  /// cache key: [clearAuthorizedKeys] returns these keys too.
  final _pendingAuthorized = <String, int>{};

  /// Notes [commit], of a body of [key] downloaded from [url], until it
  /// ends. Returns the generation of the key (see [_supersededSince]).
  int _trackCommit(
    String key,
    Uri url,
    Future<Object?> commit, {
    bool authorized = false,
  }) {
    final pending = _pendingCommits.putIfAbsent(key, _PendingKey.new);
    if (authorized) {
      _pendingAuthorized[key] = (_pendingAuthorized[key] ?? 0) + 1;
    }
    late final Future<void> tracked;
    tracked = commit.then<void>((_) {}, onError: (Object _) {}).whenComplete(
      () {
        pending.commits.remove(tracked);
        if (pending.commits.isEmpty &&
            identical(_pendingCommits[key], pending)) {
          _pendingCommits.remove(key);
        }
        if (authorized) {
          final left = _pendingAuthorized[key]! - 1;
          if (left == 0) {
            _pendingAuthorized.remove(key);
          } else {
            _pendingAuthorized[key] = left;
          }
        }
      },
    );
    pending.commits[tracked] = url;
    return pending.generation;
  }

  /// Waits for [commits], for the time [_afterCommits] waits at most.
  /// Returns whether they all ended: false when it gave up.
  Future<bool> _settled(List<Future<void>> commits) async {
    if (commits.isEmpty) return true;
    var settled = true;
    await Future.wait(commits).timeout(
      responseTimeout + idleTimeout,
      onTimeout: () {
        settled = false;
        return const [];
      },
    );
    return settled;
  }

  /// Waits for [commits] like [_settled], and logs when it gave up.
  Future<bool> _waited(
    List<Future<void>> commits,
    String what,
    LogLevel gaveUp,
  ) async {
    final settled = await _settled(commits);
    if (!settled) {
      _log(
        gaveUp,
        '$what did not wait longer than '
        '${_limitText(responseTimeout + idleTimeout)} for the responses '
        'that were read and are not stored yet',
      );
    }
    return settled;
  }

  /// Whether a body that arrived is not stored yet.
  bool get _commitsWait =>
      _pendingCommits.values.any((pending) => pending.commits.isNotEmpty);

  /// Waits for the bodies that arrived to be stored, so that a method that
  /// reads or changes the store after a response was read sees its body
  /// (and is not undone by a commit that ends later).
  /// Not longer than a request that joins a running fetch waits, so that
  /// a store that never ends a commit does not hold the cache. Returns
  /// false when it gave up (logged for [what], at the level [gaveUp]): what
  /// a method that removes responses does about the bodies that are still
  /// not stored then, see [_afterSuperseding].
  Future<bool> _afterCommits(String what, {LogLevel gaveUp = LogLevel.info}) =>
      _waited(
        [for (final pending in _pendingCommits.values) ...pending.commits.keys],
        what,
        gaveUp,
      );

  /// Like [_afterCommits], for the bodies of [key] only: a request for it
  /// that comes once a response was read is answered from the store.
  ///
  /// Whatever reads or changes the stored responses of a key because of a
  /// response waits for it first: a request for the key (see [_get]), a
  /// 404 or 410, a request with an unsafe method, a HEAD. (The 304 of a
  /// request is applied by that request, which waited when it started.)
  Future<bool> _afterCommitsOf(String key, String what) =>
      _waited([...?_pendingCommits[key]?.commits.keys], what, LogLevel.info);

  /// The generation of the whole cache: advanced by [clear], and by a
  /// [removeWhere] that gave up waiting (see [_afterSuperseding]).
  int _cacheGeneration = 0;

  /// Whether what a download left to store (its body, or the part kept to
  /// continue it) must not be stored any more. [generation] and
  /// [keyGeneration] are the generations of the cache and of [key] when
  /// the download ended (see [_trackCommit]): the cache was cleared, or
  /// the responses of the key were removed or stored by a method that did
  /// not wait for the download, if one of them changed since. Such a
  /// method neither waits for the download nor is undone by it.
  ///
  /// The generation of a key lasts as long as a body of the key is not
  /// stored yet, and is compared only meanwhile.
  bool _supersededSince(String key, int generation, int keyGeneration) =>
      generation != _cacheGeneration ||
      _pendingCommits[key]?.generation != keyGeneration;

  /// The responses of [key] that were read and are not stored yet are not
  /// stored: its stored responses are removed, or stored by the caller.
  /// Returns whether there was one (nothing to do otherwise). A caller
  /// that removes goes on with [_afterSuperseding].
  bool _supersede(String key) {
    final pending = _pendingCommits[key];
    if (pending == null) return false;
    pending.generation++;
    return true;
  }

  /// [_supersede], for every key with a response downloaded from [url]
  /// (see [remove]).
  bool _supersedeUrl(Uri url) {
    final text = url.toString();
    final normalized = normalizeUrl(url);
    var superseded = false;
    for (final pending in _pendingCommits.values) {
      if (pending.commits.values.any(
        (from) => from.toString() == text || normalizeUrl(from) == normalized,
      )) {
        pending.generation++;
        superseded = true;
      }
    }
    return superseded;
  }

  /// What a method that removes stored responses does once it changed a
  /// generation (see [_supersede]), before it reads or removes anything in
  /// the store: when a body was not stored yet ([superseded]), it takes
  /// the write lock once. With no such body there is nothing to wait for.
  ///
  /// In this order: the generation, the lock, the removal. A commit takes
  /// the lock, compares the generations, then writes. One that compared
  /// before the generation changed may be writing: the lock is free again
  /// once it has ended, and the removal that follows removes what it
  /// stored. A commit that takes the lock later, of a body that ended
  /// before the generation changed, sees the change and does not store.
  /// The other way round (the lock, then the generation), a commit that
  /// takes the lock in between would pass its comparison, and write after
  /// the removal: the removed response would be back.
  ///
  /// The wait for the lock has no limit, like that of [put] and [clear]:
  /// with one, the commit that is writing would end after the removal.
  Future<void> _afterSuperseding(bool superseded) =>
      superseded ? _writeLock.run(() async {}) : Future<void>.value();

  /// The last time of storing that [_storedAtFor] gave, in milliseconds
  /// since the epoch.
  int _lastStoredAt = 0;

  /// The time of storing of a new version of the entry [id], made at [time]: in
  /// whole milliseconds, as the stores keep it, and later than every one that
  /// this cache gave before. A version is told by its id, this time and its
  /// body (see [_versionOf], and the stores' own checks), so two responses for
  /// one URL that arrive in the same millisecond with the same body, one of an
  /// authorized request and one without credentials or those of two users, are
  /// not taken for one: a 304 for one is not applied to the other, a request
  /// that holds one does not take the 304 of the other, and a body that a store
  /// keeps in memory for one does not stand for the other.
  DateTime _storedAtFor(DateTime time, String id) {
    final ms = max(time.millisecondsSinceEpoch, _lastStoredAt + 1);
    _lastStoredAt = ms;
    _versionsMade++;
    if (_countingRemovals > 0) _madeAt[(id, ms)] = _versionsMade;
    return DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true);
  }

  /// Tells whether an entry was stored until now, and not later. For a
  /// removal that waits for another one of the same entry (see
  /// [_removeOnce]): a response that was stored behind the other one goes
  /// too, and one that the cache stores since stays. By the number of its
  /// version (see [_versionsMade]), not by the clock, which can be set
  /// meanwhile. One that the cache did not make since goes, also when another
  /// cache on the same store made it.
  bool Function(CacheEntry entry) _storedUntilNow() {
    final last = _versionsMade;
    return (entry) =>
        (_madeAt[(entry.id, entry.storedAt.millisecondsSinceEpoch)] ?? 0) <=
        last;
  }

  /// The version of [entry]: an entry stored again with the same id is
  /// another version (see [_storedAtFor]).
  static String _versionOf(CacheEntry entry) =>
      '${entry.id} ${entry.storedAt.millisecondsSinceEpoch} ${entry.digest}';

  /// Whether [clearAuthorized] or [clear] ran after the request [r] was
  /// sent, for a response from an authorized request.
  bool _signedOutSince(_Request r, bool authorized) =>
      authorized && r.authorizedGeneration != _authorizedGeneration;

  /// Whether [r] is an authorized request. Asked at the call, once the
  /// headers are built, and when the [response] arrives. A request that was
  /// one once stays one: an app may answer from its own state, which changes
  /// when the user signs out. And one that was none can become one, by the
  /// headers of a builder, or by those that the client added (when it sent
  /// the request again after a 401, or to the target of a redirect), as far
  /// as the response names the request that was sent.
  bool _isAuthorized(_Request r, [http.BaseResponse? response]) {
    bool tells(Map<String, String> headers) {
      try {
        // An app may go through the names itself, and compare them in the
        // spelling that it knows, which need not be the one that it sends.
        final asked = <String>{};
        for (final spell in const [_asGiven, _lowerCase, _capitalized]) {
          final spelled = {
            for (final MapEntry(:key, :value) in headers.entries)
              spell(key): value,
          };
          if (asked.add(spelled.keys.join('\n')) &&
              isAuthorized(_headerMap(spelled))) {
            return true;
          }
        }
        return false;
      } on Object catch (error) {
        // On the safe side. (Its message may hold a header.)
        _log(
          LogLevel.warning,
          'isAuthorized threw a ${error.runtimeType}: the request counts as '
          'an authorized one',
        );
        return true;
      }
    }

    if (!r.authorized) r.authorized = tells(r.networkHeaders);
    final sent = response?.request?.headers;
    if (!r.authorized && sent != null) r.authorized = tells(sent);
    return r.authorized;
  }

  /// Whether the request [r] ends because the user signed out since it was
  /// made: any that reads, whether the cache knows it as an authorized one or
  /// not. Asked in two places, which no request goes around: right before
  /// each time that one is sent, whatever it waited for until then (see
  /// [_checkMaySend]), and right before its response is returned (see
  /// [_send], but for the [_isOwnAnswer]). (`NetCacheFiles.getFile` asks
  /// before it makes its request again.) What writes at the server goes on:
  /// the app counts on it. So does a request in a [shared] cache, whose
  /// responses are for everyone, but for an authorized one: the next user's
  /// credentials may be with it by the time it is sent.
  bool _endsAtSignOut(_Request r) =>
      !r.writes && endsSince(r.signOuts, authorized: r.authorized);

  /// Whether [response] is what the server answered to the request itself,
  /// and nothing of the store. The request was sent before the sign-out then
  /// (see [_checkMaySend]): its answer is not one to the next user.
  bool _isOwnAnswer(CachedStreamedResponse response) => const {
    CacheSource.network,
    CacheSource.notModifiedPassthrough,
  }.contains(response.cacheInfo.source);

  /// Ends the request [r] before it is sent, when it [_endsAtSignOut]: not
  /// with the headers of the user who signed out, or with what the client
  /// adds for the next one.
  void _checkMaySend(_Request r) {
    if (_endsAtSignOut(r) || _closed && !r.writes) {
      throw NetCacheCancelledException(r.url);
    }
  }

  /// Whether the user signed out since the request [r] was made, whose
  /// response is [entry]: nothing of it is kept then, neither the response,
  /// nor the headers of a 304, nor a 404. Asked by all that keeps
  /// something of a response, right before it does. After a [removeWhere]
  /// with `forSignOut`: when the call is for [entry], also once it has
  /// returned.
  bool _endedBySignOut(_Request r, CacheEntry entry) {
    if (_signedOutSince(r, entry.authorized)) return true;
    // An authorized request shares the fetch since [entry] was made: nothing
    // is kept without its mark, which a later sign-out goes by.
    if (r.authorized && !entry.authorized && !shared) return true;
    if (!entry.authorized) return false;
    for (var place = r.nextSignOutTest; place != null; place = place.next) {
      if (place.test?.matches(entry) ?? false) return true;
    }
    return false;
  }

  /// Removes every entry, including the files of a disk store. [updates]
  /// receives one [CacheChangeType.cleared] change with [CacheClearScope.all].
  /// As with [clearAuthorized], authorized requests still in progress do not
  /// store their responses (but in a [shared] cache, which marks none), and the
  /// bodies of such requests that are being downloaded are no longer written. A
  /// response that ended before the clear and is not stored yet (see [flush])
  /// is not stored either. A [put] in progress stores its entry after the
  /// clear, unless the entry has the mark of an authorized request, or a
  /// removal for a sign-out called after the put is for it (see [put]), and so
  /// does a request that is not authorized and whose body is still arriving:
  /// its response is stored when it ends. Every file that
  /// `NetCacheFiles.getFile` returned is deleted, and a `getFile` of an
  /// authorized request in progress throws [NetCacheCancelledException] (see
  /// `getFile`), as does every request that [clearAuthorized] would end,
  /// authorized or not. For a button that empties the cache, call [removeWhere]
  /// with a test that is always true: the requests in progress go on (a
  /// `getFile` whose body is removed before its file is ready ends with a
  /// [NetCacheStoreException]). When this signs a user out, the order of
  /// [clearAuthorized] holds: the credentials removed before the call, those
  /// of the next user saved and their requests started when it has returned (a
  /// request made during the call waits for the removal, as during
  /// [clearAuthorized]). As [clearAuthorized] does, it first lets the store
  /// remove what it keeps that its clear does not reach
  /// (`CacheStore.beforeClear`); when that fails, [onError] gets a
  /// [NetCacheStoreException] with [NetCacheStoreException.incompleteClear] set
  /// to [CacheClearScope.all], and this goes on: that failure does not make it
  /// throw.
  ///
  /// When the store cannot be emptied (whatever the store and the reason:
  /// a `DiskStore` that cannot tell whose its directory is or cannot write
  /// its index, a store of your own that throws), this throws what the
  /// store threw, and [onError] gets it as well, once, as a
  /// [NetCacheStoreException] with [NetCacheStoreException.incompleteClear]
  /// set to [CacheClearScope.all] and what the store threw as its `cause`
  /// (as it is, when the store threw such an exception): the same failure
  /// arrives both ways. The responses of authorized requests are removed all
  /// the same, as [clearAuthorized] removes them, and [updates] receives the
  /// change of a [clearAuthorized] ([CacheClearScope.authorized]) instead of
  /// that of a clear: an app that calls this when the user signs out leaves
  /// none of them for the next user while it runs (a [close] that is called
  /// meanwhile closes the store after that removal). When that removal
  /// fails too, its failure is logged. A `DiskStore` keeps the mark of
  /// the removal (see [clearAuthorized]) until it has emptied its entries
  /// and written that (a later [flush], [clear] or [close] finds it
  /// written): if the app ends before, the next start removes every
  /// response again. One whose directory cannot be written at all (the
  /// mark neither) leaves its files as they are: if the app ends before
  /// the directory can be written again, the next start may find those
  /// responses again. Call this again then.
  ///
  /// A `DiskStore` that empties itself and cannot delete some of its files
  /// (they are in use, or the directory refuses) still returns. The files
  /// of its entries are not read any more, now or at the next start. The
  /// store tries again to delete those files at each [flush] that the app
  /// calls, at a [clearAuthorized] and when it closes, and up to 16 of them
  /// at each flush that it starts by itself; those that are still there are
  /// deleted when the store is opened next. The store's own `onError` and
  /// log (those of the `DiskStore`, not [onError] of the cache) get one
  /// report with the number of the files. When the clear fails instead (the
  /// store cannot write its index either), that number is in the log of the
  /// store only; the clear that succeeds later reports how many are left then.
  Future<void> clear() async {
    _checkOpen();
    final signOut = _signOutStarts(_SignOutStep.all);
    _clearsRunning++;
    try {
      try {
        await _asRemoval(_removeForClear);
      } finally {
        _clearEnds();
      }
      await _clearsMayBeDone();
      _emit(
        const CacheChange(
          key: null,
          type: CacheChangeType.cleared,
          scope: CacheClearScope.all,
        ),
      );
    } finally {
      signOut.returns(this, _SignOutStep.all);
    }
  }

  /// The removal of [clear], one of [_removals]; with [elsewhere], that
  /// of a clear that another store of the same storage started (see
  /// [_onClearedElsewhere]): the other store empties the storage, and
  /// this removes what the store still lists (what it keeps in memory,
  /// or what was stored since), one by one, instead of clearing it again.
  Future<void> _removeForClear({bool elsewhere = false}) async {
    // Like clearAuthorized: authorized requests in progress do not store.
    _authorizedGeneration++;
    // Nor do the downloads that ended and are not stored yet (see
    // _supersededSince): nothing to wait for.
    _cacheGeneration++;
    _negative.clear();
    _protected.clear();
    // Every file that getFile returned, and those it is writing for
    // authorized requests (see addClearStep).
    if (elsewhere) {
      await _afterStoppingWrites(_removeAllListed, first: CacheClearScope.all);
      return;
    }
    await _afterStoppingWrites(first: CacheClearScope.all, () async {
      if (await _beforeClear(CacheClearScope.all) case (final e, final s)?) {
        _reportError(e, s);
      }
      try {
        await _store.clear();
        // Nothing is left of what a sign-out could not remove.
        _forgetLeftovers();
        _signOutRemovalLeft = false;
      } on Object catch (error, stack) {
        // In the same turn of the lock: a close that was called
        // meanwhile closes the store after this, as it does after the
        // clear.
        await _removeAuthorizedAfterFailedClear();
        // The caller gets the failure, and onError too, for an app that
        // watches incompleteClear there.
        _reportError(
          error is NetCacheStoreException && error.incompleteClear != null
              ? error
              : NetCacheStoreException.incompleteClear(
                  'The store could not be emptied: what it keeps may not '
                  'all be removed (the clear threw this failure)',
                  CacheClearScope.all,
                  error,
                ),
          stack,
        );
        rethrow;
      }
    });
  }

  /// Removes, under the write lock, every entry that the store lists, for
  /// [_removeForClear] with `elsewhere`: those of authorized requests as a
  /// sign-out removes them (what it cannot remove is not returned, and is
  /// told; see [_removeAuthorized]), then the others. The first failure
  /// of those goes to [onError], with how many are left, as a removal of
  /// all that is not complete, as does a failure to list them.
  Future<void> _removeAllListed() async {
    final left = _Leftovers();
    await _removeAuthorized(left);
    _keepLeftovers(left);
    _tellLeftovers(left, closing: false);
    if (_storeClosing) return;
    final List<String> ids;
    try {
      ids = await _store.findIds((_) => true);
    } on Object catch (error, stack) {
      if (_storeClosing) return;
      _keepClearAll();
      _reportError(
        NetCacheStoreException.incompleteClear(
          'After a clear in another tab, the stored responses could not be '
          'listed to remove them; $_keptAfterClearElsewhere',
          CacheClearScope.all,
          error,
        ),
        stack,
      );
      return;
    }
    Object? failure;
    StackTrace? failureStack;
    var failed = 0;
    for (final id in ids) {
      if (_storeClosing) return;
      try {
        await _store.remove(id);
      } on Object catch (error, stack) {
        failed++;
        failure ??= error;
        failureStack ??= stack;
      }
    }
    if (failure != null) {
      _keepClearAll();
      _reportError(
        NetCacheStoreException.incompleteClear(
          'After a clear in another tab, $failed stored '
          '${failed == 1 ? 'response' : 'responses'} could not be removed; '
          '$_keptAfterClearElsewhere',
          CacheClearScope.all,
          failure,
        ),
        failureStack!,
      );
    }
  }

  /// What the cache does with what a clear in another tab could not
  /// remove (see [_keepClearAll]).
  static const _keptAfterClearElsewhere =
      'what was stored before is not returned while the app runs in this '
      'tab, and its removal is tried again at the next flush, sign-out and '
      'close';

  /// The subscription to `CacheStore.clearedElsewhere` of [_store].
  late final StreamSubscription<CacheClearScope> _clearsElsewhere;

  /// A sign-out or a clear that another store of the same storage
  /// started (another tab of the site, with an `IndexedDbStore`), which
  /// the store tells when it learns of it: the cache signs out as well, as
  /// [clearAuthorized] or [clear] would, without telling the store a
  /// removal (so that the other stores are not told again). Requests wait
  /// for it as for a sign-out of this cache (see [_removals]), and
  /// [updates] receive a [CacheChangeType.cleared] change at its end. A
  /// [shared] cache removes nothing at a sign-out, as at its own
  /// [clearAuthorized], and [updates] receive one change of a sign-out in
  /// steps (see [_SignOut]): that of its clear.
  void _onClearedElsewhere(CacheClearScope scope) {
    if (_closed) return;
    final noted = _signOuts;
    final goesOn = _signedOutElsewhere() && _clearElsewhereOf == noted;
    _clearsRunning++;
    _clearElsewhereOf = scope == CacheClearScope.all ? _signOuts : null;
    if (scope == CacheClearScope.authorized && shared) {
      _clearEnds();
      if (!goesOn) _emit(_signedOutChange);
      return;
    }
    unawaited(_clearElsewhere(scope));
  }

  /// The sign-out, as its number in [signOuts], of the clear that another
  /// store told last, until it tells the next one.
  int? _clearElsewhereOf;

  /// How long after a sign-out another one can be a part of it (see
  /// [_noteSignOut]).
  @visibleForTesting
  static Duration debugSameSignOutWithin = const Duration(seconds: 2);

  Future<void> _clearElsewhere(CacheClearScope scope) async {
    try {
      await _asRemoval(
        () => scope == CacheClearScope.all
            ? _removeForClear(elsewhere: true)
            : _removeForSignOut(elsewhere: true),
      );
    } on Object catch (error, stack) {
      // A cache that closed meanwhile.
      if (!_closed) _reportError(error, stack);
      return;
    } finally {
      _clearEnds();
    }
    if (_closed) return;
    _emit(CacheChange(key: null, type: CacheChangeType.cleared, scope: scope));
  }

  /// Lets the store remove, before the removal of [scope] and under the
  /// write lock, what it keeps that the removal does not reach (see
  /// [CacheStore.beforeClear]). Returns a failure as a
  /// [NetCacheStoreException] with [NetCacheStoreException.incompleteClear],
  /// with its stack, for the caller to tell [onError] (null when it
  /// worked, or when the cache closes), and the removal goes on.
  Future<(NetCacheStoreException, StackTrace)?> _beforeClear(
    CacheClearScope scope,
  ) async {
    try {
      await _store.beforeClear(scope);
    } on Object catch (error, stack) {
      if (_storeClosing) {
        _log(
          LogLevel.debug,
          'After close: could not prepare a removal ($error)',
        );
        return null;
      }
      return (
        error is NetCacheStoreException && error.incompleteClear != null
            ? error
            : NetCacheStoreException.incompleteClear(
                'The store failed before a removal: what it keeps may not '
                'all be removed',
                scope,
                error,
              ),
        stack,
      );
    }
    return null;
  }

  /// What [clear] does when the store could not be emptied, under the
  /// write lock that it holds: removes the stored responses of authorized
  /// requests, as [clearAuthorizedKeys] does (their writes were stopped by
  /// the clear already), and tells the same change (a [shared] cache does
  /// that alone). Also when the cache was closed meanwhile: the store closes
  /// after this (see [_afterStoppingWrites]). The caller of [clear] gets the
  /// failure of the store, so nothing here goes to [onError]: what fails (a
  /// removal, each of which is tried, or the write that follows, often for
  /// the same reason as the clear) is logged once.
  Future<void> _removeAuthorizedAfterFailedClear() async {
    if (shared) return _emit(_signedOutChange);
    var failures = 0;
    Object? firstError;
    StackTrace? firstStack;
    Future<T?> attempt<T>(Future<T> Function() operation) async {
      try {
        return await operation();
      } on Object catch (error, stack) {
        failures++;
        firstError ??= error;
        firstStack ??= stack;
        return null;
      }
    }

    // What the store cannot remove is not returned, as after a sign-out
    // (see _leftovers), and not told to onError: the caller gets the
    // failure of the clear.
    final left = _Leftovers();
    await _removeAuthorized(left);
    _keepLeftovers(left);
    if (left.any) {
      failures += left.unlisted ? 1 : left.ids.length + left.partialKeys.length;
      firstError ??= left.firstError;
      firstStack ??= left.firstStack;
    }
    _emit(_signedOutChange);
    // Written, as after clearAuthorized: an app that ends right after
    // this does not find those responses at its next start.
    await attempt(_store.flush);
    if (failures > 0) {
      _log(
        LogLevel.warning,
        'After a clear that failed, the responses of authorized requests '
        'could not all be removed, or the removal could not be written '
        '(failed steps: $failures; the first failure follows)',
        error: firstError,
        stackTrace: firstStack,
      );
    }
  }

  /// Stores [bytes] as the response for [target] (a key or a URL), for example
  /// an image just uploaded, so that it is not downloaded again.
  ///
  /// With [authorized], the entry is stored as the response of an
  /// authorized request: [clearAuthorized] removes it, and
  /// [storeAuthorizedResponses] applies to it (with
  /// [AuthorizedStorage.memoryOnly] it is kept in memory only; with
  /// [AuthorizedStorage.none], and in a [shared] cache, it is not stored,
  /// and the [CacheInfo] that this returns says so, with
  /// [NotStoredReason.authorized]). An entry that replaces a response
  /// stored for an authorized request keeps that mark, also without
  /// [authorized]: the entry has no `Vary` values, so every GET request
  /// of its key gets it in place of any GET response stored for the key,
  /// also one with `Vary` values (which stays stored beside it). To store
  /// one without the mark, [remove] the key first. As for an authorized
  /// request, an entry with the mark is not stored when [clearAuthorized]
  /// or [clear] runs while this one does (it returns such a [CacheInfo]
  /// then); with [AuthorizedStorage.memoryOnly] and a store other than a
  /// [MemoryStore], nor is one that took the mark only while this ran (a
  /// response of an authorized request for its key was stored meanwhile).
  /// Without the mark, [clearAuthorized] leaves the entry. Nor is an
  /// entry stored, with or without the mark, that the test of a
  /// [removeWhere] with `forSignOut` called after this was called matches
  /// (also once that call returned, or a [clear] worked, while this runs):
  /// it is of the user who signs out.
  ///
  /// It is stored as a [statusCode] (200) response with `Date` (now) and
  /// `Cache-Control: max-age` set to [freshFor] (whole seconds, rounded down);
  /// there is no default, since no server headers say how long it stays valid.
  /// `Duration.zero` stores it but revalidates it before each use. [headers]
  /// are stored as response headers too, such as `content-type`, or `etag` and
  /// `last-modified` for a later revalidation (a `cache-control` in them is
  /// replaced). [url] is the URL to record when [target] is a key. Throws an
  /// [ArgumentError] when the body is larger than 90% of the store's
  /// `maxBytes`, and a [NetCacheStoreFullException] when the store has no
  /// room for it (a full browser storage, for example).
  Future<CacheInfo> put(
    Object target,
    List<int> bytes, {
    required Duration freshFor,
    Map<String, String>? headers,
    int statusCode = 200,
    Uri? url,
    bool authorized = false,
  }) => putStream(
    target,
    Stream.value(bytes),
    freshFor: freshFor,
    headers: headers,
    statusCode: statusCode,
    url: url,
    authorized: authorized,
  );

  /// Like [put], with the body given as a stream. [fileExtension] sets the
  /// extension of the body file in a disk store: 1 to 10 letters or digits
  /// (another value is ignored).
  Future<CacheInfo> putStream(
    Object target,
    Stream<List<int>> body, {
    required Duration freshFor,
    Map<String, String>? headers,
    int statusCode = 200,
    Uri? url,
    String? fileExtension,
    bool authorized = false,
  }) async {
    _checkOpen();
    // Both taken when the put is called, as for a request, before
    // anything is awaited: a sign-out called after the put (also in the
    // same turn) is one of the user who put it. As for an authorized
    // request, a marked put is not stored for a user who signed out
    // meanwhile; and see _storedAt and _putSignedOut.
    final generation = _authorizedGeneration;
    final keptAt = _signOutTestsKept;
    _putsByKeptAt.update(keptAt, (count) => count + 1, ifAbsent: () => 1);
    try {
      return await _putStream(
        target,
        body,
        freshFor: freshFor,
        headers: headers,
        statusCode: statusCode,
        url: url,
        fileExtension: fileExtension,
        authorized: authorized,
        generation: generation,
        keptAt: keptAt,
      );
    } finally {
      _putEnded(keptAt);
    }
  }

  /// [putStream], called when [_authorizedGeneration] was [generation] and
  /// [_signOutTestsKept] was [keptAt].
  Future<CacheInfo> _putStream(
    Object target,
    Stream<List<int>> body, {
    required Duration freshFor,
    required Map<String, String>? headers,
    required int statusCode,
    required Uri? url,
    required String? fileExtension,
    required bool authorized,
    required int generation,
    required int keptAt,
  }) async {
    await _afterCommits('put');
    // The cache may have closed meanwhile.
    _checkOpen();
    final key = keyFor(target);
    final id = entryId(key, const {});
    // The mark of a response that this replaces is kept (also of one that
    // a sign-out could not remove): replaced by one without it, its
    // content would stay after a sign-out. The entry has no Vary values:
    // every GET request of its key gets it, also one whose variant of an
    // authorized request (with Vary values) stays stored beside it. Read
    // before the write, which goes to memory for a marked entry with
    // AuthorizedStorage.memoryOnly, and again under the lock (see below).
    bool replacesMarked(List<CacheEntry> variants) =>
        variants.any((v) => v.authorized && v.method == 'GET');
    final replaced = await _guardStore(
      () => _store.variants(key),
      const <CacheEntry>[],
      'read the cache',
    );
    var marked = authorized || replacesMarked(replaced);
    if (marked &&
        (shared || storeAuthorizedResponses == AuthorizedStorage.none)) {
      body.listen(null).cancel().ignore();
      return CacheInfo(
        source: CacheSource.cache,
        cacheKey: key,
        notStoredReason: NotStoredReason.authorized,
      );
    }
    final recordedUrl =
        url ??
        switch (target) {
          Uri() => target,
          http.BaseRequest() => target.url,
          String() => parseRequestUrl(target),
          _ => null,
        } ??
        Uri(scheme: 'net-cache', path: key);
    final time = now();
    final stored = _headerMap(headers ?? const {});
    stored['date'] = formatHttpDate(time);
    stored['cache-control'] =
        'max-age=${freshFor.isNegative ? 0 : freshFor.inSeconds}';
    var entry = CacheEntry(
      id: id,
      key: key,
      url: recordedUrl,
      statusCode: statusCode,
      headers: {
        for (final MapEntry(:key, :value) in stored.entries)
          key.toLowerCase(): value,
      },
      requestTime: time,
      responseTime: time,
      storedAt: _storedAtFor(time, id),
      lastAccessedAt: time,
      fileExtension:
          plainFileExtension(fileExtension) ??
          fileExtensionFor(stored['content-type'], recordedUrl),
      authorized: marked,
    );
    final writer = await _store.openWrite(entry);
    final digest = BodyDigest();
    var size = 0;
    try {
      await for (final chunk in body) {
        size += chunk.length;
        if (size > _largestBody) {
          throw ArgumentError(
            'The body is larger than 90% of the store '
            '($_largestBody of ${_store.maxBytes} bytes)',
          );
        }
        writer.add(chunk);
        digest.add(chunk);
      }
    } on Object {
      await _abortWriter(writer);
      rethrow;
    }
    entry = entry.copyWith(size: size, digest: digest.close());
    late CacheEntry committed;
    var notStored = false;
    // Before the lock: the writer may wait for a file, and makes its
    // files ready (see StagedCacheWriter).
    await prepareCommit(writer, entry);
    await _writeLock.run(() async {
      final CacheEntry? previous;
      try {
        _checkOpen();
        final stored = await _store.get(entry.id);
        // Marked since it was read: the mark is kept here too. Where the
        // write went to the store that keeps no authorized entry
        // (AuthorizedStorage.memoryOnly), the entry is not stored.
        if (!marked && replacesMarked(await _store.variants(key))) {
          marked = true;
          entry = entry.copyWith(authorized: true);
          if (_store is SplitStore) notStored = true;
        }
        if (marked && _authorizedGeneration != generation) notStored = true;
        // Nor what a removal for a sign-out called after the put is for.
        if (_putSignedOut(keptAt, entry)) notStored = true;
        if (notStored) {
          await _abortWriter(writer);
          return;
        }
        // A response for the key that was read before and is not stored
        // yet does not replace this one later. Under the lock: a commit
        // before this one has ended, and the next one compares.
        _supersede(key);
        // One that a sign-out could not remove is replaced, not updated.
        previous = stored == null || _isLeftover(stored) ? null : stored;
        // One at a time with a removal for a sign-out of that id (see
        // _removeIfStill).
        committed = await _commitUnderIdLock(entry.id, () async {
          final committed = await writer.commit(_withEvictionTime(entry));
          _noteStored(committed.id, keptAt);
          return committed;
        });
      } on Object {
        await _abortWriter(writer);
        rethrow;
      }
      await _enforceLimits(protect: {committed.id});
      final fr = _freshnessOf(committed, now());
      _negative.remove(key);
      _emit(
        CacheChange(
          key: key,
          type: previous == null
              ? CacheChangeType.stored
              : _sameDigest(previous.digest, committed.digest)
              ? CacheChangeType.notModified
              : CacheChangeType.updated,
          info: _infoFor(committed, fr, CacheSource.cache),
        ),
      );
    });
    if (notStored) {
      return CacheInfo(
        source: CacheSource.cache,
        cacheKey: key,
        notStoredReason: NotStoredReason.authorized,
      );
    }
    return _infoFor(
      committed,
      _freshnessOf(committed, now()),
      CacheSource.cache,
    );
  }

  /// The file extension used for a body with [contentType] from [url].
  @internal
  String? fileExtensionFor(String? contentType, Uri? url) =>
      fileExtension(contentType: contentType, url: url);

  /// Removes entries not used for the store's `maxUnusedAge`, then the
  /// least recently used entries until the store is within its limits.
  /// Runs automatically in small steps, started by a request: the first one
  /// made a minute or more after the cache was first used, then one every few
  /// hours. Call it to run it now.
  ///
  /// A response that is stored, a [put], a sign-out or a [close] that comes
  /// meanwhile waits for one step (about half a millisecond, and one
  /// operation of the store), not for the whole trim; the next step goes on
  /// from what the store holds then. A [close] ends it: a store left over
  /// its limits gets back within them at the next write.
  Future<void> trim() async {
    _checkOpen();
    await _afterCommits('trim');
    // The cache may have closed meanwhile.
    _checkOpen();
    final running = _trimming;
    if (running != null) return running;
    final future = _writeLock.runInSlices(_trimNow);
    _trimming = future;
    try {
      await future;
    } finally {
      _trimming = null;
    }
  }

  /// The work of [trim], under the write lock, which [pause] frees between
  /// two slices (see [_Lock.runInSlices]).
  Future<void> _trimNow(Future<void> Function() pause) async {
    _lastTrim = now();
    final time = now();
    _protected.removeWhere((_, until) => !until.isAfter(time));
    _releaseDue(time);
    _negative.removeWhere((_, e) => !e.until.isAfter(time));
    // Partial bodies whose download was not continued in time (all of
    // them when downloads are not continued).
    for (final partial in await _guardStore(
      _store.partialBodies,
      const <CacheEntry>[],
      'read the cache',
    )) {
      // An authorized one kept with AuthorizedStorage.store is not kept
      // once the setting changed.
      if ((!_resumes ||
              !time.isBefore(partial.lastAccessedAt.add(resume.maxAge)) ||
              (partial.authorized &&
                  storeAuthorizedResponses != AuthorizedStorage.store)) &&
          !_resuming.contains(partial.key)) {
        await _removePartial(partial.key);
      }
    }
    final maxUnused = _store.maxUnusedAge;
    if (maxUnused != null) {
      // The least recently used first, a few at a time: the store keeps
      // them in this order, so this stops at the first entry still in use
      // without reading the others.
      final cutoff = time.subtract(maxUnused);
      final skip = {..._protected.keys};
      final watch = Stopwatch()..start();
      // The end of a slice, with the lock free meanwhile: false once the
      // cache closed then.
      Future<bool> nextSlice() async {
        endSlice(watch);
        await pause();
        watch.reset();
        return !_closed;
      }

      batches:
      for (;;) {
        if (watch.elapsedMicroseconds > _sliceMicroseconds &&
            !await nextSlice()) {
          return;
        }
        // Counts from the listing to the removals: an entry that a remove
        // or a removeWhere removes meanwhile is told by it, not here (see
        // _removeOnce).
        _countingRemovals++;
        try {
          final listedAt = _entryRemovals;
          final batch = await _guardStore(
            () => _store.evictionCandidates(
              // A store that sorts for each call gives everything at once.
              count: _store.keepsEvictionOrder ? 64 : 1 << 30,
              // Before every eviction time: only the order of use.
              now: _beforeAnyTime,
              skip: skip,
            ),
            const <CacheEntry>[],
            'read the cache',
          );
          if (batch.isEmpty) break;
          for (final entry in batch) {
            if (_closed) return;
            if (!entry.lastAccessedAt.isBefore(cutoff)) break batches;
            skip.add(entry.id);
            // Protected meanwhile.
            if (_protected.containsKey(entry.id)) continue;
            final removed = await _guardStore(
              () => _removeOnce(entry.id, listedAt),
              false,
              'update the cache',
            );
            if (removed) {
              _emit(CacheChange(key: entry.key, type: CacheChangeType.evicted));
            }
            if (watch.elapsedMicroseconds > _sliceMicroseconds) {
              if (!await nextSlice()) return;
              // Entries may have been used, stored or removed meanwhile:
              // take new candidates.
              continue batches;
            }
          }
        } finally {
          _endCountingRemoval();
        }
      }
      endSlice(watch);
    }
    _trimWrites = {};
    try {
      await _enforceLimits(protect: const {}, pause: pause);
    } finally {
      _trimWrites = null;
    }
  }

  /// While [trim] evicts (see [_enforceLimits]), the entries that writes
  /// stored between two of its slices: each write leaves its eviction to
  /// the trim, which does not evict these, as the write's own eviction
  /// would not.
  Set<String>? _trimWrites;

  /// The freshness of [entry] at [time], for this kind of cache.
  Freshness _freshnessOf(CacheEntry entry, DateTime time) =>
      computeFreshness(entry, time, freshness, shared: shared);

  /// The longest stretch of eviction work before it returns to the event
  /// loop, and, in a trim, before it frees the write lock (0.5 ms; one step
  /// of the store can take as long again). See [debugSliceMicroseconds].
  static int get _sliceMicroseconds => debugSliceMicroseconds;

  /// The most bytes written and digested between two checks of the time
  /// of a slice.
  static const _storePieceBytes = 64 * 1024;

  /// The fewest bytes written and digested before the download returns to
  /// the event loop: a body smaller than this (most images) is stored at
  /// once, with no timer, which a test with a fake clock would have to run.
  static const _storeSliceMinBytes = 512 * 1024;

  /// The most bytes of a download that may wait to be written and digested
  /// before the download pauses.
  static const _maxQueuedStoreBytes = 16 * 1024 * 1024;

  /// The earliest time there is.
  static final _beforeAnyTime = DateTime.fromMillisecondsSinceEpoch(
    -8640000000000000,
    isUtc: true,
  );

  void _maybeTrim() {
    final time = now();
    final first = _firstUse ??= time;
    final last = _lastTrim;
    final due = last == null
        ? time.difference(first) >= const Duration(minutes: 1)
        : time.difference(last) >= const Duration(hours: 6);
    if (!due || _trimming != null || _closed) return;
    _lastTrim = time;
    unawaited(
      trim().catchError((Object error, StackTrace stack) {
        // Closed while it waited for a body to be stored: not an error.
        if (_closed) return;
        _reportError(
          NetCacheStoreException('Trimming the cache failed', error),
          stack,
        );
      }),
    );
  }

  /// The size eviction goes down to, 90% of `maxBytes`: going below the
  /// limit leaves room for the next writes, so that eviction does not run
  /// on every write once the store is full. A body larger than this is not
  /// stored, since the store could not get back below it.
  int get _largestBody => _store.maxBytes - _store.maxBytes ~/ 10;

  /// Sets [CacheEntry.evictFirstAfter] of [entry], if it has no
  /// validators: when it becomes stale, or now for `no-cache` (it can never
  /// be used without asking the server, and cannot be revalidated).
  CacheEntry _withEvictionTime(CacheEntry entry) {
    // A stored POST response is never revalidated, validators or not.
    if (entry.hasValidators && entry.method == 'GET') {
      return entry.copyWith(clearEvictFirstAfter: true);
    }
    final time = now();
    final fr = _freshnessOf(entry, time);
    return entry.copyWith(evictFirstAfter: fr.noCache ? time : fr.freshUntil);
  }

  /// Removes entries until the store is within 90% of its byte and entry
  /// limits: first the entries past [CacheEntry.evictFirstAfter], then the
  /// least recently used. The store gives them a few at a time in that
  /// order, so nothing sorts every entry, and the work returns to the event
  /// loop about every half millisecond. Must run inside [_writeLock]: with
  /// [pause] (see [_Lock.runInSlices]), the lock is free between two
  /// slices, and the next slice reads again what the store holds (it stops
  /// once the cache closed); without, the lock is kept to the end.
  Future<void> _enforceLimits({
    required Set<String> protect,
    String? keepPartial,
    Future<void> Function()? pause,
  }) async {
    // A write between two slices of the eviction of a trim: the next slice
    // reads again what the store holds, with this write, and evicts what
    // is over, but not what this write protects. Not a part kept to
    // continue a download, which protects its part itself.
    if (pause == null && keepPartial == null) {
      if (_trimWrites case final writes?) {
        writes.addAll(protect);
        return;
      }
    }
    final maxBytes = _store.maxBytes;
    final maxEntries = _store.maxEntries;
    var total = await _store.totalBytes();
    // Counting may read every entry of a custom store: only with a limit,
    // or once eviction is needed.
    final counted = maxEntries == null ? null : await _store.entryCount();
    if (total <= maxBytes && (counted == null || counted <= maxEntries!)) {
      return;
    }
    var count = counted ?? await _store.entryCount();
    final targetBytes = _largestBody;
    final targetEntries = maxEntries == null
        ? null
        : maxEntries - maxEntries ~/ 10;
    bool over() =>
        total > targetBytes || (targetEntries != null && count > targetEntries);
    final skip = {...protect, ..._protected.keys};
    final watch = Stopwatch()..start();
    // Partial bodies go after the entries past their eviction time and
    // before the others.
    var partialsEvicted = false;
    Future<void> evictPartials() async {
      partialsEvicted = true;
      // Reading the partial bodies waits for the disk: the slice so far
      // ends here, and the next one starts once they are read.
      endSlice(watch);
      final partials = [
        ...await _guardStore(
          _store.partialBodies,
          const <CacheEntry>[],
          'read the cache',
        ),
      ];
      watch.reset();
      partials.sort((a, b) => a.lastAccessedAt.compareTo(b.lastAccessedAt));
      for (final partial in partials) {
        if (!over()) return;
        if (partial.key == keepPartial || _resuming.contains(partial.key)) {
          continue;
        }
        await _removePartial(partial.key);
        total -= partial.size;
      }
    }

    // The end of a slice: false once the cache closed while the lock was
    // free.
    Future<bool> nextSlice() async {
      if (pause == null) {
        await yieldSlice(watch);
        watch.reset();
        return true;
      }
      endSlice(watch);
      await pause();
      watch.reset();
      if (_closed) return false;
      // What the writes meanwhile protect (see _trimWrites).
      skip.addAll(_trimWrites ?? const {});
      // Other writes, removals and sign-outs may have changed the store.
      total = await _store.totalBytes();
      if (targetEntries != null) count = await _store.entryCount();
      return true;
    }

    while (over()) {
      if (watch.elapsedMicroseconds > _sliceMicroseconds) {
        if (!await nextSlice()) return;
        // Within the limits now, after what others removed.
        if (!over()) break;
      }
      // Counts from the listing to the removals: an entry that a remove or
      // a removeWhere removes meanwhile is told by it, not here (see
      // _removeOnce).
      _countingRemovals++;
      try {
        final listedAt = _entryRemovals;
        final batch = await _store.evictionCandidates(
          count: _evictionBatch(total, targetBytes, count, targetEntries),
          now: now(),
          skip: skip,
        );
        if (batch.isEmpty) {
          if (!partialsEvicted) {
            await evictPartials();
            continue;
          }
          break;
        }
        for (final entry in batch) {
          if (!over()) break;
          final due = entry.evictFirstAfter;
          if (!partialsEvicted && (due == null || due.isAfter(now()))) {
            await evictPartials();
            if (!over()) break;
          }
          // Protected meanwhile.
          if (_protected.containsKey(entry.id)) {
            skip.add(entry.id);
            continue;
          }
          final removed = await _removeOnce(entry.id, listedAt);
          skip.add(entry.id);
          total -= entry.size;
          count--;
          if (removed) {
            _emit(CacheChange(key: entry.key, type: CacheChangeType.evicted));
          }
          if (watch.elapsedMicroseconds > _sliceMicroseconds) {
            if (!await nextSlice()) return;
            // Entries may have been used, stored or removed meanwhile: take
            // new candidates.
            break;
          }
        }
      } finally {
        _endCountingRemoval();
      }
      // The sizes subtracted are those of the bodies; a store may count
      // more for them (such as encrypted sizes), so that the total would
      // stay too high.
      if (over()) total = await _store.totalBytes();
    }
    endSlice(watch);
  }

  /// How many candidates to ask the store for: about as many as still have
  /// to go (estimated from the average size for the byte limit), at least
  /// 32, and at most 64 from a store that keeps the order (each candidate
  /// takes some work), or all at once from a store that sorts every entry
  /// for each request (see [CacheStore.keepsEvictionOrder]).
  int _evictionBatch(
    int total,
    int targetBytes,
    int count,
    int? targetEntries,
  ) {
    var needed = targetEntries == null ? 0 : count - targetEntries;
    if (total > targetBytes && count > 0) {
      final average = max(1, total ~/ count);
      needed = max(needed, (total - targetBytes) ~/ average + 1);
    }
    return _store.keepsEvictionOrder ? needed.clamp(32, 64) : max(32, needed);
  }

  /// Waits for the responses whose body arrived to be stored, then writes
  /// pending metadata (such as access times) to the store.
  ///
  /// A response ends once its whole body arrived; the body is stored right
  /// after. The methods of the cache that read or change single entries,
  /// and the next requests for the same response, wait for it ([clear] and
  /// [clearAuthorized] do not: such a body is then not stored; for
  /// [clearAuthorized], one of an authorized request); call this before
  /// using [store] directly. It waits for about [responseTimeout] +
  /// [idleTimeout] at most.
  ///
  /// It also tries again to remove what a sign-out could not remove (see
  /// [clearAuthorized], and [removeWhere] with `forSignOut`): what is
  /// still there is told to [onError] again, as a
  /// [NetCacheStoreException] with [NetCacheStoreException.incompleteClear].
  Future<void> flush() async {
    if (_closed) return;
    await _afterCommits('flush', gaveUp: LogLevel.warning);
    // The cache may have closed meanwhile.
    if (_closed) return;
    if (_hasLeftovers) {
      await _writeLock.run(() => _removeLeftoversAgain(closing: false));
    }
    // As a removal for a sign-out removes: not under the lock.
    if (_signOutTests.isNotEmpty) {
      await _removeSignOutLeftoversAgain(closing: false);
    }
    if (_clearSteps.isNotEmpty) await _runClearSteps(null);
    await _guardStore(_store.flush, null, 'write the cache');
    await _clearsMayBeDone();
  }

  /// Protects the entry with [id] from eviction until [until].
  @internal
  void protect(String id, DateTime until) {
    final current = _protected[id];
    if (current == null || until.isAfter(current)) _protected[id] = until;
  }

  /// Ends the protection of the entry with [id].
  @internal
  void unprotect(String id) => _protected.remove(id);

  /// Calls [release] once [until] passed: when a later call of this or
  /// [trim] finds that it did. Returns a function that calls it at once
  /// (and not later).
  @internal
  void Function() releaseBy(DateTime until, void Function() release) {
    _releaseDue(now());
    final item = _Release(until, release);
    _releases.add(item);
    return () {
      if (_releases.remove(item)) release();
    };
  }

  /// The releases of [releaseBy] still to call.
  final _releases = <_Release>{};

  void _releaseDue(DateTime time) {
    final due = [
      for (final item in _releases)
        if (!item.until.isAfter(time)) item,
    ];
    for (final item in due) {
      _releases.remove(item);
      item.release();
    }
  }

  /// Cancels every request in progress, stops background work, and closes
  /// the store and the HTTP client this cache created. Requests in
  /// progress fail with [NetCacheCancelledException]. Bodies that arrived
  /// whole are still stored: it waits up to 5 seconds for them before it
  /// closes the store, and those not stored by then are dropped. On the web, an
  /// upload (a `MultipartRequest` or a `StreamedRequest`) that the HTTP client
  /// already has can go on, also after its future has failed: loading the page
  /// again ends it.
  ///
  /// A later call returns when the first one does: once it returns, the
  /// store is closed (a `DiskStore` released its directory), whichever
  /// call the app waits for. It waits 10 seconds at most, with a warning in
  /// the log, and returns then while the first call goes on (a store that
  /// takes longer to close, or a first call made under the fake clock of a
  /// test that no longer runs, which does not end). A call made from within
  /// the first one, or from a timer or future that code it runs started (a
  /// store that closes its cache when it closes, [onError], an `onLog`),
  /// returns at once, as before. One that the first call waits for does not
  /// end before the 10 seconds either: a listener of [updates] that awaits
  /// this inside an `await for` loop over [updates] holds the stream that
  /// the first call closes.
  ///
  /// Before it closes the store, it waits, within the same 5 seconds, for
  /// the [remove] and [removeWhere] calls in progress, also those called
  /// right before it and not waited for: what they remove is removed
  /// before the store closes, which writes it. One that has not ended by
  /// then stops, and returns what it removed, with a warning in the log;
  /// for a [removeWhere] with `forSignOut`, [onError] gets an error with
  /// [NetCacheStoreException.incompleteClear] instead, and the mark of
  /// the removal stays (see [removeWhere]).
  /// Wait for your other calls in progress ([put], [entries] and the
  /// like) before you call this: one that is still at work may fail with
  /// a [StateError], and what it changes once a `DiskStore` began to
  /// write for the last time (while it writes, or afterwards, while it
  /// waits for its files to be deleted) may not be written (see
  /// `DiskStore.close`).
  ///
  /// Before it closes the store, it waits for every discard in progress
  /// within the same 5 seconds: what the downloads that it cancelled
  /// wrote, and what a sign-out ([clearAuthorized], [clear]) that it cut
  /// short was discarding, is gone when it returns (the temporary files
  /// of a `DiskStore`). With a store that does not end a discard, it
  /// closes the store after the 5 seconds, with a warning in the log, and
  /// what was written goes when the discard ends, or when the store is
  /// opened next. A [clearAuthorized] or [clear] in progress removes
  /// what is stored before the store closes; if it has not come to that
  /// within the 5 seconds (one that was called under the fake clock of a
  /// test that no longer runs, for example), the store closes with a
  /// warning in the log, and responses of authorized requests may still
  /// be stored: call [clearAuthorized] again when the cache is opened
  /// next. What a sign-out could not remove (see [clearAuthorized]) is
  /// tried once more, within the same 5 seconds; when some of it is still
  /// there, or that removal did not end (the store is then asked nothing
  /// more once it closes), or more than 1,000 could not be removed at
  /// once and no [clear] worked since, [onError] gets a
  /// [NetCacheStoreException] with
  /// [NetCacheStoreException.incompleteClear] that says so: call
  /// [clearAuthorized] when the cache is opened next, before anything
  /// reads it. What a [removeWhere] with `forSignOut` could not remove is
  /// tried once more in the same way (see [removeWhere]): when some of it
  /// is still there, or that removal did not end, [onError] gets such an
  /// error with [CacheClearScope.all].
  ///
  /// What is not covered: a discard that started under the cache's write lock
  /// before the close holds that lock while it lasts, so a store that never
  /// ends it keeps the cache from closing, as a store whose commit never ends
  /// does. Such a discard is that of a response which [clear],
  /// [clearAuthorized], or a method or response that removes or replaces it,
  /// kept from being stored; of a response whose commit failed; and of a [put]
  /// or [putStream] that waited for the lock when the cache closed. In the same
  /// way, a sign-out ([clearAuthorized], [clear], or the start of a
  /// [removeWhere] with `forSignOut`, which has the store mark its removal), or
  /// a [flush] that removes again what a [clearAuthorized] could not remove,
  /// whose store never ends a removal, the mark, the delete of a file, or the
  /// write or sync of its index file, holds that lock, and keeps the cache from
  /// closing: the limit of 5 seconds does not cut it. So does the commit of a
  /// response or a [put] under the id of an entry that a [removeWhere] with
  /// `forSignOut` is removing, when the store never ends that removal (or its
  /// read of the entry): the commit waits for it under that lock.
  Future<void> close() async {
    if (_closeEnded || Zone.current[_closingKey] != null) return;
    if (_closed) return _afterFirstClose();
    try {
      await runZoned(_closeOnce, zoneValues: {_closingKey: true});
    } finally {
      _closeEnded = true;
      for (final waiter in _closeWaiters) {
        waiter.complete();
      }
      _closeWaiters.clear();
    }
  }

  /// Whether the first call of [close] ended.
  bool _closeEnded = false;

  /// The key of the zone of the first call of [close], of this cache (the
  /// first call of another one, made within it, has its own): a call made
  /// within it does not wait for it.
  final _closingKey = Object();

  /// The later calls of [close] that wait for the first one.
  final _closeWaiters = <Completer<void>>[];

  /// A later call of [close]: it waits for the first one in its own zone
  /// (the future of the first one completes in the zone of that call,
  /// which may be the fake clock of a test that no longer runs), within 10
  /// seconds: longer than the 5 seconds that the first one waits for the
  /// work in progress before it closes the store.
  Future<void> _afterFirstClose() async {
    final waiter = Completer<void>();
    _closeWaiters.add(waiter);
    final timer = Timer(const Duration(seconds: 10), () {
      if (waiter.isCompleted) return;
      _closeWaiters.remove(waiter);
      // Before the log, which may throw.
      waiter.complete();
      _log(
        LogLevel.warning,
        'close did not wait longer than 10 s for the close called before '
        'it, which goes on',
      );
    });
    try {
      await waiter.future;
    } finally {
      timer.cancel();
    }
  }

  Future<void> _closeOnce() async {
    _closed = true;
    _closing.complete();
    // At once: a store of this isolate that opens the directory of this
    // one meanwhile waits for its close (see CloseAwareStore).
    try {
      if (_store case final CloseAwareStore store) store.closeStarted();
    } on Object catch (error, stack) {
      _reportError(
        NetCacheStoreException('Telling the store of the close failed', error),
        stack,
      );
    }
    unawaited(_clearsElsewhere.cancel());
    // The requests that wait for the removal of a sign-out stop waiting
    // (see _removalsEnded), and fail as cancelled.
    for (final wait in [..._removalWaits]) {
      if (!wait.isCompleted) wait.complete();
    }
    // One limit for every wait below.
    final limit = Completer<void>();
    final timer = Timer(const Duration(seconds: 5), limit.complete);
    try {
      await _closeWithin(limit.future);
    } finally {
      timer.cancel();
    }
  }

  Future<void> _closeWithin(Future<void> limit) async {
    var expired = false;
    unawaited(limit.then((_) => expired = true));
    for (final ref in _aborts) {
      final completer = ref.target;
      if (completer != null && !completer.isCompleted) completer.complete();
    }
    _aborts.clear();
    _limiter.failWaiting(NetCacheCancelledException());
    final pending = [
      for (final shared in _inFlight.values) shared.done,
      // Bodies that arrived whole, some of fetches not shared, are stored.
      for (final key in _pendingCommits.values) ...key.commits.keys,
    ];
    if (!await _within(limit, Future.wait(pending))) {
      _log(
        LogLevel.warning,
        'close did not wait longer than 5 s for the requests in progress '
        'and the responses that were read and are not stored yet; these '
        'are not stored',
      );
    }
    // Every write ends before the store closes: what the downloads that
    // this close cancelled wrote is discarded (at once, or, for a part
    // that would have been kept, at its turn under the lock, which does
    // not wait for the discard: see _discardUnderLock), and so is what a
    // sign-out was discarding when this close ended its wait. For what is
    // left of the limit.
    final writes = [..._writes];
    if (!await _within(
          limit,
          Future.wait([for (final write in writes) write.ended]),
        ) &&
        // Not for a body that still waits to be stored: the warning above
        // was about it.
        writes.any((w) => w.discarding != null || w.keeping != null)) {
      _log(
        LogLevel.warning,
        'close did not wait longer than 5 s for the store to discard what '
        'the cancelled downloads wrote; it goes when the discards end, or '
        'when the store is opened next',
      );
    }
    // The sign-outs in progress remove what is stored before the store
    // closes (see _afterStoppingWrites): this waits until each has its
    // removal in the queue of the lock, ahead of the close of the store
    // below. Without it the order would rest on how many microtasks each
    // side takes, and on their zones: a sign-out that was called in a
    // zone whose microtasks run later than those of this close (under the
    // fake clock of a test, for example), with no write to stop, would
    // queue its removal after the close of the store, and find nothing.
    // Within the limit, like the other waits: a sign-out whose zone no
    // longer runs never queues its removal.
    var removalsQueued = true;
    while (_signOutsStarting.isNotEmpty) {
      if (!await _within(limit, Future.wait([..._signOutsStarting]))) {
        removalsQueued = false;
        _log(
          LogLevel.warning,
          'close did not wait longer than 5 s for a clearAuthorized or clear '
          'in progress to remove what is stored: responses of authorized '
          'requests may still be stored; call clearAuthorized again when '
          'the cache is opened next',
        );
        break;
      }
    }
    // The removals called before this ([remove], [removeWhere], also in
    // the same turn, not waited for) remove what they list before the
    // store closes, and the store writes it when it closes. Within the
    // limit: once the store closes, they stop, and return what they
    // removed.
    if (_removalsInProgress.isNotEmpty &&
        !await _within(limit, Future.wait([..._removalsInProgress]))) {
      if (_signOutRemovals > 0) {
        // The mark of all stays (see _clearsMayBeDone), also when the
        // removal ends before the store closes: as this tells.
        _signOutRemovalLeft = true;
        _signOutRemovalToldAtClose = true;
        // Whether their marks were written (none while a call waits for
        // the lock, or when the store failed to write it).
        final running = [
          for (final test in _signOutTests)
            if (test.running) test,
        ];
        _reportError(
          NetCacheStoreException.incompleteClear(
            _whenOpenedNext(
              'close did not wait longer than 5 s for the removals in '
              'progress (remove, removeWhere), one of them for a sign-out '
              '(removeWhere with forSignOut): what they did not remove may '
              'still be stored',
              running,
            ),
            CacheClearScope.all,
          ),
          StackTrace.current,
        );
      } else {
        _log(
          LogLevel.warning,
          'close did not wait longer than 5 s for the removals in progress '
          '(remove, removeWhere; or the store letting the mark of a removal '
          'for a sign-out go, once that removal ended): what they did not '
          'remove may still be stored',
        );
      }
    }
    // What removals for a sign-out could not remove, once more, as they
    // remove (not under the lock). Within the limit: the store closes
    // below, which cuts it. Not the tests of the removals that still run
    // (see above).
    final keptTests = [
      for (final test in _signOutTests)
        if (!test.running) test,
    ];
    if (keptTests.isNotEmpty) {
      final retried = expired
          ? null
          : _removeSignOutLeftoversAgain(closing: true);
      if (retried == null || !await _within(limit, retried)) {
        _signOutTestsToldAtClose = true;
        _reportError(
          NetCacheStoreException.incompleteClear(
            _whenOpenedNext(
              'close did not wait longer than 5 s for the removal of what '
              '${_keptBy(keptTests)} could not remove',
              keptTests,
            ),
            CacheClearScope.all,
          ),
          StackTrace.current,
        );
      }
    }
    // The files of getFile that a sign-out could not delete, once more.
    if (!expired && _clearSteps.isNotEmpty) {
      await _within(limit, _runClearSteps(null, closing: true));
    }
    await _writeLock.run(() async {
      // What sign-outs could not remove, once more before the store
      // closes (it may write the removal when it closes). Within the
      // limit: a store whose removal does not end does not keep the cache
      // open (it is asked nothing more once it closes, and what ends
      // later is not told: see _removeAuthorized and _tellLeftovers), and
      // the removal is not started once the limit is over.
      if (_hasLeftovers) {
        final retried = expired
            ? null
            : _removeLeftoversAgain(closing: true).then(
                (_) {},
                onError: (Object error, StackTrace stack) {
                  if (_storeClosing) {
                    _log(
                      LogLevel.debug,
                      'After close: could not update the cache ($error)',
                    );
                    return;
                  }
                  _reportError(
                    NetCacheStoreException.incompleteClear(
                      'Removing what a sign-out could not remove failed '
                      'before the cache closed: the store may return those '
                      'responses when it is opened next (call '
                      'clearAuthorized then, before anything reads the '
                      'cache)',
                      CacheClearScope.authorized,
                      error,
                    ),
                    stack,
                  );
                },
              );
        if (retried == null || !await _within(limit, retried)) {
          _reportError(
            NetCacheStoreException.incompleteClear(
              'close did not wait longer than 5 s for the removal of what a '
              'sign-out could not remove: the store may return those '
              'responses when it is opened next (call clearAuthorized then, '
              'before anything reads the cache)',
              CacheClearScope.authorized,
            ),
            StackTrace.current,
          );
        }
      }
      // The removals of the sign-outs ran in their turns before this one:
      // the mark of the store may go once the store wrote them, as it
      // does when it closes. Not once the limit is over: that store is
      // asked nothing more.
      if (!expired && removalsQueued) {
        await _clearsMayBeDone(closing: true);
      }
      _storeClosing = true;
      try {
        await _store.close();
      } on Object catch (error, stack) {
        _reportError(
          NetCacheStoreException('Closing the store failed', error),
          stack,
        );
      }
    });
    await _changes.close();
    if (_ownsClient) _client?.close();
    _client = null;
  }

  /// Waits for [work], until [limit] completes at most; whether [work]
  /// ended.
  Future<bool> _within(Future<void> limit, Future<void> work) async {
    var ended = false;
    await Future.any([work.then((_) => ended = true), limit]);
    return ended;
  }

  // ---------------------------------------------------------------------
  // Helpers
  // ---------------------------------------------------------------------

  Future<CacheEntry?> _lookup(Object target) async {
    final key = keyFor(target);
    final variants = _withoutLeftovers(
      await _guardStore(
        () => _store.variants(key),
        const <CacheEntry>[],
        'read the cache',
      ),
    );
    if (variants.isEmpty) return null;
    final headers = target is http.BaseRequest
        ? _headerMap(target.headers)
        : _headerMap(const {});
    return _select(variants, headers) ??
        (target is http.BaseRequest ? null : _newest(variants));
  }

  /// The newest of [variants], preferring responses to GET.
  CacheEntry? _newest(List<CacheEntry> variants) {
    CacheEntry? best;
    for (final v in variants) {
      if (_sharedForbids(v)) continue;
      final better =
          best == null ||
          (best.method != 'GET' && v.method == 'GET') ||
          (best.method == v.method &&
              v.responseTime.isAfter(best.responseTime));
      if (better) best = v;
    }
    return best;
  }

  /// The newest of [variants] that a request with [headers] selects: a
  /// GET request, or a POST request with `CachePost` identified by [post]
  /// (see [CacheEntry.postRequest]).
  CacheEntry? _select(
    List<CacheEntry> variants,
    Map<String, String> headers, [
    String? post,
  ]) {
    CacheEntry? best;
    // The hashes of the values of the request, by header name: each is
    // computed once for the variants (and kept no longer than this).
    final hashes = <String, String?>{};
    for (final variant in variants) {
      if (!_matches(variant, headers, post, hashes) ||
          _sharedForbids(variant)) {
        continue;
      }
      if (best == null || variant.responseTime.isAfter(best.responseTime)) {
        best = variant;
      }
    }
    return best;
  }

  /// Whether a request with [headers] (and [post]) selects [entry]: the
  /// hash of each of its values that the `Vary` of [entry] names is the
  /// one that [entry] keeps (see [varyValueHash]). [hashes] keeps the
  /// hashes of a lookup that compares several entries.
  bool _matches(
    CacheEntry entry,
    Map<String, String> headers, [
    String? post,
    Map<String, String?>? hashes,
  ]) {
    final vary = entry.headers['vary'];
    if (vary != null && splitHeaderList(vary).any((v) => v.trim() == '*')) {
      return false;
    }
    if (entry.varyValues[CacheEntry.postRequest] != post) return false;
    for (final MapEntry(:key, :value) in entry.varyValues.entries) {
      if (key == CacheEntry.postRequest) continue;
      final hash = hashes == null
          ? _varyHashOf(headers[key])
          : hashes.putIfAbsent(key, () => _varyHashOf(headers[key]));
      if (hash != value) return false;
    }
    return true;
  }

  /// The hash that an entry keeps of the value [value] of a request
  /// header (see [varyValueHash]), or null when the header is absent.
  static String? _varyHashOf(String? value) {
    final normalized = _normalizeHeaderValue(value);
    return normalized == null ? null : varyValueHash(normalized);
  }

  bool _acceptsFresh(CacheControl requestCc, Freshness fr) {
    final maxAge = requestCc.maxAge;
    if (maxAge != null && fr.currentAge > Duration(seconds: maxAge)) {
      return false;
    }
    final minFresh = requestCc.minFresh;
    if (minFresh != null && fr.remaining < Duration(seconds: minFresh)) {
      return false;
    }
    return true;
  }

  /// Why a shared cache may not store a response with [cc] to a request
  /// that is [authorized] or not (RFC 9111 3 and 3.5), or null when it may.
  static NotStoredReason? _sharedRule(CacheControl cc, bool authorized) {
    if (cc.has('private')) return NotStoredReason.private;
    if (authorized &&
        !cc.has('public') &&
        !cc.has('s-maxage') &&
        !cc.mustRevalidate) {
      return NotStoredReason.authorized;
    }
    return null;
  }

  /// Whether a shared cache may not return [entry], which a private cache
  /// may have stored.
  bool _sharedForbids(CacheEntry entry) =>
      shared &&
      _sharedRule(
            CacheControl.parse(entry.headers['cache-control']),
            entry.authorized,
          ) !=
          null;

  /// Whether `Set-Cookie` headers are stored (never in a shared cache).
  bool get _keepsSetCookie => storeSetCookie && !shared;

  /// Why a response may not be stored, or null when it may.
  NotStoredReason? _whyNotStorable(
    int status,
    Map<String, String> headers,
    CacheControl responseCc,
    CacheControl requestCc,
    bool authorized, {
    bool post = false,
  }) {
    if (requestCc.noStore || responseCc.noStore) return NotStoredReason.noStore;
    if (status < 200 || status == 206 || status == 304) {
      return NotStoredReason.notCacheable;
    }
    // A stored POST response is never revalidated, so no-cache would make
    // it useless.
    if (post && (status > 299 || responseCc.noCache)) {
      return NotStoredReason.notCacheable;
    }
    if (shared) {
      final reason = _sharedRule(responseCc, authorized);
      if (reason != null) return reason;
    } else if (authorized &&
        storeAuthorizedResponses == AuthorizedStorage.none) {
      return NotStoredReason.authorized;
    }
    final vary = headers['vary'];
    if (vary != null && splitHeaderList(vary).any((v) => v.trim() == '*')) {
      return NotStoredReason.notCacheable;
    }
    if (post ||
        hasExplicitFreshness(headers, responseCc, shared: shared) ||
        heuristicFreshnessStatuses.contains(status)) {
      return null;
    }
    return NotStoredReason.notCacheable;
  }

  Map<String, String?> _varyValues(
    String? vary,
    Map<String, String> requestHeaders,
  ) {
    if (vary == null) return const {};
    return {
      for (final name in splitHeaderList(vary))
        if (name.trim().isNotEmpty && name.trim() != '*')
          name.trim().toLowerCase(): _normalizeHeaderValue(
            requestHeaders[name.trim()],
          ),
    };
  }

  Map<String, String> _storedHeaders(Map<String, String> headers) {
    final connectionListed = <String>{
      for (final name in splitHeaderList(headers['connection'] ?? ''))
        name.trim().toLowerCase(),
    };
    return {
      for (final MapEntry(:key, :value) in headers.entries)
        if (!_hopByHop.contains(key.toLowerCase()) &&
            !connectionListed.contains(key.toLowerCase()) &&
            key.toLowerCase() != 'content-encoding' &&
            key.toLowerCase() != 'content-length' &&
            (_keepsSetCookie || key.toLowerCase() != 'set-cookie'))
          key.toLowerCase(): value,
    };
  }

  CacheInfo _infoFor(
    CacheEntry entry,
    Freshness fr,
    CacheSource source, {
    StaleReason? staleReason,
    CacheControl? requestCc,
  }) => CacheInfo(
    source: source,
    cacheKey: entry.key,
    freshUntil: fr.freshUntil,
    isStale: staleReason != null,
    staleReason: staleReason,
    requiresRevalidation: fr.noCache || (fr.mustRevalidate && !fr.isFresh),
    staleWhileRevalidateUntil: fr.staleWhileRevalidateUntil,
    staleIfErrorUntil: _staleIfErrorUntil(fr, requestCc),
    age: fr.currentAge,
    storedAt: entry.storedAt,
    lastAccessedAt: entry.lastAccessedAt,
    etag: entry.etag,
    lastModified: entry.lastModified,
    isHeuristicFreshness: fr.heuristic,
    storedWithAuthorization: entry.authorized,
    size: entry.size,
    isStored: true,
  );

  DateTime? _staleIfErrorUntil(Freshness fr, CacheControl? requestCc) {
    if (fr.forbidsStale) return null;
    final fromRequest = requestCc?.staleIfError;
    final sie = _maxDuration(
      fr.staleIfError,
      fromRequest == null ? null : Duration(seconds: fromRequest),
    );
    return sie == null ? null : fr.freshUntil.add(sie);
  }

  Future<int> _removeKey(
    String key,
    CacheChangeType type, {
    bool superseded = false,
  }) async {
    // A response for the key that was read and is not stored yet is not
    // stored after this ([superseded]: the caller saw to it).
    if (!superseded) await _afterSuperseding(_supersede(key));
    // Not one that a sign-out could not remove (see removeWhere).
    final listedAt = _entryRemovals;
    final goes = _storedUntilNow();
    final variants = _withoutLeftovers(
      await _guardStore(
        () => _store.variants(key),
        const <CacheEntry>[],
        'read the cache',
      ),
    );
    var removed = 0;
    for (final variant in variants) {
      if (_storeClosing) break;
      if (await _guardStore(
        () => _removeOnce(variant.id, listedAt, goes: goes),
        false,
        'update the cache',
      )) {
        removed++;
      }
    }
    if (!_storeClosing && !_leftoverPartials.contains(key)) {
      await _removePartial(key);
    }
    if (removed > 0) _emit(CacheChange(key: key, type: type));
    return removed;
  }

  _RememberedError? _rememberedError(String key) {
    final remembered = _negative[key];
    if (remembered == null) return null;
    if (!remembered.until.isAfter(now())) {
      _negative.remove(key);
      return null;
    }
    return remembered;
  }

  /// Drops the remembered 404 or 410 of [key] when its origin answers a
  /// request that may write to the cache with [status]: the remembered
  /// answer says that the URL is not there, and any other answer than a
  /// 404, a 410 (which replaces it once it is read, when it is remembered
  /// too) or a server error, which says nothing about the URL, takes its
  /// place, whether it is stored or not. (A 404 or 410 that is still
  /// arriving then is remembered once it was read: its body ended last.)
  void _forgetError(String key, int status) {
    if (status != 404 && status != 410 && status < 500) _negative.remove(key);
  }

  void _rememberError(
    String key,
    http.BaseResponse response,
    Uint8List body, {
    required bool authorized,
  }) {
    _negative.remove(key);
    _negative[key] = _RememberedError(
      statusCode: response.statusCode,
      reasonPhrase: response.reasonPhrase,
      headers: _storedHeaders(response.headers),
      body: body,
      storedAt: now(),
      until: now().add(freshness.errorCacheDuration),
      authorized: authorized,
    );
    while (_negative.length > 256) {
      _negative.remove(_negative.keys.first);
    }
  }

  CachedStreamedResponse _serveRemembered(
    _Request r,
    _RememberedError remembered,
  ) {
    _stats = _stats.add(hits: 1, cacheBytes: remembered.body.length);
    return CachedStreamedResponse(
      Stream.value(remembered.body),
      remembered.statusCode,
      cacheInfo: CacheInfo(
        source: CacheSource.cache,
        cacheKey: r.key,
        freshUntil: remembered.until,
        size: remembered.body.length,
      ),
      url: r.url,
      contentLength: remembered.body.length,
      request: r.original,
      headers: {
        ...remembered.headers,
        'content-length': '${remembered.body.length}',
        'age': '${_ageSeconds(now().difference(remembered.storedAt))}',
      },
      reasonPhrase: remembered.reasonPhrase,
    );
  }

  Future<T> _guardStore<T>(
    Future<T> Function() operation,
    T fallback,
    String action,
  ) async {
    try {
      return await operation();
    } on Object catch (error, stack) {
      if (_storeClosing) {
        // Work that ends after close finds the store closed: expected.
        _log(LogLevel.debug, 'After close: could not $action ($error)');
        return fallback;
      }
      _reportError(
        error is NetCacheException
            ? error
            : NetCacheStoreException('Could not $action', error),
        stack,
      );
      return fallback;
    }
  }

  void _reportError(Object error, StackTrace stack) {
    _log(LogLevel.warning, error.toString(), error: error, stackTrace: stack);
    _callOnError(error, stack);
  }

  void _callOnError(Object error, StackTrace stack) {
    final handler = onError;
    if (handler == null) return;
    try {
      handler(error, stack);
    } on Object catch (e, s) {
      _log(LogLevel.error, 'onError threw', error: e, stackTrace: s);
    }
  }

  void _log(
    LogLevel level,
    String message, {
    Object? error,
    StackTrace? stackTrace,
  }) {
    logMessage(
      enabled: logLevel,
      handler: _onLog,
      package: 'net_cache',
      level: level,
      message: message,
      time: _clock(),
      error: error,
      stackTrace: stackTrace,
    );
  }

  void _emit(CacheChange change) {
    if (!_changes.isClosed) _changes.add(change);
  }

  /// A cancellation signal for one request: it completes when one of
  /// [triggers] completes or the cache closes.
  ///
  /// The cache holds the signal only weakly, so a finished request leaves
  /// nothing behind (a listener on a long-lived future would).
  Future<void> _combineAbort(List<Future<void>?> triggers) {
    final completer = Completer<void>();
    void done(void _) {
      if (!completer.isCompleted) completer.complete();
    }

    // The request holds the future; the future keeps the completer alive.
    _abortOwners[completer.future] = completer;
    _aborts.add(WeakReference(completer));
    if (_aborts.length >= _pruneAbortsAt) {
      _aborts.removeWhere((ref) {
        final target = ref.target;
        return target == null || target.isCompleted;
      });
      _pruneAbortsAt = max(256, _aborts.length * 2);
    }
    for (final trigger in triggers) {
      trigger?.then(done, onError: (Object _) => done(null));
    }
    return completer.future;
  }
}

/// A request in progress, with the values the steps share.
final class _Request {
  _Request({
    required this.original,
    required this.method,
    required this.url,
    required this.key,
    required this.headers,
    required this.policy,
    required this.client,
    required this.abort,
    this.resolveUrl,
    this.headersBuilder,
    this.maxRetries,
    this.fileExtension,
  });

  final http.BaseRequest original;
  final String method;
  final Uri url;
  final String key;
  final Map<String, String> headers;
  final CachePolicy policy;
  final UrlResolver? resolveUrl;
  final HeadersBuilder? headersBuilder;
  final http.Client client;
  final Future<void> abort;
  final int? maxRetries;
  final String? fileExtension;

  /// Whether a failed attempt (an exception or a status code) is returned
  /// without the retries, because a stale response stands in for it.
  bool Function(Object failure)? keepsFailure;

  CacheControl requestCc = CacheControl.empty;
  bool writeAllowed = false;

  /// Whether the request reads nothing of the store: it came during the
  /// removal of a sign-out that did not end in time (see
  /// `NetCache._afterRemovals`).
  bool skipsStore = false;

  /// The value of `_authorizedGeneration` when the request was made.
  int authorizedGeneration = 0;

  /// The value of `_signOutTestsKept` when the request was made: a
  /// response that it stores does not count as one of the next user for
  /// the removals for a sign-out that started later (see `_storedAt`).
  int signOutTestsKept = 0;

  /// What is known of [authorized], also to the copies of the request.
  AuthorizedMark mark = AuthorizedMark();

  /// Whether the request is an authorized one, as far as is known (see
  /// `NetCache._isAuthorized`).
  bool get authorized => mark.authorized ?? false;
  set authorized(bool value) => mark.authorized = value;

  /// `NetCache.signOuts` when the request was made.
  int signOuts = 0;

  /// The value of `_nextSignOutTest` when the request was made (see
  /// `NetCache._endedBySignOut`).
  _SignOutTestPlace? nextSignOutTest;

  /// Whether it writes at the server: not a GET or another safe request, nor
  /// a POST with `CachePost`. No request that does is copied.
  bool writes = false;

  /// Whether the request waits behind normal requests for a connection (a
  /// prefetch or a background revalidation).
  bool lowPriority = false;
  Uri? resolvedUrl;
  Map<String, String>? _built;

  /// Set for a POST request with `CachePost`.
  _Post? post;

  /// The byte range of a `Range` request that a stored body can answer.
  ByteRange? range;

  /// The headers sent to the network: the request's own and those of
  /// [headersBuilder] once built.
  Map<String, String> get networkHeaders {
    final built = _built;
    if (built == null || built.isEmpty) return headers;
    return _headerMap({...headers, ...built});
  }

  Future<void> buildHeaders() async {
    if (_built != null) return;
    final builder = headersBuilder;
    _built = builder == null ? const {} : await builder();
  }

  /// A copy of the request, with [withoutRange] also without its `Range`
  /// header (the range to answer from a stored body stays).
  _Request copyWith({
    CachePolicy? policy,
    Future<void>? abort,
    bool withoutRange = false,
  }) {
    final copy = _Request(
      original: original,
      method: method,
      url: url,
      key: key,
      headers: withoutRange ? (_headerMap(headers)..remove('range')) : headers,
      policy: policy ?? this.policy,
      client: client,
      abort: abort ?? this.abort,
      resolveUrl: resolveUrl,
      headersBuilder: headersBuilder,
      maxRetries: maxRetries,
      fileExtension: fileExtension,
    );
    copy
      .._built = _built
      ..keepsFailure = keepsFailure
      ..requestCc = requestCc
      ..writeAllowed = writeAllowed
      ..skipsStore = skipsStore
      ..resolvedUrl = resolvedUrl
      ..authorizedGeneration = authorizedGeneration
      ..signOutTestsKept = signOutTestsKept
      ..signOuts = signOuts
      ..mark = mark
      ..nextSignOutTest = nextSignOutTest
      ..lowPriority = lowPriority
      ..post = post
      ..range = range;
    return copy;
  }
}

/// A POST request whose response is stored (see `CachePost`).
final class _Post {
  _Post({
    required this.body,
    required this.digest,
    required this.marker,
    required this.freshFor,
  });

  final Uint8List body;

  /// The SHA-256 of the method, the headers of the key and [body].
  final String digest;

  /// The value of [CacheEntry.postRequest]: [digest], or empty with a
  /// `cacheKey`.
  final String marker;

  final Duration freshFor;
}

/// What a shared fetch produced.
sealed class _Outcome {}

final class _NotModified extends _Outcome {
  _NotModified(this.updated);

  final CacheEntry updated;
}

final class _Body extends _Outcome {
  _Body(this.response, this.info, this.authorized);

  final http.StreamedResponse response;
  final CacheInfo info;

  /// Whether the body is that of an authorized request (see
  /// [NetCache.fromAuthorizedRequest]).
  final bool authorized;
}

/// The entry that a response of [NetCache.send] was served from, or (for
/// a response from the network) is stored as.
final _entryOfResponse = Expando<Future<CacheEntry?>>();

/// Whether a response of [NetCache.send] is that of an authorized request
/// (see [NetCache.fromAuthorizedRequest]).
final _authorizedResponse = Expando<bool>();

/// See [NetCache.markWith].
final _authorizedMark = Expando<AuthorizedMark>();

/// A release that [NetCache.releaseBy] calls when its time passed.
final class _Release {
  _Release(this.until, this.release);

  final DateTime until;
  final void Function() release;
}

/// Thrown by [NetCache._serveStored] when a stored response that was to
/// stand in for a failed request was stored again as one that cannot.
final class _NoStandIn {
  const _NoStandIn();
}

/// One network fetch shared by the identical requests that arrive before
/// its response headers.
/// The bodies of a key whose readers have them already (see
/// `_SharedFetch.closeReaders`) and that are not stored yet.
final class _PendingKey {
  /// Advanced by what removes or stores the responses of the key without
  /// waiting for these bodies, which are then not stored (see
  /// `NetCache._supersededSince`).
  int generation = 0;

  /// The commits of the bodies, each with the URL its body came from.
  final commits = <Future<void>, Uri>{};
}

/// The write of a body to the store, from before its writer opens until
/// the body is committed, kept as the part of an interrupted download, or
/// discarded.
///
/// The rule for the body of an authorized request: from before its writer
/// opens until what the writer wrote is committed, kept as a part, or
/// gone (its discard has ended), the write is in the set that a sign-out
/// stops and waits for (`NetCache._authorizedWrites`; it leaves the set at
/// the end of `NetCache._deliverBody`, or when a sign-out gave up on it,
/// see below). A sign-out leaves alone
/// only a commit, or the keep of a part, that passed its check under the
/// write lock: the removal of the sign-out comes after it under the lock,
/// and removes what it stored. The wait of a sign-out has a limit: a write
/// whose discard has not ended by then is forgotten, and what it wrote
/// goes when the discard ends, or when the store is opened next.
///
/// The ways a write ends, each of which keeps the rule: the writer does
/// not open (nothing was written); it is discarded once it is open, as the
/// user signed out meanwhile; it is discarded while the body arrives (a
/// write that failed, a body too large, a sign-out); the readers leave or
/// the network fails, and it is discarded or kept as a part; the body ends
/// and it is committed, or dropped at its commit; the cache closes, which
/// cancels the download.
///
/// The rule of `close`: before it closes the store, it waits for every
/// write to end ([ended]: the discards in progress, also those that a
/// sign-out started, and the keeps of the parts of the downloads that it
/// cancelled, which are dropped at their turn under the lock), within
/// its 5 seconds; a discard under the lock of a cache that closes does
/// not hold the lock (`NetCache._discardUnderLock`).
///
/// The states of a write, as cases of the rule:
///
/// 1. not opened, as the response has not come: never opened (the
///    request sees that the user signed out);
/// 2. opening: discarded once it is open ([opened]);
/// 3. written, as the body arrives: stopped and discarded ([stop]);
/// 4. the body ended, and its commit is not under the write lock yet (its
///    files are made ready, it waits for an older body of its key, or it
///    waits for the lock): discarded ([stop]);
/// 5. its commit writes under the lock ([underLock]): left alone;
/// 6. the part of an interrupted download is kept ([keeping]): as 4
///    before the lock, as 5 under it;
/// 7. being discarded already ([discarding]), while the body is still
///    delivered: the same discard;
/// 8. being discarded, after the delivery ended (the readers left, the
///    network failed, a write failed): the same discard ([settled]).
///
/// The sign-out waits for the discard in 2, 3, 4, 6, 7 and 8. The tests of
/// test/sign_out_test.dart follow this list.
final class _BodyWrite {
  /// Stops the write and discards what was written, unless it is being
  /// stored under the write lock; set once the writer is open.
  Future<void> Function()? stop;

  final _opened = Completer<void>();

  /// The writer is open, or it was discarded because the user signed out
  /// while it opened.
  void opened() {
    if (!_opened.isCompleted) _opened.complete();
  }

  /// The discard of the writer, once it was asked (see
  /// `NetCache._discard`).
  Future<void>? discarding;

  /// Whether the commit of the body, or the keep of its part, passed its
  /// check under the write lock: it writes to the store, and is no longer
  /// stopped.
  bool underLock = false;

  /// The keep of the part of an interrupted download, which can go on
  /// after the delivery of the body ended.
  Future<void>? keeping;

  /// Completes once neither [keeping] nor [discarding] goes on: what the
  /// writer wrote is kept, or gone.
  Future<void> settled() async {
    final keeping = this.keeping;
    if (keeping != null) await keeping;
    final discarding = this.discarding;
    if (discarding != null) await discarding;
  }

  /// Stops the write; completes once what was written is discarded.
  Future<void> stopNow() => stop?.call() ?? _opened.future;

  final _ended = Completer<void>();

  /// Completes once the delivery of the body ended and [settled]
  /// completed: nothing of the write goes on.
  Future<void> get ended => _ended.future;

  /// The write ended (see [ended]).
  void end() => _ended.complete();
}

final class _SharedFetch {
  _SharedFetch(this.key, this.mark);

  final String key;

  /// Of the request that the fetch sends (see [_Request.authorized]).
  final AuthorizedMark mark;

  final _participants = <_Participant>{};
  final _abort = Completer<void>();
  final _done = Completer<void>();
  _Outcome? _outcome;
  Object? _error;
  StackTrace? _stack;
  bool bodyStarted = false;
  bool _closed = false;
  void Function()? onAbandoned;

  /// The stored response that the fetch revalidated, once a 304 removed
  /// it from the store (see [AuthorizedStorage.memoryOnly]): it no longer
  /// stands in when the network fails.
  CacheEntry? removedEntry;

  /// The key of the same fetch without a stored response to revalidate,
  /// under which it is also shared once [removedEntry] is set, unless it
  /// was aborted or another fetch runs under it.
  String? unconditionalKey;

  /// Called when [wantsData] may have changed.
  void Function()? onFlowChanged;

  /// Reads the stored body of [entry] from [start], for a participant that
  /// fell behind the others.
  Future<StoredResponse?> Function(CacheEntry entry, int start)? readStored;

  /// Whether a participant takes more of the body: one that has less than
  /// [_maxWaitingBytes] waiting for its reader. Otherwise the download
  /// pauses, so that a reader that stopped reading (a player that buffered
  /// enough, for example) does not fill the memory. A participant that
  /// fell behind (see [_Participant._add]) wants the download to finish,
  /// once its reader took what waited.
  bool get wantsData => _participants.any((p) => p._waiting < _maxWaitingBytes);

  /// Whether the body is being stored, so that a participant that falls
  /// behind can read the rest from the store.
  bool storing = false;

  /// The body is no longer stored: the participants that fell behind have
  /// nothing to read the rest from, and fail now.
  void stopStoring() {
    storing = false;
    for (final p in _participants.toList()) {
      if (p._behind) p._failUnstored();
    }
  }

  /// Whether a participant other than [participant] keeps the download
  /// going (see [wantsData]).
  bool _readOnWithout(_Participant participant) => _participants.any(
    (p) => !identical(p, participant) && p._waiting < _maxWaitingBytes,
  );

  void _flowChanged() => onFlowChanged?.call();

  Future<void> get abortTrigger => _abort.future;

  final _promote = Completer<void>();

  /// Completes when a normal request joins, so that a low priority fetch
  /// stops waiting behind other requests.
  Future<void> get promoteTrigger => _promote.future;

  /// Gives the fetch normal priority.
  void promote() {
    if (!_promote.isCompleted) _promote.complete();
  }

  /// Whether every participant left and the fetch was aborted.
  bool get isAborted => _abort.isCompleted;

  /// Completes when the fetch ended (stored, failed or abandoned).
  Future<void> get done => _done.future;

  final _stored = Completer<CacheEntry?>();

  /// The entry that the body was stored as, or null when it was not
  /// stored. Completes when the body ended.
  Future<CacheEntry?> get stored => _stored.future;

  void _setStored(CacheEntry? entry) {
    if (!_stored.isCompleted) _stored.complete(entry);
  }

  _Participant join(Future<void> abort, Uri url) {
    // The participant holds the signal that cancels it: the cache holds it
    // weakly (see NetCache._combineAbort), and the request of a reader
    // that joined the download of another one is gone once it has its
    // response. Without this, `close` could not cancel that reader after
    // a garbage collection.
    final participant = _Participant(this, url, abort);
    _participants.add(participant);
    abort.then((_) => participant.cancel());
    return participant;
  }

  void complete(_Outcome outcome) {
    _outcome = outcome;
    for (final p in _participants.toList()) {
      p._deliver(outcome);
    }
  }

  void fail(Object error, StackTrace stack) {
    _error = error;
    _stack = stack;
    for (final p in _participants.toList()) {
      p._fail(error, stack);
    }
    _participants.clear();
  }

  void add(List<int> chunk) {
    // A participant may leave while it takes the chunk.
    for (final p in _participants.toList()) {
      p._add(chunk);
    }
    _flowChanged();
  }

  void addError(Object error, StackTrace stack) {
    _setStored(null);
    for (final p in _participants.toList()) {
      p._addError(error, stack);
    }
    _participants.clear();
  }

  /// Ends the streams of the readers once the whole body arrived, before it
  /// is stored. Those that fell behind stay: they read the rest from the
  /// store once [close] tells what was stored.
  void closeReaders() {
    if (_closed) return;
    _closed = true;
    for (final p in _participants.toList()) {
      p._close();
    }
    _participants.removeWhere((p) => p._finished);
  }

  void close({CacheEntry? stored}) {
    _setStored(stored);
    if (_closed) return;
    _closed = true;
    for (final p in _participants.toList()) {
      p._close();
    }
    _participants.clear();
  }

  void finish() {
    _setStored(null);
    if (!_done.isCompleted) _done.complete();
  }

  void _left(_Participant participant) {
    _participants.remove(participant);
    if (_participants.isEmpty && !_closed && _outcome is! _NotModified) {
      if (!_abort.isCompleted) _abort.complete();
      onAbandoned?.call();
    } else {
      _flowChanged();
    }
  }

  @override
  String toString() => '_SharedFetch($key, error: $_error, $_stack)';
}

final class _Participant {
  _Participant(this._shared, this._url, this._abort) {
    _controller = StreamController<List<int>>(
      onCancel: () {
        _rest?.cancel().ignore();
        _rest = null;
        if (!_finished) {
          _finished = true;
          _shared._left(this);
        }
      },
    );
  }

  /// Whether this participant fell behind the others: it takes no more
  /// chunks of the download, and reads the rest from the store.
  bool _behind = false;

  /// The bytes of the body added so far.
  int _added = 0;

  /// The rest of the body, read from the store when [_behind].
  StreamSubscription<List<int>>? _rest;
  bool _readingRest = false;

  final _SharedFetch _shared;
  final Uri _url;

  /// The signal that cancels this participant, held here so that it
  /// lasts as long as the participant (see [_SharedFetch.join]).
  // ignore: unused_field
  final Future<void> _abort;
  final _outcome = Completer<_Outcome>();
  late final StreamController<List<int>> _controller;
  bool _finished = false;

  /// The bytes added and not delivered to the reader yet.
  int _waiting = 0;

  Future<_Outcome> get outcome => _outcome.future;

  late final Stream<List<int>> stream = _controller.stream.map((chunk) {
    if (_readingRest) return chunk;
    final before = _waiting;
    _waiting -= chunk.length;
    if (before >= _maxWaitingBytes && _waiting < _maxWaitingBytes) {
      _shared._flowChanged();
    }
    if (_behind && _waiting == 0) unawaited(_readRest());
    return chunk;
  });

  /// Once the reader of a participant that fell behind took what waited:
  /// reads the rest of the body from the store after it is stored, or
  /// fails when it is not.
  Future<void> _readRest() async {
    if (_readingRest || _finished) return;
    _readingRest = true;
    final entry = await _shared.stored;
    if (_finished) return;
    final stored = entry == null || entry.size <= _added
        ? null
        : await _shared.readStored?.call(entry, _added);
    if (_finished) {
      stored?.body.listen(null).cancel().ignore();
      return;
    }
    if (stored == null || stored.replacedBy != null) {
      stored?.body.listen(null).cancel().ignore();
      _finished = true;
      if (entry != null && entry.size == _added) {
        unawaited(_controller.close());
        return;
      }
      _controller.addError(
        NetCacheNetworkException(
          'The reader fell behind the other readers of a response that is '
          'not stored',
          _url,
        ),
      );
      unawaited(_controller.close());
      return;
    }
    // Cancelled with the participant, or done at the end of the body.
    // ignore: cancel_subscriptions
    final rest = stored.body.listen(null);
    _rest = rest;
    _controller
      ..onPause = rest.pause
      ..onResume = rest.resume;
    if (_controller.isPaused) rest.pause();
    rest
      ..onData(_controller.add)
      ..onError(_controller.addError)
      ..onDone(() {
        _rest = null;
        if (_finished) return;
        _finished = true;
        unawaited(_controller.close());
      });
  }

  void _deliver(_Outcome outcome) {
    if (!_outcome.isCompleted) _outcome.complete(outcome);
  }

  void _fail(Object error, StackTrace stack) {
    _finished = true;
    if (!_outcome.isCompleted) _outcome.completeError(error, stack);
    unawaited(_controller.close());
  }

  void _add(List<int> chunk) {
    if (_finished || _behind) return;
    if (_waiting > 0 &&
        _waiting + chunk.length > 2 * _maxWaitingBytes &&
        _shared._readOnWithout(this)) {
      // The others keep the download going while this reader stopped (it
      // pauses when every reader has [_maxWaitingBytes] waiting): it stops
      // taking chunks, and reads the rest from the store. A reader that
      // took everything, or whose download pauses for it (no other reader
      // wants data), gets the next chunk, however large.
      if (!_shared.storing) {
        _failUnstored();
        return;
      }
      _behind = true;
      return;
    }
    _waiting += chunk.length;
    _added += chunk.length;
    if (_waiting > _largestWaiting) _largestWaiting = _waiting;
    _controller.add(chunk);
  }

  /// Fails this participant, which fell behind (or would) while the body
  /// is not stored: it has nothing to read the rest from. It leaves, so
  /// that the download goes at the pace of the readers left.
  void _failUnstored() {
    if (_finished) return;
    _finished = true;
    _rest?.cancel().ignore();
    _rest = null;
    _controller.addError(
      NetCacheNetworkException(
        'The reader fell behind the other readers of a response that is '
        'not stored',
        _url,
      ),
    );
    unawaited(_controller.close());
    _shared._left(this);
  }

  void _addError(Object error, StackTrace stack) {
    // A participant that fell behind finds that nothing was stored.
    if (_finished || _behind) return;
    _finished = true;
    _controller.addError(error, stack);
    unawaited(_controller.close());
  }

  void _close() {
    // A participant that fell behind reads the rest from the store.
    if (_finished || _behind) return;
    _finished = true;
    unawaited(_controller.close());
  }

  /// Leaves without an error (the caller uses another response).
  void leave() {
    if (_finished) return;
    _finished = true;
    unawaited(_controller.close());
    _shared._left(this);
  }

  /// Cancels this participant's request.
  void cancel() {
    if (_finished) {
      if (!_outcome.isCompleted) {
        _outcome.completeError(NetCacheCancelledException(_url));
      }
      return;
    }
    _finished = true;
    _rest?.cancel().ignore();
    _rest = null;
    if (!_outcome.isCompleted) {
      _outcome.completeError(NetCacheCancelledException(_url));
    } else {
      _controller.addError(NetCacheCancelledException(_url));
    }
    unawaited(_controller.close());
    _shared._left(this);
  }
}

/// The most bytes of a shared download that wait for a reader before the
/// download pauses (when no other reader takes more).
const _maxWaitingBytes = 4 * 1024 * 1024;

/// The most bytes that waited for a reader of a shared download, since
/// the last [debugResetLargestWaitingBytes].
@visibleForTesting
int get debugLargestWaitingBytes => _largestWaiting;
int _largestWaiting = 0;

/// Resets [debugLargestWaitingBytes].
@visibleForTesting
void debugResetLargestWaitingBytes() => _largestWaiting = 0;

final class _RememberedError {
  _RememberedError({
    required this.statusCode,
    required this.reasonPhrase,
    required this.headers,
    required this.body,
    required this.storedAt,
    required this.until,
    required this.authorized,
  });

  final DateTime storedAt;
  final bool authorized;
  final int statusCode;
  final String? reasonPhrase;
  final Map<String, String> headers;
  final Uint8List body;
  final DateTime until;
}

final class _DigestSink implements Sink<Digest> {
  Digest? value;

  @override
  void add(Digest data) => value = data;

  @override
  void close() {}
}

/// Runs asynchronous operations one at a time, in the order of the calls.
final class _Lock {
  /// The end of the last operation that runs or waits; null while the lock
  /// is free. No future is kept from one use to the next: one that
  /// completed in another zone (that of a test with a fake clock that
  /// ended, or the zone the cache was made in) would start the next
  /// operation with the microtasks of that zone, which may never run.
  Future<void>? _last;

  Future<T> run<T>(Future<T> Function() operation) {
    // Free: after a microtask of the caller's zone, as after an operation.
    final previous = _last ?? Future<void>.value();
    final completer = Completer<void>();
    final end = _last = completer.future;
    return previous.then((_) => operation()).whenComplete(() {
      if (identical(_last, end)) _last = null;
      completer.complete();
    });
  }

  /// Runs [operation] like [run], and gives it [pause]: between two slices
  /// of its work, [pause] frees the lock for the operations that wait for
  /// it, returns to the event loop (see [afterEventLoop]), and takes the
  /// lock again after the operations that came meanwhile. So a long
  /// operation keeps the others waiting for one slice, not for all of it;
  /// what the lock guards may have changed when [pause] returns.
  Future<T> runInSlices<T>(
    Future<T> Function(Future<void> Function() pause) operation,
  ) {
    final previous = _last ?? Future<void>.value();
    var completer = Completer<void>();
    var end = _last = completer.future;
    void free() {
      if (identical(_last, end)) _last = null;
      completer.complete();
    }

    Future<void> pause() async {
      free();
      await afterEventLoop();
      final others = _last ?? Future<void>.value();
      completer = Completer<void>();
      end = _last = completer.future;
      await others;
    }

    return previous.then((_) => operation(pause)).whenComplete(free);
  }
}

// The spellings of the names of headers in which `isAuthorized` is asked.
String _asGiven(String name) => name;

String _lowerCase(String name) => name.toLowerCase();

/// [name] with a capital at the start of each word: `X-Api-Key`.
String _capitalized(String name) => name
    .split('-')
    .map(
      (word) => word.isEmpty
          ? word
          : word[0].toUpperCase() + word.substring(1).toLowerCase(),
    )
    .join('-');

/// A case-insensitive header map, like the one of `http.BaseRequest`.
Map<String, String> _headerMap(Map<String, String> source) {
  final map = LinkedHashMap<String, String>(
    equals: (a, b) => a.toLowerCase() == b.toLowerCase(),
    hashCode: (key) => key.toLowerCase().hashCode,
  );
  map.addAll(source);
  return map;
}

/// A header value for Vary matching: trimmed, with the values of repeated
/// fields (already joined with commas) separated by single spaces.
String? _normalizeHeaderValue(String? value) {
  if (value == null) return null;
  return splitHeaderList(value).map((v) => v.trim()).join(', ');
}

String _signature(Map<String, String> headers) {
  final names = headers.keys.map((k) => k.toLowerCase()).toList()..sort();
  return names.map((n) => '$n:${headers[n]}').join('\n');
}

bool _weakEtagEquals(String a, String b) => _opaque(a) == _opaque(b);

bool _strongEtagEquals(String a, String b) =>
    !a.trim().startsWith('W/') &&
    !b.trim().startsWith('W/') &&
    a.trim() == b.trim();

String _opaque(String etag) {
  final t = etag.trim();
  return t.startsWith('W/') ? t.substring(2) : t;
}

Duration? _maxDuration(Duration? a, Duration? b) {
  if (a == null) return b;
  if (b == null) return a;
  return a > b ? a : b;
}

/// Ends [body] with [NetCacheCancelledException] when [abort] completes.
Stream<List<int>> _abortable(
  Stream<List<int>> body,
  Future<void> abort,
  Uri url,
) {
  late final StreamController<List<int>> controller;
  StreamSubscription<List<int>>? subscription;
  var done = false;
  controller = StreamController<List<int>>(
    onListen: () {
      subscription = body.listen(
        controller.add,
        onError: controller.addError,
        onDone: () {
          done = true;
          unawaited(controller.close());
        },
      );
      abort.then((_) {
        if (done) return;
        done = true;
        subscription?.cancel().ignore();
        controller.addError(NetCacheCancelledException(url));
        unawaited(controller.close());
      });
    },
    onPause: () => subscription?.pause(),
    onResume: () => subscription?.resume(),
    // The cancel future of the source is not returned: it may belong to the
    // root zone, which would delay events in a fake-time zone.
    onCancel: () => subscription?.cancel().ignore(),
  );
  return controller.stream;
}

/// Encodes [value] as UTF-8; used by stores that persist JSON.
@internal
List<int> encodeUtf8(String value) => utf8.encode(value);

/// An `Age` header value: whole seconds, never negative.
int _ageSeconds(Duration age) => age.isNegative ? 0 : age.inSeconds;

/// [limit] for a log message: in seconds when it is a whole number of
/// them, else in milliseconds, so that a limit under a second does not
/// read as 0 s.
String _limitText(Duration limit) =>
    limit.inMicroseconds % Duration.microsecondsPerSecond == 0
    ? '${limit.inSeconds} s'
    : '${limit.inMilliseconds} ms';

/// Whether two body digests match: every store keeps the same value.
bool _sameDigest(String? a, String? b) => a != null && a == b;

/// A stream that says whether it was listened to. For the read of a
/// partial body, which the store keeps a file for until the read ends: the
/// response that the read is a part of ends it when it is cancelled
/// unread (see [NetCache._resumedResponse]).
final class _ListenedOnce<T> extends StreamView<T> {
  _ListenedOnce(super.stream);

  /// Whether [listen] was called.
  var listened = false;

  @override
  StreamSubscription<T> listen(
    void Function(T event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    listened = true;
    return super.listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    );
  }
}

/// What a removal of the stored responses of authorized requests could
/// not remove (see `NetCache._leftovers`).
final class _Leftovers {
  /// The responses, by id, with their keys.
  final ids = <String, String>{};

  /// The keys of the parts of interrupted downloads.
  final partialKeys = <String>{};

  /// Whether the responses or the parts to remove could not be listed.
  bool unlisted = false;

  /// Those of [ids] and of [partialKeys] that the store did not list
  /// (what an earlier removal left, tried again by its id or key).
  final unlistedIds = <String>{};
  final unlistedPartialKeys = <String>{};

  Object? firstError;
  StackTrace? firstStack;

  bool get any => unlisted || ids.isNotEmpty || partialKeys.isNotEmpty;
}

/// What a [NetCache.removeWhere] with `forSignOut` could not do, told to
/// `onError` once it ended.
final class _SignOutRemoval {
  /// The ids of the entries that could not be read or removed.
  final failedIds = <String>{};

  /// How many entries could not be read or removed: each once.
  int get failed => failedIds.length;

  /// How many entries the test of the removal matched.
  var matched = 0;

  /// Whether the entries could not be listed.
  var unlisted = false;

  /// Whether the store closed before the removal ended (a close that did
  /// not wait longer for it).
  var cut = false;

  Object? firstError;
  StackTrace? firstStack;

  /// Whether the store failed to list, read or remove.
  bool get any => unlisted || failed > 0;

  /// What the store could not do, for a message.
  String get what => unlisted
      ? 'the stored responses could not be listed'
      : failed == 1
      ? '1 stored response could not be read or removed'
      : '$failed stored responses could not be read or removed';

  /// Adds what [other] noted.
  void add(_SignOutRemoval other) {
    failedIds.addAll(other.failedIds);
    matched += other.matched;
    unlisted = unlisted || other.unlisted;
    cut = cut || other.cut;
    if (firstError == null) {
      firstError = other.firstError;
      firstStack = other.firstStack;
    }
  }

  /// Runs [operation] of the store, and returns [fallback] when it
  /// throws: a failure is noted (of the listing, with [listing]), unless
  /// the store closes ([closing]), which cuts the removal.
  Future<T> attempt<T>(
    Future<T> Function() operation,
    T fallback, {
    required bool Function() closing,
    bool listing = false,
    String? id,
  }) async {
    try {
      return await operation();
    } on Object catch (error, stack) {
      if (closing()) {
        cut = true;
        return fallback;
      }
      if (listing) {
        unlisted = true;
      } else {
        // (An id is a hash: a number with a NUL before it is none.)
        failedIds.add(id ?? '\u0000${failedIds.length}');
      }
      firstError ??= error;
      firstStack ??= stack;
      return fallback;
    }
  }
}

/// A test whose matches the cache does not return (see
/// `NetCache._signOutTests`): that of a [NetCache.removeWhere] with
/// `forSignOut` that runs or could not remove all that it matched, or one
/// that matches all after a clear in another tab that could not remove all
/// ([elsewhere]).
final class _SignOutTest {
  _SignOutTest(this._test, this.number, {this.elsewhere = false});

  final bool Function(CacheEntry entry) _test;

  /// Its place among the tests kept: a response that the cache stored in
  /// place of another after it was kept does not match it.
  final int number;

  /// Whether it is for the removal of all after a clear in another tab
  /// (see `NetCache._keepClearAll`), whose mark is not written.
  final bool elsewhere;

  /// Whether the mark of the removal was written (see
  /// `NetCache._beforeClear`): set once the removal wrote it, and never
  /// for one [elsewhere].
  var marked = false;

  /// Whether the removal tried to write its mark: until then (it waits for
  /// the lock, or writes it), [marked] is false while the mark may still
  /// be written.
  var markTried = false;

  /// Whether its removal still runs.
  var running = false;

  /// Whether it went from the tests kept: a clear that worked forgot it,
  /// or a removal left nothing that it matched. What it matched before is
  /// gone, and what is stored since is of the next user, which its
  /// removals that still run leave (see `NetCache._forgetLeftovers`).
  var gone = false;

  /// The ids of the responses that writes (requests and puts) that began
  /// before it was kept stored since: what its removal was for, which the
  /// listing of the store may not include (see
  /// `NetCache._removeStoredMeanwhile`).
  final storedMeanwhile = <String>{};

  /// Whether [entry] is one that the removal was to remove: also when the
  /// test throws.
  bool matches(CacheEntry entry) {
    try {
      return _test(entry);
    } on Object {
      return true;
    }
  }
}

/// The calls that sign a user out of a cache.
enum _SignOutStep {
  /// [NetCache.clear].
  all,

  /// [NetCache.clearAuthorized].
  authorized,

  /// [NetCache.clearAuthorizedKeys].
  keys(after: all),

  /// [NetCache.removeWhere] with `forSignOut`.
  matching(after: keys);

  const _SignOutStep({this.after});

  /// The step that this one goes on from (see [_SignOut]).
  final _SignOutStep? after;
}

/// A sign-out of one or more caches. A layer that keeps data of its own by
/// key signs out in steps: in one turn of the event loop, it clears its
/// caches; once that has returned for all of them, it asks each for the keys
/// of the authorized responses; and then it removes from each what else it
/// stored under them. This tells such a later step from a first one: it leaves
/// the requests that are not authorized alone (see [NetCache._noteSignOut]).
final class _SignOut {
  /// The sign-out of a first step that is called now: that of the other
  /// steps called, or which returned, in this turn of the event loop.
  factory _SignOut.starts() =>
      (_ofThisTurn.lastOrNull ?? _SignOut._()).._inThisTurn();

  _SignOut._();

  /// The sign-outs that can go on in this turn of the event loop: a step of
  /// each was called, or returned, in it.
  static final _ofThisTurn = <_SignOut>{};

  /// Runs since a step returned last, in whatever cache.
  static final _sinceStep = Stopwatch();

  /// Whether a step called now can go on from one that returned in an earlier
  /// turn.
  static bool get canGoOn =>
      _sinceStep.isRunning &&
      _sinceStep.elapsed <= NetCache.debugSameSignOutWithin;

  /// How often a sign-out was noted in [_ofThisTurn] so far.
  static int _noted = 0;

  /// The steps that returned, for each cache.
  final _returned = Map<NetCache, Set<_SignOutStep>>.identity();

  /// The sign-out that goes on with the call of [step] of [cache], or null
  /// when it is the first step of one.
  static _SignOut? goesOn(NetCache cache, _SignOutStep step) {
    for (final signOut in _ofThisTurn) {
      if (signOut._returned[cache]?.contains(step.after) ?? false) {
        return signOut;
      }
    }
    return null;
  }

  /// Notes that the call of [step] of [cache] returns.
  void returns(NetCache cache, _SignOutStep step) {
    (_returned[cache] ??= {}).add(step);
    cache._lastStep = step;
    _sinceStep
      ..reset()
      ..start();
    _inThisTurn();
  }

  void _inThisTurn() {
    _ofThisTurn.add(this);
    final noted = ++_noted;
    // The next step comes in the microtasks of this turn, a few after this
    // one, and before any other event. (In the root zone: another one may
    // hold its microtasks, as that of a widget test does.)
    Zone.root.run(() => _endTurn(noted, 100));
  }

  static void _endTurn(int noted, int microtasks) {
    if (noted != _noted) return;
    if (microtasks == 0) return _ofThisTurn.clear();
    scheduleMicrotask(() => _endTurn(noted, microtasks - 1));
  }
}

/// The place of a [_SignOutTest] in the order in which the calls came, and
/// the place after it: both null until that call comes.
final class _SignOutTestPlace {
  _SignOutTest? test;
  _SignOutTestPlace? next;
}
