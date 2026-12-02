import 'package:llamadart/llamadart.dart';

import 'curated_model_catalog.dart';
import 'studio_model_descriptor.dart';
import 'studio_settings.dart';

/// Eligibility for Studio's packaged Android NPU dispatch kits.
class StudioAndroidNpu {
  /// The Android app and LiteRT-LM verified the same installed dispatch kit.
  const StudioAndroidNpu.available(
    String directory, {
    this.vendor = LiteRtLmNpuVendor.googleTensor,
    this.noticeVendor,
  }) : dispatchDirectory = directory,
       unavailableReason = null;

  /// The host cannot run Studio's supported Android NPU models.
  const StudioAndroidNpu.unavailable([
    String reason =
        'NPU requires an Android arm64 Tensor G6 or MediaTek MT6989 device '
        'and its verified LiteRT-LM bundle.',
    this.noticeVendor,
  ]) : unavailableReason = reason,
       dispatchDirectory = null,
       vendor = null;

  /// Vendor whose installed library LiteRT-LM discovered.
  final LiteRtLmNpuVendor? vendor;

  /// Vendor whose installed kit supplies attribution, even when NPU is off.
  final LiteRtLmNpuVendor? noticeVendor;

  /// Directory that LiteRT-LM discovered for the verified dispatcher.
  final String? dispatchDirectory;

  /// Host-side reason the NPU kit is unavailable.
  final String? unavailableReason;

  /// Publisher filename for Studio's local-only MediaTek model.
  static const mediaTekFilename = 'Gemma3-1B-IT_q4_ekv1280_mt6989.litertlm';

  /// Stable ID for the copy of the MediaTek model in Studio's private storage.
  static const mediaTekModelId = 'gemma-3-1b-litertlm-mt6989';

  /// Expected byte count of the publisher's compiled MediaTek model.
  static const mediaTekModelBytes = 1032830976;

  /// Expected SHA-256 of the publisher's compiled MediaTek model.
  static const mediaTekModelSha256 =
      '10b10bb55851448c54840d3730650f6242245828a904d0baa2255ec5c0e8ff89';

  /// Describes the MediaTek model after it is imported into private storage.
  static StudioModelDescriptor mediaTekModel(String privatePath) =>
      StudioModelDescriptor(
        id: mediaTekModelId,
        name: 'Gemma 3 1B for MediaTek MT6989',
        description: 'Locally imported LiteRT-LM model for MediaTek MT6989.',
        category: StudioModelCategory.chat,
        filename: mediaTekFilename,
        sourceUri: privatePath,
        sha256: mediaTekModelSha256,
        sizeBytes: mediaTekModelBytes,
        availability: StudioModelAvailability.nativeOnly,
        preset: const StudioModelTuningPreset(
          temperature: 0,
          contextSize: 1280,
          maxTokens: 32,
        ),
      );

  /// Whether [filename] names the local-only MediaTek bundle.
  static bool isMediaTekFilename(String filename) =>
      filename.toLowerCase() == mediaTekFilename.toLowerCase();

  /// Whether [descriptor] is the dedicated compiled Tensor catalog bundle.
  static bool isTensorModel(StudioModelDescriptor? descriptor) =>
      descriptor?.id == CuratedModelCatalog.tensorG6Gemma.id;

  /// Whether [descriptor] identifies the local-only MediaTek bundle.
  static bool isMediaTekModel(StudioModelDescriptor? descriptor) =>
      descriptor?.id == mediaTekModelId;

  /// Whether [descriptor] requires Studio's verified Android NPU plan.
  static bool isNpuModel(StudioModelDescriptor? descriptor) =>
      isTensorModel(descriptor) || isMediaTekModel(descriptor);

  /// Whether a non-catalog descriptor uses the Tensor bundle's filename.
  static bool isUnpinnedTensorModel(StudioModelDescriptor descriptor) =>
      !isTensorModel(descriptor) &&
      descriptor.filename.toLowerCase() ==
          CuratedModelCatalog.tensorG6Gemma.filename.toLowerCase();

  /// Whether the selected model can offer the NPU compute option.
  String? reasonForModel(StudioModelDescriptor? descriptor) {
    if (unavailableReason != null) return unavailableReason;
    return switch (vendor) {
      LiteRtLmNpuVendor.googleTensor =>
        isTensorModel(descriptor)
            ? null
            : 'NPU requires the verified Tensor G6 Gemma LiteRT-LM bundle.',
      LiteRtLmNpuVendor.mediaTek =>
        isMediaTekModel(descriptor)
            ? null
            : 'NPU requires the verified local Gemma 3 1B model for MediaTek MT6989.',
      _ => 'Studio cannot run NPU models on this host.',
    };
  }

  /// Restricts Studio to the text-chat controls for the NPU plan.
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

  /// Builds NPU parameters only for a verified, vendor-matched model.
  LiteRtLmModelParams? modelParams({
    required StudioModelDescriptor descriptor,
    required StudioSettings settings,
    required bool isWeb,
    String? verifiedPrimarySha256,
  }) {
    if (isUnpinnedTensorModel(descriptor)) {
      throw LlamaUnsupportedException(
        'Load the Tensor G6 bundle through its verified Model Hub entry.',
      );
    }
    final mediaTek = isMediaTekModel(descriptor);
    if (!mediaTek && isMediaTekFilename(descriptor.filename)) {
      throw LlamaUnsupportedException(
        'Import the MediaTek MT6989 model from a verified local file.',
      );
    }
    if (!isNpuModel(descriptor) &&
        settings.computeDevice != ComputeDevice.npu) {
      return null;
    }
    final reason = isWeb
        ? 'NPU requires an Android arm64 device.'
        : reasonForModel(descriptor);
    if (reason != null) throw LlamaUnsupportedException(reason);
    final pinned = mediaTek
        ? mediaTekModel(descriptor.sourceUri)
        : CuratedModelCatalog.tensorG6Gemma;
    if (verifiedPrimarySha256 != pinned.sha256) {
      throw LlamaUnsupportedException(
        mediaTek
            ? 'The local MediaTek MT6989 model must match the publisher SHA-256.'
            : 'NPU requires the verified Tensor G6 Gemma LiteRT-LM bundle. '
                  'Download it from Model Hub or verify the local copy.',
      );
    }
    final maxContextSize = pinned.preset.contextSize;
    return LiteRtLmModelParams(
      contextSize: settings.contextSize <= 0
          ? maxContextSize
          : settings.contextSize.clamp(1, maxContextSize),
      device: ComputeDevice.npu,
    );
  }
}
