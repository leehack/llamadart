import 'package:llamadart/llamadart.dart';
import 'package:test/test.dart';

void main() {
  test('toString includes the current configuration and every adjustment', () {
    const report = LlamaLoadReport(
      runtime: LlamaRuntime.llamaCpp,
      requestedDevice: ComputeDevice.auto,
      device: ComputeDevice.cpu,
      backendName: 'CPU',
      gpuLayers: 0,
      contextSize: 1024,
      threads: 4,
      threadsBatch: 2,
      adjustments: [
        LlamaLoadAdjustment(
          kind: LlamaLoadAdjustmentKind.gpuBackendUnavailable,
          message: 'The Vulkan module is unavailable.',
        ),
        LlamaLoadAdjustment(
          kind: LlamaLoadAdjustmentKind.gpuMemoryFit,
          message: 'No GPU layers fit.',
        ),
      ],
    );

    expect(
      report.toString(),
      allOf(
        contains('runtime: llamaCpp'),
        contains('requestedDevice: auto, device: cpu'),
        contains('contextSize: 1024, threads: 4, threadsBatch: 2'),
        contains('isProvisional: false'),
        contains('gpuBackendUnavailable: The Vulkan module is unavailable.'),
        contains('gpuMemoryFit: No GPU layers fit.'),
      ),
    );
  });

  test('NPU turn identity is positive and appears when supplied', () {
    expect(
      const LiteRtLmNpuPlacementReport(turnId: 7).toString(),
      endsWith('turn: none, turnId: 7)'),
    );
    for (final invalid in [0, -1]) {
      expect(
        () => LiteRtLmNpuPlacementReport(turnId: invalid),
        throwsA(isA<AssertionError>()),
      );
    }
  });

  test('toString includes NPU placement evidence', () {
    const report = LlamaLoadReport(
      runtime: LlamaRuntime.liteRtLm,
      requestedDevice: ComputeDevice.npu,
      device: ComputeDevice.npu,
      backendName: 'LiteRT-LM npu',
      gpuLayers: 0,
      contextSize: 1024,
      threads: null,
      threadsBatch: null,
      liteRtLmNpuPlacement: LiteRtLmNpuPlacementReport(
        compatibility: LiteRtLmNpuCompatibility.compatible,
        engine: LiteRtLmNpuEnginePlacement.admitted,
        turn: LiteRtLmNpuTurnPlacement.participated,
      ),
    );

    expect(
      report.toString(),
      contains(
        'liteRtLmNpuPlacement: LiteRtLmNpuPlacementReport('
        'compatibility: compatible, engine: admitted, turn: participated)',
      ),
    );
  });
}
