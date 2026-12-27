@TestOn('vm')
library;

import 'dart:io';

import 'package:llamadart/llamadart.dart';
import 'package:test/test.dart';

import '../../../tool/testing/llama_cpp_speculative_benchmark.dart'
    as speculative_benchmark;
import '../../../tool/testing/native_inference_benchmark.dart'
    as native_benchmark;
import '../../support/dart_script_snapshot.dart';

void main() {
  for (final (name, buildModelParams) in [
    (
      'native_inference_benchmark',
      native_benchmark.debugBuildModelParamsForTesting,
    ),
    (
      'llama_cpp_speculative_benchmark',
      speculative_benchmark.debugBuildModelParamsForTesting,
    ),
  ]) {
    group(name, () {
      const model = ['--model', 'missing.gguf'];

      test('passes cache type and MoE flags to ModelParams', () {
        final params = buildModelParams([
          ...model,
          '--cache-type-k',
          'q8_0',
          '--cache-type-v=q4_0',
          '--cpu-moe-layers=5',
          '--moe-cache-bytes',
          '67108864',
        ]);

        expect(params.cacheTypeK, KvCacheType.q8_0, reason: '--cache-type-k');
        expect(params.cacheTypeV, KvCacheType.q4_0, reason: '--cache-type-v');
        expect(params.cpuMoeLayers, 5, reason: '--cpu-moe-layers');
        expect(params.moeCacheBytes, 67108864, reason: '--moe-cache-bytes');
      });

      test('keeps ModelParams defaults when flags are omitted', () {
        final params = buildModelParams(model);
        const defaults = ModelParams();

        expect(params.cacheTypeK, defaults.cacheTypeK);
        expect(params.cacheTypeV, defaults.cacheTypeV);
        expect(params.cpuMoeLayers, defaults.cpuMoeLayers);
        expect(params.moeCacheBytes, defaults.moeCacheBytes);
      });

      group('CLI', () {
        late String benchmark;
        setUpAll(
          () async =>
              benchmark = await compileDartScript('tool/testing/$name.dart'),
        );

        Future<ProcessResult> run(List<String> args) => Process.run(
          Platform.resolvedExecutable,
          ['--disable-dart-dev', benchmark, ...args],
        );

        test('documents the model flags', () async {
          final result = await run(['--help']);

          expect(result.exitCode, 0);
          expect(result.stdout, contains('--cache-type-k <type>'));
          expect(result.stdout, contains('--cache-type-v <type>'));
          expect(result.stdout, contains('f16, q8_0, q4_0'));
          expect(result.stdout, contains('--cpu-moe-layers <n>'));
          expect(result.stdout, contains('--moe-cache-bytes <n>'));
        });

        for (final (flag, value, diagnostic) in [
          ('cache-type-k', 'q5_0', 'Allowed values: f16, q8_0, q4_0.'),
          ('cache-type-v', '', 'Allowed values: f16, q8_0, q4_0.'),
          for (final flag in ['cpu-moe-layers', 'moe-cache-bytes'])
            for (final value in ['-1', '1.5', ''])
              (flag, value, 'Expected a non-negative integer.'),
        ]) {
          test('rejects --$flag="$value"', () async {
            final result = await run([...model, '--$flag=$value']);

            expect(result.exitCode, 64);
            expect(result.stderr, contains('Invalid --$flag: "$value"'));
            expect(result.stderr, contains(diagnostic));
          });
        }
      });
    });
  }
}
