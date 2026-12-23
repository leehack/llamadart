import '../exceptions.dart';
import 'image_generation_request.dart';

/// Controls how often to project a rough RGB preview during sampling.
final class ImagePreviewOptions {
  /// Projects a preview every [interval] completed sampling steps.
  ///
  /// From 1 through [ImageGenerationRequest.maxSteps]. An interval greater
  /// than the step count can produce no frames.
  final int interval;

  /// Creates preview options.
  const ImagePreviewOptions({this.interval = 1});
}

/// Text-to-image generation with opt-in sampling previews.
///
/// Read `ImageGenerationTask.previews` for rough RGB projections while the
/// model samples. The final image is delivered by the ordinary result API.
final class PreviewImageGenerationRequest extends ImageGenerationRequest {
  /// Sampling preview settings for this generation.
  final ImagePreviewOptions preview;

  /// Requests a generation with sampling previews.
  const PreviewImageGenerationRequest({
    required super.prompt,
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
    this.preview = const ImagePreviewOptions(),
  });
}

/// Rejects preview intervals that cannot be passed to the runtime.
void validateImagePreviewOptions(ImagePreviewOptions options) {
  if (options.interval < 1 ||
      options.interval > ImageGenerationRequest.maxSteps) {
    throw LlamaImageGenerationException(
      'The image preview interval must be between 1 and '
      '${ImageGenerationRequest.maxSteps} completed sampling steps.',
    );
  }
}

/// Whether the loaded family fits the preview recipe and decoder layout.
bool imagePreviewModelSupportsRecipe(
  String modelVersion, {
  required bool hasSeparateDecoder,
}) =>
    modelVersion == 'SD 2.x' ||
    (!hasSeparateDecoder && modelVersion == 'SDXS (512-DS)');

/// The runtime release that introduces the four optional preview functions.
const imagePreviewNativeRelease = 'v0.5.0-1';

/// The supported preview recipe to include in an actionable refusal.
const imagePreviewRecipe =
    'Use an SD 2.x (SD Turbo) or SDXS (512-DS) checkpoint on macOS arm64 '
    'CPU or Metal, or Linux x64 CPU or Vulkan, with stable-diffusion-native '
    '$imagePreviewNativeRelease or later. A separate TAESD decoder is '
    'supported with SD Turbo on macOS arm64 CPU or Metal.';
