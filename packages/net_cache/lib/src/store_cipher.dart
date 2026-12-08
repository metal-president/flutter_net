import 'dart:async';
import 'dart:typed_data';

/// Encrypts what a store writes, for `DiskStore(cipher: ...)`.
///
/// `net_cache` has no encryption of its own: the app passes the algorithm
/// and the key. Use authenticated encryption (such as AES-GCM), so that
/// changed or damaged data fails to decrypt instead of being read wrong,
/// and keep the key in the operating system's secure storage (the
/// Keychain on iOS and macOS, the Android Keystore).
///
/// The store encrypts the bodies, the response headers and each record of
/// its index (which hold the URLs and validators), and names its files
/// with an HMAC-SHA256 of the entry id with [nameKey], so that the file
/// names do not tell which URLs were cached. Each encrypted body (and
/// headers file) starts, before encryption, with a digest of its entry id,
/// so that data moved from one entry to another fails to read. Data that
/// fails to decrypt is treated as missing: the entry is removed, with a
/// warning in the log.
/// Partial bodies of interrupted downloads are not kept.
///
/// A large index is decrypted in another isolate when the cipher can be
/// sent to one; if it fails there (for example because its key is in a
/// global variable), the index is decrypted on the store's isolate.
abstract class StoreCipher {
  /// Creates a cipher.
  const StoreCipher();

  /// Identifies the algorithm and the key, such as `aes-gcm-256:key-3`
  /// (never the key itself). When it differs from the one a store was
  /// written with, the store is emptied.
  String get id;

  /// The key of the HMAC-SHA256 that names the files: at least 32 bytes,
  /// kept as secret as the encryption key.
  List<int> get nameKey;

  /// Encrypts small data (an index record or the headers of a response).
  /// Called synchronously, often: use a fast implementation.
  Uint8List encrypt(Uint8List data);

  /// Decrypts what [encrypt] returned. Throws when [data] cannot be
  /// decrypted or fails authentication.
  Uint8List decrypt(Uint8List data);

  /// Encrypts a body. The chunks of the result may have any sizes. The
  /// chunks of [body] are those that the readers of the response have: do
  /// not change them in place.
  Stream<List<int>> encryptStream(Stream<List<int>> body);

  /// Decrypts what [encryptStream] returned, whatever the sizes of its
  /// chunks. The stream fails when the body cannot be decrypted or fails
  /// authentication.
  Stream<List<int>> decryptStream(Stream<List<int>> encrypted);
}
