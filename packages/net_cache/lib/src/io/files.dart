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
    this._release,
  ) : isTemporary = true;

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
  /// [NetCache.clearAuthorized] deletes it when it is the body of an
  /// authorized request, and [NetCache.clear] in any case (see
  /// [NetCacheFiles.getFile]).
  final File file;

  /// The cache metadata of the response.
  final CacheInfo info;

  /// Whether [file] is a temporary file outside the cache, written because
  /// the response is not stored as a file ([notStoredReason] tells why).
  ///
  /// A temporary file is not used for other requests (each call downloads
  /// or copies again) and does not count toward the store's size. [release]
  /// deletes it; otherwise it is deleted after `temporaryFileLifetime`, or
  /// when a `DiskStore` on the same directory opens, or by
  /// [NetCache.clearAuthorized] (the file of an authorized request) or
  /// [NetCache.clear] (see [NetCacheFiles.getFile]).
  final bool isTemporary;

  /// Why the file is temporary, when [isTemporary] is true.
  final NotStoredReason? notStoredReason;

  final void Function() _release;

  /// Ends the protection from eviction that [NetCacheFiles.getFile] gave
  /// the file, for example when a video player no longer needs it. A
  /// temporary file is deleted; when it cannot be (one that is still open
  /// on Windows), the next sign-out that would delete it tries again.
  void release() => _release();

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
  /// [NetCache.clearAuthorized] (which removes nothing in a shared cache)
  /// deletes the files that this returned for authorized requests (see
  /// [NetCache.isAuthorized]; also a response that such a request stored or
  /// revalidated): a temporary file at once, and a stored file with its entry,
  /// also while it is protected. [NetCache.clear] deletes every file that this
  /// returned. A call for an authorized request that is still in progress when
  /// one of them starts throws [NetCacheCancelledException], and what it wrote
  /// is deleted before that call returns: it does not start over with the
  /// headers it was given (nor after a [NetCache.removeWhere] with
  /// `forSignOut`, when it throws as well where it would; a call with a
  /// [headersBuilder] counts as one for an authorized request there, also when
  /// the builder was not asked). Another call that is in progress then ends as
  /// every request does ([NetCache.clearAuthorized] tells when), also one whose
  /// body has arrived and is not stored yet. A file that cannot be deleted (one
  /// that is open on Windows, for example) is told to `onError` as a
  /// [NetCacheStoreException] with [NetCacheStoreException.incompleteClear],
  /// and deleting it is tried again at the next [NetCache.flush],
  /// [NetCache.clearAuthorized], [NetCache.clear] and [NetCache.close]. The
  /// files that an earlier run left without a `DiskStore` are not known to a
  /// sign-out: they go as other temporary files left over do (above).
  ///
  /// [onProgress] receives the bytes received while downloading. The other
  /// arguments are those of [NetCache.send]. Throws
  /// [NetCacheHttpStatusException] for other statuses (no file is written),
  /// [NetCacheStoreException] when the file cannot be written (for example a
  /// full disk), [NetCacheCancelledException] after a sign-out (above), and
  /// the errors of [NetCache.send].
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
  }) => _getFile(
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

  /// [getFile], also for the request that it makes again: with the [mark] of
  /// the one before, so that an authorized request stays one.
  Future<CachedFile> _getFile(
    Uri url, {
    required Map<String, String>? headers,
    required CachePolicy policy,
    required String? cacheKey,
    required UrlResolver? resolveUrl,
    required HeadersBuilder? headersBuilder,
    required String? extension,
    required Future<void>? abortTrigger,
    required Duration protectFor,
    required Duration temporaryFileLifetime,
    required void Function(DownloadProgress progress)? onProgress,
    AuthorizedMark? mark,
  }) async {
    final files = _filesFor(this);
    // A sign-out from here on stops the call when its response is that of
    // an authorized request (see _Files).
    final generation = signOutCount;
    final made = signOuts;
    final request = http.Request('GET', url);
    // Copied: the app may change its map before the request is made again.
    final given = headers == null ? null : Map.of(headers);
    if (given != null) request.headers.addAll(given);
    final known = mark ?? AuthorizedMark();
    markWith(request, known);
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
    var authorized = fromAuthorizedRequest(response);
    bool signedOut() => authorized && signOutCount != generation;
    // Makes the request again, with all that this call was given but the
    // [policy]. Not after a sign-out, with the headers of the user who signed
    // out, or with what the client adds for the next one. In a shared cache,
    // only not when it is one of an authorized request (with a builder, which
    // is not asked for a stored response, nothing tells that it is none).
    Future<CachedFile> again(CachePolicy policy) {
      if (endsSince(
        made,
        authorized: headersBuilder != null || (known.authorized ?? true),
      )) {
        throw NetCacheCancelledException(url);
      }
      return _getFile(
        url,
        headers: given,
        policy: policy,
        cacheKey: cacheKey,
        resolveUrl: resolveUrl,
        headersBuilder: headersBuilder,
        extension: extension,
        abortTrigger: abortTrigger,
        protectFor: protectFor,
        temporaryFileLifetime: temporaryFileLifetime,
        onProgress: onProgress,
        mark: known,
      );
    }

    final total = response.contentLength;
    final fromNetwork =
        info.source == CacheSource.network ||
        info.source == CacheSource.notModifiedPassthrough;

    if (fromNetwork && !info.isStored) {
      // Not stored: write the body to a temporary file. Not that of an
      // authorized request made before a sign-out of any kind.
      if (signedOut() || (authorized && endsSince(made, authorized: true))) {
        unawaited(response.stream.listen(null).cancel());
        throw NetCacheCancelledException(url);
      }
      final target = await _temporaryFile(
        this,
        info.cacheKey,
        ext ?? fileExtensionFor(response.headers['content-type'], url),
        temporaryFileLifetime,
      );
      return files.write(
        target,
        response.stream,
        total,
        onProgress,
        authorized: authorized,
        generation: generation,
        url: url,
        info: info,
        reason: info.notStoredReason ?? NotStoredReason.storeFailed,
        lifetime: temporaryFileLifetime,
      );
    }

    if (fromNetwork) {
      var received = 0;
      // A continued download reports progress from the bytes it had.
      final resumedFrom = info.resumedFrom ?? 0;
      await for (final chunk in response.stream) {
        // Not stored after a sign-out: the rest is not waited for.
        if (signedOut()) throw NetCacheCancelledException(url);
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
    // Not stored after a sign-out, and not downloaded again with the
    // headers of the user who signed out.
    if (signedOut()) throw NetCacheCancelledException(url);

    // Not stored after all (for example larger than the store once the
    // body arrived, or failed to write), or removed or replaced meanwhile:
    // downloads again into a temporary file.
    Future<CachedFile> downloadAgain() async {
      final file = await again(CachePolicy.networkOnly);
      return CachedFile._temporary(
        file.file,
        file.info,
        NotStoredReason.storeFailed,
        file._release,
      );
    }

    final entry = await entryOf(response);
    if (signedOut()) throw NetCacheCancelledException(url);
    if (entry == null) return downloadAgain();
    if (entry.authorized) authorized = true;
    final store = this.store;
    if (store is DiskStore) {
      protect(entry.id, now().add(protectFor));
      final file = await store.fileFor(entry, extension: ext);
      if (signedOut()) {
        unprotect(entry.id);
        throw NetCacheCancelledException(url);
      }
      if (file != null) {
        // Kept until it is released or its protection ends, also if the
        // entry is stored again; a sign-out ends it (see _Files). Once the
        // protection ended it is no longer noted: a sign-out deletes it
        // with its entry then.
        late final _Returned noted;
        final unhold = store.holdFile(file);
        final release = releaseBy(now().add(protectFor), () {
          files.returned.remove(noted);
          unhold();
        });
        void releaseFile() {
          unprotect(entry.id);
          release();
        }

        noted = _Returned(
          file.path,
          authorized: authorized,
          generation: generation,
          hold: releaseFile,
        );
        files.returned.add(noted);
        return CachedFile._(file, infoFor(entry), () {
          files.returned.remove(noted);
          releaseFile();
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
    if (!identical(stored, entry) || signedOut()) {
      unawaited(body.listen(null).cancel());
      // Replaced meanwhile: the request is made again as it was, so that
      // the version stored now is used if it may be, and its progress
      // reported.
      return again(policy);
    }
    final target = await _temporaryFile(
      this,
      stored.key,
      ext ?? stored.fileExtension,
      temporaryFileLifetime,
    );
    return files.write(
      target,
      body,
      null,
      null,
      authorized: authorized || stored.authorized,
      generation: generation,
      url: url,
      info: infoFor(stored),
      reason: reason,
      lifetime: temporaryFileLifetime,
    );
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

/// The number of files that [NetCacheFiles.getFile] of [cache] returned and
/// still notes for its sign-outs (see `_Files.returned`).
@visibleForTesting
int debugReturnedFiles(NetCache cache) => _filesOf[cache]?.returned.length ?? 0;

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
    if (store is DiskStore && store.usesItsDirectory) {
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

/// Writes [body] to [target], through a `.part` file renamed into place
/// at the end. [write], when given, can stop it: the body is no longer
/// read, the `.part` file is deleted, and this throws
/// [NetCacheCancelledException].
Future<void> _writeTo(
  File target,
  Stream<List<int>> body,
  int? total,
  void Function(DownloadProgress progress)? onProgress, [
  _Write? write,
]) async {
  final tmp = File('${target.path}.part');
  final sink = openFileSink(tmp);
  var received = 0;
  final done = Completer<void>();
  StreamSubscription<List<int>>? subscription;
  void fail(Object error, StackTrace stack) {
    if (done.isCompleted) return;
    done.completeError(error, stack);
    unawaited(subscription?.cancel().catchError((Object _) {}));
  }

  write?._cut = () =>
      fail(NetCacheCancelledException(write.url), StackTrace.current);
  try {
    subscription = body.listen(
      (chunk) {
        try {
          sink.add(chunk);
          received += chunk.length;
          onProgress?.call(DownloadProgress(received, total));
        } on Object catch (error, stack) {
          fail(error, stack);
        }
      },
      onError: fail,
      onDone: () {
        if (!done.isCompleted) done.complete();
      },
      cancelOnError: true,
    );
    await done.future;
    await closeFileSink(sink);
    if (write != null && write.stopped) {
      throw NetCacheCancelledException(write.url);
    }
    await tmp.rename(target.path);
  } on Object catch (error, stack) {
    await sink.close().catchError((Object _) {});
    try {
      await tmp.delete();
    } on PathNotFoundException {
      // Already gone.
    } on FileSystemException {
      // Tried again by a sign-out that stopped the write.
      write?.left.add(tmp.path);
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
  } finally {
    write?._cut = null;
  }
}

/// The files that [NetCacheFiles.getFile] of a cache returned and is
/// writing, which a sign-out of the cache deletes: `clearAuthorized` those
/// of authorized requests, `clear` all of them (see `NetCache.addClearStep`).
final class _Files {
  _Files(this.cache) {
    cache.addClearStep(_clear);
  }

  final NetCache cache;

  /// The files returned, until they are released, the protection of a
  /// stored file ends, or a temporary file is deleted (see
  /// [_forgetExpired]).
  final returned = <_Returned>{};

  /// The writes into temporary files in progress.
  final _writing = <_Write>{};

  /// The paths of the temporary files that a sign-out could not delete.
  final _left = <String>{};

  /// Writes [body] to [target] (see [_writeTo]), and returns it as a
  /// temporary file with [info] and [reason]. A sign-out meanwhile stops
  /// the write of an authorized request: this throws
  /// [NetCacheCancelledException] then, and no file is left.
  Future<CachedFile> write(
    File target,
    Stream<List<int>> body,
    int? total,
    void Function(DownloadProgress progress)? onProgress, {
    required bool authorized,
    required int generation,
    required Uri url,
    required CacheInfo info,
    required NotStoredReason reason,
    required Duration lifetime,
  }) async {
    await _forgetExpired();
    // A sign-out since the call started (while the temporary file was
    // made ready, for example): nothing is written.
    if (authorized && cache.signOutCount != generation) {
      unawaited(body.listen(null).cancel());
      throw NetCacheCancelledException(url);
    }
    final write = _Write(target, url, authorized, generation);
    _writing.add(write);
    try {
      await _writeTo(target, body, total, onProgress, write);
    } finally {
      _writing.remove(write);
      write._ended.complete();
    }
    if (write.stopped) throw NetCacheCancelledException(url);
    final noted = _Returned(
      target.path,
      authorized: authorized,
      generation: generation,
      until: _endOf(cache.now(), lifetime),
    );
    returned.add(noted);
    return CachedFile._temporary(target, info, reason, () {
      // Noted until it is deleted: a file that cannot be deleted now (one
      // that is still open on Windows) goes at a sign-out of its scope.
      target.delete().then<void>(
        (_) => returned.remove(noted),
        onError: (Object error) {
          if (error is PathNotFoundException) returned.remove(noted);
        },
      );
    });
  }

  /// When [_forgetExpired] looked last.
  DateTime? _expiredLookedAt;

  /// Deletes the temporary files returned whose lifetime passed, as later
  /// calls do (see `temporaryFileLifetime`), and no longer notes them: what
  /// an app that does not release its files leaves noted stays within the
  /// lifetime. One that cannot be deleted (still open on Windows) stays
  /// noted, for a sign-out of its scope. Looks at most once a minute.
  Future<void> _forgetExpired() async {
    final time = cache.now();
    final last = _expiredLookedAt;
    // A clock set back looks at once, and from there.
    if (last != null &&
        !time.isBefore(last) &&
        time.difference(last) < const Duration(minutes: 1)) {
      return;
    }
    _expiredLookedAt = time;
    final expired = [
      for (final file in returned)
        if (file.until case final until? when !until.isAfter(time)) file,
    ];
    for (final file in expired) {
      try {
        await File(file.path).delete();
      } on PathNotFoundException {
        // Gone already (swept, or emptied when a DiskStore opened).
      } on FileSystemException {
        // In use: left to a sign-out of its scope, or the next look.
        continue;
      }
      returned.remove(file);
    }
  }

  /// The step of the sign-outs (see `NetCache.addClearStep`): stops and
  /// deletes what [scope] takes, then tries to delete what is left.
  Future<int> _clear(CacheClearScope? scope) async {
    if (scope != null) {
      // What started after the sign-out started is the next user's. What
      // it takes is noted in its turn: a file returned meanwhile is not
      // deleted under its caller.
      final current = cache.signOutCount;
      final all = scope == CacheClearScope.all;
      final taken = [
        for (final file in returned)
          if (file.generation != current && (all || file.authorized)) file,
      ];
      await Future.wait([
        for (final write in _writing.toList())
          if (write.authorized && write.generation != current)
            write.stop(_left),
      ]);
      for (final file in taken) {
        if (!returned.remove(file)) continue;
        final hold = file.hold;
        if (hold != null) {
          // A stored file: deleted with its entry, which the sign-out
          // removes.
          hold();
        } else {
          _left.add(file.path);
        }
      }
    }
    for (final path in _left.toList()) {
      try {
        await File(path).delete();
        _left.remove(path);
      } on PathNotFoundException {
        _left.remove(path);
      } on FileSystemException {
        // In use (on Windows, by a player for example): tried again.
      }
    }
    return _left.length;
  }
}

final _filesOf = Expando<_Files>();

_Files _filesFor(NetCache cache) => _filesOf[cache] ??= _Files(cache);

/// A file that [NetCacheFiles.getFile] returned: a temporary file, or a
/// stored one that it keeps from deletion until [hold] is called.
final class _Returned {
  _Returned(
    this.path, {
    required this.authorized,
    required this.generation,
    this.hold,
    this.until,
  });

  final String path;

  /// Whether it is the body of an authorized request.
  final bool authorized;

  /// `NetCache.signOutCount` when the call started.
  final int generation;

  /// Ends the protection of a stored file.
  final void Function()? hold;

  /// When the lifetime of a temporary file ends (by the clock of the
  /// cache), after which it is deleted.
  final DateTime? until;
}

/// A write of [_Files.write] in progress.
final class _Write {
  _Write(this.target, this.url, this.authorized, this.generation);

  final File target;
  final Uri url;
  final bool authorized;
  final int generation;

  /// Set once a sign-out stopped the write.
  bool stopped = false;

  /// Paths that the write could not delete as it stopped.
  final left = <String>{};

  /// Stops the reading of the body, while [_writeTo] reads it.
  void Function()? _cut;

  final _ended = Completer<void>();

  /// Stops the write and waits for its end; then deletes what it wrote,
  /// adding to [left] what cannot be deleted.
  Future<void> stop(Set<String> left) async {
    stopped = true;
    _cut?.call();
    await _ended.future;
    left.addAll(this.left);
    // Renamed into place before it saw the stop.
    try {
      await target.delete();
    } on PathNotFoundException {
      // Not written.
    } on FileSystemException {
      left.add(target.path);
    }
  }
}

/// [now] + [lifetime], or null when that is out of the range of [DateTime]
/// (a lifetime of hundreds of thousands of years): the file then has no
/// end of its lifetime, and goes at its release or at a sign-out of its
/// scope.
DateTime? _endOf(DateTime now, Duration lifetime) {
  // The range of DateTime, in milliseconds on either side of the epoch,
  // with a margin of 2 ms for the microseconds of both, which add counts
  // and the milliseconds leave out.
  const range = 8640000000000000;
  const margin = 2;
  final end = now.millisecondsSinceEpoch + lifetime.inMilliseconds;
  if (end > range - margin || end < -range + margin) return null;
  return now.add(lifetime);
}
