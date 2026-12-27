import 'dart:async';
import 'dart:collection';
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
  ///
  /// Unlike a `NetImage`, a provider used directly sends its fixed
  /// headers with credentials also after `NetImage.clearAuthorized`, when
  /// a listener resolves it again (a `DecorationImage` does when it is
  /// painted): pass credentials with [headersBuilder], or make the
  /// provider anew with the headers of the next user.
  ///
  /// Names that differ only in case name one header, which is sent once,
  /// with the last value given. From this provider, the cache's
  /// `isAuthorized` gets the headers with the names as they were given, in
  /// a map that finds them in any case (as the cache gives it those of a
  /// request) and that it cannot change; headers that give a name again in
  /// another case count as credentials when they do with either value.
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

  /// Resolves [stream] through Flutter's `ImageCache` as usual, except
  /// that a provider that may send credentials (it has a [headersBuilder],
  /// or the [headers] of an authorized request) does not join a load in
  /// progress whose [headersBuilder] returned none: headers are not part
  /// of the key, and that load may end with a 401 or a 403 that is not
  /// this provider's. Such a load is left to its listeners, and this
  /// provider starts its own. A widget of the user who signed out that
  /// loads again without credentials, and one of the next user that comes
  /// meanwhile, are the case this is for.
  ///
  /// Shared as usual: a load whose builder has not returned yet, a load of
  /// a provider without a builder, and an image that is loaded. While a
  /// builder that returns no credentials loads, each provider of the image
  /// with a builder that comes meanwhile starts a load of its own (the
  /// cache sends one request for those whose headers are the same).
  @override
  void resolveStreamForKey(
    ImageConfiguration configuration,
    ImageStream stream,
    NetImageKey key,
    ImageErrorListener handleError,
  ) {
    final imageCache = PaintingBinding.instance.imageCache;
    // Also a load that the ImageCache only tracks as live (with a
    // maximumSize of 0, or after a clear of the cache).
    final status = imageCache.statusForKey(key);
    if (stream.completer == null && (status.pending || status.live)) {
      final load = imageCache.putIfAbsent(
        key,
        () => throw StateError('not tracked'),
        onError: (_, _) {},
      );
      if (load is NetImageStreamCompleter &&
          !load._hasImage &&
          (load._signOut?.withoutCredentials ?? false) &&
          _maySendCredentials()) {
        imageCache.evict(key);
      }
    }
    super.resolveStreamForKey(configuration, stream, key, handleError);
  }

  /// Whether a request of this provider may send credentials: it has a
  /// [headersBuilder], or the [headers] of an authorized request.
  bool _maySendCredentials() {
    if (headersBuilder != null) return true;
    final headers = this.headers;
    return headers != null &&
        _isAuthorized(NetImageGlobals.cacheFor(cache, mode), headers);
  }

  @override
  ImageStreamCompleter loadImage(NetImageKey key, ImageDecoderCallback decode) {
    // Also here: the key may have been forgotten since obtainKey, when
    // the load was deferred (see NetImageRegistry.addVariant).
    NetImageRegistry.addVariant(key);
    // Not during a sign-out, for a load that may send credentials: it
    // waits for the end of the sign-out (see _load).
    final waits =
        NetImageRegistry.signingOut &&
        (headersBuilder != null || headers != null);
    final hit = waits ? null : _parsedHit(key);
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
    final signOut = SignOutWatch(key.cacheKey);
    late final NetImageStreamCompleter completer;
    final codec = _load(
      key,
      decode,
      chunks,
      abort.future,
      signOut,
      () => completer,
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
      codec: codec
          .then<ui.Codec>((codec) => completer._codec = _LoadCodec(codec))
          .whenComplete(chunks.close),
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
    completer
      .._signOut = signOut
      .._key = key;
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
    SignOutWatch signOut,
    NetImageStreamCompleter Function() completer,
    void Function(CacheInfo info) onInfo,
    void Function(ParsedEntry entry, double scale) onParsed,
  ) async {
    final requestUrl = uri;
    var aborted = false;
    // Completed when the user signed out before the request was sent.
    final stop = Completer<void>();
    final stopped = Future.any([abort, stop.future]);
    unawaited(stopped.then((_) => aborted = true));
    try {
      if (requestUrl == null && (resolveUrl == null || cacheKey == null)) {
        throw NetImageInvalidUrlException(url);
      }
      final cache = NetImageGlobals.cacheFor(this.cache, mode);
      signOut.watch(cache);
      // Read once, for every request of this load: a map that the app
      // changes in place meanwhile is not read again by a later request
      // of it (the download again of a stored body that could not be
      // decoded).
      final headers = switch (this.headers) {
        null => null,
        final given => Map.of(given),
      };
      if (headers != null && _isAuthorized(cache, headers)) {
        signOut.authorized();
      }
      // A sign-out is in progress: a load that may send credentials (it
      // has a headersBuilder, or the headers of an authorized request)
      // sends nothing. It does not ask its builder or its cache: it waits
      // for the end of the sign-out, and ends as a load of before it.
      //
      // Every place of this package that sends a request, and what it
      // does while a sign-out is in progress (when another one is added,
      // add it to this list and make it wait in the same way):
      // - a load (here): a NetImage and its thumbnail, a provider used
      //   directly, NetImage.precache, and every reload (the retry of an
      //   error, evict, refresh, retryAll, put, clearAll, an update of
      //   the cache) wait here;
      // - NetImage.prefetch waits in the same way, and returns false;
      // - NetImage.refresh of an image that no widget shows sends no
      //   headers;
      // - NetImage.put, and the look at the cache once an image is shown,
      //   send nothing.
      // (On the web, an image that CORS does not let the package read is
      // shown by an image element of the browser: that request is the
      // browser's, with its cookies and none of the app's headers, and
      // does not wait.)
      final signOutEnd = NetImageRegistry.signOutEnd;
      if (signOutEnd != null &&
          (headersBuilder != null || signOut.isAuthorized)) {
        signOut.authorized();
        // The count of sign-outs was advanced once more by now, also by
        // a call that failed: the load ends as one of before it.
        await signOutEnd;
        throw const _SignedOut();
      }
      var policy = mode == NetImageMode.none && this.cache == null
          ? CachePolicy.networkOnly
          : this.policy;
      for (var attempt = 0; ; attempt++) {
        final (bytes, info, contentType, responseUrl) = await _fetch(
          cache,
          headers,
          requestUrl,
          key,
          policy,
          chunks,
          stopped,
          signOut,
          stop,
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
            final entry = await _parse(
              format,
              bytes,
              info,
              cache,
              key,
              signOut,
            );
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
          // A sign-out while the platform decodes is seen when the first
          // frame comes (see NetImageStreamCompleter.setImage).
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
          // Not downloaded again, and nothing removed from the cache, for
          // a user who signed out meanwhile: the load ends (see below).
          if (signOut.signedOut) rethrow;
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
            // Not for a user who signed out while it was removed.
            if (signOut.signedOut) throw const _SignedOut();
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
      if (signOut.signedOut) {
        // Whatever ended the load: its image is for nobody, and its
        // listeners get an empty image instead.
        return completer()._endedBySignOut();
      }
      final converted = convertLoadError(error, requestUrl);
      NetImageGlobals.reportLoadError(converted, onError);
      // Do not keep the failed image in the ImageCache, so that the next
      // resolve loads it again. Its own entry only: once a sign-out has
      // emptied the `ImageCache`, the load that is tracked under the key
      // may be a newer one.
      scheduleMicrotask(() => _evictLoad(key, completer()));
      throw converted;
    }
  }

  /// Evicts [key] from the `ImageCache` when its entry there is [load].
  static void _evictLoad(NetImageKey key, ImageStreamCompleter load) {
    final imageCache = PaintingBinding.instance.imageCache;
    final tracked = imageCache.putIfAbsent(
      key,
      () => throw StateError('not tracked'),
      onError: (_, _) {},
    );
    if (identical(tracked, load)) imageCache.evict(key);
  }

  /// Whether [cache] takes a request with [headers] for an authorized one.
  /// Its `isAuthorized` gets them with the names as they were given, in a
  /// map that finds them in any case (as the cache gives it those of a
  /// request), and that it cannot change. Names that differ only in case
  /// name one header, which the request sends once, with the last value:
  /// the headers count as those of an authorized request also when they do
  /// with another of those names and values (each is asked in turn).
  static bool _isAuthorized(NetCache cache, Map<String, String> headers) {
    bool asks(Map<String, String> sent) =>
        cache.isAuthorized(UnmodifiableMapView(sent));
    final sent = _headerMap(headers);
    if (asks(sent)) return true;
    if (sent.length == headers.length) return false;
    for (final MapEntry(:key, :value) in headers.entries) {
      final one = _headerMap({key: value});
      for (final MapEntry(key: name, value: given) in headers.entries) {
        one.putIfAbsent(name, () => given);
      }
      if (asks(one)) return true;
    }
    return false;
  }

  /// [headers] in a map that finds the names in any case, as a request
  /// keeps them: a name given again in another case keeps the first
  /// spelling, with the last value.
  static Map<String, String> _headerMap(Map<String, String> headers) =>
      LinkedHashMap<String, String>(
        equals: (a, b) => a.toLowerCase() == b.toLowerCase(),
        hashCode: (name) => name.toLowerCase().hashCode,
      )..addAll(headers);

  Future<(Uint8List, CacheInfo, String?, Uri?)> _fetch(
    NetCache cache,
    Map<String, String>? headers,
    Uri? requestUrl,
    NetImageKey key,
    CachePolicy policy,
    StreamController<ImageChunkEvent> chunks,
    Future<void> abort,
    SignOutWatch signOut,
    Completer<void> stop,
  ) async {
    final request = http.Request(
      'GET',
      requestUrl ?? Uri(scheme: 'https', host: 'net-image.invalid'),
    );
    if (headers != null) request.headers.addAll(headers);
    final retries = maxRetries ?? NetImageGlobals.maxRetries;
    final builder = headersBuilder;
    final response = await cache.send(
      request,
      policy: policy,
      cacheKey: cacheKey,
      resolveUrl: resolveUrl,
      // The headers that are sent tell whether the request is authorized,
      // before it is sent.
      headersBuilder: builder == null
          ? null
          : () async {
              final built = await builder();
              if (_isAuthorized(cache, {...?headers, ...built})) {
                signOut.authorized();
              } else {
                signOut.noteWithoutCredentials();
              }
              // Not sent for a user who signed out meanwhile.
              if (signOut.signedOut && !stop.isCompleted) stop.complete();
              return built;
            },
      abortTrigger: abort,
      client: client ?? NetImageGlobals.client,
      maxRetries: retries,
    );
    final info = response.cacheInfo;
    // Also by the response: the only note for an image that the cache
    // answers from the stored response of an authorized request without
    // asking the builder, when it no longer has that response at the
    // sign-out (so that it does not return its key then).
    if (info.storedWithAuthorization ||
        info.notStoredReason == NotStoredReason.authorized) {
      signOut.authorized();
    } else if (info.source != CacheSource.network &&
        !signOut.isAuthorized &&
        !signOut.withoutCredentials &&
        _maySendCredentials()) {
      // A provider with a builder (fixed headers with credentials were
      // noted before the request), answered from the cache with a
      // response without the mark of an authorized request, whose builder
      // told nothing (it was not asked, or it failed): what [NetImage.put]
      // stored for the user, perhaps. It counts as an image of an
      // authorized request, on the side of removing: a sign-out evicts its
      // decoded image, tells its widgets, and removes what is stored under
      // its key, also when it is a public image (one loaded before the
      // user signed in, for example), which is then downloaded again.
      signOut.authorized();
    }
    if (signOut.signedOut) {
      // Nothing of the body is read.
      response.stream.listen(null).cancel().ignore();
      throw const _SignedOut();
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
    final body = BytesBuilder(copy: false);
    await for (final chunk in response.stream) {
      body.add(chunk);
      if (reportProgress && !chunks.isClosed) {
        chunks.add(
          ImageChunkEvent(
            cumulativeBytesLoaded: body.length,
            expectedTotalBytes: total,
          ),
        );
      }
    }
    if (signOut.signedOut) throw const _SignedOut();
    return (
      body.takeBytes(),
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
    SignOutWatch signOut,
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
    if (signOut.signedOut) {
      // Not kept for the next loads either.
      image.dispose();
      throw const _SignedOut();
    }
    return ParsedImageCache.add(
      key.cacheKey,
      format,
      image,
      info,
      cache,
      options: options,
      // Not kept after a sign-out that came while it was read, even for a
      // request without credentials: it can be what `NetImage.put` stored
      // for the user who signed out, which the sign-out removed.
      keep: !signOut.signOutSinceStart,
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

/// Tells whether the user signed out (`NetImage.clearAuthorized`) while an
/// image of an authorized request loads: a load that started before the
/// sign-out gives its image to nobody and leaves nothing in the
/// `ImageCache` or among the parsed images, at whatever moment the
/// sign-out comes.
///
/// A clear that `NetImage` does not make counts as such a sign-out once the
/// cache has removed (its `cleared` change), for the steps of the load
/// that come after that: a `clearAuthorized` or `clear` that the app calls
/// on the cache of the load itself, and a sign-out or a clear of another
/// tab, which a cache that `NetImage` watches follows, for the loads of
/// every cache (see `NetImageRegistry.watchClears`). There is no sign-out
/// in progress for a load to wait for.
///
/// | The load when the user signs out      | What happens                    |
/// | ------------------------------------- | ------------------------------- |
/// | 1. the headers are not built yet      | found authorized once they are  |
/// |                                       | built: the request is not sent  |
/// | 2. waits for the response             | ends when the response arrives; |
/// |                                       | the body is not read            |
/// | 3. reads the body                     | ends once the body is read (at  |
/// |                                       | once if nobody listens any more)|
/// | 4. parses or decodes the body         | ends once that is done; the     |
/// |                                       | parsed image is not kept        |
/// | 5. decodes its first frame            | the frame is given to nobody    |
/// | 6. is shown                           | the widgets that show it are    |
/// |                                       | told, and load again later      |
/// | 7. is kept in the `ImageCache` only   | gone with the `ImageCache`      |
///
/// The sign-out lasts from the call of `clearAuthorized` (or `clearAll`)
/// to its end: a load that starts in between counts as one that started
/// before it, as the count of sign-outs is advanced at the call and once
/// more at its end. Such a load that may send credentials (it has a
/// `headersBuilder`, or the `headers` of an authorized request) sends
/// nothing: it asks neither its builder nor its cache, is not given a
/// parsed image that is kept, waits for the end of the sign-out (of
/// every one in progress, when calls overlap; also of one that fails)
/// and ends then, as in 1. A response that such a
/// request brought during the call, or after it, would be stored by a
/// cache that has already removed its responses of authorized requests,
/// and be returned to the next user. A load with no headers and no
/// builder goes on as usual. At both moments Flutter's `ImageCache` is emptied
/// (what it keeps, what is loading, what it tracks as shown), so that no
/// load of before the sign-out is there to be joined, and no image of
/// it under whatever key.
///
/// In 2 to 5, `clearAuthorized` has told the widgets that wait for the
/// image, as in 6: the key is noted before the request is sent
/// ([authorized]). In 1, and for a request that only the cache finds
/// authorized, the key is noted later: the `NetImage` widgets that still
/// wait for the load are told when it ends.
///
/// A load that ends for a sign-out ends with no error. Its listeners get
/// an empty image instead of its image, once: a transparent image of 1 ×
/// 1 pixel, which is in no cache and which no other load gets (see
/// `NetImageStreamCompleter`). A listener that uses the provider itself
/// (an `Image`, `precacheImage`, a `DecorationImage`) so shows nothing,
/// with no error to show or report, and a future that waits for the image
/// completes. A `NetImage` does not show it: it loads again, as the
/// widgets that `clearAuthorized` told do (see
/// `NetImageRegistry.reloadAfterSignOut`).
///
/// A load of any request, with credentials or not, during which a
/// sign-out starts or ends, or a clear of its cache ends, does not keep
/// what it parsed among the parsed images, and an `ImageCache` that is
/// switched off does not keep it to be joined ([signOutSinceStart]): it
/// can be what `NetImage.put` stored for the user who signed out, which
/// the sign-out removed, and the next loads would get it without a
/// request.
final class SignOutWatch {
  /// Starts to watch a load of the image with [cacheKey].
  SignOutWatch(this.cacheKey) : _startedAt = NetImageRegistry.signOuts;

  /// The key of the image in its cache.
  final String cacheKey;
  final int _startedAt;
  int? _authorizedAt;

  /// Notes that the request is authorized: `clearAuthorized` evicts the
  /// decoded images of its key.
  void authorized() {
    _authorizedAt ??= NetImageRegistry.signOuts;
    NetImageRegistry.markAuthorized(cacheKey);
  }

  /// Whether the request was noted as authorized.
  bool get isAuthorized => _authorizedAt != null;

  /// Whether the headers that the builder of the load returned, with its
  /// fixed headers, are not those of an authorized request: its request
  /// goes without credentials. A provider that may send credentials does
  /// not join such a load (see `NetImageProvider.resolveStreamForKey`).
  bool get withoutCredentials => _withoutCredentials;
  var _withoutCredentials = false;

  /// Notes that the builder of the load returned no credentials (see
  /// [withoutCredentials]).
  void noteWithoutCredentials() => _withoutCredentials = true;

  /// Whether the request is authorized and the user signed out since the
  /// load started ([signOutSinceStart]): the one test that every step of a
  /// load asks.
  bool get signedOut => _authorizedAt != null && signOutSinceStart;

  /// Whether the user signed out since the load started (a call of
  /// `NetImage.clearAuthorized` counts at its start and at its end), or a
  /// clear of the cache of the load ended since [watch] (see
  /// `NetImageRegistry.passedSince`), whatever the request: what the load
  /// parsed is not kept for the next loads then, and no later load joins
  /// it. The one place that tells it, for every load: [signedOut] asks it
  /// for a load of an authorized request.
  bool get signOutSinceStart =>
      NetImageRegistry.passedSince(_startedAt, _clearsAtWatch, _cache);

  /// The cache of the load, once [watch] noted it.
  NetCache? _cache;

  /// The count of the clears of the caches that `NetImage` watches when
  /// [watch] noted the cache (see `NetImageRegistry.clears`).
  var _clearsAtWatch = 0;

  /// Notes the cache of the load: a clear of it that `NetImage` does not
  /// make, and that ends from now on, ends the load as a sign-out does.
  void watch(NetCache cache) {
    _cache = cache;
    _clearsAtWatch = NetImageRegistry.clears;
  }
}

/// Ends a load whose image is for nobody (see [SignOutWatch]).
final class _SignedOut implements Exception {
  const _SignedOut();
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

  /// Tells whether the user signed out while the image loaded.
  SignOutWatch? _signOut;

  /// The key of the load in the `ImageCache`.
  NetImageKey? _key;
  var _hasImage = false;

  /// Whether the load ended because the user signed out while it ran.
  var _signedOut = false;

  /// The codec of the load, once the body is decoded.
  _LoadCodec? _codec;

  /// Ends the load for a user who signed out while it ran. Nothing of
  /// the load stays with the completer, and no further frame of an
  /// animation is decoded. The sign-out emptied the `ImageCache`, so the
  /// load is not there any more: the empty image that the listeners get
  /// is not kept, nor given to a listener that comes for the key later
  /// (see [_giveEmptyImage] for an `ImageCache` that is switched off).
  void _endForSignOut() {
    _signedOut = true;
    // Nothing of the response stays with the completer either.
    _releaseParsed();
    parsed = null;
    cacheInfo = null;
    _codec?.stop();
  }

  /// [_endForSignOut], for a load that has no codec yet: the codec of
  /// the empty image that its listeners get.
  ui.Codec _endedBySignOut() {
    _endForSignOut();
    return _RasterCodec(_emptyImage());
  }

  /// A transparent image of 1 × 1 pixel.
  static ui.Image _emptyImage() {
    final recorder = ui.PictureRecorder();
    Canvas(recorder);
    final picture = recorder.endRecording();
    final image = picture.toImageSync(1, 1);
    picture.dispose();
    return image;
  }

  /// Gives [image], the empty image, to the listeners. An `ImageCache`
  /// that is switched off (`maximumSize` 0) tracks the load as shown
  /// again when an image comes, though the sign-out emptied it: the
  /// entry of this load goes once more, so that a listener that comes
  /// later starts a load of its own. (Only the entry of this load: that
  /// of the key may be a later load's.)
  void _giveEmptyImage(ImageInfo image) {
    super.setImage(image);
    final key = _key;
    if (key != null) NetImageProvider._evictLoad(key, this);
  }

  @override
  void setImage(ImageInfo image) {
    if (_signedOut) {
      // A frame that comes once the load ended for a sign-out (the empty
      // image of [_endedBySignOut], or the first frame, decoded again for a
      // listener that came back to a load that a handle kept, as no image
      // was given) goes to nobody: the listeners get the empty image. (The
      // completer keeps the image that it gave, and decodes no frame again
      // then.)
      final scale = image.scale;
      image.dispose();
      _giveEmptyImage(ImageInfo(image: _emptyImage(), scale: scale));
      return;
    }
    if (!_hasImage && (_signOut?.signedOut ?? false)) {
      // The user signed out while the first frame was decoded: the frame
      // is given to nobody, and the listeners get the empty image.
      final scale = image.scale;
      image.dispose();
      _endForSignOut();
      _giveEmptyImage(ImageInfo(image: _emptyImage(), scale: scale));
      return;
    }
    final first = !_hasImage;
    _hasImage = true;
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
    // A load that a sign-out came during, which gives its image to its
    // listeners (one without credentials: it can be what `NetImage.put`
    // stored for the user who signed out), is not joined later: an
    // `ImageCache` that is switched off tracks it as shown again here,
    // though the sign-out emptied it (see [_giveEmptyImage]).
    if (first && (_signOut?.signOutSinceStart ?? false)) {
      final key = _key;
      if (key != null) NetImageProvider._evictLoad(key, this);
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
    if (!_hasImage && (_signedOut || (_signOut?.signedOut ?? false))) {
      // The user signed out, and the first frame then failed to decode
      // (also again, for a listener that came back): the load ends as it
      // does when the frame comes (see setImage), with no error.
      if (!_signedOut) _endForSignOut();
      // Nobody waits for it now, and the stream may be disposed (on the
      // web, a codec fails once its widget is gone): no image yet. A
      // listener that comes back to it (as a handle kept it) gets the
      // empty image, from the frame that is decoded again for it (see
      // setImage). Nothing else tracks this load, so that a listener that
      // comes for the key later starts a load of its own.
      if (_listeners == 0) return;
      _giveEmptyImage(ImageInfo(image: _emptyImage(), scale: _key?.scale ?? 1));
      return;
    }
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

/// Whether [cache] takes a request with [headers] for an authorized one.
bool isAuthorizedRequest(NetCache cache, Map<String, String> headers) =>
    NetImageProvider._isAuthorized(cache, headers);

/// Evicts [key] from the `ImageCache` when the load that it tracks under
/// the key is [load].
void evictOwnLoad(NetImageKey key, ImageStreamCompleter load) =>
    NetImageProvider._evictLoad(key, load);

/// Whether the load of [completer] ended because the user signed out
/// while it ran: its image is an empty one (see [SignOutWatch]).
bool endedBySignOut(ImageStreamCompleter? completer) =>
    completer is NetImageStreamCompleter && completer._signedOut;

/// The codec of a load, which [stop] ends.
class _LoadCodec implements ui.Codec {
  _LoadCodec(this._inner);

  final ui.Codec _inner;
  var _stopped = false;

  /// Ends an animation: the completer, which compares the frames it has
  /// shown with [frameCount] and [repetitionCount], asks for no further
  /// frame and disposes the codec.
  void stop() => _stopped = true;

  @override
  int get frameCount => _stopped ? 1 : _inner.frameCount;

  @override
  int get repetitionCount => _stopped ? 0 : _inner.repetitionCount;

  @override
  Future<ui.FrameInfo> getNextFrame() => _inner.getNextFrame();

  @override
  void dispose() => _inner.dispose();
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
