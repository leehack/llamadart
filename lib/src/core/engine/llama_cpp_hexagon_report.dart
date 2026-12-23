/// Result of inspecting llama.cpp Hexagon NPU prerequisites and session init.
enum LlamaCppHexagonStatus {
  /// FastRPC, `libggml-hexagon.so`, verified skeletons, and `HTP0` session
  /// initialization succeeded.
  available,

  /// The probe requires Android arm64 (`android_arm64`).
  unsupportedPlatform,

  /// `libllamadart.so` could not be opened, failed admission, or lacks
  /// required exception-barrier or exit-teardown symbols, or a host library
  /// path could not be resolved to an extracted file for digest verification.
  runtimeUnsupported,

  /// `libggml-hexagon.so` is absent beside the extracted `libllamadart.so`.
  missingHostModule,

  /// `libcdsprpc.so` could not be opened on this device or manifest config.
  missingFastRpc,

  /// [ModelParams.hexagonAssetsDir] was omitted, unreadable, or lacks
  /// `hexagon-assets.json` or any `libggml-htp-v*.so` skeleton.
  missingSkeletonAssets,

  /// `hexagon-assets.json` is malformed or disagrees with the loaded
  /// `llama_dart_build_identity()` or extracted host library SHA-256 digests.
  manifestMismatch,

  /// A skeleton file hash mismatched, an unlisted file was found, or a
  /// symlink was present inside [ModelParams.hexagonAssetsDir].
  invalidSkeletonHash,

  /// Hexagon is already registered with a different skeleton directory or
  /// llamadart cannot verify the registered directory. Restart the app to
  /// initialize Hexagon with the requested directory.
  reinitializationRequired,

  /// `HTP0` registration or `llama_dart_ggml_backend_dev_init` failed.
  sessionFailed,
}

/// Model-free result of `probeLlamaCppHexagon`.
final class LlamaCppHexagonReport {
  /// Creates an immutable Hexagon NPU probe result.
  LlamaCppHexagonReport({
    required this.status,
    this.deviceName,
    List<String> verifiedSkeletons = const [],
    this.hasFastRpc,
    this.hasHostModule,
    this.unsupportedReason,
  }) : verifiedSkeletons = List.unmodifiable(verifiedSkeletons);

  /// Outcome of the Hexagon probe.
  final LlamaCppHexagonStatus status;

  /// Discovered ggml device name (`HTP0`) when [isAvailable] is `true`.
  final String? deviceName;

  /// Unmodifiable sorted list of verified skeleton basenames.
  final List<String> verifiedSkeletons;

  /// Whether `libcdsprpc.so` opened cleanly, or `null` if not reached.
  final bool? hasFastRpc;

  /// Whether `libggml-hexagon.so` was found, or `null` if its presence is unknown.
  final bool? hasHostModule;

  /// Path-free actionable reason when unavailable, or `null` when available.
  final String? unsupportedReason;

  /// Whether the Hexagon backend initialized an `HTP0` session cleanly.
  bool get isAvailable => status == LlamaCppHexagonStatus.available;
}

/// Shared platform requirement used by the native Hexagon probe and Web stub.
const llamaCppHexagonPlatformRequirement =
    'llama.cpp Hexagon NPU requires Android arm64 (android_arm64).';
