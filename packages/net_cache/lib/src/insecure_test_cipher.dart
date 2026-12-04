import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'store_cipher.dart';

/// A [StoreCipher] for tests, which needs no encryption library. **Not
/// secure**: it hides the data from a casual look and detects changes, but
/// anyone with the code can read it. Never use it outside tests.
///
/// It mixes the data with the key and a random nonce, and adds an
/// HMAC-SHA256 tag, so that changed data fails to decrypt. Bodies are cut
/// into frames of [frameBytes], each numbered and marked when it is the
/// last one, so that reordered and cut off bodies fail as well.
final class InsecureTestCipher extends StoreCipher {
  /// Creates a cipher with [key] (any bytes; a fixed key by default).
  InsecureTestCipher({
    this.id = 'insecure-test',
    List<int>? key,
    this.frameBytes = 64 * 1024,
  }) : assert(frameBytes > 0, 'frameBytes must be positive'),
       _key = Uint8List.fromList(
         key ?? utf8.encode('net_cache insecure test cipher key'),
       ) {
    if (_key.isEmpty) throw ArgumentError.value(key, 'key', 'is empty');
    _macKey = sha256.convert([..._key, ...utf8.encode('mac')]).bytes;
    _nameKey = sha256.convert([..._key, ...utf8.encode('name')]).bytes;
  }

  @override
  final String id;

  /// The most bytes of a body in one frame.
  final int frameBytes;

  final Uint8List _key;
  late final List<int> _macKey;
  late final List<int> _nameKey;
  final _random = Random();

  static const _nonceBytes = 12;
  static const _tagBytes = 16;

  @override
  List<int> get nameKey => _nameKey;

  @override
  Uint8List encrypt(Uint8List data) {
    final out = Uint8List(_nonceBytes + data.length + _tagBytes);
    for (var i = 0; i < _nonceBytes; i++) {
      out[i] = _random.nextInt(256);
    }
    _mix(out, data, _nonceBytes);
    final tag = _tag(out, _nonceBytes + data.length);
    out.setRange(out.length - _tagBytes, out.length, tag);
    return out;
  }

  @override
  Uint8List decrypt(Uint8List data) {
    if (data.length < _nonceBytes + _tagBytes) {
      throw const FormatException('The encrypted data is too short');
    }
    final end = data.length - _tagBytes;
    final tag = _tag(data, end);
    var difference = 0;
    for (var i = 0; i < _tagBytes; i++) {
      difference |= tag[i] ^ data[end + i];
    }
    if (difference != 0) {
      throw const FormatException('The encrypted data was changed');
    }
    final out = Uint8List(end - _nonceBytes);
    final nonce = Uint8List.sublistView(data, 0, _nonceBytes);
    final key = _key;
    for (var i = 0; i < out.length; i++) {
      out[i] =
          data[_nonceBytes + i] ^
          key[(i + nonce[i % _nonceBytes]) % key.length] ^
          nonce[i % _nonceBytes];
    }
    return out;
  }

  /// Writes [data] mixed with the key and the nonce (the first bytes of
  /// [out]) into [out] at [at].
  void _mix(Uint8List out, Uint8List data, int at) {
    final key = _key;
    for (var i = 0; i < data.length; i++) {
      final n = out[i % _nonceBytes];
      out[at + i] = data[i] ^ key[(i + n) % key.length] ^ n;
    }
  }

  /// The tag of `data[0..end)`.
  List<int> _tag(Uint8List data, int end) => Hmac(
    sha256,
    _macKey,
  ).convert(Uint8List.sublistView(data, 0, end)).bytes.sublist(0, _tagBytes);

  @override
  Stream<List<int>> encryptStream(Stream<List<int>> body) async* {
    final pending = BytesBuilder(copy: false);
    var index = 0;
    await for (final chunk in body) {
      pending.add(chunk);
      // The last frame is written at the end, marked as the last.
      if (pending.length <= frameBytes) continue;
      final bytes = pending.takeBytes();
      var at = 0;
      while (bytes.length - at > frameBytes) {
        yield _frame(
          index++,
          last: false,
          Uint8List.sublistView(bytes, at, at + frameBytes),
        );
        at += frameBytes;
      }
      pending.add(Uint8List.sublistView(bytes, at));
    }
    yield _frame(index, last: true, pending.takeBytes());
  }

  /// A frame: the length of the encrypted part (4 bytes), then the
  /// encrypted index (4 bytes), last flag (1 byte) and [data].
  Uint8List _frame(int index, Uint8List data, {required bool last}) {
    final plain = Uint8List(5 + data.length)
      ..setRange(5, 5 + data.length, data);
    ByteData.sublistView(plain).setUint32(0, index);
    plain[4] = last ? 1 : 0;
    final sealed = encrypt(plain);
    final out = Uint8List(4 + sealed.length)
      ..setRange(4, 4 + sealed.length, sealed);
    ByteData.sublistView(out).setUint32(0, sealed.length);
    return out;
  }

  @override
  Stream<List<int>> decryptStream(Stream<List<int>> encrypted) async* {
    final pending = BytesBuilder(copy: false);
    var index = 0;
    var last = false;
    await for (final chunk in encrypted) {
      pending.add(chunk);
      final bytes = pending.takeBytes();
      final view = ByteData.sublistView(bytes);
      var at = 0;
      while (bytes.length - at >= 4) {
        final length = view.getUint32(at);
        if (bytes.length - at - 4 < length) break;
        if (last) throw const FormatException('Data after the last frame');
        final plain = decrypt(
          Uint8List.sublistView(bytes, at + 4, at + 4 + length),
        );
        if (plain.length < 5 ||
            ByteData.sublistView(plain).getUint32(0) != index) {
          throw const FormatException('A frame is missing or out of order');
        }
        last = plain[4] == 1;
        index++;
        at += 4 + length;
        if (plain.length > 5) yield Uint8List.sublistView(plain, 5);
      }
      pending.add(Uint8List.sublistView(bytes, at));
    }
    if (!last || pending.isNotEmpty) {
      throw const FormatException('The encrypted body is cut off');
    }
  }
}
