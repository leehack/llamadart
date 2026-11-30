@TestOn('vm')
library;

import 'dart:io';

import 'package:test/test.dart';

import 'support/genkit_dependency_floor.dart';

void main() {
  final pubspec = File(
    'packages/genkit_llamadart/pubspec.yaml',
  ).readAsStringSync();
  final floor = genkitLlamadartFloor(pubspec);
  final ceiling = genkitLlamadartCeiling(pubspec);

  test('genkit_llamadart caps llamadart at the next unsupported minor', () {
    expect(ceiling, greaterThan(floor));
    expect(ceiling.patch, 0);
  });

  for (final (path, claim) in <(String, String)>[
    (
      'website/docs/integrations/genkit.md',
      'llamadart $floor up to, but excluding, $ceiling',
    ),
    (
      'website/docs/integrations/choosing-an-api.md',
      'llamadart >=$floor <$ceiling',
    ),
  ]) {
    test('$path names the genkit_llamadart llamadart range', () {
      expect(File(path).readAsStringSync(), contains(claim));
    });
  }
}
