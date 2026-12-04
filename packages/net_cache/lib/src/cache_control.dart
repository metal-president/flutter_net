import 'package:meta/meta.dart';

/// The largest delta-seconds value a cache must represent (RFC 9111 1.2.2).
const int maxDeltaSeconds = 2147483648;

/// The directives of a `Cache-Control` header field.
///
/// Directive names are case-insensitive and stored in lower case. Values are
/// unquoted. When a directive appears more than once, the first occurrence
/// is kept.
@internal
final class CacheControl {
  CacheControl._(this._directives);

  /// No directives.
  static final CacheControl empty = CacheControl._(const {});

  /// Parses the value of one or more `Cache-Control` field lines joined with
  /// commas. Never throws: malformed parts are skipped.
  factory CacheControl.parse(String? value) {
    if (value == null || value.trim().isEmpty) return empty;
    final directives = <String, String?>{};
    for (final part in _splitList(value)) {
      final eq = part.indexOf('=');
      final String name;
      String? argument;
      if (eq < 0) {
        name = part.trim().toLowerCase();
      } else {
        name = part.substring(0, eq).trim().toLowerCase();
        argument = _unquote(part.substring(eq + 1).trim());
      }
      if (name.isEmpty) continue;
      directives.putIfAbsent(name, () => argument);
    }
    return CacheControl._(directives);
  }

  final Map<String, String?> _directives;

  /// Whether the directive [name] (lower case) is present.
  bool has(String name) => _directives.containsKey(name);

  /// The argument of [name], or null when it is absent or has none.
  String? argument(String name) => _directives[name];

  /// Whether no directive is present.
  bool get isEmpty => _directives.isEmpty;

  /// The delta-seconds argument of [name]: null when the directive is
  /// absent, 0 when its argument is missing or not a number (the safe reading
  /// for freshness), and at most [maxDeltaSeconds].
  int? seconds(String name) {
    if (!_directives.containsKey(name)) return null;
    return parseDeltaSeconds(_directives[name]) ?? 0;
  }

  /// `no-store`.
  bool get noStore => has('no-store');

  /// `no-cache`, with or without a field list. A field list is read as the
  /// unqualified directive, which is the safe reading.
  bool get noCache => has('no-cache');

  /// `must-revalidate`.
  bool get mustRevalidate => has('must-revalidate');

  /// `immutable` (RFC 8246).
  bool get immutable => has('immutable');

  /// `only-if-cached`.
  bool get onlyIfCached => has('only-if-cached');

  /// `max-age`.
  int? get maxAge => seconds('max-age');

  /// `min-fresh`.
  int? get minFresh => seconds('min-fresh');

  /// `stale-while-revalidate` (RFC 5861).
  int? get staleWhileRevalidate => seconds('stale-while-revalidate');

  /// `stale-if-error` (RFC 5861).
  int? get staleIfError => seconds('stale-if-error');

  /// Whether `max-stale` is present.
  bool get hasMaxStale => has('max-stale');

  /// The `max-stale` limit in seconds, or null when the directive has no
  /// argument (any staleness is accepted).
  int? get maxStale {
    final value = _directives['max-stale'];
    if (value == null) return null;
    return parseDeltaSeconds(value) ?? 0;
  }

  @override
  String toString() => _directives.entries
      .map((e) => e.value == null ? e.key : '${e.key}=${e.value}')
      .join(', ');
}

/// Parses a delta-seconds value: a non-negative decimal integer, capped at
/// [maxDeltaSeconds]. Returns null when [value] is not one.
@internal
int? parseDeltaSeconds(String? value) {
  if (value == null) return null;
  final text = value.trim();
  if (text.isEmpty) return null;
  for (var i = 0; i < text.length; i++) {
    final c = text.codeUnitAt(i);
    if (c < 0x30 || c > 0x39) return null;
  }
  if (text.length > 10) return maxDeltaSeconds;
  final parsed = int.parse(text);
  return parsed > maxDeltaSeconds ? maxDeltaSeconds : parsed;
}

/// Splits a comma-separated header list, ignoring commas inside quoted
/// strings.
@internal
List<String> splitHeaderList(String value) => _splitList(value);

List<String> _splitList(String value) {
  final parts = <String>[];
  final buffer = StringBuffer();
  var quoted = false;
  var escaped = false;
  for (var i = 0; i < value.length; i++) {
    final char = value[i];
    if (escaped) {
      buffer.write(char);
      escaped = false;
      continue;
    }
    if (quoted && char == r'\') {
      buffer.write(char);
      escaped = true;
      continue;
    }
    if (char == '"') quoted = !quoted;
    if (char == ',' && !quoted) {
      final part = buffer.toString().trim();
      if (part.isNotEmpty) parts.add(part);
      buffer.clear();
      continue;
    }
    buffer.write(char);
  }
  final last = buffer.toString().trim();
  if (last.isNotEmpty) parts.add(last);
  return parts;
}

String _unquote(String value) {
  if (value.length >= 2 && value.startsWith('"') && value.endsWith('"')) {
    final inner = value.substring(1, value.length - 1);
    return inner.replaceAllMapped(RegExp(r'\\(.)'), (m) => m[1]!);
  }
  return value;
}
