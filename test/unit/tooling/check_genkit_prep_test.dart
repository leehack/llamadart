@TestOn('vm')
library;

import 'dart:io';

import 'package:test/test.dart';
import 'package:yaml/yaml.dart';

import '../../../tool/release/check_genkit_prep.dart';

const _branch = 'release/genkit_llamadart-v3.14.1';
const _pubspec = 'name: genkit_llamadart\nversion: 3.14.1\n';
const _changelog =
    '## 3.14.1 - 2026-11-29\n\n- Fix.\n\n## 3.14.0 - 2026-11-28\n';

List<String> _check({
  String branch = _branch,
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
}
