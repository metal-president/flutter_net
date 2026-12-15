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
        'before the default cache is created (before the first image '
        'loads), so they are ignored. To change them now, assign a new '
        'cache to NetImage.defaultCache.',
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

  /// The cache of [NetImageMode.disk].
  static NetCache get diskCache => _diskCache ??= createCache(disk: true);

  static set diskCache(NetCache cache) => _diskCache = cache;

  /// The cache of [NetImageMode.disk], if created.
  static NetCache? get diskCacheOrNull => _diskCache;

  /// The cache of [NetImageMode.memory].
  static NetCache get memoryCache => _memoryCache ??= createCache(disk: false);

  static set memoryCache(NetCache cache) => _memoryCache = cache;

  /// The cache of [NetImageMode.memory], if created.
  static NetCache? get memoryCacheOrNull => _memoryCache;

  /// The caches created so far, for operations on all of them.
  static List<NetCache> get createdCaches => [
    ?debugOverride?.cache,
    ?_diskCache,
    ?_memoryCache,
  ];

  /// Closes and forgets the default caches.
  static Future<void> reset() async {
    final disk = _diskCache;
    final memory = _memoryCache;
    _diskCache = null;
    _memoryCache = null;
    await disk?.close();
    await memory?.close();
  }

  /// Creates a cache with the image defaults.
  static NetCache createCache({required bool disk}) {
    final store = disk && (!kIsWeb || webPersistentCache)
        ? createDiskStore(
            maxBytes: diskCacheBytes,
            memoryBytes: memoryCacheBytes,
            directory: cacheDirectory,
            // Not every error makes the store leave the disk: a flush or
            // a delete that failed is reported here too.
            onError: (error, stack, {required usingMemory}) {
              log(
                LogLevel.warning,
                usingMemory
                    ? 'The image disk cache is not available; using memory.'
                    : 'The image disk cache reported an error.',
                error: error,
                stackTrace: stack,
              );
              reportCacheError(error, stack);
            },
          )
        : MemoryStore(maxBytes: memoryCacheBytes);
    return NetCache(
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

  static void _noteOwnCache(NetCache cache) {
    if (_ownCacheNoted[cache] ?? false) return;
    _ownCacheNoted[cache] = true;
    _ownCaches
      ..removeWhere((ref) => ref.target == null)
      ..add(WeakReference(cache));
    for (final told in [...signOutsOfAll]) {
      told(cache);
    }
  }

  /// The calls of `NetImage.clearAuthorized` and `NetImage.clearAll`
  /// without a cache that are in progress: each is told of a cache of the
  /// app's own that is first noted (see [cacheFor]) while it runs, in the
  /// turn in which it is, and asks that cache at once.
  static final signOutsOfAll = <void Function(NetCache cache)>{};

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
