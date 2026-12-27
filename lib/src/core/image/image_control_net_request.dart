import '../exceptions.dart';
import 'image_editing_request.dart';
import 'image_generation_driver.dart';
import 'image_generation_request.dart';

/// The conditioning map type for a six-type SDXL ControlNet Union model.
enum ImageControlNetType {
  /// An OpenPose skeleton map.
  openpose,

  /// A depth map.
  depth,

  /// A scribble or soft-edge map, such as HED, PiDiNet or TEED.
  scribble,

  /// A Canny edge, line art, anime line art or MLSD map.
  canny,

  /// A surface-normal map.
  normal,

  /// A semantic segmentation map.
  segment,
}

/// A control image and how strongly a loaded ControlNet follows it.
///
/// [image] is the finished control map the ControlNet was trained on, such as
/// Canny edges, a depth map or a pose skeleton. No preprocessor runs: the
/// runtime receives these pixels unchanged, and producing the map is the
/// caller's job. Its dimensions set the output size.
final class ImageControlNetCondition {
  /// Largest accepted [strength].
  static const double maxStrength = 2;

  /// [strength] when unset: stable-diffusion.cpp's default.
  static const double defaultStrength = 0.9;

  /// Decoded RGB control map. A mask input cannot be used here.
  final ImageEditingPixels image;

  /// Scale of the ControlNet residuals added to the UNet, from 0 to
  /// [maxStrength]. 0 adds nothing; 1 adds them as trained.
  final double strength;

  /// Map type required by ControlNet Union, including at zero [strength].
  /// Leave null for an ordinary SD 1.x ControlNet.
  final ImageControlNetType? type;

  /// Creates a condition. The image, strength and type are checked when a
  /// request that carries this condition starts generating.
  const ImageControlNetCondition({
    required this.image,
    this.strength = defaultStrength,
    this.type,
  });
}

/// Text-to-image generation steered by a ControlNet loaded with the model.
///
/// Load the ControlNet as an `ImageModelComponent` next to its base
/// checkpoint. The macOS CPU SD 1.x recipe requires its embedded full VAE,
/// an original-layout SD 1.x ControlNet, flash attention and direct VAE
/// convolution off. The SDXL Base recipe requires a six-type SDXL ControlNet
/// Union and an explicit [ImageControlNetCondition.type] from the loaded
/// engine's supported types. Both recipes require the qualified runtime and
/// exactly the checkpoint and ControlNet.
///
/// Union measurements on macOS arm64 CPU and Metal used default kernel and
/// placement options. Explicit flash-attention or direct VAE convolution
/// overrides, CPU placement of the text encoder or VAE, and
/// `autoFit: false` remain unmeasured. Keep the checkpoint and ControlNet
/// files fixed for the life of the engine.
///
/// The output uses the control image's dimensions. The image is copied on
/// creation and stays owned through cancellation until the native call has
/// ended. The engine's ordinary requests generate without the ControlNet.
final class ControlNetImageGenerationRequest extends ImageGenerationRequest {
  /// The control image, strength and Union type when applicable.
  final ImageControlNetCondition control;

  /// Creates a request. Image, strength and type checks precede inference.
  ControlNetImageGenerationRequest({
    required super.prompt,
    required this.control,
    super.negativePrompt,
    super.steps,
    super.guidanceScale,
    super.seed,
    super.count,
    super.sampler,
    super.scheduler,
  }) : super(width: control.image.width, height: control.image.height);
}

/// Whether the loaded family matches the verified ControlNet recipe.
bool supportsImageControlNetRecipe(
  ImageGenerationSessionConfig config,
  String modelVersion,
) =>
    config.controlNetRecipeVerified &&
    (config.controlNetUnionTypes.isNotEmpty
        ? modelVersion == 'SDXL'
        : modelVersion == 'SD 1.x' &&
              !config.flashAttention &&
              !config.vaeDirectConvolution);

/// Validates ControlNet data and the bounded loaded-model recipe.
void validateImageControlNetRecipe(
  ImageGenerationSessionRequest request,
  ImageGenerationSessionConfig config,
  String modelVersion,
) {
  final image = request.controlImage;
  final strength = request.controlStrength;
  final type = request.controlType;
  if (image == null) {
    if (strength != null || type != null) {
      throw LlamaImageGenerationException(
        'ControlNet strength and type require a control image.',
      );
    }
    return;
  }
  if (image.channels != 3 ||
      image.width != request.width ||
      image.height != request.height ||
      strength == null ||
      !strength.isFinite ||
      strength < 0 ||
      strength > ImageControlNetCondition.maxStrength) {
    throw LlamaImageGenerationException(
      'ControlNet conditioning requires an RGB control image aligned with the '
      'output and finite strength from 0 to '
      '${ImageControlNetCondition.maxStrength}.',
    );
  }
  if (!supportsImageControlNetRecipe(config, modelVersion)) {
    throw LlamaUnsupportedException(
      'ControlNet conditioning requires a loaded, qualified SD 1.x or SDXL '
      'Base ControlNet recipe. The runtime reports '
      '${modelVersion.isEmpty ? 'no model family' : modelVersion}.',
    );
  }
  if (request.initialImage != null ||
      request.vaeTiling != null ||
      request.circularX ||
      request.circularY ||
      request.hiresFix != null ||
      request.references != null ||
      request.preview != null ||
      request.loras.isNotEmpty ||
      request.sigmas != null) {
    throw LlamaUnsupportedException(
      'ControlNet conditioning requires a plain text-to-image request with a '
      'control image. Editing, tiling, circular axes, hires fix, references, '
      'previews, LoRA and custom sigmas are unsupported in this recipe.',
    );
  }

  final types = config.controlNetUnionTypes;
  if (types.isEmpty) {
    if (type != null) {
      throw LlamaUnsupportedException(
        'Omit ImageControlNetCondition.type for an ordinary SD 1.x ControlNet.',
      );
    }
  } else if (!types.contains(type)) {
    final supported = types.map((value) => value.name).join(', ');
    throw LlamaUnsupportedException(
      type == null
          ? 'ControlNet Union requires ImageControlNetCondition.type '
                '(supported: $supported).'
          : 'ControlNet type ${type.name} is unsupported by the loaded '
                'Union checkpoint (supported: $supported).',
    );
  }
}
