import 'dart:async';
import 'dart:math';

import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:net_cache/net_cache.dart';

import 'format.dart';
import 'provider.dart';

/// What the registry needs from a displayed `NetImage`.
abstract interface class NetImageClient {
  /// The key of the image in its cache, or null.
  String? get imageKey;

  /// The keys of what it shows beside its image: its thumbnail, and the
  /// image that it keeps from the URL it had before.
  Iterable<String> get otherKeys;

  /// The cache of the image.
  NetCache get imageCache;

  /// Whether the image follows updates of its cache entry.
  bool get autoUpdate;

  /// The cache metadata of the image shown, or null while none is shown.
  CacheInfo? get shownInfo;

  /// Whether loading failed.
  bool get hasError;

  /// Loads the image again. [revalidate] confirms it with the server;
  /// [keepShown] keeps the current image until the new one is ready.
  /// Nothing is loaded while the image waits for [reloadAfterSignOut].
  void reload({bool revalidate = false, bool keepShown = true});

  /// The user signed out, and the image (or its thumbnail) is one of an
  /// authorized request: stops its load and shows nothing of it, until
  /// [reloadAfterSignOut] (see `NetImageRegistry.reloadAfterSignOut`).
  void signedOut();

  /// Loads the image again, once, after [signedOut].
  void reloadAfterSignOut();
}

/// Tracks decoded variants and displayed images, so that an image can be
/// evicted or refreshed everywhere at once.
abstract final class NetImageRegistry {
  static final _variants = <String, Set<NetImageKey>>{};
  static final _clients = <String, Set<NetImageClient>>{};
  static final _subscriptions = <NetCache, StreamSubscription<CacheChange>>{};
  static final _subscribers = <NetCache, int>{};
  static _LifecycleObserver? _observer;

  static final _authorized = <String>{};

  /// The keys of images that count for the next sign-out without `cache`
  /// (see [requestedWithCredentials]).
  static final _requestedWithCredentials = <String>{};

  /// Records that the image with [cacheKey] counts as one of an authorized
  /// request (loaded with one, or got from the cache by a provider that
  /// may send credentials), so that `NetImage.clearAuthorized` evicts its
  /// variants, and removes what is stored under it without the mark (see
  /// [requestedWithCredentials]).
  static void markAuthorized(String cacheKey) {
    _requestedWithCredentials.add(cacheKey);
    if (_authorized.add(cacheKey)) _maybePrune();
  }

  /// Records that the image with [cacheKey] was requested with credentials
  /// without being decoded (`NetImage.prefetch`): `NetImage.clearAuthorized`
  /// removes what `NetImage.put` stored under it.
  static void markRequestedWithCredentials(String cacheKey) {
    _requestedWithCredentials.add(cacheKey);
  }

  /// The keys of the images that were requested with credentials, or
  /// answered with the response of such a request, or got from the cache
  /// by a provider that may send credentials, since the last sign-out
  /// without `cache` (since the app started, before the first one): a
  /// sign-out removes what is stored under them without the mark of an
  /// authorized request (what `NetImage.put` stored). Unlike the keys that
  /// [takeAuthorized] returns, they are not forgotten when nothing of
  /// their image is decoded or shown any more, nor by a sign-out with
  /// `cache`, which removes them from that cache only (see
  /// [forgetRequestedWithCredentials]).
  static Set<String> get requestedWithCredentials => {
    ..._requestedWithCredentials,
  };

  /// Whether [cacheKey] is one of [requestedWithCredentials]: what
  /// `NetImage.put` stores under it is marked as the response of an
  /// authorized request.
  static bool isRequestedWithCredentials(String cacheKey) =>
      _requestedWithCredentials.contains(cacheKey);

  /// Forgets [keys] from [requestedWithCredentials]: a sign-out without
  /// `cache` removed what was stored under them from every cache that it
  /// asked. A key recorded since that sign-out read them is kept.
  static void forgetRequestedWithCredentials(Iterable<String> keys) {
    _requestedWithCredentials.removeAll(keys);
  }

  /// The set behind [requestedWithCredentials], for tests.
  @visibleForTesting
  static Set<String> get debugRequestedWithCredentials =>
      _requestedWithCredentials;

  /// Notes that the user signed out (`NetImage.clearAuthorized`), and
  /// returns and forgets the keys recorded by [markAuthorized] (those of
  /// [requestedWithCredentials] are kept).
  static Set<String> takeAuthorized() {
    _signOuts++;
    final keys = {..._authorized};
    _authorized.clear();
    return keys;
  }

  static var _signOuts = 0;

  /// How many times the user signed out so far: a load notes it when it
  /// starts, to tell whether the user signed out meanwhile (see
  /// `SignOutWatch`).
  static int get signOuts => _signOuts;

  /// The calls of `NetImage.clearAuthorized` in progress.
  static var _signingOut = 0;

  /// The displayed images to load again after a sign-out.
  static final _toReload = <NetImageClient>{};
  static var _reloadScheduled = false;

  /// A call of `NetImage.clearAuthorized` starts.
  static void signOutStarted() => _signingOut++;

  /// A call of `NetImage.clearAuthorized` ends.
  static void signOutEnded() {
    _signingOut--;
    if (_signingOut == 0) {
      _signOutEnd?.complete();
      _signOutEnd = null;
    }
    _scheduleReloads();
  }

  static Completer<void>? _signOutEnd;

  /// Whether a sign-out is in progress.
  static bool get signingOut => _signingOut > 0;

  /// Completes when no sign-out is in progress any more, or null when
  /// none is. A load that may send credentials waits for it, and sends
  /// nothing (see `SignOutWatch`).
  static Future<void>? get signOutEnd =>
      signingOut ? (_signOutEnd ??= Completer<void>()).future : null;

  /// Loads [client] again for a sign-out (see
  /// `NetImageClient.signedOut`): not at once, but after the first frame
  /// that follows the end of every `NetImage.clearAuthorized` in
  /// progress, or the next frame when none is. An app that awaits
  /// `clearAuthorized` and then changes its credentials and its screen
  /// does so before that frame is over: the image is then loaded with
  /// the headers that its widget has by then, and those that its
  /// `headersBuilder` returns then, or not at all when its widget is
  /// gone.
  static void reloadAfterSignOut(NetImageClient client) {
    _toReload.add(client);
    _scheduleReloads();
  }

  static void _scheduleReloads() {
    if (_toReload.isEmpty || _reloadScheduled) return;
    _reloadScheduled = true;
    final binding = SchedulerBinding.instance;
    binding.addPostFrameCallback((_) {
      _reloadScheduled = false;
      // Not while a sign-out is in progress, whether it started before
      // this was scheduled or since: it schedules them again when it
      // ends.
      if (_signingOut > 0) return;
      final clients = _toReload.toList();
      _toReload.clear();
      for (final client in clients) {
        // One that fails (a callback of the app that throws) does not
        // leave the others waiting.
        try {
          client.reloadAfterSignOut();
        } on Object catch (error, stack) {
          FlutterError.reportError(
            FlutterErrorDetails(
              exception: error,
              stack: stack,
              library: 'net_image',
              context: ErrorDescription(
                'while an image was loaded again after a sign-out',
              ),
            ),
          );
        }
      }
    }, debugLabel: 'NetImage.reloadAfterSignOut');
    // The callback runs with a frame: one is asked for.
    binding.ensureVisualUpdate();
  }

  /// How many clears of each cache [watchClears] saw end.
  static final _clearsOf = Expando<int>();

  /// How many clears of [cache] (its `cleared` changes) [watchClears] saw
  /// end: a load of an authorized request through [cache] that started
  /// before one of them ends as at a sign-out (see `SignOutWatch`). Those
  /// of `NetImage.clearAuthorized` and `NetImage.clearAll` count too: their
  /// loads end at the call already.
  static int clearsOf(NetCache cache) => _clearsOf[cache] ?? 0;

  /// The caches whose clears [watchClears] watches.
  static final _watchedClears = Expando<bool>();

  /// Watches the clears of [cache] that no `NetImage.clearAuthorized` or
  /// `NetImage.clearAll` makes: a `clearAuthorized` or `clear` that the
  /// app calls on the cache itself, and a sign-out or a clear that another
  /// tab of the site makes, which the cache follows (with an
  /// `IndexedDbStore`: see `CacheStore.clearedElsewhere`). Once the cache
  /// has removed, what is decoded goes as at a sign-out: Flutter's
  /// `ImageCache` is emptied, and the widgets that show an image of the
  /// cache stored for an authorized request (after a clear: every image
  /// of the cache) show it no more, and load again after the next frame.
  /// A load of an authorized request through the cache that started
  /// before ends as at a sign-out: its image goes to nobody, and is not
  /// kept (see `SignOutWatch`).
  static void watchClears(NetCache cache) {
    if (_watchedClears[cache] ?? false) return;
    _watchedClears[cache] = true;
    cache.updates.listen((change) {
      if (change.type == CacheChangeType.cleared) {
        _clearsOf[cache] = clearsOf(cache) + 1;
        _clearedOutside(cache, change.scope);
      }
    }, onError: (Object _) {});
  }

  static void _clearedOutside(NetCache cache, CacheClearScope? scope) {
    // `NetImage.clearAuthorized` and `NetImage.clearAll` forget what is
    // decoded themselves.
    if (signingOut) return;
    // (Null where no binding exists: nothing is decoded or shown there.)
    final imageCache = imageCacheOrNull;
    if (imageCache == null) return;
    imageCache
      ..clear()
      ..clearLiveImages();
    final all = scope != CacheClearScope.authorized;
    for (final client in allClients) {
      if (!identical(client.imageCache, cache)) continue;
      if (all || (client.shownInfo?.storedWithAuthorization ?? false)) {
        client.signedOut();
      }
    }
  }

  /// Records a key that may be in the `ImageCache`: when a provider
  /// makes the key, and again when its load starts (a key that was
  /// forgotten between the two, while the load was deferred, is recorded
  /// again).
  static void addVariant(NetImageKey key) {
    var added = false;
    final set = _variants.putIfAbsent(key.cacheKey, () {
      added = true;
      return <NetImageKey>{};
    });
    if (set.add(key) && set.length > 32) {
      final imageCache = PaintingBinding.instance.imageCache;
      set.removeWhere((k) => k != key && !imageCache.statusForKey(k).tracked);
    }
    if (added) _maybePrune();
  }

  /// The number of recorded keys at which [_prune] runs next.
  static int _pruneAt = _minPruneAt;
  static const _minPruneAt = 256;

  static var _pruneScheduled = false;

  /// Prunes once the recorded keys are too many: not at once, but after
  /// the code that records a key has returned. [_prune] forgets the keys
  /// that the `ImageCache` does not track, and the `ImageCache` starts to
  /// track a key in the same synchronous run in which its load starts
  /// (`ImageCache.putIfAbsent` calls `loadImage` and tracks the key when
  /// it returns): a prune in the middle of that run would forget the key
  /// of an image that is about to be loaded, and `evictVariants` would
  /// miss it later.
  static void _maybePrune() {
    if (_pruneScheduled || _variants.length + _authorized.length <= _pruneAt) {
      return;
    }
    _pruneScheduled = true;
    scheduleMicrotask(() {
      _pruneScheduled = false;
      _prune();
      _pruneAt = max(_minPruneAt, 2 * (_variants.length + _authorized.length));
    });
  }

  /// Forgets the keys of images that are not shown and have nothing left
  /// to evict: no variant pending, cached or live in the `ImageCache`, and
  /// no parsed image.
  static void _prune() {
    final imageCache = PaintingBinding.instance.imageCache;
    final parsed = ParsedImageCache.cacheKeys;
    bool kept(String cacheKey) =>
        _clients.containsKey(cacheKey) || parsed.contains(cacheKey);
    _variants.removeWhere((cacheKey, keys) {
      if (kept(cacheKey)) return false;
      // Kept while pending, cached or still shown (live).
      keys.removeWhere((key) => !imageCache.statusForKey(key).tracked);
      return keys.isEmpty;
    });
    _authorized.removeWhere(
      (cacheKey) => !kept(cacheKey) && !_variants.containsKey(cacheKey),
    );
  }

  /// The number of cache keys recorded, for tests.
  @visibleForTesting
  static int get trackedKeys => {..._variants.keys, ..._authorized}.length;

  /// What is compared with the number at which the keys are pruned
  /// next, and that number, for tests.
  @visibleForTesting
  static int get debugRecorded => _variants.length + _authorized.length;

  @visibleForTesting
  static set debugPruneAt(int value) => _pruneAt = value;

  /// The recorded keys of the image with [cacheKey].
  static Iterable<NetImageKey> variantsOf(String cacheKey) =>
      _variants[cacheKey] ?? const <NetImageKey>{};

  /// Removes every decoded variant of [cacheKey] from the `ImageCache`,
  /// and its parsed image.
  static void evictVariants(String cacheKey) {
    ParsedImageCache.remove(cacheKey);
    final keys = _variants.remove(cacheKey);
    if (keys == null) return;
    // (Recorded without a binding, by a provider that made its key: no
    // `ImageCache` holds them.)
    final imageCache = imageCacheOrNull;
    if (imageCache == null) return;
    for (final key in keys) {
      imageCache.evict(key);
    }
  }

  /// Flutter's `ImageCache`, or null where no binding exists (before
  /// `runApp` or `WidgetsFlutterBinding.ensureInitialized`, in another
  /// isolate, in a test without a binding): nothing is decoded or shown
  /// there, and there is no cache to empty.
  static ImageCache? get imageCacheOrNull {
    final PaintingBinding binding;
    try {
      // Without a binding this throws (a `FlutterError` in debug mode, a
      // `TypeError` otherwise), and the framework has no other way to
      // ask. Nothing else stands in this `try`.
      binding = PaintingBinding.instance;
    } on Object {
      return null;
    }
    return binding.imageCache;
  }

  /// Removes every recorded variant from the `ImageCache`, and every
  /// parsed image.
  static void evictAllVariants() {
    ParsedImageCache.clear();
    final all = _variants.keys.toList();
    for (final key in all) {
      evictVariants(key);
    }
  }

  /// The keys among [keys] that something is recorded, parsed or shown
  /// under, or that a widget shows beside its image: those that a sign-out
  /// has something to forget of (see `NetImage.clearAuthorized`). Not the
  /// others, which may be many (the keys of every image requested with
  /// credentials since the last sign-out).
  static Set<String> trackedAmong(Set<String> keys) => {
    for (final key in _variants.keys)
      if (keys.contains(key)) key,
    for (final key in _clients.keys)
      if (keys.contains(key)) key,
    for (final key in ParsedImageCache.cacheKeys)
      if (keys.contains(key)) key,
    for (final client in allClients)
      for (final key in client.otherKeys)
        if (keys.contains(key)) key,
  };

  /// The displayed images of [cacheKey].
  static List<NetImageClient> clientsOf(String cacheKey) =>
      (_clients[cacheKey] ?? const <NetImageClient>{}).toList();

  /// Every displayed image.
  static List<NetImageClient> get allClients => [
    for (final set in _clients.values) ...set,
  ];

  /// Starts tracking [client], displayed under [key].
  static void attach(NetImageClient client, String key) {
    _clients.putIfAbsent(key, () => <NetImageClient>{}).add(client);
    final cache = client.imageCache;
    _subscribers[cache] = (_subscribers[cache] ?? 0) + 1;
    _subscriptions[cache] ??= cache.updates.listen(
      (change) => _onChange(cache, change),
      onError: (Object _) {},
    );
    _observer ??= _LifecycleObserver()..attach();
  }

  /// Stops tracking [client], displayed under [key].
  static void detach(NetImageClient client, String key, NetCache cache) {
    final set = _clients[key];
    if (set != null && set.remove(client) && set.isEmpty) _clients.remove(key);
    final count = (_subscribers[cache] ?? 1) - 1;
    if (count <= 0) {
      _subscribers.remove(cache);
      unawaited(_subscriptions.remove(cache)?.cancel());
    } else {
      _subscribers[cache] = count;
    }
    if (_clients.isEmpty) {
      _observer?.detach();
      _observer = null;
    }
  }

  static void _onChange(NetCache cache, CacheChange change) {
    final key = change.key;
    if (key == null ||
        (change.type != CacheChangeType.updated &&
            change.type != CacheChangeType.stored)) {
      return;
    }
    final storedAt = change.info?.storedAt;
    final stale = [
      for (final client in clientsOf(key))
        if (client.autoUpdate &&
            identical(client.imageCache, cache) &&
            client.shownInfo != null &&
            storedAt != null &&
            (client.shownInfo!.storedAt == null ||
                storedAt.isAfter(client.shownInfo!.storedAt!)))
          client,
    ];
    if (stale.isEmpty) return;
    evictVariants(key);
    for (final client in stale) {
      client.reload();
    }
  }

  static void _onResumed() {
    for (final client in allClients) {
      if (client.hasError) client.reload(keepShown: false);
    }
  }

  /// Forgets everything, for tests.
  @visibleForTesting
  static void reset() {
    _pruneAt = _minPruneAt;
    _variants.clear();
    _clients.clear();
    _authorized.clear();
    _requestedWithCredentials.clear();
    for (final sub in _subscriptions.values) {
      unawaited(sub.cancel());
    }
    _subscriptions.clear();
    _subscribers.clear();
    _observer?.detach();
    _observer = null;
  }
}

class _LifecycleObserver with WidgetsBindingObserver {
  AppLifecycleState? _last;

  void attach() => WidgetsBinding.instance.addObserver(this);

  void detach() => WidgetsBinding.instance.removeObserver(this);

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final previous = _last;
    _last = state;
    if (state == AppLifecycleState.resumed &&
        previous != null &&
        previous != AppLifecycleState.resumed) {
      NetImageRegistry._onResumed();
    }
  }
}
