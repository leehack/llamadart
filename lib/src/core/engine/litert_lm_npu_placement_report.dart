/// Compatibility of the native LiteRT dispatch library, model and environment.
enum LiteRtLmNpuCompatibility {
  /// The required NPU runtime or dispatch library was unavailable.
  unavailable,

  /// The runtime found a compatible setup for the primary model.
  compatible,

  /// The dispatch library did not speak the required LiteRT protocol.
  unsupportedProtocol,

  /// The model or environment was incompatible with NPU placement.
  incompatible,

  /// The runtime did not establish compatibility.
  unknown,
}

/// Placement observed during compilation of the primary text model.
enum LiteRtLmNpuEnginePlacement {
  /// Compilation has not established placement.
  unknown,

  /// The compiled primary model admitted at least one NPU partition.
  admitted,

  /// The primary model resolved to a placement other than NPU.
  resolvedElsewhere,
}

/// Execution evidence for one LiteRT-LM conversation send.
enum LiteRtLmNpuTurnPlacement {
  /// There is no turn yet, or the runtime provided no execution evidence.
  none,

  /// At least one NPU invocation was observed in a successful primary-model send.
  participated,

  /// The runtime observed execution of a CPU-only plan.
  cpuFallback,

  /// The turn is still awaiting a terminal observation.
  pending,

  /// The turn failed or was cancelled.
  aborted,

  /// The runtime could no longer read the turn's observation.
  released,
}

/// Executor options reported by LiteRT-LM's specialized NPU path.
enum LiteRtLmNpuExecutorOption {
  /// Use NEON for greedy sampling.
  neonGreedySampling,

  /// Use handwritten masking.
  handwrittenMasking,

  /// Use handwritten KV cache updates.
  handwrittenCacheUpdate,

  /// Use handwritten per-layer embeddings.
  handwrittenPerLayerEmbeddings,

  /// Enable non-greedy sampling on the NPU path.
  nonGreedySampling,
}

/// LiteRT-LM NPU executor configuration observed during preflight.
///
/// Use the placement report's admission and turn observations to assess
/// hardware placement.
final class LiteRtLmNpuResolvedSettings {
  /// Creates an available snapshot, copying each option collection.
  LiteRtLmNpuResolvedSettings({
    required this.genericPluginPath,
    required this.hasExecutorMetadata,
    required this.hasNpuMetadata,
    required this.usesRingbuffer,
    required this.ringbufferForcedCacheUpdate,
    required Map<LiteRtLmNpuExecutorOption, bool> metadataOptions,
    required Map<LiteRtLmNpuExecutorOption, bool> explicitOverrides,
    required Set<LiteRtLmNpuExecutorOption> resolvedOptions,
  }) : available = true,
       metadataOptions = Map.unmodifiable(metadataOptions),
       explicitOverrides = Map.unmodifiable(explicitOverrides),
       resolvedOptions = Set.unmodifiable(resolvedOptions);

  /// Creates a snapshot for a preflight that did not complete resolution.
  const LiteRtLmNpuResolvedSettings.unavailable()
    : available = false,
      genericPluginPath = false,
      hasExecutorMetadata = false,
      hasNpuMetadata = false,
      usesRingbuffer = false,
      ringbufferForcedCacheUpdate = false,
      metadataOptions = const {},
      explicitOverrides = const {},
      resolvedOptions = const {};

  /// Whether the runtime completed settings resolution.
  final bool available;

  /// Whether the runtime selected a generic compiler plugin.
  final bool genericPluginPath;

  /// Whether the bundle contained executor metadata.
  final bool hasExecutorMetadata;

  /// Whether the bundle contained the NPU executor metadata submessage.
  final bool hasNpuMetadata;

  /// Whether the specialized executor uses a ring-buffer KV cache.
  final bool usesRingbuffer;

  /// Whether the ring-buffer layout forced handwritten cache updates.
  final bool ringbufferForcedCacheUpdate;

  /// Options explicitly present in bundle metadata, including false values.
  final Map<LiteRtLmNpuExecutorOption, bool> metadataOptions;

  /// Options explicitly set by engine configuration, including false values.
  final Map<LiteRtLmNpuExecutorOption, bool> explicitOverrides;

  /// Options enabled after the runtime applied defaults and overrides.
  final Set<LiteRtLmNpuExecutorOption> resolvedOptions;

  /// Whether the specialized executor resolved settings without NPU metadata.
  bool get missingNpuMetadata =>
      available && !genericPluginPath && !hasNpuMetadata;

  @override
  String toString() =>
      'LiteRtLmNpuResolvedSettings(available: $available, '
      'genericPluginPath: $genericPluginPath, '
      'hasExecutorMetadata: $hasExecutorMetadata, hasNpuMetadata: $hasNpuMetadata, '
      'usesRingbuffer: $usesRingbuffer, '
      'ringbufferForcedCacheUpdate: $ringbufferForcedCacheUpdate, '
      'metadataOptions: $metadataOptions, explicitOverrides: $explicitOverrides, '
      'resolvedOptions: $resolvedOptions)';
}

/// Observed LiteRT-LM NPU placement for the primary text model.
///
/// Admission describes compilation. Participation describes some NPU execution
/// in the latest send and makes no guarantee about the placement of other
/// operations, other turns, or vision and audio encoders. Explicit NPU turns
/// withhold output until participation is observed. Turn-progress ABI 1 can
/// release text while [turn] is still pending. Completed turns still require
/// terminal placement verification. Cancellation or failure preserves text
/// already delivered.
final class LiteRtLmNpuPlacementReport {
  /// Creates a snapshot with unknown placement unless evidence is supplied.
  const LiteRtLmNpuPlacementReport({
    this.compatibility = LiteRtLmNpuCompatibility.unknown,
    this.engine = LiteRtLmNpuEnginePlacement.unknown,
    this.turn = LiteRtLmNpuTurnPlacement.none,
    this.turnId,
    this.resolvedSettings,
  }) : assert(turnId == null || turnId > 0);

  /// Compatibility determined by the native preflight.
  final LiteRtLmNpuCompatibility compatibility;

  /// Partition admission determined by the native preflight.
  final LiteRtLmNpuEnginePlacement engine;

  /// Latest send's execution evidence for this engine.
  final LiteRtLmNpuTurnPlacement turn;

  /// Positive, increasing identifier of the native send that produced [turn].
  ///
  /// Null when no send was attempted for the latest request or when the
  /// runtime does not report send identities. A rejected overlapping request
  /// leaves the active turn and its ID visible.
  final int? turnId;

  /// Settings observed by resolved-settings ABI 1 preflight.
  ///
  /// Null when that preflight did not run. An unavailable snapshot records a
  /// preflight that ran without completing settings resolution.
  final LiteRtLmNpuResolvedSettings? resolvedSettings;

  @override
  String toString() =>
      'LiteRtLmNpuPlacementReport(compatibility: ${compatibility.name}, '
      'engine: ${engine.name}, turn: ${turn.name}'
      '${turnId == null ? '' : ', turnId: $turnId'}'
      '${resolvedSettings == null ? '' : ', resolvedSettings: $resolvedSettings'})';
}
