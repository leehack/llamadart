import 'dart:math';
import 'dart:typed_data';

import 'package:web/web.dart' show AbortController;

import '../../backends/stable_diffusion/stable_diffusion_runtime_status.dart';
import '../../backends/webgpu/webgpu_image_bridge.dart';
import '../exceptions.dart';
import '../models/download/model_download_manager.dart';
import '../models/model_file_store.dart';
import '../models/model_load_options.dart';
import '../models/model_source.dart';
import '../models/model_target_file.dart';
import 'generated_image.dart';
import 'image_generation_driver.dart';
import 'image_generation_model.dart';
import 'image_generation_request.dart';
import 'image_reference_editing_request.dart';

/// Creates the driver for the browser: the page's image generation bridge
/// (`LlamaWebGpuImageBridge`) running stable-diffusion.cpp on WebGPU in a
/// worker.
ImageGenerationDriver createImageGenerationDriver() =>
    _WebImageGenerationDriver();

final class _WebImageGenerationDriver implements ImageGenerationDriver {
  final Map<String, int> _sizes = <String, int>{};

  @override
  String get operatingSystem => 'web';

  @override
  bool get isMacosX64 => false;

  @override
  bool get isLinuxX64 => false;

  @override
  bool get isWindowsX64 => false;

  @override
  Future<StableDiffusionRuntimeStatus> probeInBackground() async {
    try {
      final capabilities = await (await WebGpuImageBridge.obtain()).probe();
      return StableDiffusionRuntimeStatus.available(
        version: capabilities.upstreamTag,
        commit: capabilities.upstreamCommit,
        supportsFullVaeDecodeOnWeb: capabilities.supportsFullVaeDecode,
        devices: [
          StableDiffusionDevice(
            name: 'WebGPU',
            description: capabilities.adapter,
          ),
        ],
      );
    } on LlamaUnsupportedException catch (reason) {
      return StableDiffusionRuntimeStatus.unavailable(reason);
    }
  }

  @override
  Future<List<String>> resolveFiles(
    List<ModelSource> sources, {
    required ModelFileStore store,
    required ModelLoadOptions download,
    ModelDownloadProgressCallback? onProgress,
    Map<int, int> knownSizes = const <int, int>{},
  }) async {
    if (sources.any((source) => source.isLocal)) {
      throw LlamaUnsupportedException(
        'Local image model paths are not supported on the web: the image '
        'bridge downloads each file into the browser (OPFS).',
      );
    }
    final urls = await resolveModelSourceUrls(
      sources,
      resolver: store.resolver,
      download: download,
      assetType: 'image model',
      allowCancelToken: true,
    );
    final bridge = await WebGpuImageBridge.obtain();
    final cancel = AbortController();
    final token = download.cancelToken;
    final stopListening = token == null
        ? () {}
        : listenForModelDownloadCancellation(token, () => cancel.abort());
    final sizes = <int, int>{};
    void report(int index, int received) {
      if (onProgress == null) return;
      var earlier = 0;
      for (var i = 0; i < index; i++) {
        earlier += sizes[i] ?? 0;
      }
      onProgress(
        ModelDownloadProgress(
          receivedBytes: earlier + received,
          totalBytes: sizes.length == urls.length
              ? sizes.values.fold<int>(0, (sum, size) => sum + size)
              : null,
        ),
      );
    }

    try {
      for (final (index, url) in urls.indexed) {
        if (token?.isCancelled ?? false) {
          throw LlamaStateException('Image model loading was cancelled.');
        }
        final int bytes;
        try {
          bytes = await bridge.prefetch(
            url,
            signal: cancel.signal,
            onProgress: (progress) {
              if (progress.total case final total?) sizes[index] = total;
              report(index, progress.loaded);
            },
          );
        } on WebGpuImageAborted {
          throw LlamaStateException('Image model loading was cancelled.');
        }
        if (token?.isCancelled ?? false) {
          throw LlamaStateException('Image model loading was cancelled.');
        }
        sizes[index] = bytes;
        report(index, bytes);
        _sizes[url] = bytes;
      }
    } finally {
      stopListening();
    }
    return urls;
  }

  @override
  int? fileSize(String path) => _sizes[path];

  @override
  Future<Uint8List> readFileRange(String path, int offset, int length) async {
    final bridge = await WebGpuImageBridge.obtain();
    // The bridge rejects a range that ends past the file.
    final end = min(offset + length, _sizes[path] ?? offset + length);
    final bytes = BytesBuilder(copy: false);
    for (var at = offset; at < end; at += webGpuImageBridgeMaxRangeBytes) {
      bytes.add(
        await bridge.readRange(
          path,
          at,
          min(end - at, webGpuImageBridgeMaxRangeBytes),
        ),
      );
    }
    return bytes.takeBytes();
  }

  @override
  Future<ImageGenerationMemoryLimits> memoryLimits(
    ImageGenerationComputeDevice device, {
    required bool runtimePicksGpu,
    List<StableDiffusionGpuMemory>? gpus,
  }) async => (refuse: null, slower: null);

  @override
  Future<List<StableDiffusionGpuMemory>?> readGpuMemory() async => null;

  @override
  Future<ImageGenerationSession> start(
    ImageGenerationSessionConfig config,
  ) async {
    final model = config.files['model'];
    final unsupported = [
      for (final role in config.files.keys)
        if (role != 'model' && role != 'taesd') role,
    ];
    if (model == null || unsupported.isNotEmpty) {
      throw LlamaUnsupportedException(
        'Image generation on the web loads one checkpoint and optionally a '
        'tiny autoencoder, not ${config.files.keys.join(', ')}.',
      );
    }
    final bridge = await WebGpuImageBridge.obtain();
    await bridge.load(model: model, taesd: config.files['taesd']);
    return _WebImageSession(bridge, config);
  }
}

final class _WebImageSession
    implements ImageGenerationSession, ImageRequestCheckSession {
  _WebImageSession(this._bridge, this._config);

  final WebGpuImageBridge _bridge;
  final ImageGenerationSessionConfig _config;
  AbortController? _running;

  // The bridge does not report the model family.
  @override
  String get modelVersion => '';

  @override
  void checkRequest(ImageGenerationSessionRequest request) {
    if (request.ipAdapter != null) {
      throw LlamaUnsupportedException(
        'IP-Adapter is unavailable on Web: the WebGPU image bridge '
        'does not run the IP-Adapter program.',
      );
    }
    if (request.sigmas != null) {
      throw LlamaUnsupportedException(
        'Custom sigmas are unavailable on Web: the WebGPU image bridge '
        'takes no custom schedule.',
      );
    }
    validateImageSamplingSelectors(
      request,
      samplers: imageLegacySamplers,
      schedulers: imageLegacySchedulers,
      modelVersion: modelVersion,
      backend: 'the WebGPU image bridge',
    );
    if (request.preview != null) {
      throw LlamaUnsupportedException(
        'Sampling previews are unavailable on Web: the WebGPU image bridge '
        'does not report sampling frames. Use an ordinary image request.',
      );
    }
    if (request.flowShift != null) {
      throw LlamaUnsupportedException(
        'ImageGenerationRequest.flowShift is not supported on the web: the '
        'image bridge takes no flow shift. Leave it unset.',
      );
    }
    if (request.references != null) {
      if (request.referenceRecipe == ImageReferenceEditingRecipe.flux2Klein) {
        throw LlamaUnsupportedException(
          'FLUX.2 klein reference editing is unavailable on Web. '
          'Use the macOS arm64 Metal runtime.',
        );
      }
      validateImageReferenceEditingRecipe(request, _config, modelVersion);
    }
  }

  @override
  Future<List<GeneratedImage>?> generate(
    ImageGenerationSessionRequest request,
    void Function(int step, int steps) onProgress,
  ) async {
    checkRequest(request);
    final running = _running = AbortController();
    try {
      final images = <GeneratedImage>[];
      for (var index = 0; index < request.count; index++) {
        if (running.signal.aborted) return null;
        final WebGpuImageResult image;
        try {
          image = await _bridge.generate(
            WebGpuImageRequest(
              prompt: request.prompt,
              negativePrompt: request.negativePrompt,
              width: request.width,
              height: request.height,
              seed: request.seed + index,
              steps: request.steps,
              cfgScale: request.guidanceScale,
              sampleMethod: _sampleMethod(request.sampler),
              scheduler: _scheduler(request.scheduler),
            ),
            signal: running.signal,
            onProgress: (progress) {
              if (progress.stage == 'sampling') {
                onProgress(progress.completed, progress.total);
              }
            },
          );
        } on WebGpuImageAborted {
          return null;
        }
        images.add(
          GeneratedImage(
            width: image.width,
            height: image.height,
            channels: image.channels,
            pixels: image.pixels,
          ),
        );
      }
      return images;
    } finally {
      if (identical(_running, running)) _running = null;
    }
  }

  @override
  void cancel() => _running?.abort();

  @override
  Future<void> dispose() => _bridge.dispose();
}

String? _sampleMethod(ImageGenerationSampler? sampler) => switch (sampler) {
  null => null,
  ImageGenerationSampler.euler => 'euler',
  ImageGenerationSampler.eulerAncestral => 'euler_a',
  ImageGenerationSampler.dpmpp2m => 'dpm++2m',
  ImageGenerationSampler.lcm => 'lcm',
  ImageGenerationSampler.dpmpp2mSde ||
  ImageGenerationSampler.heun ||
  ImageGenerationSampler.resMultistep => throw LlamaUnsupportedException(
    'Image sampler ${sampler.name} is unsupported by the WebGPU image bridge.',
  ),
};

String? _scheduler(ImageGenerationScheduler? scheduler) => switch (scheduler) {
  null => null,
  ImageGenerationScheduler.discrete => 'discrete',
  ImageGenerationScheduler.karras => 'karras',
  ImageGenerationScheduler.sgmUniform => 'sgm_uniform',
  ImageGenerationScheduler.simple => 'simple',
  ImageGenerationScheduler.ays ||
  ImageGenerationScheduler.beta => throw LlamaUnsupportedException(
    'Image scheduler ${scheduler.name} is unsupported by the WebGPU image bridge.',
  ),
};
