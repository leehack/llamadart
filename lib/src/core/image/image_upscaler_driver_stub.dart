import '../../backends/stable_diffusion/stable_diffusion_runtime_status.dart';
import '../exceptions.dart';
import '../models/download/model_download_manager.dart';
import '../models/model_file_store.dart';
import '../models/model_load_options.dart';
import '../models/model_source.dart';
import 'image_upscaler_driver.dart';
import 'image_upscaler_model.dart';

/// Supplies the refusal on platforms without the native upscaler binding.
ImageUpscalerDriver createImageUpscalerDriver() => const _Unsupported();

final class _Unsupported implements ImageUpscalerDriver {
  const _Unsupported();

  @override
  String get target => 'Web';

  LlamaUnsupportedException _unsupported() => LlamaUnsupportedException(
    'Image upscaling on $target is unavailable. ESRGAN requires the native '
    'macOS arm64, Windows x64 or Linux x64 runtime. '
    'PixelShuffle MoSR requires macOS arm64 CPU or Metal.',
  );

  @override
  Future<StableDiffusionRuntimeStatus> probe() async =>
      StableDiffusionRuntimeStatus.unavailable(_unsupported());

  @override
  Future<String> resolveFile(
    ModelSource source,
    ModelFileStore store,
    ModelLoadOptions download,
    ModelDownloadProgressCallback? onProgress,
  ) async => throw _unsupported();

  @override
  int? fileSize(String path) => throw _unsupported();

  @override
  ImageUpscalerMemoryBudget? budget({required bool metal}) =>
      throw _unsupported();

  @override
  Future<ImageUpscalerSession> start(
    String path,
    String backend,
    ImageUpscalerParams params,
  ) async => throw _unsupported();
}
