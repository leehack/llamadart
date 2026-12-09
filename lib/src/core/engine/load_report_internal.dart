import 'litert_lm_npu_placement_report.dart';
import 'load_report.dart';

/// Retains load and admission details when no turn reached native generation.
LlamaLoadReport withoutNpuTurnPlacement(LlamaLoadReport report) {
  final placement = report.liteRtLmNpuPlacement;
  if (placement == null) return report;
  return LlamaLoadReport(
    runtime: report.runtime,
    requestedDevice: report.requestedDevice,
    device: report.device,
    backendName: report.backendName,
    gpuLayers: report.gpuLayers,
    contextSize: report.contextSize,
    threads: report.threads,
    threadsBatch: report.threadsBatch,
    isProvisional: report.isProvisional,
    liteRtLmNpuPlacement: LiteRtLmNpuPlacementReport(
      compatibility: placement.compatibility,
      engine: placement.engine,
      resolvedSettings: placement.resolvedSettings,
    ),
    adjustments: report.adjustments,
  );
}
