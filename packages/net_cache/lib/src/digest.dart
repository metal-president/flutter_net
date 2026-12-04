import 'cache_entry.dart';

final _digestPattern = RegExp(r'^[0-9a-f]{16}$');

/// Whether [digest] has the form of [CacheEntry.digest]: 16 lower-case hex
/// digits.
bool isEntryDigest(String digest) => _digestPattern.hasMatch(digest);

/// Throws an [ArgumentError] when the digest of [entry] does not have the
/// form of [CacheEntry.digest], so that every store accepts the same
/// entries.
void checkEntryDigest(CacheEntry entry) {
  final digest = entry.digest;
  if (digest != null && !isEntryDigest(digest)) {
    throw ArgumentError.value(
      digest,
      'entry.digest',
      'must be 16 lower-case hex digits',
    );
  }
}
