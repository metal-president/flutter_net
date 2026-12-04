import 'dart:developer' as developer;

/// How much a cache logs. Each level includes the ones before it.
enum LogLevel {
  /// Nothing.
  none,

  /// Failures that lose data or functionality, such as an unusable store.
  error,

  /// Unexpected conditions that the cache recovered from, such as a write
  /// that failed. The default. Expected network errors are not logged at
  /// this level.
  warning,

  /// Notable events, such as stale responses returned while offline.
  info,

  /// Every cache decision.
  debug,
}

/// One log message of `net_cache`, or of a package that uses its log
/// settings, such as `net_image`.
final class NetLogRecord {
  /// Creates a record.
  const NetLogRecord({
    required this.level,
    required this.message,
    required this.package,
    required this.time,
    this.error,
    this.stackTrace,
  });

  /// How important the message is; never [LogLevel.none].
  final LogLevel level;

  /// The message.
  final String message;

  /// The package that logged it, such as `net_cache` or `net_image`.
  final String package;

  /// When it was logged.
  final DateTime time;

  /// The error the message is about, if any.
  final Object? error;

  /// The stack trace of [error], if any.
  final StackTrace? stackTrace;

  /// The `level` value that [writeToDeveloperLog] uses for [level]: 1000
  /// for errors, 900 for warnings, 800 for info and 500 for debug.
  int get developerLevel => switch (level) {
    LogLevel.none => 0,
    LogLevel.error => 1000,
    LogLevel.warning => 900,
    LogLevel.info => 800,
    LogLevel.debug => 500,
  };

  /// Writes this record with `dart:developer` `log`, named after
  /// [package]. This is what happens to a message when no log handler is
  /// set.
  void writeToDeveloperLog() {
    developer.log(
      message,
      name: package,
      time: time,
      level: developerLevel,
      error: error,
      stackTrace: stackTrace,
    );
  }

  @override
  String toString() =>
      '[${level.name}] $package: $message'
      '${error == null ? '' : ' ($error)'}';
}

/// Receives log messages.
typedef LogHandler = void Function(NetLogRecord record);

/// Sends a message at [level] from [package] to [handler], or to
/// `dart:developer` when [handler] is null, if [level] is enabled by
/// [enabled].
void logMessage({
  required LogLevel enabled,
  required LogHandler? handler,
  required String package,
  required LogLevel level,
  required String message,
  required DateTime time,
  Object? error,
  StackTrace? stackTrace,
}) {
  if (level == LogLevel.none || level.index > enabled.index) return;
  final record = NetLogRecord(
    level: level,
    message: message,
    package: package,
    time: time,
    error: error,
    stackTrace: stackTrace,
  );
  if (handler != null) {
    handler(record);
  } else {
    record.writeToDeveloperLog();
  }
}
