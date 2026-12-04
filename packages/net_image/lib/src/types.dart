import 'package:flutter/foundation.dart';
import 'package:net_cache/net_cache.dart';

/// Where a displayed image came from.
enum NetImageSource {
  /// The decoded image was in Flutter's `ImageCache` and was shown in the
  /// first frame.
  memory,

  /// The stored response was fresh and was read without the network.
  cache,

  /// The stored response was confirmed with the server (304 Not Modified).
  revalidated,

  /// The image was downloaded.
  network,

  /// A stale stored response was shown: while it is revalidated in the
  /// background, or because the server or the network failed.
  /// [CacheInfo.source] and [CacheInfo.staleReason] tell which.
  stale;

  /// The source for a response with [source].
  static NetImageSource fromCache(CacheSource source) => switch (source) {
    CacheSource.cache => NetImageSource.cache,
    CacheSource.revalidated => NetImageSource.revalidated,
    CacheSource.staleWhileRevalidate ||
    CacheSource.staleIfError => NetImageSource.stale,
    CacheSource.network ||
    CacheSource.notModifiedPassthrough ||
    CacheSource.cacheMiss => NetImageSource.network,
  };
}

/// What `NetImage.onLoad` receives when an image is shown.
@immutable
final class NetImageLoadInfo {
  /// Creates load information.
  const NetImageLoadInfo({
    required this.source,
    this.cacheInfo,
    this.isHtmlElement = false,
    this.format,
  });

  /// Where the image came from.
  final NetImageSource source;

  /// The cache metadata of the response, or null when the image came from
  /// Flutter's `ImageCache` ([NetImageSource.memory]) or is shown with an
  /// HTML element.
  final CacheInfo? cacheInfo;

  /// Whether the image is shown with an HTML `<img>` element on the web
  /// (the CORS fallback), so the bytes were not read.
  final bool isHtmlElement;

  /// The name of the registered format that shows the image, such as
  /// `svg` (see `NetImage.configure`), or null for an image that the
  /// platform decodes.
  final String? format;

  @override
  String toString() =>
      'NetImageLoadInfo($source${isHtmlElement ? ', html element' : ''}'
      '${format == null ? '' : ', $format'})';
}

/// Which cache a `NetImage` uses.
enum NetImageMode {
  /// The disk cache, with the memory cache of the store in front of it
  /// (the default outside the web). On the web this is the same as
  /// [memory], unless `NetImage.configure(webPersistentCache: true)` keeps
  /// it in IndexedDB (and makes it the default there).
  disk,

  /// A cache in memory only (the default on the web, without
  /// `webPersistentCache`).
  memory,

  /// No cache: every load downloads the image. Decoded images still go
  /// into Flutter's `ImageCache`.
  none,
}

/// When a `NetImage` fades in its image.
enum NetImageFadeIn {
  /// Only when the image came over the network (the default).
  networkOnly,

  /// Whenever the image was not shown in the first frame.
  always,

  /// Never.
  never,
}

/// How the image is shown on the web when the browser does not allow
/// reading its bytes (CORS).
enum NetImageWebFallback {
  /// Fetch the bytes, and show the image with an HTML `<img>` element only
  /// when fetching fails (the default).
  auto,

  /// Always fetch the bytes; a CORS failure is an error.
  never,

  /// Always use an HTML `<img>` element. Headers, resized decoding and
  /// the cache do not apply.
  always,
}

/// The size to decode an image at.
@immutable
sealed class NetImageResize {
  const NetImageResize._();

  /// Decodes at the laid-out size times the device pixel ratio, never
  /// larger than the image (the default for `NetImage`).
  static const NetImageResize auto = _AutoResize();

  /// Decodes at the full size of the image.
  static const NetImageResize none = _NoResize();

  /// Decodes to fit within [width] × [height] physical pixels, keeping the
  /// aspect ratio and never enlarging the image. Either may be null to
  /// limit only the other. With [cover], the decoded image covers
  /// [width] × [height] instead (for `BoxFit.cover`).
  const factory NetImageResize.exact({int? width, int? height, bool cover}) =
      ExactResize;
}

final class _AutoResize extends NetImageResize {
  const _AutoResize() : super._();

  @override
  String toString() => 'NetImageResize.auto';
}

final class _NoResize extends NetImageResize {
  const _NoResize() : super._();

  @override
  String toString() => 'NetImageResize.none';
}

/// A [NetImageResize] with explicit sizes in physical pixels.
final class ExactResize extends NetImageResize {
  /// Creates an exact size.
  const ExactResize({this.width, this.height, this.cover = false})
    : assert(width == null || width > 0, 'width must be positive'),
      assert(height == null || height > 0, 'height must be positive'),
      super._();

  /// The largest width, in physical pixels.
  final int? width;

  /// The largest height, in physical pixels.
  final int? height;

  /// Whether the decoded image covers [width] × [height] instead of fitting
  /// within it.
  final bool cover;

  @override
  bool operator ==(Object other) =>
      other is ExactResize &&
      other.width == width &&
      other.height == height &&
      other.cover == cover;

  @override
  int get hashCode => Object.hash(width, height, cover);

  @override
  String toString() =>
      'NetImageResize.exact($width × $height${cover ? ', cover' : ''})';
}

/// The progress of a download, for `NetImage.loadingBuilder`.
@immutable
final class NetImageProgress {
  /// Creates a progress value.
  const NetImageProgress(this.receivedBytes, this.totalBytes);

  /// The bytes received so far.
  final int receivedBytes;

  /// The total size, if the server sent it.
  final int? totalBytes;

  /// The fraction received, between 0 and 1, if [totalBytes] is known.
  double? get fraction {
    final total = totalBytes;
    if (total == null || total <= 0) return null;
    return (receivedBytes / total).clamp(0, 1).toDouble();
  }

  @override
  bool operator ==(Object other) =>
      other is NetImageProgress &&
      other.receivedBytes == receivedBytes &&
      other.totalBytes == totalBytes;

  @override
  int get hashCode => Object.hash(receivedBytes, totalBytes);

  @override
  String toString() => 'NetImageProgress($receivedBytes / $totalBytes)';
}
