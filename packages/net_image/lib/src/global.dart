import 'dart:async';

import 'package:flutter/animation.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:net_cache/net_cache.dart';

import 'defaults.dart';
import 'exceptions.dart';
import 'fake.dart';
import 'format.dart';
import 'registry.dart';
import 'store_web.dart' if (dart.library.io) 'store_io.dart';
import 'types.dart';

/// The bytes of bodies the default disk cache keeps (200 MB).
const defaultDiskBytes = 200 * 1024 * 1024;

/// The bytes of bodies the default cache keeps in IndexedDB on the web,
/// with `webPersistentCache` (50 MB).
const defaultWebDiskBytes = 50 * 1024 * 1024;

/// The bytes the memory caches keep (32 MB).
const defaultMemoryBytes = 32 * 1024 * 1024;

/// The built-in settings, used where neither a widget nor the defaults set
/// a value.
const builtInDefaults = NetImageDefaultsData(
  placeholderDelay: Duration(milliseconds: 150),
  fadeIn: NetImageFadeIn.networkOnly,
  fadeInDuration: Duration(milliseconds: 250),
  fadeInCurve: Curves.easeOut,
  resize: NetImageResize.auto,
  animate: true,
  keepOldImageOnUrlChange: false,
  webFallback: NetImageWebFallback.auto,
);

/// The state shared by every `NetImage`.
abstract final class NetImageGlobals {
  /// The app-wide display defaults.
  static NetImageDefaultsData defaults = const NetImageDefaultsData();

  // Network and cache settings of `NetImage.configure`.

  /// The HTTP client of every image request, or null for the client of
  /// the cache.
  static http.Client? client;

  /// Retries of transient failures, or null for the retries of the cache
  /// (2 for the default caches).
  static int? maxRetries;

  /// How much is logged.
  static LogLevel logLevel = LogLevel.warning;

  /// Receives log messages, or null for `dart:developer`.
  static LogHandler? onLog;

  /// Called for every failed load.
  static void Function(NetImageLoadException error)? onError;

  /// Called with the errors of the default caches that fail no load: those
  /// of their `NetCache`, and those of the store of the default disk cache.
  static void Function(Object error, StackTrace stackTrace)? onCacheError;

  /// The directory of the default disk cache, or null for the application
  /// cache directory.
  static String? cacheDirectory;

  /// The disk size of the default disk cache, as configured.
  static int? configuredDiskBytes;

  /// The disk size of the default disk cache: as configured, or 200 MB
  /// (50 MB in IndexedDB on the web).
  static int get diskCacheBytes =>
      configuredDiskBytes ?? (kIsWeb ? defaultWebDiskBytes : defaultDiskBytes);

  /// Whether the default cache keeps images in IndexedDB on the web.
  static bool webPersistentCache = false;

  /// The memory size of the default caches.
  static int memoryCacheBytes = defaultMemoryBytes;

  /// The registered image formats, in the order they are tried.
  static List<NetImageFormat> formats = const [];

  /// Applies `NetImage.configure`. Null arguments keep the current value.
  static void configure({
    http.Client? client,
    String? cacheDirectory,
    int? diskCacheBytes,
    int? memoryCacheBytes,
    int? maxRetries,
    LogLevel? logLevel,
    LogHandler? onLog,
    void Function(NetImageLoadException error)? onError,
    void Function(Object error, StackTrace stackTrace)? onCacheError,
    List<NetImageFormat>? formats,
    bool? webPersistentCache,
  }) {
    if (formats != null) NetImageGlobals.formats = List.unmodifiable(formats);
    if (client != null) NetImageGlobals.client = client;
    if (maxRetries != null) NetImageGlobals.maxRetries = maxRetries;
    if (logLevel != null) NetImageGlobals.logLevel = logLevel;
    if (onLog != null) NetImageGlobals.onLog = onLog;
    if (onError != null) NetImageGlobals.onError = onError;
    if (onCacheError != null) NetImageGlobals.onCacheError = onCacheError;
    final storage =
        cacheDirectory != null ||
        diskCacheBytes != null ||
        memoryCacheBytes != null ||
        webPersistentCache != null;
    if (!storage) return;
    if (_diskCache != null || _memoryCache != null) {
      log(
        LogLevel.warning,
        'NetImage.configure: the cache directory, the sizes and '
        'webPersistentCache apply only '
        'before a default cache is created (before the first image '
        'loads), so they are ignored. To change the sizes now, assign a new '
        'cache on the same directory to NetImage.defaultCache, or a new '
        'NetImage.memoryCache, and clear the caches through NetImage at a '
        'sign-out (see NetImage.defaultCache).',
      );
      return;
    }
    if (cacheDirectory != null) {
      NetImageGlobals.cacheDirectory = cacheDirectory;
    }
    if (diskCacheBytes != null) {
      configuredDiskBytes = diskCacheBytes;
    }
    if (webPersistentCache != null) {
      NetImageGlobals.webPersistentCache = webPersistentCache;
    }
    if (memoryCacheBytes != null) {
      NetImageGlobals.memoryCacheBytes = memoryCacheBytes;
    }
  }

  /// Restores the settings of `NetImage.configure`, for tests.
  static void resetConfiguration() {
    client = null;
    maxRetries = null;
    logLevel = LogLevel.warning;
    onLog = null;
    onError = null;
    onCacheError = null;
    formats = const [];
    cacheDirectory = null;
    configuredDiskBytes = null;
    webPersistentCache = false;
    memoryCacheBytes = defaultMemoryBytes;
  }

  static NetCache? _diskCache;
  static NetCache? _memoryCache;

  /// The fake that replaces every cache in tests.
  static FakeNetImage? debugOverride;

  /// The cache of [NetImageMode.disk]. One that this makes is watched as
  /// one that is set (see [_watched]).
  static NetCache get diskCache =>
      _diskCache ??= _watched(createCache(disk: true));

  static set diskCache(NetCache cache) => _diskCache = cache;

  /// The cache of [NetImageMode.disk], if created.
  static NetCache? get diskCacheOrNull => _diskCache;

  /// The cache of [NetImageMode.memory]. One that this makes is watched as
  /// one that is set (see [_watched]).
  static NetCache get memoryCache =>
      _memoryCache ??= _watched(createCache(disk: false));

  /// [cache], a default cache that [diskCache] or [memoryCache] made, whose
  /// clears count from now on, as those of a cache that is set do (see
  /// [_setAsDefault]): also a clear that the app makes before an image is
  /// loaded through it. A sign-out that runs with a closed cache on its
  /// directory asks it, as one that is set (see [_tellForClosed]).
  static NetCache _watched(NetCache cache) {
    NetImageRegistry.watchClears(cache);
    _tellForClosed(cache);
    return cache;
  }

  /// Makes [cache] the cache of [NetImageMode.memory]
  /// (`NetImage.memoryCache` was set). A cache in memory ([MemoryStore])
  /// that it replaces is let go (see [_clearIfLetGoBeforeSignOut]); any
  /// other is kept as one that `NetImage.defaultCache` replaced (see
  /// [replaceDiskCache]), unless it is the cache of [NetImageMode.disk]
  /// too, which goes on as that.
  static set memoryCache(NetCache cache) {
    final old = _memoryCache;
    _memoryCache = cache;
    _setAsDefault(cache);
    if (old == null || identical(old, cache) || old.isClosed) return;
    if (old.store is MemoryStore) {
      _memoryReleasedAt[old] = NetImageRegistry.signOuts;
      return;
    }
    if (identical(old, _diskCache)) return;
    _keepReplaced(old, cache);
  }

  /// The count of sign-outs (see [NetImageRegistry.signOuts]) when each
  /// cache of [NetImageMode.memory] that a new one replaced was let go,
  /// held weakly.
  static final _memoryReleasedAt = Expando<int>();

  /// Clears [cache] when it is a cache of [NetImageMode.memory] that a new
  /// one replaced, let go before a sign-out started, which did not clear
  /// it (one that started before clears the memory cache that it found
  /// then), and that is used again: as [memoryCache], as the cache of an
  /// image, or as [diskCache]. What the user before stored in it goes
  /// before anything of it is read (a request made during the clear waits
  /// for it). The clear counts as any clear of the cache (see
  /// [NetImageRegistry.watchClears]): the images of the cache load again,
  /// and the headers that a widget had before it, also those given after
  /// the sign-out, are held on the cache.
  static void _clearIfLetGoBeforeSignOut(NetCache cache) {
    final releasedAt = _memoryReleasedAt[cache];
    if (releasedAt == null) return;
    _memoryReleasedAt[cache] = null;
    if (cache.isClosed || releasedAt == NetImageRegistry.signOuts) return;
    unawaited(
      cache.clear().then<void>(
        (_) {},
        onError: (Object error, StackTrace stack) => log(
          LogLevel.warning,
          'Clearing a cache that NetImage.memoryCache let go before a '
          'sign-out, used again, failed',
          error: error,
          stackTrace: stack,
        ),
      ),
    );
  }

  /// The cache of [NetImageMode.memory], if created.
  static NetCache? get memoryCacheOrNull => _memoryCache;

  /// The caches created so far, for operations on all of them.
  static List<NetCache> get createdCaches => [
    ?debugOverride?.cache,
    ?_diskCache,
    ?_memoryCache,
  ];

  /// Makes [cache] the cache of [NetImageMode.disk] (`NetImage.defaultCache`
  /// was set). The cache that it replaces is kept open, and used for no
  /// image, until a sign-out clears it (see [replacedCaches]), unless
  /// [cache] keeps its entries in the same directory (see
  /// [sameDiskDirectory]): that one is closed now, as a directory can have
  /// one store open only, and the clears of [cache] remove what it stored
  /// there. So is a cache replaced before that has the directory of
  /// [cache], also one that a sign-out cleared and left open as a cache of
  /// the app's own (see [closeClearedReplaced]). One that is set again is
  /// the current one again. One that the app closed is not kept.
  static void replaceDiskCache(NetCache cache) {
    final old = _diskCache;
    _diskCache = cache;
    _setAsDefault(cache);
    if (old == null || identical(old, cache) || old.isClosed) return;
    _keepReplaced(old, cache);
  }

  /// Notes that [cache] was set as `NetImage.defaultCache` or
  /// `NetImage.memoryCache`: its clears count from now on, a kept cache
  /// that is set again is used again, and a kept one on the directory of
  /// [cache] is closed (see [replaceDiskCache]). A sign-out with a cache that
  /// runs asks [cache] too when [cache] has the directory of one of its caches
  /// that this closes or that is closed (see [signOutsOfCache]).
  static void _setAsDefault(NetCache cache) {
    _clearIfLetGoBeforeSignOut(cache);
    // Its clears count from now on, also before an image is loaded
    // through it (see NetImageRegistry.clears).
    NetImageRegistry.watchClears(cache);
    // A sign-out without a cache that runs asks it too: it can have the
    // directory of the cache that it replaced, which that sign-out clears,
    // and open it first (see signOutsOfAll).
    for (final told in [...signOutsOfAll]) {
      told(cache);
    }
    _replaced.remove(cache);
    _clearedReplaced.remove(cache);
    _clearedOnce.remove(cache);
    _keptOwn.remove(cache);
    for (final kept in [..._replaced, ..._keptOwn]) {
      if (kept.isClosed) {
        _keptOwn.remove(kept);
        continue;
      }
      if (!sameDiskDirectory(kept.store, cache.store)) continue;
      _replaced.remove(kept);
      _keptOwn.remove(kept);
      _closeForDirectoryOf(kept, cache);
    }
    _tellForClosed(cache);
  }

  /// Closes [kept], a cache that [cache] replaced or that was kept, whose
  /// directory [cache] has. A sign-out that runs with [kept] as its cache,
  /// or with a cache that [kept] (or one before it) closed so, asks
  /// [cache] too: [cache] can open that directory before the store of that
  /// cache did, and the clear of that cache then cannot reach it (see
  /// [signOutsOfCache]).
  static void _closeForDirectoryOf(NetCache kept, NetCache cache) {
    _tellSignOutsOf(kept, cache);
    unawaited(_closeReplaced(kept));
  }

  /// A sign-out that runs with a cache among its caches (see
  /// [signOutsOfCache]) that is closed (by the app, or by a cache set
  /// before [cache], see [_closeForDirectoryOf]) asks [cache] too, and
  /// adds it to them, when [cache] has its directory (see [sameDiskDirectory]):
  /// that cache no longer holds it, and [cache] can open it before the store of
  /// that cache did. Wherever that cache is now: a replaced one, one of the
  /// app's own, or one that was let go. For [cache] set as a default cache,
  /// made by [diskCache] or [memoryCache], or of the app's own and first noted
  /// (see [_noteOwnCache]). Without such a sign-out, nothing is compared.
  static void _tellForClosed(NetCache cache) {
    for (final entry in [...signOutsOfCache.entries]) {
      final caches = entry.value;
      if (caches.contains(cache) ||
          !caches.any(
            (closed) =>
                closed.isClosed && sameDiskDirectory(closed.store, cache.store),
          )) {
        continue;
      }
      caches.add(cache);
      entry.key(cache);
    }
  }

  /// Asks [cache] in each sign-out that runs with [kept] among its caches
  /// (see [signOutsOfCache]), and adds it to them.
  static void _tellSignOutsOf(NetCache kept, NetCache cache) {
    for (final entry in [...signOutsOfCache.entries]) {
      if (!entry.value.contains(kept)) continue;
      entry.value.add(cache);
      entry.key(cache);
    }
  }

  /// Keeps [old], which [cache] replaced, until a sign-out clears it (see
  /// [replaceDiskCache]), or closes it now when [cache] has its directory.
  static void _keepReplaced(NetCache old, NetCache cache) {
    if (sameDiskDirectory(old.store, cache.store)) {
      _closeForDirectoryOf(old, cache);
      return;
    }
    if (_replaced.contains(old)) return;
    _replaced.add(old);
    // Its clear is one of the clears that the widgets compare with (see
    // NetImageRegistry.clears), also when no image was loaded through it.
    NetImageRegistry.watchClears(old);
  }

  /// The caches that `NetImage.defaultCache` and `NetImage.memoryCache`
  /// replaced and that are kept (see [replaceDiskCache] and
  /// [memoryCache]), in that order.
  static final _replaced = <NetCache>[];

  /// The caches of [_replaced] that a sign-out cleared, closed once no
  /// sign-out of all the caches runs (see [closeClearedReplaced]).
  static final _clearedReplaced = <NetCache>{};

  /// The caches of [_replaced] that `NetImage` cleared since they were
  /// replaced: one that the app closes then was cleared (see
  /// [replacedCaches]).
  static final _clearedOnce = <NetCache>{};

  /// The replaced caches that a sign-out cleared and did not close, as
  /// images were loaded through them as caches of the app's own: a new
  /// default or memory cache on the directory of one of them closes it
  /// (see [replaceDiskCache]).
  static final _keptOwn = <NetCache>[];

  /// The caches that `NetImage.defaultCache` replaced, and those not in
  /// memory that `NetImage.memoryCache` replaced (see [memoryCache]), that
  /// are kept open: `NetImage.clearAuthorized` and
  /// `NetImage.clearAll` without a cache clear them, and then close them
  /// (see [closeClearedReplaced]). One that the app closed meanwhile
  /// leaves the list, with a message at the info level when `NetImage` had
  /// not cleared it since it was replaced: it cannot be cleared any more.
  static List<NetCache> get replacedCaches {
    for (final cache in [..._replaced]) {
      if (!cache.isClosed) continue;
      _replaced.remove(cache);
      _clearedReplaced.remove(cache);
      if (_clearedOnce.remove(cache)) continue;
      log(
        LogLevel.info,
        'NetImage: a cache that NetImage.defaultCache or '
        'NetImage.memoryCache replaced was closed by the app before '
        'NetImage cleared it, so NetImage cannot clear it: what it stored '
        'stays where it was stored. Clear such a cache '
        'through NetImage (NetImage.clearAuthorized(cache: ...)) before you '
        'close it.',
      );
    }
    return [..._replaced];
  }

  /// Notes the end of a sign-out that cleared the replaced caches among
  /// [cleared] and could not clear [failed]. When it was a sign-out of all
  /// the caches (without a cache, [ofAll]) and no other such sign-out
  /// runs, the replaced caches that one of them cleared, and no later one
  /// failed to clear, are closed and forgotten; those that failed are kept
  /// for the next one. One that images were loaded through as a cache of
  /// the app's own (with `cache`) is not closed: it stays one of
  /// [ownCaches]. On the web, where a store does not finish a clear that
  /// it could not complete when it opens next, they all stay open, and
  /// each sign-out clears them again. Completes once they are closed.
  static Future<void> closeClearedReplaced(
    Iterable<NetCache> cleared,
    Iterable<NetCache> failed, {
    required bool ofAll,
  }) {
    final clearedReplaced = [
      for (final cache in cleared)
        if (_replaced.contains(cache) && !failed.contains(cache)) cache,
    ];
    _clearedOnce.addAll(clearedReplaced);
    if (!ofAll || kIsWeb) return Future.value();
    _clearedReplaced
      ..addAll(clearedReplaced)
      ..removeAll(failed);
    if (signOutsOfAll.isNotEmpty) return Future.value();
    final closes = <Future<void>>[];
    for (final cache in [..._clearedReplaced]) {
      _replaced.remove(cache);
      _clearedOnce.remove(cache);
      if (_ownCacheNoted[cache] ?? false) {
        _keptOwn.add(cache);
      } else {
        closes.add(_closeReplaced(cache));
      }
    }
    _clearedReplaced.clear();
    return Future.wait(closes);
  }

  static Future<void> _closeReplaced(NetCache cache) => cache.close().then(
    (_) {},
    onError: (Object error, StackTrace stack) => log(
      LogLevel.warning,
      'Closing a cache that NetImage.defaultCache or NetImage.memoryCache '
      'replaced failed',
      error: error,
      stackTrace: stack,
    ),
  );

  /// Closes and forgets the default caches, and those that they replaced.
  static Future<void> reset() async {
    final disk = _diskCache;
    final memory = _memoryCache;
    final replaced = [..._replaced];
    _diskCache = null;
    _memoryCache = null;
    _replaced.clear();
    _clearedReplaced.clear();
    _clearedOnce.clear();
    _keptOwn.clear();
    await disk?.close();
    await memory?.close();
    for (final cache in replaced) {
      await cache.close();
    }
  }

  /// Creates a cache with the image defaults.
  static NetCache createCache({required bool disk}) {
    NetCache? made;
    final store = disk && (!kIsWeb || webPersistentCache)
        ? createDiskStore(
            maxBytes: diskCacheBytes,
            memoryBytes: memoryCacheBytes,
            directory: cacheDirectory,
            // Not every error makes the store leave the disk: a flush or
            // a delete that failed is reported here too.
            onError: (error, stack, {required usingMemory}) {
              final locked = _lockedByReplaced(error, made);
              log(
                LogLevel.warning,
                locked ??
                    (usingMemory
                        ? 'The image disk cache is not available; using '
                              'memory.'
                        : 'The image disk cache reported an error.'),
                error: error,
                stackTrace: stack,
              );
              reportCacheError(
                locked != null && error is NetCacheStoreLockedException
                    ? NetCacheStoreException(locked, error)
                    : error,
                stack,
              );
            },
          )
        : MemoryStore(maxBytes: memoryCacheBytes);
    return made = NetCache(
      store: store,
      freshness: FreshnessOptions.images,
      retry: RetryOptions(maxRetries: maxRetries ?? 2),
      // Every message goes through log(), so that later changes of
      // logLevel and onLog apply to the default caches too.
      logLevel: LogLevel.debug,
      onLog: (record) => log(
        record.level,
        record.message,
        error: record.error,
        stackTrace: record.stackTrace,
        package: record.package,
      ),
      memoryMaxBytes: memoryCacheBytes,
      // The cache logs these itself.
      onError: reportCacheError,
    );
  }

  /// Why the store of [cache] (a cache that [createCache] made) could not
  /// have its directory, when [error] tells that another store has it and
  /// a cache that `NetImage.defaultCache` or `NetImage.memoryCache`
  /// replaced is kept open: what to do then. Null otherwise.
  static String? _lockedByReplaced(Object error, NetCache? cache) {
    final locked =
        error is NetCacheStoreLockedException ||
        (error is NetCacheStoreException &&
            error.cause is NetCacheStoreLockedException);
    if (!locked || cache == null) return null;
    if (_replaced.contains(cache)) {
      return 'The image disk cache that NetImage.defaultCache or '
          'NetImage.memoryCache replaced cannot use its directory: another '
          'cache has it open (one on the same directory that NetImage could '
          'not tell, such as the cache that replaced it), and clears what '
          'is there.';
    }
    if (_replaced.isEmpty && _keptOwn.isEmpty) return null;
    return 'The image disk cache cannot use its directory: another cache '
        'has it open, and this one works in memory for as long as it is '
        'open. A cache that NetImage.defaultCache or NetImage.memoryCache '
        'replaced is kept open until the next sign-out '
        '(NetImage.clearAuthorized() or clearAll()) clears it, and may have '
        'it: before the new cache is '
        'used, clear the one replaced through NetImage '
        '(NetImage.clearAuthorized(cache: ...)) and close it (a sign-out '
        'clears the new cache too, while the one replaced is still open).';
  }

  /// Calls [onCacheError], as it is set now, with an error of a default
  /// cache or of its store, which were logged already.
  static void reportCacheError(Object error, StackTrace stackTrace) {
    final hook = onCacheError;
    if (hook == null) return;
    try {
      hook(error, stackTrace);
    } on Object catch (e, s) {
      log(
        LogLevel.error,
        'NetImage onCacheError threw',
        error: e,
        stackTrace: s,
      );
    }
  }

  static bool _warnedAboutCacheAndMode = false;

  /// The caches of the app's own that images were loaded through (see
  /// [cacheFor]), held weakly: a cache that the app let go of leaves this
  /// list too.
  static final _ownCaches = <WeakReference<NetCache>>[];
  static final _ownCacheNoted = Expando<bool>();

  /// Notes [cache], a cache of the app's own that an image is loaded
  /// through, once: a call without a cache that runs asks it (see
  /// [signOutsOfAll]), and so does one with a cache that has a closed cache
  /// on its directory (see [_tellForClosed]).
  static void _noteOwnCache(NetCache cache) {
    if (_ownCacheNoted[cache] ?? false) return;
    _ownCacheNoted[cache] = true;
    _clearIfLetGoBeforeSignOut(cache);
    _ownCaches
      ..removeWhere((ref) => ref.target == null)
      ..add(WeakReference(cache));
    for (final told in [...signOutsOfAll]) {
      told(cache);
    }
    _tellForClosed(cache);
  }

  /// The calls of `NetImage.clearAuthorized` and `NetImage.clearAll`
  /// without a cache that are in progress: each is told of a cache of the
  /// app's own that is first noted (see [cacheFor]), and of a cache that
  /// is set as `NetImage.defaultCache` or `NetImage.memoryCache` (see
  /// [_setAsDefault]), while it runs, in the turn in which it is, and asks
  /// that cache at once.
  static final signOutsOfAll = <void Function(NetCache cache)>{};

  /// The calls of `NetImage.clearAuthorized` and `NetImage.clearAll` with
  /// a cache that are in progress, each with the caches on the directory
  /// of that cache: that cache, and each one set, made or first noted since
  /// that was asked. Each is told of a cache that is set as
  /// `NetImage.defaultCache` or `NetImage.memoryCache` while it runs and closes
  /// one of them, as it has its directory (see [_closeForDirectoryOf]), has the
  /// directory of one of them that is closed (see [_tellForClosed]; also of a
  /// cache that [diskCache] or [memoryCache] makes, or one of the app's own
  /// that is first noted), in the turn in which it is, and asks that cache at
  /// once.
  static final signOutsOfCache =
      <void Function(NetCache cache), Set<NetCache>>{};

  /// The caches of the app's own that images were loaded through since
  /// the app started, and that are still open: `NetImage.clearAuthorized`
  /// and `NetImage.clearAll`, called without a cache, remove the
  /// responses of authorized requests from them too.
  static List<NetCache> get ownCaches => [
    for (final ref in _ownCaches)
      if (ref.target case final cache? when !cache.isClosed) cache,
  ];

  /// The cache for an image with [cache] and [mode] set (or null). A
  /// [cache] wins over [mode].
  static NetCache cacheFor(NetCache? cache, NetImageMode? mode) {
    final fake = debugOverride;
    if (fake != null) return fake.cache;
    if (cache != null) {
      assert(() {
        if (mode != null && !_warnedAboutCacheAndMode) {
          _warnedAboutCacheAndMode = true;
          log(
            LogLevel.warning,
            'NetImage: both cache and mode are set; the cache is used and '
            'mode is ignored.',
          );
        }
        return true;
      }());
      _noteOwnCache(cache);
      NetImageRegistry.watchClears(cache);
      return cache;
    }
    final memoryOnly = kIsWeb && !webPersistentCache;
    final effective =
        mode ?? (memoryOnly ? NetImageMode.memory : NetImageMode.disk);
    final chosen = switch (effective) {
      NetImageMode.memory => memoryCache,
      NetImageMode.disk ||
      NetImageMode.none => memoryOnly ? memoryCache : diskCache,
    };
    NetImageRegistry.watchClears(chosen);
    return chosen;
  }

  /// Logs [message] from [package] when [level] is enabled by [logLevel],
  /// to [onLog] or else to `dart:developer`.
  static void log(
    LogLevel level,
    String message, {
    Object? error,
    StackTrace? stackTrace,
    String package = 'net_image',
  }) {
    if (level == LogLevel.none || level.index > logLevel.index) return;
    final record = NetLogRecord(
      level: level,
      message: message,
      package: package,
      time: DateTime.now(),
      error: error,
      stackTrace: stackTrace,
    );
    final handler = onLog;
    if (handler != null) {
      handler(record);
    } else {
      record.writeToDeveloperLog();
    }
  }

  /// Logs a failed load and calls the app-wide error hook.
  static void reportLoadError(
    NetImageLoadException error,
    void Function(NetImageLoadException error)? onError,
  ) {
    if (error is NetImageCancelledException) return;
    // Network errors and HTTP errors are expected: info, below the
    // default level. A body that is not an image, or a bad URL, is a
    // problem of the app or the server: warning.
    final level = switch (error) {
      NetImageDecodeException() ||
      NetImageInvalidUrlException() => LogLevel.warning,
      _ => LogLevel.info,
    };
    log(level, error.message, error: error);
    final hook = onError ?? NetImageGlobals.onError;
    if (hook == null) return;
    try {
      hook(error);
    } on Object catch (e, s) {
      log(LogLevel.error, 'NetImage onError threw', error: e, stackTrace: s);
    }
  }
}
