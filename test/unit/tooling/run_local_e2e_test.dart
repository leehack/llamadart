@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:test/test.dart';
import 'package:yaml/yaml.dart';

import '../../../tool/audio_chat_smoke_support.dart';
import '../../../tool/testing/run_local_e2e.dart';
import '../../../tool/testing/validation/hexagon.dart' as hexagon;

void main() {
  test('RPC smoke builds the pinned worker before testing offload', () async {
    final result = await runLocalE2e(
      [
        '--scenario',
        'rpc-offload-smoke',
        '--model-path',
        '/models/stories15M.gguf',
        '--dry-run',
      ],
      projectRoot: '/repo',
      environment: {'LLAMADART_LLAMA_CPP_SRC': '/llama.cpp'},
      displayShell: LocalE2eDisplayShell.posix,
    );
    expect(result.exitCode, 0, reason: result.stderr);
    expect(
      result.stdout.replaceAll(r'\', '/'),
      stringContainsInOrder([
        'build_llama_cpp_rpc_smoke.sh /llama.cpp',
        '/repo/.dart_tool/rpc-smoke',
        'LLAMADART_RPC_MODEL=/models/stories15M.gguf',
        '--run-skipped -t local-only test/e2e/backends/llama_cpp_rpc_e2e_test.dart',
      ]),
    );
  });

  test(
    'web state reload dry run forwards the model and orders the fixture steps',
    () async {
      final result = await runLocalE2e(
        [
          '--scenario',
          'web-state-bytes-reload',
          '--model-path',
          '/models/stories15M.gguf',
          '--port',
          '8654',
          '--python',
          'python3',
          '--dry-run',
        ],
        projectRoot: '/repo',
        displayShell: LocalE2eDisplayShell.posix,
      );
      expect(result.exitCode, 0, reason: result.stderr);
      expect(
        result.stdout,
        stringContainsInOrder([
          'scripts/fetch_webgpu_bridge_assets.sh',
          'test/e2e/webgpu/fixtures/state_bytes_reload.dart',
          'serve_static_with_headers.dart --port 8654',
          'python3 tool/testing/playwright_web_state_bytes_reload.py '
              'http://127.0.0.1:8654 --model-path /models/stories15M.gguf',
        ]),
      );
    },
  );

  group('web-safari-cache-warm-reload URL policy', () {
    const publicUrl = 'https://example.com/model.gguf';
    const hf = 'https://huggingface.co/unsloth/Qwen3.5-0.8B-GGUF/resolve/main';
    const cases = <String, bool>{
      publicUrl: true,
      'HTTPS://EXAMPLE.COM/model.gguf': true,
      'https://example.com': true,
      'https://example.com?download=true': true,
      'http://127.0.0.1:7358/model.gguf': true,
      'http://[::1]:7358/model.gguf': true,
      'http://[2001:db8::0001]/model.gguf': true,
      'https://[0000::1]/m': true,
      'https://[::0000]/m': true,
      'https://[0000:0001:0002:0003:0004:0005:0006:0007]/m': true,
      'https://[00001::1]/m': false,
      'https://[::00001]/m': false,
      'http://[::ffff:127.0.0.1]/model.gguf': true,
      'http://[abc]/model.gguf': false,
      'http://[127.0.0.1]/model.gguf': false,
      'http://[::ffff:127.00.0.1]/model.gguf': false,
      'http://[::ffff:127.0.0.01]/model.gguf': false,
      'http://[2001::1::2]/model.gguf': false,
      'https://[1:2:3:4:5:6:7::8]/m': false,
      'https://[DCEC:8:EbEb:528E:2:ec2f:a5::B]/m': false,
      'http://[::1]extra/model.gguf': false,
      '$hf/Qwen3.5-0.8B-Q4_K_M.gguf?download=true': true,
      '$hf/mmproj-F16.gguf?DOWNLOAD=TRUE': true,
      '$publicUrl?download=TRUE': true,
      '$publicUrl?download=1': true,
      '$publicUrl?': false,
      '$publicUrl?download': false,
      '$publicUrl?download=true&x=1': false,
      '$publicUrl?%64ownload=true': false,
      '$publicUrl?download=%74rue': false,
      '$publicUrl?download=%31': false,
      '$publicUrl?download=true?': false,
      '$publicUrl?token=sentinel_secret': false,
      '$publicUrl?download=true&token=sentinel_secret': false,
      '$publicUrl?X-Amz-Signature=sentinel_secret': false,
      '$publicUrl?X-Goog-Signature=sentinel_secret': false,
      '$publicUrl?Expires=1700000000&Signature=sentinel_secret&Key-Pair-Id=K123':
          false,
      '$publicUrl?jwt=sentinel_secret': false,
      '$publicUrl?download=sentinel_secret': false,
      '$publicUrl?sentinel_secret': false,
      '$publicUrl?download=true#sentinel_secret': false,
      '$publicUrl#sentinel_secret': false,
      '$publicUrl#': false,
      'https://user:sentinel_secret@example.com/model.gguf': false,
      'https://:sentinel_secret@example.com/model.gguf': false,
      'https://@example.com/model.gguf': false,
      'https://example.com/m@del.gguf': false,
      r'https://example.com\model.gguf': false,
      'https://example.com：80/model.gguf': false,
      'https://exámple.com/model.gguf': false,
      'https://example.com/modèle.gguf': false,
      'https://example.com:0/model.gguf': false,
      'https://example.com:1/model.gguf': true,
      'https://example.com:65535/model.gguf': true,
      'https://example.com:65536/model.gguf': false,
      'https://example.com:080/model.gguf': true,
      'https://example.com:000080/model.gguf': false,
      'https://example.com:abc/model.gguf': false,
      'https://example.com:/model.gguf': false,
      'https://example%2ecom/model.gguf': false,
      'ftp://example.com/model.gguf': false,
      'file:///tmp/model.gguf': false,
      'https:///model.gguf': false,
      '': false,
      ' $publicUrl': false,
      '$publicUrl ': false,
      '$publicUrl\n': false,
      '$publicUrl\x7f': false,
    };
    final python = Platform.isWindows ? 'python' : 'python3';
    final script = File('tool/testing/safari_cache_warm_reload.py').absolute;
    late Directory temp;

    setUpAll(() async {
      temp = await Directory.systemTemp.createTemp('w1-5-web-cache-url-');
    });
    tearDownAll(() => temp.delete(recursive: true));

    for (final entry in cases.entries) {
      test('agrees on ${jsonEncode(entry.key)}', () async {
        final url = entry.key;
        for (final option in ['--model-url', '--mmproj-url']) {
          final artifacts = [
            '--model-url',
            option == '--model-url' ? url : publicUrl,
            '--mmproj-url',
            option == '--mmproj-url' ? url : publicUrl,
          ];
          final dart = await runLocalE2e([
            '--scenario',
            'web-safari-cache-warm-reload',
            ...artifacts,
            '--dry-run',
          ], displayShell: LocalE2eDisplayShell.posix);
          final probe = await Process.run(python, [
            '-B',
            script.path,
            ...artifacts,
            '--bridge-tag',
            'fixture',
            '--manifest-sha256',
            '00',
          ], workingDirectory: temp.path);

          final pythonStderr = probe.stderr as String;
          final pythonAccepted = pythonStderr.contains('manifest.json');
          expect(probe.exitCode, 1, reason: pythonStderr);
          expect(probe.stdout, isEmpty);
          expect(pythonAccepted, entry.value, reason: pythonStderr);
          expect(dart.exitCode, pythonAccepted ? 0 : 64, reason: dart.stderr);
          if (pythonAccepted) {
            expect(dart.stdout, contains('safari_cache_warm_reload.py'));
            expect(dart.stdout, contains(url));
          } else {
            expect(pythonStderr, contains('without credentials'));
            expect(dart.stdout, isEmpty);
            if (url.isNotEmpty) {
              expect(dart.stderr, contains('without credentials'));
              expect(dart.stderr, isNot(contains(url)));
              expect(pythonStderr, isNot(contains(url)));
            }
            expect(dart.stderr, isNot(contains('sentinel_secret')));
            expect(pythonStderr, isNot(contains('sentinel_secret')));
          }
        }
      });
    }

    test(
      'stages a public download and rejects a private query before GET',
      () async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        final requests = <String>[];
        server.listen((request) async {
          requests.add(request.uri.query);
          request.response.write('GGUFfixture');
          await request.response.close();
        });
        final probe = await Process.run(
          python,
          [
            '-B',
            '-c',
            '''
from os import environ
from pathlib import Path
from safari_cache_warm_reload import stage_artifact

root = Path(environ["SAFARI_CACHE_TEST_STAGING"])
url = environ["SAFARI_CACHE_TEST_URL"]
try:
    stage_artifact("model", None, url + "?token=sentinel_secret", root)
except ValueError as error:
    print(error)
else:
    raise AssertionError("Private query was accepted")
name, path, _ = stage_artifact("model", None, url + "?download=true", root)
assert name == "model.gguf"
assert path.read_bytes() == b"GGUFfixture"
''',
          ],
          environment: {
            'PYTHONPATH': script.parent.path,
            'SAFARI_CACHE_TEST_STAGING': temp.path,
            'SAFARI_CACHE_TEST_URL':
                'http://127.0.0.1:${server.port}/model.gguf',
          },
        );
        expect(probe.exitCode, 0, reason: probe.stderr as String);
        expect(probe.stdout, contains('without credentials'));
        expect(probe.stdout, isNot(contains('sentinel_secret')));
        expect(requests, ['download=true']);
      },
    );
  });

  test('retired local E2E scenarios and scripts stay removed', () {
    final scenarioNames = buildLocalE2eScenarios().map(
      (scenario) => scenario.name,
    );
    for (final name in const [
      'bridge-smoke',
      'litert-lm-v1-asr-smoke',
      'litert-lm-v1-service',
      'litert-lm-v1-json-schema',
      'litert-lm-v1-thinking-budget',
      'webgpu-multimodal-regression',
    ]) {
      expect(scenarioNames, isNot(contains(name)), reason: name);
    }

    // Step builders can require real inputs before exposing their commands.
    final runner = File('tool/testing/run_local_e2e.dart').readAsStringSync();
    for (final script in const [
      'playwright_bridge_smoke.py',
      'playwright_qwen_cpu_multimodal_smoke.py',
      'playwright_qwen_harness.py',
      'run_webgpu_multimodal_regression_gate.sh',
    ]) {
      expect(
        File('tool/testing/$script').existsSync(),
        isFalse,
        reason: script,
      );
      expect(runner.contains(script), isFalse, reason: script);
    }
  });

  const macosMicArgs = [
    '--scenario',
    'macos-mic-asr',
    '--model-preset',
    'qwen',
    '--model-path',
    'model.gguf',
    '--mmproj-path',
    'proj.gguf',
  ];

  test(
    'dry run selects the interactive harness and leaves profiles explicit',
    () async {
      final result = await runLocalE2e([
        ...macosMicArgs,
        '--dry-run',
      ], projectRoot: '/repo');
      expect(result.exitCode, 0);
      expect(result.stdout, contains('bin/llamadart_macos_mic_asr.dart'));
      expect(result.stdout, contains('--profile qwen'));
      final invalid = await runLocalE2e([
        ...macosMicArgs,
        '--audio-path',
        'file.wav',
        '--dry-run',
      ]);
      expect(invalid.exitCode, 64);
      for (final simulated in [false, true]) {
        final result = await runLocalE2e(
          [
            ...macosMicArgs,
            if (simulated) ...[
              '--audio-path',
              'file.wav',
              '--expect',
              'a red bike',
            ],
          ],
          foregroundStepRun: (step) async {
            expect(step.inheritStdio, !simulated);
            expect(step.arguments.contains('--audio'), simulated);
            return ProcessResult(0, 0, '', '');
          },
        );
        expect(result.exitCode, 0, reason: result.stderr);
      }
    },
  );

  test('macos-mic-asr rejects --expect without --audio-path', () async {
    final result = await runLocalE2e([
      ...macosMicArgs,
      '--expect',
      'a red bike',
      '--dry-run',
    ], projectRoot: '/repo');
    expect(result.exitCode, 64);
    expect(
      result.stderr,
      contains('accepts --audio-path and --expect together'),
    );
  });

  group('Gemma 4 grammar sampling scenario', () {
    const args = ['--scenario', 'gemma4-grammar-sampling'];

    test('shows the benchmark and optional settings in dry-run', () async {
      final result = await runLocalE2e(
        [...args, '--model-path', 'fixtures/gemma 4.gguf', '--dry-run'],
        projectRoot: '/repo',
        displayShell: LocalE2eDisplayShell.posix,
        environment: {
          'LLAMADART_GRAMMAR_BENCH_JSON': 'reports/grammar.jsonl',
          'LLAMADART_GRAMMAR_BENCH_THINKING': '0',
          'LLAMADART_GRAMMAR_BENCH_QWEN3': '1',
        },
      );
      expect(result.exitCode, 0, reason: result.stderr);
      expect(
        result.stdout,
        contains("LLAMADART_GEMMA4_GRAMMAR_MODEL='fixtures/gemma 4.gguf'"),
      );
      expect(
        result.stdout,
        contains('LLAMADART_GRAMMAR_BENCH_JSON=reports/grammar.jsonl'),
      );
      expect(result.stdout, contains('LLAMADART_GRAMMAR_BENCH_THINKING=0'));
      expect(result.stdout, contains('LLAMADART_GRAMMAR_BENCH_QWEN3=1'));
      expect(
        result.stdout,
        contains(
          'dart test -p vm -j 1 --run-skipped '
          'test/e2e/backends/llama_cpp_grammar_top_k_e2e_test.dart '
          '--reporter expanded',
        ),
      );
      expect(result.stdout, contains('fresh temp directory'));
    });

    test('requires an existing model before starting a real run', () async {
      final missingPath = await runLocalE2e([...args, '--dry-run']);
      expect(missingPath.exitCode, 64);
      expect(missingPath.stderr, contains('--model-path is required'));

      final root = Directory.systemTemp.createTempSync('grammar_runner_');
      addTearDown(() => root.deleteSync(recursive: true));
      Future<ProcessResult> run(LocalE2eCommandStep step) async {
        expect(step.isolateSystemTemp, isTrue);
        expect(step.environment, {
          'LLAMADART_GEMMA4_GRAMMAR_MODEL': 'model.gguf',
        });
        return ProcessResult(0, 0, '', '');
      }

      final modelArgs = [...args, '--model-path', 'model.gguf'];
      final missingFile = await runLocalE2e(
        modelArgs,
        projectRoot: root.path,
        foregroundStepRun: (_) async =>
            fail('Started without an existing model'),
      );
      expect(missingFile.exitCode, 64);
      expect(missingFile.stderr, contains('existing GGUF'));

      File.fromUri(root.uri.resolve('model.gguf')).createSync();
      final present = await runLocalE2e(
        modelArgs,
        projectRoot: root.path,
        environment: {},
        foregroundStepRun: run,
      );
      expect(present.exitCode, 0, reason: present.stderr);
    });
  });

  group('default native consumer AOT scenario', () {
    const identity = {
      'LLAMADART_DEFAULT_AOT_EXPECTED_SHA':
          '1111111111111111111111111111111111111111',
      'LLAMADART_DEFAULT_AOT_EXPECTED_NATIVE_TAG': 'v0.8.0-2',
      'LLAMADART_DEFAULT_AOT_MODEL_PATH': '/local/Qwen fixture.gguf',
      'LLAMADART_DEFAULT_AOT_OUTPUT_ROOT': '/local/fresh evidence',
    };
    test(
      'list and outer dry-run never execute the qualification driver',
      () async {
        Future<ProcessResult> forbidden(LocalE2eCommandStep step) async {
          fail('list/dry-run must not launch ${step.executable}');
        }

        final listed = await runLocalE2e(
          ['--list'],
          projectRoot: '/repo',
          environment: {},
          foregroundStepRun: forbidden,
        );
        expect(listed.stdout, contains('native-default-consumer-aot'));
        final inspected = await runLocalE2e(
          ['--scenario', 'native-default-consumer-aot', '--dry-run'],
          projectRoot: '/repo',
          environment: {},
          foregroundStepRun: forbidden,
        );
        expect(inspected.exitCode, 0);
        expect(
          inspected.stdout,
          contains('native_default_consumer_qualification/qualify.py'),
        );
        for (final variable in identity.keys) {
          expect(inspected.stdout, contains('<$variable>'));
        }
      },
    );
    test('execution requires independent identity', () async {
      Future<ProcessResult> forbidden(LocalE2eCommandStep step) async {
        fail('invalid input must not launch ${step.executable}');
      }

      for (final missing in identity.keys) {
        final result = await runLocalE2e(
          ['--scenario', 'native-default-consumer-aot'],
          projectRoot: '/repo',
          environment: {...identity}..remove(missing),
          foregroundStepRun: forbidden,
        );
        expect(result.exitCode, 64);
      }
      for (final malformed in [
        'BAD',
        '0000000000000000000000000000000000000000',
      ]) {
        final result = await runLocalE2e(
          ['--scenario', 'native-default-consumer-aot'],
          projectRoot: '/repo',
          environment: {
            ...identity,
            'LLAMADART_DEFAULT_AOT_EXPECTED_SHA': malformed,
          },
          foregroundStepRun: forbidden,
        );
        expect(result.exitCode, 64);
      }
      final wrongTag = await runLocalE2e(
        ['--scenario', 'native-default-consumer-aot'],
        projectRoot: '/repo',
        environment: {
          ...identity,
          'LLAMADART_DEFAULT_AOT_EXPECTED_NATIVE_TAG': 'v0.8.0-1',
        },
        foregroundStepRun: forbidden,
      );
      expect(wrongTag.exitCode, 64);
    });

    for (final tag in [
      'v0.8.0-2',
      'v1.0.0',
      'v1.0.0-1',
      'v1.0.0-2',
      'v1.0.0-3',
      'v1.0.0-4',
      'v1.1.0',
      'v1.1.0-1',
      'v1.1.0-2',
      'v1.1.0-3',
      'v1.1.0-4',
      'v1.1.0-5',
      'v1.1.0-6',
      'v1.1.1',
      'v1.1.1-1',
      'v1.1.1-2',
      'v1.1.1-3',
      'v1.1.1-4',
      'v1.1.1-5',
      'v1.1.1-6',
      'v1.2.0',
      'v1.2.0-1',
      'v1.2.0-2',
      'v1.2.0-3',
      'v1.2.0-5',
      'v1.2.0-6',
      'v1.2.0-7',
      'v1.2.0-8',
      'v1.3.0',
    ]) {
      test('execution forwards $tag and opaque paths as argv', () async {
        var launches = 0;
        final actual = await runLocalE2e(
          ['--scenario', 'native-default-consumer-aot'],
          projectRoot: '/repo',
          environment: {
            ...identity,
            'LLAMADART_DEFAULT_AOT_EXPECTED_NATIVE_TAG': tag,
          },
          foregroundStepRun: (step) async {
            launches++;
            expect(step.workingDirectory, '/repo');
            expect(step.background, isFalse);
            expect(step.environment, {'PYTHONDONTWRITEBYTECODE': '1'});
            expect(step.arguments, [
              'test/fixtures/native_default_consumer_qualification/qualify.py',
              '--core-root',
              '/repo',
              '--expected-core-sha',
              identity['LLAMADART_DEFAULT_AOT_EXPECTED_SHA'],
              '--expected-native-tag',
              tag,
              '--model',
              '/local/Qwen fixture.gguf',
              '--output',
              '/local/fresh evidence',
            ]);
            return ProcessResult(1, 7, '', 'synthetic qualification failure');
          },
        );
        expect(actual.exitCode, 7, reason: actual.stderr);
        expect(launches, 1);
      });
    }
  });
  test(
    'foreground steps can isolate the child system temp directory',
    () async {
      final fixture = Directory.systemTemp.createTempSync('local-e2e-fixture-');
      addTearDown(() => fixture.deleteSync(recursive: true));
      final child = File('${fixture.path}/temp.dart')
        ..writeAsStringSync('''
import 'dart:io';

void main() {
  final path = Platform.environment[Platform.isWindows ? 'TEMP' : 'TMPDIR'];
  if (path == null || !Directory(path).existsSync()) exit(1);
  if (Platform.isWindows && Platform.environment['TMP'] != path) exit(2);
  stdout.writeln(path);
}
''');
      final result = await runLocalE2eForegroundStep(
        LocalE2eCommandStep(
          executable: Platform.resolvedExecutable,
          arguments: [child.path],
          workingDirectory: fixture.path,
          description: 'Inspect child system temp',
          environment: {
            if (Platform.isWindows) ...{
              'TEMP': fixture.path,
              'TMP': fixture.path,
            } else
              'TMPDIR': fixture.path,
          },
          isolateSystemTemp: true,
        ),
      );
      expect(result.exitCode, 0, reason: result.stderr.toString());
      final childTemp = (result.stdout as String).trim();
      expect(childTemp, contains('llamadart_local_e2e_'));
      expect(Directory(childTemp).existsSync(), isFalse);
    },
  );

  group('foreground output decoding', () {
    late Directory directory;
    late File child;
    late File nativeDiagnostic;
    const nativePrefix =
        'llama_model_loader: - kv  19:                      '
        'tokenizer.ggml.merges arr[str,63683]   = '
        '["Ċ Ċ", "Ċ ĊĊ", "ĊĊ Ċ", "Ċ ';

    setUp(() {
      directory = Directory.systemTemp.createTempSync('local-e2e-output-');
      // Native v0.8.0 cuts this metadata preview inside the final Ċ.
      nativeDiagnostic = File('${directory.path}/native-diagnostic.bin')
        ..writeAsBytesSync([
          ...utf8.encode(nativePrefix),
          0xc4,
          ...ascii.encode('...\n'),
        ]);
      child = File('${directory.path}/output.dart')
        ..writeAsStringSync(r'''
import 'dart:io';
Future<void> main(List<String> args) async {
  final output = args[0] == 'stdout' ? stdout : stderr;
  final bytes = switch (args[1]) {
    'malformed' => [0xe2, 0x21],
    'truncated' => [0xe2, 0x82],
    'native-metadata' => File(args[3]).readAsBytesSync(),
    'unicode' => [0xe2, 0x82, 0xac, 0xf0, 0x9f, 0x8c, 0xb2],
    _ => systemEncoding.encode('native café'),
  };
  output.add(bytes.sublist(0, 1));
  await output.flush();
  await Future<void>.delayed(const Duration(milliseconds: 20));
  output.add(bytes.sublist(1));
  await output.flush();
  exit(int.parse(args[2]));
}
''');
    });

    tearDown(() => directory.deleteSync(recursive: true));

    LocalE2eCommandStep step(
      String stream,
      String mode,
      int exitCode, {
      Encoding stdoutEncoding = systemEncoding,
    }) => LocalE2eCommandStep(
      workingDirectory: directory.path,
      executable: Platform.resolvedExecutable,
      arguments: [child.path, stream, mode, '$exitCode', nativeDiagnostic.path],
      description: 'Child output fixture',
      foregroundStdoutEncoding: stdoutEncoding,
    );

    for (final stream in ['stdout', 'stderr']) {
      for (final mode in ['malformed', 'truncated', 'native-metadata']) {
        for (final exitCode in [0, 7]) {
          test('$mode $stream diagnostics preserve exit $exitCode', () async {
            final result = await runLocalE2e(
              ['--scenario', 'gguf-stop-sequences'],
              projectRoot: directory.path,
              foregroundStepRun: (_) =>
                  runLocalE2eForegroundStep(step(stream, mode, exitCode)),
            );
            expect(result.exitCode, exitCode);
            final expected = switch (mode) {
              'native-metadata' =>
                Platform.isWindows
                    ? systemEncoding.decode(nativeDiagnostic.readAsBytesSync())
                    : '$nativePrefix\uFFFD...\n',
              _ =>
                Platform.isWindows
                    ? systemEncoding.decode([
                        0xe2,
                        mode == 'malformed' ? 0x21 : 0x82,
                      ])
                    : mode == 'malformed'
                    ? '\uFFFD!'
                    : '\uFFFD',
            };
            expect(result.stdout, contains(expected));
            expect(result.stderr, isEmpty);
          });
        }
      }

      test('$stream retains the platform encoding', () async {
        final result = await runLocalE2eForegroundStep(
          step(stream, 'system', 0),
        );
        expect(result.exitCode, 0);
        expect(
          stream == 'stdout' ? result.stdout : result.stderr,
          systemEncoding.decode(systemEncoding.encode('native café')),
        );
      });

      test(
        'split UTF-8 $stream stays intact',
        () async {
          final result = await runLocalE2eForegroundStep(
            step(stream, 'unicode', 0, stdoutEncoding: utf8),
          );
          expect(result.exitCode, 0);
          expect(stream == 'stdout' ? result.stdout : result.stderr, '€🌲');
        },
        skip: stream == 'stderr' && Platform.isWindows
            ? 'Windows diagnostics use the system code page tested above.'
            : false,
      );
    }

    test('explicit UTF-8 stdout rejects a malformed protocol', () async {
      final result = await runLocalE2e(
        ['--scenario', 'qwen3-litert-cpu-unicode', '--model-path', '/fixture'],
        projectRoot: directory.path,
        foregroundStepRun: (command) {
          expect(command.foregroundStdoutEncoding, same(utf8));
          return runLocalE2eForegroundStep(
            step(
              'stdout',
              'malformed',
              0,
              stdoutEncoding: command.foregroundStdoutEncoding,
            ),
          );
        },
      );
      expect(result.exitCode, 1);
      expect(result.stderr, contains('FormatException'));
    });

    test('explicit UTF-8 stdout still tolerates stderr diagnostics', () async {
      final result = await runLocalE2eForegroundStep(
        step('stderr', 'malformed', 0, stdoutEncoding: utf8),
      );
      expect(result.exitCode, 0);
      expect(result.stdout, isEmpty);
      expect(result.stderr, isNotEmpty);
    });

    test('an explicit stdout codec is retained', () async {
      final result = await runLocalE2eForegroundStep(
        step('stdout', 'malformed', 0, stdoutEncoding: latin1),
      );
      expect(result.exitCode, 0);
      expect(result.stdout, 'â!');
    });

    test(
      'the CLI uses diagnostic decoding and strict protocol decoding',
      () async {
        final runner = File('tool/testing/run_local_e2e.dart').absolute;
        final packages = File('.dart_tool/package_config.json').absolute.path;
        final shim = File('${directory.path}/dart');
        String quote(String value) => "'${value.replaceAll("'", "'\\''")}'";
        for (final stream in ['stdout', 'stderr']) {
          for (final exitCode in [0, 7]) {
            shim.writeAsStringSync(
              '#!/bin/sh\nexec ${quote(Platform.resolvedExecutable)} '
              '${quote(child.path)} $stream malformed $exitCode\n',
            );
            expect((await Process.run('chmod', ['+x', shim.path])).exitCode, 0);
            final result = await Process.run(
              Platform.resolvedExecutable,
              [
                '--packages=$packages',
                runner.path,
                '--scenario',
                'gguf-stop-sequences',
              ],
              workingDirectory: directory.path,
              environment: {
                'PATH': '${directory.path}:${Platform.environment['PATH']}',
              },
            );
            expect(result.exitCode, exitCode);
            expect(result.stdout, contains('\uFFFD!'));
            expect(result.stderr, isEmpty);
          }
        }
        shim.writeAsStringSync(
          '#!/bin/sh\nexec ${quote(Platform.resolvedExecutable)} '
          '${quote(child.path)} stdout malformed 0\n',
        );
        final protocol = await Process.run(
          Platform.resolvedExecutable,
          [
            '--packages=$packages',
            runner.path,
            '--scenario',
            'qwen3-litert-cpu-unicode',
            '--model-path',
            '/fixture',
          ],
          workingDirectory: directory.path,
          environment: {
            'PATH': '${directory.path}:${Platform.environment['PATH']}',
          },
        );
        expect(protocol.exitCode, 1);
        expect(protocol.stderr, contains('FormatException'));
      },
      skip: Platform.isWindows ? 'Uses a POSIX executable shim.' : false,
      // Compiles and runs the CLI five times in a row.
      timeout: const Timeout(Duration(minutes: 2)),
    );

    test('process launch errors remain failures', () async {
      final missing = LocalE2eCommandStep(
        workingDirectory: directory.path,
        executable: '${directory.path}/missing-executable',
        arguments: const [],
        description: 'Missing executable',
      );
      await expectLater(
        runLocalE2eForegroundStep(missing),
        throwsA(isA<ProcessException>()),
      );
      final result = await runLocalE2e(
        ['--scenario', 'gguf-stop-sequences'],
        projectRoot: directory.path,
        foregroundStepRun: (_) => runLocalE2eForegroundStep(missing),
      );
      expect(result.exitCode, 1);
      expect(result.stderr, contains('ProcessException'));
    });
  });

  test(
    'native JSON Schema scenario consumes the maintained test, local model and backend',
    () async {
      const scenario = 'litert-lm-json-schema';
      const model = '/local/corrected-Qwen3.litertlm';
      const target = 'test/e2e/backends/litert_lm_json_schema_e2e_test.dart';
      final listed = await runLocalE2e(['--list'], projectRoot: '/repo');
      expect(listed.exitCode, 0);
      expect(listed.stdout, contains(scenario));
      final steps = <LocalE2eCommandStep>[];
      Future<ProcessResult> capture(LocalE2eCommandStep step) async {
        steps.add(step);
        return ProcessResult(0, 0, '', '');
      }

      for (final invalid in [
        ['--scenario', scenario],
        ['--scenario', scenario, '--model-path', model],
        for (final backend in ['auto', 'npu'])
          ['--scenario', scenario, '--model-path', model, '--backend', backend],
      ]) {
        final result = await runLocalE2e(
          invalid,
          projectRoot: '/repo',
          foregroundStepRun: capture,
        );
        expect(result.exitCode, 64);
        expect(
          steps,
          isEmpty,
          reason: 'rejected requests must not dispatch a child',
        );
      }
      final args = [
        '--scenario',
        scenario,
        '--model-path',
        model,
        '--backend',
        'cpu',
      ];
      final dry = await runLocalE2e(
        [...args, '--dry-run'],
        projectRoot: '/repo',
        displayShell: LocalE2eDisplayShell.posix,
      );
      expect(dry.exitCode, 0);
      expect(dry.stdout, contains('LITERT_LM_MODEL=$model'));
      expect(
        dry.stdout,
        contains('dart test -p vm -j 1 --run-skipped -t local-only $target'),
      );
      final dispatched = await runLocalE2e(
        args,
        projectRoot: '/repo',
        foregroundStepRun: capture,
      );
      expect(dispatched.exitCode, 0);
      final step = steps.single;
      expect(step.executable, 'dart');
      expect(step.workingDirectory, '/repo');
      expect(step.arguments, [
        'test',
        '-p',
        'vm',
        '-j',
        '1',
        '--run-skipped',
        '-t',
        'local-only',
        target,
      ]);
      expect(step.environment, {
        'LITERT_LM_MODEL': model,
        'LITERT_LM_BACKEND': 'cpu',
      });
      steps.clear();
      final gpu = await runLocalE2e(
        [...args.take(4), '--backend', 'gpu'],
        projectRoot: '/repo',
        foregroundStepRun: capture,
      );
      expect(gpu.exitCode, 0);
      expect(steps.single.environment['LITERT_LM_BACKEND'], 'gpu');
      expect(step.background, isFalse);
      expect(File(target).existsSync(), isTrue);
    },
  );

  test(
    'LiteRT Web history requires an explicit backend and local model',
    () async {
      for (final args in [
        ['--scenario', 'litert-lm-web-text-history', '--dry-run'],
        [
          '--scenario',
          'litert-lm-web-text-history',
          '--model-path',
          'model.litertlm',
          '--dry-run',
        ],
        [
          '--scenario',
          'litert-lm-web-text-history',
          '--model-path',
          'model.litertlm',
          '--backend',
          'npu',
          '--dry-run',
        ],
        [
          '--scenario',
          'litert-lm-web-text-history',
          '--backend',
          'cpu',
          '--dry-run',
        ],
      ]) {
        expect((await runLocalE2e(args, projectRoot: '/repo')).exitCode, 64);
      }
      for (final backend in ['cpu', 'gpu']) {
        final result = await runLocalE2e(
          [
            '--scenario',
            'litert-lm-web-text-history',
            '--model-path',
            'models/existing.litertlm',
            '--backend',
            backend,
            '--dry-run',
          ],
          projectRoot: '/repo',
          displayShell: LocalE2eDisplayShell.posix,
        );
        expect(result.exitCode, 0);
        expect(
          result.stdout,
          contains(
            'dart tool/testing/litert_text_history_web_e2e.dart --model-path models/existing.litertlm --backend $backend',
          ),
        );
        expect(result.stdout, isNot(contains('build web')));
        expect(result.stdout, isNot(contains('download')));
      }
    },
  );

  test('LiteRT Web tool calling requires a backend and local model and runs the '
      'tool-calling suite', () async {
    for (final args in [
      ['--scenario', 'litert-lm-web-tool-calling', '--dry-run'],
      [
        '--scenario',
        'litert-lm-web-tool-calling',
        '--model-path',
        'model.litertlm',
        '--dry-run',
      ],
      [
        '--scenario',
        'litert-lm-web-tool-calling',
        '--backend',
        'cpu',
        '--dry-run',
      ],
    ]) {
      expect((await runLocalE2e(args, projectRoot: '/repo')).exitCode, 64);
    }
    final result = await runLocalE2e(
      [
        '--scenario',
        'litert-lm-web-tool-calling',
        '--model-path',
        'models/existing.litertlm',
        '--backend',
        'cpu',
        '--dry-run',
      ],
      projectRoot: '/repo',
      displayShell: LocalE2eDisplayShell.posix,
    );
    expect(result.exitCode, 0);
    expect(
      result.stdout,
      contains(
        'dart tool/testing/litert_text_history_web_e2e.dart --model-path models/existing.litertlm --backend cpu --suite tool-calling',
      ),
    );
    expect(result.stdout, isNot(contains('download')));
  });

  test('LiteRT Web truncation requires a backend and local model and runs the '
      'truncation suite', () async {
    for (final args in [
      ['--scenario', 'litert-lm-web-truncation', '--dry-run'],
      [
        '--scenario',
        'litert-lm-web-truncation',
        '--model-path',
        'model.litertlm',
        '--dry-run',
      ],
      [
        '--scenario',
        'litert-lm-web-truncation',
        '--backend',
        'cpu',
        '--dry-run',
      ],
    ]) {
      expect((await runLocalE2e(args, projectRoot: '/repo')).exitCode, 64);
    }
    final result = await runLocalE2e(
      [
        '--scenario',
        'litert-lm-web-truncation',
        '--model-path',
        'models/existing.litertlm',
        '--backend',
        'cpu',
        '--dry-run',
      ],
      projectRoot: '/repo',
      displayShell: LocalE2eDisplayShell.posix,
    );
    expect(result.exitCode, 0);
    expect(
      result.stdout,
      contains(
        'dart tool/testing/litert_text_history_web_e2e.dart --model-path models/existing.litertlm --backend cpu --suite truncation',
      ),
    );
    expect(result.stdout, isNot(contains('download')));
  });

  test(
    'LiteRT Web thinking runs with a local bundle and explicit backend',
    () async {
      const scenario = ['--scenario', 'litert-lm-web-thinking', '--dry-run'];
      for (final args in [
        [...scenario, '--backend', 'gpu'],
        [...scenario, '--model-path', 'model.litertlm'],
      ]) {
        expect((await runLocalE2e(args, projectRoot: '/repo')).exitCode, 64);
      }
      final result = await runLocalE2e(
        [...scenario, '--model-path', 'model.litertlm', '--backend', 'gpu'],
        projectRoot: '/repo',
        displayShell: LocalE2eDisplayShell.posix,
      );
      expect(result.exitCode, 0);
      expect(
        result.stdout,
        contains(
          'tool/testing/litert_text_history_web_e2e.dart --model-path model.litertlm '
          '--backend gpu --suite thinking',
        ),
      );
    },
  );

  test('LiteRT Web media requires a local bundle and GPU', () async {
    const scenario = ['--scenario', 'litert-lm-web-media', '--dry-run'];
    const model = ['--model-path', 'model.litertlm'];
    for (final args in [
      [...scenario, '--backend', 'gpu'],
      [...scenario, ...model, '--backend', 'cpu'],
      [...scenario, ...model, '--backend', 'gpu', '--expect', 'invalid'],
      [
        ...scenario,
        ...model,
        '--backend',
        'gpu',
        '--audio-path',
        'speech.flac',
      ],
    ]) {
      expect((await runLocalE2e(args, projectRoot: '/repo')).exitCode, 64);
    }
    for (final control in [
      'old-runtime',
      'old-runtime-0.20.0',
      'audio-old-runtime-0.20.0',
    ]) {
      final result = await runLocalE2e(
        [...scenario, ...model, '--backend', 'gpu', '--expect', control],
        projectRoot: '/repo',
        displayShell: LocalE2eDisplayShell.posix,
      );
      expect(result.exitCode, 0);
      expect(
        result.stdout,
        contains('--suite media --expect-unsupported $control'),
      );
    }
    final audio = await runLocalE2e(
      [...scenario, ...model, '--backend', 'gpu', '--audio-path', 'speech.wav'],
      projectRoot: '/repo',
      displayShell: LocalE2eDisplayShell.posix,
    );
    expect(audio.exitCode, 0);
    expect(audio.stdout, contains('--suite media --audio-path speech.wav'));
  });

  test('LiteRT Web MTP requires a local bundle and GPU', () async {
    const scenario = ['--scenario', 'litert-lm-web-speculative', '--dry-run'];
    for (final args in [
      [...scenario, '--backend', 'gpu'],
      [...scenario, '--model-path', 'model.litertlm', '--backend', 'cpu'],
    ]) {
      expect((await runLocalE2e(args, projectRoot: '/repo')).exitCode, 64);
    }
    final result = await runLocalE2e(
      [
        ...scenario,
        '--model-path',
        'model.litertlm',
        '--backend',
        'gpu',
        '--expect',
        'speculative round',
      ],
      projectRoot: '/repo',
      displayShell: LocalE2eDisplayShell.posix,
    );
    expect(result.exitCode, 0);
    expect(
      result.stdout,
      contains(
        'tool/testing/litert_text_history_web_e2e.dart --model-path model.litertlm '
        "--backend gpu --suite speculative --expect-unsupported 'speculative round'",
      ),
    );
  });

  test(
    'LiteRT Web scenarios leave the browser to the Chrome default',
    () async {
      final chatApp = await runLocalE2e(
        [
          '--scenario',
          'chat-app-web-litert-gemma4-smoke',
          '--skip-build',
          '--dry-run',
        ],
        projectRoot: '/repo',
        displayShell: LocalE2eDisplayShell.posix,
      );
      expect(chatApp.exitCode, 0);
      expect(chatApp.stdout, contains('--response-timeout-ms 600000'));
      expect(chatApp.stdout, isNot(contains('--browser')));
      final history = await runLocalE2e(
        [
          '--scenario',
          'litert-lm-web-text-history',
          '--model-path',
          'models/existing.litertlm',
          '--backend',
          'gpu',
          '--dry-run',
        ],
        projectRoot: '/repo',
        displayShell: LocalE2eDisplayShell.posix,
      );
      expect(history.exitCode, 0);
      expect(history.stdout, contains('litert_text_history_web_e2e.dart'));
      expect(history.stdout, isNot(contains('--browser')));
    },
  );

  test('LiteRT Web scenarios forward only a supported --browser', () async {
    const history = [
      '--scenario',
      'litert-lm-web-text-history',
      '--model-path',
      'models/existing.litertlm',
      '--backend',
      'gpu',
      '--dry-run',
    ];
    final safari = await runLocalE2e(
      [...history, '--browser', 'safari'],
      projectRoot: '/repo',
      displayShell: LocalE2eDisplayShell.posix,
    );
    expect(safari.exitCode, 0);
    expect(
      safari.stdout,
      contains(
        'litert_text_history_web_e2e.dart --model-path models/existing.litertlm --backend gpu --browser safari',
      ),
    );
    final chatApp = await runLocalE2e(
      [
        '--scenario',
        'chat-app-web-litert-gemma4-smoke',
        '--skip-build',
        '--browser',
        'safari',
        '--dry-run',
      ],
      projectRoot: '/repo',
      displayShell: LocalE2eDisplayShell.posix,
    );
    expect(chatApp.exitCode, 0);
    expect(
      chatApp.stdout,
      contains('--response-timeout-ms 600000 --browser safari'),
    );
    for (final args in [
      [...history, '--browser', 'firefox'],
      ['--scenario', 'chat-app-web-mock-smoke', '--browser', 'safari'],
    ]) {
      final result = await runLocalE2e(args, projectRoot: '/repo');
      expect(result.exitCode, 64);
      expect(result.stderr, contains('--browser chrome or safari'));
    }
  });

  group('chat-app Web real-model smoke in Safari and Firefox', () {
    Future<LocalE2eResult> dryRun(List<String> extra) => runLocalE2e(
      [
        '--scenario',
        'chat-app-web-real-model-smoke',
        '--skip-build',
        '--dry-run',
        ...extra,
      ],
      projectRoot: '/repo',
      displayShell: LocalE2eDisplayShell.posix,
    );

    for (final browser in ['safari', 'firefox']) {
      test('$browser serves require-corp and forwards the browser', () async {
        final result = await dryRun(['--browser', browser]);

        expect(result.exitCode, 0, reason: result.stderr);
        expect(
          result.stdout,
          contains('--port 7358 --coep require-corp'),
          reason: 'the page must be cross-origin isolated',
        );
        expect(result.stdout, contains('--browser $browser'));
        expect(result.stdout, isNot(contains('--backend-index')));
      });
    }

    test('chrome keeps the default COEP and omits --browser', () async {
      final result = await dryRun(['--browser', 'chrome']);

      expect(result.exitCode, 0, reason: result.stderr);
      expect(result.stdout, isNot(contains('--coep')));
      expect(result.stdout, isNot(contains('--browser')));
    });

    test('--backend webgpu requests 99 layers on the auto backend', () async {
      final result = await dryRun([
        '--browser',
        'safari',
        '--backend',
        'webgpu',
      ]);

      expect(result.exitCode, 0, reason: result.stderr);
      expect(
        result.stdout,
        contains('--backend-index 0 --gpu-layers 99 --expect-gpu-active true'),
        reason: 'a silent CPU fallback must fail the run',
      );
      expect(result.stdout, contains('--browser safari'));
    });

    test('--backend cpu keeps the CPU runtime', () async {
      final result = await dryRun(['--backend', 'cpu']);

      expect(result.exitCode, 0, reason: result.stderr);
      expect(result.stdout, isNot(contains('--gpu-layers')));
    });

    test('rejects other backends and other scenarios', () async {
      final backend = await dryRun(['--backend', 'vulkan']);
      expect(backend.exitCode, 64);
      expect(backend.stderr, contains('--backend cpu or webgpu'));
      final scenario = await runLocalE2e([
        '--scenario',
        'chat-app-web-tool-penalty-smoke',
        '--backend',
        'webgpu',
      ], projectRoot: '/repo');
      expect(scenario.exitCode, 64);
      expect(scenario.stderr, contains('--backend webgpu applies only'));
    });

    test(
      'Dart web scenarios reject Safari and Firefox for isolation',
      () async {
        for (final name in [
          'web-lazy-grammar',
          'web-reranking',
          'web-webgpu-generation',
          'web-bos-eos-prompt-tokens',
          'web-multimodal-embeddings-webgpu',
        ]) {
          for (final browser in ['safari', 'firefox']) {
            final result = await runLocalE2e([
              '--scenario',
              name,
              '--browser',
              browser,
              '--dry-run',
            ], projectRoot: '/repo');
            expect(result.exitCode, 64, reason: '$name $browser');
            expect(result.stderr, contains('never cross-origin isolated'));
            expect(result.stderr, contains(name));
          }
        }
      },
    );

    test('Firefox stays rejected outside the chat-app smoke', () async {
      final result = await runLocalE2e([
        '--scenario',
        'chat-app-web-litert-gemma4-smoke',
        '--browser',
        'firefox',
        '--dry-run',
      ], projectRoot: '/repo');
      expect(result.exitCode, 64);
      expect(result.stderr, contains('--browser chrome or safari'));
    });
  });

  test(
    'single-thread core smoke uses a real Chromium page and pinned assets',
    () async {
      final result = await runLocalE2e(
        [
          '--scenario',
          'web-single-thread-core',
          '--backend',
          'webgpu',
          '--model-url',
          'http://localhost:7357/large.gguf',
          '--port',
          '7357',
          '--python',
          'python3',
          '--dry-run',
        ],
        projectRoot: '/repo',
        displayShell: LocalE2eDisplayShell.posix,
      );

      expect(result.exitCode, 0, reason: result.stderr);
      expect(
        result.stdout,
        contains(
          'WEBGPU_BRIDGE_OUT_DIR=/repo/build/web_single_thread_core/bridge '
          'bash scripts/fetch_webgpu_bridge_assets.sh',
        ),
      );
      expect(
        result.stdout,
        contains(
          'dart compile js test/e2e/webgpu/fixtures/single_thread_core.dart '
          '-o build/web_single_thread_core/single_thread_core.js',
        ),
      );
      expect(result.stdout, contains('--coep require-corp &'));
      expect(
        result.stdout,
        contains(
          'python3 tool/testing/playwright_web_single_thread_core.py '
          'http://127.0.0.1:7357 --model-url http://localhost:7357/large.gguf --gpu',
        ),
      );
    },
  );

  test(
    'web image generation vendors the image assets and compares native pixels',
    () async {
      final result = await runLocalE2e(
        [
          '--scenario',
          'web-image-generation',
          '--model-path',
          '/models/sdxs.gguf',
          '--port',
          '7357',
          '--python',
          'python3',
          '--dry-run',
        ],
        projectRoot: '/repo',
        displayShell: LocalE2eDisplayShell.posix,
      );
      expect(result.exitCode, 0, reason: result.stderr);
      final commands = result.stdout;
      expect(
        commands,
        contains(
          'dart run llamadart:web_setup --image --web-dir '
          'build/web_image_generation',
        ),
      );
      expect(
        commands,
        contains(
          'LLAMADART_SDXS_MODEL=/models/sdxs.gguf '
          'LLAMADART_IMAGE_WEB_REFERENCE_OUT='
          '/repo/build/web_image_generation/reference.ppm dart test',
        ),
      );
      expect(
        commands,
        contains(
          'dart compile js test/e2e/webgpu/fixtures/image_generation.dart '
          '-o build/web_image_generation/image_generation.js',
        ),
      );
      expect(commands, contains('--coep require-corp &'));
      expect(
        commands,
        contains(
          'python3 tool/testing/playwright_web_image_generation.py '
          'http://127.0.0.1:7357 --model-path /models/sdxs.gguf '
          '--reference build/web_image_generation/reference.ppm',
        ),
      );
    },
  );

  for (final includeTaesd in [false, true]) {
    test('web image generation adds SD-Turbo with TAESD=$includeTaesd', () async {
      final result = await runLocalE2e(
        [
          '--scenario',
          'web-image-generation',
          '--model-path',
          '/models/sdxs.gguf',
          '--port',
          '7357',
          '--python',
          'python3',
          '--dry-run',
        ],
        projectRoot: '/repo',
        displayShell: LocalE2eDisplayShell.posix,
        environment: {
          'LLAMADART_SD_TURBO_MODEL': '/models/sd-turbo.gguf',
          if (includeTaesd) 'LLAMADART_TAESD': '/models/taesd.safetensors',
        },
      );
      expect(result.exitCode, 0, reason: result.stderr);
      final commands = result.stdout;
      expect(
        commands,
        contains('LLAMADART_SD_TURBO_MODEL=/models/sd-turbo.gguf'),
      );
      expect(commands, contains('LLAMADART_IMAGE_WEB_REFERENCE_STEPS=4'));
      expect(
        commands,
        contains(
          'LLAMADART_IMAGE_WEB_REFERENCE_OUT='
          '/repo/build/web_image_generation/reference_sd_turbo_full_vae.ppm',
        ),
      );
      expect(
        commands,
        contains(
          RegExp(
            r'WEBGPU_BRIDGE_ASSETS_TAG=v0\.1\.99 '
            r'WEBGPU_BRIDGE_OUT_DIR=/repo/build/web_image_generation/'
            r'stale_v0199_bridge bash scripts/fetch_webgpu_bridge_assets\.sh '
            r'--image',
          ),
        ),
      );
      expect(
        commands,
        contains(
          '--sd-turbo-path /models/sd-turbo.gguf '
          '--sd-turbo-reference build/web_image_generation/reference_sd_turbo_full_vae.ppm '
          '--stale-bridge-dir build/web_image_generation/stale_v0199_bridge',
        ),
      );
      if (includeTaesd) {
        expect(
          commands,
          contains(
            'LLAMADART_IMAGE_WEB_REFERENCE_TAESD=/models/taesd.safetensors',
          ),
        );
        expect(
          commands,
          contains(
            '--taesd-path /models/taesd.safetensors '
            '--sd-turbo-taesd-reference build/web_image_generation/reference_sd_turbo_taesd.ppm',
          ),
        );
      } else {
        expect(commands, isNot(contains('--taesd-path')));
        expect(commands, isNot(contains('reference_sd_turbo_taesd.ppm')));
      }
    });
  }

  test(
    'chat app web image generation vendors the image assets only when asked',
    () async {
      final result = await runLocalE2e(
        [
          '--scenario',
          'chat-app-web-image-generation',
          '--model-path',
          '/models/sdxs.gguf',
          '--port',
          '7357',
          '--python',
          'python3',
          '--dry-run',
        ],
        projectRoot: '/repo',
        displayShell: LocalE2eDisplayShell.posix,
      );
      expect(result.exitCode, 0, reason: result.stderr);
      final commands = result.stdout;
      expect(commands, contains('bash scripts/build_chat_app_web.sh --image'));
      expect(commands, contains('--coep require-corp --cors-origin \'*\' &'));
      expect(
        commands,
        contains(
          'python3 tool/testing/playwright_chat_app_image_generation.py '
          'http://127.0.0.1:7357/example/chat_app/build/web/ '
          '--model-path /models/sdxs.gguf',
        ),
      );

      final reuse = await runLocalE2e(
        [
          '--scenario',
          'chat-app-web-image-generation',
          '--model-path',
          '/models/sdxs.gguf',
          '--skip-build',
          '--dry-run',
        ],
        projectRoot: '/repo',
        displayShell: LocalE2eDisplayShell.posix,
      );
      expect(
        reuse.stdout,
        contains('bash scripts/validate_chat_app_web_build.sh --image'),
      );
    },
  );

  test(
    'chat app web smokes that need no image model never pass --image',
    () async {
      final result = await runLocalE2e(
        ['--scenario', 'chat-app-web-mock-smoke', '--dry-run'],
        projectRoot: '/repo',
        displayShell: LocalE2eDisplayShell.posix,
      );
      expect(result.exitCode, 0, reason: result.stderr);
      expect(result.stdout, contains('bash scripts/build_chat_app_web.sh'));
      expect(result.stdout, isNot(contains('--image')));
    },
  );

  test(
    'staging smoke compiles its public Dart fixture and forwards options',
    () async {
      final result = await runLocalE2e(
        [
          '--scenario',
          'web-js-backed-model-staging',
          '--backend',
          'webgpu',
          '--model-url',
          'http://localhost:7357/vision.gguf',
          '--mmproj-url',
          'http://localhost:7357/projector.gguf',
          '--port',
          '7357',
          '--python',
          'python3',
          '--dry-run',
        ],
        projectRoot: '/repo',
        displayShell: LocalE2eDisplayShell.posix,
      );
      expect(result.exitCode, 0, reason: result.stderr);
      expect(
        result.stdout,
        contains(
          'WEBGPU_BRIDGE_OUT_DIR=/repo/build/web_js_backed_model_staging/bridge '
          'bash scripts/fetch_webgpu_bridge_assets.sh',
        ),
      );
      expect(
        result.stdout,
        contains(
          'dart compile js test/e2e/webgpu/fixtures/js_backed_model_staging.dart '
          '-o build/web_js_backed_model_staging/js_backed_model_staging.js',
        ),
      );
      expect(result.stdout, contains('--coep require-corp &'));
      expect(
        result.stdout,
        contains(
          'python3 tool/testing/playwright_web_js_backed_model_staging.py '
          'http://127.0.0.1:7357 --model-url http://localhost:7357/vision.gguf '
          '--mmproj-url http://localhost:7357/projector.gguf --gpu',
        ),
      );
    },
  );

  test(
    'memory64 staging ceiling runs its own driver without model options',
    () async {
      final result = await runLocalE2e(
        [
          '--scenario',
          'web-memory64-staging-ceiling',
          '--port',
          '7357',
          '--python',
          'python3',
          '--dry-run',
        ],
        projectRoot: '/repo',
        displayShell: LocalE2eDisplayShell.posix,
      );
      expect(result.exitCode, 0, reason: result.stderr);
      expect(
        result.stdout,
        contains(
          'python3 tool/testing/playwright_web_memory64_staging_ceiling.py '
          'http://127.0.0.1:7357\n',
        ),
      );
    },
  );

  group('web-bos-eos-prompt-tokens', () {
    test('dry-run fetches pinned assets and runs the test file', () async {
      final result = await runLocalE2e(
        ['--scenario', 'web-bos-eos-prompt-tokens', '--dry-run'],
        projectRoot: '/repo',
        displayShell: LocalE2eDisplayShell.posix,
      );

      expect(result.exitCode, 0, reason: result.stderr);
      expect(
        result.stdout,
        contains(
          'WEBGPU_BRIDGE_OUT_DIR=/repo/build/web_bos_eos_prompt_tokens/bridge',
        ),
      );
      expect(
        result.stdout,
        contains(
          'dart test -p chrome-webgpu --run-skipped -t local-only '
          'test/e2e/webgpu/bos_eos_prompt_tokens_e2e_test.dart',
        ),
      );
    });

    test('a real run requires the staged config', () async {
      final root = await Directory.systemTemp.createTemp('p1989-config-');
      addTearDown(() => root.delete(recursive: true));
      final result = await runLocalE2e([
        '--scenario',
        'web-bos-eos-prompt-tokens',
      ], projectRoot: root.path);

      expect(result.exitCode, 64);
      expect(
        result.stderr,
        contains('build/web_bos_eos_prompt_tokens/config.json'),
      );
    });
  });

  group('web-lfm3-audio-chat', () {
    test('runs the isolated VM reference before the Chrome matrix', () async {
      final result = await runLocalE2e(
        ['--scenario', 'web-lfm3-audio-chat', '--dry-run'],
        projectRoot: '/repo',
        displayShell: LocalE2eDisplayShell.posix,
      );

      expect(result.exitCode, 0, reason: result.stderr);
      expect(
        result.stdout,
        stringContainsInOrder([
          'WEBGPU_BRIDGE_OUT_DIR=/repo/build/web_lfm3_audio/bridge',
          'fetch_webgpu_bridge_assets.sh',
          'dart test -p vm -j 1',
          'lfm3_audio_chat_reference_e2e_test.dart',
          'The runner gives this command a fresh temp directory.',
          'dart test -p chrome-webgpu -j 1',
          'lfm3_audio_chat_e2e_test.dart',
        ]),
      );
    });

    test('refuses missing model bytes before starting any command', () async {
      final root = await Directory.systemTemp.createTemp('lfm3-web-inputs-');
      addTearDown(() => root.delete(recursive: true));
      final result = await runLocalE2e([
        '--scenario',
        'web-lfm3-audio-chat',
      ], projectRoot: root.path);

      expect(result.exitCode, 64);
      expect(
        result.stderr,
        contains('NOT_RUN: stage the pinned LFM3-Audio-2B-Q4_K_M.gguf'),
      );
      expect(result.stdout, isEmpty);
    });
  });

  group('web-webgpu-generation', () {
    test(
      'dry-run fetches pinned assets and runs the WebGPU platform',
      () async {
        final result = await runLocalE2e(
          ['--scenario', 'web-webgpu-generation', '--dry-run'],
          projectRoot: '/repo',
          displayShell: LocalE2eDisplayShell.posix,
        );

        expect(result.exitCode, 0, reason: result.stderr);
        expect(
          result.stdout,
          contains(
            'WEBGPU_BRIDGE_OUT_DIR=/repo/build/webgpu_generation_e2e/bridge',
          ),
        );
        expect(
          result.stdout,
          contains(
            'dart test -p chrome-webgpu --run-skipped -t local-only '
            'test/e2e/webgpu/webgpu_generation_e2e_test.dart',
          ),
        );
      },
    );

    test('a real run requires the staged config', () async {
      final root = await Directory.systemTemp.createTemp('lane-1025h-config-');
      addTearDown(() => root.delete(recursive: true));
      final result = await runLocalE2e([
        '--scenario',
        'web-webgpu-generation',
      ], projectRoot: root.path);

      expect(result.exitCode, 64);
      expect(
        result.stderr,
        contains('build/webgpu_generation_e2e/config.json'),
      );
    });
  });

  test(
    'Qwen scenario preserves UTF-8 stdout from the real child process',
    () async {
      final project = await Directory.systemTemp.createTemp(
        'qwen-utf8-runner-',
      );
      addTearDown(() => project.delete(recursive: true));
      await File('${project.path}/pubspec.yaml').writeAsString(
        'name: qwen_stdout_fixture\nenvironment:\n  sdk: ^3.10.7\n',
      );
      final tool = await Directory('${project.path}/tool').create();
      await File(
        '${tool.path}/litert_lm_chat_features_smoke.dart',
      ).writeAsString(
        "import 'dart:convert';\n"
        "import 'dart:io';\n"
        'void main() {\n'
        "  stdout.add(utf8.encode(jsonEncode({'decoded': 'Hello! 😊', "
        "'literal': 'ĠðŁĺĬ', 'mixed': 'café 한글 日本語'})));\n"
        '}\n',
      );
      final result = await runLocalE2e([
        '--scenario',
        'qwen3-litert-cpu-unicode',
        '--model-path',
        'fixture.litertlm',
      ], projectRoot: project.path);
      expect(result.exitCode, 0, reason: result.stderr);
      final start = result.stdout.indexOf('{"decoded":');
      expect(start, greaterThanOrEqualTo(0), reason: result.stdout);
      expect(jsonDecode(result.stdout.substring(start)), {
        'decoded': 'Hello! 😊',
        'literal': 'ĠðŁĺĬ',
        'mixed': 'café 한글 日本語',
      });
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );

  test(
    'text retrieval scenario requires both artifacts and opts into local tests',
    () async {
      const environment = {
        'LLAMADART_EMBEDDINGGEMMA2_MODEL_PATH': '/local/model.gguf',
        'LLAMADART_EG2_RETRIEVAL_REFERENCE': '/local/reference.json',
      };
      for (final missing in environment.keys) {
        final result = await runLocalE2e(
          ['--scenario', 'text-embedding-retrieval', '--dry-run'],
          projectRoot: '/repo',
          environment: {...environment}..remove(missing),
        );
        expect(result.exitCode, 64);
        expect(result.stderr, contains(missing));
      }
      final result = await runLocalE2e(
        ['--scenario', 'text-embedding-retrieval', '--dry-run'],
        projectRoot: '/repo',
        environment: environment,
      );
      expect(result.exitCode, 0);
      expect(
        result.stdout,
        contains('embeddinggemma2_retrieval_e2e_test.dart'),
      );
      expect(result.stdout, contains('--run-skipped'));
      expect(result.stdout, contains('--tags local-only'));
    },
  );

  test(
    'WebGPU multimodal embedding qualification requires gpuLayers above 0',
    () async {
      final project = await Directory.systemTemp.createTemp(
        'local-e2e-webgpu-',
      );
      addTearDown(() => project.delete(recursive: true));
      final configFile = File(
        '${project.path}/build/webgpu_embeddings_e2e/config.json',
      )..createSync(recursive: true);

      final missing = await runLocalE2e([
        '--scenario',
        'web-multimodal-embeddings-webgpu',
      ], projectRoot: '${project.path}/absent');
      expect(missing.exitCode, 64);

      for (final contents in ['not json', '{}', '{"gpuLayers": 0}']) {
        configFile.writeAsStringSync(contents);
        final result = await runLocalE2e([
          '--scenario',
          'web-multimodal-embeddings-webgpu',
        ], projectRoot: project.path);
        expect(result.exitCode, 64, reason: contents);
        expect(result.stderr, contains('gpuLayers above 0'));
      }

      final dryRun = await runLocalE2e([
        '--scenario',
        'web-multimodal-embeddings-webgpu',
        '--dry-run',
      ], projectRoot: project.path);
      expect(dryRun.exitCode, 0);
    },
  );

  test(
    'native multimodal embedding qualification requires local weights and references',
    () async {
      const environment = {
        'LLAMADART_EMBEDDING_MODELS_DIR': '/local/models',
        'LLAMADART_EMBEDDING_REFERENCE_CPU': '/local/cpu.json',
        'LLAMADART_EMBEDDING_REFERENCE_METAL': '/local/metal.json',
      };
      for (final missing in environment.keys) {
        final result = await runLocalE2e(
          ['--scenario', 'native-multimodal-embeddings', '--dry-run'],
          projectRoot: '/repo',
          environment: {...environment}..remove(missing),
        );
        expect(result.exitCode, 64);
        expect(result.stderr, contains(missing));
      }
      final result = await runLocalE2e(
        ['--scenario', 'native-multimodal-embeddings', '--dry-run'],
        projectRoot: '/repo',
        environment: environment,
      );
      expect(result.exitCode, 0);
      expect(
        result.stdout,
        contains('multimodal_embedding_native_e2e_test.dart'),
      );
      expect(result.stdout, contains('--tags local-only'));
    },
  );

  test(
    'Qwen Unicode scenario wires the exact fixture and forces CPU',
    () async {
      final result = await runLocalE2e(
        const [
          '--scenario',
          'qwen3-litert-cpu-unicode',
          '--model-path',
          'models/Qwen3-0.6B.litertlm',
          '--dry-run',
        ],
        projectRoot: '/repo',
        displayShell: LocalE2eDisplayShell.posix,
      );
      expect(result.exitCode, 0);
      expect(result.stdout, contains('LITERT_LM_TOKENIZER_FIXTURE=qwen3-0.6b'));
      expect(
        result.stdout,
        contains(
          'tool/litert_lm_chat_features_smoke.dart '
          'models/Qwen3-0.6B.litertlm cpu',
        ),
      );
      for (final args in [
        ['--scenario', 'qwen3-litert-cpu-unicode', '--dry-run'],
        [
          '--scenario',
          'qwen3-litert-cpu-unicode',
          '--model-path',
          'model',
          '--backend',
          'gpu',
          '--dry-run',
        ],
      ]) {
        final invalid = await runLocalE2e(args, projectRoot: '/repo');
        expect(invalid.exitCode, 64);
      }
    },
  );

  test(
    'Qwen GPU Unicode requires a model and rejects another backend',
    () async {
      const scenario = ['--scenario', 'qwen3-litert-gpu-unicode', '--dry-run'];
      final missingModel = await runLocalE2e(scenario, projectRoot: '/repo');
      expect(missingModel.exitCode, 64);
      expect(missingModel.stderr, contains('--model-path is required'));
      for (final backend in ['cpu', 'auto']) {
        final invalid = await runLocalE2e([
          ...scenario,
          '--model-path',
          'model',
          '--backend',
          backend,
        ], projectRoot: '/repo');
        expect(invalid.exitCode, 64);
        expect(invalid.stderr, contains('requires --backend gpu'));
      }
    },
  );

  for (final route in ['direct', 'service', 'speech']) {
    test(
      'public v1 $route requires identities and reaches its uninjected qualifier',
      () async {
        final args = [
          '--scenario',
          'litert-lm-v1-public-$route',
          '--model-path',
          '/model',
          '--backend',
          'cpu',
          '--dry-run',
        ];
        final identity = {
          'LITERT_LM_V1_LIBRARY': '/candidate/libLiteRtLm.dylib',
          'LITERT_LM_V1_RUNTIME_MANIFEST': '/candidate/runtime.json',
          'LITERT_LM_V1_PUBLIC_CONFIG': '/candidate/config.json',
          for (final name in [
            'LIBRARY',
            'MODEL',
            'RUNTIME_MANIFEST',
            'PUBLIC_CONFIG',
          ])
            'LITERT_LM_V1_${name}_SHA256': 'a' * 64,
        };
        final valid = await runLocalE2e(
          args,
          projectRoot: '/repo',
          environment: identity,
        );
        expect(valid.exitCode, 0, reason: valid.stderr);
        expect(
          valid.stdout,
          contains(
            'test/fixtures/litert_lm_v1_public_qualification.dart $route',
          ),
        );
        expect(valid.stdout, contains('/candidate/runtime.json'));
        expect(valid.stdout, isNot(contains('--expect-disabled')));
        for (final name in identity.keys) {
          final missing = await runLocalE2e(
            args,
            projectRoot: '/repo',
            environment: {...identity}..remove(name),
          );
          expect(missing.exitCode, 64, reason: name);
          expect(missing.stderr, contains(name));
        }
        final missingModel = await runLocalE2e(
          [
            '--scenario',
            'litert-lm-v1-public-$route',
            '--backend',
            'cpu',
            '--dry-run',
          ],
          projectRoot: '/repo',
          environment: identity,
        );
        expect(missingModel.exitCode, 64);
        final gpu = await runLocalE2e(
          [for (final arg in args) arg == 'cpu' ? 'gpu' : arg],
          projectRoot: '/repo',
          environment: identity,
        );
        expect(gpu.exitCode, 64);
      },
    );
  }

  group('run_local_e2e', () {
    test('documents shared runner options and defaults', () async {
      final result = await runLocalE2e(const ['--help'], projectRoot: '/repo');

      expect(result.exitCode, 0);
      expect(result.stdout, contains('--ngram-cache-build-text <txt>'));
      expect(result.stdout, contains('--ngram-token-max <n>'));
      expect(result.stdout, contains('--allow-any-response'));
      expect(result.stdout, contains('--mmproj-url <url>'));
      expect(result.stdout, contains('GGUF_AUDIO_EXPECTED_TEXT'));
      expect(result.stdout, contains('LLAMADART_LITERT_LM_LIBRARY_PATH'));
      expect(result.stdout, contains('--head-path <path>'));
      expect(result.stdout, contains('--config-path <path>'));
      expect(result.stdout, contains('LLAMADART_DECISION_LOGIT_TOLERANCE'));
      expect(result.stdout, contains('LLAMADART_DECISION_PROB_TOLERANCE'));
      expect(result.stdout, contains('LLAMADART_DECISION_ACT_LOGIT_TOLERANCE'));
      expect(
        result.stdout,
        contains('defaults to the resolved benchmark prompt'),
      );
    });

    group('dry-run display shell', () {
      const foreground = LocalE2eCommandStep(
        workingDirectory: "C:\\work\\it's repo",
        executable: 'dart',
        arguments: ['test', '--name', 'a b', 'x,y', '@file', ''],
        environment: {'MODEL_PATH': r'C:\models\m.gguf', 'NOTE': "it's"},
        description: 'Foreground step',
      );
      const background = LocalE2eCommandStep(
        workingDirectory: '/repo',
        executable: 'python3',
        arguments: ['serve.py', '--port', '7358'],
        description: 'Background step',
        background: true,
      );

      test('renders POSIX syntax for posix shells', () {
        expect(
          foreground.toDisplayString(shell: LocalE2eDisplayShell.posix),
          "cd 'C:\\work\\it'\\''s repo' && "
          "MODEL_PATH='C:\\models\\m.gguf' NOTE='it'\\''s' "
          "dart test --name 'a b' x,y @file ''",
        );
        expect(
          background.toDisplayString(shell: LocalE2eDisplayShell.posix),
          'cd /repo && python3 serve.py --port 7358 &',
        );
      });

      test('renders PowerShell syntax for Windows', () {
        expect(
          foreground.toDisplayString(shell: LocalE2eDisplayShell.powerShell),
          "Set-Location -LiteralPath 'C:\\work\\it''s repo'; "
          r"$env:MODEL_PATH = C:\models\m.gguf; "
          r"$env:NOTE = 'it''s'; "
          "dart test --name 'a b' 'x,y' '@file' ''",
        );
        expect(
          background.toDisplayString(shell: LocalE2eDisplayShell.powerShell),
          'Set-Location -LiteralPath /repo; '
          'Start-Process -NoNewWindow -FilePath python3 '
          '-ArgumentList serve.py,--port,7358',
        );
      });

      test('uses the call operator for a quoted PowerShell executable', () {
        const step = LocalE2eCommandStep(
          workingDirectory: '/repo',
          executable: r'C:\Program Files\Python\python.exe',
          arguments: ['-V'],
          description: 'Quoted executable',
        );

        expect(
          step.toDisplayString(shell: LocalE2eDisplayShell.powerShell),
          "Set-Location -LiteralPath /repo; "
          "& 'C:\\Program Files\\Python\\python.exe' -V",
        );
      });

      test('defaults to the host platform shell', () {
        expect(
          LocalE2eDisplayShell.host,
          Platform.isWindows
              ? LocalE2eDisplayShell.powerShell
              : LocalE2eDisplayShell.posix,
        );
        expect(
          background.toDisplayString(),
          background.toDisplayString(shell: LocalE2eDisplayShell.host),
        );
      });

      test('--dry-run prints the injected shell syntax', () async {
        Future<String> dryRun(LocalE2eDisplayShell shell) async {
          final result = await runLocalE2e(
            const ['--scenario', 'root-template-e2e', '--dry-run'],
            projectRoot: '/repo',
            displayShell: shell,
          );
          expect(result.exitCode, 0);
          return result.stdout;
        }

        final posix = await dryRun(LocalE2eDisplayShell.posix);
        expect(posix, contains('  cd /repo && LLAMA_CPP_GBNF_VALIDATOR='));
        expect(posix, isNot(contains('Set-Location')));

        final powerShell = await dryRun(LocalE2eDisplayShell.powerShell);
        expect(
          powerShell,
          contains(
            r'  Set-Location -LiteralPath /repo; $env:LLAMA_CPP_GBNF_VALIDATOR = ',
          ),
        );
        expect(powerShell, isNot(contains(' && ')));
        expect(powerShell, isNot(contains('  cd ')));
      });
    });

    test('lists local-only Dart, Flutter, and Web smoke scenarios', () async {
      final result = await runLocalE2e(const ['--list'], projectRoot: '/repo');

      expect(result.exitCode, 0);
      expect(result.stdout, contains('root-template-e2e'));
      expect(result.stdout, contains('qwen35-multimodal-macos-repro'));
      expect(result.stdout, contains('gguf-chat-features-smoke'));
      expect(result.stdout, contains('gguf-audio-chat-smoke'));
      expect(result.stdout, contains('speech-to-text-smoke'));
      expect(result.stdout, contains('litert-lm-asr-smoke'));
      expect(result.stdout, contains('decision-model-smoke'));
      expect(result.stdout, contains('decision-model-web-smoke'));
      expect(result.stdout, contains('web-speech-task-cancel'));
      expect(result.stdout, contains('web-model-load-cancel'));
      expect(result.stdout, contains('llama-cpp-speculative-benchmark'));
      expect(result.stdout, contains('llama-cpp-chat-template-smoke'));
      expect(result.stdout, contains('litert-lm-chat-features-smoke'));
      expect(result.stdout, contains('chat-app-model-cache'));
      expect(result.stdout, contains('chat-app-web-real-model-smoke'));
      expect(result.stdout, contains('chat-app-web-tool-penalty-smoke'));
      expect(result.stdout, contains('web-tool-choice-grammar'));
      expect(result.stdout, contains('web-tool-result-image'));
      expect(result.stdout, contains('chat-app-web-speech-to-text-smoke'));
      expect(result.stdout, contains('chat-app-web-text-to-speech-smoke'));
      expect(result.stdout, contains('chat-app-web-mock-smoke'));
      expect(result.stdout, contains('chat-app-web-litert-gemma4-smoke'));
      expect(result.stdout, contains('Dart local-only'));
      expect(result.stdout, contains('Flutter device'));
      expect(result.stdout, contains('Web smoke'));
    });

    test('builds the GBNF validator before the grammar test uses it', () async {
      final result = await runLocalE2e(
        const ['--scenario', 'root-template-e2e', '--dry-run'],
        projectRoot: '/repo',
        displayShell: LocalE2eDisplayShell.posix,
      );
      final buildDir =
          Platform.environment['LLAMA_CPP_RUNTIME_BUILD_DIR'] ??
          '/repo/.dart_tool/llama_cpp_runtime_build';

      expect(result.exitCode, 0);
      final chatTests = result.stdout.indexOf(
        'dart test --run-skipped -t local-only '
        'test/e2e/template/llama_cpp_chat_tests_e2e_test.dart',
      );
      final validatorBuild = result.stdout.indexOf(
        'bash tool/testing/build_llama_cpp_runtime_gbnf_validator.sh',
      );
      final grammarTests = result.stdout.indexOf(
        'LLAMA_CPP_GBNF_VALIDATOR=$buildDir/bin/test-gbnf-validator '
        'dart test --run-skipped -t local-only '
        'test/e2e/template/specialized_tool_grammar_validation_e2e_test.dart',
      );
      expect(chatTests, isNonNegative);
      expect(validatorBuild, greaterThan(chatTests));
      expect(grammarTests, greaterThan(validatorBuild));
      final templateTests = Directory('test/e2e/template')
          .listSync()
          .whereType<File>()
          .map((file) => file.path.replaceAll(r'\', '/'))
          .where((path) => path.endsWith('_test.dart'));
      expect(templateTests, isNotEmpty);
      for (final path in templateTests) {
        expect(result.stdout, contains(path));
      }
    });

    test('wires CPU runtime utility qualification without downloads', () async {
      final missing = await runLocalE2e(
        const ['--scenario', 'litert-lm-utility-preservation', '--dry-run'],
        projectRoot: '/repo',
        displayShell: LocalE2eDisplayShell.posix,
      );
      expect(missing.exitCode, 64);
      expect(missing.stderr, contains('--model-path is required'));
      final result = await runLocalE2e(
        const [
          '--scenario',
          'litert-lm-utility-preservation',
          '--model-path',
          '/model.litertlm',
          '--dry-run',
        ],
        projectRoot: '/repo',
        displayShell: LocalE2eDisplayShell.posix,
      );
      expect(result.exitCode, 0);
      expect(
        result.stdout,
        contains('LITERT_LM_UTILITY_MODEL=/model.litertlm'),
      );
      expect(
        result.stdout,
        contains(
          'dart test --run-skipped -p vm -j 1 -t local-only '
          'test/e2e/backends/litert_lm_utility_preservation_e2e_test.dart',
        ),
      );
      expect(result.stdout, isNot(contains('curl')));
      expect(result.stdout, isNot(contains('wget')));
      final gpu = await runLocalE2e(
        const [
          '--scenario',
          'litert-lm-utility-preservation',
          '--model-path',
          '/model.litertlm',
          '--backend',
          'gpu',
          '--dry-run',
        ],
        projectRoot: '/repo',
        displayShell: LocalE2eDisplayShell.posix,
      );
      expect(gpu.exitCode, 64);
      expect(gpu.stderr, contains('requires --backend cpu'));
    });

    test(
      'wires hash-pinned CPU image preservation without downloads',
      () async {
        final missing = await runLocalE2e(
          const ['--scenario', 'litert-lm-media-preservation', '--dry-run'],
          projectRoot: '/repo',
          displayShell: LocalE2eDisplayShell.posix,
        );
        expect(missing.exitCode, 64);
        expect(missing.stderr, contains('--model-path is required'));
        final result = await runLocalE2e(
          const [
            '--scenario',
            'litert-lm-media-preservation',
            '--model-path',
            '/model.litertlm',
            '--dry-run',
          ],
          projectRoot: '/repo',
          displayShell: LocalE2eDisplayShell.posix,
        );
        expect(result.exitCode, 0);
        expect(
          result.stdout,
          contains('LITERT_LM_VISION_MODEL=/model.litertlm'),
        );
        expect(
          result.stdout,
          contains(
            'dart test --run-skipped -p vm -j 1 -t local-only '
            'test/e2e/backends/litert_lm_media_preservation_e2e_test.dart',
          ),
        );
        expect(result.stdout, isNot(contains('curl')));
        expect(result.stdout, isNot(contains('wget')));
        final gpu = await runLocalE2e(
          const [
            '--scenario',
            'litert-lm-media-preservation',
            '--model-path',
            '/model.litertlm',
            '--backend',
            'gpu',
            '--dry-run',
          ],
          projectRoot: '/repo',
          displayShell: LocalE2eDisplayShell.posix,
        );
        expect(gpu.exitCode, 64);
        expect(gpu.stderr, contains('requires --backend cpu'));
      },
    );

    test(
      'requires a model and wires the bounded LiteRT lifecycle scenario',
      () async {
        final missing = await runLocalE2e(
          const ['--scenario', 'litert-lm-lifecycle', '--dry-run'],
          projectRoot: '/repo',
          displayShell: LocalE2eDisplayShell.posix,
        );
        expect(missing.exitCode, 64);
        final result = await runLocalE2e(
          const [
            '--scenario',
            'litert-lm-lifecycle',
            '--model-path',
            '/model.litertlm',
            '--backend',
            'gpu',
            '--dry-run',
          ],
          projectRoot: '/repo',
          displayShell: LocalE2eDisplayShell.posix,
        );
        expect(result.exitCode, 0);
        expect(result.stdout, contains('LITERT_LM_MODEL=/model.litertlm'));
        expect(result.stdout, contains('LITERT_LM_BACKEND=gpu'));
        expect(
          result.stdout,
          contains('test/e2e/backends/litert_lm_lifecycle_e2e_test.dart'),
        );
      },
    );

    test(
      'requires a model and wires the native prompt cancel scenario',
      () async {
        final missing = await runLocalE2e(
          const ['--scenario', 'native-prompt-cancel', '--dry-run'],
          projectRoot: '/repo',
          displayShell: LocalE2eDisplayShell.posix,
        );
        expect(missing.exitCode, 64);
        final result = await runLocalE2e(
          const [
            '--scenario',
            'native-prompt-cancel',
            '--model-path',
            '/model.gguf',
            '--backend',
            'metal',
            '--dry-run',
          ],
          projectRoot: '/repo',
          displayShell: LocalE2eDisplayShell.posix,
        );
        expect(result.exitCode, 0);
        expect(result.stdout, contains('PROMPT_CANCEL_MODEL=/model.gguf'));
        expect(result.stdout, contains('PROMPT_CANCEL_BACKEND=metal'));
        expect(
          result.stdout,
          contains('test/e2e/backends/prompt_cancel_e2e_test.dart'),
        );
      },
    );

    test(
      'requires a model and wires the native parallel generation scenario',
      () async {
        final missing = await runLocalE2e(
          const ['--scenario', 'native-parallel-generation', '--dry-run'],
          projectRoot: '/repo',
          displayShell: LocalE2eDisplayShell.posix,
        );
        expect(missing.exitCode, 64);
        final result = await runLocalE2e(
          const [
            '--scenario',
            'native-parallel-generation',
            '--model-path',
            '/model.gguf',
            '--backend',
            'metal',
            '--dry-run',
          ],
          projectRoot: '/repo',
          displayShell: LocalE2eDisplayShell.posix,
        );
        expect(result.exitCode, 0);
        expect(
          result.stdout,
          contains('PARALLEL_GENERATION_MODEL=/model.gguf'),
        );
        expect(result.stdout, contains('PARALLEL_GENERATION_BACKEND=metal'));
        expect(
          result.stdout,
          contains(
            'test/e2e/backends/llama_cpp_parallel_generation_e2e_test.dart',
          ),
        );
      },
    );

    test(
      'requires a model and wires the native exit teardown scenario',
      () async {
        final missing = await runLocalE2e(
          const ['--scenario', 'native-exit-teardown', '--dry-run'],
          projectRoot: '/repo',
          displayShell: LocalE2eDisplayShell.posix,
        );
        expect(missing.exitCode, 64);
        final result = await runLocalE2e(
          const [
            '--scenario',
            'native-exit-teardown',
            '--model-path',
            '/model.gguf',
            '--dry-run',
          ],
          projectRoot: '/repo',
          displayShell: LocalE2eDisplayShell.posix,
        );
        expect(result.exitCode, 0);
        expect(result.stdout, contains('EXIT_TEARDOWN_MODEL=/model.gguf'));
        expect(
          result.stdout,
          contains('test/e2e/backends/llama_cpp_exit_teardown_e2e_test.dart'),
        );
      },
    );

    test(
      'dry-runs a Flutter device scenario with the requested device',
      () async {
        final result = await runLocalE2e(
          const [
            '--scenario',
            'chat-app-model-cache',
            '--device',
            'macos',
            '--dry-run',
          ],
          projectRoot: '/repo',
          displayShell: LocalE2eDisplayShell.posix,
        );

        expect(result.exitCode, 0);
        expect(result.stdout, contains('chat-app-model-cache'));
        expect(
          result.stdout,
          contains(
            'cd /repo/example/chat_app && '
            '/repo/tool/testing/without_app_nap.sh '
            'com.example.llamaDartChatExample flutter test --run-skipped '
            '-t local-only integration_test/model_cache_mmproj_e2e_test.dart '
            '-d macos',
          ),
        );
      },
    );

    test('runs macOS device scenarios with App Nap disabled', () async {
      final deviceScenarios = buildLocalE2eScenarios(projectRoot: '/repo')
          .where(
            (scenario) =>
                scenario.group == LocalE2eScenarioGroup.flutterDevice &&
                scenario.requiresDevice,
          )
          .map((scenario) => scenario.name)
          .toList();
      expect(deviceScenarios, contains('chat-app-text-image-coexistence'));

      for (final name in deviceScenarios) {
        Future<String> dryRun(String device) async {
          final result = await runLocalE2e(
            [
              '--scenario',
              name,
              '--device',
              device,
              if (name == 'chat-app-litert-json-schema') ...[
                '--model-path',
                '/m.litertlm',
                '--backend',
                'cpu',
              ],
              '--dry-run',
            ],
            projectRoot: '/repo',
            displayShell: LocalE2eDisplayShell.posix,
          );
          expect(result.exitCode, 0, reason: '$name: ${result.stderr}');
          return result.stdout;
        }

        final macos = await dryRun('macos');
        expect(
          macos,
          contains(
            'cd /repo/example/chat_app && '
            '/repo/tool/testing/without_app_nap.sh '
            'com.example.llamaDartChatExample flutter test ',
          ),
          reason: name,
        );
        expect(
          macos,
          isNot(contains('&& flutter test')),
          reason: '$name runs Flutter without the App Nap guard',
        );
        expect(
          await dryRun('ios'),
          isNot(contains('without_app_nap')),
          reason: name,
        );
      }
    });

    test('dry-runs the LiteRT-LM reload memory device scenario', () async {
      final result = await runLocalE2e(
        const [
          '--scenario',
          'chat-app-litert-reload-memory',
          '--device',
          'macos',
          '--model-path',
          '/models/Qwen3-0.6B.litertlm',
          '--dry-run',
        ],
        projectRoot: '/repo',
        displayShell: LocalE2eDisplayShell.posix,
      );

      expect(result.exitCode, 0);
      expect(
        result.stdout,
        contains(
          'cd /repo/example/chat_app && '
          '/repo/tool/testing/without_app_nap.sh '
          'com.example.llamaDartChatExample flutter test --run-skipped '
          '-t local-only '
          'integration_test/litert_lm_reload_memory_e2e_test.dart '
          '-d macos '
          '--dart-define=LITERT_RELOAD_MODEL=/models/Qwen3-0.6B.litertlm',
        ),
      );
    });

    test('the reload memory scenario downloads the model by default', () async {
      final result = await runLocalE2e(
        const [
          '--scenario',
          'chat-app-litert-reload-memory',
          '--device',
          'android',
          '--dry-run',
        ],
        projectRoot: '/repo',
        displayShell: LocalE2eDisplayShell.posix,
      );

      expect(result.exitCode, 0);
      expect(result.stdout, contains('-d android'));
      expect(result.stdout, isNot(contains('LITERT_RELOAD_MODEL')));
    });

    test('dry-runs the native JSON Schema device scenario', () async {
      Future<LocalE2eResult> dryRun(List<String> extra) => runLocalE2e(
        [
          '--scenario',
          'chat-app-litert-json-schema',
          '--device',
          'android',
          ...extra,
          '--dry-run',
        ],
        projectRoot: '/repo',
        displayShell: LocalE2eDisplayShell.posix,
      );
      for (final invalid in [
        ['--backend', 'cpu'],
        ['--model-path', '/m.litertlm'],
        ['--model-path', '/m.litertlm', '--backend', 'npu'],
        for (final secret in [
          'https://user:token@example.com/m.litertlm',
          'https://example.com/m.litertlm?X-Amz-Signature=abc',
          'https://example.com/m.litertlm#token',
          'https://[bad/token?x=1',
          'https://h:port/m?token=S',
          'HTTPS://user:token@example.com/m.litertlm',
        ])
          ['--model-path', secret, '--backend', 'cpu'],
      ]) {
        final rejected = await dryRun(invalid);
        expect(rejected.exitCode, 64, reason: '$invalid');
        expect(rejected.stdout, isNot(contains('token')));
        expect(rejected.stderr, isNot(contains('token')));
      }
      final path = await dryRun([
        '--model-path',
        '/data/local/tmp/Qwen3-0.6B.litertlm',
        '--backend',
        'gpu',
      ]);
      expect(path.exitCode, 0);
      expect(
        path.stdout,
        contains(
          'integration_test/litert_lm_json_schema_e2e_test.dart -d android '
          '--dart-define=LITERT_LM_MODEL=/data/local/tmp/Qwen3-0.6B.litertlm '
          '--dart-define=LITERT_LM_BACKEND=gpu',
        ),
      );
      final upper = await dryRun([
        '--model-path',
        'HTTPS://example.com/Qwen3-0.6B.litertlm',
        '--backend',
        'cpu',
      ]);
      expect(
        upper.stdout,
        contains(
          '--dart-define=LITERT_LM_MODEL_URL='
          'HTTPS://example.com/Qwen3-0.6B.litertlm',
        ),
      );
      final url = await dryRun([
        '--model-path',
        'http://10.0.2.2:8765/gemma-4-E2B-it.litertlm',
        '--backend',
        'cpu',
      ]);
      expect(
        url.stdout,
        contains(
          '--dart-define=LITERT_LM_MODEL_URL='
          'http://10.0.2.2:8765/gemma-4-E2B-it.litertlm',
        ),
      );
    });

    for (final (scenario, device, testFile) in [
      (
        'chat-app-litert-read-only-bundle',
        'ios',
        'litert_lm_read_only_bundle_e2e_test.dart',
      ),
      (
        'chat-app-image-settings-comparison',
        'ios',
        'image_settings_comparison_e2e_test.dart',
      ),
      (
        'chat-app-text-image-coexistence',
        'android',
        'text_image_coexistence_e2e_test.dart',
      ),
    ]) {
      test('dry-runs $scenario on $device', () async {
        final result = await runLocalE2e(
          ['--scenario', scenario, '--device', device, '--dry-run'],
          projectRoot: '/repo',
          displayShell: LocalE2eDisplayShell.posix,
        );

        expect(result.exitCode, 0);
        expect(
          result.stdout,
          contains(
            'cd /repo/example/chat_app && flutter test --run-skipped '
            '-t local-only integration_test/$testFile -d $device',
          ),
        );
        if (scenario == 'chat-app-litert-read-only-bundle') {
          expect(result.stdout, isNot(contains('LITERT_READ_ONLY_MODEL')));
        }
      });
    }

    test('the read-only bundle scenario passes a supplied model', () async {
      final result = await runLocalE2e(
        const [
          '--scenario',
          'chat-app-litert-read-only-bundle',
          '--device',
          'macos',
          '--model-path',
          '/models/Qwen3-0.6B.litertlm',
          '--dry-run',
        ],
        projectRoot: '/repo',
        displayShell: LocalE2eDisplayShell.posix,
      );

      expect(result.exitCode, 0);
      expect(
        result.stdout,
        contains(
          'cd /repo/example/chat_app && '
          '/repo/tool/testing/without_app_nap.sh '
          'com.example.llamaDartChatExample flutter test --run-skipped '
          '-t local-only '
          'integration_test/litert_lm_read_only_bundle_e2e_test.dart '
          '-d macos '
          '--dart-define=LITERT_READ_ONLY_MODEL=/models/Qwen3-0.6B.litertlm',
        ),
      );
    });

    test('dry-runs the micro-batch sweep device scenario', () async {
      final result = await runLocalE2e(
        const [
          '--scenario',
          'chat-app-micro-batch-sweep',
          '--device',
          'android',
          '--model-path',
          '/data/local/tmp/Qwen3.5-0.8B-Q4_0.gguf',
          '--dry-run',
        ],
        projectRoot: '/repo',
        displayShell: LocalE2eDisplayShell.posix,
      );

      expect(result.exitCode, 0);
      expect(
        result.stdout,
        contains(
          'cd /repo/example/chat_app && flutter test --run-skipped '
          '-t local-only '
          'integration_test/micro_batch_sweep_e2e_test.dart '
          '-d android '
          '--dart-define=MICRO_BATCH_SWEEP_MODEL='
          '/data/local/tmp/Qwen3.5-0.8B-Q4_0.gguf',
        ),
      );
    });

    test('dry-runs Web Qwen3-ASR file and microphone transcription', () async {
      final result = await runLocalE2e(
        const [
          '--scenario',
          'chat-app-web-speech-to-text-smoke',
          '--audio-path',
          'test/fixtures/speech.wav',
          '--model-url',
          'https://example.com/qwen-asr.gguf',
          '--mmproj-url',
          'https://example.com/qwen-asr-mmproj.gguf',
          '--expect',
          'Known transcript.',
          '--skip-build',
          '--python',
          '/custom/python',
          '--dry-run',
        ],
        projectRoot: '/repo',
        displayShell: LocalE2eDisplayShell.posix,
      );

      expect(result.exitCode, 0);
      expect(result.stdout, contains('validate_chat_app_web_build.sh'));
      expect(
        result.stdout,
        contains('--model-url https://example.com/qwen-asr.gguf'),
      );
      expect(
        result.stdout,
        contains('--mmproj-url https://example.com/qwen-asr-mmproj.gguf'),
      );
      expect(
        result.stdout,
        contains('--speech-audio-path test/fixtures/speech.wav'),
      );
      expect(result.stdout, contains('--speech-microphone'));
      expect(result.stdout, contains('--microphone-max-wer 0.1'));
      expect(result.stdout, isNot(contains('--microphone-allow-any-response')));
      expect(result.stdout, contains("--expect 'Known transcript.'"));
      expect(result.stdout, contains('--gpu-layers 0'));
      expect(result.stdout, isNot(contains('--expect-gpu-active')));
      expect(result.stdout, isNot(contains('--expect-core-variant')));
    });

    for (final (scenario, flags) in [
      (
        'chat-app-web-speech-to-text-webgpu-smoke',
        '--backend-index 0 --gpu-layers 99 --expect-gpu-active true',
      ),
      (
        'chat-app-web-speech-to-text-mem64-smoke',
        '--gpu-layers 0 --mem64 --expect-gpu-active false '
            '--expect-core-variant wasm64',
      ),
      (
        'chat-app-web-speech-to-text-webgpu-mem64-smoke',
        '--backend-index 0 --gpu-layers 99 --mem64 --expect-gpu-active true '
            '--expect-core-variant wasm64',
      ),
    ]) {
      test('dry-runs $scenario with its runtime expectations', () async {
        final result = await runLocalE2e(
          [
            '--scenario',
            scenario,
            '--audio-path',
            'test/fixtures/speech.wav',
            '--expect',
            'Known transcript.',
            '--skip-build',
            '--dry-run',
          ],
          projectRoot: '/repo',
          displayShell: LocalE2eDisplayShell.posix,
        );

        expect(result.exitCode, 0, reason: result.stderr);
        expect(result.stdout, contains(flags));
        expect(result.stdout, contains('--speech-microphone'));
        expect(result.stdout, contains('--microphone-max-wer 0.1'));
        expect(
          result.stdout,
          contains('playwright_chat_app_real_model_smoke.py'),
        );
      });
    }

    for (final (label, args, diagnostics) in [
      for (final scenario in [
        'chat-app-web-speech-to-text-webgpu-smoke',
        'chat-app-web-speech-to-text-mem64-smoke',
        'chat-app-web-speech-to-text-webgpu-mem64-smoke',
      ])
        (
          '$scenario without a fixture',
          ['--scenario', scenario, '--dry-run'],
          ['--audio-path', scenario],
        ),
      (
        'Web microphone lifecycle with non-WAV audio',
        [
          '--scenario',
          'chat-app-web-microphone-lifecycle',
          '--audio-path',
          'test/fixtures/speech.mp3',
          '--expect',
          'Known transcript.',
          '--dry-run',
        ],
        ['requires a WAV --audio-path'],
      ),
      (
        'Web speech smoke without a fixture',
        ['--scenario', 'chat-app-web-speech-to-text-smoke', '--dry-run'],
        ['--audio-path', '--expect'],
      ),
      (
        'image generation without an SDXS model',
        ['--scenario', 'image-generation-smoke', '--dry-run'],
        ['--model-path <sdxs.gguf> is required'],
      ),
      (
        'chat app web image generation without an SDXS model',
        ['--scenario', 'chat-app-web-image-generation', '--dry-run'],
        [
          '--model-path <sdxs.gguf> is required for chat-app-web-image-generation',
        ],
      ),
      (
        'web image generation without an SDXS model',
        ['--scenario', 'web-image-generation', '--dry-run'],
        ['--model-path <sdxs.gguf> is required for web-image-generation'],
      ),
      for (final (name, provided) in [
        ('model', ['--head-path', 'models/laya-head.safetensors']),
        ('head', ['--model-path', 'models/laya-Q8_0.gguf']),
      ])
        (
          'decision smoke without a $name path',
          ['--scenario', 'decision-model-smoke', ...provided, '--dry-run'],
          [
            '--model-path and --head-path are required for decision-model-smoke.',
          ],
        ),
      (
        'decision config without a head path',
        [
          '--scenario',
          'decision-model-smoke',
          '--model-path',
          'models/laya-Q8_0.gguf',
          '--config-path',
          'checkpoint/rl_agent_config.json',
          '--dry-run',
        ],
        ['--config-path requires --head-path.'],
      ),
      (
        'GGUF image input without a projector',
        [
          '--scenario',
          'gguf-chat-features-smoke',
          '--model-path',
          'models/Qwen3.5-0.8B-Q4_K_M.gguf',
          '--image-path',
          'test/fixtures/image.png',
          '--dry-run',
        ],
        ['--image-path requires --mmproj-path'],
      ),
      for (final (scenario, dryRun) in [
        ('llama-cpp-speculative-benchmark', true),
        ('llama-cpp-chat-template-smoke', false),
        ('gemma4-mtp-smoke', true),
        ('native-embedding-benchmark', true),
        ('native-embedding-sweep', true),
        ('litert-lm-chat-features-smoke', false),
      ])
        (
          '$scenario without a model path',
          ['--scenario', scenario, if (dryRun) '--dry-run'],
          ['--model-path is required for $scenario'],
        ),
    ]) {
      test('rejects $label', () async {
        final result = await runLocalE2e(
          args,
          projectRoot: '/repo',
          displayShell: LocalE2eDisplayShell.posix,
        );

        expect(result.exitCode, 64, reason: result.stderr);
        for (final diagnostic in diagnostics) {
          expect(result.stderr, contains(diagnostic));
        }
      });
    }

    test('dry-runs the Web microphone lifecycle on a WAV transcript', () async {
      final result = await runLocalE2e(
        const [
          '--scenario',
          'chat-app-web-microphone-lifecycle',
          '--audio-path',
          'test/fixtures/speech.wav',
          '--expect',
          'Known transcript.',
          '--skip-build',
          '--dry-run',
        ],
        projectRoot: '/repo',
        displayShell: LocalE2eDisplayShell.posix,
      );

      expect(result.exitCode, 0, reason: result.stderr);
      expect(
        result.stdout,
        contains('playwright_chat_app_microphone_lifecycle.py'),
      );
      expect(
        result.stdout,
        contains('--speech-audio-path test/fixtures/speech.wav'),
      );
      expect(result.stdout, contains("--reference 'Known transcript.'"));
      expect(result.stdout, contains('--mmproj-url'));
    });

    for (final fixture in ['speech.mp3', 'speech.FLAC']) {
      test('dry-runs Web Qwen3-ASR $fixture file transcription only', () async {
        final result = await runLocalE2e(
          [
            '--scenario',
            'chat-app-web-speech-to-text-smoke',
            '--audio-path',
            'test/fixtures/$fixture',
            '--expect',
            'Known transcript.',
            '--skip-build',
            '--dry-run',
          ],
          projectRoot: '/repo',
          displayShell: LocalE2eDisplayShell.posix,
        );

        expect(result.exitCode, 0);
        expect(
          result.stdout,
          contains('--speech-audio-path test/fixtures/$fixture'),
        );
        expect(result.stdout, isNot(contains('--speech-microphone')));
        expect(result.stdout, isNot(contains('--microphone-max-wer')));
      });
    }

    test('dry-runs Web Qwen3-TTS synthesis and WAV export', () async {
      final result = await runLocalE2e(
        const [
          '--scenario',
          'chat-app-web-text-to-speech-smoke',
          '--model-url',
          'https://example.com/qwen-tts.gguf',
          '--mmproj-url',
          'https://example.com/qwen-tts-mmproj.gguf',
          '--audio-path',
          'test/fixtures/speaker.wav',
          '--skip-build',
          '--python',
          '/custom/python',
          '--dry-run',
        ],
        projectRoot: '/repo',
        displayShell: LocalE2eDisplayShell.posix,
      );

      expect(result.exitCode, 0);
      expect(result.stdout, contains('validate_chat_app_web_build.sh'));
      expect(
        result.stdout,
        contains('playwright_chat_app_text_to_speech_smoke.py'),
      );
      expect(
        result.stdout,
        contains('--model-url https://example.com/qwen-tts.gguf'),
      );
      expect(
        result.stdout,
        contains('--mmproj-url https://example.com/qwen-tts-mmproj.gguf'),
      );
      expect(
        result.stdout,
        contains('--speaker-audio-path test/fixtures/speaker.wav'),
      );
    });

    test(
      'production smoke builds once and tests root with separate model server',
      () async {
        final result = await runLocalE2e(
          const ['--scenario', 'chat-app-web-production-smoke', '--dry-run'],
          projectRoot: '/repo',
          displayShell: LocalE2eDisplayShell.posix,
        );
        expect(result.exitCode, 0);
        final output = result.stdout.toString();
        expect(
          'scripts/build_chat_app_web.sh'.allMatches(output),
          hasLength(1),
        );
        expect(output, contains('CHAT_APP_BASE_HREF=/'));
        expect(
          output,
          contains(
            '--directory example/chat_app/build/web --port 7358 --coep require-corp',
          ),
        );
        expect(output, contains('--cors-origin http://127.0.0.1:7358'));
        expect(
          output,
          contains('http://127.0.0.1:7358/?llamadart_mock_bridge=echo'),
        );
        expect(
          output,
          contains(
            '--model-url http://127.0.0.1:7359/.dart_tool/test_models/stories15M.gguf',
          ),
        );
        expect(
          output,
          contains(
            'playwright_chat_app_real_model_smoke.py http://127.0.0.1:7358/',
          ),
        );
        expect(
          output,
          contains(
            '--expect-penalty-prompt-tokens-probe '
            '--expect-penalty-prompt-tokens-option absent',
          ),
        );
        final reuse = await runLocalE2e(
          const [
            '--scenario',
            'chat-app-web-production-smoke',
            '--skip-build',
            '--dry-run',
          ],
          projectRoot: '/repo',
          displayShell: LocalE2eDisplayShell.posix,
        );
        expect(reuse.exitCode, 0);
        expect(
          reuse.stdout,
          contains('scripts/validate_chat_app_web_build.sh'),
        );
        expect(reuse.stdout, isNot(contains('scripts/build_chat_app_web.sh')));
      },
    );

    test(
      'dry-runs Web real-model smoke with build, serve, and Playwright steps',
      () async {
        final result = await runLocalE2e(
          const [
            '--scenario',
            'chat-app-web-real-model-smoke',
            '--model-url',
            'http://127.0.0.1:7358/models/tiny.gguf',
            '--expect',
            'ok',
            '--allow-any-response',
            '--python',
            '/custom/python',
            '--dry-run',
          ],
          projectRoot: '/repo',
          displayShell: LocalE2eDisplayShell.posix,
        );

        expect(result.exitCode, 0);
        expect(result.stdout, contains('scripts/build_chat_app_web.sh'));
        expect(
          result.stdout,
          contains(
            'CHAT_APP_BASE_HREF=/example/chat_app/build/web/ '
            'bash scripts/build_chat_app_web.sh',
          ),
        );
        expect(result.stdout, contains('serve_static_with_headers.dart'));
        expect(
          result.stdout,
          contains('playwright_chat_app_real_model_smoke.py'),
        );
        expect(
          result.stdout,
          contains(
            '/custom/python tool/testing/playwright_chat_app_real_model_smoke.py',
          ),
        );
        expect(
          result.stdout,
          contains('--model-url http://127.0.0.1:7358/models/tiny.gguf'),
        );
        expect(result.stdout, contains('--expect ok'));
        expect(result.stdout, contains('--allow-any-response'));
        expect(
          result.stdout,
          contains(
            '--expect-penalty-prompt-tokens-probe '
            '--expect-penalty-prompt-tokens-option absent',
          ),
        );
        expect(result.stdout, isNot(contains('--tools')));
      },
    );

    test('dry-runs the Web tool penalty smoke and requires a model', () async {
      final missing = await runLocalE2e(
        const ['--scenario', 'chat-app-web-tool-penalty-smoke', '--dry-run'],
        projectRoot: '/repo',
        displayShell: LocalE2eDisplayShell.posix,
      );
      expect(missing.exitCode, 64);
      expect(missing.stderr, contains('--model-url'));

      final anyResponse = await runLocalE2e(
        const [
          '--scenario',
          'chat-app-web-tool-penalty-smoke',
          '--model-url',
          'http://127.0.0.1:7358/models/tools.gguf',
          '--allow-any-response',
          '--dry-run',
        ],
        projectRoot: '/repo',
        displayShell: LocalE2eDisplayShell.posix,
      );
      expect(anyResponse.exitCode, 64);
      expect(anyResponse.stderr, contains('--allow-any-response'));

      final result = await runLocalE2e(
        const [
          '--scenario',
          'chat-app-web-tool-penalty-smoke',
          '--model-url',
          'http://127.0.0.1:7358/models/tools.gguf',
          '--dry-run',
        ],
        projectRoot: '/repo',
        displayShell: LocalE2eDisplayShell.posix,
      );
      expect(result.exitCode, 0, reason: result.stderr);
      expect(result.stdout, isNot(contains('--allow-any-response')));
      expect(result.stdout, contains('--expect 12'));
      expect(
        result.stdout,
        contains(
          "--tools --prompt 'What is the weather in Paris right now?' "
          '--max-tokens 128 --context-size 2048 '
          '--expect-tool-call getWeather --expect-tool-argument city=Paris '
          '--expect-tool-result thunderstorms '
          '--expect-penalty-prompt-tokens-probe '
          '--expect-penalty-prompt-tokens-option absent --expect-eager-grammar',
        ),
      );
    });

    test(
      'dry-runs Web mock smoke with build, serve, and Playwright steps',
      () async {
        final result = await runLocalE2e(
          const [
            '--scenario',
            'chat-app-web-mock-smoke',
            '--model-url',
            'https://example.com/custom-mock.gguf',
            '--python',
            '/custom/python',
            '--dry-run',
          ],
          projectRoot: '/repo',
          displayShell: LocalE2eDisplayShell.posix,
        );

        expect(result.exitCode, 0);
        expect(result.stdout, contains('scripts/build_chat_app_web.sh'));
        expect(result.stdout, contains('serve_static_with_headers.dart'));
        expect(result.stdout, contains('playwright_chat_app_mock_smoke.py'));
        expect(
          result.stdout,
          contains(
            '/custom/python tool/testing/playwright_chat_app_mock_smoke.py',
          ),
        );
        expect(
          result.stdout,
          contains(
            'http://127.0.0.1:7358/example/chat_app/build/web/?llamadart_mock_bridge=echo',
          ),
        );
        expect(
          result.stdout,
          contains('--model-url https://example.com/custom-mock.gguf'),
        );
      },
    );

    test('validates an existing chat web build when skipped', () async {
      final result = await runLocalE2e(
        const [
          '--scenario',
          'chat-app-web-mock-smoke',
          '--skip-build',
          '--dry-run',
        ],
        projectRoot: '/repo',
        displayShell: LocalE2eDisplayShell.posix,
      );

      expect(result.exitCode, 0);
      expect(
        result.stdout,
        contains('bash scripts/validate_chat_app_web_build.sh'),
      );
      expect(result.stdout, isNot(contains('scripts/build_chat_app_web.sh')));
      expect(
        result.stdout,
        contains('http://127.0.0.1:7358/example/chat_app/build/web/'),
      );
    });

    test('prefers repo-local Playwright Python by default', () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'run_local_e2e_python_test_',
      );
      addTearDown(() => tempDir.delete(recursive: true));

      final pythonPath = Platform.isWindows
          ? '${tempDir.path}/.dart_tool/playwright-python/Scripts/python.exe'
          : '${tempDir.path}/.dart_tool/playwright-python/bin/python';
      await File(pythonPath).create(recursive: true);

      final result = await runLocalE2e(
        [
          '--scenario',
          'chat-app-web-litert-gemma4-smoke',
          '--skip-build',
          '--dry-run',
        ],
        projectRoot: tempDir.path,
        displayShell: LocalE2eDisplayShell.posix,
      );

      expect(result.exitCode, 0);
      expect(result.stdout, contains(pythonPath));
      expect(
        result.stdout,
        contains('bash scripts/validate_chat_app_web_build.sh'),
      );
      expect(
        result.stdout,
        contains('tool/testing/playwright_chat_app_real_model_smoke.py'),
      );
    });

    test(
      'dry-runs GGUF chat feature smoke with model path and backend',
      () async {
        final result = await runLocalE2e(
          const [
            '--scenario',
            'gguf-chat-features-smoke',
            '--model-path',
            'models/Qwen3.5-0.8B-Q4_K_M.gguf',
            '--backend',
            'cpu',
            '--dry-run',
          ],
          projectRoot: '/repo',
          displayShell: LocalE2eDisplayShell.posix,
        );

        expect(result.exitCode, 0);
        expect(result.stdout, contains('gguf-chat-features-smoke'));
        expect(
          result.stdout,
          contains(
            "cd /repo && GGUF_AUDIO_PATH='' "
            "GGUF_AUDIO_EXPECTED_TEXT='' dart run "
            'tool/gguf_chat_features_smoke.dart '
            'models/Qwen3.5-0.8B-Q4_K_M.gguf cpu',
          ),
        );
      },
    );

    test('dry-runs GGUF chat feature smoke with multimodal inputs', () async {
      final result = await runLocalE2e(
        const [
          '--scenario',
          'gguf-chat-features-smoke',
          '--model-path',
          'models/Qwen3.5-0.8B-Q4_K_M.gguf',
          '--backend',
          'cpu',
          '--mmproj-path',
          'models/Qwen3.5-0.8B-mmproj-F16.gguf',
          '--image-path',
          'test/fixtures/image.png',
          '--dry-run',
        ],
        projectRoot: '/repo',
        displayShell: LocalE2eDisplayShell.posix,
      );

      expect(result.exitCode, 0);
      expect(
        result.stdout,
        contains(
          "cd /repo && GGUF_AUDIO_PATH='' "
          "GGUF_AUDIO_EXPECTED_TEXT='' dart run "
          'tool/gguf_chat_features_smoke.dart '
          'models/Qwen3.5-0.8B-Q4_K_M.gguf cpu '
          'models/Qwen3.5-0.8B-mmproj-F16.gguf test/fixtures/image.png',
        ),
      );
    });

    test('dry-runs GGUF audio chat with an exact expected answer', () async {
      final result = await runLocalE2e(
        const [
          '--scenario',
          'gguf-audio-chat-smoke',
          '--model-path',
          'models/gemma-4-E2B-it-Q4_K_S.gguf',
          '--backend',
          'metal',
          '--mmproj-path',
          'models/gemma-4-E2B-it-mmproj-F16.gguf',
          '--audio-path',
          'test/fixtures/question.wav',
          '--expect',
          '4',
          '--dry-run',
        ],
        projectRoot: '/repo',
        displayShell: LocalE2eDisplayShell.posix,
      );

      expect(result.exitCode, 0);
      expect(
        result.stdout,
        contains('GGUF_AUDIO_PATH=test/fixtures/question.wav'),
      );
      expect(result.stdout, contains('GGUF_AUDIO_EXPECTED_TEXT=4'));
      expect(
        result.stdout,
        contains(
          'dart run tool/gguf_chat_features_smoke.dart '
          'models/gemma-4-E2B-it-Q4_K_S.gguf metal '
          'models/gemma-4-E2B-it-mmproj-F16.gguf',
        ),
      );
    });

    test('requires an exact expected GGUF audio answer', () async {
      final result = await runLocalE2e(
        const [
          '--scenario',
          'gguf-audio-chat-smoke',
          '--model-path',
          'models/gemma-4-E2B-it-Q4_K_S.gguf',
          '--mmproj-path',
          'models/gemma-4-E2B-it-mmproj-F16.gguf',
          '--audio-path',
          'test/fixtures/question.wav',
          '--dry-run',
        ],
        projectRoot: '/repo',
        displayShell: LocalE2eDisplayShell.posix,
      );

      expect(result.exitCode, 64);
      expect(result.stderr, contains('a nonempty --expect'));
      expect(result.stderr, contains('gguf-audio-chat-smoke'));
    });

    test('rejects image input for the dedicated GGUF audio smoke', () async {
      final result = await runLocalE2e(
        const [
          '--scenario',
          'gguf-audio-chat-smoke',
          '--model-path',
          'models/gemma-4-E2B-it-Q4_K_S.gguf',
          '--mmproj-path',
          'models/gemma-4-E2B-it-mmproj-F16.gguf',
          '--image-path',
          'test/fixtures/image.png',
          '--audio-path',
          'test/fixtures/question.wav',
          '--expect',
          '4',
          '--dry-run',
        ],
        projectRoot: '/repo',
        displayShell: LocalE2eDisplayShell.posix,
      );

      expect(result.exitCode, 64);
      expect(result.stderr, contains('--image-path is not supported'));
    });

    test('dry-runs typed speech-to-text with exact fixture inputs', () async {
      final result = await runLocalE2e(
        const [
          '--scenario',
          'speech-to-text-smoke',
          '--model-path',
          'models/Qwen3-ASR-0.6B-Q8_0.gguf',
          '--mmproj-path',
          'models/mmproj-Qwen3-ASR-0.6B-Q8_0.gguf',
          '--audio-path',
          'test/fixtures/speech.wav',
          '--expect',
          'Known transcript.',
          '--dry-run',
        ],
        projectRoot: '/repo',
        displayShell: LocalE2eDisplayShell.posix,
      );

      expect(result.exitCode, 0);
      expect(result.stdout, contains('speech-to-text-smoke'));
      expect(
        result.stdout,
        contains('LLAMADART_STT_MODEL_PATH=models/Qwen3-ASR-0.6B-Q8_0.gguf'),
      );
      expect(
        result.stdout,
        contains(
          'LLAMADART_STT_MMPROJ_PATH=models/mmproj-Qwen3-ASR-0.6B-Q8_0.gguf',
        ),
      );
      expect(
        result.stdout,
        contains('LLAMADART_STT_AUDIO_PATH=test/fixtures/speech.wav'),
      );
      expect(
        result.stdout,
        contains("LLAMADART_STT_EXPECTED_TEXT='Known transcript.'"),
      );
      expect(
        result.stdout,
        contains('test/e2e/backends/speech_to_text_e2e_test.dart'),
      );
    });

    test('dry-runs typed speech-to-text with the default fixture', () async {
      final result = await runLocalE2e(
        const [
          '--scenario',
          'speech-to-text-smoke',
          '--model-path',
          'models/Qwen3-ASR-0.6B-Q8_0.gguf',
          '--mmproj-path',
          'models/mmproj-Qwen3-ASR-0.6B-Q8_0.gguf',
          '--dry-run',
        ],
        projectRoot: '/repo',
        displayShell: LocalE2eDisplayShell.posix,
      );

      expect(result.exitCode, 0, reason: result.stderr);
      expect(
        result.stdout,
        contains(
          'LLAMADART_STT_AUDIO_PATH=test/fixtures/librispeech_dev_clean/'
          '1272-128104-0000.wav',
        ),
      );
      expect(
        result.stdout,
        contains(
          "LLAMADART_STT_EXPECTED_TEXT='Mr. Quilter is the apostle of the middle "
          "classes, and we are glad to welcome his gospel.'",
        ),
      );
    });

    test('requires an expected speech transcript with custom audio', () async {
      final result = await runLocalE2e(
        const [
          '--scenario',
          'speech-to-text-smoke',
          '--model-path',
          'models/Qwen3-ASR-0.6B-Q8_0.gguf',
          '--mmproj-path',
          'models/mmproj-Qwen3-ASR-0.6B-Q8_0.gguf',
          '--audio-path',
          'test/fixtures/speech.wav',
          '--dry-run',
        ],
        projectRoot: '/repo',
        displayShell: LocalE2eDisplayShell.posix,
      );

      expect(result.exitCode, 64);
      expect(result.stderr, contains('a nonempty --expect'));
    });

    test('requires custom audio with an expected speech transcript', () async {
      final result = await runLocalE2e(
        const [
          '--scenario',
          'speech-to-text-smoke',
          '--model-path',
          'models/Qwen3-ASR-0.6B-Q8_0.gguf',
          '--mmproj-path',
          'models/mmproj-Qwen3-ASR-0.6B-Q8_0.gguf',
          '--expect',
          'Known transcript.',
          '--dry-run',
        ],
        projectRoot: '/repo',
        displayShell: LocalE2eDisplayShell.posix,
      );

      expect(result.exitCode, 64);
      expect(
        result.stderr,
        contains('pass --audio-path with --expect or omit both'),
      );
    });

    test(
      'dry-runs speech-to-text-stream-smoke in developer smoke mode',
      () async {
        final result = await runLocalE2e(
          const [
            '--scenario',
            'speech-to-text-stream-smoke',
            '--backend',
            'cpu',
            '--dry-run',
          ],
          projectRoot: '/repo',
          displayShell: LocalE2eDisplayShell.posix,
          environment: const <String, String>{},
        );

        expect(result.exitCode, 0);
        expect(result.stdout, contains('LLAMADART_STT_STREAM_BACKEND=cpu'));
        expect(result.stdout, contains('--run-skipped'));
        expect(result.stdout, contains('Voxtral Realtime 300s fast-producer'));
        expect(result.stdout, contains('LFM3-Audio 300s fast-producer'));
        expect(result.stdout, isNot(contains('300s live-paced')));
        expect(result.stdout, isNot(contains('--preflight')));
      },
    );

    test(
      'dry-runs speech-to-text-stream-smoke in strict qualify mode',
      () async {
        final result = await runLocalE2e(
          const [
            '--scenario',
            'speech-to-text-stream-smoke',
            '--backend',
            'cuda',
            '--dry-run',
          ],
          projectRoot: '/repo',
          displayShell: LocalE2eDisplayShell.posix,
          environment: const <String, String>{
            'LLAMADART_STT_STREAM_QUALIFY': '1',
          },
        );

        expect(result.exitCode, 0);
        expect(result.stdout, contains('LLAMADART_STT_STREAM_BACKEND=cuda'));
        expect(result.stdout, contains('--preflight'));
        expect(result.stdout, contains('Voxtral Realtime 300s live-paced'));
        expect(result.stdout, contains('LFM3-Audio 300s live-paced'));
        expect(result.stdout, contains('--evaluate'));
        expect(result.stdout, contains('--backend cuda'));
        expect(result.stdout, contains('--run-skipped'));
      },
    );

    test(
      'speech-to-text-stream-smoke qualification requires cpu or cuda',
      () async {
        for (final backend in [null, 'auto', 'metal']) {
          final result = await runLocalE2e(
            [
              '--scenario',
              'speech-to-text-stream-smoke',
              if (backend != null) ...['--backend', backend],
              '--dry-run',
            ],
            projectRoot: '/repo',
            environment: const {'LLAMADART_STT_STREAM_QUALIFY': '1'},
          );
          expect(result.exitCode, 64, reason: 'backend: $backend');
          expect(result.stderr, contains('requires --backend cpu or cuda'));
        }
      },
    );

    test(
      'speech-to-text-stream-smoke defaults to auto outside qualification',
      () async {
        final result = await runLocalE2e(
          ['--scenario', 'speech-to-text-stream-smoke', '--dry-run'],
          projectRoot: '/repo',
          displayShell: LocalE2eDisplayShell.posix,
          environment: const {},
        );
        expect(result.exitCode, 0);
        expect(result.stdout, contains('LLAMADART_STT_STREAM_BACKEND=auto'));
      },
    );

    test('dry-runs dedicated LiteRT-LM ASR with exact inputs', () async {
      final result = await runLocalE2e(
        const [
          '--scenario',
          'litert-lm-asr-smoke',
          '--model-path',
          'models/moonshine.tflite',
          '--tokenizer-path',
          'models/tokenizer.json',
          '--audio-path',
          'test/fixtures/speech.wav',
          '--model-preset',
          'moonshine-tiny',
          '--expect',
          'Known transcript.',
          '--dry-run',
        ],
        projectRoot: '/repo',
        displayShell: LocalE2eDisplayShell.posix,
      );

      expect(result.exitCode, 0);
      expect(result.stdout, contains('litert-lm-asr-smoke'));
      expect(result.stdout, contains('tool/litert_lm_asr_smoke.dart'));
      expect(result.stdout, contains('models/moonshine.tflite'));
      expect(result.stdout, contains('models/tokenizer.json'));
      expect(result.stdout, contains('test/fixtures/speech.wav'));
      expect(result.stdout, contains('moonshine-tiny'));
      expect(result.stdout, contains("'Known transcript.'"));
    });

    test('requires all dedicated LiteRT-LM ASR inputs', () async {
      final result = await runLocalE2e(
        const [
          '--scenario',
          'litert-lm-asr-smoke',
          '--model-path',
          'models/moonshine.tflite',
          '--audio-path',
          'test/fixtures/speech.wav',
          '--expect',
          'Known transcript.',
          '--dry-run',
        ],
        projectRoot: '/repo',
        displayShell: LocalE2eDisplayShell.posix,
      );

      expect(result.exitCode, 64);
      expect(result.stderr, contains('--tokenizer-path'));
    });

    test(
      'dry-runs hash-bound ASR preservation without an expectation',
      () async {
        final result = await runLocalE2e(
          const [
            '--scenario',
            'litert-lm-asr-preservation',
            '--model-path',
            'models/whisper.tflite',
            '--tokenizer-path',
            'models/tokenizer.json',
            '--audio-path',
            'test/fixtures/jfk.wav',
            '--dry-run',
          ],
          projectRoot: '/repo',
          displayShell: LocalE2eDisplayShell.posix,
        );
        expect(result.exitCode, 0);
        expect(
          result.stdout,
          contains('litert_lm_asr_preservation_e2e_test.dart'),
        );
        expect(result.stdout, contains('LITERT_LM_ASR_MODEL'));
        expect(result.stdout, contains('models/whisper.tflite'));
        expect(result.stdout, contains('LITERT_LM_ASR_TOKENIZER'));
        expect(result.stdout, contains('LITERT_LM_ASR_AUDIO'));
        expect(result.stdout, contains('--run-skipped'));
      },
    );

    test('requires all hash-bound ASR preservation fixture paths', () async {
      final result = await runLocalE2e(const [
        '--scenario',
        'litert-lm-asr-preservation',
        '--model-path',
        'models/whisper.tflite',
        '--audio-path',
        'test/fixtures/jfk.wav',
        '--dry-run',
      ], projectRoot: '/repo');
      expect(result.exitCode, 64);
      expect(result.stderr, contains('--tokenizer-path'));
    });

    test('rejects non-CPU ASR preservation requests', () async {
      final result = await runLocalE2e(const [
        '--scenario',
        'litert-lm-asr-preservation',
        '--model-path',
        'models/whisper.tflite',
        '--tokenizer-path',
        'models/tokenizer.json',
        '--audio-path',
        'test/fixtures/jfk.wav',
        '--backend',
        'gpu',
        '--dry-run',
      ], projectRoot: '/repo');
      expect(result.exitCode, 64);
      expect(result.stderr, contains('requires --backend cpu'));
    });

    test('dry-runs typed text-to-speech with model and projector', () async {
      final result = await runLocalE2e(
        const [
          '--scenario',
          'text-to-speech-smoke',
          '--model-path',
          'models/Qwen3-TTS-12Hz-1.7B-Base-Q4_K_M.gguf',
          '--mmproj-path',
          'models/mmproj-Qwen3-TTS-12Hz-1.7B-Base-Q8_0.gguf',
          '--dry-run',
        ],
        projectRoot: '/repo',
        displayShell: LocalE2eDisplayShell.posix,
      );

      expect(result.exitCode, 0);
      expect(result.stdout, contains('text-to-speech-smoke'));
      expect(
        result.stdout,
        contains(
          'LLAMADART_TTS_MODEL_PATH=models/Qwen3-TTS-12Hz-1.7B-Base-Q4_K_M.gguf',
        ),
      );
      expect(
        result.stdout,
        contains(
          'LLAMADART_TTS_MMPROJ_PATH=models/mmproj-Qwen3-TTS-12Hz-1.7B-Base-Q8_0.gguf',
        ),
      );
      expect(
        result.stdout,
        contains(
          'LLAMADART_TTS_OUTPUT_PATH=/repo/build/text-to-speech-smoke.wav',
        ),
      );
      expect(
        result.stdout,
        contains('test/e2e/backends/text_to_speech_e2e_test.dart'),
      );
    });

    test(
      'dry-runs the text-to-speech model families from the environment',
      () async {
        final result = await runLocalE2e(
          const ['--scenario', 'text-to-speech-models-smoke', '--dry-run'],
          projectRoot: '/repo',
          displayShell: LocalE2eDisplayShell.posix,
        );

        expect(result.exitCode, 0);
        expect(
          result.stdout,
          contains(
            'LLAMADART_TTS_OUTPUT_DIR=/repo/build/text-to-speech-models',
          ),
        );
        expect(
          result.stdout,
          contains('test/e2e/backends/text_to_speech_models_e2e_test.dart'),
        );
      },
    );

    test('requires a model and projector for text-to-speech', () async {
      final result = await runLocalE2e(
        const [
          '--scenario',
          'text-to-speech-smoke',
          '--model-path',
          'models/Qwen3-TTS-12Hz-1.7B-Base-Q4_K_M.gguf',
          '--dry-run',
        ],
        projectRoot: '/repo',
        displayShell: LocalE2eDisplayShell.posix,
      );

      expect(result.exitCode, 64);
      expect(result.stderr, contains('--model-path and --mmproj-path'));
    });

    test('dry-runs image generation in the opted-in example', () async {
      final result = await runLocalE2e(
        const [
          '--scenario',
          'image-generation-smoke',
          '--model-path',
          'models/sdxs-512-tinySDdistilled_Q8_0.gguf',
          '--dry-run',
        ],
        projectRoot: '/repo',
        displayShell: LocalE2eDisplayShell.posix,
      );

      expect(result.exitCode, 0);
      expect(
        result.stdout,
        contains(
          "cd /repo/example/basic_app && LLAMADART_SDXS_MODEL="
          "models/sdxs-512-tinySDdistilled_Q8_0.gguf "
          "LLAMADART_IMAGE_OUTPUT_DIR=/repo/build/image-generation-smoke "
          "dart test --configuration test/image_generation_smoke.yaml -t local-only "
          "test/image_generation_e2e_test.dart",
        ),
      );
      expect(result.stdout, isNot(contains('--run-skipped')));
    });

    test('image smoke configuration preserves unavailable-case skips', () async {
      final directory = Directory.systemTemp.createTempSync(
        'image-smoke-skip-',
      );
      addTearDown(() => directory.deleteSync(recursive: true));
      final fixture = File('${directory.path}/skip_control_test.dart');
      fixture.writeAsStringSync("""
@Tags(['local-only'])
library;
import 'package:test/test.dart';
void main() {
  test('available image control', () => expect(1, 1));
  test('unavailable image control', () => fail('skip was overridden'),
      skip: 'Unavailable model negative control');
}
""");
      // Resolve only package:test in the scratch package. A nested root
      // `dart test` re-bundles native assets held open by the parent on Windows.
      final testLibrary = (await Isolate.resolvePackageUri(
        Uri.parse('package:test/test.dart'),
      ))!;
      final testPubspec = File.fromUri(
        testLibrary.resolve('../pubspec.yaml'),
      ).readAsStringSync();
      final testVersion = RegExp(
        r'^version: ([^\s]+)$',
        multiLine: true,
      ).firstMatch(testPubspec)!.group(1)!;
      File('${directory.path}/pubspec.yaml').writeAsStringSync("""
name: image_smoke_skip_control
environment:
  sdk: ^3.10.7
dev_dependencies:
  test: $testVersion
""");
      final prepared = await Process.run(Platform.resolvedExecutable, [
        'pub',
        'get',
        '--offline',
      ], workingDirectory: directory.path);
      expect(
        prepared.exitCode,
        0,
        reason: '${prepared.stdout}\n${prepared.stderr}',
      );
      final configuration = File(
        'example/basic_app/test/image_generation_smoke.yaml',
      ).absolute.path;
      final result = await Process.run(Platform.resolvedExecutable, [
        'test',
        '--configuration',
        configuration,
        '-t',
        'local-only',
        '-r',
        'expanded',
        fixture.path,
      ], workingDirectory: directory.path);
      expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
      expect(result.stdout, contains('Unavailable model negative control'));
      expect(result.stdout, contains('+1 ~1: All tests passed!'));
    });

    test('dry-runs the image exit teardown in the opted-in example, and '
        'requires its model', () async {
      final missing = await runLocalE2e(
        const ['--scenario', 'image-exit-teardown', '--dry-run'],
        projectRoot: '/repo',
        displayShell: LocalE2eDisplayShell.posix,
      );
      expect(missing.exitCode, 64);

      final result = await runLocalE2e(
        const [
          '--scenario',
          'image-exit-teardown',
          '--model-path',
          '/sdxs.gguf',
          '--dry-run',
        ],
        projectRoot: '/repo',
        displayShell: LocalE2eDisplayShell.posix,
      );
      expect(result.exitCode, 0);
      expect(
        result.stdout,
        contains(
          'cd /repo/example/basic_app && IMAGE_EXIT_MODEL=/sdxs.gguf '
          '${Platform.isLinux ? 'IMAGE_EXIT_BACKEND=auto IMAGE_EXIT_CHAT_BACKEND=auto ' : ''}'
          'dart test --run-skipped -t local-only '
          'test/image_exit_teardown_e2e_test.dart',
        ),
      );

      final cpu = await runLocalE2e(
        const [
          '--scenario',
          'image-exit-teardown',
          '--model-path',
          '/sdxs.gguf',
          '--backend',
          'cpu',
          '--dry-run',
        ],
        projectRoot: '/repo',
        displayShell: LocalE2eDisplayShell.posix,
      );
      expect(cpu.exitCode, 0);
      expect(
        cpu.stdout,
        contains(
          'cd /repo/example/basic_app && IMAGE_EXIT_MODEL=/sdxs.gguf '
          '${Platform.isLinux ? 'IMAGE_EXIT_BACKEND=cpu IMAGE_EXIT_CHAT_BACKEND=cpu ' : ''}'
          'dart test --run-skipped -t local-only '
          'test/image_exit_teardown_e2e_test.dart',
        ),
      );
    });

    test('dry-runs the macOS quit scenario as a host test of the chat app, '
        'and requires its model', () async {
      final missing = await runLocalE2e(
        const ['--scenario', 'chat-app-macos-quit', '--dry-run'],
        projectRoot: '/repo',
        displayShell: LocalE2eDisplayShell.posix,
      );
      expect(missing.exitCode, 64);
      expect(
        missing.stderr,
        contains('--model-path is required for chat-app-macos-quit'),
      );

      final result = await runLocalE2e(
        const [
          '--scenario',
          'chat-app-macos-quit',
          '--model-path',
          '/chat.gguf',
          '--dry-run',
        ],
        projectRoot: '/repo',
        displayShell: LocalE2eDisplayShell.posix,
      );
      expect(result.exitCode, 0);
      expect(
        result.stdout,
        contains(
          'cd /repo/example/chat_app && MACOS_QUIT_CHAT_MODEL=/chat.gguf '
          'flutter test --run-skipped -t local-only '
          'test/macos_quit_e2e_test.dart\n',
        ),
      );
    });

    test(
      'active Flutter shutdown requires model and exact runtime headers',
      () async {
        const args = [
          '--scenario',
          'chat-app-flutter-active-shutdown',
          '--dry-run',
        ];
        final missingModel = await runLocalE2e(
          args,
          projectRoot: '/repo',
          displayShell: LocalE2eDisplayShell.posix,
          environment: const {},
        );
        expect(missingModel.exitCode, 64);
        expect(missingModel.stderr, contains('--model-path is required'));
        final withModel = [...args, '--model-path', '/chat.gguf'];
        final missingHeaders = await runLocalE2e(
          withModel,
          projectRoot: '/repo',
          displayShell: LocalE2eDisplayShell.posix,
          environment: const {},
        );
        expect(missingHeaders.exitCode, 64);
        expect(missingHeaders.stderr, contains('FLUTTER_SHUTDOWN_HEADERS'));
        final ready = await runLocalE2e(
          withModel,
          projectRoot: '/repo',
          displayShell: LocalE2eDisplayShell.posix,
          environment: const {'FLUTTER_SHUTDOWN_HEADERS': '/headers'},
        );
        expect(ready.exitCode, 0);
        expect(ready.stdout, contains('test/flutter_shutdown_e2e_test.dart'));
      },
    );

    test(
      'image Flutter shutdown requires model and exact runtime headers',
      () async {
        const args = [
          '--scenario',
          'chat-app-flutter-image-shutdown',
          '--dry-run',
        ];
        final missingModel = await runLocalE2e(
          args,
          projectRoot: '/repo',
          displayShell: LocalE2eDisplayShell.posix,
          environment: const {},
        );
        expect(missingModel.exitCode, 64);
        expect(missingModel.stderr, contains('--model-path is required'));
        final withModel = [...args, '--model-path', '/chat.gguf'];
        final missingHeaders = await runLocalE2e(
          withModel,
          projectRoot: '/repo',
          displayShell: LocalE2eDisplayShell.posix,
          environment: const {},
        );
        expect(missingHeaders.exitCode, 64);
        expect(missingHeaders.stderr, contains('FLUTTER_SHUTDOWN_HEADERS'));
        final ready = await runLocalE2e(
          withModel,
          projectRoot: '/repo',
          displayShell: LocalE2eDisplayShell.posix,
          environment: const {'FLUTTER_SHUTDOWN_HEADERS': '/headers'},
        );
        expect(ready.exitCode, 0);
        expect(
          ready.stdout,
          contains('test/flutter_image_shutdown_e2e_test.dart'),
        );
        expect(ready.stdout, contains('--no-pub'));
      },
    );

    test('ControlNet qualification requires a checkpoint and ControlNet and '
        'selects the maintained CPU suite', () async {
      for (final (arguments, environment) in [
        (
          const ['--scenario', 'image-controlnet', '--dry-run'],
          const {'LLAMADART_SD15_CONTROLNET': '/canny.safetensors'},
        ),
        (
          const [
            '--scenario',
            'image-controlnet',
            '--model-path',
            '/sd15.safetensors',
            '--dry-run',
          ],
          const <String, String>{},
        ),
      ]) {
        final missing = await runLocalE2e(
          arguments,
          projectRoot: '/repo',
          environment: environment,
        );
        expect(missing.exitCode, 64);
        expect(missing.stderr, contains('LLAMADART_SD15_CONTROLNET'));
        expect(missing.stderr, contains('--model-path <sd15-checkpoint>'));
      }
      final ready = await runLocalE2e(
        const [
          '--scenario',
          'image-controlnet',
          '--model-path',
          '/sd15.safetensors',
          '--dry-run',
        ],
        projectRoot: '/repo',
        displayShell: LocalE2eDisplayShell.posix,
        environment: const {'LLAMADART_SD15_CONTROLNET': '/canny.safetensors'},
      );
      expect(ready.exitCode, 0);
      expect(ready.stdout, contains('test/image_controlnet_e2e_test.dart'));
      expect(ready.stdout, contains('LLAMADART_SD15_MODEL=/sd15.safetensors'));
      expect(ready.stdout, contains('test/image_generation_smoke.yaml'));
    });

    test(
      'Union qualification requires a checkpoint, control weights and CLI',
      () async {
        const environment = {
          'LLAMADART_SDXL_CONTROLNET_UNION': '/union.safetensors',
          'LLAMADART_CONTROLNET_UNION_CLI': '/bin/sd-cli',
        };
        const args = [
          '--scenario',
          'image-controlnet-sdxl-union',
          '--dry-run',
          '--model-path',
          '/sdxl.safetensors',
        ];
        for (final key in environment.keys) {
          final missing = await runLocalE2e(
            args,
            projectRoot: '/repo',
            environment: {...environment}..remove(key),
          );
          expect(missing.exitCode, 64);
          expect(missing.stderr, contains(key));
        }
        final invalid = await runLocalE2e(
          [...args, '--backend', 'vulkan'],
          projectRoot: '/repo',
          environment: environment,
        );
        expect(invalid.exitCode, 64);
        final ready = await runLocalE2e(
          [...args, '--backend', 'metal'],
          projectRoot: '/repo',
          displayShell: LocalE2eDisplayShell.posix,
          environment: environment,
        );
        expect(ready.exitCode, 0);
        expect(
          ready.stdout,
          contains('test/image_controlnet_union_e2e_test.dart'),
        );
        expect(
          ready.stdout,
          contains('LLAMADART_CONTROLNET_UNION_BACKEND=metal'),
        );
        expect(
          ready.stdout,
          contains('LLAMADART_CONTROLNET_UNION_CLI=/bin/sd-cli'),
        );
      },
    );

    test(
      'IP-Adapter qualification requires four files and routes the named backend',
      () async {
        final inputs = Directory.systemTemp.createTempSync('ip-adapter-inputs');
        addTearDown(() => inputs.deleteSync(recursive: true));
        String fixture(String name) {
          final file = File('${inputs.path}/$name');
          file.writeAsStringSync('');
          return file.path;
        }

        final model = fixture('sd15.safetensors');
        const scenario = ['--scenario', 'image-ip-adapter'];
        final arguments = [...scenario, '--model-path', model, '--dry-run'];
        final environment = {
          'LLAMADART_SD15_IP_ADAPTER': fixture('adapter.safetensors'),
          'LLAMADART_SD15_CLIP_VISION': fixture('vision.safetensors'),
          'LLAMADART_IP_ADAPTER_NATIVE_RGB': fixture('orange.ppm'),
        };
        Future<LocalE2eResult> run(
          List<String> args, {
          Map<String, String>? env,
        }) => runLocalE2e(
          args,
          projectRoot: '/repo',
          displayShell: LocalE2eDisplayShell.posix,
          environment: env ?? environment,
        );

        for (final pathArgs in [
          <String>[],
          ['--model-path', '${inputs.path}/missing.safetensors'],
        ]) {
          final result = await run([
            ...scenario,
            ...pathArgs,
            '--backend',
            'cpu',
          ]);
          expect(result.exitCode, 64);
          expect(result.stderr, contains('--model-path'));
        }
        for (final key in environment.keys) {
          final missing = {...environment}..remove(key);
          final nonexistent = {...environment, key: '${inputs.path}/missing'};
          for (final env in [missing, nonexistent]) {
            final result = await run([
              ...arguments,
              '--backend',
              'cpu',
            ], env: env);
            expect(result.exitCode, 64, reason: key);
            expect(result.stderr, contains(key));
          }
        }
        final plusArguments = [
          '--scenario',
          'image-ip-adapter-plus',
          '--model-path',
          model,
          '--backend',
          'metal',
          '--dry-run',
        ];
        final missingPlus = await run(plusArguments);
        expect(missingPlus.exitCode, 64);
        expect(missingPlus.stderr, contains('LLAMADART_SD15_IP_ADAPTER_PLUS'));
        final plusEnvironment = {
          ...environment,
          'LLAMADART_SD15_IP_ADAPTER_PLUS': fixture('plus.safetensors'),
        };
        final missingReference = await run(
          plusArguments,
          env: {...plusEnvironment}..remove('LLAMADART_IP_ADAPTER_NATIVE_RGB'),
        );
        expect(missingReference.exitCode, 64);
        expect(
          missingReference.stderr,
          contains('LLAMADART_IP_ADAPTER_NATIVE_RGB'),
        );
        final plus = await run(plusArguments, env: plusEnvironment);
        expect(plus.exitCode, 0);
        expect(plus.stdout, contains('LLAMADART_IP_ADAPTER_VARIANT=plus'));
        expect(
          plus.stdout,
          contains(plusEnvironment['LLAMADART_SD15_IP_ADAPTER_PLUS']!),
        );
        expect(
          plus.stdout,
          contains(environment['LLAMADART_IP_ADAPTER_NATIVE_RGB']!),
        );

        for (final backend in ['cpu', 'metal', 'vulkan', 'auto', 'cuda']) {
          final result = await run([...arguments, '--backend', backend]);
          if (backend == 'auto' || backend == 'cuda') {
            expect(result.exitCode, 64, reason: backend);
          } else {
            expect(result.exitCode, 0, reason: backend);
            expect(
              result.stdout,
              contains('test/image_ip_adapter_e2e_test.dart'),
            );
            expect(
              result.stdout,
              contains('LLAMADART_IP_ADAPTER_DEVICE=$backend'),
            );
            for (final entry in {
              ...environment,
              'LLAMADART_SD15_MODEL': model,
            }.entries) {
              expect(result.stdout, contains(entry.key));
              expect(result.stdout, contains(File(entry.value).absolute.path));
            }
          }
        }
      },
    );

    test('LoRA qualification requires a checkpoint and an adapter and '
        'selects the maintained suite', () async {
      for (final (arguments, environment) in [
        (
          const ['--scenario', 'image-lora', '--dry-run'],
          const {'LLAMADART_SD15_LORA': '/lcm.safetensors'},
        ),
        (
          const [
            '--scenario',
            'image-lora',
            '--model-path',
            '/sd15.safetensors',
            '--dry-run',
          ],
          const <String, String>{},
        ),
      ]) {
        final missing = await runLocalE2e(
          arguments,
          projectRoot: '/repo',
          environment: environment,
        );
        expect(missing.exitCode, 64);
        expect(missing.stderr, contains('LLAMADART_SD15_LORA'));
      }
      final ready = await runLocalE2e(
        const [
          '--scenario',
          'image-lora',
          '--model-path',
          '/sd15.safetensors',
          '--dry-run',
        ],
        projectRoot: '/repo',
        displayShell: LocalE2eDisplayShell.posix,
        environment: const {
          'LLAMADART_SD15_LORA': '/lcm.safetensors',
          'LLAMADART_LORA_DEVICE': 'gpu',
          'LLAMADART_LORA_CLI': '/bin/sd-cli',
          'LLAMADART_IMAGE_OUTPUT_DIR': '/results/lora',
        },
      );
      expect(ready.exitCode, 0);
      expect(ready.stdout, contains('test/image_lora_e2e_test.dart'));
      expect(ready.stdout, contains('LLAMADART_SD15_MODEL=/sd15.safetensors'));
      expect(ready.stdout, contains('LLAMADART_SD15_LORA=/lcm.safetensors'));
      expect(ready.stdout, contains('LLAMADART_LORA_DEVICE=gpu'));
      expect(ready.stdout, contains('LLAMADART_LORA_CLI=/bin/sd-cli'));
      expect(
        ready.stdout,
        contains('LLAMADART_IMAGE_OUTPUT_DIR=/results/lora'),
      );
    });

    test('reference-editing refusal requires the transformer and '
        'every component, and selects the maintained suite', () async {
      const components = {
        'LLAMADART_REFERENCE_EDIT_VAE': '/ae.safetensors',
        'LLAMADART_REFERENCE_EDIT_CLIP_L': '/clip_l.gguf',
        'LLAMADART_REFERENCE_EDIT_T5XXL': '/t5xxl.gguf',
      };
      const withModel = [
        '--scenario',
        'image-reference-editing',
        '--model-path',
        '/kontext.gguf',
        '--dry-run',
      ];
      for (final (arguments, environment) in [
        (
          const ['--scenario', 'image-reference-editing', '--dry-run'],
          components,
        ),
        for (final name in components.keys)
          (withModel, {...components}..remove(name)),
      ]) {
        final missing = await runLocalE2e(
          arguments,
          projectRoot: '/repo',
          environment: environment,
        );
        expect(missing.exitCode, 64);
        expect(missing.stderr, contains('image-reference-editing'));
        expect(missing.stderr, contains('LLAMADART_REFERENCE_EDIT_T5XXL'));
      }
      final ready = await runLocalE2e(
        withModel,
        projectRoot: '/repo',
        displayShell: LocalE2eDisplayShell.posix,
        environment: components,
      );
      expect(ready.exitCode, 0);
      expect(ready.stdout, contains('reference-editing refusal on v0.4.0'));
      expect(
        ready.stdout,
        contains('test/image_reference_editing_e2e_test.dart'),
      );
      expect(
        ready.stdout,
        contains('LLAMADART_REFERENCE_EDIT_DIFFUSION=/kontext.gguf'),
      );
      expect(
        ready.stdout,
        contains('LLAMADART_REFERENCE_EDIT_T5XXL=/t5xxl.gguf'),
      );
      expect(ready.stdout, contains('test/image_generation_smoke.yaml'));
    });

    group('Chroma qualification', () {
      const options = ['--scenario', 'image-chroma', '--dry-run'];
      const withModel = [...options, '--model-path', '/chroma.gguf'];
      const required = {
        'LLAMADART_CHROMA_T5XXL': '/encoder.gguf',
        'LLAMADART_CHROMA_VAE': '/ae.safetensors',
        'LLAMADART_CHROMA_DEVICE': 'gpu',
      };
      const optional = {
        'LLAMADART_CHROMA_WRONG_T5': '/flan-small.safetensors',
        'LLAMADART_CHROMA_NON_T5_ENCODER': '/qwen3.gguf',
        'LLAMADART_CHROMA_MISMATCHED_DECODER': '/flux2-vae.safetensors',
        'LLAMADART_IMAGE_OUTPUT_DIR': '/evidence',
      };

      test(
        'requires the transformer, split components and Metal device',
        () async {
          const pathError = '--model-path <Chroma1-HD transformer> is required';
          for (final (arguments, environment, message) in [
            (options, required, pathError),
            ([...options, '--model-path', ' '], required, pathError),
            for (final name in required.keys.where(
              (name) => !name.endsWith('_DEVICE'),
            )) ...[
              (withModel, {...required}..remove(name), '$name is required'),
              (withModel, {...required, name: ' '}, '$name is required'),
            ],
            (
              withModel,
              {...required}..remove('LLAMADART_CHROMA_DEVICE'),
              'LLAMADART_CHROMA_DEVICE=gpu is required',
            ),
            for (final device in [' ', 'cpu', 'auto', 'metal'])
              (
                withModel,
                {...required, 'LLAMADART_CHROMA_DEVICE': device},
                'LLAMADART_CHROMA_DEVICE=gpu is required',
              ),
            for (final name in optional.keys)
              (withModel, {...required, name: ' '}, '$name must not be blank'),
          ]) {
            final result = await runLocalE2e(
              arguments,
              projectRoot: '/repo',
              environment: environment,
            );
            expect(result.exitCode, 64);
            expect(result.stderr, contains('$message for image-chroma.'));
          }
        },
      );

      test(
        'forwards every file and keeps a default output directory',
        () async {
          for (final extra in [const <String, String>{}, optional]) {
            final env = {...required, ...extra};
            final ready = await runLocalE2e(
              withModel,
              projectRoot: '/repo',
              environment: env,
              displayShell: LocalE2eDisplayShell.posix,
            );
            expect(ready.exitCode, 0, reason: ready.stderr);
            expect(ready.stdout, contains('test/image_generation_smoke.yaml'));
            expect(
              ready.stdout,
              contains('-t local-only test/image_chroma_e2e_test.dart'),
            );
            expect(
              ready.stdout,
              contains('LLAMADART_CHROMA_DIFFUSION=/chroma.gguf'),
            );
            for (final entry in env.entries) {
              expect(ready.stdout, contains('${entry.key}=${entry.value}'));
            }
            if (extra.isEmpty) {
              expect(
                ready.stdout,
                contains('LLAMADART_IMAGE_OUTPUT_DIR=/repo/build/image-chroma'),
              );
              for (final name in optional.keys.where(
                (name) => name != 'LLAMADART_IMAGE_OUTPUT_DIR',
              )) {
                expect(ready.stdout, isNot(contains('$name=')));
              }
            }
          }
        },
      );
    });

    group('PixArt qualification', () {
      const options = ['--scenario', 'image-pixart', '--dry-run'];
      const withModel = [...options, '--model-path', '/pixart.safetensors'];
      const required = {
        'LLAMADART_PIXART_T5XXL': '/encoder.gguf',
        'LLAMADART_PIXART_VAE': '/vae.safetensors',
        'LLAMADART_PIXART_DEVICE': 'gpu',
      };
      const optional = {
        'LLAMADART_PIXART_WRONG_T5': '/flan-small.safetensors',
        'LLAMADART_PIXART_MISMATCHED_DECODER': '/flux2-vae.safetensors',
        'LLAMADART_IMAGE_OUTPUT_DIR': '/evidence',
      };

      test(
        'requires the transformer, split components and Metal device',
        () async {
          const pathError =
              '--model-path <PixArt-Sigma transformer> is required';
          for (final (arguments, environment, message) in [
            (options, required, pathError),
            ([...options, '--model-path', ' '], required, pathError),
            for (final name in required.keys.where(
              (name) => !name.endsWith('_DEVICE'),
            )) ...[
              (withModel, {...required}..remove(name), '$name is required'),
              (withModel, {...required, name: ' '}, '$name is required'),
            ],
            (
              withModel,
              {...required}..remove('LLAMADART_PIXART_DEVICE'),
              'LLAMADART_PIXART_DEVICE=gpu is required',
            ),
            for (final device in [' ', 'cpu', 'auto', 'metal'])
              (
                withModel,
                {...required, 'LLAMADART_PIXART_DEVICE': device},
                'LLAMADART_PIXART_DEVICE=gpu is required',
              ),
            for (final name in optional.keys)
              (withModel, {...required, name: ' '}, '$name must not be blank'),
          ]) {
            final result = await runLocalE2e(
              arguments,
              projectRoot: '/repo',
              environment: environment,
            );
            expect(result.exitCode, 64);
            expect(result.stderr, contains('$message for image-pixart.'));
          }
        },
      );

      test(
        'forwards every file and keeps a default output directory',
        () async {
          for (final extra in [const <String, String>{}, optional]) {
            final env = {...required, ...extra};
            final ready = await runLocalE2e(
              withModel,
              projectRoot: '/repo',
              environment: env,
              displayShell: LocalE2eDisplayShell.posix,
            );
            expect(ready.exitCode, 0, reason: ready.stderr);
            expect(ready.stdout, contains('test/image_generation_smoke.yaml'));
            expect(
              ready.stdout,
              contains('-t local-only test/image_pixart_e2e_test.dart'),
            );
            expect(
              ready.stdout,
              contains('LLAMADART_PIXART_DIFFUSION=/pixart.safetensors'),
            );
            for (final entry in env.entries) {
              expect(ready.stdout, contains('${entry.key}=${entry.value}'));
            }
            if (extra.isEmpty) {
              expect(
                ready.stdout,
                contains('LLAMADART_IMAGE_OUTPUT_DIR=/repo/build/image-pixart'),
              );
              for (final name in optional.keys.where(
                (name) => name != 'LLAMADART_IMAGE_OUTPUT_DIR',
              )) {
                expect(ready.stdout, isNot(contains('$name=')));
              }
            }
          }
        },
      );
    });

    for (final (scenario, suite, componentKeys, nativeDir, references) in [
      (
        'image-ernie',
        'image_ernie_e2e_test.dart',
        [
          'LLAMADART_ERNIE_LLM',
          'LLAMADART_ERNIE_VAE',
          'LLAMADART_ERNIE_WRONG_LLM',
        ],
        'LLAMADART_ERNIE_NATIVE_DIR',
        ['oracle-fox', 'oracle-cat'],
      ),
      (
        'image-flux2-klein-reference-editing',
        'image_flux2_klein_reference_e2e_test.dart',
        ['LLAMADART_FLUX2_KLEIN_LLM', 'LLAMADART_FLUX2_KLEIN_VAE'],
        'LLAMADART_FLUX2_KLEIN_REFERENCE_NATIVE_DIR',
        ['oracle-one', 'oracle-two', 'circle-bar', 'red', 'blue'],
      ),
    ]) {
      test(
        '$scenario checks Vulkan parity inputs and preserves Metal launch',
        () async {
          final inputs = await Directory.systemTemp.createTemp(
            'image-recipe-runner-',
          );
          addTearDown(() => inputs.delete(recursive: true));
          final model = await File('${inputs.path}/model.gguf').create();
          final files = {
            for (final key in componentKeys)
              key: (await File('${inputs.path}/$key').create()).path,
          };
          for (final reference in references) {
            await File('${inputs.path}/$reference.rgb').create();
          }
          final ernie = scenario == 'image-ernie';
          final vulkan = {...files, nativeDir: inputs.path};
          const bundleKey = 'LLAMADART_FLUX2_KLEIN_REFERENCE_BUNDLE';
          final metal = {
            ...files,
            if (ernie)
              'LLAMADART_ERNIE_DEVICE': 'gpu'
            else
              bundleKey: inputs.path,
          };
          const bundleFiles = [
            'lib/libstable-diffusion.dylib',
            'include/stable-diffusion.h',
            'include/sd_dart_wrapper.h',
          ];
          if (!ernie) {
            for (final relativePath in bundleFiles) {
              await File(
                '${inputs.path}/$relativePath',
              ).create(recursive: true);
            }
          }

          Future<LocalE2eResult> run(
            Map<String, String> env, {
            String? backend,
            String? modelPath,
          }) => runLocalE2e(
            [
              '--scenario',
              scenario,
              '--dry-run',
              '--model-path',
              modelPath ?? model.path,
              if (backend != null) ...['--backend', backend],
            ],
            projectRoot: inputs.path,
            displayShell: LocalE2eDisplayShell.posix,
            environment: env,
          );

          for (final backend in ['cpu', 'cuda', 'auto']) {
            final result = await run(vulkan, backend: backend);
            expect(result.exitCode, 64, reason: backend);
            expect(result.stderr, contains('--backend metal|vulkan'));
          }
          for (final key in vulkan.keys) {
            for (final env in [
              {...vulkan}..remove(key),
              {...vulkan, key: '${inputs.path}/missing'},
            ]) {
              final result = await run(env, backend: 'vulkan');
              expect(result.exitCode, 64, reason: key);
              expect(result.stderr, contains(key));
            }
          }
          final missingModel = await run(
            vulkan,
            backend: 'vulkan',
            modelPath: '${inputs.path}/missing.gguf',
          );
          expect(missingModel.exitCode, 64);
          expect(missingModel.stderr, contains('--model-path'));

          for (final reference in references) {
            final file = File('${inputs.path}/$reference.rgb');
            await file.delete();
            final missing = await run(vulkan, backend: 'vulkan');
            expect(missing.exitCode, 64);
            expect(missing.stderr, contains('$reference.rgb'));
            if (ernie) {
              final fallback = await run({
                ...vulkan,
                'LLAMADART_ERNIE_SKIP_1024': '1',
              }, backend: 'vulkan');
              expect(fallback.exitCode, reference == 'oracle-cat' ? 0 : 64);
            }
            await file.create();
          }

          for (final (env, backend) in [
            (vulkan, 'vulkan'),
            (metal, 'metal'),
            (metal, null),
          ]) {
            final result = await run(env, backend: backend);
            expect(result.exitCode, 0, reason: result.stderr);
            expect(result.stdout, contains('test/$suite'));
            expect(result.stdout, contains(model.path));
            final deviceKey = ernie
                ? 'LLAMADART_ERNIE_DEVICE'
                : 'LLAMADART_FLUX2_KLEIN_REFERENCE_DEVICE';
            expect(result.stdout, contains('$deviceKey=${backend ?? 'metal'}'));
          }

          if (ernie) {
            const deviceKey = 'LLAMADART_ERNIE_DEVICE';
            for (final env in [
              {...metal}..remove(deviceKey),
              {...metal, deviceKey: 'cpu'},
            ]) {
              final result = await run(env);
              expect(result.exitCode, 64);
              expect(result.stderr, contains('$deviceKey=gpu'));
            }

            for (final key in [
              'LLAMADART_ERNIE_QWEN_LLM',
              'LLAMADART_ERNIE_WRONG_VAE',
              'LLAMADART_ERNIE_WRONG_TAESD',
            ]) {
              final probe = await File('${inputs.path}/$key').create();
              final ready = await run({...metal, key: probe.path});
              expect(ready.exitCode, 0, reason: ready.stderr);
              expect(ready.stdout, contains('$key='));
              expect(ready.stdout, contains(probe.path));
              for (final path in [' ', '${inputs.path}/missing.gguf']) {
                final result = await run({...metal, key: path});
                expect(result.exitCode, 64, reason: key);
                expect(result.stderr, contains(key));
              }
            }

            for (final (env, backend) in [
              ({...metal, 'LLAMADART_ERNIE_SKIP_1024': '1'}, 'metal'),
              ({...vulkan, 'LLAMADART_ERNIE_SKIP_1024': 'yes'}, 'vulkan'),
            ]) {
              final result = await run(env, backend: backend);
              expect(result.exitCode, 64);
              expect(result.stderr, contains('LLAMADART_ERNIE_SKIP_1024'));
            }
          } else {
            for (final relativePath in bundleFiles) {
              final file = File('${inputs.path}/$relativePath');
              await file.delete();
              final result = await run(metal, backend: 'metal');
              expect(result.exitCode, 64, reason: relativePath);
              expect(result.stderr, contains('$bundleKey/$relativePath'));
              await file.create();
            }
            final missing = await run({...metal}..remove(bundleKey));
            expect(missing.exitCode, 64);
            expect(missing.stderr, contains(bundleKey));
          }
        },
      );
    }

    test('Klein timing cannot bypass the Vulkan parity scenario', () async {
      final inputs = await Directory.systemTemp.createTemp('klein-timing-');
      addTearDown(() => inputs.delete(recursive: true));
      final model = await File('${inputs.path}/klein.gguf').create();
      final llm = await File('${inputs.path}/encoder.gguf').create();
      final vae = await File('${inputs.path}/vae.safetensors').create();
      final environment = {
        'LLAMADART_FLUX2_KLEIN_LLM': llm.path,
        'LLAMADART_FLUX2_KLEIN_VAE': vae.path,
        'LLAMADART_FLUX2_KLEIN_TIMING_1024': '1',
      };
      Future<LocalE2eResult> run(String scenario, String backend) =>
          runLocalE2e(
            [
              '--scenario',
              scenario,
              '--backend',
              backend,
              '--model-path',
              model.path,
              '--dry-run',
            ],
            projectRoot: inputs.path,
            displayShell: LocalE2eDisplayShell.posix,
            environment: environment,
          );
      final parity = await run('image-flux2-klein-reference-editing', 'vulkan');
      expect(parity.exitCode, 64);
      expect(
        parity.stderr,
        contains('LLAMADART_FLUX2_KLEIN_REFERENCE_NATIVE_DIR'),
      );
      final timing = await run(
        'image-flux2-klein-reference-1024-timing',
        'vulkan',
      );
      expect(timing.exitCode, 0, reason: timing.stderr);
      expect(timing.stdout, contains('1024 Vulkan timing'));
      final metal = await run(
        'image-flux2-klein-reference-1024-timing',
        'metal',
      );
      expect(metal.exitCode, 64);
      expect(metal.stderr, contains('requires --backend vulkan'));
    });

    group('Qwen Image 2.1 qualification', () {
      const options = ['--scenario', 'image-qwen-turbo', '--dry-run'];
      const withModel = [...options, '--model-path', '/turbo.gguf'];
      const required = {
        'LLAMADART_QWEN_TURBO_LLM': '/qwen3vl.gguf',
        'LLAMADART_QWEN_TURBO_VAE': '/vae.safetensors',
        'LLAMADART_QWEN_TURBO_WRONG_LLM': '/smollm2.gguf',
        'LLAMADART_QWEN_TURBO_DEVICE': 'gpu',
      };
      const optional = {
        'LLAMADART_QWEN_TURBO_QWEN_LLM': '/qwen.gguf',
        'LLAMADART_QWEN_TURBO_WRONG_VAE': '/flux2-vae.safetensors',
        'LLAMADART_QWEN_TURBO_LARGE': '1',
        'LLAMADART_QWEN_TURBO_WRONG_TAESD': '/taesd.safetensors',
        'LLAMADART_IMAGE_OUTPUT_DIR': '/evidence',
      };

      test('requires Turbo, all companions and the Metal device', () async {
        const pathError =
            '--model-path <Qwen Image 2.1 Turbo checkpoint> is required';
        for (final (args, env, message) in [
          (options, required, pathError),
          ([...options, '--model-path', ' '], required, pathError),
          for (final name in required.keys.where(
            (name) => !name.endsWith('_DEVICE'),
          )) ...[
            (withModel, {...required}..remove(name), '$name is required'),
            (withModel, {...required, name: ' '}, '$name is required'),
          ],
          (
            withModel,
            {...required}..remove('LLAMADART_QWEN_TURBO_DEVICE'),
            'LLAMADART_QWEN_TURBO_DEVICE=gpu is required',
          ),
          (
            withModel,
            {...required, 'LLAMADART_QWEN_TURBO_DEVICE': 'cpu'},
            'LLAMADART_QWEN_TURBO_DEVICE=gpu is required',
          ),
          (
            withModel,
            {...required, 'LLAMADART_QWEN_TURBO_LARGE': 'true'},
            'LLAMADART_QWEN_TURBO_LARGE must be 1 when set',
          ),
          for (final name in optional.keys)
            (withModel, {...required, name: ' '}, '$name must not be blank'),
        ]) {
          final result = await runLocalE2e(
            args,
            projectRoot: '/repo',
            environment: env,
          );
          expect(result.exitCode, 64);
          expect(result.stderr, contains('$message for image-qwen-turbo.'));
        }
      });

      test(
        'forwards all model paths and chooses the output directory',
        () async {
          for (final extra in [const <String, String>{}, optional]) {
            final env = {...required, ...extra};
            final result = await runLocalE2e(
              withModel,
              projectRoot: '/repo',
              environment: env,
              displayShell: LocalE2eDisplayShell.posix,
            );
            expect(result.exitCode, 0, reason: result.stderr);
            expect(result.stdout, contains('test/image_generation_smoke.yaml'));
            expect(
              result.stdout,
              contains('-t local-only test/image_qwen_turbo_e2e_test.dart'),
            );
            expect(
              result.stdout,
              contains('LLAMADART_QWEN_TURBO_DIFFUSION=/turbo.gguf'),
            );
            for (final entry in env.entries) {
              expect(result.stdout, contains('${entry.key}=${entry.value}'));
            }
            if (extra.isEmpty) {
              expect(
                result.stdout,
                contains(
                  'LLAMADART_IMAGE_OUTPUT_DIR=/repo/build/image-qwen-turbo',
                ),
              );
            }
          }
        },
      );
    });

    test(
      'Nucleus qualification requires its split weights and CPU or GPU',
      () async {
        const components = {
          'LLAMADART_NUCLEUS_LLM': '/encoder.gguf',
          'LLAMADART_NUCLEUS_VAE': '/vae.safetensors',
          'LLAMADART_NUCLEUS_DEVICE': 'gpu',
        };
        const options = ['--scenario', 'image-nucleus', '--dry-run'];
        const withModel = [...options, '--model-path', '/nucleus.gguf'];
        for (final (arguments, environment) in [
          (options, components),
          for (final name in components.keys)
            (withModel, {...components}..remove(name)),
          (withModel, {...components, 'LLAMADART_NUCLEUS_VAE': ' '}),
          (withModel, {...components, 'LLAMADART_NUCLEUS_DEVICE': 'auto'}),
        ]) {
          final result = await runLocalE2e(
            arguments,
            projectRoot: '/repo',
            environment: environment,
          );
          expect(result.exitCode, 64);
          expect(result.stderr, contains('--model-path'));
          for (final name in components.keys) {
            expect(result.stderr, contains(name));
          }
        }
        for (final device in ['gpu', 'cpu']) {
          final env = {
            ...components,
            'LLAMADART_NUCLEUS_DEVICE': device,
            if (device == 'gpu') ...{
              'LLAMADART_NUCLEUS_MISMATCHED_DECODER': '/tiny.safetensors',
              'LLAMADART_NUCLEUS_WRONG_VAE': '/flux-ae.safetensors',
              'LLAMADART_IMAGE_OUTPUT_DIR': '/evidence',
            },
          };
          final ready = await runLocalE2e(
            withModel,
            projectRoot: '/repo',
            displayShell: LocalE2eDisplayShell.posix,
            environment: env,
          );
          expect(ready.exitCode, 0, reason: ready.stderr);
          expect(ready.stdout, contains('test/image_generation_smoke.yaml'));
          expect(ready.stdout, contains('test/image_nucleus_e2e_test.dart'));
          expect(
            ready.stdout,
            contains('LLAMADART_NUCLEUS_DIFFUSION=/nucleus.gguf'),
          );
          for (final entry in env.entries) {
            expect(ready.stdout, contains('${entry.key}=${entry.value}'));
          }
          if (device == 'cpu') {
            expect(
              ready.stdout,
              contains('LLAMADART_IMAGE_OUTPUT_DIR=/repo/build/image-nucleus'),
            );
          }
        }
      },
    );

    test(
      'FLUX.2 klein qualification runs both pinned recipes separately',
      () async {
        const components = {
          'LLAMADART_FLUX2_KLEIN_BASE': '/base.gguf',
          'LLAMADART_FLUX2_KLEIN_LLM': '/encoder.gguf',
          'LLAMADART_FLUX2_KLEIN_VAE': '/vae.safetensors',
          'LLAMADART_FLUX2_KLEIN_WRONG_LLM': '/wrong.gguf',
        };
        const optional = {
          'LLAMADART_FLUX2_KLEIN_OTHER_LLM': '/other.gguf',
          'LLAMADART_FLUX2_KLEIN_WRONG_VAE': '/wrong-vae.safetensors',
          'LLAMADART_FLUX2_KLEIN_WRONG_TAESD': '/wrong-taesd.safetensors',
          'LLAMADART_FLUX2_KLEIN_DECODER_ONLY': '/decoder.safetensors',
          'LLAMADART_FLUX2_KLEIN_SMALL_DECODER': '/small.safetensors',
        };
        const options = ['--scenario', 'image-flux2-klein', '--dry-run'];
        const withModel = [...options, '--model-path', '/distilled.gguf'];
        for (final (arguments, env) in [
          (options, components),
          for (final name in components.keys)
            (withModel, {...components}..remove(name)),
          (withModel, {...components, 'LLAMADART_FLUX2_KLEIN_BASE': ' '}),
        ]) {
          final result = await runLocalE2e(
            arguments,
            projectRoot: '/repo',
            environment: env,
          );
          expect(result.exitCode, 64);
          expect(result.stderr, contains('--model-path'));
          for (final name in components.keys) {
            expect(result.stderr, contains(name));
          }
        }
        for (final output in [null, '/qualification-output']) {
          final ready = await runLocalE2e(
            withModel,
            projectRoot: '/repo',
            displayShell: LocalE2eDisplayShell.posix,
            environment: {
              ...components,
              ...optional,
              'LLAMADART_IMAGE_OUTPUT_DIR': ?output,
            },
          );
          expect(ready.exitCode, 0, reason: ready.stderr);
          final launches = ready.stdout
              .split('\n')
              .where(
                (line) => line.contains('test/image_flux2_klein_e2e_test.dart'),
              )
              .toList();
          expect(launches, hasLength(2));
          expect(
            launches.first,
            contains('LLAMADART_FLUX2_KLEIN_VARIANT=distilled'),
          );
          expect(
            launches.first,
            contains('LLAMADART_FLUX2_KLEIN_MODEL=/distilled.gguf'),
          );
          expect(launches.last, contains('LLAMADART_FLUX2_KLEIN_VARIANT=base'));
          expect(
            launches.last,
            contains('LLAMADART_FLUX2_KLEIN_MODEL=/base.gguf'),
          );
          for (final MapEntry(:key, :value) in optional.entries) {
            expect(launches.first, contains('$key=$value'));
            expect(launches.last, isNot(contains('$key=')));
          }
          final outputDir = output ?? '/repo/build/image-flux2-klein';
          for (final launch in launches) {
            expect(launch, contains('test/image_generation_smoke.yaml'));
            expect(
              launch,
              contains('LLAMADART_FLUX2_KLEIN_WRONG_LLM=/wrong.gguf'),
            );
            expect(launch, contains('LLAMADART_IMAGE_OUTPUT_DIR=$outputDir'));
          }
        }
      },
    );

    test('hires-fix qualification requires a checkpoint and a known recipe '
        'and device, and selects the maintained suite', () async {
      for (final (arguments, environment) in [
        (
          const ['--scenario', 'image-hires-fix', '--dry-run'],
          const <String, String>{},
        ),
        (
          const [
            '--scenario',
            'image-hires-fix',
            '--model-path',
            '/sd15.safetensors',
            '--dry-run',
          ],
          const {'LLAMADART_HIRES_RECIPE': 'sdxl'},
        ),
        (
          const [
            '--scenario',
            'image-hires-fix',
            '--model-path',
            '/sd15.safetensors',
            '--dry-run',
          ],
          const {'LLAMADART_HIRES_DEVICE': 'vulkan'},
        ),
      ]) {
        final missing = await runLocalE2e(
          arguments,
          projectRoot: '/repo',
          environment: environment,
        );
        expect(missing.exitCode, 64);
        expect(missing.stderr, contains('image-hires-fix'));
        expect(missing.stderr, contains('LLAMADART_HIRES_RECIPE'));
      }
      final ready = await runLocalE2e(
        const [
          '--scenario',
          'image-hires-fix',
          '--model-path',
          '/sd-turbo.gguf',
          '--dry-run',
        ],
        projectRoot: '/repo',
        displayShell: LocalE2eDisplayShell.posix,
        environment: const {
          'LLAMADART_HIRES_RECIPE': 'turbo',
          'LLAMADART_HIRES_DEVICE': 'gpu',
        },
      );
      expect(ready.exitCode, 0);
      expect(ready.stdout, contains('test/image_hires_fix_e2e_test.dart'));
      expect(ready.stdout, contains('LLAMADART_HIRES_MODEL=/sd-turbo.gguf'));
      expect(ready.stdout, contains('LLAMADART_HIRES_RECIPE=turbo'));
      expect(ready.stdout, contains('LLAMADART_HIRES_DEVICE=gpu'));
      expect(ready.stdout, contains('test/image_generation_smoke.yaml'));
    });

    test(
      'container qualification requires both manifest and independent references',
      () async {
        for (final arguments in [
          const ['--scenario', 'image-container-formats', '--dry-run'],
          const [
            '--scenario',
            'image-container-formats',
            '--model-path',
            'models.json',
            '--dry-run',
          ],
        ]) {
          final result = await runLocalE2e(
            arguments,
            projectRoot: '/repo',
            environment: const {},
          );
          expect(result.exitCode, 64);
          expect(
            result.stderr,
            contains('LLAMADART_IMAGE_CONTAINER_REFERENCES'),
          );
        }
        final result = await runLocalE2e(
          const [
            '--scenario',
            'image-container-formats',
            '--model-path',
            'models.json',
            '--dry-run',
          ],
          projectRoot: '/repo',
          displayShell: LocalE2eDisplayShell.posix,
          environment: const {
            'LLAMADART_IMAGE_CONTAINER_REFERENCES': '/references',
          },
        );
        expect(result.exitCode, 0);
        expect(
          result.stdout,
          contains(
            'cd /repo/example/basic_app && LLAMADART_IMAGE_CONTAINER_SET=models.json',
          ),
        );
        expect(
          result.stdout,
          contains(
            'LLAMADART_IMAGE_OUTPUT_DIR=/repo/build/image-container-formats',
          ),
        );
        expect(result.stdout, contains('test/image_generation_e2e_test.dart'));
        expect(
          result.stdout,
          contains(r"--name '^checkpoint containers preserve CPU pixels$'"),
        );
        expect(result.stdout, isNot(contains('--run-skipped')));
      },
    );

    test(
      'original container diagnosis requires a plan and selects bounded operator',
      () async {
        final missing = await runLocalE2e(const [
          '--scenario',
          'image-original-containers',
          '--dry-run',
        ], projectRoot: '/repo');
        expect(missing.exitCode, 64);
        final ready = await runLocalE2e(const [
          '--scenario',
          'image-original-containers',
          '--model-path',
          'admitted.json',
          '--dry-run',
        ], projectRoot: '/repo');
        expect(ready.exitCode, 0);
        expect(ready.stdout, contains('sd_original_mode/run.py'));
        expect(ready.stdout, contains('--plan admitted.json'));
        expect(ready.stdout, contains('--execute'));
        expect(ready.stdout, contains('/repo/build/image-original-containers'));
      },
    );

    test(
      'local image sets require a source and select builder plus public suite',
      () async {
        const args = ['--scenario', 'image-local-checkpoint-sets', '--dry-run'];
        final missing = await runLocalE2e(
          args,
          projectRoot: '/repo',
          displayShell: LocalE2eDisplayShell.posix,
        );
        expect(missing.exitCode, 64);
        final ready = await runLocalE2e(
          [...args, '--model-path', '/full.safetensors'],
          projectRoot: '/repo',
          displayShell: LocalE2eDisplayShell.posix,
        );
        expect(ready.exitCode, 0);
        expect(
          ready.stdout,
          contains('split_local_checkpoint.dart /full.safetensors'),
        );
        expect(ready.stdout, contains('test/local_image_set_e2e_test.dart'));
        expect(ready.stdout, contains('/repo/build/local-image-set-fixture'));
      },
    );

    test(
      'image editing requires a checkpoint and forwards the selected backend',
      () async {
        const args = ['--scenario', 'image-editing', '--dry-run'];
        final missing = await runLocalE2e(
          args,
          projectRoot: '/repo',
          environment: {'LLAMADART_IMAGE_EDITING_CLI': '/reference/sd-cli'},
          displayShell: LocalE2eDisplayShell.posix,
        );
        expect(missing.exitCode, 64);
        expect(missing.stderr, contains('--model-path <sd15-or-sd-turbo>'));
        final cuda = await runLocalE2e(
          [...args, '--model-path', '/model.gguf', '--backend', 'cuda'],
          projectRoot: '/repo',
          environment: {'LLAMADART_IMAGE_EDITING_CLI': '/reference/sd-cli'},
          displayShell: LocalE2eDisplayShell.posix,
        );
        expect(cuda.exitCode, 64);
        expect(
          cuda.stderr,
          contains('--backend must be auto, cpu, metal or vulkan'),
        );
        for (final (scenario, variable) in [
          ('image-editing', 'LLAMADART_IMAGE_EDITING_BACKEND'),
          ('image-upscaling', 'LLAMADART_UPSCALE_BACKEND'),
        ]) {
          final vulkan = await runLocalE2e(
            [
              '--scenario',
              scenario,
              '--dry-run',
              '--model-path',
              '/model',
              '--backend',
              'vulkan',
            ],
            projectRoot: '/repo',
            environment: const {},
            displayShell: LocalE2eDisplayShell.posix,
          );
          expect(vulkan.exitCode, 0, reason: vulkan.stderr);
          expect(vulkan.stdout, contains('$variable=vulkan'));
        }
        final ready = await runLocalE2e(
          [...args, '--model-path', '/model.gguf', '--backend', 'cpu'],
          projectRoot: '/repo',
          environment: {'LLAMADART_IMAGE_EDITING_CLI': '/reference/sd-cli'},
          displayShell: LocalE2eDisplayShell.posix,
        );
        expect(ready.exitCode, 0);
        expect(ready.stdout, contains('test/image_editing_e2e_test.dart'));
        expect(
          ready.stdout,
          contains('LLAMADART_IMAGE_EDITING_MODEL=/model.gguf'),
        );
        expect(
          ready.stdout,
          contains('LLAMADART_IMAGE_EDITING_CLI=/reference/sd-cli'),
        );
        expect(ready.stdout, contains('test/image_generation_smoke.yaml'));
        expect(ready.stdout, contains('LLAMADART_IMAGE_EDITING_BACKEND=cpu'));
      },
    );

    test(
      'custom sigma parity requires a checkpoint and forwards the CLI',
      () async {
        const args = ['--scenario', 'image-custom-sigmas', '--dry-run'];
        const environment = {
          'LLAMADART_IMAGE_CUSTOM_SIGMAS_CLI': '/reference/sd-cli',
        };
        final missing = await runLocalE2e(
          args,
          projectRoot: '/repo',
          environment: environment,
          displayShell: LocalE2eDisplayShell.posix,
        );
        expect(missing.exitCode, 64);
        expect(missing.stderr, contains('--model-path <checkpoint>'));
        final ready = await runLocalE2e(
          [...args, '--model-path', '/model.gguf'],
          projectRoot: '/repo',
          environment: environment,
          displayShell: LocalE2eDisplayShell.posix,
        );
        expect(ready.exitCode, 0);
        expect(
          ready.stdout,
          contains('test/image_custom_sigmas_e2e_test.dart'),
        );
        expect(
          ready.stdout,
          contains('LLAMADART_IMAGE_CUSTOM_SIGMAS_MODEL=/model.gguf'),
        );
        expect(
          ready.stdout,
          contains('LLAMADART_IMAGE_CUSTOM_SIGMAS_CLI=/reference/sd-cli'),
        );
        expect(ready.stdout, contains('test/image_generation_smoke.yaml'));
      },
    );

    test('passes the GGUF stop-sequence backend only when given', () async {
      Future<String> dryRun(List<String> backend) async {
        final result = await runLocalE2e(
          [
            '--scenario',
            'gguf-stop-sequences',
            '--model-path',
            'models/chat.gguf',
            ...backend,
            '--dry-run',
          ],
          projectRoot: '/repo',
          displayShell: LocalE2eDisplayShell.posix,
        );
        expect(result.exitCode, 0);
        return result.stdout;
      }

      expect(
        await dryRun(const []),
        contains(
          'GGUF_STOP_MODEL=models/chat.gguf dart test -p vm --run-skipped '
          'test/e2e/backends/gguf_stop_sequences_e2e_test.dart',
        ),
      );
      expect(
        await dryRun(const ['--backend', 'metal']),
        contains('GGUF_STOP_MODEL=models/chat.gguf GGUF_STOP_BACKEND=metal '),
      );
    });

    test('dry-runs the packaged multimodal chat runner on CPU', () async {
      final args = [
        '--scenario',
        'validation-multimodal-chat',
        '--model-path',
        'model.gguf',
        '--mmproj-path',
        'mmproj.gguf',
        '--dry-run',
      ];
      final result = await runLocalE2e(
        args,
        projectRoot: '/repo',
        displayShell: LocalE2eDisplayShell.posix,
      );
      expect(result.exitCode, 0);
      expect(result.stdout, contains('validation.dart build --target desktop'));
      expect(result.stdout, contains('--profile multimodal-chat-gemma4-cpu'));
      expect(result.stdout, contains("LD_LIBRARY_PATH=''"));
      expect(
        result.stdout,
        contains('--model model.gguf --projector mmproj.gguf'),
      );
      final rejected = await runLocalE2e([
        ...args,
        '--backend',
        'metal',
      ], projectRoot: '/repo');
      expect(rejected.exitCode, 64);
      expect(rejected.stderr, contains('requires the locked CPU backend'));
    });

    for (final (media, model, testFile) in [
      ('image', 'qwen3-vl', 'tool_result_media_e2e_test.dart'),
      ('audio', 'gemma-4-e2b', 'tool_result_audio_e2e_test.dart'),
    ]) {
      test(
        'dry-runs the tool-result $media smoke with model and projector',
        () async {
          final missing = await runLocalE2e(
            ['--scenario', 'tool-result-$media-smoke', '--dry-run'],
            projectRoot: '/repo',
            displayShell: LocalE2eDisplayShell.posix,
          );
          expect(missing.exitCode, 64);
          expect(
            missing.stderr,
            contains('--model-path and --mmproj-path are required'),
          );

          final ready = await runLocalE2e(
            [
              '--scenario',
              'tool-result-$media-smoke',
              '--model-path',
              'models/$model.gguf',
              '--mmproj-path',
              'models/mmproj.gguf',
              '--backend',
              'metal',
              '--dry-run',
            ],
            projectRoot: '/repo',
            displayShell: LocalE2eDisplayShell.posix,
          );
          expect(ready.exitCode, 0);
          expect(
            ready.stdout,
            contains(
              'LLAMADART_TOOL_MEDIA_MODEL=models/$model.gguf '
              'LLAMADART_TOOL_MEDIA_MMPROJ=models/mmproj.gguf '
              'LLAMADART_TOOL_MEDIA_BACKEND=metal dart test -p vm --run-skipped '
              '-t local-only test/e2e/backends/$testFile',
            ),
          );
        },
      );
    }

    test('the tool-result image smoke passes the chat template override '
        'through only when it is set', () async {
      const variable = 'LLAMADART_TOOL_MEDIA_CHAT_TEMPLATE';
      const template = 'test/fixtures/templates/Qwen3-VL-2B-Instruct.jinja';
      Future<String> dryRun(Map<String, String> environment) async {
        final result = await runLocalE2e(
          const [
            '--scenario',
            'tool-result-image-smoke',
            '--model-path',
            'models/qwen3-vl.gguf',
            '--mmproj-path',
            'models/mmproj.gguf',
            '--dry-run',
          ],
          projectRoot: '/repo',
          environment: environment,
          displayShell: LocalE2eDisplayShell.posix,
        );
        expect(result.exitCode, 0, reason: result.stderr);
        return result.stdout;
      }

      expect(
        await dryRun({variable: template}),
        contains('$variable=$template'),
      );
      expect(await dryRun(const {}), isNot(contains(variable)));
    });

    test('dry-runs the decision model smoke with model and head', () async {
      final result = await runLocalE2e(
        const [
          '--scenario',
          'decision-model-smoke',
          '--model-path',
          'models/laya-Q8_0.gguf',
          '--head-path',
          'models/laya-head.safetensors',
          '--dry-run',
        ],
        projectRoot: '/repo',
        displayShell: LocalE2eDisplayShell.posix,
      );

      expect(result.exitCode, 0);
      expect(result.stdout, contains('Scenario: decision-model-smoke'));
      expect(
        result.stdout,
        contains(
          'LLAMADART_DECISION_MODEL_PATH=models/laya-Q8_0.gguf '
          'LLAMADART_DECISION_HEAD_PATH=models/laya-head.safetensors '
          'dart test -p vm --run-skipped -t local-only '
          'test/e2e/backends/decision_engine_e2e_test.dart',
        ),
      );
      expect(result.stdout, isNot(contains('LLAMADART_DECISION_CONFIG_PATH')));
      expect(result.stdout, isNot(contains('LLAMADART_DECISION_BACKEND')));
    });

    test('passes the decision config path and explicit backend', () async {
      final result = await runLocalE2e(
        const [
          '--scenario',
          'decision-model-smoke',
          '--model-path',
          'models/laya-Q8_0.gguf',
          '--head-path',
          'checkpoint/model.safetensors',
          '--config-path',
          'checkpoint/rl_agent_config.json',
          '--backend',
          'metal',
          '--dry-run',
        ],
        projectRoot: '/repo',
        displayShell: LocalE2eDisplayShell.posix,
      );

      expect(result.exitCode, 0);
      expect(
        result.stdout,
        contains(
          'LLAMADART_DECISION_HEAD_PATH=checkpoint/model.safetensors '
          'LLAMADART_DECISION_CONFIG_PATH=checkpoint/rl_agent_config.json '
          'LLAMADART_DECISION_BACKEND=metal dart test',
        ),
      );
    });

    test('dry runs d1 parity with a model and the selected backend', () async {
      for (final backend in [null, 'metal']) {
        final result = await runLocalE2e(
          [
            '--scenario',
            'lfm3-d1-decision-smoke',
            '--model-path',
            'models/d1.gguf',
            if (backend != null) ...['--backend', backend],
            '--dry-run',
          ],
          projectRoot: '/repo',
          displayShell: LocalE2eDisplayShell.posix,
        );
        expect(result.exitCode, 0);
        expect(
          result.stdout,
          contains(
            'LLAMADART_D1_MODEL_PATH=models/d1.gguf '
            'LLAMADART_D1_BACKEND=${backend ?? "cpu"} dart test -p vm '
            '--run-skipped -t local-only test/e2e/backends/lfm3_d1_decision_e2e_test.dart',
          ),
        );
      }
    });

    test('Nemotron decision parity requires a model and uses Metal', () async {
      const scenario = ['--scenario', 'nemotron-decision-smoke'];
      const model = ['--model-path', 'models/nemotron.gguf'];
      final result = await runLocalE2e(
        [...scenario, ...model, '--backend', 'metal', '--dry-run'],
        projectRoot: '/repo',
        displayShell: LocalE2eDisplayShell.posix,
      );
      expect(result.exitCode, 0);
      expect(
        result.stdout,
        contains(
          'LLAMADART_NEMOTRON_MODEL_PATH=models/nemotron.gguf dart test -p vm '
          '--run-skipped -t local-only test/e2e/backends/nemotron_decision_e2e_test.dart',
        ),
      );
      for (final (args, message) in [
        (<String>[], '--model-path is required'),
        ([...model, '--backend', 'cpu'], 'requires --backend metal'),
      ]) {
        final rejected = await runLocalE2e([
          ...scenario,
          ...args,
          '--dry-run',
        ], projectRoot: '/repo');
        expect(rejected.exitCode, 64);
        expect(rejected.stderr, contains(message));
      }
    });

    test('Clef decision parity requires a model and uses Metal', () async {
      const scenario = ['--scenario', 'clef-decision-smoke'];
      const model = ['--model-path', 'models/clef.gguf'];
      final result = await runLocalE2e(
        [...scenario, ...model, '--backend', 'metal', '--dry-run'],
        projectRoot: '/repo',
        displayShell: LocalE2eDisplayShell.posix,
      );
      expect(result.exitCode, 0);
      expect(
        result.stdout,
        contains(
          'LLAMADART_CLEF_MODEL_PATH=models/clef.gguf dart test -p vm '
          '--run-skipped -t local-only test/e2e/backends/joint_span_decision_e2e_test.dart',
        ),
      );
      for (final (args, message) in [
        (<String>[], '--model-path is required'),
        ([...model, '--backend', 'cpu'], 'requires --backend metal'),
      ]) {
        final rejected = await runLocalE2e([
          ...scenario,
          ...args,
          '--dry-run',
        ], projectRoot: '/repo');
        expect(rejected.exitCode, 64);
        expect(rejected.stderr, contains(message));
      }
    });

    test('letter-code decision scenarios pass through CPU and Metal', () async {
      for (final backend in [null, 'metal']) {
        final result = await runLocalE2e(
          [
            '--scenario',
            'letter-code-decision-smoke',
            '--model-path',
            'models/decision.gguf',
            if (backend != null) ...['--backend', backend],
            '--dry-run',
          ],
          projectRoot: '/repo',
          displayShell: LocalE2eDisplayShell.posix,
        );
        expect(result.exitCode, 0);
        expect(
          result.stdout,
          contains('LLAMADART_LETTER_CODE_MODEL_PATH=models/decision.gguf'),
        );
        expect(
          result.stdout,
          contains('LLAMADART_LETTER_CODE_BACKEND=${backend ?? 'cpu'}'),
        );
        expect(
          result.stdout,
          contains('test/e2e/backends/letter_code_decision_e2e_test.dart'),
        );
      }
      final missingModel = await runLocalE2e([
        '--scenario',
        'letter-code-decision-smoke',
        '--dry-run',
      ], projectRoot: '/repo');
      expect(missingModel.exitCode, 64);
      expect(missingModel.stderr, contains('--model-path is required'));
      final unsupportedBackend = await runLocalE2e([
        '--scenario',
        'letter-code-decision-smoke',
        '--model-path',
        'models/decision.gguf',
        '--backend',
        'cuda',
        '--dry-run',
      ], projectRoot: '/repo');
      expect(unsupportedBackend.exitCode, 64);
      expect(unsupportedBackend.stderr, contains('--backend cpu or metal'));
    });

    test(
      'rejects a missing d1 model or a backend without a reference',
      () async {
        for (final (arguments, message) in [
          (<String>[], '--model-path is required for lfm3-d1-decision-smoke.'),
          (
            ['--model-path', 'models/d1.gguf', '--backend', 'cuda'],
            'lfm3-d1-decision-smoke requires --backend cpu or metal.',
          ),
        ]) {
          final result = await runLocalE2e([
            '--scenario',
            'lfm3-d1-decision-smoke',
            ...arguments,
            '--dry-run',
          ], projectRoot: '/repo');
          expect(result.exitCode, 64);
          expect(result.stderr, contains(message));
        }
      },
    );

    test('rejects a head path outside the decision scenario', () async {
      final result = await runLocalE2e(
        const [
          '--scenario',
          'text-to-speech-smoke',
          '--model-path',
          'models/Qwen3-TTS-12Hz-1.7B-Base-Q4_K_M.gguf',
          '--mmproj-path',
          'models/mmproj-Qwen3-TTS-12Hz-1.7B-Base-Q8_0.gguf',
          '--head-path',
          'models/laya-head.safetensors',
          '--dry-run',
        ],
        projectRoot: '/repo',
        displayShell: LocalE2eDisplayShell.posix,
      );

      expect(result.exitCode, 64);
      expect(
        result.stderr,
        contains('--head-path is not supported by text-to-speech-smoke.'),
      );
    });

    test('dry-runs the Web decision smoke on the WebGPU Chrome platform '
        'with bridge assets where the test reads them', () async {
      final result = await runLocalE2e(
        const ['--scenario', 'decision-model-web-smoke', '--dry-run'],
        projectRoot: '/repo',
        displayShell: LocalE2eDisplayShell.posix,
      );

      expect(result.exitCode, 0);
      expect(result.stdout, contains('Scenario: decision-model-web-smoke'));
      expect(
        result.stdout,
        contains(
          'WEBGPU_BRIDGE_OUT_DIR=/repo/build/decision_web_e2e/bridge '
          'bash scripts/fetch_webgpu_bridge_assets.sh',
        ),
      );
      expect(
        result.stdout,
        contains(
          'dart test -p chrome-webgpu --run-skipped -t local-only '
          'test/e2e/backends/decision_engine_web_e2e_test.dart',
        ),
      );
      final e2e = File(
        'test/e2e/backends/decision_engine_web_e2e_test.dart',
      ).readAsStringSync();
      expect(e2e, contains("@Tags(['local-only', 'e2e'])"));
      expect(e2e, contains("'../../../build/decision_web_e2e/'"));
    });

    test(
      'dry-runs Web image tool results with pinned and legacy assets',
      () async {
        final result = await runLocalE2e(
          const ['--scenario', 'web-tool-result-image', '--dry-run'],
          projectRoot: '/repo',
          displayShell: LocalE2eDisplayShell.posix,
        );

        expect(result.exitCode, 0, reason: result.stderr);
        expect(result.stdout, contains('build/web_tool_result_image/bridge '));
        expect(
          result.stdout,
          contains(RegExp(r'WEBGPU_BRIDGE_ASSETS_TAG=v0\.1\.74 ')),
        );
        expect(
          result.stdout,
          contains('build/web_tool_result_image/bridge_legacy '),
        );
        expect(
          result.stdout,
          contains(
            'dart test -p chrome-webgpu --run-skipped -t local-only '
            '-r expanded test/e2e/webgpu/tool_result_media_e2e_test.dart',
          ),
        );
        expect(
          RegExp(
            'bash scripts/fetch_webgpu_bridge_assets.sh',
          ).allMatches(result.stdout),
          hasLength(2),
        );
      },
    );

    test('dry-runs the Web tool-choice suite with pinned and legacy assets '
        'before the WebGPU Chrome test', () async {
      final result = await runLocalE2e(
        const ['--scenario', 'web-tool-choice-grammar', '--dry-run'],
        projectRoot: '/repo',
        displayShell: LocalE2eDisplayShell.posix,
      );

      expect(result.exitCode, 0, reason: result.stderr);
      final lines = result.stdout.split('\n');
      final pinned = lines.indexWhere(
        (line) => line.contains(
          'WEBGPU_BRIDGE_OUT_DIR=/repo/build/web_tool_choice_grammar/bridge '
          'bash scripts/fetch_webgpu_bridge_assets.sh',
        ),
      );
      final legacy = lines.indexWhere(
        (line) =>
            RegExp(r'ASSETS_TAG=v0\.1\.81 ').hasMatch(line) &&
            line.contains(
              'WEBGPU_BRIDGE_OUT_DIR='
              '/repo/build/web_tool_choice_grammar/bridge_legacy',
            ) &&
            line.contains('bash scripts/fetch_webgpu_bridge_assets.sh'),
      );
      final test = lines.indexWhere(
        (line) => line.contains(
          'dart test -p chrome-webgpu --run-skipped -t local-only '
          'test/e2e/webgpu/tool_choice_grammar_e2e_test.dart',
        ),
      );
      expect(pinned, isNonNegative, reason: result.stdout);
      expect(legacy, greaterThan(pinned), reason: result.stdout);
      expect(test, greaterThan(legacy), reason: result.stdout);
    });

    test('dry-runs Web speech cancellation with pinned assets and '
        'the WebGPU Chrome platform', () async {
      final result = await runLocalE2e(
        const ['--scenario', 'web-speech-task-cancel', '--dry-run'],
        projectRoot: '/repo',
        displayShell: LocalE2eDisplayShell.posix,
      );

      expect(result.exitCode, 0);
      expect(result.stdout, contains('Scenario: web-speech-task-cancel'));
      expect(
        result.stdout,
        contains(
          'WEBGPU_BRIDGE_OUT_DIR=/repo/build/web_speech_task_cancel/bridge '
          'bash scripts/fetch_webgpu_bridge_assets.sh',
        ),
      );
      expect(
        result.stdout,
        contains(
          'dart test -p chrome-webgpu --run-skipped -t local-only '
          'test/e2e/webgpu/speech_task_cancellation_e2e_test.dart',
        ),
      );
    });

    test(
      'web-model-load-cancel needs a model and fetches both asset tags',
      () async {
        final missing = await runLocalE2e(
          const ['--scenario', 'web-model-load-cancel', '--dry-run'],
          projectRoot: '/repo',
          displayShell: LocalE2eDisplayShell.posix,
        );
        expect(missing.exitCode, 64);
        expect(missing.stderr, contains('--model-path is required'));

        final result = await runLocalE2e(
          const [
            '--scenario',
            'web-model-load-cancel',
            '--model-path',
            '/models/stories15M.gguf',
            '--dry-run',
          ],
          projectRoot: '/repo',
          displayShell: LocalE2eDisplayShell.posix,
        );

        expect(result.exitCode, 0);
        expect(
          result.stdout,
          contains(
            RegExp(
              r'WEBGPU_BRIDGE_ASSETS_TAG=v0\.1\.98 '
              r'WEBGPU_BRIDGE_OUT_DIR=/repo/build/web_model_load_cancel/'
              r'bridge_legacy bash scripts/fetch_webgpu_bridge_assets\.sh',
            ),
          ),
        );
        expect(
          result.stdout,
          contains(
            'LLAMADART_WEB_LOAD_CANCEL_MODEL=/models/stories15M.gguf '
            'dart test -p chrome-webgpu --run-skipped -t local-only '
            'test/e2e/webgpu/model_load_cancellation_e2e_test.dart',
          ),
        );
      },
    );

    test('defines the chrome-webgpu platform with WebGPU and '
        'SharedArrayBuffer', () {
      final config =
          loadYaml(File('dart_test.yaml').readAsStringSync()) as YamlMap;
      final platform =
          (config['define_platforms'] as YamlMap)['chrome-webgpu'] as YamlMap;
      final settings = platform['settings'] as YamlMap;

      expect(platform['extends'], 'chrome');
      // Headless test Chrome adds --disable-gpu, which leaves no adapter.
      expect(settings['headless'], isFalse);
      expect(
        (settings['arguments'] as String).split(RegExp(r'\s+')),
        containsAll([
          '--headless=new',
          '--enable-unsafe-webgpu',
          '--enable-features=SharedArrayBuffer,'
              'SharedArrayBufferUnrestrictedAccessAllowed',
        ]),
      );
      expect(config['platforms'], ['vm', 'chrome']);
    });

    test('rejects a head path for the Web decision smoke', () async {
      final result = await runLocalE2e(
        const [
          '--scenario',
          'decision-model-web-smoke',
          '--head-path',
          'models/laya-head.safetensors',
          '--dry-run',
        ],
        projectRoot: '/repo',
        displayShell: LocalE2eDisplayShell.posix,
      );

      expect(result.exitCode, 64);
      expect(
        result.stderr,
        contains('--head-path is not supported by decision-model-web-smoke.'),
      );
    });

    test(
      'dry-runs llama.cpp speculative benchmark with matrix options',
      () async {
        final result = await runLocalE2e(
          const [
            '--scenario',
            'llama-cpp-speculative-benchmark',
            '--model-path',
            'models/Qwen3.5-0.8B-Q4_K_M.gguf',
            '--backend',
            'cpu',
            '--speculative-cases',
            'baseline,ngram-simple,ngram-map-k,ngram-map-k4v,ngram-mod,mixed-ngram',
            '--benchmark-max-tokens',
            '128',
            '--benchmark-runs',
            '3',
            '--draft-token-max',
            '1,2',
            '--ngram-size-m',
            '8,16',
            '--ngram-token-max',
            '64',
            '--benchmark-warmups',
            '1',
            '--dry-run',
          ],
          projectRoot: '/repo',
          displayShell: LocalE2eDisplayShell.posix,
        );

        expect(result.exitCode, 0);
        expect(result.stdout, contains('llama-cpp-speculative-benchmark'));
        expect(
          result.stdout,
          contains(
            'cd /repo && dart run '
            'tool/testing/llama_cpp_speculative_benchmark.dart '
            '--model models/Qwen3.5-0.8B-Q4_K_M.gguf '
            '--cases baseline,ngram-simple,ngram-map-k,ngram-map-k4v,'
            'ngram-mod,mixed-ngram --backend cpu --gpu-layers 0 '
            '--max-tokens 128 --runs 3 --draft-token-max 1,2 --warmups 1 '
            '--ngram-size-m 8,16 --ngram-token-max 64',
          ),
        );
      },
    );

    test('dry-runs llama.cpp speculative benchmark with draft model', () async {
      final result = await runLocalE2e(
        const [
          '--scenario',
          'llama-cpp-speculative-benchmark',
          '--model-path',
          'models/qwen2.5-1.5b-instruct-q4_k_m.gguf',
          '--draft-model-path',
          'models/qwen2.5-0.5b-instruct-q4_k_m.gguf',
          '--speculative-cases',
          'baseline,draft-simple,mixed-ngram-draft-simple',
          '--benchmark-max-tokens',
          '16',
          '--benchmark-runs',
          '1',
          '--draft-token-max',
          '1',
          '--benchmark-warmups',
          '0',
          '--dry-run',
        ],
        projectRoot: '/repo',
        displayShell: LocalE2eDisplayShell.posix,
      );

      expect(result.exitCode, 0);
      expect(
        result.stdout,
        contains(
          'cd /repo && dart run '
          'tool/testing/llama_cpp_speculative_benchmark.dart '
          '--model models/qwen2.5-1.5b-instruct-q4_k_m.gguf '
          '--cases baseline,draft-simple,mixed-ngram-draft-simple '
          '--backend auto --gpu-layers 0 --max-tokens 16 --runs 1 '
          '--draft-token-max 1 --warmups 0 '
          '--draft-model models/qwen2.5-0.5b-instruct-q4_k_m.gguf',
        ),
      );
    });

    test(
      'dry-runs llama.cpp speculative benchmark with generated ngram cache',
      () async {
        final result = await runLocalE2e(
          const [
            '--scenario',
            'llama-cpp-speculative-benchmark',
            '--model-path',
            'models/Qwen3.5-0.8B-Q4_K_M.gguf',
            '--speculative-cases',
            'baseline,ngram-cache',
            '--ngram-cache-build-static-path',
            '/tmp/llamadart-ngram-cache.bin',
            '--ngram-cache-build-text',
            'alpha beta gamma alpha beta delta',
            '--dry-run',
          ],
          projectRoot: '/repo',
          displayShell: LocalE2eDisplayShell.posix,
        );

        expect(result.exitCode, 0);
        expect(
          result.stdout,
          contains(
            '--cases baseline,ngram-cache --backend auto --gpu-layers 0 '
            '--max-tokens 128 --runs 3 --draft-token-max 1,2 --warmups 1 '
            '--ngram-cache-build-static-path '
            '/tmp/llamadart-ngram-cache.bin --ngram-cache-build-text '
            "'alpha beta gamma alpha beta delta'",
          ),
        );
      },
    );

    test('dry-runs llama.cpp chat-template smoke with model path', () async {
      final result = await runLocalE2e(
        const [
          '--scenario',
          'llama-cpp-chat-template-smoke',
          '--model-path',
          'models/Qwen3.5-0.8B-Q4_K_M.gguf',
          '--dry-run',
        ],
        projectRoot: '/repo',
        displayShell: LocalE2eDisplayShell.posix,
      );

      expect(result.exitCode, 0);
      expect(result.stdout, contains('llama-cpp-chat-template-smoke'));
      expect(
        result.stdout,
        contains(
          'LLAMADART_LLAMA_CPP_TEMPLATE_MODEL_PATH='
          'models/Qwen3.5-0.8B-Q4_K_M.gguf',
        ),
      );
      expect(
        result.stdout,
        contains(
          'dart test --run-skipped -t local-only '
          'test/e2e/backends/llama_cpp_chat_template_backend_e2e_test.dart',
        ),
      );
    });

    test(
      'Tensor G6 dry-run renders the staged-model recipe without device calls',
      () async {
        var calls = 0;
        final result = await runLocalE2e(
          const [
            '--scenario',
            'android-litert-npu-tensor-g6',
            '--dry-run',
            '--device',
            'tensor-test-serial',
            '--model-path',
            '/local/model.litertlm',
            '--kit',
            '/local/kit',
          ],
          displayShell: LocalE2eDisplayShell.posix,
          foregroundStepRun: (_) async {
            calls++;
            throw StateError('Dry-run must not execute a command');
          },
        );
        expect(result.exitCode, 0);
        var previous = -1;
        for (final fragment in [
          'npu-preflight --profile npu-tensor-g6 --model /local/model.litertlm --kit /local/kit',
          'build --target android --profile npu-tensor-g6',
          'adb -s tensor-test-serial install -r .dart_tool/validation/tensor-g6-bundle/app.apk',
          'install -r -t .dart_tool/validation/tensor-g6-bundle/test.apk',
          'push .dart_tool/validation/tensor-g6-bundle/staged-model.litertlm /data/local/tmp/llamadart-validation-model.litertlm',
          'shell am instrument',
          'validationStageModelName gemma-4-E2B-it_Google_Tensor_G6.litertlm',
          'validationStageModelSha256 d6cbe8d625f4965a8c32565f65ae774d19598d0d967a4c2101a7e04988daaf58',
          'validationStageModelBytes 3453960202',
          'pull ',
          'rm -f /data/local/tmp/llamadart-validation-model.litertlm',
          'rm -rf files/validation/models/',
        ]) {
          final offset = result.stdout.indexOf(fragment, previous + 1);
          expect(offset, greaterThan(previous), reason: fragment);
          previous = offset;
        }

        final preview = await runLocalE2e(const [
          '--scenario',
          'android-litert-npu-tensor-g6',
          '--dry-run',
        ]);
        expect(preview.exitCode, 0);
        expect(preview.stdout, contains('<adb-serial>'));
        expect(preview.stdout, contains('<audited-tensor-g6-kit>'));
        final direct = await runLocalE2e(
          const ['--scenario', 'android-litert-npu-tensor-g6'],
          foregroundStepRun: (_) async {
            calls++;
            throw StateError('Local recipe must not start device commands');
          },
        );
        expect(direct.exitCode, 64);
        expect(
          direct.stderr,
          allOf(
            contains('--device'),
            contains('--model-path'),
            contains('--kit'),
          ),
        );
        expect(calls, 0);
      },
    );

    test('Hexagon dry-run stages the sidecar before both APK builds', () async {
      final result = await runLocalE2e(
        const [
          '--scenario',
          'android-llama-cpp-hexagon',
          '--kit',
          '/local/hexagon',
          '--dry-run',
        ],
        displayShell: LocalE2eDisplayShell.posix,
        foregroundStepRun: (_) async =>
            throw StateError('Dry-run must not execute a command'),
      );
      expect(result.exitCode, 0);
      expect(
        result.stdout,
        stringContainsInOrder([
          'dart run tool/testing/validation/hexagon.dart',
          hexagon.androidHexagonArchiveName,
          '--replace',
          'LLAMADART_VALIDATION_HEXAGON_STAGE=',
          'flutter build apk --debug --target integration_test/android_hexagon_qualification_test.dart',
          'LLAMADART_VALIDATION_HEXAGON_STAGE=',
          './gradlew app:assembleAndroidTest',
          '-Ptarget=integration_test/android_hexagon_qualification_test.dart',
        ]),
      );
      final missingKit = await runLocalE2e(
        const ['--scenario', 'android-llama-cpp-hexagon'],
        foregroundStepRun: (_) async =>
            throw StateError('Missing kit must prevent building'),
      );
      expect(missingKit.exitCode, 64);
      expect(missingKit.stderr, contains('--kit'));
    });

    test(
      'Studio Gemma 4 TTFT previews a build without an Android device',
      () async {
        const scenario = 'android-studio-gemma4-ttft';
        final result = await runLocalE2e(
          const ['--scenario', scenario, '--dry-run'],
          environment: const {},
          displayShell: LocalE2eDisplayShell.posix,
          foregroundStepRun: (_) async =>
              throw StateError('Dry-run must not build an APK'),
        );
        expect(result.exitCode, 0, reason: result.stderr);
        expect(
          result.stdout,
          contains(
            'ORG_GRADLE_PROJECT_studioAllowDebugSigningForQualification=true',
          ),
        );
        expect(
          result.stdout,
          contains(
            'packages/llamadart_studio/tool/build_android_release_acceptance.py',
          ),
        );
        expect(
          result.stdout,
          contains(
            "--flutter-sdk '<studio-flutter-sdk>' --android-sdk '<android-sdk>'",
          ),
        );
        expect(
          result.stdout,
          contains(
            '--suite gemma4-ttft --model-sha256 0a2fac16f388b4839f075dedb681357aec3e73a96bd66b413e462b6853550c99',
          ),
        );
        final missingSdk = await runLocalE2e(
          const ['--scenario', scenario],
          environment: const {},
          foregroundStepRun: (_) async =>
              throw StateError('Missing SDK paths must prevent building'),
        );
        expect(missingSdk.exitCode, 64);
        expect(
          missingSdk.stderr,
          allOf(contains('STUDIO_FLUTTER_SDK'), contains('ANDROID_HOME')),
        );
      },
    );

    test('Hexagon rejects an unpinned archive before writing a stage', () {
      final temporary = Directory.systemTemp.createTempSync('hexagon-stage-');
      addTearDown(() => temporary.deleteSync(recursive: true));
      final archive = File(
        '${temporary.path}/${hexagon.androidHexagonArchiveName}',
      )..writeAsStringSync('changed archive bytes');
      final stage = Directory('${temporary.path}/stage');
      expect(
        () => hexagon.main([archive.path, stage.path]),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            contains('does not match the release pin'),
          ),
        ),
      );
      expect(stage.existsSync(), isFalse);
    });

    test('Hexagon restaging replaces files from an earlier run', () {
      final temporary = Directory.systemTemp.createTempSync('hexagon-stage-');
      addTearDown(() => temporary.deleteSync(recursive: true));
      const payloads = {
        'libggml-hexagon.so': 'sidecar',
        'assets/hexagon/libggml-htp-v75.so': 'skeleton',
        'HEXAGON-NOTICES.txt': 'notices',
      };
      final manifest = jsonEncode({
        'owner_build_identity': ['llamadart-native-build/1;llama.cpp=abc'],
        'toolchain_image': 'toolchain',
        'android_ndk': 'ndk',
        'hexagon_sdk': 'sdk',
        'files': {
          for (final entry in payloads.entries)
            entry.key: sha256.convert(utf8.encode(entry.value)).toString(),
          'libllamadart.so': sha256.convert(utf8.encode('core')).toString(),
        },
      });
      final bundle = Archive()
        ..addFile(ArchiveFile.string('hexagon-assets.json', manifest));
      for (final entry in payloads.entries) {
        bundle.addFile(ArchiveFile.string(entry.key, entry.value));
      }
      final bytes = gzip.encode(TarEncoder().encode(bundle));
      final archive = File('${temporary.path}/sidecar.tar.gz')
        ..writeAsBytesSync(bytes);
      final stage = Directory('${temporary.path}/stage');
      void run() => hexagon.stageAndroidHexagonArchive(
        archive,
        stage,
        expectedSha256: sha256.convert(bytes).toString(),
        replace: true,
      );

      run();
      final stagedAssets = '${stage.path}/assets/llamadart_hexagon';
      final skeleton = File('$stagedAssets/libggml-htp-v75.so')
        ..writeAsStringSync('changed');
      final stale = File('$stagedAssets/libggml-htp-v73.so')
        ..writeAsStringSync('stale');
      archive.writeAsStringSync('invalid replacement');
      expect(run, throwsFormatException);
      expect(stale.existsSync(), isTrue);

      archive.writeAsBytesSync(bytes);
      run();
      expect(stale.existsSync(), isFalse);
      expect(skeleton.readAsStringSync(), 'skeleton');
      expect(
        File(
          '${stage.path}/jniLibs/arm64-v8a/libggml-hexagon.so',
        ).readAsStringSync(),
        'sidecar',
      );
    });

    for (final scenario in [
      'validation-harness',
      'validation-voice-round-trip',
      'validation-speech-stt',
      'validation-speech-voxtral-stt',
      'validation-speech-granite-speech-stt',
      'validation-speech-nemotron-omni-stt',
      'validation-speech-tts',
      'validation-speech-litert-asr',
    ]) {
      test('resolves the validation package first for $scenario', () async {
        final result = await runLocalE2e(
          ['--scenario', scenario, '--dry-run'],
          projectRoot: '/repo',
          displayShell: LocalE2eDisplayShell.posix,
        );

        expect(result.exitCode, 0);
        final commands = result.stdout
            .split('\n')
            .where((line) => line.startsWith('  cd '))
            .toList();
        expect(commands, hasLength(greaterThan(1)));
        expect(
          commands.first,
          '  cd /repo/packages/llamadart_validation && dart pub get',
        );
      });
    }

    test('Nemotron Omni uses Metal and forwards both local paths', () async {
      const args = [
        '--scenario',
        'validation-speech-nemotron-omni-stt',
        '--model-path',
        'models/nemotron.gguf',
        '--mmproj-path',
        'models/mmproj.gguf',
        '--dry-run',
      ];
      final result = await runLocalE2e(
        args,
        projectRoot: '/repo',
        displayShell: LocalE2eDisplayShell.posix,
      );
      expect(result.exitCode, 0, reason: result.stderr);
      expect(
        result.stdout,
        contains('--pack nemotron-omni-stt --backend metal'),
      );
      expect(
        result.stdout,
        contains('--model models/nemotron.gguf --projector models/mmproj.gguf'),
      );
      final cpu = await runLocalE2e([...args, '--backend', 'cpu']);
      expect(cpu.exitCode, 64);
      expect(cpu.stderr, contains('requires --backend metal'));
    });

    test('dry-runs LiteRT-LM chat feature smoke with model path', () async {
      final result = await runLocalE2e(
        const [
          '--scenario',
          'litert-lm-chat-features-smoke',
          '--model-path',
          'models/gemma-4-E2B-it.litertlm',
          '--dry-run',
        ],
        projectRoot: '/repo',
        displayShell: LocalE2eDisplayShell.posix,
      );

      expect(result.exitCode, 0);
      expect(result.stdout, contains('litert-lm-chat-features-smoke'));
      expect(
        result.stdout,
        contains(
          "cd /repo && LITERT_LM_AUDIO_PATH='' "
          "LITERT_LM_AUDIO_EXPECTED_TEXT='' dart run "
          'tool/litert_lm_chat_features_smoke.dart '
          'models/gemma-4-E2B-it.litertlm auto',
        ),
      );
    });

    test('dry-runs LiteRT-LM audio chat with shared CLI flags', () async {
      final result = await runLocalE2e(
        const [
          '--scenario',
          'litert-lm-chat-features-smoke',
          '--model-path',
          'models/gemma-4-E2B-it.litertlm',
          '--backend',
          'gpu',
          '--audio-path',
          'test/fixtures/question.wav',
          '--expect',
          '4',
          '--dry-run',
        ],
        projectRoot: '/repo',
        displayShell: LocalE2eDisplayShell.posix,
      );

      expect(result.exitCode, 0);
      expect(
        result.stdout,
        contains('LITERT_LM_AUDIO_PATH=test/fixtures/question.wav'),
      );
      expect(result.stdout, contains('LITERT_LM_AUDIO_EXPECTED_TEXT=4'));
      expect(
        result.stdout,
        contains(
          'dart run tool/litert_lm_chat_features_smoke.dart '
          'models/gemma-4-E2B-it.litertlm gpu',
        ),
      );
    });

    test('requires an exact expected LiteRT-LM audio answer', () async {
      final result = await runLocalE2e(
        const [
          '--scenario',
          'litert-lm-chat-features-smoke',
          '--model-path',
          'models/gemma-4-E2B-it.litertlm',
          '--audio-path',
          'test/fixtures/question.wav',
          '--dry-run',
        ],
        projectRoot: '/repo',
        displayShell: LocalE2eDisplayShell.posix,
      );

      expect(result.exitCode, 64);
      expect(result.stderr, contains('A nonempty --expect is required'));
      expect(result.stderr, contains('litert-lm-chat-features-smoke'));
    });

    test(
      'dry-runs Web LiteRT-LM Gemma 4 smoke with LiteRT response capture',
      () async {
        final result = await runLocalE2e(
          const [
            '--scenario',
            'chat-app-web-litert-gemma4-smoke',
            '--skip-build',
            '--dry-run',
          ],
          projectRoot: '/repo',
          displayShell: LocalE2eDisplayShell.posix,
        );

        expect(result.exitCode, 0);
        expect(
          result.stdout,
          contains('playwright_chat_app_real_model_smoke.py'),
        );
        expect(
          result.stdout,
          contains('gemma-4-E2B-it-web.litertlm?download=true'),
        );
        expect(result.stdout, contains('--response-source litert'));
        expect(result.stdout, contains('--backend-index 2'));
        expect(result.stdout, contains('--gpu-layers 999'));
        expect(result.stdout, contains('--penalty 1.1'));
      },
    );

    test('reports unknown scenarios without executing anything', () async {
      final result = await runLocalE2e(
        const ['--scenario', 'does-not-exist', '--dry-run'],
        projectRoot: '/repo',
        displayShell: LocalE2eDisplayShell.posix,
      );

      expect(result.exitCode, isNot(0));
      expect(
        result.stderr,
        contains('Unknown local E2E scenario: does-not-exist'),
      );
      expect(result.stderr, contains('Use --list'));
    });

    test('reports port conflicts before starting Web smoke servers', () async {
      final tempDir = await _createWebSmokeFixture();
      addTearDown(() => tempDir.delete(recursive: true));
      const port = 9123;

      final result = await runLocalE2e(
        [
          '--scenario',
          'chat-app-web-mock-smoke',
          '--skip-build',
          '--port',
          '$port',
        ],
        projectRoot: tempDir.path,
        displayShell: LocalE2eDisplayShell.posix,
        foregroundStepRun: _successfulForegroundStep,
        portAvailabilityCheck: (actualPort) async {
          throw StateError(
            'Port $actualPort is already in use; stop the existing server or '
            'choose a different --port.',
          );
        },
      );

      expect(result.exitCode, isNot(0));
      expect(
        result.stdout,
        contains('Running local E2E scenario: chat-app-web-mock-smoke'),
      );
      expect(result.stderr, contains('Port $port is already in use'));
    });

    test('reports background server startup failures', () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'run_local_e2e_test_',
      );
      addTearDown(() => tempDir.delete(recursive: true));
      const port = 9124;

      final result = await runLocalE2e(
        [
          '--scenario',
          'chat-app-web-mock-smoke',
          '--skip-build',
          '--python',
          Platform.resolvedExecutable,
          '--port',
          '$port',
        ],
        projectRoot: tempDir.path,
        displayShell: LocalE2eDisplayShell.posix,
        foregroundStepRun: _successfulForegroundStep,
        portAvailabilityCheck: (_) async {},
        portReadinessWait: (actualPort, _) async {
          throw StateError(
            'Background server exited before port $actualPort became ready '
            '(exit code 1).',
          );
        },
      );

      expect(result.exitCode, isNot(0));
      expect(result.stderr, contains('Background server exited'));
    });
  });

  group('audio chat smoke support', () {
    test('normalizes presentation-only answer differences', () {
      expect(normalizeAudioChatAnswer('  **4.**\n'), '4');
      expect(
        () => verifyExactAudioChatAnswer(
          scenarioName: 'fixture',
          actualText: 'five',
          expectedText: '4',
        ),
        throwsA(isA<StateError>()),
      );
    });

    test('reports a stable path-free fixture identity', () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'audio_chat_smoke_support_test_',
      );
      addTearDown(() => tempDir.delete(recursive: true));
      final audioPath = '${tempDir.path}/private-recording.wav';
      await File(audioPath).writeAsBytes(const <int>[1, 2, 3]);

      final first = await readAudioChatSmokeFixture(audioPath);
      final second = await readAudioChatSmokeFixture(audioPath);
      final metadata = first.toJson();

      expect(first.fixtureId, second.fixtureId);
      expect(first.fixtureId, startsWith('sha256:'));
      expect(first.fixtureId.length, 71);
      expect(metadata, hasLength(2));
      expect(metadata['encodedByteLength'], 3);
      expect(metadata['fixtureId'], first.fixtureId);
      expect(metadata.toString(), isNot(contains(audioPath)));
    });
  });
}

Future<Directory> _createWebSmokeFixture() async {
  return Directory.systemTemp.createTemp('run_local_e2e_web_test_');
}

Future<ProcessResult> _successfulForegroundStep(LocalE2eCommandStep _) async =>
    ProcessResult(0, 0, '', '');
