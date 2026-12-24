@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';
import 'package:yaml/yaml.dart';

import '../../../tool/ci/test_shards.dart';

Map<String, dynamic> readWorkflow(String name) =>
    jsonDecode(
          jsonEncode(
            loadYaml(File('.github/workflows/$name.yml').readAsStringSync()),
          ),
        )
        as Map<String, dynamic>;

Future<Map<String, dynamic>> selected(
  List<String> paths, {
  bool pullRequest = false,
  bool deferMacos = false,
}) async {
  final result = await Process.run(Platform.isWindows ? 'python' : 'python3', [
    '-c',
    'import json,runpy,sys; m=runpy.run_path("tool/ci/select_jobs.py"); '
        'print(json.dumps(m["select"](json.loads(sys.argv[1]), '
        'pull_request=json.loads(sys.argv[2]), '
        'defer_macos=json.loads(sys.argv[3]))))',
    jsonEncode(paths),
    jsonEncode(pullRequest),
    jsonEncode(deferMacos),
  ]);
  expect(result.exitCode, 0, reason: '${result.stderr}');
  return jsonDecode(result.stdout as String) as Map<String, dynamic>;
}

/// `SHARD_JOBS` of `tool/ci/select_jobs.py`: each matrix job outside the plan
/// mapped to the planned job whose selection it shares and that consumes it.
Future<Map<String, String>> shardJobs() async {
  final result = await Process.run(Platform.isWindows ? 'python' : 'python3', [
    '-c',
    'import json,runpy; '
        'print(json.dumps(runpy.run_path("tool/ci/select_jobs.py")["SHARD_JOBS"]))',
  ]);
  expect(result.exitCode, 0, reason: '${result.stderr}');
  return (jsonDecode(result.stdout as String) as Map).cast<String, String>();
}

/// The job checks out its own revision without credentials, the guard compares
/// that revision with `main`, the upload directly follows the guard, and nothing
/// after the guard runs unless it allowed the deploy.
void expectGuardedUpload(Map<String, dynamic> job, String demo) {
  final steps = job['steps'] as List;
  final checkout = steps.singleWhere(
    (step) => '${step['uses']}'.contains('checkout@'),
  );
  expect(checkout['with'], {
    'ref': r'${{ github.sha }}',
    'persist-credentials': false,
  });
  final guard = steps.indexWhere((step) => step['id'] == 'current');
  expect(guard, greaterThanOrEqualTo(0));
  expect(steps[guard]['run'], 'python3 tool/ci/deploy_guard.py $demo');
  final guardEnv = {...?job['env'] as Map?, ...?steps[guard]['env'] as Map?};
  expect(guardEnv['DEPLOY_SHA'], r'${{ github.sha }}');
  expect(guardEnv['GH_TOKEN'], r'${{ github.token }}');
  expect((steps[guard] as Map).containsKey('if'), isFalse);
  expect(jsonEncode(steps[guard]), isNot(contains('secrets.')));
  final upload = steps.indexWhere(
    (step) => jsonEncode(step).contains('secrets.HF_TOKEN'),
  );
  expect(upload, guard + 1);
  expect(steps.length, greaterThan(upload + 1));
  for (final step in steps.skip(guard + 1)) {
    expect(step['if'], "steps.current.outputs.deploy == 'true'");
  }
  for (final step in steps) {
    expect((step as Map).containsKey('continue-on-error'), isFalse);
  }
}

Future<Map<String, bool>> deploymentGuardVerdicts() async {
  final scratch = await Directory.systemTemp.createTemp('deploy-order-');
  addTearDown(() => scratch.delete(recursive: true));
  final origin = await Directory('${scratch.path}/origin').create();
  final work = '${scratch.path}/work';
  Future<String> git(List<String> args, {String? cwd}) async {
    final result = await Process.run(
      'git',
      args,
      workingDirectory: cwd ?? origin.path,
    );
    expect(result.exitCode, 0, reason: '${result.stderr}');
    return '${result.stdout}'.trim();
  }

  await git(['init', '-q', '-b', 'main']);
  await git(['config', 'user.name', 'Test']);
  await git(['config', 'user.email', 'test@example.invalid']);
  final input = File('${origin.path}/lib/llamadart.dart');
  await input.parent.create();
  await input.writeAsString('older');
  await git(['add', '.']);
  await git(['commit', '-qm', 'older']);
  final older = await git(['rev-parse', 'HEAD']);
  await git(['clone', '-q', '--depth=1', origin.uri.toString(), work]);
  await input.writeAsString('newer');
  await git(['commit', '-qam', 'newer']);
  final newer = await git(['rev-parse', 'HEAD']);
  final verdicts = <String, bool>{};
  for (final entry in {'newer': newer, 'older': older}.entries) {
    final output = File('${scratch.path}/${entry.key}.output');
    final environment = {...Platform.environment}..remove('GH_TOKEN');
    environment.addAll({
      'DEPLOY_SHA': entry.value,
      'GITHUB_OUTPUT': output.path,
      'GITHUB_STEP_SUMMARY': '${scratch.path}/${entry.key}.summary',
    });
    final result = await Process.run(
      Platform.isWindows ? 'python' : 'python3',
      [File('tool/ci/deploy_guard.py').absolute.path, 'chat-app'],
      workingDirectory: work,
      environment: environment,
      includeParentEnvironment: false,
    );
    expect(result.exitCode, 0, reason: '${result.stderr}');
    final value = (await output.readAsString()).replaceAll('\r\n', '\n');
    expect(value, entry.key == 'newer' ? 'deploy=true\n' : 'deploy=false\n');
    verdicts[entry.key] = value == 'deploy=true\n';
  }
  return verdicts;
}

/// The Linux VM shard command: coverage only when the selector asks for it.
const String linuxVmRun =
    'dart test -p vm -j 1 --exclude-tags local-only '
    r"${{ needs.changes.outputs.coverage == 'true' && '--coverage=coverage' || '' }} "
    '--file-reporter=json:.dart_tool/test_events.jsonl '
    r'${{ steps.shard.outputs.files }}';

void main() {
  test('shared publisher staging selects Genkit and the host suites', () async {
    const path = 'tool/release/stage_companion_package.dart';
    final plan = await selected([path], pullRequest: true);
    final jobs = plan['jobs'] as Map;
    expect(
      jobs.keys.where((job) => jobs[job] == true),
      unorderedEquals([
        'analyze',
        'genkit',
        'test-linux-coverage',
        'test-other-os',
      ]),
    );
  });

  test(
    'CI validates main and patch branches and keeps the release-prep label event',
    () {
      const branches = ['main', 'release/[0-9]+.[0-9]+.x'];
      final trigger = readWorkflow('ci')['on'] as Map;
      expect(trigger['push']['branches'], branches);
      expect(trigger['pull_request']['branches'], branches);
      expect(
        trigger['pull_request']['types'],
        unorderedEquals(['opened', 'synchronize', 'reopened', 'labeled']),
      );
      final jobs = readWorkflow('ci')['jobs'] as Map;
      const main = "github.ref == 'refs/heads/main'";
      expect(jobs['deploy-chat-app']['if'], contains(main));
      expect(jobs['build-chat-app-deploy']['if'], contains(main));
    },
  );

  test('every path in the selector tool groups exists', () async {
    final result = await Process.run(
      Platform.isWindows ? 'python' : 'python3',
      [
        '-c',
        'import json,runpy; m=runpy.run_path("tool/ci/select_jobs.py"); '
            'print(json.dumps(sorted(m["TOOLS_LINUX_VM"] | m["TOOLS_MACOS_VM"] '
            '| m["TOOLS_ALL_HOST_VM"] | m["BRIDGE_PIN_INPUTS"])))',
      ],
    );
    expect(result.exitCode, 0, reason: '${result.stderr}');
    final paths = (jsonDecode(result.stdout as String) as List).cast<String>();
    expect(paths, isNotEmpty);
    expect(paths.where((path) => !File(path).existsSync()), isEmpty);
  });

  for (final workflow in ['native_release_digests', 'litert_lm_smoke']) {
    test('$workflow adds patch branches only to PR checks', () {
      final trigger = readWorkflow(workflow)['on'] as Map;
      expect(trigger['pull_request']['branches'], [
        'main',
        'release/[0-9]+.[0-9]+.x',
      ]);
      expect(trigger['push']['branches'], ['main']);
    });
  }

  test('native release digests checks OpenVINO inventory and name changes', () {
    final trigger = readWorkflow('native_release_digests')['on'] as Map;
    for (final event in ['pull_request', 'push']) {
      expect(
        trigger[event]['paths'],
        containsAll([
          'lib/src/hook/openvino_sidecar_manifest.dart',
          'lib/src/backends/llama_cpp/llama_cpp_openvino_resolver.dart',
          'test/support/openvino_sidecar_fixture.dart',
        ]),
      );
    }
  });

  test('native release digests checks Metal FP8 suffix changes', () {
    final trigger = readWorkflow('native_release_digests')['on'] as Map;
    for (final event in ['pull_request', 'push']) {
      expect(
        trigger[event]['paths'],
        contains('lib/src/core/image/image_model_metal_preflight.dart'),
        reason: event,
      );
    }
  });

  test('validation bundles run for main and patch branch pushes and PRs', () {
    const branches = ['main', 'release/[0-9]+.[0-9]+.x'];
    final trigger = readWorkflow('validation_bundles')['on'] as Map;
    expect(trigger['push'], {'branches': branches});
    expect(trigger['pull_request']['branches'], branches);
  });

  for (final workflow in [
    'chat_app_hf_pr_preview',
    'chat_app_hf_pr_preview_sweep',
    'chat_app_hf_static_deploy',
    'laya_tetris_hf_static_deploy',
    'docs_pages',
    'release_genkit_on_prep_merge',
    'publish_genkit_pubdev',
  ]) {
    test('$workflow excludes the patch-branch pattern', () {
      final trigger = readWorkflow(workflow)['on'] as Map;
      for (final event in trigger.values.whereType<Map>()) {
        final branches = (event['branches'] as List?) ?? [];
        expect(branches, everyElement(isNot(startsWith('release/'))));
      }
    });
  }

  test('CI artifact actions use full SHAs with version comments', () {
    final source = File('.github/workflows/ci.yml').readAsStringSync();
    final lines = const LineSplitter().convert(source);
    final jobs = (loadYaml(source) as YamlMap)['jobs'] as YamlMap;
    final artifact = RegExp(r'^actions/(upload|download)-artifact@');
    final versions = <String, Set<String>>{};

    for (final job in jobs.values.cast<YamlMap>()) {
      for (final step in (job['steps'] as List? ?? []).cast<YamlMap>()) {
        final uses = step.nodes['uses'];
        final ref = uses?.value as String?;
        if (ref == null) continue;
        final match = artifact.firstMatch(ref);
        if (match == null) continue;
        final span = uses!.span;
        final line = lines[span.start.line];
        final comment = line.substring(span.end.column);
        expect(
          ref.substring(match.end),
          matches(r'^[a-f0-9]{40}$'),
          reason: line,
        );
        expect(comment, matches(r'^\s+# v\d+\.\d+\.\d+\s*$'), reason: line);
        versions.putIfAbsent(match[1]!, () => {}).add(ref + comment.trim());
      }
    }

    expect(versions.keys, unorderedEquals(['upload', 'download']));
    for (final refs in versions.values) {
      expect(refs, hasLength(1));
    }
  });

  test(
    'registered manual bootstrap calls the same-revision read-only qualifier',
    () {
      final ci = readWorkflow('ci');
      final jobs = ci['jobs'] as Map;
      final job = jobs['native-default-consumer-qualification'] as Map;
      expect(
        job['uses'],
        './.github/workflows/native_default_consumer_qualification.yml',
      );
      expect(job['permissions'], {'contents': 'read'});
      expect(job.containsKey('secrets'), isFalse);
      expect(job.containsKey('needs'), isFalse);
      expect(job.containsKey('steps'), isFalse);
      expect(job['with'], {
        'expected_sha': r'${{ inputs.native_default_expected_sha }}',
        'expected_native_tag':
            r'${{ inputs.native_default_expected_native_tag }}',
      });
      final qualifier = readWorkflow('native_default_consumer_qualification');
      expect(qualifier['on']['workflow_call'], {
        'inputs': {
          'expected_sha': {'required': true, 'type': 'string'},
          'expected_native_tag': {'required': true, 'type': 'string'},
        },
      });
      expect(qualifier['concurrency'], {
        'group': r'native-default-aot-${{ github.run_id }}',
        'cancel-in-progress': false,
      });
      expect(ci['name'], 'CI');
      expect(
        ci['concurrency']['group'],
        r'${{ github.workflow }}-${{ github.event.pull_request.number || github.run_id }}',
      );
      // Called workflows retain caller context; distinct prefixes avoid a caller
      // cancelling its own child while both hold the same run ID.
      expect(qualifier['concurrency']['group'], isNot(startsWith('CI-')));
      expect(
        (jobs['test-linux-web']['needs'] as List),
        isNot(contains('native-default-consumer-qualification')),
      );
      final ordinary = jobs.keys.toSet().difference({
        'changes',
        'test-linux-web',
        'deploy-chat-app',
        'native-default-consumer-qualification',
      });
      for (final name in ordinary) {
        final needs = jobs[name]['needs'];
        expect(
          needs is String ? [needs] : needs,
          contains('changes'),
          reason: '$name',
        );
        expect(
          jobs[name]['if'],
          contains('needs.changes.outputs.'),
          reason: '$name',
        );
        expect(jobs[name]['if'], isNot(contains('always()')), reason: '$name');
      }
    },
  );

  test(
    'manual default qualification skips normal fanout and all deploy routes',
    () async {
      final jobs = readWorkflow('ci')['jobs'] as Map;
      final result = await Process.run(
        Platform.isWindows ? 'python' : 'python3',
        [
          '-c',
          r"""
import itertools,json,sys
changes,aggregate,qualification,builder,deploy=json.loads(sys.argv[1])
for event,attempt in itertools.product(('push','pull_request','workflow_dispatch'),(1,2)):
 for mode,owner,cancel,main,selected,checks,contract,built in itertools.product((False,True),repeat=8):
  hosted = event in ('push','workflow_dispatch') and owner and main and not mode
  values = {
   'github.event_name': repr(event),
   'inputs.native_default_qualification': repr(mode),
   'github.repository': repr('leehack/llamadart' if owner else 'elsewhere/fork'),
   'github.run_attempt': repr(attempt),
   'cancelled()': repr(cancel),
   'always()': 'True',
   'github.ref': repr('refs/heads/main' if main else 'refs/heads/reviewed'),
   'needs.changes.outputs.web-chat-contract': repr('true' if selected else 'false'),
   'needs.test-linux-web.result': repr('success' if checks else 'failure'),
   'needs.web-chat-contract.result': repr('success' if contract else 'failure'),
   'needs.build-chat-app-deploy.result': repr('success' if built else 'failure'),
  }
  def run(expression):
   expression=expression.removeprefix('${{').removesuffix('}}').strip()
   for key,value in sorted(values.items(),key=lambda item:-len(item[0])): expression=expression.replace(key,value)
   return eval(expression.replace('&&',' and ').replace('||',' or ').replace('!=','@NE@').replace('!',' not ').replace('@NE@','!=').replace('true','True').replace('false','False').strip(),{'__builtins__':{}},{})
  assert run(changes)==(not mode)
  assert run(aggregate)==(not mode)
  assert run(qualification)==(event=='workflow_dispatch' and mode and owner and attempt==1)
  assert run(builder)==(hosted and selected)
  assert run(deploy)==(hosted and not cancel and checks and contract and built)
""",
          jsonEncode([
            jobs['changes']['if'],
            jobs['test-linux-web']['if'],
            jobs['native-default-consumer-qualification']['if'],
            jobs['build-chat-app-deploy']['if'],
            jobs['deploy-chat-app']['if'],
          ]),
        ],
      );
      expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
    },
  );

  group('CI run retention', () {
    // Evaluate the workflow's small expression subset; unknown syntax fails
    // rather than silently testing a policy different from the YAML.
    Object evaluate(Object input, Map<String, Object?> github) {
      if (input is! String) return input;
      return input.replaceAllMapped(RegExp(r'\$\{\{(.*?)\}\}'), (match) {
        final expression = match[1]!.trim();
        if (expression.contains(' == ')) {
          final parts = expression.split(' == ');
          expect(parts, hasLength(2));
          expect(parts[1], matches(r"^'[^']*'$"));
          expect(github.containsKey(parts[0]), isTrue);
          return '${github[parts[0]] == parts[1].substring(1, parts[1].length - 1)}';
        }
        for (final operand in expression.split(' || ')) {
          expect(github.containsKey(operand), isTrue, reason: operand);
          final value = github[operand];
          if (value != null && value != false && value != '' && value != 0) {
            return '$value';
          }
        }
        return '';
      });
    }

    Map<String, String> arrivals(String event, {int? pr}) {
      final concurrency = readWorkflow('ci')['concurrency'] as Map;
      final groups = <String, String>{};
      final states = <String, String>{};
      for (final id in ['101', '102', '103']) {
        final github = <String, Object?>{
          'github.workflow': 'CI',
          'github.event_name': event,
          'github.event.pull_request.number': pr,
          'github.ref': 'refs/heads/main',
          'github.run_id': id,
        };
        final group = '${evaluate(concurrency['group'], github)}';
        final cancel = '${evaluate(concurrency['cancel-in-progress'], github)}';
        expect(cancel, anyOf('true', 'false'));
        // Actions allows one pending run per group even when running-run
        // cancellation is disabled. Model one occupied runner so 102 queues.
        for (final previous in groups.keys) {
          if (groups[previous] == group &&
              (states[previous] == 'pending' || cancel == 'true')) {
            states[previous] = 'cancelled';
          }
        }
        groups[id] = group;
        states[id] = states.containsValue('running') ? 'pending' : 'running';
        if (pr != null && id == '102') break;
      }
      if (pr != null) {
        expect(groups.values.toSet(), hasLength(1));
      } else {
        expect(
          groups.values.toSet(),
          hasLength(3),
          reason: 'Run states: $states',
        );
      }
      return states;
    }

    test('two pushes to one PR cancel the superseded run', () {
      expect(arrivals('pull_request', pr: 1646), {
        '101': 'cancelled',
        '102': 'running',
      });
    });

    for (final event in ['push', 'workflow_dispatch']) {
      test('three $event runs retain running and pending main checks', () {
        expect(arrivals(event), {
          '101': 'running',
          '102': 'pending',
          '103': 'pending',
        });
      });
    }
  });

  group('retained CI deployment ordering', () {
    Future<void> reverseValidationCompletion({
      required bool newerPending,
    }) async {
      final concurrency =
          readWorkflow('chat_app_hf_static_deploy')['concurrency'] as Map;
      expect(concurrency['group'], 'chat-app-hf-static-deploy');
      final cancel = concurrency['cancel-in-progress'] ?? false;
      final queue = concurrency['queue'] ?? 'single';
      expect(cancel, isA<bool>());
      expect(queue, anyOf('single', 'max'));
      final verdicts = await deploymentGuardVerdicts();
      final cancelled = <String>[];
      final pending = <String>[];
      final uploaded = <String>[];
      String? running;

      void arrive(String id) {
        if (running != null && cancel == true) {
          cancelled.add(running!);
          running = null;
        }
        // GitHub's default single-pending group replaces waiting work even
        // when running-work cancellation is disabled.
        if (queue == 'single') {
          cancelled.addAll(pending);
          pending.clear();
        }
        if (running == null) {
          running = id;
        } else {
          pending.add(id);
        }
      }

      if (newerPending) arrive('occupied');
      arrive('newer');
      // Older validation finishes last, after the newer deploy has entered
      // the shared group but before its upload has finished.
      arrive('older');
      while (running != null) {
        final id = running!;
        if (verdicts[id] == true) uploaded.add(id);
        running = pending.isEmpty ? null : pending.removeAt(0);
      }
      expect(
        cancelled,
        isEmpty,
        reason: 'Newest deploy must survive: $cancelled',
      );
      expect(uploaded, ['newer']);
    }

    test('stale validation cannot cancel a running newer deployment', () async {
      await reverseValidationCompletion(newerPending: false);
    });

    test(
      'stale validation cannot replace a pending newer deployment',
      () async {
        await reverseValidationCompletion(newerPending: true);
      },
    );
  });

  // A Windows runner's first Python launch has taken up to 54 s (later ones
  // well under 1 s). It runs here, outside the 30 s budget of whichever test
  // would otherwise pay it, in case this suite starts Python first.
  setUpAll(() async {
    final warmUp =
        await Process.run(Platform.isWindows ? 'python' : 'python3', [
          '-c',
          'import sys; sys.path.insert(0, "tool/ci"); '
              'import deploy_guard, select_jobs',
        ]).timeout(const Duration(minutes: 2));
    expect(warmUp.exitCode, 0, reason: '${warmUp.stderr}');
  });

  test('diagnostic archive downloads bind to the upload ID and retry once', () {
    final steps =
        readWorkflow('ci')['jobs']['artifact-contract']['steps'] as List;
    final upload = steps.singleWhere((step) => step['id'] == 'fixture-upload');
    expect(upload['with']['name'], 'web-chat-contract-fixture');

    final downloads = steps
        .where(
          (step) => '${step['uses']}'.startsWith('actions/download-artifact@'),
        )
        .toList();
    for (final step in downloads) {
      final inputs = step['with'] as Map;
      expect(
        inputs['artifact-ids'],
        r'${{ steps.fixture-upload.outputs.artifact-id }}',
      );
      expect(inputs.keys, isNot(contains(anyOf('name', 'pattern'))));
      expect(inputs['digest-mismatch'], 'error');
    }
    expect(downloads, hasLength(2));
    final [first, retry] = downloads;
    expect(steps.indexOf(first), greaterThan(steps.indexOf(upload)));
    expect(first['id'], 'fixture-download');
    expect(first['if'], "steps.fixture-upload.outputs.artifact-id != ''");
    expect(first['continue-on-error'], isTrue);
    final wait = steps[steps.indexOf(first) + 1];
    expect(wait['if'], retry['if']);
    expect(wait['run'], 'sleep 5');
    expect(steps[steps.indexOf(wait) + 1], same(retry));
    expect(retry['id'], 'fixture-download-retry');
    expect(retry['if'], "steps.fixture-download.outcome == 'failure'");
    expect(retry['continue-on-error'], isNot(isTrue));
    expect(retry['with']['path'], isNot(first['with']['path']));
    final verify = steps[steps.indexOf(retry) + 1];
    expect(
      verify['env']['DOWNLOAD_PATH'],
      r'${{ steps.fixture-download-retry.outputs.download-path || '
      r'steps.fixture-download.outputs.download-path }}',
    );
  });

  test(
    'production deployment consumes the smoked image build from the same run',
    () {
      final jobs = readWorkflow('ci')['jobs'] as Map;
      final deploy = jobs['deploy-chat-app'] as Map;
      expect(deploy['needs'], [
        'test-linux-web',
        'web-chat-contract',
        'build-chat-app-deploy',
      ]);
      // GitHub's implicit success() includes skipped ancestors of the aggregate.
      // Explicit cancellation status lets direct successful needs decide eligibility.
      expect(
        deploy['if'],
        startsWith(
          '!cancelled() && inputs.native_default_qualification != true &&',
        ),
      );
      const mainOnly =
          "(github.event_name == 'push' || "
          "github.event_name == 'workflow_dispatch') && "
          "github.ref == 'refs/heads/main'";
      for (final guard in [
        mainOnly,
        "github.repository == 'leehack/llamadart'",
        "needs.test-linux-web.result == 'success'",
        "needs.web-chat-contract.result == 'success'",
        "needs.build-chat-app-deploy.result == 'success'",
      ]) {
        expect(deploy['if'], contains(guard));
      }
      expect(
        deploy['with']['artifact_id'],
        r'${{ needs.build-chat-app-deploy.outputs.artifact-id }}',
      );
      expect(
        deploy['with']['artifact_digest'],
        r'${{ needs.build-chat-app-deploy.outputs.artifact-digest }}',
      );
      final producer = jobs['build-chat-app-deploy'] as Map;
      expect(producer['needs'], 'changes');
      for (final guard in [
        "needs.changes.outputs.web-chat-contract == 'true'",
        'inputs.native_default_qualification != true',
        mainOnly,
        "github.repository == 'leehack/llamadart'",
      ]) {
        expect(producer['if'], contains(guard));
      }
      expect(producer['outputs'], {
        'artifact-id': r'${{ steps.production-artifact.outputs.artifact-id }}',
        'artifact-digest':
            r'${{ steps.production-artifact.outputs.artifact-digest }}',
      });
      final steps = producer['steps'] as List;
      final build = steps.indexWhere(
        (step) => step['run'] == './scripts/build_chat_app_web.sh --image',
      );
      expect(build, isNonNegative);
      expect(steps[build]['env'], {
        'CHAT_APP_BASE_HREF': '/',
        'CHAT_APP_BUILD_SHA': r'${{ github.sha }}',
      });
      final smoke = steps.indexWhere(
        (step) => '${step['run']}'.contains(
          '--scenario chat-app-web-production-smoke \\',
        ),
      );
      final upload = steps.indexWhere(
        (step) => step['id'] == 'production-artifact',
      );
      expect(smoke, greaterThan(build));
      expect(steps[smoke]['run'], contains('--skip-build'));
      expect(upload, greaterThan(smoke));
      expect(steps[upload]['with']['path'], 'example/chat_app/build/web/');
      final contract = jobs['web-chat-contract'] as Map;
      final contractSteps = contract['steps'] as List;
      expect(
        contractSteps.map((step) => step['run']),
        contains('./scripts/build_chat_app_web.sh'),
      );
      expect(
        contractSteps.map((step) => step['run']),
        contains(steps[smoke]['run']),
      );
      expect(jsonEncode(contract), isNot(contains('--image')));
      expect(contract['outputs'], isNull);
      final workflow = readWorkflow('chat_app_hf_static_deploy');
      expect((workflow['on'] as Map).keys, ['workflow_call']);
      final callee = workflow['jobs']['deploy'];
      expect(
        callee['if'],
        "$mainOnly && github.repository == 'leehack/llamadart'",
      );
      final text = jsonEncode(callee);
      expect(text, contains('web_deployment.py verify'));
      expect(
        text,
        contains(
          './scripts/validate_chat_app_web_build.sh --image web-artifact',
        ),
      );
      expectGuardedUpload(callee as Map<String, dynamic>, 'chat-app');
      expect(text, isNot(contains('build_chat_app_web.sh')));
      expect(text, isNot(contains('flutter-action')));
    },
  );

  test(
    'Laya Tetris deploys only tested main commits of this repository',
    () async {
      final workflow = readWorkflow('laya_tetris_hf_static_deploy');
      final trigger = workflow['on'] as Map;
      expect(trigger.keys, unorderedEquals(['push', 'workflow_dispatch']));
      expect(trigger['push']['branches'], ['main']);
      final guardInputs = await Process.run(
        Platform.isWindows ? 'python' : 'python3',
        [
          '-c',
          'import json,sys; sys.path.insert(0, "tool/ci"); import deploy_guard; '
              'print(json.dumps(deploy_guard.LAYA_TETRIS_INPUTS))',
        ],
      );
      expect(guardInputs.exitCode, 0, reason: '${guardInputs.stderr}');
      // A commit outside these paths starts no deploy, so the guard must not
      // let it supersede one either.
      expect(
        trigger['push']['paths'],
        jsonDecode(guardInputs.stdout as String),
      );
      expect(workflow['permissions'], {'contents': 'read'});
      final deploy = workflow['jobs']['deploy'] as Map<String, dynamic>;
      expect(
        deploy['if'],
        "github.ref == 'refs/heads/main' && "
        "github.repository == 'leehack/llamadart'",
      );
      expect(deploy.containsKey('continue-on-error'), isFalse);
      final steps = deploy['steps'] as List;
      expectGuardedUpload(deploy, 'laya-tetris');
      final tests = steps.indexWhere(
        (step) => '${step['run']}'.contains('flutter test'),
      );
      final secretSteps = [
        for (var i = 0; i < steps.length; i++)
          if (jsonEncode(steps[i]).contains('secrets.')) i,
      ];
      expect(tests, greaterThanOrEqualTo(0));
      expect(secretSteps, hasLength(1));
      expect(secretSteps.single, greaterThan(tests));
      int secretReferences(Object? value) =>
          'secrets.'.allMatches(jsonEncode(value)).length;
      expect(
        secretReferences(workflow),
        secretReferences(steps[secretSteps.single]),
      );
      expect('${steps[secretSteps.single]['run']}', contains('--public'));
    },
  );

  test(
    'preview selection precedes SDK and secrets while close cleanup is unfiltered',
    () {
      final workflow = readWorkflow('chat_app_hf_pr_preview');
      final trigger = workflow['on']['pull_request'] as Map;
      expect(trigger.containsKey('paths'), isFalse);
      expect(
        trigger['types'],
        containsAll(['closed', 'ready_for_review', 'labeled', 'unlabeled']),
      );
      final build = workflow['jobs']['build'];
      expect(build['permissions'], {'contents': 'read'});
      expect(build['timeout-minutes'], 45);
      expect(jsonEncode(build), isNot(contains('secrets.')));
      final steps = build['steps'] as List;
      expect(steps.first['if'], "github.event.action == 'closed'");
      expect(steps.first['run'], contains('action=cleanup'));
      final select = steps.indexWhere((step) => step['id'] == 'select');
      final sdk = steps.indexWhere(
        (step) => '${step['uses']}'.contains('flutter-action'),
      );
      expect(select, lessThan(sdk));
      expect(steps[sdk]['if'], "steps.select.outputs.action == 'build'");
      final imageBuild = steps.indexWhere(
        (step) => '${step['run']}'.contains(
          './scripts/build_chat_app_web.sh --image',
        ),
      );
      final upload = steps.indexWhere((step) => step['id'] == 'artifact');
      expect(imageBuild, greaterThan(sdk));
      expect(upload, greaterThan(imageBuild));
      expect(steps[imageBuild]['if'], "steps.select.outputs.action == 'build'");
      final deploy = workflow['jobs']['preview'];
      expect(deploy['needs'], 'build');
      expect(deploy['if'], contains("needs.build.result == 'success'"));
      expect(deploy['env'].containsKey('HF_TOKEN'), isFalse);
      final checkout = (deploy['steps'] as List).singleWhere(
        (step) => '${step['uses']}'.contains('checkout@'),
      );
      expect(
        checkout['with']['ref'],
        r'${{ github.event.pull_request.base.sha }}',
      );
      expect(checkout.containsKey('if'), isFalse);
      expect(workflow.containsKey('concurrency'), isFalse);
      expect(build['if'], contains("github.event.label.name == 'preview'"));
      expect(deploy['concurrency']['cancel-in-progress'], isFalse);
      expect(deploy['concurrency']['queue'], 'max');
      expect(deploy['concurrency']['group'], contains('pull_request.number'));
      expect(deploy['permissions']['actions'], 'read');
      expect(deploy['permissions']['pull-requests'], 'write');
      final operation = (deploy['steps'] as List).singleWhere(
        (step) => '${step['run']}'.contains('preview_guard.py'),
      );
      expect(operation['env']['HF_TOKEN'], contains('secrets.HF_TOKEN'));
      expect(operation['env']['GH_TOKEN'], contains('github.token'));
      expect(deploy['env']['ARTIFACT_DIGEST'], contains('artifact-digest'));
      expect(jsonEncode(deploy), isNot(contains('download-artifact@')));
    },
  );

  test('preview sweep uses the same queued write group on trusted main', () {
    final workflow = readWorkflow('chat_app_hf_pr_preview_sweep');
    final triggers = workflow['on'] as Map;
    expect(triggers.keys, unorderedEquals(['schedule', 'workflow_dispatch']));
    expect(triggers['schedule'], [
      {'cron': '23 6 * * *'},
    ]);
    final jobs = workflow['jobs'] as Map;
    final list = jobs['list'] as Map;
    final delete = jobs['delete'] as Map;
    expect(list['if'], contains("github.ref == 'refs/heads/main'"));
    expect(list['if'], contains("github.repository == 'leehack/llamadart'"));
    expect(list['outputs'], {'prs': r'${{ steps.list.outputs.prs }}'});
    expect(delete['needs'], 'list');
    expect(
      delete['if'],
      "needs.list.outputs.prs != '' && needs.list.outputs.prs != '[]'",
    );
    expect(delete['strategy'], {
      'fail-fast': false,
      'max-parallel': 2,
      'matrix': {'pr': r'${{ fromJSON(needs.list.outputs.prs) }}'},
    });
    final preview = readWorkflow('chat_app_hf_pr_preview')['jobs']['preview'];
    final previewGroup = preview['concurrency']['group'] as String;
    expect(delete['concurrency'], {
      'group': previewGroup.replaceFirst(
        'github.event.pull_request.number',
        'matrix.pr',
      ),
      'cancel-in-progress': preview['concurrency']['cancel-in-progress'],
      'queue': preview['concurrency']['queue'],
    });
    final previewOperation = (preview['steps'] as List).last;
    for (final (job, operation) in [(list, 'list'), (delete, 'delete')]) {
      expect(job['permissions'], {'contents': 'read', 'pull-requests': 'read'});
      final steps = job['steps'] as List;
      expect(steps.first['with'], {
        'ref': r'${{ github.sha }}',
        'persist-credentials': false,
      });
      final step = steps.last as Map;
      expect(step['run'], 'python3 tool/ci/preview_sweep.py $operation');
      expect(step['env']['HF_TOKEN'], previewOperation['env']['HF_TOKEN']);
      expect(step['env']['GH_TOKEN'], previewOperation['env']['GH_TOKEN']);
    }
    expect(
      (delete['steps'] as List).last['env']['PREVIEW_PR_NUMBER'],
      r'${{ matrix.pr }}',
    );
  });

  test('model-store lane checks the package on its own selection', () async {
    final plan = await selected([
      'packages/llamadart_model_store/lib/src/model_store_io.dart',
    ]);
    expect(
      (plan['jobs'] as Map).entries
          .where((e) => e.value == true)
          .map((e) => e.key),
      unorderedEquals(['model-store', 'test-linux-coverage']),
    );

    final job = readWorkflow('ci')['jobs']['linux-package-checks'] as Map;
    final steps = (job['steps'] as List).cast<Map>();
    Map step(String name) => steps.singleWhere((s) => s['name'] == name);
    final checks = step('Analyze and test on VM');
    expect(checks['working-directory'], 'packages/llamadart_model_store');
    for (final command in [
      'dart format --output=none --set-exit-if-changed .',
      'flutter analyze --fatal-infos',
      'TMPDIR="\$(mktemp -d)" flutter test',
    ]) {
      expect(
        (checks['run'] as String).split('\n'),
        contains(command),
        reason: command,
      );
    }
    final chrome = step('Test on Chrome with bounded shutdown diagnostics');
    expect(chrome['working-directory'], 'packages/llamadart_model_store');
    expect(chrome.containsKey('continue-on-error'), isFalse);
    expect(
      chrome['run'],
      allOf(
        contains('python3 ../../tool/ci/supervise_chrome_test.py'),
        contains('--timeout-seconds 180 --'),
        contains('dart test -p chrome test/model_store_web_test.dart'),
      ),
    );
    final diagnostics = step('Upload Chrome process and phase diagnostics');
    expect(
      diagnostics['if'],
      "\${{ always() && needs.changes.outputs.model-store == 'true' }}",
    );
    expect(diagnostics['uses'], startsWith('actions/upload-artifact@'));
    expect(steps.indexOf(diagnostics), steps.indexOf(chrome) + 1);
    final unchanged = step('Check the lane leaves the package unchanged');
    expect(unchanged['working-directory'], 'packages/llamadart_model_store');
    expect(
      unchanged['run'],
      allOf(
        contains('git status --porcelain --untracked-files=all -- .'),
        contains('exit 1'),
      ),
    );
  });

  test('Linux package checks require each selected step to succeed', () async {
    final workflow = readWorkflow('ci');
    final jobs = workflow['jobs'] as Map;
    final aggregate = jobs['test-linux-web'] as Map;
    final folded = jobs['linux-package-checks'];
    expect(folded, isA<Map>(), reason: 'The aggregate needs the shared job.');
    final stepGroups = {
      'model-store': [
        'model-store-vm',
        'model-store-chrome',
        'model-store-diagnostics',
        'model-store-clean-tree',
        'model-store-publish',
      ],
      'native-prompt-reuse-parity': [
        'parity-pub-get',
        'parity-model',
        'parity-test',
      ],
      'validation-harness': [
        'validation-pub-get',
        'validation-analyze',
        'validation-test',
      ],
    };
    final steps = (folded['steps'] as List).cast<Map>();
    expect(folded['runs-on'], 'ubuntu-latest');
    expect(folded['needs'], 'changes');
    expect(
      folded['if'],
      "needs.changes.outputs.linux-package-checks == 'true'",
    );
    expect(
      steps.where((step) => '${step['uses']}'.contains('checkout@')),
      hasLength(1),
    );
    expect(
      steps.where((step) => '${step['uses']}'.contains('flutter-action@')),
      hasLength(1),
    );
    final previous = {
      'model-store-vm': 'setup-flutter',
      'model-store-chrome': 'model-store-vm',
      'model-store-clean-tree': 'model-store-chrome',
      'model-store-publish': 'model-store-clean-tree',
      'parity-pub-get': 'setup-flutter',
      'parity-model': 'parity-pub-get',
      'parity-test': 'parity-model',
      'validation-pub-get': 'setup-flutter',
      'validation-analyze': 'validation-pub-get',
      'validation-test': 'validation-analyze',
    };
    for (final group in stepGroups.entries) {
      for (final id in group.value) {
        final step = steps.singleWhere((step) => step['id'] == id);
        final guard = id == 'model-store-diagnostics'
            ? 'always()'
            : '!cancelled()';
        final prerequisite = previous[id];
        final priorSuccess = prerequisite == null
            ? ''
            : " && steps.$prerequisite.outcome == 'success'";
        expect(
          step['if'],
          "\${{ $guard && needs.changes.outputs.${group.key} == 'true'$priorSuccess }}",
        );
        expect(folded['outputs'][id], '\${{ steps.$id.outcome }}');
        expect(step.containsKey('continue-on-error'), isFalse);
      }
    }
    Map step(String id) => steps.singleWhere((step) => step['id'] == id);
    final validationAnalyze = step('validation-analyze');
    expect(
      validationAnalyze['working-directory'],
      'packages/llamadart_validation',
    );
    expect(validationAnalyze['run'], 'dart analyze --fatal-infos');
    final parityCommand = step('parity-test')['run'] as String;
    expect(parityCommand.split(RegExp(r'\s+')), contains('--fail-on-mismatch'));
    final download = step('parity-model');
    expect(download['env']['HF_TOKEN'], r'${{ secrets.HF_TOKEN }}');
    expect(download['timeout-minutes'], 10);
    expect(
      download['run'],
      allOf(
        startsWith('bash tool/ci/download_hf_model.sh'),
        contains(
          '/resolve/9217f5db79a29953eb74d5343926648285ec7e67/'
          'qwen2.5-0.5b-instruct-q4_k_m.gguf?download=true',
        ),
        contains(r'"$RUNNER_TEMP/models/qwen2.5-0.5b-instruct-q4_k_m.gguf"'),
        contains(
          '74a4da8c9fdbcd15bd1f6d01d621410d31c6fc00986f5eb687824e7b93d7a9db',
        ),
      ),
    );
    for (final scope in [workflow, folded as Map, ...steps]) {
      if (identical(scope, download)) continue;
      expect(
        scope['env']?['HF_TOKEN'],
        isNull,
        reason: scope['name'] as String?,
      );
    }
    final plan = await selected(['lib/llamadart.dart']);
    final outcomes = <String, Object?>{
      for (final id in stepGroups.values.expand((ids) => ids)) id: 'success',
    };
    final selectedJobs = plan['jobs'] as Map;
    final needs = <String, Map<String, Object?>>{
      for (final id in aggregate['needs'] as List)
        id as String: {
          'result': switch (id) {
            'changes' || 'linux-package-checks' || 'studio-macos' => 'success',
            'validation-harness' => 'skipped',
            'test-linux-vm' || 'markdown-free-tests' => 'success',
            _ => selectedJobs[id] == true ? 'success' : 'skipped',
          },
        },
    };
    needs['linux-package-checks']!['outputs'] = outcomes;
    Future<ProcessResult> verify() => Process.run(
      Platform.isWindows ? 'python' : 'python3',
      ['tool/ci/select_jobs.py', 'aggregate'],
      environment: {'PLAN': jsonEncode(plan), 'NEEDS': jsonEncode(needs)},
    );

    final allPassed = await verify();
    expect(allPassed.exitCode, 0, reason: '${allPassed.stderr}');
    needs['markdown-free-tests']!['result'] = 'failure';
    final markdownFailed = await verify();
    expect(markdownFailed.exitCode, 1);
    expect(
      markdownFailed.stderr,
      contains('markdown-free-tests: selected=True, result=failure'),
    );
    needs['markdown-free-tests']!['result'] = 'success';
    for (final id in outcomes.keys.toList()) {
      for (final bad in [null, 'skipped', 'cancelled', 'failure']) {
        if (bad == null) {
          outcomes.remove(id);
        } else {
          outcomes[id] = bad;
        }
        final result = await verify();
        expect(result.exitCode, 1, reason: '$id with outcome $bad');
        expect(result.stderr, contains(id), reason: '$id with outcome $bad');
      }
      outcomes[id] = 'success';
    }
  });

  test('Studio macOS runs each native lifecycle and semantics regression', () {
    final job = readWorkflow('ci')['jobs']['studio-macos'] as Map;
    expect(job['runs-on'], 'macos-15');
    expect(job['if'], "needs.changes.outputs.studio-macos == 'true'");
    final steps = job['steps'] as List;
    final native =
        steps.singleWhere((step) => '${step['run']}'.contains('flutter test'))
            as Map;
    expect(native['working-directory'], 'packages/llamadart_studio');
    expect(native.containsKey('continue-on-error'), isFalse);
    for (final regression in [
      'macos_app_delegate_test.dart',
      'macos_static_semantics_test.dart',
      'macos_navigation_semantics_test.dart',
    ]) {
      expect(native['run'], contains('test/$regression'));
      expect(
        File('packages/llamadart_studio/test/$regression').existsSync(),
        isTrue,
      );
    }
  });

  test('the Windows validation harness consumes its selector output', () {
    final jobs = readWorkflow('ci')['jobs'] as Map;
    expect(
      jobs['changes']['outputs']['validation-harness-windows'],
      r'${{ steps.select.outputs.validation-harness-windows }}',
    );
    expect(
      jobs['validation-harness']['if'],
      "needs.changes.outputs.validation-harness-windows == 'true'",
    );
  });

  test('dependabot updates every independently resolved package', () {
    final config =
        loadYaml(File('.github/dependabot.yml').readAsStringSync()) as Map;
    final pubDirectories = [
      for (final update in config['updates'] as List)
        if (update['package-ecosystem'] == 'pub') update['directory'] as String,
    ];
    for (final directory in pubDirectories) {
      expect(
        File('.$directory/pubspec.yaml'.replaceAll('//', '/')).existsSync(),
        isTrue,
        reason: directory,
      );
    }
    expect(pubDirectories, contains('/packages/llamadart_model_store'));
  });

  test(
    'core workflow wires every planned job into truthful always aggregate',
    () async {
      final workflow = readWorkflow('ci');
      final jobs = workflow['jobs'] as Map<String, dynamic>;
      final plan = await selected(['lib/llamadart.dart']);
      final planned = (plan['jobs'] as Map).keys.toSet();
      final jobIds = planned.difference({
        'model-store',
        'native-prompt-reuse-parity',
      })..add('linux-package-checks');
      final shards = await shardJobs();
      expect(shards, {'test-linux-vm': 'test-linux-coverage'});
      expect(jobs.keys.toSet(), {
        ...jobIds,
        ...shards.keys,
        'markdown-free-tests',
        'studio-macos',
        'changes',
        'test-linux-web',
        'build-chat-app-deploy',
        'deploy-chat-app',
        'native-default-consumer-qualification',
      });
      final aggregate = jobs['test-linux-web'] as Map;
      expect(
        aggregate['if'],
        r'${{ always() && inputs.native_default_qualification != true }}',
      );
      expect((aggregate['needs'] as List).toSet(), {
        ...jobIds,
        ...shards.keys,
        'markdown-free-tests',
        'studio-macos',
        'changes',
      });
      final steps = aggregate['steps'] as List;
      final check = steps.last as Map;
      expect(check['run'], 'python3 tool/ci/select_jobs.py aggregate');
      expect(check['env'], {
        'PLAN': r'${{ needs.changes.outputs.plan }}',
        'NEEDS': r'${{ toJSON(needs) }}',
      });
      final consumers = {for (final e in shards.entries) e.value: e.key};
      expect(
        jobs['changes']['outputs']['markdown-free'],
        r'${{ steps.select.outputs.markdown-free }}',
      );
      final markdownFree = jobs['markdown-free-tests'] as Map;
      expect(markdownFree['needs'], 'changes');
      expect(
        markdownFree['if'],
        "needs.changes.outputs.markdown-free == 'true'",
      );
      expect(markdownFree.containsKey('continue-on-error'), isFalse);
      expect(plan['markdown-free'], isTrue);
      final pullRequestPlan = await selected([
        'lib/llamadart.dart',
      ], pullRequest: true);
      expect(pullRequestPlan['markdown-free'], isFalse);
      // The companion job hosts other macOS steps; see the test of its wiring.
      for (final name in planned.difference({'companion-packages'})) {
        expect(
          jobs['changes']['outputs'][name],
          '\${{ steps.select.outputs.$name }}',
        );
      }
      for (final name in jobIds.difference({
        'companion-packages',
        'linux-package-checks',
        'validation-harness',
      })) {
        final shard = consumers[name];
        // A consumer waits for its shards, so it is skipped when one fails.
        expect(
          jobs[name]['needs'],
          shard == null ? 'changes' : ['changes', shard],
          reason: '$name',
        );
        expect(
          jobs[name]['if'],
          shard == null
              ? "needs.changes.outputs.$name == 'true'"
              // Merging shard coverage runs after merge only.
              : "needs.changes.outputs.$name == 'true' && "
                    "needs.changes.outputs.coverage == 'true'",
          reason: '$name',
        );
      }
      for (final MapEntry(key: shard, value: consumer) in shards.entries) {
        expect(jobs[shard]['needs'], 'changes', reason: shard);
        expect(
          jobs[shard]['if'],
          "needs.changes.outputs.$consumer == 'true'",
          reason: shard,
        );
        expect(jobs[shard]['strategy']['fail-fast'], isFalse, reason: shard);
      }
      final triggers = workflow['on'] as Map;
      expect(triggers.keys.toSet(), {
        'push',
        'pull_request',
        'workflow_dispatch',
      });
      // Manual inputs bind source identity; they cannot supply commands,
      // model URLs, a different checkout ref or deploy artifacts.
      expect(triggers['workflow_dispatch']['inputs'], {
        'native_default_qualification': {
          'description':
              'Run only default native consumer and AOT qualification',
          'type': 'boolean',
          'required': false,
          'default': false,
        },
        'native_default_expected_sha': {
          'description':
              'Reviewed selected branch commit for default consumer qualification',
          'type': 'string',
          'required': false,
          'default': '',
        },
        'native_default_expected_native_tag': {
          'description': 'Expected native tag must match the checked-in pin',
          'type': 'string',
          'required': false,
          'default': '',
        },
      });
      for (final name in ['push', 'pull_request']) {
        final trigger = triggers[name] as Map;
        expect(trigger.containsKey('paths'), isFalse);
        expect(trigger.containsKey('paths-ignore'), isFalse);
      }
    },
  );

  test('one macOS job runs each selected companion and hosted check', () async {
    final jobs = readWorkflow('ci')['jobs'] as Map<String, dynamic>;
    final job = jobs['companion-packages'] as Map;
    expect(job['runs-on'], 'macos-latest');
    expect(job['if'], "needs.changes.outputs.companion-job == 'true'");
    expect(job.containsKey('strategy'), isFalse);
    expect(
      jobs['changes']['outputs']['companion-job'],
      r'${{ steps.select.outputs.companion-job }}',
    );
    final steps = (job['steps'] as List).cast<Map>();
    final companions = Directory('packages')
        .listSync()
        .whereType<Directory>()
        .where(
          (package) => File(
            '${package.path}/darwin/${package.path.split(Platform.pathSeparator).last}/Package.swift',
          ).existsSync(),
        )
        .map(
          (package) =>
              'packages/${package.path.split(Platform.pathSeparator).last}',
        )
        .toSet();
    final packageSteps = steps
        .where((s) => s['uses'] == './.github/actions/companion-package')
        .toList();
    expect(packageSteps.map((s) => s['with']['package']).toSet(), companions);
    expect(packageSteps, hasLength(companions.length));
    for (final step in packageSteps) {
      final package = step['with']['package'];
      expect(
        step['if'],
        "\${{ !cancelled() && contains(fromJSON(needs.changes.outputs.companions), '$package') }}",
      );
      expect(step.containsKey('continue-on-error'), isFalse);
    }
    final memory = steps.singleWhere(
      (s) => s['name'] == 'Test validation process memory',
    );
    expect(memory['working-directory'], 'packages/llamadart_validation');
    expect(
      '${memory['run']}',
      contains('dart test test/process_memory_test.dart'),
    );
    expect(
      memory['if'],
      "\${{ !cancelled() && needs.changes.outputs.macos-validation-memory == 'true' }}",
    );
    final cacheInstall = steps.singleWhere(
      (s) =>
          s['name'] ==
          'Install root dependencies for the Apple companion cache check',
    );
    expect(
      cacheInstall['if'],
      "\${{ !cancelled() && needs.changes.outputs.apple-cache == 'true' }}",
    );
    final cache = steps.singleWhere(
      (s) => s['name'] == 'Verify Flutter Apple companion cache transitions',
    );
    expect(
      cache['if'],
      "\${{ !cancelled() && needs.changes.outputs.apple-cache == 'true' }}",
    );
  });

  test(
    'companion action runs every check and fails the lane on any of them',
    () {
      final action =
          jsonDecode(
                jsonEncode(
                  loadYaml(
                    File(
                      '.github/actions/companion-package/action.yml',
                    ).readAsStringSync(),
                  ),
                ),
              )
              as Map<String, dynamic>;
      final steps = (action['runs']['steps'] as List).cast<Map>();
      String run(String name) =>
          '${steps.singleWhere((s) => s['name'] == name)['run']}';
      expect(run('Install dependencies'), 'flutter pub get');
      expect(
        run('Check formatting'),
        'dart format --output=none --set-exit-if-changed .',
      );
      expect(run('Analyze'), 'flutter analyze');
      expect(run('Test'), 'flutter test');
      expect(run('Validate SwiftPM manifest'), contains('dump-package'));
      expect(
        run('Resolve SwiftPM binary targets'),
        allOf(contains('swift package'), contains(' resolve')),
      );
      expect(
        run('Check the lane leaves the package unchanged'),
        allOf(contains('git status --porcelain'), contains('exit 1')),
      );
      expect(run('Publish dry-run'), contains('flutter pub publish --dry-run'));
      for (final step in steps) {
        expect(step.containsKey('continue-on-error'), isFalse, reason: '$step');
        expect('${step['run']}', isNot(contains('|| true')), reason: '$step');
      }
    },
  );

  group('CI cannot mask a failure', () {
    final masksExit = RegExp(r'\|\|\s*(true|exit\s+0|:)\b|;\s*true\b');
    final neverRuns = {'false', '0', ''};

    Map<String, dynamic> job(String name) {
      final jobs = readWorkflow('ci')['jobs'] as Map<String, dynamic>;
      return jobs[name] as Map<String, dynamic>;
    }

    List<Map> stepsOf(String name) => (job(name)['steps'] as List).cast<Map>();

    List<Map> actionSteps() {
      final steps = <Map>[];
      for (final action in Directory('.github/actions').listSync()) {
        if (action is! Directory) continue;
        final manifest =
            jsonDecode(
                  jsonEncode(
                    loadYaml(
                      File('${action.path}/action.yml').readAsStringSync(),
                    ),
                  ),
                )
                as Map<String, dynamic>;
        steps.addAll(((manifest['runs'] as Map)['steps'] as List).cast<Map>());
      }
      return steps;
    }

    List<Map> allSteps() => [
      for (final entry in (readWorkflow('ci')['jobs'] as Map).entries)
        for (final step in (entry.value['steps'] as List? ?? const []))
          step as Map,
      ...actionSteps(),
    ];

    bool neverRunsStep(Map step) =>
        step.containsKey('if') &&
        neverRuns.contains(
          '${step['if']}'
              .replaceAll(RegExp(r'^\$\{\{|\}\}$'), '')
              .trim()
              .toLowerCase(),
        );

    test('no job continues past a failed step', () {
      final jobs = readWorkflow('ci')['jobs'] as Map<String, dynamic>;
      for (final name in const [
        'companion-packages',
        'test-other-os',
        'genkit',
      ]) {
        expect(jobs, contains(name));
      }
      jobs.forEach((name, job) {
        final continues = (job as Map)['continue-on-error'];
        expect(continues, anyOf(isNull, isFalse), reason: name);
      });
    });

    test('no step in a job or action is switched off', () {
      expect(actionSteps(), isNotEmpty);
      expect(allSteps().where(neverRunsStep), isEmpty);
    });

    test('the Genkit analysis and the dependency and publish checks run', () {
      final genkit = stepsOf('genkit');
      final checked = [
        ...genkit.where(
          (step) => '${step['run']}'.contains('dart analyze --fatal-infos'),
        ),
        genkit.singleWhere(
          (step) => step['name'] == 'Resolve independent minimum dependencies',
        ),
        genkit.singleWhere(
          (step) => '${step['run']}'.contains('dart pub publish --dry-run'),
        ),
        stepsOf(
          'linux-package-checks',
        ).singleWhere((step) => step['name'] == 'Publish dry-run'),
      ];
      expect(checked.length, greaterThanOrEqualTo(4));
      for (final step in checked) {
        expect(neverRunsStep(step), isFalse, reason: '$step');
        expect(step.containsKey('continue-on-error'), isFalse);
        expect(masksExit.hasMatch('${step['run']}'), isFalse, reason: '$step');
      }
    });

    test('no run script discards a failing exit status', () {
      for (final step in allSteps()) {
        expect(masksExit.hasMatch('${step['run']}'), isFalse, reason: '$step');
      }
    });

    test('the masking checks catch what they look for', () {
      expect(masksExit.hasMatch('dart analyze || exit 0'), isTrue);
      expect(masksExit.hasMatch('dart pub get || true'), isTrue);
      expect(masksExit.hasMatch('dart pub get; true'), isTrue);
      expect(masksExit.hasMatch('if [ -n "\$x" ]; then exit 1; fi'), isFalse);
      expect(neverRunsStep({'if': false}), isTrue);
      expect(neverRunsStep({'if': r'${{ false }}'}), isTrue);
      expect(neverRunsStep({'if': r'${{ !cancelled() }}'}), isFalse);
    });
  });

  test('macOS and Windows memory and cache steps cannot mask a failure', () {
    final jobs = readWorkflow('ci')['jobs'] as Map<String, dynamic>;
    final macos = (jobs['companion-packages']['steps'] as List).cast<Map>();
    final windows = (jobs['test-other-os']['steps'] as List).cast<Map>();
    final checked = [
      macos.singleWhere((s) => s['name'] == 'Test validation process memory'),
      macos.singleWhere(
        (s) => s['name'] == 'Verify Flutter Apple companion cache transitions',
      ),
      ...windows.where(
        (s) =>
            s['name'] == 'Test validation process memory' ||
            s['name'] == 'Install validation harness dependencies' ||
            s['name'] == 'Verify Flutter Apple companion cache transitions',
      ),
    ];
    expect(checked, hasLength(4));
    for (final step in checked) {
      expect(step.containsKey('continue-on-error'), isFalse, reason: '$step');
      expect('${step['run']}', isNot(contains('|| true')), reason: '$step');
    }
    expect(
      '${macos.singleWhere((s) => s['name'] == 'Test validation process memory')['run']}',
      contains('dart test test/process_memory_test.dart'),
    );
  });

  test(
    'Genkit lower bounds pin dependencies, test them and restore the tree',
    () {
      final jobs = readWorkflow('ci')['jobs'] as Map<String, dynamic>;
      final steps = (jobs['genkit']['steps'] as List).cast<Map>();
      final resolve = steps.singleWhere(
        (s) => s['name'] == 'Resolve independent minimum dependencies',
      );
      final analyze = steps.singleWhere(
        (s) => s['name'] == 'Analyze and test minimum dependencies',
      );
      final restore = steps.singleWhere(
        (s) =>
            s['name'] ==
            'Restore the package after the minimum dependency check',
      );
      expect(
        '${resolve['run']}',
        allOf(
          contains('dart pub add '),
          contains('crypto@3.0.7'),
          contains('genkit@1.0.0'),
          contains('http@1.6.0'),
          contains('llamadart@0.21.0'),
          contains('schemantic@1.0.0'),
        ),
      );
      expect(
        '${analyze['run']}',
        allOf(
          contains('dart analyze --fatal-infos'),
          contains('dart test -x real-model'),
        ),
      );
      expect(
        '${restore['run']}',
        allOf(
          contains('git restore -- packages/genkit_llamadart'),
          contains('git clean -fdxq -- packages/genkit_llamadart'),
        ),
      );
      for (final step in [resolve, analyze, restore]) {
        expect(step.containsKey('continue-on-error'), isFalse, reason: '$step');
        expect('${step['run']}', isNot(contains('|| true')), reason: '$step');
      }
    },
  );

  test('Genkit publisher uses the current llamadart lower bound', () {
    final jobs = readWorkflow('publish_genkit_pubdev')['jobs'] as Map;
    final steps = (jobs['dependency-compatibility']['steps'] as List)
        .cast<Map>();
    final resolve = steps.singleWhere(
      (step) => step['name'] == 'Resolve lower-bound runtime dependencies',
    );
    expect(resolve['run'], contains('llamadart@0.21.0'));
  });

  test('selector exposes companion and consolidated Linux job outputs', () {
    final changes = readWorkflow('ci')['jobs']['changes'] as Map;
    final outputs = changes['outputs'] as Map;
    for (final key in [
      'companion-job',
      'linux-package-checks',
      'validation-harness-windows',
      'studio-macos',
      'macos-validation-memory',
      'apple-cache',
      'test-other-os-matrix',
    ]) {
      expect(outputs[key], '\${{ steps.select.outputs.$key }}', reason: key);
    }
    expect(outputs.containsKey('genkit-lower-bounds'), isFalse);

    // The real select step must run after preflight and conditional setup-dart.
    final steps = (changes['steps'] as List).cast<Map>();
    final preflightIdx = steps.indexWhere((s) => s['id'] == 'preflight');
    final setupDartIdx = steps.indexWhere(
      (s) => '${s['uses']}'.startsWith('dart-lang/setup-dart@'),
    );
    final selectIdx = steps.indexWhere((s) => s['id'] == 'select');
    expect(preflightIdx, greaterThanOrEqualTo(0));
    expect(setupDartIdx, greaterThan(preflightIdx));
    expect(selectIdx, greaterThan(setupDartIdx));
    expect(
      steps[preflightIdx]['run'],
      'python3 tool/ci/select_jobs.py preflight',
    );
    expect(
      steps[setupDartIdx]['if'],
      "steps.preflight.outputs.needs-dart == 'true'",
    );
    expect(steps[setupDartIdx]['with']['sdk'], '3.13.1');
    expect(steps[selectIdx]['run'], 'python3 tool/ci/select_jobs.py select');
  });

  test('Windows runs the validation process memory test in exactly one job', () async {
    final jobs = readWorkflow('ci')['jobs'] as Map<String, dynamic>;
    final harness = jobs['validation-harness'] as Map;
    expect(harness['needs'], 'changes');
    expect(harness['runs-on'], 'windows-latest');
    expect(harness['name'], 'Validation harness (model-free, windows-latest)');
    expect(
      harness['if'],
      "needs.changes.outputs.validation-harness-windows == 'true'",
    );
    expect(
      (harness['steps'] as List).map((s) => '${s['run']}'),
      contains('dart test test/process_memory_test.dart'),
    );
    final native = (jobs['test-other-os']['steps'] as List).cast<Map>();
    final memory = native.singleWhere(
      (s) => s['name'] == 'Test validation process memory',
    );
    expect(memory['run'], 'dart test test/process_memory_test.dart');
    expect(
      jobs['test-other-os']['strategy']['matrix']['include'],
      r'${{ fromJSON(needs.changes.outputs.test-other-os-matrix) }}',
    );
    final full = await selected(['lib/llamadart.dart']);
    final runtime = (full['test-other-os-matrix'] as List)
        .cast<Map>()
        .singleWhere((leg) => leg['lane'] == 'windows-runtime');
    expect(runtime['os'], 'windows-latest');
    final memorySelected =
        "\${{ !cancelled() && matrix.lane == 'windows-runtime' && "
        "matrix.shard == ${runtime['shard']} && needs.changes.outputs.validation-harness == 'true' }}";
    expect(memory['if'], memorySelected);
    // PowerShell keeps only the last command's exit code, so this is a step.
    final install = native[native.indexOf(memory) - 1];
    expect(install['run'], 'dart pub get');
    expect(install['if'], memorySelected);

    // Dynamic test-other-os-matrix covers Windows-only, Mac-only, both, and neither.
    Future<Map<String, dynamic>> probePlan(
      List<String> paths, {
      Map<String, bool>? hostSuites,
    }) async {
      final result = await Process.run(
        Platform.isWindows ? 'python' : 'python3',
        [
          '-c',
          'import json,runpy,sys; m=runpy.run_path("tool/ci/select_jobs.py"); '
              'p=m["select"](json.loads(sys.argv[1]), pull_request=True, '
              'host_suites=json.loads(sys.argv[2])); '
              'print(json.dumps({"plan":p,"harness":m["validation_harness_windows_selected"](p)}))',
          jsonEncode(paths),
          jsonEncode(hostSuites),
        ],
      );
      expect(result.exitCode, 0, reason: '${result.stderr}');
      return jsonDecode(result.stdout as String) as Map<String, dynamic>;
    }

    final winOnly = await probePlan(
      ['test/unit/core/grammar/response_schema_validation_test.dart'],
      hostSuites: {
        'test/unit/core/grammar/response_schema_validation_test.dart': false,
      },
    );
    expect(
      (winOnly['plan']['test-other-os-matrix'] as List)
          .map((e) => e['os'])
          .toSet(),
      {'windows-latest'},
    );

    final macOnly = await probePlan([
      'example/chat_app/ios/Runner.xcodeproj/project.pbxproj',
    ]);
    expect(
      (macOnly['plan']['test-other-os-matrix'] as List)
          .map((e) => e['os'])
          .toSet(),
      {'macos-latest'},
    );
    expect(macOnly['harness'], isFalse);
    final standalone = await probePlan([
      'packages/llamadart_validation/test/process_memory_test.dart',
    ]);
    expect(standalone['harness'], isTrue);
    expect(winOnly['harness'], isFalse);

    final neither = await probePlan(['README.md']);
    expect(neither['plan']['test-other-os-matrix'], isEmpty);
  });

  test('Windows Flutter jobs share the cold-cache ZIP extractor', () async {
    const action = './.github/actions/setup-flutter';
    final pin = File('.flutter-version').readAsStringSync().trim();
    for (final (workflow, job, cache) in [
      ('ci', 'test-other-os', true),
      ('ci', 'validation-harness', true),
      ('validation_bundles', 'desktop', true),
      ('litert_lm_smoke', 'native-smoke', true),
      ('native_default_consumer_qualification', 'qualify', false),
    ]) {
      final steps = readWorkflow(workflow)['jobs'][job]['steps'] as List;
      final checkout = steps.indexWhere(
        (s) => s['uses'] == 'actions/checkout@v7',
      );
      final setup = steps.indexWhere((s) => s['uses'] == action);
      expect(checkout, greaterThanOrEqualTo(0), reason: '$workflow/$job');
      expect(setup, greaterThan(checkout), reason: '$workflow/$job');
      expect('${steps[setup]['with']['flutter-version']}', pin);
      expect(steps[setup]['with']['cache'], cache);
    }

    final bootstrap = loadYaml(File('$action/action.yml').readAsStringSync());
    expect(bootstrap['runs']['using'], 'composite');
    final [extractor, flutter] = bootstrap['runs']['steps'] as List;
    expect(extractor['if'], "runner.os == 'Windows'");
    expect(extractor['run'], contains(r'"$(cygpath --sysdir)/tar.exe" -xf'));
    expect(flutter['uses'], 'subosito/flutter-action@v2');
    expect(
      flutter['env']['BASH_ENV'],
      r'${{ steps.windows-extractor.outputs.bash-env }}',
    );
    for (final input in ['flutter-version', 'channel', 'cache']) {
      expect(flutter['with'][input], '\${{ inputs.$input }}');
    }

    final smoke = readWorkflow('litert_lm_smoke')['on'] as Map;
    for (final event in ['push', 'pull_request']) {
      expect(
        smoke[event]['paths'],
        contains('.github/actions/setup-flutter/**'),
      );
    }
    final plan = await selected([
      '.github/actions/setup-flutter/action.yml',
    ], pullRequest: true);
    expect(plan['desktops'], contains('windows-2022'));
  });

  test('Genkit lower bounds run on a fresh tree before Flutter is set up', () {
    final jobs = readWorkflow('ci')['jobs'] as Map<String, dynamic>;
    expect(jobs.containsKey('genkit-lower-bounds'), isFalse);
    final steps = (jobs['genkit']['steps'] as List).cast<Map>();
    int usesIndex(String action) =>
        steps.indexWhere((s) => '${s['uses']}'.startsWith(action));
    final dartSdk = usesIndex('dart-lang/setup-dart');
    final flutterSdk = usesIndex('subosito/flutter-action');
    final analyze = steps.indexWhere(
      (s) => s['name'] == 'Analyze and test minimum dependencies',
    );
    final restore = steps.indexWhere(
      (s) =>
          s['name'] == 'Restore the package after the minimum dependency check',
    );
    expect(steps[dartSdk]['with']['sdk'], '3.12.0');
    expect(dartSdk, lessThan(analyze));
    expect(analyze, lessThan(restore));
    expect(restore, lessThan(flutterSdk));
    expect('${steps[restore]['run']}', contains('git clean -fdxq'));
    const published = 'lower bounds and published';
    const localCore = 'local core';
    expect(jobs['genkit']['strategy'], {
      'fail-fast': false,
      'matrix': {
        'part': [published, localCore],
      },
    });
    // A lower-bound failure must not hide later checks of the same leg.
    for (final step in steps.skip(restore)) {
      if (step['name'] == 'Run existing native real-model contracts') continue;
      expect(
        step['if'],
        anyOf(
          r'${{ !cancelled() }}',
          "\${{ !cancelled() && matrix.part == '$published' }}",
          "\${{ !cancelled() && matrix.part == '$localCore' }}",
          "\${{ always() && matrix.part == '$localCore' }}",
        ),
        reason: '$step',
      );
    }
    final legs = {
      for (final part in [published, localCore])
        part: [
          for (final step in steps)
            if (!'${step['if'] ?? ''}'.contains('matrix.part') ||
                '${step['if']}'.contains("'$part'"))
              step['name'] ?? step['uses'],
        ],
    };
    expect(
      legs[published],
      containsAll([
        'Resolve independent minimum dependencies',
        'Analyze and test minimum dependencies',
        'Verify published dependencies, docs and archive',
        'Verify standalone adapter archive and score',
      ]),
    );
    expect(
      legs[localCore],
      containsAll([
        'Test adapter against checkout core',
        'Verify the Genkit DartPad example against checkout core',
        'Run existing native real-model contracts',
        'Verify browser contracts against checkout core',
        'Remove local overrides',
      ]),
    );
    expect(
      legs[localCore],
      isNot(contains(startsWith('dart-lang/setup-dart'))),
    );
    const example = 'packages/genkit_llamadart/example/dartpad';
    final dartPad = steps.singleWhere(
      (step) => step['working-directory'] == example,
    );
    expect(dartPad['if'], contains("matrix.part == 'local core'"));
    expect(
      dartPad['run'],
      allOf([
        contains('path: ../../../..'),
        contains('flutter pub get'),
        contains('flutter analyze --fatal-infos'),
        contains(r'TMPDIR="$(mktemp -d)" flutter test'),
        contains('python3 ../../../../tool/ci/supervise_chrome_test.py'),
        contains('--timeout-seconds 600 --'),
        contains('flutter test --platform chrome --no-pub'),
        contains(
          r'--reporter-file "$RUNNER_TEMP/genkit-dartpad-chrome/reporter.jsonl"',
        ),
        contains(
          r'--file-reporter "json:$RUNNER_TEMP/genkit-dartpad-chrome/reporter.jsonl"',
        ),
        contains(
          'test/bridge_bootstrap_web_test.dart test/gemini_transport_test.dart',
        ),
      ]),
    );
    expect(dartPad.containsKey('continue-on-error'), isFalse);
    final diagnostics = steps.singleWhere(
      (step) => step['name'] == 'Upload Genkit DartPad Chrome diagnostics',
    );
    expect(
      diagnostics['if'],
      r"${{ always() && matrix.part == 'local core' }}",
    );
    expect(diagnostics['uses'], startsWith('actions/upload-artifact@'));
    expect(diagnostics['with'], {
      'name': 'genkit-dartpad-chrome-diagnostics',
      'path': r'${{ runner.temp }}/genkit-dartpad-chrome',
      'if-no-files-found': 'ignore',
      'retention-days': 7,
    });
    final cleanup = steps.singleWhere(
      (step) => step['name'] == 'Remove local overrides',
    );
    expect(cleanup['if'], r"${{ always() && matrix.part == 'local core' }}");
    expect(cleanup['run'], contains('example/dartpad/pubspec_overrides.yaml'));
  });

  test(
    'Genkit local-core leg caches, provisions, and enforces Qwen3 tool contracts',
    () {
      final workflow = readWorkflow('ci');
      final genkitJob = (workflow['jobs'] as Map)['genkit'] as Map;
      expect(genkitJob['env']?['HF_TOKEN'], isNull);
      final steps = (genkitJob['steps'] as List).cast<Map>();

      final tinyCacheIdx = steps.indexWhere(
        (step) => step['name'] == 'Cache existing real-model fixtures',
      );
      final qwenCacheIdx = steps.indexWhere(
        (step) => step['name'] == 'Cache pinned Qwen3 tool fixture',
      );
      final provisionIdx = steps.indexWhere(
        (step) =>
            step['name'] == 'Provision and verify pinned Qwen3 tool fixture',
      );
      final runContractsIdx = steps.indexWhere(
        (step) => step['name'] == 'Run existing native real-model contracts',
      );
      final browserContractsIdx = steps.indexWhere(
        (step) =>
            step['name'] == 'Verify browser contracts against checkout core',
      );
      final cleanupIdx = steps.indexWhere(
        (step) => step['name'] == 'Remove local overrides',
      );

      expect(tinyCacheIdx, greaterThanOrEqualTo(0));
      expect(qwenCacheIdx, greaterThan(tinyCacheIdx));
      expect(provisionIdx, greaterThan(qwenCacheIdx));
      expect(runContractsIdx, greaterThan(provisionIdx));
      expect(browserContractsIdx, greaterThan(runContractsIdx));
      expect(cleanupIdx, greaterThan(browserContractsIdx));

      final tinyCache = steps[tinyCacheIdx];
      final qwenCache = steps[qwenCacheIdx];
      expect(qwenCache['uses'], startsWith('actions/cache@'));
      expect(
        qwenCache['with']['path'],
        'packages/genkit_llamadart/.dart_tool/llamadart_tool_model',
      );
      expect(
        qwenCache['with']['key'],
        contains(
          "hashFiles('packages/genkit_llamadart/test/integration/genkit/test_support/real_model_test_support.dart')",
        ),
      );
      expect(qwenCache['with']['key'], isNot(tinyCache['with']['key']));

      final provision = steps[provisionIdx];
      expect(provision['id'], 'provision-qwen3-tool-model');
      expect(provision['env']['HF_TOKEN'], r'${{ secrets.HF_TOKEN }}');
      expect(
        '${provision['run']}',
        allOf(
          contains(
            'dart tool/ci/genkit_real_model_ci.dart provision-tool-model',
          ),
          contains(
            '--spec-file packages/genkit_llamadart/test/integration/genkit/test_support/real_model_test_support.dart',
          ),
          contains(
            '--cache-dir packages/genkit_llamadart/.dart_tool/llamadart_tool_model',
          ),
          contains(r'--github-output "$GITHUB_OUTPUT"'),
        ),
      );
      expect(provision.containsKey('continue-on-error'), isFalse);

      final runContracts = steps[runContractsIdx];
      expect(
        runContracts['if'],
        r"${{ !cancelled() && matrix.part == 'local core' && steps.provision-qwen3-tool-model.outcome == 'success' }}",
      );
      expect(runContracts['working-directory'], 'packages/genkit_llamadart');
      expect(runContracts['env'], <String, Object?>{
        'LLAMADART_AUTO_DOWNLOAD_TEST_MODELS': '1',
        'LLAMADART_INTEGRATION_TOOL_MODEL_PATH':
            r'${{ steps.provision-qwen3-tool-model.outputs.model-path }}',
      });
      expect(
        '${runContracts['run']}',
        allOf(
          contains('dart test -t real-model -j 1'),
          contains(
            r'--file-reporter "json:$RUNNER_TEMP/genkit-real-model/reporter.jsonl"',
          ),
          contains(
            'dart ../../tool/ci/genkit_real_model_ci.dart verify-contracts',
          ),
          contains(
            r'--reporter-file "$RUNNER_TEMP/genkit-real-model/reporter.jsonl"',
          ),
          contains('--package-root .'),
        ),
      );
      expect(runContracts.containsKey('continue-on-error'), isFalse);

      for (final step in steps) {
        if (identical(step, provision)) continue;
        expect(
          step['env']?['HF_TOKEN'],
          isNull,
          reason: step['name'] as String?,
        );
        expect(
          jsonEncode(step),
          isNot(contains('secrets.')),
          reason: step['name'] as String?,
        );
      }
    },
  );

  test(
    'bundles cover runtime inputs with target-aware matrices and final result',
    () async {
      final workflow = readWorkflow('validation_bundles');
      final jobs = workflow['jobs'] as Map;
      expect(jobs.keys.toSet(), {'changes', 'desktop', 'app', 'result'});
      expect(
        jobs['desktop']['if'],
        "needs.changes.outputs.desktops-enabled == 'true'",
      );
      expect(
        jobs['desktop']['strategy']['matrix']['os'],
        r'${{ fromJSON(needs.changes.outputs.desktops) }}',
      );
      expect(jobs['app']['if'], "needs.changes.outputs.apps-enabled == 'true'");
      expect(
        jobs['app']['strategy']['matrix']['target'],
        r'${{ fromJSON(needs.changes.outputs.apps) }}',
      );
      expect(jobs['result']['if'], r'${{ always() }}');
      expect((jobs['result']['needs'] as List).toSet(), {
        'changes',
        'desktop',
        'app',
      });
      expect(
        (jobs['result']['steps'] as List).last['run'],
        'python3 tool/ci/select_jobs.py aggregate --bundle',
      );
      expect(
        (workflow['on']['pull_request'] as Map).containsKey('paths'),
        isFalse,
      );
      expect(
        workflow['concurrency']['cancel-in-progress'],
        r"${{ github.event_name == 'pull_request' }}",
      );
      expect(workflow['concurrency']['group'], contains('github.run_id'));
      const runtime = ['lib/llamadart.dart'];
      const desktops = ['ubuntu-24.04', 'windows-2022', 'macos-15'];
      expect((await selected(runtime))['desktops'], desktops);
      final pr = await selected(runtime, pullRequest: true);
      expect(pr['desktops'], ['ubuntu-24.04']);
      expect(pr['windows-native'], isTrue);
      expect(
        (await selected(['hook/build.dart'], pullRequest: true))['desktops'],
        desktops,
      );
      expect(
        (await selected([
          'packages/llamadart_validation/assets/profiles/chat-gguf-cpu.json',
        ]))['desktops'],
        isEmpty,
      );
    },
  );

  test('main macOS keeps the active run and requires selected jobs', () {
    final workflow = readWorkflow('main_macos');
    expect(workflow['on'], {
      'push': {
        'branches': ['main'],
      },
      'workflow_dispatch': null,
      'schedule': [
        {'cron': '17 */2 * * *'},
      ],
    });
    expect(workflow['permissions'], {'contents': 'read'});
    expect(workflow['concurrency'], {
      'group':
          r"main-macos-${{ github.run_attempt == '1' && github.ref || github.run_id }}",
      'cancel-in-progress': false,
    });
    final jobs = workflow['jobs'] as Map;
    expect(jobs.keys.toSet(), {
      'changes',
      'studio-macos',
      'companion-packages',
      'test-other-os',
      'desktop',
      'result',
    });
    final changes = jobs['changes'] as Map;
    expect(changes['permissions'], {'contents': 'read', 'actions': 'read'});
    for (final name in jobs.keys.where((name) => name != 'changes')) {
      expect(
        jobs[name]['permissions'],
        isNull,
        reason: '$name inherits contents-only access',
      );
    }
    expect(changes['if'], "github.ref == 'refs/heads/main'");
    const outputs = [
      'plan',
      'companions',
      'companion-job',
      'studio-macos',
      'macos-validation-memory',
      'apple-cache',
      'test-other-os',
      'test-other-os-matrix',
      'desktops',
      'desktops-enabled',
    ];
    expect(changes['outputs'], {
      for (final output in outputs)
        output: '\${{ steps.select.outputs.$output }}',
    });
    final selector = changes['steps'] as List;
    expect(selector.first['with'], {
      'fetch-depth': 0,
      'persist-credentials': false,
    });
    expect(
      selector.last['run'],
      'python3 tool/ci/select_jobs.py select --main-macos',
    );
    expect(selector.last['env'], {'GITHUB_TOKEN': r'${{ github.token }}'});
    final result = jobs['result'] as Map;
    expect(result['if'], r'${{ always() }}');
    expect(
      (result['needs'] as List).toSet(),
      jobs.keys.toSet().difference({'result'}),
    );
    final resultSteps = result['steps'] as List;
    expect(resultSteps.first, {
      'name': 'Require the main branch',
      'run': r'test "$GITHUB_REF" = refs/heads/main',
    });
    expect(resultSteps.last, {
      'name': 'Verify every selected macOS job succeeded',
      'env': {
        'PLAN': r'${{ needs.changes.outputs.plan }}',
        'NEEDS': r'${{ toJSON(needs) }}',
      },
      'run': 'python3 tool/ci/select_jobs.py aggregate --main-macos',
    });
    final core = readWorkflow('ci')['jobs'] as Map;
    final bundles = readWorkflow('validation_bundles')['jobs'] as Map;
    for (final name in [
      'studio-macos',
      'companion-packages',
      'test-other-os',
      'desktop',
    ]) {
      final original = name == 'desktop'
          ? bundles[name] as Map
          : core[name] as Map;
      final job = jobs[name] as Map;
      expect(job['needs'], 'changes');
      expect(job['if'], original['if']);
      expect(job['timeout-minutes'], original['timeout-minutes']);
      expect(job['runs-on'], original['runs-on']);
      expect(job['strategy'], original['strategy']);
      expect(job['name'], startsWith('Main macOS '));
      final originalSteps = [
        for (final step in original['steps'] as List)
          if (!(step['if']?.toString().contains("runner.os == 'Windows'") ??
                  false) &&
              !(step['if']?.toString().contains(
                    "matrix.lane == 'windows-runtime'",
                  ) ??
                  false))
            Map<String, dynamic>.from(step as Map),
      ];
      originalSteps.first['with'] = {'persist-credentials': false};
      if (name == 'desktop') {
        final build = originalSteps.singleWhere(
          (step) => '${step['run']}'.startsWith(
            'dart run tool/testing/validation.dart build',
          ),
        );
        build['run'] = (build['run'] as String).replaceFirst(
          r"${{ inputs.profile || 'tiny-gguf-cpu' }}",
          'tiny-gguf-cpu',
        );
      }
      expect(job['steps'], originalSteps, reason: name);
    }
    expect(jobs['studio-macos']['runs-on'], 'macos-15');
    expect(jobs['companion-packages']['runs-on'], 'macos-latest');
  });

  test('every HF model download step has a ten-minute deadline', () {
    for (final name in ['ci', 'main_macos']) {
      final jobs = readWorkflow(name)['jobs'] as Map;
      final downloads = [
        for (final job in jobs.values.cast<Map>())
          for (final step in ((job['steps'] as List?) ?? []).cast<Map>())
            if ('${step['run']}'.startsWith(
              'bash tool/ci/download_hf_model.sh',
            ))
              step,
      ];
      expect(downloads, isNotEmpty, reason: name);
      for (final step in downloads) {
        expect(step['timeout-minutes'], 10, reason: '$name: ${step['name']}');
      }
    }
  });

  test('merge-only audit tools select the Linux VM suite', () async {
    for (final path in [
      'tool/git/merge_only_proof.dart',
      'tool/testing/carry_readiness_evidence.dart',
    ]) {
      final plan = await selected([path], pullRequest: true);
      final jobs = plan['jobs'] as Map;
      expect(jobs['analyze'], isTrue, reason: path);
      expect(jobs['test-linux-coverage'], isTrue, reason: path);
      expect(jobs['test-web'], isFalse, reason: path);
      expect(plan['macos-native'], isFalse, reason: path);
      expect(plan['windows-native'], isFalse, reason: path);
    }
  });

  test(
    'PRs into main leave library-only macOS checks to Main macOS CI',
    () async {
      bool hostsMacos(Map<String, dynamic> plan) =>
          plan['studio-macos'] == true ||
          (plan['companions'] as List).isNotEmpty ||
          plan['apple-cache'] == true ||
          plan['macos-validation-memory'] == true;

      final core = await selected(
        ['lib/src/core/engine/engine.dart'],
        pullRequest: true,
        deferMacos: true,
      );
      expect(core['macos-native'], isTrue);
      expect(hostsMacos(core), isFalse);
      expect(core['windows-native'], isTrue);
      expect(core['jobs']['test-linux-coverage'], isTrue);

      final native = await selected(
        ['lib/src/backends/llama_cpp/llama_cpp_service.dart'],
        pullRequest: true,
        deferMacos: true,
      );
      expect(native['macos-native'], isTrue);
      expect(hostsMacos(native), isFalse);

      for (final path in [
        'lib/src/hook/native_release_pins.dart',
        'hook/build.dart',
        'pubspec.yaml',
        '.github/workflows/ci.yml',
        'tool/ci/select_jobs.py',
        'new/unknown.file',
      ]) {
        final plan = await selected(
          [path],
          pullRequest: true,
          deferMacos: true,
        );
        expect(plan['macos-native'], isTrue, reason: path);
        expect(hostsMacos(plan), isTrue, reason: path);
      }
      final docs = await selected(
        ['website/docs/guides/models.md'],
        pullRequest: true,
        deferMacos: true,
      );
      expect(docs['macos-native'], isFalse);
      expect(hostsMacos(docs), isFalse);

      final release = await selected([
        'lib/src/core/engine/engine.dart',
      ], pullRequest: true);
      expect(release['macos-native'], isTrue);
      expect(hostsMacos(release), isTrue);
    },
  );

  for (final workflow in ['ci', 'validation_bundles']) {
    test('main push fallback omits macOS checks in $workflow', () async {
      final steps = readWorkflow(workflow)['jobs']['changes']['steps'] as List;
      final selector = steps.singleWhere((step) => step['id'] == 'select');
      final command = (selector['run'] as String).split(' ');
      expect(command.first, 'python3');
      final scratch = Directory.systemTemp.createTempSync('main-ci-selection-');
      addTearDown(() => scratch.deleteSync(recursive: true));
      final event = File('${scratch.path}/event.json')..writeAsStringSync('{}');
      final output = File('${scratch.path}/github-output');
      final head = await Process.run('git', ['rev-parse', 'HEAD']);
      expect(head.exitCode, 0, reason: '${head.stderr}');
      final selected = await Process.run(
        Platform.isWindows ? 'python' : 'python3',
        command.skip(1).toList(),
        environment: {
          'GITHUB_EVENT_NAME': 'push',
          'GITHUB_REF': 'refs/heads/main',
          'GITHUB_SHA': (head.stdout as String).trim(),
          'GITHUB_RUN_ID': 'offline-fixture',
          'GITHUB_EVENT_PATH': event.path,
          'GITHUB_OUTPUT': output.path,
        },
      );
      expect(selected.exitCode, 0, reason: '${selected.stderr}');
      final plan = jsonDecode(selected.stdout as String) as Map;
      expect(plan['desktops'], ['ubuntu-24.04', 'windows-2022']);
      expect((plan['test-other-os-matrix'] as List).map((row) => row['lane']), [
        'windows-tooling',
        'windows-runtime',
      ]);
      expect(
        output.readAsLinesSync(),
        containsAll([
          'studio-macos=false',
          'companion-job=false',
          'apple-cache=false',
          'macos-validation-memory=false',
          'web-chat-contract=true',
        ]),
      );
    });
  }

  test('Linux VM tests check out full tag history', () {
    final steps = readWorkflow('ci')['jobs']['test-linux-vm']['steps'] as List;
    final checkout = steps.singleWhere(
      (step) => '${step['uses']}'.startsWith('actions/checkout@'),
    );
    expect(checkout['with']?['fetch-depth'], 0);
  });

  test('validation consumer resolves dependencies only in the chat app', () {
    final steps =
        readWorkflow('ci')['jobs']['validation-integration']['steps'] as List;
    final resolution = steps.where(
      (step) => '${step['run']}'.contains('pub get'),
    );
    expect(resolution, [
      {'run': 'flutter pub get', 'working-directory': 'example/chat_app'},
    ]);
  });

  test('selection uses complete checkout and safe event metadata boundary', () {
    for (final name in ['ci', 'validation_bundles']) {
      final job = readWorkflow(name)['jobs']['changes'];
      final checkout = (job['steps'] as List).first;
      expect(checkout['with']['fetch-depth'], 0);
      expect(checkout['with']['persist-credentials'], isFalse);
      final select = (job['steps'] as List).singleWhere(
        (step) => step['id'] == 'select',
      );
      expect(select['run'], 'python3 tool/ci/select_jobs.py select');
      expect(select['run'], isNot(contains('github.event')));
    }
  });

  test(
    'pinned tooling docs and chat-app VM tests select their gates',
    () async {
      Future<Set<String>> enabled(String path) async {
        final jobs = (await selected([path]))['jobs'] as Map;
        return {
          for (final entry in jobs.entries)
            if (entry.value == true) entry.key as String,
        };
      }

      for (final path in [
        'AGENTS.md',
        'CONTRIBUTING.md',
        'doc/testing_matrix.md',
        'README.md',
        'website/docs/guides/embeddings.md',
        'packages/llamadart_stable_diffusion_flutter/README.md',
        'example/chat_app/README.md',
      ]) {
        expect(await enabled(path), {
          'docs-check',
          'docs-versions',
          'markdown-tests',
        }, reason: path);
      }
      expect(
        await enabled('example/chat_app/test_vm/chat_settings_test.dart'),
        {'analyze', 'web-chat-contract', 'test-linux-coverage'},
      );
    },
  );

  test('pub.dev screenshots select root static checks only', () async {
    final jobs =
        (await selected(['screenshots/chat-phone.webp']))['jobs'] as Map;
    expect(
      {
        for (final entry in jobs.entries)
          if (entry.value == true) entry.key as String,
      },
      {'analyze', 'markdown-tests'},
    );
  });

  test('release tools and bridge fetcher select their CI consumers', () async {
    const vm = {'analyze', 'test-linux-coverage'};
    const host = {...vm, 'test-other-os'};
    const bridge = {
      ...host,
      'test-web',
      'web-chat-contract',
      'example-packages',
    };
    for (final (path, jobs, macos, windows) in [
      ('tool/release/collect_pr_changelog.dart', vm, false, false),
      ('tool/release/verify_release_candidate.sh', host, true, false),
      ('tool/release/companion_package_contents.dart', host, true, true),
      ('scripts/fetch_webgpu_bridge_assets.sh', bridge, true, true),
    ]) {
      final plan = await selected([path]);
      expect(
        (plan['jobs'] as Map).entries
            .where((entry) => entry.value == true)
            .map((entry) => entry.key),
        unorderedEquals(jobs),
        reason: path,
      );
      expect(plan['macos-native'], macos, reason: path);
      expect(plan['windows-native'], windows, reason: path);
    }
  });

  test(
    'Markdown reader helper changes select the guard without full coverage',
    () async {
      for (final path in [
        'tool/docs/build_site.sh',
        'tool/docs/new_reader.dart',
        'website/tool/finalize_site.dart',
      ]) {
        final jobs = (await selected([path]))['jobs'] as Map;
        expect(jobs['markdown-tests'], isTrue, reason: path);
        for (final job in [
          'test-linux-coverage',
          'test-web',
          'test-other-os',
        ]) {
          expect(jobs[job], isFalse, reason: '$path: $job');
        }
      }
    },
  );

  test(
    'capability registry changes select an unconditional inventory gate',
    () async {
      final jobs = readWorkflow('ci')['jobs'] as Map;
      for (final path in [
        'packages/llamadart_validation/assets/capability_coverage.json',
        'packages/llamadart_validation/lib/src/case_catalog.dart',
        'lib/src/core/engine/engine.dart',
      ]) {
        expect(
          (await selected([path]))['jobs']['analyze'],
          isTrue,
          reason: path,
        );
      }
      final gate =
          (jobs['analyze']['steps'] as List).singleWhere(
                (step) =>
                    step['name'] ==
                    'Verify public capability validation coverage',
              )
              as Map;
      expect(
        gate['run'],
        'dart test -p vm test/unit/tooling/validation_coverage_test.dart',
      );
      expect(gate.containsKey('if'), isFalse);
      expect(gate.containsKey('continue-on-error'), isFalse);
      final archive =
          (jobs['analyze']['steps'] as List).singleWhere(
                (step) => step['name'] == 'Pub Publish Dry Run',
              )
              as Map;
      expect(archive['run'], 'dart tool/release/check_core_archive.dart');
      expect(archive.containsKey('if'), isFalse);
      expect(archive.containsKey('continue-on-error'), isFalse);
    },
  );

  test('only the bundled S24 fixture selects Web Chat Contract', () async {
    const fixtures = 'packages/llamadart_validation/assets/fixtures/s24';
    final bundled = await selected(['$fixtures/chat-litert-gpu-legacy.json']);
    final unbundled = await selected(['$fixtures/other.json']);

    expect(bundled['jobs']['web-chat-contract'], isTrue);
    expect(unbundled['jobs']['web-chat-contract'], isFalse);
  });

  test(
    'isolated validation keeps root and Flutter consumer assertions',
    () async {
      final jobs = readWorkflow('ci')['jobs'];
      // The Linux VM shards run every root suite, whichever validation or
      // chat app file it imports, copies or reads.
      for (final path in [
        'packages/llamadart_validation/lib/src/runner.dart',
        'packages/llamadart_validation/test/validation_test.dart',
        'tool/testing/validation/remote.dart',
        'example/chat_app/lib/models/downloadable_model.dart',
      ]) {
        final plan = await selected([path]);
        expect(plan['jobs']['test-linux-coverage'], isTrue, reason: path);
        expect(
          plan['jobs']['web-chat-contract'] !=
              plan['jobs']['validation-integration'],
          isTrue,
          reason: '$path: one job runs the Flutter consumer tests',
        );
      }
      final runs = (jobs['validation-integration']['steps'] as List)
          .where((step) => step['run'] != null)
          .map((step) => step['run'] as String)
          .join('\n');
      expect(runs, contains('validation_controller_test.dart'));
      expect(runs, contains('validation_app_test.dart'));
      expect(runs, isNot(contains('validation_remote_test.dart')));
    },
  );

  test(
    'full graph substitution executes both root and all Flutter consumers',
    () async {
      final jobs = readWorkflow('ci')['jobs'];
      final appSteps = (jobs['web-chat-contract']['steps'] as List).where(
        (s) => s['working-directory'] == 'example/chat_app',
      );
      expect(
        appSteps.any(
          (s) => (s['run'] as String? ?? '')
              .split('\n')
              .contains('flutter test test test_vm'),
        ),
        isTrue,
      );
      final mixed = await selected([
        'packages/llamadart_validation/test/validation_test.dart',
        'test/unit/tooling/validation_remote_test.dart',
      ]);
      expect(mixed['jobs']['validation-integration'], isTrue);
      final integrationFlutter =
          (jobs['validation-integration']['steps'] as List).singleWhere(
            (s) => '${s['run']}'.contains('validation_controller_test.dart'),
          );
      expect(integrationFlutter.containsKey('if'), isFalse);
    },
  );

  test('Example Package Tests run every other example package', () {
    final job = readWorkflow('ci')['jobs']['example-packages'] as Map;
    final steps = job['steps'] as List;
    expect(job.containsKey('continue-on-error'), isFalse);
    for (final step in steps.cast<Map>()) {
      expect(step.containsKey('continue-on-error'), isFalse, reason: '$step');
    }
    final tested = <String, List<Map>>{};
    for (final step in steps.cast<Map>()) {
      if (step['working-directory'] case final String dir) {
        tested.putIfAbsent(dir, () => []).add(step);
      }
    }
    final packages = Directory('example')
        .listSync()
        .whereType<Directory>()
        .map((dir) => dir.path.replaceAll(r'\', '/'))
        .where((dir) => File('$dir/pubspec.yaml').existsSync())
        .where((dir) => Directory('$dir/test').existsSync())
        .toSet();
    expect(packages, contains('example/chat_app'));
    expect(tested.keys.toSet(), packages.difference({'example/chat_app'}));
    for (final MapEntry(key: dir, value: packageSteps) in tested.entries) {
      final pubspec = File('$dir/pubspec.yaml').readAsStringSync();
      final runner =
          pubspec.contains(RegExp(r'^\s+sdk: flutter$', multiLine: true))
          ? 'flutter'
          : 'dart';
      final vm = packageSteps.singleWhere(
        (step) => step['name'] == 'Test ${dir.split('/').last}',
      );
      expect(vm['if'], r'${{ !cancelled() }}', reason: dir);
      expect('${vm['run']}'.trim().split('\n'), [
        'flutter pub get',
        'TMPDIR="\$(mktemp -d)" $runner test --exclude-tags local-only',
      ], reason: dir);
    }
  });

  test('DartPad GGUF source selects only static and example guards', () async {
    final plan = await selected(['example/dartpad_gguf/lib/main.dart']);
    final jobs = plan['jobs'] as Map;
    expect(
      {
        for (final entry in jobs.entries)
          if (entry.value == true) entry.key,
      },
      {'analyze', 'example-packages', 'markdown-tests'},
    );
    expect(plan['desktops'], isEmpty);
    expect(plan['apps'], isEmpty);
  });

  test('Analyze runs both root DartPad GGUF readers', () {
    final analyze = readWorkflow('ci')['jobs']['analyze'] as Map;
    final gate =
        (analyze['steps'] as List).singleWhere(
              (step) =>
                  step['name'] ==
                  'Verify example public entrypoints and DartPad imports',
            )
            as Map;
    expect(
      gate['run'],
      'dart test -p vm '
      'test/unit/public_entrypoints_test.dart '
      'test/unit/tooling/dartpad_examples_imports_test.dart',
    );
    expect(gate.containsKey('if'), isFalse);
    expect(gate.containsKey('continue-on-error'), isFalse);
  });

  test('Example Package Tests require supervised DartPad GGUF Chrome tests', () {
    final job = readWorkflow('ci')['jobs']['example-packages'] as Map;
    final steps = job['steps'] as List;
    final chrome =
        steps.singleWhere(
              (step) => step['name'] == 'Test dartpad_gguf (Chrome)',
            )
            as Map;
    expect(chrome['working-directory'], 'example/dartpad_gguf');
    expect(chrome['if'], r'${{ !cancelled() }}');
    expect(chrome.containsKey('continue-on-error'), isFalse);
    expect(
      chrome['run'],
      allOf(
        startsWith('python3 ../../tool/ci/supervise_chrome_test.py '),
        contains(
          r'--reporter-file "$RUNNER_TEMP/dartpad-gguf-chrome/reporter.jsonl"',
        ),
        contains(
          '--timeout-seconds 600 -- flutter test --platform chrome --no-pub',
        ),
        contains(
          r'--file-reporter "json:$RUNNER_TEMP/dartpad-gguf-chrome/reporter.jsonl"',
        ),
        endsWith('--exclude-tags local-only'),
      ),
    );
    final upload = steps.singleWhere(
      (step) => step['name'] == 'Upload dartpad_gguf Chrome diagnostics',
    );
    expect(upload['if'], 'always()');
    expect(upload['uses'], startsWith('actions/upload-artifact@'));
    expect(upload['with'], {
      'name': 'dartpad-gguf-chrome-diagnostics',
      'path': r'${{ runner.temp }}/dartpad-gguf-chrome',
      'if-no-files-found': 'ignore',
      'retention-days': 7,
    });
  });

  test('Analyze installs the WebP tools before Pana scores screenshots', () {
    final steps = readWorkflow('ci')['jobs']['analyze']['steps'] as List;
    final names = [for (final step in steps) (step as Map)['name']];
    final install = names.indexOf('Install WebP tools for Pana screenshots');
    expect(install, isNonNegative);
    expect(install, lessThan(names.indexOf('Install Pana')));
    expect(install, lessThan(names.indexOf('Check Pana Score')));
    final run = (steps[install] as Map)['run'] as String;
    expect(run, contains('apt-get install -y --no-install-recommends webp'));
    for (final tool in ['webpinfo', 'cwebp', 'dwebp', 'gif2webp', 'webpmux']) {
      expect(run, contains(tool));
    }
  });

  test('Web Chat Contract installs no system packages', () {
    final steps =
        readWorkflow('ci')['jobs']['web-chat-contract']['steps'] as List;
    for (final step in steps) {
      expect(_installsSystemPackages(step as Map), isFalse, reason: '$step');
    }
  });

  test('the system-package check catches apt, dpkg and apt actions', () {
    for (final step in <Map>[
      {'run': 'sudo apt-get install -y libfoo'},
      {'run': 'sudo apt install libfoo'},
      {'run': 'sudo apt -y install libfoo'},
      {'run': 'sudo dpkg -i foo.deb'},
      {'run': 'npx playwright install --with-deps chromium'},
      {'run': 'npx playwright install-deps'},
      {'uses': 'awalsh128/cache-apt-pkgs-action@v1'},
      {'uses': 'ConorMacBride/install-linux-deps@v1'},
      {
        'uses': 'ConorMacBride/install-package@v1',
        'with': {'apt': 'libfoo'},
      },
      {
        'uses': 'some/setup@v1',
        'with': {'pre-script': 'sudo apt-get update'},
      },
    ]) {
      expect(_installsSystemPackages(step), isTrue, reason: '$step');
    }
    final root = Directory.systemTemp.createTempSync('apt_action_');
    addTearDown(() => root.deleteSync(recursive: true));
    Directory('${root.path}/local').createSync();
    File('${root.path}/local/action.yml').writeAsStringSync('''
runs:
  using: composite
  steps:
    - run: echo ok
    - run: sudo apt-get install -y libfoo
      shell: bash
''');
    expect(
      _installsSystemPackages({'uses': './local'}, root: root.path),
      isTrue,
    );
    for (final step in <Map>[
      {'run': 'npx playwright install chromium'},
      {'uses': 'actions/checkout@v7'},
      {'uses': 'subosito/flutter-action@v2'},
      {'uses': 'actions/setup-captain@v1'},
      {
        'uses': 'actions/checkout@v7',
        'with': {'path': 'notes'},
      },
      {'uses': './.github/actions/companion-package'},
    ]) {
      expect(_installsSystemPackages(step), isFalse, reason: '$step');
    }
  });

  test('Web Chat Contract opts the chat app out of stable_diffusion', () {
    final steps =
        readWorkflow('ci')['jobs']['web-chat-contract']['steps'] as List;
    int indexOfRun(Pattern needle) =>
        steps.indexWhere((s) => '${s['run']}'.contains(needle));
    final optOut = indexOfRun('llamadart_native_runtimes');
    final install = indexOfRun('flutter pub get');
    final tests = indexOfRun('flutter test test test_vm');
    final restore = indexOfRun('git checkout -- example/chat_app/pubspec.yaml');
    final build = indexOfRun('scripts/build_chat_app_web.sh');
    expect(optOut, isNonNegative);
    expect(optOut, lessThan(install));
    expect(install, lessThan(tests));
    expect(tests, lessThan(restore));
    expect(restore, lessThan(build));

    final lines = '${steps[optOut]['run']}'
        .split('\n')
        .map((l) => l.trim())
        .toList();
    expect(
      lines,
      contains(
        r"sed -i 's/^\( *llamadart_native_runtimes:\) all$/\1 both/' "
        'pubspec.yaml',
      ),
    );
    expect(
      lines,
      contains(r"grep -q '^ *llamadart_native_runtimes: both$' pubspec.yaml"),
    );
    expect(steps[optOut]['shell'], isNull);
    expect(steps[optOut]['continue-on-error'], isNull);
  });

  test('Linux VM shards allow 45 minutes for coverage and 30 otherwise', () {
    final job = readWorkflow('ci')['jobs']['test-linux-vm'] as Map;
    expect(
      job['timeout-minutes'],
      r"${{ needs.changes.outputs.coverage == 'true' && 45 || 30 }}",
    );
  });

  test(
    'runtime lanes retain full OS tests, model smoke, and coverage threshold',
    () {
      final jobs = readWorkflow('ci')['jobs'];
      final nativeSteps = jobs['test-other-os']['steps'] as List;
      expect(
        nativeSteps.any(
          (s) =>
              s['run'] ==
              'dart test -p vm -j 1 --exclude-tags local-only '
                  '--file-reporter=json:.dart_tool/test_events.jsonl '
                  r'${{ steps.shard.outputs.files }}',
        ),
        isTrue,
      );
      expect(
        (jobs['companion-packages']['steps'] as List).any(
          (s) => '${s['run']}'.contains(
            '--run-skipped test/integration/apple_companion_flutter_cache_test.dart',
          ),
        ),
        isTrue,
      );
      final shardSteps = jobs['test-linux-vm']['steps'] as List;
      final shardRuns = shardSteps.map((s) => '${s['run']}').toList();
      expect(shardRuns, contains(linuxVmRun));
      expect(
        jobs['changes']['outputs']['coverage'],
        r'${{ steps.select.outputs.coverage }}',
      );
      // Node-backed tooling fixtures bound each harness run; the runner's
      // cold first `node` start must happen before them.
      final loadNode = shardSteps.indexWhere(
        (s) => '${s['run']}'.contains('node -e '),
      );
      expect(loadNode, greaterThanOrEqualTo(0));
      expect(
        shardSteps[loadNode]['if'],
        'contains(steps.shard.outputs.files, '
        "'test/unit/tooling/playwright_chat_app_real_model_smoke_test.dart')",
      );
      expect(
        File(
          'test/unit/tooling/playwright_chat_app_real_model_smoke_test.dart',
        ).readAsStringSync(),
        contains("'node'"),
      );
      expect(
        loadNode,
        greaterThan(shardSteps.indexWhere((s) => s['id'] == 'shard')),
      );
      expect(
        loadNode,
        lessThan(
          shardRuns.indexWhere((run) => run.startsWith('dart test -p vm')),
        ),
      );
      final upload =
          shardSteps.singleWhere((s) => s['name'] == 'Upload raw coverage')
              as Map;
      expect('${upload['uses']}', startsWith('actions/upload-artifact@'));
      expect(upload['with'], {
        'name': r'linux-vm-coverage-${{ matrix.shard }}',
        'path': 'coverage/',
        'if-no-files-found': 'error',
        'retention-days': 1,
        'overwrite': true,
      });
      expect(upload['if'], "needs.changes.outputs.coverage == 'true'");

      final coverageSteps = jobs['test-linux-coverage']['steps'] as List;
      int index(bool Function(Map step) test) =>
          coverageSteps.indexWhere((s) => test(s as Map));
      final download = index(
        (s) => '${s['uses']}'.startsWith('actions/download-artifact@'),
      );
      expect(download, greaterThanOrEqualTo(0));
      expect(coverageSteps[download]['with'], {
        'pattern': 'linux-vm-coverage-*',
        'merge-multiple': true,
        'path': 'coverage/',
      });
      final format = index(
        (s) => '${s['run']}'.contains(
          'dart run tool/testing/format_lcov.dart --lcov '
          '--in=coverage/test --out=coverage/lcov.info --report-on=lib '
          '--check-ignore',
        ),
      );
      expect(format, greaterThan(download));
      expect(
        coverageSteps[format]['run'],
        contains(
          'dart run tool/testing/check_lcov_threshold.dart '
          'coverage/lcov.info 70',
        ),
      );
      // A failed post-merge gate names itself on the run and its summary.
      final report = index((s) => s['if'] == 'failure()');
      expect(report, greaterThan(format));
      expect(
        coverageSteps[report]['run'],
        allOf(contains('::error title='), contains(r'$GITHUB_STEP_SUMMARY')),
      );
      final codecov = index(
        (s) => '${s['uses']}'.startsWith('codecov/codecov-action@'),
      );
      expect(codecov, greaterThan(format));
      expect(coverageSteps[codecov]['with']['files'], 'coverage/lcov.info');
      for (final steps in [shardSteps, coverageSteps]) {
        expect(
          steps.any(
            (s) => '${s['run']}'.contains('pub global activate coverage'),
          ),
          isFalse,
        );
      }
      expect(
        coverageSteps.any((s) => '${s['run']}'.contains('dart test')),
        isFalse,
      );
    },
  );

  group('test lane shards', () {
    Map<String, dynamic> jobs() =>
        readWorkflow('ci')['jobs'] as Map<String, dynamic>;

    /// Each lane's matrix legs as (shard, shards) and the run step that
    /// selects its files.
    Map<String, ({List<(int, int)> legs, String select})> lanes() {
      final all = jobs();
      String selectOf(String job) =>
          '${(all[job]['steps'] as List).cast<Map>().singleWhere((s) => s['id'] == 'shard')['run']}';
      List<(int, int)> uniform(String job) {
        final shards = (all[job]['strategy']['matrix']['shard'] as List)
            .cast<int>();
        return [for (final shard in shards) (shard, shards.length)];
      }

      expect(
        all['test-other-os']['strategy']['matrix']['include'],
        r'${{ fromJSON(needs.changes.outputs.test-other-os-matrix) }}',
      );
      final selectResult =
          Process.runSync(Platform.isWindows ? 'python' : 'python3', [
            '-c',
            'import json,runpy; m=runpy.run_path("tool/ci/select_jobs.py"); '
                'print(json.dumps(m["select"](["lib/llamadart.dart"])))',
          ]);
      expect(selectResult.exitCode, 0, reason: '${selectResult.stderr}');
      final native =
          ((jsonDecode(selectResult.stdout as String)
                      as Map<String, dynamic>)['test-other-os-matrix']
                  as List)
              .cast<Map>();
      for (final leg in native) {
        expect(
          leg['os'],
          '${leg['lane']}' == 'macos' ? 'macos-latest' : 'windows-latest',
        );
      }
      return {
        'linux-vm': (
          legs: uniform('test-linux-vm'),
          select: selectOf('test-linux-vm'),
        ),
        'markdown-free': (
          legs: uniform('markdown-free-tests'),
          select: selectOf('markdown-free-tests'),
        ),
        'chrome': (legs: uniform('test-web'), select: selectOf('test-web')),
        for (final lane in ['macos', 'windows-tooling', 'windows-runtime'])
          lane: (
            legs: [
              for (final leg in native)
                if (leg['lane'] == lane)
                  (leg['shard'] as int, leg['shards'] as int),
            ],
            select: selectOf('test-other-os'),
          ),
      };
    }

    test('every lane runs shards 1..n of one count through the selector', () {
      final all = lanes();
      expect(all.keys, unorderedEquals(testShardLanes.keys));
      for (final MapEntry(key: lane, value: (:legs, :select)) in all.entries) {
        expect(legs, isNotEmpty, reason: lane);
        final count = legs.first.$2;
        expect(legs, [
          for (var shard = 1; shard <= count; shard++) (shard, count),
        ], reason: lane);
        expect(
          select,
          anyOf(
            'dart tool/ci/test_shards.dart $lane '
                r'${{ matrix.shard }} ${{ strategy.job-total }}',
            'dart tool/ci/test_shards.dart '
                r'${{ matrix.lane }} ${{ matrix.shard }} ${{ matrix.shards }}',
          ),
          reason: lane,
        );
      }
      for (final job in [
        'test-linux-vm',
        'markdown-free-tests',
        'test-web',
        'test-other-os',
      ]) {
        expect(jobs()[job]['strategy']['fail-fast'], isFalse, reason: job);
      }
      // test-other-os is the only job that mixes lanes, so only it may take
      // the lane and count from the matrix rather than from the job total.
      expect((jobs()['test-other-os']['strategy']['matrix'] as Map).keys, [
        'include',
      ]);
      expect(
        jobs()['test-other-os']['name'],
        r'Test Native (${{ matrix.lane }}, ${{ matrix.shard }}/${{ matrix.shards }})',
      );
    });

    test('reduced host matrix keeps every host suite exactly once', () {
      final all = lanes();
      final files = rootTestFiles();
      final weights = readWeights();
      for (final (lane, count) in [
        ('macos', 2),
        ('windows-tooling', 1),
        ('windows-runtime', 1),
      ]) {
        expect(all[lane]!.legs, [
          for (var shard = 1; shard <= count; shard++) (shard, count),
        ], reason: lane);
        final hostFiles = laneFiles(lane, files);
        final shards = partitionTests(
          hostFiles,
          weights[testShardLanes[lane]]!,
          count,
        );
        expect(shards, everyElement(isNotEmpty), reason: lane);
        expect(
          shards.expand((shard) => shard),
          unorderedEquals(hostFiles),
          reason: lane,
        );
      }
    });

    test('the selector enumerates every root test file', () {
      final listed = Directory('test')
          .listSync(recursive: true)
          .whereType<File>()
          .map((file) => file.path.replaceAll(r'\', '/'))
          .where((path) => path.endsWith('_test.dart'))
          .toSet();
      expect(listed, isNotEmpty);
      expect(rootTestFiles().toSet(), listed);
    });

    test('each run step tests exactly its shard and timing names are unique', () {
      final all = jobs();
      for (final (job, run) in [
        ('test-linux-vm', linuxVmRun),
        (
          'test-web',
          'dart test -p chrome --exclude-tags local-only '
              '--file-reporter=json:.dart_tool/test_events.jsonl '
              r'${{ steps.shard.outputs.files }}',
        ),
        (
          'test-other-os',
          'dart test -p vm -j 1 --exclude-tags local-only '
              '--file-reporter=json:.dart_tool/test_events.jsonl '
              r'${{ steps.shard.outputs.files }}',
        ),
      ]) {
        final steps = (all[job]['steps'] as List).cast<Map>();
        final select = steps.indexWhere((s) => s['id'] == 'shard');
        final tests = steps.indexWhere((s) => s['run'] == run);
        expect(select, greaterThanOrEqualTo(0), reason: job);
        expect(tests, greaterThan(select), reason: job);
        expect(
          steps.where((s) => '${s['run']}'.contains('dart test -p ')),
          hasLength(1),
          reason: job,
        );
        // Two legs sharing an artifact name would fail the second upload.
        expect(
          steps.singleWhere(
            (s) => s['name'] == 'Upload test timing',
          )['with']['name'],
          job == 'test-other-os'
              ? r'test-timing-${{ matrix.lane }}-${{ matrix.shard }}-${{ github.run_attempt }}'
              : 'test-timing-${job == 'test-web' ? 'chrome' : 'linux-vm'}-'
                    r'${{ matrix.shard }}-${{ github.run_attempt }}',
          reason: job,
        );
      }
    });
  });

  test('VM test lanes run against a temp directory guarded by a LiteRT-LM '
      'cache canary', () {
    final jobs = readWorkflow('ci')['jobs'];
    for (final job in [
      'test-linux-vm',
      'test-other-os',
      'markdown-tests',
      'markdown-free-tests',
    ]) {
      final steps = jobs[job]['steps'] as List;
      int index(String run) => steps.indexWhere((s) => s['run'] == run);
      final seed = index('bash tool/ci/litert_lm_temp_canary.sh seed');
      bool runsVmTests(dynamic step) =>
          '${step['run']}'.contains('dart test -p vm -j 1 ');
      final firstTest = steps.indexWhere(runsVmTests);
      final lastTest = steps.lastIndexWhere(runsVmTests);
      final check = index('bash tool/ci/litert_lm_temp_canary.sh check');
      expect(seed, greaterThanOrEqualTo(0), reason: job);
      expect(firstTest, greaterThan(seed), reason: job);
      expect(check, greaterThan(lastTest), reason: job);
      final seedStep = steps[seed] as Map;
      expect(seedStep['id'], 'litert_canary_seed', reason: job);
      expect(seedStep.containsKey('if'), isFalse, reason: job);
      expect(seedStep.containsKey('continue-on-error'), isFalse, reason: job);
      expect(
        steps[check]['if'],
        r"${{ !cancelled() && steps.litert_canary_seed.outcome == 'success' }}",
        reason: job,
      );
    }
  });

  test('the coverage formatter version is pinned exactly in pubspec.yaml', () {
    final pubspec =
        loadYaml(File('pubspec.yaml').readAsStringSync()) as YamlMap;
    final constraint =
        (pubspec['dev_dependencies'] as YamlMap)['coverage'] as String;

    expect(constraint, _pinnedCoverageVersion);
  });

  test('the resolved coverage version matches the pin', () {
    final lock = File('pubspec.lock');
    if (!lock.existsSync()) {
      markTestSkipped('pubspec.lock is gitignored; run `dart pub get` first.');
      return;
    }
    final packages =
        (loadYaml(lock.readAsStringSync()) as YamlMap)['packages'] as YamlMap;
    final resolved = (packages['coverage'] as YamlMap)['version'] as String;

    expect(
      resolved,
      _pinnedCoverageVersion,
      reason:
          'coverage resolved to $resolved, not the pinned '
          '$_pinnedCoverageVersion the LCOV formatter was verified against.',
    );
  });
}

/// `coverage` version `pubspec.yaml` pins and the LCOV formatter was verified
/// against.
const _pinnedCoverageVersion = '1.16.2';

final _systemPackageCommand = RegExp(
  r'\bapt(-get)?\b|\bdpkg\b|install-deps|--with-deps',
);
final _systemPackageAction = RegExp(
  r'(^|[/@_-])(apt|apt-get|dpkg)([/@_-]|$)|install-.*deps',
);

/// Whether [step] installs system packages through a command, an action name,
/// an `apt`-style `with:` input or a local composite action.
bool _installsSystemPackages(Map step, {String root = '.'}) {
  if (_systemPackageCommand.hasMatch('${step['run']}')) return true;
  final uses = '${step['uses'] ?? ''}';
  if (_systemPackageAction.hasMatch(uses)) return true;
  final inputs = step['with'];
  if (inputs is Map) {
    for (final entry in inputs.entries) {
      if (_systemPackageAction.hasMatch('${entry.key}') ||
          _systemPackageCommand.hasMatch('${entry.value}')) {
        return true;
      }
    }
  }
  if (uses.startsWith('./')) {
    final action = File('$root/$uses/action.yml');
    if (!action.existsSync()) return false;
    final steps =
        (loadYaml(action.readAsStringSync()) as Map)['runs']?['steps'];
    return steps is List &&
        steps.any(
          (nested) => _installsSystemPackages(nested as Map, root: root),
        );
  }
  return false;
}
