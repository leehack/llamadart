@TestOn('vm')
library;

import 'dart:io';

import 'package:test/test.dart';
import 'package:yaml/yaml.dart';

const _reopenScript = 'tool/release/reopen_unreleased_changelog.dart';
const _generated = [
  'website/versions.json',
  'website/versioned_docs',
  'website/versioned_sidebars',
];

void main() {
  group('released docs are built from tags', () {
    test('no generated docs version is tracked', () {
      final result = Process.runSync('git', ['ls-files', '--', ..._generated]);
      expect(result.exitCode, 0, reason: '${result.stderr}');
      expect(result.stdout, isEmpty);
      expect(
        _read('.gitignore').split('\n'),
        containsAll([
          '/website/versions.json',
          '/website/versioned_docs/',
          '/website/versioned_sidebars/',
        ]),
      );
      expect(
        File('.github/workflows/docs_version_cut.yml').existsSync(),
        isFalse,
      );
    });

    test('the site build materializes before Jaspr', () {
      final script = _read('tool/docs/build_site.sh');
      final materialize = script.indexOf(
        'dart run tool/materialize_versions.dart',
      );
      expect(materialize, greaterThanOrEqualTo(0));
      expect(
        materialize,
        lessThan(script.indexOf('dart run jaspr_cli:jaspr build')),
      );
    });

    test('a successful core publish deploys the docs', () {
      YamlMap workflow(String name) =>
          loadYaml(_read('.github/workflows/$name.yml')) as YamlMap;
      final pages = workflow('docs_pages');
      expect(pages['on']['workflow_run']['workflows'], [
        workflow('publish_pubdev')['name'],
      ]);
      expect(
        pages['jobs']['build']['if'],
        contains("github.event.workflow_run.conclusion == 'success'"),
      );
    });
  });

  // The v0.20.2 tag's docs workflow still runs this command.
  group(_reopenScript, () {
    late Directory directory;
    setUp(() {
      directory = Directory.systemTemp.createTempSync('reopen-changelog-');
    });
    tearDown(() => directory.deleteSync(recursive: true));

    ProcessResult run(List<String> arguments) => Process.runSync(
      Platform.resolvedExecutable,
      [File(_reopenScript).absolute.path, ...arguments],
      workingDirectory: directory.path,
    );

    test('writes nothing', () {
      final result = run(const []);
      expect(result.exitCode, 0, reason: '${result.stderr}');
      expect(directory.listSync(), isEmpty);
    });

    test('rejects arguments', () {
      final result = run(['--write']);
      expect(result.exitCode, 64, reason: '${result.stderr}');
      expect(result.stderr, contains('Usage: dart $_reopenScript'));
      expect(directory.listSync(), isEmpty);
    });
  });
}

String _read(String path) =>
    File(path).readAsStringSync().replaceAll('\r\n', '\n');
