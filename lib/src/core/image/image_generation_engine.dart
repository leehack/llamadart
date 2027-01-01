import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import '../../backends/stable_diffusion/stable_diffusion_runtime_status.dart';
import '../../hook/native_release_pins.dart';
import '../engine/engine_capabilities.dart';
import '../engine/llamadart_engine.dart';
import '../exceptions.dart';
import '../llama_logger.dart';
import '../models/config/compute_device.dart';
import '../models/download/model_download_manager.dart';
import '../models/model_format.dart';
import '../models/model_load_options.dart';
import '../models/model_resolver.dart';
import '../models/model_source.dart';
import '../models/model_file_store.dart';
import 'generated_image.dart';
import 'image_control_net_request.dart';
import 'image_editing_request.dart';
import 'image_generation_driver.dart';
import 'image_generation_driver_stub.dart'
    if (dart.library.io) 'image_generation_driver_io.dart'
    if (dart.library.js_interop) 'image_generation_driver_web.dart';
import 'image_generation_events.dart';
import 'image_generation_model.dart';
import 'image_generation_progress.dart';
import 'image_generation_request.dart';
import 'image_generation_web_policy.dart';
import 'image_hires_fix_request.dart';
import 'image_ip_adapter_request.dart';
import 'image_lora.dart';
import 'image_reference_editing_request.dart';
import 'image_model_classifier.dart';
import 'image_model_metal_preflight.dart';
import 'image_model_params.dart';
import 'image_model_placement.dart';
import 'image_preview_request.dart';
import 'local_diffusers_model.dart';
import 'local_diffusers_stub.dart'
    if (dart.library.io) '../../platform/io/local_diffusers_io.dart';
import 'local_image_set_model.dart';
import 'local_image_set_stub.dart'
    if (dart.library.io) '../../platform/io/local_image_set_io.dart';

/// Image-generation support of the runtime, from
/// `ImageGenerationEngine.checkRuntime`, and of a loaded engine, from
/// `ImageGenerationEngine.capabilities`.
class ImageGenerationCapabilities implements EngineCapabilities {
  /// Whether images can be generated.
  @override
  final bool isSupported;

  /// Actionable reason when [isSupported] is false.
  @override
  final String? unsupportedReason;

  /// Device the engine runs on, such as `MTL0`, `Vulkan0` or `CPU`. For
  /// `ImageGenerationEngine.checkRuntime`, the device `ComputeDevice.auto`
  /// would pick.
  @override
  final String? backendName;

  /// Every device the runtime reports, such as `MTL0`, `BLAS` and `CPU`.
  final List<String> deviceNames;

  /// stable-diffusion.cpp version of the bundled runtime.
  final String? runtimeVersion;

  /// Model family the runtime detected, such as `SD 2.x`; `null` before a
  /// model is loaded.
  final String? modelVersion;

  /// Whether a running generation can be cancelled.
  final bool supportsCancellation;

  /// Whether this engine was admitted using the bounded, verified local
  /// complete-checkpoint set recipe. False before load and after disposal.
  /// This does not imply Diffusers or image-editing support.
  final bool supportsLocalSafetensorsSets;

  /// Whether the loaded engine uses the qualified local Diffusers recipe.
  /// False before load and after disposal.
  final bool supportsLocalDiffusersDirectories;

  /// Whether the loaded model and runtime support [ImageEditingRequest] with
  /// an SD 1.x or SD 2.x full-VAE checkpoint on macOS CPU or Metal,
  /// or Windows x64 or Linux x64 CPU or Vulkan.
  /// False before load and for unqualified model, decoder, host or device
  /// recipes; ordinary text-to-image support is independent.
  final bool supportsImageEditing;

  /// Whether the loaded model holds a ControlNet and the runtime supports
  /// `ControlNetImageGenerationRequest` with it. False before load, for a
  /// model without a ControlNet, and after disposal.
  final bool supportsControlNet;

  /// Whether this engine can generate with its loaded classic or Plus SD 1.5
  /// IP-Adapter and CLIP ViT-H/14 reference encoder. The engine admits macOS
  /// arm64 CPU or Metal and Linux or Windows x64 CPU or Vulkan with the
  /// guarded program for the loaded adapter.
  /// False before load, after disposal and on Web.
  final bool supportsIpAdapter;

  /// Accepted types for the loaded ControlNet Union. Empty for an ordinary
  /// ControlNet, when no ControlNet is loaded, or after disposal.
  final Set<ImageControlNetType> supportedControlNetTypes;

  /// Whether the loaded model and runtime support
  /// `HiresFixImageGenerationRequest`. False before load, for unqualified
  /// model, decoder, host or device recipes, and after disposal.
  final bool supportsHiresFix;

  /// Whether the loaded model and runtime support
  /// `ReferenceImageEditingRequest`. False before load, for unqualified
  /// model, component, host or device recipes, and after disposal. The
  /// headers cannot tell FLUX.1 Kontext [dev] from FLUX.1 [dev], which has
  /// the same layout.
  final bool supportsReferenceImageEditing;

  /// Recipes accepted by the loaded model and runtime for
  /// [ReferenceImageEditingRequest]. Empty before load, after disposal,
  /// and when no recipe was verified. FLUX.2 klein requires the GPU
  /// component set and macOS arm64 Metal, Linux x64 Vulkan or Windows x64
  /// Vulkan. The desktop Vulkan path requires stable-diffusion-native v0.5.0-8
  /// or later with attention submission cuts and device-loss containment.
  final Set<ImageReferenceEditingRecipe> supportedReferenceEditingRecipes;

  /// Whether the model loaded with `ImageGenerationModel.loras` and a
  /// `LoraImageGenerationRequest` can apply them. False
  /// before load, for a model without adapters, and after disposal.
  final bool supportsLoras;

  /// Whether the loaded model, device and runtime can emit sampling previews.
  /// False before load, after disposal, and on Web.
  final bool supportsSamplingPreviews;

  /// Whether [CustomSigmaImageGenerationRequest] is supported by the loaded
  /// model and runtime. False before load, after disposal and on Web.
  final bool supportsCustomSigmas;

  /// Explicit samplers the loaded model and runtime honor. Empty before
  /// load and after disposal. Legacy requests still pass through regardless
  /// of whether the model reports those samplers here.
  final Set<ImageGenerationSampler> supportedSamplers;

  /// Explicit schedulers the loaded model and runtime honor. Empty before
  /// load and after disposal. Legacy requests still pass through regardless
  /// of whether the model reports those schedules here.
  final Set<ImageGenerationScheduler> supportedSchedulers;

  /// Maximum concurrent generations: one per process.
  final int maxConcurrentTasks;

  /// Creates a capability snapshot.
  const ImageGenerationCapabilities({
    required this.isSupported,
    this.unsupportedReason,
    this.backendName,
    this.deviceNames = const <String>[],
    this.runtimeVersion,
    this.modelVersion,
    this.supportsCancellation = false,
    this.supportsLocalSafetensorsSets = false,
    this.supportsLocalDiffusersDirectories = false,
    this.supportsImageEditing = false,
    this.supportsControlNet = false,
    this.supportsIpAdapter = false,
    this.supportedControlNetTypes = const {},
    this.supportsHiresFix = false,
    this.supportsReferenceImageEditing = false,
    this.supportedReferenceEditingRecipes = const {},
    this.supportsLoras = false,
    this.supportsSamplingPreviews = false,
    this.supportsCustomSigmas = false,
    this.supportedSamplers = const {},
    this.supportedSchedulers = const {},
    this.maxConcurrentTasks = 0,
  });
}

/// A cancellable image generation.
class ImageGenerationTask {
  final StreamController<ImageGenerationEvent> _events =
      StreamController<ImageGenerationEvent>();
  final Completer<ImageGenerationCompletion> _done =
      Completer<ImageGenerationCompletion>();
  final void Function() _onCancel;
  bool _cancelled = false;

  StreamController<ImageGenerationPreview>? _previews;
  void Function()? _pollPreview;

  ImageGenerationTask._(this._onCancel, {required bool preview}) {
    if (preview) {
      _previews = StreamController<ImageGenerationPreview>(
        sync: true,
        onListen: _schedulePreviewPoll,
        onResume: _schedulePreviewPoll,
      );
    }
  }

  void _schedulePreviewPoll() => scheduleMicrotask(() => _pollPreview?.call());

  bool get _wantsPreview {
    final previews = _previews;
    return !_cancelled &&
        !_done.isCompleted &&
        previews != null &&
        !previews.isClosed &&
        previews.hasListener &&
        !previews.isPaused;
  }

  void _addPreview(ImageGenerationPreview preview) {
    if (_wantsPreview) _previews!.add(preview);
  }

  /// Rough RGB projections made during sampling for an opted-in request.
  ///
  /// Subscribe once. Polling stops while the listener is paused or absent.
  /// The runtime keeps only the latest projection, so a listener can miss
  /// frames. The stream closes when the task ends and is empty for ordinary
  /// requests. Read [done] or [result] for the outcome.
  Stream<ImageGenerationPreview> get previews =>
      _previews?.stream ?? const Stream<ImageGenerationPreview>.empty();

  /// Progress events followed by one [ImageGenerationFinalEvent].
  ///
  /// Single-subscription. The stream carries progress only and never emits an
  /// error: a failed or cancelled task closes it without a final event, and
  /// [done] and [result] report why.
  Stream<ImageGenerationEvent> get events => _events.stream;

  /// Completes once the task succeeds, is cancelled, or fails. It never
  /// completes with an error.
  Future<ImageGenerationCompletion> get done => _done.future;

  /// The generated images.
  ///
  /// Throws the task's [LlamaException] when it fails, and
  /// [LlamaStateException] when it is cancelled. Await this future or attach
  /// an error handler as soon as you read it: a stored future that fails
  /// before it has a handler reports an uncaught async error.
  Future<ImageGenerationResult> get result => _result;

  late final Future<ImageGenerationResult> _result = done.then(
    (completion) => switch (completion.state) {
      ImageGenerationCompletionState.completed => completion.result!,
      ImageGenerationCompletionState.failed => throw completion.error!,
      ImageGenerationCompletionState.cancelled => throw LlamaStateException(
        'Image generation was cancelled.',
      ),
    },
  );

  /// Whether cancellation has been requested.
  bool get isCancellationRequested => _cancelled;

  /// Requests cancellation of this task. Calling this more than once, or
  /// after the task finished, is safe.
  ///
  /// The runtime stops before its next sampling step or before decoding, so
  /// the task can take up to one step to report
  /// [ImageGenerationCompletionState.cancelled].
  void cancel() {
    if (_cancelled || _done.isCompleted) {
      return;
    }
    _cancelled = true;
    _onCancel();
  }

  void _add(ImageGenerationEvent event) {
    if (!_events.isClosed) {
      _events.add(event);
    }
  }

  void _finish(ImageGenerationCompletion completion) {
    _pollPreview = null;
    unawaited(_events.close());
    // A synchronous preview listener can start a new generation from onDone.
    _done.complete(completion);
    final previews = _previews;
    if (previews != null) unawaited(previews.close());
  }
}

/// Experimental on-device text-to-image generation through the opt-in
/// stable_diffusion runtime (stable-diffusion.cpp).
///
/// The app must bundle the runtime by setting
/// `hooks.user_defines.llamadart.llamadart_native_runtimes` to `all` or to a
/// list naming `stable_diffusion`; a list replaces the default `llama_cpp`
/// and `litert_lm`. It runs on Android arm64 (CPU), iOS and macOS (Metal), and
/// Linux and Windows (CPU or Vulkan). On the web it runs on WebGPU in a
/// worker with the `web_setup --image` assets and cross-origin isolation, for
/// one checkpoint and an optional tiny autoencoder, without local paths or a
/// memory check. On other platforms [load] throws [LlamaUnsupportedException].
///
/// The model runs in a worker isolate, so the calling isolate stays
/// responsive. stable-diffusion.cpp reports progress through one
/// process-wide callback, so only one generation or model load can run at a
/// time; a second one throws [LlamaStateException]. The guard covers engines
/// in the same isolate; do not generate from engines in different isolates
/// at the same time.
///
/// The runtime's messages reach the handler of `LlamaLogging.configure` when
/// both of its levels admit them; a load takes the levels it finds. They
/// arrive after each load and generation and at [dispose], not while one
/// runs, and name model files by role. At the default levels the runtime
/// logs nothing, to stderr either.
///
/// ```dart
/// final engine = await ImageGenerationEngine.load(
///   ImageGenerationModel(
///     ModelSource.parse(
///       'hf://concedo/sdxs-512-tinySDdistilled-GGUF/'
///       'sdxs-512-tinySDdistilled_Q8_0.gguf',
///     ),
///   ),
///   onProgress: (progress) => print(progress.fraction),
/// );
/// try {
///   final result = await engine.generateImage(
///     const ImageGenerationRequest(
///       prompt: 'a red fox in autumn leaves',
///       steps: 1,
///       guidanceScale: 1,
///     ),
///   );
///   final png = result.images.first.toPng();
/// } finally {
///   await engine.dispose();
/// }
/// ```
class ImageGenerationEngine
    implements LlamadartEngine<ImageGenerationCapabilities> {
  static Object? _activeOperation;
  static Future<StableDiffusionRuntimeStatus>? _runningProbe;
  static final Random _seedRandom = Random();

  /// The loaded model, as passed to [load].
  final ImageGenerationModel model;

  /// The runtime settings the model was loaded with.
  final ImageModelParams params;

  /// The file in each role, as [load] detected or the model set it.
  final Map<ImageModelRole, ModelSource> roles;

  final ImageGenerationSession _session;
  final StableDiffusionRuntimeStatus _runtime;
  final String _backendName;
  final String _host;
  final String? _previewSetupRefusal;
  final ImageGenerationSessionConfig _config;
  ImageGenerationTask? _activeTask;
  Future<void>? _disposal;
  final bool _managedLocalSet;

  ImageGenerationEngine._(
    this.model,
    this.params,
    this.roles,
    this._session,
    this._runtime,
    this._backendName,
    this._host,
    this._previewSetupRefusal,
    this._config,
    this._managedLocalSet,
  );

  /// Probes the bundled runtime without loading a model.
  ///
  /// Reports unsupported when the runtime is not bundled, the platform or CPU
  /// is not supported, or a browser lacks the image bridge assets, WebGPU
  /// with `shader-f16`, cross-origin isolation, Workers or OPFS.
  ///
  /// The first probe in a process initializes the GPU backend. With an empty
  /// Metal shader cache that compiles ggml's Metal library: about 16 s on an
  /// M4 Max. macOS caches the compiled shaders across launches. On native
  /// platforms the probe runs in a short-lived isolate. On macOS the calling
  /// isolate can still pause while the probe first loads a newly copied
  /// runtime library. The longest observed pause on an M4 Max was about
  /// 3.5 s. Calls on this isolate, including [load], share a probe that is
  /// still running, and all of them get its result or its error.
  static Future<ImageGenerationCapabilities> checkRuntime() async =>
      _capabilitiesOf(
        await _probeRuntime(_driver),
        isMacosX64: _driver.isMacosX64,
      );

  static ImageGenerationCapabilities _capabilitiesOf(
    StableDiffusionRuntimeStatus status, {
    required bool isMacosX64,
  }) {
    final reason = status.unavailableReason;
    if (reason != null) {
      return ImageGenerationCapabilities(
        isSupported: false,
        unsupportedReason: reason.message,
      );
    }
    return ImageGenerationCapabilities(
      isSupported: true,
      backendName: _backendNameFor(
        ComputeDevice.auto,
        status.devices,
        isMacosX64: isMacosX64,
      ),
      deviceNames: [for (final device in status.devices) device.name],
      runtimeVersion: status.version,
      supportsCancellation: true,
      maxConcurrentTasks: 1,
    );
  }

  static Future<StableDiffusionRuntimeStatus> _probeRuntime(
    ImageGenerationDriver driver,
  ) {
    final running = _runningProbe;
    if (running != null) {
      return running;
    }
    late final Future<StableDiffusionRuntimeStatus> probe;
    probe = driver.probeInBackground().whenComplete(() {
      if (identical(_runningProbe, probe)) {
        _runningProbe = null;
      }
    });
    return _runningProbe = probe;
  }

  /// Loads [model] and returns a ready engine.
  ///
  /// Every file of [model] comes from its `ModelSource`, resolved like
  /// `LlamaEngine.load`: [store]'s resolver (by default
  /// [DefaultModelResolver]) resolves it, and its download manager (by
  /// default [DefaultModelDownloadManager]) checks a local file, or
  /// downloads a remote one into the model cache, resuming an interrupted
  /// download and reusing a cached file. Files resolve one at a time, main
  /// file first. [download] applies to every remote file: cache policy and
  /// directory, authentication, resume, retries and the cancel token. Local
  /// files take only the cancel token. Its bearer token and headers are never
  /// sent across hosts: when they are set and the remote files span more than
  /// one origin (scheme, host and port), the load throws
  /// [LlamaArgumentException] naming the origins before downloading from a
  /// second host.
  ///
  /// Each file's role then comes from its header (GGUF metadata and tensor
  /// names, or the safetensors header), unless the model sets it, so files
  /// can be listed in any order. The set needs exactly one checkpoint or
  /// diffusion model, at most one file per role, and a VAE or tiny
  /// autoencoder that decodes the diffusion model's latent channels.
  ///
  /// [ImageGenerationModel.localDiffusersDirectory] admits macOS arm64
  /// (CPU or Metal) and Linux and Windows x64 (CPU or Vulkan).
  ///
  /// GGUF and Safetensors load directly, including mixed components. See
  /// [ImageGenerationModel] for explicit PyTorch roles and layout limits;
  /// detecting a role does not qualify a model or its dtype for this device.
  ///
  /// [onProgress] reports the files together: `receivedBytes` counts every
  /// file resolved so far, including cached and local ones, plus the bytes
  /// of the current download; `totalBytes` is the combined size of all files
  /// once every size is known (from the start for local files, otherwise
  /// when each download starts), and `null` before.
  ///
  /// Weights load eagerly, so the first [generate] does not pay for them. The
  /// first GPU generation in a process still compiles GPU pipelines; see
  /// [warmUp].
  ///
  /// The runtime probe that comes first runs off the calling isolate, as in
  /// [checkRuntime]. It, the [params] checks and a check that every local
  /// file exists run before anything downloads.
  ///
  /// Before loading, when [ImageModelParams.checkMemory] is set and the
  /// device's memory is known, the model's estimated memory (a quarter more
  /// than its file sizes, plus 512 MiB) is compared with the memory
  /// available: on Android the larger of `MemAvailable` and half of physical
  /// memory less what the app already holds, `MemAvailable` on Linux, the
  /// app's remaining memory limit on iOS, and physical memory on macOS,
  /// capped on Metal by the GPU's recommended working set. A refusal throws
  /// [LlamaImageMemoryException] with the estimate and budget.
  ///
  /// On iOS and macOS Metal with the pinned stable_diffusion runtime,
  /// auto-fit can leave weights on disk. With auto-fit on and no
  /// modules assigned to the CPU, the check uses the working-memory estimate
  /// alone for refusal. It warns when keeping all weights resident would
  /// exceed the budget. The runtime decides which weights can stream.
  ///
  /// A Vulkan GPU does not bound a model by itself: the runtime keeps the
  /// weights that do not fit it in host memory, or on another GPU. A GPU's
  /// figure, asked off the calling isolate, is its free memory when its
  /// driver reports that and its total memory otherwise. A model above the
  /// figure of the GPU it computes on (with [ComputeDevice.auto] the
  /// discrete GPU with the most free memory, with [ComputeDevice.gpu] the
  /// first) loads, generates more slowly, and one `LlamaLogger` warning says
  /// so; on Linux it is refused only above the figures of all discrete GPUs
  /// plus `MemAvailable`. An integrated GPU on Linux gets `MemAvailable`
  /// alone. Windows, a GPU that does not report its
  /// memory and a load with the `SD_VK_DEVICE` environment variable set are
  /// never refused.
  ///
  /// [placement] moves the text encoders or the VAE to the CPU, caps the GPU
  /// memory the runtime uses and turns its automatic fit off; see
  /// [ImageModelPlacement]. The default leaves all of it to the runtime.
  ///
  /// [download]'s cancel token stops a download at once and is checked again
  /// after classification and after the native load; the native load itself
  /// cannot be interrupted, so a cancel during it takes effect when it
  /// returns, and the model it loaded is freed.
  ///
  /// The load is atomic: when it throws, no model stays loaded. Downloaded
  /// files stay in the model cache. Errors name files by position (the main
  /// file, component 1, ...) and role, not by path.
  ///
  /// Throws:
  /// - [LlamaUnsupportedException] when the runtime is unavailable (see
  ///   [checkRuntime]); on the web, for a request the image bridge cannot
  ///   honour (local paths, a CPU device, a non-default
  ///   [ImageModelPlacement] or a full-VAE checkpoint without full-VAE decode
  ///   support in the image bridge (bridge assets v0.1.100+)); when
  ///   [ComputeDevice.gpu] is requested and the runtime reports no GPU, or
  ///   [ComputeDevice.npu] is requested; when [download] sets
  ///   [ModelLoadOptions.sha256] for a model of more than one file (a
  ///   single file is verified against it); and when a source sets
  ///   [ModelSource.format] to [ModelFormat.liteRtLm]. Image files are
  ///   classified by their headers, so [ModelSource.format] is otherwise
  ///   unused here. Also when
  ///   [ImageModelParams.vaeDirectConvolution] is `true` on iOS with the
  ///   Metal backend, before any file is resolved or loaded. Full-VAE Metal
  ///   decoding on iOS is also refused unless the runtime splits graphs
  ///   (stable-diffusion-native v0.3.0-4 or later). Known full-VAEs are
  ///   rejected before native creation; tiny candidates require a native context policy that
  ///   preserves the intrinsic decoder through automatic source refreshes. Use
  ///   [ImageModelPlacement.vaeOnCpu] or [ComputeDevice.cpu] for other recipes,
  ///   including external tiny decoders. Tiling does not bypass this restriction.
  ///   Also, before
  ///   any file is resolved, for a [placement] other than the default on an
  ///   engine that runs on the CPU, and for
  ///   [ImageModelPlacement.maxGpuMemoryGiB] with
  ///   [ImageModelPlacement.autoFit] off, or on a GPU other than Metal when
  ///   the runtime reports no discrete GPU.
  /// - [LlamaGpuDeviceLostException] when the runtime has lost its GPU device
  ///   or loses it during a GPU load. [ComputeDevice.cpu] remains available.
  /// - [LlamaImageGenerationException] for invalid [params], including a
  ///   conditioning-cache capacity outside 0 through the signed 32-bit limit,
  ///   and for [ImageModelPlacement.maxGpuMemoryGiB] outside 1 through
  ///   [ImageModelPlacement.largestGpuMemoryGiB], before resolving model
  ///   files.
  /// - [LlamaImageMemoryException] when the estimate exceeds the memory
  ///   budget used by [ImageModelParams.checkMemory].
  /// - [LlamaModelException] when a file is missing, is not an image-model
  ///   component (such as a LoRA), shares a role with another file, or does
  ///   not match the diffusion model; when no file holds diffusion weights
  ///   (including a ControlNet loaded without a checkpoint); when the runtime
  ///   cannot load the model, with the reason the runtime logged when it logged
  ///   one; and what the download manager throws for a failed download.
  /// - [LlamaStateException] when [download]'s cancel token cancels the
  ///   load, and while another generation or load is running.
  /// - [LlamaUnsupportedException] for IP-Adapter outside its checkpoint,
  ///   encoder and runtime recipe, or off macOS arm64 CPU/Metal and Linux or
  ///   Windows x64 CPU/Vulkan. See [IpAdapterImageGenerationRequest].
  /// - [LlamaUnsupportedException] for a ControlNet outside a qualified
  ///   recipe or when the runtime cannot confirm the expected family and
  ///   loaded component. See [ControlNetImageGenerationRequest].
  /// - [LlamaUnsupportedException], [LlamaImageGenerationException], or
  ///   [LlamaModelException] for LoRA adapter load refusals. See
  ///   [ImageGenerationModel.loras] for the SD 1.x recipe on macOS arm64
  ///   CPU or Metal and Linux x64 or Windows x64 CPU or Vulkan.
  /// - [LlamaUnsupportedException] for FP8 GGUF/Safetensors weights on
  ///   Metal (including automatic Metal selection) when the runtime is older
  ///   than stable-diffusion-native v0.3.0-1; v0.3.0-1 and newer load them as
  ///   F16. The refusal comes before native context creation. Use
  ///   [ComputeDevice.cpu] or compatible non-FP8 weights there.
  ///   Uninspectable GGUF/Safetensors headers and ordinary JSON shard
  ///   indexes are also refused on Metal on such an older runtime because
  ///   their tensor dtypes cannot be checked.
  /// - [LlamaArgumentException] when [download] sets a bearer token or
  ///   headers for remote files on more than one origin.
  static Future<ImageGenerationEngine> load(
    ImageGenerationModel model, {
    ImageModelParams params = const ImageModelParams(),
    ImageModelPlacement placement = const ImageModelPlacement(),
    ModelLoadOptions download = ModelLoadOptions.defaults,
    ModelDownloadProgressCallback? onProgress,
    ModelFileStore? store,
  }) async {
    final driver = _driver;
    final platform = driver.operatingSystem;
    final isWeb = platform == 'web';
    final localDiffusers = model is LocalDiffusersModel ? model : null;
    if (isWeb) {
      checkWebLocalDiffusers(model);
    } else if (localDiffusers != null && !_supportsLocalDiffusersHost(driver)) {
      throw LlamaUnsupportedException(
        'Local Diffusers directories require macOS arm64 (CPU, Metal), '
        'Linux x64 (CPU, Vulkan), or Windows x64 (CPU, Vulkan). '
        'The current platform is ${_hostLabel(driver)}.',
      );
    }
    final runtime = await _probeRuntime(driver)
      ..throwIfUnavailable();
    if (isWeb) {
      checkWebImageLoad(
        model,
        params: params,
        placement: placement,
        download: download,
      );
    }
    final backendName = _backendNameFor(
      params.device,
      runtime.devices,
      isMacosX64: driver.isMacosX64,
    );
    if (runtime.gpuDeviceLost && isStableDiffusionGpuDeviceName(backendName)) {
      throw stableDiffusionGpuDeviceLost();
    }
    if (driver.isMacosX64 &&
        params.device == ComputeDevice.gpu &&
        _isMetal(backendName)) {
      LlamaLogger.instance.warning(
        'ComputeDevice.gpu runs image generation on Metal ($backendName) on '
        'macOS x86_64, where upstream ggml-metal can produce garbled output '
        'on Intel Macs with AMD GPUs '
        '(https://github.com/leehack/llamadart-native/issues/116). '
        'ComputeDevice.auto uses the CPU there.',
      );
    }
    if (params.vaeDirectConvolution == true &&
        driver.operatingSystem == 'ios' &&
        _isMetal(backendName)) {
      throw LlamaUnsupportedException(
        'ImageModelParams.vaeDirectConvolution: true is not supported on iOS '
        'with the Metal backend ($backendName): every VAE decode trips the '
        'GPU watchdog and returns a corrupt image '
        '(https://github.com/leehack/llamadart/issues/1044). Leave it null or '
        'set it to false, or load with ComputeDevice.cpu.',
      );
    }
    final conditioningCacheSize = switch (params) {
      ImageConditioningCacheParams(:final capacity) => capacity,
      _ => null,
    };
    if (conditioningCacheSize != null &&
        (conditioningCacheSize < 0 ||
            conditioningCacheSize > ImageConditioningCacheParams.maxCapacity)) {
      throw LlamaImageGenerationException(
        'ImageConditioningCacheParams.capacity must be from 0 to '
        '${ImageConditioningCacheParams.maxCapacity}.',
        conditioningCacheSize,
      );
    }
    if (params.threads < 0) {
      throw LlamaImageGenerationException(
        'ImageModelParams.threads must be 0 or greater.',
        params.threads,
      );
    }
    _checkPlacement(
      placement,
      params.device,
      backendName,
      runtime.devices,
      isMacosX64: driver.isMacosX64,
    );
    List<StableDiffusionGpuMemory>? gpus;
    var readGpus = false;
    if (placement.maxGpuMemoryGiB != null && !_isMetal(backendName)) {
      gpus = await driver.readGpuMemory();
      readGpus = true;
    }
    if (readGpus && gpus?.any((gpu) => !gpu.integrated) != true) {
      // Older runtimes missed integrated Vulkan GPUs when planning a budget.
      // Keep the guard until the newer planner is qualified on these devices.
      throw LlamaUnsupportedException(
        'ImageModelPlacement.maxGpuMemoryGiB needs a discrete GPU, and the '
        'stable_diffusion runtime reports $backendName as an integrated GPU '
        'with no discrete one, or does not report the GPU type (for example '
        'with SD_VK_DEVICE set): stable-diffusion-native v0.3.0-1 can abort '
        'the process when it computes there with a budget '
        '(https://github.com/leehack/stable-diffusion-native/issues/34). '
        'Drop maxGpuMemoryGiB.',
      );
    }
    final loras = model.loras;
    if (loras.isNotEmpty) {
      _checkLoraAdapters(loras);
      final qualifiedBackend = switch (platform) {
        'macos' =>
          !driver.isMacosX64 && (backendName == 'CPU' || _isMetal(backendName)),
        'linux' || 'windows' when driver.isLinuxX64 || driver.isWindowsX64 =>
          backendName == 'CPU' ||
              backendName.toLowerCase().startsWith('vulkan'),
        _ => false,
      };
      if (model is LocalImageSetModel ||
          localDiffusers != null ||
          model.components.isNotEmpty ||
          !qualifiedBackend ||
          !_isQualifiedRuntime(runtime) ||
          !runtime.supportsRequiredLorasV1) {
        throw _unsupportedLoras(backendName);
      }
    }
    ResolvedLocalDiffusersDirectory? diffusers;
    if (localDiffusers != null) {
      if (!_isV2RuntimeSource(runtime) ||
          !runtime.supportsUpscalerV1 ||
          !_supportsLocalDiffusersBackend(driver, backendName)) {
        final host = _hostLabel(driver);
        final backends = platform == 'macos' ? 'CPU or Metal' : 'CPU or Vulkan';
        throw LlamaUnsupportedException(
          'Local Diffusers directories require the qualified stable-diffusion-native '
          '$stableDiffusionReleaseTag runtime on $host $backends. '
          'The current backend is $backendName.',
        );
      }
      diffusers = await resolveLocalDiffusersDirectory(
        localDiffusers,
        options: download,
        supportsSdxl: runtime.supportsSdxlDiffusersV1,
        supportsFp16Variant: runtime.supportsDiffusersFp16V1,
        onProgress: onProgress,
      );
    }
    final localSet = model is LocalImageSetModel ? model : null;
    ({String indexPath, int totalBytes, String layoutSha256})? snapshot;
    final effectiveStore = store ?? ModelFileStore();
    if (localSet != null) {
      if (driver.operatingSystem != 'macos' ||
          backendName != 'CPU' ||
          params.device != ComputeDevice.cpu ||
          params.flashAttention != false ||
          params.vaeDirectConvolution != false ||
          !_isQualifiedRuntime(runtime)) {
        throw LlamaUnsupportedException(
          'Local checkpoint sets require the pinned stable_diffusion '
          '$stableDiffusionReleaseTag runtime on macOS CPU with explicit flash attention and direct VAE '
          'convolution off.',
        );
      }
      snapshot = await resolveLocalImageSet(
        localSet,
        store: effectiveStore,
        options: download,
        onProgress: onProgress,
      );
      if (download.cancelToken?.isCancelled ?? false) {
        throw LlamaStateException('Image model loading was cancelled.');
      }
      // A tensor-layout recipe, not a general architecture/completeness detector.
      if (snapshot.layoutSha256 !=
          'e5ae320534104044d4816a818df7129b9fd2d33d1262d18081adac95dee012fd') {
        throw LlamaUnsupportedException(
          'Local checkpoint sets currently require the qualified complete SD-Turbo F16/F32 tensor-layout recipe. Other families, layouts, tensor inventories and dtypes are unqualified.',
        );
      }
    }
    final sources = [
      snapshot == null ? model.source : ModelSource.path(snapshot.indexPath),
      for (final component in model.components) component.source,
    ];
    final loraSources = [for (final lora in loras) lora.source];
    if ([
      ...sources,
      ...loraSources,
    ].any((source) => source.format == ModelFormat.liteRtLm)) {
      throw LlamaUnsupportedException(
        'ImageGenerationEngine.load cannot load ModelFormat.liteRtLm files. '
        'Leave ModelSource.format unset for image models.',
      );
    }
    final explicitRoles = [
      model.role,
      for (final component in model.components) component.role,
    ];
    final knownSizes = <int, int>{
      for (final (index, source) in sources.indexed)
        if (source.isLocal)
          index:
              diffusers?.weightBytes ??
              snapshot?.totalBytes ??
              _fileSize(driver, index, source.path!),
      for (final (index, source) in loraSources.indexed)
        if (source.isLocal)
          sources.length + index: _loraFileSize(
            driver,
            loras[index].id,
            source.path!,
          ),
    };

    final List<String> paths;
    final List<String> loraPaths;
    try {
      final resolved = diffusers != null
          ? [diffusers.path]
          : snapshot != null
          ? [snapshot.indexPath]
          : await driver.resolveFiles(
              [...sources, ...loraSources],
              store: effectiveStore,
              download: download,
              onProgress: onProgress,
              knownSizes: knownSizes,
            );
      paths = resolved.sublist(0, sources.length);
      loraPaths = resolved.sublist(sources.length);
    } on LlamaModelException catch (error) {
      // The download manager names a local file by its path; image errors
      // name files by position. ModelLoadOptions.sha256 applies only to a
      // single (main) file.
      if (download.sha256 == null ||
          !error.message.startsWith('Checksum mismatch')) {
        rethrow;
      }
      throw LlamaModelException(
        'Checksum mismatch for ${describeImageModelFile(0)}: its SHA-256 '
        'does not match ModelLoadOptions.sha256.',
      );
    }
    void throwIfCancelled() {
      if (download.cancelToken?.isCancelled ?? false) {
        throw LlamaStateException('Image model loading was cancelled.');
      }
    }

    throwIfCancelled();
    await _checkLoraFiles(driver, loras, loraPaths);
    throwIfCancelled();
    // Container qualification covers text-to-image; decoder opt-ins need
    // independent evidence even though the snapshot has a full VAE.
    final assignment = snapshot != null || diffusers != null
        ? ImageModelAssignment(
            {ImageModelRole.checkpoint: 0},
            decodesWithTinyAutoencoder: diffusers?.usesTinyAutoencoder ?? false,
          )
        : await assignImageModelRoles([
            for (final (index, path) in paths.indexed)
              ImageModelFileInput(
                role: explicitRoles[index],
                read: (offset, length) =>
                    driver.readFileRange(path, offset, length),
              ),
          ]);
    throwIfCancelled();
    final adapterIndex = assignment.roles[ImageModelRole.ipAdapter];
    final visionIndex = assignment.roles[ImageModelRole.clipVision];
    final loadsIpAdapter = adapterIndex != null && visionIndex != null;
    if (loadsIpAdapter) {
      if (!_supportsIpAdapterHost(driver, backendName)) {
        throw LlamaUnsupportedException(
          'IP-Adapter requires macOS arm64 (CPU or Metal), Linux x64 or '
          'Windows x64 (CPU or Vulkan). The current host is '
          '${_hostLabel(driver)} with $backendName.',
        );
      }
      if (assignment.ipAdapterPlus) {
        if (!runtime.supportsIpAdapterPlusProgramV1) {
          throw stableDiffusionIpAdapterPlusUnsupported();
        }
      } else if (!runtime.supportsIpAdapterProgramV1) {
        throw LlamaUnsupportedException(
          'IP-Adapter requires stable-diffusion-native '
          '$stableDiffusionIpAdapterProgramRelease or later with the '
          'SD 1.x IP-Adapter program available.',
        );
      }
      if (!assignment.ipAdapterRecipeVerified) {
        throw LlamaUnsupportedException(
          'IP-Adapter requires exactly an SD 1.5 checkpoint with an '
          'embedded full VAE, a ${assignment.ipAdapterPlus ? 'Plus' : 'classic'} '
          'IP-Adapter and a CLIP ViT-H/14 '
          'vision encoder.',
        );
      }
    }
    if (isWeb) {
      checkWebImageAssignment(
        assignment,
        supportsFullVaeDecode: runtime.supportsFullVaeDecodeOnWeb,
      );
    }
    // Header proof of one SD checkpoint with its embedded full VAE; the
    // native load then has to report SD 1.x.
    final loraRecipeVerified =
        loras.isNotEmpty &&
        assignment.roles.length == 1 &&
        assignment.roles.containsKey(ImageModelRole.checkpoint) &&
        assignment.vaeTilingDecoderVerified &&
        !assignment.decodesWithTinyAutoencoder;
    if (loras.isNotEmpty && !loraRecipeVerified) {
      throw _unsupportedLoras(backendName);
    }
    final requiresIosTinyDecoder =
        driver.operatingSystem == 'ios' &&
        _isMetal(backendName) &&
        !placement.vaeOnCpu &&
        !runtime.splitsGraphsOnMetal;
    LlamaUnsupportedException
    unsupportedIosDecoder() => LlamaUnsupportedException(
      'Full-VAE decoding on iOS with the Metal backend ($backendName) is '
      'not supported on this runtime: repeated decodes can trip the GPU '
      'watchdog (https://github.com/leehack/llamadart/issues/1047). '
      'stable-diffusion-native v0.3.0-4 or later splits the graph and '
      'decodes a full VAE; this runtime does not. Otherwise GPU decoding '
      'requires an intrinsic SDXS tiny decoder and a selected runtime with '
      'the intrinsic tiny-decoder v1 context policy, so model refresh cannot '
      'switch to a full VAE. External tiny decoders can '
      'fall back to a full VAE. Use ImageModelPlacement(vaeOnCpu: true) '
      'or ComputeDevice.cpu for other recipes. VAE tiling does not '
      'bypass this restriction.',
    );
    if (requiresIosTinyDecoder &&
        (!runtime.supportsIntrinsicTinyDecoderV1 ||
            !assignment.decodesWithTinyAutoencoder ||
            assignment.roles.containsKey(ImageModelRole.taesd) ||
            assignment.roles.containsKey(ImageModelRole.vae) ||
            !_isQualifiedRuntime(runtime))) {
      throw unsupportedIosDecoder();
    }
    if (_isMetal(backendName) && !runtime.loadsFp8AsF16OnMetal) {
      final weightPaths =
          diffusers?.weightFiles.values.map((file) => file.path) ?? paths;
      for (final (index, path) in weightPaths.indexed) {
        await validateImageModelMetalDtypes(
          (offset, length) => driver.readFileRange(path, offset, length),
          name: diffusers == null
              ? describeImageModelFile(index)
              : 'Diffusers component ${index + 1}',
          isJsonIndex: path.endsWith('.json'),
        );
      }
      throwIfCancelled();
    }
    final vaeDirectConvolution =
        params.vaeDirectConvolution ??
        _vaeDirectConvolutionByDefault(
          backendName,
          tinyAutoencoder: assignment.decodesWithTinyAutoencoder,
        );
    final loadsControlNet = assignment.roles.containsKey(
      ImageModelRole.controlNet,
    );
    final sd1ControlNetVerified =
        loadsControlNet &&
        driver.operatingSystem == 'macos' &&
        backendName == 'CPU' &&
        _isQualifiedRuntime(runtime) &&
        assignment.controlNetRecipeVerified &&
        params.flashAttention == false &&
        !vaeDirectConvolution;
    final unionTypeCount = assignment.sdxlUnionControlNetTypeCount;
    final sdxlUnionVerified =
        unionTypeCount == 6 &&
        driver.operatingSystem == 'macos' &&
        !driver.isMacosX64 &&
        (backendName == 'CPU' || _isMetal(backendName)) &&
        _isV2RuntimeSource(runtime);
    final controlNetRecipeVerified = sd1ControlNetVerified || sdxlUnionVerified;
    if (loadsControlNet && !controlNetRecipeVerified) {
      throw LlamaUnsupportedException(
        'Loading a ControlNet requires the pinned stable_diffusion '
        '$stableDiffusionReleaseTag runtime and two compatible files with '
        'readable Safetensors or GGUF headers. Use an SD 1.x checkpoint '
        'with its full VAE and an original-layout SD 1.x ControlNet on '
        'macOS CPU with flashAttention and vaeDirectConvolution disabled, '
        'or an SDXL Base checkpoint with its full VAE and a six-type SDXL '
        'ControlNet Union on macOS arm64 CPU or Metal.',
      );
    }
    var weightBytes = diffusers?.weightBytes ?? snapshot?.totalBytes ?? 0;
    final estimateFp8AsF16 =
        _isMetal(backendName) && runtime.loadsFp8AsF16OnMetal;
    if (diffusers != null) {
      if (params.checkMemory) {
        for (final MapEntry(key: role, value: file)
            in diffusers.weightFiles.entries) {
          Future<Uint8List> read(int offset, int length) =>
              driver.readFileRange(file.path, offset, length);
          weightBytes += await imageModelFp8ExtraBytes(
            read,
            estimateNonLookupAsF16: estimateFp8AsF16,
          );
          weightBytes -= await imageModelF32ConvolutionSavedBytes(
            read,
            fileBytes: file.size,
            diffusersRole: role,
          );
          throwIfCancelled();
        }
      }
    } else if (snapshot == null) {
      final checkpoint = assignment.roles[ImageModelRole.checkpoint];
      for (final (index, path) in paths.indexed) {
        final fileBytes = _fileSize(driver, index, path);
        weightBytes += fileBytes;
        if (params.checkMemory) {
          Future<Uint8List> read(int offset, int length) =>
              driver.readFileRange(path, offset, length);
          weightBytes += await imageModelFp8ExtraBytes(
            read,
            estimateNonLookupAsF16: estimateFp8AsF16,
          );
          if (index == checkpoint) {
            weightBytes -= await imageModelF32ConvolutionSavedBytes(
              read,
              fileBytes: fileBytes,
            );
          }
          throwIfCancelled();
        }
      }
    }
    for (final (index, path) in loraPaths.indexed) {
      weightBytes += _loraFileSize(driver, loras[index].id, path);
    }
    final runtimePicksGpu =
        params.device == ComputeDevice.auto && placement.autoFit;
    if (params.checkMemory) {
      final memoryDevice = switch (backendName) {
        _ when _isMetal(backendName) => ImageGenerationComputeDevice.metal,
        _ when isStableDiffusionGpuDeviceName(backendName) =>
          ImageGenerationComputeDevice.otherGpu,
        _ => ImageGenerationComputeDevice.cpu,
      };
      // The budget read predates any download, so refresh free memory then.
      if (memoryDevice == ImageGenerationComputeDevice.otherGpu &&
          (!readGpus || sources.any((source) => !source.isLocal))) {
        gpus = await driver.readGpuMemory();
        readGpus = true;
      }
      _checkMemory(
        weightBytes,
        await driver.memoryLimits(
          memoryDevice,
          runtimePicksGpu: runtimePicksGpu,
          gpus: gpus,
        ),
        // The RunPlan carry can stream automatic GPU components on Apple.
        // CPU-assigned weights cannot use that fallback, and a single
        // checkpoint can contain both CPU and GPU components.
        mayStreamWeightsFromDisk:
            memoryDevice == ImageGenerationComputeDevice.metal &&
            (driver.operatingSystem == 'ios' ||
                driver.operatingSystem == 'macos') &&
            stableDiffusionMayStreamWeightsFromDisk(
              stableDiffusionReleaseTag,
            ) &&
            _isV2RuntimeSource(runtime) &&
            placement.autoFit &&
            !placement.textEncoderOnCpu &&
            !placement.vaeOnCpu,
      );
    }
    if (params.flashAttention == null &&
        backendName.toLowerCase().startsWith('vulkan') &&
        !readGpus) {
      gpus = await driver.readGpuMemory();
      throwIfCancelled();
    }
    final flashAttention =
        params.flashAttention ??
        _flashAttentionByDefault(
          backendName,
          gpus,
          runtimePicksGpu: runtimePicksGpu,
        );
    final files = <String, String>{
      for (final MapEntry(key: role, value: index) in assignment.roles.entries)
        ?_runtimeRoleNames[role]: paths[index],
    };

    final previewSetupRefusal = diffusers != null
        ? 'Sampling previews are unavailable for local Diffusers directories.'
        : _samplingPreviewSetupRefusal(
            driver,
            runtime,
            backendName,
            files,
            hasLoras: loras.isNotEmpty,
            taesdHeaderVerified: assignment.vaeTilingDecoderVerified,
          );
    final operation = _acquireOperation();
    try {
      final referenceComponentsOnGpu =
          !placement.textEncoderOnCpu && !placement.vaeOnCpu;
      final config = ImageGenerationSessionConfig(
        files: files,
        ipAdapterFiles: loadsIpAdapter
            ? (adapter: paths[adapterIndex], vision: paths[visionIndex])
            : null,
        ipAdapterPlus: assignment.ipAdapterPlus,
        prediction: diffusers?.prediction,
        requiresIntrinsicTinyDecoderV1: requiresIosTinyDecoder,
        backend: _backendAssignment(switch (params.device) {
          ComputeDevice.cpu => 'cpu',
          ComputeDevice.gpu => 'gpu',
          ComputeDevice.auto || ComputeDevice.npu =>
            // Preserve the already selected CPU fallback at the worker
            // boundary; FP8 inspection never changes device selection.
            backendName.toUpperCase() == 'CPU' ? 'cpu' : null,
        }, placement),
        threads: params.threads,
        conditioningCacheSize: conditioningCacheSize,
        maxGpuMemoryGiB: placement.maxGpuMemoryGiB,
        autoFit: placement.autoFit,
        controlNetRecipeVerified: controlNetRecipeVerified,
        controlNetUnionTypes: sdxlUnionVerified
            ? Set.unmodifiable(ImageControlNetType.values)
            : const {},
        imageEditingRecipeVerified:
            ((platform == 'macos' &&
                    (backendName == 'CPU' || _isMetal(backendName)) &&
                    _isQualifiedRuntime(runtime)) ||
                ((driver.isLinuxX64 || driver.isWindowsX64) &&
                    (backendName == 'CPU' ||
                        backendName.toLowerCase().startsWith('vulkan')) &&
                    _isV2RuntimeSource(runtime))) &&
            assignment.vaeTilingDecoderVerified &&
            !assignment.decodesWithTinyAutoencoder &&
            assignment.roles.length == 1 &&
            assignment.roles.containsKey(ImageModelRole.checkpoint),
        vaeTilingRecipeVerified:
            _isQualifiedRuntime(runtime) &&
            assignment.vaeTilingDecoderVerified &&
            assignment.roles.containsKey(ImageModelRole.checkpoint) &&
            assignment.roles.keys.every(
              (role) =>
                  role == ImageModelRole.checkpoint ||
                  role == ImageModelRole.taesd,
            ) &&
            (backendName == 'CPU' || _isMetal(backendName)),
        hiresFixRecipeVerified:
            driver.operatingSystem == 'macos' &&
            (backendName == 'CPU' || _isMetal(backendName)) &&
            _isQualifiedRuntime(runtime) &&
            assignment.vaeTilingDecoderVerified &&
            !assignment.decodesWithTinyAutoencoder &&
            assignment.roles.length == 1 &&
            assignment.roles.containsKey(ImageModelRole.checkpoint),
        verifiedReferenceEditingRecipe: switch (referenceComponentsOnGpu) {
          true
              when assignment.flux2KleinReferenceEditingRecipeVerified &&
                  _isV2RuntimeSource(runtime) &&
                  _supportsKleinReferenceEditingHost(driver, backendName) &&
                  (_isMetal(backendName) ||
                      runtime.supportsVulkanAttentionSplitV1) =>
            ImageReferenceEditingRecipe.flux2Klein,
          true
              when driver.operatingSystem == 'macos' &&
                  _isMetal(backendName) &&
                  _isQualifiedKontextRuntime(runtime) &&
                  assignment.fluxKontextRecipeVerified =>
            ImageReferenceEditingRecipe.fluxKontext,
          _ => null,
        },
        seamlessRecipeVerified:
            diffusers == null &&
            assignment.decodesWithTinyAutoencoder &&
            assignment.roles.length == 1 &&
            assignment.roles.containsKey(ImageModelRole.checkpoint) &&
            (backendName == 'CPU' || _isMetal(backendName)),
        flashAttention: flashAttention,
        vaeDirectConvolution: vaeDirectConvolution,
        loras: {
          for (final (index, lora) in loras.indexed) lora.id: loraPaths[index],
        },
        loraRecipeVerified: loraRecipeVerified,
        previewRecipeVerified: previewSetupRefusal == null,
      );
      if (diffusers != null) {
        await diffusers.recheck();
        throwIfCancelled();
      }
      final session = await driver.start(config);
      if (diffusers != null &&
          session.modelVersion != diffusers.expectedModelVersion) {
        await session.dispose();
        throw LlamaUnsupportedException(
          'The local Diffusers directory did not load as the qualified '
          '${diffusers.expectedModelVersion} family.',
        );
      }
      // Retain a driver-boundary check in addition to the native context
      // policy, which must remain effective after every source refresh.
      if (requiresIosTinyDecoder &&
          session.modelVersion != 'SDXS (512-DS)' &&
          session.modelVersion != 'SDXS (09)') {
        await session.dispose();
        throw unsupportedIosDecoder();
      }
      if (loadsControlNet &&
          (!supportsImageControlNetRecipe(config, session.modelVersion) ||
              !_supportsControlNet(session))) {
        await session.dispose();
        throw LlamaUnsupportedException(
          'The model did not load as the qualified '
          '${sdxlUnionVerified ? 'SDXL Union' : 'SD 1.x'} ControlNet recipe: '
          'the runtime detected ${session.modelVersion.isEmpty ? 'no model family' : session.modelVersion} '
          'or does not report the loaded ControlNet and its errors.',
        );
      }
      if (loadsIpAdapter &&
          (!supportsImageIpAdapterRecipe(config, session.modelVersion) ||
              !_supportsIpAdapter(session))) {
        await session.dispose();
        throw LlamaUnsupportedException(
          'The runtime did not load the SD 1.x family with its IP-Adapter program.',
        );
      }
      if (loras.isNotEmpty &&
          (session.modelVersion != 'SD 1.x' || !_supportsLoras(session))) {
        await session.dispose();
        throw LlamaUnsupportedException(
          'The model did not load as the qualified SD 1.x LoRA recipe: the '
          'runtime detected ${session.modelVersion.isEmpty ? 'no model family' : session.modelVersion}, '
          'or cannot fail a generation whose adapter applies no tensor.',
        );
      }
      if (snapshot != null && session.modelVersion != 'SD 2.x') {
        await session.dispose();
        throw LlamaUnsupportedException(
          'The verified local checkpoint set did not load as the qualified native SD 2.x recipe.',
        );
      }
      if (download.cancelToken?.isCancelled ?? false) {
        // The native load cannot be interrupted; free what it allocated so
        // a cancelled load leaves nothing loaded.
        await session.dispose();
        throwIfCancelled();
      }
      return ImageGenerationEngine._(
        model,
        params,
        Map<ImageModelRole, ModelSource>.unmodifiable({
          for (final MapEntry(key: role, value: index)
              in assignment.roles.entries)
            role: snapshot == null ? sources[index] : model.source,
        }),
        session,
        runtime,
        backendName,
        _hostLabel(driver),
        previewSetupRefusal,
        config,
        snapshot != null,
      );
    } finally {
      _releaseOperation(operation);
    }
  }

  /// Support of this engine and its loaded model; unsupported once
  /// disposed. Never throws.
  ///
  /// It changes only when the engine is disposed, so a Flutter app can read
  /// it once after [load] and keep it in its state.
  @override
  Future<ImageGenerationCapabilities> get capabilities async {
    if (_disposal != null) {
      return const ImageGenerationCapabilities(
        isSupported: false,
        unsupportedReason: 'The ImageGenerationEngine is disposed.',
      );
    }
    final supportsControlNet =
        supportsImageControlNetRecipe(_config, _session.modelVersion) &&
        _supportsControlNet(_session);
    final referenceRecipe = supportedImageReferenceEditingRecipe(
      _config,
      _session.modelVersion,
    );
    final referenceRecipes =
        referenceRecipe != null && _supportsReferenceImageEditing(_session)
        ? Set.unmodifiable([referenceRecipe])
        : const <ImageReferenceEditingRecipe>{};
    return ImageGenerationCapabilities(
      isSupported: true,
      backendName: _backendName,
      deviceNames: [for (final device in _runtime.devices) device.name],
      runtimeVersion: _runtime.version,
      modelVersion: _session.modelVersion,
      supportsCancellation: true,
      supportsLocalSafetensorsSets: _managedLocalSet,
      supportsLocalDiffusersDirectories: model is LocalDiffusersModel,
      supportsImageEditing:
          supportsImageEditingRecipe(_config, _session.modelVersion) &&
          switch (_session) {
            ImageEditingSession editing => editing.supportsImageEditing,
            _ => false,
          },
      supportsControlNet: supportsControlNet,
      supportsIpAdapter:
          supportsImageIpAdapterRecipe(_config, _session.modelVersion) &&
          _supportsIpAdapter(_session),
      supportedControlNetTypes: supportsControlNet
          ? _config.controlNetUnionTypes
          : const {},
      supportsHiresFix:
          _config.hiresFixRecipeVerified &&
          imageHiresFixModelVersions.contains(_session.modelVersion) &&
          _supportsHiresFix(_session),
      supportsReferenceImageEditing: referenceRecipes.isNotEmpty,
      supportedReferenceEditingRecipes: referenceRecipes,
      supportsLoras:
          _config.loraRecipeVerified &&
          _session.modelVersion == 'SD 1.x' &&
          _supportsLoras(_session),
      supportsSamplingPreviews: _supportsSamplingPreviews,
      supportsCustomSigmas: _supportsCustomSigmas,
      supportedSamplers: _supportedSamplers,
      supportedSchedulers: _supportedSchedulers,
      maxConcurrentTasks: 1,
    );
  }

  Set<ImageGenerationSampler> get _supportedSamplers => switch (_session) {
    ImageSamplingSelectorsSession session => Set.unmodifiable(
      session.supportedSamplers.intersection(
        supportedImageSamplersForModel(_session.modelVersion),
      ),
    ),
    _ => imageLegacySamplers,
  };

  bool get _supportsCustomSigmas => switch (_session) {
    ImageCustomSigmasSession session =>
      session.supportsCustomSigmas &&
          supportsImageCustomSigmasForModel(_session.modelVersion),
    _ => false,
  };

  Set<ImageGenerationScheduler> get _supportedSchedulers => switch (_session) {
    ImageSamplingSelectorsSession session => Set.unmodifiable(
      session.supportedSchedulers.intersection(
        supportedImageSchedulersForModel(
          _session.modelVersion,
          guardsAys: _runtime.supportsAysSchedulerGuardV1,
        ),
      ),
    ),
    _ => imageLegacySchedulers,
  };

  bool get _supportsSamplingPreviews =>
      _config.previewRecipeVerified &&
      _runtime.supportsSamplingPreviewsV1 &&
      imagePreviewModelSupportsRecipe(
        _session.modelVersion,
        hasSeparateDecoder: _config.files.containsKey('taesd'),
      ) &&
      switch (_session) {
        ImagePreviewSession session => session.supportsSamplingPreviews,
        _ => false,
      };

  /// Whether [dispose] has been called.
  @override
  bool get isDisposed => _disposal != null;

  /// Starts generating the images [request] describes and returns the
  /// running task.
  ///
  /// An unset width and height use
  /// [ImageGenerationRequest.defaultDimension], unset steps
  /// [ImageGenerationRequest.defaultSteps] and an unset guidance
  /// [ImageGenerationRequest.defaultGuidanceScale]; an unset sampler,
  /// scheduler and flow shift leave the runtime's choice for the model, and
  /// an unset seed is picked at random and reported in the result.
  ///
  /// The task's [ImageGenerationTask.events] report each phase and sampling
  /// step, then one [ImageGenerationFinalEvent]. The engine reads the
  /// runtime's progress every 50 ms, so progress events arrive in groups, up
  /// to that long after the runtime reported them. [ImageGenerationTask.cancel]
  /// takes effect before the runtime's next sampling step or before decoding,
  /// so the task can run up to one more step before it reports
  /// [ImageGenerationCompletionState.cancelled]. [dispose] cancels the task.
  /// A native out-of-memory status fails the task with
  /// [LlamaImageOutOfMemoryException]. Device loss during native generation
  /// fails the task with [LlamaGpuDeviceLostException].
  ///
  /// A [PreviewImageGenerationRequest] delivers provisional RGB frames on
  /// [ImageGenerationTask.previews]. It requires
  /// [ImageGenerationCapabilities.supportsSamplingPreviews] on the loaded
  /// engine. An unsupported recipe throws [LlamaUnsupportedException], and
  /// an invalid preview interval throws [LlamaImageGenerationException].
  ///
  /// A [HiresFixImageGenerationRequest] reports both sampling passes, with
  /// [ImageGenerationProgressEvent.pass] 0 and then 1, before decoding.
  ///
  /// Check [capabilities] for additional sampling selectors. A new selector
  /// unsupported by the loaded model throws [LlamaUnsupportedException]
  /// before sampling. If a native checkpoint refresh makes a requested new
  /// selector unsupported during sampling, the task fails with that exception.
  /// Custom sigmas likewise require a supporting native model and are
  /// rechecked if the checkpoint changes during native generation.
  ///
  /// Throws [LlamaImageGenerationException] for an invalid request, including
  /// a [ControlNetImageGenerationRequest] whose control image is not RGB at
  /// the output size or whose strength is outside 0 through 2, and a
  /// [HiresFixImageGenerationRequest] whose sizes, steps, strength or count
  /// break the [ImageHiresFix] limits, and a [ReferenceImageEditingRequest]
  /// whose references are not RGB at the output size within
  /// [ReferenceImageEditingRequest.maxPixels], and
  /// [LlamaUnsupportedException] for an [ImageGenerationRequest.flowShift] on
  /// the web, for an unqualified
  /// [SeamlessImageGenerationRequest] recipe, for a
  /// [ControlNetImageGenerationRequest] when no ControlNet is loaded, the
  /// selector is missing for Union or incompatible with the loaded ControlNet,
  /// or the request combines ControlNet with an unsupported feature,
  /// for a [HiresFixImageGenerationRequest] when
  /// [ImageGenerationCapabilities.supportsHiresFix] is false, and for a
  /// [ReferenceImageEditingRequest] when
  /// [ImageGenerationCapabilities.supportsReferenceImageEditing] is false or
  /// its reference count is not the recipe's, and
  /// [LlamaStateException] after [dispose] or while another generation or
  /// load is running; these checks run before the returned future completes,
  /// and the one-generation slot is taken when this is called. A runtime
  /// failure after the task starts, such as running out of memory, fails the
  /// task with [LlamaInferenceException], as does a hires fix whose images do
  /// not have the final size; the engine stays usable. A failed
  /// Metal command buffer leaves the backend in an error state instead: from
  /// then on every task fails with a [LlamaInferenceException] that says so,
  /// until the engine is disposed and the model loaded again. On the web, a
  /// crashed worker stops the bridge: the task fails with
  /// [LlamaInferenceException] and the engine is unusable until the model is
  /// loaded again.
  Future<ImageGenerationTask> generate(ImageGenerationRequest request) async {
    final (effective, sigmas) = _resolve(request);
    final preview = request is PreviewImageGenerationRequest
        ? request.preview
        : null;
    if (preview != null) validateImagePreviewOptions(preview);
    final hiresFix = request is HiresFixImageGenerationRequest
        ? resolveImageHiresFix(
            request.hiresFix,
            width: effective.width!,
            height: effective.height!,
            steps: effective.steps!,
            count: effective.count,
          )
        : null;
    final resolved = ImageGenerationSessionRequest(
      prompt: effective.prompt,
      negativePrompt: effective.negativePrompt,
      width: effective.width!,
      height: effective.height!,
      steps: effective.steps!,
      guidanceScale: effective.guidanceScale!,
      seed: effective.seed ?? _seedRandom.nextInt(0x7FFFFFFF),
      count: effective.count,
      sampler: effective.sampler,
      scheduler: effective.scheduler,
      flowShift: effective.flowShift,
      sigmas: sigmas,
      preview: preview,
      vaeTiling: imageRequestVaeTiling(request),
      circularX: request is SeamlessImageGenerationRequest && request.circularX,
      circularY: request is SeamlessImageGenerationRequest && request.circularY,
      initialImage: request is ImageEditingRequest
          ? request.initialImage
          : null,
      mask: request is ImageEditingRequest ? request.mask : null,
      strength: request is ImageEditingRequest ? request.strength : null,
      controlImage: request is ControlNetImageGenerationRequest
          ? request.control.image
          : null,
      controlStrength: request is ControlNetImageGenerationRequest
          ? request.control.strength
          : null,
      controlType: request is ControlNetImageGenerationRequest
          ? request.control.type
          : null,
      hiresFix: hiresFix,
      references: request is ReferenceImageEditingRequest
          ? request.references
          : null,
      referenceRecipe: request is ReferenceImageEditingRequest
          ? request.recipe
          : null,
      loras: _resolveLoras(request),
      ipAdapter: request is IpAdapterImageGenerationRequest
          ? request.ipAdapter
          : null,
    );
    if (_session case final ImageRequestCheckSession session) {
      session.checkRequest(resolved);
    }
    validateImageSamplingSelectors(
      resolved,
      samplers: _supportedSamplers,
      schedulers: _supportedSchedulers,
      modelVersion: _session.modelVersion,
      backend: _backendName,
    );
    validateImageCustomSigmas(
      resolved,
      supported: _supportsCustomSigmas,
      modelVersion: _session.modelVersion,
      backend: _backendName,
    );
    if (preview != null && !_supportsSamplingPreviews) {
      final detected = _session.modelVersion;
      final reason =
          _previewSetupRefusal ??
          (!_runtime.supportsSamplingPreviewsV1
              ? 'The runtime does not export the sampling preview API.'
              : _config.files.containsKey('taesd') && detected != 'SD 2.x'
              ? 'A separate TAESD decoder is qualified only with SD 2.x (SD Turbo).'
              : 'This session does not report support for sampling previews.');
      throw LlamaUnsupportedException(
        'Sampling previews are unavailable for the detected '
        '${detected.isEmpty ? 'unknown model family' : detected} on '
        '$_host with $_backendName '
        '(runtime ${_runtime.version ?? 'unknown'}). '
        '$reason $imagePreviewRecipe',
      );
    }
    if (resolved.loras.isNotEmpty && !_supportsLoras(_session)) {
      throw LlamaUnsupportedException(
        'This image-generation backend does not report support for LoRA '
        'adapters. Load the model with them on the pinned stable_diffusion '
        '$stableDiffusionReleaseTag runtime with the supported SD 1.x recipe.',
      );
    }
    validateSeamlessImageGenerationRecipe(
      resolved,
      _config,
      _session.modelVersion,
    );
    validateImageVaeTilingRecipe(resolved, _config, _session.modelVersion);
    validateImageEditingRecipe(
      resolved,
      _config,
      _session.modelVersion,
      location: '$_host with $_backendName',
    );
    validateImageControlNetRecipe(resolved, _config, _session.modelVersion);
    validateImageIpAdapterRecipe(resolved, _config, _session.modelVersion);
    if (resolved.ipAdapter != null && !_supportsIpAdapter(_session)) {
      throw LlamaUnsupportedException(
        'The loaded session cannot run the SD 1.x IP-Adapter program.',
      );
    }
    validateImageHiresFixRecipe(resolved, _config, _session.modelVersion);
    validateImageReferenceEditingRecipe(
      resolved,
      _config,
      _session.modelVersion,
    );
    if (resolved.references != null &&
        !_supportsReferenceImageEditing(_session)) {
      throw LlamaUnsupportedException(
        resolved.referenceRecipe == ImageReferenceEditingRecipe.flux2Klein
            ? 'This image-generation backend does not report support for '
                  'reference images for the FLUX.2 klein 4B recipe.'
            : 'This image-generation backend does not report support for '
                  'reference images for the FLUX.1 Kontext macOS Metal recipe '
                  'qualified on stable_diffusion v0.3.0-1.',
      );
    }
    if (resolved.hiresFix != null && !_supportsHiresFix(_session)) {
      throw LlamaUnsupportedException(
        'This image-generation backend does not report support for a hires '
        'fix. Use the pinned stable_diffusion $stableDiffusionReleaseTag '
        'runtime with the supported macOS CPU or Metal SD 1.x or SD 2.x '
        'full-VAE recipe.',
      );
    }
    if (resolved.controlImage != null && !_supportsControlNet(_session)) {
      throw LlamaUnsupportedException(
        'This image-generation backend does not report a loaded ControlNet. '
        'Load a qualified ControlNet and checkpoint with the pinned runtime.',
      );
    }
    if (resolved.initialImage != null &&
        !switch (_session) {
          ImageEditingSession editing => editing.supportsImageEditing,
          _ => false,
        }) {
      throw LlamaUnsupportedException(
        'Image editing is unavailable for ${_session.modelVersion} on '
        '$_host with $_backendName. Use the pinned stable_diffusion '
        '$stableDiffusionReleaseTag runtime with an SD 1.x or SD 2.x '
        'checkpoint with embedded full VAE on macOS CPU or Metal, '
        'or Windows x64 or Linux x64 CPU or Vulkan.',
      );
    }
    if (resolved.vaeTiling != null &&
        !switch (_session) {
          ImageVaeTilingSession tiling => tiling.supportsVaeTiling,
          _ => false,
        }) {
      throw LlamaUnsupportedException(
        'This image-generation backend does not report support for '
        'per-request VAE tiling. Use the pinned stable_diffusion '
        '$stableDiffusionReleaseTag runtime with a supported SD 2.x decoder recipe.',
      );
    }
    final operation = _acquireOperation();
    final task = ImageGenerationTask._(
      _session.cancel,
      preview: preview != null,
    );
    _activeTask = task;
    unawaited(_run(task, resolved, operation));
    return task;
  }

  /// Generates the images [request] describes and returns them.
  ///
  /// Throws what [generate] and [ImageGenerationTask.result] throw, such as
  /// [LlamaStateException] when [dispose] cancels the task.
  Future<ImageGenerationResult> generateImage(
    ImageGenerationRequest request,
  ) async => (await generate(request)).result;

  /// Compiles the GPU pipelines a [width] by [height] generation at
  /// [guidanceScale] needs, by running one single-step generation and
  /// discarding its image, so the first real image does not pay for them.
  ///
  /// ggml compiles each GPU pipeline the first time a process uses it. That
  /// made the first image take 12 s on Linux Vulkan and 45 s on Windows
  /// Vulkan (NVIDIA L4) instead of under 0.6 s, and added about 0.5 s on an
  /// M4 Max with an empty Metal shader cache. GPU drivers and macOS cache
  /// compiled shaders on disk, so later launches are faster.
  ///
  /// Use the size the app will generate: ggml picks some pipelines by tensor
  /// size, so another size can still compile more. Unset values fall back
  /// as in [generate]. For a model trained at 1024x1024 the warm-up costs
  /// one sampling step and a decode at that size: about 2 to 4 s for
  /// SDXL-Lightning with TAESDXL on an M4 Max, and the same peak memory as
  /// an image, which the memory check in [load] covers where it runs (not
  /// on the Windows CPU).
  ///
  /// On the CPU there is nothing to compile, so this returns at once.
  ///
  /// The warm-up holds the one-operation slot like [generate]: await it
  /// before the next [generate] or [load]. [dispose] cancels a running
  /// warm-up, which then completes normally.
  ///
  /// Throws [LlamaImageGenerationException] for an invalid size or guidance,
  /// [LlamaStateException] after [dispose] or while another
  /// generation or load is running, and [LlamaInferenceException] when the
  /// runtime fails the generation.
  Future<void> warmUp({int? width, int? height, double? guidanceScale}) async {
    final request = ImageGenerationRequest(
      prompt: 'warm-up',
      width: width,
      height: height,
      guidanceScale: guidanceScale,
      steps: 1,
      seed: 0,
    );
    if (!isStableDiffusionGpuDeviceName(_backendName)) {
      // Fail where a GPU warm-up would, so callers behave the same on both.
      _resolve(request);
      _releaseOperation(_acquireOperation());
      return;
    }
    final completion = await (await generate(request)).done;
    if (completion.state == ImageGenerationCompletionState.failed) {
      throw completion.error!;
    }
  }

  /// Cancels a running generation, waits for it to stop, and frees the
  /// model. Calling this more than once is safe.
  ///
  /// Await disposal before a native host calls C `exit()`. On Linux Vulkan,
  /// stable-diffusion-native v0.5.0-5 or later waits for guarded GPU work at
  /// exit after driver discovery. Exiting during first discovery can still
  /// crash or hang.
  @override
  Future<void> dispose() {
    final existing = _disposal;
    if (existing != null) return existing;

    // Cleanup hooks can reenter before an async body's first suspension.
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

  /// The adapters [request] names, in the model's order, with their files.
  List<ImageGenerationSessionLora> _resolveLoras(
    ImageGenerationRequest request,
  ) {
    if (request is! LoraImageGenerationRequest) return const [];
    final weights = request.loras;
    if (weights.isEmpty) return const [];
    final scales = <String, double>{};
    for (final weight in weights) {
      if (!_config.loras.containsKey(weight.id)) {
        throw LlamaImageGenerationException(
          "The request names the LoRA '${weight.id}', which the model did not "
          'load. Add it to ImageGenerationModel.loras.',
          weight.id,
        );
      }
      if (!weight.scale.isFinite) {
        throw LlamaImageGenerationException(
          "The scale of LoRA '${weight.id}' must be a finite number.",
          weight.scale,
        );
      }
      if (scales.containsKey(weight.id)) {
        throw LlamaImageGenerationException(
          "The request names the LoRA '${weight.id}' twice.",
          weight.id,
        );
      }
      scales[weight.id] = weight.scale;
    }
    return [
      for (final MapEntry(key: id, value: path) in _config.loras.entries)
        if (scales[id] case final scale?)
          ImageGenerationSessionLora(id: id, path: path, scale: scale),
    ];
  }

  /// [request] with the fallbacks applied, after checking that it can run.
  (ImageGenerationRequest, List<double>?) _resolve(
    ImageGenerationRequest request,
  ) {
    if (_disposal != null) {
      throw LlamaStateException('The ImageGenerationEngine is disposed.');
    }
    final sigmas = request is CustomSigmaImageGenerationRequest
        ? validateImageGenerationRequest(request)
        : null;
    final effective = ImageGenerationRequest(
      prompt: request.prompt,
      negativePrompt: request.negativePrompt,
      width: request.width ?? ImageGenerationRequest.defaultDimension,
      height: request.height ?? ImageGenerationRequest.defaultDimension,
      steps: sigmas == null
          ? request.steps ?? ImageGenerationRequest.defaultSteps
          : sigmas.length - 1,
      guidanceScale:
          request.guidanceScale ?? ImageGenerationRequest.defaultGuidanceScale,
      seed: request.seed,
      count: request.count,
      sampler: request.sampler,
      scheduler: request.scheduler,
      flowShift: request.flowShift,
    );
    if (imageRequestVaeTiling(request) != null) {
      validateImageGenerationRequest(request);
    }
    validateImageGenerationRequest(effective);
    return (effective, sigmas);
  }

  Future<void> _run(
    ImageGenerationTask task,
    ImageGenerationSessionRequest request,
    Object operation,
  ) async {
    late final ImageGenerationCompletion completion;
    try {
      final hiresFix = request.hiresFix;
      final tracker = ImageGenerationProgressTracker(
        steps: request.steps,
        imageCount: request.count,
        passCount: hiresFix == null ? 1 : 2,
        editingStrength: _isV2RuntimeSource(_runtime) ? request.strength : null,
        allowBetaDeduplication:
            request.scheduler == ImageGenerationScheduler.beta,
      );
      task._add(tracker.start());
      final stopwatch = Stopwatch()..start();
      void onProgress(int step, int steps) {
        if (task._done.isCompleted) return;
        if (task.isCancellationRequested) {
          // stable-diffusion.cpp clears the cancel flag when a generation
          // starts, so a cancel that arrived before then is re-applied here.
          _session.cancel();
          return;
        }
        tracker.onNativeProgress(step, steps).forEach(task._add);
      }

      final images = request.preview == null
          ? await _session.generate(request, onProgress)
          : await (_session as ImagePreviewSession).generateWithPreview(
              request,
              onProgress,
              wantsPreview: () => task._wantsPreview,
              onPreview: task._addPreview,
              setPreviewPoll: (poll) => task._pollPreview = poll,
            );
      stopwatch.stop();
      if (task.isCancellationRequested) {
        completion = const ImageGenerationCompletion.cancelled();
        return;
      }
      if (images == null || images.isEmpty) {
        throw LlamaInferenceException(
          'stable-diffusion.cpp could not generate the image. It reports no '
          'reason; causes include running out of memory. If every request '
          'fails this way, dispose the ImageGenerationEngine and load the '
          'model again.',
        );
      }
      if (hiresFix != null &&
          (images.length != request.count ||
              images.any(
                (image) =>
                    image.width != hiresFix.width ||
                    image.height != hiresFix.height,
              ))) {
        // The runtime disables a hires fix it cannot apply with only a
        // warning, and would return first-pass images as success.
        throw LlamaInferenceException(
          'stable-diffusion.cpp did not return ${request.count} hires-fix '
          'images of ${hiresFix.width}x${hiresFix.height}; the images were '
          'discarded.',
        );
      }
      final result = ImageGenerationResult(
        images: images,
        seed: request.seed,
        elapsed: stopwatch.elapsed,
      );
      task._add(ImageGenerationFinalEvent(result));
      completion = ImageGenerationCompletion.completed(result);
    } catch (error) {
      if (task.isCancellationRequested) {
        completion = const ImageGenerationCompletion.cancelled();
        return;
      }
      final failure = error is LlamaException
          ? error
          : LlamaInferenceException('Image generation failed.', error);
      completion = ImageGenerationCompletion.failed(failure);
    } finally {
      // Release before `done` completes so a caller awaiting it can start
      // the next generation.
      _releaseOperation(operation);
      if (identical(_activeTask, task)) {
        _activeTask = null;
      }
      task._finish(completion);
    }
  }

  static int _fileSize(ImageGenerationDriver driver, int index, String path) {
    final size = path.trim().isEmpty ? null : driver.fileSize(path);
    if (size == null) {
      final name = describeImageModelFile(index);
      throw LlamaModelException(
        'Image model file not found: no file at the local path of $name.',
      );
    }
    return size;
  }

  /// Runtime names of the roles, as the native context takes them.
  static const Map<ImageModelRole, String> _runtimeRoleNames = {
    ImageModelRole.checkpoint: 'model',
    ImageModelRole.diffusionModel: 'diffusionModel',
    ImageModelRole.vae: 'vae',
    ImageModelRole.taesd: 'taesd',
    ImageModelRole.clipL: 'clipL',
    ImageModelRole.clipG: 'clipG',
    ImageModelRole.t5xxl: 't5xxl',
    ImageModelRole.llm: 'llm',
    ImageModelRole.controlNet: 'controlNet',
  };

  static String? _samplingPreviewSetupRefusal(
    ImageGenerationDriver driver,
    StableDiffusionRuntimeStatus runtime,
    String backend,
    Map<String, String> files, {
    required bool hasLoras,
    required bool taesdHeaderVerified,
  }) {
    if (hasLoras) {
      return 'Sampling previews do not support loaded LoRA adapters.';
    }
    if (files.keys.any((role) => role != 'model' && role != 'taesd')) {
      return 'The loaded components (${files.keys.join(', ')}) fall outside '
          'the checkpoint-only or SD Turbo plus TAESD recipe.';
    }
    if (!_isV2RuntimeSource(runtime)) {
      return 'The native runtime source is outside the qualified preview recipe.';
    }
    final macos = driver.operatingSystem == 'macos' && !driver.isMacosX64;
    final linux = driver.operatingSystem == 'linux' && driver.isLinuxX64;
    final supportedDevice =
        (macos && (backend == 'CPU' || _isMetal(backend))) ||
        (linux &&
            (backend == 'CPU' || backend.toLowerCase().startsWith('vulkan')));
    if (!supportedDevice) {
      return 'The host or compute backend is outside the preview recipe.';
    }
    if (files.containsKey('taesd')) {
      if (!macos) {
        return 'A separate TAESD decoder is qualified on macOS arm64 only.';
      }
      if (!taesdHeaderVerified) {
        return 'The checkpoint and TAESD headers must identify four-channel latents.';
      }
    }
    return null;
  }

  /// Source identities admitted for the bounded recipes other than Kontext.
  static bool _isQualifiedRuntime(StableDiffusionRuntimeStatus status) =>
      _isV2RuntimeSource(status) || _isQualifiedKontextRuntime(status);

  static bool _isV2RuntimeSource(StableDiffusionRuntimeStatus status) =>
      status.commit == 'da52b0f' ||
      status.commit == 'da52b0f2ccd6310d0466acc3add1402bdde4d3ed';

  // The fixed Kontext seed fails its shape gate after the upstream Flux
  // scheduler change. Keep the recipe tied to its qualified source (#1222).
  static bool _isQualifiedKontextRuntime(StableDiffusionRuntimeStatus status) =>
      status.commit == 'be48649' ||
      status.commit == 'be486498eadc29dc3cd234d944c2180ed42b1415';

  static bool _supportsReferenceImageEditing(ImageGenerationSession session) =>
      switch (session) {
        ImageReferenceEditingSession editing =>
          editing.supportsReferenceImageEditing,
        _ => false,
      };

  static bool _supportsHiresFix(ImageGenerationSession session) =>
      switch (session) {
        ImageHiresFixSession hires => hires.supportsHiresFix,
        _ => false,
      };

  static bool _supportsIpAdapter(ImageGenerationSession session) =>
      switch (session) {
        ImageIpAdapterSession adapter => adapter.supportsIpAdapter,
        _ => false,
      };

  static bool _supportsControlNet(ImageGenerationSession session) =>
      switch (session) {
        ImageControlNetSession control => control.supportsControlNet,
        _ => false,
      };

  static ImageGenerationDriver get _driver =>
      debugImageGenerationDriverOverride ?? createImageGenerationDriver();

  static Object _acquireOperation() {
    if (_activeOperation != null) {
      throw LlamaStateException(
        'Another image generation or image model load is running. '
        'stable-diffusion.cpp reports progress through one process-wide '
        'callback, so only one can run at a time.',
      );
    }
    return _activeOperation = Object();
  }

  static void _releaseOperation(Object operation) {
    if (identical(_activeOperation, operation)) {
      _activeOperation = null;
    }
  }

  static void _checkMemory(
    int weightBytes,
    ImageGenerationMemoryLimits limits, {
    required bool mayStreamWeightsFromDisk,
  }) {
    final residentRequired = estimateImageGenerationMemoryBytes(weightBytes);
    final required = mayStreamWeightsFromDisk
        ? residentRequired - weightBytes
        : residentRequired;
    final needs =
        'The image model needs about ${_gib(residentRequired)} GiB '
        '(${_gib(weightBytes)} GiB of weights plus working memory)';
    final refuse = limits.refuse;
    if (refuse != null && required > refuse.bytes) {
      final refusal = mayStreamWeightsFromDisk
          ? 'The image model needs about ${_gib(required)} GiB of working '
                'memory even when weights stream from disk'
          : needs;
      throw LlamaImageMemoryException(
        '$refusal, but only ${_gib(refuse.bytes)} GiB is available '
        '(${refuse.source}). Use a smaller or more quantized model, free '
        'memory, or set ImageModelParams.checkMemory to false to try anyway.',
        requiredBytes: required,
        availableBytes: refuse.bytes,
        weightBytes: weightBytes,
        source: refuse.source,
      );
    }
    if (mayStreamWeightsFromDisk &&
        refuse != null &&
        residentRequired > refuse.bytes) {
      LlamaLogger.instance.warning(
        '$needs with all weights resident, more than the '
        '${_gib(refuse.bytes)} GiB available (${refuse.source}). Metal '
        'auto-fit can stream weights from disk, which slows generation.',
      );
    }
    final slower = limits.slower;
    if (slower != null && residentRequired > slower.bytes) {
      LlamaLogger.instance.warning(
        '$needs, more than the ${_gib(slower.bytes)} GiB available '
        '(${slower.source}). Automatic fit can stream weights from system '
        'memory or another GPU, which slows generation.',
      );
    }
  }

  static String _gib(int bytes) {
    final gib = bytes / (1 << 30);
    return gib.toStringAsFixed(gib < 10 ? 2 : 1);
  }

  static void _checkPlacement(
    ImageModelPlacement placement,
    ComputeDevice device,
    String backendName,
    List<StableDiffusionDevice> devices, {
    required bool isMacosX64,
  }) {
    final gib = placement.maxGpuMemoryGiB;
    if (gib != null &&
        (gib < 1 || gib > ImageModelPlacement.largestGpuMemoryGiB)) {
      throw LlamaImageGenerationException(
        'ImageModelPlacement.maxGpuMemoryGiB must be from 1 to '
        '${ImageModelPlacement.largestGpuMemoryGiB}.',
        gib,
      );
    }
    if (gib != null && !placement.autoFit) {
      throw LlamaUnsupportedException(
        'ImageModelPlacement.maxGpuMemoryGiB with autoFit: false is not '
        'supported: stable-diffusion-native v0.3.0-1 then keeps every weight '
        'on the GPU and aborts the process (GGML_ASSERT in new_sd_ctx) when '
        'the budget is below them '
        '(https://github.com/leehack/stable-diffusion-native/issues/34). '
        'Leave autoFit on to keep the weights within the budget, or drop '
        'maxGpuMemoryGiB.',
      );
    }
    final moved = [
      if (placement.textEncoderOnCpu) 'textEncoderOnCpu',
      if (placement.vaeOnCpu) 'vaeOnCpu',
      if (gib != null) 'maxGpuMemoryGiB',
      if (!placement.autoFit) 'autoFit: false',
    ];
    if (moved.isEmpty || isStableDiffusionGpuDeviceName(backendName)) {
      return;
    }
    final why = device == ComputeDevice.cpu
        ? 'ComputeDevice.cpu was requested'
        : isMacosX64 &&
              devices.any((d) => isStableDiffusionGpuDeviceName(d.name))
        ? 'ComputeDevice.auto runs on the CPU on macOS x86_64; pass '
              'ComputeDevice.gpu to place on Metal'
        : 'the stable_diffusion runtime reports no GPU, only '
              '${devices.map((d) => d.name).join(', ')}';
    throw LlamaUnsupportedException(
      'ImageModelPlacement ${moved.join(', ')} needs an engine on a GPU '
      '(Metal, or Vulkan on Linux and Windows), but it runs on $backendName: '
      '$why. Android and the Linux and Windows CPU builds run on the CPU. '
      'Load with the default ImageModelPlacement, or on a GPU.',
    );
  }

  /// [device] (`cpu`, `gpu`, or `null` for the runtime's choice) with the
  /// module assignments of [placement] appended, as stable-diffusion.cpp's
  /// `--backend` takes them.
  static String? _backendAssignment(
    String? device,
    ImageModelPlacement placement,
  ) {
    final parts = [
      ?device,
      if (placement.textEncoderOnCpu) 'te=cpu',
      if (placement.vaeOnCpu) 'vae=cpu',
    ];
    return parts.isEmpty ? null : parts.join(',');
  }

  static String _backendNameFor(
    ComputeDevice device,
    List<StableDiffusionDevice> devices, {
    required bool isMacosX64,
  }) {
    final gpu = devices
        .map((d) => d.name)
        .where(isStableDiffusionGpuDeviceName)
        .firstOrNull;
    final cpu = devices
        .where((d) => d.name.toUpperCase() == 'CPU')
        .firstOrNull
        ?.name;
    return switch (device) {
      // Intel and Rosetta share the CPU default because both are macOS x64.
      ComputeDevice.auto => selectStableDiffusionDefaultDevice(
        devices,
        isMacosX64: isMacosX64,
      ),
      ComputeDevice.cpu => cpu ?? 'CPU',
      ComputeDevice.gpu =>
        gpu ??
            (throw LlamaUnsupportedException(
              'ComputeDevice.gpu needs a GPU, and the stable_diffusion '
              'runtime reports only ${devices.map((d) => d.name).join(', ')}. '
              'Android runs on the CPU; on Linux and Windows set '
              'hooks.user_defines.llamadart.'
              'llamadart_stable_diffusion_backends to [vulkan]. Use '
              'ComputeDevice.auto or cpu otherwise.',
            )),
      ComputeDevice.npu => throw LlamaUnsupportedException(
        'Image generation has no NPU backend: the stable_diffusion runtime '
        'runs on the CPU, Metal or Vulkan. Use ComputeDevice.auto, cpu or '
        'gpu.',
      ),
    };
  }

  static bool _supportsLoras(ImageGenerationSession session) =>
      switch (session) {
        ImageLoraSession lora => lora.supportsLoras,
        _ => false,
      };

  static LlamaUnsupportedException _unsupportedLoras(String backendName) =>
      LlamaUnsupportedException(
        'LoRA adapters require the pinned stable_diffusion '
        '$stableDiffusionReleaseTag runtime, which fails a generation whose '
        'adapter applies no tensor, on macOS arm64 (CPU or Metal), Linux x64 '
        'or Windows x64 (CPU or Vulkan), and exactly an SD 1.x checkpoint '
        'with its embedded full VAE and no other component. This load runs '
        'on $backendName. Other families, components, decoders, devices and '
        'platforms are not qualified.',
      );

  /// Refuses an adapter list that no request could use as intended.
  static void _checkLoraAdapters(List<ImageLoraAdapter> loras) {
    if (loras.length > ImageGenerationModel.maxLoras) {
      throw LlamaImageGenerationException(
        'ImageGenerationModel.loras holds ${loras.length} adapters; at most '
        '${ImageGenerationModel.maxLoras} are supported.',
      );
    }
    final ids = <String>{};
    for (final lora in loras) {
      if (lora.id.trim().isEmpty || lora.id != lora.id.trim()) {
        throw LlamaImageGenerationException(
          'An ImageLoraAdapter id must not be empty or start or end with '
          "whitespace: '${lora.id}'.",
        );
      }
      if (!ids.add(lora.id)) {
        throw LlamaImageGenerationException(
          "Two ImageLoraAdapters share the id '${lora.id}'; ids must be "
          'unique within a model.',
        );
      }
    }
  }

  static int _loraFileSize(
    ImageGenerationDriver driver,
    String id,
    String path,
  ) {
    final size = path.trim().isEmpty ? null : driver.fileSize(path);
    if (size == null) {
      throw LlamaModelException(
        "Image model file not found: no file at the local path of LoRA '$id'.",
      );
    }
    return size;
  }

  /// Refuses adapter files that are not plain LoRAs, or that are one file
  /// listed twice. Reads only the headers.
  static Future<void> _checkLoraFiles(
    ImageGenerationDriver driver,
    List<ImageLoraAdapter> loras,
    List<String> paths,
  ) async {
    final seen = <String, String>{};
    for (final (index, path) in paths.indexed) {
      final id = loras[index].id;
      if (seen[path] case final other?) {
        throw LlamaImageGenerationException(
          "The LoRAs '$other' and '$id' are the same file; list it once.",
        );
      }
      seen[path] = id;
      final ImageModelFileHeader header;
      try {
        header = await readImageModelFileHeader(
          (offset, length) => driver.readFileRange(path, offset, length),
        );
      } on FormatException {
        throw LlamaModelException(
          "LoRA '$id' is not a Safetensors or GGUF file whose header can be "
          'read.',
        );
      } on LlamaException {
        rethrow;
      } catch (_) {
        throw LlamaModelException("Cannot read the header of LoRA '$id'.");
      }
      if (classifyImageModelFile(header).kind != ImageModelFileKind.lora) {
        throw LlamaModelException(
          "LoRA '$id' is not a LoRA adapter: its header holds no LoRA tensor "
          'names.',
        );
      }
      if (header.tensors.any((tensor) => _unqualifiedLoraTensor(tensor.name))) {
        throw LlamaUnsupportedException(
          "LoRA '$id' is a LoHa, LoKr, DoRA, Tucker LoCon (lora_mid) or "
          'full-difference adapter; only plain LoRA adapters (lora_up/'
          'lora_down or lora_A/lora_B tensors) are qualified.',
        );
      }
    }
  }

  /// A tensor of an adapter kind outside the plain-LoRA recipe. The pinned
  /// stable-diffusion.cpp reads LoHa, LoKr, Tucker LoCon (`lora_mid`) and
  /// full differences (`.diff`, `.diff_b`) but none was measured, and it ignores DoRA's
  /// `dora_scale`, which would apply the adapter without its magnitude.
  static bool _unqualifiedLoraTensor(String name) =>
      name.contains('hada_') ||
      name.contains('lokr_') ||
      name.contains('dora_scale') ||
      name.contains('.lora_mid') ||
      name.endsWith('.diff') ||
      name.endsWith('.diff_b');

  static String _hostLabel(ImageGenerationDriver driver) =>
      switch (driver.operatingSystem) {
        'macos' => driver.isMacosX64 ? 'macOS x64' : 'macOS arm64',
        'linux' => driver.isLinuxX64 ? 'Linux x64' : 'Linux arm64',
        'windows' => driver.isWindowsX64 ? 'Windows x64' : 'Windows arm64',
        'android' => 'Android',
        'ios' => 'iOS',
        final platform => platform,
      };

  static bool _supportsLocalDiffusersHost(ImageGenerationDriver driver) =>
      switch (driver.operatingSystem) {
        'macos' => !driver.isMacosX64,
        'linux' => driver.isLinuxX64,
        'windows' => driver.isWindowsX64,
        _ => false,
      };

  static bool _supportsLocalDiffusersBackend(
    ImageGenerationDriver driver,
    String backendName,
  ) =>
      backendName == 'CPU' ||
      (driver.operatingSystem == 'macos'
          ? _isMetal(backendName)
          : backendName.toLowerCase().startsWith('vulkan'));

  static bool _supportsIpAdapterHost(
    ImageGenerationDriver driver,
    String backendName,
  ) {
    final desktopBackend =
        backendName == 'CPU' || backendName.toLowerCase().startsWith('vulkan');
    return switch (driver.operatingSystem) {
      'macos' when !driver.isMacosX64 =>
        backendName == 'CPU' || _isMetal(backendName),
      'linux' when driver.isLinuxX64 => desktopBackend,
      'windows' when driver.isWindowsX64 => desktopBackend,
      _ => false,
    };
  }

  static bool _supportsKleinReferenceEditingHost(
    ImageGenerationDriver driver,
    String backendName,
  ) {
    final vulkan = backendName.toLowerCase().startsWith('vulkan');
    return switch (driver.operatingSystem) {
      'macos' when !driver.isMacosX64 => _isMetal(backendName),
      'linux' when driver.isLinuxX64 => vulkan,
      'windows' when driver.isWindowsX64 => vulkan,
      _ => false,
    };
  }

  static bool _isMetal(String deviceName) {
    final name = deviceName.toLowerCase();
    return name.startsWith('mtl') || name.startsWith('metal');
  }

  static final _nvidiaVulkanDevice = RegExp(
    r'^Vulkan[0-9]+ \((?:NVIDIA|Tesla|Quadro|GeForce|GRID|TITAN)\b',
    caseSensitive: false,
  );

  static bool _flashAttentionByDefault(
    String backendName,
    List<StableDiffusionGpuMemory>? gpus, {
    required bool runtimePicksGpu,
  }) {
    if (!isStableDiffusionGpuDeviceName(backendName) || _isMetal(backendName)) {
      return true;
    }
    if (!backendName.toLowerCase().startsWith('vulkan') ||
        gpus == null ||
        gpus.isEmpty) {
      return false;
    }
    if (runtimePicksGpu) {
      // Auto-fit selects at generation time from a live budget and can choose
      // an integrated GPU when no discrete GPU has enough usable memory.
      return gpus.every((gpu) => _nvidiaVulkanDevice.hasMatch(gpu.name));
    }
    final gpu = gpus.where((gpu) => !gpu.integrated).firstOrNull ?? gpus.first;
    return _nvidiaVulkanDevice.hasMatch(gpu.name);
  }

  /// Direct VAE convolutions are much slower on Metal, and cost time for
  /// little memory with a tiny autoencoder.
  static bool _vaeDirectConvolutionByDefault(
    String backendName, {
    required bool tinyAutoencoder,
  }) => !_isMetal(backendName) && !tinyAutoencoder;
}

/// Estimates peak memory in bytes from [weightBytes], the total bytes of the
/// model weights. It adds a quarter for compute buffers and 512 MiB for the
/// VAE decode and runtime. For disk-based planning, sum the model and
/// component file sizes. The load check counts some weights at their runtime
/// size, including FP8 weights expanded to F16 on Metal and a UNet
/// checkpoint's F32 convolution weights reduced to F16.
///
/// This heuristic is calibrated against the following measurements. Actual
/// memory use varies by model, backend and generation settings.
///
/// At each model's native size with automatic attention and VAE settings,
/// SDXS Q8 (0.64 GiB of weights)
/// used 1.30 GiB on Metal and SD-Turbo Q8 (1.88 GiB) 2.66 GiB on the CPU,
/// both on an M4 Max; 1024x1024 SDXL, SD 3.5 Large Turbo, FLUX and Z-Image
/// on Metal stayed 0.5 to 1.6 GiB under it, while SD 3.5 Medium with its
/// full VAE peaked 0.3 GiB above. On five Android phones, loading and
/// generating at 512x512 added at most 1.16 GiB to the app for SDXS, 2.26 GiB
/// for SD-Turbo Q8 with TAESD and 2.64 GiB for SD-Turbo Q8 with its full VAE,
/// against estimates of 1.30, 2.87 and 2.86 GiB. Larger sizes than a model's
/// native one need more, especially on the CPU.
///
/// The Apple peaks are `phys_footprint`, which leaves out Metal compute
/// buffers, so the estimate does not model the Metal working set: SD-Turbo at
/// 512x512 allocates a 1664 MB VAE compute buffer that the footprint does not
/// show.
///
/// Throws [RangeError] if [weightBytes] is negative.
int estimateImageGenerationMemoryBytes(int weightBytes) {
  RangeError.checkNotNegative(weightBytes, 'weightBytes');
  return weightBytes + weightBytes ~/ 4 + (512 << 20);
}
