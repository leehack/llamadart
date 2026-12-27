import '../../backends/stable_diffusion/stable_diffusion_runtime_status.dart';
import '../exceptions.dart';
import '../models/download/model_download_manager.dart';
import '../models/model_file_store.dart';
import '../models/model_load_options.dart';
import '../models/model_source.dart';
import 'image_upscale_events.dart';
import 'image_upscale_request.dart';
import 'image_upscaler_model.dart';

/// Identifies the model selected by the upscaler.
typedef ImageUpscalerInfo = ({String architecture, int scale});

/// Byte budget and its source.
typedef ImageUpscalerMemoryBudget = ({int bytes, String source});

/// Supplies the native upscaler session and its platform services.
abstract interface class ImageUpscalerDriver {
  /// The runtime can only be qualified for a specific host ABI.
  String get target;

  /// Probes the bundled runtime without blocking the caller.
  Future<StableDiffusionRuntimeStatus> probe();

  /// Resolves one model to a local file.
  Future<String> resolveFile(
    ModelSource source,
    ModelFileStore store,
    ModelLoadOptions download,
    ModelDownloadProgressCallback? onProgress,
  );

  /// Returns the byte length of a regular file, or null.
  int? fileSize(String path);

  /// Returns the host or Metal budget.
  ImageUpscalerMemoryBudget? budget({required bool metal});

  /// Creates a session with the selected device and an explicit tile size.
  Future<ImageUpscalerSession> start(
    String path,
    String backend,
    ImageUpscalerParams params,
  );
}

/// The native upscaler held by its worker.
abstract interface class ImageUpscalerSession {
  /// Latest accepted metadata read at creation or after a successful upscale.
  ImageUpscalerInfo get info;

  /// Runs a request. Null indicates native cancellation.
  Future<ImageUpscaleResult?> upscale(
    ImageUpscaleRequest request,
    void Function(ImageUpscaleProgressEvent) onProgress,
  );

  /// Requests cancellation of the active operation.
  void cancel();

  /// Frees the model and waits for the worker to exit.
  Future<void> dispose();
}

/// Refuses a model family or scale outside the target's supported scope.
void requireSupportedUpscaler(ImageUpscalerInfo info, String target) {
  final family = info.architecture;
  if (family != 'esrgan' && family != 'mosr') {
    throw LlamaUnsupportedException(
      'Image upscaling on $target does not support the '
      '${family.isEmpty ? 'unknown' : family} model family.',
    );
  }
  if (family == 'mosr' && target != 'macos-arm64') {
    throw LlamaUnsupportedException(
      'PixelShuffle MoSR upscaling on $target is unavailable. '
      'MoSR requires macOS arm64 CPU or Metal.',
    );
  }
  if (info.scale <= 0) {
    throw LlamaUnsupportedException(
      'Image upscaling on $target requires a known scale for $family.',
    );
  }
}

/// Internal platform substitution for public API tests.
ImageUpscalerDriver? debugImageUpscalerDriverOverride;
