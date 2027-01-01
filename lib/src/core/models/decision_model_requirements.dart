import '../exceptions.dart';

/// Inference constraints imposed by llama.cpp's Clef decision head.
final class DecisionOnlyModelRequirements {
  /// Creates requirements for the model's [architecture].
  const DecisionOnlyModelRequirements(this.architecture);

  /// The architecture reported by GGUF metadata.
  final String architecture;

  /// Minimum batch size that fits the head's padding question.
  static const int minimumInputTokens = 2;

  /// Rejects an embedding input below [minimumInputTokens].
  void checkEmbeddingTokens(String capability, int count) {
    if (count >= minimumInputTokens) return;
    throw LlamaUnsupportedException(
      '$capability on a Clef decision-only model '
      '(general.architecture=$architecture) require at least '
      '$minimumInputTokens tokens per input (got $count).',
    );
  }

  /// Rejects text generation and scoring without an autoregressive head.
  Never rejectAutoregressiveDecoding(String capability) {
    throw LlamaUnsupportedException(
      '$capability is unavailable on a Clef decision-only model '
      '(general.architecture=$architecture). Its decision head has no KV '
      'cache or token logits and requires at least $minimumInputTokens tokens '
      'per batch.',
    );
  }
}

/// Architectures with native Clef batch constraints.
bool isClefArchitecture(String? architecture) =>
    architecture == 'clef' ||
    architecture == 'clef2' ||
    architecture == 'clef-omni';

final _architectureId = RegExp(r'^[a-zA-Z0-9_.-]+$');

/// Identifies the Clef head by GGUF architecture or its required head fields.
DecisionOnlyModelRequirements? inspectDecisionOnlyModel(
  String? Function(String key) metadata,
) {
  final arch = metadata('general.architecture')?.trim();
  if (arch == null || !_architectureId.hasMatch(arch)) return null;
  if (isClefArchitecture(arch)) {
    return DecisionOnlyModelRequirements(arch);
  }
  final routing = int.tryParse(
    metadata('$arch.decision.routing_block_count') ?? '',
  );
  final blocks = int.tryParse(metadata('$arch.decision.block_count') ?? '');
  final heads = int.tryParse(metadata('$arch.decision.head_count') ?? '');
  return (routing ?? -1) >= 0 && (blocks ?? -1) >= 0 && (heads ?? 0) > 0
      ? DecisionOnlyModelRequirements(arch)
      : null;
}
