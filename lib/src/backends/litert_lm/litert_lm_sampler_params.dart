import '../../core/exceptions.dart';
import '../../core/models/inference/generation_params.dart';

/// Returns the top-k handed to a LiteRT-LM sampler for [temperature].
///
/// Zero temperature returns `1`; any other temperature returns [topK]
/// unchanged. Shared by the native and Web LiteRT-LM paths.
int liteRtLmEffectiveTopK({required double temperature, required int topK}) {
  return temperature == 0 ? 1 : topK;
}

/// Rejects thinking-budget values LiteRT-LM cannot apply as requested.
void validateLiteRtLmThinkingBudget(ThinkingBudget budget) {
  if (budget.forcedMessage != null) {
    throw LlamaUnsupportedException(
      'LiteRtLmBackend cannot apply ThinkingBudget.forcedMessage: '
      'LiteRT-LM closes an exhausted thinking channel with its end marker '
      'only.',
    );
  }
  if (budget.maxTokens == 0) {
    throw LlamaUnsupportedException(
      'LiteRtLmBackend cannot apply a zero ThinkingBudget: LiteRT-LM '
      'treats a zero thinking token budget as no budget. Disable '
      'thinking instead, or use a budget of at least 1.',
    );
  }
}
