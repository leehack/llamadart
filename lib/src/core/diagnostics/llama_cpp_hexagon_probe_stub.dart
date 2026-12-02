import '../engine/llama_cpp_hexagon_report.dart';

/// Reports the native Hexagon platform requirement without loading a runtime.
Future<LlamaCppHexagonReport> probeLlamaCppHexagonPlatform({
  String? hexagonAssetsDir,
  String? manifestPath,
}) async => LlamaCppHexagonReport(
  status: LlamaCppHexagonStatus.unsupportedPlatform,
  unsupportedReason: llamaCppHexagonPlatformRequirement,
);
