/// A clock whose time only changes when told to. Pass [now] as the
/// `clock` of a `NetCache`.
class FakeClock {
  /// Creates a clock that shows [initial] (by default 1 January 2026 UTC).
  FakeClock([DateTime? initial])
    : _now = (initial ?? DateTime.utc(2026)).toUtc();

  DateTime _now;

  /// The current time.
  DateTime now() => _now;

  /// Moves the clock forward by [duration].
  void advance(Duration duration) => _now = _now.add(duration);

  /// Sets the clock to [time].
  void set(DateTime time) => _now = time.toUtc();
}
