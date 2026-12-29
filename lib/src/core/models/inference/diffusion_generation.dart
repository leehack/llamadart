/// How a denoising step selects which masked positions to fill.
enum DiffusionAlgorithm {
  /// Samples positions using the original timestep transfer rule.
  origin,

  /// Prefers positions whose token distribution has lower entropy.
  entropyBased,

  /// Prefers positions with the largest gap between two candidates.
  ///
  /// Set `topK` or `topP` to sort the candidates by likelihood.
  marginBased,

  /// Selects positions at random.
  random,

  /// Prefers positions with the most confident sampled token.
  confidenceBased,
}

/// How many positions a denoising step fills.
final class DiffusionSchedule {
  /// Timestep epsilon, or null for a block schedule.
  final double? epsilon;

  /// Canvas positions per block, or null for a timestep schedule.
  final int? blockLength;

  /// Denoises the whole canvas using [epsilon] in the range 0 to 1.
  const DiffusionSchedule.timestep({double this.epsilon = 0.001})
    : blockLength = null;

  /// Denoises one block at a time using a positive [blockLength].
  ///
  /// Generation rounds the canvas up to full blocks and the step count up
  /// to a multiple of the block count.
  const DiffusionSchedule.block({int this.blockLength = 32}) : epsilon = null;
}

/// Options for generating text with a diffusion language model.
final class DiffusionGenerationParams {
  /// Maximum output tokens, excluding the prompt and any block padding.
  final int maxTokens;

  /// Requested number of denoising steps, before rounding for block schedules.
  final int steps;

  /// Position selection algorithm.
  final DiffusionAlgorithm algorithm;

  /// Denoising schedule. By default LLaDA uses blocks and Dream uses timesteps.
  final DiffusionSchedule? schedule;

  /// Sampling temperature. Zero or less selects the most likely token.
  final double temp;

  /// Maximum number of token candidates. Zero or less disables the filter.
  final int topK;

  /// Cumulative probability cutoff. One or greater disables the filter.
  final double topP;

  /// Unsigned 32-bit sampler seed. The value 0xffffffff requests a random seed.
  final int seed;

  /// Classifier-free guidance scale. Values above zero decode twice per step.
  final double cfgScale;

  /// Creates a deterministic request with up to 128 output tokens by default.
  const DiffusionGenerationParams({
    this.maxTokens = 128,
    this.steps = 128,
    this.algorithm = DiffusionAlgorithm.confidenceBased,
    this.schedule,
    this.temp = 0,
    this.topK = 0,
    this.topP = 1,
    this.seed = 0,
    this.cfgScale = 0,
  });
}

/// A snapshot of the output canvas after a denoising step.
final class DiffusionGenerationUpdate {
  /// Number of scheduled steps completed, including skipped steps.
  final int step;

  /// Effective step count after any block-schedule rounding.
  final int totalSteps;

  /// Current generated text, excluding the prompt, masks and block padding.
  ///
  /// Positions can fill out of order. Replace the previous snapshot with
  /// this text when displaying progress.
  final String text;

  /// Count of unfilled positions in the requested output range.
  final int maskedTokens;

  /// Whether the session finished. The model can leave mask tokens unfilled.
  final bool isFinal;

  /// Creates a diffusion progress snapshot.
  const DiffusionGenerationUpdate({
    required this.step,
    required this.totalSteps,
    required this.text,
    required this.maskedTokens,
    required this.isFinal,
  });
}
