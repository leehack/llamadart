import 'dart:typed_data';

import '../../backends/stable_diffusion/stable_diffusion_runtime_status.dart';
import '../../backends/stable_diffusion/stable_diffusion_runtime_stub.dart';
import '../models/download/model_download_manager.dart';
import '../models/model_file_store.dart';
import '../models/model_load_options.dart';
import '../models/model_source.dart';
import 'image_generation_driver.dart';

/// Creates the driver for platforms with neither native image generation nor
/// a browser. Its probe always reports the runtime unavailable.
ImageGenerationDriver createImageGenerationDriver() =>
    const _UnsupportedImageGenerationDriver();

class _UnsupportedImageGenerationDriver implements ImageGenerationDriver {
  const _UnsupportedImageGenerationDriver();

  @override
  String get operatingSystem => 'web';

  @override
  bool get isMacosX64 => false;

  @override
  bool get isLinuxX64 => false;

  @override
  bool get isWindowsX64 => false;

  @override
  Future<StableDiffusionRuntimeStatus> probeInBackground() async =>
      probeStableDiffusionRuntime();

  @override
  Future<List<String>> resolveFiles(
    List<ModelSource> sources, {
    required ModelFileStore store,
    required ModelLoadOptions download,
    ModelDownloadProgressCallback? onProgress,
    Map<int, int> knownSizes = const <int, int>{},
  }) => Future.error(probeStableDiffusionRuntime().unavailableReason!);

  @override
  int? fileSize(String path) => null;

  @override
  Future<Uint8List> readFileRange(String path, int offset, int length) =>
      Future.error(probeStableDiffusionRuntime().unavailableReason!);

  @override
  Future<ImageGenerationMemoryLimits> memoryLimits(
    ImageGenerationComputeDevice device, {
    required bool runtimePicksGpu,
    List<StableDiffusionGpuMemory>? gpus,
  }) async => (refuse: null, slower: null);

  @override
  Future<List<StableDiffusionGpuMemory>?> readGpuMemory() async => null;

  @override
  Future<ImageGenerationSession> start(ImageGenerationSessionConfig config) =>
      Future.error(probeStableDiffusionRuntime().unavailableReason!);
}
