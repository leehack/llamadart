import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart_validation/src/speech_edge_fixtures.dart';
import 'package:llamadart_validation/src/speech_pack_runner.dart';
import 'package:llamadart_validation/src/speech_runner.dart';
import 'package:test/test.dart';

import 'speech_report_verifier_test.dart' show ReportSpeech;

void main() {
  late Directory scratch;
  late Directory cache;
  late Directory output;
  late File fixture;
  late Map<String, Object?> lock;
  late Map<String, String> paths;

  setUp(() async {
    scratch = await Directory.systemTemp.createTemp('locked-speech-test-');
    cache = Directory('${scratch.path}/cache');
    output = await Directory('${scratch.path}/output').create();
    fixture = await File(
      'assets/speech/jfk.wav',
    ).copy('${scratch.path}/jfk.wav');
    final original =
        jsonDecode(File('assets/speech/stt.json').readAsStringSync())
            as Map<String, Object?>;
    final weights = await File(
      '${scratch.path}/weights.gguf',
    ).writeAsString('invalid GGUF');
    final bytes = await weights.readAsBytes();
    final artifact = {
      'filename': 'weights.gguf',
      'sha256': sha256.convert(bytes).toString(),
      'bytes': bytes.length,
    };
    lock = {...original, 'model': artifact, 'projector': artifact};
    paths = {'model': weights.path, 'projector': weights.path};
  });

  tearDown(() => scratch.delete(recursive: true));

  test(
    'speech CLI refuses Nemotron Omni on CPU before creating output',
    () async {
      final unusedOutput = Directory('${scratch.path}/refused');
      final result = await Process.run(Platform.resolvedExecutable, [
        'bin/speech.dart',
        '--pack',
        'nemotron-omni-stt',
        '--backend',
        'cpu',
        '--model',
        paths['model']!,
        '--projector',
        paths['projector']!,
        '--out',
        unusedOutput.path,
      ]);
      expect(result.exitCode, 1);
      expect(
        result.stderr,
        contains('nemotron-omni-stt requires --backend metal'),
      );
      expect(unusedOutput.existsSync(), isFalse);
    },
  );

  test('shared runner refuses Android Vulkan before artifact preparation', () {
    expect(
      () => requireSpeechPackBackend('tts', GpuBackend.vulkan, 'android'),
      throwsA(
        isA<UnsupportedError>().having(
          (error) => error.message,
          'message',
          contains('#322'),
        ),
      ),
    );
    expect(
      () => requireSpeechPackBackend('tts', GpuBackend.vulkan, 'linux'),
      returnsNormally,
    );
  });

  test('shared runner refuses a wrong fixture hash before inference', () async {
    final changed = await fixture.readAsBytes();
    changed[100] ^= 1;
    await fixture.writeAsBytes(changed);
    await expectLater(
      runLockedSpeechPack(
        lock,
        backend: GpuBackend.cpu,
        cache: cache,
        output: output,
        suppliedPaths: paths,
        fixtureFile: fixture,
      ),
      throwsA(
        isA<FormatException>().having(
          (error) => error.message,
          'message',
          'Speech fixture lock mismatch',
        ),
      ),
    );
    expect(output.listSync(), isEmpty);
  });

  test('shared runner refuses missing required supplied paths', () async {
    await expectLater(
      runLockedSpeechPack(
        lock,
        backend: GpuBackend.cpu,
        cache: cache,
        output: output,
        suppliedPaths: {},
        fixtureFile: fixture,
        requireSuppliedPaths: true,
      ),
      throwsA(
        isA<ArgumentError>().having(
          (error) => error.message,
          'message',
          '--model required',
        ),
      ),
    );
  });

  test(
    'shared runner records a diagnostic envelope after a locked model fails to load',
    () async {
      final result = await runLockedSpeechPack(
        lock,
        backend: GpuBackend.cpu,
        cache: cache,
        output: output,
        suppliedPaths: paths,
        fixtureFile: fixture,
        threads: 2,
      );
      final raw = await File(
        '${output.path}/speech-results.json',
      ).readAsString();
      final report = jsonDecode(raw) as Map<String, Object?>;
      expect(report, result);
      expect(report, containsPair('kind', 'speech_validation'));
      expect(report, containsPair('qualified', false));
      expect(report, containsPair('accelerator_execution_verified', false));
      expect(
        report,
        containsPair('qualification_reason', speechQualificationReason),
      );
      expect(report, containsPair('functional_pass', false));
      expect(
        (report['preparation'] as Map)['model'],
        containsPair('verified', true),
      );
      expect(report['fixture_verification'], containsPair('verified', true));
    },
  );

  test(
    'shared STT check runner exercises byte input and both limits',
    () async {
      final result = await runLockedSpeechChecks(
        ReportSpeech(
          'stt',
          'cpu',
          (lock['fixture'] as Map)['reference'] as String,
        ),
        'stt',
        'cpu',
        'macos',
        buildSpeechEdgeFixtures(await fixture.readAsBytes()),
      );
      final checks = (result['checks'] as List).cast<Map>();
      expect(
        checks.map((check) => check['id']),
        containsAllInOrder([
          'generate',
          'bytes_input',
          'max_output_tokens_truncation',
          'context_size_truncation',
          'reload',
        ]),
      );
      for (final id in [
        'bytes_input',
        'max_output_tokens_truncation',
        'context_size_truncation',
      ]) {
        expect(
          checks.singleWhere((check) => check['id'] == id)['status'],
          'PASS',
        );
      }
    },
  );

  test(
    'shared TTS check runner requests capabilities and interruption checks',
    () async {
      final result = await runLockedSpeechChecks(
        ReportSpeech('tts', 'cpu', ''),
        'tts',
        'cpu',
        'macos',
        [],
      );
      final rows = (result['checks'] as List).cast<Map>();
      expect(
        rows.map((row) => row['id']),
        containsAll([
          'A02.tts_capabilities',
          'unload_during_synthesis',
          'dispose_during_synthesis',
          'decode_cancel',
        ]),
      );
    },
  );

  test(
    'dedicated CLI preserves missing model diagnostic and failure JSON',
    () async {
      final config = await Isolate.packageConfig;
      final run = await Process.run(Platform.resolvedExecutable, [
        if (config != null) '--packages=${config.toFilePath()}',
        'run',
        'bin/dedicated_speech.dart',
        '--pack',
        'litert-asr',
        '--backend',
        'cpu',
        '--model',
        '${scratch.path}/missing.tflite',
        '--tokenizer',
        paths['model']!,
        '--out',
        '${scratch.path}/cli-output',
      ]);
      expect(run.exitCode, 1);
      expect(
        run.stderr,
        contains('Dedicated speech validation failed: PathNotFoundException'),
      );
      final failure = File('${scratch.path}/cli-output/failure.json');
      expect(jsonDecode(failure.readAsStringSync()), {
        'qualified': false,
        'error_type': 'PathNotFoundException',
      });
    },
  );
}
