import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:http/http.dart' as http;
import 'package:meta/meta.dart';

import '../cache_info.dart';
import '../errors.dart';
import '../keys.dart';
import '../net_cache.dart';
import 'disk_store.dart';
import 'file_sink.dart';

/// A cached response body as a file, from [NetCacheFiles.getFile].
final class CachedFile {
  CachedFile._(this.file, this.info, this._release)
    : isTemporary = false,
      notStoredReason = null;

  CachedFile._temporary(
    this.file,
    this.info,
    NotStoredReason this.notStoredReason,
  ) : isTemporary = true,
      _release = null;

  /// The file. For a [DiskStore] this is the stored body itself: do not
  /// change or delete it. A [DiskStore] with a cipher gives a decrypted
  /// temporary copy instead ([NotStoredReason.encrypted]).
  ///
  /// When the response is fetched again with a new body (another call, or
  /// another request for the same URL), the new body goes to a new file,
  /// and this one keeps its content until [release] is called, or until
  /// the next [NetCacheFiles.getFile] that returns a stored file, or the
  /// next trim (run every few hours), after the protection ends
  /// (`protectFor`). It is deleted then (or when the store opens again,
  /// if it closed meanwhile). Copy the file to keep it longer.
  final File file;

  /// The cache metadata of the response.
  final CacheInfo info;

  /// Whether [file] is a temporary file outside the cache, written because
  /// the response is not stored as a file ([notStoredReason] tells why).
  ///
  /// A temporary file is not used for other requests (each call downloads
  /// or copies again) and does not count toward the store's size. [release]
  /// deletes it; otherwise it is deleted after `temporaryFileLifetime`, or
  /// when a `DiskStore` on the same directory opens.
  final bool isTemporary;

  /// Why the file is temporary, when [isTemporary] is true.
  final NotStoredReason? notStoredReason;

  final void Function()? _release;

  /// Ends the protection from eviction that [NetCacheFiles.getFile] gave
  /// the file, for example when a video player no longer needs it. A
  /// temporary file is deleted.
  void release() {
    final release = _release;
    if (release != null) {
      release();
      return;
    }
    file.delete().then<void>((_) {}, onError: (Object _) {});
  }

  @override
  String toString() =>
      'CachedFile(${file.path}'
      '${isTemporary ? ', temporary: $notStoredReason' : ''})';
}

/// The progress of [NetCacheFiles.download].
final class DownloadProgress {
  /// Creates a progress event.
  const DownloadProgress(this.receivedBytes, this.totalBytes, [this.file]);

  /// The bytes received so far.
  final int receivedBytes;

  /// The total size, if the server sent it.
  final int? totalBytes;

  /// The file, in the last event.
  final CachedFile? file;

  /// Whether the download is complete ([file] is set).
  bool get isDone => file != null;

  /// The fraction received, between 0 and 1, if [totalBytes] is known.
  double? get fraction {
    final total = totalBytes;
    if (total == null || total <= 0) return null;
    return (receivedBytes / total).clamp(0, 1).toDouble();
  }

  @override
  String toString() => 'DownloadProgress($receivedBytes / $totalBytes)';
}

/// Downloads into files, for widgets and plugins that need a file path
/// (video players, PDF viewers, audio players).
extension NetCacheFiles on NetCache {
  /// Returns the body of a successful (2xx) GET response for [url] as a file,
  /// downloading it if it is not stored or must be revalidated.
  ///
  /// The file name has an extension: [extension] if given, else one for the
  /// `Content-Type`, else the one in the URL path. Some players (such as video
  /// playback on iOS) need it.
  ///
  /// The entry is not evicted for [protectFor] (24 hours by default) unless
  /// it is removed explicitly, though it still counts toward the store's
  /// size, so the store can exceed its limit for a while. Call
  /// [CachedFile.release] when the file is no longer used.
  ///
  /// When the response is not stored as a file (`no-store`, larger than the
  /// store, a store that keeps no files such as a `MemoryStore`, and so on),
  /// the body is written to a temporary file outside the cache instead:
  /// [CachedFile.isTemporary] is true and [CachedFile.notStoredReason] tells
  /// why. Temporary files older than [temporaryFileLifetime] are deleted by
  /// later calls. So a `no-store` response is written to the device too; read
  /// it with [NetCache.send] as a stream when it must not be.
  ///
  /// [onProgress] receives the bytes received while downloading. The other
  /// arguments are those of [NetCache.send]. Throws
  /// [NetCacheHttpStatusException] for other statuses (no file is written),
  /// [NetCacheStoreException] when the file cannot be written (for example a
  /// full disk), and the errors of [NetCache.send].
  Future<CachedFile> getFile(
    Uri url, {
    Map<String, String>? headers,
    CachePolicy policy = CachePolicy.standard,
    String? cacheKey,
    UrlResolver? resolveUrl,
    HeadersBuilder? headersBuilder,
    String? extension,
    Future<void>? abortTrigger,
    Duration protectFor = const Duration(hours: 24),
    Duration temporaryFileLifetime = const Duration(hours: 24),
    void Function(DownloadProgress progress)? onProgress,
  }) async {
    final request = http.Request('GET', url);
    if (headers != null) request.headers.addAll(headers);
    final ext = fileExtension(preferred: extension);
    final response = await send(
      request,
      policy: policy,
      cacheKey: cacheKey,
      resolveUrl: resolveUrl,
      headersBuilder: headersBuilder,
      abortTrigger: abortTrigger,
      fileExtension: ext,
    );
    final info = response.cacheInfo;
    if (response.statusCode < 200 || response.statusCode > 299) {
      unawaited(response.stream.drain<void>().catchError((Object _) {}));
      throw NetCacheHttpStatusException(
        response.statusCode,
        uri: url,
        reasonPhrase: response.reasonPhrase,
        cacheInfo: info,
      );
    }
    final total = response.contentLength;
    final fromNetwork =
        info.source == CacheSource.network ||
        info.source == CacheSource.notModifiedPassthrough;

    if (fromNetwork && !info.isStored) {
      // Not stored: write the body to a temporary file.
      final target = await _temporaryFile(
        this,
        info.cacheKey,
        ext ?? fileExtensionFor(response.headers['content-type'], url),
        temporaryFileLifetime,
      );
      await _writeTo(target, response.stream, total, onProgress);
      return CachedFile._temporary(
        target,
        info,
        info.notStoredReason ?? NotStoredReason.storeFailed,
      );
    }

    if (fromNetwork) {
      var received = 0;
      // A continued download reports progress from the bytes it had.
      final resumedFrom = info.resumedFrom ?? 0;
      await for (final chunk in response.stream) {
        received += chunk.length;
        if (received >= resumedFrom) {
          onProgress?.call(DownloadProgress(received, total));
        }
      }
    } else {
      // Already stored: the body is not needed.
      unawaited(response.stream.listen(null).cancel());
      onProgress?.call(DownloadProgress(info.size ?? 0, info.size));
    }

    // Not stored after all (for example larger than the store once the
    // body arrived, or failed to write), or removed or replaced meanwhile:
    // downloads again into a temporary file.
    Future<CachedFile> downloadAgain() async {
      final again = await getFile(
        url,
        headers: headers,
        policy: CachePolicy.networkOnly,
        resolveUrl: resolveUrl,
        headersBuilder: headersBuilder,
        extension: extension,
        abortTrigger: abortTrigger,
        temporaryFileLifetime: temporaryFileLifetime,
        onProgress: onProgress,
      );
      return CachedFile._temporary(
        again.file,
        again.info,
        NotStoredReason.storeFailed,
      );
    }

    final entry = await entryOf(response);
    if (entry == null) return downloadAgain();
    final store = this.store;
    if (store is DiskStore) {
      protect(entry.id, now().add(protectFor));
      final file = await store.fileFor(entry, extension: ext);
      if (file != null) {
        // Kept until it is released or its protection ends, also if the
        // entry is stored again.
        final release = releaseBy(now().add(protectFor), store.holdFile(file));
        return CachedFile._(file, infoFor(entry), () {
          unprotect(entry.id);
          release();
        });
      }
      unprotect(entry.id);
    }
    // Copy the stored body into a temporary file.
    final NotStoredReason reason;
    if (store is! DiskStore ||
        store.isUsingMemoryFallback ||
        (entry.authorized &&
            storeAuthorizedResponses == AuthorizedStorage.memoryOnly)) {
      reason = NotStoredReason.memoryOnly;
    } else if (store.cipher != null) {
      reason = NotStoredReason.encrypted;
    } else if (ext != null && ext != entry.fileExtension) {
      reason = NotStoredReason.otherExtension;
    } else {
      reason = NotStoredReason.storeFailed;
    }
    final opened = await openStoredBody(entry);
    if (opened == null) {
      throw NetCacheStoreException(
        'The stored body of ${entry.key} is missing',
      );
    }
    final (body, stored) = opened;
    if (!identical(stored, entry)) {
      // Replaced meanwhile: the request is made again as it was, so that
      // the version stored now is used if it may be, and its progress
      // reported.
      unawaited(body.listen(null).cancel());
      return getFile(
        url,
        headers: headers,
        policy: policy,
        cacheKey: cacheKey,
        resolveUrl: resolveUrl,
        headersBuilder: headersBuilder,
        extension: extension,
        abortTrigger: abortTrigger,
        protectFor: protectFor,
        temporaryFileLifetime: temporaryFileLifetime,
        onProgress: onProgress,
      );
    }
    final target = await _temporaryFile(
      this,
      stored.key,
      ext ?? stored.fileExtension,
      temporaryFileLifetime,
    );
    await _writeTo(target, body, null, null);
    return CachedFile._temporary(target, infoFor(stored), reason);
  }

  /// Like [getFile], reporting progress as a stream. The last event has
  /// the file. Cancelling the subscription cancels the download.
  Stream<DownloadProgress> download(
    Uri url, {
    Map<String, String>? headers,
    CachePolicy policy = CachePolicy.standard,
    String? cacheKey,
    UrlResolver? resolveUrl,
    HeadersBuilder? headersBuilder,
    String? extension,
    Duration protectFor = const Duration(hours: 24),
    Duration temporaryFileLifetime = const Duration(hours: 24),
  }) {
    final abort = Completer<void>();
    var last = const DownloadProgress(0, null);
    late final StreamController<DownloadProgress> controller;
    controller = StreamController<DownloadProgress>(
      onListen: () {
        getFile(
          url,
          headers: headers,
          policy: policy,
          cacheKey: cacheKey,
          resolveUrl: resolveUrl,
          headersBuilder: headersBuilder,
          extension: extension,
          abortTrigger: abort.future,
          protectFor: protectFor,
          temporaryFileLifetime: temporaryFileLifetime,
          onProgress: (progress) {
            last = progress;
            if (!controller.isClosed) controller.add(progress);
          },
        ).then(
          (file) {
            if (controller.isClosed) return;
            final size = file.info.size;
            controller.add(
              DownloadProgress(
                size ?? last.receivedBytes,
                size ?? last.totalBytes,
                file,
              ),
            );
            unawaited(controller.close());
          },
          onError: (Object error, StackTrace stack) {
            if (controller.isClosed) return;
            controller.addError(error, stack);
            unawaited(controller.close());
          },
        );
      },
      onCancel: () {
        if (!abort.isCompleted) abort.complete();
      },
    );
    return controller.stream;
  }
}

var _temporaryCount = 0;
final _random = Random.secure();

String _randomName() => [
  for (var i = 0; i < 4; i++)
    _random.nextInt(1 << 32).toRadixString(16).padLeft(8, '0'),
].join();

/// When each temporary directory was last swept, by path.
final _lastSweep = <String, DateTime>{};

/// Forgets when the temporary directories were swept, so that the next
/// call sweeps again.
@visibleForTesting
void resetTemporaryFileSweeps() => _lastSweep.clear();

/// The directory of temporary files without a [DiskStore], created if
/// needed, in a place that only this user writes to: the user's cache
/// directory on Linux (where the system's temporary directory is shared by
/// every user), and the system's temporary directory elsewhere (of this
/// user on macOS and Windows, of the app on Android and iOS). A fixed
/// place, so that files left by earlier runs are deleted with the others.
///
/// On Linux the directory is one that only this user can open. When that
/// place is taken by something else (a link, or a directory that others
/// can open), and on Linux without a home directory, a directory that only
/// this user can open is created in the system's temporary directory for
/// each run instead. Files left there by a run that ended without
/// releasing them are deleted by the system's own cleanup of that
/// directory, not by later runs, since sweeping the shared directory could
/// be redirected to other files.
Future<Directory> _temporaryDirectory() async {
  final sep = Platform.pathSeparator;
  if (!Platform.isLinux) {
    return Directory('${Directory.systemTemp.path}${sep}net_cache_files')
        .create(recursive: true);
  }
  final base = debugTemporaryFilesBase ?? _linuxCacheHome();
  if (base != null) {
    final fixed = await _privateDirectory('$base${sep}net_cache_files');
    if (fixed != null) return fixed;
  }
  final private = await (_private ??= Directory.systemTemp.createTemp(
    'net_cache_files',
  ));
  if (await private.exists()) return private;
  // Removed by the system meanwhile.
  _private = null;
  return _private ??= Directory.systemTemp.createTemp('net_cache_files');
}

/// The user's cache directory on Linux, or null without one.
String? _linuxCacheHome() {
  final env = Platform.environment;
  final xdg = env['XDG_CACHE_HOME'];
  if (xdg != null && xdg.startsWith('/')) return xdg;
  final home = env['HOME'];
  if (home != null && home.startsWith('/')) {
    return '$home${Platform.pathSeparator}.cache';
  }
  return null;
}

/// The directory at [path], created if missing, when only this user can
/// open it (it is a directory, not a link, without permissions for group
/// or others); otherwise null.
Future<Directory?> _privateDirectory(String path) async {
  final dir = Directory(path);
  try {
    var type = await FileSystemEntity.type(path, followLinks: false);
    if (type == FileSystemEntityType.notFound) {
      // Created private under another name, then moved into place, so
      // that it is never open to others.
      final parent = dir.parent;
      await parent.create(recursive: true);
      final created = await parent.createTemp('.net_cache_files');
      try {
        await created.rename(path);
      } on FileSystemException {
        // Created by another process meanwhile.
        await created.delete();
      }
      type = await FileSystemEntity.type(path, followLinks: false);
    }
    if (type != FileSystemEntityType.directory) return null;
    if ((await dir.stat()).mode & 0x3f != 0) return null;
    return dir;
  } on FileSystemException {
    return null;
  }
}

/// The directory in which [_temporaryDirectory] places the directory of
/// temporary files on Linux, instead of the user's cache directory.
@visibleForTesting
String? debugTemporaryFilesBase;

Future<Directory>? _private;

Future<File> _temporaryFile(
  NetCache cache,
  String key,
  String? ext,
  Duration lifetime,
) async {
  final store = cache.store;
  final Directory dir;
  try {
    if (store is DiskStore && !store.isUsingMemoryFallback) {
      // Emptied when the store opens.
      dir = store.transientDirectory;
      await dir.create(recursive: true);
    } else {
      dir = await _temporaryDirectory();
    }
  } on FileSystemException catch (e) {
    throw NetCacheStoreException(
      'The temporary directory could not be created',
      e,
    );
  }
  await _sweep(dir, lifetime);
  // Unique for each call, so that overlapping calls for the same key do
  // not write to the same file. Random for an encrypting store, whose file
  // names do not tell the URLs.
  final encrypting = store is DiskStore && store.cipher != null;
  final id =
      '${encrypting ? _randomName() : entryId(key, const {})}-'
      '${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}-'
      '${(_temporaryCount++).toRadixString(36)}';
  final name = ext == null ? id : '$id.$ext';
  return File('${dir.path}${Platform.pathSeparator}$name');
}

/// Deletes the files in [dir] older than [lifetime] (temporary files that
/// were not released), at most once a minute for each directory.
Future<void> _sweep(Directory dir, Duration lifetime) async {
  final time = DateTime.now();
  final last = _lastSweep[dir.path];
  if (last != null && time.difference(last) < const Duration(minutes: 1)) {
    return;
  }
  _lastSweep[dir.path] = time;
  try {
    // Links are left alone: only the files written here are deleted.
    await for (final item in dir.list(followLinks: false)) {
      if (item is! File) continue;
      try {
        final modified = await item.lastModified();
        if (time.difference(modified) > lifetime) await item.delete();
      } on FileSystemException {
        // In use or already gone: tried again later.
      }
    }
  } on FileSystemException {
    // The directory cannot be listed: nothing to sweep.
  }
}

Future<void> _writeTo(
  File target,
  Stream<List<int>> body,
  int? total,
  void Function(DownloadProgress progress)? onProgress,
) async {
  final tmp = File('${target.path}.part');
  final sink = openFileSink(tmp);
  var received = 0;
  try {
    await for (final chunk in body) {
      sink.add(chunk);
      received += chunk.length;
      onProgress?.call(DownloadProgress(received, total));
    }
    await closeFileSink(sink);
    await tmp.rename(target.path);
  } on Object catch (error, stack) {
    await sink.close().catchError((Object _) {});
    try {
      await tmp.delete();
    } on FileSystemException {
      // Already gone.
    }
    if (error is FileSystemException) {
      // For example a full disk.
      Error.throwWithStackTrace(
        NetCacheStoreException(
          'The file ${target.path} could not be written',
          error,
        ),
        stack,
      );
    }
    rethrow;
  }
}
