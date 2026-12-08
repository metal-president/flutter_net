@TestOn('vm')
library;

import 'package:net_cache/src/io/replaced_files.dart';
import 'package:test/test.dart';

void main() {
  late ReplacedFiles files;

  setUp(() => files = ReplacedFiles());

  // Both ways of finding a file say the same.
  void check(Map<String, List<String>> expected) {
    final paths = [for (final list in expected.values) ...list];
    expect(files.toSet(), paths.toSet());
    expect(files.length, paths.length);
    expect(files.isEmpty, paths.isEmpty);
    expect(files.names, expected.length);
    for (final path in paths) {
      expect(files.contains(path), isTrue, reason: path);
    }
  }

  test('finds the files by path and by the name of their entry', () {
    files
      ..add('a', 'data/a-1')
      ..add('a', 'headers/a-1')
      ..add('b', 'data/b-1.png');
    check({
      'a': ['data/a-1', 'headers/a-1'],
      'b': ['data/b-1.png'],
    });
    expect([...files], ['data/a-1', 'headers/a-1', 'data/b-1.png']);
    expect(files.contains('data/c-1'), isFalse);
  });

  test('a path added twice is there once', () {
    files
      ..add('a', 'data/a-1')
      ..add('a', 'data/a-1');
    check({
      'a': ['data/a-1'],
    });
    files.removeAll(['data/a-1']);
    check({});
  });

  test('removing paths skips those that are not there, and leaves no name '
      'without a path', () {
    files
      ..add('a', 'data/a-1')
      ..add('a', 'headers/a-1')
      ..add('b', 'data/b-1');
    files.removeAll(['data/a-1', 'data/none']);
    check({
      'a': ['headers/a-1'],
      'b': ['data/b-1'],
    });
    files.removeAll(['headers/a-1']);
    check({
      'b': ['data/b-1'],
    });
    expect(files.takeOf('a'), isEmpty);
  });

  test('takes out the files of one entry, of every version', () {
    files
      ..add('a', 'data/a-1')
      ..add('a', 'headers/a-1')
      ..add('b', 'data/b-1')
      ..add('a', 'data/a-2')
      ..add('a', 'headers/a-2');
    expect(files.takeOf('a'), [
      'data/a-1',
      'headers/a-1',
      'data/a-2',
      'headers/a-2',
    ]);
    check({
      'b': ['data/b-1'],
    });
    // Nothing is left of it to take or to remove.
    expect(files.takeOf('a'), isEmpty);
    files.removeAll(['data/a-1']);
    check({
      'b': ['data/b-1'],
    });
  });

  test('a copy of the paths can be removed while it is gone through, as a '
      'flush does', () {
    files
      ..add('a', 'data/a-1')
      ..add('b', 'data/b-1');
    final replaced = [...files];
    // One more comes while the index is written: it stays.
    files.add('c', 'data/c-1');
    files.removeAll(replaced);
    check({
      'c': ['data/c-1'],
    });
  });

  test('names with dots and dashes are told apart as they are', () {
    files
      ..add('a.b-c', 'data/a.b-c-1.png')
      ..add('a', 'data/a-1.png')
      ..add('a.b', 'data/a.b-1');
    expect(files.takeOf('a'), ['data/a-1.png']);
    expect(files.takeOf('a.b'), ['data/a.b-1']);
    check({
      'a.b-c': ['data/a.b-c-1.png'],
    });
  });

  test('clear takes out everything', () {
    files
      ..add('a', 'data/a-1')
      ..add('b', 'data/b-1');
    files.clear();
    check({});
    expect(files.takeOf('a'), isEmpty);
  });
}
