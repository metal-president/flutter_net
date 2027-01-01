import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:net_cache/io.dart';
import 'package:net_cache/net_cache.dart';
import 'package:net_cache/src/byte_range.dart';
import 'package:test/test.dart';

import 'helpers.dart';

void main() {
  late Harness h;

  setUp(() => h = Harness());
  tearDown(() => h.close());

  Future<CachedResponse> range(String value, [Map<String, String>? more]) =>
      h.get(headers: {'range': value, ...?more});

  Future<void> store({Map<String, String> headers = const {}}) async {
    h.respond(
      200,
      body: '0123456789',
      headers: {'cache-control': 'max-age=60', ...headers},
    );
    await h.get();
  }

  group('a single range of a stored response', () {
    for (final (value, body, contentRange) in [
      ('bytes=2-5', '2345', 'bytes 2-5/10'),
      ('bytes=0-0', '0', 'bytes 0-0/10'),
      ('bytes=7-', '789', 'bytes 7-9/10'),
      ('bytes=5-100', '56789', 'bytes 5-9/10'),
      ('bytes=-3', '789', 'bytes 7-9/10'),
      ('bytes=-20', '0123456789', 'bytes 0-9/10'),
      ('BYTES = 1 - 2', '12', 'bytes 1-2/10'),
    ]) {
      test('$value gives a 206 from the stored body', () async {
        await store();
        final r = await range(value);
        expect(r.statusCode, 206);
        expect(r.body, body);
        expect(r.headers['content-range'], contentRange);
        expect(r.headers['content-length'], '${body.length}');
        expect(r.contentLength, body.length);
        expect(r.cacheInfo.source, CacheSource.cache);
        expect(h.requests, 1);
      });
    }

    for (final value in ['bytes=10-', 'bytes=20-30', 'bytes=-0']) {
      test('$value outside the body gives a 416', () async {
        await store();
        final r = await range(value);
        expect(r.statusCode, 416);
        expect(r.body, isEmpty);
        expect(r.headers['content-range'], 'bytes */10');
        expect(h.requests, 1);
      });
    }

    test('of an empty body gives a 416', () async {
      h.respond(200, body: '', headers: {'cache-control': 'max-age=60'});
      await h.get();
      final r = await range('bytes=0-');
      expect(r.statusCode, 416);
      expect(r.headers['content-range'], 'bytes */0');
    });

    test('of a stored response that is not a 200 returns it whole', () async {
      h.respond(203, body: 'abc', headers: {'cache-control': 'max-age=60'});
      await h.get();
      final r = await range('bytes=0-0');
      expect(r.statusCode, 203);
      expect(r.body, 'abc');
    });

    test('is read from a DiskStore without reading the whole body', () async {
      final root = await Directory.systemTemp.createTemp('net_cache_range');
      // The store closes before its directory goes: Windows refuses to
      // delete files that are open.
      addTearDown(() async {
        await h.close();
        await root.delete(recursive: true);
      });
      await h.close();
      h = Harness(
        store: DiskStore(root, maxBytes: 1 << 24, flushDelay: Duration.zero),
      );
      final random = Random(1);
      final body = Uint8List.fromList([
        for (var i = 0; i < 3 << 20; i++) random.nextInt(256),
      ]);
      h.respond(200, body: body, headers: {'cache-control': 'max-age=60'});
      await h.get();
      const start = 1234567;
      const end = 2345678;
      final r = await range('bytes=$start-$end');
      expect(r.statusCode, 206);
      expect(r.bodyBytes, body.sublist(start, end + 1));
      final tail = await range('bytes=-5');
      expect(tail.bodyBytes, body.sublist(body.length - 5));
    }, testOn: 'vm');

    test('is answered from a stale response offline', () async {
      await store();
      h.clock.advance(const Duration(minutes: 2));
      h.network.offline = true;
      final r = await range('bytes=0-1');
      expect(r.statusCode, 206);
      expect(r.body, '01');
      expect(r.cacheInfo.staleReason, StaleReason.offline);
    });

    test(
      'is answered after a 304 to a revalidation without the range',
      () async {
        await store(headers: {'etag': '"1"'});
        h.clock.advance(const Duration(minutes: 2));
        h.respond(304, headers: {'etag': '"1"', 'cache-control': 'max-age=60'});
        final r = await range('bytes=3-4');
        expect(r.statusCode, 206);
        expect(r.body, '34');
        expect(r.cacheInfo.source, CacheSource.revalidated);
        final sent = h.network.requests.last;
        expect(sent.headers.containsKey('range'), isFalse);
        expect(sent.headers['if-none-match'], '"1"');
      },
    );

    test('a 200 to the revalidation is stored, and the range answered from '
        'it', () async {
      await store(headers: {'etag': '"1"'});
      h.clock.advance(const Duration(minutes: 2));
      h.respond(
        200,
        body: 'abcdefghij',
        headers: {'etag': '"2"', 'cache-control': 'max-age=60'},
      );
      final r = await range('bytes=3-4');
      expect(r.statusCode, 206);
      expect(r.body, 'de');
      expect(r.headers['content-range'], 'bytes 3-4/10');
      expect(r.headers['content-length'], '2');
      await settle();
      expect((await h.cache.entries()).single.etag, '"2"');
      expect((await h.get()).body, 'abcdefghij');
      expect(h.requests, 2);
    });

    test('a 200 to the revalidation gives a 416 for a range outside it, and '
        'is stored', () async {
      await store(headers: {'etag': '"1"'});
      h.clock.advance(const Duration(minutes: 2));
      h.respond(200, body: 'abc', headers: {'cache-control': 'max-age=60'});
      final r = await range('bytes=5-');
      expect(r.statusCode, 416);
      expect(r.headers['content-range'], 'bytes */3');
      await settle();
      expect((await h.get()).body, 'abc');
      expect(h.requests, 2);
    });

    test('a 416 from a stale response tells it is stale', () async {
      await store();
      h.clock.advance(const Duration(minutes: 2));
      h.network.offline = true;
      final r = await range('bytes=50-');
      expect(r.statusCode, 416);
      expect(r.cacheInfo.staleReason, StaleReason.offline);
      expect(h.cache.stats.staleServed, 1);
    });

    test('a position too large for a number means past the end', () async {
      await store();
      expect((await range('bytes=8-99999999999999999999')).body, '89');
      expect((await range('bytes=99999999999999999999-')).statusCode, 416);
      expect((await range('bytes=-99999999999999999999')).body, '0123456789');
      expect(h.requests, 1);
    });

    test('a background revalidation does not send the range', () async {
      await store(
        headers: {
          'etag': '"1"',
          'cache-control': 'max-age=60, stale-while-revalidate=600',
        },
      );
      h.clock.advance(const Duration(minutes: 2));
      h.respond(304, headers: {'etag': '"1"'});
      final r = await h.get(headers: {'Range': 'bytes=0-1'});
      expect(r.statusCode, 206);
      expect(r.cacheInfo.source, CacheSource.staleWhileRevalidate);
      await settle();
      final sent = h.network.requests.last;
      expect(
        sent.headers.keys.map((name) => name.toLowerCase()),
        isNot(contains('range')),
      );
      expect(sent.headers['if-none-match'], '"1"');
    });
  });

  group('each form of a value, for a stored body of 10 bytes:', () {
    for (final MapEntry(key: form, value: values) in const {
      'several ranges': [
        ('bytes=0-1,4-5', 200, 'server', null),
        ('bytes=0-1, 4-5', 200, 'server', null),
        ('bytes=0-0,5-,-2', 200, 'server', null),
        ('bytes=-1,-2', 200, 'server', null),
        ('bytes=0-1,', 200, 'server', null),
        ('bytes=,0-1', 200, 'server', null),
      ],
      'without an end': [
        ('bytes=0-', 206, '0123456789', 'bytes 0-9/10'),
        ('bytes=9-', 206, '9', 'bytes 9-9/10'),
        ('bytes=10-', 416, '', 'bytes */10'),
        ('bytes=4 -', 206, '456789', 'bytes 4-9/10'),
        ('bytes=4- ', 206, '456789', 'bytes 4-9/10'),
      ],
      'from the end': [
        ('bytes=-1', 206, '9', 'bytes 9-9/10'),
        ('bytes=-10', 206, '0123456789', 'bytes 0-9/10'),
        ('bytes=-11', 206, '0123456789', 'bytes 0-9/10'),
        ('bytes=-0', 416, '', 'bytes */10'),
        ('bytes=- 3', 206, '789', 'bytes 7-9/10'),
      ],
      'with a number that is too large': [
        ('bytes=8-999999999999999', 206, '89', 'bytes 8-9/10'),
        ('bytes=8-9999999999999999', 206, '89', 'bytes 8-9/10'),
        ('bytes=8-9007199254740993', 206, '89', 'bytes 8-9/10'),
        ('bytes=8-9223372036854775808', 206, '89', 'bytes 8-9/10'),
        ('bytes=8-18446744073709551616', 206, '89', 'bytes 8-9/10'),
        ('bytes=999999999999999-', 416, '', 'bytes */10'),
        ('bytes=18446744073709551616-', 416, '', 'bytes */10'),
        (
          'bytes=18446744073709551616-18446744073709551617',
          416,
          '',
          'bytes */10',
        ),
        ('bytes=18446744073709551617-5', 200, 'server', null),
        ('bytes=-999999999999999', 206, '0123456789', 'bytes 0-9/10'),
        ('bytes=-18446744073709551616', 206, '0123456789', 'bytes 0-9/10'),
      ],
      'that is none': [
        ('bytes=5-2', 200, 'server', null),
        ('bytes=-', 200, 'server', null),
        ('bytes=', 200, 'server', null),
        ('bytes', 200, 'server', null),
        ('bytes=a-b', 200, 'server', null),
        ('bytes=1-2-3', 200, 'server', null),
        ('bytes=--1', 200, 'server', null),
        ('bytes=+1-2', 200, 'server', null),
        ('bytes=0x1-2', 200, 'server', null),
        ('bytes=1.0-2', 200, 'server', null),
        ('bytes 0-1', 200, 'server', null),
        ('items=0-1', 200, 'server', null),
        ('bytes=0\u20131', 200, 'server', null),
        ('bytes=\u0662-\u0665', 200, 'server', null),
        ('', 200, 'server', null),
      ],
    }.entries) {
      test(form, () async {
        for (final (value, status, body, contentRange) in values) {
          final h = Harness();
          addTearDown(h.close);
          h.respond(
            200,
            body: '0123456789',
            headers: {'cache-control': 'max-age=60'},
          );
          await h.get();
          h.respond(200, body: 'server');
          final r = await h.get(headers: {'range': value});
          expect(
            (r.statusCode, r.body, r.headers['content-range']),
            (status, body, contentRange),
            reason: value,
          );
          // What is no single range goes to the server as it is.
          expect(h.requests, status == 200 ? 2 : 1, reason: value);
          expect(
            h.network.requests.last.headers['range'],
            status == 200 ? value : null,
            reason: value,
          );
        }
      });
    }
  });

  group('spaces in a Range value', () {
    // Around each part of the value, and around all of them.
    const places = {
      'before the unit': (1, 0, 0, 0, 0, 0),
      'after the unit': (0, 1, 0, 0, 0, 0),
      'after the =': (0, 0, 1, 0, 0, 0),
      'before the -': (0, 0, 0, 1, 0, 0),
      'after the -': (0, 0, 0, 0, 1, 0),
      'at the end': (0, 0, 0, 0, 0, 1),
      'everywhere': (1, 1, 1, 1, 1, 1),
    };

    String write(
      (int, int, int, int, int, int) place,
      int count, {
      String space = ' ',
      String first = '2',
      String last = '5',
      String end = '',
    }) {
      String at(int times) => space * (times * count);
      final (unit, equals, start, before, after, tail) = place;
      return '${at(unit)}bytes${at(equals)}=${at(start)}$first${at(before)}-'
          '${at(after)}$last${at(tail)}$end';
    }

    for (final MapEntry(key: name, value: place) in places.entries) {
      test('$name do not change the range', () async {
        await store();
        for (final space in [' ', '\t']) {
          for (final count in [1, 3, 50000]) {
            for (final (first, last, body) in [
              ('2', '5', '2345'),
              ('7', '', '789'),
              ('', '3', '789'),
            ]) {
              final r = await range(
                write(place, count, space: space, first: first, last: last),
              );
              expect(r.statusCode, 206);
              expect(r.body, body);
            }
          }
        }
        expect(h.requests, 1);
      });

      test('$name: another value is sent to the server as it is', () async {
        // Not a range: a sign too many at the end, or no number at all.
        for (final (first, last, end) in [
          ('2', '5', 'x'),
          ('2', '', 'x'),
          ('', '5', 'x'),
          ('', '', ''),
          ('', '', 'x'),
        ]) {
          final value = write(place, 50000, first: first, last: last, end: end);
          final watch = Stopwatch()..start();
          final parsed = ByteRange.parse(value);
          // Some milliseconds.
          expect(watch.elapsed, lessThan(const Duration(seconds: 2)));
          expect(parsed, isNull);
        }
        h.respond(200, body: 'all');
        final value = write(place, 50000, end: 'x');
        expect((await range(value)).body, 'all');
        expect(h.network.requests.last.headers['range'], value);
      });
    }

    test('numbers of any length are read as well', () {
      final digits = '9' * 6000000;
      // Larger than any stored body.
      for (final (value, range) in [
        ('bytes=$digits-', (9007199254740991, null, null)),
        ('bytes=1-$digits', (1, 9007199254740991, null)),
        ('bytes=-$digits', (null, null, 9007199254740991)),
        ('bytes=1-${digits}x', null),
        ('bytes=$digits', null),
      ]) {
        final watch = Stopwatch()..start();
        final parsed = ByteRange.parse(value);
        expect(watch.elapsed, lessThan(const Duration(seconds: 2)));
        expect(
          parsed == null ? null : (parsed.first, parsed.last, parsed.suffix),
          range,
        );
      }
    });

    test('are the characters that a RegExp takes for spaces', () {
      final space = RegExp(r'\s');
      for (var char = 0; char < 0x10000; char++) {
        final text = String.fromCharCode(char);
        expect(
          ByteRange.parse('${text}bytes=2-') != null,
          space.hasMatch(text),
          reason: 'U+${char.toRadixString(16)}',
        );
      }
    });

    test('of a Content-Range are read as well', () {
      final spaces = ' ' * 500000;
      for (final (value, range) in [
        ('${spaces}bytes${spaces}1-2/3$spaces', (first: 1, last: 2, length: 3)),
        ('${spaces}bytes${spaces}1-2/3${spaces}x', null),
        ('bytes${spaces}x', null),
        ('${spaces}x', null),
      ]) {
        final watch = Stopwatch()..start();
        expect(parseContentRange(value), range);
        expect(watch.elapsed, lessThan(const Duration(seconds: 2)));
      }
    });
  });

  group('sliceBody', () {
    Stream<List<int>> chunks() => Stream.fromIterable([
      [0, 1, 2],
      [3, 4, 5, 6],
      [7, 8, 9],
    ]);

    Future<List<int>> collect(Stream<List<int>> s) async => [
      for (final chunk in await s.toList()) ...chunk,
    ];

    test('returns the bytes across chunks', () async {
      expect(await collect(sliceBody(chunks(), 2, 8)), [2, 3, 4, 5, 6, 7]);
      expect(
        await collect(sliceBody(chunks(), 0, 10)),
        List.generate(10, (i) => i),
      );
      expect(await collect(sliceBody(chunks(), 4, 4)), isEmpty);
    });

    test('cancels the body once the end is reached', () async {
      var cancelled = false;
      final source = StreamController<List<int>>(
        onCancel: () => cancelled = true,
      );
      source
        ..add([0, 1, 2])
        ..add([3, 4]);
      expect(await collect(sliceBody(source.stream, 1, 3)), [1, 2]);
      expect(cancelled, isTrue);
      await source.close();
    });

    test('with drainRest, reads the body to its end', () async {
      var cancelled = false;
      final source = StreamController<List<int>>(
        onCancel: () => cancelled = true,
      );
      source.add([0, 1, 2]);
      expect(await collect(sliceBody(source.stream, 0, 2, drainRest: true)), [
        0,
        1,
      ]);
      expect(cancelled, isFalse);
      expect(source.hasListener, isTrue);
      source.add([3, 4]);
      await source.close();
    });

    test(
      'cancelling the slice cancels the body, even with drainRest',
      () async {
        var cancelled = false;
        final source = StreamController<List<int>>(
          onCancel: () => cancelled = true,
        );
        source.add([0, 1, 2]);
        final sub = sliceBody(
          source.stream,
          0,
          100,
          drainRest: true,
        ).listen((_) {});
        await settle();
        await sub.cancel();
        expect(cancelled, isTrue);
        await source.close();
      },
    );
  });

  group('is sent to the server as it is', () {
    for (final value in ['bytes=0-1,4-5', 'items=0-1', 'bytes=5-2', 'x']) {
      test('for $value', () async {
        await store();
        h.respond(206, body: 'partial');
        final r = await range(value);
        expect(r.body, 'partial');
        expect(h.network.requests.last.headers['range'], value);
      });
    }

    test('with If-Range', () async {
      await store(headers: {'etag': '"1"'});
      h.respond(206, body: 'partial');
      final r = await range('bytes=0-1', {'if-range': '"1"'});
      expect(r.body, 'partial');
      expect(h.requests, 2);
    });

    test('when nothing is stored, and the 206 is not stored', () async {
      h.respond(
        206,
        body: '23',
        headers: {
          'content-range': 'bytes 2-3/10',
          'cache-control': 'max-age=60',
        },
      );
      final r = await range('bytes=2-3');
      expect(r.statusCode, 206);
      expect(r.body, '23');
      expect(r.cacheInfo.isStored, isFalse);
      expect(await h.cache.count(), 0);
      expect(h.network.requests.single.headers['range'], 'bytes=2-3');
    });
  });
}
