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
  /// CPU, macOS arm64 Metal GPU, or automatic selection on the host.
  final ComputeDevice device;

  /// Native worker threads, from 1 to 4096. Zero uses the runtime default.
  final int threads;

  /// Native tile edge in pixels before upscaling. Null selects the host limit.
  ///
  /// Explicit values range from 16 to 128 on macOS arm64 and from 16 to 96
  /// on Linux x64 CPU.
  /// A tile cannot be interrupted. Smaller tiles shorten cancellation and
  /// disposal waits for large models on a few CPU threads.
  final int? tileSize;

  /// Requests direct convolution, which currently requires qualification.
  final bool directConvolution;

  /// Estimates memory for the weights, tile and output against host budgets.
  final bool checkMemory;

  /// Configures one upscaler.
  const ImageUpscalerParams({
    this.device = ComputeDevice.auto,
    this.threads = 0,
    this.tileSize,
    this.directConvolution = false,
    this.checkMemory = true,
  });
}
