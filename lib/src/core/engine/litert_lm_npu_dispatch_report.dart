/// Result of inspecting the LiteRT-LM runtime and vendor dispatch directory.
enum LiteRtLmNpuDispatchStatus {
  /// Placement ABI 1 and one readable dispatcher are available.
  available,

  /// The runtime was loaded from an APK or the override points inside one.
  extractionDisabled,

  /// The directory contains no usable vendor dispatcher.
  missingDispatcher,

  /// LiteRT could select the wrong dispatcher from multiple matches.
  multipleDispatchers,

  /// The runtime could not be opened or its placement ABI is unsupported.
  runtimeUnsupported,

  /// The probe requires a Dart process with the Android arm64 ABI.
  unsupportedPlatform,

  /// The extracted directory could not be identified or inspected.
  unresolvableDirectory,

  /// Google Tensor dispatch requires API 36 or later and a non-BP2A build.
  unsupportedTensorFirmware,
}

/// Vendor inferred from the name of the discovered dispatch library.
enum LiteRtLmNpuVendor {
  /// Google Tensor.
  googleTensor,

  /// Qualcomm.
  qualcomm,

  /// MediaTek.
  mediaTek,

  /// Samsung.
  samsung,

  /// An unrecognized dispatch library name.
  unknown,
}

/// Model-free result of `probeLiteRtLmNpuDispatch`.
///
/// Availability establishes placement ABI 1 and a discoverable dispatcher.
/// The Google Tensor dispatcher also checks the Android firmware requirement.
/// Model and SoC compatibility, engine admission, and turn participation are
/// measured separately by the engine's LiteRT-LM NPU placement report.
final class LiteRtLmNpuDispatchReport {
  /// Creates an immutable probe result.
  LiteRtLmNpuDispatchReport({
    required this.status,
    this.vendor,
    List<String> discoveredLibraries = const [],
    this.dispatchLibDir,
    this.hasPlacementAbi,
    this.hasResolvedSettingsAbi,
    this.unsupportedReason,
  }) : discoveredLibraries = List.unmodifiable(discoveredLibraries);

  /// Outcome of the probe.
  final LiteRtLmNpuDispatchStatus status;

  /// Inferred vendor when a single dispatcher is available or its firmware
  /// is unsupported.
  final LiteRtLmNpuVendor? vendor;

  /// Sorted library basenames found in the dispatch directory.
  final List<String> discoveredLibraries;

  /// Dispatch directory when available. This path can contain private data.
  final String? dispatchLibDir;

  /// Whether the inspected runtime has placement ABI 1, or null if uninspected.
  final bool? hasPlacementAbi;

  /// Whether the inspected runtime supports both placement ABI 1 and optional
  /// resolved-settings ABI 1.
  ///
  /// Null when the runtime could not be inspected.
  final bool? hasResolvedSettingsAbi;

  /// Path-free actionable refusal, or null when available.
  final String? unsupportedReason;

  /// Whether the probe found placement ABI 1 and one readable dispatcher.
  bool get isAvailable => status == LiteRtLmNpuDispatchStatus.available;
}

/// Shared platform requirement used by the native probe and its web stub.
const liteRtLmNpuDispatchPlatformRequirement =
    'LiteRT-LM NPU dispatch requires Android arm64 (android_arm64).';
