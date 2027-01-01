import 'dart:typed_data';

import '../exceptions.dart';
import 'image_generation_driver.dart';
import 'image_generation_request.dart';

/// Owned row-major, interleaved 8-bit RGB pixels for an IP-Adapter reference.
///
/// Decode encoded images and composite any alpha before supplying the bytes.
/// The reference dimensions are independent of the output dimensions. Native
/// preprocessing center-crops aspect ratios beyond 4:1 before encoding.
final class ImageIpAdapterPixels {
  /// Largest accepted width or height.
  static const int maxDimension = 4096;

  /// Reference width in pixels.
  final int width;

  /// Reference height in pixels.
  final int height;

  /// Immutable copy of the interleaved RGB pixels.
  final Uint8List pixels;

  ImageIpAdapterPixels._(this.width, this.height, this.pixels);

  /// Copies [pixels], which must contain exactly `width * height * 3` bytes.
  ///
  /// Throws [LlamaImageGenerationException] unless each side is within
  /// `1..maxDimension` and the byte count matches.
  factory ImageIpAdapterPixels.rgb({
    required int width,
    required int height,
    required Uint8List pixels,
  }) {
    if (width < 1 ||
        height < 1 ||
        width > maxDimension ||
        height > maxDimension ||
        pixels.length != width * height * 3) {
      throw LlamaImageGenerationException(
        'An IP-Adapter reference needs dimensions from 1 to $maxDimension '
        'and exactly width * height * 3 RGB bytes.',
      );
    }
    return ImageIpAdapterPixels._(
      width,
      height,
      Uint8List.fromList(pixels).asUnmodifiableView(),
    );
  }
}

/// Reference image and conditioning strength for IP-Adapter generation.
final class ImageIpAdapterCondition {
  /// Largest accepted strength.
  static const double maxStrength = 2;

  /// Owned decoded RGB reference image.
  final ImageIpAdapterPixels image;

  /// Conditioning strength. Zero validates the adapter and encoder and
  /// produces the same pixels as text-to-image with the same settings.
  final double strength;

  /// Throws [LlamaImageGenerationException] unless [strength] is finite
  /// and within `0..maxStrength`.
  ImageIpAdapterCondition({required this.image, this.strength = 1}) {
    if (!strength.isFinite || strength < 0 || strength > maxStrength) {
      throw LlamaImageGenerationException(
        'IP-Adapter strength must be finite and from 0 to $maxStrength.',
      );
    }
  }
}

/// SD 1.5 text-to-image generation steered by a decoded reference image.
///
/// Requires an SD 1.5 checkpoint with its embedded full VAE, a classic or
/// Plus SD 1.5 IP-Adapter, and a CLIP ViT-H/14 vision encoder. The engine
/// selects the native program from the adapter header. Classic requires
/// stable-diffusion-native v0.5.0-7 or later, and Plus requires v0.5.0-9 or
/// later. The engine admits macOS arm64 CPU or Metal and Linux or Windows x64
/// CPU or Vulkan. Output dimensions must be multiples of 64. Check
/// `ImageGenerationCapabilities.supportsIpAdapter` after load. Ordinary
/// requests on the same engine remain unconditioned.
final class IpAdapterImageGenerationRequest extends ImageGenerationRequest {
  /// Decoded reference image and conditioning strength.
  final ImageIpAdapterCondition ipAdapter;

  /// Creates a text-to-image request conditioned by [ipAdapter].
  const IpAdapterImageGenerationRequest({
    required super.prompt,
    required this.ipAdapter,
    super.negativePrompt,
    super.width,
    super.height,
    super.steps,
    super.guidanceScale,
    super.seed,
    super.count,
    super.sampler,
    super.scheduler,
  });
}

/// Whether the loaded context matches the IP-Adapter checkpoint family.
bool supportsImageIpAdapterRecipe(
  ImageGenerationSessionConfig config,
  String modelVersion,
) => config.ipAdapterFiles != null && modelVersion == 'SD 1.x';

/// Checks the program's bounds and whether the request can be represented.
void validateImageIpAdapterRecipe(
  ImageGenerationSessionRequest request,
  ImageGenerationSessionConfig config,
  String modelVersion,
) {
  if (request.ipAdapter == null) return;
  if (!supportsImageIpAdapterRecipe(config, modelVersion)) {
    throw LlamaUnsupportedException(
      'IP-Adapter requires a loaded SD 1.5 checkpoint with its full VAE, '
      'a ${config.ipAdapterPlus ? 'Plus' : 'classic'} adapter and a CLIP '
      'ViT-H/14 vision encoder.',
    );
  }
  if (request.width < ImageGenerationRequest.minDimension ||
      request.height < ImageGenerationRequest.minDimension ||
      request.width > ImageGenerationRequest.maxDimension ||
      request.height > ImageGenerationRequest.maxDimension ||
      request.width % 64 != 0 ||
      request.height % 64 != 0) {
    throw LlamaImageGenerationException(
      'IP-Adapter output dimensions must be multiples of 64 from 64 to '
      '${ImageGenerationRequest.maxDimension}.',
    );
  }
  if (request.initialImage != null ||
      request.mask != null ||
      request.strength != null ||
      request.references != null ||
      request.referenceRecipe != null ||
      request.controlImage != null ||
      request.controlStrength != null ||
      request.controlType != null ||
      request.hiresFix != null ||
      request.vaeTiling != null ||
      request.circularX ||
      request.circularY ||
      request.loras.isNotEmpty ||
      config.loras.isNotEmpty ||
      request.sigmas != null ||
      request.preview != null ||
      request.flowShift != null) {
    throw LlamaUnsupportedException(
      'IP-Adapter supports plain text-to-image with a reference. Editing, '
      'ControlNet, LoRA, hires-fix, VAE tiling, circular axes, custom sigmas, '
      'previews and flow shift cannot be combined with it.',
    );
  }
}
