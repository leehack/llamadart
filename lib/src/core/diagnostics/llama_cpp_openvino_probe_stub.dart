import '../engine/llama_cpp_openvino_report.dart';

/// Reports the platform requirement without loading a native runtime.
Future<LlamaCppOpenVinoReport> probeLlamaCppOpenVinoPlatform({
  String? sidecarDir,
  String? cacheDir,
}) async => const LlamaCppOpenVinoReport(
  status: LlamaCppOpenVinoStatus.unsupportedPlatform,
  unsupportedReason: llamaCppOpenVinoPlatformRequirement,
);
