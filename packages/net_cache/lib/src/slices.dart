import 'package:meta/meta.dart';

/// Receives the length, in microseconds, of each slice of work that the
/// cache runs in a loop between two returns to the event loop, such as
/// loading the index, evicting entries or listing them. For benchmarks:
/// null, it costs nothing.
@internal
void Function(int microseconds)? debugSliceObserver;

/// Reports the slice measured by [watch] to [debugSliceObserver], and
/// returns to the event loop. The caller resets [watch] afterwards.
@internal
Future<void> yieldSlice(Stopwatch watch) {
  endSlice(watch);
  return Future<void>.delayed(Duration.zero);
}

/// Reports the last slice of a loop, measured by [watch], to
/// [debugSliceObserver].
@internal
void endSlice(Stopwatch watch) {
  final observer = debugSliceObserver;
  if (observer != null) observer(watch.elapsedMicroseconds);
}
