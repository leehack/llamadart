@TestOn('vm')
library;

import 'dart:io';

import 'package:pub_semver/pub_semver.dart';
import 'package:test/test.dart';
import 'package:yaml/yaml.dart';

import 'support/genkit_dependency_ceiling.dart';

/// Raise together with the adapter's tested llamadart range, docs and changelog.
const _expectedCeiling = '0.36.0';

void main() {
  final ceiling = genkitLlamadartCeiling(
    File('packages/genkit_llamadart/pubspec.yaml').readAsStringSync(),
  );

  test('reads the exclusive upper bound of a range', () {
    expect(
      genkitLlamadartCeiling(
        "dependencies:\n  llamadart: '>=0.21.0 <0.24.0'\n",
      ),
      Version.parse('0.24.0'),
    );
  });

  test('rejects unbounded and inclusive upper bounds', () {
    for (final constraint in ['>=0.21.0', '>=0.21.0 <=0.24.0']) {
      expect(
        () => genkitLlamadartCeiling(
          "dependencies:\n  llamadart: '$constraint'\n",
        ),
        throwsFormatException,
        reason: constraint,
      );
    }
  });

  test('pubspec pins the llamadart upper bound', () {
    expect(ceiling, Version.parse(_expectedCeiling));
  });

  test(
    'DartPad example requires llamadart 0.32.0 through the adapter ceiling',
    () {
      final example = File(
        'packages/genkit_llamadart/example/dartpad/pubspec.yaml',
      ).readAsStringSync();
      final dependencies =
          (loadYaml(example) as YamlMap)['dependencies'] as YamlMap;
      expect(dependencies['llamadart'], '>=0.32.0 <$_expectedCeiling');
      expect(genkitLlamadartCeiling(example), Version.parse(_expectedCeiling));
    },
  );

  for (final path in [
    'website/docs/integrations/genkit.md',
    'website/docs/integrations/choosing-an-api.md',
  ]) {
    test('$path names the llamadart upper bound $_expectedCeiling', () {
      expect(
        File(path).readAsStringSync(),
        contains('>=0.21.0 <$_expectedCeiling'),
      );
    });
  }
}
