import '../../core/models/inference/generation_params.dart';

/// Resolves a shift for a full sequence using the allocated per-sequence size.
({int keep, int discard}) contextShiftRange({
  required int capacity,
  required int promptTokens,
  required bool startsWithBos,
  required ContextShift shift,
}) {
  final maxKeep = capacity - 4;
  final keep =
      (shift.keepTokens < 0
              ? promptTokens
              : shift.keepTokens.clamp(0, maxKeep) + (startsWithBos ? 1 : 0))
          .clamp(0, maxKeep);
  final left = capacity - keep;
  return (
    keep: keep,
    discard: (shift.discardTokens ?? left ~/ 2).clamp(1, left - 1),
  );
}
