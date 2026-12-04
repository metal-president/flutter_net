import 'dart:async';
import 'dart:io';

/// Opens a sink that writes [file], to be closed with [closeFileSink].
///
/// Its `done` future is listened to at once: when the file fails to open
/// (for example because its directory was deleted), `done` completes with
/// the error before the sink is closed, and [closeFileSink] throws it.
IOSink openFileSink(File file, {FileMode mode = FileMode.write}) {
  final sink = file.openWrite(mode: mode);
  unawaited(sink.done.then<void>((_) {}, onError: (Object _) {}));
  return sink;
}

/// Closes [sink], which writes a file, after the bytes added to it are
/// written.
///
/// Never `flush` first: the `flush` of such a sink never completes once
/// its file failed to open, while `close` completes with the error, and
/// can be called again.
Future<void> closeFileSink(IOSink sink) => sink.close();
