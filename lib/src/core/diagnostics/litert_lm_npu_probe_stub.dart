import '../engine/litert_lm_npu_dispatch_report.dart';

/// Reports the native NPU platform requirement without loading a runtime.
Future<LiteRtLmNpuDispatchReport> probeLiteRtLmNpuDispatchPlatform(
  String? dispatchLibDir,
) async => LiteRtLmNpuDispatchReport(
  status: LiteRtLmNpuDispatchStatus.unsupportedPlatform,
  unsupportedReason: liteRtLmNpuDispatchPlatformRequirement,
);
