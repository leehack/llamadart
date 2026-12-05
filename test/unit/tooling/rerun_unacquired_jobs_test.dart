@TestOn('vm && !windows')
library;

import 'dart:io';

import 'package:test/test.dart';
import 'package:yaml/yaml.dart';

import 'support/bounded_process.dart';

YamlMap workflow(String name) =>
    loadYaml(File('.github/workflows/$name.yml').readAsStringSync()) as YamlMap;

void main() {
  test('rerun only handles completed CI and trusted main dry runs', () {
    final config = workflow('rerun_unacquired_jobs');
    final triggers = config['on'] as YamlMap;
    expect(
      triggers.keys,
      unorderedEquals(['workflow_run', 'workflow_dispatch']),
    );
    expect(triggers['workflow_run'], {
      'workflows': [
        workflow('ci')['name'],
        workflow('main_macos')['name'],
        workflow('validation_bundles')['name'],
      ],
      'types': ['completed'],
    });
    expect(triggers['workflow_dispatch']['inputs'], {
      'run_id': {
        'description': 'Target CI run ID',
        'type': 'string',
        'required': true,
      },
      'attempt': {
        'description': 'Target CI attempt',
        'type': 'string',
        'required': true,
      },
      'dry_run': {
        'description': 'Report the decision without rerunning',
        'type': 'boolean',
        'default': true,
      },
    });
    const guard = r'''
github.repository == 'leehack/llamadart' &&
github.ref == 'refs/heads/main' &&
((github.event_name == 'workflow_run' &&
github.event.workflow_run.conclusion == 'failure' &&
github.event.workflow_run.run_attempt < 4) ||
(github.event_name == 'workflow_dispatch' && inputs.dry_run))
''';
    final job = (config['jobs'] as YamlMap).values.single as YamlMap;
    final actual = (job['if'] as String).replaceAll(RegExp(r'\s+'), ' ').trim();
    expect(actual, guard.replaceAll(RegExp(r'\s+'), ' ').trim());
  });

  test('privileged rerun uses the trusted checkout and bounded policy', () async {
    final config = workflow('rerun_unacquired_jobs');
    expect(config['permissions'], {
      'actions': 'write',
      'checks': 'read',
      'contents': 'read',
      'pull-requests': 'read',
    });
    expect(config['env'], isNull);
    expect(config['defaults'], isNull);
    expect(config['concurrency'], {
      'group':
          r'rerun-unacquired-jobs-${{ github.event.workflow_run.id || inputs.run_id }}',
      'cancel-in-progress': false,
    });
    final job = (config['jobs'] as YamlMap).values.single as YamlMap;
    expect(job['permissions'], isNull);
    expect(job['env'], isNull);
    expect(job['defaults'], isNull);
    expect(job['runs-on'], 'ubuntu-latest');
    expect(job['timeout-minutes'], 5);
    expect(job['steps'], [
      {
        'uses': 'actions/checkout@v7',
        'with': {'persist-credentials': false},
      },
      {
        'name': 'Evaluate failed attempt',
        'env': {
          'GITHUB_TOKEN': r'${{ github.token }}',
          'RUN_ID': r'${{ github.event.workflow_run.id || inputs.run_id }}',
          'RUN_ATTEMPT':
              r'${{ github.event.workflow_run.run_attempt || inputs.attempt }}',
          'DRY_RUN': r"${{ github.event_name == 'workflow_dispatch' }}",
        },
        'run': 'python3 tool/ci/rerun_unacquired_jobs.py',
      },
    ]);
    final result = await runBoundedProcess('python3', [
      '-B',
      '-m',
      'unittest',
      'discover',
      '-s',
      'test/ci',
      '-p',
      'test_rerun_unacquired_jobs.py',
    ], timeout: const Duration(seconds: 20));
    expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
  });
}
