import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' show BaseRequest, MediaType;
import 'package:meta/meta.dart';

import 'cache_entry.dart';

/// What the cache keeps of the value of a request header that the `Vary`
/// field of a response names: the SHA-256 of [value] (a normalized value:
/// its list items trimmed, and joined with `, `), as UTF-8, in base64url
/// without padding. The value itself is kept nowhere: with
/// `Vary: Authorization` or `Vary: Cookie`, it is a credential. A request
/// matches a stored response when the hash of its value is the same.
@internal
String varyValueHash(String value) => base64Url
    .encode(sha256.convert(utf8.encode(value)).bytes)
    .replaceAll('=', '');

/// [vary], Vary values as an entry of a version before 0.2.1 kept them
/// (the values themselves), with the hash of each value (see
/// [varyValueHash]) in its place: not of an absent header (null), nor of
/// the mark of a stored response to a POST request
/// ([CacheEntry.postRequest]), which is not a header value.
@internal
Map<String, String?> hashVaryValues(Map<String, String?> vary) => {
  for (final MapEntry(:key, :value) in vary.entries)
    key: value == null || key == CacheEntry.postRequest
        ? value
        : varyValueHash(value),
};

/// The default cache key of [url]: the URL with its scheme and host in
/// lower case, without the default port and the fragment, and with an empty
/// path written as `/`. The query is kept as it is.
@internal
String normalizeUrl(Uri url) {
  final scheme = url.scheme.toLowerCase();
  final host = url.host.toLowerCase();
  final defaultPort = switch (scheme) {
    'http' => 80,
    'https' => 443,
    _ => null,
  };
  final port = url.hasPort && url.port != defaultPort ? url.port : null;
  var path = url.path;
  if (path.isEmpty && (scheme == 'http' || scheme == 'https')) path = '/';
  final buffer = StringBuffer()
    ..write(scheme)
    ..write(':');
  if (url.hasAuthority) {
    buffer.write('//');
    if (url.userInfo.isNotEmpty) buffer.write('${url.userInfo}@');
    buffer.write(host.contains(':') ? '[$host]' : host);
    if (port != null) buffer.write(':$port');
  }
  buffer.write(path);
  if (url.hasQuery) buffer.write('?${url.query}');
  return buffer.toString();
}

final _absoluteHttpUrl = RegExp(r'^https?://', caseSensitive: false);

/// The cache key for [target]: a [Uri] or a [BaseRequest] gives its
/// normalized URL; a [String] that is an absolute `http`/`https` URL is
/// normalized the same way, and any other string is used as it is.
@internal
String keyFor(Object target) {
  switch (target) {
    case final Uri uri:
      return normalizeUrl(uri);
    case final BaseRequest request:
      return normalizeUrl(request.url);
    case final String text:
      return normalizeKey(text);
    default:
      throw ArgumentError.value(
        target,
        'target',
        'must be a String, a Uri or a BaseRequest',
      );
  }
}

/// Normalizes a key given as a string; see [keyFor].
@internal
String normalizeKey(String key) {
  final text = key.trim();
  if (_absoluteHttpUrl.hasMatch(text)) {
    final uri = Uri.tryParse(text);
    if (uri != null) return normalizeUrl(uri);
  }
  return text;
}

/// Parses [url] for a request: trims it and requires an absolute `http` or
/// `https` URL with a host. Returns null otherwise.
@internal
Uri? parseRequestUrl(String? url) {
  if (url == null) return null;
  final uri = Uri.tryParse(url.trim());
  if (uri == null ||
      !(uri.scheme == 'http' || uri.scheme == 'https') ||
      uri.host.isEmpty) {
    return null;
  }
  return uri;
}

/// The identifier of a stored variant: the SHA-256 of the key and the
/// secondary key built from the Vary values.
///
/// [bodyDigest] is for methods whose responses are cached by request body
/// (such as QUERY, once standardized): the SHA-256 of the body, in hex.
/// It makes requests with different bodies separate variants of the same
/// key, so they are still invalidated and removed with their URL. Without
/// it the identifier is unchanged, so entries stored for GET keep their
/// identifiers when the body is added.
@internal
String entryId(
  String key,
  Map<String, String?> varyValues, {
  String? bodyDigest,
}) {
  final names = varyValues.keys.toList()..sort();
  final buffer = StringBuffer(key);
  for (final name in names) {
    buffer
      ..write('\n')
      ..write(name)
      ..write(':')
      ..write(varyValues[name] ?? '\u0000');
  }
  if (bodyDigest != null) {
    // A Vary name cannot contain a space, so this line cannot collide with
    // one of the lines above.
    buffer.write('\nrequest body:$bodyDigest');
  }
  return sha256.convert(utf8.encode(buffer.toString())).toString();
}

const _extensionsByType = {
  'image/jpeg': 'jpg',
  'image/jpg': 'jpg',
  'image/pjpeg': 'jpg',
  'image/png': 'png',
  'image/gif': 'gif',
  'image/webp': 'webp',
  'image/bmp': 'bmp',
  'image/x-ms-bmp': 'bmp',
  'image/svg+xml': 'svg',
  'image/x-icon': 'ico',
  'image/vnd.microsoft.icon': 'ico',
  'image/heic': 'heic',
  'image/heif': 'heif',
  'image/avif': 'avif',
  'image/tiff': 'tiff',
  'video/mp4': 'mp4',
  'video/quicktime': 'mov',
  'video/webm': 'webm',
  'video/x-matroska': 'mkv',
  'video/3gpp': '3gp',
  'video/mp2t': 'ts',
  'audio/mpeg': 'mp3',
  'audio/mp3': 'mp3',
  'audio/mp4': 'm4a',
  'audio/x-m4a': 'm4a',
  'audio/aac': 'aac',
  'audio/ogg': 'ogg',
  'audio/wav': 'wav',
  'audio/x-wav': 'wav',
  'audio/webm': 'weba',
  'audio/flac': 'flac',
  'application/pdf': 'pdf',
  'application/json': 'json',
  'application/xml': 'xml',
  'application/zip': 'zip',
  'application/gzip': 'gz',
  'application/javascript': 'js',
  'application/vnd.apple.mpegurl': 'm3u8',
  'application/x-mpegurl': 'm3u8',
  'application/epub+zip': 'epub',
  'application/wasm': 'wasm',
  'text/plain': 'txt',
  'text/html': 'html',
  'text/css': 'css',
  'text/csv': 'csv',
  'text/xml': 'xml',
  'text/javascript': 'js',
  'text/markdown': 'md',
  'font/woff': 'woff',
  'font/woff2': 'woff2',
  'font/ttf': 'ttf',
  'font/otf': 'otf',
};

final _safeExtension = RegExp(r'^[a-z0-9]{1,10}$');

/// [value] as a file extension without the dot, in lower case, or null
/// when it is not 1 to 10 letters or digits.
@internal
String? plainFileExtension(String? value) {
  if (value == null) return null;
  var ext = value.trim().toLowerCase();
  if (ext.startsWith('.')) ext = ext.substring(1);
  return _safeExtension.hasMatch(ext) ? ext : null;
}

/// The file extension (without the dot) for a response: [preferred] if it is
/// given, else the one for the `Content-Type` [contentType], else the one at
/// the end of the path of [url]. Returns null when none is found. Only
/// short alphanumeric extensions are returned.
@internal
String? fileExtension({String? preferred, String? contentType, Uri? url}) {
  final fromPreferred = plainFileExtension(preferred);
  if (fromPreferred != null) return fromPreferred;
  if (contentType != null) {
    try {
      final type = MediaType.parse(contentType);
      final ext = _extensionsByType['${type.type}/${type.subtype}'];
      if (ext != null) return ext;
    } on FormatException {
      // Fall back to the URL.
    }
  }
  if (url != null) {
    final segments = url.pathSegments;
    final last = segments.isEmpty ? '' : segments.last;
    final dot = last.lastIndexOf('.');
    if (dot > 0 && dot < last.length - 1) {
      return plainFileExtension(last.substring(dot + 1));
    }
  }
  return null;
}
