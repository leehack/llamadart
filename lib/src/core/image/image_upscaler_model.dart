import '../models/config/compute_device.dart';
import '../models/model_source.dart';

/// The source of a single RGB upscaler weight file.
final class ImageUpscalerModel {
  /// A local path, HTTPS URL, or Hugging Face file.
  final ModelSource source;

  /// Describes upscaler weights. Leave [ModelSource.format] unset.
  const ImageUpscalerModel(this.source);
}

/// Resource and device settings for an image upscaler.
final class ImageUpscalerParams {
  /// CPU, Metal GPU, or automatic selection from those devices.
  final ComputeDevice device;

  /// Native worker threads. Zero leaves the runtime default in effect.
  final int threads;

  /// Native tile edge in pixels, before upscaling.
  final int tileSize;

  /// Requests direct convolution, which currently requires qualification.
  final bool directConvolution;

  /// Estimates memory for the weights, tile and output against host budgets.
  final bool checkMemory;

  /// Configures one upscaler.
  const ImageUpscalerParams({
    this.device = ComputeDevice.auto,
    this.threads = 0,
    this.tileSize = 128,
    this.directConvolution = false,
    this.checkMemory = true,
  });
}
