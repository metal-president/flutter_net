import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:net_http/net_http.dart';
import 'package:net_http/src/cupertino.dart' show sharedCupertinoClient;
import 'package:net_http/src/logging.dart' show log;
import 'package:net_http/src/select.dart';
import 'package:net_http/testing.dart';

void main() {
  http.Client fake(String name) =>
      MockClient((_) async => http.Response(name, 200));

  tearDown(() {
    NetHttpLog.reset();
    resetFallbackWarnings();
  });

  group('selectClient', () {
    final cases = <(String, NativeHttpImplementation, String)>[
      ('ios', NativeHttpImplementation.cupertino, 'cupertino'),
      ('macos', NativeHttpImplementation.cupertino, 'cupertino'),
      ('android', NativeHttpImplementation.cronet, 'cronet'),
      ('windows', NativeHttpImplementation.standard, 'standard'),
      ('linux', NativeHttpImplementation.standard, 'standard'),
      ('fuchsia', NativeHttpImplementation.standard, 'standard'),
    ];
    for (final (os, implementation, body) in cases) {
      test('$os uses $implementation', () async {
        final client = selectClient(
          operatingSystem: os,
          options: const NativeHttpOptions(),
          cupertino: (_) => fake('cupertino'),
          cronet: (_) => fake('cronet'),
          standard: (_) => fake('standard'),
        );
        expect(client.implementation, implementation);
        final response = await client.get(Uri.parse('https://example.com'));
        expect(response.body, body);
      });
    }

    test('warns about the fallback once', () {
      final logs = <NetHttpLogRecord>[];
      NetHttpLog.onLog = logs.add;
      for (var i = 0; i < 3; i++) {
        final client = selectClient(
          operatingSystem: 'android',
          options: const NativeHttpOptions(),
          cupertino: (_) => fake('cupertino'),
          cronet: (_) => throw StateError('no Cronet provider'),
          standard: (_) => fake('standard'),
        );
        expect(client.implementation, NativeHttpImplementation.standard);
      }
      expect(logs, hasLength(1));
    });

    test('falls back to the standard client with a warning', () {
      final logs = <NetHttpLogRecord>[];
      NetHttpLog.onLog = logs.add;
      final client = selectClient(
        operatingSystem: 'android',
        options: const NativeHttpOptions(),
        cupertino: (_) => fake('cupertino'),
        cronet: (_) => throw StateError('no Cronet provider'),
        standard: (_) => fake('standard'),
      );
      expect(client.implementation, NativeHttpImplementation.standard);
      final record = logs.single;
      expect(record.level, NetHttpLogLevel.warning);
      expect(record.message, contains('cronet'));
      expect(record.package, 'net_http');
      expect(record.error, isA<StateError>());
      expect(record.stackTrace, isNotNull);
      expect(record.developerLevel, 900);
      expect(
        DateTime.now().difference(record.time),
        lessThan(const Duration(minutes: 1)),
      );
    });

    test('does not log the fallback below the warning level', () {
      final logs = <String>[];
      NetHttpLog.onLog = (record) => logs.add(record.message);
      for (final level in [NetHttpLogLevel.none, NetHttpLogLevel.error]) {
        NetHttpLog.level = level;
        selectClient(
          operatingSystem: 'ios',
          options: const NativeHttpOptions(),
          cupertino: (_) => throw StateError('no NSURLSession'),
          cronet: (_) => fake('cronet'),
          standard: (_) => fake('standard'),
        );
      }
      expect(logs, isEmpty);
    });

    test('passes the options to the builder', () {
      const options = NativeHttpOptions(userAgent: 'app/1.0');
      NativeHttpOptions? received;
      selectClient(
        operatingSystem: 'ios',
        options: options,
        cupertino: (o) {
          received = o;
          return fake('cupertino');
        },
        cronet: (_) => fake('cronet'),
        standard: (_) => fake('standard'),
      );
      expect(received, options);
    });
  });

  group('nativeHttpClient', () {
    tearDown(() => overrideNativeHttpClient(null));

    test('uses the client of the platform that runs the tests', () {
      final client = nativeHttpClient();
      addTearDown(client.close);
      // Tests run on the host: NSURLSession on macOS, the standard client
      // on Linux and Windows.
      expect(
        client.implementation,
        Platform.isMacOS
            ? NativeHttpImplementation.cupertino
            : NativeHttpImplementation.standard,
      );
    });

    test('can be used with runWithClient', () async {
      overrideNativeHttpClient((_) => fake('override'));
      final body = await http.runWithClient(
        () => http.read(Uri.parse('https://example.com')),
        nativeHttpClient,
      );
      expect(body, 'override');
    });

    test('closing closes the inner client', () async {
      var closed = false;
      final inner = _ClosingClient(() => closed = true);
      overrideNativeHttpClient((_) => inner);
      nativeHttpClient().close();
      expect(closed, isTrue);
    });
  });

  test('options compare by value', () {
    expect(
      const NativeHttpOptions(enableQuic: false, maxConnectionsPerHost: 4),
      const NativeHttpOptions(enableQuic: false, maxConnectionsPerHost: 4),
    );
    expect(
      const NativeHttpOptions(enableQuic: false),
      isNot(const NativeHttpOptions(enableQuic: true)),
    );
  });

  group('cupertino', () {
    test('one session is shared, and closing a client keeps it', () async {
      var built = 0;
      var closed = 0;
      http.Client build() {
        built++;
        return _ClosingClient(() => closed++);
      }

      const options = NativeHttpOptions(userAgent: 'shared test');
      final first = sharedCupertinoClient(null, options, build);
      final second = sharedCupertinoClient(null, options, build);
      expect(built, 1);
      first.close();
      second.close();
      expect(closed, 0);
      sharedCupertinoClient(
        null,
        const NativeHttpOptions(userAgent: 'other'),
        build,
      );
      expect(built, 2);
    });

    test('a session for each configuration object', () async {
      var built = 0;
      http.Client build() {
        built++;
        return _ClosingClient(() {});
      }

      const options = NativeHttpOptions();
      final configuration = Object();
      sharedCupertinoClient(configuration, options, build).close();
      sharedCupertinoClient(configuration, options, build);
      expect(built, 1);
      sharedCupertinoClient(Object(), options, build);
      expect(built, 2);
    });
  });

  group('log', () {
    test('passes messages up to the level to onLog', () {
      final received = <NetHttpLogLevel>[];
      NetHttpLog.level = NetHttpLogLevel.info;
      NetHttpLog.onLog = (record) => received.add(record.level);
      for (final level in NetHttpLogLevel.values) {
        log(level, 'message');
      }
      expect(received, [
        NetHttpLogLevel.error,
        NetHttpLogLevel.warning,
        NetHttpLogLevel.info,
      ]);
    });

    test('logs warnings by default', () {
      expect(NetHttpLog.level, NetHttpLogLevel.warning);
      expect(NetHttpLog.onLog, isNull);
    });

    test('uses the same dart:developer levels as the other packages', () {
      int level(NetHttpLogLevel l) => NetHttpLogRecord(
        level: l,
        message: '',
        time: DateTime(2026),
      ).developerLevel;
      expect(level(NetHttpLogLevel.error), 1000);
      expect(level(NetHttpLogLevel.warning), 900);
      expect(level(NetHttpLogLevel.info), 800);
      expect(level(NetHttpLogLevel.debug), 500);
    });
  });
}

class _ClosingClient extends http.BaseClient {
  _ClosingClient(this.onClose);

  final void Function() onClose;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      throw UnimplementedError();

  @override
  void close() => onClose();
}
