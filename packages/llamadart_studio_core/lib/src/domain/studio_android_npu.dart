import 'package:llamadart/llamadart.dart';

import 'curated_model_catalog.dart';
import 'studio_model_descriptor.dart';
import 'studio_settings.dart';

/// Eligibility for Studio's packaged Android NPU runtimes.
class StudioAndroidNpu {
  static const _defaultUnavailableReason =
      'NPU requires an Android arm64 Tensor G6 or MediaTek MT6989 device '
      'and its verified LiteRT-LM bundle.';

  /// Why Studio hides tools and reasoning for the MediaTek NPU model.
  static const String textChatOnlyReason =
      'This NPU model runs text chat only. '
      'Choose a compatible CPU or GPU model to use tools and reasoning.';

  /// Explains which chat features are available on the Tensor G6 NPU model.
  static const String tensorChatLimitationsReason =
      'This model cannot cap reasoning separately. '
      'Reasoning counts toward Max Completion Tokens. '
      'JSON Schema requires a compatible CPU or GPU model.';

  /// The Android app and LiteRT-LM verified the same installed dispatch kit.
  const StudioAndroidNpu.available(
    String directory, {
    this.vendor = LiteRtLmNpuVendor.googleTensor,
    this.noticeVendor,
    this.hexagon = const StudioHexagonNpu.unavailable(),
  }) : dispatchDirectory = directory,
       unavailableReason = null;

  /// The host cannot run Studio's LiteRT-LM NPU models.
  const StudioAndroidNpu.unavailable([
    String reason = _defaultUnavailableReason,
    this.noticeVendor,
    this.hexagon = const StudioHexagonNpu.unavailable(),
  ]) : unavailableReason = reason,
       dispatchDirectory = null,
       vendor = null;

  /// Records Hexagon eligibility on a host without LiteRT-LM NPU support.
  const StudioAndroidNpu.hexagon(
    this.hexagon, {
    String? liteRtUnavailableReason,
    this.noticeVendor,
  }) : unavailableReason = liteRtUnavailableReason ?? _defaultUnavailableReason,
       dispatchDirectory = null,
       vendor = null;

  /// Vendor whose installed library LiteRT-LM discovered.
  final LiteRtLmNpuVendor? vendor;

  /// Vendor whose installed kit supplies attribution, even when NPU is off.
  final LiteRtLmNpuVendor? noticeVendor;

  /// Directory that LiteRT-LM discovered for the verified dispatcher.
  final String? dispatchDirectory;

  /// Host-side reason the LiteRT-LM NPU kit is unavailable.
  final String? unavailableReason;

  /// Eligibility for llama.cpp's Qualcomm Hexagon backend.
  final StudioHexagonNpu hexagon;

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

  /// Whether Studio supports automatic tool calls for this LiteRT-LM NPU model.
  static bool supportsTools(StudioModelDescriptor? descriptor) =>
      isTensorModel(descriptor);

  /// Explains the chat limitations of the selected LiteRT-LM NPU model.
  static String chatLimitationsReason(StudioModelDescriptor? descriptor) =>
      supportsTools(descriptor)
      ? tensorChatLimitationsReason
      : textChatOnlyReason;

  /// Whether a non-catalog descriptor uses the Tensor bundle's filename.
  static bool isUnpinnedTensorModel(StudioModelDescriptor descriptor) =>
      !isTensorModel(descriptor) &&
      descriptor.filename.toLowerCase() ==
          CuratedModelCatalog.tensorG6Gemma.filename.toLowerCase();

  /// Whether the selected model can offer the NPU compute option.
  String? reasonForModel(StudioModelDescriptor? descriptor) {
    if (descriptor?.format == ModelFormat.gguf) {
      if (hexagon.isAvailable) return null;
      if (vendor == null) return hexagon.unavailableReason ?? unavailableReason;
    }
    if (descriptor == null && hexagon.isAvailable && vendor == null) {
      return 'Select a GGUF model to run on Hexagon NPU.';
    }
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

  /// Restricts runtime chat capabilities to those Studio enables for the bundle.
  static LlamaEngineCapabilities chatCapabilities(
    StudioModelDescriptor descriptor,
    LlamaEngineCapabilities runtime,
  ) => LlamaEngineCapabilities(
    isSupported: runtime.isSupported,
    unsupportedReason: runtime.unsupportedReason,
    backendName: runtime.backendName,
    runtime: runtime.runtime,
    supportsMultiTurnChat: runtime.supportsMultiTurnChat,
    supportsToolCalling:
        supportsTools(descriptor) && runtime.supportsToolCalling,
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
    if (descriptor.format != ModelFormat.liteRtLm) return null;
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

  /// Builds GGUF parameters for an explicit request to use verified Hexagon assets.
  LlamaCppModelParams? hexagonModelParams({
    required StudioModelDescriptor descriptor,
    required StudioSettings settings,
    required bool isWeb,
  }) {
    if (descriptor.format != ModelFormat.gguf ||
        settings.computeDevice != ComputeDevice.npu) {
      return null;
    }
    final reason = isWeb
        ? 'NPU requires an Android arm64 device.'
        : reasonForModel(descriptor);
    if (reason != null) throw LlamaUnsupportedException(reason);
    final assetsDir = hexagon.assetsDir;
    if (assetsDir == null || assetsDir.trim().isEmpty) {
      throw LlamaUnsupportedException(
        'Hexagon NPU requires extracted HTP assets.',
      );
    }
    final params =
        settings
                .copyWith(
                  preferredBackend: GpuBackend.auto,
                  gpuLayers: settings.gpuLayers <= 0
                      ? ModelParams.maxGpuLayers
                      : settings.gpuLayers,
                  moeCacheBytes: 0,
                )
                .toModelParams(format: ModelFormat.gguf, isWeb: false)
            as LlamaCppModelParams;
    return params.copyWith(hexagonAssetsDir: assetsDir);
  }
}

/// The verified Android llama.cpp Hexagon assets and device, when available.
class StudioHexagonNpu {
  /// The host verified the extracted assets and Hexagon runtime.
  const StudioHexagonNpu.available(
    String this.assetsDir, {
    this.deviceName,
    this.hasNotices = false,
  }) : unavailableReason = null;

  /// The host could not verify Hexagon execution.
  const StudioHexagonNpu.unavailable([
    String reason =
        'Hexagon NPU requires an Android arm64 Qualcomm Snapdragon device '
        'with Hexagon HTP support.',
    this.hasNotices = false,
  ]) : unavailableReason = reason,
       assetsDir = null,
       deviceName = null;

  /// Directory containing the verified, extracted Hexagon assets.
  final String? assetsDir;

  /// Device reported by llama.cpp, such as `HTP0`.
  final String? deviceName;

  /// Whether the installed Hexagon assets supply attribution notices.
  final bool hasNotices;

  /// Path-free reason the host could not verify Hexagon execution.
  final String? unavailableReason;

  /// Whether Studio can request Hexagon for a GGUF load.
  bool get isAvailable =>
      unavailableReason == null && (assetsDir?.trim().isNotEmpty ?? false);
}
