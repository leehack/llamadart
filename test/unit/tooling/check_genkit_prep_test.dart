@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';
import 'package:yaml/yaml.dart';

import '../../../tool/release/check_genkit_prep.dart';

const _branch = 'release/genkit_llamadart-v3.14.1';
const _pubspec = 'name: genkit_llamadart\nversion: 3.14.1\n';
const _changelog =
    '## 3.14.1 - 2026-11-29\n\n- Fix.\n\n## 3.14.0 - 2026-11-28\n';

List<String> _check({
  String? branch = _branch,
  String pubspec = _pubspec,
  String changelog = _changelog,
}) =>
    genkitPrepProblems(branch: branch, pubspec: pubspec, changelog: changelog);

void main() {
  test('same-repository versioned prep PRs check the candidate merge tree', () {
    final workflow =
        loadYaml(
              File(
                '.github/workflows/genkit_prep_check.yml',
              ).readAsStringSync(),
            )
            as YamlMap;
    expect(workflow['on'], {
      'pull_request': {
        'branches': ['main'],
        'types': ['opened', 'reopened', 'synchronize', 'ready_for_review'],
      },
    });
    expect(workflow['permissions'], {'contents': 'read'});
    final job = workflow['jobs']['check'] as YamlMap;
    expect(job['permissions'], isNull);
    expect(
      job['if'],
      "startsWith(github.event.pull_request.head.ref, 'release/genkit_llamadart-v') && "
      'github.event.pull_request.head.repo.full_name == github.repository',
    );
    final steps = (job['steps'] as YamlList).cast<YamlMap>();
    final checkout = steps.singleWhere(
      (step) =>
          (step['uses'] as String?)?.startsWith('actions/checkout@') ?? false,
    );
    expect(checkout['with'], {
      'ref': r'${{ github.sha }}',
      'persist-credentials': false,
    });
    final check = steps.singleWhere((step) => step.containsKey('run'));
    expect(check['if'], isNull);
    expect(check['continue-on-error'], isNull);
    expect(check['env'], {
      'HEAD_REF': r'${{ github.event.pull_request.head.ref }}',
    });
    expect(
      check['run'],
      r'dart tool/release/check_genkit_prep.dart "$HEAD_REF"',
    );
  });

  test('matches the entire versioned prep branch name', () {
    expect(_check(branch: _branch), isEmpty);
    for (final branch in ['feature/$_branch', '$_branch-rc.1']) {
      expect(_check(branch: branch), contains(contains('Branch $branch')));
    }
  });

  test('matches a standalone top-level pubspec version line', () {
    expect(_check(pubspec: '${_pubspec}dependencies: {}\n'), isEmpty);
    for (final pubspec in [
      'name: genkit_llamadart\ndependencies:\n  version: 3.14.1\n',
      'name: genkit_llamadart\nversion: 3.14.1 extra\n',
    ]) {
      expect(
        _check(pubspec: pubspec),
        contains(contains('pubspec version <missing>')),
        reason: pubspec,
      );
    }
  });

  test('accepts agreeing branch, pubspec and changelog', () {
    expect(_check(), isEmpty);
  });

  test('rejects a pubspec version that differs from the branch', () {
    expect(_check(pubspec: 'version: 3.14.0\n'), hasLength(1));
    expect(_check(pubspec: 'name: genkit_llamadart\n'), hasLength(1));
  });

  test('rejects a CRLF-terminated pubspec version', () {
    expect(
      _check(pubspec: _pubspec.replaceAll('\n', '\r\n')),
      contains(contains('pubspec version <missing>')),
    );
  });

  test('rejects a pubspec version with no separator after the colon', () {
    expect(
      _check(pubspec: _pubspec.replaceFirst('version: ', 'version:')),
      contains(contains('pubspec version <missing>')),
    );
  });

  test('CLI rejects a UTF-8 BOM before the changelog heading', () async {
    final tree = Directory.systemTemp.createTempSync('genkit-prep-bom-test-');
    addTearDown(() => tree.deleteSync(recursive: true));
    final package = Directory('${tree.path}/packages/genkit_llamadart')
      ..createSync(recursive: true);
    File('${package.path}/pubspec.yaml').writeAsStringSync(_pubspec);
    File('${package.path}/CHANGELOG.md').writeAsStringSync('\uFEFF$_changelog');

    final result = await Process.run(Platform.resolvedExecutable, [
      File('tool/release/check_genkit_prep.dart').absolute.path,
      _branch,
    ], workingDirectory: tree.path);
    expect(result.exitCode, 1, reason: result.stderr.toString());
    expect(result.stderr, contains('UTF-8 byte-order mark'));
  });

  test('rejects a stale or mismatched top changelog heading', () {
    expect(
      _check(changelog: '## 3.14.0 - 2026-11-28\n'),
      contains(contains('Top changelog version 3.14.0')),
    );
  });

  test('rejects undated, malformed and impossible-date headings', () {
    for (final heading in [
      '## 3.14.1',
      '## 3.14.1 - 2026-1-29',
      '## 3.14.1 - 2026-11-29 extra',
      '## 3.14.1 - 2026-02-30',
      '## 3.14.1 - 2026-13-01',
    ]) {
      expect(_check(changelog: '$heading\n- x\n'), isNotEmpty, reason: heading);
    }
  });

  test('rejects a removed entry', () {
    expect(_check(changelog: '- orphan\n'), isNotEmpty);
  });

  test('rejects a non-prep branch', () {
    expect(_check(branch: 'release/0.23.x'), isNotEmpty);
  });

  test('CLI exits according to the Genkit package metadata', () async {
    final script = File('tool/release/check_genkit_prep.dart').absolute.path;
    final tree = Directory.systemTemp.createTempSync('genkit-prep-test-');
    addTearDown(() => tree.deleteSync(recursive: true));
    final package = Directory('${tree.path}/packages/genkit_llamadart')
      ..createSync(recursive: true);
    final pubspec = File('${package.path}/pubspec.yaml');
    pubspec.writeAsStringSync(_pubspec);
    File('${package.path}/CHANGELOG.md').writeAsStringSync(_changelog);
    File('${tree.path}/pubspec.yaml').writeAsStringSync('version: 0.23.1\n');
    File(
      '${tree.path}/CHANGELOG.md',
    ).writeAsStringSync('## 0.23.1 - 2026-11-29\n');

    Future<ProcessResult> runChecker() => Process.run(
      Platform.resolvedExecutable,
      [script, _branch],
      workingDirectory: tree.path,
    );

    final valid = await runChecker();
    expect(valid.exitCode, 0, reason: valid.stderr.toString());

    pubspec.writeAsStringSync('version: 3.14.0\n');
    final mismatch = await runChecker();
    expect(mismatch.exitCode, 1, reason: mismatch.stderr.toString());
    expect(mismatch.stderr, contains('pubspec version 3.14.0'));
  });

  test('validateGenkitPrep validates versioned and label-only metadata', () {
    final versioned = validateGenkitPrep(
      branch: _branch,
      pubspec: _pubspec,
      changelog: _changelog,
    );
    expect(versioned.version, '3.14.1');
    expect(versioned.problems, isEmpty);

    final labelOnly = validateGenkitPrep(
      branch: null,
      pubspec: _pubspec,
      changelog: _changelog,
    );
    expect(labelOnly.version, '3.14.1');
    expect(labelOnly.problems, isEmpty);

    for (final branch in [_branch, null]) {
      final leapDay = validateGenkitPrep(
        branch: branch,
        pubspec: _pubspec,
        changelog: '## 3.14.1 - 2024-02-29\n\n- Fix.\n',
      );
      expect(leapDay.version, '3.14.1');
      expect(leapDay.problems, isEmpty);
    }
  });

  test(
    'rejects pubspec BOM, duplicate version lines, and label-only non-stable versions',
    () {
      for (final branch in [_branch, null]) {
        expect(
          _check(branch: branch, pubspec: '\uFEFF$_pubspec'),
          contains(contains('UTF-8 byte-order mark')),
        );
        for (final duplicate in [
          'name: genkit_llamadart\nversion: 3.14.1\nversion: 3.14.0\n',
          'name: genkit_llamadart\nversion: 3.14.0\nversion: 3.14.1\n',
        ]) {
          expect(
            _check(branch: branch, pubspec: duplicate),
            contains(contains('single top-level version line')),
          );
        }
        for (final heading in [
          '##  3.14.1 - 2026-11-29',
          '## 3.14.1  - 2026-11-29',
          '## 3.14.1 -  2026-11-29',
          '## 3.14.1 - 2026-11-29 ',
          '## 3.14.1 - 2026-11-29\t',
          '## 3.14.1\t-\t2026-11-29',
          '## 3.14.1 - 2026-11-29\r',
        ]) {
          expect(
            _check(branch: branch, changelog: '$heading\n- x\n'),
            contains(contains('CHANGELOG.md must start with')),
            reason: '$branch / $heading',
          );
        }
        for (final heading in [
          '## 3.14.1 - 2026-02-30',
          '## 3.14.1 - 2026-02-29',
          '## 3.14.1 - 2026-13-01',
          '## 3.14.1 - 2026-00-10',
          '## 3.14.1 - 2026-04-31',
        ]) {
          expect(
            _check(branch: branch, changelog: '$heading\n- x\n'),
            contains(contains('is invalid')),
            reason: '$branch / $heading',
          );
        }
      }

      expect(
        _check(branch: null, pubspec: 'name: genkit_llamadart\n'),
        contains(contains('is not a stable X.Y.Z version')),
      );
      for (final version in ['3.14.1-rc.1', '3.14.1+1']) {
        expect(
          _check(
            branch: null,
            pubspec: 'name: genkit_llamadart\nversion: $version\n',
            changelog: '## $version - 2026-11-29\n',
          ),
          contains(contains('is not a stable X.Y.Z version')),
          reason: version,
        );
      }
      for (final pubspec in [
        _pubspec.replaceAll('\n', '\r\n'),
        _pubspec.replaceFirst('version: ', 'version:'),
        'name: genkit_llamadart\ndependencies:\n  version: 3.14.1\n',
        'name: genkit_llamadart\nversion: 3.14.1 extra\n',
      ]) {
        expect(
          _check(branch: null, pubspec: pubspec),
          contains(contains('pubspec version <missing>')),
          reason: pubspec,
        );
      }
      expect(
        _check(branch: null, changelog: '## 3.14.0 - 2026-11-28\n'),
        contains(
          contains('Top changelog version 3.14.0 does not match pubspec'),
        ),
      );
      expect(
        _check(branch: null, changelog: '\uFEFF$_changelog'),
        contains(contains('UTF-8 byte-order mark')),
      );
    },
  );

  test(
    'CLI supports --print-version, --label-only, BOM pubspec, and usage errors',
    () async {
      final script = File('tool/release/check_genkit_prep.dart').absolute.path;
      final tree = Directory.systemTemp.createTempSync('genkit-prep-cli-test-');
      addTearDown(() => tree.deleteSync(recursive: true));
      final package = Directory('${tree.path}/packages/genkit_llamadart')
        ..createSync(recursive: true);
      final pubspec = File('${package.path}/pubspec.yaml');
      final changelog = File('${package.path}/CHANGELOG.md');

      Future<ProcessResult> runCli(List<String> args) => Process.run(
        Platform.resolvedExecutable,
        [script, ...args],
        workingDirectory: tree.path,
      );

      pubspec.writeAsStringSync(_pubspec);
      changelog.writeAsStringSync(_changelog);

      final printedVersioned = await runCli(['--print-version', _branch]);
      expect(
        printedVersioned.exitCode,
        0,
        reason: '${printedVersioned.stderr}',
      );
      expect(printedVersioned.stdout, matches(RegExp(r'^3\.14\.1\r?\n$')));

      final labelOnlyPlain = await runCli(['--label-only']);
      expect(labelOnlyPlain.exitCode, 0, reason: '${labelOnlyPlain.stderr}');
      expect(labelOnlyPlain.stdout, isEmpty);

      final printedLabelOnly = await runCli([
        '--print-version',
        '--label-only',
      ]);
      expect(
        printedLabelOnly.exitCode,
        0,
        reason: '${printedLabelOnly.stderr}',
      );
      expect(printedLabelOnly.stdout, matches(RegExp(r'^3\.14\.1\r?\n$')));

      for (final args in [
        <String>[],
        ['--unknown'],
        ['--print-version'],
        ['--label-only', _branch],
        ['--label-only', '--label-only'],
        ['--print-version', '--print-version', _branch],
      ]) {
        final usage = await runCli(args);
        expect(usage.exitCode, 64, reason: '$args: ${usage.stderr}');
        expect(usage.stdout, isEmpty);
        expect(usage.stderr, contains('usage:'));
      }

      pubspec.writeAsBytesSync([0xEF, 0xBB, 0xBF, ...utf8.encode(_pubspec)]);
      changelog.writeAsStringSync(_changelog);
      final pubspecBom = await runCli(['--print-version', '--label-only']);
      expect(pubspecBom.exitCode, 1);
      expect(pubspecBom.stdout, isEmpty);
      expect(pubspecBom.stderr, contains('UTF-8 byte-order mark'));

      pubspec.writeAsStringSync(_pubspec);
      changelog.writeAsBytesSync([
        0xEF,
        0xBB,
        0xBF,
        ...utf8.encode(_changelog),
      ]);
      final changelogBom = await runCli(['--print-version', '--label-only']);
      expect(changelogBom.exitCode, 1);
      expect(changelogBom.stdout, isEmpty);
      expect(changelogBom.stderr, contains('UTF-8 byte-order mark'));

      changelog.writeAsStringSync('## 3.14.0 - 2026-11-28\n');
      final mismatch = await runCli(['--print-version', '--label-only']);
      expect(mismatch.exitCode, 1);
      expect(mismatch.stdout, isEmpty);
      expect(
        mismatch.stderr,
        contains('does not match pubspec version 3.14.1'),
      );
    },
  );

  test(
    'post-merge Genkit release workflow sets up Dart and runs strict checker before tag or dispatch',
    () {
      final workflow =
          loadYaml(
                File(
                  '.github/workflows/release_genkit_on_prep_merge.yml',
                ).readAsStringSync(),
              )
              as YamlMap;
      final job = workflow['jobs']['release'] as YamlMap;
      final steps = (job['steps'] as YamlList).cast<YamlMap>();

      final checkoutIdx = steps.indexWhere(
        (step) => step['name'] == 'Check out merged release',
      );
      final setupDartIdx = steps.indexWhere(
        (step) => '${step['uses']}'.startsWith('dart-lang/setup-dart@'),
      );
      final validateIdx = steps.indexWhere(
        (step) => step['name'] == 'Validate release state',
      );
      final createTagIdx = steps.indexWhere(
        (step) => step['name'] == 'Create release tag',
      );
      final reuseTagIdx = steps.indexWhere(
        (step) => step['name'] == 'Reuse existing release tag',
      );
      final dispatchIdx = steps.indexWhere(
        (step) => step['name'] == 'Dispatch publish workflow',
      );
      final repairIdx = steps.indexWhere(
        (step) => step['name'] == 'Repair missing GitHub Release',
      );
      final waitIdx = steps.indexWhere(
        (step) => step['name'] == 'Wait for publication',
      );

      expect(checkoutIdx, greaterThanOrEqualTo(0));
      expect(setupDartIdx, greaterThan(checkoutIdx));
      expect(validateIdx, greaterThan(setupDartIdx));
      expect(createTagIdx, greaterThan(validateIdx));
      expect(dispatchIdx, greaterThan(createTagIdx));

      expect(steps[checkoutIdx]['with'], {
        'ref': r'${{ github.event.pull_request.merge_commit_sha }}',
        'persist-credentials': false,
      });
      expect(steps[setupDartIdx]['uses'], 'dart-lang/setup-dart@v1');
      expect(steps[setupDartIdx]['with'], {'sdk': '3.13.1'});
      expect(steps[setupDartIdx]['if'], isNull);

      final validate = steps[validateIdx];
      expect(validate['if'], isNull);
      expect(validate['continue-on-error'], isNull);
      expect(
        validate['env']['BRANCH_VERSION'],
        r'${{ needs.gate.outputs.branch_version }}',
      );
      final validateRun = validate['run'] as String;
      expect(validateRun, isNot(contains('|| true')));
      expect(
        validateRun,
        contains(r'$GITHUB_WORKSPACE/tool/release/check_genkit_prep.dart'),
      );
      expect(validateRun, contains('--print-version'));
      expect(
        validateRun,
        contains(r'release/genkit_llamadart-v$BRANCH_VERSION'),
      );
      expect(validateRun, contains('--label-only'));

      for (final idx in [createTagIdx, reuseTagIdx, dispatchIdx, waitIdx]) {
        expect(
          '${steps[idx]['if']}',
          contains('steps.release.outputs.should_dispatch'),
        );
      }
      expect(
        '${steps[repairIdx]['if']}',
        contains('steps.release.outputs.pub_live'),
      );
    },
  );

  test(
    'CI runs genkit release replay only in Dart-equipped lanes, not in changes selection',
    () {
      final markdownSuites = File(
        'tool/ci/markdown_test_suites.txt',
      ).readAsLinesSync();
      expect(
        markdownSuites,
        contains('test/unit/tooling/genkit_release_routing_test.dart'),
      );

      final workflow =
          loadYaml(File('.github/workflows/ci.yml').readAsStringSync())
              as YamlMap;
      final changes = workflow['jobs']['changes'] as YamlMap;
      final steps = (changes['steps'] as YamlList).cast<YamlMap>();

      final testSelectionIdx = steps.indexWhere(
        (step) => step['name'] == 'Test CI selection',
      );
      final preflightIdx = steps.indexWhere(
        (step) => step['id'] == 'preflight',
      );
      final setupDartIdx = steps.indexWhere(
        (step) => '${step['uses']}'.startsWith('dart-lang/setup-dart@'),
      );
      final selectIdx = steps.indexWhere((step) => step['id'] == 'select');

      expect(testSelectionIdx, greaterThanOrEqualTo(0));
      expect(preflightIdx, greaterThan(testSelectionIdx));
      expect(setupDartIdx, greaterThan(preflightIdx));
      expect(selectIdx, greaterThan(setupDartIdx));

      expect(
        steps[setupDartIdx]['if'],
        "steps.preflight.outputs.needs-dart == 'true'",
      );
      expect(steps[setupDartIdx]['with'], {'sdk': '3.13.1'});
      expect(
        steps[testSelectionIdx]['run'],
        allOf(contains('unittest'), contains('test_genkit_release.py')),
      );
    },
  );

  test(
    'CI selection Test CI selection step succeeds without dart on PATH',
    () async {
      final workflow =
          loadYaml(File('.github/workflows/ci.yml').readAsStringSync())
              as YamlMap;
      final steps = (workflow['jobs']['changes']['steps'] as YamlList)
          .cast<YamlMap>();
      final testSelection = steps.singleWhere(
        (step) => step['name'] == 'Test CI selection',
      );
      final runScript = testSelection['run'] as String;

      final scratch = Directory.systemTemp.createTempSync(
        'ci-selection-no-dart-',
      );
      addTearDown(() => scratch.deleteSync(recursive: true));
      final bin = Directory('${scratch.path}/bin')..createSync();
      final stubDart = File('${bin.path}/dart')
        ..writeAsStringSync(
          '#!/bin/sh\necho "dart must not be invoked by Test CI selection" >&2\nexit 99\n',
        );
      Process.runSync('chmod', ['0755', stubDart.path]);

      final currentPath = Platform.environment['PATH'] ?? '';
      final result = await Process.run(
        'bash',
        ['-e', '-o', 'pipefail', '-c', runScript],
        environment: {
          ...Platform.environment,
          'PATH': '${bin.path}:$currentPath',
        },
      );
      expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
    },
    timeout: const Timeout(Duration(minutes: 2)),
    skip: Platform.isWindows ? 'Replays the Ubuntu bash step.' : false,
  );
}
