import '../models/model_source.dart';

/// A decision model in one GGUF or an encoder GGUF with a decision head.
///
/// Each file is a `ModelSource` (local path, HTTP(S) URL or Hugging Face
/// file) that `DecisionEngine.load` downloads if needed. On Web a local path
/// is a URL relative to the document base URL.
///
/// ```dart
/// final laya = DecisionModel(
///   encoder: ModelSource.parse('hf://fr0stbit3/laya-gguf/laya-Q8_0.gguf'),
///   head: ModelSource.parse(
///     'hf://fr0stbit3/laya-gguf/laya-head.safetensors',
///   ),
/// );
/// ```
///
/// Building a model does no network or file access.
class DecisionModel {
  /// The encoder GGUF for a head model, or the whole model for [DecisionModel.gguf].
  final ModelSource encoder;

  /// The decision head safetensors file, or `null` for [DecisionModel.gguf].
  final ModelSource? head;

  /// Laya's `rl_agent_config.json`, for a head file without `laya.config`
  /// metadata, such as the official checkpoint; `null` reads the config
  /// from the head.
  final ModelSource? config;

  /// Creates a model from its [encoder], [head] and optional [config].
  const DecisionModel({
    required this.encoder,
    required ModelSource this.head,
    this.config,
  });

  /// Creates a single-GGUF decision model. Its decision type names its family.
  ///
  /// Native llama.cpp supports text decisions for `lfm3-d1`, `vllm-d3`,
  /// `pplx-decider` and `nvidia-nemotron-decision`. The GGUF must contain
  /// its System One template. LFM3 d1 requires the qualified text template.
  /// Nemotron requires llamadart-native v1.2.0-8 or later and was validated
  /// on macOS arm64 Metal. The other families were validated on macOS arm64
  /// CPU and Metal.
  /// Other native platforms are untested.
  const DecisionModel.gguf(ModelSource model)
    : encoder = model,
      head = null,
      config = null;
}
