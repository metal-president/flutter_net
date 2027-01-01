// The values of the request headers that a `Vary` names, with a DiskStore:
// its files hold their hashes, never the values (with `Vary:
// Authorization`, a credential); and the directory of an earlier version,
// whose index holds the values themselves, is written anew with their
// hashes when the store opens it, once.
@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:net_cache/io.dart';
import 'package:net_cache/net_cache.dart';
import 'package:net_cache/src/keys.dart';
import 'package:net_cache/src/resuming.dart';
import 'package:net_cache/testing.dart';
import 'package:test/test.dart';

import 'continue_downloads.dart';

const _secretOfA = 'Bearer secret-of-A';
const _secretOfB = 'Bearer secret-of-B';

/// The body for a request with [credentials]: it tells the user by the
/// last letter, and holds no credential.
String _bodyFor(String? credentials) =>
    'of ${credentials == null ? '-' : credentials[credentials.length - 1]}' *
    50;
final _url = Uri.parse('https://example.com/me');

/// The index file, as [holding] names it.
final _index = '${Platform.pathSeparator}index';

void main() {
  late Directory root;
  late Directory directory;
  late List<Object> errors;
  late List<NetLogRecord> logs;
  late List<http.BaseRequest> requests;
  var copies = 0;

  setUp(() {
    // Resolved, as a DiskStore takes it for the paths of its files (on
    // macOS the temporary directory is behind a link).
    root = Directory(
      Directory.systemTemp
          .createTempSync('net_cache_vary')
          .resolveSymbolicLinksSync(),
    );
    directory = Directory('${root.path}${Platform.pathSeparator}cache');
    errors = [];
    logs = [];
    requests = [];
  });

  tearDown(() {
    DiskStore.debugBeforeFileOperation = null;
    DiskStore.debugRetryOnNoPlatform = false;
    try {
      root.deleteSync(recursive: true);
    } on FileSystemException {
      // Left to the system (a file still open on Windows).
    }
  });

  DiskStore diskStore([Directory? at, StoreCipher? cipher]) => DiskStore(
    at ?? directory,
    cipher: cipher,
    maxBytes: 1 << 20,
    flushDelay: const Duration(hours: 1),
    logLevel: LogLevel.debug,
    onLog: logs.add,
    onError: (error, _) => errors.add(error),
  );

  /// A cache over [store], whose server answers with `Vary:
  /// Authorization`, a body that tells the credentials, and, when
  /// [breaksOff], half of its body only.
  NetCache open(CacheStore store, {bool breaksOff = false}) {
    final cache = NetCache(
      store: store,
      memoryMaxBytes: 0,
      retry: RetryOptions.none,
      resume: const ResumeOptions(minBytes: 1),
      logLevel: LogLevel.debug,
      onLog: logs.add,
      onError: (error, _) => errors.add(error),
      client: MockClient.streaming((request, _) async {
        requests.add(request);
        final body = utf8.encode(_bodyFor(request.headers['authorization']));
        final headers = {
          'cache-control': 'max-age=600',
          'vary': 'Authorization',
          'etag': '"v1"',
          'accept-ranges': 'bytes',
        };
        if (breaksOff) {
          return http.StreamedResponse(
            () async* {
              yield body.sublist(0, body.length ~/ 2);
              throw http.ClientException('Connection reset');
            }(),
            200,
            contentLength: body.length,
            headers: headers,
            request: request,
          );
        }
        return http.StreamedResponse(
          Stream.value(body),
          200,
          contentLength: body.length,
          headers: headers,
          request: request,
        );
      }),
    );
    addTearDown(cache.close);
    return cache;
  }

  Future<String> get(NetCache cache, String credentials) async =>
      (await cache.get(_url, headers: {'authorization': credentials})).body;

  Iterable<File> filesOf(Directory directory) => directory.existsSync()
      ? directory.listSync(recursive: true).whereType<File>()
      : const [];

  /// The files of [directory] that hold [text]. Not the lock file, which
  /// holds none, and which Windows does not let another handle read while
  /// the store holds its lock.
  List<String> holding(String text, [Directory? at]) {
    final dir = at ?? directory;
    return [
      for (final file in filesOf(dir))
        if (file.uri.pathSegments.last != 'lock' &&
            latin1.decode(file.readAsBytesSync()).contains(text))
          file.path.substring(dir.path.length),
    ];
  }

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
      file.copySync(target.path);
    }
    return copy;
  }

  /// What the log messages and the errors of the test said.
  Iterable<String> told() => [
    for (final record in logs) ...[record.message, '${record.error}'],
    for (final error in errors) '$error',
  ];

  test('the files of the store, its log and its errors hold the hash of '
      'the value, and not the value', () async {
    final cache = open(diskStore());
    expect(await get(cache, _secretOfA), _bodyFor(_secretOfA));
    expect(await get(cache, _secretOfA), _bodyFor(_secretOfA));
    expect(requests, hasLength(1));
    await cache.flush();
    final entry = (await cache.entries()).single;
    expect(entry.varyValues, {'authorization': varyValueHash(_secretOfA)});
    // The id of the versions before: made from the value.
    expect(entry.id, entryId('$_url', {'authorization': _secretOfA}));
    expect(holding('secret-of-A'), isEmpty);
    expect(holding(varyValueHash(_secretOfA)), [_index]);
    await cache.clearAuthorized();
    await cache.close();
    expect(holding('secret-of-A'), isEmpty);
    expect(told().where((text) => text.contains('secret-of-A')), isEmpty);
  });

  test('the part of a download that broke off holds the hash of the value, '
      'and not the value', () async {
    continueDownloads();
    final cache = open(diskStore(), breaksOff: true);
    await expectLater(
      get(cache, _secretOfA),
      throwsA(isA<NetCacheNetworkException>()),
    );
    await cache.flush();
    final parts = [
      for (final file in filesOf(directory))
        if (file.path.endsWith('.json')) file,
    ];
    expect(parts, hasLength(1));
    final json = parts.single.readAsStringSync();
    expect(json, contains(varyValueHash(_secretOfA)));
    expect(holding('secret-of-A'), isEmpty);
    expect(told().where((text) => text.contains('secret-of-A')), isEmpty);
  });

  group('a directory of an earlier version, whose index holds the values '
      'themselves:', () {
    // Fresh when the test runs: the cache works with the time of now.
    final t0 = DateTime.now().toUtc();

    /// What net_cache 0.2.0 left in [directory]: the response of a request
    /// with [_secretOfA] (`Vary: Authorization`, marked as authorized),
    /// one without Vary, and, when [absent], one of a request without
    /// `Authorization`, all with the values as they are, and the index
    /// header of version 8; encrypted with [cipher], if given.
    Future<void> writtenByTheVersionBefore({
      StoreCipher? cipher,
      bool absent = false,
    }) async {
      final store = diskStore(null, cipher);
      Future<void> put(String key, Map<String, String?> vary) async {
        final body = utf8.encode(_bodyFor(vary['authorization']));
        final entry = CacheEntry(
          id: entryId(key, vary),
          key: key,
          url: Uri.parse(key),
          statusCode: 200,
          headers: {
            'cache-control': 'max-age=600',
            if (vary.isNotEmpty) 'vary': 'Authorization',
          },
          varyValues: vary,
          requestTime: t0,
          responseTime: t0,
          storedAt: t0,
          lastAccessedAt: t0,
          size: body.length,
          authorized: vary['authorization'] != null,
        );
        final writer = await store.openWrite(entry);
        writer.add(body);
        await writer.commit(entry);
      }

      await put('$_url', {'authorization': _secretOfA});
      await put('https://example.com/open', {});
      if (absent) await put('$_url', {'authorization': null});
      await store.close();
      _toVersion8(directory);
      if (cipher == null) expect(holding('secret-of-A'), [_index]);
    }

    test('it is written anew with the hashes when the store opens, and a '
        'request with the same value gets the stored response, one with '
        'another value does not', () async {
      await writtenByTheVersionBefore();
      final store = diskStore();
      final cache = open(store);
      final entries = await cache.entries();
      expect(entries, hasLength(2));
      final mine = entries.singleWhere((e) => e.varyValues.isNotEmpty);
      expect(mine.varyValues, {'authorization': varyValueHash(_secretOfA)});
      expect(mine.id, entryId('$_url', {'authorization': _secretOfA}));
      expect(_versionOf(directory), 9);
      expect(holding('secret-of-A'), isEmpty);
      expect(store.debugIndexOpenForAppend, isTrue);
      expect(await get(cache, _secretOfA), _bodyFor(_secretOfA));
      expect(requests, isEmpty);
      expect(await get(cache, _secretOfB), _bodyFor(_secretOfB));
      expect(requests, hasLength(1));
      expect(errors, isEmpty);
    });

    test('a header that the request did not send stays absent', () async {
      await writtenByTheVersionBefore(absent: true);
      final cache = open(diskStore());
      expect((await cache.entries()).map((e) => e.varyValues).toSet(), {
        <String, String?>{},
        {'authorization': varyValueHash(_secretOfA)},
        {'authorization': null},
      });
      expect((await cache.get(_url)).body, _bodyFor(null));
      expect(await get(cache, _secretOfA), _bodyFor(_secretOfA));
      expect(requests, isEmpty);
      expect(errors, isEmpty);
    });

    test('an index that the store reads in another isolate (a large one) '
        'is written anew all the same', () async {
      await writtenByTheVersionBefore();
      DiskStore.isolateIndexBytes = 0;
      addTearDown(() => DiskStore.isolateIndexBytes = 1024 * 1024);
      final cache = open(diskStore());
      expect((await cache.entries()).map((e) => e.varyValues).toSet(), {
        <String, String?>{},
        {'authorization': varyValueHash(_secretOfA)},
      });
      expect(_versionOf(directory), 9);
      expect(holding('secret-of-A'), isEmpty);
      expect(await get(cache, _secretOfA), _bodyFor(_secretOfA));
      expect(requests, isEmpty);
      expect(errors, isEmpty);
    });

    test('an index of a store with a cipher is written anew with the '
        'hashes, encrypted', () async {
      StoreCipher cipher() => InsecureTestCipher(id: 'one');
      await writtenByTheVersionBefore(cipher: cipher());
      final cache = open(diskStore(null, cipher()));
      expect((await cache.entries()).map((e) => e.varyValues).toSet(), {
        <String, String?>{},
        {'authorization': varyValueHash(_secretOfA)},
      });
      expect(_versionOf(directory), 9);
      expect(await get(cache, _secretOfA), _bodyFor(_secretOfA));
      expect(requests, isEmpty);
      expect(await get(cache, _secretOfB), _bodyFor(_secretOfB));
      expect(requests, hasLength(1));
      await cache.close();
      // Read again: the hashes are not hashed again.
      final next = open(diskStore(null, cipher()));
      expect(await get(next, _secretOfA), _bodyFor(_secretOfA));
      expect(requests, hasLength(1));
      expect(errors, isEmpty);
    });

    test('when it is opened again, the hashes are not hashed again', () async {
      await writtenByTheVersionBefore();
      await open(diskStore()).close();
      final cache = open(diskStore());
      expect(await get(cache, _secretOfA), _bodyFor(_secretOfA));
      expect(requests, isEmpty);
      expect((await cache.entries()).map((e) => e.varyValues).toSet(), {
        <String, String?>{},
        {'authorization': varyValueHash(_secretOfA)},
      });
      expect(errors, isEmpty);
    });

    for (final keeps in [true, false]) {
      test(
        'the part of a download of the earlier version is deleted, and the '
        'download starts again${keeps ? '' : ' (this version keeps none)'}',
        () async {
          continueDownloads();
          await writtenByTheVersionBefore();
          // A part kept by this version, whose metadata is then made as the
          // earlier version wrote it: the values themselves, and no format.
          final cache = open(diskStore(), breaksOff: true);
          await expectLater(
            get(cache, _secretOfB),
            throwsA(isA<NetCacheNetworkException>()),
          );
          // The part is kept once it is written, which the flush waits for.
          await cache.flush();
          await cache.close();
          final meta = filesOf(directory)
              .singleWhere((file) => file.path.endsWith('.json'));
          final json =
              jsonDecode(meta.readAsStringSync()) as Map<String, Object?>;
          expect(json.remove('format'), 1);
          (json['entry']! as Map<String, Object?>)['vary'] = {
            'authorization': _secretOfB,
          };
          meta.writeAsStringSync(jsonEncode(json));
          _toVersion8(directory);
          debugContinuesDownloads = keeps;
          final next = open(diskStore());
          // The two responses (the entries do not list parts).
          expect(await next.entries(), hasLength(2));
          expect(
            filesOf(directory).where((file) => file.path.contains('partial')),
            isEmpty,
          );
          expect(holding('secret-of-B'), isEmpty);
          requests.clear();
          expect(await get(next, _secretOfB), _bodyFor(_secretOfB));
          expect(requests.single.headers, isNot(contains('range')));
        },
      );
    }

    test('when it cannot be written anew at the start, the store opens, '
        'adds nothing to the file of the earlier version, and writes it '
        'anew at a later flush', () async {
      await writtenByTheVersionBefore();
      var refuse = true;
      DiskStore.debugBeforeFileOperation = (operation, path) async {
        // Of this directory only: not of the copy below.
        if (refuse &&
            path.startsWith('${directory.path}${Platform.pathSeparator}') &&
            operation == 'rename' &&
            RegExp(r'index\.[0-9a-f]+\.tmp$').hasMatch(path)) {
          throw FileSystemException('Refused by the test', path);
        }
      };
      final store = diskStore();
      final cache = open(store);
      expect(await get(cache, _secretOfA), _bodyFor(_secretOfA));
      expect(requests, isEmpty);
      expect(store.debugIndexOpenForAppend, isFalse);
      expect(errors.whereType<NetCacheStoreException>().map((e) => e.message), [
        contains('could not be written in the form of this version'),
      ]);
      errors.clear();
      // Stored and removed meanwhile: in memory only, as long as the file
      // cannot be written.
      expect(await get(cache, _secretOfB), _bodyFor(_secretOfB));
      await cache.remove(Uri.parse('https://example.com/open'));
      await cache.flush();
      expect(_versionOf(directory), 8);
      // The flush tried, and told it.
      expect(errors.whereType<NetCacheStoreException>().map((e) => e.message), [
        contains('in the form of an earlier version'),
      ]);
      errors.clear();
      // An app that ends now finds the earlier version's file, which it
      // reads as such: its hashes are made once.
      final killed = killedNow();
      final next = open(diskStore(killed));
      final found = await next.entries();
      expect(found, hasLength(2));
      expect(found.map((e) => e.varyValues).toSet(), {
        <String, String?>{},
        {'authorization': varyValueHash(_secretOfA)},
      });
      expect(holding('secret-of-A', killed), isEmpty);
      await next.close();
      // A later flush writes it anew, with what changed meanwhile.
      refuse = false;
      await cache.flush();
      expect(_versionOf(directory), 9);
      expect(store.debugIndexOpenForAppend, isTrue);
      expect(holding('secret-of-A'), isEmpty);
      await cache.close();
      final last = open(diskStore());
      expect((await last.entries()).map((e) => e.varyValues).toSet(), {
        {'authorization': varyValueHash(_secretOfA)},
        {'authorization': varyValueHash(_secretOfB)},
      });
      expect(errors, isEmpty);
    });

    /// Refuses to put a new index file of [directory] in place, while
    /// [refuse] says so; counts the attempts in [renames], each made once
    /// (on Windows too, where the store retries a refused file operation).
    void refuseRenames(bool Function() refuse, List<String> renames) {
      DiskStore.debugRetryOnNoPlatform = true;
      DiskStore.debugBeforeFileOperation = (operation, path) async {
        if (path.startsWith('${directory.path}${Platform.pathSeparator}') &&
            operation == 'rename' &&
            RegExp(r'index\.[0-9a-f]+\.tmp$').hasMatch(path)) {
          renames.add(path);
          if (refuse()) throw FileSystemException('Refused by the test', path);
        }
      };
    }

    test('when it cannot be written anew at the start, the store flushes by '
        'itself once it is open, not while it opens', () async {
      await writtenByTheVersionBefore();
      // A file that the store deletes after it read the index, while it
      // opens.
      final junk = File(
        '${directory.path}${Platform.pathSeparator}partial'
        '${Platform.pathSeparator}junk.json',
      )..writeAsStringSync('{');
      final renames = <String>[];
      refuseRenames(() => true, renames);
      late final DiskStore store;
      bool? scheduledWhileOpening;
      final refuseAll = DiskStore.debugBeforeFileOperation!;
      DiskStore.debugBeforeFileOperation = (operation, path) async {
        if (operation == 'delete' && path == junk.path) {
          scheduledWhileOpening = store.debugFlushScheduled;
        }
        await refuseAll(operation, path);
      };
      store = diskStore();
      await store.entries();
      expect(renames, hasLength(1));
      expect(scheduledWhileOpening, isFalse);
      expect(store.debugFlushScheduled, isTrue);
      expect(store.debugIndexOpenForAppend, isFalse);
      expect(errors.whereType<NetCacheStoreException>().map((e) => e.message), [
        contains('could not be written in the form of this version'),
      ]);
      await store.close();
    });

    /// Makes the directory of the parts a file: a store cannot open, after
    /// it read the index. Returns that file.
    File partsAFile() {
      final partial = Directory(
        '${directory.path}${Platform.pathSeparator}partial',
      )..deleteSync(recursive: true);
      return File(partial.path)..writeAsStringSync('not a directory');
    }

    test('when it cannot be written anew at the start of a store that then '
        'cannot open, that store writes nothing to the index later, also '
        'when it closes', () async {
      await writtenByTheVersionBefore();
      final parts = partsAFile();
      var refuse = true;
      final renames = <String>[];
      refuseRenames(() => refuse, renames);
      final failed = diskStore();
      await expectLater(failed.entries(), throwsA(isA<FileSystemException>()));
      expect(renames, hasLength(1));
      expect(failed.debugFlushScheduled, isFalse);
      expect(failed.debugIndexOpenForAppend, isFalse);
      // Repaired: another store opens the directory, and stores.
      refuse = false;
      parts.deleteSync();
      final cache = open(diskStore());
      expect(await get(cache, _secretOfB), _bodyFor(_secretOfB));
      await cache.flush();
      expect(await cache.entries(), hasLength(3));
      final before = renames.length;
      await failed.close();
      expect(renames, hasLength(before));
      await cache.close();
      expect(await open(diskStore()).entries(), hasLength(3));
    });

    test('a sign-out with such a store, and its close, leave nothing of the '
        'signed-out user in the directory', () async {
      await writtenByTheVersionBefore();
      partsAFile();
      var refuse = true;
      refuseRenames(() => refuse, []);
      final cache = open(diskStore());
      await expectLater(cache.entries(), throwsA(isA<FileSystemException>()));
      refuse = false;
      await cache.clearAuthorized();
      await cache.close();
      expect(holding(varyValueHash(_secretOfA)), isEmpty);
      expect(holding('secret-of-A'), isEmpty);
    });

    test('an app that ends while the file is written anew finds the file of '
        'the earlier version at its next start, and writes it anew '
        'then', () async {
      await writtenByTheVersionBefore();
      Directory? killed;
      DiskStore.debugBeforeFileOperation = (operation, path) async {
        if (killed == null &&
            operation == 'rename' &&
            RegExp(r'index\.[0-9a-f]+\.tmp$').hasMatch(path)) {
          // The new file is written, and not in place yet.
          killed = killedNow();
        }
      };
      final cache = open(diskStore());
      await cache.entries();
      await cache.close();
      DiskStore.debugBeforeFileOperation = null;
      expect(killed, isNotNull);
      expect(_versionOf(killed!), 8);
      final next = open(diskStore(killed));
      expect(await next.entries(), hasLength(2));
      expect(_versionOf(killed!), 9);
      expect(
        killed!.listSync().map((item) => item.uri.pathSegments.last),
        isNot(contains(matches(r'^index\..+\.tmp$'))),
      );
      expect(holding('secret-of-A', killed), isEmpty);
      expect(await get(next, _secretOfA), _bodyFor(_secretOfA));
      expect(requests, isEmpty);
    });

    group('a sign-out while the file cannot be written anew', () {
      /// What the test refuses in [directory]: 'rename' of a new index
      /// file, 'delete' of the index file. Each attempt is made once (on
      /// Windows too, where the store retries a refused file operation).
      late Set<String> refused;
      late String ownerBefore;

      /// The attempts to delete the index file.
      late List<String> indexDeletes;

      String path(String name) =>
          '${directory.path}${Platform.pathSeparator}$name';

      setUp(() {
        refused = {};
        indexDeletes = [];
        DiskStore.debugRetryOnNoPlatform = true;
        DiskStore.debugBeforeFileOperation = (operation, at) async {
          final ofNewIndex = RegExp(r'index\.[0-9a-f]+\.tmp$').hasMatch(at);
          if (!at.startsWith(path(''))) return;
          if (operation == 'delete' && at == path('index')) {
            indexDeletes.add(at);
          }
          if (operation == 'write' &&
              at == path('pending-clear') &&
              refused.contains('mark')) {
            throw FileSystemException('Refused by the test', at);
          }
          if ((operation == 'rename' &&
                  ofNewIndex &&
                  refused.contains(operation)) ||
              (operation == 'delete' &&
                  at == path('index') &&
                  refused.contains(operation)) ||
              (operation == 'delete' &&
                  at.startsWith(path('partial')) &&
                  refused.contains('parts'))) {
            throw FileSystemException('Refused by the test', at);
          }
        };
      });

      /// A cache over the directory of the earlier version, open, whose
      /// index file could not be written anew (a server that [breaksOff]).
      /// With [parts], that version left these files of the part of a download
      /// too, which cannot be deleted.
      Future<NetCache> opened({
        bool breaksOff = false,
        Iterable<File> parts = const [],
      }) async {
        await writtenByTheVersionBefore();
        for (final file in parts) {
          file.copySync(
            path(
              'partial${Platform.pathSeparator}${file.uri.pathSegments.last}',
            ),
          );
        }
        refused = {'rename', if (parts.isNotEmpty) 'parts'};
        final cache = open(diskStore(), breaksOff: breaksOff);
        expect(await get(cache, _secretOfA), _bodyFor(_secretOfA));
        expect(_versionOf(directory), 8);
        ownerBefore = File(path('owner')).readAsStringSync();
        errors.clear();
        return cache;
      }

      List<NetCacheStoreException> incomplete() => [
        for (final error in errors)
          if (error is NetCacheStoreException && error.incompleteClear != null)
            error,
      ];

      test('deletes that file, and no other of the store: a start before '
          'the index is written finds nothing, and once it is written, '
          'what was not removed', () async {
        final cache = await opened();
        expect(await cache.clearAuthorized(), 1);
        expect(indexDeletes, hasLength(1));
        expect(File(path('index')).existsSync(), isFalse);
        expect(holding('secret-of-A'), isEmpty);
        expect(holding(varyValueHash(_secretOfA)), isEmpty);
        expect(incomplete(), isEmpty);
        // The lock and owner files stay as they were.
        expect(File(path('lock')).existsSync(), isTrue);
        expect(File(path('owner')).readAsStringSync(), ownerBefore);
        // In this run, what was not removed is still served.
        expect((await cache.entries()).map((entry) => '${entry.url}'), [
          'https://example.com/open',
        ]);
        // An app that ends now: the next start finds no index file, and
        // starts empty.
        final killed = killedNow();
        final next = open(diskStore(killed));
        expect(await next.entries(), isEmpty);
        expect(await get(next, _secretOfB), _bodyFor(_secretOfB));
        expect(requests, hasLength(1));
        await next.close();
        // Once the index can be written, the store writes it with what it
        // keeps.
        refused = {};
        await cache.flush();
        expect(_versionOf(directory), 9);
        await cache.close();
        final last = open(diskStore());
        expect((await last.entries()).map((entry) => '${entry.url}'), [
          'https://example.com/open',
        ]);
        expect(holding('secret-of-A'), isEmpty);
      });

      test('a clear deletes that file as well', () async {
        final cache = await opened();
        await expectLater(cache.clear(), throwsA(isA<FileSystemException>()));
        expect(File(path('index')).existsSync(), isFalse);
        expect(File(path('owner')).readAsStringSync(), ownerBefore);
        expect(holding('secret-of-A'), isEmpty);
        final next = open(diskStore(killedNow()));
        expect(await next.entries(), isEmpty);
      });

      test('when that file cannot be deleted either, the sign-out tells it '
          'with incompleteClear, and the next start removes the '
          'response of the user again', () async {
        final cache = await opened();
        refused = {'rename', 'delete'};
        expect(await cache.clearAuthorized(), 1);
        expect(incomplete().map((error) => error.incompleteClear), [
          CacheClearScope.authorized,
        ]);
        expect(
          incomplete().single.message,
          contains('could neither write anew nor delete'),
        );
        expect(holding('secret-of-A'), [_index]);
        // The mark of the removal is there: an app that ends now does not
        // find the response of user A at its next start.
        final next = open(diskStore(killedNow()));
        expect((await next.entries()).map((entry) => '${entry.url}'), [
          'https://example.com/open',
        ]);
        await next.close();
        // Once the index can be written, the values are gone.
        refused = {};
        await cache.flush();
        expect(_versionOf(directory), 9);
        expect(holding('secret-of-A'), isEmpty);
      });

      test('when the mark of the removal cannot be written either, the '
          'sign-out tells that alone, and the log the file', () async {
        final cache = await opened();
        refused = {'rename', 'delete', 'mark'};
        logs.clear();
        await cache.clearAuthorized();
        expect(incomplete(), hasLength(1));
        expect(incomplete().single.message, contains('could not mark'));
        expect(
          logs.where(
            (log) =>
                log.level == LogLevel.warning &&
                log.message.contains('could neither write anew nor delete'),
          ),
          hasLength(1),
        );
      });

      test('a close with no sign-out before it keeps that file, which the '
          'next start writes anew', () async {
        final cache = await opened();
        await cache.close();
        expect(indexDeletes, isEmpty);
        expect(_versionOf(directory), 8);
        refused = {};
        final next = open(diskStore());
        expect(await get(next, _secretOfA), _bodyFor(_secretOfA));
        expect(requests, isEmpty);
        await next.flush();
        expect(_versionOf(directory), 9);
      });

      /// [cache] once a sign-out could delete neither the index file nor the
      /// files of the part that it left.
      Future<NetCache> signedOut(
        NetCache cache, {
        required bool markRefused,
      }) async {
        refused = {'rename', 'delete', 'parts', if (markRefused) 'mark'};
        await cache.clearAuthorized();
        expect(incomplete(), isNotEmpty);
        expect(
          filesOf(directory).where((file) => file.path.contains('partial')),
          hasLength(2),
        );
        expect(holding('secret-of-A'), [_index]);
        errors.clear();
        logs.clear();
        return cache;
      }

      for (final ofEarlier in [true, false]) {
        group(
          'when a file of a partial body '
          '${ofEarlier ? 'of that version ' : ''}cannot be deleted either',
          () {
            setUp(continueDownloads);

            /// [opened], with the part of a download of user B that broke off,
            /// which a first sign-out could not delete (nor the index file):
            /// the store deletes it again at the next. With [markRefused], the
            /// first could not write the mark of the removal either.
            Future<NetCache> withPart({bool markRefused = false}) async {
              final other = Directory(
                '${root.path}${Platform.pathSeparator}other',
              );
              final cache = ofEarlier
                  ? open(diskStore(other), breaksOff: true)
                  : await opened(breaksOff: true);
              await expectLater(
                get(cache, _secretOfB),
                throwsA(isA<NetCacheNetworkException>()),
              );
              // The part is kept once it is written, which the flush waits for.
              await cache.flush();
              if (!ofEarlier) return signedOut(cache, markRefused: markRefused);
              await cache.close();
              debugContinuesDownloads = false;
              return signedOut(
                await opened(
                  parts: filesOf(other)
                      .where((f) => f.path.contains('partial')),
                ),
                markRefused: markRefused,
              );
            }

            test(
              'the sign-out still deletes that file, and tells the part',
              () async {
                final cache = await withPart();
                refused = {'rename', 'parts'};
                await cache.clearAuthorized();
                expect(File(path('index')).existsSync(), isFalse);
                expect(holding('secret-of-A'), isEmpty);
                expect(incomplete(), hasLength(1));
                expect(incomplete().single.message, contains('partial bodies'));
              },
            );

            test('when that file cannot be deleted either, the sign-out tells '
                'the part, the log that file, and the close deletes it once it '
                'can', () async {
              final cache = await withPart();
              refused = {'rename', 'delete', 'parts'};
              await cache.clearAuthorized();
              expect(incomplete(), hasLength(1));
              expect(incomplete().single.message, contains('partial bodies'));
              expect(
                logs.where(
                  (log) =>
                      log.level == LogLevel.warning &&
                      log.message.contains(
                        'could neither write anew nor delete',
                      ),
                ),
                hasLength(1),
              );
              expect(holding('secret-of-A'), [_index]);
              // The index still cannot be written anew at the close, but it
              // can be deleted.
              refused = {'rename'};
              errors.clear();
              await cache.close();
              expect(File(path('index')).existsSync(), isFalse);
              expect(holding('secret-of-A'), isEmpty);
            });

            test('a close that cannot delete that file tells it with '
                'incompleteClear', () async {
              final cache = await withPart();
              refused = {'rename', 'delete', 'parts'};
              await cache.clearAuthorized();
              errors.clear();
              await cache.close();
              expect(
                incomplete().map((error) => error.incompleteClear),
                everyElement(CacheClearScope.authorized),
              );
              expect(
                incomplete().map((error) => error.message),
                contains(contains('could neither write anew nor delete')),
              );
              expect(holding('secret-of-A'), [_index]);
            });

            test('when the mark cannot be written either, the sign-out tells '
                'the mark, and the log the part and that file', () async {
              final cache = await withPart(markRefused: true);
              refused = {'rename', 'delete', 'parts', 'mark'};
              await cache.clearAuthorized();
              expect(incomplete(), hasLength(1));
              expect(incomplete().single.message, contains('could not mark'));
              final warnings = [
                for (final log in logs)
                  if (log.level == LogLevel.warning) log.message,
              ];
              expect(warnings, contains(contains('partial bodies')));
              expect(
                warnings,
                contains(contains('could neither write anew nor delete')),
              );
            });
          },
        );
      }

      test('when that file can be written anew by then, it is written, '
          'and not deleted', () async {
        final cache = await opened();
        refused = {};
        expect(await cache.clearAuthorized(), 1);
        expect(indexDeletes, isEmpty);
        expect(_versionOf(directory), 9);
        expect(holding('secret-of-A'), isEmpty);
        expect(incomplete(), isEmpty);
        final next = open(diskStore(killedNow()));
        expect((await next.entries()).map((entry) => '${entry.url}'), [
          'https://example.com/open',
        ]);
      });
    });
  });
}

/// The version that the header record of the index file of [directory]
/// tells.
int _versionOf(Directory directory) {
  final bytes = File('${directory.path}${Platform.pathSeparator}index')
      .readAsBytesSync();
  final length = ByteData.sublistView(bytes).getUint32(0, Endian.little);
  final header = jsonDecode(utf8.decode(bytes.sublist(8, 8 + length))) as Map;
  return header['version'] as int;
}

/// Makes the index file of [directory] one of net_cache 0.2.0: its header
/// record tells version 8. (Its other records have the form of 0.2.0; the
/// values of Vary are those that the entries were written with.)
void _toVersion8(Directory directory) {
  final file = File('${directory.path}${Platform.pathSeparator}index');
  final bytes = file.readAsBytesSync();
  final view = ByteData.sublistView(bytes);
  final length = view.getUint32(0, Endian.little);
  final header = jsonDecode(
    utf8.decode(bytes.sublist(8, 8 + length)),
  ) as Map<String, Object?>;
  header['version'] = 8;
  final payload = utf8.encode(jsonEncode(header));
  var sum = 0x811c9dc5;
  for (final byte in payload) {
    sum = ((sum ^ byte) * 0x01000193) & 0xffffffff;
  }
  final frame = ByteData(8)
    ..setUint32(0, payload.length, Endian.little)
    ..setUint32(4, sum, Endian.little);
  file.writeAsBytesSync([
    ...frame.buffer.asUint8List(),
    ...payload,
    ...bytes.sublist(8 + length),
  ]);
}
