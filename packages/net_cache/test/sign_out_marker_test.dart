// A sign-out whose removal a DiskStore could not write (its index, or the
// deletes of the parts of interrupted downloads): the store keeps a mark
// in its directory until it is written, and an app that is killed before
// that removes the scope of the sign-out again when it starts.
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

/// Why a test that makes the owner file unreadable does not run: a store
/// on Windows does not read that file (its lock file cannot be deleted
/// while it is open, so the directory stays its own).
final _ownerUnread = Platform.isWindows
    ? 'A store on Windows does not read its owner file'
    : null;

const _a = 'Bearer secret-of-A';
const _b = 'Bearer secret-of-B';
const _length = 2000;
final _stored = [
  for (var i = 0; i < 3; i++) Uri.parse('https://example.com/$i'),
];
final _part = Uri.parse('https://example.com/part');
final _public = Uri.parse('https://example.com/public');

/// The tests run without the parts of interrupted downloads, which the cache
/// does not keep, and with them (see [continueDownloads]).
void main() {
  group('without parts of downloads:', () => _tests(parts: false));
  group('with the part of a download:', () => _tests(parts: true));
}

void _tests({required bool parts}) {
  late Directory root;
  late Directory directory;
  late List<Object> errors;
  late List<http.BaseRequest> requests;
  // What the hook of the store refuses.
  var appendRefused = false;
  var renameRefused = false;
  var dataRefused = false;
  var partRefused = false;
  var markRefused = false;
  var copies = 0;

  NetCache open(
    Directory directory, {
    bool wrapped = false,
    bool passesClearsDone = false,
  }) {
    var breaks = true;
    final disk = DiskStore(
      directory,
      maxBytes: 16 << 20,
      flushDelay: const Duration(hours: 1),
      logLevel: LogLevel.none,
      onError: (error, _) => errors.add(error),
    );
    final cache = NetCache(
      store: wrapped
          ? _Wrapping(disk, passesClearsDone: passesClearsDone)
          : disk,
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

  String path(String name) => '${directory.path}${Platform.pathSeparator}$name';
  File mark([Directory? of]) =>
      File('${(of ?? directory).path}${Platform.pathSeparator}pending-clear');

  /// The directory ([from], or the one of the cache) as an app that is
  /// killed now leaves it.
  Directory killedNow([Directory? from]) {
    final of = from ?? directory;
    final copy = Directory(
      '${root.path}${Platform.pathSeparator}killed${copies++}',
    );
    for (final file in of.listSync(recursive: true).whereType<File>()) {
      if (file.uri.pathSegments.last == 'lock') continue;
      final target = File('${copy.path}${file.path.substring(of.path.length)}');
      target.parent.createSync(recursive: true);
      file.copySync(target.path);
    }
    return copy;
  }

  bool told() => errors.any(
    (e) => e is NetCacheStoreException && e.incompleteClear != null,
  );

  /// What a cache finds of the user before: listed, returned without the
  /// network, in a body, or continued.
  Future<List<String>> ofA(NetCache cache) async {
    final found = <String>[];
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

  /// Whether [cache] has the public response, without the network.
  Future<bool> hasPublic(NetCache cache) async =>
      (await cache.get(_public, policy: CachePolicy.cacheOnly)).statusCode ==
      200;

  late NetCache cache;

  setUp(() async {
    if (parts) continueDownloads();
    // Resolved, as a DiskStore takes it for the paths of its files (on
    // macOS the temporary directory is behind a link).
    root = Directory(
      Directory.systemTemp
          .createTempSync('net_cache_marker')
          .resolveSymbolicLinksSync(),
    );
    directory = Directory('${root.path}${Platform.pathSeparator}cache');
    errors = [];
    requests = [];
    appendRefused = false;
    renameRefused = false;
    dataRefused = false;
    partRefused = false;
    markRefused = false;
    DiskStore.debugRetryOnNoPlatform = true;
    Future<void> before(String operation, String filePath) async {
      if (!filePath.startsWith(directory.path)) return;
      final relative = filePath.substring(directory.path.length + 1);
      final first = relative.split(Platform.pathSeparator).first;
      final refuse = switch (operation) {
        'append' => appendRefused && first == 'index',
        'rename' => renameRefused && first.startsWith('index.'),
        'delete' =>
          (dataRefused && first == 'data') ||
              (partRefused && first == 'partial'),
        'write' => markRefused && first == 'pending-clear',
        _ => false,
      };
      if (refuse) throw FileSystemException('Refused by the test', filePath);
    }

    DiskStore.debugBeforeFileOperation = before;
    DiskStore.debugBeforeIndexAppend = (path) => before('append', path);
    cache = open(directory);
    for (final url in _stored) {
      await cache.get(url, headers: {'authorization': _a});
    }
    await cache.get(_public);
    await expectLater(
      cache.get(_part, headers: {'authorization': _a}),
      throwsA(isA<NetCacheNetworkException>()),
    );
    await cache.flush();
    expect(await cache.store.partialBodies(), hasLength(parts ? 1 : 0));
  });

  tearDown(() {
    DiskStore.debugRetryOnNoPlatform = false;
    DiskStore.debugBeforeFileOperation = null;
    DiskStore.debugBeforeIndexAppend = null;
    try {
      root.deleteSync(recursive: true);
    } on FileSystemException {
      // Left.
    }
  });

  /// The directory of the last [nextStart].
  late Directory killed;

  /// Opens the directory that an app killed now leaves, with no failure.
  NetCache nextStart() {
    killed = killedNow();
    appendRefused = false;
    renameRefused = false;
    dataRefused = false;
    partRefused = false;
    markRefused = false;
    final next = open(killed);
    addTearDown(next.close);
    return next;
  }

  test('a clearAuthorized that works leaves no mark', () async {
    await cache.clearAuthorized();
    expect(errors, isEmpty);
    expect(mark().existsSync(), isFalse);
    final next = nextStart();
    expect(await ofA(next), isEmpty);
    expect(await hasPublic(next), isTrue);
  });

  test('a clearAuthorized whose index cannot be written, and an app that '
      'is killed right after it: the next start finds nothing of the user '
      'before, keeps the other responses, and the mark is gone', () async {
    appendRefused = true;
    renameRefused = true;
    await cache.clearAuthorized();
    expect(mark().existsSync(), isTrue);
    final next = nextStart();
    // The start writes the removal before anything reads the store: an app
    // that is killed right after it opened finds nothing either at the
    // start after.
    await next.entries();
    final again = open(killedNow(killed));
    addTearDown(again.close);
    expect(await ofA(again), isEmpty);
    expect(await hasPublic(again), isTrue);
    expect(await ofA(next), isEmpty);
    expect(await hasPublic(next), isTrue);
    await next.flush();
    expect(mark(killed).existsSync(), isFalse);
  });

  test('the same, when the bodies cannot be deleted either', () async {
    appendRefused = true;
    renameRefused = true;
    dataRefused = true;
    await cache.clearAuthorized();
    final next = nextStart();
    expect(await ofA(next), isEmpty);
    expect(await hasPublic(next), isTrue);
  });

  test('a clear whose new index cannot be put in place, and an app that is '
      'killed right after it: the next start finds nothing', () async {
    renameRefused = true;
    await expectLater(cache.clear(), throwsA(anything));
    expect(mark().existsSync(), isTrue);
    final next = nextStart();
    expect(await ofA(next), isEmpty);
    expect(await hasPublic(next), isFalse);
  });

  test('a clear that cannot tell whose the directory is removes nothing of '
      'what is not authorized: the mark stays after a flush, and the next '
      'start finds nothing', () async {
    await IOOverrides.runZoned(
      () async {
        await expectLater(cache.clear(), throwsA(anything));
      },
      createFile: (path) {
        final file = Zone.root.run(() => File(path));
        if (!path.endsWith('${Platform.pathSeparator}owner')) return file;
        return _OwnerUnreadable(file);
      },
    );
    // What is not authorized is still there in this run.
    expect(await hasPublic(cache), isTrue);
    await cache.flush();
    expect(mark().existsSync(), isTrue);
    final next = nextStart();
    expect(await ofA(next), isEmpty);
    expect(await hasPublic(next), isFalse);
  }, skip: _ownerUnread);

  test('a clearAuthorized whose flush cannot tell whose the directory is '
      '(the owner file cannot be read): the mark stays, and an app killed '
      'then finds nothing of the user before at its next start', () async {
    await IOOverrides.runZoned(
      () async {
        await cache.clearAuthorized();
      },
      createFile: (path) {
        final file = Zone.root.run(() => File(path));
        if (!path.endsWith('${Platform.pathSeparator}owner')) return file;
        return _OwnerUnreadable(file);
      },
    );
    expect(mark().existsSync(), isTrue);
    final next = nextStart();
    expect(await ofA(next), isEmpty);
    expect(await hasPublic(next), isTrue);
  }, skip: _ownerUnread);

  test('a clearAuthorized after a clear that failed keeps the mark of '
      'all: the next start finds nothing', () async {
    renameRefused = true;
    await expectLater(cache.clear(), throwsA(anything));
    // Nor is the index written at the sign-out: on disk, it still holds
    // every response.
    appendRefused = true;
    await cache.clearAuthorized();
    final next = nextStart();
    // The clear deleted the bodies before it failed: the index from
    // before still lists the public response.
    expect(await next.entries(), isEmpty);
    expect(await ofA(next), isEmpty);
    expect(await hasPublic(next), isFalse);
  });

  test('a clearAuthorized whose index cannot be written, and a close once '
      'it can: the mark goes at the close, and the next start keeps what '
      'the next user stored', () async {
    appendRefused = true;
    renameRefused = true;
    await cache.clearAuthorized();
    expect(mark().existsSync(), isTrue);
    appendRefused = false;
    renameRefused = false;
    await cache.get(_stored.first, headers: {'authorization': _b});
    await cache.close();
    expect(mark().existsSync(), isFalse);
    final next = open(directory);
    final response = await next.get(
      _stored.first,
      headers: {'authorization': _b},
      policy: CachePolicy.cacheOnly,
    );
    expect(response.statusCode, 200);
    expect(response.body, 'B' * _length);
  });

  test('a mark that cannot be written is told, and the call removes all '
      'the same', () async {
    markRefused = true;
    await cache.clearAuthorized();
    expect(told(), isTrue);
    expect(mark().existsSync(), isFalse);
    expect(await ofA(cache), isEmpty);
  });

  if (parts) {
    test('a part that cannot be deleted: told, the mark stays, and an app '
        'killed then does not continue the part at its next start, which '
        'deletes it', () async {
      partRefused = true;
      await cache.clearAuthorized();
      expect(told(), isTrue);
      expect(mark().existsSync(), isTrue);
      final next = nextStart();
      // Before anything else: the files of the part are gone once the store
      // opened.
      expect(await next.store.partialBodies(), isEmpty);
      expect(
        Directory('${killed.path}${Platform.pathSeparator}partial').listSync(),
        isEmpty,
      );
      expect(await ofA(next), isEmpty);
      await next.flush();
      expect(mark(killed).existsSync(), isFalse);
    });

    test(
      'a part that a remove before could not delete, and a sign-out that '
      'cannot delete it either: told, the mark stays after a flush, and an '
      'app killed then does not continue the part at its next start',
      () async {
        partRefused = true;
        await cache.remove(_part);
        errors.clear();
        await cache.clearAuthorized();
        expect(told(), isTrue);
        await cache.flush();
        expect(mark().existsSync(), isTrue);
        final next = nextStart();
        expect(await next.store.partialBodies(), isEmpty);
        expect(await ofA(next), isEmpty);
      },
    );

    test('a part that cannot be deleted at the sign-out and can be at the '
        'close: the mark goes, and the next start keeps what the next user '
        'stored', () async {
      partRefused = true;
      await cache.clearAuthorized();
      expect(told(), isTrue);
      partRefused = false;
      await cache.get(_stored.first, headers: {'authorization': _b});
      await cache.close();
      expect(mark().existsSync(), isFalse);
      final next = open(directory);
      final response = await next.get(
        _stored.first,
        headers: {'authorization': _b},
        policy: CachePolicy.cacheOnly,
      );
      expect(response.statusCode, 200);
      expect(response.body, 'B' * _length);
    });
  }

  test('behind a store of your own that passes beforeClear and clearsDone '
      'on, the mark goes once the removal is written', () async {
    await cache.close();
    final wrapping = open(directory, wrapped: true, passesClearsDone: true);
    await wrapping.clearAuthorized();
    expect(errors, isEmpty);
    expect(mark().existsSync(), isFalse);
    await wrapping.get(_stored.first, headers: {'authorization': _b});
    await wrapping.close();
    final next = open(directory);
    final response = await next.get(
      _stored.first,
      headers: {'authorization': _b},
      policy: CachePolicy.cacheOnly,
    );
    expect(response.statusCode, 200);
    expect(response.body, 'B' * _length);
  });

  test('behind a store of your own that passes beforeClear on and not '
      'clearsDone, the mark stays until the next start, which removes that '
      'scope again and deletes it', () async {
    await cache.close();
    final wrapping = open(directory, wrapped: true);
    await wrapping.clearAuthorized();
    expect(errors, isEmpty);
    await wrapping.get(_stored.first, headers: {'authorization': _b});
    await wrapping.close();
    expect(mark().existsSync(), isTrue);
    final next = open(directory);
    final response = await next.get(
      _stored.first,
      headers: {'authorization': _b},
      policy: CachePolicy.cacheOnly,
    );
    expect(response.statusCode, 504);
    expect(await hasPublic(next), isTrue);
    expect(mark().existsSync(), isFalse);
  });

  test('a mark whose scope cannot be read clears everything at the next '
      'start', () async {
    await cache.close();
    mark().writeAsStringSync('not a scope');
    final next = open(directory);
    expect(await ofA(next), isEmpty);
    expect(await hasPublic(next), isFalse);
    await next.flush();
    expect(mark().existsSync(), isFalse);
    // The files of the lock stay the store's.
    expect(File(path('lock')).existsSync(), isTrue);
    expect(File(path('owner')).existsSync(), isTrue);
  });
}

/// A store of your own that passes everything on to a [DiskStore],
/// [beforeClear] included, and [clearsDone] when [passesClearsDone] is
/// set.
final class _Wrapping extends CacheStore {
  _Wrapping(this.inner, {required this.passesClearsDone});

  final DiskStore inner;
  final bool passesClearsDone;

  @override
  Future<void> clearsDone() async {
    if (passesClearsDone) await inner.clearsDone();
  }

  @override
  int get maxBytes => inner.maxBytes;

  @override
  int? get maxEntries => inner.maxEntries;

  @override
  Duration? get maxUnusedAge => inner.maxUnusedAge;

  @override
  Future<List<CacheEntry>> variants(String key) => inner.variants(key);

  @override
  Future<CacheEntry?> get(String id) => inner.get(id);

  @override
  Future<List<CacheEntry>> entries() => inner.entries();

  @override
  Future<List<String>> findIds(bool Function(EntrySummary entry) test) =>
      inner.findIds(test);

  @override
  Future<StoredResponse?> openRead(CacheEntry entry) => inner.openRead(entry);

  @override
  Future<CacheWriter> openWrite(CacheEntry entry) => inner.openWrite(entry);

  @override
  Future<void> update(CacheEntry entry) => inner.update(entry);

  @override
  Future<void> touch(String id, DateTime time) => inner.touch(id, time);

  @override
  Future<void> remove(String id) => inner.remove(id);

  @override
  Future<void> clear() => inner.clear();

  @override
  Future<void> beforeClear(CacheClearScope scope) => inner.beforeClear(scope);

  @override
  Future<int> totalBytes() => inner.totalBytes();

  @override
  Future<void> flush() => inner.flush();

  @override
  Future<void> close() => inner.close();
}

/// An owner file that cannot be read.
final class _OwnerUnreadable implements File {
  _OwnerUnreadable(this._file);

  final File _file;

  @override
  String get path => _file.path;

  @override
  Uri get uri => _file.uri;

  @override
  Future<String> readAsString({Encoding encoding = utf8}) async =>
      throw FileSystemException('Refused by the test', path);

  @override
  Object? noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('${invocation.memberName} in this test');
}
