@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';
import 'package:yaml/yaml.dart';

import '../../../tool/testing/run_local_e2e.dart';
import '../../../tool/testing/test_matrix.dart';

void main() {
  test('state bytes matrix row points at the Chromium reload scenario', () {
    final row = testMatrixRows.singleWhere(
      (row) => row.id == 'web-state-bytes-reload',
    );
    expect(row.command, contains('--scenario web-state-bytes-reload'));
    expect(row.command, contains('--model-path <stories15M.gguf>'));
  });

  test('RPC smoke has a targeted local-only matrix row', () {
    final row = testMatrixRows.singleWhere(
      (row) => row.id == 'rpc-offload-smoke',
    );
    expect(row.tier, 'targeted');
    expect(row.mode, contains('local-only'));
    expect(row.command, contains('--scenario rpc-offload-smoke'));
  });

  test('whole-file ASR matrix routes the locked Nemotron pair to Metal', () {
    final row = testMatrixRows.singleWhere(
      (row) => row.id == 'validation-whole-file-asr',
    );
    expect(
      row.command,
      contains(
        '--scenario validation-speech-nemotron-omni-stt '
        '--model-path <model.gguf> --mmproj-path <mmproj.gguf> --backend metal',
      ),
    );
  });

  final pythonExecutable = Platform.pathSeparator == r'\'
      ? 'python'
      : 'python3';

  test(
    'embedding sweep matrix command reaches sweep option validation',
    () async {
      final row = testMatrixRows.singleWhere(
        (item) => item.id == 'native-embedding-sweep',
      );
      final arguments = row.command
          .split(' ')
          .skip(1)
          .map((arg) => arg == '<model.gguf>' ? 'unused.gguf' : arg)
          .toList();
      expect(
        arguments,
        contains('tool/testing/native_embedding_benchmark.dart'),
      );

      final result = await Process.run(Platform.resolvedExecutable, [
        ...arguments,
        '--max-seq-values',
        '1,0',
      ]);
      expect(result.exitCode, 64, reason: '${result.stdout}\n${result.stderr}');
      expect(
        result.stderr,
        contains('--max-seq-values must contain positive integers'),
      );
    },
  );

  test('embedding sweep runner uses the consolidated benchmark', () async {
    final result = await runLocalE2e(
      [
        '--scenario',
        'native-embedding-sweep',
        '--model-path',
        '/local/model.gguf',
        '--dry-run',
      ],
      projectRoot: '/repo',
      displayShell: LocalE2eDisplayShell.posix,
    );
    expect(result.exitCode, 0, reason: result.stderr);
    expect(
      result.stdout,
      contains(
        'native_embedding_benchmark.dart --model /local/model.gguf --max-seq-sweep',
      ),
    );
    expect(
      result.stdout,
      contains('--csv-out /repo/build/embedding_speedup_sweep.csv'),
    );
  });

  test('OpenVINO NPU row renders the three process controls', () async {
    final row = testMatrixRows.singleWhere(
      (item) => item.id == 'openvino-npu-smoke',
    );
    expect(row.command, contains('--scenario openvino-npu-smoke'));
    final dryRun = await runLocalE2e(['--scenario', row.id, '--dry-run']);
    expect(dryRun.exitCode, 0, reason: dryRun.stderr);
    expect(dryRun.stdout, contains('Linux x64'));
    expect(dryRun.stdout, contains('LLAMADART_OPENVINO_ORACLE'));
    for (final phase in ['invalid-setting', 'cold', 'warm']) {
      expect(dryRun.stdout, contains('OpenVINO NPU $phase control'));
    }
  });

  test('Hexagon device row points to the DDP fixture', () async {
    final row = testMatrixRows.singleWhere(
      (item) => item.id == 'android-llama-cpp-hexagon',
    );
    expect(row.mode, contains('DDP Snapdragon and Tensor control'));
    expect(row.command, contains('--scenario ${row.id} --dry-run'));
    final dryRun = await runLocalE2e(['--scenario', row.id, '--dry-run']);
    expect(dryRun.exitCode, 0, reason: dryRun.stderr);
    expect(dryRun.stdout, contains('android_hexagon_qualification_test.dart'));
  });

  test('every tool or script a row command names exists', () {
    final script = RegExp(
      r'(?<![\w/.-])(?:tool|scripts)/[\w./-]*\w\.(?:dart|py|sh)\b',
    );
    final missing = [
      for (final row in testMatrixRows)
        for (final match in script.allMatches(row.command))
          if (!File(match[0]!).existsSync()) '${row.id}: ${match[0]}',
    ];
    expect(missing, isEmpty);
  });

  test('Studio Gemma 4 TTFT device row previews the release builder', () async {
    final row = testMatrixRows.singleWhere(
      (item) => item.id == 'android-studio-gemma4-ttft',
    );
    expect(row.tier, 'platform');
    expect(row.mode, contains('DDP'));
    expect(row.command, contains('--scenario ${row.id} --dry-run'));
    final dryRun = await runLocalE2e(['--scenario', row.id, '--dry-run']);
    expect(dryRun.exitCode, 0, reason: dryRun.stderr);
    expect(dryRun.stdout, contains('--suite gemma4-ttft'));
  });

  test('documents the native CPU grammar benchmark', () {
    final row = testMatrixRows.singleWhere(
      (row) => row.id == 'gemma4-grammar-sampling',
    );
    expect(row.mode, 'local-only; native CPU');
    expect(
      row.command,
      contains('--scenario ${row.id} --model-path <model.gguf>'),
    );
    expect(row.covers, contains('EOG parity against raw grammar'));
    expect(row.covers, contains('lazy tool calls'));
    final doc = File('doc/testing_matrix.md').readAsStringSync();
    expect(doc, contains('--scenario ${row.id}'));
    expect(doc, contains('LLAMADART_GRAMMAR_BENCH_JSON'));
    expect(doc, contains('LLAMADART_GRAMMAR_BENCH_THINKING=0'));
    expect(doc, contains('LLAMADART_GRAMMAR_BENCH_QWEN3=1'));
  });

  test('documents Gemma 4 MTP smoke with bundled and external drafters', () {
    final row = testMatrixRows.singleWhere(
      (row) => row.id == 'gemma4-mtp-smoke',
    );
    expect(row.command, contains('> --draft-model-path <'));
    expect(row.covers, contains('external drafter'));
    expect(row.useWhen, contains('embedded MTP'));
    expect(row.useWhen, contains('exits nonzero'));
    expect(row.useWhen, contains('llama-cpp-speculative-benchmark'));

    final scenario = buildLocalE2eScenarios().singleWhere(
      (scenario) => scenario.name == row.id,
    );
    expect(scenario.description, contains('external drafter'));
    expect(scenario.description, contains('embedded MTP'));
  });

  test(
    'default consumer AOT matrix selects only its explicit manual scenario',
    () async {
      final row = testMatrixRows.singleWhere(
        (row) => row.id == 'native-default-consumer-aot',
      );
      expect(row.tier, 'platform');
      expect(row.mode, contains('manual local-only'));
      expect(
        row.command,
        'dart run tool/testing/run_local_e2e.dart --scenario native-default-consumer-aot',
      );
      final scenario = buildLocalE2eScenarios().singleWhere(
        (scenario) => scenario.name == row.id,
      );
      expect(scenario.group, LocalE2eScenarioGroup.dartLocalOnly);
      expect(scenario.requiresDevice, isFalse);
      final dryRun = await runLocalE2e(
        ['--scenario', row.id, '--dry-run'],
        projectRoot: '/repo',
        environment: {},
        foregroundStepRun: (_) async {
          fail('manual matrix inspection must not execute qualification');
        },
      );
      expect(dryRun.exitCode, 0);
      expect(
        dryRun.stdout,
        contains('native_default_consumer_qualification/qualify.py'),
      );
      expect(dryRun.stdout, contains('--expected-native-tag'));
      expect(row.useWhen, contains('pipeline-only'));
    },
  );
  group('maintained runtime CI job names', () {
    final ci =
        loadYaml(File('.github/workflows/ci.yml').readAsStringSync()) as Map;
    final smoke =
        loadYaml(
              File('.github/workflows/litert_lm_smoke.yml').readAsStringSync(),
            )
            as Map;

    void expectCurrentJobNames(Map<String, String> commands) {
      final jobs = ci['jobs'] as Map;
      final native = jobs['test-other-os'] as Map;
      expect(
        native['strategy']['matrix']['include'],
        r'${{ fromJSON(needs.changes.outputs.test-other-os-matrix) }}',
      );
      final selectResult = Process.runSync(pythonExecutable, [
        '-c',
        'import json,runpy; m=runpy.run_path("tool/ci/select_jobs.py"); '
            'print(json.dumps(m["select"](["lib/llamadart.dart"])))',
      ]);
      expect(selectResult.exitCode, 0, reason: '${selectResult.stderr}');
      final matrixInclude =
          ((jsonDecode(selectResult.stdout as String)
                      as Map<String, dynamic>)['test-other-os-matrix']
                  as List)
              .cast<Map>();
      // The row names the Windows shards once, with a placeholder shard.
      final windowsNames = {
        for (final entry in matrixInclude)
          if (entry['os'] == 'windows-latest')
            (native['name'] as String)
                .replaceAll(r'${{ matrix.lane }}', entry['lane'] as String)
                .replaceAll(
                  r'${{ matrix.shard }}/${{ matrix.shards }}',
                  '<shard>/<shards>',
                ),
      };
      final smokeJob = smoke['jobs']['native-smoke'] as Map;
      String smokeName(String os) {
        expect(
          (smokeJob['strategy']['matrix']['include'] as List).cast<Map>().any(
            (entry) => entry['os'] == os,
          ),
          isTrue,
        );
        return '${smoke['name']} / ${(smokeJob['name'] as String).replaceAll(r'${{ matrix.os }}', os)}';
      }

      final expected = {
        'linux-x64-ci-runtime': [
          jobs['test-linux-web']['name'],
          jobs['linux-package-checks']['name'],
          smokeName('ubuntu-latest'),
        ],
        'windows-x64-ci-runtime': [
          ...windowsNames,
          smokeName('windows-latest'),
        ],
      };
      for (final entry in expected.entries) {
        expect(
          RegExp(
            '"([^"]+)"',
          ).allMatches(commands[entry.key]!).map((match) => match.group(1)),
          unorderedEquals(entry.value),
          reason: entry.key,
        );
      }
    }

    final commands = {
      for (final row in testMatrixRows)
        if (row.id == 'linux-x64-ci-runtime' ||
            row.id == 'windows-x64-ci-runtime')
          row.id: row.command,
    };
    test('Linux and Windows rows name the actual workflow jobs', () {
      expectCurrentJobNames(commands);
    });
    test('a stale maintained job name is rejected', () {
      for (final id in commands.keys) {
        expect(
          () => expectCurrentJobNames({
            ...commands,
            id: commands[id]!.replaceFirst('"', '"stale '),
          }),
          throwsA(isA<TestFailure>()),
          reason: id,
        );
      }
    });
  });

  test('obsolete qualification rows are absent from the maintained matrix', () {
    final ids = testMatrixRows.map((row) => row.id).toSet();
    expect(
      ids.intersection({
        'android-perfetto-capability',
        'windows-native-override-registry',
        'litert-lm-v1-asr-smoke',
        'litert-lm-v1-service',
        'litert-lm-v1-json-schema',
        'litert-lm-v1-thinking-budget',
        'web-bridge-smoke',
        'webgpu-multimodal-regression',
      }),
      isEmpty,
    );
  });

  for (final route in ['direct', 'service', 'speech']) {
    test(
      'public v1 $route matrix command reaches the strict public runner',
      () async {
        final row = testMatrixRows.singleWhere(
          (row) => row.id == 'litert-lm-v1-public-$route',
        );
        final command = row.command.split(' '),
            index = row.command.split(' ').indexOf('dart');
        final environment = {
          for (final assignment in command.take(index))
            assignment.split('=').first: assignment.contains('SHA256=')
                ? 'a' * 64
                : '/local/qualified-input',
        };
        final result = await runLocalE2e(
          [
            ...command
                .skip(index + 3)
                .map((value) => value.startsWith('<') ? '/local/model' : value),
            '--dry-run',
          ],
          projectRoot: '/repo',
          environment: environment,
        );
        expect(result.exitCode, 0, reason: result.stderr);
        expect(
          result.stdout,
          contains(
            'test/fixtures/litert_lm_v1_public_qualification.dart $route',
          ),
        );
        expect(result.stdout, isNot(contains('--expect-disabled')));
        expect(row.tier, 'high-risk');
      },
    );
  }

  test('local image-set matrix selects the bounded CPU fixture scenario', () {
    final row = testMatrixRows.singleWhere(
      (r) => r.id == 'image-local-checkpoint-sets',
    );
    expect(row.mode, 'local-only');
    expect(row.covers, contains('source-removal'));
    expect(
      buildLocalE2eScenarios()
          .singleWhere((s) => s.name == row.id)
          .requiresDevice,
      isFalse,
    );
  });
  test('the device JSON Schema matrix command dry-runs its scenario', () async {
    final row = testMatrixRows.singleWhere(
      (row) => row.id == 'chat-app-litert-json-schema',
    );
    expect(row.tier, 'high-risk');
    final args = row.command
        .split(' ')
        .skip(3)
        .map(
          (arg) => switch (arg) {
            '<android|ios|macos>' => 'android',
            '<device-path-or-http-url>' => '/data/local/tmp/m.litertlm',
            _ => arg,
          },
        )
        .toList();
    expect(args[args.indexOf('--scenario') + 1], row.id);
    final result = await runLocalE2e(
      [...args, '--dry-run'],
      projectRoot: '/repo',
      displayShell: LocalE2eDisplayShell.posix,
    );
    expect(result.exitCode, 0, reason: result.stderr);
    expect(
      result.stdout,
      contains(
        'integration_test/litert_lm_json_schema_e2e_test.dart -d android',
      ),
    );
  });
  test(
    'native JSON Schema matrix command reaches its maintained local-only scenario',
    () async {
      final row = testMatrixRows.singleWhere(
        (row) => row.id == 'litert-lm-json-schema',
      );
      expect(row.tier, 'high-risk');
      expect(row.mode, contains('local-only'));
      final command = row.command.split(' ');
      expect(command.take(3), [
        'dart',
        'run',
        'tool/testing/run_local_e2e.dart',
      ]);
      final args = command
          .skip(3)
          .map(
            (arg) =>
                arg.startsWith('<') ? '/local/corrected-Qwen3.litertlm' : arg,
          )
          .toList();
      expect(args, containsAllInOrder(['--backend', 'cpu']));
      for (final backend in ['cpu', 'gpu']) {
        expect(row.mode, contains(backend.toUpperCase()));
        final other = [...args];
        other[other.indexOf('--backend') + 1] = backend;
        final dryRun = await runLocalE2e(
          [...other, '--dry-run'],
          projectRoot: '/repo',
          displayShell: LocalE2eDisplayShell.posix,
        );
        expect(dryRun.exitCode, 0, reason: dryRun.stderr);
        expect(dryRun.stdout, contains('LITERT_LM_BACKEND=$backend'));
      }
      final result = await runLocalE2e(
        [...args, '--dry-run'],
        projectRoot: '/repo',
        displayShell: LocalE2eDisplayShell.posix,
      );
      expect(result.exitCode, 0, reason: result.stderr);
      expect(
        result.stdout,
        contains('LITERT_LM_MODEL=/local/corrected-Qwen3.litertlm'),
      );
      expect(
        result.stdout,
        contains(
          'dart test -p vm -j 1 --run-skipped -t local-only test/e2e/backends/litert_lm_json_schema_e2e_test.dart',
        ),
      );
    },
  );
  test('Qwen GPU Unicode matrix runs the first-request test', () async {
    final row = testMatrixRows.singleWhere(
      (row) => row.id == 'qwen3-litert-gpu-unicode',
    );
    expect(row.mode, contains('local-only'));
    final command = row.command.split(' ');
    expect(command.take(3), ['dart', 'run', 'tool/testing/run_local_e2e.dart']);
    final args = command
        .skip(3)
        .map((arg) => arg.startsWith('<') ? 'models/Qwen3-0.6B.litertlm' : arg);
    expect(args, containsAllInOrder(['--backend', 'gpu']));
    final result = await runLocalE2e(
      [...args, '--dry-run'],
      projectRoot: '/repo',
      displayShell: LocalE2eDisplayShell.posix,
    );
    expect(result.exitCode, 0, reason: result.stderr);
    expect(
      result.stdout,
      contains(
        'cd /repo/packages/llamadart_validation && '
        'LITERT_LM_QWEN3_UNICODE_MODEL=/repo/models/Qwen3-0.6B.litertlm '
        'dart test -p vm -j 1 -r expanded test/qwen3_litert_gpu_unicode_test.dart',
      ),
    );
  });
  test('single-thread core evidence is listed as a local-only Web smoke', () {
    final row = testMatrixRows.singleWhere(
      (row) => row.id == 'web-single-thread-core',
    );
    expect(row.mode, 'local-only, Chromium');
    expect(
      row.command,
      'dart run tool/testing/run_local_e2e.dart --scenario web-single-thread-core',
    );
  });

  test('web image generation evidence is listed as a local-only smoke', () {
    final row = testMatrixRows.singleWhere(
      (row) => row.id == 'web-image-generation',
    );
    expect(row.mode, 'local-only, WebGPU Chromium');
    expect(
      row.command,
      'dart run tool/testing/run_local_e2e.dart --scenario '
      'web-image-generation --model-path <sdxs.gguf>',
    );
    expect(
      row.covers,
      allOf(
        contains('LLAMADART_SD_TURBO_MODEL'),
        contains('LLAMADART_TAESD'),
        contains('v0.1.99'),
        contains('40 dB'),
        contains('all-white'),
      ),
    );
  });

  test('chat app web image generation is a local-only smoke', () {
    final row = testMatrixRows.singleWhere(
      (row) => row.id == 'web-chat-app-image-generation',
    );
    expect(row.mode, 'local-only, WebGPU Chromium');
    expect(
      row.command,
      'dart run tool/testing/run_local_e2e.dart --scenario '
      'chat-app-web-image-generation --model-path <sdxs.gguf>',
    );
  });

  test('JS-backed staging evidence is listed as a local-only Web smoke', () {
    final row = testMatrixRows.singleWhere(
      (row) => row.id == 'web-js-backed-model-staging',
    );
    expect(row.mode, 'local-only, Chromium');
    expect(
      row.command,
      'dart run tool/testing/run_local_e2e.dart --scenario web-js-backed-model-staging',
    );
  });

  test('memory64 staging ceiling is listed as a local-only Chromium check', () {
    final row = testMatrixRows.singleWhere(
      (row) => row.id == 'web-memory64-staging-ceiling',
    );
    expect(row.mode, 'local-only, Chromium');
    expect(
      row.command,
      'dart run tool/testing/run_local_e2e.dart --scenario web-memory64-staging-ceiling',
    );
  });

  test(
    'Safari cache reload lists the fixture and requires both assets',
    () async {
      const scenario = 'web-safari-cache-warm-reload';
      final row = testMatrixRows.singleWhere((row) => row.id == scenario);
      expect(row.mode, contains('local-only'));
      expect(row.command, contains('--scenario $scenario'));
      expect(
        buildLocalE2eScenarios().map((entry) => entry.name),
        contains(scenario),
      );
      expect(
        File('doc/testing_matrix.md').readAsStringSync(),
        contains(scenario),
      );

      final dryRun = await runLocalE2e([
        '--scenario',
        scenario,
        '--model-path',
        'm.gguf',
        '--mmproj-path',
        'p.gguf',
        '--dry-run',
      ], displayShell: LocalE2eDisplayShell.posix);
      expect(dryRun.exitCode, 0, reason: dryRun.stderr);
      expect(dryRun.stdout, contains('scripts/fetch_webgpu_bridge_assets.sh'));
      expect(dryRun.stdout, contains('dart compile js'));
      expect(dryRun.stdout, contains('safari_cache_warm_reload.dart'));
      expect(dryRun.stdout, contains('safari_cache_warm_reload.py'));
      expect(dryRun.stdout, contains('--backend cpu'));

      final manual = await runLocalE2e([
        '--scenario',
        scenario,
        '--model-url',
        'https://example.com/m.gguf',
        '--mmproj-url',
        'https://example.com/p.gguf',
        '--backend',
        'webgpu',
        '--serve-only',
        '--host',
        '192.0.2.1',
        '--tls-cert',
        'cert.pem',
        '--tls-key',
        'key.pem',
        '--dry-run',
      ], displayShell: LocalE2eDisplayShell.posix);
      expect(manual.exitCode, 0, reason: manual.stderr);
      expect(manual.stdout, contains('--backend webgpu'));
      expect(manual.stdout, contains('--serve-only'));
      expect(manual.stdout, contains('--host 192.0.2.1'));
      expect(manual.stdout, contains('--tls-cert cert.pem'));
      expect(manual.stdout, contains('--tls-key key.pem'));

      final signed = await runLocalE2e([
        '--scenario',
        scenario,
        '--model-url',
        'https://example.com/m.gguf?token=synthetic',
        '--mmproj-url',
        'https://example.com/p.gguf',
        '--dry-run',
      ]);
      expect(signed.exitCode, 64);
      expect(signed.stderr, contains('without credentials'));
      expect(signed.stderr, isNot(contains('synthetic')));

      for (final input in [
        <String>[],
        ['--model-path', 'm.gguf'],
        ['--mmproj-path', 'p.gguf'],
      ]) {
        final missing = await runLocalE2e([
          '--scenario',
          scenario,
          ...input,
          '--dry-run',
        ]);
        expect(missing.exitCode, 64);
        expect(missing.stderr, contains('model'));
        expect(missing.stderr, contains('mmproj'));
      }
    },
  );

  test('Safari cache ledger rejects a warm origin projector GET', () async {
    final result = await Process.run(pythonExecutable, [
      '-B',
      '-c',
      r'''
from functools import partial
from http.server import ThreadingHTTPServer
import json
from pathlib import Path
import sys
from tempfile import TemporaryDirectory
from threading import Thread
from urllib.error import HTTPError
from urllib.request import Request, urlopen

sys.path.insert(0, "tool/testing")
from safari_cache_warm_reload import ARTIFACTS, Handler, Probe, stage_artifact

with TemporaryDirectory() as directory:
    root = Path(directory)
    artifacts = {}
    for kind in ARTIFACTS:
        path = root / f"{kind}.gguf"
        path.write_bytes(b"GGUFfixture")
        artifacts[kind] = stage_artifact(kind, path, None, root)
    for projector_get in (False, True):
        probe = Probe(False, {"tag": "fixture"}, artifacts)
        with ThreadingHTTPServer(("127.0.0.1", 0), partial(Handler, probe=probe)) as server:
            thread = Thread(target=server.serve_forever, kwargs={"poll_interval": 0.01})
            thread.start()
            base = f"http://127.0.0.1:{server.server_port}{probe.prefix}"
            try:
                probe.start("cold", "first-document")
                for kind in ARTIFACTS:
                    url = f"{base}files/{kind}/{kind}.gguf"
                    with urlopen(Request(url, method="HEAD", headers={"Range": "bytes=-7"}), timeout=5) as head:
                        assert head.status == 206
                        assert head.headers["Content-Range"] == "bytes 4-10/11"
                        assert head.read() == b""
                    try:
                        urlopen(Request(url, method="HEAD", headers={"Range": "bytes=20-"}), timeout=5)
                        raise AssertionError("Expected unsatisfiable Range")
                    except HTTPError as error:
                        assert error.code == 416
                        assert error.headers["Content-Range"] == "bytes */11"
                    with urlopen(Request(url, headers={"Range": "bytes=0-3"}), timeout=5) as response:
                        assert response.status == 206
                        assert response.headers["Cache-Control"] == "no-store"
                        assert response.headers["Cross-Origin-Opener-Policy"] == "same-origin"
                        assert response.headers["Cross-Origin-Embedder-Policy"] == "require-corp"
                        assert response.headers["Cross-Origin-Resource-Policy"] == "cross-origin"
                        assert response.read() == b"GGUF"
                probe.start("warm-direct", "reloaded-document")
                if projector_get:
                    with urlopen(base + "files/mmproj/mmproj.gguf", timeout=5) as response:
                        response.read()
                probe.start("warm-worker", "reloaded-document")
                cache = dict.fromkeys(ARTIFACTS, True)
                load = dict(mmproj_loaded="1", supportsVision=True, tokenCount=1, isGpuActive=False)
                report = dict(
                    device="fixture", os="fixture", safari="27.2", userAgent="Safari",
                    cold=cache, cached=cache, direct=dict(load, execution="main-thread"),
                    worker=dict(load, execution="worker"),
                )
                request = Request(base + "receipt", data=json.dumps(report).encode())
                with urlopen(request, timeout=5) as response:
                    result = json.load(response)
                assert probe.done.wait(timeout=5)
                counts = probe.receipt["get_counts"]
                assert counts["cold"] == dict.fromkeys(ARTIFACTS, 1)
                assert counts["warm-direct"] == {"model": 0, "mmproj": int(projector_get)}
                assert counts["warm-worker"] == dict.fromkeys(ARTIFACTS, 0)
                assert result["result"] == ("FAIL" if projector_get else "PASS")
                if projector_get:
                    assert result["error"] == "warm-direct must make zero mmproj GETs (saw 1)"
            finally:
                server.shutdown()
                thread.join()
''',
    ]);
    expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
  });

  test('Web grammar matrix dispatches pinned-asset Wasm suites', () async {
    final row = testMatrixRows.singleWhere(
      (row) => row.id == 'web-lazy-grammar',
    );
    final command = row.command.split(' ');
    expect(command.take(3), ['dart', 'run', 'tool/testing/run_local_e2e.dart']);
    final steps = <LocalE2eCommandStep>[];
    final result = await runLocalE2e(
      command.skip(3).toList(),
      projectRoot: '/repo',
      foregroundStepRun: (step) async {
        steps.add(step);
        return ProcessResult(0, 0, '', '');
      },
    );
    expect(result.exitCode, 0, reason: result.stderr);
    expect(steps, hasLength(3));
    final fetch = steps.first;
    expect(fetch.executable, 'bash');
    expect(fetch.arguments, ['scripts/fetch_webgpu_bridge_assets.sh']);
    expect(fetch.environment, {
      'WEBGPU_BRIDGE_OUT_DIR': '/repo/build/web_lazy_grammar/bridge',
    });
    final compile = steps[1];
    expect(compile.executable, 'dart');
    expect(compile.arguments, [
      'compile',
      'js',
      'test/e2e/webgpu/fixtures/worker_model_cache.dart',
      '-o',
      'build/web_lazy_grammar/worker_model_cache.js',
    ]);
    final tests = steps.last;
    expect(tests.executable, 'dart');
    expect(tests.arguments, [
      'test',
      '-p',
      'chrome-webgpu',
      '--run-skipped',
      '-t',
      'local-only',
      'test/e2e/webgpu/lazy_grammar_e2e_test.dart',
      'test/e2e/webgpu/prompt_penalty_grammar_e2e_test.dart',
      'test/e2e/webgpu/thinking_budget_grammar_e2e_test.dart',
      'test/e2e/webgpu/worker_model_cache_e2e_test.dart',
    ]);
    for (final step in steps) {
      expect(step.workingDirectory, '/repo');
      expect(step.background, isFalse);
    }
    for (final target in tests.arguments.where(
      (arg) => arg.endsWith('.dart'),
    )) {
      expect(File(target).existsSync(), isTrue, reason: target);
    }
  });

  test('Web LFM3-Audio row reaches the model-backed scenario', () async {
    final row = testMatrixRows.singleWhere(
      (row) => row.id == 'web-lfm3-audio-chat',
    );
    expect(row.mode, contains('local-only'));
    final result = await runLocalE2e([
      ...row.command.split(' ').skip(3),
      '--dry-run',
    ], projectRoot: '/repo');
    expect(result.exitCode, 0, reason: result.stderr);
    expect(
      result.stdout,
      contains('test/e2e/webgpu/lfm3_audio_chat_e2e_test.dart'),
    );
  });

  test('Web tool-result image is a documented local-only matrix row', () async {
    final row = testMatrixRows.singleWhere(
      (row) => row.id == 'web-tool-result-image',
    );
    expect(row.mode, 'local-only');
    expect(
      row.covers,
      allOf(contains('CPU Wasm'), contains('memory64'), contains('v0.1.74')),
    );
    final command = row.command.split(' ');
    expect(command.take(3), ['dart', 'run', 'tool/testing/run_local_e2e.dart']);
    final result = await runLocalE2e([
      ...command.skip(3),
      '--dry-run',
    ], projectRoot: '/repo');
    expect(result.exitCode, 0, reason: result.stderr);
    expect(
      result.stdout,
      contains('test/e2e/webgpu/tool_result_media_e2e_test.dart'),
    );
    expect(
      File('doc/testing_matrix.md').readAsStringSync(),
      contains('## Web image tool results'),
    );
  });

  test('Web tool-choice matrix row fetches pinned and legacy assets then runs '
      'the suite', () async {
    final row = testMatrixRows.singleWhere(
      (row) => row.id == 'web-tool-choice-grammar',
    );
    expect(row.mode, 'local-only');
    expect(row.covers, contains('legacy'));
    final command = row.command.split(' ');
    expect(command.take(3), ['dart', 'run', 'tool/testing/run_local_e2e.dart']);
    final steps = <LocalE2eCommandStep>[];
    final result = await runLocalE2e(
      command.skip(3).toList(),
      projectRoot: '/repo',
      foregroundStepRun: (step) async {
        steps.add(step);
        return ProcessResult(0, 0, '', '');
      },
    );
    expect(result.exitCode, 0, reason: result.stderr);
    expect(steps, hasLength(3));
    for (final fetch in steps.take(2)) {
      expect(fetch.executable, 'bash');
      expect(fetch.arguments, ['scripts/fetch_webgpu_bridge_assets.sh']);
    }
    expect(steps[0].environment, {
      'WEBGPU_BRIDGE_OUT_DIR': '/repo/build/web_tool_choice_grammar/bridge',
    });
    expect(steps[1].environment, {
      'WEBGPU_BRIDGE_ASSETS_TAG': 'v0.1.81',
      'WEBGPU_BRIDGE_OUT_DIR':
          '/repo/build/web_tool_choice_grammar/bridge_legacy',
    });
    expect(steps[2].executable, 'dart');
    expect(steps[2].arguments, [
      'test',
      '-p',
      'chrome-webgpu',
      '--run-skipped',
      '-t',
      'local-only',
      'test/e2e/webgpu/tool_choice_grammar_e2e_test.dart',
    ]);
    for (final step in steps) {
      expect(step.workingDirectory, '/repo');
      expect(step.background, isFalse);
    }
    expect(File(steps[2].arguments.last).existsSync(), isTrue);
    final doc = File('doc/testing_matrix.md').readAsStringSync();
    expect(doc, contains('`web-tool-choice-grammar`'));
    expect(doc, contains('## Web tool-choice grammar'));
    final weights =
        jsonDecode(File('tool/ci/test_shard_weights.json').readAsStringSync())
            as Map<String, dynamic>;
    for (final shard in weights.values) {
      expect(
        (shard as Map<String, dynamic>)[steps[2].arguments.last],
        0,
        reason: 'weight 0 in every shard',
      );
    }
  });

  test(
    'Web reranking selects the candidate plus an independent legacy control',
    () async {
      Future<List<LocalE2eCommandStep>> steps(Map<String, String> env) async {
        final steps = <LocalE2eCommandStep>[];
        final result = await runLocalE2e(
          ['--scenario', 'web-reranking'],
          environment: env,
          foregroundStepRun: (step) async {
            steps.add(step);
            return ProcessResult(0, 0, '', '');
          },
        );
        expect(result.exitCode, 0, reason: result.stderr);
        return steps;
      }

      final defaults = await steps({});
      final local = await steps({'LLAMADART_WEB_RERANK_LOCAL_BRIDGE': '1'});
      expect(defaults, hasLength(3));
      expect(
        defaults.first.environment['WEBGPU_BRIDGE_OUT_DIR'],
        endsWith('/build/web_reranking/bridge'),
      );
      expect(local, hasLength(2));
      expect(
        local.first.environment['WEBGPU_BRIDGE_ASSETS_TAG'],
        File(
          'test/fixtures/web_reranking/legacy_assets_tag.txt',
        ).readAsStringSync().trim(),
      );
      expect(
        local.first.environment['WEBGPU_BRIDGE_OUT_DIR'],
        endsWith('/build/web_reranking/legacy'),
      );
      expect(
        local.last.arguments,
        containsAllInOrder([
          '-p',
          'chrome-webgpu',
          '--run-skipped',
          '-t',
          'local-only',
          'test/e2e/webgpu/reranking_e2e_test.dart',
        ]),
      );
    },
  );

  test('Safari and Firefox rows select the isolated chat-app smoke', () async {
    final doc = File('doc/testing_matrix.md').readAsStringSync();
    for (final browser in ['safari', 'firefox']) {
      final row = testMatrixRows.singleWhere(
        (row) => row.id == 'web-real-model-smoke-$browser',
      );
      expect(row.mode, startsWith('local-only'));
      expect(row.command, contains('--browser $browser'));
      expect(row.covers, contains('require-corp'));
      expect(doc, contains('`${row.id}`'));
      final command = row.command
          .replaceFirst('FIREFOX_EXECUTABLE=<firefox> ', '')
          .replaceAll('<model-url>', 'http://127.0.0.1:1/m.gguf')
          .replaceAll(' [--backend webgpu]', '')
          .split(' ');
      final result = await runLocalE2e(
        [...command.skip(3), '--skip-build', '--dry-run'],
        projectRoot: '/repo',
        displayShell: LocalE2eDisplayShell.posix,
      );
      expect(result.exitCode, 0, reason: result.stderr);
      expect(result.stdout, contains('--coep require-corp'));
      expect(result.stdout, contains('--browser $browser'));
    }
    expect(doc, contains('## Safari and Firefox chat-app smoke'));
  });

  test('the Firefox row distinguishes measured CPU and GPU runs', () {
    final row = testMatrixRows.singleWhere(
      (row) => row.id == 'web-real-model-smoke-firefox',
    );
    expect(
      row.covers,
      contains('CPU passed in Firefox 160 with bridge 0.1.85'),
    );
    expect(
      row.covers,
      contains('WebGPU passed in Firefox 162.0.1 on Apple M4 Max'),
    );
    expect(row.covers, contains('bridge 0.1.111'));
    expect(row.covers, isNot(contains('UNQUALIFIED')));
  });

  test(
    'the WebGPU generation row reaches its scenario and test file',
    () async {
      final row = testMatrixRows.singleWhere(
        (row) => row.id == 'web-webgpu-generation',
      );
      expect(row.mode, contains('local-only'));
      final result = await runLocalE2e(
        row.command.split(' ').skip(3).toList()..add('--dry-run'),
        projectRoot: '/repo',
      );
      expect(result.exitCode, 0, reason: result.stderr);
      expect(
        result.stdout,
        contains('test/e2e/webgpu/webgpu_generation_e2e_test.dart'),
      );
      expect(
        File('test/e2e/webgpu/webgpu_generation_e2e_test.dart').existsSync(),
        isTrue,
      );
      final doc = File('doc/testing_matrix.md').readAsStringSync();
      expect(doc, contains('`web-webgpu-generation`'));
      expect(doc, contains('## Web WebGPU generation'));
    },
  );

  test(
    'the Web BOS/EOS prompt token row reaches its scenario and test',
    () async {
      final row = testMatrixRows.singleWhere(
        (row) => row.id == 'web-bos-eos-prompt-tokens',
      );
      expect(row.mode, contains('local-only'));
      final result = await runLocalE2e(
        row.command.split(' ').skip(3).toList()..add('--dry-run'),
        projectRoot: '/repo',
      );
      expect(result.exitCode, 0, reason: result.stderr);
      expect(
        result.stdout,
        contains('test/e2e/webgpu/bos_eos_prompt_tokens_e2e_test.dart'),
      );
      expect(
        File(
          'test/e2e/webgpu/bos_eos_prompt_tokens_e2e_test.dart',
        ).existsSync(),
        isTrue,
      );
      final doc = File('doc/testing_matrix.md').readAsStringSync();
      expect(doc, contains('`web-bos-eos-prompt-tokens`'));
      expect(doc, contains('## Web BOS/EOS prompt tokens'));
      final weights =
          jsonDecode(File('tool/ci/test_shard_weights.json').readAsStringSync())
              as Map<String, dynamic>;
      for (final shard in weights.values) {
        expect(
          (shard
              as Map<
                String,
                dynamic
              >)['test/e2e/webgpu/bos_eos_prompt_tokens_e2e_test.dart'],
          0,
          reason: 'weight 0 in every shard',
        );
      }
    },
  );

  test('the Web tool penalty row asserts the call and drops any-response', () {
    final row = testMatrixRows.singleWhere(
      (row) => row.id == 'web-tool-penalty-smoke',
    );
    expect(row.command, isNot(contains('--allow-any-response')));
    expect(row.covers, contains('tool call'));
  });

  test('tool-result image matrix row reaches its local-only scenario and '
      'names the closest-family template override', () async {
    final row = testMatrixRows.singleWhere(
      (r) => r.id == 'tool-result-image-smoke',
    );
    expect(row.mode, 'local-only');
    final args = row.command
        .split(' ')
        .skip(3)
        .map((arg) => arg.startsWith('<') ? '/local/model.gguf' : arg)
        .toList();
    final result = await runLocalE2e(
      [...args, '--dry-run'],
      projectRoot: '/repo',
      displayShell: LocalE2eDisplayShell.posix,
    );
    expect(result.exitCode, 0, reason: result.stderr);
    expect(
      result.stdout,
      contains('test/e2e/backends/tool_result_media_e2e_test.dart'),
    );
    expect(row.useWhen, contains('LLAMADART_TOOL_MEDIA_CHAT_TEMPLATE'));
    final template = RegExp(
      r'test/fixtures/templates/\S+\.jinja',
    ).firstMatch(row.useWhen)!.group(0)!;
    expect(File(template).existsSync(), isTrue);
  });
  test(
    'tool-result audio matrix row reaches its local-only scenario',
    () async {
      final row = testMatrixRows.singleWhere(
        (r) => r.id == 'tool-result-audio-smoke',
      );
      expect(row.mode, 'local-only');
      final args = row.command
          .split(' ')
          .skip(3)
          .map((arg) => arg.startsWith('<') ? '/local/model.gguf' : arg)
          .toList();
      final result = await runLocalE2e(
        [...args, '--dry-run'],
        projectRoot: '/repo',
        displayShell: LocalE2eDisplayShell.posix,
      );
      expect(result.exitCode, 0, reason: result.stderr);
      expect(
        result.stdout,
        contains('test/e2e/backends/tool_result_audio_e2e_test.dart'),
      );
      expect(row.covers, contains('PCM samples'));
    },
  );
  test('hires-fix matrix identifies its bounded CPU and Metal '
      'qualification', () {
    final row = testMatrixRows.singleWhere((r) => r.id == 'image-hires-fix');
    expect(row.tier, 'targeted');
    expect(row.mode, 'local-only');
    expect(row.covers, contains('macOS CPU or Metal'));
    expect(row.covers, contains('direct-C'));
    final scenario = buildLocalE2eScenarios().singleWhere(
      (s) => s.name == row.id,
    );
    expect(scenario.requiresDevice, isFalse);
    expect(row.command, contains('--scenario image-hires-fix'));
    expect(row.command, contains('LLAMADART_HIRES_DEVICE='));
  });
  test('Chroma matrix matches the Metal-only local scenario', () {
    final row = testMatrixRows.singleWhere((row) => row.id == 'image-chroma');
    expect(row.tier, 'targeted');
    expect(row.mode, 'local-only');
    expect(row.covers, contains('macOS arm64 Metal'));
    final scenario = buildLocalE2eScenarios().singleWhere(
      (scenario) => scenario.name == row.id,
    );
    expect(scenario.group, LocalE2eScenarioGroup.dartLocalOnly);
    expect(scenario.requiresDevice, isFalse);
    expect(row.command, contains('--scenario image-chroma --model-path'));
    expect(row.command, contains('LLAMADART_CHROMA_DEVICE=gpu'));
    expect(row.command, contains('LLAMADART_CHROMA_T5XXL='));
    expect(row.command, contains('LLAMADART_CHROMA_VAE='));
  });

  test('PixArt matrix matches the Metal-only local scenario', () {
    final row = testMatrixRows.singleWhere((row) => row.id == 'image-pixart');
    expect(row.tier, 'targeted');
    expect(row.mode, 'local-only');
    expect(row.covers, contains('macOS arm64 Metal'));
    final scenario = buildLocalE2eScenarios().singleWhere(
      (scenario) => scenario.name == row.id,
    );
    expect(scenario.group, LocalE2eScenarioGroup.dartLocalOnly);
    expect(scenario.requiresDevice, isFalse);
    expect(row.command, contains('--scenario image-pixart --model-path'));
    expect(row.command, contains('LLAMADART_PIXART_DEVICE=gpu'));
    expect(row.command, contains('LLAMADART_PIXART_T5XXL='));
    expect(row.command, contains('LLAMADART_PIXART_VAE='));
  });

  test('ERNIE-Image matrix matches the Metal and Vulkan scenarios', () {
    final row = testMatrixRows.singleWhere((row) => row.id == 'image-ernie');
    expect(row.tier, 'targeted');
    expect(row.mode, 'local-only');
    expect(
      row.covers,
      allOf(
        contains('macOS arm64 Metal'),
        contains('Linux/Windows x64 Vulkan'),
      ),
    );
    expect(row.covers, contains('512×512 and 1024×1024'));
    final scenario = buildLocalE2eScenarios().singleWhere(
      (s) => s.name == row.id,
    );
    expect(scenario.group, LocalE2eScenarioGroup.dartLocalOnly);
    expect(scenario.requiresDevice, isFalse);
    expect(row.command, contains('--scenario image-ernie --model-path'));
    expect(row.command, contains('--backend metal'));
    expect(row.useWhen, contains('LLAMADART_ERNIE_NATIVE_DIR'));
    expect(row.command, contains('LLAMADART_ERNIE_LLM='));
    expect(row.command, contains('LLAMADART_ERNIE_VAE='));
    expect(row.command, contains('LLAMADART_ERNIE_WRONG_LLM='));
  });

  test('Qwen Image 2.1 matrix matches the Turbo Metal scenario', () {
    final row = testMatrixRows.singleWhere(
      (row) => row.id == 'image-qwen-turbo',
    );
    expect(row.tier, 'targeted');
    expect(row.mode, 'local-only');
    expect(row.covers, contains('macOS arm64 Metal'));
    expect(row.covers, contains('1024×1024 direct-C RGBA parity'));
    final scenario = buildLocalE2eScenarios().singleWhere(
      (s) => s.name == row.id,
    );
    expect(scenario.group, LocalE2eScenarioGroup.dartLocalOnly);
    expect(scenario.requiresDevice, isFalse);
    expect(row.command, contains('--scenario image-qwen-turbo --model-path'));
    expect(row.command, contains('LLAMADART_QWEN_TURBO_DEVICE=gpu'));
    expect(row.command, contains('LLAMADART_QWEN_TURBO_LLM='));
    expect(row.command, contains('LLAMADART_QWEN_TURBO_VAE='));
    expect(row.command, contains('LLAMADART_QWEN_TURBO_WRONG_LLM='));
  });

  test('Nucleus matrix identifies local macOS CPU and Metal qualification', () {
    final row = testMatrixRows.singleWhere((r) => r.id == 'image-nucleus');
    expect(row.tier, 'targeted');
    expect(row.mode, 'local-only');
    expect(row.covers, contains('macOS CPU or Metal'));
    final scenario = buildLocalE2eScenarios().singleWhere(
      (s) => s.name == row.id,
    );
    expect(scenario.group, LocalE2eScenarioGroup.dartLocalOnly);
    expect(scenario.requiresDevice, isFalse);
    expect(row.command, contains('--scenario image-nucleus'));
    expect(row.command, contains('LLAMADART_NUCLEUS_DEVICE='));
  });
  test('FLUX.2 klein matrix covers both 4B variants on macOS arm64 Metal', () {
    final row = testMatrixRows.singleWhere((r) => r.id == 'image-flux2-klein');
    expect(row.tier, 'targeted');
    expect(row.mode, 'local-only');
    expect(row.covers, contains('4B distilled and Base on macOS arm64 Metal'));
    final scenario = buildLocalE2eScenarios().singleWhere(
      (s) => s.name == row.id,
    );
    expect(scenario.group, LocalE2eScenarioGroup.dartLocalOnly);
    expect(scenario.requiresDevice, isFalse);
    expect(row.command, contains('--scenario image-flux2-klein'));
    expect(row.command, contains('LLAMADART_FLUX2_KLEIN_BASE='));
    expect(row.command, contains('LLAMADART_FLUX2_KLEIN_WRONG_LLM='));
  });
  test(
    'FLUX.2 klein reference matrix identifies both backends and RGB parity',
    () {
      final row = testMatrixRows.singleWhere(
        (r) => r.id == 'image-flux2-klein-reference-editing',
      );
      expect(row.tier, 'targeted');
      expect(row.mode, 'local-only');
      expect(
        row.covers,
        allOf(
          contains('macOS arm64 Metal'),
          contains('Linux/Windows x64 Vulkan'),
          contains('RGB parity'),
        ),
      );
      final scenario = buildLocalE2eScenarios().singleWhere(
        (s) => s.name == row.id,
      );
      expect(scenario.group, LocalE2eScenarioGroup.dartLocalOnly);
      expect(scenario.requiresDevice, isFalse);
      expect(row.command, contains('--scenario ${row.id}'));
      expect(row.command, contains('LLAMADART_FLUX2_KLEIN_REFERENCE_BUNDLE='));
      expect(
        row.useWhen,
        contains('LLAMADART_FLUX2_KLEIN_REFERENCE_NATIVE_DIR'),
      );
    },
  );
  test('reference-editing matrix identifies the v0.4.0 Metal refusal', () {
    final row = testMatrixRows.singleWhere(
      (r) => r.id == 'image-reference-editing',
    );
    expect(row.tier, 'targeted');
    expect(row.mode, 'local-only');
    expect(row.covers, contains('macOS Metal'));
    expect(row.covers, allOf(contains('refusal'), contains('v0.4.0')));
    final scenario = buildLocalE2eScenarios().singleWhere(
      (s) => s.name == row.id,
    );
    expect(scenario.requiresDevice, isFalse);
    expect(row.command, contains('--scenario image-reference-editing'));
    expect(row.command, contains('LLAMADART_REFERENCE_EDIT_T5XXL='));
  });
  test('ControlNet matrix identifies its bounded CPU qualification', () {
    final row = testMatrixRows.singleWhere((r) => r.id == 'image-controlnet');
    expect(row.tier, 'targeted');
    expect(row.mode, 'local-only');
    expect(row.covers, contains('macOS CPU'));
    expect(row.covers, contains('direct-C'));
    final scenario = buildLocalE2eScenarios().singleWhere(
      (s) => s.name == row.id,
    );
    expect(scenario.requiresDevice, isFalse);
    expect(row.command, contains('--scenario image-controlnet'));
    expect(row.command, contains('LLAMADART_SD15_CONTROLNET='));
  });
  test('IP-Adapter matrix records desktop parity and Vulkan defaults', () {
    final row = testMatrixRows.singleWhere((r) => r.id == 'image-ip-adapter');
    expect(row.mode, 'local-only');
    expect(
      row.covers,
      allOf(
        contains('macOS arm64 CPU/Metal'),
        contains('Linux or Windows x64 CPU/Vulkan'),
        contains('direct C parity'),
        contains('Vulkan defaults'),
      ),
    );
    expect(row.command, contains('--scenario image-ip-adapter'));
    expect(row.command, contains('--backend <cpu|metal|vulkan>'));
    expect(row.command, contains('LLAMADART_IP_ADAPTER_NATIVE_RGB='));
    expect(
      buildLocalE2eScenarios()
          .singleWhere((s) => s.name == row.id)
          .requiresDevice,
      isFalse,
    );
  });

  test('LoRA matrix records desktop backend and active-exit qualification', () {
    final row = testMatrixRows.singleWhere((r) => r.id == 'image-lora');
    expect(row.tier, 'targeted');
    expect(row.mode, 'local-only');
    expect(
      row.covers,
      allOf(
        contains('macOS arm64 CPU/Metal'),
        contains('Linux or Windows x64 CPU/Vulkan'),
        contains('active exit on Linux Vulkan and Windows'),
      ),
    );
    final scenario = buildLocalE2eScenarios().singleWhere(
      (s) => s.name == row.id,
    );
    expect(scenario.requiresDevice, isFalse);
    expect(row.command, contains('--scenario image-lora'));
    expect(row.command, contains('LLAMADART_SD15_LORA='));
    expect(row.command, contains('LLAMADART_LORA_DEVICE=<cpu|gpu>'));
    expect(row.command, contains('LLAMADART_LORA_CLI=<sd-cli>'));
  });
  test(
    'image editing matrix identifies macOS, Windows x64 and Linux x64 qualification',
    () {
      final row = testMatrixRows.singleWhere((r) => r.id == 'image-editing');
      expect(row.tier, 'targeted');
      expect(row.mode, 'local-only');
      expect(row.covers, contains('macOS CPU and Metal'));
      expect(row.covers, contains('Windows x64 and Linux x64 CPU and Vulkan'));
      expect(row.covers, contains('sd-cli'));
      final scenario = buildLocalE2eScenarios().singleWhere(
        (s) => s.name == row.id,
      );
      expect(scenario.requiresDevice, isFalse);
      expect(row.command, contains('--scenario image-editing'));
    },
  );

  test(
    'custom sigma matrix identifies the upstream CPU and Metal parity run',
    () {
      final row = testMatrixRows.singleWhere(
        (r) => r.id == 'image-custom-sigmas',
      );
      expect(row.tier, 'targeted');
      expect(row.mode, 'local-only');
      expect(row.covers, contains('macOS arm64 CPU and Metal'));
      expect(row.covers, contains('sd-cli'));
      expect(row.command, contains('--scenario image-custom-sigmas'));
      expect(
        buildLocalE2eScenarios()
            .singleWhere((s) => s.name == row.id)
            .requiresDevice,
        isFalse,
      );
    },
  );

  test('LiteRT Web truncation matrix selects its local scenario', () {
    final row = testMatrixRows.singleWhere(
      (row) => row.id == 'litert-lm-web-truncation',
    );
    expect(row.mode, 'local-only');
    expect(row.covers, contains('maxTokens boundary'));
    expect(row.command, contains('--scenario litert-lm-web-truncation'));
    final scenario = buildLocalE2eScenarios().singleWhere(
      (scenario) => scenario.name == row.id,
    );
    expect(scenario.requiresDevice, isFalse);
    expect(scenario.description, contains('existing local model'));
  });

  test('LiteRT Web tool-calling matrix selects its local scenario', () {
    final row = testMatrixRows.singleWhere(
      (row) => row.id == 'litert-lm-web-tool-calling',
    );
    expect(row.mode, 'local-only');
    expect(row.covers, contains('no-tools control'));
    expect(row.command, contains('--scenario litert-lm-web-tool-calling'));
    final scenario = buildLocalE2eScenarios().singleWhere(
      (scenario) => scenario.name == row.id,
    );
    expect(scenario.requiresDevice, isFalse);
    expect(scenario.description, contains('existing local model'));
  });

  test(
    'LiteRT Web history matrix selects the direct-runtime control scenario',
    () {
      final row = testMatrixRows.singleWhere(
        (row) => row.id == 'litert-lm-web-text-history',
      );
      expect(row.tier, 'targeted');
      expect(row.mode, 'local-only');
      expect(row.covers, contains('no-history/no-system'));
      expect(row.command, contains('--scenario litert-lm-web-text-history'));
      final scenario = buildLocalE2eScenarios().singleWhere(
        (scenario) => scenario.name == row.id,
      );
      expect(scenario.requiresDevice, isFalse);
      expect(scenario.description, contains('existing local model'));
    },
  );

  test('text profile row selects the official retrieval production scenario', () {
    final row = testMatrixRows.singleWhere(
      (r) => r.id == 'text-embedding-retrieval',
    );
    expect(row.tier, 'targeted');
    expect(row.mode, contains('local-only'));
    expect(
      row.command,
      'dart run tool/testing/run_local_e2e.dart --scenario text-embedding-retrieval',
    );
    final scenario = buildLocalE2eScenarios().singleWhere(
      (s) => s.name == row.id,
    );
    expect(scenario.requiresDevice, isFalse);
    expect(scenario.description, contains('official float32 CPU reference'));
  });

  test('model-store row names the package CI job and its commands', () {
    final row = testMatrixRows.singleWhere(
      (r) => r.id == 'model-store-contracts',
    );
    final workflow = File('.github/workflows/ci.yml').readAsStringSync();
    expect(row.tier, 'targeted');
    expect(
      row.command,
      contains('Model Store steps in CI job Linux Package and Runtime Checks'),
    );
    for (final command in [
      'flutter test',
      'dart test -p chrome test/model_store_web_test.dart',
    ]) {
      expect(row.command, contains(command));
      expect(workflow, contains(command));
    }
    expect(
      File('doc/testing_matrix.md').readAsStringSync(),
      contains('`model-store-contracts`'),
    );
  });

  test('examples-tests row names the example package CI job', () {
    final row = testMatrixRows.singleWhere((r) => r.id == 'examples-tests');
    expect(row.tier, 'targeted');
    expect(row.command, contains('"Example Package Tests"'));
    expect(row.command, contains('"Web Chat Contract"'));
    expect(row.command, contains('flutter test test test_vm'));
  });

  test(
    'Genkit matrix exposes independent contract native and release lanes',
    () {
      final contracts = testMatrixRows.singleWhere(
        (row) => row.id == 'genkit-contracts',
      );
      final native = testMatrixRows.singleWhere(
        (row) => row.id == 'genkit-native-cpu',
      );
      final release = testMatrixRows.singleWhere(
        (row) => row.id == 'genkit-release',
      );
      expect(contracts.command, contains('CI job genkit in '));
      expect(contracts.command, isNot(contains('genkit-lower-bounds')));
      expect(contracts.covers, contains('lower bounds'));
      expect(contracts.covers, contains('published/local-core'));
      expect(native.command, contains('LLAMADART_INTEGRATION_MODEL_PATH'));
      expect(native.mode, contains('CPU'));
      expect(release.command, contains('genkit_release_routing_test.dart'));
      expect(release.command, contains('genkit_package_staging_test.dart'));
      expect(release.mode, contains('no publication'));
    },
  );

  test(
    'native multimodal embedding row selects the local reference scenario',
    () {
      final row = testMatrixRows.singleWhere(
        (row) => row.id == 'native-multimodal-embeddings',
      );
      expect(row.mode, 'local-only');
      expect(
        row.command,
        'dart run tool/testing/run_local_e2e.dart --scenario native-multimodal-embeddings',
      );
      expect(row.covers, contains('cancellation'));
      expect(row.useWhen, contains('No downloads'));
    },
  );

  test('native sync Python suites row mirrors the CI Analyze & Lint steps', () {
    final row = testMatrixRows.singleWhere(
      (row) => row.id == 'native-sync-python-suites',
    );
    final ciSuites = RegExp(
      r'^\s*run: python3 (tool/native/test_[\w]+\.py)\s*$',
      multiLine: true,
    ).allMatches(File('.github/workflows/ci.yml').readAsStringSync());
    final expected = [for (final m in ciSuites) 'python3 ${m.group(1)}'];

    expect(expected, hasLength(greaterThanOrEqualTo(4)));
    expect(row.tier, 'targeted');
    expect(row.command.split(' (').first.split(' && '), expected);
    expect(row.command, contains('Python 3.10+'));
    expect(row.useWhen, contains('native_release_pins.dart'));
    expect(row.useWhen, contains('tool/native/'));
  });

  group('test_matrix', () {
    test('has unique row ids', () {
      final ids = testMatrixRows.map((row) => row.id).toList();

      expect(ids.toSet(), hasLength(ids.length));
    });

    test('has stable essential rows for baseline PR validation', () {
      final ids = testMatrixRows.map((row) => row.id).toSet();

      expect(ids, contains('static-format-analyze'));
      expect(ids, contains('root-vm'));
      expect(ids, contains('root-chrome'));
      expect(ids, contains('coverage-lib'));
    });

    test('coverage-lib excludes local-only suites that write empty coverage', () {
      final row = testMatrixRows.singleWhere((row) => row.id == 'coverage-lib');

      expect(
        row.command,
        startsWith(
          'dart test -p vm -j 1 --exclude-tags local-only --coverage=coverage;',
        ),
      );
      expect(
        row.command,
        allOf(
          contains('dart run tool/testing/format_lcov.dart --lcov '),
          contains('--in=coverage/test --out=coverage/lcov.info '),
          contains('--report-on=lib --check-ignore;'),
          endsWith(
            'dart run tool/testing/check_lcov_threshold.dart '
            'coverage/lcov.info 70',
          ),
        ),
      );
    });

    test(
      'keeps workspace preparation ahead of unscoped format and analyze',
      () {
        final row = testMatrixRows.singleWhere(
          (row) => row.id == 'static-format-analyze',
        );

        expect(
          row.command,
          startsWith(
            'dart run tool/prepare_workspace.dart && '
            'dart format --output=none --set-exit-if-changed . && '
            'dart analyze &&',
          ),
        );
      },
    );

    test('documents the LiteRT-LM chat smoke thinking N/A', () {
      final row = testMatrixRows.singleWhere(
        (row) => row.id == 'litert-lm-chat-features-smoke',
      );

      expect(
        row.covers.replaceAll(RegExp(r'\s+'), ' '),
        contains(
          'not_applicable with a reason when the bundle template always '
          'closes the think block, as for the Qwen3.5 int8 bundles',
        ),
      );
    });

    test('includes targeted local model smoke rows', () {
      final ids = testMatrixRows.map((row) => row.id).toSet();

      expect(ids, contains('gguf-chat-features-smoke'));
      expect(ids, contains('litert-lm-chat-features-smoke'));
      expect(ids, contains('native-inference-benchmark'));
      expect(ids, contains('llama-cpp-speculative-benchmark'));
      expect(ids, contains('web-mock-chat-smoke'));
      expect(ids, contains('web-real-model-smoke'));
      expect(ids, contains('web-tool-penalty-smoke'));
      expect(ids, contains('gemma4-webgpu-mem64'));
      expect(ids, contains('physical-ios-speech-e2e'));
      expect(ids, contains('decision-model-smoke'));
      expect(ids, contains('lfm3-d1-decision-smoke'));
      expect(ids, contains('letter-code-decision-smoke'));
      expect(ids, contains('nemotron-decision-smoke'));
      expect(ids, contains('clef-decision-smoke'));
      expect(ids, contains('decision-model-web-smoke'));
      expect(ids, contains('web-speech-task-cancel'));
      expect(ids, contains('web-model-load-cancel'));
      expect(ids, contains('image-generation-smoke'));
      expect(ids, contains('image-container-formats'));
      expect(ids, contains('image-exit-teardown'));
      expect(ids, contains('chat-app-image-generation-smoke'));
    });

    test(
      'container row selects maintained direct-C local-only qualification',
      () {
        final row = testMatrixRows.singleWhere(
          (row) => row.id == 'image-container-formats',
        );
        expect(row.tier, 'targeted');
        expect(row.mode, 'local-only');
        expect(row.command, contains('--scenario image-container-formats'));
        expect(row.command, contains('--model-path <manifest.json>'));
        expect(row.covers, contains('independent direct-C RGB parity'));
      },
    );

    test('Web tool penalty row is a targeted local-only scenario row', () {
      final row = testMatrixRows.singleWhere(
        (row) => row.id == 'web-tool-penalty-smoke',
      );

      expect(row.tier, 'targeted');
      expect(row.mode, 'local-only');
      expect(row.command, contains('chat-app-web-tool-penalty-smoke'));
    });

    test('Firebase image row builds a maintained image profile', () {
      final row = testMatrixRows.singleWhere(
        (row) => row.id == 'firebase-image-generation-e2e',
      );

      for (final id in ['image-sdxs-cpu', 'image-sdxs-metal']) {
        expect(row.command, contains(id));
        expect(
          File(
            'packages/llamadart_validation/assets/image_profiles/$id.json',
          ).existsSync(),
          isTrue,
        );
      }
      expect(row.command, contains('tool/testing/validation.dart build'));
    });

    test('chat-app image row runs the local-only device test', () {
      final row = testMatrixRows.singleWhere(
        (row) => row.id == 'chat-app-image-generation-smoke',
      );

      expect(row.mode, 'local-only');
      expect(
        row.command,
        contains('integration_test/image_generation_e2e_test.dart'),
      );
      expect(
        File(
          'example/chat_app/integration_test/image_generation_e2e_test.dart',
        ).existsSync(),
        isTrue,
      );
    });

    test('image settings row names its scenario and both profiles', () {
      final row = testMatrixRows.singleWhere(
        (row) => row.id == 'chat-app-image-settings-comparison',
      );

      expect(row.command, contains('chat-app-image-settings-comparison'));
      for (final id in [
        'image-settings-cpu',
        'image-settings-cpu-vae',
        'image-settings-metal',
        'image-settings-metal-taesd',
        'image-settings-metal-vae',
      ]) {
        expect(row.command, contains(id));
        expect(
          File(
            'packages/llamadart_validation/assets/image_profiles/$id.json',
          ).existsSync(),
          isTrue,
        );
      }
      expect(
        File(
          'example/chat_app/integration_test/'
          'image_settings_comparison_e2e_test.dart',
        ).existsSync(),
        isTrue,
      );
    });

    test('rows name local E2E scenarios that the runner defines', () {
      final scenarios = buildLocalE2eScenarios().map((s) => s.name).toSet();
      final referenced = <String>{};
      for (final row in testMatrixRows) {
        if (!row.command.contains('run_local_e2e.dart')) continue;
        final names = RegExp(
          r'--scenario\s+([a-z0-9-]+)',
        ).allMatches(row.command).map((match) => match.group(1)!);
        expect(names, isNotEmpty, reason: row.id);
        for (final name in names) {
          expect(scenarios, contains(name), reason: row.id);
          referenced.add(name);
        }
      }
      expect(referenced, contains('decision-model-smoke'));
      expect(referenced, contains('lfm3-d1-decision-smoke'));
      expect(referenced, contains('letter-code-decision-smoke'));
      expect(referenced, contains('nemotron-decision-smoke'));
      expect(referenced, contains('clef-decision-smoke'));
      expect(referenced, contains('decision-model-web-smoke'));
      expect(referenced, contains('web-speech-task-cancel'));
      expect(referenced, contains('web-model-load-cancel'));
      expect(referenced, contains('image-generation-smoke'));
      expect(referenced, contains('image-exit-teardown'));
      expect(referenced, contains('chat-app-macos-quit'));
    });

    test('the macOS quit test is local-only and its probe entrypoint '
        'exists', () {
      final test = File(
        'example/chat_app/test/macos_quit_e2e_test.dart',
      ).readAsStringSync();

      expect(test, contains("@Tags(['local-only'])"));
      expect(test, contains("'integration_test/macos_quit_probe.dart'"));
      expect(
        File(
          'example/chat_app/integration_test/macos_quit_probe.dart',
        ).existsSync(),
        isTrue,
      );
    });

    test('speech-to-text rows take WAV, MP3 or FLAC fixtures', () {
      for (final id in ['speech-to-text-smoke', 'web-speech-to-text-smoke']) {
        final row = testMatrixRows.singleWhere((row) => row.id == id);
        expect(row.command, contains('--audio-path <'));
        expect(row.command, contains('.wav|.mp3|.flac>'));
      }
      final web = testMatrixRows.singleWhere(
        (row) => row.id == 'web-speech-to-text-smoke',
      );
      expect(web.covers, contains('WAV, MP3 or FLAC transcription'));
      expect(web.covers, contains('microphone transcription for a WAV'));
    });

    test('native speech-to-text row identifies its default fixture', () {
      final row = testMatrixRows.singleWhere(
        (row) => row.id == 'speech-to-text-smoke',
      );
      expect(
        row.command,
        contains(
          '[--audio-path <fixture.wav|.mp3|.flac> --expect "<expected transcript>"]',
        ),
      );
      expect(
        row.covers,
        contains('test/fixtures/librispeech_dev_clean/1272-128104-0000.wav'),
      );
      expect(
        row.covers,
        contains(
          '799f78ed4beb4de7ceae3a809262d4ce242394342ccd1d58cef7d49dbc2def46',
        ),
      );
      expect(
        row.covers,
        contains(
          'Mr. Quilter is the apostle of the middle classes, and we are glad '
          'to welcome his gospel.',
        ),
      );
    });

    test('speech-to-text-stream-smoke row is registered in testMatrixRows', () {
      final row = testMatrixRows.singleWhere(
        (row) => row.id == 'speech-to-text-stream-smoke',
      );
      expect(row.command, contains('speech-to-text-stream-smoke'));
      expect(row.command, contains('--backend cpu'));
      expect(row.covers, contains('LlamaCppLiveAsrAdapter'));
      expect(row.covers, contains('LLAMADART_STT_STREAM_QUALIFY=1'));
    });

    test('speech-to-text-windowed-smoke row and scenario are registered', () {
      final row = testMatrixRows.singleWhere(
        (row) => row.id == 'speech-to-text-windowed-smoke',
      );
      expect(row.command, contains('speech-to-text-windowed-smoke'));
      expect(row.covers, contains('Qwen3WindowedAsrAdapter'));
      final scenario = buildLocalE2eScenarios().singleWhere(
        (s) => s.name == 'speech-to-text-windowed-smoke',
      );
      expect(scenario.description, contains('Qwen3-ASR windowed'));
    });

    test('macos-mic-asr has a manual platform matrix row', () {
      final row = testMatrixRows.singleWhere(
        (row) => row.id == 'macos-mic-asr',
      );
      expect(row.tier, 'platform');
      expect(row.mode, 'manual local-only');
      expect(row.command, contains('--scenario macos-mic-asr'));
    });

    test('Web speech rows name their scenarios and the WER gate', () {
      final scenarios = buildLocalE2eScenarios().map((s) => s.name).toSet();
      final web = testMatrixRows.singleWhere(
        (row) => row.id == 'web-speech-to-text-smoke',
      );
      expect(web.covers, contains('word error rate'));
      expect(web.covers, contains('isGpuActive()'));
      expect(web.command, contains('-webgpu-smoke'));
      expect(web.command, contains('-mem64-smoke'));
      expect(web.command, contains('-webgpu-mem64-smoke'));
      expect(web.command, isNot(contains('exact-transcript')));
      for (final scenario in [
        'chat-app-web-speech-to-text-webgpu-smoke',
        'chat-app-web-speech-to-text-mem64-smoke',
        'chat-app-web-speech-to-text-webgpu-mem64-smoke',
      ]) {
        expect(scenarios, contains(scenario));
      }

      final lifecycle = testMatrixRows.singleWhere(
        (row) => row.id == 'web-microphone-lifecycle',
      );
      expect(lifecycle.mode, 'local-only');
      expect(
        lifecycle.command,
        contains('--scenario chat-app-web-microphone-lifecycle'),
      );
      expect(scenarios, contains('chat-app-web-microphone-lifecycle'));
      for (final phrase in ['denied', 'discard', 'too-short', 'ends']) {
        expect(lifecycle.covers, contains(phrase));
      }

      final device = testMatrixRows.singleWhere(
        (row) => row.id == 'chat-app-web-microphone-device-smoke',
      );
      expect(device.mode, 'manual/device');
      expect(device.covers, contains('real microphone hardware'));
      expect(device.command, contains('unplug'));

      final doc = File('doc/testing_matrix.md').readAsStringSync();
      for (final id in [
        'web-microphone-lifecycle',
        'chat-app-web-microphone-device-smoke',
      ]) {
        expect(doc, contains('`$id`'));
      }
    });

    test('chat app Chrome lane runs the files AGENTS.md and the docs list', () {
      const files = [
        'test/audio_recording_service_web_test.dart',
        'test/chat_generation_service_test.dart',
        'test/image_generation_screen_test.dart',
        'test/unit_test.dart',
        'test/conversation_state_service_test.dart',
      ];
      final steps =
          (jsonDecode(
                    jsonEncode(
                      loadYaml(
                        File('.github/workflows/ci.yml').readAsStringSync(),
                      ),
                    ),
                  )
                  as Map<String, dynamic>)['jobs']
              .values
              .expand((job) => (job['steps'] as List?) ?? const [])
              .where(
                (step) => '${step['run']}'.contains(
                  '--output-dir "\$RUNNER_TEMP/chat-app-chrome"',
                ),
              )
              .toList();
      expect(steps, hasLength(1));
      final run = '${steps.single['run']}';
      final doc = File('website/docs/examples/chat-app.md').readAsStringSync();
      final agents = File('AGENTS.md').readAsStringSync();
      for (final file in files) {
        expect(run.split(RegExp(r'\s+')), contains(file), reason: 'ci.yml');
        expect(doc, contains(file), reason: 'chat-app.md');
        expect(agents, contains(file), reason: 'AGENTS.md');
      }
      final chromeCommand = RegExp(
        r'--platform chrome ([^\n`]*?)(?:`|\n\n)',
        dotAll: true,
      );
      final listed = chromeCommand.firstMatch(
        agents.replaceAll(RegExp(r'\s*\n\s*'), ' '),
      )!;
      expect(
        RegExp(r'test/\w+\.dart').allMatches(listed.group(1)!).length,
        files.length,
        reason: 'AGENTS.md lists exactly the CI files',
      );
    });

    test('includes targeted physical iOS speech E2E row', () {
      final row = testMatrixRows.singleWhere(
        (row) => row.id == 'physical-ios-speech-e2e',
      );
      expect(row.tier, equals('targeted'));
      expect(row.mode, contains('device'));
      expect(row.covers, contains('physical iOS'));
      expect(row.covers, contains('immutable local artifacts'));
      expect(row.covers, contains('no audio playback'));
      expect(row.covers, contains('llama.cpp Qwen3-ASR'));
      expect(row.covers, contains('LiteRT-LM streaming ASR'));
      expect(row.covers, contains('llama.cpp Qwen3-TTS'));
      expect(row.covers, contains('LiteRT-LM TTS'));
      expect(
        row.command,
        contains('integration_test/physical_ios_speech_e2e_test.dart'),
      );
    });

    test('physical iOS speech row uses wireless-capable Flutter drive', () {
      final row = testMatrixRows.singleWhere(
        (row) => row.id == 'physical-ios-speech-e2e',
      );

      // `flutter test` cannot start a wirelessly tethered physical iOS app.
      // Drive publishes a VM-service port and runs the integration driver.
      expect(row.command, contains('--no-pub'));
      expect(row.command, contains('--publish-port'));
      expect(row.command, contains('--no-start-paused'));
      expect(
        row.command,
        contains(r'--device-vmservice-port="$IOS_SPEECH_DEVICE_VM_PORT"'),
      );
      expect(
        row.command,
        contains(r'--host-vmservice-port="$IOS_SPEECH_HOST_VM_PORT"'),
      );
      expect(
        row.command,
        contains('--driver=test_driver/integration_test.dart'),
      );
      expect(
        row.command,
        contains('--target=integration_test/physical_ios_speech_e2e_test.dart'),
      );
      expect(
        row.command,
        contains('--timeout=21600'),
        reason: 'The drive host must allow the target\'s six-hour timeout.',
      );
      expect(row.command, contains('cd example/chat_app'));
      expect(row.command, contains('flutter drive'));
      expect(row.command, isNot(contains('flutter test')));
      expect(row.command, isNot(contains('--run-skipped')));
      expect(row.command, isNot(contains(' --no-uninstall ')));
      expect(
        row.command,
        isNot(contains('--no-uninstall-first')),
        reason: '`uninstall-first` is a flutter run flag, not a drive flag.',
      );
    });

    test('physical iOS speech row documents app-cache relative paths', () {
      final row = testMatrixRows.singleWhere(
        (row) => row.id == 'physical-ios-speech-e2e',
      );

      // Installing rotates the data-container UUID, so an operator who pins
      // absolute container paths gets unreadable artifacts.
      expect(row.useWhen, contains('@appcache/'));
      expect(row.useWhen, contains('data-container UUID'));
      expect(row.useWhen, contains('absolute'));
    });

    test('physical iOS speech row targets a physical device only', () {
      final row = testMatrixRows.singleWhere(
        (row) => row.id == 'physical-ios-speech-e2e',
      );

      expect(row.command, contains(r'-d "$PHYSICAL_IOS_DEVICE_ID"'));
      expect(row.command, isNot(contains('<physical-ios-device-id>')));
      expect(row.command, isNot(matches(RegExp(r'(^|\s)<[^>]+>'))));
      expect(row.command.toLowerCase(), isNot(contains('simulator')));
      expect(row.command.toLowerCase(), isNot(contains('http://')));
      expect(row.command.toLowerCase(), isNot(contains('https://')));
      expect(row.command.toLowerCase(), isNot(contains('playback')));
      expect(row.command.toLowerCase(), isNot(contains('--run-skipped-if')));
      expect(row.command, isNot(contains('/Containers/Data/Application/')));
      expect(
        row.command,
        isNot(
          matches(
            RegExp(
              r'[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-'
              r'[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}',
            ),
          ),
        ),
        reason: 'The command must never pin an install-specific container ID.',
      );
      expect(row.covers.toLowerCase(), isNot(contains('simulator')));
    });

    test('physical iOS speech row passes every required dart define', () {
      final row = testMatrixRows.singleWhere(
        (row) => row.id == 'physical-ios-speech-e2e',
      );

      const requiredDefines = <String>[
        'IOS_SPEECH_QWEN3_ASR_MODEL_PATH',
        'IOS_SPEECH_QWEN3_ASR_MODEL_SHA256',
        'IOS_SPEECH_QWEN3_ASR_MMPROJ_PATH',
        'IOS_SPEECH_QWEN3_ASR_MMPROJ_SHA256',
        'IOS_SPEECH_ASR_AUDIO_PATH',
        'IOS_SPEECH_ASR_AUDIO_SHA256',
        'IOS_SPEECH_ASR_EXPECTED_TRANSCRIPT',
        'IOS_SPEECH_MIC_DURATION_SECONDS',
        'IOS_SPEECH_MIC_EXPECTED_TRANSCRIPT',
        'IOS_SPEECH_LITERT_ASR_MODEL_PATH',
        'IOS_SPEECH_LITERT_ASR_MODEL_SHA256',
        'IOS_SPEECH_LITERT_ASR_TOKENIZER_PATH',
        'IOS_SPEECH_LITERT_ASR_TOKENIZER_SHA256',
        'IOS_SPEECH_LITERT_ASR_PRESET',
        'IOS_SPEECH_LITERT_ASR_AUDIO_PATH',
        'IOS_SPEECH_LITERT_ASR_AUDIO_SHA256',
        'IOS_SPEECH_LITERT_ASR_EXPECTED_TRANSCRIPT',
        'IOS_SPEECH_QWEN3_TTS_MODEL_PATH',
        'IOS_SPEECH_QWEN3_TTS_MODEL_SHA256',
        'IOS_SPEECH_QWEN3_TTS_MMPROJ_PATH',
        'IOS_SPEECH_QWEN3_TTS_MMPROJ_SHA256',
        'IOS_SPEECH_TTS_TEXT',
        'IOS_SPEECH_TTS_OUTPUT_PATH',
        'IOS_SPEECH_TTS_EXPECTED_TRANSCRIPT',
        'IOS_SPEECH_LITERT_LM_MODEL_PATH',
        'IOS_SPEECH_LITERT_LM_MODEL_SHA256',
      ];

      for (final define in requiredDefines) {
        expect(
          row.command,
          contains('--dart-define=$define='),
          reason: 'Command must pass $define.',
        );
        expect(
          row.command,
          contains('--dart-define=$define="\$$define"'),
          reason: 'Command must quote the operator-provided value for $define.',
        );
      }
      expect(
        '--dart-define='.allMatches(row.command).length,
        equals(requiredDefines.length),
        reason: 'Command must not pass unknown or duplicated defines.',
      );
    });

    test('includes explicit platform coverage rows', () {
      final ids = testMatrixRows.map((row) => row.id).toSet();

      expect(ids, contains('linux-x64-ci-runtime'));
      expect(ids, contains('linux-arm64-runtime-smoke'));
      expect(ids, contains('windows-x64-ci-runtime'));
      expect(ids, contains('windows-arm64-hook-coverage'));
      expect(ids, contains('macos-arm64-runtime-smoke'));
      expect(ids, contains('macos-x64-runtime-smoke'));
      expect(ids, contains('ios-arm64-device-smoke'));
      expect(ids, contains('ios-simulator-smoke'));
      expect(ids, contains('android-arm64-device-smoke'));
      expect(ids, contains('android-x64-emulator-smoke'));
      expect(ids, contains('web-chrome-runtime-smoke'));
    });

    test('includes release gate for companion pub packages', () {
      final releaseTable = formatTestMatrix(tier: 'release');

      expect(releaseTable, contains('release-companion-pub-gate'));
      expect(releaseTable, contains('publish_companion_pubdev.yml'));
      expect(releaseTable, contains('pub.dev/api/packages'));
    });

    test('includes high-risk adversarial review rows', () {
      final highRiskTable = formatTestMatrix(tier: 'high-risk');

      expect(highRiskTable, contains('high-risk-exact-head-independent-qa'));
      expect(highRiskTable, contains('structured-output-adversarial'));
      expect(highRiskTable, contains('production-branch deletion'));
      expect(highRiskTable, contains('compiled grammar acceptance/rejection'));
      expect(highRiskTable, contains('auto/required/none tool choice'));
      expect(highRiskTable, contains('pipeline-only'));
      expect(highRiskTable, isNot(contains('root-vm')));
    });

    test('formats PR evidence template with matrix ids', () {
      final template = formatPrEvidenceTemplate(tier: 'essential');

      expect(template, contains('| Matrix row |'));
      expect(template, contains('`root-vm`'));
      expect(template, contains('PASS / FAIL / N/A'));
      expect(template, isNot(contains('`android-arm64-device-smoke`')));
    });

    test('formats targeted matrix table with commands', () {
      final table = formatTestMatrix(tier: 'targeted');

      expect(table, contains('| ID | Tier | Mode |'));
      expect(table, contains('gguf-chat-features-smoke'));
      expect(table, contains('llama-cpp-chat-template-smoke'));
      expect(
        table,
        contains(
          'run_local_e2e.dart --scenario llama-cpp-speculative-benchmark',
        ),
      );
      expect(
        table,
        contains(
          '--draft-model-path <draft.gguf> --backend cpu '
          '--speculative-cases baseline,draft-dspark,ngram-simple,ngram-map-k,'
          'ngram-map-k4v,ngram-mod,ngram-cache,mixed-ngram',
        ),
      );
      expect(
        table,
        contains(
          '--draft-token-max 1,2 --ngram-size-m 8,16 --benchmark-warmups 1',
        ),
      );
      expect(
        table,
        contains(
          '--ngram-cache-build-static-path /tmp/llamadart-ngram-cache.bin',
        ),
      );
      expect(
        table,
        contains('External draft-model strategies require --draft-model-path'),
      );
      expect(table, contains('bundled MTP omits it'));
      expect(table, contains('ngram-cache can use'));
      expect(table, isNot(contains('LLAMADART_MTP_BENCHMARK')));
      expect(table, isNot(contains('llama_cpp_mtp_benchmark.dart')));
      expect(table, contains('run_local_e2e.dart'));
      expect(table, isNot(contains('static-format-analyze')));
    });

    test('formats platform matrix table separately from targeted rows', () {
      final table = formatTestMatrix(tier: 'platform');

      expect(table, contains('linux-x64-ci-runtime'));
      expect(table, contains('ios-arm64-device-smoke'));
      expect(table, contains('web-chrome-runtime-smoke'));
      expect(table, contains('validation-speech-nemotron-omni-stt'));
      expect(table, isNot(contains('gguf-chat-features-smoke')));
    });
  });
}
