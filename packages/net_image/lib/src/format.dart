import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:net_cache/net_cache.dart';

/// Settings of one image for a [NetImageFormat], such as `SvgOptions` of
/// the `net_svg` package. Pass them with `NetImage(formatOptions: [...])`
/// or `NetImageProvider(formatOptions: [...])`. Each format reads only its
/// own type and ignores the others.
///
/// The options are part of the image's key, so subclasses must be
/// immutable and implement `==` and `hashCode`.
@immutable
abstract class NetImageFormatOptions {
  /// Creates options.
  const NetImageFormatOptions();
}

/// An image format that `NetImage` and `NetImageProvider` show in addition
/// to the formats the platform decodes, such as SVG with the `net_svg`
/// package. Register formats with `NetImage.configure(formats: [...])`.
///
/// A format detects its content, parses it into a [ParsedNetImage], and
/// the parsed image draws itself as a widget or into a raster image.
/// Everything else (downloading, caching, retries, placeholders, errors,
/// updates) is the same as for other images.
abstract class NetImageFormat {
  /// Creates a format.
  const NetImageFormat();

  /// How many bytes of the body [canDecode] receives at most (4 KB).
  static const headBytes = 4096;

  /// A short name, such as `svg`, reported by `NetImageLoadInfo.format`.
  String get name;

  /// How many parsed images of this format are kept in memory, so that
  /// they show in the first frame when displayed again (100).
  int get maxCachedImages => 100;

  /// Whether a response with [contentType] (the `Content-Type` header, if
  /// any) whose body starts with [head] (at most [headBytes]) is in this
  /// format. [url] is the URL the response came from, when known. Called in
  /// the order the formats were registered; the first that returns true
  /// parses the body. Must not change [head], which the cache may keep.
  bool canDecode(String? contentType, Uint8List head, {Uri? url});

  /// Parses [bytes], away from the main isolate where the platform allows
  /// it, with the [options] of the image (of any format: a format reads
  /// only its own type). Throws when they cannot be parsed; the load then
  /// fails with a `NetImageDecodeException`. Must not change [bytes]: the
  /// cache may keep them, or still have to store them.
  Future<ParsedNetImage> parse(
    Uint8List bytes, {
    List<NetImageFormatOptions> options = const [],
  });

  /// Whether a response with [contentType] whose body starts with [head]
  /// looks like an SVG image: a `Content-Type` of `image/svg+xml`, or a
  /// body whose first element (after a byte order mark, white space, an
  /// XML declaration, comments and a DOCTYPE) is `<svg`. A body that starts
  /// like a PNG, JPEG, GIF, WebP or BMP image is not SVG.
  static bool looksLikeSvg(String? contentType, Uint8List head) {
    if (_isRaster(head)) return false;
    final type = contentType?.split(';').first.trim().toLowerCase();
    if (type == 'image/svg+xml') return true;
    return _startsWithSvgElement(head);
  }

  static bool _isRaster(Uint8List b) {
    bool starts(List<int> magic) {
      if (b.length < magic.length) return false;
      for (var i = 0; i < magic.length; i++) {
        if (b[i] != magic[i]) return false;
      }
      return true;
    }

    return starts(const [0x89, 0x50, 0x4e, 0x47]) || // PNG
        starts(const [0xff, 0xd8, 0xff]) || // JPEG
        starts(const [0x47, 0x49, 0x46, 0x38]) || // GIF
        (starts(const [0x52, 0x49, 0x46, 0x46]) &&
            b.length >= 12 &&
            b[8] == 0x57 &&
            b[9] == 0x45 &&
            b[10] == 0x42 &&
            b[11] == 0x50) || // WebP
        starts(const [0x42, 0x4d]); // BMP
  }

  static bool _startsWithSvgElement(Uint8List head) {
    final length = math.min(head.length, headBytes);
    var i = 0;
    if (length >= 3 && head[0] == 0xef && head[1] == 0xbb && head[2] == 0xbf) {
      i = 3;
    }
    bool at(int index, String text) {
      if (index + text.length > length) return false;
      for (var k = 0; k < text.length; k++) {
        var c = head[index + k];
        if (c >= 0x41 && c <= 0x5a) c += 0x20; // ASCII lower case.
        if (c != text.codeUnitAt(k)) return false;
      }
      return true;
    }

    int find(int from, String text) {
      for (var k = from; k + text.length <= length; k++) {
        if (at(k, text)) return k;
      }
      return -1;
    }

    while (i < length) {
      final c = head[i];
      if (c == 0x20 || c == 0x09 || c == 0x0a || c == 0x0d) {
        i++;
      } else if (at(i, '<?')) {
        final end = find(i + 2, '?>');
        if (end < 0) return false;
        i = end + 2;
      } else if (at(i, '<!--')) {
        final end = find(i + 4, '-->');
        if (end < 0) return false;
        i = end + 3;
      } else if (at(i, '<!doctype')) {
        // Skip to the closing '>', past an internal subset in brackets.
        var k = i + 9;
        var depth = 0;
        while (k < length) {
          final d = head[k];
          if (d == 0x5b) depth++; // [
          if (d == 0x5d) depth--; // ]
          if (d == 0x3e && depth <= 0) break; // >
          k++;
        }
        if (k >= length) return false;
        i = k + 1;
      } else {
        if (!at(i, '<svg')) return false;
        if (i + 4 >= length) return false;
        final next = head[i + 4];
        return next == 0x20 ||
            next == 0x09 ||
            next == 0x0a ||
            next == 0x0d ||
            next == 0x3e || // >
            next == 0x2f || // /
            next == 0x3a; // : (a namespace prefix)
      }
    }
    return false;
  }
}

/// An image parsed by a [NetImageFormat].
abstract class ParsedNetImage {
  /// Creates a parsed image.
  ParsedNetImage();

  /// The size of the image in logical pixels.
  Size get size;

  /// Paints the image at its [size]. `NetImage` scales and places the
  /// result for its `width`, `height`, `fit` and `alignment`, and applies
  /// `color`, `opacity` and the other paint arguments around it.
  Widget build(BuildContext context);

  /// Draws the image into a raster image of [width] × [height] physical
  /// pixels, for `NetImageProvider`. The image may be rasterized lazily
  /// (as `Picture.toImageSync` does).
  ui.Image toImage(int width, int height);

  /// Releases the resources of the image. It is not used afterwards.
  void dispose();
}

/// The size in physical pixels at which a parsed image of [size] (logical
/// pixels) is rasterized: within [width] × [height] (or covering it with
/// [cover]) keeping the aspect ratio when either is set, otherwise [size]
/// times [devicePixelRatio], and never larger than [screen].
({int width, int height}) rasterSize(
  Size size, {
  required double devicePixelRatio,
  int? width,
  int? height,
  bool cover = false,
  Size? screen,
}) {
  var w = size.width.isFinite && size.width > 0 ? size.width : 300.0;
  var h = size.height.isFinite && size.height > 0 ? size.height : 150.0;
  if (width != null || height != null) {
    final scales = [
      if (width != null) width / w,
      if (height != null) height / h,
    ];
    final factor = cover ? scales.reduce(math.max) : scales.reduce(math.min);
    w *= factor;
    h *= factor;
  } else {
    w *= devicePixelRatio;
    h *= devicePixelRatio;
  }
  if (screen != null && screen.width > 0 && screen.height > 0) {
    final factor = math.min(1.0, math.min(screen.width / w, screen.height / h));
    w *= factor;
    h *= factor;
  }
  return (width: math.max(1, w.round()), height: math.max(1, h.round()));
}

/// A parsed image in [ParsedImageCache], shared by the loads and widgets
/// that use it. It is disposed once it has left the cache and nothing uses
/// it.
final class ParsedEntry {
  ParsedEntry._(
    this.cacheKey,
    this.options,
    this.format,
    this.image,
    this.info,
    this.cache,
  );

  /// The key of the image in its `NetCache`.
  final String cacheKey;

  /// The format options it was parsed with.
  final List<NetImageFormatOptions> options;

  /// The format that parsed it.
  final NetImageFormat format;

  /// The parsed image.
  final ParsedNetImage image;

  /// The cache metadata of the response it was parsed from, updated when
  /// the server confirms that the content is unchanged.
  CacheInfo info;

  /// The cache it came from.
  final NetCache cache;

  int _users = 0;
  bool _cached = true;
  bool _disposed = false;

  /// Whether the image was disposed and must not be used.
  bool get isDisposed => _disposed;

  /// Whether the response may still be used without asking the server.
  bool isFreshAt(DateTime now) {
    final until = info.freshUntil;
    return until != null &&
        now.isBefore(until) &&
        !info.isStale &&
        !info.requiresRevalidation;
  }

  /// Starts a use; false when the image is already disposed.
  bool acquire() {
    if (_disposed) return false;
    _users++;
    return true;
  }

  /// Ends a use started by [acquire].
  void release() {
    if (_users > 0) _users--;
    _maybeDispose();
  }

  void _maybeDispose() {
    if (_disposed || _cached || _users > 0) return;
    _disposed = true;
    image.dispose();
  }
}

/// The key of a parsed image: its cache key and format options.
@immutable
final class _ParsedKey {
  const _ParsedKey(this.cacheKey, this.options);

  final String cacheKey;
  final List<NetImageFormatOptions> options;

  @override
  bool operator ==(Object other) =>
      other is _ParsedKey &&
      other.cacheKey == cacheKey &&
      listEquals(other.options, options);

  @override
  int get hashCode => Object.hash(cacheKey, Object.hashAll(options));
}

/// The parsed images of the registered formats, most recently used last,
/// at most `NetImageFormat.maxCachedImages` of each format, and at most
/// one version of each image and format options. An entry is dropped when
/// its cache entry is replaced, removed or cleared.
abstract final class ParsedImageCache {
  static final _entries = <_ParsedKey, ParsedEntry>{};
  static final _subscriptions = <NetCache, StreamSubscription<CacheChange>>{};

  /// The version of the response of [info], or null when it has none: its
  /// storage time (in milliseconds, which every store keeps) and `ETag`.
  static String? versionOf(CacheInfo info) {
    final storedAt = info.storedAt;
    if (storedAt == null) return null;
    return '${storedAt.millisecondsSinceEpoch}|${info.etag ?? ''}';
  }

  /// The entry of [cacheKey] with [options] in [cache], marking it as
  /// recently used.
  static ParsedEntry? lookup(
    String cacheKey,
    NetCache cache, {
    List<NetImageFormatOptions> options = const [],
  }) {
    final key = _ParsedKey(cacheKey, options);
    final entry = _entries[key];
    if (entry == null || !identical(entry.cache, cache)) return null;
    _entries
      ..remove(key)
      ..[key] = entry;
    return entry;
  }

  /// The entry of [cacheKey] with [options] in [cache] parsed from the same
  /// version as the response of [info], with its metadata updated to
  /// [info].
  static ParsedEntry? lookupVersion(
    String cacheKey,
    NetCache cache,
    CacheInfo info, {
    List<NetImageFormatOptions> options = const [],
  }) {
    final version = versionOf(info);
    if (version == null) return null;
    final entry = lookup(cacheKey, cache, options: options);
    if (entry == null || versionOf(entry.info) != version) return null;
    entry.info = info;
    return entry;
  }

  /// Keeps [image], parsed by [format] with [options] from the response of
  /// [info] for [cacheKey] in [cache], replacing an older version, and
  /// returns its entry with one use started for the caller. A response
  /// without a version is not kept, nor is [image] when [keep] is false,
  /// but it still gets an entry.
  static ParsedEntry add(
    String cacheKey,
    NetImageFormat format,
    ParsedNetImage image,
    CacheInfo info,
    NetCache cache, {
    List<NetImageFormatOptions> options = const [],
    bool keep = true,
  }) {
    final entry = ParsedEntry._(cacheKey, options, format, image, info, cache)
      .._users = 1;
    final limit = math.max(0, format.maxCachedImages);
    if (!keep || versionOf(info) == null || limit == 0) {
      entry._cached = false;
      return entry;
    }
    final key = _ParsedKey(
      cacheKey,
      options.isEmpty ? const [] : List.unmodifiable(options),
    );
    _removeKey(key);
    _entries[key] = entry;
    _subscriptions[cache] ??= cache.updates.listen(
      (change) => _onChange(cache, change),
      onError: (Object _) {},
      onDone: () => _forget(cache),
    );
    final same = [
      for (final MapEntry(:key, :value) in _entries.entries)
        if (value.format == format) key,
    ];
    for (final k in same.take(math.max(0, same.length - limit)).toList()) {
      _removeKey(k);
    }
    return entry;
  }

  static void _onChange(NetCache cache, CacheChange change) {
    final key = change.key;
    if (change.type == CacheChangeType.cleared) {
      final authorizedOnly = change.scope == CacheClearScope.authorized;
      for (final MapEntry(key: k, value: e) in _entries.entries.toList()) {
        if (identical(e.cache, cache) &&
            (!authorizedOnly || e.info.storedWithAuthorization)) {
          _removeKey(k);
        }
      }
      return;
    }
    if (key == null) return;
    final info = change.info;
    for (final MapEntry(key: k, value: entry) in _entries.entries.toList()) {
      if (k.cacheKey != key || !identical(entry.cache, cache)) continue;
      switch (change.type) {
        case CacheChangeType.invalidated || CacheChangeType.evicted:
          _removeKey(k);
        case CacheChangeType.stored ||
            CacheChangeType.updated ||
            CacheChangeType.notModified:
          if (info == null || versionOf(entry.info) != versionOf(info)) {
            _removeKey(k);
          } else {
            // Confirmed by the server: fresh again.
            entry.info = info;
          }
        case CacheChangeType.cleared:
          break;
      }
    }
  }

  /// Removes the entries of [cacheKey], with any format options.
  static void remove(String cacheKey) {
    for (final key in _entries.keys.toList()) {
      if (key.cacheKey == cacheKey) _removeKey(key);
    }
  }

  static void _removeKey(_ParsedKey key) {
    final entry = _entries.remove(key);
    if (entry == null) return;
    entry._cached = false;
    entry._maybeDispose();
    final cache = entry.cache;
    if (!_entries.values.any((e) => identical(e.cache, cache))) {
      unawaited(_subscriptions.remove(cache)?.cancel());
    }
  }

  static void _forget(NetCache cache) {
    _subscriptions.remove(cache);
    for (final MapEntry(:key, :value) in _entries.entries.toList()) {
      if (identical(value.cache, cache)) _removeKey(key);
    }
  }

  /// Removes every entry.
  static void clear() {
    for (final key in _entries.keys.toList()) {
      _removeKey(key);
    }
  }

  /// The number of entries, for tests.
  static int get length => _entries.length;

  /// The cache keys of the kept entries.
  static Set<String> get cacheKeys => {
    for (final key in _entries.keys) key.cacheKey,
  };

  /// Whether an entry of [cacheKey] (with any format options) is kept, for
  /// tests.
  static bool contains(String cacheKey) =>
      _entries.keys.any((key) => key.cacheKey == cacheKey);
}
