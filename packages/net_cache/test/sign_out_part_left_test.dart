// The part of an interrupted download of an authorized request, whose
// files cannot be deleted: a sign-out tells it as long as the files are
// left, or an app that is killed then does not continue it for the next
// user. Also when the part was removed before the sign-out (by a
// `remove`, a clear, a response that took its place, or to make room).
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

const _a = 'Bearer secret-of-A';
const _b = 'Bearer secret-of-B';
const _length = 2000;
final _part = Uri.parse('https://example.com/part');

void main() {
  late Directory root;
  late Directory directory;
  late List<Object> errors;
  late List<http.BaseRequest> requests;
  var refused = false;
  var renameRefused = false;
  var ignoresRange = false;
  var bodyRefused = false;
  var refusedAfter = Duration.zero;
  Completer<void>? refusing;
  var copies = 0;

  NetCache open(Directory directory, {int maxBytes = 16 << 20}) {
    var breaks = true;
    final cache = NetCache(
      store: DiskStore(
        directory,
        maxBytes: maxBytes,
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
        if (request.headers['range'] case final range? when !ignoresRange) {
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

  Directory killedNow() {
    final copy = Directory(
      '${root.path}${Platform.pathSeparator}killed${copies++}',
    );
    for (final file in directory.listSync(recursive: true).whereType<File>()) {
      if (file.uri.pathSegments.last == 'lock') continue;
      final target = File(
        '${copy.path}${file.path.substring(directory.path.length)}',
      );
      target.parent.createSync(recursive: true);
      file.copySync(target.path);
    }
    return copy;
  }

  bool marked() =>
      File('${directory.path}${Platform.pathSeparator}pending-clear')
          .existsSync();

  bool told() => errors.any(
    (e) => e is NetCacheStoreException && e.incompleteClear != null,
  );

  late NetCache cache;

  setUp(() async {
    root = Directory.systemTemp.createTempSync('net_cache_part_left');
    directory = Directory('${root.path}${Platform.pathSeparator}cache');
    errors = [];
    requests = [];
    refused = false;
    renameRefused = false;
    ignoresRange = false;
    bodyRefused = false;
    refusedAfter = Duration.zero;
    refusing = null;
    DiskStore.debugRetryOnNoPlatform = true;
    DiskStore.debugBeforeFileOperation = (operation, path) async {
      final partial =
          '${directory.path}${Platform.pathSeparator}partial'
          '${Platform.pathSeparator}';
      if (refused && operation == 'delete' && path.startsWith(partial)) {
        if (refusing case final reached? when !reached.isCompleted) {
          reached.complete();
        }
        if (refusedAfter > Duration.zero) {
          await Future<void>.delayed(refusedAfter);
        }
        throw FileSystemException('Refused by the test', path);
      }
      if (bodyRefused &&
          operation == 'delete' &&
          path.startsWith(partial) &&
          path.endsWith('.body')) {
        throw FileSystemException('Refused by the test', path);
      }
      if (renameRefused &&
          operation == 'rename' &&
          RegExp(r'index\.[0-9a-f]+\.tmp$').hasMatch(path)) {
        throw FileSystemException('Refused by the test', path);
      }
    };
    cache = open(directory);
    await expectLater(
      cache.get(_part, headers: {'authorization': _a}),
      throwsA(isA<NetCacheNetworkException>()),
    );
    await cache.flush();
    expect(Directory('${directory.path}/partial').listSync(), hasLength(2));
  });

  tearDown(() {
    DiskStore.debugRetryOnNoPlatform = false;
    DiskStore.debugBeforeFileOperation = null;
    try {
      root.deleteSync(recursive: true);
    } on FileSystemException {
      // Left.
    }
  });

  Future<List<String>> nextStartContinues() async {
    refused = false;
    ignoresRange = false;
    final next = open(killedNow());
    final sent = requests.length;
    final response = await next.get(_part, headers: {'authorization': _b});
    return [
      if (response.body.contains('A')) 'body has A',
      for (final r in requests.skip(sent))
        if (r.headers.containsKey('range')) 'asked on from',
    ];
  }

  test('a remove whose files of the part cannot be deleted, then a '
      'clearAuthorized: told, or the next start does not continue', () async {
    refused = true;
    await cache.remove(_part);
    final afterRemove = [...errors];
    errors.clear();
    await cache.clearAuthorized();
    final toldAtSignOut = told();
    final found = await nextStartContinues();
    printOnFailure('errors after remove: $afterRemove');
    expect(
      toldAtSignOut || found.isEmpty,
      isTrue,
      reason: 'sign-out told nothing, next start: $found',
    );
  });

  // A delete that fails takes a time of its own: on Windows, the store
  // tries a delete again for 0.4 s before it gives up. The sign-out must
  // not depend on that time (the wait here only makes the delete end
  // after the call has gone on: it passes as well with no wait).
  for (final after in const [0, 5, 50]) {
    test('a remove that the app does not wait for, whose files of the part '
        'fail to be deleted after $after ms, then a clearAuthorized in the '
        'same turn: told, the mark stays, and the next start does not '
        'continue', () async {
      refused = true;
      refusedAfter = Duration(milliseconds: after);
      final removing = cache.remove(_part);
      await cache.clearAuthorized();
      final markStays = marked();
      final toldAtSignOut = told();
      final found = await nextStartContinues();
      await removing;
      expect(toldAtSignOut, isTrue, reason: 'next start: $found');
      expect(markStays, isTrue);
      expect(found, isEmpty);
    });
  }

  test('a delete of the part that runs when the cache tells the store that '
      'its removals ended, and fails then: the mark stays', () async {
    final store = cache.store as DiskStore;
    await store.beforeClear(CacheClearScope.authorized);
    expect(marked(), isTrue);
    refused = true;
    refusedAfter = const Duration(milliseconds: 50);
    final reached = refusing = Completer<void>();
    final removing = expectLater(
      store.removePartial(NetCache.keyOf(_part)),
      throwsA(isA<NetCacheStoreException>()),
    );
    await reached.future;
    await store.clearsDone();
    await removing;
    expect(marked(), isTrue);
  });

  test('a delete of the part that runs in the background (once a read let '
      'go of its file) when a sign-out comes, and fails: told, and the mark '
      'stays', () async {
    final store = cache.store as DiskStore;
    final key = NetCache.keyOf(_part);
    final partial = (await store.partialBody(key))!;
    // A read of the part keeps its body file: the remove deletes it once
    // the read lets go, in the queue of deletes.
    final reading = (await store.openReadPartial(partial))!.listen(null)
      ..pause();
    await store.removePartial(key);
    refused = true;
    refusedAfter = const Duration(milliseconds: 50);
    await reading.cancel();
    await expectLater(
      store.beforeClear(CacheClearScope.authorized),
      throwsA(
        isA<NetCacheStoreException>().having(
          (e) => e.incompleteClear,
          'incompleteClear',
          CacheClearScope.authorized,
        ),
      ),
    );
    await store.clearsDone();
    expect(marked(), isTrue);
  });

  test('a clear whose files of the part cannot be deleted, then the '
      'clearAuthorized that the README advises: told, or the next start '
      'does not continue', () async {
    refused = true;
    await cache.clear();
    final afterClear = [...errors];
    errors.clear();
    await cache.clearAuthorized();
    final toldAtSignOut = told();
    final found = await nextStartContinues();
    printOnFailure('errors after clear: $afterClear');
    expect(
      toldAtSignOut || found.isEmpty,
      isTrue,
      reason: 'second sign-out told nothing, next start: $found',
    );
  });

  test('a response of 200 that takes the place of a part whose files '
      'cannot be deleted, then a clearAuthorized: told, or the next start '
      'does not continue', () async {
    refused = true;
    // The server sends the whole body again, without the range asked for.
    ignoresRange = true;
    final whole = await cache.get(_part, headers: {'authorization': _a});
    expect(whole.statusCode, 200);
    expect(whole.body, 'A' * _length);
    await cache.flush();
    final afterReplace = [...errors];
    errors.clear();
    await cache.clearAuthorized();
    final toldAtSignOut = told();
    final found = await nextStartContinues();
    printOnFailure('errors after the response: $afterReplace');
    expect(
      toldAtSignOut || found.isEmpty,
      isTrue,
      reason: 'sign-out told nothing, next start: $found',
    );
  });

  test('a part whose files cannot be deleted, dropped to make room, then a '
      'clearAuthorized: told, or the next start does not continue', () async {
    await cache.close();
    // Room for one response of the size of the part, not for both.
    cache = open(directory, maxBytes: _length + _length ~/ 4);
    refused = true;
    await cache.get(Uri.parse('https://example.com/public'));
    await cache.flush();
    final afterTrim = [...errors];
    printOnFailure('errors after the response: $afterTrim');
    // The part is no longer listed: it was dropped.
    expect(await cache.store.partialBodies(), isEmpty);
    errors.clear();
    await cache.clearAuthorized();
    final toldAtSignOut = told();
    final found = await nextStartContinues();
    expect(
      toldAtSignOut || found.isEmpty,
      isTrue,
      reason: 'sign-out told nothing, next start: $found',
    );
  });

  test('a remove that deletes the metadata file of the part and not its '
      'body, then a clearAuthorized: told, while the body is left', () async {
    bodyRefused = true;
    await cache.remove(_part);
    final left = Directory('${directory.path}/partial').listSync();
    expect(left.map((f) => f.path), everyElement(endsWith('.body')));
    expect(left, hasLength(1));
    errors.clear();
    await cache.clearAuthorized();
    expect(told(), isTrue);
    // Nothing to continue: no metadata file.
    bodyRefused = false;
    expect(await nextStartContinues(), isEmpty);
  });

  test('a part whose files could not be deleted at its remove, and can be '
      'at the clearAuthorized after it: deleted, and nothing told', () async {
    refused = true;
    await cache.remove(_part);
    expect(
      Directory('${directory.path}/partial').listSync(),
      isNotEmpty,
      reason: 'the remove deleted the files of the part',
    );
    refused = false;
    errors.clear();
    await cache.clearAuthorized();
    expect(errors, isEmpty);
    expect(Directory('${directory.path}/partial').listSync(), isEmpty);
    expect(await nextStartContinues(), isEmpty);
  });

  test('a clearAuthorized that cannot delete the part tells; a flush '
      'once deletes work again returns with nothing more', () async {
    refused = true;
    await cache.clearAuthorized();
    expect(told(), isTrue);
    errors.clear();
    refused = false;
    await cache.flush();
    expect(errors, isEmpty);
    expect(Directory('${directory.path}/partial').listSync(), isEmpty);
    expect(await nextStartContinues(), isEmpty);
  });

  test('a clearAuthorized leaves the part (told); a clear that fails at '
      'its index; then flush and clearAuthorized while the part is still '
      'left: told again', () async {
    refused = true;
    await cache.clearAuthorized();
    expect(told(), isTrue);
    renameRefused = true;
    await expectLater(cache.clear(), throwsA(anything));
    renameRefused = false;
    errors.clear();
    await cache.flush();
    final toldAtFlush = told();
    await cache.clearAuthorized();
    final toldAtSignOut = told();
    final left = Directory('${directory.path}/partial').listSync();
    final found = await nextStartContinues();
    expect(
      (toldAtFlush && toldAtSignOut) || found.isEmpty,
      isTrue,
      reason:
          'flush told: $toldAtFlush, sign-out told: $toldAtSignOut, '
          'left: ${left.length} files, next start: $found',
    );
  });
}
