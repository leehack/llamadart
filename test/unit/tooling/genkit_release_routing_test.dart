@TestOn('vm && !windows')
library;

import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';
import 'package:yaml/yaml.dart';

import 'support/bounded_process.dart';

const _sha = '1111111111111111111111111111111111111111';
const _otherSha = '2222222222222222222222222222222222222222';
const _tag = 'genkit_llamadart-v1.5.0';
const _tagRef = 'refs/tags/$_tag';
const _package = 'packages/genkit_llamadart';
const _pubspec = 'name: genkit_llamadart\nversion: 1.5.0\n';
const _changelog = '## 1.5.0 - 2026-09-28\n';
const _genkitWorkflow = 'release_genkit_on_prep_merge.yml';
const _coreWorkflow = 'release_on_prep_merge.yml';
const _publishWorkflow = 'publish_genkit_pubdev.yml';
const _gate = 'Check release-prep gate';
const _scope = 'Validate release-prep scope';
const _state = 'Validate release state';
const _dispatch = 'Dispatch publish workflow';
const _wait = 'Wait for publication';
const _verifyTag = 'Verify package-specific stable tag';
const _goodFiles = [
  {'filename': '$_package/pubspec.yaml', 'status': 'modified'},
  {'filename': '$_package/CHANGELOG.md', 'status': 'modified'},
];

const _shim = r'''#!/bin/bash
set -eu
case "${0##*/}:$*" in
  "git:rev-parse HEAD") printf '%s\n' "$FIXTURE_SHA" ;;
  git:ls-remote\ --tags\ origin\ *) printf '%s\n' "$FIXTURE_TAGS" ;;
  curl:*pub.dev/*) printf '%s' "$FIXTURE_PUB_HTTP"; exit "$FIXTURE_CURL_EXIT" ;;
  curl:*) printf '%s' "$FIXTURE_RELEASE_HTTP"; exit "$FIXTURE_CURL_EXIT" ;;
  gh:*\/files) printf '%s\n' "$FIXTURE_FILES"; exit "$FIXTURE_FILES_EXIT" ;;
  gh:*\/runs\?*) printf '%s\n' "$FIXTURE_RUNS"; exit "$FIXTURE_RUNS_EXIT" ;;
  gh:api\ --method\ POST\ *|gh:release\ create\ *)
    printf '%s\0' "$@" >> "$MUTATIONS"
    printf '\n' >> "$MUTATIONS"
    ;;
  *)
    printf 'Unexpected fixture command: %s %s\n' "${0##*/}" "$*" >&2
    exit 99
    ;;
esac
''';

class _ReleaseFixture {
  _ReleaseFixture() {
    root = Directory.systemTemp.createTempSync('genkit-release-');
    addTearDown(() => root.deleteSync(recursive: true));
    final bin = Directory('${root.path}/bin')..createSync();
    // Use the SDK binary so Flutter's launcher cannot reach the fake git.
    Link('${bin.path}/dart').createSync(Platform.resolvedExecutable);
    for (final name in ['git', 'gh', 'curl']) {
      final file = File('${bin.path}/$name')..writeAsStringSync(_shim);
      final result = Process.runSync('chmod', ['0755', file.path]);
      expect(result.exitCode, 0, reason: '${result.stderr}');
    }
    Directory('${root.path}/$_package').createSync(recursive: true);
    final releaseTools = Directory('${root.path}/tool/release')
      ..createSync(recursive: true);
    for (final name in [
      'genkit_release_helpers.sh',
      'check_genkit_prep.dart',
    ]) {
      File('tool/release/$name').copySync('${releaseTools.path}/$name');
    }
    pubspec.writeAsStringSync(_pubspec);
    changelog.writeAsStringSync(_changelog);
    environment = {
      'PATH': '${bin.path}:${Platform.environment['PATH'] ?? ''}',
      'GITHUB_WORKSPACE': root.path,
      'GITHUB_REPOSITORY': 'leehack/llamadart',
      'GITHUB_EVENT_PATH': '${root.path}/event.json',
      'GITHUB_OUTPUT': '${root.path}/output',
      'MUTATIONS': mutationLog.path,
      'GH_TOKEN': 'test-token',
      'PR_NUMBER': '20',
      'BRANCH_VERSION': '1.5.0',
      'RELEASE_SHA': _sha,
      'TAG': _tag,
      'PACKAGE_NAME': 'genkit_llamadart',
      'VERSION': '1.5.0',
      'RELEASE_WAIT_ATTEMPTS': '1',
      'RELEASE_WAIT_INTERVAL_SECONDS': '1',
    };
  }

  late final Directory root;
  late final Map<String, String> environment;
  String branch = 'release/$_tag';
  String headRepository = 'leehack/llamadart';
  List<String> labels = [];
  String tags = '';
  String pubHttp = '404';
  String releaseHttp = '404';
  int curlExit = 0;
  List<List<Map<String, String>>> files = [_goodFiles];
  int filesExit = 0;
  List<Map<String, String>> runs = [];
  int runsExit = 0;

  File get pubspec => File('${root.path}/$_package/pubspec.yaml');
  File get changelog => File('${root.path}/$_package/CHANGELOG.md');
  File get mutationLog => File('${root.path}/mutations');
  List<List<String>> get mutations => [
    if (mutationLog.existsSync())
      for (final line in mutationLog.readAsLinesSync())
        line.split('\x00').where((argument) => argument.isNotEmpty).toList(),
  ];

  void usePublishTag() => environment.addAll({
    'GITHUB_REF_TYPE': 'tag',
    'GITHUB_REF_NAME': _tag,
    'GITHUB_REF': 'refs/tags/$_tag',
  });

  Future<Map<String, String>> step(
    String name, {
    String workflow = _genkitWorkflow,
    bool success = true,
    String? error,
  }) async {
    final spec = loadYaml(
      File('.github/workflows/$workflow').readAsStringSync(),
    );
    final job = (spec['jobs'] as YamlMap).values.singleWhere(
      (job) => (job['steps'] as YamlList).any((step) => step['name'] == name),
    );
    final step = (job['steps'] as YamlList).singleWhere(
      (step) => step['name'] == name,
    );
    final script = step['run'] as String;
    expect(script, isNot(contains(r'${{')), reason: name);
    expect(
      step['working-directory'] ??
          job['defaults']?['run']?['working-directory'] ??
          spec['defaults']?['run']?['working-directory'],
      isNull,
      reason: name,
    );
    File(environment['GITHUB_EVENT_PATH']!).writeAsStringSync(
      jsonEncode({
        'pull_request': {
          'head': {
            'ref': branch,
            'repo': {'full_name': headRepository},
          },
          'labels': [
            for (final label in labels) {'name': label},
          ],
        },
      }),
    );
    final output = File(environment['GITHUB_OUTPUT']!)..writeAsStringSync('');
    final result = await runBoundedProcess(
      'bash',
      ['--noprofile', '--norc', '-e', '-o', 'pipefail', '-c', script],
      timeout: const Duration(seconds: 15),
      workingDirectory: root.path,
      environment: {
        ...environment,
        'BASH_ENV': '/dev/null',
        'FIXTURE_SHA': _sha,
        'FIXTURE_TAGS': tags,
        'FIXTURE_FILES': jsonEncode(files),
        'FIXTURE_FILES_EXIT': '$filesExit',
        'FIXTURE_RUNS': jsonEncode([
          {'workflow_runs': runs},
        ]),
        'FIXTURE_RUNS_EXIT': '$runsExit',
        'FIXTURE_CURL_EXIT': '$curlExit',
        'FIXTURE_PUB_HTTP': pubHttp,
        'FIXTURE_RELEASE_HTTP': releaseHttp,
      },
    );
    final diagnostic = '$workflow / $name\n${result.stdout}\n${result.stderr}';
    expect(
      result.stderr,
      isNot(contains('Unexpected fixture command')),
      reason: diagnostic,
    );
    expect(result.exitCode, success ? 0 : isNot(0), reason: diagnostic);
    if (error != null) {
      expect(result.exitCode, 1, reason: diagnostic);
      expect(result.stderr, contains(error), reason: diagnostic);
    }
    return {
      for (final line in output.readAsLinesSync())
        line.substring(0, line.indexOf('=')): line.substring(
          line.indexOf('=') + 1,
        ),
    };
  }
}

void main() {
  late _ReleaseFixture fixture;
  setUp(() => fixture = _ReleaseFixture());

  test('Genkit gate accepts a stable same-repository prep branch', () async {
    final output = await fixture.step(_gate);
    expect(output['should_release'], 'true');
    expect(output['branch_version'], '1.5.0');
    expect(fixture.mutations, isEmpty);
  });

  test(
    'Genkit gate skips ordinary, malformed and core prep branches',
    () async {
      for (final branch in [
        'feature/foo',
        'release/prep-merge-automation',
        'release/$_tag-rc1',
        'release/$_tag/extra',
        'release/v1x5x0',
        'release/prep-0.15.1',
        'release/v1.5.0',
        'feature/docs',
      ]) {
        fixture.branch = branch;
        fixture.labels = ['release-prep'];
        expect(
          (await fixture.step(_gate))['should_release'],
          'false',
          reason: branch,
        );
      }
      expect(fixture.mutations, isEmpty);
    },
  );

  test('Genkit label allows same-repository prep only', () async {
    fixture.branch = 'prepare-release';
    fixture.labels = ['release-prep:genkit_llamadart'];
    expect((await fixture.step(_gate))['should_release'], 'true');
    fixture.headRepository = 'fork/repo';
    expect((await fixture.step(_gate))['should_release'], 'false');
  });

  test('core gate rejects Genkit-only and cross-package prep', () async {
    fixture.labels = ['release-prep'];
    Future<String?> route() async =>
        (await fixture.step(_gate, workflow: _coreWorkflow))['should_release'];
    expect(await route(), 'false');
    fixture.branch = 'release/prep-0.15.1';
    expect(await route(), 'false');
    const coreFiles = [
      {'filename': 'pubspec.yaml', 'status': 'modified'},
      {'filename': 'CHANGELOG.md', 'status': 'modified'},
    ];
    fixture.files = [coreFiles];
    expect(await route(), 'true');
    fixture.files = [
      [...coreFiles, _goodFiles.first],
    ];
    expect(await route(), 'false');
    fixture.files = [
      [
        ...coreFiles,
        {
          'filename': 'doc/moved-adapter.md',
          'previous_filename': '$_package/README.md',
          'status': 'renamed',
        },
      ],
    ];
    expect(await route(), 'false');
    fixture.filesExit = 1;
    await fixture.step(_gate, workflow: _coreWorkflow, success: false);
    expect(fixture.mutations, isEmpty);
  });

  test('scope accepts the two modified files across multiple pages', () async {
    fixture.files = [
      [_goodFiles.first],
      [_goodFiles.last],
    ];
    await fixture.step(_scope);
  });

  test('scope rejects extra, missing, duplicate and removed files', () async {
    for (final files in [
      [
        ..._goodFiles,
        {'filename': 'lib/x.dart', 'status': 'modified'},
      ],
      [_goodFiles.first],
      [..._goodFiles, _goodFiles.first],
      [
        _goodFiles.first,
        {..._goodFiles.last, 'status': 'removed'},
      ],
    ]) {
      fixture.files = [files];
      await fixture.step(_scope, success: false, error: 'must modify only');
    }
  });

  test('scope rejects partial API results even with both files', () async {
    fixture.filesExit = 1;
    await fixture.step(_scope, success: false);
  });

  test('new release binds the exact checkout SHA', () async {
    final output = await fixture.step(_state);
    expect(output['should_dispatch'], 'true');
    expect(output['release_sha'], _sha);
    expect(output['tag_sha'], isEmpty);
    expect(fixture.mutations, isEmpty);
  });

  test('matching lightweight and annotated tags use the commit SHA', () async {
    for (final tags in [
      '$_sha\t$_tagRef',
      '$_otherSha\t$_tagRef\n$_sha\t$_tagRef^{}',
    ]) {
      fixture.tags = tags;
      expect((await fixture.step(_state))['tag_sha'], _sha);
    }
  });

  test('conflicting tag fails closed', () async {
    fixture.tags = '$_otherSha\t$_tagRef';
    await fixture.step(_state, success: false, error: 'already points to');
  });

  test('branch version and changelog must match the package', () async {
    fixture.environment['BRANCH_VERSION'] = '9.9.9';
    await fixture.step(_state, success: false);
    fixture.environment['BRANCH_VERSION'] = '1.5.0';
    for (final heading in [
      '## Unreleased',
      '## 1.4.0 - 2026-09-28',
      '## 1.5.0',
    ]) {
      fixture.changelog.writeAsStringSync('$heading\n');
      await fixture.step(_state, success: false);
    }
  });

  test('release state and publisher require an ISO changelog date', () async {
    fixture.usePublishTag();
    for (final date in [
      '2026-9-28',
      'soon',
      '2026-09-28T00:00',
      '2026-09-28 extra',
    ]) {
      fixture.changelog.writeAsStringSync('## 1.5.0 - $date\n');
      await fixture.step(_state, success: false);
      await fixture.step(
        _verifyTag,
        workflow: _publishWorkflow,
        success: false,
      );
    }
  });

  test('published version requires its tag and suppresses dispatch', () async {
    fixture.pubHttp = '200';
    await fixture.step(_state, success: false, error: 'without the expected');
    fixture.tags = '$_sha\t$_tagRef';
    final output = await fixture.step(_state);
    expect(output['should_dispatch'], 'false');
    expect(output['release_live'], 'false');
  });

  test('GitHub Release without matching pub.dev version fails', () async {
    fixture.releaseHttp = '200';
    await fixture.step(_state, success: false, error: 'is missing on pub.dev');
  });

  test('HTTP and transport lookup errors fail closed', () async {
    for (final status in ['401', '403', '429', '500']) {
      fixture.pubHttp = status;
      await fixture.step(
        _state,
        success: false,
        error: 'Release lookup failed (HTTP $status)',
      );
      fixture.pubHttp = '404';
      fixture.releaseHttp = status;
      await fixture.step(
        _state,
        success: false,
        error: 'Release lookup failed (HTTP $status)',
      );
      fixture.releaseHttp = '404';
    }
    fixture.curlExit = 7;
    await fixture.step(_state, success: false);
    expect(fixture.mutations, isEmpty);
  });

  test('tag creation uses the exact merge SHA', () async {
    await fixture.step('Create release tag');
    expect(
      fixture.mutations.single,
      containsAll(['sha=$_sha', 'ref=$_tagRef']),
    );
  });

  test('dispatch uses the package tag', () async {
    await fixture.step(_dispatch);
    expect(fixture.mutations.single, contains('ref=$_tag'));
  });

  test('retry waits for an active publisher', () async {
    for (final status in ['queued', 'in_progress', 'waiting']) {
      fixture.runs = [
        {'head_branch': _tag, 'status': status},
      ];
      await fixture.step(_dispatch);
    }
    expect(fixture.mutations, isEmpty);
  });

  test('completed failed publication can be retried', () async {
    fixture.runs = [
      {'head_branch': _tag, 'status': 'completed', 'conclusion': 'failure'},
    ];
    await fixture.step(_dispatch);
    expect(fixture.mutations.single, contains('ref=$_tag'));
  });

  test('run lookup failure blocks dispatch', () async {
    fixture.runsExit = 1;
    await fixture.step(_dispatch, success: false);
    expect(fixture.mutations, isEmpty);
  });

  test('repair requires an existing package tag', () async {
    await fixture.step('Repair missing GitHub Release');
    expect(fixture.mutations.single, contains('--verify-tag'));
  });

  test('wait requires both publication surfaces', () async {
    await fixture.step(_wait, success: false, error: 'before the wait limit');
    fixture.pubHttp = '200';
    await fixture.step(_wait, success: false, error: 'before the wait limit');
    fixture.releaseHttp = '200';
    await fixture.step(_wait);
  });

  test(
    'invalid polling settings fail before dispatch and during wait',
    () async {
      for (final key in [
        'RELEASE_WAIT_ATTEMPTS',
        'RELEASE_WAIT_INTERVAL_SECONDS',
      ]) {
        for (final value in ['0', '-1', 'oops', '1.5', '']) {
          fixture.environment[key] = value;
          final output = await fixture.step(
            _state,
            success: false,
            error: '$key must be a positive integer.',
          );
          expect(output, isNot(contains('should_dispatch')));
          await fixture.step(
            _wait,
            success: false,
            error: '$key must be a positive integer.',
          );
        }
        fixture.environment[key] = '1';
      }
      expect(fixture.mutations, isEmpty);
    },
  );

  test('publisher accepts only the matching stable package tag', () async {
    fixture.usePublishTag();
    await fixture.step(_verifyTag, workflow: _publishWorkflow);
    for (final (kind, name) in [
      ('branch', 'main'),
      ('tag', 'v1.5.1'),
      ('tag', 'v1.5.0-rc1'),
    ]) {
      fixture.environment.addAll({
        'GITHUB_REF_TYPE': kind,
        'GITHUB_REF_NAME': name,
      });
      await fixture.step(
        _verifyTag,
        workflow: _publishWorkflow,
        success: false,
      );
    }
  });

  test(
    'release state enforces canonical heading whitespace and real dates',
    () async {
      for (final branchVersion in ['1.5.0', '']) {
        fixture.environment['BRANCH_VERSION'] = branchVersion;
        fixture.changelog.writeAsStringSync('## 1.5.0 - 2024-02-29\n');
        final output = await fixture.step(_state);
        expect(output['should_dispatch'], 'true');
        expect(output['version'], '1.5.0');

        for (final heading in [
          '##  1.5.0 - 2026-09-28',
          '## 1.5.0  - 2026-09-28',
          '## 1.5.0 -  2026-09-28',
          '## 1.5.0 - 2026-09-28 ',
          '## 1.5.0 - 2026-09-28\t',
          '## 1.5.0\t-\t2026-09-28',
        ]) {
          fixture.changelog.writeAsStringSync('$heading\n');
          expect(
            await fixture.step(
              _state,
              success: false,
              error: 'CHANGELOG.md must start with',
            ),
            isEmpty,
          );
        }
        for (final date in [
          '2026-02-30',
          '2026-02-29',
          '2026-13-01',
          '2026-00-10',
          '2026-04-31',
        ]) {
          fixture.changelog.writeAsStringSync('## 1.5.0 - $date\n');
          expect(
            await fixture.step(_state, success: false, error: 'is invalid'),
            isEmpty,
          );
        }
      }
      expect(fixture.mutations, isEmpty);
    },
  );

  test('release state rejects CRLF, BOM and malformed metadata', () async {
    for (final branchVersion in ['1.5.0', '']) {
      fixture.environment['BRANCH_VERSION'] = branchVersion;
      for (final (pubspec, changelog, error) in [
        (
          _pubspec.replaceAll('\n', '\r\n'),
          _changelog,
          'pubspec version <missing>',
        ),
        (
          'name: genkit_llamadart\nversion: 1.5.0\r\n',
          _changelog,
          'pubspec version <missing>',
        ),
        (
          _pubspec,
          _changelog.replaceAll('\n', '\r\n'),
          'CHANGELOG.md must start with',
        ),
        (_pubspec, '\ufeff$_changelog', 'UTF-8 byte-order mark'),
        ('\ufeff$_pubspec', _changelog, 'UTF-8 byte-order mark'),
        (
          'name: genkit_llamadart\nversion:1.5.0\n',
          _changelog,
          'pubspec version <missing>',
        ),
        (
          'name: genkit_llamadart\ndependencies:\n  version: 1.5.0\n',
          _changelog,
          'pubspec version <missing>',
        ),
        (
          'name: genkit_llamadart\nversion: 1.5.0 extra\n',
          _changelog,
          'pubspec version <missing>',
        ),
        (
          '${_pubspec}version: 1.4.0\n',
          _changelog,
          'single top-level version line',
        ),
        (
          'name: genkit_llamadart\nversion: 1.4.0\nversion: 1.5.0\n',
          _changelog,
          'single top-level version line',
        ),
      ]) {
        fixture.pubspec.writeAsStringSync(pubspec);
        fixture.changelog.writeAsStringSync(changelog);
        expect(
          await fixture.step(_state, success: false, error: error),
          isEmpty,
        );
      }
    }
    fixture.pubspec.writeAsStringSync(
      'name: genkit_llamadart\nversion: 1.5.0-rc.1\n',
    );
    fixture.changelog.writeAsStringSync('## 1.5.0-rc.1 - 2026-09-28\n');
    expect(
      await fixture.step(
        _state,
        success: false,
        error: 'not a stable X.Y.Z version',
      ),
      isEmpty,
    );
    expect(fixture.mutations, isEmpty);
  });

  test('label-only prep validates the checked-out release metadata', () async {
    fixture.branch = 'prepare-release';
    fixture.labels = ['release-prep:genkit_llamadart'];
    final gate = await fixture.step(_gate);
    expect(gate['should_release'], 'true');
    expect(gate['branch_version'], isEmpty);
    await fixture.step(_scope);

    fixture.environment['BRANCH_VERSION'] = gate['branch_version']!;
    final output = await fixture.step(_state);
    expect(output['should_dispatch'], 'true');
    expect(output['version'], '1.5.0');
    expect(output['tag'], _tag);
    expect(output['release_sha'], _sha);
    expect(output['tag_sha'], isEmpty);

    fixture.changelog.writeAsStringSync('## 1.4.0 - 2026-09-28\n');
    expect(
      await fixture.step(
        _state,
        success: false,
        error: 'does not match pubspec version 1.5.0',
      ),
      isEmpty,
    );
    fixture.changelog.writeAsStringSync(_changelog);
    fixture.tags = '$_otherSha\t$_tagRef';
    await fixture.step(_state, success: false);
    fixture.tags = '$_sha\t$_tagRef';
    fixture.pubHttp = '200';
    final retry = await fixture.step(_state);
    expect(retry['should_dispatch'], 'false');
    expect(retry['tag_sha'], _sha);
    expect(retry['pub_live'], 'true');
    expect(fixture.mutations, isEmpty);
  });

  test('invalid branch version environment fails closed', () async {
    for (final version in ['1.5.0-rc1', '1.5.0 extra']) {
      fixture.environment['BRANCH_VERSION'] = version;
      expect(
        await fixture.step(
          _state,
          success: false,
          error: 'is not release/genkit_llamadart-vX.Y.Z',
        ),
        isEmpty,
      );
    }
    expect(fixture.mutations, isEmpty);
  });
}
