@TestOn('vm')
library;

import 'dart:io';

import 'package:test/test.dart';
import 'package:yaml/yaml.dart';

String workflowSource(String name) =>
    File('.github/workflows/$name.yml').readAsStringSync();

YamlMap workflow(String name) => loadYaml(workflowSource(name)) as YamlMap;

Iterable<File> workflowFiles() => Directory('.github/workflows')
    .listSync()
    .whereType<File>()
    .where((file) => file.path.endsWith('.yml') || file.path.endsWith('.yaml'));

Iterable<YamlMap> checkouts(YamlMap workflow) sync* {
  for (final job in (workflow['jobs'] as YamlMap).values) {
    for (final step in (job['steps'] as YamlList? ?? [])) {
      if (step is YamlMap &&
          (step['uses'] as String? ?? '').startsWith('actions/checkout@')) {
        yield step;
      }
    }
  }
}

void main() {
  test(
    'trusted PR advisory checks out only its immutable trusted revision',
    () {
      final config = workflow('high_risk_readiness');
      expect(
        (config['on'] as YamlMap).containsKey('pull_request_target'),
        isTrue,
      );
      final checkout = checkouts(config).single;
      expect(checkout['with']['ref'], r'${{ github.sha }}');
      expect(checkout['with']['persist-credentials'], isFalse);
      expect(config['permissions'], {
        'contents': 'read',
        'pull-requests': 'read',
      });
    },
  );

  test('trusted PR advisory shell steps cannot fetch or check out PR code', () {
    final config = workflow('high_risk_readiness');
    final codeSelection = RegExp(
      r'\bgit\s+(?:checkout|clone|fetch|pull|switch)\b|'
      r'\bgh\s+pr\s+checkout\b|\bpull/[^/\s]+/(?:head|merge)\b|'
      r'\brefs/pull/|\bFETCH_HEAD\b|\bgithub\.event\.pull_request\.head\.sha\b',
      caseSensitive: false,
    );
    for (final job in (config['jobs'] as YamlMap).values) {
      for (final step in (job['steps'] as YamlList? ?? [])) {
        if (step['run'] case final String script) {
          expect(
            script,
            isNot(matches(codeSelection)),
            reason: '${step['name']}',
          );
        }
      }
    }
  });

  test('trusted PR advisory jobs cannot widen workflow permissions', () {
    final config = workflow('high_risk_readiness');
    final inherited = config['permissions'] as YamlMap;
    for (final job in (config['jobs'] as YamlMap).entries) {
      final override = job.value['permissions'];
      if (override == null) continue;
      expect(override, isA<YamlMap>(), reason: '${job.key} permissions');
      expect(
        (override as YamlMap).entries.every(
          (grant) =>
              grant.value == 'none' || inherited[grant.key] == grant.value,
        ),
        isTrue,
        reason: '${job.key} permissions must stay within $inherited',
      );
    }
  });

  test('trusted PR advisory does not reference the secrets context', () {
    final secretReference = RegExp(
      r"\$\{\{(?:'[^']*'|[^'}]|\}(?!\}))*?\bsecrets\b",
      caseSensitive: false,
    );
    expect(
      secretReference.hasMatch(workflowSource('high_risk_readiness')),
      isFalse,
      reason: 'the advisory may not use the secrets context',
    );
  });

  test('trusted PR advisory cannot inherit secrets', () {
    final config = workflow('high_risk_readiness');
    for (final job in (config['jobs'] as YamlMap).entries) {
      expect(job.value['secrets'], isNot('inherit'), reason: '${job.key}');
    }
  });

  test('only the readiness advisory uses pull_request_target', () {
    const event = 'pull_request_target';
    final matchingWorkflows = <String>[];
    for (final file in workflowFiles()) {
      final config = loadYaml(file.readAsStringSync()) as YamlMap;
      final usesEvent = switch (config['on']) {
        String name => name == event,
        YamlList events => events.contains(event),
        YamlMap events => events.containsKey(event),
        _ => false,
      };
      if (usesEvent) matchingWorkflows.add(file.uri.pathSegments.last);
    }
    expect(
      matchingWorkflows,
      ['high_risk_readiness.yml'],
      reason: 'See "Trusted-default-branch advisory workflow" in the runbook.',
    );
  });

  test('Pages builds main after a publish or a website change', () {
    final config = workflow('docs_pages');
    expect(config['on'], {
      'workflow_run': {
        'workflows': ['Publish to pub.dev'],
        'types': ['completed'],
      },
      'push': {
        'branches': ['main'],
        'paths': [
          'website/**',
          'tool/docs/**',
          '.github/workflows/docs_pages.yml',
        ],
      },
      'workflow_dispatch': null,
    });
    expect(
      config['jobs']['build']['if'],
      "github.ref == 'refs/heads/main' && "
      "(github.event_name != 'workflow_run' || "
      "(github.event.workflow_run.conclusion == 'success' && "
      "github.event.workflow_run.event == 'push'))",
    );
    final inputs = checkouts(config).single['with'] as YamlMap;
    expect(inputs.containsKey('ref'), isFalse);
    expect(inputs.containsKey('repository'), isFalse);
    expect(inputs['fetch-depth'], 0);
    expect(inputs['persist-credentials'], isFalse);
  });

  test('all checkouts use v7 without opting out of the unsafe fork guard', () {
    var count = 0;
    for (final file in workflowFiles()) {
      final config = loadYaml(file.readAsStringSync()) as YamlMap;
      for (final checkout in checkouts(config)) {
        count++;
        expect(checkout['uses'], 'actions/checkout@v7', reason: file.path);
        final inputs = checkout['with'] as YamlMap?;
        expect(
          inputs?.containsKey('allow-unsafe-pr-checkout') ?? false,
          isFalse,
          reason: file.path,
        );
      }
    }
    expect(count, greaterThan(0));
  });

  test('release checkout retains merged provenance and no credentials', () {
    final checkout = checkouts(workflow('release_on_prep_merge')).single;
    expect(checkout['if'], r"steps.gate.outputs.should_release == 'true'");
    expect(
      checkout['with']['ref'],
      r'${{ github.event.pull_request.merge_commit_sha }}',
    );
    expect(checkout['with']['fetch-depth'], 0);
    expect(checkout['with']['persist-credentials'], isFalse);
  });
}
