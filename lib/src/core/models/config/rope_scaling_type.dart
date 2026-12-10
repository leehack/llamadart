/// How native llama.cpp scales rotary position embeddings (RoPE).
enum RopeScalingType {
  /// Disables frequency scaling by fixing the scale at 1.
  none,

  /// Scales positions by the frequency scale.
  linear,

  /// Adds YaRN extrapolation, with a default extrapolation factor of 1
  /// when the model does not specify its own.
  yarn,
}
