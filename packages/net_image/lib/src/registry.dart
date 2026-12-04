import 'dart:async';
import 'dart:math';

import 'package:flutter/widgets.dart';
import 'package:net_cache/net_cache.dart';

import 'format.dart';
import 'provider.dart';

/// What the registry needs from a displayed `NetImage`.
abstract interface class NetImageClient {
  /// The key of the image in its cache, or null.
  String? get imageKey;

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
  void reload({bool revalidate = false, bool keepShown = true});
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

  /// Records that the image with [cacheKey] was loaded with an authorized
  /// request, so that `NetImage.clearAuthorized` evicts its variants.
  static void markAuthorized(String cacheKey) {
    if (_authorized.add(cacheKey)) _maybePrune();
  }

  /// Returns and forgets the keys recorded by [markAuthorized].
  static Set<String> takeAuthorized() {
    final keys = {..._authorized};
    _authorized.clear();
    return keys;
  }

  /// Records a key that may be in the `ImageCache`.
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

  static void _maybePrune() {
    if (_variants.length + _authorized.length <= _pruneAt) return;
    _prune();
    _pruneAt = max(_minPruneAt, 2 * (_variants.length + _authorized.length));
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

  /// The recorded keys of the image with [cacheKey].
  static Iterable<NetImageKey> variantsOf(String cacheKey) =>
      _variants[cacheKey] ?? const <NetImageKey>{};

  /// Removes every decoded variant of [cacheKey] from the `ImageCache`,
  /// and its parsed image.
  static void evictVariants(String cacheKey) {
    ParsedImageCache.remove(cacheKey);
    final keys = _variants.remove(cacheKey);
    if (keys == null) return;
    final imageCache = PaintingBinding.instance.imageCache;
    for (final key in keys) {
      imageCache.evict(key);
    }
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
