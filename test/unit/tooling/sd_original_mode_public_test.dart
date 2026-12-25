@TestOn('vm')
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/stable_diffusion/stable_diffusion_params.dart';
import 'package:llamadart/src/backends/stable_diffusion/stable_diffusion_runtime_status.dart';
import 'package:llamadart/src/core/image/image_generation_driver.dart';
import 'package:path/path.dart' as path;
import 'package:test/test.dart';

import '../../../example/basic_app/test/fixtures/image_original_container_model.dart';
import '../../support/fake_stable_diffusion_runtime.dart';
import '../../support/image_model_headers.dart';
import '../../support/native_image_file_resolution.dart';

void main() {
  test(
    'real public diagnostic load maps supported CPU mode and refuses false autoFit',
    () async {
      final directory = Directory.systemTemp.createTempSync(
        'sd24-public-model-free-',
      );
      final model = File(path.join(directory.path, 'header.gguf'))
        ..writeAsBytesSync(ImageModelHeaders.sdTurboCheckpoint);
      final taesd = File(path.join(directory.path, 'header.safetensors'))
        ..writeAsBytesSync(ImageModelHeaders.taesd);
      final driver = _RecordingDriver();
      debugImageGenerationDriverOverride = driver;
      ImageGenerationEngine? engine;
      try {
        // This is the same load helper called by the uninjected real child.
        engine = await loadOriginalContainer(model.path, taesd.path);
        final config = driver.started.single;
        expect(config.files, {'model': model.path, 'taesd': taesd.path});
        final options = RecordingStableDiffusionOptions();
        applyStableDiffusionContextParams(options, config);
        expect(options.values, {
          'model_path': model.path,
          'taesd_path': taesd.path,
          'backend': 'cpu',
          'n_threads': 4,
          'conditioning_cache_size': 4,
          'auto_fit': true,
          'eager_load': true,
          'batched_cfg': false,
          'diffusion_flash_attn': true,
          'vae_conv_direct': false,
          'flash_attn_mode': 'off,diffusion=on',
          'conv_direct_mode': 'off',
        });
        await expectLater(
          ImageGenerationEngine.load(
            ImageGenerationModel(
              ModelSource.path(model.path),
              role: ImageModelRole.checkpoint,
              components: [
                ImageModelComponent(
                  ModelSource.path(taesd.path),
                  role: ImageModelRole.taesd,
                ),
              ],
            ),
            params: const ImageConditioningCacheParams(
              capacity: 4,
              device: ComputeDevice.cpu,
              threads: 4,
              flashAttention: true,
              vaeDirectConvolution: false,
            ),
            placement: const ImageModelPlacement(autoFit: false),
          ),
          throwsA(isA<LlamaUnsupportedException>()),
        );
        expect(
          driver.started,
          hasLength(1),
          reason: 'false CPU placement cannot start a context',
        );
      } finally {
        await engine?.dispose();
        debugImageGenerationDriverOverride = null;
        directory.deleteSync(recursive: true);
      }
    },
  );
}

final class _RecordingDriver
    with NativeImageFileResolution
    implements ImageGenerationDriver {
  final List<ImageGenerationSessionConfig> started = [];
  @override
  String get operatingSystem => 'macos';

  @override
  bool get isMacosX64 => false;

  @override
  bool get isLinuxX64 => false;

  @override
  bool get isWindowsX64 => false;
  @override
  Future<StableDiffusionRuntimeStatus> probeInBackground() async =>
      const StableDiffusionRuntimeStatus.available(
        version: 'fixture',
        commit: 'fixture',
        devices: [
          StableDiffusionDevice(name: 'CPU', description: 'model-free'),
        ],
      );
  @override
  int? fileSize(String path) => File(path).lengthSync();
  @override
  Future<Uint8List> readFileRange(String path, int offset, int length) async {
    final bytes = File(path).readAsBytesSync();
    final start = offset.clamp(0, bytes.length);
    return Uint8List.sublistView(
      bytes,
      start,
      (offset + length).clamp(start, bytes.length),
    );
  }

  @override
  Future<List<StableDiffusionGpuMemory>?> readGpuMemory() async => null;
  @override
  Future<ImageGenerationMemoryLimits> memoryLimits(
    ImageGenerationComputeDevice device, {
    required bool runtimePicksGpu,
    List<StableDiffusionGpuMemory>? gpus,
  }) async => (refuse: null, slower: null);
  @override
  Future<ImageGenerationSession> start(
    ImageGenerationSessionConfig config,
  ) async {
    started.add(config);
    return _RecordingSession();
  }
}

final class _RecordingSession implements ImageGenerationSession {
  @override
  String get modelVersion => 'SD 2.x';
  @override
  Future<List<GeneratedImage>?> generate(
    ImageGenerationSessionRequest request,
    void Function(int step, int steps) onProgress,
  ) => throw UnimplementedError('no inference');
  @override
  void cancel() => throw UnimplementedError('no inference');
  @override
  Future<void> dispose() async {}
}
