@TestOn('vm')
@Timeout(Duration(minutes: 5))
library;

import 'package:llamadart/llamadart.dart';
import 'package:test/test.dart';

import '../test_helper.dart';

void main() {
  test(
    'RoPE and YaRN overrides affect stories15M scores through the engine',
    () async {
      final model = await TestHelper.getTestModel();
      const base = LlamaCppModelParams(
        contextSize: 128,
        gpuLayers: 0,
        numberOfThreads: 2,
        numberOfThreadsBatch: 2,
      );

      Future<List<double>> scores(LlamaCppModelParams params) async {
        final engine = LlamaEngine(LlamaBackend());
        try {
          await engine.loadModel(model.path, modelParams: params);
          final result = await engine.scoreNextToken(
            'Once upon a time, there was a little girl named Lily. She loved to',
            candidates: const [100, 200, 300, 400, 500, 600, 700, 800],
          );
          return [for (final candidate in result.candidates) candidate.logprob];
        } finally {
          await engine.dispose();
        }
      }

      final scaled = base.copyWith(ropeFrequencyScale: 0.5);
      final yarn = scaled.copyWith(yarnExtFactor: 1);
      final baseScores = await scores(base);
      final scaledScores = await scores(scaled);
      final yarnScores = await scores(yarn);
      for (final (label, params, reference) in [
        (
          'attention magnitude',
          base.copyWith(yarnExtFactor: 0, yarnAttnFactor: 1.2),
          baseScores,
        ),
        (
          'scaling type',
          scaled.copyWith(ropeScalingType: RopeScalingType.yarn),
          scaledScores,
        ),
        ('fast correction bound', yarn.copyWith(yarnBetaFast: 2), yarnScores),
        ('slow correction bound', yarn.copyWith(yarnBetaSlow: 8), yarnScores),
        ('original context length', yarn.copyWith(yarnOrigCtx: 64), yarnScores),
      ]) {
        expect(await scores(params), isNot(equals(reference)), reason: label);
      }
    },
  );
}
