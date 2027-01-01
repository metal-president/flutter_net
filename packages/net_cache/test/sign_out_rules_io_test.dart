// The rules of a sign-out (see sign_out_rules.dart) with a DiskStore.
@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:net_cache/io.dart';
import 'package:net_cache/net_cache.dart';
import 'package:test/test.dart';

import 'continue_downloads.dart';
import 'sign_out_rules.dart';

final class _Disk extends RulesPlatform {
  _Disk({required this.keepsParts});

  late Directory _root;
  var _copies = 0;

  Directory get _directory =>
      Directory('${_root.path}${Platform.pathSeparator}cache');

  @override
  String get name =>
      keepsParts ? 'DiskStore that keeps the parts of downloads' : 'DiskStore';

  @override
  bool get persists => true;

  @override
  final bool keepsParts;

  @override
  bool get showsAKill => true;

  @override
  bool get scans => true;

  @override
  bool get hasFiles => true;

  @override
  Future<void> setUp() async {
    if (keepsParts) continueDownloads();
    _root = Directory.systemTemp.createTempSync('net_cache_rules');
  }

  @override
  CacheStore open() => DiskStore(_directory, maxBytes: 16 << 20);

  /// A copy of the files as they are now, taken at once (nothing else
  /// runs meanwhile), without the lock file of the store that is open.
  @override
  Future<CacheStore> afterKill() async {
    final copy = Directory(
      '${_root.path}${Platform.pathSeparator}killed${_copies++}',
    );
    for (final file in _files()) {
      if (file.uri.pathSegments.last == 'lock') continue;
      final target = File(
        '${copy.path}${file.path.substring(_directory.path.length)}',
      );
      target.parent.createSync(recursive: true);
      try {
        file.copySync(target.path);
      } on PathNotFoundException {
        // Deleted since it was listed.
      }
    }
    return DiskStore(copy, maxBytes: 16 << 20);
  }

  Iterable<File> _files() => _directory.existsSync()
      ? _directory.listSync(recursive: true).whereType<File>()
      : const [];

  @override
  // Not the lock file, which holds no response, and which Windows does
  // not let another handle read while the store holds its lock.
  Future<List<String>> holding(String text) async => [
    for (final file in _files())
      if (file.uri.pathSegments.last != 'lock' &&
          latin1.decode(_bytesOf(file)).contains(text))
        file.path.substring(_directory.path.length),
  ];

  /// What [file] holds; none when it was deleted since it was listed.
  static List<int> _bytesOf(File file) {
    try {
      return file.readAsBytesSync();
    } on PathNotFoundException {
      return const [];
    }
  }

  @override
  Future<String?> fileOf(
    NetCache cache,
    Uri url,
    Map<String, String> headers, {
    void Function(bool stored)? stored,
  }) async {
    final CachedFile file;
    try {
      file = await cache.getFile(
        url,
        headers: headers,
        policy: CachePolicy.cacheOnly,
      );
    } on NetCacheException {
      return null;
    }
    stored?.call(!file.isTemporary);
    try {
      return file.file.readAsStringSync();
    } finally {
      file.release();
    }
  }

  @override
  Future<void> tearDown() async {
    try {
      _root.deleteSync(recursive: true);
    } on FileSystemException {
      // Left to the system (a file still open on Windows).
    }
  }
}

/// The cache keeps no parts of downloads but in tests (see
/// [continueDownloads]).
void main() {
  group('', () => defineSignOutRules(_Disk(keepsParts: false)));
  group('', () => defineSignOutRules(_Disk(keepsParts: true)));
}
