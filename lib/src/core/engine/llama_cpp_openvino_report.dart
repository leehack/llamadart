/// Outcome of checking or opening the experimental llama.cpp OpenVINO device.
enum LlamaCppOpenVinoStatus {
  /// The requested device is available.
  available,

  /// The operating system or ABI is unsupported.
  unsupportedPlatform,

  /// The loaded llama.cpp runtime is incompatible or lacks required APIs.
  runtimeUnsupported,

  /// The OpenVINO sidecar or a required file is missing.
  sidecarMissing,

  /// The sidecar or a dependency could not be loaded.
  sidecarLoadFailed,

  /// The native core, shim, ggml or Intel runtime versions do not match.
  versionMismatch,

  /// A nonempty OpenVINO environment setting violates the runtime policy.
  invalidSetting,

  /// The requested OpenVINO device kind is unsupported.
  unsupportedDevice,

  /// OpenVINO did not find the requested device.
  noDevice,

  /// The driver, firmware or Level Zero loader is missing or unavailable.
  missingDriver,

  /// The process has insufficient permissions for the NPU device.
  deviceAccessDenied,

  /// The NPU driver version is incompatible.
  driverVersionMismatch,

  /// Another OpenVINO device has already been opened in this process.
  deviceConflict,

  /// The request is invalid or the runtime could not complete it.
  probeFailed,

  /// The process does not satisfy the runtime's loader policy.
  unsafeProcessPolicy,

  /// The native probe reported a crash.
  probeCrashed,

  /// The sidecar would bind to a foreign runtime or plugin layout.
  foreignRuntime,
}

/// Model-free admission and device diagnostics for llama.cpp OpenVINO.
final class LlamaCppOpenVinoReport {
  /// Creates an immutable report for the observed [status].
  const LlamaCppOpenVinoReport({
    required this.status,
    this.deviceDescription,
    this.openvinoVersion,
    int? npuDriverVersion,
    this.detail,
    this.unsupportedReason,
  }) : npuDriverVersion = npuDriverVersion == 0 ? null : npuDriverVersion;

  /// The outcome of the request.
  final LlamaCppOpenVinoStatus status;

  /// Whether the requested device was available when checked.
  bool get isAvailable => status == LlamaCppOpenVinoStatus.available;

  /// The device name reported by OpenVINO, when available.
  final String? deviceDescription;

  /// The OpenVINO runtime version, when available.
  final String? openvinoVersion;

  /// The Intel NPU driver version, if reported.
  final int? npuDriverVersion;

  /// A safe diagnostic value supplied by the runtime, when available.
  final String? detail;

  /// How to resolve a failed check, when available.
  final String? unsupportedReason;
}

/// Platform requirement shared by native and browser probes.
const llamaCppOpenVinoPlatformRequirement =
    'Experimental llama.cpp OpenVINO NPU requires Linux x64 (linux_x64).';

/// Diagnostic for the unpublished Windows sidecar.
const llamaCppOpenVinoWindowsDeferredReason =
    'The llama.cpp OpenVINO sidecar is unpublished on Windows. Windows DLL '
    'search policy and qualification are tracked in llamadart #2554.';
