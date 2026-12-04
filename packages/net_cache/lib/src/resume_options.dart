import 'package:meta/meta.dart';

/// How an interrupted download continues where it stopped (see
/// `NetCache.resume`).
///
/// When a download that the cache stores is interrupted (the connection
/// drops, it times out, or it is cancelled) after at least [minBytes], the
/// received bytes are kept as a partial body, if the response allows it: a
/// 200 with `Accept-Ranges: bytes`, a `Content-Length`, a strong validator
/// (an `ETag` that is not weak, or a `Last-Modified` at least one second
/// before the `Date`) and no `Content-Encoding`. The next request for the
/// same key asks for the rest with `Range` and `If-Range`, and the caller
/// gets the whole body as a 200.
///
/// A partial body is never returned as a response. It counts toward the
/// store's size, is removed by eviction before used entries, and is
/// removed [maxAge] after the last bytes were received. Only stores that
/// keep partial bodies (such as `DiskStore`; see
/// `CacheStore.keepsPartialBodies`) do this.
@immutable
final class ResumeOptions {
  /// Creates resume options.
  const ResumeOptions({
    this.minBytes = 512 * 1024,
    this.maxAge = const Duration(hours: 24),
  }) : assert(minBytes >= 0, 'minBytes must not be negative');

  /// Interrupted downloads start again from the beginning.
  static const ResumeOptions none = ResumeOptions._none();

  const ResumeOptions._none() : minBytes = -1, maxAge = Duration.zero;

  /// The fewest received bytes that are kept (512 KB).
  final int minBytes;

  /// How long a partial body is kept after its last bytes arrived (24
  /// hours).
  final Duration maxAge;

  /// Whether interrupted downloads are continued.
  bool get enabled => minBytes >= 0;
}
