import 'dart:async';

import '../../backends/stable_diffusion/stable_diffusion_runtime_status.dart';
import '../engine/engine_capabilities.dart';
import '../engine/llamadart_engine.dart';
import '../exceptions.dart';
import '../models/config/compute_device.dart';
import '../models/download/model_download_manager.dart';
import '../models/model_file_store.dart';
import '../models/model_load_options.dart';
import '../models/model_source.dart';
import 'image_upscale_events.dart';
import 'image_upscale_request.dart';
import 'image_upscaler_driver.dart';
import 'image_upscaler_driver_stub.dart'
    if (dart.library.io) 'image_upscaler_driver_io.dart'
    as platform;
import 'image_upscaler_model.dart';

/// Runtime and model capabilities of [ImageUpscalerEngine].
final class ImageUpscalerCapabilities implements EngineCapabilities {
  @override
  final bool isSupported;

  @override
  final String? unsupportedReason;

  @override
  final String? backendName;

  /// Devices reported by the native runtime.
  final List<String> deviceNames;

  /// Version of the stable-diffusion.cpp runtime.
  final String? runtimeVersion;

  /// The detected model family, after a model has been loaded.
  final String? architecture;

  /// The latest confirmed model scale, from load or a successful upscale.
  final int? scale;

  /// The largest accepted input tile edge in pixels, or null if unsupported.
  final int? maxTileSize;

  /// Whether active tasks accept cooperative cancellation.
  bool get supportsCancellation => isSupported;

  /// Whether tiled passes can report tile progress.
  bool get supportsTileProgress => isSupported;

  const ImageUpscalerCapabilities._({
    required this.isSupported,
    this.unsupportedReason,
    this.backendName,
    this.deviceNames = const [],
    this.runtimeVersion,
    this.architecture,
    this.scale,
    this.maxTileSize,
  });
}

/// A cancellable upscale operation.
final class ImageUpscaleTask {
  ImageUpscaleTask._(this._onCancel);

  final void Function() _onCancel;
  final _events = StreamController<ImageUpscaleEvent>();
  final _done = Completer<ImageUpscaleCompletion>();
  bool _cancelled = false;

  /// A single-subscription stream of tile progress and, on success, a result.
  /// Cancellation and errors are available through [done].
  Stream<ImageUpscaleEvent> get events => _events.stream;

  /// The terminal outcome. This future never completes with an error.
  Future<ImageUpscaleCompletion> get done => _done.future;

  /// The result or a typed error, including [LlamaStateException] on cancel.
  Future<ImageUpscaleResult> get result => _result;

  late final Future<ImageUpscaleResult> _result = done.then(
    (completion) => switch (completion.state) {
      ImageUpscaleCompletionState.completed => completion.result!,
      ImageUpscaleCompletionState.failed => throw completion.error!,
      ImageUpscaleCompletionState.cancelled => throw LlamaStateException(
        'Image upscaling was cancelled.',
      ),
    },
  );

  /// Whether the task has been asked to stop.
  bool get isCancellationRequested => _cancelled;

  /// Requests a stop at a tile or pass boundary. A tile already running
  /// cannot be interrupted. A large ESRGAN model took about 19 seconds for
  /// one 128-pixel tile on one CPU thread. Use a smaller tile for faster
  /// cancellation.
  void cancel() {
    if (_cancelled || _done.isCompleted) return;
    _cancelled = true;
    _onCancel();
  }
}

/// Preview on-device ESRGAN and PixelShuffle MoSR upscaling on macOS arm64
/// CPU and Metal, and Windows x64 and Linux x64 CPU and Vulkan.
///
/// PixelShuffle MoSR requires stable-diffusion-native v0.5.0-5 or later.
///
/// This engine owns its own model and runs one request at a time. Bundle the
/// opt-in stable_diffusion runtime before calling [load].
final class ImageUpscalerEngine
    implements LlamadartEngine<ImageUpscalerCapabilities> {
  ImageUpscalerEngine._(
    this._session,
    this._capabilities,
    this._modelPath,
    this._tileSize,
    this._weightBytes,
    this._driver,
    this._checkMemory,
  );

  final ImageUpscalerSession _session;
  ImageUpscalerCapabilities _capabilities;
  final String _modelPath;
  final int _tileSize;
  int _weightBytes;
  final ImageUpscalerDriver _driver;
  final bool _checkMemory;
  ImageUpscaleTask? _activeTask;
  Future<void>? _disposal;

  static const _upscalingTargets = {
    'macos-arm64': (
      devices: {ComputeDevice.cpu, ComputeDevice.gpu},
      maxTileSize: 128,
    ),
    'windows-x64': (
      devices: {ComputeDevice.cpu, ComputeDevice.gpu},
      maxTileSize: 80,
    ),
    'linux-x64': (
      devices: {ComputeDevice.cpu, ComputeDevice.gpu},
      maxTileSize: 96,
    ),
  };

  static ImageUpscalerDriver get _platform =>
      debugImageUpscalerDriverOverride ?? platform.createImageUpscalerDriver();

  /// Probes the runtime and selected device without reading model files.
  static Future<ImageUpscalerCapabilities> checkRuntime({
    ComputeDevice device = ComputeDevice.auto,
  }) async {
    try {
      return await _probe(_platform, device);
    } on LlamaUnsupportedException catch (error) {
      return ImageUpscalerCapabilities._(
        isSupported: false,
        unsupportedReason: error.message,
      );
    }
  }

  static Future<ImageUpscalerCapabilities> _probe(
    ImageUpscalerDriver driver,
    ComputeDevice device, {
    bool forLoad = false,
  }) async {
    final target = _upscalingTargets[driver.target];
    if (target == null ||
        (device != ComputeDevice.auto && !target.devices.contains(device))) {
      throw LlamaUnsupportedException(
        'Image upscaling on ${driver.target} with ${device.name} is unavailable. '
        'ESRGAN and PixelShuffle MoSR require macOS arm64 CPU or Metal, or '
        'Windows x64 or Linux x64 CPU or Vulkan.',
      );
    }
    final status = await driver.probe();
    status.throwIfUnavailable();
    if (!status.supportsUpscalerV1) throw stableDiffusionUpscalerUnsupported();
    final names = List<String>.unmodifiable(status.devices.map((d) => d.name));
    final vulkan = driver.target != 'macos-arm64';
    final gpu = target.devices.contains(ComputeDevice.gpu)
        ? names
              .where(
                (name) => vulkan
                    ? name.toLowerCase().startsWith('vulkan')
                    : _isMetal(name),
              )
              .firstOrNull
        : null;
    if (device == ComputeDevice.gpu && gpu == null) {
      throw LlamaUnsupportedException(
        'Image upscaling on ${driver.target} requires a '
        '${vulkan ? 'Vulkan' : 'Metal'} GPU when ComputeDevice.gpu is '
        'requested, but the runtime reports none.',
      );
    }
    final backendName =
        device == ComputeDevice.cpu || (vulkan && device == ComputeDevice.auto)
        ? 'cpu'
        : gpu ?? 'cpu';
    if (forLoad &&
        status.gpuDeviceLost &&
        isStableDiffusionGpuDeviceName(backendName)) {
      throw stableDiffusionGpuDeviceLost();
    }
    return ImageUpscalerCapabilities._(
      isSupported: true,
      backendName: backendName,
      deviceNames: names,
      runtimeVersion: status.version,
      maxTileSize: target.maxTileSize,
    );
  }

  /// Resolves and validates a single weight file, then creates a session.
  /// The runtime reads the weight payload on the first upscale.
  /// A lost native GPU device throws [LlamaGpuDeviceLostException] for GPU
  /// loads. [ComputeDevice.cpu] remains available.
  static Future<ImageUpscalerEngine> load(
    ImageUpscalerModel model, {
    ImageUpscalerParams params = const ImageUpscalerParams(),
    ModelLoadOptions download = ModelLoadOptions.defaults,
    ModelDownloadProgressCallback? onProgress,
    ModelFileStore? store,
  }) async {
    if (params.threads < 0 || params.threads > 4096) {
      throw LlamaImageGenerationException(
        'Upscaler threads must be 0 (runtime default) or in 1..4096.',
      );
    }
    final requestedTileSize = params.tileSize;
    if (requestedTileSize != null &&
        (requestedTileSize < 16 || requestedTileSize > 128)) {
      throw LlamaImageGenerationException(
        'Upscaler tileSize must be in 16..128.',
      );
    }
    if (params.directConvolution) {
      throw LlamaUnsupportedException(
        'Direct convolution is unqualified for image upscaling.',
      );
    }
    if (model.source.format != null ||
        model.source.kind == ModelSourceKind.webFile) {
      throw LlamaUnsupportedException(
        'Image upscaling requires one local or remote weight file '
        'with ModelSource.format unset.',
      );
    }
    final source = model.source;
    _requireSingleWeightFile(source.fileName);
    final sourceUri = source.resolvedUri;
    if (sourceUri != null && sourceUri.pathSegments.isNotEmpty) {
      _requireSingleWeightFile(sourceUri.pathSegments.last);
    }
    final driver = _platform;
    final runtime = await _probe(driver, params.device, forLoad: true);
    final maxTileSize = runtime.maxTileSize!;
    final tileSize = requestedTileSize ?? maxTileSize;
    if (tileSize > maxTileSize) {
      throw LlamaUnsupportedException(
        'Image upscaling on ${driver.target} supports tileSize up to '
        '$maxTileSize pixels (requested $tileSize).',
      );
    }
    final path = await driver.resolveFile(
      source,
      store ?? ModelFileStore(),
      download,
      onProgress,
    );
    _requireSingleWeightFile(path);
    final weights = driver.fileSize(path);
    if (weights == null || weights == 0) {
      throw LlamaModelException(
        'The upscaler weights must be a nonempty file.',
      );
    }
    final backend = runtime.backendName!;
    if (params.checkMemory) {
      _checkBudget(
        'load the upscaler',
        _residentBytes(weights, tileSize),
        weights,
        driver.budget(metal: _isMetal(backend)),
      );
    }
    final session = await driver.start(
      path,
      backend,
      ImageUpscalerParams(
        device: params.device,
        threads: params.threads,
        tileSize: tileSize,
        directConvolution: params.directConvolution,
        checkMemory: params.checkMemory,
      ),
    );
    try {
      requireSupportedUpscaler(session.info, driver.target);
      return ImageUpscalerEngine._(
        session,
        ImageUpscalerCapabilities._(
          isSupported: true,
          backendName: backend,
          deviceNames: runtime.deviceNames,
          runtimeVersion: runtime.runtimeVersion,
          architecture: session.info.architecture,
          scale: session.info.scale,
          maxTileSize: maxTileSize,
        ),
        path,
        tileSize,
        weights,
        driver,
        params.checkMemory,
      );
    } catch (_) {
      await session.dispose();
      rethrow;
    }
  }

  static bool _isMetal(String backend) =>
      backend.toLowerCase().startsWith(RegExp('mtl|metal'));

  static void _requireSingleWeightFile(String name) {
    if (name.toLowerCase().endsWith('.json')) {
      throw LlamaUnsupportedException(
        'Image upscaling requires a single weight file. A JSON tensor '
        'index can reference multiple files.',
      );
    }
  }

  // See doc/image_upscaling.md for the measured peak-memory basis.
  static int _residentBytes(int weights, int tileSize) =>
      256 * 1024 * 1024 + weights * 3 + tileSize * tileSize * 32768;

  static void _checkBudget(
    String action,
    int bytes,
    int weights,
    ImageUpscalerMemoryBudget? budget,
  ) {
    if (budget != null && bytes > budget.bytes) {
      throw LlamaImageMemoryException(
        'Cannot $action within ${budget.source}.',
        requiredBytes: bytes,
        availableBytes: budget.bytes,
        weightBytes: weights,
        source: budget.source,
      );
    }
  }

  @override
  Future<ImageUpscalerCapabilities> get capabilities async => isDisposed
      ? const ImageUpscalerCapabilities._(
          isSupported: false,
          unsupportedReason: 'The ImageUpscalerEngine is disposed.',
        )
      : _capabilities;

  @override
  bool get isDisposed => _disposal != null;

  /// Starts an upscale. Throws synchronously for invalid output geometry,
  /// overlapping tasks or a disposed engine.
  ImageUpscaleTask startUpscale(ImageUpscaleRequest request) {
    if (isDisposed || _activeTask != null) {
      throw LlamaStateException(
        isDisposed
            ? 'The ImageUpscalerEngine is disposed.'
            : 'This ImageUpscalerEngine is already upscaling an image.',
      );
    }
    final size = imageUpscaleOutputSize(request, _capabilities.scale!);
    if (_checkMemory) {
      // The native session can still hold weights from before a file swap.
      final fileBytes = _driver.fileSize(_modelPath);
      if (fileBytes != null && fileBytes > _weightBytes) {
        _weightBytes = fileBytes;
      }
      // Reserve two float RGB frames for intermediate and output buffers.
      _checkBudget(
        'allocate the upscale output',
        _residentBytes(_weightBytes, _tileSize) + size.width * size.height * 24,
        _weightBytes,
        _driver.budget(metal: _isMetal(_capabilities.backendName!)),
      );
    }
    final task = ImageUpscaleTask._(_session.cancel);
    _activeTask = task;
    unawaited(_run(task, request));
    return task;
  }

  /// Upscales an image, or throws the task's typed error.
  ///
  /// A native out-of-memory status throws [LlamaImageOutOfMemoryException].
  /// GPU device loss throws [LlamaGpuDeviceLostException].
  Future<ImageUpscaleResult> upscale(ImageUpscaleRequest request) async =>
      startUpscale(request).result;

  Future<void> _run(ImageUpscaleTask task, ImageUpscaleRequest request) async {
    ImageUpscaleCompletion completion;
    try {
      final result = await _session.upscale(request, (progress) {
        if (!task._cancelled) task._events.add(progress);
      });
      final info = _session.info;
      if (_capabilities.scale != info.scale ||
          _capabilities.architecture != info.architecture) {
        _capabilities = ImageUpscalerCapabilities._(
          isSupported: true,
          backendName: _capabilities.backendName,
          deviceNames: _capabilities.deviceNames,
          runtimeVersion: _capabilities.runtimeVersion,
          architecture: info.architecture,
          scale: info.scale,
          maxTileSize: _capabilities.maxTileSize,
        );
      }
      if (task._cancelled || result == null) {
        completion = const ImageUpscaleCompletion.cancelled();
      } else {
        completion = ImageUpscaleCompletion.completed(result);
        task._events.add(ImageUpscaleFinalEvent(result));
      }
    } catch (error) {
      completion = ImageUpscaleCompletion.failed(
        error is LlamaException
            ? error
            : LlamaInferenceException('Image upscaling failed.'),
      );
    }
    _activeTask = null;
    unawaited(task._events.close());
    task._done.complete(completion);
  }

  /// Cancels the active task, waits for it to stop, and frees the model.
  /// An active tile runs to completion before the worker can stop. Use a
  /// smaller tile for faster disposal with a large model on a few CPU threads.
  ///
  /// Await disposal before a native host calls C `exit()`. On Linux Vulkan,
  /// stable-diffusion-native v0.5.0-5 or later waits for guarded GPU work at
  /// exit after driver discovery. Exiting during first discovery can still
  /// crash or hang.
  @override
  Future<void> dispose() {
    final existing = _disposal;
    if (existing != null) return existing;
    final disposal = Completer<void>();
    _disposal = disposal.future;
    disposal.complete(_dispose());
    return disposal.future;
  }

  Future<void> _dispose() async {
    final task = _activeTask;
    if (task != null) {
      task.cancel();
      await task.done;
    }
    await _session.dispose();
  }
}
