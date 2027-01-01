// A sign-out with a DiskStore whose file operations fail or wait, one
// kind of operation after the other: whichever it is, nothing of the
// user who signed out is returned while the app runs, nothing of it is
// found by an app that is killed right after the call and starts again
// (or onError was told that the sign-out is not complete), and no byte of
// its bodies stays in the directory once the files can be deleted again.
//
// The rules themselves, without failures: sign_out_rules.dart.
@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:net_cache/io.dart';
import 'package:net_cache/net_cache.dart';
import 'package:test/test.dart';

import 'continue_downloads.dart';

const _a = 'Bearer secret-of-A';
const _b = 'Bearer secret-of-B';
const _length = 2000;

/// What a body of the user before has, and no other file.
final _bytesOfA = 'A' * 64;

final _stored = [
  for (var i = 0; i < 3; i++) Uri.parse('https://example.com/$i'),
];
final _part = Uri.parse('https://example.com/part');
final _open = Uri.parse('https://example.com/open');

/// A kind of file operation of the store, as its hooks for tests tell
/// them: [operation] on a file in [where] (a directory of the store, or
/// its index file).
typedef _Kind = ({String operation, String where});

const _deletePartial = (operation: 'delete', where: 'partial');
const _deleteData = (operation: 'delete', where: 'data');
const _deleteHeaders = (operation: 'delete', where: 'headers');
const _appendIndex = (operation: 'append', where: 'index');
const _renameIndex = (operation: 'rename', where: 'index.tmp');
const _syncIndex = (operation: 'sync', where: 'index');
const _syncNewIndex = (operation: 'sync', where: 'index.tmp');
const _writeMark = (operation: 'write', where: 'pending-clear');
const _deleteMark = (operation: 'delete', where: 'pending-clear');

/// A sign-out, and the kinds of file operation that it does with a store
/// that holds responses of authorized requests and the part of one.
final class _SignOut {
  const _SignOut(this.name, this.kinds);

  final String name;
  final List<_Kind> kinds;

  /// Runs it. Returns whether it threw: a `clear` throws what its store
  /// threw when the store cannot be emptied; `clearAuthorized` does not
  /// throw.
  Future<bool> run(NetCache cache) async {
    if (name != 'clear') {
      await cache.clearAuthorized();
      return false;
    }
    try {
      await cache.clear();
      return false;
    } on FileSystemException {
      return true;
    } on NetCacheStoreException {
      return true;
    }
  }
}

const _signOuts = [
  _SignOut('clearAuthorized', [
    _writeMark,
    _deletePartial,
    _deleteData,
    _deleteHeaders,
    _appendIndex,
    _syncIndex,
    _deleteMark,
  ]),
  _SignOut('clear', [
    _writeMark,
    _deleteData,
    _deleteHeaders,
    _deletePartial,
    _syncNewIndex,
    _renameIndex,
    _deleteMark,
  ]),
];

String _nameOf(_Kind kind) => switch (kind) {
  _appendIndex => 'the write to the index file',
  _renameIndex => 'the rename of the new index file',
  _syncIndex => 'the sync of the index file',
  _syncNewIndex => 'the sync of the new index file',
  _writeMark => 'the write of the mark of the removal',
  _deleteMark => 'the delete of the mark of the removal',
  _ => 'the delete in ${kind.where}',
};

/// The tests run without the parts of interrupted downloads, which the cache
/// does not keep, and with them (see [continueDownloads]).
void main() {
  group('without parts of downloads:', () => _tests(parts: false));
  group('with the part of a download:', () => _tests(parts: true));
}

void _tests({required bool parts}) {
  late Directory root;
  late Directory directory;
  late NetCache cache;
  late List<Object> errors;
  late List<http.BaseRequest> requests;
  var copies = 0;

  /// The kinds that fail now.
  var failing = <_Kind>{};

  /// Whether a kind fails once and then works.
  var once = false;

  /// The kind that waits now, until [gate] completes; [reached] completes
  /// when its first operation came.
  _Kind? waiting;
  var gate = Completer<void>();
  var reached = Completer<void>();

  /// Every kind of operation since it was emptied.
  final seen = <_Kind>{};

  /// The last file operations of the store (for the message of a test
  /// that times out).
  final operations = <String>[];

  _Kind kindOf(String operation, String path) {
    final relative = path.substring(directory.path.length);
    final first = relative
        .split(Platform.pathSeparator)
        .firstWhere((part) => part.isNotEmpty, orElse: () => '');
    // The new index file has a name of its own each time.
    final where = first.startsWith('index.') ? 'index.tmp' : first;
    return (operation: operation, where: where);
  }

  Future<void> before(String operation, String path) async {
    if (!path.startsWith(directory.path)) return;
    final kind = kindOf(operation, path);
    seen.add(kind);
    operations.add('$operation ${path.substring(directory.path.length)}');
    if (operations.length > 30) operations.removeAt(0);
    if (waiting == kind) {
      waiting = null;
      reached.complete();
      await gate.future;
    }
    if (failing.contains(kind)) {
      if (once) failing = {...failing}..remove(kind);
      throw FileSystemException('Refused by the test', path);
    }
  }

  NetCache open(Directory directory) {
    var breaks = true;
    final cache = NetCache(
      store: DiskStore(
        directory,
        maxBytes: 16 << 20,
        // The store writes its index when it is asked to.
        flushDelay: const Duration(hours: 1),
        logLevel: LogLevel.none,
        onError: (error, _) => errors.add(error),
      ),
      memoryMaxBytes: 0,
      retry: RetryOptions.none,
      resume: const ResumeOptions(minBytes: 1),
      logLevel: LogLevel.none,
      onError: (error, _) => errors.add(error),
      client: MockClient.streaming((request, _) async {
        requests.add(request);
        final credentials = request.headers['authorization'];
        final letter = credentials == null
            ? 'n'
            : credentials[credentials.length - 1];
        var body = utf8.encode(letter * _length);
        final headers = {
          'cache-control': 'max-age=600',
          'etag': '"v1"',
          'accept-ranges': 'bytes',
        };
        var status = 200;
        if (request.headers['range'] case final range?) {
          final from = int.parse(range.substring(6, range.length - 1));
          headers['content-range'] = 'bytes $from-${_length - 1}/$_length';
          body = body.sublist(from);
          status = 206;
        } else if (request.url == _part && credentials == _a && breaks) {
          breaks = false;
          return http.StreamedResponse(
            () async* {
              yield body.sublist(0, _length ~/ 2);
              throw http.ClientException('Connection reset');
            }(),
            200,
            contentLength: _length,
            headers: headers,
            request: request,
          );
        }
        return http.StreamedResponse(
          Stream.value(body),
          status,
          contentLength: body.length,
          headers: headers,
          request: request,
        );
      }),
    );
    addTearDown(cache.close);
    return cache;
  }

  setUp(() async {
    if (parts) continueDownloads();
    // Resolved, as a DiskStore takes it for the paths of its files (on
    // macOS the temporary directory is behind a link).
    root = Directory(
      Directory.systemTemp
          .createTempSync('net_cache_failures')
          .resolveSymbolicLinksSync(),
    );
    directory = Directory('${root.path}${Platform.pathSeparator}cache');
    errors = [];
    requests = [];
    failing = {};
    once = false;
    waiting = null;
    gate = Completer<void>();
    reached = Completer<void>();
    DiskStore.debugBeforeFileOperation = before;
    DiskStore.debugBeforeIndexAppend = (path) => before('append', path);
    cache = open(directory);
    // What the user before stored: three responses and, with [parts], the
    // part of a fourth; and a response of a request without credentials.
    for (final url in _stored) {
      await cache.get(url, headers: {'authorization': _a});
    }
    await cache.get(_open);
    await expectLater(
      cache.get(_part, headers: {'authorization': _a}),
      throwsA(isA<NetCacheNetworkException>()),
    );
    await cache.flush();
    seen.clear();
    operations.clear();
    // On Windows, the store retries a file operation that the system
    // refuses for a moment (see DiskStore.debugRetryOnNoPlatform): not in
    // the rows, so that a refusal of the test counts at once.
    DiskStore.debugRetryOnNoPlatform = true;
  });

  tearDown(() {
    DiskStore.debugRetryOnNoPlatform = false;
    DiskStore.debugBeforeFileOperation = null;
    DiskStore.debugBeforeIndexAppend = null;
    if (!gate.isCompleted) gate.complete();
    try {
      root.deleteSync(recursive: true);
    } on FileSystemException {
      // Left to the system (a file still open on Windows).
    }
  });

  /// The files of [directory] now (listed again when one of its
  /// directories went while it was listed).
  List<File> filesOf(Directory directory) {
    for (var attempt = 0; ; attempt++) {
      try {
        return directory.existsSync()
            ? directory.listSync(recursive: true).whereType<File>().toList()
            : const [];
      } on PathNotFoundException {
        if (attempt == 3) rethrow;
      }
    }
  }

  /// What [file] holds; none when it was deleted since it was listed.
  List<int> bytesOf(File file) {
    try {
      return file.readAsBytesSync();
    } on PathNotFoundException {
      return const [];
    }
  }

  /// The files of [directory] that hold bytes of a body of the user
  /// before. Not the lock file, which holds none, and which Windows does
  /// not let another handle read while the store holds its lock.
  List<String> holdingA(Directory directory) => [
    for (final file in filesOf(directory))
      if (file.uri.pathSegments.last != 'lock' &&
          latin1.decode(bytesOf(file)).contains(_bytesOfA))
        file.path.substring(directory.path.length),
  ];

  /// A copy of the files of the store as they are now, taken at once,
  /// without its lock file: what an app that is killed now leaves.
  Directory killedNow() {
    final copy = Directory(
      '${root.path}${Platform.pathSeparator}killed${copies++}',
    );
    for (final file in filesOf(directory)) {
      if (file.uri.pathSegments.last == 'lock') continue;
      final target = File(
        '${copy.path}${file.path.substring(directory.path.length)}',
      );
      target.parent.createSync(recursive: true);
      try {
        file.copySync(target.path);
      } on PathNotFoundException {
        // Deleted since it was listed.
      }
    }
    return copy;
  }

  /// What [cache] still has of the user before: what it returns to the
  /// next user, continues for it, or lists.
  Future<List<String>> ofA(NetCache cache) async {
    final found = <String>[];
    // Listed first: a read drops an entry whose files are gone.
    for (final entry in await cache.entries()) {
      if (entry.authorized) found.add('listed: ${entry.url.path}');
    }
    for (final url in [..._stored, _part]) {
      final response = await cache.get(
        url,
        headers: {'authorization': _b},
        policy: CachePolicy.cacheOnly,
      );
      if (response.statusCode != 504) found.add('returned: ${url.path}');
    }
    final sent = requests.length;
    for (final url in [..._stored, _part]) {
      final response = await cache.get(url, headers: {'authorization': _b});
      if (response.body.contains('A')) found.add('in a body: ${url.path}');
    }
    for (final request in requests.skip(sent)) {
      if (request.headers.containsKey('range') ||
          request.headers.containsKey('if-none-match')) {
        found.add('asked on from: ${request.url.path}');
      }
    }
    return found;
  }

  /// Whether onError was told that a sign-out is not complete.
  bool told() => errors.any(
    (error) => error is NetCacheStoreException && error.incompleteClear != null,
  );

  /// Flushes [cache] until no file of [directory] holds bytes of the user
  /// before: fails when some still do after 20 seconds (within the time
  /// limit of a test, so that the failure tells the files). In real time,
  /// with a look every few milliseconds, because the store deletes files
  /// in the background and has nothing that tells when it is done; a slow
  /// machine makes this take longer, not fail.
  Future<void> expectNoBytesOfA(NetCache cache, Directory directory) async {
    final watch = Stopwatch()..start();
    while (true) {
      await cache.flush();
      final left = holdingA(directory);
      if (left.isEmpty) return;
      if (watch.elapsed > const Duration(seconds: 20)) {
        fail('Files with bytes of the user before: $left');
      }
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
  }

  for (final signOut in _signOuts) {
    final kinds = [
      for (final kind in signOut.kinds)
        if (parts || kind != _deletePartial) kind,
    ];

    // Of the operations that the hooks of the store report: not the
    // write of a new index file, nor the directories made again.
    test('${signOut.name} does these kinds of file operation that the '
        'store reports to its hooks, and no other: a new kind needs its '
        'line in the tables of this file', () async {
      await signOut.run(cache);
      expect(seen, kinds.toSet());
      expect(errors, isEmpty);
      expect(await ofA(cache), isEmpty);
    });

    // Each kind alone, the mark with each write of the index, and all of
    // them together.
    final indexWrites = [
      for (final kind in kinds)
        if (kind.where.startsWith('index')) kind,
    ];
    final markAndIndex = [
      for (final kind in indexWrites)
        ('${_nameOf(_writeMark)} and ${_nameOf(kind)}', {_writeMark, kind}),
    ];
    final cells = <(String, Set<_Kind>)>[
      for (final kind in kinds) (_nameOf(kind), {kind}),
      ...markAndIndex,
      ('every file operation', kinds.toSet()),
    ];

    // The mark could not be written, and then the removal could not be
    // written to the index: clearAuthorized tells it once (the mark's
    // failure), not once more for the index, whose failure leaves nothing
    // that the mark would not have removed again. A clear whose new index
    // cannot be written could not empty the store: it throws, and tells
    // that as well (as every clear that fails does).
    for (final (name, refused) in markAndIndex) {
      for (final first in [true, false]) {
        final how = first ? 'fail once' : 'fail each time';
        final told = signOut.name == 'clear' ? 'twice' : 'once';
        test('${signOut.name}, when $name $how: onError is told $told that '
            'the sign-out is not complete', () async {
          failing = refused;
          once = first;
          final threw = await signOut.run(cache);
          failing = {};
          final incomplete = errors.where(
            (error) =>
                error is NetCacheStoreException &&
                error.incompleteClear != null,
          );
          expect(threw, signOut.name == 'clear');
          expect(incomplete, hasLength(signOut.name == 'clear' ? 2 : 1));
        });
      }
    }

    for (final (name, refused) in cells) {
      for (final first in [true, false]) {
        final how = first ? 'fails once' : 'fails each time';

        test('${signOut.name}, when $name $how: nothing of the user before '
            'is returned while the app runs, and no byte of it stays once '
            'the files can be deleted (after a flush, or after a second '
            'call when the first one threw or gave an error)', () async {
          failing = refused;
          once = first;
          final threw = await signOut.run(cache);
          failing = {};
          expect(await ofA(cache), isEmpty);
          // An app that got an error during the call calls it again.
          if (threw || errors.isNotEmpty) await signOut.run(cache);
          await expectNoBytesOfA(cache, directory);
        });

        test('${signOut.name}, when $name $how: when bytes of the user before '
            'stay in the directory after the call, the call threw or onError '
            'was told that the sign-out is not complete', () async {
          failing = refused;
          once = first;
          final threw = await signOut.run(cache);
          failing = {};
          final left = holdingA(directory);
          if (left.isEmpty) return;
          expect(threw || told(), isTrue, reason: 'Not told of $left');
        });

        test(
          '${signOut.name}, when $name $how: an app that is killed right '
          'after the call finds nothing of the user before when it starts '
          'again, or onError was told that the sign-out is not complete',
          () async {
            failing = refused;
            once = first;
            final threw = await signOut.run(cache);
            failing = {};
            final killed = killedNow();
            final toldSoFar = told() || threw;
            final next = open(killed);
            final found = await ofA(next);
            if (found.isNotEmpty) {
              expect(
                toldSoFar,
                isTrue,
                reason: 'Not told of what the next start found: $found',
              );
            } else {
              await expectNoBytesOfA(next, killed);
            }
          },
        );
      }
    }

    for (final kind in kinds) {
      final name = _nameOf(kind);

      Future<Future<bool>> held() async {
        waiting = kind;
        // These rows refuse nothing, and turn the retries on again: on
        // Windows the store then retries a delete or a rename that the
        // system refuses for a moment, as in an app (antivirus software
        // that holds a file just written), so that this does not keep the
        // call from coming to the operation that waits.
        DiskStore.debugRetryOnNoPlatform = false;
        // Also when the test fails before it lets the operation go on:
        // before the cache closes, which would wait for it.
        addTearDown(() {
          if (!gate.isCompleted) gate.complete();
        });
        final signingOut = signOut.run(cache);
        var state = 'still runs';
        unawaited(
          signingOut.then(
            (threw) => state = threw ? 'threw' : 'returned',
            onError: (Object error) => state = 'threw $error',
          ),
        );
        await reached.future.timeout(
          const Duration(seconds: 10),
          onTimeout: () => fail(
            'The call did not come to $name; the call $state; '
            'onError: $errors; store: '
            '${(cache.store as DiskStore).debugState}; last file '
            'operations: ${operations.join(', ')}',
          ),
        );
        return signingOut;
      }

      test('${signOut.name}, while $name waits: the call has not returned; '
          'once it has, nothing of the user before is returned, nor found '
          'by an app that is killed then', () async {
        final signingOut = await held();
        var returned = false;
        unawaited(signingOut.whenComplete(() => returned = true));
        await pumpEventQueue();
        expect(returned, isFalse);
        gate.complete();
        await signingOut;
        final killed = killedNow();
        expect(await ofA(cache), isEmpty);
        expect(await ofA(open(killed)), isEmpty);
        expect(errors, isEmpty);
      });

      test('${signOut.name}, while $name waits, and a flush comes: once '
          'both have returned, nothing of the user before is returned, nor '
          'found by an app that is killed then', () async {
        final signingOut = await held();
        final flushing = cache.flush();
        await pumpEventQueue();
        gate.complete();
        await signingOut;
        await flushing;
        final killed = killedNow();
        expect(await ofA(cache), isEmpty);
        expect(await ofA(open(killed)), isEmpty);
        expect(errors, isEmpty);
      });

      test('${signOut.name}, while $name waits, and a second sign-out '
          'comes: once both have returned, nothing of the user before is '
          'returned, nor found by an app that is killed then', () async {
        final signingOut = await held();
        final second = signOut.run(cache);
        await pumpEventQueue();
        gate.complete();
        await signingOut;
        await second;
        final killed = killedNow();
        expect(await ofA(cache), isEmpty);
        expect(await ofA(open(killed)), isEmpty);
        expect(errors, isEmpty);
      });

      test('${signOut.name}, while $name waits, and the cache is closed: '
          'once the close has returned, the next start finds nothing of '
          'the user before', () async {
        final signingOut = await held();
        final closing = cache.close();
        await pumpEventQueue();
        gate.complete();
        await closing;
        // The sign-out ends, or fails as the cache closed.
        await signingOut.then<void>((_) {}, onError: (Object _) {});
        expect(await ofA(open(killedNow())), isEmpty);
      });
    }
  }
}
