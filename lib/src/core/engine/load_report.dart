import '../models/config/compute_device.dart';
import 'engine_observer.dart';
import 'litert_lm_npu_placement_report.dart';

/// The kind of adjustment made while loading a model.
///
/// Later versions may add kinds.
enum LlamaLoadAdjustmentKind {
  /// Automatic selection followed a platform policy to use the CPU.
  platformDefaultCpu,

  /// The requested GPU backend was missing or unusable.
  gpuBackendUnavailable,

  /// A device guard refused GPU offload.
  gpuDeviceRefused,

  /// A device guard excluded a GPU while retaining another device.
  gpuDeviceExcluded,

  /// GPU memory fitting reduced the requested configuration.
  gpuMemoryFit,

  /// The GPU engine failed to initialize and the CPU retry succeeded.
  gpuEngineFallback,

  /// The runtime does not confirm placement on the selected accelerator.
  devicePlacementUnverified,

  /// The bundle lacks NPU executor metadata, so unset options use runtime
  /// defaults, including any cache updates forced by the ring-buffer layout.
  npuMetadataMissing,
}

/// A typed adjustment and its human-readable explanation.
final class LlamaLoadAdjustment {
  /// Creates an adjustment for a model load.
  const LlamaLoadAdjustment({required this.kind, required this.message});

  /// Reason category suitable for programmatic checks.
  final LlamaLoadAdjustmentKind kind;

  /// Human-readable details. Match on [kind] when branching in code.
  final String message;

  @override
  String toString() => '${kind.name}: $message';
}

/// The configuration selected for a loaded model and its current context.
final class LlamaLoadReport {
  /// Creates a snapshot. Supply an immutable list of [adjustments].
  const LlamaLoadReport({
    required this.runtime,
    required this.requestedDevice,
    required this.device,
    required this.backendName,
    required this.gpuLayers,
    required this.contextSize,
    required this.threads,
    required this.threadsBatch,
    this.isProvisional = false,
    this.liteRtLmNpuPlacement,
    this.adjustments = const [],
  }) : assert(device != ComputeDevice.auto);

  /// The runtime, or null for a custom backend without a runtime identity.
  final LlamaRuntime? runtime;

  /// The device requested by the caller at model load.
  final ComputeDevice requestedDevice;

  /// The device the runtime was asked to use after backend selection.
  ///
  /// This is never [ComputeDevice.auto]. Use [liteRtLmNpuPlacement] for
  /// LiteRT-LM NPU engine and turn evidence.
  final ComputeDevice device;

  /// The selected backend's display name.
  final String backendName;

  /// The resolved GPU layer setting, or the runtime's equivalent setting.
  final int gpuLayers;

  /// The context size in tokens, or null when unavailable.
  ///
  /// A llama.cpp context partitioned by sequence (`ModelParams.kvUnified:
  /// false` with `ModelParams.maxParallelSequences` above 1) reports the
  /// per-sequence capacity, not the total KV cache size.
  final int? contextSize;

  /// The applied generation thread count, or null when the runtime chose it
  /// or the setting was not applied.
  final int? threads;

  /// The applied batch thread count, or null when the runtime chose it or
  /// the setting was not applied.
  final int? threadsBatch;

  /// Whether the selected configuration is awaiting engine initialization.
  final bool isProvisional;

  /// LiteRT-LM placement for an NPU request, including the latest turn.
  /// Null for other devices and runtimes. Use
  /// `generationLiteRtLmNpuPlacement` to look up one completed generation,
  /// including when another request starts before this report is read.
  final LiteRtLmNpuPlacementReport? liteRtLmNpuPlacement;

  /// Adjustments and placement caveats recorded for this load.
  final List<LlamaLoadAdjustment> adjustments;

  @override
  String toString() =>
      'LlamaLoadReport(runtime: ${runtime?.name}, '
      'requestedDevice: ${requestedDevice.name}, device: ${device.name}, '
      'backendName: $backendName, gpuLayers: $gpuLayers, '
      'contextSize: $contextSize, threads: $threads, '
      'threadsBatch: $threadsBatch, isProvisional: $isProvisional, '
      'liteRtLmNpuPlacement: $liteRtLmNpuPlacement, adjustments: $adjustments)';
}
