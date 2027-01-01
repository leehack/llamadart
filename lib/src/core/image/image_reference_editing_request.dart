import '../exceptions.dart';
import 'image_editing_request.dart';
import 'image_generation_driver.dart';
import 'image_generation_request.dart';

/// A model-specific way of conditioning generation on reference images.
enum ImageReferenceEditingRecipe {
  /// FLUX.1 Kontext [dev]: each reference is encoded with the FLUX
  /// autoencoder and given to the transformer at one fixed position index,
  /// stable-diffusion.cpp's `flux_kontext` reference preset.
  ///
  /// The load must be a FLUX transformer with a guidance embedder and
  /// 64-wide patch input, the 16-channel FLUX autoencoder, CLIP-L and
  /// T5-XXL. FLUX.1 [dev] has the same layout, so the headers cannot tell
  /// it from Kontext; with it, references do not steer the output as an
  /// edit.
  fluxKontext,

  /// FLUX.2 [klein] 4B encodes one to four ordered RGB references with the
  /// standard FLUX.2 Safetensors VAE and uses increasing RoPE indices spaced
  /// by 10.
  /// The split model uses Qwen3-4B and needs no vision encoder.
  ///
  /// The distilled 4B model was qualified with four steps and guidance 1
  /// on macOS arm64 Metal. The GPU recipe also admits Linux and Windows x64
  /// Vulkan with stable-diffusion-native v0.5.0-8 or later. The Base 4B model
  /// has the same header layout.
  flux2Klein;

  /// Maximum number of references in a request using this recipe.
  int get maxReferences => switch (this) {
    fluxKontext => 1,
    flux2Klein => 4,
  };
}

/// Generation that edits ordered reference images as the prompt describes.
///
/// The output has the size of the first reference, and every reference must
/// have that size, with at most [maxPixels] pixels, so the runtime encodes
/// each one as given: crop or resize references before creating the request.
/// The recipe determines how many references it accepts. References are copied
/// on creation and stay owned until the native call ends, including after a
/// cancel.
///
/// Check `ImageGenerationCapabilities.supportedReferenceEditingRecipes`
/// for the loaded engine.
/// Unqualified recipes and requests that combine reference editing with
/// image editing, ControlNet, a hires fix, VAE tiling, circular axes,
/// IP-Adapter, sampling previews, custom sigmas or LoRA
/// throw [LlamaUnsupportedException] before a task starts.
final class ReferenceImageEditingRequest extends ImageGenerationRequest {
  /// Largest output and reference size: 1024 by 1024 pixels. The runtime
  /// shrinks larger references before encoding them.
  static const int maxPixels = 1024 * 1024;

  /// How the model uses [references].
  final ImageReferenceEditingRecipe recipe;

  /// Decoded RGB references in the order the model receives them.
  final List<ImageEditingPixels> references;

  /// Creates a request whose output has the size of the first of
  /// [references].
  ///
  /// Throws [LlamaImageGenerationException] for no references or a mask
  /// among them.
  ReferenceImageEditingRequest({
    required super.prompt,
    required this.recipe,
    required List<ImageEditingPixels> references,
    super.negativePrompt,
    super.steps,
    super.guidanceScale,
    super.seed,
    super.count,
    super.sampler,
    super.scheduler,
  }) : references = List.unmodifiable(_checked(references)),
       super(width: references.first.width, height: references.first.height);

  static List<ImageEditingPixels> _checked(List<ImageEditingPixels> images) {
    if (images.isEmpty || images.any((image) => image.channels != 3)) {
      throw LlamaImageGenerationException(
        'Reference image editing needs at least one RGB reference; masks '
        'are not references.',
      );
    }
    return images;
  }
}

/// The recipe when the runtime detects the family verified at load.
ImageReferenceEditingRecipe? supportedImageReferenceEditingRecipe(
  ImageGenerationSessionConfig config,
  String modelVersion,
) => switch ((config.verifiedReferenceEditingRecipe, modelVersion)) {
  (ImageReferenceEditingRecipe.fluxKontext, 'Flux') =>
    ImageReferenceEditingRecipe.fluxKontext,
  (ImageReferenceEditingRecipe.flux2Klein, 'Flux.2 klein') =>
    ImageReferenceEditingRecipe.flux2Klein,
  _ => null,
};

String _unsupportedImageReferenceEditingRecipe(
  ImageReferenceEditingRecipe? recipe,
  String modelVersion,
) {
  final family = modelVersion.isEmpty ? 'no detected family' : modelVersion;
  return switch (recipe) {
    ImageReferenceEditingRecipe.flux2Klein =>
      'FLUX.2 klein 4B reference editing requires macOS arm64 Metal '
          '(qualified on stable-diffusion-native v0.5.0-7) or Linux and Windows x64 '
          'Vulkan (v0.5.0-8 or later), with stable-diffusion.cpp da52b0f. '
          'Load the split FLUX.2 klein 4B transformer, Qwen3-4B '
          'text encoder and standard FLUX.2 VAE in Safetensors format, all on '
          'GPU. This model ($family), runtime or device recipe is not '
          'qualified for reference editing.',
    _ =>
      'Reference image editing was qualified on stable_diffusion v0.3.0-1 '
          'on macOS with Metal and exactly a FLUX.1 Kontext [dev] '
          'transformer with the FLUX autoencoder, CLIP-L and T5-XXL. This '
          'model ($family), runtime or device recipe is not qualified for '
          'reference editing.',
  };
}

/// Validates reference images and the bounded loaded-model recipe.
void validateImageReferenceEditingRecipe(
  ImageGenerationSessionRequest request,
  ImageGenerationSessionConfig config,
  String modelVersion,
) {
  final references = request.references;
  if (references == null) return;
  if (references.isEmpty ||
      references.any(
        (image) =>
            image.channels != 3 ||
            image.width != request.width ||
            image.height != request.height,
      ) ||
      request.width * request.height > ReferenceImageEditingRequest.maxPixels) {
    throw LlamaImageGenerationException(
      'Reference image editing needs RGB references of the output size with '
          'at most ${ReferenceImageEditingRequest.maxPixels} pixels (1024x1024); '
          'crop or resize them first.',
      '${request.width}x${request.height}',
    );
  }
  if (request.initialImage != null ||
      request.controlImage != null ||
      request.hiresFix != null ||
      request.vaeTiling != null ||
      request.circularX ||
      request.circularY) {
    throw LlamaUnsupportedException(
      'Reference image editing combined with image editing, ControlNet, a '
      'hires fix, VAE tiling or circular axes is not qualified.',
    );
  }
  if (request.ipAdapter != null ||
      request.preview != null ||
      request.sigmas != null ||
      request.loras.isNotEmpty) {
    throw LlamaUnsupportedException(
      'Reference image editing combined with IP-Adapter, sampling previews, '
      'custom sigmas or LoRA is not qualified.',
    );
  }
  final recipe = request.referenceRecipe;
  if (recipe != null && references.length > recipe.maxReferences) {
    throw LlamaUnsupportedException(switch (recipe) {
      ImageReferenceEditingRecipe.fluxKontext =>
        'The FLUX.1 Kontext reference-editing recipe takes exactly one '
            'reference image; ${references.length} were given.',
      ImageReferenceEditingRecipe.flux2Klein =>
        'The FLUX.2 klein reference-editing recipe takes at most '
            '${recipe.maxReferences} reference images; ${references.length} '
            'were given.',
    });
  }
  if (recipe == null ||
      recipe != supportedImageReferenceEditingRecipe(config, modelVersion)) {
    throw LlamaUnsupportedException(
      _unsupportedImageReferenceEditingRecipe(recipe, modelVersion),
    );
  }
}
