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
  ///
  /// Pass credentials that change with the user with [headersBuilder]:
  /// fixed headers with credentials that the widget got before a call of
  /// [NetImage.clearAuthorized] or [NetImage.clearAll], or while it ran,
  /// are not sent after the call, nor after a clear of its cache that the
  /// app or another tab made (see [NetImage.clearAuthorized]).
  final Map<String, String>? headers;

  /// Returns request headers, called only when the network is needed.
  final HeadersBuilder? headersBuilder;

  /// The cache to use instead of the default cache of [mode].
  ///
  /// Clear such a cache through [NetImage.clearAuthorized] or
  /// [NetImage.clearAll] (given as their `cache`), not with its own
  /// `clearAuthorized`: that one does not remove what [NetImage.put]
  /// stored under the URLs that were loaded with credentials. (After its
  /// own `clear` or `clearAuthorized`, the widgets drop the decoded images
  /// once the cache has removed.)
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
  /// - [onCacheError]: called with the errors of the default caches
  ///   ([defaultCache], [memoryCache]) that fail no load: those that their
  ///   `NetCache` gives its `onError` (a failed write to the store, or a
  ///   failed revalidation in the background, for example), and those that
  ///   the store of the default disk cache gives its own (a failed write
  ///   of its index, or the switch to memory). A [NetCacheStoreException]
  ///   whose [NetCacheStoreException.incompleteClear] is set tells that
  ///   [clearAuthorized] or [clearAll] could not remove everything: see
  ///   "Signing out" in the README. These errors are logged too. Not
  ///   called for a cache of your own (give it an `onError`), nor for a
  ///   failed load (see [onError]). An error that it throws is logged.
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
  /// `BuildContext`; [onCacheError], to the errors after the call, also of
  /// default caches that exist already. [cacheDirectory], the sizes and
  /// [webPersistentCache]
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
    void Function(Object error, StackTrace stackTrace)? onCacheError,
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
    onCacheError: onCacheError,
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
  /// closes the previous one. A cache of your own on the directory of the
  /// previous one can use that directory once you awaited the `close` of
  /// the previous one, which waits for the close that the replacement
  /// started.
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
  /// will be shown soon. Returns true when the request succeeded or a
  /// fresh image was already stored, and false when it failed.
  ///
  /// Never throws, since it is often called without `await`: failures go
  /// to the `onError` of [configure] and to the log.
  ///
  /// True means that the request succeeded: a response that the cache
  /// may not store (`no-store`, for example) gives true as well. While
  /// the user signs out ([clearAuthorized], [clearAll]), a prefetch with
  /// the [headers] of an authorized request sends nothing, as a load
  /// does: it returns false once the sign-out has ended. One that was
  /// sent before the sign-out, and whose response came after it started,
  /// is not stored, and returns false too. (One whose response had begun
  /// to arrive when the sign-out started is not stored either, but may
  /// still return true.)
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
      final target = NetImageGlobals.cacheFor(cache, mode);
      // As a load that may send credentials (see SignOutWatch): nothing
      // is sent while a sign-out is in progress.
      final authorized =
          headers != null && isAuthorizedRequest(target, headers);
      final signOutEnd = NetImageRegistry.signOutEnd;
      if (signOutEnd != null && authorized) {
        await signOutEnd;
        return false;
      }
      // As for a load with credentials: what [put] stores under its key
      // goes at the next sign-out.
      if (authorized) {
        NetImageRegistry.markRequestedWithCredentials(
          NetCache.keyOf(cacheKey ?? uri),
        );
      }
      final signOuts = NetImageRegistry.signOuts;
      final info = await target.prefetchWithInfo(
        uri,
        headers: headers,
        cacheKey: cacheKey,
        client: NetImageGlobals.client,
      );
      // Not stored for a user who signed out meanwhile.
      return info.notStoredReason != NotStoredReason.authorized ||
          NetImageRegistry.signOuts == signOuts;
    } on Object catch (error) {
      NetImageGlobals.reportLoadError(convertLoadError(error, uri), null);
      return false;
    }
  }

  /// Downloads and decodes [url] into Flutter's `ImageCache`, so that a
  /// `NetImage` with the same URL, [resize] and [formatOptions] appears in
  /// its first frame. Returns true when the image is decoded and false when
  /// it failed, or when the user signed out while an image of an
  /// authorized request loaded (see [clearAuthorized]).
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
      final image = provider(
        url,
        cacheKey: cacheKey,
        headers: headers,
        cache: cache,
        mode: mode,
        resize: resize,
        formatOptions: formatOptions,
      );
      // The load that precacheImage waits for: the same one, by its key
      // in the ImageCache.
      final stream = image.resolve(createLocalImageConfiguration(context));
      await precacheImage(
        image,
        context,
        // The provider has already reported the error.
        onError: (_, _) => ok = false,
      );
      // Not decoded for a user who signed out meanwhile: what came is
      // the empty image of a load that ended.
      if (endedBySignOut(stream.completer)) ok = false;
    } on Object {
      ok = false;
    }
    return ok;
  }

  /// Removes the image at [target] (a URL or a cache key) from the caches
  /// and from Flutter's `ImageCache`, including every decoded size, and
  /// reloads the `NetImage` widgets showing it. It asks every cache in
  /// the turn of the call: one that closes right after the call (the
  /// setter of [defaultCache] closes the cache that it replaces) removes
  /// before it closes.
  static Future<void> evict(String target, {NetCache? cache}) async {
    final key = NetCache.keyOf(target);
    // From every cache in the turn of the call: a cache that the app
    // closes right after the call (without waiting for it) removes before
    // it closes.
    await Future.wait([for (final c in _caches(cache)) c.remove(target)]);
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
  ///
  /// It does all that [clearAuthorized] does, also in the other caches
  /// that images were loaded through (whose other responses stay, when
  /// no [cache] is given): the images of authorized
  /// requests are treated as there (a load that started before the call
  /// gives its image to nobody, one that may send credentials and starts
  /// during the call sends nothing, and the widgets that show or load
  /// such an image load again after the first frame that follows the end
  /// of the call), so that it can be called when the user signs out as
  /// well. The widgets that show other images load again at once, unless
  /// they have a `headersBuilder`: those load again after the call too.
  /// Close a cache that this call clears only once the call has returned.
  /// A default one, or one that was passed as [cache], that is closed
  /// while the call runs is emptied all the same, and a cache of the
  /// app's own that is closed while a call without [cache] runs still
  /// loses its responses of authorized requests (the call asked it once
  /// it knew it, and its `close` waits for that); warnings can be
  /// logged.
  ///
  /// When a cache cannot be cleared (its store fails), this throws that
  /// failure, once the other caches are cleared and the images of
  /// authorized requests are removed from every cache, the one that
  /// failed included (see `NetCache.clear`): no image of the user who
  /// signed out is left for the next one. A second failure is logged.
  /// When the widgets could not be told first (for example, in debug mode,
  /// the call during a build that [clearAuthorized] describes), that failure
  /// is thrown instead, and the one of the cache is logged; the images of
  /// authorized requests are removed from every cache all the same.
  ///
  /// Where no binding of Flutter exists (in a test without one, for
  /// example), the call empties the caches in the same way, and there is
  /// nothing decoded or shown to forget. The default disk cache may not
  /// find its directory there unless [configure] gave it one
  /// (`cacheDirectory`): the lookup of the platform can need the binding,
  /// as it does in a test. It then works in memory until a binding
  /// exists, and when it finds its directory then, it empties it before
  /// it uses it: what an earlier run stored on the disk is removed then,
  /// and not by this call. [isDiskAvailable] is false until then (see
  /// "Notes" in the README).
  static Future<void> clearAll({NetCache? cache}) => _signOut(
    cache,
    first: (caches) async {
      // Every cache, also when one of them cannot be cleared (a
      // `NetCache.clear` that fails still removes the responses of
      // authorized requests of its cache): the first failure is thrown
      // once the others are cleared and the widgets told, and those
      // after it are logged.
      Object? failure;
      StackTrace? failureStack;
      // Each in the turn of the call (see _signOut), its failure kept
      // until the ones before have ended. (One that is closed throws at
      // once.)
      final clears = [
        for (final c in caches)
          Future<void>.sync(c.clear).then<(Object, StackTrace)?>(
            (_) => null,
            onError: (Object error, StackTrace stack) => (error, stack),
          ),
      ];
      for (final cleared in clears) {
        if (await cleared case (final error, final stack)) {
          if (failure == null) {
            failure = error;
            failureStack = stack;
          } else {
            NetImageGlobals.log(
              LogLevel.warning,
              'Clearing another cache failed too',
              error: error,
              stackTrace: stack,
            );
          }
        }
      }
      NetImageRegistry.evictAllVariants();
      // At once: the load of a widget that may send credentials waits
      // for the end of the sign-out, sends nothing and ends then, and the
      // widget loads again after the frame, as the others of the sign-out
      // (see SignOutWatch).
      for (final client in NetImageRegistry.allClients) {
        client.reload(keepShown: false);
      }
      if (failure != null) Error.throwWithStackTrace(failure, failureStack!);
    },
  );

  /// Removes the images stored from authorized requests (by default,
  /// requests with an `Authorization` or `Cookie` header) from the default
  /// caches and from the other caches that images were loaded through
  /// since the app started (with [cache]: from that cache only), together
  /// with their decoded variants in Flutter's `ImageCache`, and loads the
  /// widgets showing them again.
  /// Call it when the user signs out or switches accounts, once the
  /// credentials are cleared or replaced: the `ImageCache` keys do not
  /// include headers, so a decoded image of the previous user could
  /// otherwise be shown. Returns how many stored entries were removed. A
  /// response of an authorized request that a cache could not remove
  /// counts too (`NetCache.clearAuthorized` leaves it out of its count):
  /// the `onError` of that cache gets an `incompleteClear` for it
  /// (`onCacheError` of [configure], for a default cache).
  ///
  /// An image counts when its request was authorized, whether its response
  /// was stored or not: by the `headers` it was given, or by those its
  /// `headersBuilder` returned for the request. Credentials that a custom
  /// `client` adds itself cannot be told: such images are not found. What
  /// is stored under the URL of an image that counts, without the mark of
  /// an authorized request (an image that [put] stored), is removed too,
  /// as part of the sign-out (`NetCache.removeWhere` with `forSignOut`):
  /// that removal is written before this returns, unless the store can
  /// neither write its index nor delete the files (see
  /// `NetCache.clearAuthorized`); when it cannot end (a `close` that does
  /// not wait longer for it) or the store fails, the `onError` of that
  /// cache gets an `incompleteClear`, and the next start empties a disk
  /// cache; while the app runs, that cache does not return the images
  /// that this removal was for (on the web: in this tab), unless it stores
  /// one in its place (such as one of the next user), and removes them
  /// again at its next flush, sign-out and close. An image counts for that
  /// from such a load by a widget or a provider, or a [prefetch] with such
  /// `headers`, to the next call of this method or of [clearAll] without
  /// [cache] (a call with [cache] removes what [put] stored under its URL from
  /// that cache only: the image still counts for that at the next call).
  /// An image counts too when a widget or a provider that may send
  /// credentials (a `headersBuilder`, or `headers` with credentials) got
  /// it from the cache without the mark of an authorized request (what
  /// [put] stored, or a public image: it is then downloaded again when it
  /// is next needed), unless its `headersBuilder` returned no credentials
  /// for a request to the server (a revalidation). A widget that finds
  /// the image already decoded, or that shares the load of a widget
  /// without credentials, does not count (it loads nothing). See [put]
  /// for the images that an app removes itself.
  /// The decoded images that count are evicted whatever [cache] is given,
  /// which only says which caches are cleared. A cache of the app's own
  /// is known to this once an image was loaded through it. Every cache
  /// that the call clears is asked in the turn of the call, and one of
  /// the app's own that an image is first loaded through while the call
  /// runs is asked as soon as it is, before that image reads it: a
  /// request through such a cache that starts after the call waits for
  /// its removal (see `NetCache.clearAuthorized`). A cache that no image
  /// was loaded through by the end of the call is not asked. Pass such a
  /// cache as [cache] in a call of its own. Such a cache loses its other
  /// responses of authorized
  /// requests as well (those of an API client that shares it, for
  /// example). Close a cache that this call clears only once the call
  /// has returned. One that is closed while the call runs still loses
  /// its responses of authorized requests (its `close` waits for their
  /// removal). When its `close` does not wait longer for the removal of
  /// what [put] stored under their URLs (5 seconds), that removal stops,
  /// its `onError` gets an `incompleteClear`, and the next start empties
  /// it when it is a disk cache.
  ///
  /// The sign-out lasts from the call to its end. An image that may be
  /// requested with credentials (one with a `headersBuilder`, whatever it
  /// returns, or with `headers` of an authorized request) and starts to load in
  /// between sends nothing, to the network or to its cache, and its
  /// `headersBuilder` is not called: it counts as one from before the sign-out.
  /// So no load that starts during the call sends the credentials of the user
  /// who signs out (one that started just before the call may still send its
  /// request: its response is not stored, and is given to nobody), and a
  /// [NetImage] of such an image that is made meanwhile stays on its
  /// placeholder until the call has ended (however long the caches take; with
  /// calls that overlap, until all of them have ended; one with fixed
  /// `headers` with credentials does not load then either, see below).
  /// Images without headers load as usual meanwhile, once their cache has
  /// removed the responses (a request that starts during
  /// `NetCache.clearAuthorized` waits for that before it reads the cache's
  /// store), except one with the same URL and size as an image that waits:
  /// it shares that load, and waits with it. What [put]
  /// stored without the mark of an authorized request, and the call removes
  /// (see [put]), goes from the caches at the end of the call: a [NetImage]
  /// without headers that shows it meanwhile loads again then (a listener of a
  /// [NetImageProvider] used directly keeps what it got). Flutter's
  /// `ImageCache` is emptied, at the call and at its end: every decoded image
  /// that it keeps, of other providers too, is decoded again when it is needed
  /// next (a decoded image of the user who signed out can be there under a key
  /// that this package does not know, that of a `ResizeImage` around the
  /// provider for example). The images that widgets show stay with them.
  ///
  /// The [NetImage] widgets that show or load such an image, or have one
  /// as their thumbnail, show their placeholder from the call on. They
  /// load again after the first frame that follows the end of this call
  /// (and of every other call of it in progress), with what their
  /// `headersBuilder` returns then: an app clears its credentials before
  /// the call, or right after awaiting it, before it awaits anything else.
  /// One whose nearest route is leaving (replaced or popped) does not load
  /// again.
  ///
  /// A [NetImage] with fixed `headers` with credentials (those that its cache's
  /// `isAuthorized` counts) that it got before the call, or while it ran, does
  /// not load after the call, also when they are a key that all users share:
  /// they may be the credentials of the user who signed out. The same holds
  /// after a `clearAuthorized` or `clear` of its cache that does not go through
  /// [NetImage] (the app's own, or a sign-out in another tab of the site). It
  /// shows its `errorBuilder`, with a [NetImageCancelledException] (its
  /// placeholder when it has none), shows nothing that it had before, and calls
  /// no `onError`; its retry, [evict], [refresh] and a build with the same
  /// headers load nothing. It loads as usual once it is built with other
  /// headers (those of the next user, given after the call; with calls that
  /// overlap, after the last one has ended), or made anew after the call: a
  /// widget made after the call with the headers of the user who signed out
  /// loads with them (an item of a list that scrolls into view, the `Hero` that
  /// a flight back to a route builds anew), so change the screen right after
  /// the call. A [NetImageProvider] used directly is not held so: a listener
  /// that resolves it again after the call (a `DecorationImage` does when it is
  /// painted) loads with its headers; pass credentials to it with its
  /// `headersBuilder`.
  ///
  /// A load of such an image that started before this call gives its
  /// image to nobody. Another listener of the provider (an `Image`,
  /// `precacheImage`, a `DecorationImage`) gets an empty image in its
  /// place, once, and no error: a transparent image of 1 × 1 pixel, which
  /// is the size that code reading the image gets. [precache] returns
  /// false for it. An image that such a listener already has stays with
  /// it; to show the image of the next user there, make the widget anew
  /// (a `key` that changes with the user), or give each user's images a
  /// `cacheKey` of their own.
  ///
  /// It can be called while the tree builds (in the `initState` of a
  /// sign-in page, for example). One case fails, in debug mode only: a
  /// call during a build that is not part of a frame (the first build of
  /// the app, which `runApp` does), after a [NetImage] with `headers` of
  /// an authorized request was built in that same build, ends with the
  /// framework's error for a state that is changed during a build. Make
  /// that call after the first frame.
  ///
  /// Where no binding of Flutter exists (in a test without one, for
  /// example), the call asks the caches in the same way, and there is
  /// nothing decoded or shown to forget. The default disk cache may not
  /// find its directory there unless [configure] gave it one
  /// (`cacheDirectory`): the lookup of the platform can need the binding,
  /// as it does in a test. It then works in memory until a binding
  /// exists, and when it finds its directory then, it empties it before
  /// it uses it: what an earlier run stored on the disk is removed then,
  /// and not by this call. [isDiskAvailable] is false until then (see
  /// "Notes" in the README).
  static Future<int> clearAuthorized({NetCache? cache}) => _signOut(cache);

  /// What a sign-out does about the images of authorized requests: the
  /// one way for [clearAuthorized] and [clearAll], whose [first] empties
  /// [caches] (the default ones, or [cache]) before. Returns how many
  /// stored entries of authorized requests this removed.
  static Future<int> _signOut(
    NetCache? cache, {
    Future<void> Function(List<NetCache> caches)? first,
  }) async {
    NetImageRegistry.signOutStarted();
    final keys = NetImageRegistry.takeAuthorized();
    // The keys of the images that were requested with credentials since
    // the last sign-out without [cache], also those whose image is no
    // longer decoded or shown: what [put] stored under them goes.
    final requested = NetImageRegistry.requestedWithCredentials;
    // Flutter's `ImageCache` is emptied: what it keeps, what is loading
    // and what it tracks as shown, of every provider. A decoded image
    // of an authorized request can be there under a key that this
    // package does not know (that of a `ResizeImage` around a
    // `NetImageProvider`, for example), and a load that goes on must
    // not be joined by a listener that comes after the sign-out. The
    // widgets keep the images they show. The parsed images of [keys]
    // go, and the widgets that show or load an image of [keys], or have
    // one as their thumbnail or as the image of the URL before, show
    // it no more.
    void forget() {
      // (Null where no binding exists: nothing is decoded or shown there.)
      NetImageRegistry.imageCacheOrNull
        ?..clear()
        ..clearLiveImages();
      for (final key in keys) {
        NetImageRegistry.evictVariants(key);
      }
      final clients = <NetImageClient>{
        for (final key in keys) ...NetImageRegistry.clientsOf(key),
        for (final client in NetImageRegistry.allClients)
          if (client.otherKeys.any(keys.contains)) client,
      };
      for (final client in clients) {
        client.signedOut();
      }
    }

    var removed = 0;
    void failed(Object error, StackTrace stack) => NetImageGlobals.log(
      LogLevel.warning,
      'Removing the images of authorized requests failed for a cache',
      error: error,
      stackTrace: stack,
    );
    Future<void> removeAuthorized(NetCache c) async {
      try {
        final cleared = await c.clearAuthorizedKeys();
        keys.addAll(cleared);
        removed += cleared.length;
      } on Object catch (error, stack) {
        failed(error, stack);
      }
    }

    // The caches that this call asks, the ones whose removal it started,
    // and those removals in progress. (Each is awaited later, in turn: a
    // failure that it would throw, of a callback of the app that logs, is
    // not reported as unhandled meanwhile.)
    final asked = <NetCache>[];
    final started = <NetCache>{};
    final removals = <Future<void>>[];
    void ask(NetCache c) {
      if (started.add(c)) removals.add(removeAuthorized(c)..ignore());
    }

    // Without [cache], a cache of the app's own that an image is first
    // loaded through while the call runs (after the call read the list
    // below) is asked then, before the image reads it: its request waits
    // for that removal (see NetCache.clearAuthorized). Not one that the
    // call asks already (a default cache that the app passes as `cache`),
    // nor one that is closed. (The fake of a test stands for every
    // cache.)
    final ofAll = cache == null && NetImageGlobals.debugOverride == null;
    void firstNoted(NetCache c) {
      if (c.isClosed || asked.contains(c)) return;
      asked.add(c);
      ask(c);
    }

    if (ofAll) NetImageGlobals.signOutsOfAll.add(firstNoted);
    try {
      // The first failure of the two steps below is thrown once the
      // images of authorized requests were removed from every cache, and
      // the second one is logged: nothing that fails there keeps them in
      // a cache.
      Object? failure;
      StackTrace? failureStack;
      // Before the first wait: a widget that is made while the caches are
      // cleared does not get a decoded image of the user who signed out.
      // It fails when a widget cannot be told (see the dartdoc of
      // clearAuthorized).
      try {
        forget();
      } on Object catch (error, stack) {
        failure = error;
        failureStack = stack;
      }
      final caches = _caches(cache);
      for (final c in caches) {
        if (!asked.contains(c)) asked.add(c);
      }
      // Without [cache]: also the caches of the app's own that images
      // were loaded through, whose other responses stay.
      final own = ofAll
          ? [
              for (final c in NetImageGlobals.ownCaches)
                if (!asked.contains(c)) c,
            ]
          : const <NetCache>[];
      asked.addAll(own);
      // Every cache is asked in the turn of the call, before the first
      // wait, also when the app closes it right after the call: a request
      // that starts through it after the call waits for its removal. The
      // caches of the app's own first: [first] can load the widgets again
      // before its first wait (when it has no cache to empty). With
      // [first], the default caches start to be emptied in that turn, and
      // are asked for the keys of the responses of authorized requests
      // once that is done.
      own.forEach(ask);
      final firstStep = first?.call(caches);
      if (firstStep == null) caches.forEach(ask);
      // It fails when a cache cannot be cleared.
      if (firstStep != null) {
        try {
          await firstStep;
        } on Object catch (error, stack) {
          if (failure == null) {
            failure = error;
            failureStack = stack;
          } else {
            NetImageGlobals.log(
              LogLevel.warning,
              'Clearing the caches failed too',
              error: error,
              stackTrace: stack,
            );
          }
        }
        caches.forEach(ask);
      }
      // What is stored under the key of an authorized request without the
      // mark of one (an image that [put] stored for the user who signed
      // out) goes once every removal has ended, from every cache asked
      // (also one first noted meanwhile).
      var awaited = 0;
      var passed = 0;
      var passFailed = false;
      while (awaited < removals.length || passed < asked.length) {
        if (awaited < removals.length) {
          await removals[awaited++];
          continue;
        }
        final c = asked[passed++];
        if (keys.isEmpty && requested.isEmpty) continue;
        try {
          // As part of the sign-out: written before it returns, like the
          // removal of the responses of authorized requests, so that an
          // app that ends right afterwards does not find the image at its
          // next start; and when it cannot end (a close that does not wait
          // longer, a store that fails), the cache tells it and keeps the
          // mark of a removal of all, so that the next start empties it.
          removed += await c.removeWhere(
            (entry) =>
                keys.contains(entry.key) || requested.contains(entry.key),
            forSignOut: true,
          );
        } on Object catch (error, stack) {
          passFailed = true;
          failed(error, stack);
        }
      }
      // Only a call without [cache] forgets them, once it removed what was
      // stored under them from every cache that it asked: one with [cache]
      // removed them from that cache only, and another cache can still
      // hold what [put] stored under them, as can a cache whose removal
      // failed (one closed while the call ran). (A key recorded since they
      // were read is kept for the next call.)
      if (cache == null && !passFailed) {
        NetImageRegistry.forgetRequestedWithCredentials(requested);
      }
      if (failure != null) Error.throwWithStackTrace(failure, failureStack!);
      return removed;
    } finally {
      // (No wait from here to the end of the sign-out: a cache noted
      // from now on is one of after it.)
      NetImageGlobals.signOutsOfAll.remove(firstNoted);
      try {
        // Again, for what happened while the caches were cleared: the
        // sign-out lasts until here, also when it fails (a cache that
        // throws). A load that started meanwhile counts as one from
        // before the sign-out (the count of sign-outs is advanced once
        // more; one that may send credentials has sent nothing, and ends
        // now: see SignOutWatch), and the images that were loaded
        // meanwhile, and the keys that only the caches knew, go as well.
        // The keys noted meanwhile are added for a cache that could not
        // tell them (one that failed or was closed meanwhile, or was not
        // among those cleared): the others return them. (When this pass
        // throws after the call failed, the caller gets its error, and
        // not the first one.) Also those of the images that [put] stored
        // under a key of [requested], which went from the caches at the
        // end of the call: a widget without credentials may have loaded
        // one before (its key may no longer be among the others). The
        // same keys as those of that removal, so that one record decides
        // both; only those that something is kept or shown under, as the
        // others have nothing to forget.
        keys
          ..addAll(NetImageRegistry.takeAuthorized())
          ..addAll(NetImageRegistry.trackedAmong(requested));
        forget();
      } finally {
        // The widgets load again after the next frame (see
        // NetImageRegistry.reloadAfterSignOut).
        NetImageRegistry.signOutEnded();
      }
    }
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
  ///
  /// The image is stored as one of an authorized request when its key
  /// counts for the next sign-out: when it was requested with credentials
  /// since the last call of [clearAuthorized] or [clearAll] without `cache`
  /// (since the app started, before the first such call), by a widget or a
  /// provider with `headers` that hold credentials, credentials that its
  /// `headersBuilder` returned, or the response of a request with
  /// credentials, or by a [prefetch] with such `headers`; or when a widget
  /// or a provider that may send credentials (a `headersBuilder`, or
  /// `headers` with credentials) got it from the cache since then, as
  /// [clearAuthorized] counts it. It also keeps the mark of an image of an
  /// authorized request that it replaces (see `NetCache.put`).
  /// [clearAuthorized] then removes it, also after the app started again;
  /// with `AuthorizedStorage.none`, it is not stored, and the [CacheInfo]
  /// that this returns says so. Without the mark, [clearAuthorized] removes
  /// it once such a widget or provider got it from the cache since the app
  /// started (a record kept in memory only), until the call (a call with
  /// `cache` removes it from that cache only); one that finds the image
  /// already decoded, or that shares the load of a widget without
  /// credentials, loads nothing and does not count. An image that the app
  /// stores for a user before any of that, and that no such widget loaded
  /// since the app started, stays: remove it when that user signs out
  /// ([evict], with `cache` for a cache of the app's own), or give each
  /// user's images a `cacheKey` of their own. A call made while
  /// [clearAuthorized] runs may count as one of the user who signs out
  /// (the image that it stores under a key that the sign-out removes is
  /// removed, or not stored), or, once the removal of such images began,
  /// as one of the next user (the image is stored and stays): store the
  /// images of the user who signs out before the call, and those of the
  /// next user once it has returned.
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
    final key = NetCache.keyOf(target);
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
      // Of the user who requested it with credentials: removed at the
      // sign-out, also after the app started again.
      authorized: NetImageRegistry.isRequestedWithCredentials(key),
    );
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
  /// Keeps the state of the view (what it noted of the sign-outs, see
  /// `NetImage.clearAuthorized`) when the widget changes between a
  /// `LayoutBuilder` and none: the view is not made anew then.
  final _viewKey = GlobalKey();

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
      key: _viewKey,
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
