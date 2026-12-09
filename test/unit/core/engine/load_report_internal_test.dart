import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/core/engine/load_report_internal.dart';
import 'package:test/test.dart';

void main() {
  test('clearing a turn retains load settings and NPU admission', () {
    const adjustment = LlamaLoadAdjustment(
      kind: LlamaLoadAdjustmentKind.devicePlacementUnverified,
      message: 'Awaiting placement evidence.',
    );
    const report = LlamaLoadReport(
      runtime: LlamaRuntime.liteRtLm,
      requestedDevice: ComputeDevice.npu,
      device: ComputeDevice.npu,
      backendName: 'LiteRT-LM npu',
      gpuLayers: 8,
      contextSize: 1024,
      threads: 2,
      threadsBatch: 4,
      isProvisional: true,
      adjustments: [adjustment],
      liteRtLmNpuPlacement: LiteRtLmNpuPlacementReport(
        compatibility: LiteRtLmNpuCompatibility.compatible,
        engine: LiteRtLmNpuEnginePlacement.admitted,
        turn: LiteRtLmNpuTurnPlacement.participated,
        turnId: 6,
        resolvedSettings: LiteRtLmNpuResolvedSettings.unavailable(),
      ),
    );

    final cleared = withoutNpuTurnPlacement(report);
    expect(cleared.adjustments, same(report.adjustments));
    expect(
      cleared.toString(),
      report.toString().replaceFirst(
        'turn: participated, turnId: 6',
        'turn: none',
      ),
    );
    expect(cleared.liteRtLmNpuPlacement!.turnId, isNull);
    expect(
      cleared.liteRtLmNpuPlacement!.resolvedSettings,
      same(report.liteRtLmNpuPlacement!.resolvedSettings),
    );
  });
}
