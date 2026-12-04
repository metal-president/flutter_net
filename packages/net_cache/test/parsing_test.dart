import 'package:net_cache/src/cache_control.dart';
import 'package:net_cache/src/http_date.dart';
import 'package:net_cache/src/keys.dart';
import 'package:test/test.dart';

void main() {
  group('CacheControl', () {
    test('parses directives case-insensitively', () {
      final cc = CacheControl.parse('Max-Age=60, NO-CACHE, private');
      expect(cc.maxAge, 60);
      expect(cc.noCache, isTrue);
      expect(cc.has('private'), isTrue);
    });

    test('unquotes values and ignores commas in quotes', () {
      final cc = CacheControl.parse('no-cache="Set-Cookie, Foo", max-age="30"');
      expect(cc.noCache, isTrue);
      expect(cc.argument('no-cache'), 'Set-Cookie, Foo');
      expect(cc.maxAge, 30);
    });

    test('keeps the first of duplicate directives', () {
      expect(CacheControl.parse('max-age=10, max-age=20').maxAge, 10);
    });

    test('reads an invalid delta-seconds as 0', () {
      expect(CacheControl.parse('max-age=abc').maxAge, 0);
      expect(CacheControl.parse('max-age=-1').maxAge, 0);
      expect(CacheControl.parse('max-age').maxAge, 0);
    });

    test('caps large delta-seconds', () {
      expect(
        CacheControl.parse('max-age=99999999999999').maxAge,
        maxDeltaSeconds,
      );
    });

    test('max-stale with and without a value', () {
      final unlimited = CacheControl.parse('max-stale');
      expect(unlimited.hasMaxStale, isTrue);
      expect(unlimited.maxStale, isNull);
      expect(CacheControl.parse('max-stale=5').maxStale, 5);
    });

    test('empty and malformed headers', () {
      expect(CacheControl.parse(null).isEmpty, isTrue);
      expect(CacheControl.parse(' , ,').isEmpty, isTrue);
      expect(CacheControl.parse('=5').isEmpty, isTrue);
    });
  });

  group('HTTP dates', () {
    final expected = DateTime.utc(1994, 11, 6, 8, 49, 37);

    test('parses the three formats', () {
      expect(parseHttpDate('Sun, 06 Nov 1994 08:49:37 GMT'), expected);
      expect(parseHttpDate('Sunday, 06-Nov-94 08:49:37 GMT'), expected);
      expect(parseHttpDate('Sun Nov  6 08:49:37 1994'), expected);
    });

    test('rejects invalid dates', () {
      for (final value in [
        '0',
        '-1',
        '',
        'tomorrow',
        'Sun, 31 Feb 2026 00:00:00 GMT',
        'Sun, 06 Nov 1994 25:00:00 GMT',
      ]) {
        expect(parseHttpDate(value), isNull, reason: value);
      }
    });

    test('formats IMF-fixdate', () {
      expect(formatHttpDate(expected), 'Sun, 06 Nov 1994 08:49:37 GMT');
      expect(
        parseHttpDate(formatHttpDate(DateTime.utc(2026, 3, 1))),
        DateTime.utc(2026, 3, 1),
      );
    });
  });

  group('keys', () {
    test('normalizes the scheme, host, port and fragment', () {
      expect(
        normalizeUrl(Uri.parse('HTTPS://Example.COM:443/a?b=1#frag')),
        'https://example.com/a?b=1',
      );
      expect(
        normalizeUrl(Uri.parse('http://example.com:80')),
        'http://example.com/',
      );
      expect(
        normalizeUrl(Uri.parse('http://example.com:8080/x')),
        'http://example.com:8080/x',
      );
    });

    test('keeps the query and its order', () {
      expect(
        normalizeUrl(Uri.parse('https://e.com/p?b=2&a=1')),
        'https://e.com/p?b=2&a=1',
      );
    });

    test('trims URL strings and keeps other keys as they are', () {
      expect(
        normalizeKey('  https://Example.com/a  '),
        'https://example.com/a',
      );
      expect(normalizeKey('avatars/42'), 'avatars/42');
    });

    test('rejects invalid request URLs', () {
      expect(parseRequestUrl(null), isNull);
      expect(parseRequestUrl(''), isNull);
      expect(parseRequestUrl('not a url'), isNull);
      expect(parseRequestUrl('ftp://example.com/a'), isNull);
      expect(parseRequestUrl('https:///path'), isNull);
      expect(parseRequestUrl(' https://example.com/a '), isNotNull);
    });

    test('entry ids depend on the key and the Vary values', () {
      final a = entryId('k', {'accept': 'a'});
      expect(a, hasLength(64));
      expect(entryId('k', {'accept': 'a'}), a);
      expect(entryId('k', {'accept': 'b'}), isNot(a));
      expect(
        entryId('k', {'accept': null}),
        isNot(entryId('k', {'accept': ''})),
      );
    });

    test('a request body digest makes another variant of the same key', () {
      // The identifier of a GET entry must never change: stored entries
      // are found by it.
      expect(
        entryId('https://example.com/a', const {}),
        '2dce0a4c50441bfccfa9caf4b58c3cba6e06c420505dd829f0436de1aa44baac',
      );
      final plain = entryId('k', {'accept': 'a'});
      final one = entryId('k', {'accept': 'a'}, bodyDigest: 'aa');
      expect(one, hasLength(64));
      expect(one, isNot(plain));
      expect(entryId('k', {'accept': 'a'}, bodyDigest: 'bb'), isNot(one));
      expect(entryId('k', {'accept': 'a'}, bodyDigest: 'aa'), one);
    });

    test('file extensions', () {
      expect(fileExtension(contentType: 'image/jpeg'), 'jpg');
      expect(fileExtension(contentType: 'video/mp4; codecs="avc1"'), 'mp4');
      expect(
        fileExtension(contentType: 'application/pdf;charset=binary'),
        'pdf',
      );
      expect(
        fileExtension(
          contentType: 'application/octet-stream',
          url: Uri.parse('https://e.com/v/clip.MOV?x=1'),
        ),
        'mov',
      );
      expect(fileExtension(preferred: '.M4A', contentType: 'video/mp4'), 'm4a');
      expect(fileExtension(url: Uri.parse('https://e.com/file')), isNull);
      expect(
        fileExtension(
          contentType: 'bad type',
          url: Uri.parse('https://e.com/a.png'),
        ),
        'png',
      );
      expect(fileExtension(preferred: '../../x'), isNull);
    });
  });
}
