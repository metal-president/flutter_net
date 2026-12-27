import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:net_cache/net_cache.dart';

import 'defaults.dart';
import 'exceptions.dart';
import 'format.dart';
import 'global.dart';
import 'provider.dart';
import 'registry.dart';
import 'types.dart';

/// The settings of one image, with every value resolved.
@immutable
final class ImageSettings {
  /// Creates settings.
  const ImageSettings({
    required this.placeholder,
    required this.placeholderBuilder,
    required this.placeholderDelay,
    required this.errorBuilder,
    required this.loadingBuilder,
    required this.fadeIn,
    required this.fadeInDuration,
    required this.fadeInCurve,
    required this.webFallback,
  });

  /// See [NetImageDefaultsData.placeholder].
  final Widget? placeholder;

  /// See [NetImageDefaultsData.placeholderBuilder].
  final NetImagePlaceholderBuilder? placeholderBuilder;

  /// See [NetImageDefaultsData.placeholderDelay].
  final Duration placeholderDelay;

  /// See [NetImageDefaultsData.errorBuilder].
  final NetImageErrorBuilder? errorBuilder;

  /// See [NetImageDefaultsData.loadingBuilder].
  final NetImageLoadingBuilder? loadingBuilder;

  /// See [NetImageDefaultsData.fadeIn].
  final NetImageFadeIn fadeIn;

  /// See [NetImageDefaultsData.fadeInDuration].
  final Duration fadeInDuration;

  /// See [NetImageDefaultsData.fadeInCurve].
  final Curve fadeInCurve;

  /// See [NetImageDefaultsData.webFallback].
  final NetImageWebFallback webFallback;
}

/// How an image is painted: the display arguments of `NetImage`.
@immutable
final class ImagePaint {
  /// Creates paint settings.
  const ImagePaint({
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
  });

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
}

/// Shows the image of [provider], with placeholder, error, progress,
/// fade-in, thumbnail and updates.
class NetImageView extends StatefulWidget {
  /// Creates a view.
  const NetImageView({
    super.key,
    required this.provider,
    required this.settings,
    required this.paint,
    this.thumbnail,
    this.showErrorOverThumbnail = false,
    this.keepOldImageOnUrlChange = false,
    this.autoUpdate = true,
    this.onLoad,
    this.onError,
  });

  /// The image.
  final NetImageProvider provider;

  /// The image shown until [provider]'s image is ready, if any.
  final NetImageProvider? thumbnail;

  /// The resolved settings.
  final ImageSettings settings;

  /// How the image is painted.
  final ImagePaint paint;

  /// Whether a failure replaces a shown thumbnail with the error widget.
  final bool showErrorOverThumbnail;

  /// Whether the old image stays until the new one is ready when
  /// [provider] changes.
  final bool keepOldImageOnUrlChange;

  /// Whether the image is replaced when its cache entry is updated.
  final bool autoUpdate;

  /// Called once the image is shown, with where it came from.
  final void Function(NetImageLoadInfo info)? onLoad;

  /// Called when loading fails.
  final void Function(NetImageLoadException error)? onError;

  @override
  State<NetImageView> createState() => _NetImageViewState();
}

class _NetImageViewState extends State<NetImageView>
    with SingleTickerProviderStateMixin
    implements NetImageClient {
  late final AnimationController _fade = AnimationController(
    vsync: this,
    value: 1,
  );
  late final DisposableBuildContext<State<NetImageView>> _scrollContext =
      DisposableBuildContext<State<NetImageView>>(this);
  late final ImageStreamListener _listener = ImageStreamListener(
    _handleImage,
    onChunk: _handleChunk,
    onError: _handleError,
  );
  late final ImageStreamListener _thumbListener = ImageStreamListener(
    _handleThumbnail,
    onError: (_, _) {},
  );

  ImageStream? _stream;
  NetImageKey? _key;
  ImageInfo? _info;
  ImageInfo? _previous;

  /// The key of [_previous] in its cache, when it is the image of the
  /// provider that the widget had before.
  String? _previousKey;
  ImageStream? _thumbStream;
  NetImageKey? _thumbKey;
  ImageInfo? _thumb;
  bool _firstFrame = false;
  bool _resolving = false;
  NetImageSource? _source;
  NetImageLoadException? _error;
  bool _keepOnError = false;
  NetImageProgress? _progress;
  bool _placeholderVisible = false;

  /// Whether the placeholder stays under the image while it fades in.
  bool _placeholderUnder = false;
  Timer? _placeholderTimer;
  CachePolicy? _policy;
  bool _htmlFallback = false;
  final _vectors = Expando<ParsedEntry>();

  /// The images of a registered format, drawn as rasters when their parsed
  /// image is gone: they keep the fit of the format.
  final _ofFormat = Expando<bool>();
  String? _attachedKey;
  NetCache? _attachedCache;

  // NetImageClient

  @override
  String? get imageKey => widget.provider.imageKey;

  @override
  Iterable<String> get otherKeys => [
    ?widget.thumbnail?.imageKey,
    ?_previousKey,
  ];

  @override
  NetCache get imageCache =>
      NetImageGlobals.cacheFor(widget.provider.cache, widget.provider.mode);

  @override
  bool get autoUpdate => widget.autoUpdate;

  @override
  CacheInfo? get shownInfo =>
      _info == null ? null : _completerOf(_stream)?.cacheInfo;

  @override
  CacheInfo? get shownThumbnailInfo => _thumb == null ? null : _thumbCacheInfo;

  /// The cache metadata of [_thumb] (meaningful only while it is set): of
  /// the stream that gave it, which a later thumbnail URL replaces.
  CacheInfo? _thumbCacheInfo;

  @override
  CacheInfo? get shownPreviousInfo =>
      _previous == null ? null : _previousCacheInfo;

  /// The cache metadata of [_previous] (meaningful only while it is set).
  CacheInfo? _previousCacheInfo;

  @override
  bool get hasError => _error != null;

  /// Whether the user signed out and the image waits to be loaded again.
  bool _signedOut = false;

  /// The fixed headers that the widget had, with the counts of the
  /// sign-outs and of the clears of the caches that `NetImage` watches from
  /// when it first had them (see [_headersOfBefore]).
  final _seen = _SeenHeaders();

  /// Whether the image is not loaded, for the headers of [_headersOfBefore].
  bool _heldForSignOut = false;
  bool _heldLogged = false;

  /// Notes the fixed headers of [provider] as the widget sees them now (see
  /// [_SeenHeaders.saw]), and returns whether they hold credentials (see
  /// [_SignOutMark.cacheOfCredentials]) that the widget had before a
  /// sign-out (`NetImage.clearAuthorized`, `NetImage.clearAll`) or a clear
  /// that another tab made started or ended, or before a clear that the app
  /// made of the cache that it has them with now ended (see
  /// [_SignOutMark]): a map that it
  /// had then (whatever the app put in it since), or what such a map held
  /// when the widget saw it, in any map (see [_SeenHeaders]). They may be
  /// the credentials of the user who signed out, and no load starts with
  /// them. Headers that the widget did not have before load as usual.
  bool _headersOfBefore(NetImageProvider provider) =>
      _seen.saw(provider) && _SignOutMark.cacheOfCredentials(provider) != null;

  /// Shows that the image is not loaded (see [_headersOfBefore]): the
  /// `errorBuilder`, or the placeholder when there is none. Nothing of the
  /// user who signed out is shown, and `onError` is not called: nothing
  /// was loaded.
  void _holdForSignOut() {
    _key = null;
    if (!_heldLogged) {
      _heldLogged = true;
      NetImageGlobals.log(
        LogLevel.info,
        'NetImage: ${widget.provider.cacheKey ?? widget.provider.url} is '
        'not loaded: its fixed headers with credentials were given before '
        'a sign-out, or before a clear of the cache that it has them with. '
        'Give it headers that it did not have before, in a new map, make it '
        'anew, or pass credentials with headersBuilder.',
      );
    }
    _stopListening(_thumbStream, _thumbListener, _thumbKey);
    _thumbStream = null;
    _thumbKey = null;
    _update(() {
      _disposeInfo(_previous);
      _previous = null;
      _previousKey = null;
      _disposeInfo(_thumb);
      _thumb = null;
      _heldForSignOut = true;
      _error = NetImageCancelledException(
        widget.provider.uri,
        cause: heldForSignOut,
      );
      _progress = null;
      _placeholderTimer?.cancel();
      _placeholderTimer = null;
      _fade.value = 1;
    });
  }

  @override
  void signedOut() {
    if (!mounted || _signedOut) return;
    _signedOut = true;
    // First: whatever comes below, the image is loaded again.
    NetImageRegistry.reloadAfterSignOut(this);
    _stopListening(_stream, _listener, _key);
    _stream = null;
    _stopListening(_thumbStream, _thumbListener, _thumbKey);
    _thumbStream = null;
    _thumbKey = null;
    // Nothing of the user who signed out stays on screen: the
    // placeholder shows until the image is loaded again.
    void forget() {
      _disposeInfo(_previous);
      _previous = null;
      _previousKey = null;
      _disposeInfo(_thumb);
      _thumb = null;
      _disposeInfo(_info);
      _forgetLoad();
      _startPlaceholderTimer();
    }

    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      // The sign-out was called while the tree builds (in the initState
      // of another widget, for example): this widget cannot be marked
      // for a rebuild now. It is, once the frame is over.
      forget();
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() {});
      });
    } else {
      _update(forget);
    }
  }

  @override
  void reloadAfterSignOut() {
    // Not a widget whose nearest route is leaving (it was replaced or
    // popped, and is on screen only while the transition runs): with
    // fixed headers of the user who signed out, it would ask for that
    // user's image once more. It stays as it is, on its placeholder, until
    // it goes. (The routes around a nested navigator are not looked at.)
    // The route is looked up here only, for a widget that waits after a
    // sign-out; from then on the widget is built again when the state of
    // its route changes, which loads nothing.
    if (mounted && ModalRoute.of(context)?.isActive == false) return;
    _signedOut = false;
    reload(keepShown: false);
  }

  @override
  void reload({bool revalidate = false, bool keepShown = true}) {
    // After a sign-out the image is loaded once, by reloadAfterSignOut.
    if (!mounted || _signedOut) return;
    PaintingBinding.instance.imageCache.evict(
      _key ?? widget.provider.keyFor(_configuration),
    );
    // A retry after 404 or 410 asks the server again instead of getting the
    // error the cache remembers.
    final notFound = switch (_error) {
      NetImageHttpStatusException(statusCode: 404 || 410) => true,
      _ => false,
    };
    _policy = revalidate || notFound ? CachePolicy.revalidate : null;
    _keepOnError = keepShown && _info != null;
    _resolve(keepShown: keepShown);
    _policy = null;
  }

  // Lifecycle

  @override
  void initState() {
    super.initState();
    _seen.saw(widget.provider);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_stream == null && _error == null && !_signedOut) {
      _resolve(keepShown: false);
    }
  }

  @override
  void didUpdateWidget(NetImageView oldWidget) {
    super.didUpdateWidget(oldWidget);
    // What the map of the old widget holds now (the app may have changed
    // it in place), and the headers of the new one.
    _seen.saw(oldWidget.provider);
    final ofBefore = _headersOfBefore(widget.provider);
    // After a sign-out the image is loaded by reloadAfterSignOut, with
    // the widget of that moment.
    if (_signedOut) return;
    if (widget.provider != oldWidget.provider ||
        (_heldForSignOut && !ofBefore)) {
      _keepOnError = false;
      _resolve(keepShown: widget.keepOldImageOnUrlChange);
    }
    if (widget.thumbnail != oldWidget.thumbnail && _info == null) {
      _resolveThumbnail();
    }
  }

  @override
  void reassemble() {
    super.reassemble();
    if (!_signedOut) _resolve(keepShown: true);
  }

  @override
  void dispose() {
    _placeholderTimer?.cancel();
    _stopListening(_stream, _listener, _key);
    _stopListening(_thumbStream, _thumbListener, _thumbKey);
    _detach();
    _disposeInfo(_info);
    _disposeInfo(_previous);
    _disposeInfo(_thumb);
    _fade.dispose();
    _scrollContext.dispose();
    super.dispose();
  }

  // Resolving

  NetImageStreamCompleter? _completerOf(ImageStream? stream) {
    final completer = stream?.completer;
    return completer is NetImageStreamCompleter ? completer : null;
  }

  /// Removes [listener] from [stream], and cancels the load when nothing
  /// but the `ImageCache` waits for it.
  void _stopListening(
    ImageStream? stream,
    ImageStreamListener listener,
    NetImageKey? key,
  ) {
    if (stream == null) return;
    stream.removeListener(listener);
    final completer = _completerOf(stream);
    if (completer != null &&
        key != null &&
        completer.cacheInfo == null &&
        completer.error == null &&
        completer.listenerCount <= 1) {
      final status = PaintingBinding.instance.imageCache.statusForKey(key);
      // Its own load only: once a sign-out has emptied the `ImageCache`,
      // the load that is tracked under the key may be a newer one.
      if (status.pending) evictOwnLoad(key, completer);
    }
  }

  void _attach() {
    final key = imageKey;
    final cache = imageCache;
    if (key == _attachedKey && identical(cache, _attachedCache)) return;
    _detach();
    if (key == null) return;
    NetImageRegistry.attach(this, key);
    _attachedKey = key;
    _attachedCache = cache;
  }

  void _detach() {
    final key = _attachedKey;
    final cache = _attachedCache;
    if (key != null && cache != null) NetImageRegistry.detach(this, key, cache);
    _attachedKey = null;
    _attachedCache = null;
  }

  ImageConfiguration get _configuration => createLocalImageConfiguration(
    context,
    size: widget.paint.width != null && widget.paint.height != null
        ? Size(widget.paint.width!, widget.paint.height!)
        : null,
  );

  /// Forgets what the load that ended or was stopped gave.
  void _forgetLoad() {
    _info = null;
    _firstFrame = false;
    _source = null;
    _error = null;
    _progress = null;
    _htmlFallback = false;
    _heldForSignOut = false;
  }

  void _resolve({required bool keepShown}) {
    _attach();
    final policy = _policy;
    final provider = policy == null
        ? widget.provider
        : widget.provider.copyWith(policy: policy);
    final shownBefore = shownInfo;
    final previousStream = _stream;
    _stopListening(previousStream, _listener, _key);
    _stream = null;

    // What stays on screen until the new image is ready.
    if (keepShown && _info != null) {
      _disposeInfo(_previous);
      _previous = _info;
      _previousCacheInfo = shownBefore;
      // The image of the provider that the widget had so far.
      _previousKey = _key?.cacheKey;
    } else if (!keepShown) {
      _disposeInfo(_previous);
      _previous = null;
      _previousKey = null;
      _disposeInfo(_info);
    }
    _forgetLoad();

    if (widget.provider.imageKey == null &&
        (widget.provider.resolveUrl == null ||
            widget.provider.cacheKey == null)) {
      _key = null;
      _setError(NetImageInvalidUrlException(widget.provider.url));
      return;
    }
    if (kIsWeb && widget.settings.webFallback == NetImageWebFallback.always) {
      _key = null;
      _htmlFallback = true;
      return;
    }
    if (_headersOfBefore(widget.provider)) {
      _holdForSignOut();
      return;
    }

    _key = provider.keyFor(_configuration);
    final stream = _HeldScrollAware(
      this,
      context: _scrollContext,
      imageProvider: provider,
    ).resolve(_configuration);
    _stream = stream;
    _resolving = true;
    try {
      stream.addListener(_listener);
    } finally {
      _resolving = false;
    }
    if (_firstFrame) return;

    if (_previous == null) _showVariantIfAny();
    if (_previous == null && _thumb == null) _resolveThumbnail();
    _startPlaceholderTimer();
  }

  /// Shows another decoded size of the same image while this one decodes,
  /// so that a Hero or a resized layout never shows a blank frame.
  void _showVariantIfAny() {
    final key = _key;
    if (key == null) return;
    final imageCache = PaintingBinding.instance.imageCache;
    NetImageKey? best;
    for (final other in NetImageRegistry.variantsOf(key.cacheKey)) {
      if (other == key || other.animate != key.animate) continue;
      final status = imageCache.statusForKey(other);
      if (status.pending || !(status.keepAlive || status.live)) continue;
      if (best == null || (other.width ?? 1 << 30) > (best.width ?? 1 << 30)) {
        best = other;
      }
    }
    if (best == null) return;
    final completer = imageCache.putIfAbsent(
      best,
      () => throw StateError('not cached'),
      onError: (_, _) {},
    );
    if (completer == null) return;
    ImageInfo? found;
    final listener = ImageStreamListener((info, _) {
      found ??= info;
    });
    completer
      ..addListener(listener)
      ..removeListener(listener);
    final image = found;
    if (image != null) {
      _tagVector(
        image,
        completer is NetImageStreamCompleter ? completer : null,
      );
      _previous = image;
      _previousCacheInfo = completer is NetImageStreamCompleter
          ? completer.cacheInfo
          : null;
    }
  }

  void _resolveThumbnail() {
    _stopListening(_thumbStream, _thumbListener, _thumbKey);
    _thumbStream = null;
    _thumbKey = null;
    final thumbnail = widget.thumbnail;
    if (thumbnail == null || thumbnail.imageKey == null) return;
    if (_headersOfBefore(thumbnail)) return;
    _thumbKey = thumbnail.keyFor(_configuration);
    final stream = thumbnail.resolve(_configuration);
    _thumbStream = stream;
    stream.addListener(_thumbListener);
  }

  void _startPlaceholderTimer() {
    _placeholderTimer?.cancel();
    _placeholderTimer = null;
    final delay = widget.settings.placeholderDelay;
    if (delay <= Duration.zero) {
      _placeholderVisible = true;
      return;
    }
    _placeholderVisible = false;
    _placeholderTimer = Timer(delay, () {
      _placeholderTimer = null;
      if (mounted) setState(() => _placeholderVisible = true);
    });
  }

  void _update(VoidCallback change) {
    if (_resolving || !mounted) {
      change();
    } else {
      setState(change);
    }
  }

  // Stream events

  /// Remembers the parsed image of [completer] (a registered format, such
  /// as SVG) for [info], so that it is drawn as a vector instead of the
  /// raster of [info].
  void _tagVector(ImageInfo info, NetImageStreamCompleter? completer) {
    final entry = completer?.parsed;
    if (entry == null) return;
    _ofFormat[info] = true;
    if (entry.acquire()) _vectors[info] = entry;
  }

  /// Disposes [info] and ends the use of its parsed image.
  void _disposeInfo(ImageInfo? info) {
    if (info == null) return;
    _vectors[info]?.release();
    _vectors[info] = null;
    info.dispose();
  }

  void _handleImage(ImageInfo info, bool synchronousCall) {
    if (endedBySignOut(_completerOf(_stream))) {
      // The user signed out while the image loaded, and the sign-out did
      // not know of this load: what came is the empty image of a load
      // that ended. The image loads again, as those it knew of.
      info.dispose();
      signedOut();
      return;
    }
    final first = !_firstFrame;
    _firstFrame = true;
    if (first) _tagVector(info, _completerOf(_stream));
    var fade = false;
    CacheInfo? cacheInfo;
    if (first) {
      cacheInfo = synchronousCall ? null : _completerOf(_stream)?.cacheInfo;
      _source = synchronousCall
          ? NetImageSource.memory
          : cacheInfo == null
          ? NetImageSource.network
          : NetImageSource.fromCache(cacheInfo.source);
      // Fades only when the image waited for the network: downloaded,
      // revalidated, or stale after the network failed.
      final waited =
          _source == NetImageSource.network ||
          _source == NetImageSource.revalidated ||
          cacheInfo?.source == CacheSource.staleIfError;
      fade =
          !synchronousCall &&
          switch (widget.settings.fadeIn) {
            NetImageFadeIn.always => true,
            NetImageFadeIn.never => false,
            NetImageFadeIn.networkOnly => waited,
          };
      // Replacing a shown image (update, URL change, thumbnail) cross-fades.
      if (!synchronousCall &&
          widget.settings.fadeIn != NetImageFadeIn.never &&
          (_previous != null || _thumb != null)) {
        fade = true;
      }
    }
    _update(() {
      _disposeInfo(_info);
      _info = info;
      if (first) {
        _placeholderUnder =
            _placeholderVisible &&
            (_progress == null || widget.settings.loadingBuilder == null);
        _error = null;
        _progress = null;
        _placeholderTimer?.cancel();
        _placeholderTimer = null;
        _placeholderVisible = false;
      }
    });
    if (!first) return;
    if (fade && widget.settings.fadeInDuration > Duration.zero) {
      _fade.duration = widget.settings.fadeInDuration;
      // Only while this image is still the one shown: a reload started
      // during the fade keeps the image as its underlay.
      _fade.forward(from: 0).whenCompleteOrCancel(() {
        if (identical(_info, info)) _dropUnderlay();
      });
    } else {
      _fade.value = 1;
      _dropUnderlay();
    }
    widget.onLoad?.call(
      NetImageLoadInfo(
        source: _source!,
        cacheInfo: cacheInfo,
        format: _vectors[info]?.format.name,
      ),
    );
    if (cacheInfo?.source == CacheSource.staleWhileRevalidate &&
        widget.autoUpdate) {
      unawaited(_checkForNewer());
    }
  }

  /// The background revalidation of a stale image may finish before the
  /// image is decoded; then its update event came too early.
  Future<void> _checkForNewer() async {
    final key = imageKey;
    final shown = shownInfo?.storedAt;
    if (key == null || shown == null) return;
    try {
      final current = await imageCache.peek(key);
      final storedAt = current?.storedAt;
      if (!mounted || storedAt == null || !storedAt.isAfter(shown)) return;
      if (shownInfo?.storedAt != shown) return;
      NetImageRegistry.evictVariants(key);
      reload();
    } on Object {
      // The cache is closed or failed: keep the shown image.
    }
  }

  void _dropUnderlay() {
    if (!mounted) return;
    if (_placeholderUnder) _update(() => _placeholderUnder = false);
    if (_previous == null && _thumb == null && _thumbStream == null) return;
    _update(() {
      _disposeInfo(_previous);
      _previous = null;
      // With its key: a sign-out is about what the widget still shows.
      _previousKey = null;
      _disposeInfo(_thumb);
      _thumb = null;
    });
    _stopListening(_thumbStream, _thumbListener, _thumbKey);
    _thumbStream = null;
    _thumbKey = null;
  }

  void _handleChunk(ImageChunkEvent event) {
    if (widget.settings.loadingBuilder == null) return;
    _update(() {
      _progress = NetImageProgress(
        event.cumulativeBytesLoaded,
        event.expectedTotalBytes,
      );
    });
  }

  void _handleError(Object error, StackTrace? stack) {
    final converted = convertLoadError(error, widget.provider.uri);
    if (kIsWeb &&
        widget.settings.webFallback == NetImageWebFallback.auto &&
        converted is NetImageNetworkException &&
        widget.provider.uri != null &&
        widget.provider.headers == null &&
        widget.provider.headersBuilder == null) {
      // Most likely blocked by CORS: let the browser show the image.
      _update(() => _htmlFallback = true);
      return;
    }
    _setError(converted);
  }

  void _setError(NetImageLoadException error) {
    _update(() {
      _error = error;
      _progress = null;
      _placeholderTimer?.cancel();
      _placeholderTimer = null;
      if (!_keepOnError) {
        _fade.value = 1;
      }
    });
    final onError = widget.onError;
    if (onError != null) {
      if (_resolving) {
        scheduleMicrotask(() {
          if (mounted) onError(error);
        });
      } else {
        onError(error);
      }
    }
  }

  void _handleThumbnail(ImageInfo info, bool synchronousCall) {
    if (endedBySignOut(_completerOf(_thumbStream))) {
      // As in _handleImage, for the thumbnail.
      info.dispose();
      signedOut();
      return;
    }
    if (_info != null) {
      info.dispose();
      return;
    }
    _tagVector(info, _completerOf(_thumbStream));
    final cacheInfo = _completerOf(_thumbStream)?.cacheInfo;
    _update(() {
      _disposeInfo(_thumb);
      _thumb = info;
      _thumbCacheInfo = cacheInfo;
    });
  }

  void _retry() => reload(keepShown: false);

  // Building

  Widget _raw(ImageInfo info) {
    final paint = widget.paint;
    final vector = _vectors[info];
    if (vector != null && !vector.isDisposed) return _vector(vector.image);
    return RawImage(
      image: info.image,
      debugImageLabel: info.debugLabel,
      width: paint.width,
      height: paint.height,
      scale: info.scale,
      color: paint.color,
      opacity: paint.opacity,
      colorBlendMode: paint.colorBlendMode,
      fit:
          paint.fit ??
          (_ofFormat[info] == true ? BoxFit.contain : _defaultRasterFit(paint)),
      alignment: paint.alignment,
      repeat: paint.repeat,
      centerSlice: paint.centerSlice,
      matchTextDirection: paint.matchTextDirection,
      invertColors: paint.invertColors,
      isAntiAlias: paint.isAntiAlias,
      filterQuality: paint.filterQuality,
    );
  }

  /// The fit of a raster image when none is given, as `Image` has it.
  static BoxFit _defaultRasterFit(ImagePaint paint) =>
      paint.centerSlice == null ? BoxFit.scaleDown : BoxFit.fill;

  /// Draws a parsed image (such as SVG) as a vector. The arguments that
  /// only mean something for raster images (repeat, centerSlice,
  /// filterQuality, isAntiAlias) are ignored.
  Widget _vector(ParsedNetImage image) {
    final paint = widget.paint;
    final size = image.size;
    Widget result = FittedBox(
      fit: paint.fit ?? BoxFit.contain,
      alignment: paint.alignment,
      clipBehavior: Clip.hardEdge,
      child: SizedBox(
        width: size.width.isFinite && size.width > 0 ? size.width : 300,
        height: size.height.isFinite && size.height > 0 ? size.height : 150,
        child: Builder(builder: image.build),
      ),
    );
    if (paint.matchTextDirection &&
        Directionality.maybeOf(context) == TextDirection.rtl) {
      result = Transform.flip(flipX: true, child: result);
    }
    final color = paint.color;
    if (color != null) {
      result = ColorFiltered(
        colorFilter: ColorFilter.mode(
          color,
          paint.colorBlendMode ?? BlendMode.srcIn,
        ),
        child: result,
      );
    }
    if (paint.invertColors) {
      result = ColorFiltered(
        colorFilter: const ColorFilter.matrix([
          -1, 0, 0, 0, 255, //
          0, -1, 0, 0, 255, //
          0, 0, -1, 0, 255, //
          0, 0, 0, 1, 0, //
        ]),
        child: result,
      );
    }
    final opacity = paint.opacity;
    if (opacity != null) {
      result = FadeTransition(opacity: opacity, child: result);
    }
    return SizedBox(width: paint.width, height: paint.height, child: result);
  }

  Widget _sized(Widget child) => SizedBox(
    width: widget.paint.width,
    height: widget.paint.height,
    child: child,
  );

  Widget _errorWidget(NetImageLoadException error) {
    final builder = widget.settings.errorBuilder;
    if (builder == null && _heldForSignOut) {
      return _placeholderOnly() ?? _sized(const SizedBox.shrink());
    }
    return _sized(
      builder == null
          ? const _DefaultError()
          : Builder(builder: (context) => builder(context, error, _retry)),
    );
  }

  Widget? _placeholderWidget() {
    final settings = widget.settings;
    final progress = _progress;
    final loading = settings.loadingBuilder;
    if (progress != null && loading != null) {
      return _sized(Builder(builder: (context) => loading(context, progress)));
    }
    if (!_placeholderVisible) return null;
    return _placeholderOnly();
  }

  /// The placeholder or [ImageSettings.placeholderBuilder], if any.
  Widget? _placeholderOnly() {
    final settings = widget.settings;
    final placeholder = settings.placeholder;
    if (placeholder != null) return _sized(placeholder);
    final builder = settings.placeholderBuilder;
    if (builder != null) return _sized(Builder(builder: builder));
    return null;
  }

  Widget _htmlImage() {
    final paint = widget.paint;
    final url = widget.provider.uri;
    if (url == null) {
      return _errorWidget(NetImageInvalidUrlException(widget.provider.url));
    }
    return Image(
      image: NetworkImage(
        url.toString(),
        scale: widget.provider.scale,
        webHtmlElementStrategy: WebHtmlElementStrategy.prefer,
      ),
      width: paint.width,
      height: paint.height,
      fit: paint.fit,
      alignment: paint.alignment,
      repeat: paint.repeat,
      matchTextDirection: paint.matchTextDirection,
      excludeFromSemantics: true,
      frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
        if (frame != null && _source == null) {
          _source = NetImageSource.network;
          widget.onLoad?.call(
            const NetImageLoadInfo(
              source: NetImageSource.network,
              isHtmlElement: true,
            ),
          );
        }
        return child;
      },
      errorBuilder: (context, error, stack) {
        final converted = NetImageNetworkException(url, cause: error);
        if (_error == null) {
          _error = converted;
          NetImageGlobals.reportLoadError(converted, null);
          final onError = widget.onError;
          if (onError != null) {
            scheduleMicrotask(() {
              if (mounted) onError(converted);
            });
          }
        }
        return _errorWidget(converted);
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final error = _error;
    final info = _info;
    final underlay = _previous ?? _thumb;
    Widget result;
    // The placeholder shown before the image stays under it while it fades
    // in.
    final placeholderUnder = underlay == null && _placeholderUnder
        ? _placeholderOnly()
        : null;
    if (_htmlFallback) {
      result = _htmlImage();
    } else if (info != null) {
      final image = _raw(info);
      if (_fade.value < 1 || _fade.isAnimating) {
        final faded = FadeTransition(
          opacity: CurvedAnimation(
            parent: _fade,
            curve: widget.settings.fadeInCurve,
          ),
          child: image,
        );
        result = underlay != null
            ? Stack(
                fit: StackFit.passthrough,
                children: [_raw(underlay), faded],
              )
            : placeholderUnder != null
            ? Stack(
                fit: StackFit.passthrough,
                children: [placeholderUnder, faded],
              )
            : faded;
      } else {
        result = image;
      }
    } else if (error != null &&
        !(underlay != null &&
            (_keepOnError ||
                (_thumb != null && !widget.showErrorOverThumbnail)))) {
      result = _errorWidget(error);
    } else if (underlay != null) {
      result = _raw(underlay);
    } else {
      result = _placeholderWidget() ?? _sized(const SizedBox.shrink());
    }
    final paint = widget.paint;
    if (paint.excludeFromSemantics) return result;
    return Semantics(
      container: paint.semanticLabel != null,
      image: true,
      label: paint.semanticLabel ?? '',
      child: result,
    );
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(DiagnosticsProperty<NetImageProvider>('provider', widget.provider))
      ..add(EnumProperty<NetImageSource>('source', _source))
      ..add(DiagnosticsProperty<NetImageLoadException>('error', _error));
  }
}

/// The counts of the sign-outs and of the clears of the caches that
/// `NetImage` watches from the moment that the widget first had fixed
/// headers (those of `SignOutWatch`): fixed headers with credentials of
/// that moment are of before a sign-out once one started or ended since (a
/// clear that another tab made counts as one), and of before a clear of a
/// cache that the app made once the widget has them with a cache whose
/// clear ended since (see
/// `NetImageRegistry.passedSince`), also one that it had them with only
/// after the clear. A clear of another cache does not count: the widget
/// does not send them there. The clears count also for headers that held no
/// credentials at that moment: the app may put them in the same map later.
final class _SignOutMark {
  /// Notes the counts now, or those of the moment that [earlier] marks
  /// (which have not passed a sign-out) noted for the same headers, when it
  /// came before.
  _SignOutMark(Iterable<_SignOutMark?> earlier)
    : _signOuts = NetImageRegistry.signOuts,
      _clears = earlier.fold(
        NetImageRegistry.clears,
        (clears, mark) =>
            mark == null ? clears : math.min(clears, mark._clears),
      );

  /// A mark that has passed a sign-out (headers of before, on every
  /// cache): its count of sign-outs, -1, is never the current one.
  _SignOutMark.passed() : _signOuts = -1, _clears = -1;

  final int _signOuts;
  final int _clears;

  /// Whether a sign-out started or ended since.
  bool get signedOut => NetImageRegistry.passedSince(_signOuts, _clears, null);

  /// Whether a sign-out started or ended since, or a clear of [cache], the
  /// cache that the widget has the headers with now.
  bool passedWith(NetCache? cache) =>
      NetImageRegistry.passedSince(_signOuts, _clears, cache);

  /// The cache of [provider] when it has fixed headers (with credentials
  /// or not), or null.
  static NetCache? cacheOfHeaders(NetImageProvider provider) {
    if (provider.headers == null) return null;
    try {
      return NetImageGlobals.cacheFor(provider.cache, provider.mode);
    } on Object {
      // The load fails as it does without this test.
      return null;
    }
  }

  /// The cache of [provider] when its fixed headers hold credentials (as
  /// its loads count them: the cache's `isAuthorized`), or null.
  static NetCache? cacheOfCredentials(NetImageProvider provider) {
    final headers = provider.headers;
    if (headers == null) return null;
    try {
      final cache = NetImageGlobals.cacheFor(provider.cache, provider.mode);
      return isAuthorizedRequest(cache, headers) ? cache : null;
    } on Object {
      // The load fails as it does without this test.
      return null;
    }
  }
}

/// The fixed headers that a widget had: the maps that it got, and digests
/// of what they held when it saw them (at its builds, its resolves, and
/// each time a load may start: see [_HeldScrollAware]), each with a
/// [_SignOutMark] of when the widget first had it. A map or a content that
/// the widget had before a sign-out, or before a clear of the cache that it
/// has it with now, is of before (see [saw]), and so is what a map of
/// before holds when the widget sees it: the app may have changed that map
/// in place. The maps are kept weakly; of the contents, the first one and
/// the last seven (one seen again is one of the last ones again), so that a
/// map that the app changes at every build (one with a signature, for
/// example) does not make them grow. No header value is kept: a digest
/// only.
final class _SeenHeaders {
  final _maps = Expando<_SignOutMark>();
  final _digests = <int>[];
  final _marks = <_SignOutMark>[];
  static const _max = 8;

  /// A digest of what a request with [headers] sends: one header for each
  /// name in lower case (names that differ in case only name the same
  /// header), with the last value given for it. Two contents with the same
  /// digest count as one: that can only hold more.
  static int _digest(Map<String, String> headers) {
    final sent = {
      for (final MapEntry(:key, :value) in headers.entries)
        key.toLowerCase(): value,
    };
    return Object.hashAllUnordered([
      for (final MapEntry(:key, :value) in sent.entries)
        Object.hash(key, value),
    ]);
  }

  /// Notes the fixed headers of [provider] as they are now: its map, and
  /// what it holds, with its cache. What was of before a sign-out stays so;
  /// otherwise the mark keeps the counts of the moment that the widget
  /// first had them, so that they are of before a clear on the cache that
  /// was cleared, and on that one only. Returns whether they are of before
  /// with the cache of [provider]: its map, or what it holds.
  bool saw(NetImageProvider provider) {
    final headers = provider.headers;
    if (headers == null) return false;
    final digest = _digest(headers);
    final at = _digests.indexOf(digest);
    final ofMap = _maps[headers];
    final ofContent = at >= 0 ? _marks[at] : null;
    final cache = _SignOutMark.cacheOfHeaders(provider);
    final passed =
        (ofMap?.passedWith(cache) ?? false) ||
        (ofContent?.passedWith(cache) ?? false);
    final mark = (ofMap?.signedOut ?? false) || (ofContent?.signedOut ?? false)
        ? _SignOutMark.passed()
        : _SignOutMark([ofMap, ofContent]);
    _maps[headers] = mark;
    // Headers without credentials never wait (see _headersOfBefore): only
    // the map is noted, for credentials that the app puts in it later.
    if (at < 0 && _SignOutMark.cacheOfCredentials(provider) == null) {
      return passed;
    }
    if (at == 0) {
      _marks[0] = mark;
      return passed;
    }
    if (at > 0) {
      _digests.removeAt(at);
      _marks.removeAt(at);
    } else if (_digests.length == _max) {
      _digests.removeAt(1);
      _marks.removeAt(1);
    }
    _digests.add(digest);
    _marks.add(mark);
    return passed;
  }
}

/// The `ScrollAwareImageProvider` of a view: a load that it defers while
/// the list scrolls fast does not start when the fixed headers of the
/// provider are of before a sign-out or a clear then (see
/// [_NetImageViewState._headersOfBefore]; also credentials put in place in
/// a map that held none at the resolve), and the view shows that the image
/// is not loaded. What the map holds each time a load may start (also each
/// time the list defers it again) is noted with the headers of the view.
class _HeldScrollAware extends ScrollAwareImageProvider<NetImageKey> {
  const _HeldScrollAware(
    this._view, {
    required super.context,
    required NetImageProvider super.imageProvider,
  });

  final _NetImageViewState _view;

  @override
  void resolveStreamForKey(
    ImageConfiguration configuration,
    ImageStream stream,
    NetImageKey key,
    ImageErrorListener handleError,
  ) {
    final provider = imageProvider as NetImageProvider;
    // The credentials as the load would send them now: a map changed in
    // place since the resolve counts (noted at each check). The view
    // resolves each time with a new stream, which has no completer here.
    if (_view._headersOfBefore(provider)) {
      // Only while the view still waits for this load: one that resolved
      // again meanwhile (other headers, another URL) is not held.
      if (_view.mounted && identical(_view._stream, stream)) {
        _view._stream = null;
        _view._holdForSignOut();
      }
      return;
    }
    super.resolveStreamForKey(configuration, stream, key, handleError);
  }
}

class _DefaultError extends StatelessWidget {
  const _DefaultError();

  @override
  Widget build(BuildContext context) =>
      const ColoredBox(color: Color(0x14000000));
}
