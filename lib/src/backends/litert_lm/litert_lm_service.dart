import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../../core/engine/chat_template_renderer.dart';
import '../../core/engine/engine_observer.dart';
import '../../core/engine/json_schema_chat_request.dart';
import '../../core/engine/litert_lm_npu_dispatch_report.dart';
import '../../core/engine/litert_lm_npu_placement_report.dart';
import '../../core/engine/load_report.dart';
import '../../core/exceptions.dart';
import '../../core/models/inference/embedding.dart';
import '../../core/llama_logger.dart';
import '../../core/models/chat/content_part.dart';
import '../../core/models/chat/chat_message.dart';
import '../../core/models/chat/chat_role.dart';
import '../../core/models/config/compute_device.dart';
import '../../core/models/config/gpu_backend.dart';
import '../../core/models/config/log_level.dart';
import '../../core/models/inference/generation_params.dart';
import '../../core/models/inference/generation_usage.dart';
import '../../core/models/inference/gpu_layer_count.dart';
import '../../core/models/inference/model_params.dart';
import '../../core/models/inference/model_params_runtime_support.dart';
import '../../core/models/inference/tool_choice.dart';
import '../../core/models/model_format.dart';
import '../../core/template/chat_template_engine.dart';
import '../../core/template/template_render_context.dart';
import '../../hook/native_release_pins.dart';
import '../../platform/io/model_cache_entry_lock.dart';
import '../backend.dart';
import '../native/model_format_probe.dart';
import 'litert_lm_bundle_template.dart';
import 'litert_lm_cache.dart';
import 'litert_lm_embedding.dart';
import 'litert_lm_gpu_adapter.dart';
import 'litert_lm_chat_template.dart';
import 'litert_lm_chat_templates.dart';
import 'litert_lm_model_link.dart';
import 'litert_lm_npu_dispatch_resolver.dart';
import 'litert_lm_npu_placement.dart';
import 'litert_lm_platform.dart';
import 'litert_lm_runtime.dart';
import 'litert_lm_runtime_client_contract.dart';
import 'litert_lm_legacy_service_client.dart';
import 'litert_lm_sampler_params.dart';
import 'litert_lm_speculative_options.dart';
import 'litert_lm_tensor_npu_guard.dart';
import 'litert_lm_v1_runtime.dart';
import 'worker_messages.dart';

const int _gemma4DefaultVisualTokenBudget = 280;
const int _functionGemmaModelType = 3;
const int _qwen3ModelType = 5;

// LlmModelType oneof fields for other named families. Some Gemma 4
// conversions declare generic_model (1).
const _gemma4FilenameConflictingFamilies = <int>{
  2,
  3,
  4,
  _qwen3ModelType,
  7,
  9,
  11,
  12,
  13,
};

// Probed once per isolate, on the first GPU load: each probe creates a Vulkan
// instance, and the installed drivers do not change while the process runs.
final LiteRtLmVulkanAdapters _systemVulkanAdapters =
    probeLiteRtLmVulkanAdapters();

/// Test-only replacement for the system Vulkan loader probe that a Linux
/// service without injected clients runs before a GPU load.
LiteRtLmVulkanAdapters Function()? debugLiteRtLmSystemVulkanAdaptersOverride;

LiteRtLmVulkanAdapters _systemVulkanAdaptersProbe() =>
    debugLiteRtLmSystemVulkanAdaptersOverride?.call() ?? _systemVulkanAdapters;

bool _isLinuxAbi(Abi abi) => abi == Abi.linuxX64 || abi == Abi.linuxArm64;
const String _liteRtLmVideoUnsupportedMessage =
    'LiteRT-LM video input is not supported through llamadart. '
    'Extract and send image frames instead.';

// Hosts and accelerators where real-model JSON Schema runs passed; the others
// stay refused until a run on that host passes.
const _jsonSchemaQualifiedBackendsByAbi = <Abi, Set<String>>{
  Abi.macosArm64: {'cpu', 'gpu'},
  Abi.iosArm64: {'cpu', 'gpu'},
  Abi.androidArm64: {'cpu', 'gpu'},
  Abi.linuxX64: {'cpu', 'gpu'},
  Abi.linuxArm64: {'cpu'},
  Abi.windowsX64: {'cpu', 'gpu'},
};

/// Reads what the `.litertlm` bundle at a path declares, as
/// [LiteRtLmRuntimeClient.bundleCapabilities] does.
typedef LiteRtLmBundleCapabilitiesReader =
    ({bool vision, bool audio, bool speculativeDecoding})? Function(
      String modelPath,
    );

/// Reads the chat template embedded in the `.litertlm` bundle at a path, as
/// [readLiteRtLmBundleChatTemplate] does.
typedef LiteRtLmBundleChatTemplateReader = String? Function(String modelPath);

/// Reads the first response channel of the `.litertlm` bundle at a path, as
/// [readLiteRtLmBundleFirstChannel] does.
typedef LiteRtLmBundleFirstChannelReader =
    ({String name, bool? isReasoning})? Function(String modelPath);

/// Reads the main executor's signature keys from the bundle at [modelPath].
typedef LiteRtLmBundleTextSignaturesReader =
    List<String>? Function(String modelPath);

/// The per-send decode controls a request resolves to.
typedef _LiteRtLmGenerationControls = ({
  double? repetitionPenalty,
  double? presencePenalty,
  int? thinkingTokenBudget,
});

typedef _LiteRtLmEngineOptions = ({
  String? vision,
  String? audio,
  bool usesGpu,
  String? runtimeCacheDir,
  List<String>? selectedSignatures,
});

const _liteRtLmThinkingChannelNames = {
  'thought',
  'thinking',
  'think',
  'reasoning',
};

/// Worker-owned service for the LiteRT-LM backend.
///
/// This keeps all LiteRT-LM FFI state inside the backend worker isolate. The
/// public backend only sends requests and receives stream chunks, mirroring the
/// llama.cpp backend architecture.
class LiteRtLmService {
  /// Creates a LiteRT-LM service.
  ///
  /// The service's own log records go through [LlamaLogger.instance] of the
  /// isolate it runs in; [setLogLevel] controls only the native runtime.
  /// [linkParentDirectory] holds the private directories of
  /// [LiteRtLmModelLink]s, the system temp directory by default.
  /// [useTempCacheDir] says whether caches go to a llamadart temp directory
  /// when [ModelParams.liteRtLmCacheDir] is unset; by default only on macOS
  /// and Android. [createLink] replaces [Link.create] for those links in
  /// tests. [readBundleCapabilities] replaces
  /// [LiteRtLmRuntimeClient.bundleCapabilities] on a fresh client,
  /// [readBundleChatTemplate] replaces [readLiteRtLmBundleChatTemplate], and
  /// [readBundleFirstChannel] replaces [readLiteRtLmBundleFirstChannel].
  /// [readBundleTextSignatures] replaces [readLiteRtLmBundleTextSignatures],
  /// and [compactGpuSignatures] overrides its use on iOS GPU in tests.
  /// [finishReasonProbeLibraryPath] is the runtime library that
  /// [reportsFinishReasons] probes, the default runtime when null.
  /// [runtimeClientFactory] injects a version-specific internal client together
  /// with its metadata and finish-reason probes. It is exclusive with the legacy
  /// [clientFactory]; neither changes the production runtime selection.
  /// [probeGpuAdapters] lists the Vulkan devices a GPU engine can use; by
  /// default the system Vulkan loader on Linux when neither factory is
  /// injected, and nothing otherwise.
  /// [runtimeLibraryPath] selects a library for the default client in tests.
  /// [npuDispatchResolver] replaces Android NPU dispatch discovery in tests.
  /// [tensorNpuGuard] supplies the app-private Tensor guard in tests.
  /// [cacheCreationLocker] replaces the file lock that serializes engine
  /// creation per model file and cache directory in tests.
  LiteRtLmService({
    LiteRtLmRuntimeClient Function()? clientFactory,
    LiteRtLmRuntimeClientContract Function()? runtimeClientFactory,
    Directory? linkParentDirectory,
    bool? useTempCacheDir,
    LiteRtLmLinkCreator? createLink,
    LiteRtLmBundleCapabilitiesReader? readBundleCapabilities,
    LiteRtLmBundleChatTemplateReader? readBundleChatTemplate,
    LiteRtLmBundleFirstChannelReader? readBundleFirstChannel,
    LiteRtLmBundleTextSignaturesReader? readBundleTextSignatures,
    bool? compactGpuSignatures,
    String? finishReasonProbeLibraryPath,
    Set<String> Function()? jsonSchemaQualifiedBackends,
    LiteRtLmVulkanAdapters Function()? probeGpuAdapters,
    String? runtimeLibraryPath,
    LiteRtLmNpuDispatchResolver? npuDispatchResolver,
    LiteRtLmTensorNpuGuard? tensorNpuGuard,
    ModelCacheEntryLocker? cacheCreationLocker,
  }) : _cacheCreationLocker = cacheCreationLocker ?? acquireModelCacheEntryLock,
       _tensorNpuGuard =
           tensorNpuGuard ??
           (Platform.isAndroid ? const LiteRtLmTensorNpuGuard() : null),
       _npuDispatchResolver =
           npuDispatchResolver ??
           (Platform.isAndroid &&
                   clientFactory == null &&
                   runtimeClientFactory == null
               ? const LiteRtLmNpuDispatchResolver()
               : null),
       _probeGpuAdapters =
           probeGpuAdapters ??
           (_isLinuxAbi(liteRtLmGateAbi()) &&
                   clientFactory == null &&
                   runtimeClientFactory == null
               ? _systemVulkanAdaptersProbe
               : null),
       _jsonSchemaQualifiedBackends =
           jsonSchemaQualifiedBackends ??
           (() => _jsonSchemaQualifiedBackendsByAbi[liteRtLmGateAbi()] ?? {}),
       _clientFactory = (([resolvedNpuDispatch]) =>
           runtimeClientFactory?.call() ??
           (clientFactory == null
               ? createLiteRtLmSelectedServiceClient(
                   libraryPath: runtimeLibraryPath,
                   resolvedNpuDispatch: resolvedNpuDispatch,
                   npuDispatchResolver: npuDispatchResolver,
                 )
               : LiteRtLmLegacyServiceClient(clientFactory()))),
       _injectedFinishReasonProbe = runtimeClientFactory == null
           ? null
           : (() => runtimeClientFactory().supportsFinishReasons),
       _injectedToolCallConstraintProbe = runtimeClientFactory != null
           ? (() => runtimeClientFactory().supportsToolCallConstraintProbe)
           : clientFactory != null
           ? (() => false)
           : null,
       _runtimeLibraryPath = runtimeLibraryPath,
       _readBundleCapabilities =
           readBundleCapabilities ??
           ((modelPath) => runtimeClientFactory == null
               ? createLiteRtLmSelectedRuntimeClient().bundleCapabilities(
                   modelPath,
                 )
               : runtimeClientFactory().bundleCapabilities(modelPath)),
       _readBundleChatTemplate =
           readBundleChatTemplate ?? readLiteRtLmBundleChatTemplate,
       _readBundleFirstChannel =
           readBundleFirstChannel ?? readLiteRtLmBundleFirstChannel,
       _readBundleTextSignatures =
           readBundleTextSignatures ?? readLiteRtLmBundleTextSignatures,
       _compactGpuSignatures = compactGpuSignatures ?? Platform.isIOS,
       _finishReasonProbeLibraryPath = finishReasonProbeLibraryPath,
       _linkParentDirectory = linkParentDirectory,
       _createLink = createLink,
       _useTempCacheDir =
           useTempCacheDir ?? (Platform.isMacOS || Platform.isAndroid) {
    if (clientFactory != null && runtimeClientFactory != null) {
      throw LlamaArgumentException(
        'Choose either the legacy client factory or the version-specific runtime client factory.',
      );
    }
  }

  final LiteRtLmRuntimeClientContract Function([LiteRtLmNpuDispatchReport?])
  _clientFactory;
  final LiteRtLmVulkanAdapters Function()? _probeGpuAdapters;
  final LiteRtLmNpuDispatchResolver? _npuDispatchResolver;
  final LiteRtLmBundleCapabilitiesReader _readBundleCapabilities;
  final LiteRtLmBundleChatTemplateReader _readBundleChatTemplate;
  final LiteRtLmBundleFirstChannelReader _readBundleFirstChannel;
  final LiteRtLmBundleTextSignaturesReader _readBundleTextSignatures;
  final bool _compactGpuSignatures;
  final String? _finishReasonProbeLibraryPath;
  final String? _runtimeLibraryPath;
  final bool Function()? _injectedFinishReasonProbe;
  final bool Function()? _injectedToolCallConstraintProbe;
  final Directory? _linkParentDirectory;
  final LiteRtLmLinkCreator? _createLink;
  final bool _useTempCacheDir;
  LiteRtLmRuntimeClientContract? _client;
  bool _nativeResourcesQuarantined = false;
  bool _embeddingPreparing = false;
  bool _nativeInitializationPending = false;
  bool _awaitingCreationLock = false;
  bool _engineSettled = false;
  LiteRtLmNpuPlacementReport? _rejectedNpuPlacement;
  bool _npuTurnPlacementCleared = false;
  int _lastNpuTurnId = 0;
  LlamaLoadAdjustment? _gpuEngineFallback;
  ComputeDevice _requestedDevice = ComputeDevice.auto;

  /// Native lifetime; failed Dart requests can still own live callbacks.
  LiteRtLmNativeSettlement get nativeSettlement => _nativeResourcesQuarantined
      ? LiteRtLmNativeSettlement.quarantined
      : _nativeInitializationPending ||
            _embeddingPreparing ||
            _awaitingCreationLock
      ? LiteRtLmNativeSettlement.pending
      : _client?.nativeSettlement ?? LiteRtLmNativeSettlement.settled;

  /// Retains this native family, its model link and cache lease until exit.
  ///
  /// This is irreversible: callers must restart the process before retrying.
  void quarantineNativeResources() {
    _nativeResourcesQuarantined = true;
  }

  bool _retainUnsettledClient(
    LiteRtLmRuntimeClientContract client,
    LiteRtLmCacheLease? lease,
  ) {
    if (client.nativeSettlement == LiteRtLmNativeSettlement.settled) {
      return false;
    }
    _client = client;
    _cacheLease = lease;
    quarantineNativeResources();
    return true;
  }

  bool _jsonSchemaAdmitted = false;
  bool _jsonSchemaThinking = false;
  final Set<String> Function() _jsonSchemaQualifiedBackends;
  LiteRtLmEmbeddingRuntimeSession? _embedding;
  LiteRtLmCacheLease? _cacheLease;
  final ModelCacheEntryLocker _cacheCreationLocker;
  ModelCacheEntryLock? _retainedCreationLock;
  bool _creationWaitCancelled = false;
  final LiteRtLmTensorNpuGuard? _tensorNpuGuard;
  LiteRtLmTensorNpuAttempt? _tensorNpuAttempt;
  ModelParams? _modelParams;
  String? _modelPath;
  LiteRtLmModelLink? _modelLink;
  String? _activeBackend;
  String? _loadedBackend;
  bool _automaticBackend = false;
  bool? _activeSpeculativeDecoding;
  int? _activeMaxNumImages;
  bool? _activeVisionEnabled;
  bool? _activeAudioEnabled;
  bool _recreateClientAfterImageCancellation = false;
  String? _workingAudioBackend;
  int _nextModelHandle = 1;
  int _nextContextHandle = 1;
  int? _modelHandle;
  int? _contextHandle;
  LiteRtLmRuntimeMetrics? _lastMetrics;
  ({bool vision, bool audio, bool speculativeDecoding})? _bundleCapabilities;
  bool _bundleCapabilitiesRead = false;
  bool? _modelProcessorImplementsToolConstraints;
  ({Object error, StackTrace stack, _LiteRtLmAdmissionEngineSettings settings})?
  _toolConstraintBuildFailure;
  ({bool speculativeDecoding, int? maxNumImages, bool vision, bool audio})?
  _lastWorkingEngineSettings;
  _ToolConstraintProbeRetry _toolConstraintProbeRetry =
      _ToolConstraintProbeRetry.none;
  List<String>? _bundleTextSignatures;
  bool _bundleTextSignaturesRead = false;
  bool _bundleTemplateProbed = false;
  String? _bundleTemplateAdapter;
  bool _bundleTemplateMisreadsContent = false;
  ({List<int> tokens, String text, bool plainText})? _startToken;
  ({bool penalties, bool thinkingBudget})? _runtimeGenerationControls;
  bool? _runtimeFinishReasons;
  bool? _runtimeToolCallConstraintProbe;
  BackendGenerationLimit? _lastGenerationLimit;
  LlamaGenerationUsage? _lastGenerationUsage;
  bool? _bundleDeclaresThinkingChannel;
  LlamaLogLevel _logLevel = LlamaLogLevel.warn;
  bool _modelLoaded = false;
  bool _contextCreated = false;
  bool _cancelRequested = false;

  String get _runtimeModelPath => _modelLink?.path ?? _modelPath!;

  /// Updates the current backend log level.
  void setLogLevel(LlamaLogLevel level) {
    _logLevel = level;
    _client?.setMinLogLevel(_liteRtLmMinLogLevel(level));
  }

  /// Loads a local LiteRT-LM model bundle, recognized by its header or, when
  /// the header is unreadable, its `.litertlm` extension.
  Future<int> loadModel(
    String path,
    ModelParams params, {
    String? backendOverride,
  }) async {
    _validateModelParams(params);
    final file = File(path);
    if (!await file.exists()) {
      throw ArgumentError('LiteRT-LM model does not exist: $path');
    }
    final format =
        await readModelFormatHeader(path) ?? ModelFormat.fromPath(path);
    if (format != ModelFormat.liteRtLm) {
      throw ArgumentError(
        'LiteRtLmBackend expects a LiteRT-LM (.litertlm) model bundle; '
        'got $path',
      );
    }
    final resolvedBackend = _resolveBackendName(
      params,
      backendOverride: backendOverride,
    );
    final automaticBackend =
        params.device == ComputeDevice.auto &&
        params.liteRtLmBackend.nativeName == null &&
        normalizeLiteRtLmNativeBackendOverride(backendOverride) == null;
    final engineBackend = resolvedBackend == liteRtLmGpuBackend
        ? _gpuBackendForAdapters(automatic: automaticBackend)
        : resolvedBackend;
    if (params.liteRtLmEmbeddingEngine) {
      liteRtLmEnsureNativeEmbeddingsQualified();
      ensureLiteRtLmNativeEmbeddingBackend(resolvedBackend);
    }
    final modelLink = await LiteRtLmModelLink.create(
      path,
      parent: _linkParentDirectory,
      createLink: _createLink,
    );

    try {
      _disposeClient();
    } on Object {
      modelLink?.dispose();
      rethrow;
    }
    _modelLink?.dispose();
    _modelPath = path;
    _modelLink = modelLink;
    _modelParams = params;
    _activeBackend = engineBackend;
    _gpuEngineFallback = null;
    _requestedDevice = params.device;
    _loadedBackend = resolvedBackend;
    _automaticBackend = automaticBackend;
    _activeSpeculativeDecoding = null;
    _workingAudioBackend = null;
    _bundleCapabilities = null;
    _bundleCapabilitiesRead = false;
    _modelProcessorImplementsToolConstraints = null;
    _toolConstraintProbeRetry = _ToolConstraintProbeRetry.none;
    _toolConstraintBuildFailure = null;
    _lastWorkingEngineSettings = null;
    _bundleTextSignatures = null;
    _bundleTextSignaturesRead = false;
    _bundleTemplateProbed = false;
    _bundleTemplateAdapter = null;
    _bundleTemplateMisreadsContent = false;
    _startToken = null;
    _bundleDeclaresThinkingChannel = null;
    _modelHandle = _nextModelHandle++;
    _contextHandle = null;
    _lastMetrics = null;
    _cancelRequested = false;
    _modelLoaded = true;
    _contextCreated = false;
    return _modelHandle!;
  }

  /// Frees the loaded model and any active LiteRT-LM client.
  void freeModel(int modelHandle) {
    _checkModelHandle(modelHandle);
    _disposeClient();
    _modelLink?.dispose();
    _modelLink = null;
    _modelPath = null;
    _modelParams = null;
    _activeBackend = null;
    _gpuEngineFallback = null;
    _loadedBackend = null;
    _activeSpeculativeDecoding = null;
    _workingAudioBackend = null;
    _bundleCapabilities = null;
    _bundleCapabilitiesRead = false;
    _modelProcessorImplementsToolConstraints = null;
    _toolConstraintProbeRetry = _ToolConstraintProbeRetry.none;
    _toolConstraintBuildFailure = null;
    _lastWorkingEngineSettings = null;
    _bundleTextSignatures = null;
    _bundleTextSignaturesRead = false;
    _bundleTemplateProbed = false;
    _bundleTemplateAdapter = null;
    _bundleTemplateMisreadsContent = false;
    _startToken = null;
    _bundleDeclaresThinkingChannel = null;
    _modelHandle = null;
    _contextHandle = null;
    _lastMetrics = null;
    _cancelRequested = false;
    _modelLoaded = false;
    _contextCreated = false;
  }

  /// Creates the single LiteRT-LM context used by this backend.
  int createContext(int modelHandle, ModelParams params) {
    _checkModelHandle(modelHandle);
    _validateModelParams(params);
    _validateContextBackendParams(params);
    if (params.liteRtLmEmbeddingEngine !=
        _modelParams!.liteRtLmEmbeddingEngine) {
      throw LlamaUnsupportedException(
        'A LiteRT-LM context cannot change the embedding engine selected at model load; reload the model to switch engines.',
      );
    }
    _disposeContextRuntimeState();
    _modelParams = params;
    _contextHandle = _nextContextHandle++;
    _contextCreated = true;
    return _contextHandle!;
  }

  /// Frees the active LiteRT-LM context.
  void freeContext(int contextHandle) {
    _checkContextHandle(contextHandle);
    _disposeContextRuntimeState();
    _contextHandle = null;
    _contextCreated = false;
  }

  /// Returns the configured context size.
  int getContextSize(int contextHandle) {
    _checkContextHandle(contextHandle);
    return _modelParams?.contextSize ?? 0;
  }

  void _requireConversationEngine() {
    if (_modelParams?.liteRtLmEmbeddingEngine ?? false) {
      throw LlamaUnsupportedException(
        'Conversation and tokenizer APIs are unavailable on a LiteRT-LM embedding engine; load with embeddingEngine: false for conversation.',
      );
    }
  }

  Future<LiteRtLmEmbeddingRuntimeSession> _ensureEmbedding() async {
    if (!(_modelParams?.liteRtLmEmbeddingEngine ?? false)) {
      throw LlamaUnsupportedException(
        'LiteRT-LM embeddings require loading with LiteRtLmModelParams(embeddingEngine: true); the active model is a conversation engine.',
      );
    }
    final existing = _embedding;
    if (existing != null) {
      return existing;
    }
    if (nativeSettlement != LiteRtLmNativeSettlement.settled) {
      throw LlamaStateException(
        'Embedding creation has unsettled native resources.',
      );
    }
    final params = _modelParams!;
    final cache = _effectiveCacheDir(params) ?? liteRtLmNoCacheDirectory;
    final runtimeModelPath = _runtimeModelPath;
    final creationLock = await _lockCacheCreation(cache, runtimeModelPath);
    var unsettled = false;
    try {
      final client = _clientFactory();
      final lease = _leaseCacheDirectory(cache, runtimeModelPath);
      _client = client;
      _cacheLease = lease;
      _embeddingPreparing = true;
      try {
        final session = await client.createEmbeddingSession(
          modelPath: runtimeModelPath,
          backend: _activeBackend!,
          cacheDir: cache,
          maxInputLength: params.contextSize,
          numberOfThreads: params.numberOfThreads,
        );
        _engineSettled = true;
        return _embedding = session;
      } catch (_) {
        _embeddingPreparing = false;
        if (client.nativeSettlement != LiteRtLmNativeSettlement.settled) {
          unsettled = true;
          quarantineNativeResources();
        } else {
          _disposeClient();
        }
        rethrow;
      } finally {
        _embeddingPreparing = false;
      }
    } finally {
      if (unsettled) {
        _retainedCreationLock = creationLock;
      } else {
        await creationLock?.release();
      }
    }
  }

  /// Probes a loaded embedding context; unknown contexts do no I/O.
  Future<LlamaEmbeddingCapabilities> embeddingCapabilities(
    int contextHandle,
  ) async {
    if (!_contextCreated ||
        contextHandle != _contextHandle ||
        !(_modelParams?.liteRtLmEmbeddingEngine ?? false)) {
      return const LlamaEmbeddingCapabilities();
    }
    return (await _ensureEmbedding()).capabilities;
  }

  /// Computes a preflighted batch on the worker, retaining the engine until settled.
  Future<List<List<double>>> embed(
    int contextHandle,
    List<List<LiteRtLmEmbeddingPart>> inputs, {
    required bool normalize,
  }) async {
    _checkContextHandle(contextHandle);
    if (inputs.isEmpty) {
      return [];
    }
    _cancelRequested = false;
    final session = await _ensureEmbedding();
    for (final input in inputs) {
      for (final part in input) {
        if (part.type == 1 && !session.capabilities.image ||
            part.type == 3 && !session.capabilities.audio) {
          throw LlamaUnsupportedException(
            'LiteRT-LM embedding bundle has no qualified processor for the requested modality.',
          );
        }
      }
    }
    if (_cancelRequested) {
      throw LlamaInferenceException(
        'LiteRT-LM embedding cancelled before native work.',
      );
    }
    final result = <List<double>>[];
    for (final input in inputs) {
      result.add(await session.compute(input, normalize: normalize));
      if (_cancelRequested) {
        throw LlamaInferenceException(
          'LiteRT-LM embedding cancelled after native work settled.',
        );
      }
    }
    return result;
  }

  /// Generates UTF-8 token byte chunks for [prompt].
  Stream<List<int>> generate(
    int contextHandle,
    String prompt,
    GenerationParams params, {
    List<LlamaContentPart>? parts,
  }) => _explainUndeclaredGenerationFailure(
    _generate(contextHandle, prompt, params, parts: parts),
    hasImages: false,
    hasAudio: false,
    speculativeDecoding: params.isSpeculativeDecodingEnabled,
  );

  Stream<List<int>> _generate(
    int contextHandle,
    String prompt,
    GenerationParams params, {
    List<LlamaContentPart>? parts,
  }) async* {
    final requestClock = Stopwatch()..start();
    resetPerformanceMetrics();
    resetNpuTurnPlacement();
    _lastGenerationLimit = null;
    _checkContextHandle(contextHandle);
    _requireConversationEngine();
    if (parts?.any((part) => part is LlamaVideoContent) ?? false) {
      throw UnsupportedError(_liteRtLmVideoUnsupportedMessage);
    }
    if (_hasMediaParts(parts)) {
      throw UnsupportedError('LiteRtLmBackend does not support media parts.');
    }
    _validateGenerationParams(params);
    if (params.thinkingBudget != null) {
      throw LlamaUnsupportedException(
        'LiteRtLmBackend applies GenerationParams.thinkingBudget only to native '
        'chat generation, where LiteRT-LM renders the prompt and tracks the '
        "bundle's thinking channel; raw prompt generation has no thinking "
        'budget.',
      );
    }
    final controls = _resolveGenerationControls(params, enableThinking: false);

    _cancelRequested = false;
    if (params.maxTokens <= 0) {
      return;
    }

    final client = await _ensureClientForGeneration(params);
    if (_cancelRequested) {
      return;
    }
    final rawPrompt = _withoutLeadingStartToken(client, prompt);
    if (rawPrompt.isEmpty) {
      throw LlamaArgumentException(
        prompt.isEmpty
            ? 'LiteRtLmBackend raw prompt generation needs prompt text: the '
                  'prompt is empty.'
            : 'LiteRtLmBackend raw prompt generation needs prompt text: the '
                  "prompt holds only the model's start token, which the "
                  'LiteRT-LM runtime adds itself.',
        name: 'prompt',
        invalidValue: prompt,
      );
    }
    final backend =
        _activeBackend ?? _backendNameFor(_modelParams ?? const ModelParams());
    final loraPath = _activeTextLoraPath();
    void createConversation(String? template) => client.createConversation(
      promptTemplate: template,
      temperature: params.temp,
      // Zero-temperature LiteRT GPU sampling needs a single greedy candidate.
      topK: liteRtLmEffectiveTopK(temperature: params.temp, topK: params.topK),
      topP: params.topP,
      seed: params.seed ?? _defaultSamplerSeed(),
      npuBackend: backend == 'npu',
      loraPath: loraPath,
    );
    createConversation(liteRtLmRawPromptTemplate);
    if (_cancelRequested) {
      client.cancel();
      return;
    }

    final stopSequences = params.stopSequences
        .where((sequence) => sequence.isNotEmpty)
        .toList(growable: false);
    final sw = Stopwatch()..start();
    Duration? timeToFirstToken;
    try {
      _npuTurnPlacementCleared = false;
      final stream = _streamGenerationOutput(
        client,
        backend,
        client.generate(
          rawPrompt,
          maxOutputTokens: params.maxTokens,
          repetitionPenalty: controls.repetitionPenalty,
          presencePenalty: controls.presencePenalty,
        ),
        stopSequences,
      );
      await for (final chunk in stream) {
        if (_cancelRequested) break;
        timeToFirstToken ??= requestClock.elapsed;
        yield chunk;
      }
      _recordGenerationUsage(client, timeToFirstToken, requestClock.elapsed);
    } finally {
      _captureLastNpuTurnId();
      sw.stop();
      try {
        _lastMetrics = client.readMetrics(
          wallMilliseconds: sw.elapsedMilliseconds,
        );
      } catch (_) {
        _lastMetrics = null;
      }
    }
  }

  /// Returns [prompt] without a leading start token, which the runtime adds
  /// before every prompt, so that a prompt holding one does not get two. As
  /// llama.cpp does, this compares tokens: ordinary text that tokenizes to the
  /// start token is removed only when the rest of the prompt keeps its tokens.
  /// Special-token text, such as Gemma's `<bos>`, which the runtime reads as
  /// the token but [LiteRtLmRuntimeClientContract.tokenize] does not, is
  /// removed as text.
  String _withoutLeadingStartToken(
    LiteRtLmRuntimeClientContract client,
    String prompt,
  ) {
    final start = _startToken ??= () {
      final tokens = client.tokenize('', addSpecial: true);
      final text = tokens.isEmpty ? '' : client.detokenize(tokens);
      return (
        tokens: tokens,
        text: text,
        plainText: _sameTokens(
          client.tokenize(text, addSpecial: false),
          tokens,
        ),
      );
    }();
    if (start.text.isEmpty || !prompt.startsWith(start.text)) {
      return prompt;
    }
    final rest = prompt.substring(start.text.length);
    if (!start.plainText) {
      return rest;
    }
    final keepsTokens = _sameTokens(
      client.tokenize(prompt, addSpecial: false),
      [...start.tokens, ...client.tokenize(rest, addSpecial: false)],
    );
    return keepsTokens ? rest : prompt;
  }

  static bool _sameTokens(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  bool get _hasDefaultTextEngine =>
      _client != null &&
      !_recreateClientAfterImageCancellation &&
      _activeSpeculativeDecoding == false &&
      _activeVisionEnabled == false &&
      _activeAudioEnabled == false;

  /// Admits the actual native provider, rather than relying on setter exports.
  Future<void> prepareJsonSchemaChat() =>
      _prepareJsonSchemaChat(requireDefaultEngine: false);

  Future<void> _prepareJsonSchemaChat({
    required bool requireDefaultEngine,
  }) async {
    if (_jsonSchemaAdmitted &&
        (!requireDefaultEngine || _hasDefaultTextEngine)) {
      return;
    }
    _requireConversationEngine();
    final qualified = _jsonSchemaQualifiedBackends();
    Never refuseBackend(String backend) => throw LlamaUnsupportedException(
      'Native JSON Schema chat is not qualified for the LiteRT-LM $backend '
      'backend on ${liteRtLmGateAbi()}'
      '${qualified.isEmpty ? '' : '; load with ${qualified.map((b) => 'ComputeDevice.$b').join(' or ')}'}.',
    );
    // The loaded backend includes the deprecated preferredBackend override.
    final loaded = _loadedBackend!;
    if (!qualified.contains(loaded)) refuseBackend(loaded);
    final routing = _templateRouting();
    final family = routing.family;
    final customTemplate = _modelParams?.chatTemplate;
    final String? promptTemplate;
    if (family?.id == 'qwen3' &&
        routing.rendersFamilyText &&
        (customTemplate == null || customTemplate == family!.template)) {
      promptTemplate = family!.template;
    } else if (family?.id == 'gemma4' &&
        !routing.rendersFamilyText &&
        customTemplate == null) {
      promptTemplate = null;
    } else {
      throw LlamaUnsupportedException(
        'Native JSON Schema chat is qualified only for Qwen3 with its canonical '
        'text template and Gemma 4 with its bundle template; custom templates '
        'and other model families are unqualified.',
      );
    }
    _cancelRequested = false;
    final client = requireDefaultEngine
        ? await _ensureClientForGeneration(
            const GenerationParams(),
            enableAudio: false,
          )
        : await _ensureClientForRuntime();
    // An automatic GPU load can run on the CPU instead.
    if (!qualified.contains(_activeBackend)) refuseBackend(_activeBackend!);
    if (!client.supportsJsonSchemaConstraints) {
      throw LlamaUnsupportedException(
        'Native JSON Schema chat requires all constraint-provider and thinking-config symbols. '
        'Use the packaged LiteRT-LM $liteRtLmReleaseTag runtime through the default ABI-selecting client; '
        'model and platform qualification still applies.',
      );
    }
    if (!client.supportsFinishReasons) {
      throw LlamaUnsupportedException(
        'Native JSON Schema chat requires a runtime that reports finish '
        'reasons, so that a reply cut off by maxTokens reports length instead '
        'of success.',
      );
    }
    try {
      client.createConversation(
        promptTemplate: promptTemplate,
        temperature: 0,
        topK: 1,
        topP: 1,
        jsonSchemaConstraints: true,
      );
    } catch (error) {
      if (error is! StateError && error is! LlamaModelException) rethrow;
      throw LlamaUnsupportedException(
        'The loaded LiteRT-LM model cannot construct its JSON Schema provider; the model tokenizer or EOS may be incompatible.',
      );
    }
    // Only Gemma 4 kept the constraint after its reasoning channel on real
    // models; Qwen3 with thinking produced unconstrained text.
    _jsonSchemaThinking =
        family!.id == 'gemma4' &&
        client.supportsJsonSchemaThinking &&
        _bundleBoundsThinking();
    _jsonSchemaAdmitted = true;
  }

  /// Whether the admitted model may reason before its schema-constrained reply.
  bool get supportsJsonSchemaChatThinking =>
      _jsonSchemaAdmitted && _jsonSchemaThinking;

  /// Shares the normal chat lifecycle, with a validated per-request schema.
  Stream<List<int>> generateJsonSchemaChat(
    int contextHandle,
    List<LlamaChatMessage> messages,
    GenerationParams params, {
    required String jsonSchema,
    bool enableThinking = false,
    Map<String, dynamic>? chatTemplateKwargs,
    DateTime? templateNow,
  }) async* {
    final requestClock = Stopwatch()..start();
    resetPerformanceMetrics();
    resetNpuTurnPlacement();
    _cancelRequested = false;
    validateJsonSchemaChatRequest(messages, params);
    jsonSchemaChatPayload(jsonDecode(jsonSchema) as Map<String, dynamic>);
    await _prepareJsonSchemaChat(requireDefaultEngine: true);
    if (_cancelRequested) return;
    validateJsonSchemaChatRequest(
      messages,
      params,
      enableThinking: enableThinking && !_jsonSchemaThinking,
    );
    var outputStarted = false;
    try {
      await for (final chunk in _generateChat(
        contextHandle,
        messages,
        params,
        toolChoice: ToolChoice.none,
        enableThinking: enableThinking,
        chatTemplateKwargs: chatTemplateKwargs,
        templateNow: templateNow,
        jsonSchema: jsonSchema,
        usageClock: requestClock,
      )) {
        outputStarted = true;
        yield chunk;
      }
    } catch (error) {
      if (error is! StateError && error is! LlamaModelException) rethrow;
      // The pre-check should refuse every schema the provider cannot compile;
      // the provider reports one only as an INTERNAL send failure.
      if (!outputStarted && '$error'.contains('INTERNAL (13)')) {
        throw LlamaUnsupportedException(
          'The native LiteRT-LM runtime refused the JSON Schema request '
          'before generation (INTERNAL).',
        );
      }
      // Native diagnostics can echo the schema or model paths.
      throw LlamaInferenceException(
        'Native JSON Schema chat failed during constrained decoding.',
      );
    }
    // maxTokens <= 0 generates nothing, so no finish reason is reported.
    if (params.maxTokens > 0 &&
        !_cancelRequested &&
        _lastGenerationLimit == null &&
        _client?.lastFinishReason != LiteRtLmFinishReason.stop) {
      _lastGenerationUsage = null;
      throw LlamaInferenceException(
        'Native JSON Schema chat ended without a stop or length finish '
        'reason, so the reply may be incomplete.',
      );
    }
  }

  /// Generates native chat from messages/tools instead of a rendered prompt.
  Stream<List<int>> generateChat(
    int contextHandle,
    List<LlamaChatMessage> messages,
    GenerationParams params, {
    List<Map<String, dynamic>>? tools,
    ToolChoice toolChoice = ToolChoice.auto,
    bool parallelToolCalls = false,
    bool enableThinking = true,
    Map<String, dynamic>? chatTemplateKwargs,
    DateTime? templateNow,
  }) {
    final (:maxNumImages, :enableAudio) = liteRtLmChatMedia(messages);
    return _explainUndeclaredGenerationFailure(
      _generateChat(
        contextHandle,
        messages,
        params,
        tools: tools,
        toolChoice: toolChoice,
        parallelToolCalls: parallelToolCalls,
        enableThinking: enableThinking,
        chatTemplateKwargs: chatTemplateKwargs,
        templateNow: templateNow,
      ),
      hasImages: maxNumImages != null,
      hasAudio: enableAudio,
      speculativeDecoding: params.isSpeculativeDecodingEnabled,
    );
  }

  bool _supportsToolCallConstraintProbe() {
    final active = _client;
    if (active != null) return active.supportsToolCallConstraintProbe;
    final injected = _injectedToolCallConstraintProbe;
    if (injected != null) return injected();
    return _runtimeToolCallConstraintProbe ??=
        createLiteRtLmSelectedServiceClient(
          libraryPath: _runtimeLibraryPath,
          npuDispatchResolver: _npuDispatchResolver,
        ).supportsToolCallConstraintProbe;
  }

  String? _encodeValidToolConstraintProbe(
    List<Map<String, dynamic>> tools, {
    required String toolChoiceJson,
  }) {
    final String toolsJson;
    try {
      toolsJson = jsonEncode(tools);
    } on Object {
      return null;
    }
    return isValidLiteRtLmToolConstraintProbeInput(
          toolsJson,
          toolChoiceJson: toolChoiceJson,
        )
        ? toolsJson
        : null;
  }

  static final _quotedOrMultilineName = RegExp(r'["\r\n]');

  static LlamaUnsupportedException _rejectedToolDefinitions(String toolsJson) {
    const maxReportedNames = 4;
    final tools = jsonDecode(toolsJson) as List;
    final names = <String>[];
    for (final tool in tools) {
      final declaration = tool['function'] ?? tool;
      final name = declaration['name'] as String;
      if (names.length < maxReportedNames) {
        names.add(_diagnosticLabel(name));
      }
      if (_quotedOrMultilineName.hasMatch(name)) {
        return LlamaUnsupportedException(
          'LiteRT-LM rejected tool ${_diagnosticLabel(name)} for ToolChoice.required. '
          'Rename the tool to remove quotes or line breaks.',
        );
      }
      if (_findQuotedOrMultilineProperty(
            declaration['parameters'],
            'parameters',
          )
          case (:final property, :final path)) {
        return LlamaUnsupportedException(
          'LiteRT-LM rejected parameter ${_diagnosticLabel(property)} of tool '
          '${_diagnosticLabel(name)} at ${_diagnosticLabel(path, limit: 180)} '
          'for ToolChoice.required. '
          'Rename the parameter to remove quotes or line breaks.',
        );
      }
    }
    final hidden = tools.length - names.length;
    final suffix = hidden > 0 ? ', and $hidden more' : '';
    return LlamaUnsupportedException(
      'LiteRT-LM rejected the tool definitions for ToolChoice.required: '
      '${names.join(', ')}$suffix.',
    );
  }

  static String _diagnosticLabel(String value, {int limit = 80}) {
    if (value.length < limit) {
      final encoded = jsonEncode(value);
      if (encoded.length <= limit) return encoded;
    }
    final label = StringBuffer('"');
    for (final rune in value.runes) {
      final encoded = jsonEncode(String.fromCharCode(rune));
      final fragment = encoded.substring(1, encoded.length - 1);
      if (label.length + fragment.length > limit - 2) return '$label…"';
      label.write(fragment);
    }
    return '$label"';
  }

  static ({String property, String path})? _findQuotedOrMultilineProperty(
    Object? schema,
    String path,
  ) {
    if (schema is! Map) return null;
    for (final keyword in [
      'properties',
      r'$defs',
      'definitions',
      'patternProperties',
      'dependentSchemas',
    ]) {
      final entries = schema[keyword];
      if (entries is! Map<String, dynamic>) continue;
      for (final entry in entries.entries) {
        final key = entry.key.replaceAll('~', '~0').replaceAll('/', '~1');
        final child = '$path/$keyword/$key';
        if (keyword == 'properties' &&
            _quotedOrMultilineName.hasMatch(entry.key)) {
          return (property: entry.key, path: child);
        }
        final invalid = _findQuotedOrMultilineProperty(entry.value, child);
        if (invalid != null) return invalid;
      }
    }
    for (final keyword in [
      'items',
      'prefixItems',
      'additionalItems',
      'anyOf',
      'oneOf',
      'allOf',
      'additionalProperties',
      'unevaluatedProperties',
      'unevaluatedItems',
      'contains',
      'propertyNames',
      'not',
      'if',
      'then',
      'else',
    ]) {
      final child = schema[keyword];
      if (child is List) {
        for (final (index, item) in child.indexed) {
          final invalid = _findQuotedOrMultilineProperty(
            item,
            '$path/$keyword/$index',
          );
          if (invalid != null) return invalid;
        }
      } else {
        final invalid = _findQuotedOrMultilineProperty(child, '$path/$keyword');
        if (invalid != null) return invalid;
      }
    }
    return null;
  }

  /// Probes whether the loaded LiteRT-LM model compiles native tool-call
  /// constraints for [tools] and [toolChoice].
  Future<bool> probeNativeToolCallConstraints({
    required List<Map<String, dynamic>> tools,
    required ToolChoice toolChoice,
    LiteRtLmToolConstraintTurn? turn,
  }) async {
    _requireConversationEngine();
    if (toolChoice == ToolChoice.none || tools.isEmpty) {
      return false;
    }
    if (_modelProcessorImplementsToolConstraints == false ||
        !_supportsToolCallConstraintProbe()) {
      return false;
    }
    final toolChoiceJson = switch (toolChoice) {
      ToolChoice.auto => '"auto"',
      ToolChoice.required => '"required"',
      ToolChoice.none => null,
    };
    if (toolChoiceJson == null) return false;
    final toolsJson = _encodeValidToolConstraintProbe(
      tools,
      toolChoiceJson: toolChoiceJson,
    );
    if (toolsJson == null) {
      return false;
    }
    if (nativeSettlement != LiteRtLmNativeSettlement.settled) {
      throw LlamaStateException(
        'Settle LiteRT-LM native work before probing tool-call constraints.',
      );
    }
    _cancelRequested = false;
    final settings = turn == null
        ? null
        : (
            speculativeDecoding: turn.params.isSpeculativeDecodingEnabled,
            maxNumImages: turn.maxNumImages,
            audio: turn.enableAudio,
            backend: _activeBackend ?? _backendNameFor(_modelParams!),
          );
    if (settings != null &&
        _modelProcessorImplementsToolConstraints == null &&
        _toolConstraintBuildFailure != null) {
      final result = await _recoverEngineForToolConstraintProbe(
        toolsJson,
        toolChoiceJson,
        settings,
      );
      switch (result) {
        case LiteRtLmToolConstraintProbeResult.modelUnsupported:
          return false;
        case LiteRtLmToolConstraintProbeResult.rejected:
          throw _rejectedToolDefinitions(toolsJson);
        case LiteRtLmToolConstraintProbeResult.supported:
          break;
      }
    }
    final LiteRtLmRuntimeClientContract client;
    try {
      client = turn == null
          ? _client ?? await _ensureClientForRuntime()
          : await _ensureClientForGeneration(
              turn.params,
              maxNumImages: turn.maxNumImages,
              enableAudio: turn.enableAudio,
              toolConstraintAdmission: true,
            );
    } on _LiteRtLmCacheCreationCancelled {
      if (turn == null) rethrow;
      throw const NativeToolConstraintProbeCancelled();
    } on NativeToolConstraintProbeCancelled {
      rethrow;
    } catch (error, stackTrace) {
      if (turn == null) rethrow;
      final explanation = _explainUndeclaredFailure(
        error,
        hasImages: turn.maxNumImages != null,
        hasAudio: turn.enableAudio,
        speculativeDecoding: turn.params.isSpeculativeDecodingEnabled,
      );
      final failure = explanation == null
          ? error
          : UnsupportedError(explanation);
      if (_toolConstraintProbeRetry ==
          _ToolConstraintProbeRetry.afterFailedBuild) {
        _toolConstraintBuildFailure ??= (
          error: failure,
          stack: stackTrace,
          settings: settings!,
        );
      }
      if (_cancelRequested &&
          nativeSettlement == LiteRtLmNativeSettlement.settled) {
        throw const NativeToolConstraintProbeCancelled();
      }
      Error.throwWithStackTrace(failure, stackTrace);
    }
    if (_cancelRequested) throw const NativeToolConstraintProbeCancelled();
    if (_modelProcessorImplementsToolConstraints == false) return false;
    final result = _probeToolConstraints(client, toolsJson, toolChoiceJson);
    if (result == LiteRtLmToolConstraintProbeResult.rejected &&
        toolChoice == ToolChoice.required &&
        turn != null) {
      throw _rejectedToolDefinitions(toolsJson);
    }
    return result == LiteRtLmToolConstraintProbeResult.supported;
  }

  Future<LiteRtLmToolConstraintProbeResult>
  _recoverEngineForToolConstraintProbe(
    String toolsJson,
    String toolChoiceJson,
    _LiteRtLmAdmissionEngineSettings turnSettings,
  ) async {
    final original = _toolConstraintBuildFailure!;
    Never reportUnavailableEngine() {
      if (turnSettings == original.settings) {
        Error.throwWithStackTrace(original.error, original.stack);
      }
      throw LlamaUnsupportedException(
        'LiteRT-LM has no usable engine to probe ToolChoice.required for this '
        'request after recovery. Run a plain turn with compatible settings '
        'before retrying.',
      );
    }

    var client = _recreateClientAfterImageCancellation ? null : _client;
    if (client == null) {
      if (_toolConstraintProbeRetry !=
          _ToolConstraintProbeRetry.afterFailedBuild) {
        _toolConstraintProbeRetry = _ToolConstraintProbeRetry.used;
        reportUnavailableEngine();
      }
      final settings = _lastWorkingEngineSettings;
      try {
        client = await _ensureClientForRuntime(
          speculativeDecoding: settings?.speculativeDecoding,
          maxNumImages: settings?.maxNumImages,
          enableVision: settings?.vision,
          enableAudio: settings?.audio,
          onEngineCreationStarted: () {
            _toolConstraintProbeRetry = _ToolConstraintProbeRetry.used;
          },
        );
      } on _LiteRtLmCacheCreationCancelled {
        throw const NativeToolConstraintProbeCancelled();
      } catch (_) {
        _toolConstraintProbeRetry = _ToolConstraintProbeRetry.used;
        if (_cancelRequested &&
            nativeSettlement == LiteRtLmNativeSettlement.settled) {
          throw const NativeToolConstraintProbeCancelled();
        }
        reportUnavailableEngine();
      }
    }

    // A spent recovery restricts new builds while the processor is unknown.
    // An ordinary turn can still have supplied an engine for the next probe.
    _toolConstraintProbeRetry = _ToolConstraintProbeRetry.probeRecovered;
    if (_cancelRequested) throw const NativeToolConstraintProbeCancelled();
    final LiteRtLmToolConstraintProbeResult result;
    try {
      result = _probeToolConstraints(client, toolsJson, toolChoiceJson);
    } on NativeToolConstraintProbeCancelled {
      rethrow;
    } catch (_) {
      _toolConstraintProbeRetry = _ToolConstraintProbeRetry.used;
      if (turnSettings == original.settings) {
        Error.throwWithStackTrace(original.error, original.stack);
      }
      rethrow;
    }
    _toolConstraintProbeRetry = _ToolConstraintProbeRetry.used;
    return result;
  }

  LiteRtLmToolConstraintProbeResult _probeToolConstraints(
    LiteRtLmRuntimeClientContract client,
    String toolsJson,
    String toolChoiceJson,
  ) {
    final result = client.probeToolCallConstraint(
      toolsJson,
      toolChoiceJson: toolChoiceJson,
    );
    // Only a successful compilation or the base processor's refusal identifies
    // a property of the bundle's processor across engine settings.
    switch (result) {
      case LiteRtLmToolConstraintProbeResult.modelUnsupported:
        _modelProcessorImplementsToolConstraints = false;
        _toolConstraintBuildFailure = null;
      case LiteRtLmToolConstraintProbeResult.supported:
        _modelProcessorImplementsToolConstraints = true;
        _toolConstraintBuildFailure = null;
      case LiteRtLmToolConstraintProbeResult.rejected:
        break;
    }
    return result;
  }

  UnsupportedError _requiredToolChoiceUnsupportedError() => UnsupportedError(
    'LiteRT-LM cannot provide ToolChoice.required enforcement for this '
    'request. Use ToolChoice.auto for best-effort tool calling, or use a '
    'grammar-capable backend such as llama.cpp for required tool calls.',
  );

  Stream<List<int>> _generateChat(
    int contextHandle,
    List<LlamaChatMessage> messages,
    GenerationParams params, {
    List<Map<String, dynamic>>? tools,
    ToolChoice toolChoice = ToolChoice.auto,
    bool parallelToolCalls = false,
    bool enableThinking = true,
    Map<String, dynamic>? chatTemplateKwargs,
    DateTime? templateNow,
    String? jsonSchema,
    Stopwatch? usageClock,
  }) async* {
    final requestClock = usageClock ?? (Stopwatch()..start());
    resetPerformanceMetrics();
    resetNpuTurnPlacement();
    _lastGenerationLimit = null;
    _checkContextHandle(contextHandle);
    _requireConversationEngine();
    if (messages.isEmpty) {
      throw ArgumentError('LiteRT-LM native chat generation needs a message.');
    }
    if (messages.last.role == LlamaChatRole.system) {
      throw UnsupportedError(
        'LiteRtLmBackend native chat generation cannot send a system message '
        'as the active turn.',
      );
    }
    const requiredChoiceJson = '"required"';
    final nativeTools = _nativeToolsFor(toolChoice, tools);
    String? requiredToolsJson;
    if (toolChoice == ToolChoice.required) {
      if (nativeTools == null ||
          jsonSchema != null ||
          _modelProcessorImplementsToolConstraints == false ||
          !_supportsToolCallConstraintProbe()) {
        throw _requiredToolChoiceUnsupportedError();
      }
      requiredToolsJson = _encodeValidToolConstraintProbe(
        nativeTools,
        toolChoiceJson: requiredChoiceJson,
      );
      if (requiredToolsJson == null) {
        throw _requiredToolChoiceUnsupportedError();
      }
    }
    if (parallelToolCalls) {
      throw UnsupportedError(
        'LiteRtLmBackend native chat generation does not expose a parallel '
        'tool-call switch.',
      );
    }
    _validateGenerationParams(params);
    final controls = _resolveGenerationControls(
      params,
      enableThinking: enableThinking,
    );

    _cancelRequested = false;
    if (params.maxTokens <= 0) {
      return;
    }

    final seed = _nativeConversationSeed(messages.take(messages.length - 1));
    final activeMessageJson = jsonEncode(
      _chatMessageToNativeJson(messages.last),
    );
    final (:maxNumImages, :enableAudio) = liteRtLmChatMedia(messages);
    final client = await _ensureClientForGeneration(
      params,
      maxNumImages: maxNumImages,
      enableAudio: enableAudio,
    );
    if (_cancelRequested) {
      return;
    }
    final backend =
        _activeBackend ?? _backendNameFor(_modelParams ?? const ModelParams());
    if (requiredToolsJson != null) {
      if (!client.supportsToolCallConstraintProbe) {
        throw _requiredToolChoiceUnsupportedError();
      }
      switch (_probeToolConstraints(
        client,
        requiredToolsJson,
        requiredChoiceJson,
      )) {
        case LiteRtLmToolConstraintProbeResult.rejected:
          throw _rejectedToolDefinitions(requiredToolsJson);
        case LiteRtLmToolConstraintProbeResult.modelUnsupported:
          throw _requiredToolChoiceUnsupportedError();
        case LiteRtLmToolConstraintProbeResult.supported:
          break;
      }
    }
    final useToolCallConstraints = requiredToolsJson != null;
    final loraPath = _activeTextLoraPath();
    final extraContext = _nativeExtraContext(
      chatTemplateKwargs: chatTemplateKwargs,
      templateNow: templateNow,
      enableThinking: enableThinking,
    );
    final routing = _templateRouting();
    final promptTemplate =
        maxNumImages == null && !enableAudio && routing.rendersFamilyText
        ? _modelParams?.chatTemplate ?? routing.family?.template
        : null;
    void createConversation(String? template, {bool seeded = true}) =>
        client.createConversation(
          promptTemplate: template,
          systemMessage: seeded ? seed.systemMessage : null,
          messages: seeded ? seed.messages : null,
          tools: seeded ? nativeTools : null,
          extraContext: seeded ? extraContext : null,
          temperature: params.temp,
          // Zero-temperature LiteRT GPU sampling needs a single greedy
          // candidate.
          topK: liteRtLmEffectiveTopK(
            temperature: params.temp,
            topK: params.topK,
          ),
          topP: params.topP,
          seed: params.seed ?? _defaultSamplerSeed(),
          npuBackend: backend == 'npu',
          loraPath: loraPath,
          jsonSchemaConstraints: jsonSchema != null,
          toolCallConstraints: seeded && useToolCallConstraints,
        );
    if (promptTemplate == null) {
      _createBundleTemplateConversation(
        client,
        create: createConversation,
        createProbe: (template) => createConversation(template, seeded: false),
      );
    } else {
      createConversation(promptTemplate);
    }
    if (_cancelRequested) {
      client.cancel();
      return;
    }

    final stopSequences = params.stopSequences
        .where((sequence) => sequence.isNotEmpty)
        .toList(growable: false);
    final sw = Stopwatch()..start();
    Duration? timeToFirstToken;
    var outputStarted = false;
    try {
      _npuTurnPlacementCleared = false;
      final stream = _streamGenerationOutput(
        client,
        backend,
        client.generateMessageJson(
          activeMessageJson,
          jsonSchema: jsonSchema,
          toolChoiceJson: useToolCallConstraints ? requiredChoiceJson : null,
          visualTokenBudget: maxNumImages == null
              ? null
              : client.resolveDefaultVisualTokenBudget(
                  _gemma4DefaultVisualTokenBudget,
                ),
          maxOutputTokens: params.maxTokens,
          repetitionPenalty: controls.repetitionPenalty,
          presencePenalty: controls.presencePenalty,
          thinkingTokenBudget: controls.thinkingTokenBudget,
        ),
        stopSequences,
        onSourceChunk: () => outputStarted = true,
      );
      await for (final chunk in stream) {
        if (_cancelRequested) break;
        timeToFirstToken ??= requestClock.elapsed;
        yield chunk;
      }
      _recordGenerationUsage(client, timeToFirstToken, requestClock.elapsed);
    } on StateError catch (error, stackTrace) {
      _throwSendFailure(
        error,
        error.message,
        stackTrace,
        outputStarted: outputStarted,
        promptTemplate: promptTemplate,
        withNote: StateError.new,
      );
    } on LiteRtLmSendFailureException catch (error, stackTrace) {
      _throwSendFailure(
        error,
        error.message,
        stackTrace,
        outputStarted: outputStarted,
        promptTemplate: promptTemplate,
        withNote: (message) =>
            LiteRtLmSendFailureException(message, error.details),
      );
    } finally {
      _captureLastNpuTurnId();
      sw.stop();
      // A fresh conversation can retain degraded image-generation state after
      // cancellation. Reinitialize the engine on its next use, only after the
      // callback family has drained; this costs one engine initialization.
      if (maxNumImages != null &&
          (_cancelRequested ||
              client.lastFinishReason == LiteRtLmFinishReason.cancelled) &&
          nativeSettlement == LiteRtLmNativeSettlement.settled) {
        _recreateClientAfterImageCancellation = true;
      }
      try {
        _lastMetrics = client.readMetrics(
          wallMilliseconds: sw.elapsedMilliseconds,
        );
      } catch (_) {
        _lastMetrics = null;
      }
    }
  }

  /// Rethrows [error], a failed native send, naming the template in use when
  /// the failure came before any output and that template is known not to
  /// read the content the runtime gives it.
  ///
  /// The runtime reports a template that fails to render only as a failed
  /// send, and from v0.18 it renders with content as a list of parts.
  Never _throwSendFailure(
    Object error,
    String message,
    StackTrace stackTrace, {
    required bool outputStarted,
    required Object Function(String message) withNote,
    String? promptTemplate,
  }) {
    final String? note;
    if (outputStarted) {
      note = null;
    } else if (promptTemplate == null) {
      note = _bundleTemplateMisreadsContent
          ? 'The chat template of this bundle does not read message content '
                'as the runtime passes it: from LiteRT-LM v0.18 that is a '
                'list of {"type": "text", "text": ...} parts, and llamadart '
                'could not adapt the template, so it can fail here. Use a '
                'bundle whose template reads content parts.'
          : null;
    } else {
      note = _modelParams?.chatTemplate == null
          ? null
          : 'ModelParams.chatTemplate is set: from LiteRT-LM v0.18 the '
                'runtime passes each message content to the template as a '
                'list of {"type": "text", "text": ...} parts, so a template '
                'that reads content as a string can fail here.';
    }
    if (note == null) {
      Error.throwWithStackTrace(error, stackTrace);
    }
    Error.throwWithStackTrace(withNote('$message $note'), stackTrace);
  }

  /// Creates a conversation that renders with the bundle's own template.
  ///
  /// [create] creates the conversation of the request and [createProbe] one
  /// with the same session and no messages, each with the bundle template
  /// when its argument is null and with the given template otherwise.
  ///
  /// From LiteRT-LM v0.18 the runtime passes every template content as a list
  /// of parts and no longer turns a single text part back into a string for a
  /// template that reads content as one. The first use of a loaded model
  /// decides, once, whether its conversations use
  /// [liteRtLmTextContentAdapter] around the template read from the bundle.
  void _createBundleTemplateConversation(
    LiteRtLmRuntimeClientContract client, {
    required void Function(String? template) create,
    required void Function(String? template) createProbe,
  }) {
    if (!_bundleTemplateProbed) {
      _probeBundleTemplate(client, createProbe);
      _bundleTemplateProbed = true;
    }
    create(_bundleTemplateAdapter);
  }

  /// Renders [liteRtLmContentShapeProbeMessage] alone with the bundle template
  /// and, when its text does not come out as text, with the adapter.
  ///
  /// A template that renders the text is left alone. Otherwise the adapter is
  /// adopted when it renders the text; when it does not, or the template
  /// cannot be read from the bundle, the bundle template stays and a warning
  /// says so.
  void _probeBundleTemplate(
    LiteRtLmRuntimeClientContract client,
    void Function(String? template) createProbe,
  ) {
    if (!client.supportsMessageRendering) {
      return;
    }
    // A failed native render is a StateError from the legacy client and a
    // LlamaModelException from the C API 1.0 client.
    bool rendersProbeText() {
      try {
        return liteRtLmRendersProbeText(
          client.renderMessageToString(liteRtLmContentShapeProbeMessage),
        );
      } on StateError {
        return false;
      } on LlamaModelException {
        return false;
      }
    }

    createProbe(null);
    if (rendersProbeText()) {
      return;
    }
    final bundleTemplate = _readBundleChatTemplate(_modelPath!);
    if (bundleTemplate != null) {
      final adapter = liteRtLmTextContentAdapter(bundleTemplate);
      try {
        createProbe(adapter);
        if (rendersProbeText()) {
          _bundleTemplateAdapter = adapter;
          return;
        }
      } on StateError {
        // The legacy runtime rejected the adapted template.
      } on LlamaModelException {
        // The C API 1.0 runtime rejected the adapted template.
      } on LlamaUnsupportedException {
        // The runtime takes no conversation template.
      }
    }
    _bundleTemplateMisreadsContent = true;
    _warn(
      'The chat template of this LiteRT-LM bundle does not render the text '
      'of a message as the runtime passes it: from LiteRT-LM v0.18 that is '
      'a list of {"type": "text", "text": ...} parts. llamadart could not '
      'adapt the template, so requests can fail or get degraded replies. '
      'Use a bundle whose template reads content parts.',
    );
  }

  /// Cancels the active LiteRT-LM conversation if one is running.
  void cancelGeneration() {
    cancelToolConstraintProbe();
    _client?.cancel();
    // Late subscription cancels can follow a settled image turn, so cancelling
    // an idle image-enabled engine also costs one reinitialization before reuse.
    if (_activeVisionEnabled == true &&
        (_activeMaxNumImages ?? 0) > 0 &&
        nativeSettlement == LiteRtLmNativeSettlement.settled) {
      _recreateClientAfterImageCancellation = true;
    }
  }

  /// Interrupts tool-constraint admission without cancelling a conversation.
  void cancelToolConstraintProbe() {
    _cancelRequested = true;
    _creationWaitCancelled = true;
  }

  /// Tokenizes text with the loaded LiteRT-LM model tokenizer.
  Future<List<int>> tokenize(
    int modelHandle,
    String text,
    bool addSpecial,
  ) async {
    _checkModelHandle(modelHandle);
    final client = await _ensureClientForRuntime();
    return client.tokenize(text, addSpecial: addSpecial);
  }

  /// Tokenizes [prompt] as native prefill reads it: without a leading start
  /// token, which the runtime then adds once.
  Future<List<int>> tokenizeRuntimePrompt(
    int modelHandle,
    String prompt,
  ) async {
    _checkModelHandle(modelHandle);
    final client = await _ensureClientForRuntime();
    return client.tokenize(
      _withoutLeadingStartToken(client, prompt),
      addSpecial: true,
    );
  }

  /// Detokenizes token IDs with the loaded LiteRT-LM model tokenizer.
  Future<String> detokenize(
    int modelHandle,
    List<int> tokens,
    bool special,
  ) async {
    _checkModelHandle(modelHandle);
    if (special) {
      throw UnsupportedError(
        'LiteRtLmBackend does not support detokenizing special tokens.',
      );
    }
    final client = await _ensureClientForRuntime();
    return client.detokenize(tokens);
  }

  /// What the loaded bundle declares in its section metadata: image and
  /// audio input, and a speculative decoding drafter.
  ///
  /// Null when no model is loaded or the runtime cannot read the
  /// declaration.
  ({bool vision, bool audio, bool speculativeDecoding})? bundleCapabilities() {
    final modelPath = _modelPath;
    if (!_modelLoaded || modelPath == null) {
      return null;
    }
    if (_bundleCapabilitiesRead) {
      return _bundleCapabilities;
    }
    try {
      _bundleCapabilities = _readBundleCapabilities(
        _modelLink?.path ?? modelPath,
      );
      if (_bundleCapabilities == null) {
        _warn(
          'The LiteRT-LM runtime did not report the bundle capabilities; '
          'reporting no image or audio input.',
        );
      }
    } catch (error) {
      _warn('Could not read the LiteRT-LM bundle capabilities.', error);
    }
    _bundleCapabilitiesRead = true;
    return _bundleCapabilities;
  }

  Stream<List<int>> _explainUndeclaredGenerationFailure(
    Stream<List<int>> generation, {
    required bool hasImages,
    required bool hasAudio,
    required bool speculativeDecoding,
  }) async* {
    var produced = false;
    try {
      await for (final chunk in generation) {
        produced = true;
        yield chunk;
      }
    } catch (error, stackTrace) {
      if (produced) rethrow;
      final explanation = _explainUndeclaredFailure(
        error,
        hasImages: hasImages,
        hasAudio: hasAudio,
        speculativeDecoding: speculativeDecoding,
      );
      if (explanation == null) rethrow;
      Error.throwWithStackTrace(UnsupportedError(explanation), stackTrace);
    }
  }

  // The bundle declaration explains a failure after the runtime attempts
  // the request. A declaration alone does not reject it.
  String? _explainUndeclaredFailure(
    Object error, {
    required bool hasImages,
    required bool hasAudio,
    required bool speculativeDecoding,
  }) {
    if (_cancelRequested ||
        error is UnsupportedError ||
        error is ArgumentError ||
        error is LlamaUnsupportedException) {
      return null;
    }
    final bundle = bundleCapabilities();
    final missing = [
      if (hasImages && bundle?.vision == false) 'image encoder',
      if (hasAudio && bundle?.audio == false) 'audio encoder',
      if (speculativeDecoding && bundle?.speculativeDecoding == false)
        'speculative decoding drafter',
    ];
    if (missing.isEmpty) return null;
    return 'LiteRtLmBackend: the runtime could not run this request, and the '
        'loaded bundle declares no ${missing.join(' or ')}. Use a bundle '
        'with it, or leave it out of the request. Runtime error: $error';
  }

  /// Returns metadata from the bundle name, declarations and template override.
  Map<String, String> getMetadata(int modelHandle) {
    _checkModelHandle(modelHandle);
    final modelPath = _modelPath;
    final modelName = modelPath == null
        ? null
        : File(modelPath).uri.pathSegments.last;
    final metadata = <String, String>{
      'general.architecture': 'litert-lm',
      'general.file_type': 'litertlm',
    };
    if (modelName != null) {
      metadata['general.name'] = modelName;
    }
    if (_modelParams case final params?) {
      metadata['llm.context_length'] = params.contextSize.toString();
    }
    if (modelPath == null) {
      return metadata;
    }
    final routing = _templateRouting();
    if (routing.family case final family?) {
      metadata['tokenizer.ggml.bos_token'] = family.bosToken;
      metadata['tokenizer.ggml.eos_token'] = family.eosToken;
    }
    final parsingTemplate =
        _modelParams?.chatTemplate ?? routing.family?.template;
    if (parsingTemplate == null) {
      return metadata;
    }
    final runtimeTemplate = routing.rendersFamilyText
        ? parsingTemplate
        : _readBundleChatTemplate(modelPath) ?? parsingTemplate;
    metadata['tokenizer.chat_template'] = runtimeTemplate;
    if (runtimeTemplate != parsingTemplate) {
      metadata[parsingChatTemplateMetadataKey] = parsingTemplate;
      // Gemma 3 and 3n format tool responses as text before rendering Jinja.
      if (routing.family?.id == 'gemma4') {
        metadata[runtimeToolPartsMetadataKey] = 'true';
      }
    }
    return metadata;
  }

  /// The built-in template Dart parses the loaded bundle with, and whether
  /// the runtime renders it, or [ModelParams.chatTemplate], for text-only
  /// chats instead of the bundle's own template.
  ///
  /// Older Qwen3 bundles use a native ChatML template that ignores
  /// enable_thinking, so text-only chats render the template the Dart parser
  /// uses, which closes the reasoning prefix when thinking is off. Media and
  /// every other family keep the native model-specific processor.
  ({
    LiteRtLmChatTemplate? family,
    bool rendersFamilyText,
    bool vetoedGemma4Filename,
  })
  _templateRouting() {
    final modelPath = _modelPath!;
    final modelName = File(
      modelPath,
    ).uri.pathSegments.last.toLowerCase().replaceAll('_', '-');
    final filenameTemplate = _resolveBuiltinTemplate(modelName);
    final olderGemmaFilename =
        filenameTemplate?.id == 'gemma' || filenameTemplate?.id == 'gemma3n';
    if ((filenameTemplate == null || olderGemmaFilename) &&
        readLiteRtLmBundleMediaProcessor(modelPath)?.family ==
            _functionGemmaModelType) {
      return (
        family: kLiteRtLmChatTemplates.singleWhere(
          (item) => item.id == 'functiongemma',
        ),
        rendersFamilyText: false,
        vetoedGemma4Filename: false,
      );
    }
    if (olderGemmaFilename &&
        readLiteRtLmBundleMetadata(modelPath)?.isGemma4 == true) {
      return (
        family: kLiteRtLmChatTemplates.singleWhere(
          (item) => item.id == 'gemma4',
        ),
        rendersFamilyText: false,
        vetoedGemma4Filename: false,
      );
    }
    final candidateModelType = filenameTemplate?.id == 'gemma4'
        ? readLiteRtLmBundleMediaProcessor(modelPath)?.family
        : null;
    final conflictingFamily =
        _gemma4FilenameConflictingFamilies.contains(candidateModelType)
        ? candidateModelType
        : null;
    final vetoedGemma4Filename = conflictingFamily != null;
    final namedTemplate = vetoedGemma4Filename ? null : filenameTemplate;
    final unnamedTemplate = namedTemplate == null
        ? _resolveUnnamedTemplate(conflictingFamily: conflictingFamily)
        : null;
    return (
      family: namedTemplate ?? unnamedTemplate,
      rendersFamilyText:
          (!vetoedGemma4Filename &&
              RegExp(r'qwen-?3(?:[^.\d]|$)').hasMatch(modelName)) ||
          unnamedTemplate?.id == 'qwen3',
      vetoedGemma4Filename: vetoedGemma4Filename,
    );
  }

  /// Looks for a built-in template matching the filename [modelName].
  /// [_templateRouting] handles the metadata fallback.
  LiteRtLmChatTemplate? _resolveBuiltinTemplate(String modelName) {
    final normalized = modelName.toLowerCase().replaceAll('_', '-');
    for (final template in kLiteRtLmChatTemplates) {
      if (template.matches(normalized)) {
        return template;
      }
    }
    return null;
  }

  // Generic ChatML and thinking markers are shared by several Qwen families.
  // Only a family declaration or the complete canonical template opts in.
  LiteRtLmChatTemplate? _resolveUnnamedTemplate({int? conflictingFamily}) {
    if (conflictingFamily != null && conflictingFamily != _qwen3ModelType) {
      return null;
    }
    final qwen3 = kLiteRtLmChatTemplates.singleWhere(
      (item) => item.id == 'qwen3',
    );
    if (conflictingFamily == _qwen3ModelType) return qwen3;
    final metadata = readLiteRtLmBundleMetadata(_modelPath!);
    final template = _modelParams?.chatTemplate ?? metadata?.chatTemplate;
    if (metadata?.isQwen3 == true ||
        (template != null &&
            template.trimLeft().startsWith(qwen3.template.trim()))) {
      return qwen3;
    }
    if (metadata?.isGemma4 == true) {
      return kLiteRtLmChatTemplates.singleWhere((item) => item.id == 'gemma4');
    }
    return null;
  }

  /// Returns the active backend name.
  String getActiveBackendName() {
    final backend =
        _activeBackend ?? liteRtLmDefaultNativeBackendForCurrentPlatform();
    return 'LiteRT-LM $backend';
  }

  /// Returns the backend choices available on this platform.
  List<String> getAvailableBackendInfo() {
    return liteRtLmAvailableNativeBackendsForCurrentPlatform();
  }

  /// Returns the selected load configuration for [contextHandle].
  LlamaLoadReport? getLoadReport(int contextHandle) {
    final params = _modelParams;
    final backend = _activeBackend;
    if (_contextHandle != contextHandle || params == null || backend == null) {
      return null;
    }
    final device = switch (backend) {
      liteRtLmCpuBackend => ComputeDevice.cpu,
      liteRtLmNpuBackend => ComputeDevice.npu,
      _ => ComputeDevice.gpu,
    };
    final placement = device == ComputeDevice.npu
        ? _client?.reportedNpuPlacement ??
              _rejectedNpuPlacement ??
              const LiteRtLmNpuPlacementReport()
        : null;
    final resolvedSettings = placement?.resolvedSettings;
    return LlamaLoadReport(
      runtime: LlamaRuntime.liteRtLm,
      requestedDevice: _requestedDevice,
      device: device,
      backendName: getActiveBackendName(),
      gpuLayers: getResolvedGpuLayers()!,
      contextSize: getContextSize(contextHandle),
      threads:
          _engineSettled &&
              device == ComputeDevice.cpu &&
              params.numberOfThreads != 0
          ? params.numberOfThreads
          : null,
      threadsBatch: null,
      isProvisional: !_engineSettled,
      liteRtLmNpuPlacement: _npuTurnPlacementCleared && placement != null
          ? LiteRtLmNpuPlacementReport(
              compatibility: placement.compatibility,
              engine: placement.engine,
              resolvedSettings: resolvedSettings,
            )
          : placement,
      adjustments: List.unmodifiable([
        ?_gpuEngineFallback,
        if (resolvedSettings != null && resolvedSettings.missingNpuMetadata)
          LlamaLoadAdjustment(
            kind: LlamaLoadAdjustmentKind.npuMetadataMissing,
            message: liteRtLmNpuMissingMetadataMessage(resolvedSettings),
          ),
        if (placement != null && !_engineSettled)
          const LlamaLoadAdjustment(
            kind: LlamaLoadAdjustmentKind.devicePlacementUnverified,
            message:
                'LiteRT-LM selected NPU for initialization. '
                'Inference requires the runtime to confirm NPU admission.',
          ),
      ]),
    );
  }

  /// Returns the resolved GPU layer count analogue for LiteRT-LM.
  int? getResolvedGpuLayers() {
    final backend =
        _activeBackend ?? liteRtLmDefaultNativeBackendForCurrentPlatform();
    return backend == liteRtLmCpuBackend ? 0 : ModelParams.maxGpuLayers;
  }

  /// Invalidates metrics when an admitted generation produces no runtime run.
  void resetPerformanceMetrics() {
    _lastMetrics = null;
    _lastGenerationUsage = null;
  }

  /// Clears placement when a request can finish before its native send.
  void resetNpuTurnPlacement() {
    _captureLastNpuTurnId();
    _npuTurnPlacementCleared = true;
    _client?.clearReportedNpuTurnPlacement();
  }

  void _captureLastNpuTurnId() {
    final id = _client?.reportedNpuPlacement?.turnId;
    if (id != null && id > _lastNpuTurnId) _lastNpuTurnId = id;
  }

  /// Returns the most recent LiteRT-LM performance metrics.
  BackendPerfContextData? getPerformanceContext(int contextHandle) {
    _checkContextHandle(contextHandle);
    final metrics = _lastMetrics;
    if (metrics == null) {
      return null;
    }
    final promptEvalMs = _millisecondsFromTps(
      metrics.inputTokens,
      metrics.prefillTokensPerSecond,
    );
    final evalMs = _millisecondsFromTps(
      metrics.outputTokens,
      metrics.decodeTokensPerSecond,
    );
    return BackendPerfContextData(
      loadMs: (metrics.initSeconds ?? 0) * 1000.0,
      promptEvalMs: promptEvalMs,
      evalMs: evalMs,
      sampleMs: 0,
      promptEvalTokens: metrics.inputTokens,
      evalTokens: metrics.outputTokens,
      sampleCount: metrics.outputTokens,
      reusedGraphs: 0,
    );
  }

  /// Returns whether this runtime can use a GPU LiteRT-LM backend.
  bool getGpuSupport() {
    return liteRtLmNativeGpuSupportedOnCurrentPlatform();
  }

  /// Returns VRAM information when the backend can expose it.
  ({int total, int free}) getVramInfo() => (total: 0, free: 0);

  /// Applies a native chat template.
  String applyChatTemplate(
    int modelHandle,
    List<Map<String, dynamic>> messages, {
    String? customTemplate,
    bool addAssistant = true,
  }) {
    _checkModelHandle(modelHandle);
    _requireConversationEngine();
    final metadata = getMetadata(modelHandle);
    final result = ChatTemplateEngine.render(
      templateSource:
          metadata[parsingChatTemplateMetadataKey] ??
          metadata['tokenizer.chat_template'],
      messages: messages.map(_messageFromTemplateMap).toList(growable: false),
      metadata: metadata,
      addAssistant: addAssistant,
      customTemplate: customTemplate,
    );
    return result.prompt;
  }

  /// Releases all service-owned native resources.
  void dispose() {
    _disposeContextRuntimeState();
    _modelLink?.dispose();
    _modelLink = null;
    _modelPath = null;
    _modelParams = null;
    _bundleTextSignatures = null;
    _bundleTextSignaturesRead = false;
    _activeBackend = null;
    _gpuEngineFallback = null;
    _loadedBackend = null;
    _workingAudioBackend = null;
    _modelHandle = null;
    _contextHandle = null;
    _modelLoaded = false;
    _contextCreated = false;
  }

  void _disposeContextRuntimeState() {
    _disposeClient();
    _npuTurnPlacementCleared = false;
    _lastNpuTurnId = 0;
    _activeSpeculativeDecoding = null;
    _activeMaxNumImages = null;
    _activeVisionEnabled = null;
    _activeAudioEnabled = null;
    _lastMetrics = null;
    _cancelRequested = false;
  }

  Future<LiteRtLmRuntimeClientContract> _ensureClientForGeneration(
    GenerationParams params, {
    int? maxNumImages,
    bool? enableAudio,
    bool toolConstraintAdmission = false,
  }) {
    return _ensureClientForRuntime(
      speculativeDecoding: params.isSpeculativeDecodingEnabled,
      maxNumImages: maxNumImages,
      enableVision: maxNumImages != null,
      enableAudio: enableAudio,
      toolConstraintAdmission: toolConstraintAdmission,
    );
  }

  Future<LiteRtLmRuntimeClientContract> _ensureClientForRuntime({
    bool? speculativeDecoding,
    int? maxNumImages,
    bool? enableVision,
    bool? enableAudio,
    bool toolConstraintAdmission = false,
    void Function()? onEngineCreationStarted,
  }) async {
    _requireConversationEngine();
    final modelPath = _modelPath;
    final modelParams = _modelParams;
    if (modelPath == null || modelParams == null) {
      throw StateError('No LiteRT-LM model is loaded.');
    }

    final resolvedSpeculativeDecoding =
        speculativeDecoding ?? _activeSpeculativeDecoding ?? false;
    final resolvedVisionEnabled = enableVision ?? _activeVisionEnabled ?? false;
    // The runtime rejects an image count without a vision encoder, so a turn
    // whose history holds no images drops the previous turn's count.
    final resolvedMaxNumImages = resolvedVisionEnabled
        ? maxNumImages ?? _activeMaxNumImages
        : null;
    final resolvedAudioEnabled = enableAudio ?? _activeAudioEnabled ?? false;
    final backend = _activeBackend ?? _backendNameFor(modelParams);
    final existing = _client;
    if (existing != null &&
        !_recreateClientAfterImageCancellation &&
        (speculativeDecoding == null ||
            _activeSpeculativeDecoding == resolvedSpeculativeDecoding) &&
        (maxNumImages == null || _activeMaxNumImages == resolvedMaxNumImages) &&
        (enableVision == null ||
            _activeVisionEnabled == resolvedVisionEnabled) &&
        (enableAudio == null || _activeAudioEnabled == resolvedAudioEnabled) &&
        _activeBackend == backend) {
      return existing;
    }
    _disposeClient();
    _activeSpeculativeDecoding = null;
    _activeMaxNumImages = null;
    _activeVisionEnabled = null;
    _activeAudioEnabled = null;
    LiteRtLmNpuDispatchReport? resolveNpuDispatch(String engineBackend) {
      if (engineBackend != liteRtLmNpuBackend) return null;
      final report = _npuDispatchResolver?.resolve(
        dispatchLibDir: modelParams.liteRtLmDispatchLibDir,
      );
      if (report != null && !report.isAvailable) {
        _rejectedNpuPlacement = liteRtLmNpuDispatchRefusalPlacement(report);
        throw LlamaUnsupportedException(report.unsupportedReason!);
      }
      return report;
    }

    final resolvedNpuDispatch = resolveNpuDispatch(backend);
    final responseThinkingTags = _responseThinkingTagsForModel();
    final cacheDir = _effectiveCacheDir(modelParams);
    final runtimeModelPath = _runtimeModelPath;
    var cacheLease = _leaseCacheDirectory(cacheDir, runtimeModelPath);
    LiteRtLmFallbackCacheResult? fallbackCacheResult;

    _LiteRtLmEngineOptions engineOptions(String engineBackend) {
      final vision = resolvedVisionEnabled
          ? _visionBackendName(engineBackend)
          : null;
      final audio = resolvedAudioEnabled
          ? (engineBackend == backend ? _workingAudioBackend : null) ??
                _visionBackendName(engineBackend)
          : null;
      final usesGpu = [
        engineBackend,
        vision,
        audio,
      ].contains(liteRtLmGpuBackend);
      final adjacentCacheDir =
          cacheDir ??
          _modelLink?.runtimeCacheDirectory() ??
          liteRtLmUnlinkedCacheDirectory(
            modelPath,
            gpu: usesGpu,
            textOnly:
                !resolvedVisionEnabled &&
                !resolvedAudioEnabled &&
                !resolvedSpeculativeDecoding,
          );
      var runtimeCacheDir = adjacentCacheDir;
      if (cacheDir == null &&
          adjacentCacheDir == liteRtLmNoCacheDirectory &&
          engineBackend == liteRtLmCpuBackend) {
        // Without a weight cache the CPU backend packs one copy of the
        // weights per signature of the bundle (#3014).
        final fallback = fallbackCacheResult ??= _prepareTempCacheDir();
        runtimeCacheDir = fallback.path ?? adjacentCacheDir;
      }
      if (engineBackend == liteRtLmCpuBackend &&
          runtimeCacheDir == liteRtLmNoCacheDirectory) {
        final rejectionReason = fallbackCacheResult?.rejectionReason;
        final reasonPrefix = rejectionReason == null
            ? ''
            : 'LiteRT-LM skipped its temporary CPU cache directory: '
                  '$rejectionReason. ';
        _warn(
          '$reasonPrefix'
          'LiteRT-LM runs the CPU engine without an XNNPACK weight cache, so '
          'each signature of the bundle packs its own copy of the weights '
          'and peak memory can be several times the model size. Set '
          '${liteRtLmOptionName(modelParams, 'liteRtLmCacheDir')} to a '
          'writable directory to cache them.',
        );
      }
      List<String>? selectedSignatures;
      // Bidirectional attention can span all image tokens in a prefill step.
      if (_compactGpuSignatures &&
          engineBackend == liteRtLmGpuBackend &&
          vision == null &&
          audio == null &&
          !resolvedSpeculativeDecoding) {
        if (!_bundleTextSignaturesRead) {
          _bundleTextSignatures = _readBundleTextSignatures(runtimeModelPath);
          _bundleTextSignaturesRead = true;
        }
        if (_bundleTextSignatures case final signatures?) {
          selectedSignatures = selectCompactLiteRtLmIosGpuSignatures(
            signatures,
          );
          if (selectedSignatures != null) {
            LlamaLogger.instance.info(
              'LiteRT-LM selected compact iOS GPU signatures '
              '(${selectedSignatures.join(', ')}) from ${signatures.length} bundle signatures.',
            );
          }
        }
      }
      return (
        vision: vision,
        audio: audio,
        usesGpu: usesGpu,
        runtimeCacheDir: runtimeCacheDir,
        selectedSignatures: selectedSignatures,
      );
    }

    var initializationUnsettled = false;
    var nativeCreationFailed = false;

    Future<LiteRtLmRuntimeClientContract> initializeClient(
      String engineBackend,
      String? visionBackend,
      String? audioBackend,
      String? cacheDirectory,
      LiteRtLmNpuDispatchReport? resolvedNpuDispatch,
      List<String>? selectedSignatures,
    ) async {
      final dispatchLibDir = engineBackend == liteRtLmNpuBackend
          ? resolvedNpuDispatch?.dispatchLibDir ??
                modelParams.liteRtLmDispatchLibDir
          : null;
      final fallbackCacheDir = fallbackCacheResult?.path;
      if (cacheLease == null &&
          cacheDir == null &&
          fallbackCacheDir != null &&
          cacheDirectory == fallbackCacheDir) {
        cacheLease = _leaseCacheDirectory(fallbackCacheDir, runtimeModelPath);
      }
      _pruneProgramCaches(
        cacheDir ??
            (cacheDirectory == fallbackCacheDir ? cacheDirectory : null),
        modelParams.liteRtLmMaxProgramCacheBytes,
        cacheLease,
      );
      final client = _clientFactory(resolvedNpuDispatch);
      client.seedReportedNpuTurnIdFloor(_lastNpuTurnId);
      _client = client;
      _cacheLease = cacheLease;
      _nativeInitializationPending = true;
      try {
        client.configureResponseThinkingTags(
          startTag: responseThinkingTags.startTag,
          endTag: responseThinkingTags.endTag,
        );
        final tensorGuard = _tensorNpuGuard;
        final usesTensorDispatcher =
            resolvedNpuDispatch != null &&
            resolvedNpuDispatch.discoveredLibraries.single ==
                liteRtLmGoogleTensorDispatcher;
        if (engineBackend == liteRtLmNpuBackend &&
            usesTensorDispatcher &&
            tensorGuard != null) {
          final configuredCache = modelParams.liteRtLmCacheDir;
          _tensorNpuAttempt = await tensorGuard.arm(
            dispatchLibDir: dispatchLibDir!,
            modelPath: modelPath,
            cacheDir: configuredCache == liteRtLmNoCacheDirectory
                ? null
                : configuredCache,
            retry:
                modelParams is LiteRtLmModelParams &&
                modelParams.retryUnfinishedNpuAttempt,
          );
        }
        final usesCpu = engineBackend == liteRtLmCpuBackend;
        onEngineCreationStarted?.call();
        await client.initialize(
          modelPath: runtimeModelPath,
          backend: engineBackend,
          visionBackend: visionBackend,
          audioBackend: audioBackend,
          maxTokens: modelParams.contextSize,
          maxNumImages: resolvedMaxNumImages,
          cacheDir: cacheDirectory,
          speculativeDecoding: resolvedSpeculativeDecoding,
          minLogLevel: _liteRtLmMinLogLevel(_logLevel),
          activationDataType: modelParams.liteRtLmActivationDataType,
          prefillChunkSize: usesCpu
              ? modelParams.liteRtLmPrefillChunkSize
              : null,
          parallelFileSectionLoading:
              modelParams.liteRtLmParallelFileSectionLoading,
          dispatchLibDir: dispatchLibDir,
          numberOfThreads: usesCpu && modelParams.numberOfThreads != 0
              ? modelParams.numberOfThreads
              : null,
          selectedSignatures: selectedSignatures,
        );
        if (engineBackend == liteRtLmNpuBackend) {
          requireLiteRtLmNpuAdmission(
            client.reportedNpuPlacement ?? const LiteRtLmNpuPlacementReport(),
          );
        }
        if (_tensorNpuAttempt != null &&
            client.nativeSettlement == LiteRtLmNativeSettlement.settled) {
          await _finishTensorNpuAttempt(clear: true);
        }
        if (engineBackend == liteRtLmNpuBackend) {
          _warnNpuSettings(client);
        }
        _nativeInitializationPending = false;
        return client;
      } catch (error) {
        nativeCreationFailed = error is LiteRtLmEngineCreateError;
        _nativeInitializationPending = false;
        if (engineBackend == liteRtLmNpuBackend) {
          _rejectedNpuPlacement = client.reportedNpuPlacement;
          _warnNpuSettings(client);
        }
        if (_retainUnsettledClient(client, cacheLease)) {
          initializationUnsettled = true;
          rethrow;
        }
        try {
          client.dispose();
        } catch (_) {
          // Preserve the initialization error reported by the runtime.
        }
        if (identical(_client, client)) {
          _client = null;
          _cacheLease = null;
        }
        if (_tensorNpuAttempt != null) {
          // Argument validation and settings preparation precede engine creation.
          await _finishTensorNpuAttempt(
            clear:
                error is LlamaArgumentException ||
                error is LlamaUnsupportedException ||
                error is LiteRtLmEngineSettingsException ||
                (error is LiteRtLmEngineCreateError &&
                    engineBackend == liteRtLmNpuBackend),
          );
        }
        rethrow;
      }
    }

    Future<({LiteRtLmRuntimeClientContract client, String? audioBackend})>
    createEngine(
      String engineBackend,
      _LiteRtLmEngineOptions options,
      LiteRtLmNpuDispatchReport? resolvedNpuDispatch,
    ) async {
      final runtimeCacheDir = options.runtimeCacheDir;
      try {
        return (
          client: await initializeClient(
            engineBackend,
            options.vision,
            options.audio,
            runtimeCacheDir,
            resolvedNpuDispatch,
            options.selectedSignatures,
          ),
          audioBackend: options.audio,
        );
      } catch (initialError, initialStackTrace) {
        if (initializationUnsettled) rethrow;
        // The GPU backend fails engine creation on a cache it rejects, such
        // as a truncated weight cache, when it cannot write a new one.
        final uncachedDir =
            initialError is LiteRtLmEngineCreateError &&
                runtimeCacheDir == null &&
                options.usesGpu
            ? liteRtLmUnlinkedCacheDirectory(
                modelPath,
                gpu: options.usesGpu,
                textOnly: false,
              )
            : null;
        final canRetryWithCpuAudio =
            options.audio != null && options.audio != liteRtLmCpuBackend;
        if (uncachedDir == null && !canRetryWithCpuAudio) {
          rethrow;
        }

        final retryNpuDispatch = resolveNpuDispatch(engineBackend);
        try {
          if (uncachedDir != null) {
            return (
              client: await initializeClient(
                engineBackend,
                options.vision,
                options.audio,
                uncachedDir,
                retryNpuDispatch,
                options.selectedSignatures,
              ),
              audioBackend: options.audio,
            );
          }
          return (
            client: await initializeClient(
              engineBackend,
              options.vision,
              liteRtLmCpuBackend,
              runtimeCacheDir,
              retryNpuDispatch,
              options.selectedSignatures,
            ),
            audioBackend: liteRtLmCpuBackend,
          );
        } catch (_) {
          Error.throwWithStackTrace(initialError, initialStackTrace);
        }
      }
    }

    final options = engineOptions(backend);
    late ({LiteRtLmRuntimeClientContract client, String? audioBackend}) engine;
    var engineBackend = backend;
    var created = false;
    ModelCacheEntryLock? creationLock;
    try {
      creationLock = await _lockCacheCreation(
        options.runtimeCacheDir,
        runtimeModelPath,
      );
      try {
        engine = await createEngine(backend, options, resolvedNpuDispatch);
      } catch (gpuError, gpuStackTrace) {
        if (initializationUnsettled) rethrow;
        if (!_mayRetryAutoGpuOnCpu(modelParams, backend)) {
          rethrow;
        }
        _warn(
          'LiteRT-LM could not create a GPU engine under ComputeDevice.auto; '
          'retrying on the CPU. Load with ComputeDevice.cpu to skip the GPU, '
          'or ComputeDevice.gpu to fail instead.',
          gpuError,
        );
        var cpuLockCancelled = false;
        try {
          nativeCreationFailed = false;
          final cpuOptions = engineOptions(liteRtLmCpuBackend);
          if (cpuOptions.runtimeCacheDir != options.runtimeCacheDir) {
            await creationLock?.release();
            creationLock = null;
            try {
              creationLock = await _lockCacheCreation(
                cpuOptions.runtimeCacheDir,
                runtimeModelPath,
              );
            } on LlamaInferenceException {
              cpuLockCancelled = _creationWaitCancelled;
              rethrow;
            }
          }
          engine = await createEngine(liteRtLmCpuBackend, cpuOptions, null);
        } catch (_) {
          if (cpuLockCancelled) rethrow;
          Error.throwWithStackTrace(gpuError, gpuStackTrace);
        }
        engineBackend = liteRtLmCpuBackend;
        _gpuEngineFallback = const LlamaLoadAdjustment(
          kind: LlamaLoadAdjustmentKind.gpuEngineFallback,
          message:
              'LiteRT-LM could not create a GPU engine under '
              'ComputeDevice.auto and initialized a CPU engine instead.',
        );
      }
      created = true;
    } on LiteRtLmEngineCreateError catch (error, stackTrace) {
      if (toolConstraintAdmission &&
          nativeCreationFailed &&
          !initializationUnsettled &&
          _modelProcessorImplementsToolConstraints == null &&
          _toolConstraintProbeRetry == _ToolConstraintProbeRetry.none) {
        _toolConstraintProbeRetry = _ToolConstraintProbeRetry.afterFailedBuild;
      }
      // From LiteRT-LM v0.18 a cache directory the runtime cannot write fails
      // engine creation on every backend, with no reason reported.
      final String cacheHint;
      if (modelParams.liteRtLmCacheDir != null) {
        cacheHint =
            ' Engine creation also fails when the runtime cannot write '
            '${modelParamsTypeName(modelParams)}.'
            '${liteRtLmOptionName(modelParams, 'liteRtLmCacheDir')}.';
      } else if (options.runtimeCacheDir != null &&
          options.runtimeCacheDir != liteRtLmNoCacheDirectory) {
        cacheHint =
            ' Engine creation also fails when the runtime cannot write its '
            'cache directory; set LiteRtLmModelParams.cacheDir '
            '(ModelParams.liteRtLmCacheDir) to one it can write.';
      } else {
        cacheHint = '';
      }
      final device = modelParams.device;
      final explicitNpu = backend == liteRtLmNpuBackend;
      if (device != ComputeDevice.gpu &&
          device != ComputeDevice.npu &&
          !explicitNpu) {
        Error.throwWithStackTrace(
          LlamaModelException('${error.message}$cacheHint'),
          stackTrace,
        );
      }
      final requested = device == ComputeDevice.auto
          ? (modelParams.liteRtLmBackend == LiteRtLmBackendPreference.npu
                ? 'LiteRtLmBackendPreference.npu'
                : 'LiteRtLmBackend(preferredBackend: $backend)')
          : 'ComputeDevice.${device.name}';
      Error.throwWithStackTrace(
        LlamaUnsupportedException(
          '$requested was requested, but LiteRT-LM could '
          'not create a $backend engine on ${Platform.operatingSystem}. '
          'Either the $backend backend cannot start here or the model file '
          'cannot be loaded, and the runtime may not say which. '
          '${error.message}$cacheHint Load with ComputeDevice.cpu to tell '
          'them apart.',
        ),
        stackTrace,
      );
    } finally {
      if (initializationUnsettled) {
        _retainedCreationLock = creationLock;
      } else {
        await creationLock?.release();
      }
      if (!created && !initializationUnsettled) {
        cacheLease?.release();
      }
    }
    _client = engine.client;
    _cacheLease = cacheLease;
    if (resolvedAudioEnabled) {
      _workingAudioBackend = engine.audioBackend;
    }
    _activeSpeculativeDecoding = resolvedSpeculativeDecoding;
    _activeMaxNumImages = resolvedMaxNumImages;
    _activeVisionEnabled = resolvedVisionEnabled;
    _activeAudioEnabled = resolvedAudioEnabled;
    _activeBackend = engineBackend;
    _lastWorkingEngineSettings = (
      speculativeDecoding: resolvedSpeculativeDecoding,
      maxNumImages: resolvedMaxNumImages,
      vision: resolvedVisionEnabled,
      audio: resolvedAudioEnabled,
    );
    _engineSettled = true;
    return engine.client;
  }

  Future<void> _finishTensorNpuAttempt({required bool clear}) async {
    final attempt = _tensorNpuAttempt;
    _tensorNpuAttempt = null;
    await attempt?.finish(clear: clear);
  }

  ({String startTag, String endTag}) _responseThinkingTagsForModel() {
    final routing = _templateRouting();
    final template = routing.family;
    if (routing.vetoedGemma4Filename && template == null) {
      // A plain-content parser has no thought markers to strip.
      return (startTag: '', endTag: '');
    }
    return (
      startTag:
          template?.thinkingStartTag ??
          LiteRtLmChannelAssembler.gemma4ThinkingStartTag,
      endTag:
          template?.thinkingEndTag ??
          LiteRtLmChannelAssembler.gemma4ThinkingEndTag,
    );
  }

  Stream<List<int>> _streamGenerationOutput(
    LiteRtLmRuntimeClientContract client,
    String backend,
    Stream<String> source,
    List<String> stopSequences, {
    void Function()? onSourceChunk,
  }) async* {
    final npu = backend == liteRtLmNpuBackend;
    final progress = npu && source is LiteRtLmNpuTurnProgressStream
        ? source
        : null;
    final observed = onSourceChunk == null
        ? source
        : source.map((chunk) {
            onSourceChunk();
            return chunk;
          });
    var stopped = false;
    final output = _applyStopSequences(
      npu ? _verifyNpuTurn(client, observed, progress) : observed,
      stopSequences,
      drainAfterStop: () {
        stopped = true;
        // Cancellation would lose terminal placement for an early NPU reply.
        if (progress?.npuTurnParticipating ?? false) return true;
        cancelGeneration();
        return false;
      },
    );
    await for (final chunk in output) {
      yield chunk;
    }
    _lastGenerationLimit = stopped ? null : _generationLimitOf(client);
  }

  Stream<String> _verifyNpuTurn(
    LiteRtLmRuntimeClientContract client,
    Stream<String> source,
    LiteRtLmNpuTurnProgressStream? progress,
  ) {
    List<String>? held = <String>[];
    var failed = false;
    return source.transform(
      StreamTransformer.fromHandlers(
        handleData: (chunk, sink) {
          if (failed || _cancelRequested) return;
          if (held case final buffered?) {
            if (!(progress?.npuTurnParticipating ?? false)) {
              buffered.add(chunk);
              return;
            }
            for (final previous in buffered) {
              sink.add(previous);
            }
            held = null;
          }
          sink.add(chunk);
        },
        handleError: (error, stack, sink) {
          failed = true;
          held?.clear();
          sink.addError(error, stack);
        },
        handleDone: (sink) {
          if (!failed &&
              !_cancelRequested &&
              client.lastFinishReason != LiteRtLmFinishReason.cancelled) {
            try {
              requireLiteRtLmNpuParticipation(
                client.reportedNpuPlacement?.turn ??
                    LiteRtLmNpuTurnPlacement.none,
              );
              if (held case final buffered?) {
                for (final chunk in buffered) {
                  sink.add(chunk);
                }
              }
            } on LlamaUnsupportedException catch (error, stack) {
              sink.addError(error, stack);
            }
          }
          sink.close();
        },
      ),
    );
  }

  Stream<List<int>> _applyStopSequences(
    Stream<String> source,
    List<String> stopSequences, {
    required bool Function() drainAfterStop,
  }) async* {
    if (stopSequences.isEmpty) {
      await for (final chunk in source) {
        if (chunk.isNotEmpty) {
          yield utf8.encode(chunk);
        }
      }
      return;
    }

    final keepChars =
        stopSequences
            .map((sequence) => sequence.length)
            .reduce((a, b) => a > b ? a : b) -
        1;
    var pending = '';
    var stopped = false;

    await for (final chunk in source) {
      if (stopped) continue;
      pending += chunk;
      final stopIndex = _firstStopIndex(pending, stopSequences);
      if (stopIndex >= 0) {
        final allowed = pending.substring(0, stopIndex);
        if (allowed.isNotEmpty) {
          yield utf8.encode(allowed);
        }
        stopped = true;
        if (!drainAfterStop()) break;
        continue;
      }

      final emitLength = pending.length - keepChars;
      if (emitLength > 0) {
        final allowed = pending.substring(0, emitLength);
        pending = pending.substring(emitLength);
        if (allowed.isNotEmpty) {
          yield utf8.encode(allowed);
        }
      }
    }

    if (!stopped && pending.isNotEmpty) {
      yield utf8.encode(pending);
    }
  }

  bool _hasMediaParts(List<LlamaContentPart>? parts) {
    if (parts == null) {
      return false;
    }
    return parts.any(
      (part) =>
          part is LlamaImageContent ||
          part is LlamaAudioContent ||
          part is LlamaVideoContent,
    );
  }

  /// Whether a GPU engine that failed to start may retry on the CPU: only
  /// when neither the load nor the context selected a device.
  bool _mayRetryAutoGpuOnCpu(ModelParams params, String backend) =>
      backend == liteRtLmGpuBackend &&
      _automaticBackend &&
      params.device == ComputeDevice.auto &&
      params.liteRtLmBackend.nativeName == null;

  String _visionBackendName(String backend) {
    if (backend == liteRtLmNpuBackend) {
      return liteRtLmCpuBackend;
    }
    return backend;
  }

  Map<String, dynamic> _nativeImageContent(LlamaImageContent part) {
    final imagePath = part.path;
    if (imagePath != null) {
      if (imagePath.isEmpty) {
        throw ArgumentError.value(imagePath, 'path', 'must not be empty');
      }
      if (!File(imagePath).existsSync()) {
        throw ArgumentError('LiteRT-LM image file does not exist: $imagePath');
      }
      return {'type': 'image', 'path': imagePath};
    }

    final imageBytes = part.bytes;
    if (imageBytes != null) {
      if (imageBytes.isEmpty) {
        throw ArgumentError.value(imageBytes, 'bytes', 'must not be empty');
      }
      if (part.width != null || part.height != null) {
        throw UnsupportedError(
          'LiteRtLmBackend does not support raw RGB image bytes yet. Pass a '
          'local encoded image file path or encoded image bytes.',
        );
      }
      return {'type': 'image', 'blob': base64Encode(imageBytes)};
    }

    final imageUrl = part.url;
    if (imageUrl != null) {
      throw LlamaUnsupportedException(
        'LiteRtLmBackend does not support remote image URLs '
        '(LlamaImageContent.url). Pass a local image file path or encoded '
        'image bytes.',
      );
    }

    throw ArgumentError(
      'LiteRT-LM image content must provide a local path or encoded bytes.',
    );
  }

  Map<String, dynamic> _nativeAudioContent(LlamaAudioContent part) {
    final audioPath = part.path;
    if (audioPath != null) {
      if (audioPath.isEmpty) {
        throw ArgumentError.value(audioPath, 'path', 'must not be empty');
      }
      if (!File(audioPath).existsSync()) {
        throw ArgumentError('LiteRT-LM audio file does not exist: $audioPath');
      }
      return {'type': 'audio', 'path': audioPath};
    }

    final audioBytes = part.bytes;
    if (audioBytes != null) {
      if (audioBytes.isEmpty) {
        throw ArgumentError.value(audioBytes, 'bytes', 'must not be empty');
      }
      return {'type': 'audio', 'blob': base64Encode(audioBytes)};
    }

    if (part.samples != null) {
      throw UnsupportedError(
        'LiteRtLmBackend does not support raw PCM audio samples yet. Pass an '
        'encoded audio file path or encoded audio bytes.',
      );
    }

    throw ArgumentError(
      'LiteRT-LM audio content must provide a local path or encoded bytes.',
    );
  }

  int _firstStopIndex(String text, List<String> stopSequences) {
    var stopIndex = -1;
    for (final stop in stopSequences) {
      final index = text.indexOf(stop);
      if (index >= 0 && (stopIndex < 0 || index < stopIndex)) {
        stopIndex = index;
      }
    }
    return stopIndex;
  }

  /// The backend for a GPU request: the GPU unless every Vulkan device is
  /// software, on which the GPU backend can silently return wrong text
  /// (#572). Then an automatic choice runs on the CPU and an explicit one
  /// fails.
  String _gpuBackendForAdapters({required bool automatic}) {
    final software = _probeGpuAdapters?.call().softwareOnly;
    if (software == null) return liteRtLmGpuBackend;
    final names = software.map((device) => '"${device.name}"').join(', ');
    if (automatic) {
      _warn(
        'LiteRT-LM found only software Vulkan devices ($names) under '
        'ComputeDevice.auto; running on the CPU. Install the GPU vendor\'s '
        'Vulkan driver to use the GPU.',
      );
      return liteRtLmCpuBackend;
    }
    throw LlamaUnsupportedException(
      'LiteRT-LM GPU on ${liteRtLmGateAbi()} needs a hardware Vulkan '
      'device, but every Vulkan device here is a software rasterizer '
      '(VK_PHYSICAL_DEVICE_TYPE_CPU: $names), on which the GPU backend can '
      'return wrong text. Install the GPU vendor\'s Vulkan driver, or load '
      'with ComputeDevice.cpu.',
    );
  }

  String _resolveBackendName(ModelParams params, {String? backendOverride}) {
    final device = params.device;
    if (device != ComputeDevice.auto) {
      if (backendOverride != null) {
        throw LlamaUnsupportedException(
          'ModelParams.device ${device.name} cannot be combined with the '
          'deprecated LiteRtLmBackend(preferredBackend: $backendOverride). '
          'Set only ModelParams.device.',
        );
      }
      liteRtLmEnsureDeviceAvailable(device);
      return _deviceBackendName(device)!;
    }
    final backend =
        normalizeLiteRtLmNativeBackendOverride(backendOverride) ??
        _backendNameFor(params);
    liteRtLmEnsureNativeBackendSupported(backend);
    final available = getAvailableBackendInfo();
    if (!available.contains(backend)) {
      if (backend == liteRtLmNpuBackend) {
        liteRtLmEnsureDeviceAvailable(ComputeDevice.npu);
      }
      throw ArgumentError(
        'LiteRtLmBackend backend $backend is not available on '
        '${Platform.operatingSystem}. Available LiteRT-LM backends: '
        '${available.join(', ')}.',
      );
    }
    return backend;
  }

  static String? _deviceBackendName(ComputeDevice device) => switch (device) {
    ComputeDevice.auto => null,
    ComputeDevice.cpu => liteRtLmCpuBackend,
    ComputeDevice.gpu => liteRtLmGpuBackend,
    ComputeDevice.npu => liteRtLmNpuBackend,
  };

  String _backendNameFor(ModelParams params) {
    final explicit =
        _deviceBackendName(params.device) ?? params.liteRtLmBackend.nativeName;
    if (explicit != null) {
      return explicit;
    }
    if (resolveGpuLayerCount(params.gpuLayers) == 0) {
      return liteRtLmCpuBackend;
    }
    return _backendNameForGpuPreference(params.preferredBackend);
  }

  void _validateModelParams(ModelParams params) {
    params.validate();
    checkModelParamsTypeFor(params, LlamaRuntime.liteRtLm);

    if (params.liteRtLmEmbeddingEngine) {
      final ignored = <String>[
        if (params.loras.isNotEmpty) 'loras',
        if (params.chatTemplate != null) 'chatTemplate',
        for (final (field, isSet) in [
          (
            'liteRtLmActivationDataType',
            params.liteRtLmActivationDataType != null,
          ),
          ('liteRtLmPrefillChunkSize', params.liteRtLmPrefillChunkSize != null),
          (
            'liteRtLmParallelFileSectionLoading',
            params.liteRtLmParallelFileSectionLoading != null,
          ),
          ('liteRtLmDispatchLibDir', params.liteRtLmDispatchLibDir != null),
          (
            'liteRtLmMaxProgramCacheBytes',
            params.liteRtLmMaxProgramCacheBytes != null,
          ),
        ])
          if (isSet) liteRtLmOptionName(params, field),
        if (params.loadMtp) 'loadMtp',
        if (params.speculativeRollbackTokenMax != 0)
          'speculativeRollbackTokenMax',
        if (params.preferMemory64 != null) 'preferMemory64',
        if (params.modelBytesHint != null) 'modelBytesHint',
        if (params.jsBackedModelStaging != null) 'jsBackedModelStaging',
      ];
      if (ignored.isNotEmpty) {
        throw LlamaUnsupportedException(
          'LiteRT-LM embedding mode does not apply: ${ignored.join(', ')}. '
          'Use contextSize (encoder signature), numberOfThreads, '
          '${liteRtLmOptionName(params, 'liteRtLmCacheDir')} and CPU device '
          'selection.',
        );
      }
    }
    final unsupported = [
      ...modelParamsUnsupportedBy(params, LlamaRuntime.liteRtLm, web: false),
      if (params.loras.length > 1) 'loras.length=${params.loras.length}',
      if (params.loras.any((lora) => lora.scale != 1.0)) 'loras.scale',
    ];
    if (unsupported.isNotEmpty) {
      throw LlamaUnsupportedException(
        unsupportedModelParamsMessage(
          unsupported,
          LlamaRuntime.liteRtLm,
          web: false,
        ),
      );
    }
    final device = params.device;
    if (device != ComputeDevice.auto) {
      if (device != ComputeDevice.cpu &&
          params.liteRtLmPrefillChunkSize != null) {
        final option = liteRtLmOptionName(params, 'liteRtLmPrefillChunkSize');
        throw LlamaUnsupportedException(
          '$option requires the LiteRT-LM CPU backend, but device is ${device.name}.',
        );
      }
      if (device != ComputeDevice.npu &&
          params.liteRtLmDispatchLibDir != null) {
        final option = liteRtLmOptionName(params, 'liteRtLmDispatchLibDir');
        throw LlamaUnsupportedException(
          '$option requires the LiteRT-LM NPU backend, but device is ${device.name}.',
        );
      }
    }
    if (params.loras.isNotEmpty) {
      final activeClient = _client;
      final client = activeClient ?? _clientFactory();
      try {
        final reason = client.textLoraUnsupportedReason;
        if (reason != null) {
          throw LlamaUnsupportedException(
            'LiteRT-LM text LoRA is unavailable because the loaded runtime '
            '$reason. It requires a compatible litert-lm-native runtime with '
            'text LoRA probe ABI 1 (introduced in v0.20.0) reporting support 1. '
            'Use a compatible llama.cpp model and adapter. '
            'See litert-lm-native#99 and llamadart#264.',
          );
        }
      } finally {
        if (activeClient == null) client.dispose();
      }
    }
  }

  String? _activeTextLoraPath() {
    final loras = _modelParams?.loras ?? const [];
    if (loras.isEmpty) {
      return null;
    }
    return loras.single.path;
  }

  void _validateContextBackendParams(ModelParams params) {
    final requestedBackend = _explicitContextBackendName(params);
    if (requestedBackend == null) {
      return;
    }

    // An automatic hint still names the load-time choice after CPU fallback.
    if (_automaticBackend &&
        params.device == ComputeDevice.auto &&
        params.liteRtLmBackend.nativeName == null &&
        requestedBackend == _loadedBackend) {
      return;
    }

    liteRtLmEnsureNativeBackendSupported(requestedBackend);
    final available = getAvailableBackendInfo();
    if (!available.contains(requestedBackend)) {
      if (requestedBackend == liteRtLmNpuBackend) {
        liteRtLmEnsureDeviceAvailable(ComputeDevice.npu);
      }
      throw ArgumentError(
        'LiteRtLmBackend backend $requestedBackend is not available on '
        '${Platform.operatingSystem}. Available LiteRT-LM backends: '
        '${available.join(', ')}.',
      );
    }

    final activeBackend =
        _activeBackend ?? liteRtLmDefaultNativeBackendForCurrentPlatform();
    if (requestedBackend == activeBackend) {
      return;
    }

    throw ArgumentError(
      'LiteRtLmBackend contextCreate cannot change the loaded backend from '
      '$activeBackend to $requestedBackend. Select the LiteRT-LM backend in '
      'modelLoad ModelParams.',
    );
  }

  String? _explicitContextBackendName(ModelParams params) {
    final explicit =
        _deviceBackendName(params.device) ?? params.liteRtLmBackend.nativeName;
    if (explicit != null) {
      return explicit;
    }
    if (resolveGpuLayerCount(params.gpuLayers) == 0) {
      return liteRtLmCpuBackend;
    }
    if (params.preferredBackend != GpuBackend.auto) {
      return _backendNameForGpuPreference(params.preferredBackend);
    }
    return null;
  }

  void _validateGenerationParams(GenerationParams params) {
    rejectUnsupportedSamplerControls(params, 'LiteRT-LM');
    rejectUnsupportedTokenLogprobs(params, 'LiteRT-LM');
    rejectUnsupportedContextShift(params, 'LiteRT-LM');
    const defaults = GenerationParams();
    final unsupported = <String>[];
    if (params.minP != defaults.minP) {
      unsupported.add('minP');
    }
    if (params.ignoreEos) {
      unsupported.add('ignoreEos');
    }
    if (params.grammar != null) {
      unsupported.add('grammar');
    }
    if (params.grammarLazy) {
      unsupported.add('grammarLazy');
    }
    if (params.grammarTriggers.isNotEmpty) {
      unsupported.add('grammarTriggers');
    }
    if (params.preservedTokens.isNotEmpty) {
      unsupported.add('preservedTokens');
    }
    if (params.grammarRoot != defaults.grammarRoot) {
      unsupported.add('grammarRoot');
    }
    unsupported.addAll(liteRtLmUnsupportedSpeculativeOptions(params));

    if (unsupported.isEmpty) {
      return;
    }
    throw UnsupportedError(
      'LiteRtLmBackend does not support llama.cpp-specific GenerationParams: '
      '${unsupported.join(', ')}. Supported LiteRT-LM generation options are '
      'maxTokens, temp, topK, topP, seed, stopSequences, penalty, '
      'presencePenalty, thinkingBudget, speculativeDecoding, '
      'speculativeDecodingConfig, and native stream batching thresholds.',
    );
  }

  /// Which per-send decode controls the LiteRT-LM runtime and the loaded
  /// bundle apply: repetition and presence penalties when the runtime
  /// exports the repetition penalty API, and a thinking budget when it also
  /// exports the thinking config API and the bundle declares a thinking
  /// channel for the runtime to bound.
  ({bool penalties, bool thinkingBudget}) generationControls() {
    final runtime = _readRuntimeGenerationControls();
    return (
      penalties: runtime.penalties,
      thinkingBudget: runtime.thinkingBudget && _bundleBoundsThinking(),
    );
  }

  /// Whether the LiteRT-LM runtime reports why each generation ended, so
  /// [lastGenerationLimit] can tell a token limit from a natural stop.
  ///
  /// Probes a fresh client, so a model load that asks creates no engine.
  bool reportsFinishReasons() =>
      _runtimeFinishReasons ??= _finishReasonProbeLibraryPath != null
      ? createLiteRtLmSelectedRuntimeClient(
          libraryPath: _finishReasonProbeLibraryPath,
        ).supportsFinishReasons
      : _injectedFinishReasonProbe?.call() ??
            createLiteRtLmSelectedRuntimeClient().supportsFinishReasons;

  /// The token limit that ended the latest generation, or null when it ended
  /// at a stop token, a stop sequence, cancellation or an error, is still
  /// running, or ran on a runtime without [reportsFinishReasons].
  BackendGenerationLimit? get lastGenerationLimit => _lastGenerationLimit;

  /// Usage for the latest settled generation when native counts are available.
  LlamaGenerationUsage? get lastGenerationUsage => _lastGenerationUsage;

  void _recordGenerationUsage(
    LiteRtLmRuntimeClientContract client,
    Duration? timeToFirstToken,
    Duration duration,
  ) {
    final usage = client.lastTurnUsage;
    if (usage == null) return;
    _lastGenerationUsage = LlamaGenerationUsage(
      promptTokens: usage.promptTokens,
      completionTokens: usage.completionTokens,
      cachedPromptTokens: usage.cachedPromptTokens,
      timeToFirstToken: timeToFirstToken,
      duration: duration,
    );
  }

  // Cancellation wins over a limit the runtime reported at the same time.
  BackendGenerationLimit? _generationLimitOf(
    LiteRtLmRuntimeClientContract client,
  ) {
    if (_cancelRequested) {
      return null;
    }
    return switch (client.lastFinishReason) {
      LiteRtLmFinishReason.length => BackendGenerationLimit.maxTokens,
      LiteRtLmFinishReason.contextExhausted =>
        BackendGenerationLimit.contextSize,
      _ => null,
    };
  }

  ({bool penalties, bool thinkingBudget}) _readRuntimeGenerationControls() {
    final cached = _runtimeGenerationControls;
    if (cached != null) {
      return cached;
    }
    final client = _client ?? _clientFactory();
    return _runtimeGenerationControls = (
      penalties: client.supportsSamplingPenalties,
      thinkingBudget: client.supportsThinkingBudget,
    );
  }

  bool _bundleBoundsThinking() {
    final cached = _bundleDeclaresThinkingChannel;
    if (cached != null) {
      return cached;
    }
    final modelPath = _modelPath;
    if (!_modelLoaded || modelPath == null) {
      return false;
    }
    final channel = _readBundleFirstChannel(_modelLink?.path ?? modelPath);
    return _bundleDeclaresThinkingChannel =
        channel != null &&
        (channel.isReasoning ??
            _liteRtLmThinkingChannelNames.contains(channel.name.toLowerCase()));
  }

  /// Maps [params] to LiteRT-LM per-send decode controls, or throws when the
  /// runtime, the bundle or the request cannot apply one as asked.
  ///
  /// The default [GenerationParams.penalty] stays unapplied, as it was before
  /// LiteRT-LM applied penalties, so default requests keep their output.
  _LiteRtLmGenerationControls _resolveGenerationControls(
    GenerationParams params, {
    required bool enableThinking,
  }) {
    const defaults = GenerationParams();
    final penalty = params.penalty;
    final presencePenalty = params.presencePenalty;
    final appliesPenalty = penalty != defaults.penalty;
    final appliesPresencePenalty = presencePenalty != defaults.presencePenalty;
    final budget = params.thinkingBudget;
    if (!appliesPenalty && !appliesPresencePenalty && budget == null) {
      return (
        repetitionPenalty: null,
        presencePenalty: null,
        thinkingTokenBudget: null,
      );
    }
    if (appliesPenalty && !penalty.isFinite) {
      throw ArgumentError.value(penalty, 'penalty', 'must be finite');
    }
    if (appliesPresencePenalty && !presencePenalty.isFinite) {
      throw ArgumentError.value(
        presencePenalty,
        'presencePenalty',
        'must be finite',
      );
    }
    if (appliesPenalty && penalty < 1.0) {
      throw LlamaUnsupportedException(
        'LiteRtLmBackend cannot apply GenerationParams.penalty $penalty: '
        'LiteRT-LM repetition penalties start at 1.0 (no penalty) and the '
        'runtime raises smaller values to 1.0.',
      );
    }
    if (params.isSpeculativeDecodingEnabled) {
      throw LlamaUnsupportedException(
        'LiteRtLmBackend does not combine speculative decoding with '
        'GenerationParams.penalty, presencePenalty or thinkingBudget; this '
        'LiteRT-LM combination is not qualified.',
      );
    }
    final runtime = _readRuntimeGenerationControls();
    if ((appliesPenalty || appliesPresencePenalty) && !runtime.penalties) {
      throw LlamaUnsupportedException(
        'LiteRtLmBackend cannot apply GenerationParams.penalty or '
        'presencePenalty: the loaded LiteRT-LM runtime does not export the '
        'repetition penalty API (litert-lm-native v0.18.0 or newer).',
      );
    }
    int? thinkingTokenBudget;
    if (budget != null) {
      validateLiteRtLmThinkingBudget(budget);
      if (!runtime.thinkingBudget) {
        throw LlamaUnsupportedException(
          'LiteRtLmBackend cannot apply GenerationParams.thinkingBudget: the '
          'loaded LiteRT-LM runtime does not export the thinking config API '
          '(litert-lm-native v0.18.0 or newer).',
        );
      }
      if (!_bundleBoundsThinking()) {
        throw LlamaUnsupportedException(
          'LiteRtLmBackend cannot apply GenerationParams.thinkingBudget to '
          'this model: LiteRT-LM bounds thinking with the first response '
          'channel a bundle declares, and this bundle declares no thinking '
          'channel.',
        );
      }
      if (enableThinking) {
        thinkingTokenBudget = budget.maxTokens;
      }
    }
    return (
      repetitionPenalty: appliesPenalty ? penalty : null,
      presencePenalty: appliesPresencePenalty ? presencePenalty : null,
      thinkingTokenBudget: thinkingTokenBudget,
    );
  }

  int _defaultSamplerSeed() {
    return DateTime.now().microsecondsSinceEpoch & 0x7fffffff;
  }

  String _backendNameForGpuPreference(GpuBackend backend) {
    switch (backend) {
      case GpuBackend.cpu:
      case GpuBackend.blas:
        return liteRtLmCpuBackend;
      case GpuBackend.auto:
        return liteRtLmDefaultNativeBackendForCurrentPlatform();
      case GpuBackend.vulkan:
      case GpuBackend.metal:
      case GpuBackend.cuda:
      case GpuBackend.opencl:
      case GpuBackend.hip:
        return liteRtLmGpuBackend;
    }
  }

  LlamaChatMessage _messageFromTemplateMap(Map<String, dynamic> message) {
    final roleName = message['role']?.toString() ?? LlamaChatRole.user.name;
    final role = LlamaChatRole.values.byName(roleName);
    return LlamaChatMessage.fromText(
      role: role,
      text: _contentTextFromTemplateMap(message['content']),
    );
  }

  ({String? systemMessage, List<Map<String, dynamic>>? messages})
  _nativeConversationSeed(Iterable<LlamaChatMessage> history) {
    final systemText = <String>[];
    final seededMessages = <Map<String, dynamic>>[];
    for (final message in history) {
      if (message.role == LlamaChatRole.system) {
        if (_hasMediaParts(message.parts)) {
          throw UnsupportedError(
            'LiteRtLmBackend native chat generation does not support media '
            'parts in system messages.',
          );
        }
        final content = message.content.trim();
        if (content.isNotEmpty) {
          systemText.add(content);
        }
        continue;
      }
      seededMessages.add(_chatMessageToNativeJson(message));
    }

    // The runtime encodes this text as JSON content; the native conversation
    // adds the system role itself.
    final systemMessage = systemText.isEmpty ? null : systemText.join('\n');
    return (
      systemMessage: systemMessage,
      messages: seededMessages.isEmpty ? null : seededMessages,
    );
  }

  Map<String, dynamic> _chatMessageToNativeJson(LlamaChatMessage message) {
    if (!_hasMediaParts(message.parts)) {
      if (TemplateRenderContext.liteRtLmToolMessage(message)
          case final toolMessage?) {
        return toolMessage;
      }
      final json = Map<String, dynamic>.from(message.toJsonMultimodal());
      json['content'] ??= '';
      return json;
    }
    if (message.role == LlamaChatRole.system) {
      throw UnsupportedError(
        'LiteRtLmBackend native chat generation does not support media parts '
        'in system messages.',
      );
    }

    final content = <Map<String, dynamic>>[];
    for (final part in message.parts) {
      switch (part) {
        case LlamaTextContent(:final text):
          if (text.isNotEmpty) {
            content.add({'type': 'text', 'text': text});
          }
        case LlamaImageContent():
          content.add(_nativeImageContent(part));
        case LlamaAudioContent():
          content.add(_nativeAudioContent(part));
        case LlamaVideoContent():
          throw UnsupportedError(_liteRtLmVideoUnsupportedMessage);
        case LlamaThinkingContent():
          throw UnsupportedError(
            'LiteRtLmBackend native chat generation does not support thinking '
            'content in the same message as media parts.',
          );
        case LlamaToolCallContent():
          throw UnsupportedError(
            'LiteRtLmBackend native chat generation does not support tool-call '
            'content in the same message as media parts.',
          );
        case LlamaToolResultContent():
          throw UnsupportedError(
            'LiteRtLmBackend native chat generation does not support tool-result '
            'content in the same message as media parts.',
          );
      }
    }
    if (content.isEmpty) {
      content.add({'type': 'text', 'text': ''});
    }
    return {'role': message.role.name, 'content': content};
  }

  List<Map<String, dynamic>>? _nativeToolsFor(
    ToolChoice toolChoice,
    List<Map<String, dynamic>>? tools,
  ) {
    if (toolChoice == ToolChoice.none || tools == null || tools.isEmpty) {
      return null;
    }
    return tools.map(Map<String, dynamic>.from).toList(growable: false);
  }

  Map<String, dynamic>? _nativeExtraContext({
    Map<String, dynamic>? chatTemplateKwargs,
    DateTime? templateNow,
    required bool enableThinking,
  }) {
    final extraContext = <String, dynamic>{
      ...?chatTemplateKwargs,
      if (templateNow != null) 'now': templateNow.toIso8601String(),
      'enable_thinking': enableThinking,
    };
    return extraContext.isEmpty ? null : extraContext;
  }

  String _contentTextFromTemplateMap(Object? content) {
    if (content == null) {
      return '';
    }
    if (content is String) {
      return content;
    }
    if (content is Map) {
      if (_isUnsupportedTemplateContentPart(content)) {
        throw UnsupportedError(
          'LiteRtLmBackend does not support multimodal chat-template content.',
        );
      }
      if (content['type']?.toString() == 'text' && content['text'] != null) {
        return content['text'].toString();
      }
      return content.toString();
    }
    if (content is Iterable) {
      final buffer = StringBuffer();
      for (final part in content) {
        if (part is Map) {
          if (_isUnsupportedTemplateContentPart(part)) {
            throw UnsupportedError(
              'LiteRtLmBackend does not support multimodal chat-template '
              'content.',
            );
          }
          final type = part['type']?.toString();
          if (type == 'text' && part['text'] != null) {
            buffer.write(part['text']);
            continue;
          }
        }
        buffer.write(part);
      }
      return buffer.toString();
    }
    return content.toString();
  }

  bool _isUnsupportedTemplateContentPart(Map<dynamic, dynamic> part) {
    final type = part['type']?.toString().toLowerCase();
    if (type == 'image' ||
        type == 'image_url' ||
        type == 'input_image' ||
        type == 'audio' ||
        type == 'input_audio' ||
        type == 'video' ||
        type == 'input_video') {
      return true;
    }
    return part.containsKey('image') ||
        part.containsKey('image_url') ||
        part.containsKey('input_audio') ||
        part.containsKey('audio') ||
        part.containsKey('video');
  }

  String? _effectiveCacheDir(ModelParams params) {
    final configured = params.liteRtLmCacheDir;
    if (configured == liteRtLmNoCacheDirectory) {
      return configured;
    }
    if (configured == null && !_useTempCacheDir) {
      return null;
    }
    final dir = Directory(configured ?? _tempCacheDirPath);
    if (!dir.existsSync()) {
      dir.createSync(recursive: true);
    }
    return dir.path;
  }

  static String get _tempCacheDirPath =>
      '${Directory.systemTemp.path}/llamadart_litert_lm';

  LiteRtLmFallbackCacheResult _prepareTempCacheDir() =>
      prepareLiteRtLmFallbackCacheDirectory(Directory.systemTemp);

  void _disposeClient() {
    if (nativeSettlement != LiteRtLmNativeSettlement.settled) {
      throw LlamaStateException(
        'LiteRT-LM native resources are unsettled; retain the model and caches and restart the process.',
      );
    }
    _jsonSchemaAdmitted = false;
    _embedding?.dispose();
    _embedding = null;
    _captureLastNpuTurnId();
    _client?.dispose();
    _client = null;
    _engineSettled = false;
    _rejectedNpuPlacement = null;
    _recreateClientAfterImageCancellation = false;
    _cacheLease?.release();
    _cacheLease = null;
    _retainedCreationLock?.release().ignore();
    _retainedCreationLock = null;
  }

  /// Takes the lock that keeps other engines, in this process or another, from
  /// creating the caches of [runtimeModelPath] in [runtimeCacheDir] at the
  /// same time: the runtime writes them without coordination.
  Future<ModelCacheEntryLock?> _lockCacheCreation(
    String? runtimeCacheDir,
    String runtimeModelPath,
  ) async {
    final directory =
        runtimeCacheDir ?? File(runtimeModelPath).absolute.parent.path;
    _creationWaitCancelled = false;
    _awaitingCreationLock = true;
    try {
      if (runtimeCacheDir == liteRtLmNoCacheDirectory) {
        // Keep disposal blocked across the caller's await even without a lock.
        await Future<void>.value();
        return null;
      }
      final modelName = p.basename(runtimeModelPath);
      _LiteRtLmCacheCreationCancelled cancelled() =>
          _LiteRtLmCacheCreationCancelled(
            'LiteRT-LM engine creation cancelled while waiting for another '
            'engine to finish creating the caches of "$modelName" in '
            '$directory.',
          );

      var logged = false;
      final lock = await _cacheCreationLocker(
        liteRtLmCacheCreationLockPath(directory, modelName),
        throwIfCancelled: () {
          if (_creationWaitCancelled) {
            throw cancelled();
          }
          if (!logged) {
            logged = true;
            LlamaLogger.instance.info(
              'Waiting for another LiteRT-LM engine to finish creating the '
              'caches of "$modelName" in $directory.',
            );
          }
        },
      );
      // A successful lock attempt skips the busy callback.
      if (_creationWaitCancelled) {
        await lock?.release();
        throw cancelled();
      }
      if (lock == null) {
        LlamaLogger.instance.debug(
          'Could not lock LiteRT-LM cache creation in $directory; creating '
          'without coordination with other engines.',
        );
      }
      return lock;
    } finally {
      _awaitingCreationLock = false;
    }
  }

  /// Marks the caches of [runtimeModelPath] in [cacheDir] as in use until the
  /// client is disposed, so other engines pruning that directory keep them.
  LiteRtLmCacheLease? _leaseCacheDirectory(
    String? cacheDir,
    String runtimeModelPath,
  ) {
    if (cacheDir == null || cacheDir == liteRtLmNoCacheDirectory) {
      return null;
    }
    try {
      return LiteRtLmCacheLease.acquire(cacheDir, p.basename(runtimeModelPath));
    } on FileSystemException catch (error) {
      // Other engines cannot delete from a directory this one cannot write.
      LlamaLogger.instance.debug(
        'Could not mark LiteRT-LM caches in $cacheDir as in use: $error',
      );
      return null;
    }
  }

  void _pruneProgramCaches(
    String? cacheDir,
    int? configuredMaxBytes,
    LiteRtLmCacheLease? ownLease,
  ) {
    final maxBytes =
        configuredMaxBytes ?? ModelParams.defaultLiteRtLmMaxProgramCacheBytes;
    if (cacheDir == null ||
        cacheDir == liteRtLmNoCacheDirectory ||
        maxBytes == ModelParams.unlimitedLiteRtLmProgramCacheBytes) {
      return;
    }
    pruneLiteRtLmProgramCaches(
      cacheDir,
      maxBytes,
      ownLease: ownLease,
      onDeleted: (path, bytes) => _warn(
        'Deleted LiteRT-LM GPU program cache $path ($bytes bytes) to keep the '
        'program caches in its directory within '
        'liteRtLmMaxProgramCacheBytes=$maxBytes; see '
        'https://github.com/leehack/llamadart/issues/552',
      ),
      onError: (path, error) => _warn(
        'Could not prune LiteRT-LM GPU program cache at $path; see '
        'https://github.com/leehack/llamadart/issues/552',
        error,
      ),
    );
  }

  void _warnNpuSettings(LiteRtLmRuntimeClientContract client) {
    final settings = client.reportedNpuPlacement?.resolvedSettings;
    if (settings != null && settings.missingNpuMetadata) {
      _warn(liteRtLmNpuMissingMetadataMessage(settings));
    } else if ((
          settings,
          client.reportedNpuResolvedSettingsAbiUnsupportedReason,
        )
        case (null, final reason?)) {
      _warn(liteRtLmNpuResolvedSettingsSkewWarning(reason));
    }
  }

  void _warn(String message, [Object? error]) {
    LlamaLogger.instance.warn(message, error);
  }

  double _millisecondsFromTps(int tokens, double? tps) {
    if (tokens <= 0 || tps == null || tps <= 0) {
      return 0;
    }
    return tokens / tps * 1000.0;
  }

  int _liteRtLmMinLogLevel(LlamaLogLevel level) {
    switch (level) {
      case LlamaLogLevel.none:
        return 1000;
      case LlamaLogLevel.debug:
        return 1;
      case LlamaLogLevel.info:
        return 2;
      case LlamaLogLevel.warn:
        return 3;
      case LlamaLogLevel.error:
        return 4;
    }
  }

  void _checkModelHandle(int handle) {
    if (handle != _modelHandle || !_modelLoaded) {
      throw StateError('Invalid LiteRT-LM model handle: $handle');
    }
  }

  void _checkContextHandle(int handle) {
    if (handle != _contextHandle || !_modelLoaded || !_contextCreated) {
      throw StateError('Invalid LiteRT-LM context handle: $handle');
    }
  }
}

typedef _LiteRtLmAdmissionEngineSettings = ({
  bool speculativeDecoding,
  int? maxNumImages,
  bool audio,
  String backend,
});

enum _ToolConstraintProbeRetry { none, afterFailedBuild, probeRecovered, used }

final class _LiteRtLmCacheCreationCancelled extends LlamaInferenceException {
  _LiteRtLmCacheCreationCancelled(super.message);
}
