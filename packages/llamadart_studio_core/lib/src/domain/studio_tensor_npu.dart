import 'package:llamadart/llamadart.dart';

import 'curated_model_catalog.dart';
import 'studio_model_descriptor.dart';
import 'studio_settings.dart';

/// Eligibility for Studio's packaged Android Tensor G6 dispatch kit.
class StudioTensorNpu {
  /// The Android app verified the installed dispatch and vendor libraries.
  const StudioTensorNpu.available(String directory)
    : dispatchDirectory = directory,
      unavailableReason = null;

  /// The host cannot supply the packaged Tensor G6 dispatch kit.
  const StudioTensorNpu.unavailable([
    String reason =
        'NPU requires an Android arm64 Tensor G6 device and the Gemma LiteRT-LM bundle.',
  ]) : unavailableReason = reason,
       dispatchDirectory = null;

  /// App-installed directory to pass to the runtime for an eligible load.
  final String? dispatchDirectory;

  /// Host-side reason the NPU kit is unavailable.
  final String? unavailableReason;

  /// Whether [descriptor] is the dedicated compiled catalog bundle.
  static bool isTensorModel(StudioModelDescriptor? descriptor) =>
      descriptor?.id == CuratedModelCatalog.tensorG6Gemma.id;

  /// Whether a non-catalog descriptor uses the dedicated bundle's filename.
  static bool isUnpinnedTensorModel(StudioModelDescriptor descriptor) =>
      !isTensorModel(descriptor) &&
      descriptor.filename.toLowerCase() ==
          CuratedModelCatalog.tensorG6Gemma.filename.toLowerCase();

  /// Whether the host and selected model can offer the NPU compute option.
  String? reasonForModel(StudioModelDescriptor? descriptor) =>
      unavailableReason ??
      (isTensorModel(descriptor)
          ? null
          : 'NPU requires the verified Tensor G6 Gemma LiteRT-LM bundle.');

  /// Restricts Studio to the qualified text-chat controls for the NPU plan.
  static LlamaEngineCapabilities textChatCapabilities(
    LlamaEngineCapabilities runtime,
  ) => LlamaEngineCapabilities(
    isSupported: runtime.isSupported,
    unsupportedReason: runtime.unsupportedReason,
    backendName: runtime.backendName,
    runtime: runtime.runtime,
    supportsMultiTurnChat: runtime.supportsMultiTurnChat,
    supportsStreamBatching: runtime.supportsStreamBatching,
  );

  /// Builds NPU parameters only for the verified Tensor G6 bundle.
  LiteRtLmModelParams? modelParams({
    required StudioModelDescriptor descriptor,
    required StudioSettings settings,
    required bool isWeb,
    String? verifiedPrimarySha256,
  }) {
    final tensorModel = isTensorModel(descriptor);
    if (!tensorModel && settings.computeDevice != ComputeDevice.npu) {
      if (isUnpinnedTensorModel(descriptor)) {
        throw LlamaUnsupportedException(
          'Load the Tensor G6 bundle through its verified Model Hub entry.',
        );
      }
      return null;
    }
    final reason = isWeb
        ? 'NPU requires an Android arm64 Tensor G6 device.'
        : reasonForModel(descriptor);
    if (reason != null) throw LlamaUnsupportedException(reason);
    if (verifiedPrimarySha256 != CuratedModelCatalog.tensorG6Gemma.sha256) {
      throw LlamaUnsupportedException(
        'NPU requires the verified Tensor G6 Gemma LiteRT-LM bundle. '
        'Download it from Model Hub or verify the local copy.',
      );
    }
    final maxContextSize = CuratedModelCatalog.tensorG6Gemma.preset.contextSize;
    return LiteRtLmModelParams(
      contextSize: settings.contextSize <= 0
          ? maxContextSize
          : settings.contextSize.clamp(1, maxContextSize),
      device: ComputeDevice.npu,
      dispatchLibDir: dispatchDirectory,
    );
  }
}
