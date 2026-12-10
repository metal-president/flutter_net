import 'dart:typed_data';

/// The digest of a stored body (`CacheEntry.digest`): a 64-bit hash as 16
/// lower-case hex digits, the same whatever chunks the body arrives
/// in, and the same on the VM, in JavaScript and in WebAssembly.
///
/// It is used for two things only: to tell whether a new body is the same
/// as the stored one, and to tell versions of a body apart. It is not a
/// cryptographic hash and not for security (nothing checks a body against
/// it). It uses no secret key: it starts from fixed, public constants, so
/// someone who chooses the bodies can make two with the same value. Two
/// different bodies that were not made for it have the same value with a
/// chance of about 1 in 2^64.
///
/// It uses the HalfSipHash round function: the body is mixed as 32-bit
/// little-endian words into four 32-bit values, with fixed, public
/// constants as its key, with one round per word and three rounds for
/// each half of the 64-bit result, and the whole length of the body is
/// mixed in as two more words. Because of the length words, its output is
/// not that of HalfSipHash with the same key. The round has only 32-bit
/// additions, rotations and exclusive ors, which JavaScript computes
/// exactly and fast.
///
/// HalfSipHash is the variant of SipHash with 32-bit words, defined at
/// https://github.com/veorq/SipHash; SipHash is described in Jean-Philippe
/// Aumasson and Daniel J. Bernstein, "SipHash: a fast short-input PRF"
/// (2012), https://eprint.iacr.org/2012/351. The implementation here is
/// the package's own.
final class BodyDigest {
  static const _mask = 0xffffffff;

  // The key, which is public: "net_" and "cach".
  int _v0 = 0x6e65745f;
  int _v1 = 0x63616368 ^ 0xee;
  int _v2 = 0x6c796765 ^ 0x6e65745f;
  int _v3 = 0x74656462 ^ 0x63616368;

  /// The bytes of a word that is not complete yet, and how many.
  int _tail = 0;
  int _tailBytes = 0;
  int _length = 0;
  bool _closed = false;

  /// Adds the next bytes of the body.
  void add(List<int> bytes) {
    if (_closed) throw StateError('The digest is closed.');
    final data = bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
    final end = data.length;
    _length += end;
    var i = 0;
    var tail = _tail;
    var tailBytes = _tailBytes;
    // Completes the word left by the chunk before.
    while (tailBytes > 0 && tailBytes < 4 && i < end) {
      tail |= data[i++] << (8 * tailBytes);
      tailBytes++;
    }
    if (tailBytes == 4) {
      _mix(tail);
      tail = 0;
      tailBytes = 0;
    }
    final count = (end - i) >> 2;
    if (count > 0) {
      _compress(data, i, count);
      i += count * 4;
    }
    while (i < end) {
      tail |= data[i++] << (8 * tailBytes);
      tailBytes++;
    }
    _tail = tail;
    _tailBytes = tailBytes;
  }

  static final _littleEndian = Endian.host == Endian.little;

  /// With WebAssembly, assembling the words from bytes is faster than
  /// reading them through a view.
  static const _wasm = bool.fromEnvironment('dart.tool.dart2wasm');

  /// An aligned buffer for words that are not aligned in their chunk.
  Uint32List _scratch = Uint32List(0);

  /// Mixes the [count] words of [data] from [start]. They are read as
  /// 32-bit values, which is much faster on the web than assembling them
  /// from bytes: in place when aligned, or else from a copy.
  void _compress(Uint8List data, int start, int count) {
    final Uint32List words;
    final offset = data.offsetInBytes + start;
    if (!_littleEndian || _wasm) {
      words = Uint32List(count);
      for (var w = 0, i = start; w < count; w++, i += 4) {
        words[w] =
            data[i] | data[i + 1] << 8 | data[i + 2] << 16 | data[i + 3] << 24;
      }
    } else if (offset % 4 == 0) {
      words = data.buffer.asUint32List(offset, count);
    } else {
      if (_scratch.length < count) _scratch = Uint32List(count);
      _scratch.buffer
          .asUint8List(0, count * 4)
          .setRange(0, count * 4, data, start);
      words = _scratch;
    }
    var v0 = _v0, v1 = _v1, v2 = _v2, v3 = _v3;
    for (var w = 0; w < count; w++) {
      final m = words[w];
      v3 ^= m;
      v0 = (v0 + v1) & _mask;
      v1 = ((v1 << 5) & _mask | v1 >>> 27) ^ v0;
      v0 = (v0 << 16) & _mask | v0 >>> 16;
      v2 = (v2 + v3) & _mask;
      v3 = ((v3 << 8) & _mask | v3 >>> 24) ^ v2;
      v0 = (v0 + v3) & _mask;
      v3 = ((v3 << 7) & _mask | v3 >>> 25) ^ v0;
      v2 = (v2 + v1) & _mask;
      v1 = ((v1 << 13) & _mask | v1 >>> 19) ^ v2;
      v2 = (v2 << 16) & _mask | v2 >>> 16;
      v0 ^= m;
    }
    _v0 = v0;
    _v1 = v1;
    _v2 = v2;
    _v3 = v3;
  }

  /// The digest of the bytes added: 16 lower-case hex digits.
  String close() {
    if (_closed) throw StateError('The digest is closed.');
    _closed = true;
    // The length (below 2^53), in two words, then the last bytes with the
    // low byte of the length.
    _mix(_length & _mask);
    _mix(_length ~/ 0x100000000);
    _mix(_tail | (_length & 0xff) << 24);
    _v2 ^= 0xee;
    _round();
    _round();
    _round();
    final high = _v1 ^ _v3;
    _v1 ^= 0xdd;
    _round();
    _round();
    _round();
    final low = _v1 ^ _v3;
    return '${high.toRadixString(16).padLeft(8, '0')}'
        '${low.toRadixString(16).padLeft(8, '0')}';
  }

  void _mix(int m) {
    _v3 ^= m;
    _round();
    _v0 ^= m;
  }

  void _round() {
    var v0 = _v0, v1 = _v1, v2 = _v2, v3 = _v3;
    v0 = (v0 + v1) & _mask;
    v1 = ((v1 << 5) & _mask | v1 >>> 27) ^ v0;
    v0 = (v0 << 16) & _mask | v0 >>> 16;
    v2 = (v2 + v3) & _mask;
    v3 = ((v3 << 8) & _mask | v3 >>> 24) ^ v2;
    v0 = (v0 + v3) & _mask;
    v3 = ((v3 << 7) & _mask | v3 >>> 25) ^ v0;
    v2 = (v2 + v1) & _mask;
    v1 = ((v1 << 13) & _mask | v1 >>> 19) ^ v2;
    v2 = (v2 << 16) & _mask | v2 >>> 16;
    _v0 = v0;
    _v1 = v1;
    _v2 = v2;
    _v3 = v3;
  }
}

/// The [BodyDigest] of [bytes].
String bodyDigest(List<int> bytes) => (BodyDigest()..add(bytes)).close();
