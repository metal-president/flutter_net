/// An SVG body that cannot be parsed, is too large or is past another limit
/// of this package (see "Limits and errors" in the README), or a compressed
/// body that cannot be decompressed or is not SVG.
class SvgFormatException implements Exception {
  /// Creates an exception with [message].
  const SvgFormatException(this.message);

  /// What is wrong.
  final String message;

  @override
  String toString() => 'SvgFormatException: $message';
}

/// What to do with an SVG that takes too much, at the end of a message.
const convertIt = 'Convert it to PNG or WebP, or simplify it';

/// The same for one that is only refused because it is not trusted.
const convertOrTrustIt =
    '$convertIt. Only if you chose the SVG for your app yourself, and no user '
    'of the app can change it: SvgOptions(trusted: true) lifts this limit';
