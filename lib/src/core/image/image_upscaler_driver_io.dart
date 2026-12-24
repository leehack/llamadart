import 'dart:isolate';

import '../../backends/stable_diffusion/stable_diffusion_memory.dart';
import '../../backends/stable_diffusion/stable_diffusion_runtime_io.dart';
import '../../backends/stable_diffusion/stable_diffusion_runtime_status.dart';
import '../../backends/stable_diffusion/stable_diffusion_upscaler_worker.dart';
import '../models/download/model_download_manager.dart';
import '../models/model_file_store.dart';
import '../models/model_load_options.dart';
import '../models/model_source.dart';
import '../models/model_target_file.dart';
import 'image_generation_driver.dart';
import 'image_generation_driver_io.dart';
import 'image_upscaler_driver.dart';
import 'image_upscaler_model.dart';

/// Supplies the bundled, isolate-backed native upscaler.
ImageUpscalerDriver createImageUpscalerDriver() => const _Native();

final class _Native implements ImageUpscalerDriver {
  const _Native();

  @override
  String get target => stableDiffusionHostTarget();

  @override
  Future<StableDiffusionRuntimeStatus> probe() {
    final logLevel = imageRuntimeLogLevel();
    return Isolate.run(() => probeStableDiffusionRuntime(logLevel: logLevel));
  }

  @override
  Future<String> resolveFile(
    ModelSource source,
    ModelFileStore store,
    ModelLoadOptions download,
    ModelDownloadProgressCallback? onProgress,
  ) async => (await resolveModelSourceFiles(
    [source],
    store: store,
    download: download,
    onProgress: onProgress,
    operation: 'Image upscaler loading',
    assetType: 'upscaler weight file',
  )).single;

  @override
  int? fileSize(String path) => stableDiffusionFileSize(path);

  @override
  ImageUpscalerMemoryBudget? budget({required bool metal}) =>
      readStableDiffusionMemoryBudget(
        device: metal
            ? ImageGenerationComputeDevice.metal
            : ImageGenerationComputeDevice.cpu,
      );

  @override
  Future<ImageUpscalerSession> start(
    String path,
    String backend,
    ImageUpscalerParams params,
  ) => StableDiffusionUpscalerWorker.start(
    path,
    backend,
    params,
    logLevel: imageRuntimeLogLevel(),
  );
}
