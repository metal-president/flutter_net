import 'dart:async';

import 'package:net_image/net_image.dart' show ParsedNetImage;

/// An SVG that is parsed for `net_image`: a future that knows when its image
/// [isTaken].
///
/// `net_image` 0.2 keeps parsed images that are not shown. It asks the format
/// how many right when it takes a new one, and disposes the others. That is
/// the only time when the format can make it dispose more of them.
class SvgParsing implements Future<ParsedNetImage> {
  /// Has the result of the future.
  SvgParsing(this._future);

  final Future<ParsedNetImage> _future;

  /// Whether an image is given to who waited for it, right now.
  static bool get isTaken => _isTaken;
  static var _isTaken = false;

  @override
  Future<R> then<R>(
    FutureOr<R> Function(ParsedNetImage image) onValue, {
    Function? onError,
  }) => _future.then((image) {
    final before = _isTaken;
    _isTaken = true;
    try {
      return onValue(image);
    } finally {
      _isTaken = before;
    }
  }, onError: onError);

  @override
  Future<ParsedNetImage> catchError(
    Function onError, {
    bool Function(Object error)? test,
  }) => _future.catchError(onError, test: test);

  @override
  Future<ParsedNetImage> whenComplete(FutureOr<void> Function() action) =>
      _future.whenComplete(action);

  @override
  Future<ParsedNetImage> timeout(
    Duration timeLimit, {
    FutureOr<ParsedNetImage> Function()? onTimeout,
  }) => _future.timeout(timeLimit, onTimeout: onTimeout);

  @override
  Stream<ParsedNetImage> asStream() => _future.asStream();
}
