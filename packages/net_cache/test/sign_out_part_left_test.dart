// The part of an interrupted download of an authorized request, whose
// files cannot be deleted: a sign-out tells it as long as the files are
// left, or an app that is killed then does not continue it for the next
// user. Also when the part was removed before the sign-out (by a
// `remove`, or by a clear), which is not done yet.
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
  var copies = 0;

  NetCache open(Directory directory) {
    var breaks = true;
    final cache = NetCache(
      store: DiskStore(
        directory,
        maxBytes: 16 << 20,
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
    DiskStore.debugRetryOnNoPlatform = true;
    DiskStore.debugBeforeFileOperation = (operation, path) async {
      final partial =
          '${directory.path}${Platform.pathSeparator}partial'
          '${Platform.pathSeparator}';
      if (refused && operation == 'delete' && path.startsWith(partial)) {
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
    final next = open(killedNow());
    final sent = requests.length;
    final response = await next.get(_part, headers: {'authorization': _b});
    return [
      if (response.body.contains('A')) 'body has A',
      for (final r in requests.skip(sent))
        if (r.headers.containsKey('range')) 'asked on from',
    ];
  }

  const fromBefore =
      'Fails until a sign-out tells the parts that an earlier removal left';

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
  }, skip: fromBefore);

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
  }, skip: fromBefore);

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
