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
    YamlMap workflow(String name) =>
        loadYaml(_read('.github/workflows/$name.yml')) as YamlMap;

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
      final pages = workflow('docs_pages');
      expect(pages['on']['workflow_run']['workflows'], [
        workflow('publish_pubdev')['name'],
      ]);
      expect(
        pages['jobs']['build']['if'],
        contains("github.event.workflow_run.conclusion == 'success'"),
      );
    });

    test('ineligible publication runs use a separate concurrency group', () {
      final concurrency = workflow('docs_pages')['concurrency'];
      expect(
        concurrency['group'],
        'docs-pages'
        r"${{ github.event_name == 'workflow_run' && "
        "(github.event.workflow_run.conclusion != 'success' || "
        "github.event.workflow_run.event != 'push') && '-skipped' || '' }}",
      );
    });

    for (final (tag, requiredVersion) in [
      ('v1.2.3', '1.2.3'),
      ('v1.2.3-rc.1', ''),
      ('v1.2.3+build.1', ''),
      ('', ''),
    ]) {
      test(
        'Pages build receives the required docs version for ${tag.isEmpty ? 'no tag' : tag}',
        () async {
          final steps =
              workflow('docs_pages')['jobs']['build']['steps'] as List;
          final step = steps.singleWhere(
            (step) => step['name'] == 'Build documentation site',
          );
          expect(
            step['env']['RELEASE_TAG'],
            r'${{ github.event.workflow_run.head_branch }}',
          );

          final directory = Directory.systemTemp.createTempSync('docs-deploy-');
          addTearDown(() => directory.deleteSync(recursive: true));
          final build = File('${directory.path}/tool/docs/build_site.sh');
          build.parent.createSync(recursive: true);
          build.writeAsStringSync(
            '#!/bin/bash\n'
            r'printf "%s\n" "${DOCS_REQUIRE_VERSION?DOCS_REQUIRE_VERSION was not passed}"'
            '\n',
          );
          final chmod = await Process.run('chmod', ['+x', build.path]);
          expect(chmod.exitCode, 0, reason: '${chmod.stderr}');

          final result = await Process.run(
            'bash',
            ['-e', '-c', step['run'] as String],
            workingDirectory: directory.path,
            environment: {'RELEASE_TAG': tag},
            includeParentEnvironment: false,
          );
          expect(result.exitCode, 0, reason: '${result.stderr}');
          expect(result.stdout, '$requiredVersion\n');
        },
        skip: Platform.isWindows ? 'requires a POSIX Bash runtime' : false,
      );
    }

    test('CI docs build includes the untagged release candidate', () {
      final docsCheck = workflow('ci')['jobs']['docs-check'];
      expect(docsCheck['env']['DOCS_CANDIDATE'], '1');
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
