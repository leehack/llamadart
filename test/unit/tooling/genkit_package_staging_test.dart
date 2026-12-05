@TestOn('vm')
library;

import 'dart:io';

import 'package:test/test.dart';
import 'package:yaml/yaml.dart';

import '../../../tool/release/stage_genkit_package.dart';
import 'support/bounded_process.dart';

void main() {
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
  late Directory scratch;
  late Directory source;
  late Directory destination;

  File fixture(String path) {
    final file = File('${source.path}/$path');
    file.parent.createSync(recursive: true);
    return file..writeAsBytesSync([255, 0, 10, ...path.codeUnits]);
  }

  setUp(() {
    scratch = Directory.systemTemp.createTempSync('genkit_staging_');
    addTearDown(() => scratch.deleteSync(recursive: true));
    source = Directory('${scratch.path}/source')..createSync();
    destination = Directory('${scratch.path}/new-parent/package');
    for (final path in required) {
      fixture(path);
    }
  });

  test('copies package files byte for byte and omits excluded inputs', () {
    const included = [
      ...required,
      'lib/genkit_llamadart.dart',
      'skills/guide/SKILL.md',
      'doc/usage.md',
      'test/test.dart',
      'example/main.dart',
      'example/dartpad/pubspec.yaml',
      'example/dartpad/lib/main.dart',
    ];
    for (final path in [...included, ...exclusions]) {
      fixture(path);
    }
    Directory('${source.path}/empty').createSync();
    final staged = stageGenkitPackage(source, destination);
    final stagedFiles = staged
        .listSync(recursive: true)
        .whereType<File>()
        .map((file) => file.path.substring(staged.path.length + 1))
        .map((path) => path.replaceAll(Platform.pathSeparator, '/'));
    expect(stagedFiles, unorderedEquals(included));
    for (final path in included) {
      expect(
        File('${staged.path}/$path').readAsBytesSync(),
        File('${source.path}/$path').readAsBytesSync(),
        reason: path,
      );
    }
    expect(Directory('${staged.path}/empty').existsSync(), isFalse);
    expect(File('${source.path}/pubspec_overrides.yaml').existsSync(), isTrue);
  });

  test('refuses existing and nested destinations before copying', () {
    for (final target in [source, Directory('${source.path}/nested')]) {
      expect(() => stageGenkitPackage(source, target), throwsFormatException);
    }
    final existing = Directory('${scratch.path}/existing')..createSync();
    final marker = File('${existing.path}/marker')..writeAsStringSync('keep');
    expect(
      () => stageGenkitPackage(source, existing),
      throwsA(
        isA<FormatException>().having(
          (error) => error.message,
          'message',
          'Destination already exists; choose a new directory',
        ),
      ),
    );
    expect(marker.readAsStringSync(), 'keep');
  });

  test('requires the standalone package manifest and release documents', () {
    for (final path in required) {
      File('${source.path}/$path').deleteSync();
      expect(
        () => stageGenkitPackage(source, destination),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            'Missing package file: $path',
          ),
        ),
      );
      expect(destination.parent.existsSync(), isFalse);
      fixture(path);
    }
  });

  test(
    'rejects a dangling package link but skips excluded links',
    () {
      Link('${source.path}/.git').createSync('${scratch.path}/outside');
      final escaped = Link('${source.path}/escaped.log')
        ..createSync('${scratch.path}/outside');
      expect(
        () => stageGenkitPackage(source, destination),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            'Package contains a symlink: escaped.log',
          ),
        ),
      );
      expect(destination.parent.existsSync(), isFalse);
      escaped.deleteSync();
      expect(stageGenkitPackage(source, destination).existsSync(), isTrue);
    },
    skip: Platform.isWindows
        ? 'Windows link fixtures require elevation'
        : false,
  );

  test(
    'rejects a destination aliased into the source',
    () {
      final alias = Link('${scratch.path}/alias')..createSync(source.path);
      expect(
        () => stageGenkitPackage(source, Directory('${alias.path}/nested/new')),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            'Destination must be outside the source package',
          ),
        ),
      );
      expect(Directory('${source.path}/nested').existsSync(), isFalse);
    },
    skip: Platform.isWindows
        ? 'Windows link fixtures require elevation'
        : false,
  );

  test(
    'publisher CLI preserves the adapter tree and prints the staged path',
    () async {
      final result = await runBoundedProcess(Platform.resolvedExecutable, [
        'tool/release/stage_genkit_package.dart',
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
        'tool/release/stage_genkit_package.dart',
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
        r'dart tool/release/stage_genkit_package.dart "$RUNNER_TEMP/genkit-package"',
      );
    });
  }
}
