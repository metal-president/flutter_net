part of 'disk_store.dart';

// The in-memory index of a disk store and the records of its index file.
//
// Entries are packed in large byte buffers (segments), with maps from
// 32-bit hashes of ids and keys to their positions. There are no objects
// per entry: loading a large index creates few objects for the garbage
// collector to move, and an entry takes little more than its bytes. An
// entry is unpacked into a [_Meta] when it is used.

/// The bytes of the fixed fields of a packed entry.
const _fixedBytes = 104;

// The offsets of the fixed fields.
const _atAccessed = 0;
const _atRequest = 8;
const _atResponse = 16;
const _atStored = 24;
const _atSize = 32;
const _atFreshUntil = 40;
const _atStatus = 48;
const _atFlags = 52;
const _atEvictFirst = 56;
const _atDigest = 64;
// The size of the body file, which differs from the size of the body when
// the store encrypts.
const _atStoredSize = 72;
// The version of the entry's files, a part of their names: a new version
// gets new files, so that reads of the version before go on.
const _atVersion = 80;
// The neighbors in the order of use (positions plus one, 0 for none). They
// are rebuilt when the index is read, so their value in the file is unused.
const _atPrevious = 88;
const _atNext = 96;

const _flagAuthorized = 1;
const _flagFreshUntil = 2;
const _flagEvictFirst = 4;
const _flagDigest = 8;

/// The number of strings after the fixed fields.
const _stringCount = 7;

// The first byte of the index records.
const _putRecord = 0x70; // 'p': a packed entry
const _deleteRecord = 0x64; // 'd': an id
const _touchRecord = 0x74; // 't': a time (8 bytes) and an id

/// What the store keeps for an entry: the fields that caching decisions
/// need, in a compact form (a few hundred bytes). All headers are in the
/// headers file of the entry.
final class _Meta {
  _Meta({
    required this.id,
    required this.key,
    required this.url,
    required this.status,
    required this.reason,
    required this.headers,
    required this.vary,
    required this.requestTime,
    required this.responseTime,
    required this.storedAt,
    required this.lastAccessedAt,
    required this.size,
    required this.storedSize,
    required this.freshUntil,
    required this.digest,
    required this.ext,
    required this.authorized,
    required this.evictFirstAfter,
    required this.version,
  });

  factory _Meta.of(
    CacheEntry e, {
    required int version,
    int? size,
    int? storedSize,
    String? ext,
    String? digest,
  }) {
    final url = e.url.toString();
    return _Meta(
      id: e.id,
      key: e.key,
      url: url == e.key ? null : url,
      status: e.statusCode,
      reason: e.reasonPhrase,
      headers: _joinHeaders(e.headers),
      vary: e.varyValues.isEmpty ? null : _joinVary(e.varyValues),
      requestTime: e.requestTime.millisecondsSinceEpoch,
      responseTime: e.responseTime.millisecondsSinceEpoch,
      storedAt: e.storedAt.millisecondsSinceEpoch,
      lastAccessedAt: e.lastAccessedAt.millisecondsSinceEpoch,
      size: size ?? e.size,
      storedSize: storedSize ?? size ?? e.size,
      freshUntil: e.freshUntilOverride?.millisecondsSinceEpoch,
      digest: digest ?? e.digest,
      ext: _intern(ext ?? e.fileExtension),
      authorized: e.authorized,
      evictFirstAfter: e.evictFirstAfter?.millisecondsSinceEpoch,
      version: version,
    );
  }

  /// Unpacks the entry that starts at [start] of [bytes].
  factory _Meta.unpack(Uint8List bytes, ByteData view, int start) {
    final strings = _StringReader(bytes, start + _fixedBytes);
    final flags = bytes[start + _atFlags];
    return _Meta(
      id: strings.next()!,
      key: strings.next()!,
      url: strings.next(),
      reason: strings.next(),
      headers: strings.next()!,
      vary: strings.next(),
      ext: _intern(strings.next()),
      digest: flags & _flagDigest == 0
          ? null
          : _hex64(bytes, start + _atDigest),
      evictFirstAfter: flags & _flagEvictFirst == 0
          ? null
          : view.getInt64(start + _atEvictFirst, Endian.little),
      status: view.getInt32(start + _atStatus, Endian.little),
      requestTime: view.getInt64(start + _atRequest, Endian.little),
      responseTime: view.getInt64(start + _atResponse, Endian.little),
      storedAt: view.getInt64(start + _atStored, Endian.little),
      lastAccessedAt: view.getInt64(start + _atAccessed, Endian.little),
      size: view.getInt64(start + _atSize, Endian.little),
      storedSize: view.getInt64(start + _atStoredSize, Endian.little),
      freshUntil: flags & _flagFreshUntil == 0
          ? null
          : view.getInt64(start + _atFreshUntil, Endian.little),
      authorized: flags & _flagAuthorized != 0,
      version: view.getInt64(start + _atVersion, Endian.little),
    );
  }

  final String id;
  final String key;

  /// The URL, or null when it is the key.
  final String? url;
  final int status;
  final String? reason;

  /// The values of [_indexedNames] (empty when absent), joined by
  /// [_separator].
  final String headers;

  /// The Vary values, joined by [_separator], or null.
  final String? vary;
  final int requestTime;
  final int responseTime;
  final int storedAt;
  final int lastAccessedAt;
  final int size;

  /// The size of the body file.
  final int storedSize;
  final int? freshUntil;

  /// The digest of the body (see `CacheEntry.digest`), enough to tell
  /// whether a new body is the same.
  final String? digest;
  final String? ext;
  final bool authorized;
  final int? evictFirstAfter;

  /// The version of the entry's files (see [_atVersion]).
  final int version;

  /// The packed entry: the fixed fields, then the strings (id, key, url,
  /// reason, headers, vary, extension), each as its UTF-8 length plus one
  /// (0 for null) in 7-bit groups and its bytes.
  Uint8List pack() {
    final strings = [
      for (final s in [id, key, url, reason, headers, vary, ext])
        s == null ? null : utf8.encode(s),
    ];
    final digest = this.digest;
    final digestBits = digest != null && isEntryDigest(digest);
    final evictFirstAfter = this.evictFirstAfter;
    var length = _fixedBytes;
    for (final s in strings) {
      length += _varintLength(s == null ? 0 : s.length + 1) + (s?.length ?? 0);
    }
    final out = Uint8List(length);
    final freshUntil = this.freshUntil;
    final view = ByteData.sublistView(out);
    if (digestBits) {
      view
        ..setUint32(
          _atDigest,
          int.parse(digest.substring(0, 8), radix: 16),
          Endian.big,
        )
        ..setUint32(
          _atDigest + 4,
          int.parse(digest.substring(8), radix: 16),
          Endian.big,
        );
    }
    if (evictFirstAfter != null) {
      view.setInt64(_atEvictFirst, evictFirstAfter, Endian.little);
    }
    view
      ..setInt64(_atAccessed, lastAccessedAt, Endian.little)
      ..setInt64(_atRequest, requestTime, Endian.little)
      ..setInt64(_atResponse, responseTime, Endian.little)
      ..setInt64(_atStored, storedAt, Endian.little)
      ..setInt64(_atSize, size, Endian.little)
      ..setInt64(_atStoredSize, storedSize, Endian.little)
      ..setInt64(_atVersion, version, Endian.little)
      ..setInt64(_atFreshUntil, freshUntil ?? 0, Endian.little)
      ..setInt32(_atStatus, status, Endian.little)
      ..setUint8(
        _atFlags,
        (authorized ? _flagAuthorized : 0) |
            (freshUntil == null ? 0 : _flagFreshUntil) |
            (evictFirstAfter == null ? 0 : _flagEvictFirst) |
            (digestBits ? _flagDigest : 0),
      );
    var at = _fixedBytes;
    for (final s in strings) {
      at = _putVarint(out, at, s == null ? 0 : s.length + 1);
      if (s != null) {
        out.setRange(at, at + s.length, s);
        at += s.length;
      }
    }
    return out;
  }

  CacheEntry toEntry() {
    final freshUntil = this.freshUntil;
    return CacheEntry(
      id: id,
      key: key,
      url: Uri.parse(url ?? key),
      statusCode: status,
      reasonPhrase: reason,
      headers: _splitHeaders(headers),
      varyValues: vary == null ? const {} : _splitVary(vary!),
      requestTime: _time(requestTime),
      responseTime: _time(responseTime),
      storedAt: _time(storedAt),
      lastAccessedAt: _time(lastAccessedAt),
      size: size,
      freshUntilOverride: freshUntil == null ? null : _time(freshUntil),
      digest: digest,
      fileExtension: ext,
      authorized: authorized,
      hasAllHeaders: false,
      evictFirstAfter: evictFirstAfter == null ? null : _time(evictFirstAfter!),
    );
  }
}

/// The 8 bytes of [bytes] from [start] in lower-case hex.
String _hex64(Uint8List bytes, int start) {
  final codes = Uint8List(16);
  for (var i = 0; i < 8; i++) {
    final byte = bytes[start + i];
    codes[i * 2] = _hexDigits.codeUnitAt(byte >> 4);
    codes[i * 2 + 1] = _hexDigits.codeUnitAt(byte & 0xf);
  }
  return String.fromCharCodes(codes);
}

const _hexDigits = '0123456789abcdef';

int _varintLength(int value) {
  var n = 1;
  while (value >= 0x80) {
    value >>= 7;
    n++;
  }
  return n;
}

int _putVarint(Uint8List out, int at, int value) {
  while (value >= 0x80) {
    out[at++] = (value & 0x7f) | 0x80;
    value >>= 7;
  }
  out[at++] = value;
  return at;
}

/// Reads the strings of a packed entry.
final class _StringReader {
  _StringReader(this._bytes, this._at);

  final Uint8List _bytes;
  int _at;

  /// Goes past the next string without decoding it.
  void skip() {
    var length = 0;
    var shift = 0;
    for (;;) {
      final byte = _bytes[_at++];
      length |= (byte & 0x7f) << shift;
      if (byte < 0x80) break;
      shift += 7;
    }
    if (length > 0) _at += length - 1;
  }

  String? next() {
    var length = 0;
    var shift = 0;
    for (;;) {
      final byte = _bytes[_at++];
      length |= (byte & 0x7f) << shift;
      if (byte < 0x80) break;
      shift += 7;
    }
    if (length == 0) return null;
    final start = _at;
    _at += length - 1;
    return utf8.decode(
      Uint8List.sublistView(_bytes, start, _at),
      allowMalformed: true,
    );
  }
}

/// An id that is a plain file name: letters, digits, `-` and `_` (the ids
/// that `NetCache` makes are 64 hexadecimal digits).
final _plainId = RegExp(r'^[0-9A-Za-z_-]{1,128}$');

/// A file extension that is a plain part of a file name.
final _plainExtension = RegExp(r'^[a-z0-9]{1,10}$');

/// The names of devices on Windows, which are not files there, whatever
/// their extension.
final _windowsDevice = RegExp(
  r'^(con|prn|aux|nul|com[0-9]|lpt[0-9])$',
  caseSensitive: false,
);

/// Whether [id] and [ext] can be used in file names: they never lead out
/// of the directory of the store, or to a device.
bool _arePlainNames(String id, String? ext) =>
    _plainId.hasMatch(id) &&
    !_windowsDevice.hasMatch(id) &&
    (ext == null || _plainExtension.hasMatch(ext));

/// Whether the id and the file extension of the packed entry at
/// `bytes[start..end)` (see [_isPacked]) are plain names.
bool _hasPlainNames(Uint8List bytes, int start) {
  final reader = _StringReader(bytes, start + _fixedBytes);
  final id = reader.next();
  // After the id: the key, URL, reason, headers and Vary.
  for (var i = 0; i < 5; i++) {
    reader.skip();
  }
  return id != null && _arePlainNames(id, reader.next());
}

/// The [packed] entry of an index file of the version before
/// ([_formatVersionBefore]), whose Vary values are the values themselves,
/// with their hashes (see `varyValueHash`) instead: the same bytes
/// otherwise. [packed] itself when it has no Vary values to hash.
Uint8List _withHashedVary(Uint8List packed) {
  var at = _fixedBytes;
  int readLength() {
    var length = 0;
    var shift = 0;
    for (;;) {
      final byte = packed[at++];
      length |= (byte & 0x7f) << shift;
      if (byte < 0x80) break;
      shift += 7;
    }
    return length;
  }

  // Past the id, key, URL, reason and headers.
  for (var i = 0; i < 5; i++) {
    final length = readLength();
    if (length > 0) at += length - 1;
  }
  final varyStart = at;
  final length = readLength();
  if (length == 0) return packed;
  final valueStart = at;
  final varyEnd = at + length - 1;
  final joined = utf8.decode(
    Uint8List.sublistView(packed, valueStart, varyEnd),
    allowMalformed: true,
  );
  final hashed = utf8.encode(_joinVary(hashVaryValues(_splitVary(joined))));
  final out = Uint8List(
    varyStart +
        _varintLength(hashed.length + 1) +
        hashed.length +
        (packed.length - varyEnd),
  )..setRange(0, varyStart, packed);
  final next = _putVarint(out, varyStart, hashed.length + 1);
  out
    ..setRange(next, next + hashed.length, hashed)
    ..setRange(next + hashed.length, out.length, packed, varyEnd);
  return out;
}

/// Whether `bytes[start..end)` is a packed entry: the fixed fields and
/// its strings, which end exactly at [end], with an id, a key and headers.
bool _isPacked(Uint8List bytes, int start, int end) {
  var at = start + _fixedBytes;
  if (at > end) return false;
  for (var i = 0; i < _stringCount; i++) {
    var length = 0;
    var shift = 0;
    for (;;) {
      if (at >= end || shift > 28) return false;
      final byte = bytes[at++];
      length |= (byte & 0x7f) << shift;
      if (byte < 0x80) break;
      shift += 7;
    }
    // The id (0), key (1) and headers (4) are never null.
    if (length == 0 && (i == 0 || i == 1 || i == 4)) return false;
    if (length > 0) at += length - 1;
    if (at > end) return false;
  }
  return at == end;
}

/// The hash of [s] as of its UTF-8 bytes, like [_checksum] of them.
int _hashString(String s) {
  var hash = 0x811c9dc5;
  for (var i = 0; i < s.length; i++) {
    final unit = s.codeUnitAt(i);
    if (unit >= 0x80) {
      final bytes = utf8.encode(s);
      return _hashBytes(bytes, 0, bytes.length);
    }
    hash = ((hash ^ unit) * 0x01000193) & 0xffffffff;
  }
  return hash & _Entries.hashMask;
}

/// The hash of `bytes[start..end)` in the tables of [_Entries].
int _hashBytes(Uint8List bytes, int start, int end) =>
    _checksum(bytes, start, end) & _Entries.hashMask;

/// Whether `bytes[start..start + length)` is [s] in UTF-8.
bool _bytesEqual(Uint8List bytes, int start, int length, String s) {
  if (length == s.length) {
    var ascii = true;
    for (var i = 0; i < length; i++) {
      final unit = s.codeUnitAt(i);
      if (unit >= 0x80) {
        ascii = false;
        break;
      }
      if (bytes[start + i] != unit) return false;
    }
    if (ascii) return true;
  }
  final encoded = utf8.encode(s);
  if (encoded.length != length) return false;
  for (var i = 0; i < length; i++) {
    if (bytes[start + i] != encoded[i]) return false;
  }
  return true;
}

/// The entries of a store, packed in segments.
///
/// A position is the index of a segment times 2³² plus the offset of the
/// entry in it. At an offset, 4 bytes give the length of the packed entry
/// that follows. Segments are never reused (until [clear]), so a position
/// never names another entry. Replaced and removed entries leave garbage,
/// which [compactSome] removes one segment at a time.
final class _Entries {
  /// The size of a segment.
  static int segmentBytes = 256 * 1024;

  /// The garbage below which segments are not compacted.
  static int compactionThreshold = 1024 * 1024;

  /// The most bytes of entries that one [compactSome] moves (a fraction
  /// of a millisecond of work).
  static const compactionStep = 8 * 1024;

  /// The bits of the hashes that are used: fewer in tests, to make
  /// entries share hashes.
  static int hashMask = 0xffffffff;

  var _segments = <Uint8List?>[];
  var _views = <ByteData?>[];

  /// The bytes used in each segment.
  var _used = <int>[];

  /// The bytes of replaced and removed entries in each segment.
  var _garbageOf = <int>[];
  int _current = -1;
  int _garbage = 0;
  int _live = 0;

  /// The positions of the entries by the hash of their id, and of their
  /// key.
  var _byId = _HashTable();
  var _byKey = _HashTable();

  /// Entries recently unpacked, so that lookups of the same entries do not
  /// unpack them again.
  final _built = _BuiltEntries();

  /// The number of entries.
  int length = 0;

  /// The total size of the body files.
  int bytes = 0;

  /// While positive, positions must stay valid: segments are not compacted
  /// or dropped (an index compaction is reading them).
  int pins = 0;

  /// How many times the index was emptied ([clear], which drops every
  /// pin): who pinned it gives its pin back only while this is unchanged.
  int clears = 0;

  /// Whether the order of use and the entries to evict first are kept up
  /// to date. Off while another isolate reads an index file: [packLive]
  /// then sorts the entries once.
  bool trackOrder = true;

  /// The least and the most recently used entries, as positions plus one
  /// (0 when there are none). Each entry links to its neighbors in this
  /// order ([_atPrevious], [_atNext]), so that eviction takes the least
  /// recently used entries without sorting.
  int _head = 0;
  int _tail = 0;

  /// The entries with an eviction time ([_flagEvictFirst]) by that time:
  /// stale entries without validators, evicted before the others.
  var _due = _DueHeap();

  /// The number of entries with an eviction time.
  int _dueCount = 0;

  void clear() {
    _segments = [];
    _views = [];
    _used = [];
    _garbageOf = [];
    _current = -1;
    _garbage = 0;
    _live = 0;
    _compacting = -1;
    _compactedTo = 0;
    pins = 0;
    clears++;
    _head = 0;
    _tail = 0;
    _due = _DueHeap();
    _dueCount = 0;
    _byId = _HashTable();
    _byKey = _HashTable();
    _built.clear();
    length = 0;
    bytes = 0;
  }

  /// The bytes of the buffers and tables that hold the entries.
  int get memoryBytes {
    var total =
        _byId.hashes.lengthInBytes +
        _byId.slots.lengthInBytes +
        _byKey.hashes.lengthInBytes +
        _byKey.slots.lengthInBytes;
    for (final segment in _segments) {
      total += segment?.length ?? 0;
    }
    return total + _due.memoryBytes;
  }

  static int _segment(int pos) => pos >> 32;

  static int _offset(int pos) => pos & 0xffffffff;

  int _lengthAt(int pos) =>
      _views[_segment(pos)]!.getUint32(_offset(pos), Endian.little);

  /// Where the packed entry at [pos] starts in its segment.
  static int _start(int pos) => _offset(pos) + 4;

  /// The packed entry at [pos].
  Uint8List packedAt(int pos) {
    final start = _start(pos);
    return Uint8List.sublistView(
      _segments[_segment(pos)]!,
      start,
      start + _lengthAt(pos),
    );
  }

  _Meta metaAt(int pos) {
    final segment = _segment(pos);
    return _Meta.unpack(_segments[segment]!, _views[segment]!, _start(pos));
  }

  /// The entry at [pos], with only the indexed headers.
  CacheEntry entryAt(int pos) {
    final built = _built[pos];
    if (built != null &&
        built.lastAccessedAt.millisecondsSinceEpoch == accessedAt(pos)) {
      return built;
    }
    final entry = metaAt(pos).toEntry();
    _built[pos] = entry;
    return entry;
  }

  int accessedAt(int pos) =>
      _views[_segment(pos)]!.getInt64(_start(pos) + _atAccessed, Endian.little);

  /// The version of the files of the entry at [pos].
  int versionAt(int pos) => _int64At(pos, _atVersion);

  /// The size of the body file of the entry at [pos].
  int storedSizeAt(int pos) => _views[_segment(pos)]!.getInt64(
    _start(pos) + _atStoredSize,
    Endian.little,
  );

  // The id and the key of an entry: where their bytes start and how many.
  int _stringStart = 0;
  int _stringLength = 0;
  bool _stringIsNull = false;

  /// Sets [_stringStart] and [_stringLength] to the string that starts at
  /// [at] of [bytes] (its length, then its bytes), and returns where the
  /// next string starts.
  int _string(Uint8List bytes, int at) {
    var length = 0;
    var shift = 0;
    for (;;) {
      final byte = bytes[at++];
      length |= (byte & 0x7f) << shift;
      if (byte < 0x80) break;
      shift += 7;
    }
    _stringStart = at;
    _stringIsNull = length == 0;
    _stringLength = length == 0 ? 0 : length - 1;
    return at + _stringLength;
  }

  /// Whether the entry at [pos] was stored from an authorized request.
  bool authorizedAt(int pos) =>
      _segments[_segment(pos)]![_start(pos) + _atFlags] & _flagAuthorized != 0;

  /// The key of the entry at [pos].
  String keyAt(int pos) {
    final bytes = _segments[_segment(pos)]!;
    _string(bytes, _string(bytes, _start(pos) + _fixedBytes));
    return utf8.decode(
      Uint8List.sublistView(bytes, _stringStart, _stringStart + _stringLength),
      allowMalformed: true,
    );
  }

  /// The URL of the entry at [pos], as text.
  String urlAt(int pos) {
    final bytes = _segments[_segment(pos)]!;
    _string(bytes, _string(bytes, _string(bytes, _start(pos) + _fixedBytes)));
    // Not stored when it is the key.
    if (_stringIsNull) return keyAt(pos);
    return utf8.decode(
      Uint8List.sublistView(bytes, _stringStart, _stringStart + _stringLength),
      allowMalformed: true,
    );
  }

  /// What eviction needs of the entry at [pos], whose id is [id].
  EvictionCandidate candidateAt(int pos, String id) {
    final evictFirst = _evictFirstAt(pos);
    return _Candidate(
      id,
      keyAt(pos),
      _int64At(pos, _atSize),
      DateTime.fromMillisecondsSinceEpoch(accessedAt(pos), isUtc: true),
      evictFirst == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(evictFirst, isUtc: true),
    );
  }

  /// The file extension of the entry at [pos], or null.
  String? extAt(int pos) {
    final bytes = _segments[_segment(pos)]!;
    var at = _start(pos) + _fixedBytes;
    // After the id, key, URL, reason, headers and Vary.
    for (var i = 0; i < 7; i++) {
      at = _string(bytes, at);
    }
    if (_stringIsNull) return null;
    return _intern(
      utf8.decode(
        Uint8List.sublistView(
          bytes,
          _stringStart,
          _stringStart + _stringLength,
        ),
        allowMalformed: true,
      ),
    );
  }

  /// The id of the entry at [pos].
  String idAt(int pos) {
    final bytes = _segments[_segment(pos)]!;
    _string(bytes, _start(pos) + _fixedBytes);
    return utf8.decode(
      Uint8List.sublistView(bytes, _stringStart, _stringStart + _stringLength),
      allowMalformed: true,
    );
  }

  bool _idIs(int pos, String id) {
    final bytes = _segments[_segment(pos)]!;
    _string(bytes, _start(pos) + _fixedBytes);
    return _bytesEqual(bytes, _stringStart, _stringLength, id);
  }

  bool _keyIs(int pos, String key) {
    final bytes = _segments[_segment(pos)]!;
    _string(bytes, _string(bytes, _start(pos) + _fixedBytes));
    return _bytesEqual(bytes, _stringStart, _stringLength, key);
  }

  int _idHashAt(int pos) {
    final bytes = _segments[_segment(pos)]!;
    _string(bytes, _start(pos) + _fixedBytes);
    return _hashBytes(bytes, _stringStart, _stringStart + _stringLength);
  }

  int _keyHashAt(int pos) {
    final bytes = _segments[_segment(pos)]!;
    _string(bytes, _string(bytes, _start(pos) + _fixedBytes));
    return _hashBytes(bytes, _stringStart, _stringStart + _stringLength);
  }

  /// The position of the entry with [id], or null.
  int? find(String id) {
    final hash = _hashString(id);
    final table = _byId;
    final slots = table.slots;
    for (var i = hash & table.mask; slots[i] != 0; i = (i + 1) & table.mask) {
      if (table.hashes[i] == hash && _idIs(slots[i] - 1, id)) {
        return slots[i] - 1;
      }
    }
    return null;
  }

  bool contains(String id) => find(id) != null;

  /// The positions of the entries with [key].
  List<int> ofKey(String key) {
    final hash = _hashString(key);
    final table = _byKey;
    final slots = table.slots;
    final out = <int>[];
    for (var i = hash & table.mask; slots[i] != 0; i = (i + 1) & table.mask) {
      if (table.hashes[i] == hash && _keyIs(slots[i] - 1, key)) {
        out.add(slots[i] - 1);
      }
    }
    return out;
  }

  /// The positions of every entry.
  List<int> positions() => [
    for (final slot in _byId.slots)
      if (slot != 0) slot - 1,
  ];

  /// Makes room for [count] more entries, so that adding them does not
  /// rehash.
  void reserve(int count) {
    _byId.reserve(length + count);
    _byKey.reserve(length + count);
  }

  /// Sets the access time of the entry at [pos], which moves it in the
  /// order of use.
  void touch(int pos, int time) {
    _unlink(pos);
    _views[_segment(pos)]!.setInt64(
      _start(pos) + _atAccessed,
      time,
      Endian.little,
    );
    _link(pos);
  }

  /// The bytes of the record that stores the entry at [pos] (see
  /// [writePutFrame]).
  int putFrameBytes(int pos) => 9 + _lengthAt(pos);

  /// Writes the record that stores the entry at [pos] (as [_putFrame]
  /// does) into [out] at [at], and returns where it ends.
  int writePutFrame(int pos, Uint8List out, int at) {
    final length = _lengthAt(pos);
    final start = _start(pos);
    out[at + 8] = _putRecord;
    out.setRange(at + 9, at + 9 + length, _segments[_segment(pos)]!, start);
    final end = at + 9 + length;
    ByteData.sublistView(out, at, at + 8)
      ..setUint32(0, length + 1, Endian.little)
      ..setUint32(4, _checksum(out, at + 8, end), Endian.little);
    return end;
  }

  /// A copy of the packed entry at [pos] without the fields that change in
  /// place (the access time and the links), to tell whether it changed.
  Uint8List fieldsAt(int pos) {
    final packed = packedAt(pos);
    return Uint8List(packed.length - 24)
      ..setRange(0, _atPrevious - 8, packed, 8)
      ..setRange(_atPrevious - 8, packed.length - 24, packed, _fixedBytes);
  }

  int _int64At(int pos, int field) =>
      _views[_segment(pos)]!.getInt64(_start(pos) + field, Endian.little);

  void _setInt64At(int pos, int field, int value) => _views[_segment(pos)]!
      .setInt64(_start(pos) + field, value, Endian.little);

  bool _isDueEntry(int pos) =>
      _segments[_segment(pos)]![_start(pos) + _atFlags] & _flagEvictFirst != 0;

  /// The eviction time of the entry at [pos], if it has one.
  int? _evictFirstAt(int pos) =>
      _isDueEntry(pos) ? _int64At(pos, _atEvictFirst) : null;

  /// Links the entry at [pos] into the order of use, by its access time:
  /// after the last entry used at or before that time. Entries are mostly
  /// used now, so this rarely goes further than the end.
  void _link(int pos) {
    if (!trackOrder) return;
    final time = accessedAt(pos);
    var after = _tail;
    while (after != 0 && accessedAt(after - 1) > time) {
      after = _int64At(after - 1, _atPrevious);
    }
    final before = after == 0 ? _head : _int64At(after - 1, _atNext);
    _setInt64At(pos, _atPrevious, after);
    _setInt64At(pos, _atNext, before);
    if (after == 0) {
      _head = pos + 1;
    } else {
      _setInt64At(after - 1, _atNext, pos + 1);
    }
    if (before == 0) {
      _tail = pos + 1;
    } else {
      _setInt64At(before - 1, _atPrevious, pos + 1);
    }
  }

  /// Takes the entry at [pos] out of the order of use.
  void _unlink(int pos) {
    if (!trackOrder) return;
    final previous = _int64At(pos, _atPrevious);
    final next = _int64At(pos, _atNext);
    if (previous == 0) {
      _head = next;
    } else {
      _setInt64At(previous - 1, _atNext, next);
    }
    if (next == 0) {
      _tail = previous;
    } else {
      _setInt64At(next - 1, _atPrevious, previous);
    }
  }

  /// Points the neighbors of an entry moved to [pos] at its new position.
  void _relink(int pos) {
    if (!trackOrder) return;
    final previous = _int64At(pos, _atPrevious);
    final next = _int64At(pos, _atNext);
    if (previous == 0) {
      _head = pos + 1;
    } else {
      _setInt64At(previous - 1, _atNext, pos + 1);
    }
    if (next == 0) {
      _tail = pos + 1;
    } else {
      _setInt64At(next - 1, _atPrevious, pos + 1);
    }
  }

  /// The positions of the entries from the least to the most recently
  /// used.
  List<int> ordered() {
    if (!trackOrder) return positions();
    final out = List<int>.filled(length, 0);
    var i = 0;
    for (var link = _head; link != 0; link = _int64At(link - 1, _atNext)) {
      out[i++] = link - 1;
    }
    assert(i == length, 'the order of use has $i of $length entries');
    return out;
  }

  /// Notes that the entry at [pos], just added, may have an eviction time.
  /// [previousTime] is the eviction time of the entry it replaced.
  void _addDue(int pos, int? previousTime, {bool push = true}) {
    final time = _evictFirstAt(pos);
    if (time == null) return;
    _dueCount++;
    // The item of the replaced entry is still valid for this one.
    if (!push || time == previousTime) return;
    _due.push(time, _idHashAt(pos));
    if (_due.length > 2 * _dueCount + 64) _pruneDue();
  }

  /// The entries whose id has [hash] and whose eviction time is [time].
  Iterable<int> _dueAt(int hash, int time) sync* {
    final table = _byId;
    final slots = table.slots;
    for (var i = hash & table.mask; slots[i] != 0; i = (i + 1) & table.mask) {
      if (table.hashes[i] == hash && _evictFirstAt(slots[i] - 1) == time) {
        yield slots[i] - 1;
      }
    }
  }

  /// Drops the items of the heap that no entry matches any more, or that
  /// another item already matches.
  void _pruneDue() {
    final old = _due;
    final heap = _DueHeap();
    final claimed = <int>{};
    for (var i = 0; i < old.length; i++) {
      var keep = false;
      for (final pos in _dueAt(old.hashes[i], old.times[i])) {
        if (claimed.add(pos)) keep = true;
      }
      if (keep) heap.push(old.times[i], old.hashes[i]);
    }
    _due = heap;
  }

  /// Gives positions to [accept] in the order of eviction until it has
  /// accepted [count] of them: first the entries whose eviction time is not
  /// after [now] (the earliest first), then from the least recently used.
  /// [accept] returns whether it took the position.
  void evictionOrder(int count, int now, bool Function(int pos) accept) {
    assert(trackOrder, 'the order of use is not kept');
    var accepted = 0;
    final seen = <int>{};
    final popped = <(int, int)>[];
    while (accepted < count && _due.length > 0 && _due.times[0] <= now) {
      final time = _due.times[0];
      final hash = _due.hashes[0];
      _due.pop();
      var valid = false;
      for (final pos in _dueAt(hash, time)) {
        valid = true;
        if (seen.add(pos) && accepted < count && accept(pos)) accepted++;
      }
      if (valid) popped.add((time, hash));
    }
    // The entries are removed after this, which makes their items stale.
    for (final (time, hash) in popped) {
      _due.push(time, hash);
    }
    for (
      var link = _head;
      link != 0 && accepted < count;
      link = _int64At(link - 1, _atNext)
    ) {
      final pos = link - 1;
      if (!seen.contains(pos) && accept(pos)) accepted++;
    }
  }

  /// Adds the [packed] entry, replacing the entry with the same id, and
  /// returns its position.
  int add(Uint8List packed) {
    _string(packed, _fixedBytes);
    final idHash = _hashBytes(
      packed,
      _stringStart,
      _stringStart + _stringLength,
    );
    final previous = _findBytes(idHash, packed, _stringStart, _stringLength);
    int? previousTime;
    if (previous != null) {
      previousTime = _evictFirstAt(previous);
      remove(previous);
    }
    final pos = _append(packed, 0, packed.length);
    _byId.add(idHash, pos);
    _byKey.add(_keyHashAt(pos), pos);
    length++;
    bytes += storedSizeAt(pos);
    _link(pos);
    _addDue(pos, previousTime, push: trackOrder);
    return pos;
  }

  int? _findBytes(int hash, Uint8List id, int start, int length) {
    bool same(int pos) {
      final bytes = _segments[_segment(pos)]!;
      _string(bytes, _start(pos) + _fixedBytes);
      if (_stringLength != length) return false;
      for (var i = 0; i < length; i++) {
        if (bytes[_stringStart + i] != id[start + i]) return false;
      }
      return true;
    }

    final table = _byId;
    final slots = table.slots;
    for (var i = hash & table.mask; slots[i] != 0; i = (i + 1) & table.mask) {
      if (table.hashes[i] == hash && same(slots[i] - 1)) return slots[i] - 1;
    }
    return null;
  }

  /// Copies `packed[start..end)` to the end of the last segment (or of a
  /// new one) and returns its position.
  int _append(Uint8List packed, int start, int end) {
    final length = end - start;
    final needed = length + 4;
    var segment = _current;
    if (segment < 0 || _used[segment] + needed > _segments[segment]!.length) {
      // Small stores get small segments, so that little is unused.
      var size = 16 * 1024;
      while (size < segmentBytes && size < _live ~/ 4) {
        size *= 2;
      }
      final buffer = Uint8List(max(min(size, segmentBytes), needed));
      _segments.add(buffer);
      _views.add(ByteData.sublistView(buffer));
      _used.add(0);
      _garbageOf.add(0);
      segment = _current = _segments.length - 1;
    }
    final offset = _used[segment];
    _views[segment]!.setUint32(offset, length, Endian.little);
    _segments[segment]!.setRange(offset + 4, offset + needed, packed, start);
    _used[segment] = offset + needed;
    _live += needed;
    return segment << 32 | offset;
  }

  /// Removes the entry at [pos].
  void remove(int pos) {
    _unlink(pos);
    if (_isDueEntry(pos)) _dueCount--;
    _byId.remove(_idHashAt(pos), pos);
    _byKey.remove(_keyHashAt(pos), pos);
    _built.remove(pos);
    length--;
    bytes -= storedSizeAt(pos);
    final dead = _lengthAt(pos) + 4;
    final segment = _segment(pos);
    _garbageOf[segment] += dead;
    _garbage += dead;
    _live -= dead;
    if (pins == 0 &&
        segment != _current &&
        _garbageOf[segment] == _used[segment]) {
      _drop(segment);
    }
  }

  void _drop(int segment) {
    _garbage -= _garbageOf[segment];
    _segments[segment] = null;
    _views[segment] = null;
    _used[segment] = 0;
    _garbageOf[segment] = 0;
    if (segment == _compacting) _compacting = -1;
  }

  /// The segment being compacted, or -1, and how far.
  int _compacting = -1;
  int _compactedTo = 0;

  /// Whether some segments should be compacted.
  bool get needsCompaction =>
      pins == 0 &&
      (_compacting >= 0 ||
          (_garbage > compactionThreshold && _garbage > _live ~/ 2));

  /// Moves live entries of the segment with the most garbage to the end,
  /// at most about [compactionStep] of them, and drops the segment once
  /// they are all moved: a bounded amount of work.
  void compactSome() {
    if (!needsCompaction) return;
    if (_compacting < 0) {
      var worst = -1;
      for (var i = 0; i < _segments.length; i++) {
        if (i == _current || _segments[i] == null) continue;
        if (worst < 0 || _garbageOf[i] > _garbageOf[worst]) worst = i;
      }
      if (worst < 0 || _garbageOf[worst] == 0) return;
      _compacting = worst;
      _compactedTo = 0;
    }
    final segment = _compacting;
    final buffer = _segments[segment]!;
    final view = _views[segment]!;
    final used = _used[segment];
    final stop = min(used, _compactedTo + min(segmentBytes, compactionStep));
    var offset = _compactedTo;
    while (offset < stop) {
      final length = view.getUint32(offset, Endian.little);
      final pos = segment << 32 | offset;
      final idHash = _idHashAt(pos);
      if (_byId.contains(idHash, pos)) {
        final moved = _append(buffer, offset + 4, offset + 4 + length);
        // Still live, now at its new position.
        _live -= length + 4;
        _garbageOf[segment] += length + 4;
        _garbage += length + 4;
        _byId.replace(idHash, pos, moved);
        _byKey.replace(_keyHashAt(moved), pos, moved);
        _relink(moved);
        _built.move(pos, moved);
      }
      offset += 4 + length;
    }
    _compactedTo = offset;
    if (offset >= used) _drop(segment);
  }

  /// Adds [buffer], whose live entries were packed by [packLive], as a
  /// segment, and returns its index. The entries are indexed by
  /// [indexSome].
  int adopt(Uint8List buffer) {
    _segments.add(buffer);
    _views.add(ByteData.sublistView(buffer));
    _used.add(buffer.length);
    _garbageOf.add(0);
    _live += buffer.length;
    // New entries go to a new segment.
    _current = -1;
    return _segments.length - 1;
  }

  /// Adopts entries packed and indexed in another isolate (see
  /// [_parseIndexFile]), into empty entries.
  void adoptIndexed(_IndexData data) {
    assert(_segments.isEmpty, 'adoptIndexed needs empty entries');
    adopt(data.packed!.materialize().asUint8List());
    final tables = [for (final t in data.tables!) t.materialize()];
    _byId = _HashTable.of(
      tables[0].asUint32List(),
      tables[1].asInt64List(),
      data.entryCount,
    );
    _byKey = _HashTable.of(
      tables[2].asUint32List(),
      tables[3].asInt64List(),
      data.entryCount,
    );
    length = data.entryCount;
    bytes = data.bodyBytes;
    _head = data.head;
    _tail = data.tail;
    final due = data.due!;
    _due = _DueHeap.of(
      due[0].materialize().asInt64List(),
      due[1].materialize().asUint32List(),
      data.dueItems,
    );
    _dueCount = data.dueItems;
  }

  /// Indexes the entries of [segment] from [offset] for at most about
  /// [microseconds]. Returns where to continue, or -1 when done. The
  /// entries keep the links that [packLive] wrote.
  int indexSome(int segment, int offset, int microseconds) {
    final view = _views[segment]!;
    final used = _used[segment];
    final watch = Stopwatch()..start();
    var n = 0;
    while (offset < used) {
      if (++n % 64 == 0 && watch.elapsedMicroseconds > microseconds) {
        return offset;
      }
      final pos = segment << 32 | offset;
      _byId.add(_idHashAt(pos), pos);
      _byKey.add(_keyHashAt(pos), pos);
      length++;
      bytes += storedSizeAt(pos);
      _addDue(pos, null);
      offset += 4 + view.getUint32(offset, Endian.little);
    }
    return -1;
  }

  /// The live entries from the least to the most recently used, each as
  /// its length (4 bytes) and its packed bytes linked to its neighbors, in
  /// one buffer for [adopt] as its first segment.
  Uint8List packLive() {
    final all = trackOrder ? ordered() : _byAccess(positions());
    var total = 0;
    for (final pos in all) {
      total += 4 + _lengthAt(pos);
    }
    final out = Uint8List(total);
    final view = ByteData.sublistView(out);
    var at = 0;
    var previous = 0;
    for (final pos in all) {
      final packed = packedAt(pos);
      view.setUint32(at, packed.length, Endian.little);
      out.setRange(at + 4, at + 4 + packed.length, packed);
      final next = at + 4 + packed.length;
      view
        ..setInt64(at + 4 + _atPrevious, previous, Endian.little)
        ..setInt64(
          at + 4 + _atNext,
          next < total ? next + 1 : 0,
          Endian.little,
        );
      previous = at + 1;
      at = next;
    }
    return out;
  }

  /// [all] sorted by access time.
  List<int> _byAccess(List<int> all) {
    final count = all.length;
    if (count == 0) return all;
    var oldest = accessedAt(all[0]);
    for (final pos in all) {
      oldest = min(oldest, accessedAt(pos));
    }
    // Sorts numbers that hold the time and the index, which is faster than
    // sorting with a comparison function.
    const indexBits = 23;
    if (count >= 1 << indexBits) {
      return all..sort((a, b) => accessedAt(a).compareTo(accessedAt(b)));
    }
    const maxTime = (1 << (62 - indexBits)) - 1;
    final keys = Int64List(count);
    for (var i = 0; i < count; i++) {
      final time = min(accessedAt(all[i]) - oldest, maxTime);
      keys[i] = time << indexBits | i;
    }
    keys.sort();
    return [for (final key in keys) all[key & ((1 << indexBits) - 1)]];
  }
}

/// A binary min-heap of eviction times, each with the hash of the id of
/// its entry, in typed lists. Items are not removed with their entry: an
/// item is checked against the entries when it is used, and items that no
/// entry matches are dropped once they are as many as the valid ones.
final class _DueHeap {
  _DueHeap() : times = Int64List(16), hashes = Uint32List(16);

  _DueHeap.of(this.times, this.hashes, this.length);

  Int64List times;
  Uint32List hashes;
  int length = 0;

  int get memoryBytes => times.lengthInBytes + hashes.lengthInBytes;

  void push(int time, int hash) {
    if (length == times.length) {
      final capacity = max(16, length * 2);
      times = Int64List(capacity)..setRange(0, length, times);
      hashes = Uint32List(capacity)..setRange(0, length, hashes);
    }
    var i = length++;
    while (i > 0) {
      final parent = (i - 1) >> 1;
      if (times[parent] <= time) break;
      times[i] = times[parent];
      hashes[i] = hashes[parent];
      i = parent;
    }
    times[i] = time;
    hashes[i] = hash;
  }

  /// Removes the item with the earliest time.
  void pop() {
    final last = --length;
    if (last == 0) return;
    final time = times[last];
    final hash = hashes[last];
    var i = 0;
    for (;;) {
      var child = 2 * i + 1;
      if (child >= last) break;
      if (child + 1 < last && times[child + 1] < times[child]) child++;
      if (times[child] >= time) break;
      times[i] = times[child];
      hashes[i] = hashes[child];
      i = child;
    }
    times[i] = time;
    hashes[i] = hash;
  }
}

/// A table from 32-bit hashes to positions, where several positions may
/// have the same hash: open addressing with linear probing in typed lists,
/// so that it has no objects per entry and grows in one fast step.
final class _HashTable {
  _HashTable() {
    _allocate(16);
  }

  /// A table with the slots of another one (built in another isolate).
  _HashTable.of(this.hashes, this.slots, this._count) : mask = slots.length - 1;

  int mask = 0;
  Uint32List hashes = Uint32List(0);

  /// The position in each slot plus one, or 0 for an empty slot (so that
  /// a new table needs no filling).
  Int64List slots = Int64List(0);
  int _count = 0;

  int get count => _count;

  void _allocate(int capacity) {
    mask = capacity - 1;
    hashes = Uint32List(capacity);
    slots = Int64List(capacity);
  }

  /// Grows so that [count] positions fit at a load of at most one half.
  void reserve(int count) {
    if (count * 2 <= slots.length) return;
    var capacity = slots.length;
    while (capacity < count * 2) {
      capacity *= 2;
    }
    final oldHashes = hashes;
    final oldSlots = slots;
    _allocate(capacity);
    _count = 0;
    for (var i = 0; i < oldSlots.length; i++) {
      if (oldSlots[i] != 0) _insert(oldHashes[i], oldSlots[i] - 1);
    }
  }

  void _insert(int hash, int pos) {
    var i = hash & mask;
    while (slots[i] != 0) {
      i = (i + 1) & mask;
    }
    hashes[i] = hash;
    slots[i] = pos + 1;
    _count++;
  }

  /// Adds [pos] with [hash].
  void add(int hash, int pos) {
    if ((_count + 1) * 2 > slots.length) reserve(_count + 1);
    _insert(hash, pos);
  }

  int _slot(int hash, int pos) {
    for (var i = hash & mask; slots[i] != 0; i = (i + 1) & mask) {
      if (slots[i] == pos + 1 && hashes[i] == hash) return i;
    }
    return -1;
  }

  bool contains(int hash, int pos) => _slot(hash, pos) >= 0;

  void replace(int hash, int from, int to) {
    final i = _slot(hash, from);
    if (i >= 0) slots[i] = to + 1;
  }

  /// Removes [pos] with [hash], moving later slots back so that probes
  /// stay unbroken.
  void remove(int hash, int pos) {
    var hole = _slot(hash, pos);
    if (hole < 0) return;
    _count--;
    var j = hole;
    for (;;) {
      j = (j + 1) & mask;
      if (slots[j] == 0) break;
      final home = hashes[j] & mask;
      // An entry whose home is in the cyclic range (hole, j] must stay.
      final stays = hole <= j
          ? (home > hole && home <= j)
          : (home > hole || home <= j);
      if (stays) continue;
      hashes[hole] = hashes[j];
      slots[hole] = slots[j];
      hole = j;
    }
    slots[hole] = 0;
  }
}

/// A record of the index: its length and checksum (4 bytes each, little
/// endian), then [payload].
Uint8List _frameBytes(List<int> payload) {
  final out = Uint8List(8 + payload.length);
  out.setRange(8, out.length, payload);
  ByteData.sublistView(out)
    ..setUint32(0, payload.length, Endian.little)
    ..setUint32(4, _checksum(out, 8, out.length), Endian.little);
  return out;
}

/// The record that stores the [packed] entry.
Uint8List _putFrame(Uint8List packed) {
  final out = Uint8List(9 + packed.length);
  out[8] = _putRecord;
  out.setRange(9, out.length, packed);
  ByteData.sublistView(out)
    ..setUint32(0, packed.length + 1, Endian.little)
    ..setUint32(4, _checksum(out, 8, out.length), Endian.little);
  return out;
}

/// The payload of the record that stores the [packed] entry.
Uint8List _putPayload(Uint8List packed) => Uint8List(1 + packed.length)
  ..[0] = _putRecord
  ..setRange(1, 1 + packed.length, packed);

/// The payload of the record that removes the entry with [id].
Uint8List _deletePayload(String id) =>
    Uint8List.fromList([_deleteRecord, ...utf8.encode(id)]);

/// The payload of the record that sets the access time of the entry with
/// [id].
Uint8List _touchPayload(String id, int time) {
  final idBytes = utf8.encode(id);
  final payload = Uint8List(9 + idBytes.length)
    ..[0] = _touchRecord
    ..setRange(9, 9 + idBytes.length, idBytes);
  ByteData.sublistView(payload).setInt64(1, time, Endian.little);
  return payload;
}

/// The first record of the index, never encrypted. [cipher] is the
/// [StoreCipher.id] of an encrypting store.
Uint8List _headerRecord(String? cipher) => _frameBytes(
  utf8.encode(
    jsonEncode({
      'format': _formatName,
      'version': _formatVersion,
      'cipher': ?cipher,
    }),
  ),
);

/// FNV-1a (32 bits) of `bytes[start..end)`.
int _checksum(Uint8List bytes, int start, int end) {
  var hash = 0x811c9dc5;
  for (var i = start; i < end; i++) {
    hash = ((hash ^ bytes[i]) * 0x01000193) & 0xffffffff;
  }
  return hash;
}

/// What reading an index file found.
final class _IndexData {
  const _IndexData({
    required this.valid,
    this.packed,
    this.tables,
    this.entryCount = 0,
    this.bodyBytes = 0,
    this.head = 0,
    this.tail = 0,
    this.due,
    this.dueItems = 0,
    this.recordCount = 0,
    this.damaged = 0,
    this.undecryptable = 0,
    this.complete = true,
    this.migrated = false,
  });

  /// False when the file is empty or has another format or version.
  final bool valid;

  /// Whether the file is of the version before ([_formatVersionBefore]):
  /// its entries were read with the hashes of their Vary values (see
  /// [_withHashedVary]), and the file is to be written anew before
  /// anything is added to it.
  final bool migrated;

  /// The live entries packed by [_Entries.packLive], when the file was read
  /// in another isolate.
  final TransferableTypedData? packed;

  /// The hashes and slots of the id table, then of the key table, for
  /// [packed].
  final List<TransferableTypedData>? tables;

  /// The number of entries in [packed], and the total size of their bodies.
  final int entryCount;
  final int bodyBytes;

  /// The least and the most recently used entries of [packed] (positions
  /// plus one).
  final int head;
  final int tail;

  /// The times and hashes of the heap of eviction times, with [dueItems]
  /// items.
  final List<TransferableTypedData>? due;
  final int dueItems;

  /// The number of records, to know when to compact.
  final int recordCount;

  /// Records that could not be read.
  final int damaged;

  /// The [damaged] records that failed to decrypt.
  final int undecryptable;

  /// Whether the file ends after a whole record.
  final bool complete;
}

/// Reads the index file at [path] in another isolate, and returns its live
/// entries packed: receiving them is immediate, and they are indexed in
/// slices by the store.
_IndexData _parseIndexFile(String path, StoreCipher? cipher) {
  // Sorted once at the end instead.
  final entries = _Entries()..trackOrder = false;
  final replay = _IndexReplay(File(path).readAsBytesSync(), entries, cipher);
  replay.run(null);
  final data = replay.result();
  if (!data.valid) return data;
  // The live entries in one buffer, indexed here: the store only adopts
  // them.
  final packed = entries.packLive();
  final indexed = _Entries()..reserve(entries.length);
  indexed.indexSome(indexed.adopt(packed), 0, 1 << 62);
  final last = packed.isEmpty ? -1 : _lastOffset(packed);
  final due = indexed._due;
  TransferableTypedData transfer(TypedData data) =>
      TransferableTypedData.fromList([data]);
  return _IndexData(
    valid: true,
    packed: transfer(packed),
    tables: [
      transfer(indexed._byId.hashes),
      transfer(indexed._byId.slots),
      transfer(indexed._byKey.hashes),
      transfer(indexed._byKey.slots),
    ],
    entryCount: indexed.length,
    bodyBytes: indexed.bytes,
    head: packed.isEmpty ? 0 : 1,
    tail: last + 1,
    due: [
      transfer(Int64List.sublistView(due.times, 0, due.length)),
      transfer(Uint32List.sublistView(due.hashes, 0, due.length)),
    ],
    dueItems: due.length,
    recordCount: data.recordCount,
    damaged: data.damaged,
    undecryptable: data.undecryptable,
    complete: data.complete,
    migrated: data.migrated,
  );
}

/// The offset of the last entry of a buffer made by [_Entries.packLive].
int _lastOffset(Uint8List packed) {
  final view = ByteData.sublistView(packed);
  var offset = 0;
  for (;;) {
    final next = offset + 4 + view.getUint32(offset, Endian.little);
    if (next >= packed.length) return offset;
    offset = next;
  }
}

/// Replays the records of an index file into [_entries], in slices. A
/// record whose checksum does not match counts as damaged; a record cut off
/// at the end is dropped. Throws a [FormatException] when the file does not
/// start with a header record.
///
/// With [_cipher], each record after the header is decrypted; a record that
/// fails to decrypt counts as damaged (and as undecryptable). A header of
/// another cipher, or of none, makes the file invalid.
final class _IndexReplay {
  _IndexReplay(this._bytes, this._entries, [this._cipher])
    : _view = ByteData.sublistView(_bytes);

  final Uint8List _bytes;
  final ByteData _view;
  final _Entries _entries;
  final StoreCipher? _cipher;
  var _damaged = 0;
  var _undecryptable = 0;
  var _count = 0;
  var _offset = 0;
  var _complete = true;
  var _valid = true;
  var _done = false;

  /// Whether the file is of the version before (see
  /// [_IndexData.migrated]).
  var _migrating = false;

  /// Replays records for at most about [microseconds] (or all of them when
  /// null). Returns whether every record has been replayed.
  bool run(int? microseconds) {
    if (_done) return true;
    if (_bytes.isEmpty) {
      _valid = false;
      return _done = true;
    }
    final watch = microseconds == null ? null : (Stopwatch()..start());
    // Decrypting takes longer per record: the time is checked more often.
    final check = _cipher == null ? 63 : 3;
    var n = 0;
    while (_offset < _bytes.length) {
      if (watch != null &&
          ++n & check == 0 &&
          watch.elapsedMicroseconds > microseconds!) {
        return false;
      }
      if (!_next()) break;
    }
    if (_count == 0) {
      throw const FormatException('The cache index has no header');
    }
    return _done = true;
  }

  /// Replays one record. Returns false when the replay ends early.
  bool _next() {
    final bytes = _bytes;
    final offset = _offset;
    if (bytes.length - offset < 8) {
      _complete = false;
      return false;
    }
    final length = _view.getUint32(offset, Endian.little);
    final sum = _view.getUint32(offset + 4, Endian.little);
    final start = offset + 8;
    final end = start + length;
    if (end > bytes.length) {
      _complete = false;
      return false;
    }
    _offset = end;
    _count++;
    final valid = _checksum(bytes, start, end) == sum;
    if (_count == 1) {
      Object? header;
      try {
        if (valid) {
          header = utf8.decoder
              .fuse(json.decoder)
              .convert(Uint8List.sublistView(bytes, start, end));
        }
      } on FormatException {
        header = null;
      }
      if (header == null) {
        throw const FormatException('The cache index has no valid header');
      }
      if (header is! Map ||
          header['format'] != _formatName ||
          (header['version'] != _formatVersion &&
              header['version'] != _formatVersionBefore) ||
          header['cipher'] != _cipher?.id) {
        _valid = false;
        return false;
      }
      _migrating = header['version'] == _formatVersionBefore;
      return true;
    }
    if (!valid || length == 0) {
      _damaged++;
      return true;
    }
    final cipher = _cipher;
    if (cipher == null) {
      _apply(bytes, _view, start, end);
      return true;
    }
    final Uint8List plain;
    try {
      plain = cipher.decrypt(Uint8List.sublistView(bytes, start, end));
    } on Object {
      _damaged++;
      _undecryptable++;
      return true;
    }
    if (plain.isEmpty) {
      _damaged++;
    } else {
      _apply(plain, ByteData.sublistView(plain), 0, plain.length);
    }
    return true;
  }

  /// Applies the record payload `bytes[start..end)`.
  void _apply(Uint8List bytes, ByteData view, int start, int end) {
    String idAt(int from) => utf8.decode(
      Uint8List.sublistView(bytes, from, end),
      allowMalformed: true,
    );

    switch (bytes[start]) {
      // An id or an extension that is not a plain name would be a path to
      // another file: the record is damaged.
      case _putRecord
          when _isPacked(bytes, start + 1, end) &&
              _hasPlainNames(bytes, start + 1):
        final packed = Uint8List.sublistView(bytes, start + 1, end);
        _entries.add(_migrating ? _withHashedVary(packed) : packed);
      case _deleteRecord:
        final pos = _entries.find(idAt(start + 1));
        if (pos != null) _entries.remove(pos);
      case _touchRecord when end - start > 9:
        final pos = _entries.find(idAt(start + 9));
        if (pos != null) {
          _entries.touch(pos, view.getInt64(start + 1, Endian.little));
        }
      default:
        _damaged++;
    }
  }

  /// The result, once [run] returned true.
  _IndexData result() => !_valid
      ? const _IndexData(valid: false)
      : _IndexData(
          valid: true,
          recordCount: _count,
          damaged: _damaged,
          undecryptable: _undecryptable,
          complete: _complete,
          migrated: _migrating,
        );
}

/// An [EvictionCandidate] read from the index.
final class _Candidate implements EvictionCandidate {
  _Candidate(
    this.id,
    this.key,
    this.size,
    this.lastAccessedAt,
    this.evictFirstAfter,
  );

  @override
  final String id;
  @override
  final String key;
  @override
  final int size;
  @override
  final DateTime lastAccessedAt;
  @override
  final DateTime? evictFirstAfter;
}

/// The entries built last, by position: 128 sets of two slots, picked by a
/// hash of the position, where a new entry replaces the one of its set
/// used less recently. Finding or replacing one does not allocate.
final class _BuiltEntries {
  static const _sets = 128;

  final _positions = List<int>.filled(_sets * 2, -1);
  final _entries = List<CacheEntry?>.filled(_sets * 2, null);

  /// For each set, the slot (0 or 1) to replace next.
  final _victims = Uint8List(_sets);

  static int _set(int pos) =>
      (((pos ^ (pos >> 32)) * 0x9e3779b1) & 0xffffffff) >> 25;

  /// The slot that holds [pos] in [set], or -1.
  int _find(int set, int pos) {
    final first = set * 2;
    if (_positions[first] == pos) return first;
    if (_positions[first + 1] == pos) return first + 1;
    return -1;
  }

  CacheEntry? operator [](int pos) {
    final set = _set(pos);
    final slot = _find(set, pos);
    if (slot < 0) return null;
    _victims[set] = 1 - (slot & 1);
    return _entries[slot];
  }

  void operator []=(int pos, CacheEntry entry) {
    final set = _set(pos);
    var slot = _find(set, pos);
    if (slot < 0) slot = set * 2 + _victims[set];
    _positions[slot] = pos;
    _entries[slot] = entry;
    _victims[set] = 1 - (slot & 1);
  }

  void remove(int pos) {
    final set = _set(pos);
    final slot = _find(set, pos);
    if (slot < 0) return;
    _positions[slot] = -1;
    _entries[slot] = null;
    _victims[set] = slot & 1;
  }

  /// After the entry at [from] moved to [to].
  void move(int from, int to) {
    final entry = this[from];
    if (entry == null) return;
    remove(from);
    this[to] = entry;
  }

  void clear() {
    _positions.fillRange(0, _sets * 2, -1);
    _entries.fillRange(0, _sets * 2, null);
    _victims.fillRange(0, _sets, 0);
  }
}
