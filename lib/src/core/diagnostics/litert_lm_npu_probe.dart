import '../engine/litert_lm_npu_dispatch_report.dart';
import 'litert_lm_npu_probe_stub.dart'
    if (dart.library.io) '../../backends/litert_lm/litert_lm_npu_dispatch_resolver.dart'
    as platform;

/// Checks LiteRT-LM NPU dispatch before downloading or loading a model.
///
/// On Android arm64 this opens the installed LiteRT-LM runtime and inspects
/// its placement ABI and extracted dispatch directory. It also checks the
/// Android API level and build ID for the Google Tensor dispatcher. Pass
/// [dispatchLibDir] to check an explicit directory instead. No engine or model
/// is created.
/// Other platforms return [LiteRtLmNpuDispatchStatus.unsupportedPlatform].
///
/// A positive result establishes the presence of a dispatcher and placement
/// ABI 1. Check the engine's NPU placement report for compatibility, admission
/// and participation on the actual model and device.
Future<LiteRtLmNpuDispatchReport> probeLiteRtLmNpuDispatch({
  String? dispatchLibDir,
}) => platform.probeLiteRtLmNpuDispatchPlatform(dispatchLibDir);
