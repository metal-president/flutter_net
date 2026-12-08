import 'package:meta/meta.dart';

/// The files of the versions of entries that were stored again, which a
/// disk store keeps until its index file has the versions that replaced
/// them: found by their path, and by the name of the files of their entry
/// (so that removing an entry does not go through every file).
///
/// Every change goes through this class, which keeps both ways of finding
/// a file in step. Iterating gives the paths, in the order they were added.
@internal
final class ReplacedFiles extends Iterable<String> {
  /// The name of the files of the entry of each path.
  final _nameOf = <String, String>{};

  /// The paths of each name; no name without a path.
  final _pathsOf = <String, Set<String>>{};

  /// Adds the file at [path] of a version of the entry whose files have
  /// the name [name]. Does nothing when the path is there already.
  void add(String name, String path) {
    if (_nameOf.containsKey(path)) return;
    _nameOf[path] = name;
    (_pathsOf[name] ??= {}).add(path);
  }

  /// Takes out [paths]; those that are not there are skipped.
  void removeAll(Iterable<String> paths) {
    for (final path in paths) {
      final name = _nameOf.remove(path);
      if (name == null) continue;
      final others = _pathsOf[name]!..remove(path);
      if (others.isEmpty) _pathsOf.remove(name);
    }
  }

  /// Takes out, and returns, the files of the entry whose files have the
  /// name [name].
  List<String> takeOf(String name) {
    final paths = _pathsOf.remove(name);
    if (paths == null) return const [];
    paths.forEach(_nameOf.remove);
    return [...paths];
  }

  /// Takes out every file.
  void clear() {
    _nameOf.clear();
    _pathsOf.clear();
  }

  @override
  bool contains(Object? element) => _nameOf.containsKey(element);

  @override
  bool get isEmpty => _nameOf.isEmpty;

  @override
  bool get isNotEmpty => _nameOf.isNotEmpty;

  @override
  int get length => _nameOf.length;

  @override
  Iterator<String> get iterator => _nameOf.keys.iterator;

  /// How many names have files: for tests.
  @visibleForTesting
  int get names => _pathsOf.length;
}
