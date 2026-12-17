// A store of another process takes the directory (the store works in
// memory from then on) while the store writes its index: its close waits
// for that to end, and what it was appending is not written.
@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';

import 'package:net_cache/io.dart';
import 'package:net_cache/net_cache.dart';
import 'package:test/test.dart';

final _t0 = DateTime.utc(2026);

CacheEntry _entry(String id) => CacheEntry(
  id: id,
  key: 'https://example.com/$id',
  url: Uri.parse('https://example.com/$id'),
  statusCode: 200,
  headers: const {},
  requestTime: _t0,
  responseTime: _t0,
  storedAt: _t0,
  lastAccessedAt: _t0,
  size: 1,
  digest: '0000000000000001',
);

void main() {
  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('net_cache_taken');
  });

  tearDown(() async {
    DiskStore.debugBeforeIndexAppend = null;
    DiskStore.debugBeforeLockRelease = null;
    try {
      await root.delete(recursive: true);
    } on FileSystemException {
      // Already gone.
    }
  });

  Directory dir() => Directory('${root.path}${Platform.pathSeparator}cache');

  String inDir(String name) => '${dir().path}${Platform.pathSeparator}$name';

  DiskStore store() => DiskStore(
    dir(),
    maxBytes: 1 << 20,
    flushDelay: const Duration(hours: 1),
    logLevel: LogLevel.none,
  );

  Future<void> put(DiskStore s, String id) async {
    final writer = await s.openWrite(_entry(id));
    writer.add([1]);
    await writer.commit(_entry(id));
  }

  /// The files under the directory of the store that this process has
  /// open (Linux: from /proc/self/fd). The links are not followed while
  /// they are listed: a file that the process closes meanwhile would make
  /// the listing fail.
  List<String> openFiles() {
    final prefix = dir().resolveSymbolicLinksSync();
    return [
      for (final link in Directory(
        '/proc/self/fd',
      ).listSync(followLinks: false))
        if (_target(link.path) case final target?
            when target.startsWith(prefix))
          target,
    ];
  }

  /// Holds the next append to the index file until the returned function
  /// is called; [reached] completes when the append reaches the hook.
  ({Future<void> reached, void Function() release}) holdAppend() {
    final reached = Completer<void>();
    final gate = Completer<void>();
    DiskStore.debugBeforeIndexAppend = (_) {
      DiskStore.debugBeforeIndexAppend = null;
      reached.complete();
      return gate.future;
    };
    return (reached: reached.future, release: gate.complete);
  }

  test('a close waits for the store to give up the directory, and leaves '
      'no file there open', () async {
    final s = store();
    await put(s, 'a');
    final hold = holdAppend();
    final flushing = s.flush();
    await hold.reached;
    final taking = s.debugTakenByAnotherStore();
    var closed = false;
    final closing = s.close().then((_) => closed = true);
    // A real-time wait: a close that did not wait for the giving up would
    // end after file operations of its own, which take real time (more
    // than the turns of `pumpEventQueue` on a loaded machine). The held
    // append keeps the giving up from ending, so a close that waits does
    // not end however long this waits.
    await Future<void>.delayed(const Duration(milliseconds: 500));
    expect(closed, isFalse, reason: 'the store still gives up its directory');
    hold.release();
    await closing;
    // Where the files that the process has open can be listed.
    if (Platform.isLinux) expect(openFiles(), isEmpty);
    await taking;
    await flushing.then((_) {}, onError: (Object _) {});
  });

  test('an append that was in progress when the store gave up the '
      'directory writes nothing there', () async {
    final s = store();
    await put(s, 'a');
    await s.flush();
    await put(s, 'b');
    final index = File(inDir('index'));
    final hold = holdAppend();
    final flushing = s.flush();
    await hold.reached;
    final length = index.lengthSync();
    final taking = s.debugTakenByAnotherStore();
    hold.release();
    await flushing.then((_) {}, onError: (Object _) {});
    await taking;
    expect(index.lengthSync(), length);
    await s.close();
  });

  test('a failure while the store gives up the directory goes to the '
      'caller that did not wait for it, and a close still ends', () async {
    final s = store();
    await put(s, 'a');
    await s.flush();
    DiskStore.debugBeforeLockRelease = () async {
      DiskStore.debugBeforeLockRelease = null;
      throw const FileSystemException('release failed');
    };
    final errors = <Object>[];
    runZonedGuarded(() {
      unawaited(s.debugTakenByAnotherStore());
    }, (error, _) => errors.add(error));
    await s.close();
    await pumpEventQueue();
    expect(errors, [isA<FileSystemException>()]);
  });
}

String? _target(String path) {
  try {
    return Link(path).targetSync();
  } on FileSystemException {
    return null;
  }
}
