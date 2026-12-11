/// How native llama.cpp reduces token embeddings to one vector per input.
enum EmbeddingPoolingType {
  /// Keeps token embeddings separate. `embed` returns the last token's
  /// vector, matching [last] for an input decoded in one pass.
  none,

  /// Averages the token embeddings.
  mean,

  /// Uses the classification token's embedding.
  cls,

  /// Uses the last token's embedding.
  last,
}
