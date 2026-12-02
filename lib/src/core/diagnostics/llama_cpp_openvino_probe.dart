import '../engine/llama_cpp_openvino_report.dart';
import 'llama_cpp_openvino_probe_stub.dart'
    if (dart.library.io) '../../backends/llama_cpp/llama_cpp_openvino_resolver.dart'
    as platform;

/// Checks whether experimental llama.cpp OpenVINO NPU is available on Linux x64.
///
/// By default checks the sidecar beside the loaded native core. [sidecarDir]
/// can point to an alternate trusted sidecar for diagnostics. [cacheDir], if
/// supplied, must be an existing absolute directory and match any nonempty
/// `GGML_OPENVINO_CACHE_DIR`.
///
/// This checks prerequisites without loading model weights or registering the
/// device for default selection. Other platforms return
/// [LlamaCppOpenVinoStatus.unsupportedPlatform].
Future<LlamaCppOpenVinoReport> probeLlamaCppOpenVino({
  String? sidecarDir,
  String? cacheDir,
}) => platform.probeLlamaCppOpenVinoPlatform(
  sidecarDir: sidecarDir,
  cacheDir: cacheDir,
);
