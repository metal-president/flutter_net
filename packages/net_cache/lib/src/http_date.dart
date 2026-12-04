import 'package:meta/meta.dart';

const _months = [
  'jan',
  'feb',
  'mar',
  'apr',
  'may',
  'jun',
  'jul',
  'aug',
  'sep',
  'oct',
  'nov',
  'dec',
];

const _weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

final _imfFixdate = RegExp(
  r'^[A-Za-z]{3},\s*(\d{1,2})\s+([A-Za-z]{3})\s+(\d{4})\s+'
  r'(\d{2}):(\d{2}):(\d{2})\s+GMT$',
);
final _rfc850 = RegExp(
  r'^[A-Za-z]+,\s*(\d{1,2})-([A-Za-z]{3})-(\d{2,4})\s+'
  r'(\d{2}):(\d{2}):(\d{2})\s+GMT$',
);
final _asctime = RegExp(
  r'^[A-Za-z]{3}\s+([A-Za-z]{3})\s+(\d{1,2})\s+'
  r'(\d{2}):(\d{2}):(\d{2})\s+(\d{4})$',
);

/// Parses an HTTP date (RFC 9110 5.6.7): IMF-fixdate, the obsolete RFC 850
/// format or asctime. Returns null when [value] is not a valid date. Never
/// throws.
@internal
DateTime? parseHttpDate(String? value) {
  if (value == null) return null;
  final text = value.trim();
  if (text.isEmpty) return null;
  int year;
  int month;
  int day;
  int hour;
  int minute;
  int second;
  RegExpMatch? m;
  if ((m = _imfFixdate.firstMatch(text)) != null) {
    day = int.parse(m![1]!);
    month = _month(m[2]!);
    year = int.parse(m[3]!);
    hour = int.parse(m[4]!);
    minute = int.parse(m[5]!);
    second = int.parse(m[6]!);
  } else if ((m = _rfc850.firstMatch(text)) != null) {
    day = int.parse(m![1]!);
    month = _month(m[2]!);
    year = int.parse(m[3]!);
    if (m[3]!.length == 2) {
      // RFC 9110: a two-digit year more than 50 years in the future is in
      // the past century.
      final now = DateTime.now().toUtc().year;
      year += (now ~/ 100) * 100;
      if (year > now + 50) year -= 100;
    }
    hour = int.parse(m[4]!);
    minute = int.parse(m[5]!);
    second = int.parse(m[6]!);
  } else if ((m = _asctime.firstMatch(text)) != null) {
    month = _month(m![1]!);
    day = int.parse(m[2]!);
    hour = int.parse(m[3]!);
    minute = int.parse(m[4]!);
    second = int.parse(m[5]!);
    year = int.parse(m[6]!);
  } else {
    return null;
  }
  if (month == 0 ||
      day < 1 ||
      day > 31 ||
      hour > 23 ||
      minute > 59 ||
      second > 60) {
    return null;
  }
  final date = DateTime.utc(
    year,
    month,
    day,
    hour,
    minute,
    second.clamp(0, 59),
  );
  // Reject dates such as 31 Feb, which DateTime would roll over.
  if (date.day != day || date.month != month) return null;
  return date;
}

int _month(String name) => _months.indexOf(name.toLowerCase()) + 1;

/// Formats [date] as an IMF-fixdate, such as
/// `Sun, 06 Nov 1994 08:49:37 GMT`.
@internal
String formatHttpDate(DateTime date) {
  final d = date.toUtc();
  String two(int n) => n.toString().padLeft(2, '0');
  final month = _months[d.month - 1];
  final monthName = '${month[0].toUpperCase()}${month.substring(1)}';
  return '${_weekdays[d.weekday - 1]}, ${two(d.day)} $monthName '
      '${d.year.toString().padLeft(4, '0')} '
      '${two(d.hour)}:${two(d.minute)}:${two(d.second)} GMT';
}
