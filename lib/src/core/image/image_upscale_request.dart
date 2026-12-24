import 'dart:typed_data';

import '../exceptions.dart';

/// Owned, row-major RGB bytes accepted by an image upscaler.
final class ImageUpscalePixels {
  /// The maximum width or height of the input.
  static const int maxInputDimension = 4096;

  /// Input width in pixels.
  final int width;

  /// Input height in pixels.
  final int height;

  /// Three interleaved bytes per pixel, in row order.
  final Uint8List pixels;

  ImageUpscalePixels._(this.width, this.height, this.pixels);

  /// Copies an RGB image without decoding or resizing it.
  factory ImageUpscalePixels.rgb({
    required int width,
    required int height,
    required Uint8List pixels,
  }) {
    if (width < 1 ||
        height < 1 ||
        width > maxInputDimension ||
        height > maxInputDimension) {
      throw LlamaImageGenerationException(
        'Upscaler input dimensions must each be in 1..$maxInputDimension.',
      );
    }
    if (pixels.length != width * height * 3) {
      throw LlamaImageGenerationException(
        'Upscaler input must contain exactly width × height × 3 RGB bytes.',
      );
    }
    return ImageUpscalePixels._(
      width,
      height,
      Uint8List.fromList(pixels).asUnmodifiableView(),
    );
  }
}

/// The input and repeat count for one upscale.
final class ImageUpscaleRequest {
  /// The source RGB pixels.
  final ImageUpscalePixels image;

  /// How many times to apply the model. Each pass multiplies the dimensions.
  final int repeats;

  /// Creates a request with one to four passes.
  ImageUpscaleRequest({required this.image, this.repeats = 1}) {
    if (repeats < 1 || repeats > 4) {
      throw LlamaImageGenerationException('Upscaler repeats must be in 1..4.');
    }
  }
}

/// Validates output dimensions before the request can allocate native buffers.
({int width, int height}) imageUpscaleOutputSize(
  ImageUpscaleRequest request,
  int scale,
) {
  var width = request.image.width;
  var height = request.image.height;
  for (var pass = 0; pass < request.repeats; pass++) {
    if (scale < 1 || width > 16384 ~/ scale || height > 16384 ~/ scale) {
      throw LlamaImageGenerationException(
        'Upscaler output must fit within 16384 pixels per axis.',
      );
    }
    width *= scale;
    height *= scale;
  }
  if (width * height > 64 * 1024 * 1024) {
    throw LlamaImageGenerationException(
      'Upscaler output must fit within 64 megapixels (67,108,864 pixels).',
    );
  }
  return (width: width, height: height);
}
