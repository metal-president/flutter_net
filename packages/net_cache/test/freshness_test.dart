import 'package:net_cache/net_cache.dart';
import 'package:net_cache/src/freshness.dart';
import 'package:test/test.dart';

import 'helpers.dart';

final t0 = DateTime.utc(2026, 3, 1, 12);

CacheEntry entry(
  Map<String, String> headers, {
  int status = 200,
  DateTime? requestTime,
  DateTime? responseTime,
}) => CacheEntry(
  id: 'id',
  key: 'k',
  url: uri,
  statusCode: status,
  headers: headers,
  requestTime: requestTime ?? t0,
  responseTime: responseTime ?? t0,
  storedAt: t0,
  lastAccessedAt: t0,
);

Freshness at(
  CacheEntry e,
  Duration later, [
  FreshnessOptions options = const FreshnessOptions(),
]) => computeFreshness(e, t0.add(later), options);

void main() {
  test('max-age wins over Expires', () {
    final e = entry({
      'date': httpDate(t0),
      'cache-control': 'max-age=60',
      'expires': httpDate(t0.add(const Duration(hours: 1))),
    });
    expect(at(e, const Duration(seconds: 59)).isFresh, isTrue);
    expect(at(e, const Duration(seconds: 61)).isFresh, isFalse);
  });

  test('Expires minus Date', () {
    final e = entry({
      'date': httpDate(t0),
      'expires': httpDate(t0.add(const Duration(minutes: 10))),
    });
    expect(at(e, const Duration(minutes: 9)).isFresh, isTrue);
    expect(at(e, const Duration(minutes: 11)).isFresh, isFalse);
    expect(at(e, Duration.zero).heuristic, isFalse);
  });

  test('an invalid Expires means already expired', () {
    for (final value in ['0', '-1', 'garbage']) {
      final e = entry({'date': httpDate(t0), 'expires': value});
      final fr = at(e, Duration.zero);
      expect(fr.isFresh, isFalse, reason: value);
      expect(fr.heuristic, isFalse, reason: value);
    }
  });

  test('max-age=0 is stale at once and not replaced by a default', () {
    final e = entry({
      'date': httpDate(t0),
      'cache-control': 'max-age=0',
      'last-modified': httpDate(t0.subtract(const Duration(days: 300))),
    });
    final fr = at(e, Duration.zero);
    expect(fr.isFresh, isFalse);
    expect(fr.heuristic, isFalse);
  });

  test('heuristic freshness from Last-Modified is 10% and capped', () {
    final e = entry({
      'date': httpDate(t0),
      'last-modified': httpDate(t0.subtract(const Duration(hours: 10))),
    });
    final fr = at(e, Duration.zero);
    expect(fr.heuristic, isTrue);
    expect(fr.lifetime, const Duration(hours: 1));

    final old = entry({
      'date': httpDate(t0),
      'last-modified': httpDate(t0.subtract(const Duration(days: 365))),
    });
    expect(at(old, Duration.zero).lifetime, const Duration(hours: 24));
    expect(
      at(old, Duration.zero, FreshnessOptions.images).lifetime,
      const Duration(days: 7),
    );
  });

  test('heuristic freshness without Last-Modified', () {
    final e = entry({'date': httpDate(t0)});
    expect(at(e, Duration.zero).lifetime, Duration.zero);
    expect(
      at(e, Duration.zero, FreshnessOptions.images).lifetime,
      const Duration(days: 7),
    );
  });

  test('no heuristic freshness for 4xx or other statuses', () {
    for (final status in [404, 410, 500]) {
      final e = entry({'date': httpDate(t0)}, status: status);
      expect(
        at(e, Duration.zero, FreshnessOptions.images).lifetime,
        Duration.zero,
        reason: '$status',
      );
    }
    final explicit = entry({'cache-control': 'max-age=30'}, status: 404);
    expect(at(explicit, Duration.zero).isFresh, isTrue);
  });

  test('current age follows RFC 9111 4.2.3', () {
    // Sent at t0, received 2 s later; the response is 5 s old (Age) and its
    // Date is 3 s before the response time.
    final e = entry(
      {
        'date': httpDate(t0.subtract(const Duration(seconds: 1))),
        'age': '5',
        'cache-control': 'max-age=100',
      },
      requestTime: t0,
      responseTime: t0.add(const Duration(seconds: 2)),
    );
    // apparent_age = 3, corrected_age_value = 5 + 2 = 7 -> initial age 7.
    final fr = computeFreshness(
      e,
      t0.add(const Duration(seconds: 12)),
      const FreshnessOptions(),
    );
    expect(fr.currentAge, const Duration(seconds: 17));
  });

  test('a clock running ahead or behind does not break the computation', () {
    final future = entry({
      'date': httpDate(t0.add(const Duration(days: 2))),
      'cache-control': 'max-age=60',
    });
    final fr = at(future, Duration.zero);
    expect(fr.currentAge, Duration.zero);
    expect(fr.isFresh, isTrue);
    // The device clock moved backwards after the response was stored.
    final back = computeFreshness(
      future,
      t0.subtract(const Duration(hours: 1)),
      const FreshnessOptions(),
    );
    expect(back.currentAge, Duration.zero);
    expect(back.isFresh, isTrue);
    // A Last-Modified after the Date.
    final odd = entry({
      'date': httpDate(t0),
      'last-modified': httpDate(t0.add(const Duration(days: 1))),
    });
    expect(at(odd, Duration.zero).lifetime, Duration.zero);
  });

  test('no-cache requires revalidation unless ignored', () {
    final e = entry({'cache-control': 'no-cache, max-age=600'});
    expect(at(e, Duration.zero).isFresh, isFalse);
    expect(at(e, Duration.zero).noCache, isTrue);
    final ignored = at(
      e,
      Duration.zero,
      const FreshnessOptions(ignoreNoCache: true),
    );
    expect(ignored.isFresh, isTrue);
  });

  test('minimumFreshness raises the lifetime', () {
    final e = entry({'cache-control': 'max-age=10'});
    final fr = at(
      e,
      const Duration(minutes: 5),
      const FreshnessOptions(minimumFreshness: Duration(hours: 1)),
    );
    expect(fr.isFresh, isTrue);
    expect(fr.heuristic, isFalse);
  });

  test('stale-while-revalidate and stale-if-error windows', () {
    final e = entry({
      'date': httpDate(t0),
      'cache-control':
          'max-age=60, stale-while-revalidate=30, stale-if-error=600',
    });
    final fr = at(e, const Duration(seconds: 70));
    expect(fr.staleness, const Duration(seconds: 10));
    expect(fr.staleWhileRevalidate, const Duration(seconds: 30));
    expect(fr.staleIfError, const Duration(seconds: 600));
    expect(fr.staleWhileRevalidateUntil, t0.add(const Duration(seconds: 90)));
  });
}
