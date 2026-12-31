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

/// The web worker that parses SVG did not start: the reason is not the SVG. "On
/// the web" in the README tells what to check.
class SvgWorkerException extends SvgFormatException {
  /// Creates an exception with [message].
  const SvgWorkerException(super.message, {this.needsReload = false});

  /// Whether the server has no script for the worker (it answers 404 or 410, or
  /// sends HTML), or that of another version of `net_svg` than this page. After
  /// an update of the app, SVG images show again when the page was loaded again.
  final bool needsReload;

  @override
  String toString() => 'SvgWorkerException: $message';
}

/// What to do with an SVG that takes too much, at the end of a message.
const convertIt = 'Convert it to PNG or WebP, or simplify it';

/// The same for one that is only refused because it is not trusted.
const convertOrTrustIt =
    '$convertIt. Only if you chose the SVG for your app yourself, and no user '
    'of the app can change it: SvgOptions(trusted: true) lifts this limit';
