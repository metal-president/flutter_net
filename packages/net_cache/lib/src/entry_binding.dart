import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:meta/meta.dart';

/// With a cipher, what the encrypted data of the entry [id] starts with
/// (before encryption): a digest of the id, so that data moved from one
/// entry to another fails to read.
@internal
Uint8List entryBinding(String id) => Uint8List.fromList(
  sha256.convert(utf8.encode('net_cache.entry\n$id')).bytes,
);

/// The length of [entryBinding].
@internal
const entryBindingBytes = 32;

/// [data] with the [entryBinding] of [id] before it.
@internal
Uint8List bound(Uint8List data, String id) =>
    Uint8List(entryBindingBytes + data.length)
      ..setAll(0, entryBinding(id))
      ..setAll(entryBindingBytes, data);

/// [plain] without the [entryBinding] of [id] it starts with. Throws a
/// [FormatException] when it does not start with it.
@internal
Uint8List unbound(Uint8List plain, String id) {
  final binding = entryBinding(id);
  if (plain.length < entryBindingBytes) {
    throw const FormatException('The data is not bound to its entry');
  }
  for (var i = 0; i < entryBindingBytes; i++) {
    if (plain[i] != binding[i]) {
      throw const FormatException('The data belongs to another entry');
    }
  }
  return Uint8List.sublistView(plain, entryBindingBytes);
}
