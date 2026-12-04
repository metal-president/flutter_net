/// An SVG body that cannot be parsed: too large, or a compressed body that
/// cannot be decompressed or is not SVG.
class SvgFormatException implements Exception {
  /// Creates an exception with [message].
  const SvgFormatException(this.message);

  /// What is wrong.
  final String message;

  @override
  String toString() => 'SvgFormatException: $message';
}
