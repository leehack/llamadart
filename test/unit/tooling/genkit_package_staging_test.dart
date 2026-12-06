@TestOn('vm')
library;

import 'dart:io';

import 'package:test/test.dart';
import 'package:yaml/yaml.dart';

import 'support/bounded_process.dart';

void main() {
  const source = 'packages/genkit_llamadart';
  const required = ['pubspec.yaml', 'README.md', 'CHANGELOG.md', 'LICENSE'];
  const exclusions = [
    'pubspec_overrides.yaml',
    'pubspec.lock',
    '.git/config',
    '.github/workflows/publish.yml',
    '.dart_tool/assets.dill',
    'build/output',
    'coverage/lcov.info',
    'run.log',
    'coverage.profraw',
    '__pycache__/helper.py',
    'example/dartpad/local.pyc',
    'example/dartpad/pubspec.lock',
    'example/dartpad/pubspec_overrides.yaml',
  ];
  test(
    'publisher CLI preserves the adapter tree and prints the staged path',
    () async {
      final scratch = Directory.systemTemp.createTempSync('genkit_staging_');
      addTearDown(() => scratch.deleteSync(recursive: true));
      final destination = Directory('${scratch.path}/new-parent/package');
      final result = await runBoundedProcess(Platform.resolvedExecutable, [
        'tool/release/stage_companion_package.dart',
        '--refuse-symlinks',
        source,
        destination.path,
      ], timeout: const Duration(seconds: 30));
      expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
      expect(result.stderr, isEmpty);
      final staged = destination.resolveSymbolicLinksSync();
      expect(result.stdout, '$staged${Platform.isWindows ? '\r\n' : '\n'}');
      for (final path in [
        ...required,
        'lib/genkit_llamadart.dart',
        'example/genkit_llamadart_example.dart',
        'example/dartpad/pubspec.yaml',
        'example/dartpad/lib/main.dart',
        'example/dartpad/lib/bridge_bootstrap_web.dart',
        'doc/usage.md',
        'skills/genkit-llamadart-getting-started/SKILL.md',
      ]) {
        expect(
          File('${destination.path}/$path').readAsBytesSync(),
          File('packages/genkit_llamadart/$path').readAsBytesSync(),
          reason: path,
        );
      }
      for (final path in [...exclusions, '.dart_tool', '.github']) {
        expect(
          FileSystemEntity.typeSync('${destination.path}/$path'),
          FileSystemEntityType.notFound,
          reason: path,
        );
      }
    },
  );

  test('publisher CLI rejects malformed arguments with exit 2', () async {
    for (final help in ['-h', '--help']) {
      final result = await runBoundedProcess(Platform.resolvedExecutable, [
        'tool/release/stage_companion_package.dart',
        '--refuse-symlinks',
        source,
        '$help=bad',
      ], timeout: const Duration(seconds: 30));
      expect(result.exitCode, 2);
      expect(result.stdout, isEmpty);
      expect(result.stderr, contains("ignored explicit argument 'bad'"));
    }
  });

  for (final (file, job, step) in [
    ('ci', 'genkit', 'Verify standalone adapter archive and score'),
    ('publish_genkit_pubdev', 'verify', 'Stage standalone package'),
    ('publish_genkit_pubdev', 'publish', 'Stage standalone package'),
  ]) {
    test('$file/$job invokes standalone Dart staging', () {
      final workflow = loadYaml(
        File('.github/workflows/$file.yml').readAsStringSync(),
      );
      final steps = workflow['jobs'][job]['steps'] as YamlList;
      final stage = steps.singleWhere((entry) => entry['name'] == step);
      expect(
        (stage['run'] as String).split('\n').first,
        r'dart tool/release/stage_companion_package.dart --refuse-symlinks packages/genkit_llamadart "$RUNNER_TEMP/genkit-package"',
      );
    });
  }
}
