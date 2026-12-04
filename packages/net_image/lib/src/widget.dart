import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;
import 'package:net_cache/net_cache.dart';

import 'blur_hash.dart';
import 'defaults.dart';
import 'exceptions.dart';
import 'fake.dart';
import 'format.dart';
import 'global.dart';
import 'provider.dart';
import 'registry.dart';
import 'store_web.dart' if (dart.library.io) 'store_io.dart';
import 'types.dart';
import 'view.dart';

/// Shows an image from the network, cached on disk and in memory by
/// default.
///
/// ```dart
/// NetImage('https://example.com/photo.jpg')
/// ```
///
/// A null, empty or invalid [url] shows the error widget instead of
/// throwing. Images already decoded appear in the first frame, without a
/// placeholder or fade; images read from the disk cache appear without a
/// placeholder unless they take longer than the placeholder delay.
///
/// Failures are passed to [errorBuilder] and [onError] as a
/// [NetImageLoadException]; they are never thrown or sent to
/// `FlutterError.onError`.
class NetImage extends StatefulWidget {
  /// Shows the image at [url].
  ///
  /// The arguments not described here are those of Flutter's `Image`, with
  /// the same defaults.
  ///
  /// - [cacheKey]: stores the image under this key instead of its URL, for
  ///   URLs that change for the same image (such as signed URLs).
  /// - [headers]: request headers; [headersBuilder] returns headers
  ///   asynchronously and is called only when the network is needed.
  /// - [cache], [mode], [client]: which cache and HTTP client to use. A
  ///   [cache] wins over [mode] (a debug warning says so when both are
  ///   set).
  /// - [placeholder] / [placeholderBuilder]: shown while loading, after
  ///   [placeholderDelay] (150 ms; zero shows it at once).
  /// - [errorBuilder]: shown when loading fails, with a `retry` callback.
  /// - [loadingBuilder]: shown while downloading, with the progress.
  /// - [fadeIn], [fadeInDuration], [fadeInCurve]: the fade-in.
  /// - [onLoad]: called when the image is shown, with where it came from
  ///   and its cache metadata.
  /// - [onError]: called when loading fails.
  /// - [resize]: the decoded size ([NetImageResize.auto]: the laid-out
  ///   size times the device pixel ratio).
  /// - [keepOldImageOnUrlChange]: keeps the previous image until the new
  ///   one is ready when [url] changes (false).
  /// - [thumbnailUrl]: a small image to show until the image is ready.
  ///   When the image fails, the thumbnail stays and only [onError] is
  ///   called, unless [showErrorOverThumbnail] is true.
  /// - [animate]: false shows only the first frame of animated images
  ///   (true).
  /// - [autoUpdate]: replaces the image when its cache entry is updated,
  ///   for example by a background revalidation.
  /// - [maxRetries]: retries of transient failures (by default those of
  ///   `NetImage.configure`, or else those of the cache: 2 for the default
  ///   caches).
  /// - [webFallback]: how the image is shown on the web when CORS blocks
  ///   reading its bytes.
  /// - [formatOptions]: settings of this image for the formats registered
  ///   with `NetImage.configure(formats: ...)`, such as
  ///   `SvgOptions(currentColor: ...)` of `net_svg`. Each format reads only
  ///   its own type.
  /// - [blurHash]: a BlurHash string whose blurred image is the placeholder
  ///   (instead of [placeholder]), with [blurHashPunch] for its contrast
  ///   (1.0). See [BlurHash].
  const NetImage(
    this.url, {
    super.key,
    this.cacheKey,
    this.headers,
    this.headersBuilder,
    this.cache,
    this.mode,
    this.client,
    this.placeholder,
    this.placeholderBuilder,
    this.placeholderDelay,
    this.errorBuilder,
    this.loadingBuilder,
    this.fadeIn,
    this.fadeInDuration,
    this.fadeInCurve,
    this.onLoad,
    this.onError,
    this.resize,
    this.keepOldImageOnUrlChange,
    this.thumbnailUrl,
    this.showErrorOverThumbnail = false,
    this.animate,
    this.autoUpdate = true,
    this.maxRetries,
    this.webFallback,
    this.formatOptions = const [],
    this.blurHash,
    this.blurHashPunch = 1.0,
    this.scale = 1.0,
    this.width,
    this.height,
    this.fit,
    this.alignment = Alignment.center,
    this.repeat = ImageRepeat.noRepeat,
    this.centerSlice,
    this.matchTextDirection = false,
    this.color,
    this.colorBlendMode,
    this.opacity,
    this.filterQuality = FilterQuality.medium,
    this.isAntiAlias = false,
    this.invertColors = false,
    this.semanticLabel,
    this.excludeFromSemantics = false,
  }) : assert(
         blurHashPunch >= 0 && blurHashPunch <= double.maxFinite,
         'blurHashPunch must be 0 or more',
       ),
       resolveUrl = null;

  /// Shows the image stored under [cacheKey], calling [resolveUrl] for the
  /// URL to download from only when the network is needed (for example a
  /// cloud storage download URL that needs a fresh token).
  ///
  /// ```dart
  /// NetImage.resolve(
  ///   cacheKey: 'avatars/42',
  ///   resolveUrl: () => storage.downloadUrl('avatars/42'),
  /// )
  /// ```
  const NetImage.resolve({
    super.key,
    required String this.cacheKey,
    required UrlResolver this.resolveUrl,
    this.headers,
    this.headersBuilder,
    this.cache,
    this.mode,
    this.client,
    this.placeholder,
    this.placeholderBuilder,
    this.placeholderDelay,
    this.errorBuilder,
    this.loadingBuilder,
    this.fadeIn,
    this.fadeInDuration,
    this.fadeInCurve,
    this.onLoad,
    this.onError,
    this.resize,
    this.keepOldImageOnUrlChange,
    this.thumbnailUrl,
    this.showErrorOverThumbnail = false,
    this.animate,
    this.autoUpdate = true,
    this.maxRetries,
    this.webFallback,
    this.formatOptions = const [],
    this.blurHash,
    this.blurHashPunch = 1.0,
    this.scale = 1.0,
    this.width,
    this.height,
    this.fit,
    this.alignment = Alignment.center,
    this.repeat = ImageRepeat.noRepeat,
    this.centerSlice,
    this.matchTextDirection = false,
    this.color,
    this.colorBlendMode,
    this.opacity,
    this.filterQuality = FilterQuality.medium,
    this.isAntiAlias = false,
    this.invertColors = false,
    this.semanticLabel,
    this.excludeFromSemantics = false,
  }) : assert(
         blurHashPunch >= 0 && blurHashPunch <= double.maxFinite,
         'blurHashPunch must be 0 or more',
       ),
       url = null;

  /// The URL of the image.
  final String? url;

  /// The key to store the image under instead of its URL.
  final String? cacheKey;

  /// Returns the URL to download from, when the network is needed.
  final UrlResolver? resolveUrl;

  /// Request headers. They are not part of the cache key; a server that
  /// varies the image by a header says so with `Vary`.
  final Map<String, String>? headers;

  /// Returns request headers, called only when the network is needed.
  final HeadersBuilder? headersBuilder;

  /// The cache to use instead of the default cache of [mode].
  final NetCache? cache;

  /// Which default cache to use.
  final NetImageMode? mode;

  /// The HTTP client to send the request with.
  final http.Client? client;

  /// Shown while loading.
  final Widget? placeholder;

  /// Builds the widget shown while loading, when [placeholder] is null.
  final NetImagePlaceholderBuilder? placeholderBuilder;

  /// How long to wait before showing the placeholder.
  final Duration? placeholderDelay;

  /// Builds the widget shown when loading fails.
  final NetImageErrorBuilder? errorBuilder;

  /// Builds the widget shown while downloading.
  final NetImageLoadingBuilder? loadingBuilder;

  /// When to fade in.
  final NetImageFadeIn? fadeIn;

  /// How long the fade-in takes.
  final Duration? fadeInDuration;

  /// The curve of the fade-in.
  final Curve? fadeInCurve;

  /// Called when the image is shown.
  final void Function(NetImageLoadInfo info)? onLoad;

  /// Called when loading fails.
  final void Function(NetImageLoadException error)? onError;

  /// The decoded size.
  final NetImageResize? resize;

  /// Whether the previous image stays until the new one is ready when
  /// [url] changes.
  final bool? keepOldImageOnUrlChange;

  /// A small image shown until the image is ready.
  final String? thumbnailUrl;

  /// Whether a failure replaces the thumbnail with the error widget.
  final bool showErrorOverThumbnail;

  /// Whether animated images play.
  final bool? animate;

  /// Whether the image is replaced when its cache entry is updated.
  final bool autoUpdate;

  /// How many times transient failures are retried.
  final int? maxRetries;

  /// How the image is shown on the web when CORS blocks reading it.
  final NetImageWebFallback? webFallback;

  /// Settings of this image for the registered formats.
  final List<NetImageFormatOptions> formatOptions;

  /// A BlurHash string of the image, whose blurred image is shown as the
  /// placeholder, after [placeholderDelay] like any placeholder.
  ///
  /// It is decoded in the first frame to 32 pixels on the longer side,
  /// with the aspect ratio of [width] and [height] when both are given
  /// (square otherwise), and stretched over the space of the image with
  /// [fit] (`BoxFit.fill` when null), [alignment] and
  /// [matchTextDirection]. The 200 most recently decoded BlurHash images
  /// are kept in memory.
  ///
  /// It wins over [placeholder] and [placeholderBuilder] (a debug warning
  /// says so when both are set). An invalid string shows the placeholder
  /// as if [blurHash] were null, with a debug warning.
  final String? blurHash;

  /// The contrast of the [blurHash] image: above 1 raises it, below 1
  /// lowers it (1.0).
  final double blurHashPunch;

  /// See `Image.scale` (for `NetworkImage`).
  final double scale;

  /// See `Image.width`.
  final double? width;

  /// See `Image.height`.
  final double? height;

  /// How the image is inscribed into its box. When null, a raster image is
  /// drawn as `Image` draws it: `BoxFit.scaleDown` (`BoxFit.fill` with a
  /// [centerSlice]), so it is never drawn larger than its size; an image of
  /// an added format such as SVG, which is sharp at any size, uses
  /// `BoxFit.contain`. A given fit applies to every format. (Through
  /// `NetImage.provider`, the widget that paints the image chooses.)
  final BoxFit? fit;

  /// See `Image.alignment`.
  final AlignmentGeometry alignment;

  /// See `Image.repeat`.
  final ImageRepeat repeat;

  /// See `Image.centerSlice`.
  final Rect? centerSlice;

  /// See `Image.matchTextDirection`.
  final bool matchTextDirection;

  /// See `Image.color`.
  final Color? color;

  /// See `Image.colorBlendMode`.
  final BlendMode? colorBlendMode;

  /// See `Image.opacity`.
  final Animation<double>? opacity;

  /// See `Image.filterQuality`.
  final FilterQuality filterQuality;

  /// See `Image.isAntiAlias`.
  final bool isAntiAlias;

  /// See `Image.invertColors`.
  final bool invertColors;

  /// See `Image.semanticLabel`.
  final String? semanticLabel;

  /// See `Image.excludeFromSemantics`.
  final bool excludeFromSemantics;

  // -------------------------------------------------------------------
  // App-wide settings and operations
  // -------------------------------------------------------------------

  /// Sets the network and cache settings of every image, for the whole
  /// app. Optional; call it before `runApp`. Null arguments keep the
  /// current value.
  ///
  /// - [client]: the HTTP client of the image requests.
  /// - [cacheDirectory]: the directory of [defaultCache] (by default a
  ///   `net_image` folder in the application cache directory).
  /// - [diskCacheBytes]: the disk size of [defaultCache] (200 MB; 50 MB in
  ///   IndexedDB on the web).
  /// - [memoryCacheBytes]: the memory size of the default caches (32 MB).
  /// - [maxRetries]: retries of transient failures, for every cache
  ///   (by default each cache's own: 2 for the default caches).
  /// - [logLevel], [onLog]: logging ([LogLevel.warning]; expected network
  ///   errors are not logged). With no [onLog], messages go to
  ///   `dart:developer`.
  /// - [onError]: called for every failed load, for example to send it to
  ///   an analytics service.
  /// - [formats]: image formats shown in addition to those the platform
  ///   decodes, tried in this order, such as `svgFormat` of the `net_svg`
  ///   package. They replace the formats registered before.
  /// - [webPersistentCache]: on the web, keep the images of [defaultCache]
  ///   in the browser's IndexedDB (`IndexedDbStore` of
  ///   `package:net_cache/web.dart`), so that they survive reloads, and
  ///   make [NetImageMode.disk] the default mode there. False by default:
  ///   images are kept in memory, and the browser's own HTTP cache keeps
  ///   them across visits as the server's `Cache-Control` allows.
  ///
  /// [client], [maxRetries], logging, [onError] and [formats] apply to the
  /// loads started after the call, also for `NetImageProvider`s used without a
  /// `BuildContext`. [cacheDirectory], the sizes and [webPersistentCache]
  /// apply only before the
  /// default cache is created (before the first image loads); later they
  /// are ignored with a warning. To change them then, assign a new cache
  /// to [defaultCache].
  static void configure({
    http.Client? client,
    String? cacheDirectory,
    int? diskCacheBytes,
    int? memoryCacheBytes,
    int? maxRetries,
    LogLevel? logLevel,
    LogHandler? onLog,
    void Function(NetImageLoadException error)? onError,
    List<NetImageFormat>? formats,
    bool? webPersistentCache,
  }) => NetImageGlobals.configure(
    client: client,
    cacheDirectory: cacheDirectory,
    diskCacheBytes: diskCacheBytes,
    memoryCacheBytes: memoryCacheBytes,
    maxRetries: maxRetries,
    logLevel: logLevel,
    onLog: onLog,
    onError: onError,
    formats: formats,
    webPersistentCache: webPersistentCache,
  );

  /// Restores the settings of [configure] and [defaults], for tests.
  /// Caches that already exist are kept.
  @visibleForTesting
  static void resetConfiguration() {
    NetImageGlobals.resetConfiguration();
    NetImageGlobals.defaults = const NetImageDefaultsData();
  }

  /// The app-wide display defaults. A [NetImageDefaults] widget and the
  /// arguments of each `NetImage` take precedence.
  static NetImageDefaultsData get defaults => NetImageGlobals.defaults;

  static set defaults(NetImageDefaultsData value) =>
      NetImageGlobals.defaults = value;

  /// The cache of [NetImageMode.disk]: a disk store of 200 MB in the
  /// application cache directory with a 32 MB memory layer in front of it,
  /// heuristic freshness for images and 2 retries (see [configure]). On
  /// the web it keeps images in memory, or with `webPersistentCache` in
  /// IndexedDB (50 MB). Created on first use; may be replaced, which
  /// closes the previous one.
  static NetCache get defaultCache => NetImageGlobals.diskCache;

  static set defaultCache(NetCache cache) {
    final old = NetImageGlobals.diskCacheOrNull;
    NetImageGlobals.diskCache = cache;
    if (old != null && !identical(old, cache)) unawaited(old.close());
  }

  /// The cache of [NetImageMode.memory]: 32 MB in memory. Created on first
  /// use; may be replaced.
  static NetCache get memoryCache => NetImageGlobals.memoryCache;

  static set memoryCache(NetCache cache) => NetImageGlobals.memoryCache = cache;

  /// Whether [cache] (by default [defaultCache]) keeps images on disk (on
  /// the web: in IndexedDB). False for a memory store, and when the store
  /// could not use its directory or database and works in memory instead
  /// (for example on Windows after a hot restart, until the app restarts,
  /// or in some private browser windows); a warning is logged when that
  /// happens.
  static Future<bool> isDiskAvailable({NetCache? cache}) =>
      storeUsesDisk((cache ?? defaultCache).store);

  /// Creates a cache with the settings of [defaultCache], for example
  /// with another [client].
  static NetCache createCache({
    CacheStore? store,
    http.Client? client,
    FreshnessOptions freshness = FreshnessOptions.images,
    RetryOptions retry = const RetryOptions(maxRetries: 2),
  }) {
    if (store == null && client == null) {
      return NetImageGlobals.createCache(disk: true);
    }
    return NetCache(
      store: store ?? MemoryStore(maxBytes: defaultMemoryBytes),
      client: client,
      freshness: freshness,
      retry: retry,
    );
  }

  /// Replaces the network and every cache in tests; see [FakeNetImage].
  /// Setting it also empties Flutter's `ImageCache`.
  @visibleForTesting
  static FakeNetImage? get debugOverride => NetImageGlobals.debugOverride;

  @visibleForTesting
  static set debugOverride(FakeNetImage? fake) {
    NetImageGlobals.debugOverride = fake;
    NetImageRegistry.evictAllVariants();
    PaintingBinding.instance.imageCache
      ..clear()
      ..clearLiveImages();
  }

  /// A [NetImageProvider] for [url], for widgets that take an
  /// [ImageProvider]. [resize] must be explicit here.
  static NetImageProvider provider(
    String? url, {
    String? cacheKey,
    Map<String, String>? headers,
    HeadersBuilder? headersBuilder,
    NetCache? cache,
    NetImageMode? mode,
    double scale = 1.0,
    NetImageResize resize = NetImageResize.none,
    bool animate = true,
    List<NetImageFormatOptions> formatOptions = const [],
  }) => NetImageProvider(
    url,
    cacheKey: cacheKey,
    headers: headers,
    headersBuilder: headersBuilder,
    cache: cache,
    mode: mode,
    scale: scale,
    resize: resize,
    animate: animate,
    formatOptions: formatOptions,
  );

  /// Downloads [url] into the cache without decoding it, for images that
  /// will be shown soon. Returns true when the image is stored (also when a
  /// fresh one was already stored) and false when it failed.
  ///
  /// Never throws, since it is often called without `await`: failures go
  /// to `onError` of [defaults] and to the log.
  static Future<bool> prefetch(
    String url, {
    String? cacheKey,
    Map<String, String>? headers,
    NetCache? cache,
    NetImageMode? mode,
  }) async {
    final uri = parseImageUrl(url);
    if (uri == null) {
      NetImageGlobals.reportLoadError(NetImageInvalidUrlException(url), null);
      return false;
    }
    try {
      await NetImageGlobals.cacheFor(cache, mode).prefetchWithInfo(
        uri,
        headers: headers,
        cacheKey: cacheKey,
        client: NetImageGlobals.client,
      );
      return true;
    } on Object catch (error) {
      NetImageGlobals.reportLoadError(convertLoadError(error, uri), null);
      return false;
    }
  }

  /// Downloads and decodes [url] into Flutter's `ImageCache`, so that a
  /// `NetImage` with the same URL, [resize] and [formatOptions] appears in
  /// its first frame. Returns true when the image is decoded and false when
  /// it failed.
  ///
  /// Never throws, like [prefetch]: failures go to the `onError` of
  /// [configure] and to the log.
  static Future<bool> precache(
    BuildContext context,
    String url, {
    String? cacheKey,
    Map<String, String>? headers,
    NetCache? cache,
    NetImageMode? mode,
    NetImageResize resize = NetImageResize.none,
    List<NetImageFormatOptions> formatOptions = const [],
  }) async {
    if (parseImageUrl(url) == null) {
      NetImageGlobals.reportLoadError(NetImageInvalidUrlException(url), null);
      return false;
    }
    var ok = true;
    try {
      await precacheImage(
        provider(
          url,
          cacheKey: cacheKey,
          headers: headers,
          cache: cache,
          mode: mode,
          resize: resize,
          formatOptions: formatOptions,
        ),
        context,
        // The provider has already reported the error.
        onError: (_, _) => ok = false,
      );
    } on Object {
      ok = false;
    }
    return ok;
  }

  /// Removes the image at [target] (a URL or a cache key) from the caches
  /// and from Flutter's `ImageCache`, including every decoded size, and
  /// reloads the `NetImage` widgets showing it.
  static Future<void> evict(String target, {NetCache? cache}) async {
    final key = NetCache.keyOf(target);
    for (final c in _caches(cache)) {
      await c.remove(target);
    }
    NetImageRegistry.evictVariants(key);
    for (final client in NetImageRegistry.clientsOf(key)) {
      client.reload(keepShown: false);
    }
  }

  /// Confirms the image at [target] with the server without removing it
  /// first. Widgets showing it switch to the new image if it changed.
  static Future<void> refresh(String target, {NetCache? cache}) async {
    final key = NetCache.keyOf(target);
    final clients = NetImageRegistry.clientsOf(key);
    if (clients.isNotEmpty) {
      NetImageRegistry.evictVariants(key);
      for (final client in clients) {
        client.reload(revalidate: true);
      }
      return;
    }
    final uri = parseImageUrl(target);
    if (uri == null) return;
    try {
      await NetImageGlobals.cacheFor(cache, null).prefetchWithInfo(
        uri,
        policy: CachePolicy.revalidate,
        client: NetImageGlobals.client,
      );
      NetImageRegistry.evictVariants(key);
    } on Object catch (error) {
      NetImageGlobals.reportLoadError(convertLoadError(error, uri), null);
    }
  }

  /// Loads again every shown image that failed, for example after
  /// pull-to-refresh.
  static void retryAll() {
    for (final client in NetImageRegistry.allClients) {
      if (client.hasError) client.reload(keepShown: false);
    }
  }

  /// Removes every image from the default caches (or [cache]) and from
  /// Flutter's `ImageCache`, and reloads the shown images.
  static Future<void> clearAll({NetCache? cache}) async {
    for (final c in _caches(cache)) {
      await c.clear();
    }
    NetImageRegistry.evictAllVariants();
    PaintingBinding.instance.imageCache.clearLiveImages();
    for (final client in NetImageRegistry.allClients) {
      client.reload(keepShown: false);
    }
  }

  /// Removes the images stored from authorized requests (by default,
  /// requests with an `Authorization` or `Cookie` header) from the default
  /// caches (or [cache]), together with their decoded variants in
  /// Flutter's `ImageCache`, and reloads the widgets showing them. Call it
  /// when the user signs out or switches accounts: the `ImageCache` keys do
  /// not include headers, so a decoded image of the previous user could
  /// otherwise be shown. Returns how many entries were removed.
  static Future<int> clearAuthorized({NetCache? cache}) async {
    var removed = 0;
    final keys = NetImageRegistry.takeAuthorized();
    for (final c in _caches(cache)) {
      try {
        final cleared = await c.clearAuthorizedKeys();
        keys.addAll(cleared);
        removed += cleared.length;
      } on Object catch (error, stack) {
        NetImageGlobals.log(
          LogLevel.warning,
          'NetImage.clearAuthorized failed for a cache',
          error: error,
          stackTrace: stack,
        );
      }
    }
    for (final key in keys) {
      NetImageRegistry.evictVariants(key);
      for (final client in NetImageRegistry.clientsOf(key)) {
        client.reload(keepShown: false);
      }
    }
    return removed;
  }

  /// Stores [bytes] as the image at [target] (a URL or a cache key), for
  /// example right after uploading it, so that it is not downloaded again.
  /// Widgets showing it switch to the new image.
  ///
  /// [freshFor] is required: without server headers there is no safe
  /// default. `Duration.zero` stores the image but asks the server before
  /// each use. [etag] and [lastModified] (from the upload response, for
  /// example) let that request be a cheap revalidation; [contentType] and
  /// [headers] are stored as response headers.
  static Future<CacheInfo> put(
    String target,
    List<int> bytes, {
    required Duration freshFor,
    String? contentType,
    String? etag,
    String? lastModified,
    Map<String, String>? headers,
    NetCache? cache,
    NetImageMode? mode,
  }) async {
    final info = await NetImageGlobals.cacheFor(cache, mode).put(
      target,
      bytes,
      freshFor: freshFor,
      headers: {
        ...?headers,
        'content-type': ?contentType,
        'etag': ?etag,
        'last-modified': ?lastModified,
      },
    );
    final key = NetCache.keyOf(target);
    NetImageRegistry.evictVariants(key);
    for (final client in NetImageRegistry.clientsOf(key)) {
      client.reload();
    }
    return info;
  }

  static List<NetCache> _caches(NetCache? cache) {
    if (cache != null) return [cache];
    final fake = NetImageGlobals.debugOverride;
    if (fake != null) return [fake.cache];
    // On the web without the persistent cache, images go to the memory
    // cache only. The memory cache holds nothing before it is created.
    return [
      if (!kIsWeb || NetImageGlobals.webPersistentCache)
        NetImageGlobals.diskCache,
      ?NetImageGlobals.memoryCacheOrNull,
    ];
  }

  @override
  State<NetImage> createState() => _NetImageState();
}

class _NetImageState extends State<NetImage> {
  NetImageDefaultsData get _data {
    final local = NetImageDefaults.maybeOf(context);
    final global = NetImageGlobals.defaults;
    return (local == null ? global : local.merge(global)).merge(
      builtInDefaults,
    );
  }

  NetImageProvider _providerFor(
    String? url,
    NetImageDefaultsData data,
    NetImageResize resize, {
    String? cacheKey,
    UrlResolver? resolveUrl,
  }) {
    final provider = NetImageProvider(
      url,
      cacheKey: cacheKey,
      resolveUrl: resolveUrl,
      headers: widget.headers,
      headersBuilder: widget.headersBuilder,
      cache: widget.cache,
      mode: widget.mode,
      client: widget.client,
      scale: widget.scale,
      resize: resize,
      animate: widget.animate ?? data.animate!,
      maxRetries: widget.maxRetries,
      formatOptions: widget.formatOptions,
    );
    // A new instance on every build: NetImageView compares providers by
    // value, so a rebuild does not reload the image, while later loads
    // (retry, refresh, updates) use the current headers and client.
    return provider;
  }

  ExactResize? _autoSize(BoxConstraints? constraints, bool animate) {
    final media = MediaQuery.maybeOf(context);
    final ratio = media?.devicePixelRatio ?? 1.0;
    double? width = widget.width;
    double? height = widget.height;
    if (constraints != null) {
      width ??= constraints.hasBoundedWidth ? constraints.maxWidth : null;
      height ??= constraints.hasBoundedHeight ? constraints.maxHeight : null;
    }
    if (width == null && height == null) {
      final screen = media?.size;
      if (screen == null) return null;
      width = screen.width;
      height = screen.height;
    }
    final fit = widget.fit;
    if (fit == BoxFit.none) return null;
    if (fit == BoxFit.fitWidth) height = null;
    if (fit == BoxFit.fitHeight) width = null;
    final w = _bucket(width, ratio);
    final h = _bucket(height, ratio);
    if (w == null && h == null) return null;
    final cover = fit == BoxFit.cover || fit == BoxFit.fill;
    return _reuseLarger(
      ExactResize(width: w, height: h, cover: cover && w != null && h != null),
      animate,
      ratio,
    );
  }

  /// A decoded variant of this image in the `ImageCache` that is at least
  /// as large as [needed], or [needed]. During a size animation (a `Hero`,
  /// an `AnimatedContainer`) this decodes again only when the size grows
  /// past what is decoded, not on every frame.
  ExactResize _reuseLarger(ExactResize needed, bool animate, double ratio) {
    final cacheKey = widget.cacheKey;
    final String key;
    if (cacheKey != null && cacheKey.trim().isNotEmpty) {
      key = NetCache.keyOf(cacheKey);
    } else {
      final uri = parseImageUrl(widget.url);
      if (uri == null) return needed;
      key = NetCache.keyOf(uri);
    }
    bool covers(int? have, int? want) =>
        want == null ? have == null : have != null && have >= want;
    final imageCache = PaintingBinding.instance.imageCache;
    ExactResize? best;
    var bestArea = 0;
    for (final variant in NetImageRegistry.variantsOf(key)) {
      if (variant.scale != widget.scale ||
          variant.devicePixelRatio != ratio ||
          variant.animate != animate ||
          variant.cover != needed.cover ||
          !covers(variant.width, needed.width) ||
          !covers(variant.height, needed.height) ||
          !imageCache.containsKey(variant)) {
        continue;
      }
      final area = (variant.width ?? 1) * (variant.height ?? 1);
      if (best == null || area < bestArea) {
        best = ExactResize(
          width: variant.width,
          height: variant.height,
          cover: variant.cover,
        );
        bestArea = area;
      }
    }
    return best ?? needed;
  }

  /// Rounds a size up to a multiple of 64 physical pixels, so that small
  /// layout changes do not create a new decoded variant.
  static int? _bucket(double? logical, double ratio) {
    if (logical == null || !logical.isFinite || logical <= 0) return null;
    final pixels = (logical * ratio).ceil();
    return math.max(64, ((pixels + 63) ~/ 64) * 64);
  }

  bool get _needsLayout =>
      !(widget.width != null &&
          widget.width!.isFinite &&
          widget.height != null &&
          widget.height!.isFinite);

  static bool _warnedAboutBlurHashAndPlaceholder = false;

  /// Invalid BlurHash strings already warned about (at most 32).
  static final _warnedBlurHashes = <String>{};

  /// The placeholder of [NetImage.blurHash], or null when there is none or
  /// it is invalid.
  Widget? _blurHashPlaceholder() {
    final hash = widget.blurHash;
    if (hash == null) return null;
    final width = widget.width;
    final height = widget.height;
    final size = BlurHash.sizeFor(
      width != null && height != null ? width / height : null,
    );
    final punch = widget.blurHashPunch;
    final pixels = BlurHash.decode(
      hash,
      width: size.width,
      height: size.height,
      // Checked by an assert; in release, a bad value draws as 1.0.
      punch: punch.isFinite && punch >= 0 ? punch : 1.0,
    );
    assert(() {
      if (pixels == null) {
        if (_warnedBlurHashes.length < 32 && _warnedBlurHashes.add(hash)) {
          NetImageGlobals.log(
            LogLevel.warning,
            'NetImage: "$hash" is not a valid BlurHash; it is not shown.',
          );
        }
      } else if ((widget.placeholder != null ||
              widget.placeholderBuilder != null) &&
          !_warnedAboutBlurHashAndPlaceholder) {
        _warnedAboutBlurHashAndPlaceholder = true;
        NetImageGlobals.log(
          LogLevel.warning,
          'NetImage: both blurHash and a placeholder are set; the BlurHash '
          'is shown and the placeholder is ignored.',
        );
      }
      return true;
    }());
    if (pixels == null) return null;
    return BlurHashView(
      pixels: pixels,
      fit: widget.fit ?? BoxFit.fill,
      alignment: widget.alignment,
      matchTextDirection: widget.matchTextDirection,
    );
  }

  Widget _view(NetImageDefaultsData data, NetImageResize resize) {
    final provider = _providerFor(
      widget.url,
      data,
      resize,
      cacheKey: widget.cacheKey,
      resolveUrl: widget.resolveUrl,
    );
    final thumbnailUrl = widget.thumbnailUrl;
    final thumbnail = thumbnailUrl == null
        ? null
        : _providerFor(thumbnailUrl, data, resize);
    final blurHash = _blurHashPlaceholder();
    return NetImageView(
      provider: provider,
      thumbnail: thumbnail,
      settings: ImageSettings(
        placeholder: blurHash ?? widget.placeholder ?? data.placeholder,
        placeholderBuilder: blurHash != null
            ? null
            : widget.placeholderBuilder ?? data.placeholderBuilder,
        placeholderDelay: widget.placeholderDelay ?? data.placeholderDelay!,
        errorBuilder: widget.errorBuilder ?? data.errorBuilder,
        loadingBuilder: widget.loadingBuilder ?? data.loadingBuilder,
        fadeIn: widget.fadeIn ?? data.fadeIn!,
        fadeInDuration: widget.fadeInDuration ?? data.fadeInDuration!,
        fadeInCurve: widget.fadeInCurve ?? data.fadeInCurve!,
        webFallback: widget.webFallback ?? data.webFallback!,
      ),
      paint: ImagePaint(
        width: widget.width,
        height: widget.height,
        fit: widget.fit,
        alignment: widget.alignment,
        repeat: widget.repeat,
        centerSlice: widget.centerSlice,
        matchTextDirection: widget.matchTextDirection,
        color: widget.color,
        colorBlendMode: widget.colorBlendMode,
        opacity: widget.opacity,
        filterQuality: widget.filterQuality,
        isAntiAlias: widget.isAntiAlias,
        invertColors: widget.invertColors,
        semanticLabel: widget.semanticLabel,
        excludeFromSemantics: widget.excludeFromSemantics,
      ),
      showErrorOverThumbnail: widget.showErrorOverThumbnail,
      keepOldImageOnUrlChange:
          widget.keepOldImageOnUrlChange ?? data.keepOldImageOnUrlChange!,
      autoUpdate: widget.autoUpdate,
      onLoad: widget.onLoad,
      onError: widget.onError,
    );
  }

  @override
  Widget build(BuildContext context) {
    final data = _data;
    final resize = widget.resize ?? data.resize!;
    if (resize is ExactResize || identical(resize, NetImageResize.none)) {
      return _view(data, resize);
    }
    final animate = widget.animate ?? data.animate!;
    if (!_needsLayout) {
      return _view(data, _autoSize(null, animate) ?? NetImageResize.none);
    }
    return LayoutBuilder(
      builder: (context, constraints) =>
          _view(data, _autoSize(constraints, animate) ?? NetImageResize.none),
    );
  }
}
