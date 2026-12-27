import 'package:meta/meta.dart';

/// Receives the length, in microseconds, of each slice of work that the
/// cache runs in a loop between two returns to the event loop, such as
/// loading the index, evicting entries or listing them. For benchmarks:
/// null, it costs nothing.
@internal
void Function(int microseconds)? debugSliceObserver;

/// The length of a slice of the work of the cache that writes bodies,
/// evicts entries and trims, in microseconds: 500. For tests that need a
/// slice to go on past an operation that they hold.
@internal
int debugSliceMicroseconds = 500;

/// Whether the work that the cache does in slices goes on without
/// returning to the event loop between them. For tests with a fake clock,
/// which runs no timer unless the test elapses time: set through
/// `package:net_cache/testing.dart`, and for the whole isolate.
@internal
bool debugWorkWithoutTimers = false;

/// Reports the slice measured by [watch] to [debugSliceObserver], and
/// returns to the event loop (see [afterEventLoop]). The caller resets
/// [watch] afterwards.
@internal
Future<void> yieldSlice(Stopwatch watch) {
  endSlice(watch);
  return afterEventLoop();
}

/// Returns to the event loop, so that what waits there (a frame, a read
/// of a socket) runs first: completes after a timer of zero duration.
/// With [debugWorkWithoutTimers], it only lets the microtasks run.
@internal
Future<void> afterEventLoop() => debugWorkWithoutTimers
    ? Future<void>.value()
    : Future<void>.delayed(Duration.zero);

/// Reports the last slice of a loop, measured by [watch], to
/// [debugSliceObserver].
@internal
void endSlice(Stopwatch watch) {
  final observer = debugSliceObserver;
  if (observer != null) observer(watch.elapsedMicroseconds);
}
