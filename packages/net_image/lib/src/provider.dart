import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:http/http.dart' as http;
import 'package:net_cache/net_cache.dart';

import 'exceptions.dart';
import 'format.dart';
import 'global.dart';
import 'registry.dart';
import 'types.dart';

/// Identifies a decoded image in Flutter's `ImageCache`: the cache key of
/// the image, the `NetCache` given to the provider (if any), the scale, the
/// decoded size, whether it animates, the device pixel ratio and the format
/// options. Headers are not part of it.
@immutable
final class NetImageKey {
  /// Creates a key.
  const NetImageKey(
    this.cacheKey, {
    this.scale = 1.0,
    this.width,
    this.height,
    this.cover = false,
    this.animate = true,
    this.devicePixelRatio = 1.0,
    this.formatOptions = const [],
    this.cache,
  });

  /// The key of the image in the `NetCache`: its normalized URL or the
  /// `cacheKey`.
  final String cacheKey;

  /// The `NetCache` given to the provider, or null for the default caches:
  /// providers with other caches do not share decoded images.
  final NetCache? cache;

  /// The scale of the image.
  final double scale;

  /// The largest decoded width in physical pixels, or null.
  final int? width;

  /// The largest decoded height in physical pixels, or null.
  final int? height;

  /// Whether the decoded image covers [width] × [height] instead of fitting
  /// within it.
  final bool cover;

  /// Whether animated images play.
  final bool animate;

  /// The device pixel ratio of the `ImageConfiguration`. Formats such as
  /// SVG are rasterized for it.
  final double devicePixelRatio;

  /// The settings of the image for the registered formats.
  final List<NetImageFormatOptions> formatOptions;

  @override
  bool operator ==(Object other) =>
      other is NetImageKey &&
      other.cacheKey == cacheKey &&
      other.scale == scale &&
      other.width == width &&
      other.height == height &&
      other.cover == cover &&
      other.animate == animate &&
      other.devicePixelRatio == devicePixelRatio &&
      listEquals(other.formatOptions, formatOptions) &&
      identical(other.cache, cache);

  @override
  int get hashCode => Object.hash(
    cacheKey,
    scale,
    width,
    height,
    cover,
    animate,
    devicePixelRatio,
    Object.hashAll(formatOptions),
    identityHashCode(cache),
  );

  @override
  String toString() =>
      'NetImageKey($cacheKey, scale: $scale, size: $width × $height'
      '${cover ? ', cover' : ''}${animate ? '' : ', still'}, '
      'ratio: $devicePixelRatio'
      '${formatOptions.isEmpty ? '' : ', options: $formatOptions'})';
}

/// An [ImageProvider] that loads images through a `NetCache`. Use it
/// wherever an [ImageProvider] is accepted, such as `DecorationImage`,
/// `CircleAvatar.backgroundImage`, `Ink.image` or `precacheImage`.
///
/// Errors are reported to the image stream's error listeners as a
/// [NetImageLoadException]; they are never sent to `FlutterError.onError`.
@immutable
class NetImageProvider extends ImageProvider<NetImageKey> {
  /// Creates a provider for [url].
  ///
  /// - [cacheKey]: the key to store the image under instead of its URL,
  ///   for example for signed URLs that change.
  /// - [resolveUrl]: returns the URL to download from; called only when
  ///   the network is needed. With it, [url] may be null.
  /// - [headers] and [headersBuilder]: request headers; [headersBuilder]
  ///   is called only when the network is needed.
  /// - [cache] and [mode]: which cache to use (see `NetImage`).
  /// - [resize]: the decoded size. [NetImageResize.auto] works only in a
  ///   `NetImage` and means [NetImageResize.none] here.
  /// - [animate]: false shows only the first frame of animated images.
  /// - [policy]: how the cache is used, such as [CachePolicy.revalidate].
  /// - [formatOptions]: settings of this image for the registered formats,
  ///   such as `SvgOptions` of `net_svg`. Part of the key.
  const NetImageProvider(
    this.url, {
    this.cacheKey,
    this.resolveUrl,
    this.headers,
    this.headersBuilder,
    this.cache,
    this.mode,
    this.client,
    this.scale = 1.0,
    this.resize = NetImageResize.none,
    this.animate = true,
    this.maxRetries,
    this.policy = CachePolicy.standard,
    this.onError,
    this.formatOptions = const [],
  });

  /// The URL of the image.
  final String? url;

  /// The key to store the image under instead of its URL.
  final String? cacheKey;

  /// Returns the URL to download from, when the network is needed.
  final UrlResolver? resolveUrl;

  /// Headers of the request.
  final Map<String, String>? headers;

  /// Returns headers of the request, when the network is needed.
  final HeadersBuilder? headersBuilder;

  /// The cache to use instead of the default cache of [mode].
  final NetCache? cache;

  /// Which default cache to use.
  final NetImageMode? mode;

  /// The HTTP client to send the request with instead of the cache's.
  final http.Client? client;

  /// The scale of the image.
  final double scale;

  /// The decoded size.
  final NetImageResize resize;

  /// Whether animated images play.
  final bool animate;

  /// How many times a transient failure is retried, instead of the
  /// setting of the cache.
  final int? maxRetries;

  /// How the cache is used.
  final CachePolicy policy;

  /// Called when loading fails, in addition to `NetImageDefaultsData.onError`.
  final void Function(NetImageLoadException error)? onError;

  /// Settings of this image for the registered formats.
  final List<NetImageFormatOptions> formatOptions;

  /// The parsed [url], or null when it is not an absolute http(s) URL.
  Uri? get uri => parseImageUrl(url);

  /// The key of the image in the cache, or null when neither a valid URL
  /// nor a [cacheKey] is given.
  String? get imageKey {
    final key = cacheKey;
    if (key != null && key.trim().isNotEmpty) return NetCache.keyOf(key);
    final parsed = uri;
    return parsed == null ? null : NetCache.keyOf(parsed);
  }

  /// A copy with another [resize], [policy] or [animate].
  NetImageProvider copyWith({
    NetImageResize? resize,
    CachePolicy? policy,
    bool? animate,
  }) => NetImageProvider(
    url,
    cacheKey: cacheKey,
    resolveUrl: resolveUrl,
    headers: headers,
    headersBuilder: headersBuilder,
    cache: cache,
    mode: mode,
    client: client,
    scale: scale,
    resize: resize ?? this.resize,
    animate: animate ?? this.animate,
    maxRetries: maxRetries,
    policy: policy ?? this.policy,
    onError: onError,
    formatOptions: formatOptions,
  );

  /// The key of this provider in Flutter's `ImageCache` for
  /// [configuration], whose device pixel ratio is part of it.
  NetImageKey keyFor(ImageConfiguration configuration) {
    final resize = this.resize;
    return NetImageKey(
      imageKey ?? 'invalid:${url ?? ''}',
      scale: scale,
      width: resize is ExactResize ? resize.width : null,
      height: resize is ExactResize ? resize.height : null,
      cover: resize is ExactResize && resize.cover,
      animate: animate,
      devicePixelRatio: configuration.devicePixelRatio ?? 1.0,
      formatOptions: formatOptions.isEmpty
          ? const []
          : List.unmodifiable(formatOptions),
      cache: cache,
    );
  }

  @override
  Future<NetImageKey> obtainKey(ImageConfiguration configuration) {
    final key = keyFor(configuration);
    NetImageRegistry.addVariant(key);
    return SynchronousFuture<NetImageKey>(key);
  }

  @override
  ImageStreamCompleter loadImage(NetImageKey key, ImageDecoderCallback decode) {
    final hit = _parsedHit(key);
    if (hit != null) {
      final ({ui.Image image, double scale}) raster;
      try {
        raster = _rasterize(hit.image, key);
      } on Object catch (error, stack) {
        NetImageGlobals.log(
          LogLevel.warning,
          'NetImage: could not rasterize ${key.cacheKey}; loading it again',
          error: error,
          stackTrace: stack,
        );
        return _loadImage(key, decode);
      }
      return NetImageStreamCompleter._ready(
        ImageInfo(
          image: raster.image,
          scale: raster.scale,
          debugLabel: key.cacheKey,
        ),
        hit,
      );
    }
    return _loadImage(key, decode);
  }

  NetImageStreamCompleter _loadImage(
    NetImageKey key,
    ImageDecoderCallback decode,
  ) {
    final chunks = StreamController<ImageChunkEvent>();
    final abort = Completer<void>();
    late final NetImageStreamCompleter completer;
    final codec = _load(
      key,
      decode,
      chunks,
      abort.future,
      (info) => completer.cacheInfo = info,
      (entry, scale) {
        completer._releaseParsed();
        completer
          ..parsed = entry
          .._holdsParsed = true
          ..rasterScale = scale;
      },
    );
    completer = NetImageStreamCompleter._(
      codec: codec.whenComplete(chunks.close),
      chunkEvents: chunks.stream,
      scale: key.scale,
      debugLabel: key.cacheKey,
      informationCollector: () => [
        DiagnosticsProperty<ImageProvider>('Image provider', this),
        DiagnosticsProperty<NetImageKey>('Image key', key),
      ],
      onCancel: () {
        if (!abort.isCompleted) abort.complete();
      },
    );
    return completer;
  }

  /// A parsed image that can be shown at once for [key]: kept from a
  /// response that is still fresh, in the cache this provider uses, with
  /// the standard policy.
  ParsedEntry? _parsedHit(NetImageKey key) {
    if (policy != CachePolicy.standard ||
        (mode == NetImageMode.none && cache == null)) {
      return null;
    }
    final cacheKey = imageKey;
    if (cacheKey == null) return null;
    final NetCache netCache;
    try {
      netCache = NetImageGlobals.cacheFor(cache, mode);
    } on Object {
      return null;
    }
    final entry = ParsedImageCache.lookup(
      cacheKey,
      netCache,
      options: formatOptions,
    );
    if (entry == null ||
        entry.isDisposed ||
        !NetImageGlobals.formats.contains(entry.format) ||
        !entry.isFreshAt(netCache.now())) {
      return null;
    }
    return entry;
  }

  Future<ui.Codec> _load(
    NetImageKey key,
    ImageDecoderCallback decode,
    StreamController<ImageChunkEvent> chunks,
    Future<void> abort,
    void Function(CacheInfo info) onInfo,
    void Function(ParsedEntry entry, double scale) onParsed,
  ) async {
    final requestUrl = uri;
    var aborted = false;
    unawaited(abort.then((_) => aborted = true));
    try {
      if (requestUrl == null && (resolveUrl == null || cacheKey == null)) {
        throw NetImageInvalidUrlException(url);
      }
      final cache = NetImageGlobals.cacheFor(this.cache, mode);
      var policy = mode == NetImageMode.none && this.cache == null
          ? CachePolicy.networkOnly
          : this.policy;
      for (var attempt = 0; ; attempt++) {
        final (bytes, info, contentType, responseUrl) = await _fetch(
          cache,
          requestUrl,
          key,
          policy,
          chunks,
          abort,
        );
        onInfo(info);
        try {
          final format = _formatOf(
            contentType,
            bytes,
            requestUrl ?? responseUrl,
          );
          if (format != null) {
            // The entry comes with a use started for this load, so that it
            // is not disposed before its first frame is shown.
            final entry = await _parse(format, bytes, info, cache, key);
            final ({ui.Image image, double scale}) raster;
            try {
              raster = _rasterize(entry.image, key);
            } on Object {
              entry.release();
              rethrow;
            }
            onParsed(entry, raster.scale);
            return _RasterCodec(raster.image);
          }
          return await _decode(bytes, decode, key);
        } on _UnregisteredFormat catch (error) {
          // Kept in the cache: it can be shown once the format is
          // registered.
          throw NetImageDecodeException(
            requestUrl,
            cause: error,
            contentType: contentType,
            hint: error.hint,
          );
        } on Object catch (error, stack) {
          final fromStore =
              info.source != CacheSource.network &&
              info.source != CacheSource.notModifiedPassthrough;
          final retry =
              attempt == 0 &&
              fromStore &&
              !aborted &&
              policy != CachePolicy.cacheOnly;
          final unsupported = _unsupportedHint(bytes);
          if (unsupported != null && !retry) {
            // A format the platform may not decode (such as AVIF or HEIC),
            // just downloaded: another download gives the same result, so
            // the stored body is kept.
            throw NetImageDecodeException(
              requestUrl,
              cause: error,
              contentType: contentType,
              hint: unsupported,
            );
          }
          if (retry) {
            // A damaged stored body: download it once more.
            NetImageGlobals.log(
              LogLevel.info,
              'Discarding a stored image that could not be decoded: '
              '${key.cacheKey}',
              error: error,
              stackTrace: stack,
            );
            await cache.remove(key.cacheKey);
            policy = CachePolicy.reload;
            continue;
          }
          if (info.isStored && !aborted) {
            // Do not keep a broken image or an error page sent with 2xx.
            try {
              await cache.remove(key.cacheKey);
            } on Object {
              // The cache is closed or failed: nothing to remove.
            }
          }
          throw NetImageDecodeException(
            requestUrl,
            cause: error,
            contentType: contentType,
          );
        }
      }
    } on Object catch (error) {
      final converted = convertLoadError(error, requestUrl);
      NetImageGlobals.reportLoadError(converted, onError);
      // Do not keep the failed image in the ImageCache, so that the next
      // resolve loads it again.
      scheduleMicrotask(() {
        PaintingBinding.instance.imageCache.evict(key);
      });
      throw converted;
    }
  }

  Future<(Uint8List, CacheInfo, String?, Uri?)> _fetch(
    NetCache cache,
    Uri? requestUrl,
    NetImageKey key,
    CachePolicy policy,
    StreamController<ImageChunkEvent> chunks,
    Future<void> abort,
  ) async {
    final request = http.Request(
      'GET',
      requestUrl ?? Uri(scheme: 'https', host: 'net-image.invalid'),
    );
    final headers = this.headers;
    if (headers != null) request.headers.addAll(headers);
    final retries = maxRetries ?? NetImageGlobals.maxRetries;
    final response = await cache.send(
      request,
      policy: policy,
      cacheKey: cacheKey,
      resolveUrl: resolveUrl,
      headersBuilder: headersBuilder,
      abortTrigger: abort,
      client: client ?? NetImageGlobals.client,
      maxRetries: retries,
    );
    final info = response.cacheInfo;
    if (info.storedWithAuthorization ||
        info.notStoredReason == NotStoredReason.authorized) {
      NetImageRegistry.markAuthorized(key.cacheKey);
    }
    if (response.statusCode < 200 || response.statusCode > 299) {
      // Read to the end, so that the cache can remember a 404 or 410.
      await response.stream.drain<void>().catchError((Object _) {});
      throw NetImageHttpStatusException(
        response.statusCode,
        url: requestUrl,
        reasonPhrase: response.reasonPhrase,
      );
    }
    final total = response.contentLength;
    final reportProgress = info.source == CacheSource.network;
    final builder = BytesBuilder(copy: false);
    await for (final chunk in response.stream) {
      builder.add(chunk);
      if (reportProgress && !chunks.isClosed) {
        chunks.add(
          ImageChunkEvent(
            cumulativeBytesLoaded: builder.length,
            expectedTotalBytes: total,
          ),
        );
      }
    }
    return (
      builder.takeBytes(),
      info,
      response.headers['content-type'],
      response.url,
    );
  }

  /// A hint for a body in a format that the platform may not decode
  /// (AVIF or HEIC: an ISO BMFF `ftyp` box with one of their brands), or
  /// null.
  static String? _unsupportedHint(Uint8List bytes) {
    if (bytes.length < 16 ||
        bytes[4] != 0x66 || // f
        bytes[5] != 0x74 || // t
        bytes[6] != 0x79 || // y
        bytes[7] != 0x70) {
      // p
      return null;
    }
    final boxSize =
        (bytes[0] << 24) | (bytes[1] << 16) | (bytes[2] << 8) | bytes[3];
    final end = math.min(bytes.length, math.max(16, boxSize));
    // The major brand at 8, then compatible brands from 16.
    for (var i = 8; i + 4 <= end; i += 4) {
      if (i == 12) continue; // The minor version.
      final brand = String.fromCharCodes(bytes, i, i + 4);
      if (_unsupportedBrands.contains(brand)) {
        return 'It looks like an AVIF or HEIC image ($brand), which this '
            'platform or Flutter version may not be able to decode';
      }
    }
    return null;
  }

  static const _unsupportedBrands = {
    'avif',
    'avis',
    'heic',
    'heix',
    'heim',
    'heis',
    'hevc',
    'hevx',
    'mif1',
    'msf1',
  };

  /// The registered format of a body, or null for the formats the
  /// platform decodes. Throws [_UnregisteredFormat] for an SVG body when no
  /// format takes it.
  NetImageFormat? _formatOf(String? contentType, Uint8List bytes, Uri? url) {
    final head = bytes.length <= NetImageFormat.headBytes
        ? bytes
        : Uint8List.sublistView(bytes, 0, NetImageFormat.headBytes);
    for (final format in NetImageGlobals.formats) {
      try {
        if (format.canDecode(contentType, head, url: url)) return format;
      } on Object catch (error, stack) {
        NetImageGlobals.log(
          LogLevel.warning,
          'The image format ${format.name} failed to check a body',
          error: error,
          stackTrace: stack,
        );
      }
    }
    if (NetImageFormat.looksLikeSvg(contentType, head)) {
      throw const _UnregisteredFormat(
        'This is an SVG image. To show SVG images, add the net_svg package '
        'and call NetImage.configure(formats: [svgFormat]) before runApp.',
      );
    }
    return null;
  }

  /// Parses [bytes] with [format], or reuses the image parsed from the
  /// same version of the response. The entry comes with a use started for
  /// the caller.
  Future<ParsedEntry> _parse(
    NetImageFormat format,
    Uint8List bytes,
    CacheInfo info,
    NetCache cache,
    NetImageKey key,
  ) async {
    final options = key.formatOptions;
    final kept = ParsedImageCache.lookupVersion(
      key.cacheKey,
      cache,
      info,
      options: options,
    );
    if (kept != null && kept.format == format && kept.acquire()) return kept;
    final image = await format.parse(bytes, options: options);
    return ParsedImageCache.add(
      key.cacheKey,
      format,
      image,
      info,
      cache,
      options: options,
    );
  }

  /// Rasterizes [image] for [key]: at the size of its resize, or at its
  /// own size times the device pixel ratio, never larger than the screen.
  /// The scale keeps the logical size of the image (its own size divided
  /// by the scale of [key]) whatever the size of the raster.
  static ({ui.Image image, double scale}) _rasterize(
    ParsedNetImage image,
    NetImageKey key,
  ) {
    final size = rasterSize(
      image.size,
      devicePixelRatio: key.devicePixelRatio,
      width: key.width,
      height: key.height,
      cover: key.cover,
      screen: _screenSize(),
    );
    final logicalWidth = image.size.width.isFinite && image.size.width > 0
        ? image.size.width
        : 300.0;
    return (
      image: image.toImage(size.width, size.height),
      scale: size.width * key.scale / logicalWidth,
    );
  }

  /// The largest physical size of the app's views, or null.
  static Size? _screenSize() {
    Size? largest;
    for (final view in PaintingBinding.instance.platformDispatcher.views) {
      final size = view.physicalSize;
      if (largest == null ||
          size.width * size.height > largest.width * largest.height) {
        largest = size;
      }
    }
    return largest == null || largest.isEmpty ? null : largest;
  }

  Future<ui.Codec> _decode(
    Uint8List bytes,
    ImageDecoderCallback decode,
    NetImageKey key,
  ) async {
    if (bytes.isEmpty) throw StateError('The image is empty');
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    final codec = await decode(
      buffer,
      getTargetSize: key.width == null && key.height == null
          ? null
          : (width, height) => targetSize(width, height, key),
    );
    if (key.animate || codec.frameCount <= 1) return codec;
    return FirstFrameCodec(codec);
  }

  @override
  bool operator ==(Object other) =>
      other is NetImageProvider &&
      other.url == url &&
      other.cacheKey == cacheKey &&
      other.scale == scale &&
      other.resize == resize &&
      other.animate == animate &&
      other.cache == cache &&
      other.mode == mode &&
      other.policy == policy &&
      listEquals(other.formatOptions, formatOptions);

  @override
  int get hashCode => Object.hash(
    url,
    cacheKey,
    scale,
    resize,
    animate,
    cache,
    mode,
    policy,
    Object.hashAll(formatOptions),
  );

  @override
  String toString() =>
      'NetImageProvider(${cacheKey ?? url}, scale: $scale, resize: $resize)';
}

/// Parses an image URL: an absolute http(s) URL with a host, or null.
Uri? parseImageUrl(String? url) {
  if (url == null) return null;
  final uri = Uri.tryParse(url.trim());
  if (uri == null ||
      !(uri.scheme == 'http' || uri.scheme == 'https') ||
      uri.host.isEmpty) {
    return null;
  }
  return uri;
}

/// The decoded size for an image of [width] × [height] and [key]: within
/// (or, with [NetImageKey.cover], covering) the key's size, keeping the
/// aspect ratio and never enlarging.
ui.TargetImageSize targetSize(int width, int height, NetImageKey key) {
  final maxWidth = key.width;
  final maxHeight = key.height;
  final scales = [
    if (maxWidth != null) maxWidth / width,
    if (maxHeight != null) maxHeight / height,
  ];
  if (scales.isEmpty) return const ui.TargetImageSize();
  final factor = math.min(
    1.0,
    key.cover ? scales.reduce(math.max) : scales.reduce(math.min),
  );
  if (factor >= 1.0) return const ui.TargetImageSize();
  return ui.TargetImageSize(
    width: math.max(1, (width * factor).round()),
    height: math.max(1, (height * factor).round()),
  );
}

/// The completer of a [NetImageProvider]: a [MultiFrameImageStreamCompleter]
/// that knows the cache metadata of its image, cancels the download when
/// its last listener is removed, and keeps expected load errors away from
/// `FlutterError.onError`.
class NetImageStreamCompleter extends MultiFrameImageStreamCompleter {
  NetImageStreamCompleter._({
    required super.codec,
    required super.scale,
    super.chunkEvents,
    super.debugLabel,
    super.informationCollector,
    required VoidCallback onCancel,
  }) {
    addOnLastListenerRemovedCallback(onCancel);
  }

  /// A completer whose image, rasterized from the kept [entry], is ready:
  /// listeners get it synchronously.
  NetImageStreamCompleter._ready(ImageInfo image, ParsedEntry entry)
    : super(codec: Completer<ui.Codec>().future, scale: image.scale) {
    parsed = entry;
    cacheInfo = entry.info;
    setImage(image);
  }

  /// The cache metadata of the image, once the response arrived.
  CacheInfo? cacheInfo;

  /// The parsed image, when a registered format showed it.
  ParsedEntry? parsed;

  /// The name of the registered format that showed the image, such as
  /// `svg`, or null for the formats the platform decodes.
  String? get format => parsed?.format.name;

  /// The scale of the raster of a registered format, so that the raster
  /// has the logical size of the image.
  double? rasterScale;

  @override
  void setImage(ImageInfo image) {
    final scale = rasterScale;
    if (scale != null && image.scale != scale) {
      super.setImage(
        ImageInfo(
          image: image.image,
          scale: scale,
          debugLabel: image.debugLabel,
        ),
      );
    } else {
      super.setImage(image);
    }
    // The widgets that show the parsed image hold their own uses now.
    _releaseParsed();
  }

  /// Whether this completer holds a use of [parsed], from the load until
  /// its first frame is delivered.
  bool _holdsParsed = false;

  void _releaseParsed() {
    if (!_holdsParsed) return;
    _holdsParsed = false;
    parsed?.release();
  }

  @override
  void onDisposed() {
    _releaseParsed();
    super.onDisposed();
  }

  /// The error, if loading failed.
  NetImageLoadException? error;

  int _listeners = 0;

  /// The number of listeners.
  int get listenerCount => _listeners;

  @override
  void addListener(ImageStreamListener listener) {
    _listeners++;
    super.addListener(listener);
  }

  @override
  void removeListener(ImageStreamListener listener) {
    if (_listeners > 0) _listeners--;
    super.removeListener(listener);
  }

  @override
  void reportError({
    DiagnosticsNode? context,
    required Object exception,
    StackTrace? stack,
    InformationCollector? informationCollector,
    bool silent = false,
  }) {
    if (exception is NetImageLoadException) {
      error = exception;
      // Nobody waits for the image anymore (for example a cancelled load).
      if (_listeners == 0) return;
      // Already logged and passed to the error hooks.
      addEphemeralErrorListener((_, _) {});
    }
    super.reportError(
      context: context,
      exception: exception,
      stack: stack,
      informationCollector: informationCollector,
      silent: silent,
    );
  }
}

/// A codec that shows only the first frame of [_inner].
class FirstFrameCodec implements ui.Codec {
  /// Wraps [_inner].
  FirstFrameCodec(this._inner);

  final ui.Codec _inner;
  ui.FrameInfo? _first;

  @override
  int get frameCount => 1;

  @override
  int get repetitionCount => 0;

  @override
  Future<ui.FrameInfo> getNextFrame() async {
    final first = _first ??= await _inner.getNextFrame();
    return _StillFrame(first.image.clone());
  }

  @override
  void dispose() {
    _first?.image.dispose();
    _inner.dispose();
  }
}

class _StillFrame implements ui.FrameInfo {
  _StillFrame(this.image);

  @override
  final ui.Image image;

  @override
  Duration get duration => Duration.zero;
}

/// A body in a format that no registered [NetImageFormat] takes.
final class _UnregisteredFormat implements Exception {
  const _UnregisteredFormat(this.hint);

  final String hint;

  @override
  String toString() => hint;
}

/// A codec of one raster image.
class _RasterCodec implements ui.Codec {
  _RasterCodec(this._image);

  final ui.Image _image;

  @override
  int get frameCount => 1;

  @override
  int get repetitionCount => 0;

  @override
  Future<ui.FrameInfo> getNextFrame() =>
      SynchronousFuture<ui.FrameInfo>(_StillFrame(_image.clone()));

  @override
  void dispose() => _image.dispose();
}
