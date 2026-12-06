@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

void main() {
  String read(String path) => File(path).readAsStringSync();

  group('high-risk review policy', () {
    test('PR template retains the exact-head blocking evidence fields', () {
      final template = read('.github/pull_request_template.md');

      for (final field in [
        '**Classification:**',
        '**Implementation task:**',
        '**Independent blocking QA task:**',
        '**Exact head / current base:**',
        '**Production-branch deletion, bypass, or miswire proof:**',
        '**Affected-family real-model/artifact evidence:**',
        '**Explicit unavailable-family or other N/A evidence:**',
        '**Known PR-caused P1 regressions:**',
        '**Unresolved review threads:**',
      ]) {
        expect(template, contains(field), reason: 'missing $field');
      }
    });

    test('agent and matrix guidance preserve zero-regression boundaries', () {
      final agentGuidance = read('AGENTS.md');
      final matrix = read('doc/testing_matrix.md');

      expect(agentGuidance, contains('zero known PR-caused P1 regressions'));
      expect(agentGuidance, contains('zero unresolved review threads'));
      expect(agentGuidance, contains('pipeline-only evidence'));
      expect(matrix, contains('branch is deleted, bypassed, or miswired'));
      expect(matrix, contains('A known PR-caused P1 or any unresolved'));
      expect(matrix, contains('--name-only --no-renames'));
      expect(matrix, contains('compiled production-path coverage'));
    });

    test(
      'merge-only audit carry-over preserves the independent audit gate',
      () {
        final agentGuidance = read('AGENTS.md');
        final runbook = read('doc/high_risk_pre_merge_readiness.md');

        for (final document in [agentGuidance, runbook]) {
          expect(
            document.toLowerCase(),
            contains('merge-only audit carry-over'),
          );
          expect(document, contains('carry_readiness_evidence.dart'));
        }
        expect(agentGuidance, contains('CI still reruns at the new head'));
        expect(
          runbook,
          contains('Keep the independent audit at the head and base'),
        );
        expect(runbook, contains('independent delta audit'));
        expect(runbook, contains('The proof reports overlapping paths'));
      },
    );

    test(
      'the runbook states the evaluator uses no package-local Studio pairing',
      () {
        final runbook = read('doc/high_risk_pre_merge_readiness.md');
        expect(runbook, contains('does not require package-local pairing'));
      },
    );

    test('classifier help preserves rename and deletion visibility', () {
      final classifier = read('tool/testing/classify_high_risk_changes.dart');

      expect(
        classifier,
        contains('git diff --name-only --no-renames <base>...HEAD'),
      );
      expect(classifier, isNot(contains('git diff --name-only <base>...HEAD')));
    });

    test('CODEOWNERS protects policy and landed execution evidence', () {
      final codeowners = read('.github/CODEOWNERS');

      for (final path in [
        'AGENTS.md',
        'CONTRIBUTING.md',
        'doc/testing_matrix.md',
        'doc/pr_branch_writer_inventory.md',
        'doc/high_risk_pre_merge_readiness.md',
        'tool/testing/test_matrix.dart',
        'tool/testing/classify_high_risk_changes.dart',
        'tool/testing/high_risk_readiness.dart',
        'tool/testing/high_risk_readiness_evidence.schema.json',
        'tool/testing/run_template_parity_suites.sh',
        'tool/testing/run_llama_cpp_chat_tests.sh',
        'tool/testing/prepare_llama_cpp_source.sh',
        'tool/testing/llama_cpp_templates.ref',
        'tool/gen_litert_lm_templates.dart',
        'tool/litert_lm_templates/ @leehack',
        'test/integration/core/grammar/'
            'generated_tool_schema_grammar_test.dart',
        'test/e2e/template/'
            'specialized_tool_grammar_validation_e2e_test.dart',
        'test/unit/tooling/high_risk_review_policy_test.dart',
        'test/unit/tooling/high_risk_readiness_test.dart',
        'tool/git/merge_only_proof.dart',
        'tool/testing/carry_readiness_evidence.dart',
        'test/unit/tooling/merge_only_proof_test.dart',
        'test/unit/tooling/carry_readiness_evidence_test.dart',
        'tool/git/safe_pr_head_update.dart',
        'tool/git/pr_head_update_evidence.schema.json',
        'test/unit/tooling/safe_pr_head_update_test.dart',
        'tool/testing/check_native_release_digests.dart',
      ]) {
        final rule = path.endsWith(' @leehack') ? path : '$path @leehack';
        expect(codeowners, contains(rule), reason: path);
      }
    });

    test('guidance documents machine-verifiable evaluator and runbook', () {
      final agentGuidance = read('AGENTS.md');
      final contributing = read('CONTRIBUTING.md');
      final matrix = read('doc/testing_matrix.md');

      expect(agentGuidance, contains('high_risk_readiness.dart'));
      expect(
        agentGuidance,
        contains('high_risk_readiness_evidence.schema.json'),
      );
      expect(agentGuidance, contains('doc/high_risk_pre_merge_readiness.md'));
      expect(contributing, contains('high_risk_readiness.dart'));
      expect(contributing, contains('doc/high_risk_pre_merge_readiness.md'));
      expect(matrix, contains('high_risk_readiness.dart'));
      expect(matrix, contains('doc/high_risk_pre_merge_readiness.md'));
    });

    test(
      'local evaluator and workflow preserve the external trust boundary',
      () {
        final evaluator = read('tool/testing/high_risk_readiness.dart');
        final workflow = read('.github/workflows/high_risk_readiness.yml');
        final runbook = read('doc/high_risk_pre_merge_readiness.md');

        expect(evaluator, contains('unverifiedPrerequisites'));
        expect(evaluator, contains('standardRiskDiagnostic'));
        expect(
          evaluator,
          contains("'independent_auditor_authenticated': false"),
        );
        expect(evaluator, isNot(contains('LLAMADART_READINESS_APP_ID')));
        expect(evaluator, isNot(contains('LLAMADART_READINESS_PRIVATE_KEY')));
        expect(evaluator, isNot(contains('Platform.environment')));
        expect(workflow, isNot(contains('workflow_dispatch:')));
        expect(
          workflow,
          isNot(
            contains(r'ref: ${{ github.event.repository.default_branch }}'),
          ),
        );
        expect(workflow, contains('Read-only advisory'));
        expect(workflow, contains('observed_head'));
        expect(workflow, contains('current_head'));
        expect(workflow, contains('observed_base'));
        expect(workflow, contains('current_base'));
        expect(workflow, contains('observed_changed_files'));
        expect(workflow, contains('current_changed_files'));
        expect(workflow, contains('--paginate --slurp'));
        expect(workflow, contains(r'($files | length) == $expected'));
        expect(workflow, contains('def safe_path:'));
        expect(workflow, contains(r'test("[\u0000-\u001F\u007F]")'));
        expect(workflow, contains('exit 1'));
        expect(workflow, isNot(contains('|| true')));
        expect(workflow, isNot(contains('PRIVATE_KEY')));
        expect(runbook, contains('startup_failure'));
        expect(runbook, contains('manual repository-local review'));
        expect(
          runbook,
          contains(
            'Protected external enforcement is intentionally '
            'unconfigured',
          ),
        );
        expect(
          runbook,
          contains('must not add credentials or a required check until'),
        );
        expect(runbook, contains('must not be selected as a required'));
      },
    );

    test('runbook retains the path-scoped advisory policy JSON', () {
      final runbook = read('doc/high_risk_pre_merge_readiness.md');
      final section = runbook
          .split(RegExp(r'^## ', multiLine: true))
          .singleWhere(
            (section) =>
                section.startsWith('Trusted-default-branch advisory workflow'),
          );
      final policy = RegExp(
        r'^```json\r?\n([\s\S]*?)\r?\n```\r?$',
        multiLine: true,
      ).firstMatch(section)?.group(1);
      expect(policy, isNotNull, reason: 'missing advisory policy JSON block');
      expect(jsonDecode(policy!), {
        'name':
            'Allow pull_request_target for the high-risk readiness advisory',
        'enforcement': 'active',
        'conditions': {
          'workflow_path': {
            'include': ['.github/workflows/high_risk_readiness.yml'],
            'exclude': [],
          },
        },
        'rules': [
          {
            'type': 'restrict_action_events',
            'parameters': {
              'allowed_events': ['pull_request_target'],
            },
          },
        ],
      });
    });

    test('high-risk advisory warns instead of failing the check', () {
      final workflow = read('.github/workflows/high_risk_readiness.yml');
      final steps = workflow
          .split(RegExp(r'^      - name: ', multiLine: true))
          .skip(1)
          .toList();
      final advisory = steps.singleWhere(
        (step) => step.contains("is_high_risk == 'true'"),
      );

      expect(advisory, contains('::warning::'));
      expect(advisory, isNot(contains('::error::')));
      expect(advisory, isNot(contains('exit 1')));
      expect(advisory, contains('High-risk readiness advisory'));
      expect(advisory, contains('tool/testing/high_risk_readiness.dart'));
      expect(advisory, contains('doc/high_risk_pre_merge_readiness.md'));
      expect(workflow, isNot(contains('Fail closed')));
    });

    test('advisory still fails on malformed or unsafe diagnostic input', () {
      final workflow = read('.github/workflows/high_risk_readiness.yml');
      final classify = workflow
          .split(RegExp(r'^      - name: ', multiLine: true))
          .singleWhere((step) => step.contains('id: classify'));

      expect(classify, contains('set -euo pipefail'));
      expect(classify, contains('::error::Invalid pull request number.'));
      expect(classify, contains('exit 64'));
      expect(classify, contains('exit 65'));
      expect(
        classify,
        contains(
          '::error::PR head, base, or changed-file count changed while the '
          'inventory was read.',
        ),
      );
      expect(classify, contains('exit 1'));
      expect(classify, contains('jq -e --argjson expected'));
    });

    test(
      'advisory accepts main and patch bases and rejects other branches',
      () async {
        final workflow = read('.github/workflows/high_risk_readiness.yml');
        final classify = workflow
            .split(RegExp(r'^      - name: ', multiLine: true))
            .singleWhere((step) => step.contains('id: classify'))
            .split('run: |\n')
            .last;
        final scratch = Directory.systemTemp.createTempSync('pr5-advisory-');
        addTearDown(() => scratch.deleteSync(recursive: true));
        final gh = File('${scratch.path}/gh')
          ..writeAsStringSync(r'''#!/bin/bash
case "$2" in
  repos/owner/repo/pulls/1) printf '%s\n' "$PR" ;;
  repos/owner/repo/pulls/1/files) printf '%s\n' '[[{"filename":"AGENTS.md"}]]' ;;
  *) exit 64 ;;
esac
''');
        expect(Process.runSync('chmod', ['+x', gh.path]).exitCode, 0);
        for (final (base, code) in [
          ('main', 0),
          ('release/1.0.x', 0),
          ('feature/x', 65),
          ('release/1.0.1', 65),
        ]) {
          final result = await Process.run(
            'bash',
            ['-c', classify],
            environment: {
              'PATH': '${scratch.path}:${Platform.environment['PATH']}',
              'RUNNER_TEMP': scratch.path,
              'GITHUB_OUTPUT': '${scratch.path}/out',
              'DEFAULT_BRANCH': 'main',
              'REPOSITORY': 'owner/repo',
              'PR_NUMBER': '1',
              'PR': jsonEncode({
                'base': {
                  'ref': base,
                  'sha': 'a' * 40,
                  'repo': {'full_name': 'owner/repo'},
                },
                'head': {'sha': 'b' * 40},
                'changed_files': 1,
              }),
            },
          );
          expect(result.exitCode, code, reason: '$base: ${result.stderr}');
        }
      },
      skip: Platform.isWindows ? 'Runs the Bash workflow step.' : false,
    );

    test('high-risk backport audit covers exact and adapted patches', () {
      final runbook = read('doc/high_risk_pre_merge_readiness.md');
      expect(runbook, contains('Classify each backport diff'));
      expect(runbook, contains('delta audit'));
      expect(runbook, contains('patch equivalence'));
      expect(runbook, contains('release branch dependencies'));
      expect(runbook, contains('CI at the backport head'));
      expect(runbook, contains('adapted backport needs a full audit'));
    });

    test('schema makes evaluator decisions computed and enum-complete', () {
      final schema = read(
        'tool/testing/high_risk_readiness_evidence.schema.json',
      );

      expect(schema, contains(r'"additionalProperties": false'));
      expect(schema, contains(r'"evaluation"'));
      expect(schema, contains(r'"unverifiedPrerequisites"'));
      expect(schema, contains(r'"standardRiskDiagnostic"'));
      expect(schema, contains(r'"externalPrerequisitesUnavailable"'));
      expect(schema, isNot(contains(r'"decision": "ready"')));
    });
  });
}
