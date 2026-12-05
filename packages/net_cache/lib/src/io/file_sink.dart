import 'dart:async';
import 'dart:io';

/// Opens a sink that writes [file], to be closed with [closeFileSink].
///
/// `File.openWrite` starts opening the file at once, and an error of that
/// open (for example because the directory was deleted) is unhandled if it
/// comes before the sink passes its first bytes on. So the sink passes on
/// no bytes at once, which takes the open's result, and its `done` future
/// is listened to: the error is given to [closeFileSink] instead.
IOSink openFileSink(File file, {FileMode mode = FileMode.write}) {
  final sink = file.openWrite(mode: mode)..add(const <int>[]);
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
