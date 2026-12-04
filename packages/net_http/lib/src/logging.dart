import 'dart:developer' as developer;

import 'package:flutter/foundation.dart' show visibleForTesting;

/// How much `net_http` logs. Each level includes the ones before it. The
/// levels have the same names and meaning as the log levels of
/// `net_cache`.
enum NetHttpLogLevel {
  /// Nothing.
  none,

  /// Failures that lose functionality.
  error,

  /// Unexpected conditions that `net_http` recovered from, such as falling
  /// back to `http.Client()`, and settings that make cache metadata wrong.
  /// The default.
  warning,

  /// Notable events. `net_http` logs none at the moment.
  info,

  /// Every decision. `net_http` logs none at the moment.
  debug,
}

/// One log message of `net_http`. It has the same fields as the log
/// records of `net_cache`.
final class NetHttpLogRecord {
  /// Creates a record.
  const NetHttpLogRecord({
    required this.level,
    required this.message,
    required this.time,
    this.package = 'net_http',
    this.error,
    this.stackTrace,
  });

  /// How important the message is; never [NetHttpLogLevel.none].
  final NetHttpLogLevel level;

  /// The message.
  final String message;

  /// The package that logged it: `net_http`.
  final String package;

  /// When it was logged.
  final DateTime time;

  /// The error the message is about, if any.
  final Object? error;

  /// The stack trace of [error], if any.
  final StackTrace? stackTrace;

  /// The `level` value that [writeToDeveloperLog] uses for [level]: 1000
  /// for errors, 900 for warnings, 800 for info and 500 for debug, as in
  /// every package of `flutter_net`.
  int get developerLevel => switch (level) {
    NetHttpLogLevel.none => 0,
    NetHttpLogLevel.error => 1000,
    NetHttpLogLevel.warning => 900,
    NetHttpLogLevel.info => 800,
    NetHttpLogLevel.debug => 500,
  };

  /// Writes this record with `dart:developer` `log`, named after
  /// [package]. This is what happens to a message when [NetHttpLog.onLog]
  /// is null.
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

/// Receives the log messages of `net_http`. It has the same shape as the
/// log handler of `net_cache`.
typedef NetHttpLogHandler = void Function(NetHttpLogRecord record);

/// The log settings of `net_http`.
///
/// `net_http` does not depend on `net_cache`, so it has settings of its
/// own, in the same form. They are static and apply to the isolate that
/// sets them (each isolate has its own static variables); set them before
/// creating clients, for example in `main`:
///
/// ```dart
/// NetHttpLog.level = NetHttpLogLevel.error;
/// NetHttpLog.onLog = (record) => print(record);
/// ```
abstract final class NetHttpLog {
  /// The most detailed level that is logged ([NetHttpLogLevel.warning]).
  static NetHttpLogLevel level = NetHttpLogLevel.warning;

  /// Receives the messages, or null for `dart:developer` `log`.
  static NetHttpLogHandler? onLog;

  /// Restores the default settings.
  @visibleForTesting
  static void reset() {
    level = NetHttpLogLevel.warning;
    onLog = null;
  }
}

/// Logs [message] at [messageLevel] with the settings of [NetHttpLog].
void log(
  NetHttpLogLevel messageLevel,
  String message, {
  Object? error,
  StackTrace? stackTrace,
}) {
  if (messageLevel == NetHttpLogLevel.none ||
      messageLevel.index > NetHttpLog.level.index) {
    return;
  }
  final record = NetHttpLogRecord(
    level: messageLevel,
    message: message,
    time: DateTime.now(),
    error: error,
    stackTrace: stackTrace,
  );
  final handler = NetHttpLog.onLog;
  if (handler != null) {
    handler(record);
  } else {
    record.writeToDeveloperLog();
  }
}
