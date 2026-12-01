@TestOn('vm')
library;

import 'dart:io';

import 'package:test/test.dart';
import 'package:yaml/yaml.dart';

import 'support/genkit_dependency_floor.dart';

void main() {
  final floor = genkitLlamadartFloor(
    File('packages/genkit_llamadart/pubspec.yaml').readAsStringSync(),
  );

  for (final (path, claim) in <(String, String)>[
    (
      'website/docs/maintainers/genkit-package.md',
      'published llamadart $floor',
    ),
    ('packages/genkit_llamadart/README.md', 'llamadart $floor or newer'),
    ('packages/genkit_llamadart/doc/migration.md', 'llamadart $floor or newer'),
    (
      'packages/genkit_llamadart/doc/tool-input-schemas.md',
      'llamadart $floor or newer',
    ),
    ('.github/workflows/ci.yml', 'llamadart@$floor '),
  ]) {
    test('$path names the genkit_llamadart llamadart floor $floor', () {
      expect(File(path).readAsStringSync(), contains(claim));
    });
  }

  test(
    'website/docs/maintainers/genkit-package.md records the genkit-dart fork and CI lane policy',
    () {
      final doc = File(
        'website/docs/maintainers/genkit-package.md',
      ).readAsStringSync().replaceAll(RegExp(r'\s+'), ' ');
      for (final claim in [
        'genkit-ai/genkit-dart',
        'leehack/genkit-dart',
        'upstream-contribution staging fork',
        'no release routing',
        'latest-compatible',
        'lower-bound',
        'required (blocking)',
        'no advisory fork lane',
        'stay archived',
        'low priority',
      ]) {
        expect(doc, contains(claim));
      }
    },
  );

  test(
    'genkit adapter and workflows consume hosted upstream genkit without fork overrides',
    () {
      const publishWorkflow = '.github/workflows/publish_genkit_pubdev.yml';
      for (final path in [
        'packages/genkit_llamadart/pubspec.yaml',
        'packages/genkit_llamadart/example/dartpad/pubspec.yaml',
        '.github/workflows/ci.yml',
        publishWorkflow,
      ]) {
        expect(
          File(path).readAsStringSync(),
          isNot(contains('leehack/genkit-dart')),
          reason: path,
        );
      }

      final workflow = loadYaml(File(publishWorkflow).readAsStringSync());
      final jobs = workflow['jobs'] as YamlMap;
      final publish = jobs['publish'] as YamlMap;
      final release = jobs['release'] as YamlMap;
      expect(
        publish['needs'],
        containsAll(['verify', 'dependency-compatibility']),
        reason: 'publish.needs',
      );
      expect(
        release['needs'],
        containsAll(['verify', 'dependency-compatibility', 'publish']),
        reason: 'release.needs',
      );
    },
  );
}
