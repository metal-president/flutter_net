import 'package:meta/meta.dart';

import 'cache_control.dart';
import 'cache_entry.dart';
import 'http_date.dart';

/// How a `NetCache` decides how long a stored response stays fresh, that
/// is, how long it is used without asking the server.
///
/// By default the cache follows the server's headers (`Cache-Control`
/// `max-age`, `Expires`). For responses without them it estimates a
/// lifetime (heuristic freshness, RFC 9111 4.2.2). [minimumFreshness] and
/// [ignoreNoCache] override the server and are outside the HTTP
/// specification; use them only for servers you cannot change.
///
/// Freshness is separate from retention: a stale response stays in the
/// store (within the store's limits) and is revalidated with a cheap
/// conditional request, or returned when the network is unreachable.
@immutable
final class FreshnessOptions {
  /// Creates freshness options. The defaults suit API responses.
  const FreshnessOptions({
    this.heuristicFraction = 0.1,
    this.maxHeuristicFreshness = const Duration(hours: 24),
    this.heuristicWithoutLastModified = Duration.zero,
    this.minimumFreshness,
    this.ignoreNoCache = false,
    this.errorCacheDuration = const Duration(minutes: 1),
  }) : assert(
         heuristicFraction >= 0 && heuristicFraction <= 1,
         'heuristicFraction must be between 0 and 1',
       );

  /// Defaults for images and other static files: heuristic freshness of up
  /// to 7 days, with or without `Last-Modified`.
  static const FreshnessOptions images = FreshnessOptions(
    maxHeuristicFreshness: Duration(days: 7),
    heuristicWithoutLastModified: Duration(days: 7),
  );

  /// The fraction of the time since `Last-Modified` that a response without
  /// explicit freshness stays fresh. 0.1 (10 %) by default.
  final double heuristicFraction;

  /// The most heuristic freshness a response with `Last-Modified` gets.
  /// 24 hours by default.
  final Duration maxHeuristicFreshness;

  /// The heuristic freshness of a response with neither explicit freshness
  /// nor `Last-Modified`. Zero by default: such a response is stored and
  /// revalidated (if it has an `ETag`) before each use.
  final Duration heuristicWithoutLastModified;

  /// A lifetime that every storable response gets at least, whatever its
  /// headers say (except `no-store`, and `no-cache` unless [ignoreNoCache]
  /// is set). Null by default. Outside the HTTP specification.
  final Duration? minimumFreshness;

  /// Whether to treat responses with `no-cache` as if the directive were
  /// absent, so that they get a freshness lifetime. False by default.
  /// Outside the HTTP specification. `no-store` is always honored.
  final bool ignoreNoCache;

  /// How long a 404 or 410 response without explicit freshness is
  /// remembered in memory, so that repeated requests for a missing
  /// resource do not reach the server. One minute by default; zero turns
  /// this off.
  final Duration errorCacheDuration;
}

/// Statuses that may be stored without explicit freshness information.
@internal
const heuristicallyCacheable = {
  200,
  203,
  204,
  300,
  301,
  308,
  404,
  405,
  410,
  414,
  501,
};

/// The statuses that get heuristic freshness: the 2xx and 3xx ones of
/// [heuristicallyCacheable].
@internal
const heuristicFreshnessStatuses = {200, 203, 204, 300, 301, 308};

/// Whether a response has explicit freshness information (`s-maxage` counts
/// only for a [shared] cache).
@internal
bool hasExplicitFreshness(
  Map<String, String> headers,
  CacheControl cc, {
  bool shared = false,
}) =>
    cc.maxAge != null ||
    headers.containsKey('expires') ||
    (shared && cc.has('s-maxage'));

/// The freshness of a stored response at a point in time.
@internal
final class Freshness {
  Freshness({
    required this.lifetime,
    required this.currentAge,
    required this.freshUntil,
    required this.heuristic,
    required this.noCache,
    required this.mustRevalidate,
    required this.immutable,
    this.staleWhileRevalidate,
    this.staleIfError,
  });

  /// The freshness lifetime.
  final Duration lifetime;

  /// The current age (RFC 9111 4.2.3).
  final Duration currentAge;

  /// When the response stops being fresh.
  final DateTime freshUntil;

  /// Whether [lifetime] is heuristic.
  final bool heuristic;

  /// Whether the response must be revalidated before each use.
  final bool noCache;

  /// `must-revalidate`.
  final bool mustRevalidate;

  /// `immutable`.
  final bool immutable;

  /// `stale-while-revalidate` of the response.
  final Duration? staleWhileRevalidate;

  /// `stale-if-error` of the response.
  final Duration? staleIfError;

  /// Whether the response may be used without revalidation.
  bool get isFresh => !noCache && lifetime > currentAge;

  /// How long the response has been stale (zero when fresh).
  Duration get staleness {
    final d = currentAge - lifetime;
    return d.isNegative ? Duration.zero : d;
  }

  /// How long the response stays fresh (zero or negative when stale).
  Duration get remaining => lifetime - currentAge;

  /// Whether a stale copy of the response may never be returned.
  bool get forbidsStale => noCache || mustRevalidate;

  /// The end of the `stale-while-revalidate` window (null when the
  /// response may never be returned stale).
  DateTime? get staleWhileRevalidateUntil =>
      staleWhileRevalidate == null || forbidsStale
      ? null
      : freshUntil.add(staleWhileRevalidate!);
}

/// Computes the freshness of [entry] at [now], for a private cache or a
/// [shared] one (RFC 9111: `s-maxage` takes precedence over `max-age` and
/// `Expires` and, like `proxy-revalidate`, forbids serving stale).
@internal
Freshness computeFreshness(
  CacheEntry entry,
  DateTime now,
  FreshnessOptions options, {
  bool shared = false,
}) {
  final headers = entry.headers;
  final cc = CacheControl.parse(headers['cache-control']);
  final responseTime = entry.responseTime;
  final requestTime = entry.requestTime;
  final date = parseHttpDate(headers['date']) ?? responseTime;

  // RFC 9111 4.2.3.
  final ageValue = Duration(seconds: parseDeltaSeconds(headers['age']) ?? 0);
  final apparentAge = _nonNegative(responseTime.difference(date));
  final responseDelay = _nonNegative(responseTime.difference(requestTime));
  final correctedAgeValue = ageValue + responseDelay;
  final correctedInitialAge = apparentAge > correctedAgeValue
      ? apparentAge
      : correctedAgeValue;
  final residentTime = _nonNegative(now.difference(responseTime));
  final currentAge = correctedInitialAge + residentTime;

  var heuristic = false;
  Duration lifetime;
  final sMaxAge = shared ? cc.seconds('s-maxage') : null;
  final maxAge = cc.maxAge;
  if (sMaxAge != null) {
    lifetime = Duration(seconds: sMaxAge);
  } else if (maxAge != null) {
    lifetime = Duration(seconds: maxAge);
  } else if (headers.containsKey('expires')) {
    final expires = parseHttpDate(headers['expires']);
    lifetime = expires == null
        ? Duration.zero
        : _nonNegative(expires.difference(date));
  } else if (heuristicFreshnessStatuses.contains(entry.statusCode)) {
    heuristic = true;
    final lastModified = parseHttpDate(headers['last-modified']);
    if (lastModified != null) {
      final sinceModified = _nonNegative(date.difference(lastModified));
      final estimate = Duration(
        microseconds: (sinceModified.inMicroseconds * options.heuristicFraction)
            .round(),
      );
      lifetime = estimate > options.maxHeuristicFreshness
          ? options.maxHeuristicFreshness
          : estimate;
    } else {
      lifetime = options.heuristicWithoutLastModified;
    }
  } else {
    lifetime = Duration.zero;
  }

  final minimum = options.minimumFreshness;
  if (minimum != null && lifetime < minimum) {
    lifetime = minimum;
    heuristic = false;
  }

  var noCache = cc.noCache && !options.ignoreNoCache;
  var freshUntil = now.add(lifetime - currentAge);
  final override = entry.freshUntilOverride;
  if (override != null) {
    // Set by the caller (NetCache.put): replaces the header-based lifetime.
    lifetime = currentAge + override.difference(now);
    freshUntil = override;
    heuristic = false;
    noCache = false;
  }

  final swr = cc.staleWhileRevalidate;
  final sie = cc.staleIfError;
  return Freshness(
    lifetime: lifetime,
    currentAge: currentAge,
    freshUntil: freshUntil,
    heuristic: heuristic,
    noCache: noCache,
    mustRevalidate:
        cc.mustRevalidate ||
        (shared && (cc.has('proxy-revalidate') || sMaxAge != null)),
    immutable: cc.immutable,
    staleWhileRevalidate: swr == null ? null : Duration(seconds: swr),
    staleIfError: sie == null ? null : Duration(seconds: sie),
  );
}

Duration _nonNegative(Duration d) => d.isNegative ? Duration.zero : d;
