import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/core/decision/decision_model_params.dart';
import 'package:test/test.dart';

void main() {
  group('single-GGUF params', () {
    for (final budget in [null, 4096]) {
      test(
        'applies token budget ${budget ?? "default"} to all three limits',
        () {
          final params = ggufDecisionModelParams(
            DecisionModelParams(
              device: ComputeDevice.cpu,
              threads: 2,
              maxInputTokens: budget,
            ),
          );
          expect(params.contextSize, budget ?? 2048);
          expect(params.batchSize, budget ?? 2048);
          expect(params.microBatchSize, budget ?? 2048);
          expect(params.device, ComputeDevice.cpu);
          expect(params.numberOfThreads, 2);
          expect(params.numberOfThreadsBatch, 2);
        },
      );
    }
    for (final budget in [0, -1]) {
      test('rejects $budget tokens', () {
        expect(
          () => ggufDecisionModelParams(
            DecisionModelParams(maxInputTokens: budget),
          ),
          throwsA(isA<LlamaArgumentException>()),
        );
      });
    }
  });

  group('encoderModelParams', () {
    test('uses a 512-token context on the best device by default', () {
      final params = const DecisionModelParams().encoderModelParams;

      expect(params.contextSize, 512);
      expect(params.device, ComputeDevice.auto);
      expect(params.preferredBackend, GpuBackend.auto);
      expect(params.gpuLayers, ModelParams.maxGpuLayers);
      expect(params.numberOfThreads, 0);
      expect(params.numberOfThreadsBatch, 0);
    });

    test('requires a GPU for ComputeDevice.gpu', () {
      final params = const DecisionModelParams(
        device: ComputeDevice.gpu,
      ).encoderModelParams;

      expect(params.device, ComputeDevice.gpu);
      expect(params.gpuLayers, ModelParams.maxGpuLayers);
      expect(params.validate, returnsNormally);
    });

    test('keeps ComputeDevice.cpu off the GPU and applies threads', () {
      final params = const DecisionModelParams(
        device: ComputeDevice.cpu,
        threads: 6,
      ).encoderModelParams;

      expect(params.contextSize, 512);
      expect(params.device, ComputeDevice.cpu);
      expect(params.numberOfThreads, 6);
      expect(params.numberOfThreadsBatch, 6);
    });
  });
}
