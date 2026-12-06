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

  @override
  String toString() =>
      'LiteRtLmNpuPlacementReport(compatibility: ${compatibility.name}, '
      'engine: ${engine.name}, turn: ${turn.name}'
      '${turnId == null ? '' : ', turnId: $turnId'})';
}
