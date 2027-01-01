// The switches of the tests of this package are not part of what an app sees.
@TestOn('vm')
library;

import 'dart:io';

import 'package:test/test.dart';

void main() {
  test('no library of the package exports the switch that has interrupted '
      'downloads continued, and only its own file sets it', () {
    final exports = RegExp(r"""export\s+['"]([^'"]+)['"]""");
    final libraries = [
      for (final file in Directory('lib').listSync())
        if (file is File && file.path.endsWith('.dart')) file.uri,
    ];
    expect(libraries, hasLength(greaterThan(4)));
    final seen = <Uri>{};
    void follow(Uri library) {
      if (!seen.add(library)) return;
      final text = File.fromUri(library).readAsStringSync();
      for (final export in exports.allMatches(text)) {
        final target = export.group(1)!;
        // (A name of another package is none of ours.)
        if (Uri.parse(target).hasScheme) {
          expect(target, isNot(startsWith('package:net_cache/')));
          continue;
        }
        follow(library.resolve(target));
      }
    }

    libraries.forEach(follow);
    expect(seen.length, greaterThan(libraries.length));
    expect(
      seen.map((file) => file.pathSegments.last),
      isNot(contains('resuming.dart')),
    );
    final using = [
      for (final file in Directory('lib').listSync(recursive: true))
        if (file is File &&
            file.path.endsWith('.dart') &&
            file.readAsStringSync().contains('debugContinuesDownloads'))
          file.uri.pathSegments.last,
    ];
    expect(using, ['resuming.dart']);
  });

  for (final assertions in [true, false]) {
    test('the switch ${assertions ? 'works' : 'does nothing'} '
        '${assertions ? 'with' : 'without'} assertions', () async {
      final ran = await Process.run(Platform.resolvedExecutable, [
        if (assertions) '--enable-asserts',
        'test/without_assertions.dart',
      ]);
      expect(ran.stderr, isEmpty);
      expect('${ran.stdout}'.trim(), 'continues: $assertions');
    });
  }
}
