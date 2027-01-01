import 'package:meta/meta.dart';

/// How an interrupted download continues where it stopped (see
/// `NetCache.resume`).
///
/// Has no effect in this version, whatever the values: a download that is
/// interrupted (the connection drops, it times out, or it is cancelled)
/// starts from the beginning at the next request, and nothing that arrived
/// is kept. A `DiskStore` deletes the parts that an earlier version kept
/// when it opens; `NetCache.trim`, which also runs by itself, removes those
/// of any other store.
@immutable
final class ResumeOptions {
  /// Creates resume options, which have no effect in this version.
  const ResumeOptions({
    this.minBytes = 512 * 1024,
    this.maxAge = const Duration(hours: 24),
  }) : assert(minBytes >= 0, 'minBytes must not be negative');

  /// Interrupted downloads start from the beginning, as they do in this
  /// version with any other options.
  static const ResumeOptions none = ResumeOptions._none();

  const ResumeOptions._none() : minBytes = -1, maxAge = Duration.zero;

  /// The fewest received bytes to keep (512 KB). Has no effect in this
  /// version.
  final int minBytes;

  /// How long to keep them after the last ones arrived (24 hours). Has no
  /// effect in this version.
  final Duration maxAge;

  /// Whether this is not [none]. In this version, no download is continued
  /// when it is true either.
  bool get enabled => minBytes >= 0;
}
