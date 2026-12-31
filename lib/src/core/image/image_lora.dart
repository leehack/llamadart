import '../models/model_source.dart';
import 'image_generation_request.dart';

/// A diffusion LoRA adapter that an image model loads with, named by [id].
///
/// List adapters in `ImageGenerationModel.loras`; a
/// [LoraImageGenerationRequest] picks them by [id] with an [ImageLoraWeight].
/// `ImageGenerationEngine.load` resolves [source] like the model's own files
/// (downloads included) and checks from its header that it is a LoRA, before
/// any image is generated.
///
/// Only the bounded recipe `ImageGenerationModel.loras` describes is
/// supported.
class ImageLoraAdapter {
  /// Where the adapter file comes from: a Safetensors or GGUF LoRA.
  final ModelSource source;

  /// The name a request uses for this adapter: not empty, and unique within
  /// one model.
  final String id;

  /// An adapter loaded from [source] under [id].
  const ImageLoraAdapter(this.source, {required this.id});
}

/// One adapter of a generation: the `ImageLoraAdapter` named [id], applied
/// with [scale].
class ImageLoraWeight {
  /// The `ImageLoraAdapter.id` of an adapter the model loaded with.
  final String id;

  /// How strongly the adapter applies: a finite number, where 1 is the
  /// adapter's full effect and 0 applies it with no effect.
  final double scale;

  /// The adapter [id] at [scale].
  const ImageLoraWeight(this.id, this.scale);
}

/// A text-to-image request that applies LoRA adapters the model loaded with.
///
/// Supported only for the recipe `ImageGenerationModel.loras` describes; it
/// otherwise throws `LlamaUnsupportedException` before a task starts.
///
/// On stable-diffusion-native v0.5.0-6 or later, successful requests leave
/// only the current adapter and scale combination merged. Repeating it
/// reuses the merge, and a request without LoRA releases it. Cancelled or
/// failed requests can leave merged weights until the next request or
/// disposal, and a retry may rebuild the merge. Older runtime overrides can
/// retain each combination until disposal.
final class LoraImageGenerationRequest extends ImageGenerationRequest {
  /// The adapters to apply, by `ImageLoraAdapter.id`, each with its scale.
  /// Empty generates without adapters.
  ///
  /// They apply in the model's `ImageGenerationModel.loras` order, whatever
  /// the order here. An id the model did not load, an id named twice or a
  /// scale that is not finite throws `LlamaImageGenerationException` before
  /// a task starts. An adapter that applies no tensor to the model or uses a
  /// weight with an unsupported type fails with `LlamaImageLoraException`.
  final List<ImageLoraWeight> loras;

  /// Creates a request that applies [loras].
  const LoraImageGenerationRequest({
    required super.prompt,
    required this.loras,
    super.negativePrompt,
    super.width,
    super.height,
    super.steps,
    super.guidanceScale,
    super.seed,
    super.count,
    super.sampler,
    super.scheduler,
    super.flowShift,
  });
}
