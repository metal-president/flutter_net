import 'package:net_cache/net_cache.dart';
import 'package:net_cache/testing.dart';
import 'package:test/test.dart';

void main() {
  const url = 'https://example.com/a';
  final time = DateTime.utc(2026, 3, 1, 12);

  NetCache cache(List<NetLogRecord> records, LogLevel level) => NetCache(
    client: FakeNetwork()
      ..on(
        url,
        (_) =>
            FakeResponse.ok('body', headers: {'cache-control': 'max-age=60'}),
      ),
    clock: FakeClock(time).now,
    logLevel: level,
    onLog: records.add,
  );

  test('a record has the level, message, package, time and error', () async {
    final records = <NetLogRecord>[];
    final c = cache(records, LogLevel.debug);
    addTearDown(c.close);
    await c.get(Uri.parse(url));
    await c.flush();
    final stored = records.singleWhere((r) => r.message.startsWith('Stored'));
    expect(stored.level, LogLevel.debug);
    expect(stored.package, 'net_cache');
    expect(stored.time, time);
    expect(stored.error, isNull);
    expect(stored.toString(), startsWith('[debug] net_cache: Stored'));

    expect(await c.prefetch(Uri.parse('ftp://example.com/a')), isFalse);
    final failed = records.last;
    expect(failed.level, LogLevel.info);
    expect(failed.error, isNotNull);
    expect(failed.stackTrace, isNotNull);
  });

  test('messages above the level are dropped', () async {
    final records = <NetLogRecord>[];
    final c = cache(records, LogLevel.warning);
    addTearDown(c.close);
    await c.get(Uri.parse(url));
    await c.prefetch(Uri.parse('ftp://example.com/a'));
    expect(records, isEmpty);
  });

  test('the dart:developer levels are the same in every package', () {
    int level(LogLevel l) => NetLogRecord(
      level: l,
      message: '',
      package: 'net_cache',
      time: time,
    ).developerLevel;
    expect(level(LogLevel.error), 1000);
    expect(level(LogLevel.warning), 900);
    expect(level(LogLevel.info), 800);
    expect(level(LogLevel.debug), 500);
  });
}
