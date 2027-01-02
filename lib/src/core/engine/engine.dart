import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../../backends/backend.dart';
import 'chat_completion_request_planner.dart';
import 'chat_completion_stream_parser.dart';
import 'chat_template_renderer.dart';
import 'engine_capabilities.dart';
import 'llamadart_engine.dart';
import 'engine_observation.dart';
import 'engine_observer.dart';
import 'litert_lm_npu_placement_report.dart';
import 'load_report.dart';
import 'load_report_internal.dart';
import 'generation_cancellation.dart';
import 'generation_task.dart';
import 'json_schema_chat_request.dart';
import 'load_check_report.dart';
import 'token_logprobs.dart';
import '../runtime/llama_cpp_cuda_runtime.dart';
import '../template/response_format.dart';
import '../exceptions.dart';
import '../models/config/gpu_backend.dart';
import '../models/config/control_vector_config.dart';
import '../models/config/lora_config.dart';
import '../models/config/gpu_device_info.dart';
import '../models/config/log_level.dart';
import '../models/decision_model_requirements.dart';
import '../models/diagnostics/model_file_type.dart';
import '../models/chat/chat_message.dart';
import '../models/chat/chat_role.dart';
import '../models/chat/completion.dart';
import '../models/chat/completion_chunk.dart';
import '../models/chat/content_part.dart';
import '../models/chat/tool_result_parts.dart';
import '../models/chat/chat_template_result.dart';
import '../llama_logger.dart';
import '../llama_logging.dart';
import '../models/inference/model_params.dart';
import '../models/inference/model_params_runtime_support.dart';
import '../models/inference/embedding.dart';
import '../models/inference/reranking.dart';
import '../models/inference/diffusion_generation.dart';
import '../models/inference/generation_params.dart';
import '../models/inference/generation_usage.dart';
import '../models/inference/infill_request.dart';
import '../models/inference/next_token_scores.dart';
import '../models/inference/state_identity.dart';
import '../models/inference/structured_output.dart';
import '../models/inference/tool_choice.dart';
import '../models/model_file_store.dart';
import '../models/model_format.dart';
import '../models/model_load_options.dart';
import '../models/model_resolver.dart';
import '../models/model_source.dart';
import '../models/model_target_file.dart';
import '../models/download/model_download_manager.dart';
import '../models/tools/tool_definition.dart';
import '../models/tools/tool_param.dart';
import '../speech/speech_engine_lease.dart';
import '../template/handlers/translate_gemma_handler.dart';
import '../template/media_placeholders.dart';
import '../template/chat_format.dart';
import '../template/chat_format_registry.dart';
import '../template/thinking_utils.dart';
import '../url_redaction.dart';

/// Stateless chat completions engine (like OpenAI's Chat Completions API).
///
/// [LlamaEngine] is the primary API for chat-based inference. Each call to
/// [create] is stateless - you must pass the full conversation history.
/// For automatic history management, use [ChatSession] instead.
///
/// Example (OpenAI-style stateless usage):
/// ```dart
/// final engine = await LlamaEngine.load(
///   // or model.litertlm, or a download: ModelSource.parse('hf://...')
///   LlamaModel(ModelSource.path('path/to/model.gguf')),
/// );
///
/// // Build messages array (you manage history)
/// final messages = [
///   LlamaChatMessage.fromText(role: LlamaChatRole.system, text: 'You are helpful.'),
///   LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'Hello!'),
/// ];
///
/// // Stream a completion
/// await for (final chunk in engine.create(messages)) {
///   stdout.write(chunk.text);
/// }
///
/// // Or wait for the whole reply, append it and continue the conversation
/// final reply = await engine.complete(messages);
/// messages.add(reply.message);
/// messages.add(LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'Follow up?'));
/// final followUp = await engine.create(messages).text();
/// ```
class LlamaEngine implements LlamadartEngine<LlamaEngineCapabilities> {
  /// The backend implementation used for inference.
  final LlamaBackend backend;

  /// Resolves source-aware model loading requests.
  final ModelResolver modelResolver;

  /// Downloads and caches remote model sources for native/file-backed backends.
  final ModelDownloadManager modelDownloadManager;

  /// The observers of this engine's operations.
  final List<LlamaEngineObserver> observers;
  String? _observedModel;
  LlamaRuntime? _observedRuntime;
  int? _modelHandle;
  int? _contextHandle;
  // The context whose backend counters still belong to an earlier request,
  // because a generation ended before reaching the backend while
  // no dispatched generation was running on it.
  int? _stalePerformanceContext;
  int? _staleNpuPlacementContext;
  final Map<(int, int), int> _generationsInFlight = {};
  int? _mmContextHandle;
  LoadedMultimodalProjector? _mmProjector;
  // Serializes multimodal projector load/unload so concurrent calls cannot
  // race the native create/free (which could leak or double-free the context).
  Future<void> _mmLifecycle = Future<void>.value();
  Future<void>? _modelLifecycleOperation;
  Future<void>? _disposal;
  // Fails every pending file resolution when disposal abandons its load.
  final Set<void Function()> _abandonResolutions = {};
  ModelDownloadCancelToken? _urlModelLoadCancellation;
  bool _isReadyState = false;
  // Changes on every load and unload, so a probe that awaits can tell whether
  // the model it started on is still the loaded one.
  int _modelEpoch = 0;
  int _embeddingCancelEpoch = 0;
  bool get _isReady => _isReadyState;
  set _isReady(bool value) {
    _isReadyState = value;
    _modelEpoch++;
    _decisionProbe = null;
  }

  String? _completionModel;
  Map<String, String>? _cachedModelMetadata;
  ({DecisionOnlyModelRequirements? requirements})? _decisionProbe;
  String? _modelChatTemplate;
  final Map<int, int> _decisionHeadHandles = <int, int>{};
  final Map<String, String> _loraLocations = <String, String>{};
  final Map<String, String> _draftLocations = <String, String>{};
  int _nextDecisionHeadHandle = 1;
  int _decisionHeadEpoch = 0;
  late final GenerationCancellation _generationCancellation =
      GenerationCancellation.forEngine(this);

  /// Configures logging for the library.
  ///
  /// Sets the Dart-side [level] and [handler] like [LlamaLogging.configure]
  /// and keeps the current [LlamaLogging.nativeLevel].
  @Deprecated(
    'Use LlamaLogging.configure(level:, nativeLevel:, handler:). '
    'This forwarder will be removed in a future release.',
  )
  static void configureLogging({
    LlamaLogLevel level = LlamaLogLevel.none,
    LlamaLogHandler? handler,
  }) {
    LlamaLogger.instance.setHandler(handler);
    unawaited(applyLogLevels(dart: level, native: LlamaLogging.nativeLevel));
  }

  /// Creates a new [LlamaEngine] instance with the given [backend].
  ///
  /// [observers] see chat completions, text completions, embeddings and
  /// model loads; see [LlamaEngineObserver]. Without observers the engine
  /// does no observation work.
  LlamaEngine(
    this.backend, {
    ModelResolver? modelResolver,
    ModelDownloadManager? modelDownloadManager,
    Iterable<LlamaEngineObserver> observers = const <LlamaEngineObserver>[],
  }) : modelResolver = modelResolver ?? const DefaultModelResolver(),
       modelDownloadManager =
           modelDownloadManager ?? DefaultModelDownloadManager(),
       observers = List<LlamaEngineObserver>.unmodifiable(observers) {
    registerLoggingBackend(backend);
  }

  /// Sets both the Dart-side and native log levels to [level], keeping the
  /// handler.
  @Deprecated(
    'Use LlamaLogging.configure(level:, handler:). '
    'This forwarder will be removed in a future release.',
  )
  Future<void> setLogLevel(LlamaLogLevel level) =>
      applyLogLevels(dart: level, native: level);

  /// Sets the library-wide Dart-side log level, keeping the native level and
  /// the handler.
  @Deprecated(
    'Use LlamaLogging.configure(level:, nativeLevel:, handler:). '
    'This forwarder will be removed in a future release.',
  )
  Future<void> setDartLogLevel(LlamaLogLevel level) =>
      applyLogLevels(dart: level, native: LlamaLogging.nativeLevel);

  /// Sets the library-wide native log level, keeping the Dart-side level and
  /// the handler.
  @Deprecated(
    'Use LlamaLogging.configure(level:, nativeLevel:, handler:). '
    'This forwarder will be removed in a future release.',
  )
  Future<void> setNativeLogLevel(LlamaLogLevel level) =>
      applyLogLevels(dart: LlamaLogging.level, native: level);

  /// The library-wide Dart-side log level.
  @Deprecated('Use LlamaLogging.level.')
  LlamaLogLevel get dartLogLevel => LlamaLogging.level;

  /// The library-wide native log level.
  @Deprecated('Use LlamaLogging.nativeLevel.')
  LlamaLogLevel get nativeLogLevel => LlamaLogging.nativeLevel;

  // ============================================================
  // MODEL LIFECYCLE
  // ============================================================

  /// Whether the engine is initialized and ready for inference.
  bool get isReady => _isReady;

  /// The runtime that runs the loaded model, or null when no model is loaded
  /// or the backend does not report it.
  ///
  /// GGUF models run on [LlamaRuntime.llamaCpp], natively or through the
  /// WebGPU bridge on the web, and `.litertlm` bundles on
  /// [LlamaRuntime.liteRtLm]. Read [capabilities] for what the runtime
  /// supports instead of branching on it where a capability exists.
  LlamaRuntime? get runtime {
    if (!_isReady || _modelHandle == null) return null;
    final candidate = backend;
    return candidate is BackendRuntimeIdentity
        ? (candidate as BackendRuntimeIdentity).runtime
        : null;
  }

  /// What this engine and its loaded model support, as the loaded model's
  /// runtime reports it.
  ///
  /// Before a model loads and after [dispose],
  /// [LlamaEngineCapabilities.isSupported] is false and every capability is
  /// false, as it is when a model loads or unloads while the snapshot is
  /// read; [LlamaEngineCapabilities.unsupportedReason] says which. Read it
  /// again after loading or unloading a model or multimodal projector.
  /// Throws [LlamaBackendInitializationException] if the runtime fails to
  /// load while probing capabilities. To check a model before loading it, use
  /// [checkLoad].
  @override
  Future<LlamaEngineCapabilities> get capabilities async {
    const disposed = LlamaEngineCapabilities(
      isSupported: false,
      unsupportedReason: _disposedMessage,
    );
    const notLoaded = LlamaEngineCapabilities(
      isSupported: false,
      unsupportedReason:
          'No model is loaded. Call LlamaEngine.load or setModel first.',
    );
    if (isDisposed) return disposed;
    if (!_isReady || _modelHandle == null) {
      return notLoaded;
    }
    final epoch = _modelEpoch;
    final candidate = backend;
    final runtime = this.runtime;
    final embeddings = supportsEmbeddings;
    final nextTokenScoring = supportsNextTokenScoring;
    final tokenPromptScoring = supportsTokenPromptScoring;
    final literalTokenization = supportsLiteralTokenization;
    final stateBytesPersistence = supportsStateBytesPersistence;
    final chatScope = candidate is BackendChatScope
        ? candidate as BackendChatScope
        : null;
    final multiTurnChat = chatScope?.supportsMultiTurnChat ?? true;
    final toolCalling = chatScope?.supportsToolCalling ?? true;
    final grammar = ChatCompletionRequestPlanner.supportsGrammarConstraints(
      candidate,
    );
    var nativeSchema = false;
    if (!grammar && candidate is BackendJsonSchemaChatGeneration) {
      try {
        await (candidate as BackendJsonSchemaChatGeneration)
            .prepareJsonSchemaChat();
        nativeSchema = (candidate as BackendJsonSchemaChatGeneration)
            .supportsJsonSchemaChatGeneration;
      } on LlamaBackendInitializationException {
        rethrow;
      } on LlamaException {
        nativeSchema = false;
      }
    }
    final lazyGrammar =
        grammar && ChatCompletionRequestPlanner.supportsLazyGrammar(candidate);
    var constrainedToolCalling = toolCalling && grammar;
    if (!constrainedToolCalling &&
        toolCalling &&
        candidate is BackendNativeToolConstraintGeneration) {
      final probeTool = ToolDefinition(
        name: 'ping',
        description: 'Probe tool constraint support.',
        parameters: [ToolParam.string('x', required: true)],
      );
      final prober = candidate as BackendNativeToolConstraintGeneration;
      try {
        constrainedToolCalling = await prober.supportsNativeToolCallConstraints(
          tools: [probeTool],
          toolChoice: ToolChoice.required,
        );
      } on LlamaBackendInitializationException {
        rethrow;
      } on LlamaException {
        constrainedToolCalling = false;
      }
    }

    final BackendGenerationCapabilities generation;
    final bool diffusionGeneration;
    final ({bool vision, bool audio}) media;
    final Set<LlamaToolResultMedia> toolResultMedia;
    String? backendName;
    try {
      generation = await _generationCapabilities();
      final context = _contextHandle;
      diffusionGeneration =
          context != null &&
          candidate is BackendDiffusionGeneration &&
          await (candidate as BackendDiffusionGeneration)
              .supportsDiffusionGeneration(context);
      media = await _mediaSupport();
      toolResultMedia = await _modelToolResultMedia(media);
      try {
        backendName = await candidate.getBackendName();
      } catch (error, stackTrace) {
        LlamaLogger.instance.warning(
          'Could not read the backend name for capabilities.',
          error,
          stackTrace,
        );
      }
    } catch (_) {
      if (isDisposed) return disposed;
      if (_modelEpoch != epoch) return notLoaded;
      rethrow;
    }
    if (isDisposed) return disposed;
    // A load or unload while probing would mix two models' answers.
    if (_modelEpoch != epoch) return notLoaded;
    return LlamaEngineCapabilities(
      isSupported: true,
      backendName: backendName,
      runtime: runtime,
      supportsVision: media.vision,
      supportsAudio: media.audio,
      supportsEmbeddings: embeddings,
      supportsNextTokenScoring: nextTokenScoring,
      supportsTokenPromptScoring: tokenPromptScoring,
      supportsLiteralTokenization: literalTokenization,
      supportsStateBytesPersistence: stateBytesPersistence,
      supportsMultiTurnChat: multiTurnChat,
      supportsToolCalling: toolCalling,
      supportsConstrainedToolCalling: constrainedToolCalling,
      supportsStructuredOutput: grammar || nativeSchema,
      supportsGrammar: grammar,
      supportsLazyGrammar: lazyGrammar,
      supportsPenalty: generation.penalty,
      supportsPresencePenalty: generation.presencePenalty,
      supportsMinP: generation.minP,
      supportsThinkingBudget: generation.thinkingBudget,
      supportsStreamBatching: generation.streamBatching,
      supportsIgnoreEos: generation.ignoreEos,
      samplerControls: Set.unmodifiable(generation.samplerControls),
      supportsTokenLogprobs: generation.tokenLogprobs,
      supportsContextShift: generation.contextShift,
      supportsTokenPromptGeneration:
          candidate is BackendTokenPromptGeneration &&
          generation.tokenPromptGeneration,
      supportsInfill: candidate is BackendInfillGeneration && generation.infill,
      supportsDiffusionGeneration: diffusionGeneration,
      supportsParallelGeneration: generation.parallelGeneration,
      speculativeDecodingStrategies: Set.unmodifiable(
        generation.speculativeDecodingStrategies,
      ),
      toolResultMedia: Set.unmodifiable(toolResultMedia),
    );
  }

  /// The tool-result media the backend places at their markers and the
  /// loaded projector takes, given its [media] support.
  Set<LlamaToolResultMedia> _toolResultMediaSupport(
    ({bool vision, bool audio}) media,
  ) {
    final candidate = backend;
    if (candidate is! BackendToolResultMedia) return const {};
    final placed = (candidate as BackendToolResultMedia).toolResultMedia;
    return {
      if (media.vision && placed.contains(LlamaToolResultMedia.image))
        LlamaToolResultMedia.image,
      if (media.audio && placed.contains(LlamaToolResultMedia.audio))
        LlamaToolResultMedia.audio,
    };
  }

  /// [_toolResultMediaSupport], or none when the loaded model's chat
  /// template is in a format not qualified for tool-result content.
  Future<Set<LlamaToolResultMedia>> _modelToolResultMedia(
    ({bool vision, bool audio}) media,
  ) async {
    final supported = _toolResultMediaSupport(media);
    if (supported.isEmpty) return supported;
    final modelTemplate = _modelChatTemplate;
    final String? template;
    if (modelTemplate != null && modelTemplate.isNotEmpty) {
      template = modelTemplate;
    } else {
      final metadata = await _getCachedMetadata();
      template =
          metadata[parsingChatTemplateMetadataKey] ??
          metadata['tokenizer.chat_template'];
    }
    final format = detectChatFormat(template);
    return chatFormatRegistration(format).traits.rendersToolResultContent
        ? supported
        : const {};
  }

  /// The media inputs the loaded model takes: direct media of the runtime,
  /// or what the loaded multimodal projector reports.
  Future<({bool vision, bool audio})> _mediaSupport() async {
    final candidate = backend;
    final mmContextHandle = _mmContextHandle;
    final direct = candidate is BackendDirectMediaInput
        ? await (candidate as BackendDirectMediaInput).directMediaInput()
        : (vision: false, audio: false);
    final projector = mmContextHandle != null
        ? candidate as BackendMultimodalSupport
        : null;
    final vision =
        direct.vision ||
        projector != null &&
            await _probeMedia(() => projector.supportsVision(mmContextHandle!));
    final audio =
        direct.audio ||
        projector != null &&
            await _probeMedia(() => projector.supportsAudio(mmContextHandle!));
    return (vision: vision, audio: audio);
  }

  /// Whether a model is loaded and still the one loaded at [epoch].
  bool _isLoadedAt(int epoch) =>
      !isDisposed && _isReady && _modelHandle != null && _modelEpoch == epoch;

  /// A media probe that cannot run reports no support instead of throwing.
  Future<bool> _probeMedia(Future<bool> Function() probe) async {
    try {
      return await probe();
    } on LlamaUnsupportedException catch (error, stackTrace) {
      LlamaLogger.instance.warning(
        'Multimodal capability probe failed.',
        error,
        stackTrace,
      );
      return false;
    }
  }

  /// Creates an engine and loads [model] into it.
  ///
  /// The returned engine owns [backend] (by default `LlamaBackend()`):
  /// [dispose] disposes it, and so does a load that fails. [store] is where
  /// the engine finds and keeps model files, by default a
  /// [DefaultModelResolver] and a [DefaultModelDownloadManager]; its parts
  /// become [modelResolver] and [modelDownloadManager]. [observers] are those
  /// of the [LlamaEngine] constructor. [setModel] does the load, so [params],
  /// [download] and [onProgress] mean what they mean there, and this throws
  /// what it throws.
  ///
  /// The load is atomic: when it throws, the engine and [backend] are
  /// disposed and nothing stays loaded. Downloaded files stay in the model
  /// cache.
  ///
  /// ```dart
  /// final engine = await LlamaEngine.load(
  ///   LlamaModel(ModelSource.parse('hf://owner/repo/model.gguf')),
  ///   params: const ModelParams(contextSize: 4096),
  ///   onProgress: (progress) => print(progress.fraction),
  /// );
  /// ```
  static Future<LlamaEngine> load(
    LlamaModel model, {
    ModelParams params = const ModelParams(),
    ModelLoadOptions download = ModelLoadOptions.defaults,
    ModelDownloadProgressCallback? onProgress,
    ModelFileStore? store,
    LlamaBackend? backend,
    Iterable<LlamaEngineObserver> observers = const <LlamaEngineObserver>[],
  }) async {
    final (engine, _) = await loadLlamaEngine(
      model,
      params: params,
      download: download,
      onProgress: onProgress,
      store: store,
      backend: backend,
      observers: observers,
    );
    return engine;
  }

  /// Checks whether [setModel] can load [model] with [params] on this
  /// platform, without loading it.
  ///
  /// Runs the checks [setModel] runs before any file resolves, and nothing
  /// else: no file is resolved, read or downloaded, no runtime starts, and a
  /// loaded model keeps serving. [LlamaLoadCheckReport.status] is
  /// [LlamaLoadCheckStatus.unsupported] exactly when [setModel] would throw
  /// [LlamaLoadCheckReport.error] before any download, as for LiteRT-LM where
  /// no runtime is published (macOS x86_64, Windows arm64, the x86_64 iOS
  /// simulator) or an explicit [ModelParams.device] the platform lacks.
  /// A model whose format neither [ModelSource.format] nor its file name
  /// gives is [LlamaLoadCheckStatus.deferred]: the load checks it once it
  /// reads the file.
  ///
  /// [capabilities] keeps describing the loaded model only. A supported
  /// report is not proof the load succeeds: the file, its memory and the
  /// runtime's native library or browser assets are checked by the load.
  /// Use `probeLiteRtLmNpuDispatch` to inspect Android NPU dispatch libraries
  /// before engine initialization. This check only rejects explicit APK paths.
  /// LiteRT-LM is judged by platform, since no runtime library is opened: a
  /// legacy (v0.18.x) `LLAMADART_LITERT_LM_LIB_DIR` runtime on Linux or
  /// Windows reports embeddings as supported, then throws
  /// [LlamaUnsupportedException] when it creates the embedding engine.
  /// [setModel]'s rejections of a `ModelLoadOptions`, such as
  /// [ModelLoadOptions.sha256] with a projector, credentials sent to more
  /// than one host, or download options a URL-loading backend does not
  /// take, are not reported: this takes none.
  ///
  /// ```dart
  /// final engine = LlamaEngine(LlamaBackend());
  /// final model = LlamaModel(ModelSource.parse('hf://owner/repo/model.litertlm'));
  /// const params = ModelParams(device: ComputeDevice.gpu);
  /// final check = await engine.checkLoad(model, params: params);
  /// if (check.status == LlamaLoadCheckStatus.unsupported) {
  ///   print(check.reason);
  /// } else {
  ///   await engine.setModel(model, params: params);
  /// }
  /// ```
  ///
  /// Throws [LlamaArgumentException] for an invalid [params], as [setModel]
  /// does, and [LlamaStateException] after [dispose].
  Future<LlamaLoadCheckReport> checkLoad(
    LlamaModel model, {
    ModelParams params = const ModelParams(),
  }) async {
    _throwIfDisposed();
    return _checkModelBeforeIo(model, params);
  }

  /// Loads [model] with [params], replacing the model this engine holds.
  ///
  /// Before any download or file access, the call throws for what it can
  /// already tell: an invalid [params] ([ModelParams.validate]), a
  /// [LlamaModel.projector] for LiteRT-LM when [ModelSource.format], the file
  /// name or a fixed backend identity names it, [ModelLoadOptions.sha256] for
  /// a model with a projector,
  /// and on a URL-loading backend a [download] option only the package
  /// download manager provides.
  ///
  /// Then every file resolves, the model first, then the projector and the
  /// [ModelParams.loras] sources. [modelResolver] resolves each
  /// `ModelSource`, and on a backend that loads files [modelDownloadManager]
  /// checks a local file, or downloads a remote one into the model cache,
  /// resuming an interrupted download and reusing a cached file. [download]
  /// applies to every remote file: cache policy and directory,
  /// authentication, resume, retries and the cancel token. A local file takes
  /// only the cancel token and, without a projector,
  /// [ModelLoadOptions.sha256]. The bearer token and headers are never sent
  /// across hosts: when they are set and the model and projector, or the URLs
  /// the resolver returns for them, span more than one origin (scheme, host
  /// and port), the call throws before downloading from another host. An
  /// adapter of [ModelParams.loras] takes its own
  /// [LoraAdapterConfig.download], or only the non-secret parts of
  /// [download]. The download manager gets a copy of [download] whose cancel
  /// token is also cancelled by [dispose]. [onProgress] reports the model
  /// and projector together: `receivedBytes` counts the files resolved so
  /// far plus the current download, and `totalBytes` is their combined size
  /// once every size is known. With a projector that is null, and so is
  /// `fraction`, until the model has downloaded and the projector reports
  /// its size.
  ///
  /// The model this engine already holds keeps serving until every file has
  /// resolved. Only then is it unloaded, which cancels its generations, and
  /// [model] loaded, then its projector. Tool loops cut off by the unload
  /// report `cancelled`. A chat-session request keeps a partial reply, or
  /// rolls back and throws [LlamaStateException] before any output. A failure
  /// from there on leaves nothing loaded, and so does [download]'s cancel token
  /// when it is cancelled that late; cancelled earlier, it leaves the old
  /// model loaded.
  ///
  /// A URL-loading backend, as on the Web, fetches each file itself during
  /// the load, so the old model is unloaded before the new one is fetched,
  /// and a fetch that fails leaves nothing loaded. There a local path is a
  /// URL relative to the document, or a `blob:` URL. [download] must leave
  /// other options at their defaults. Its cancel token stops streamed GGUF
  /// transfers, including staging, and prevents another attempt. LiteRT-LM
  /// Web rejects a cancel token. A bridge-owned worker with matching bridge
  /// and threaded core assets v0.1.99+ can interrupt an opt-in WasmFS transfer.
  /// Bridge assets v0.1.101+ warn at cancellation when the selected core lacks
  /// support. That transfer must settle first. An application-owned worker
  /// cannot interrupt a transfer in flight because llamadart does not forward
  /// the bridge's cancel handle. [onProgress] reports a fraction: the model's
  /// fetch fills it, or with a projector its first half, and 1 once the
  /// projector has loaded.
  ///
  /// [WebModelSource] loads caller-held GGUF files directly on the llama.cpp
  /// Web backend. It takes the same cancellation token as a Web URL model
  /// load. The bridge probes support before dispatch. Download and cache
  /// options do not apply to browser files.
  ///
  /// While a call runs, another [setModel] and [unloadModel] throw
  /// [LlamaStateException]; stop it with [download]'s cancel token.
  /// [dispose] stops package-managed downloads and streamed GGUF transfers.
  /// On a file backend, cancellation or disposal during model loading skips
  /// context creation once the model load returns.
  ///
  /// Throws:
  /// - [LlamaArgumentException] for an invalid [params], and when [download]
  ///   would send credentials to more than one host; the message names the
  ///   origins, never the credentials.
  /// - [LlamaUnsupportedException] for the checks above, for an explicit
  ///   [ModelParams.device] the runtime cannot use, and when the backend
  ///   cannot load the model's format or a projector.
  /// - [LlamaModelException] when a file is missing, cannot be downloaded,
  ///   fails its checksum or cannot be loaded, and its subtype
  ///   [LlamaModelFormatException] when a file's content contradicts its
  ///   declared format.
  /// - [LlamaCppCudaRuntimeException] when [ModelParams.cudaRuntimeDir] holds
  ///   a runtime that cannot be loaded.
  /// - [LlamaStateException] after [dispose], when [dispose] or [download]'s
  ///   cancel token stops the load, and while another model load or unload
  ///   runs.
  Future<void> setModel(
    LlamaModel model, {
    ModelParams params = const ModelParams(),
    ModelLoadOptions download = ModelLoadOptions.defaults,
    ModelDownloadProgressCallback? onProgress,
  }) async {
    await _setModel(model, params, download, onProgress);
  }

  /// Loads a single-file GGUF from [fileDescriptor] with [params], replacing
  /// the model this engine holds, without a file path or a copy.
  ///
  /// For a model the app can open but cannot name by a stable local path: an
  /// Android `ContentResolver.openFileDescriptor` grant on a user-selected
  /// document (pass `ParcelFileDescriptor.getFd()`), or an iOS or macOS file
  /// the app opened inside its security scope. [fileDescriptor] must be an
  /// open, readable, seekable regular file whose GGUF starts at offset 0.
  /// Split GGUFs, a GGUF embedded at an offset, and a provider that streams
  /// the document as a pipe are not supported: copy those into a local file
  /// and use [setModel]. A split or offset GGUF is refused by llama.cpp as
  /// [LlamaModelException], a pipe as [LlamaArgumentException].
  ///
  /// The caller keeps [fileDescriptor]. The runtime duplicates it, reads from
  /// offset 0, restores the offset and closes only its duplicate, so the app
  /// may close its descriptor once this completes, and must not use it from
  /// another thread meanwhile. By default the model stays memory-mapped from
  /// the file after that: do not truncate or rewrite the file while the
  /// model is loaded (deleting or renaming it is safe). Set
  /// [ModelParams.useMmap] to false for a descriptor that cannot be mapped;
  /// the runtime then reads the weights into memory it owns, still without a
  /// copy on disk. [size] is the length the caller expects, such as
  /// `AssetFileDescriptor.getLength()`; a different file size throws.
  ///
  /// A projector, LoRA adapters and a draft model are separate files that
  /// keep loading by path: add them with [loadMultimodalProjector] after
  /// this, and give [ModelParams.loras] as paths.
  /// [ModelParams.gpuMemoryFit] measures the file by path and is not
  /// available here. The model has no file name, so the Android workaround
  /// that keeps the projector of a Qwen3.5-0.8B file on the CPU reads the
  /// GGUF's `general.name`, `general.basename` and `general.size_label`
  /// instead. Like [setModel], a failure leaves nothing loaded, and the old
  /// model is unloaded first, but arguments [setModel] would reject before
  /// loading ([params] included) are rejected before the old model is
  /// unloaded.
  ///
  /// Throws:
  /// - [LlamaUnsupportedException] on Windows, with a backend that cannot
  ///   load from a descriptor (LiteRT-LM, the Web), and when the native
  ///   runtime predates llamadart-native v1.1.0-1, including a `v1.1.0`
  ///   runtime override. Never a success: catch it to copy the model into the
  ///   app cache and load that path.
  /// - [LlamaArgumentException] for an invalid [params], a [fileDescriptor]
  ///   that is negative or above 2147483647 (the runtime takes a 32-bit
  ///   descriptor), a negative [size], a descriptor that is not a readable,
  ///   seekable regular file, and a [size] that differs from the file.
  /// - [LlamaModelException] when llama.cpp cannot load the file, including a
  ///   split GGUF and a GGUF at an offset.
  /// - [LlamaStateException] after [dispose] and while another model load or
  ///   unload runs.
  ///
  /// ```dart
  /// try {
  ///   await engine.setModelFromFileDescriptor(fd, size: length);
  /// } on LlamaException {
  ///   // Unsupported here, a pipe, a split GGUF or a GGUF at an offset.
  ///   await engine.setModel(LlamaModel(ModelSource.path(copiedPath)));
  /// }
  /// ```
  Future<void> setModelFromFileDescriptor(
    int fileDescriptor, {
    int? size,
    ModelParams params = const ModelParams(),
  }) {
    return _observeModelLoad(
      _descriptorSource,
      params,
      () => _withModelLifecycle('set a model', () async {
        _checkFileDescriptorLoad(fileDescriptor, size, params);
        await _unloadModel();
        _throwIfDisposedDuringLoad();
        await _loadModelFromDescriptor(fileDescriptor, size, params);
        _throwIfDisposedDuringLoad();
        await _captureObservedModel(_descriptorSource);
        _throwIfDisposedDuringLoad();
      }),
    );
  }

  static const String _descriptorSource = 'file descriptor';

  // The runtime takes an int32: a larger value would silently name another
  // descriptor.
  static const int _maxFileDescriptor = 0x7fffffff;

  void _checkFileDescriptorLoad(
    int fileDescriptor,
    int? size,
    ModelParams params,
  ) {
    params.validate();
    if (fileDescriptor < 0 || fileDescriptor > _maxFileDescriptor) {
      throw LlamaArgumentException(
        'The file descriptor must be between 0 and $_maxFileDescriptor.',
        name: 'fileDescriptor',
        invalidValue: fileDescriptor,
      );
    }
    if (size != null && size < 0) {
      throw LlamaArgumentException(
        'The expected size must not be negative; pass null to skip the check.',
        name: 'size',
        invalidValue: size,
      );
    }
    if (backend is! BackendFileDescriptorModelLoad) {
      throw LlamaUnsupportedException(
        'This backend cannot load a model from a file descriptor. Use '
        'LlamaBackend() on a native platform other than Windows, or load the '
        'model by path with setModel after copying it to a local file.',
      );
    }
    _rejectGgufLoadParams(params);
    if (backend case final BackendLoadCheck check) {
      check.checkLoad(params, ModelFormat.gguf);
    }
    if (params.loras.any((lora) => lora.source != null)) {
      throw LlamaUnsupportedException(
        'A model loaded from a file descriptor takes LoRA adapters only as '
        'local paths; resolve LoraAdapterConfig.source to a file first.',
      );
    }
  }

  Future<void> _loadModelFromDescriptor(
    int fileDescriptor,
    int? size,
    ModelParams modelParams,
  ) async {
    _ensureNotReady();
    LlamaLogger.instance.info('Loading model from a file descriptor');
    var checkingLoadState = false;
    try {
      await backend.setLogLevel(LlamaLogging.nativeLevel);
      _cachedModelMetadata = null;
      _modelHandle = await (backend as BackendFileDescriptorModelLoad)
          .modelLoadFromFileDescriptor(fileDescriptor, modelParams, size: size);
      checkingLoadState = true;
      _throwIfDisposedDuringLoad();
      checkingLoadState = false;
      _contextHandle = await backend.contextCreate(_modelHandle!, modelParams);
      _modelChatTemplate = modelParams.chatTemplate;
      _isReady = true;
      LlamaLogger.instance.info('Model loaded from a file descriptor');
    } catch (e, stackTrace) {
      await _cleanupFailedLoadState();
      if (checkingLoadState) rethrow;
      LlamaLogger.instance.error(
        'Failed to load a model from a file descriptor',
        e,
        stackTrace,
      );
      if (e is LlamaException) rethrow;
      if (e is UnsupportedError) {
        throw _unsupportedBackendOperation('Model loading', e);
      }
      throw LlamaModelException(
        'Failed to load a model from a file descriptor',
        _redactedErrorDetails(e, _descriptorSource),
      );
    }
  }

  /// [setModel], naming the load [operation] and its files [assetType] in
  /// errors. [companions] are further files of the model: they resolve after
  /// the model's own, under the same rules, and this returns where each
  /// resolved, in order: a local path, or on a URL-loading backend what the
  /// backend fetches.
  Future<List<String>> _setModel(
    LlamaModel model,
    ModelParams params,
    ModelLoadOptions download,
    ModelDownloadProgressCallback? onProgress, {
    String operation = 'Model loading',
    String assetType = 'model',
    List<ModelSource> companions = const <ModelSource>[],
    bool ggufDecision = false,
  }) async {
    var companionLocations = const <String>[];
    final source = model.source;
    final observedSource = source is WebModelSource
        ? source.displayName
        : source.path ??
              (backend.supportsUrlLoading
                  ? '${source.resolvedUri}'
                  : source.fileName);
    Future<void> load() => _withModelLifecycle('set a model', () async {
      if (_checkModelBeforeIo(model, params).error case final error?) {
        throw error;
      }
      final sources = <ModelSource>[
        model.source,
        ?model.projector,
        ...companions,
      ];
      if (companions.any((source) => source is WebModelSource)) {
        throw LlamaUnsupportedException(
          'This companion model requires a path or URL; browser files are '
          'supported for GGUF targets, projectors and speculative drafts.',
        );
      }

      void throwIfCancelled() {
        if (download.cancelToken?.isCancelled ?? false) {
          throw LlamaStateException('$operation was cancelled.');
        }
      }

      final loraLocations = <String, String>{};
      final (locations, resolvedParams) = await _unlessDisposed(
        _resolveModelFiles(
          sources,
          params,
          download,
          onProgress,
          operation,
          assetType,
          loraLocations,
        ),
      );
      throwIfCancelled();

      await _unloadModel();
      _throwIfDisposedDuringLoad();
      final location = locations.first;
      final projector = model.projector == null ? null : locations[1];
      if (backend.supportsUrlLoading) {
        throwIfCancelled();
        final fileCount = projector == null ? 1 : 2;
        await _loadModelFromUrl(
          location,
          modelParams: resolvedParams,
          onProgress: onProgress == null
              ? null
              : (double fraction) => onProgress(
                  ModelDownloadProgress.fraction(fraction / fileCount),
                ),
          format: source.format,
          cancelToken: download.cancelToken,
          webSource: source is WebModelSource ? source : null,
          hasWebProjector: model.projector is WebModelSource,
        );
      } else {
        await _loadModel(
          location,
          modelParams: resolvedParams,
          format: source.format,
          throwIfCancelled: throwIfCancelled,
          ggufDecision: ggufDecision,
        );
      }
      _loraLocations.addAll(loraLocations);
      try {
        _throwIfDisposedDuringLoad();
        if (projector != null) {
          await _withMmLifecycle(
            () => _loadMultimodalProjectorLocked(
              projector,
              imageMinTokens: model.projectorImageMinTokens,
              imageMaxTokens: model.projectorImageMaxTokens,
              webSource: switch (model.projector) {
                final WebModelSource source => source,
                _ => null,
              },
            ),
          );
        }
        throwIfCancelled();
        await _captureObservedModel(location);
        _throwIfDisposedDuringLoad();
        if (backend.supportsUrlLoading) throwIfCancelled();
        if (projector != null && backend.supportsUrlLoading) {
          // The runtime reports no progress for the projector fetch, so its
          // half completes once the projector has loaded.
          onProgress?.call(const ModelDownloadProgress.fraction(1));
          _throwIfDisposedDuringLoad();
          throwIfCancelled();
        }
      } catch (_) {
        try {
          await _unloadModel();
        } catch (_) {
          // The load failure is the error the caller needs.
        }
        rethrow;
      }
      companionLocations = locations.sublist(
        sources.length - companions.length,
      );
    });

    await _observeModelLoad(observedSource, params, load);
    return companionLocations;
  }

  /// What [setModel] can tell from its arguments alone, before any file
  /// resolves: the [LlamaUnsupportedException] it throws, or what is left to
  /// the load. Throws [LlamaArgumentException] for an invalid [params].
  LlamaLoadCheckReport _checkModelBeforeIo(
    LlamaModel model,
    ModelParams params,
  ) {
    params.validate();
    final imageMinTokens = model.projectorImageMinTokens;
    final imageMaxTokens = model.projectorImageMaxTokens;
    if (model.projector == null &&
        (imageMinTokens != null || imageMaxTokens != null)) {
      throw LlamaArgumentException(
        'A projector image-token budget requires LlamaModel.projector.',
        name: 'projector',
      );
    }
    validateProjectorImageTokenBudget(
      imageMinTokens,
      imageMaxTokens,
      minName: 'projectorImageMinTokens',
      maxName: 'projectorImageMaxTokens',
    );
    final source = model.source;
    final format =
        source.format ??
        ModelFormat.fromPath(
          source.path ??
              (backend.supportsUrlLoading
                  ? '${source.resolvedUri}'
                  : source.fileName),
        );
    final candidate = backend;
    LlamaUnsupportedException? error;
    String? backendUncheckedReason;
    try {
      backendUncheckedReason = _rejectBeforeIo(model, params, format);
    } on LlamaUnsupportedException catch (unsupported) {
      error = unsupported;
    }
    return buildLoadCheckReport(
      format: format,
      runtime: candidate is BackendModelFormatRouting
          ? format?.runtime
          : candidate is BackendRuntimeIdentity
          ? (candidate as BackendRuntimeIdentity).runtime
          : null,
      device: params.device,
      error: error,
      backendUncheckedReason: backendUncheckedReason,
    );
  }

  void _rejectGgufLoadParams(ModelParams params) {
    checkModelParamsTypeFor(params, LlamaRuntime.llamaCpp);
    if (params.liteRtLmEmbeddingEngine) {
      throw LlamaUnsupportedException(
        'ModelParams.liteRtLmEmbeddingEngine applies only to LiteRT-LM '
        'models; llama.cpp GGUF models embed through their own context.',
      );
    }
  }

  /// Throws [LlamaUnsupportedException] for what [setModel] can reject from
  /// its arguments alone, reading the model as [format]. Otherwise returns
  /// why the backend cannot tell before the load, or null when it checked.
  String? _rejectBeforeIo(
    LlamaModel model,
    ModelParams params,
    ModelFormat? format,
  ) {
    final source = model.source;
    final candidate = backend;
    final projector = model.projector;
    final hasWebSources =
        source is WebModelSource || projector is WebModelSource;
    if (hasWebSources) {
      _requireWebModelSourceBackend();
      if (params.jsBackedModelStaging == true) {
        throw LlamaUnsupportedException(
          'JS-backed model staging is unavailable for browser files. '
          'Omit ModelParams.jsBackedModelStaging.',
        );
      }
      if (projector is WebModelSource) {
        _requireSingleWebFile(projector, 'multimodal projector');
      }
    }
    if (model.projector != null &&
        (format == ModelFormat.liteRtLm ||
            (candidate is! BackendModelFormatRouting &&
                candidate is BackendRuntimeIdentity &&
                (candidate as BackendRuntimeIdentity).runtime ==
                    LlamaRuntime.liteRtLm))) {
      throw LlamaUnsupportedException(_liteRtLmProjectorUnsupportedReason);
    }
    if (model.projector != null) {
      _requireMultimodalBackend();
      if (model.projectorImageMinTokens != null ||
          model.projectorImageMaxTokens != null) {
        _requireMultimodalImageTokenBudgetBackend();
      }
    }
    if (format == ModelFormat.gguf) {
      _rejectGgufLoadParams(params);
    } else if (format != null) {
      checkModelParamsTypeFor(params, format.runtime);
    }
    if (source.format case final declared?) _checkBackendLoads(declared);
    final unchecked = candidate is BackendLoadCheck
        ? (candidate as BackendLoadCheck).checkLoad(params, format)
        : 'This backend does not check a load before it reads the model '
              'file.';
    if (hasWebSources) {
      return 'The selected llama.cpp Web runtime probes caller-file '
          'support when it opens the bridge (v0.1.106+).';
    }
    if (format == null ||
        source.format != null ||
        candidate is BackendModelFormatRouting) {
      return unchecked;
    }
    final runtime = candidate is BackendRuntimeIdentity
        ? (candidate as BackendRuntimeIdentity).runtime
        : null;
    if (runtime == format.runtime) return unchecked;
    return 'The file name names ModelFormat.${format.name}, but this backend '
        '${runtime == null ? 'cannot choose a runtime by model format' : 'runs only ${runtime.name}'}, '
        'so it loads the file itself. Set ModelSource.format to have the '
        'load reject it before any download.';
  }

  /// Where the backend loads each of [sources] from, in order, and [params]
  /// with its [ModelParams.loras] sources resolved, recorded in
  /// [loraLocations].
  Future<(List<String>, ModelParams)> _resolveModelFiles(
    List<ModelSource> sources,
    ModelParams params,
    ModelLoadOptions download,
    ModelDownloadProgressCallback? onProgress,
    String operation,
    String assetType,
    Map<String, String> loraLocations,
  ) async {
    final List<String> locations;
    var options = download;
    if (backend.supportsUrlLoading) {
      final source = sources.first;
      final allowCancelToken =
          source is WebModelSource ||
          _cancellableUrlModelLoader(
                source.path ?? '${source.resolvedUri}',
                source.format,
              ) !=
              null;
      if (allowCancelToken && (download.cancelToken?.isCancelled ?? false)) {
        rejectUnsupportedUrlBackendOptions(
          download,
          assetType: assetType,
          allowCancelToken: true,
        );
        throw LlamaStateException('$operation was cancelled.');
      }
      final urls = await resolveModelSourceUrls(
        sources.where((source) => source is! WebModelSource).toList(),
        resolver: modelResolver,
        download: download,
        assetType: assetType,
        allowCancelToken: allowCancelToken,
      );
      var index = 0;
      locations = [
        for (final source in sources)
          source is WebModelSource ? source.displayName : urls[index++],
      ];
      if (download.cancelToken != null &&
          source is! WebModelSource &&
          _cancellableUrlModelLoader(locations.first, source.format) == null) {
        rejectUnsupportedUrlBackendOptions(download, assetType: assetType);
      }
    } else {
      final callerToken = download.cancelToken;
      options = _withCancelToken(
        download,
        _LinkedCancelToken([
          () => isDisposed,
          if (callerToken != null) () => callerToken.isCancelled,
        ]),
      );
      locations = await resolveModelSourceFiles(
        sources,
        store: ModelFileStore(
          resolver: modelResolver,
          downloadManager: modelDownloadManager,
        ),
        download: options,
        operation: operation,
        onProgress: onProgress,
        assetType: assetType,
      );
    }
    final resolvedParams = await _resolveLoraSources(
      params,
      options,
      loraLocations,
      model: locations.first,
      format: sources.first.format,
    );
    return (locations, resolvedParams);
  }

  /// [work], or [LlamaStateException] as soon as [dispose] is called, so a
  /// download that reads its cancel token late does not hold [dispose] up.
  Future<T> _unlessDisposed<T>(Future<T> work) {
    final result = Completer<T>();
    void abandon() {
      if (result.isCompleted) return;
      result.completeError(
        LlamaStateException(_disposedDuringLoadMessage),
        StackTrace.current,
      );
    }

    _abandonResolutions.add(abandon);
    if (isDisposed) abandon();
    work.then(
      (value) {
        if (!result.isCompleted) result.complete(value);
      },
      onError: (Object error, StackTrace stackTrace) {
        if (!result.isCompleted) result.completeError(error, stackTrace);
      },
    );
    return result.future.whenComplete(() {
      _abandonResolutions.remove(abandon);
    });
  }

  /// Loads a model from a local [path].
  ///
  /// Optionally provide [ModelParams] to configure context size, GPU offloading,
  /// the [ModelParams.device], and more. [ModelParams.validate] runs first and
  /// throws [LlamaArgumentException]; an explicit device that is unavailable
  /// throws [LlamaUnsupportedException].
  ///
  /// The default native backend reads the file header to choose llama.cpp for
  /// GGUF or LiteRT-LM for a `.litertlm` bundle, so the file name needs no
  /// model extension. Throws [LlamaModelFormatException] when a recognized
  /// header contradicts the file extension. To name the format of a file whose
  /// header cannot be read, load it with [setModel] and a
  /// [ModelSource.format].
  @Deprecated(
    'Use LlamaEngine.load or setModel with '
    'LlamaModel(ModelSource.path(path)). This will be removed in 1.0.',
  )
  Future<void> loadModel(
    String path, {
    ModelParams modelParams = const ModelParams(),
  }) {
    return _loadModelAs(path, modelParams, null);
  }

  Future<void> _loadModelAs(
    String path,
    ModelParams modelParams,
    ModelFormat? format,
  ) {
    return _observeModelLoad(
      path,
      modelParams,
      () => _withModelLifecycle('load a model', () async {
        modelParams.validate();
        await _loadModel(path, modelParams: modelParams, format: format);
        _throwIfDisposedDuringLoad();
        await _captureObservedModel(path);
        _throwIfDisposedDuringLoad();
      }),
    );
  }

  Future<void> _loadModel(
    String path, {
    ModelParams modelParams = const ModelParams(),
    ModelFormat? format,
    void Function()? throwIfCancelled,
    bool ggufDecision = false,
  }) async {
    _ensureNotReady();
    final modelName = _displayNameForSource(path);
    LlamaLogger.instance.info('Loading model: $modelName');

    if (backend.supportsUrlLoading) {
      LlamaLogger.instance.info(
        'Backend supports URL loading, attempting loadModelFromUrl.',
      );
      // Resolves and records the adapters of modelParams itself.
      return _loadModelFromUrl(path, modelParams: modelParams, format: format);
    }

    final loraLocations = <String, String>{};
    modelParams = await _resolveLoraSources(
      modelParams,
      ModelLoadOptions.defaults,
      loraLocations,
      model: path,
      format: format,
    );

    final redactedPath = _redactedSource(path);
    var checkingLoadState = false;
    try {
      await backend.setLogLevel(LlamaLogging.nativeLevel);
      _completionModel = _modelNameForSource(path);
      _cachedModelMetadata = null;
      _modelHandle = await _backendModelLoad(
        path,
        modelParams,
        format,
        fromUrl: false,
      );
      checkingLoadState = true;
      _throwIfDisposedDuringLoad();
      throwIfCancelled?.call();
      checkingLoadState = false;
      final candidate = backend;
      _contextHandle = ggufDecision && candidate is BackendDecisionPoolSpans
          ? await (candidate as BackendDecisionPoolSpans)
                .createGgufDecisionContext(_modelHandle!, modelParams)
          : await candidate.contextCreate(_modelHandle!, modelParams);
      _modelChatTemplate = modelParams.chatTemplate;
      _isReady = true;
      _loraLocations.addAll(loraLocations);
      LlamaLogger.instance.info(_modelLoadedMessage(modelName, redactedPath));
    } catch (e, stackTrace) {
      await _cleanupFailedLoadState();
      if (checkingLoadState) rethrow;
      LlamaLogger.instance.error(
        'Failed to load model $modelName from $redactedPath',
        _redactedErrorDetails(e, path),
        stackTrace,
      );
      if (e is LlamaUnsupportedException ||
          e is LlamaModelFormatException ||
          e is LlamaGpuMemoryFitException ||
          e is LlamaGpuDeviceLostException ||
          e is LlamaCppCudaRuntimeException) {
        rethrow;
      }
      if (e is UnsupportedError) {
        throw _unsupportedBackendOperation('Model loading', e);
      }
      throw LlamaModelException(
        'Failed to load model from $redactedPath',
        _redactedErrorDetails(e, path),
      );
    }
  }

  /// Loads a model from a structured [source].
  ///
  /// Local path sources are dispatched through [loadModel]. Remote URL targets
  /// use the native download/cache manager on file-backed backends, then load
  /// the cached local file. URL-capable web backends keep using
  /// [loadModelFromUrl] for unauthenticated prefer-cached requests, and load
  /// a local path as a URL relative to the document.
  ///
  /// Adapters in [ModelParams.loras] given as [LoraAdapterConfig.source]
  /// resolve after the model file, with their own
  /// [LoraAdapterConfig.download] or only the non-secret parts of [options];
  /// see [ModelParams.loras].
  ///
  /// [ModelParams.validate] runs before anything resolves or downloads and
  /// throws [LlamaArgumentException]. Throws [LlamaStateException] before
  /// anything resolves or downloads when a model is already loaded.
  ///
  /// On file-backed backends, [dispose] cancels model and LoRA downloads and
  /// makes this call throw [LlamaStateException] without waiting for a custom
  /// resolver or download manager that ignores cancellation. The resolver and
  /// download manager receive a copy of [options] with a cancel token linked
  /// to disposal and the caller's token; disposal never cancels the caller's
  /// token. URL-loading backends keep their runtime-owned fetch behavior.
  @Deprecated(
    'Use LlamaEngine.load or setModel with LlamaModel(source). This will be '
    'removed in 1.0.',
  )
  Future<void> loadModelSource(
    ModelSource source, {
    ModelParams modelParams = const ModelParams(),
    ModelLoadOptions options = ModelLoadOptions.defaults,
    ModelDownloadProgressCallback? onProgress,
  }) async {
    _throwIfDisposed();
    modelParams.validate();
    _ensureNotReady();
    if (!backend.supportsUrlLoading) {
      final callerToken = options.cancelToken;
      options = _withCancelToken(
        options,
        _LinkedCancelToken([
          () => isDisposed,
          if (callerToken != null) () => callerToken.isCancelled,
        ]),
      );
      final loraLocations = <String, String>{};
      Future<(String, ModelParams)> resolve() async {
        final target = await modelResolver.resolve(
          source,
          ModelResolveRequest(options: options, onProgress: onProgress),
        );
        _throwIfSourceLoadCancelled(options);
        final entry = await ensureModelTargetFile(
          modelDownloadManager,
          source,
          target,
          options: options,
          onProgress: onProgress,
        );
        _throwIfSourceLoadCancelled(options);
        final resolvedParams = await _resolveLoraSources(
          modelParams,
          options,
          loraLocations,
          model: entry.filePath,
          format: source.format,
        );
        _throwIfSourceLoadCancelled(options);
        return (entry.filePath, resolvedParams);
      }

      final (path, resolvedParams) = await _unlessDisposed(resolve());
      await _loadSourceFile(path, resolvedParams, source.format);
      if (_isReady) _loraLocations.addAll(loraLocations);
      return;
    }
    final target = await modelResolver.resolve(
      source,
      ModelResolveRequest(options: options, onProgress: onProgress),
    );
    _throwIfSourceLoadCancelled(options);
    final String url;
    switch (target) {
      case LocalModelFile(:final path):
        url = path;
      case RemoteModelUrl(url: final remote, :final useBrowserCache):
        if (!useBrowserCache) {
          throw LlamaUnsupportedException(
            'Remote model loading without browser/backend cache is not supported yet.',
          );
        }
        url = remote.toString();
    }
    rejectUnsupportedUrlBackendOptions(options);
    final urlProgress = onProgress == null
        ? null
        : (double progress) =>
              onProgress(ModelDownloadProgress.fraction(progress));
    final format = source.format;
    if (format == null) {
      return loadModelFromUrl(
        url,
        modelParams: modelParams,
        onProgress: urlProgress,
      );
    }
    return _loadModelFromUrlAs(url, modelParams, urlProgress, format);
  }

  /// Loads a model from a [url].
  ///
  /// This is typically used on the Web platform. Use [ModelParams] to
  /// configure loading options.
  ///
  /// The runtime fetches [url] itself, so its content cannot pick the
  /// runtime: the URL path's extension does, and a URL without a model
  /// extension loads as GGUF. For such a URL, load it with [setModel] and a
  /// [ModelSource.format].
  @Deprecated(
    'Use LlamaEngine.load or setModel with LlamaModel(ModelSource.parse(url)), '
    'or with ModelSource.path(url) for a relative or blob: URL. This will be '
    'removed in 1.0.',
  )
  Future<void> loadModelFromUrl(
    String url, {
    ModelParams modelParams = const ModelParams(),
    void Function(double progress)? onProgress,
  }) {
    return _loadModelFromUrlAs(url, modelParams, onProgress, null);
  }

  Future<void> _loadModelFromUrlAs(
    String url,
    ModelParams modelParams,
    void Function(double progress)? onProgress,
    ModelFormat? format,
  ) {
    return _observeModelLoad(
      url,
      modelParams,
      () => _withModelLifecycle('load a model from URL', () async {
        modelParams.validate();
        await _loadModelFromUrl(
          url,
          modelParams: modelParams,
          onProgress: onProgress,
          format: format,
        );
        _throwIfDisposedDuringLoad();
        await _captureObservedModel(url);
        _throwIfDisposedDuringLoad();
      }),
    );
  }

  // Calls the public loader when there is no format, so a subclass that
  // overrides loadModel keeps receiving source loads.
  Future<void> _loadSourceFile(
    String path,
    ModelParams modelParams,
    ModelFormat? format,
  ) {
    if (format == null) return loadModel(path, modelParams: modelParams);
    return _loadModelAs(path, modelParams, format);
  }

  Future<void> _observeModelLoad(
    String source,
    ModelParams modelParams,
    Future<void> Function() load,
  ) {
    if (observers.isEmpty) return load();
    return observeFuture(
      load,
      observers: observers,
      operation: LlamaModelLoadOperation(
        model: _modelNameForSource(source),
        modelParams: modelParams,
      ),
    );
  }

  /// Records the model name and runtime that observed operations report,
  /// when the engine has observers.
  Future<void> _captureObservedModel(String source) async {
    if (observers.isEmpty) return;
    final candidate = backend;
    _observedRuntime = candidate is BackendRuntimeIdentity
        ? (candidate as BackendRuntimeIdentity).runtime
        : null;
    String? name;
    try {
      name = (await _getCachedMetadata())['general.name']?.trim();
    } catch (error, stackTrace) {
      LlamaLogger.instance.warning(
        'Could not read the model name for observers.',
        error,
        stackTrace,
      );
    }
    _observedModel = name == null || name.isEmpty
        ? _modelNameForSource(source)
        : name;
  }

  static final RegExp _sourceScheme = RegExp(r'^([A-Za-z][A-Za-z0-9+.-]+):');
  static final RegExp _unsafeModelName = RegExp(
    r'[/\\?#@;&=]|%(?:2f|5c|3f|23|40|3b|26|3d)',
    caseSensitive: false,
  );

  String? _modelNameForSource(String source) => _sourceName(source).name;

  /// The last path segment of [source] as `name`, and the userinfo
  /// credentials of a URL [source] that a name must not repeat.
  ///
  /// `name` is null when the segment is empty, holds URL syntax that could
  /// carry more than a file name, as written or as a percent escape, contains
  /// a credential, or [source] is a `data:` or `blob:` URL. A URL's segment is
  /// percent-decoded, and null when that fails; a file name is literal.
  ///
  /// [source] is a URL when it has a scheme of two or more characters (so a
  /// Windows drive letter is not one), starts with `//`, or the backend loads
  /// URLs. Otherwise it is a file path split at `/` and `\`, so `?` and `#`
  /// in its directory names are literal.
  ({String? name, Set<String> credentials}) _sourceName(String source) {
    final scheme = _sourceScheme.firstMatch(source)?[1]?.toLowerCase();
    final isUrl =
        scheme != null || source.startsWith('//') || backend.supportsUrlLoading;
    var path = source.replaceAll('\\', '/');
    var credentials = const <String>{};
    if (isUrl) {
      if (scheme == 'data' || scheme == 'blob') {
        return (name: null, credentials: credentials);
      }
      path = path.split('#').first.split('?').first;
      if (scheme != null) path = path.substring(scheme.length + 1);
      if (const {'http', 'https', 'ws', 'wss', 'ftp'}.contains(scheme)) {
        // Browsers read `https:host/m` and `https:/host/m` as `https://host/m`.
        path = '//${path.replaceFirst(RegExp('^/*'), '')}';
      }
      if (path.startsWith('//')) {
        final pathStart = path.indexOf('/', 2);
        final authority = path.substring(2, pathStart < 0 ? null : pathStart);
        credentials = _userInfoCredentials(authority);
        if (pathStart < 0) return (name: null, credentials: credentials);
        path = path.substring(pathStart);
      }
    }
    final segment = path.split('/').last;
    String? name;
    if (segment.isNotEmpty && !segment.contains(_unsafeModelName)) {
      name = isUrl ? _percentDecodedOrNull(segment) : segment;
    }
    if (name != null && _repeatsCredential(name, credentials)) name = null;
    return (name: name, credentials: credentials);
  }

  /// The userinfo of [authority] and its password, as written and
  /// percent-decoded, matching the credentials that [redactUrlSecrets]
  /// removes.
  static Set<String> _userInfoCredentials(String authority) {
    final at = authority.lastIndexOf('@');
    if (at < 0) return const <String>{};
    final userInfo = authority.substring(0, at);
    final colon = userInfo.indexOf(':');
    return <String>{
      for (final secret in <String>[
        userInfo,
        if (colon >= 0) userInfo.substring(colon + 1),
      ])
        if (secret.isNotEmpty) ...<String>{
          secret,
          ?_percentDecodedOrNull(secret),
        },
    };
  }

  static bool _repeatsCredential(String text, Set<String> credentials) {
    final decoded = _percentDecodedOrNull(text);
    return credentials.any(
      (secret) => text.contains(secret) || (decoded?.contains(secret) ?? false),
    );
  }

  static String? _percentDecodedOrNull(String text) {
    try {
      return Uri.decodeComponent(text);
    } on ArgumentError {
      return null;
    } on FormatException {
      return null;
    }
  }

  Future<void> _loadModelFromUrl(
    String url, {
    ModelParams modelParams = const ModelParams(),
    void Function(double progress)? onProgress,
    ModelFormat? format,
    ModelDownloadCancelToken? cancelToken,
    WebModelSource? webSource,
    bool hasWebProjector = false,
  }) async {
    _ensureNotReady();
    final modelName = _displayNameForSource(url);
    final redactedUrl = _redactedSource(url);
    final origin = webSource == null ? 'URL $redactedUrl' : 'a browser file';
    LlamaLogger.instance.info(
      webSource == null
          ? 'Loading model from URL: $modelName'
          : 'Loading model from a browser file',
    );

    if (!backend.supportsUrlLoading) {
      throw LlamaUnsupportedException(
        'loadModelFromUrl requires a backend that supports URL loading.',
      );
    }
    final loraLocations = <String, String>{};
    modelParams = await _resolveLoraSources(
      modelParams,
      ModelLoadOptions.defaults,
      loraLocations,
      model: url,
      format: format,
    );

    final loader = webSource == null
        ? _cancellableUrlModelLoader(url, format)
        : null;
    final cancellation = loader == null && webSource == null
        ? null
        : ModelDownloadCancelToken();
    _urlModelLoadCancellation = cancellation;
    final unlisten = cancelToken == null || cancellation == null
        ? null
        : listenForModelDownloadCancellation(cancelToken, cancellation.cancel);

    void checkCancellation() {
      if (cancellation == null) return;
      _throwIfDisposedDuringLoad();
      if (cancellation.isCancelled || (cancelToken?.isCancelled ?? false)) {
        throw LlamaStateException('Model loading was cancelled.');
      }
    }

    try {
      await backend.setLogLevel(LlamaLogging.nativeLevel);
      checkCancellation();
      _completionModel = _modelNameForSource(url);
      _cachedModelMetadata = null;

      _modelHandle = webSource != null
          ? await _requireWebModelSourceBackend().modelLoadFromWebSource(
              webSource,
              modelParams,
              hasWebProjector: hasWebProjector,
              cancelToken: cancellation!,
              onProgress: onProgress,
            )
          : loader == null
          ? await _backendModelLoad(
              url,
              modelParams,
              format,
              fromUrl: true,
              onProgress: onProgress,
            )
          : await loader.modelLoadFromUrlWithCancellation(
              url,
              modelParams,
              cancelToken: cancellation!,
              format: format,
              onProgress: onProgress,
            );
      checkCancellation();
      _contextHandle = await backend.contextCreate(_modelHandle!, modelParams);
      checkCancellation();
      _modelChatTemplate = modelParams.chatTemplate;
      _isReady = true;
      _loraLocations.addAll(loraLocations);

      LlamaLogger.instance.info(
        webSource == null
            ? _modelLoadedMessage(modelName, redactedUrl)
            : 'Model loaded from a browser file',
      );
    } catch (e, stackTrace) {
      await _cleanupFailedLoadState();
      checkCancellation();
      if (webSource != null && e is LlamaException) rethrow;
      if (loader != null && e is LlamaStateException) rethrow;

      LlamaLogger.instance.error(
        'Failed to load model $modelName from $origin',
        _redactedErrorDetails(e, url),
        stackTrace,
      );
      if (e is LlamaUnsupportedException || e is LlamaGpuDeviceLostException) {
        rethrow;
      }
      if (e is UnsupportedError) {
        throw _unsupportedBackendOperation('Model URL loading', e);
      }
      throw LlamaModelException(
        'Failed to load model from ${webSource == null ? redactedUrl : origin}',
        _redactedErrorDetails(e, url),
      );
    } finally {
      unlisten?.call();
      _urlModelLoadCancellation = null;
    }
  }

  BackendUrlModelLoadCancellation? _cancellableUrlModelLoader(
    String url,
    ModelFormat? format,
  ) {
    final candidate = backend;
    if (candidate is BackendUrlModelLoadCancellation) {
      final loader = candidate as BackendUrlModelLoadCancellation;
      if (loader.supportsUrlModelLoadCancellation(url, format)) return loader;
    }
    return null;
  }

  Future<int> _backendModelLoad(
    String source,
    ModelParams modelParams,
    ModelFormat? format, {
    required bool fromUrl,
    void Function(double progress)? onProgress,
  }) {
    final candidate = backend;
    if (format != null) {
      if (candidate is BackendModelFormatRouting) {
        final router = candidate as BackendModelFormatRouting;
        return fromUrl
            ? router.modelLoadFromUrlAs(
                source,
                modelParams,
                format,
                onProgress: onProgress,
              )
            : router.modelLoadAs(source, modelParams, format);
      }
      _checkBackendLoads(format);
    }
    return fromUrl
        ? candidate.modelLoadFromUrl(
            source,
            modelParams,
            onProgress: onProgress,
          )
        : candidate.modelLoad(source, modelParams);
  }

  BackendWebModelSourceLoad _requireWebModelSourceBackend() {
    final candidate = backend;
    if (candidate is BackendWebModelSourceLoad &&
        candidate.supportsUrlLoading) {
      return candidate as BackendWebModelSourceLoad;
    }
    throw LlamaUnsupportedException(
      'Caller-held browser GGUF files require the llama.cpp Web backend '
      'with matching bridge assets v0.1.106+.',
    );
  }

  static void _requireSingleWebFile(WebModelSource source, String assetType) {
    if (source.files.length != 1) {
      throw LlamaArgumentException(
        'A caller-held $assetType takes exactly one GGUF file.',
        name: 'source',
      );
    }
  }

  /// Throws [LlamaUnsupportedException] when the backend neither routes by
  /// model format nor runs the runtime of [format].
  void _checkBackendLoads(ModelFormat format) {
    final candidate = backend;
    if (candidate is BackendModelFormatRouting) return;
    final runtime = candidate is BackendRuntimeIdentity
        ? (candidate as BackendRuntimeIdentity).runtime
        : null;
    if (runtime != format.runtime) {
      throw LlamaUnsupportedException(
        'This backend cannot load ModelFormat.${format.name}: '
        '${runtime == null ? 'it cannot choose a runtime by model format' : 'it runs only ${runtime.name}'}. '
        'Use LlamaBackend(), which picks the runtime per model.',
      );
    }
  }

  // Runs [action] after any in-flight multimodal lifecycle operation, so
  // create/free of the multimodal context never overlap.
  Future<T> _withMmLifecycle<T>(Future<T> Function() action) {
    final result = _mmLifecycle.then((_) => action());
    // Advance the chain on a swallowed copy so one failed operation doesn't
    // wedge subsequent ones; the real result/error still flows to the caller.
    _mmLifecycle = result.then((_) {}, onError: (_) {});
    return result;
  }

  /// Loads a multimodal projector model for vision/audio support.
  ///
  /// A model must already be loaded. Calling this before the model is ready
  /// throws a [LlamaContextException].
  ///
  /// On the native llama.cpp backend, throws [LlamaModelException] when
  /// [mmProjPath] is not an existing file or the runtime rejects the projector
  /// for the loaded model, and [LlamaUnsupportedException] when the
  /// runtime cannot run an mtmd function this package calls or the requested
  /// budget is unsupported. See [loadMultimodalProjectorSource] for the
  /// requirements on [imageMinTokens] and [imageMaxTokens]. A backend error
  /// that is not a [LlamaException] becomes a [LlamaModelException] without
  /// the URL secrets of [mmProjPath].
  /// Throws [LlamaStateException] if the model is unloaded, replaced or
  /// the engine disposed while the projector loads.
  @Deprecated(
    'Use LlamaModel(source, projector: ModelSource.path(path)) with '
    'LlamaEngine.load or setModel, or loadMultimodalProjectorSource to change '
    'the projector of a loaded model. This will be removed in 1.0.',
  )
  Future<void> loadMultimodalProjector(
    String mmProjPath, {
    int? imageMinTokens,
    int? imageMaxTokens,
  }) {
    return _withMmLifecycle(() {
      validateProjectorImageTokenBudget(imageMinTokens, imageMaxTokens);
      return _loadMultimodalProjectorLocked(
        mmProjPath,
        imageMinTokens: imageMinTokens,
        imageMaxTokens: imageMaxTokens,
      );
    });
  }

  /// Loads a multimodal projector from a structured [source], replacing the
  /// one the loaded model has.
  ///
  /// To load a model with its projector, pass both to [LlamaEngine.load] or
  /// [setModel] as `LlamaModel(source, projector: projector)`. A model must
  /// already be loaded here; before that this throws
  /// [LlamaContextException].
  ///
  /// Source resolution, package-managed download/cache work, and the backend
  /// projector load are serialized with projector unloads and with other
  /// projector loads, which apply in call order.
  ///
  /// [modelResolver] resolves [source]. On file-backed backends
  /// [modelDownloadManager] checks a local file, or downloads a remote one
  /// with [download] into the model cache, reporting to [onProgress].
  /// [download]'s cancel token stops the download, and so do [unloadModel],
  /// [setModel] replacing the model, and [dispose]: the download manager
  /// gets a copy of [download] whose cancel token they also cancel. On
  /// URL-loading backends the backend fetches [source] itself: a local path
  /// is a URL relative to the document, or a `blob:` URL, and
  /// package-managed auth, headers, checksum verification, cache policy
  /// changes, cache directories, cancellation, retry/resume settings, and
  /// progress reporting are not available because the backend/browser owns
  /// the network and cache behavior.
  ///
  /// [options] is the deprecated name of [download]; setting both throws
  /// [LlamaArgumentException].
  ///
  /// [imageMinTokens] and [imageMaxTokens] guide resizing for supported GGUF
  /// vision projectors. A null bound keeps the projector default. Each
  /// supplied bound must be in 1..2147483647, and a supplied minimum must not
  /// exceed a supplied maximum. Invalid bounds throw [LlamaArgumentException].
  /// These bounds do not cap the total tokens in an encoded image chunk.
  /// Web, LiteRT-LM and custom backends without budget support refuse before
  /// download. Native llama.cpp checks for llamadart-native v1.1.1-4 or later
  /// at projector creation, which may follow download. An older native
  /// runtime or projector that does not apply the requested budget throws
  /// [LlamaUnsupportedException].
  ///
  /// Throws [LlamaUnsupportedException] when the active backend cannot load
  /// multimodal projectors, when the resolver returns a remote target that
  /// disallows browser/backend caching, or when URL-backend loading is
  /// requested with options that require the package-managed download/cache
  /// manager; and [LlamaStateException] when the model is unloaded or the
  /// engine disposed before the projector loads.
  Future<void> loadMultimodalProjectorSource(
    ModelSource source, {
    ModelLoadOptions? download,
    @Deprecated('Use download. This will be removed in 1.0.')
    ModelLoadOptions? options,
    ModelDownloadProgressCallback? onProgress,
    int? imageMinTokens,
    int? imageMaxTokens,
  }) {
    if (download != null && options != null) {
      throw LlamaArgumentException(
        'loadMultimodalProjectorSource takes download or the deprecated '
        'options, not both. Pass download.',
        name: 'options',
      );
    }
    final requested = download ?? options ?? ModelLoadOptions.defaults;
    return _withMmLifecycle(() async {
      validateProjectorImageTokenBudget(imageMinTokens, imageMaxTokens);
      _ensureReady(requireContext: false);
      _rejectLiteRtLmProjector();
      _requireMultimodalBackend();
      if (imageMinTokens != null || imageMaxTokens != null) {
        _requireMultimodalImageTokenBudgetBackend();
      }
      final epoch = _modelEpoch;
      if (source is WebModelSource) {
        rejectUnsupportedUrlBackendOptions(
          requested,
          assetType: 'caller-held multimodal projector',
        );
        return _loadMultimodalProjectorLocked(
          source.displayName,
          imageMinTokens: imageMinTokens,
          imageMaxTokens: imageMaxTokens,
          webSource: source,
        );
      }
      bool abandoned() => isDisposed || _modelEpoch != epoch;
      var resolveOptions = requested;
      if (!backend.supportsUrlLoading) {
        final callerToken = requested.cancelToken;
        resolveOptions = _withCancelToken(
          requested,
          _LinkedCancelToken([
            abandoned,
            if (callerToken != null) () => callerToken.isCancelled,
          ]),
        );
      }
      final String location;
      try {
        location = await _unlessDisposed(
          _resolveAuxiliarySource(
            source,
            options: resolveOptions,
            onProgress: onProgress,
            assetType: 'multimodal projector',
          ),
        );
      } on Object {
        if (abandoned()) throw _projectorModelChanged();
        rethrow;
      }
      if (abandoned()) throw _projectorModelChanged();
      return _loadMultimodalProjectorLocked(
        location,
        imageMinTokens: imageMinTokens,
        imageMaxTokens: imageMaxTokens,
      );
    });
  }

  LlamaStateException _projectorModelChanged() => LlamaStateException(
    isDisposed
        ? _disposedDuringLoadMessage
        : 'The model was unloaded while its multimodal projector loaded, so '
              'the projector was not loaded.',
  );

  /// The local file, or on a URL-loading backend the URL or document-relative
  /// path, that the backend loads for the auxiliary file [source] of
  /// [assetType], resolved as [loadMultimodalProjectorSource] describes.
  Future<String> _resolveAuxiliarySource(
    ModelSource source, {
    required ModelLoadOptions options,
    ModelDownloadProgressCallback? onProgress,
    required String assetType,
  }) async {
    if (source is WebModelSource) {
      throw LlamaUnsupportedException(
        'Caller-held browser files cannot be used as a $assetType.',
      );
    }
    final target = await modelResolver.resolve(
      source,
      ModelResolveRequest(options: options, onProgress: onProgress),
    );

    if (!backend.supportsUrlLoading) {
      try {
        final entry = await ensureModelTargetFile(
          modelDownloadManager,
          source,
          target,
          options: options,
          onProgress: onProgress,
          assetType: assetType,
        );
        return entry.filePath;
      } on UncacheableLocalModelFileException catch (file) {
        return file.filePath;
      }
    }
    switch (target) {
      case LocalModelFile(:final path):
        rejectUnsupportedUrlBackendOptions(options, assetType: assetType);
        return path;
      case RemoteModelUrl(:final url, :final useBrowserCache):
        if (!useBrowserCache) {
          throw LlamaUnsupportedException(
            'Remote $assetType loading without browser/backend cache is not supported yet.',
          );
        }
        rejectUnsupportedUrlBackendOptions(options, assetType: assetType);
        return url.toString();
    }
  }

  static const String _liteRtLmProjectorUnsupportedReason =
      'A LiteRT-LM model takes no multimodal projector: a .litertlm bundle '
      'carries its own media encoders. Leave LlamaModel.projector unset.';

  void _rejectLiteRtLmProjector() {
    if (runtime != LlamaRuntime.liteRtLm) return;
    throw LlamaUnsupportedException(_liteRtLmProjectorUnsupportedReason);
  }

  Future<void> _loadMultimodalProjectorLocked(
    String mmProjPath, {
    int? imageMinTokens,
    int? imageMaxTokens,
    WebModelSource? webSource,
  }) async {
    final mmProjName = _displayNameForSource(mmProjPath);
    LlamaLogger.instance.info('Loading multimodal projector: $mmProjName');
    _ensureReady(requireContext: false);
    _rejectLiteRtLmProjector();
    final epoch = _modelEpoch;
    final webLoader = webSource == null
        ? null
        : _requireWebModelSourceBackend();
    final budget = imageMinTokens != null || imageMaxTokens != null
        ? _requireMultimodalImageTokenBudgetBackend()
        : null;
    try {
      if (webSource != null) {
        _requireSingleWebFile(webSource, 'multimodal projector');
        await webLoader!.checkWebProjectorSource(webSource);
        if (!_isLoadedAt(epoch)) throw _projectorModelChanged();
      }
      if (_mmContextHandle != null) {
        await _unloadMultimodalProjectorLocked();
      }
      if (!_isLoadedAt(epoch)) throw _projectorModelChanged();
      _mmContextHandle = webSource != null
          ? await webLoader!.multimodalContextCreateFromWebSource(
              _modelHandle!,
              webSource,
            )
          : budget == null
          ? await _requireMultimodalBackend().multimodalContextCreate(
              _modelHandle!,
              mmProjPath,
            )
          : await budget.multimodalContextCreateWithImageTokenBudget(
              _modelHandle!,
              mmProjPath,
              imageMinTokens: imageMinTokens,
              imageMaxTokens: imageMaxTokens,
            );
      _mmProjector = LoadedMultimodalProjector._(mmProjPath);
      if (!_isLoadedAt(epoch)) throw _projectorModelChanged();
      LlamaLogger.instance.info(
        'Multimodal projector $mmProjName loaded successfully',
      );
    } catch (e, stackTrace) {
      LlamaLogger.instance.error(
        'Failed to load multimodal projector $mmProjName',
        _redactedErrorDetails(e, mmProjPath),
        stackTrace,
      );
      if (e is LlamaException) {
        rethrow;
      }
      if (e is UnsupportedError) {
        throw _unsupportedBackendOperation('Multimodal projectors', e);
      }
      throw LlamaModelException(
        'Failed to load multimodal projector $mmProjName',
        _redactedErrorDetails(e, mmProjPath),
      );
    }
  }

  /// Unloads the active multimodal projector while keeping the model loaded.
  Future<void> unloadMultimodalProjector() {
    return _withMmLifecycle(_unloadMultimodalProjectorLocked);
  }

  Future<void> _unloadMultimodalProjectorLocked() async {
    final mmContextHandle = _mmContextHandle;
    if (mmContextHandle == null) {
      return;
    }

    if (_activeVideoTurns != 0) cancelGeneration();
    LlamaLogger.instance.info('Unloading multimodal projector');
    // Free the native context before clearing the handle so a concurrent
    // reader never observes a null handle while teardown is still in flight.
    // Serialization via _withMmLifecycle prevents a double free.
    await (backend as BackendMultimodalSupport).multimodalContextFree(
      mmContextHandle,
    );
    if (_mmContextHandle == mmContextHandle) {
      _mmContextHandle = null;
      _mmProjector = null;
    }
  }

  /// Whether [dispose] has been called.
  @override
  bool get isDisposed => _disposal != null;

  /// Waits for a model load or unload in progress, unloads the model, which
  /// cancels running generations, and disposes [backend].
  ///
  /// Immediately marks the engine as disposed, before teardown callbacks run.
  /// Idempotent: every call, including a synchronous reentrant call, returns
  /// the same future, even if teardown fails. A failed disposal is not retried.
  /// Terminal: afterwards,
  /// loads, requests and the backend queries [getBackendName],
  /// [getAvailableBackends], [isGpuSupported], [getVramInfo],
  /// [listGpuDevices] and [getResolvedGpuLayers] throw
  /// [LlamaStateException]; [capabilities] reports the engine as disposed;
  /// model queries such as [getMetadata] and [getContextSize] return their
  /// no-model values; and [unloadModel] and [cancelGeneration] do nothing. A
  /// load running when this is called throws [LlamaStateException], and a
  /// model it loaded is unloaded. Cancels package-managed downloads for
  /// [setModel], [loadModelSource] and [loadMultimodalProjectorSource] and
  /// abandons their resolution, even when a custom resolver or manager ignores
  /// cancellation. Cancels active streamed Web GGUF transfers and waits for
  /// the bridge to clean up.
  @override
  Future<void> dispose() {
    final existing = _disposal;
    if (existing != null) return existing;

    // Publish terminal state and the shared future before synchronous logging,
    // cancellation or backend hooks can reenter disposal.
    final disposal = Completer<void>();
    _disposal = disposal.future;
    disposal.complete(_dispose());
    return disposal.future;
  }

  Future<void> _dispose() async {
    _urlModelLoadCancellation?.cancel();
    for (final abandon in _abandonResolutions.toList()) {
      abandon();
    }
    unregisterLoggingBackend(backend);
    final activeLifecycle = _modelLifecycleOperation;
    if (activeLifecycle != null) {
      try {
        await activeLifecycle;
      } catch (_) {
        // Disposal still needs to release backend resources after a failed
        // lifecycle operation.
      }
    }

    Object? unloadError;
    StackTrace? unloadStackTrace;
    try {
      await _withModelLifecycle(
        'unload the current model',
        _unloadModel,
        whileDisposing: true,
      );
    } catch (error, stackTrace) {
      unloadError = error;
      unloadStackTrace = stackTrace;
    }

    try {
      await backend.dispose();
    } catch (error, stackTrace) {
      if (unloadError == null) {
        unloadError = error;
        unloadStackTrace = stackTrace;
      }
    }

    if (unloadError != null) {
      Error.throwWithStackTrace(unloadError, unloadStackTrace!);
    }
  }

  /// Unloads the currently loaded model and frees its resources.
  ///
  /// Cancels running generations, including chat-session requests and tool
  /// loops, with the same history behavior as [cancelGeneration].
  ///
  /// Does nothing after [dispose].
  Future<void> unloadModel() {
    if (isDisposed) return Future<void>.value();
    return _withModelLifecycle('unload the current model', _unloadModel);
  }

  Future<void> _unloadModel() async {
    if (!isReady && _modelHandle == null && _mmContextHandle == null) return;
    LlamaLogger.instance.info('Unloading model...');
    _isReady = false;
    _decisionHeadHandles.clear();
    _decisionHeadEpoch++;
    _loraLocations.clear();
    _draftLocations.clear();
    _generationCancellation.cancel();
    backend.cancelGeneration();
    SpeechEngineLease.cancelActiveTask(this);
    if (_contextHandle != null) {
      await backend.contextFree(_contextHandle!);
      _contextHandle = null;
    }
    _stalePerformanceContext = null;
    _staleNpuPlacementContext = null;
    // Always queue the projector unload (even when no handle is set yet): a
    // projector load may be in flight and not have assigned _mmContextHandle.
    // Routing through the serialized lifecycle makes this wait behind that load
    // and free the projector before the model handle is released.
    await unloadMultimodalProjector();
    if (_modelHandle != null) {
      await backend.modelFree(_modelHandle!);
      _modelHandle = null;
    }
    _completionModel = null;
    _cachedModelMetadata = null;
    _modelChatTemplate = null;
    _observedModel = null;
    _observedRuntime = null;
    _isReady = false;
    LlamaLogger.instance.info('Model unloaded.');
  }

  // ============================================================
  // CHAT COMPLETIONS (Primary API)
  // ============================================================

  /// Creates a chat completion from a list of [messages].
  ///
  /// This is the primary stateless API (like OpenAI's Chat Completions).
  /// You must pass the full conversation history with each call.
  ///
  /// Pass [tools] to enable function calling. Use [toolChoice] to control
  /// whether the model should use tools:
  /// - [ToolChoice.none]: Model won't call any tool
  /// - [ToolChoice.auto]: Model can choose (default when tools present)
  /// - [ToolChoice.required]: Model must call at least one tool
  ///
  /// Image/audio parts in a tool-role message, or alongside
  /// [LlamaToolResultContent] under any role, throw
  /// [LlamaUnsupportedException] before template rendering or generation.
  /// Put a tool's media in [LlamaToolResultContent.content] instead, for the
  /// types [LlamaEngineCapabilities.toolResultMedia] reports; other
  /// tool-result content throws as that field describes.
  ///
  /// Set [parallelToolCalls] to allow multiple tool calls in one response for
  /// templates that support it.
  ///
  /// Use [chatTemplateKwargs] to inject additional template globals (equivalent
  /// to llama.cpp `chat_template_kwargs`). TranslateGemma templates read their
  /// language codes from it, as llama.cpp does:
  /// `chatTemplateKwargs: {'source_lang_code': 'en', 'target_lang_code': 'ko'}`.
  /// The deprecated [sourceLangCode] and [targetLangCode] set those keys,
  /// replacing any in [chatTemplateKwargs].
  /// A boolean `enable_thinking` in [chatTemplateKwargs], or failing that a
  /// boolean `thinking`, overrides [enableThinking] for rendering, parsing and
  /// streaming, as in llama-server; other values leave [enableThinking].
  /// A template's own thinking setting in [chatTemplateKwargs], such as the
  /// `reasoning_effort` of Hy3 and Cohere2 MoE or the `thinking_mode` of
  /// MiniMax M3, replaces the value llamadart derives from [enableThinking],
  /// as in llama-server, while `enableThinking: false` still ends a thought
  /// the prompt leaves open.
  /// Use [templateNow] to set deterministic template time context.
  ///
  /// Pass [responseFormat] to request strict structured output through
  /// grammar-constrained decoding on compatible backends. Supported shapes are:
  /// - `{'type': 'json_object'}`
  /// - `{'type': 'json_schema', 'json_schema': {'schema': <JSON schema>}}`,
  ///   optionally with `name`, `description` and `strict` beside `schema`
  /// - `{'type': 'text'}`, which requests unconstrained text
  /// Any other type or key throws [LlamaUnsupportedException] before
  /// generation on every backend. Raw schemas get the same validation as
  /// [LlamaStructuredOutput] before generation: supported assertions such as
  /// `pattern`, the documented `format` values and integer bounds are
  /// enforced, and an annotation-only property accepts any JSON value. An
  /// unsupported keyword such as `multipleOf`, an unresolved or external
  /// `$ref`, or nesting deeper than 128 containers throws
  /// [LlamaUnsupportedException] naming the schema path; a cycle or another
  /// non-JSON value throws [LlamaArgumentException]. On grammar-capable
  /// backends, a tool or schema grammar that llama.cpp would refuse to load
  /// throws [LlamaUnsupportedException] before generation.
  /// Use [LlamaStructuredOutput.responseFormat] or [createStructuredJson] for a
  /// typed helper that also validates and decodes the final JSON output.
  ///
  /// Native LiteRT-LM also accepts `json_object` and object schemas with scalar
  /// properties, `required`, scalar `enum`/`const` and boolean
  /// `additionalProperties` on macOS arm64 CPU with the canonical Qwen3 text
  /// template and an admitted native provider. Pass `enableThinking: false`;
  /// tools, media, custom templates, speculation, caller stops and broader
  /// schemas are rejected. Its GBNF grammar support remains false.
  /// LiteRT-LM Web and other unsupported combinations throw
  /// [LlamaUnsupportedException] before generation. Schema enforcement is
  /// separate from best-effort tool-call parsing.
  ///
  /// On native llama.cpp, image or audio input that the loaded multimodal
  /// projector has no encoder for throws [LlamaUnsupportedException]. A
  /// template that fails to render, by raising or through invalid syntax,
  /// throws [LlamaInferenceException] with the template's message.
  /// If a native llama.cpp decode fails during generation, the stream delivers
  /// available deltas and then reports [LlamaInferenceException] with the
  /// decode status, or [LlamaGpuDeviceLostException] for detected device loss.
  /// An errored completion has no final chunk.
  ///
  /// Example:
  /// ```dart
  /// final messages = [
  ///   LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'Hello!'),
  /// ];
  /// await for (final chunk in engine.create(messages)) {
  ///   stdout.write(chunk.text);
  /// }
  ///
  /// await engine.create(messages, responseFormat: const {
  ///   'type': 'json_schema',
  ///   'json_schema': {
  ///     'schema': {
  ///       'type': 'object',
  ///       'properties': {
  ///         'ok': {'type': 'boolean'},
  ///       },
  ///       'required': ['ok'],
  ///     },
  ///   },
  /// }).drain();
  /// ```
  ///
  /// Read each chunk with `chunk.text`, `chunk.thinking`, `chunk.toolCalls`
  /// and `chunk.finishReason`, or the whole stream with `text()`,
  /// `textDeltas()` or `collect()`; [complete] is `create(...).collect()`.
  ///
  /// The final chunk's `finishReason` is `tool_calls` when it carries tool
  /// calls. Otherwise it is `length` when the native llama.cpp backend stopped
  /// at [GenerationParams.maxTokens] or a full context before the model ended
  /// its output, and `stop` in every other case, including backends that do
  /// not report a token limit.
  ///
  /// The final chunk's `usage` holds the request's token counts and timings
  /// on native llama.cpp, native LiteRT-LM with usage ABI 1 (`v0.20.1`),
  /// and WebGPU with bridge assets `v0.1.54+`. It is null when the backend
  /// reports no usage, including a request cancelled before it reached the backend.
  Stream<LlamaCompletionChunk> create(
    List<LlamaChatMessage> messages, {
    GenerationParams? params,
    List<ToolDefinition>? tools,
    ToolChoice? toolChoice,
    bool parallelToolCalls = false,
    bool enableThinking = true,
    Map<String, dynamic>? responseFormat,
    @Deprecated("Use chatTemplateKwargs: {'source_lang_code': ...} instead.")
    String? sourceLangCode,
    @Deprecated("Use chatTemplateKwargs: {'target_lang_code': ...} instead.")
    String? targetLangCode,
    Map<String, dynamic>? chatTemplateKwargs,
    DateTime? templateNow,
  }) {
    final zone = Zone.current;
    final templateKwargs = chatTemplateKwargsWithLanguageCodes(
      chatTemplateKwargs,
      sourceLangCode: sourceLangCode,
      targetLangCode: targetLangCode,
    );
    enableThinking = effectiveEnableThinking(enableThinking, templateKwargs);
    final operation = observers.isEmpty
        ? null
        : LlamaChatOperation(
            model: _observedModel,
            runtime: _observedRuntime,
            messages: messages,
            params: params ?? const GenerationParams(),
            tools: tools,
            toolChoice: toolChoice,
            responseFormat: responseFormat,
          );
    late final Stream<LlamaCompletionChunk> generation;
    generation = _generationCancellation.request((request) {
      Stream<LlamaCompletionChunk> chunks() async* {
        _ensureReady();
        final requestContext = _contextHandle!;
        final requestEpoch = _modelEpoch;
        var enteredGenerator = false;
        LiteRtLmNpuPlacementReport? npuPlacement;
        void recordPlacement(LiteRtLmNpuPlacementReport placement) =>
            npuPlacement = placement;

        try {
          // Before the JSON Schema admission and metadata requests below.
          rejectDeferredToolsOnRuntime(runtime, tools, messages);
          _validateBackendChatMessages(messages);
          _rejectUnsupportedToolMedia(messages);
          await _rejectUnsupportedVideoInput(
            messages.expand((message) => message.parts),
          );

          // Keep tools available to template routing even with toolChoice.none,
          // matching llama.cpp behavior.
          final effectiveTools = tools;
          final effectiveToolChoice = toolChoice ?? ToolChoice.auto;

          if (responseFormatSchema(responseFormat) != null &&
              !ChatCompletionRequestPlanner.supportsGrammarConstraints(
                backend,
              ) &&
              backend is BackendJsonSchemaChatGeneration) {
            validateJsonSchemaChatRequest(
              messages,
              params ?? const GenerationParams(),
              hasTools: effectiveTools?.isNotEmpty ?? false,
              requiredTools: effectiveToolChoice == ToolChoice.required,
              parallelToolCalls: parallelToolCalls,
              // A thinking-capable backend decides per model after admission.
              enableThinking:
                  enableThinking &&
                  backend is! BackendJsonSchemaThinkingChatGeneration,
            );
          }
          if (responseFormatSchema(responseFormat) != null &&
              !ChatCompletionRequestPlanner.supportsGrammarConstraints(
                backend,
              ) &&
              backend is BackendJsonSchemaChatGeneration) {
            await ChatCompletionRequestPlanner.prepareResponseFormat(
              backend,
              responseFormat,
            );
            if (request.isCancelled()) return;
          }

          // Apply chat template with tools - returns grammar for constraining
          final chatMediaMarker = _chatPromptMediaMarkerFor(messages);
          final result = await _renderChatTemplate(
            messages,
            tools: effectiveTools,
            toolChoice: effectiveToolChoice,
            parallelToolCalls: parallelToolCalls,
            enableThinking: enableThinking,
            responseFormat: responseFormat,
            chatTemplateKwargs: templateKwargs,
            templateNow: templateNow,
            includeTokenCount: false,
            keepChatMarker: chatMediaMarker != null,
          );
          // Rendering awaits metadata. Revalidate mutable tool-result content
          // before extracting the media that will reach the backend.
          if (toolResultMediaIn(messages).isNotEmpty) {
            _validateBackendChatMessages(messages);
          }
          var nativeRequiredToolConstraint = false;
          if (!ChatCompletionRequestPlanner.supportsGrammarConstraints(
                backend,
              ) &&
              effectiveToolChoice == ToolChoice.required &&
              effectiveTools != null &&
              effectiveTools.isNotEmpty &&
              !parallelToolCalls &&
              messages.lastOrNull?.role != LlamaChatRole.system &&
              responseFormatSchema(responseFormat) == null &&
              !effectiveTools.any(toolUsesJsonSchema) &&
              backend is BackendNativeToolConstraintGeneration) {
            if (request.isCancelled()) return;
            try {
              nativeRequiredToolConstraint =
                  await probeNativeToolCallConstraints(
                    backend as BackendNativeToolConstraintGeneration,
                    tools: effectiveTools,
                    toolChoice: effectiveToolChoice,
                    turn: (
                      messages: messages,
                      params: params ?? const GenerationParams(),
                      isCancelled: request.isCancelled,
                      onSubscriptionCancel: request.onSubscriptionCancel,
                    ),
                  );
            } on NativeToolConstraintProbeCancelled {
              request.cancelFromBackend();
              return;
            } catch (error, stackTrace) {
              Error.throwWithStackTrace(
                _generationFailure('Native chat generation', error),
                stackTrace,
              );
            }
            if (request.isCancelled()) return;
          }
          final plan = ChatCompletionRequestPlanner.build(
            backend: backend,
            templateResult: result,
            messages: messages,
            params: params,
            tools: effectiveTools,
            toolChoice: effectiveToolChoice,
            parallelToolCalls: parallelToolCalls,
            enableThinking: enableThinking,
            nativeRequiredToolConstraint: nativeRequiredToolConstraint,
            responseFormat: responseFormat,
          );
          if (!enableThinking &&
              const bool.fromEnvironment('dart.library.js_interop') &&
              runtime == LlamaRuntime.liteRtLm &&
              !plan.usesNativeChatGeneration) {
            throw LlamaUnsupportedException(
              'LiteRT-LM Web cannot apply enableThinking: false on the '
              'legacy chat path. Use LlamaBackend.withTextHistory() or '
              'LiteRtLmBackend.withTextHistory() with @litert-lm/core@0.21.0 '
              'or later.',
            );
          }
          if (plan.usesNativeChatGeneration &&
              carriesToolResultContent(messages)) {
            throw LlamaUnsupportedException(
              'LlamaToolResultContent.content is unsupported by backends that '
              'take chat messages natively, such as LiteRT-LM. Return a text or '
              'JSON result without content.',
            );
          }

          // Generate raw tokens with grammar constraint. Backends that can consume
          // structured chat natively may receive the original messages/tools, while
          // all other backends keep the rendered prompt path.
          BackendGenerationLimit? generationLimit;
          void recordLimit(BackendGenerationLimit limit) =>
              generationLimit = limit;
          LlamaGenerationUsage? generationUsage;
          void recordUsage(LlamaGenerationUsage usage) =>
              generationUsage = usage;
          List<LlamaCompletionChunkToolCall>? runtimeToolCalls;
          final logprobs = plan.generationParams.topLogprobs == null
              ? null
              : TokenLogprobCollector();

          void markGeneratorEntered() => enteredGenerator = true;
          final tokenStream = plan.usesNativeChatGeneration
              ? _generateNativeChat(
                  plan.jsonSchemaBackend ?? plan.nativeChatBackend!,
                  jsonSchema: plan.jsonSchema,
                  messages,
                  params: plan.generationParams,
                  tools: effectiveTools,
                  toolChoice: effectiveToolChoice,
                  parallelToolCalls: parallelToolCalls,
                  enableThinking: enableThinking,
                  chatTemplateKwargs: templateKwargs,
                  templateNow: templateNow,
                  onLimit: recordLimit,
                  onUsage: recordUsage,
                  onNpuPlacement: recordPlacement,
                  onToolCalls: (calls) => runtimeToolCalls = calls,
                  request: request,
                  onEnter: markGeneratorEntered,
                )
              : _generate(
                  result.prompt,
                  params: plan.generationParams,
                  parts: plan.mediaParts,
                  chatMediaMarker: chatMediaMarker,
                  excludePromptFromPenalties: plan.excludesPromptFromPenalties,
                  includePromptInPenalties: plan.includesPromptInPenalties,
                  onLimit: recordLimit,
                  onUsage: recordUsage,
                  onNpuPlacement: recordPlacement,
                  logprobs: logprobs,
                  request: request,
                  onEnter: markGeneratorEntered,
                );

          final completionId = DateTime.now().millisecondsSinceEpoch.toString();
          yield* ChatCompletionStreamParser.parse(
            tokenStream: tokenStream,
            templateResult: plan.templateResult,
            parseToolCallsEnabled: plan.parseToolCallsEnabled,
            enableThinking: enableThinking,
            modelName: _completionModel ?? 'llama_model',
            completionId: completionId,
            tools: effectiveTools,
            stoppedAtLimit: () => generationLimit != null,
            cancelled: request.isCancelled,
            usage: () => generationUsage,
            runtimeToolCalls: () => runtimeToolCalls,
          ).map((parsed) {
            final chunk = logprobs == null
                ? parsed
                : _withTokenLogprobs(parsed, logprobs.drain());
            final limit = generationLimit;
            if (limit != null &&
                chunk.choices.isNotEmpty &&
                chunk.choices.first.finishReason == 'length') {
              _completionGenerationLimits[chunk] = limit;
            }
            return chunk;
          });
        } finally {
          if (npuPlacement case final placement?) {
            recordGenerationLiteRtLmNpuPlacement(generation, placement);
          }
          if (!enteredGenerator) {
            _endContextRequest(
              requestContext,
              requestEpoch,
              reachedBackend: false,
            );
          }
        }
      }

      if (operation == null) return chunks();
      String? finishReason;
      LlamaGenerationUsage? usage;
      LlamaOperationResult? finalResult;
      return observeStream(
        chunks(),
        observers: observers,
        zone: zone,
        operation: operation,
        onItem: (observation, chunk) {
          observation.chunk(chunk);
          finishReason =
              chunk.choices.firstOrNull?.finishReason ?? finishReason;
          usage = chunk.usage ?? usage;
          if (finishReason != null) {
            finalResult = _generationResult(request, finishReason, usage);
          }
        },
        result: () => _generationResult(request, finishReason, usage),
        cancelResult: () =>
            finalResult ?? LlamaOperationResult(cancelled: true, usage: usage),
      );
    });
    return generation;
  }

  /// Starts an eager chat task with independently observable events and outcome.
  ///
  /// The task borrows this engine. Cancelling its events listener only stops
  /// observation; call `task.cancel()` and await `task.done` for cancellation
  /// cleanup. Unlike [create], generation starts without an event listener.
  /// Failures are reported by the task, including preflight failures.
  ChatGenerationTask createTask(
    List<LlamaChatMessage> messages, {
    GenerationParams? params,
    List<ToolDefinition>? tools,
    ToolChoice? toolChoice,
    bool parallelToolCalls = false,
    bool enableThinking = true,
    Map<String, dynamic>? responseFormat,
    Map<String, dynamic>? chatTemplateKwargs,
    DateTime? templateNow,
  }) {
    late GenerationRequest taskRequest;
    final snapshot = List<LlamaChatMessage>.unmodifiable(messages);
    final toolSnapshot = tools == null
        ? null
        : List<ToolDefinition>.unmodifiable(tools);
    final source = _generationCancellation.request((request) {
      taskRequest = request;
      return _generationCancellation.inherit(
        request,
        () => create(
          snapshot,
          params: params,
          tools: toolSnapshot,
          toolChoice: toolChoice,
          parallelToolCalls: parallelToolCalls,
          enableThinking: enableThinking,
          responseFormat: responseFormat,
          chatTemplateKwargs: chatTemplateKwargs,
          templateNow: templateNow,
        ),
      );
    });
    return startChatGenerationTask(source, taskRequest.isCancelled);
  }

  /// Generates strict structured JSON and decodes the final output.
  ///
  /// This helper applies `output.responseFormat` to [create], collects streamed
  /// content deltas, validates the completed JSON value, and returns the typed
  /// value produced by [output]'s decoder. Use [create] directly when you need
  /// to render tokens live; the returned stream can still be finalized with
  /// `await stream.parseStructuredJson(output)`.
  ///
  /// The deprecated [sourceLangCode] and [targetLangCode] behave as in
  /// [create]; pass the codes in [chatTemplateKwargs] instead.
  Future<T> createStructuredJson<T>(
    List<LlamaChatMessage> messages, {
    required LlamaStructuredOutput<T> output,
    GenerationParams? params,
    List<ToolDefinition>? tools,
    ToolChoice? toolChoice,
    bool parallelToolCalls = false,
    bool enableThinking = true,
    @Deprecated("Use chatTemplateKwargs: {'source_lang_code': ...} instead.")
    String? sourceLangCode,
    @Deprecated("Use chatTemplateKwargs: {'target_lang_code': ...} instead.")
    String? targetLangCode,
    Map<String, dynamic>? chatTemplateKwargs,
    DateTime? templateNow,
  }) {
    return create(
      messages,
      params: params,
      tools: tools,
      toolChoice: toolChoice,
      parallelToolCalls: parallelToolCalls,
      enableThinking: enableThinking,
      responseFormat: output.responseFormat,
      chatTemplateKwargs: chatTemplateKwargsWithLanguageCodes(
        chatTemplateKwargs,
        sourceLangCode: sourceLangCode,
        targetLangCode: targetLangCode,
      ),
      templateNow: templateNow,
    ).parseStructuredJson(output);
  }

  /// Formats a list of [messages] into a prompt string using the model's template.
  ///
  /// This is useful for preparing messages before calling [generate] directly,
  /// or for inspecting the formatted prompt for debugging purposes.
  ///
  /// The template is the model's own unless the model was loaded with a
  /// non-empty [ModelParams.chatTemplate]; [create] renders with the same
  /// template. Pass [customTemplate] to override both for this call.
  /// Pass [responseFormat] to request structured output grammar generation.
  /// It takes the same shapes as [create] and throws
  /// [LlamaUnsupportedException] for any other.
  /// Use [LlamaStructuredOutput.responseFormat] to avoid hand-writing these
  /// maps in application code.
  ///
  /// A template that fails to render, by raising or through invalid syntax,
  /// throws [LlamaInferenceException] with the template's message.
  ///
  /// For messages that carry image, audio or video parts the prompt has
  /// `<__media__>` where each part was, and [generate] takes it with those
  /// parts. A string in a message that [generate] would also read as a part
  /// (`<__media__>`, `<image>`, `<img>`, `[IMG]` and the like) has a
  /// zero-width space (U+200B) after its first character in that prompt, so
  /// it stays text. Messages without such parts render as they are.
  ///
  /// Image/audio parts in a tool-role message, or alongside
  /// [LlamaToolResultContent] under any role, throw
  /// [LlamaUnsupportedException] before metadata loading or tokenization, as
  /// does tool-result media the backend or loaded projector does not take.
  /// [LlamaToolResultContent.content] renders as [create] renders it.
  ///
  /// [jsonSchema] is a legacy shortcut for
  /// `responseFormat: {'type': 'json_schema', 'json_schema': {'schema': ...}}`.
  /// If both [responseFormat] and [jsonSchema] are provided, [responseFormat]
  /// wins.
  ///
  /// On native LiteRT-LM, without [customTemplate], the prompt and its token
  /// count come from the template the runtime renders,
  /// `tokenizer.chat_template` in [getMetadata], rendered by Dart: it can
  /// differ from the runtime's exact bytes, for example in how content parts,
  /// tool definitions and BOS reach the template. The token count reads that
  /// prompt as native prefill does, with the runtime's start token once.
  /// Every other field comes from the template [create] parses with. If that
  /// template does not render in Dart, the prompt of the parsing template is
  /// returned and a warning logged.
  ///
  /// LiteRT-LM Web text-history factories return full-transcript JSON for
  /// session budget estimation here, not the runtime's rendered model template.
  /// Exact JS tokenization is unavailable; generation uses the original messages.
  ///
  /// On native llama.cpp, the count for prompts carrying image or audio
  /// includes the tokens produced by the loaded projector. If the runtime
  /// cannot count them, this throws [LlamaUnsupportedException].
  ///
  /// Set [includeTokenCount] to false to skip the prompt tokenization pass
  /// and reduce per-request overhead when token count is not needed.
  /// Use [cancelGeneration] or [dispose] to stop video decoding for a
  /// standalone token count.
  ///
  /// Use [chatTemplateKwargs] to inject additional template globals (equivalent
  /// to llama.cpp `chat_template_kwargs`), including TranslateGemma's
  /// `source_lang_code` and `target_lang_code`; the deprecated
  /// [sourceLangCode] and [targetLangCode] behave as in [create], and so do
  /// boolean `enable_thinking` and `thinking` kwargs.
  /// Use [templateNow] to set deterministic template time context.
  ///
  Future<LlamaChatTemplateResult> chatTemplate(
    List<LlamaChatMessage> messages, {
    bool addAssistant = true,
    @Deprecated(
      'Use responseFormat: {"type": "json_schema", '
      '"json_schema": {"schema": ...}} instead.',
    )
    Map<String, dynamic>? jsonSchema,
    List<ToolDefinition>? tools,
    ToolChoice toolChoice = ToolChoice.auto,
    bool parallelToolCalls = false,
    bool enableThinking = true,
    Map<String, dynamic>? responseFormat,
    String? customTemplate,
    @Deprecated("Use chatTemplateKwargs: {'source_lang_code': ...} instead.")
    String? sourceLangCode,
    @Deprecated("Use chatTemplateKwargs: {'target_lang_code': ...} instead.")
    String? targetLangCode,
    bool includeTokenCount = true,
    Map<String, dynamic>? chatTemplateKwargs,
    DateTime? templateNow,
  }) {
    return _renderChatTemplate(
      messages,
      countRequest: GenerationCancellation.forEngine(this).inheritedRequest,
      addAssistant: addAssistant,
      jsonSchema: jsonSchema,
      tools: tools,
      toolChoice: toolChoice,
      parallelToolCalls: parallelToolCalls,
      enableThinking: enableThinking,
      responseFormat: responseFormat,
      customTemplate: customTemplate,
      includeTokenCount: includeTokenCount,
      chatTemplateKwargs: chatTemplateKwargsWithLanguageCodes(
        chatTemplateKwargs,
        sourceLangCode: sourceLangCode,
        targetLangCode: targetLangCode,
      ),
      templateNow: templateNow,
      renderRuntimePrompt: true,
    );
  }

  Future<LlamaChatTemplateResult> _renderChatTemplate(
    List<LlamaChatMessage> messages, {
    GenerationRequest? countRequest,
    bool addAssistant = true,
    Map<String, dynamic>? jsonSchema,
    List<ToolDefinition>? tools,
    ToolChoice toolChoice = ToolChoice.auto,
    bool parallelToolCalls = false,
    bool enableThinking = true,
    Map<String, dynamic>? responseFormat,
    String? customTemplate,
    bool includeTokenCount = true,
    Map<String, dynamic>? chatTemplateKwargs,
    DateTime? templateNow,
    bool keepChatMarker = false,
    bool renderRuntimePrompt = false,
  }) async {
    _ensureReady(requireContext: false);
    if (renderRuntimePrompt && toolResultMediaIn(messages).isNotEmpty) {
      _validateBackendChatMessages(messages);
    }
    _rejectUnsupportedToolMedia(messages);
    // Every LiteRT-LM route refuses, including raw generation from the
    // rendered prompt that required or parallel calls select. Checked here
    // before any backend request, and again by beforeRender on the request
    // that is rendered: the caller can change it during the awaits between.
    void rejectDeferred() =>
        rejectDeferredToolsOnRuntime(runtime, tools, messages);
    rejectDeferred();
    await _rejectUnsupportedToolResultMedia(messages);
    final runtimePromptTokenizer = runtimePromptTokenizerOf(backend);
    final multimodalCounter = includeTokenCount
        ? multimodalPromptTokenCounterOf(backend)
        : null;
    return ChatTemplateRenderer.render(
      loadMetadata: _getCachedMetadata,
      tokenize: tokenize,
      tokenizeRuntimePrompt: runtimePromptTokenizer == null
          ? null
          : (prompt) => runtimePromptTokenizer.tokenizeRuntimePrompt(
              _modelHandle!,
              prompt,
            ),
      countMultimodalPrompt: multimodalCounter == null
          ? null
          : (prompt, media) async {
              await _rejectUnsupportedVideoInput(media);
              if (countRequest?.isCancelled() ?? false) {
                throw LlamaStateException(
                  'Generation was cancelled before any output.',
                );
              }
              _ensureReady(requireContext: false);
              return multimodalCounter(
                _modelHandle!,
                prompt,
                chatPromptMediaMarker,
                media,
                onSubscriptionCancel: countRequest?.onSubscriptionCancel,
              );
            },
      messages: messages,
      addAssistant: addAssistant,
      jsonSchema: jsonSchema,
      tools: tools,
      toolChoice: toolChoice,
      parallelToolCalls: parallelToolCalls,
      enableThinking: enableThinking,
      responseFormat: responseFormat,
      customTemplate: customTemplate,
      modelTemplate: _modelChatTemplate,
      includeTokenCount: includeTokenCount,
      chatTemplateKwargs: chatTemplateKwargs,
      templateNow: templateNow,
      keepChatMarker: keepChatMarker,
      renderRuntimePrompt: renderRuntimePrompt,
      beforeRender: rejectDeferred,
    );
  }

  void _validateBackendChatMessages(List<LlamaChatMessage> messages) {
    final candidate = backend;
    if (candidate is BackendChatMessageValidation) {
      (candidate as BackendChatMessageValidation).validateChatMessages(
        messages,
      );
    }
  }

  void _rejectUnsupportedToolMedia(List<LlamaChatMessage> messages) {
    for (final message in messages) {
      final parts = message.parts;
      // Typed results serialize as tool messages regardless of the input role.
      final isToolMessage =
          message.role == LlamaChatRole.tool ||
          parts.any((part) => part is LlamaToolResultContent);
      if (isToolMessage && parts.any((part) => part is LlamaVideoContent)) {
        throw LlamaUnsupportedException(
          'Video input in a tool message is unsupported. Send the clip '
          'in a separate user message.',
        );
      }
      if (isToolMessage &&
          parts.any(
            (part) => part is LlamaImageContent || part is LlamaAudioContent,
          )) {
        throw LlamaUnsupportedException(
          'Tool-role image/audio content beside a tool result is unsupported '
          'on all runtimes. Put tool-result media in '
          'LlamaToolResultContent.content where '
          'LlamaEngineCapabilities.toolResultMedia reports it, or return text '
          'or JSON tool results and send images/audio in a separate user '
          'message.',
        );
      }
    }
  }

  /// Throws unless the backend and loaded projector take every media type
  /// in the `content` of the tool results in [messages].
  Future<void> _rejectUnsupportedToolResultMedia(
    List<LlamaChatMessage> messages,
  ) async {
    validateToolResultContent(messages);
    final requested = toolResultMediaIn(messages);
    if (requested.isEmpty) return;
    final media = await _mediaSupport();
    final missing = requested.difference(_toolResultMediaSupport(media));
    if (missing.isEmpty) return;
    final names = missing.map((type) => type.name).join(' and ');
    throw LlamaUnsupportedException(
      'Tool-result $names in LlamaToolResultContent.content '
      '${missing.length == 1 ? 'is' : 'are'} unsupported here. '
      'Tool-result images need a loaded multimodal projector with vision '
      'on native llama.cpp or WebGPU. WebGPU requires bridge assets '
      'v0.1.75+ exposing supportsVision() and '
      'getCompletionCapabilities().lazyGrammar. Tool-result audio needs '
      'a loaded multimodal projector with audio on native llama.cpp. Check '
      'LlamaEngineCapabilities.toolResultMedia, or return the result '
      'without media.',
    );
  }

  /// The marker that stands for each part in the prompt [create] hands a
  /// backend that takes chat prompts. `null` when the request has no media
  /// or the backend takes every prompt through `generate`.
  String? _chatPromptMediaMarkerFor(List<LlamaChatMessage> messages) =>
      backend is BackendChatPromptGeneration &&
          ChatTemplateRenderer.carriesMedia(messages)
      ? chatPromptMediaMarker
      : null;

  // ============================================================
  // LOW-LEVEL GENERATION
  // ============================================================

  /// Generates a stream of text tokens based on the provided raw [prompt].
  ///
  /// This is the low-level generation API. For chat-style interactions with
  /// proper template formatting, use [create] instead.
  ///
  /// Use [GenerationParams] to tune the sampling process.
  ///
  /// On native llama.cpp, a decode failure during generation reports a
  /// [LlamaInferenceException] after the text generated so far. Detected GPU
  /// device loss reports [LlamaGpuDeviceLostException].
  ///
  /// If [parts] contains media content, markers will be automatically injected
  /// into the prompt if missing.
  Stream<String> generate(
    String prompt, {
    GenerationParams params = const GenerationParams(),
    List<LlamaContentPart>? parts,
  }) => _generateRaw(
    prompt,
    params: params,
    parts: parts,
    operation: observers.isEmpty
        ? null
        : LlamaTextCompletionOperation(
            model: _observedModel,
            runtime: _observedRuntime,
            prompt: prompt,
            params: params,
            parts: parts,
          ),
  );

  /// Generates text by progressively filling the masked positions of a canvas.
  ///
  /// Supply a raw [prompt], already formatted for the model if needed. Each
  /// update replaces the previous text snapshot. Cancelling the subscription
  /// or calling [cancelGeneration] stops generation. With native llama.cpp,
  /// a replacement request waits for the cancelled run to release its session.
  ///
  /// Requires a diffusion GGUF with native llama.cpp and llamadart-native
  /// v1.2.0-6 or newer with diffusion ABI 1. Check
  /// [LlamaEngineCapabilities.supportsDiffusionGeneration].
  /// A missing capability throws [LlamaUnsupportedException]. A canvas that
  /// exceeds the loaded model's context, batch or micro-batch capacity throws
  /// [LlamaContextException].
  Stream<DiffusionGenerationUpdate> generateDiffusion(
    String prompt, {
    DiffusionGenerationParams params = const DiffusionGenerationParams(),
  }) => _generationCancellation.request((request) async* {
    if (request.isCancelled()) return;
    _ensureReady();
    final candidate = backend;
    if (candidate is! BackendDiffusionGeneration) {
      throw LlamaUnsupportedException(
        'Diffusion text generation requires native llama.cpp with a diffusion '
        'GGUF and llamadart-native v1.2.0-6 or newer with diffusion ABI 1. '
        'Web and LiteRT-LM do not support it.',
      );
    }
    final context = _contextHandle!;
    final epoch = _modelEpoch;
    _beginContextCall(context, epoch);
    Never fail(Object error, StackTrace trace) => Error.throwWithStackTrace(
      _generationFailure('Diffusion text generation', error),
      trace,
    );
    try {
      final Stream<DiffusionGenerationUpdate> updates;
      try {
        updates = (candidate as BackendDiffusionGeneration).generateDiffusion(
          context,
          prompt,
          params,
        );
      } catch (error, trace) {
        fail(error, trace);
      }
      yield* updates.handleError(fail);
    } finally {
      _endContextRequest(context, epoch, reachedBackend: true);
    }
  });

  /// Streams a text completion from exactly the supplied [tokenIds].
  ///
  /// The IDs are copied when called and must belong to the loaded model's
  /// vocabulary. Supply any BOS, EOS or other special IDs the prompt needs.
  /// This method applies no chat template, tokenization or automatic tokens.
  /// An empty list or an invalid ID throws [LlamaArgumentException] on the
  /// stream. A prompt longer than the allocated context throws
  /// [LlamaContextException]. A prompt that fills it leaves no room to decode.
  ///
  /// Set [GenerationParams.maxTokens] to zero to prefill without sampling or
  /// emitting text. Set [GenerationParams.reusePromptPrefix] to false to
  /// evaluate every prompt ID even when the context contains a shared prefix.
  ///
  /// Built-in support requires native llama.cpp with a decoder-only model. Check
  /// [LlamaEngineCapabilities.supportsTokenPromptGeneration]. Unsupported
  /// backends and requests that enable speculative decoding throw
  /// [LlamaUnsupportedException] on the stream.
  Stream<String> generateFromTokens(
    List<int> tokenIds, {
    GenerationParams params = const GenerationParams(),
  }) {
    final snapshot = List<int>.unmodifiable(tokenIds);
    return _generateRaw(
      null,
      tokenIds: snapshot,
      params: params,
      operation: observers.isEmpty
          ? null
          : LlamaTokenCompletionOperation(
              model: _observedModel,
              runtime: _observedRuntime,
              promptTokenCount: snapshot.length,
              params: params,
            ),
    );
  }

  /// Streams a fill-in-the-middle completion between [prefix] and [suffix].
  ///
  /// Requires a loaded native llama.cpp decoder-only model whose vocabulary
  /// defines FIM prefix, suffix, and middle tokens as well as at least one
  /// end-of-generation (`eot` or `eos`) token
  /// ([LlamaEngineCapabilities.supportsInfill]). Tokenizes [prefix], [suffix],
  /// [repositoryName], [filename], and [extraContext] literally without parsing
  /// special-token text, and snapshots [extraContext] at call time. Applies
  /// `llama_sampler_init_infill` after candidate filtering and before final
  /// token selection.
  ///
  /// Keeping candidate filtering enabled (such as the default `topK: 40`) is
  /// recommended on large vocabularies: disabling all candidate filters
  /// (`topK: 0`, `topP: 1.0`, `minP: 0.0`) can make infill prefix-merging very
  /// slow. At `temp <= 0`, `llama_sampler_init_temp(0)` leaves a single finite
  /// candidate so infill prefix-merging has no effect; when `temp > 0`, the
  /// sampler's forced-EOT fallback can still emit EOT/EOS even when `logitBias`
  /// or `ignoreEos` suppresses end-of-generation tokens.
  ///
  /// Throws [LlamaUnsupportedException] on the stream when the backend,
  /// runtime, model, or [params] (speculative decoding, Mirostat, or a
  /// non-empty `GenerationParams.grammar`, including lazy grammars and grammars
  /// combined with `thinkingBudget`, because `llama_sampler_init_infill` can
  /// force an EOT/EOS token that a grammar rejects) does not support infill.
  /// Throws [LlamaContextException] when the framed prompt exceeds context
  /// size.
  Stream<String> generateInfill({
    required String prefix,
    required String suffix,
    List<LlamaInfillContextChunk> extraContext =
        const <LlamaInfillContextChunk>[],
    String? repositoryName,
    String? filename,
    LlamaInfillPattern pattern = LlamaInfillPattern.prefixSuffixMiddle,
    GenerationParams params = const GenerationParams(),
  }) {
    final snapshot = List<LlamaInfillContextChunk>.unmodifiable(extraContext);
    return _generateRaw(
      null,
      infill: _InfillRequest(
        prefix: prefix,
        suffix: suffix,
        extraContext: snapshot,
        repositoryName: repositoryName,
        filename: filename,
        pattern: pattern,
      ),
      params: params,
      operation: observers.isEmpty
          ? null
          : LlamaInfillOperation(
              model: _observedModel,
              runtime: _observedRuntime,
              extraContextCount: snapshot.length,
              pattern: pattern,
              params: params,
            ),
    );
  }

  Stream<String> _generateRaw(
    String? prompt, {
    List<int>? tokenIds,
    _InfillRequest? infill,
    required GenerationParams params,
    required LlamaOperation? operation,
    List<LlamaContentPart>? parts,
  }) {
    final zone = Zone.current;
    final logprobs = params.topLogprobs == null
        ? null
        : TokenLogprobCollector(retain: true);
    late final Stream<String> generation;
    generation = _generationCancellation.request((request) {
      BackendGenerationLimit? limit;
      void recordLimit(BackendGenerationLimit reported) {
        limit = reported;
        if (!request.isCancelled()) {
          _rawGenerationLimits[generation] = reported;
        }
      }

      LlamaGenerationUsage? usage;
      final stream = _generate(
        prompt,
        tokenIds: tokenIds,
        infill: infill,
        params: params,
        parts: parts,
        onLimit: recordLimit,
        onUsage: (reported) {
          usage = reported;
          _rawGenerationUsages[generation] = reported;
        },
        onNpuPlacement: (placement) =>
            recordGenerationLiteRtLmNpuPlacement(generation, placement),
        logprobs: logprobs,
        request: request,
      );
      if (operation == null) return stream;
      return observeStream(
        stream,
        observers: observers,
        zone: zone,
        operation: operation,
        onItem: (observation, text) => observation.text(text),
        result: () => _generationResult(
          request,
          limit == null ? 'stop' : 'length',
          usage,
        ),
        cancelResult: () => LlamaOperationResult(cancelled: true, usage: usage),
      );
    });
    if (logprobs != null) _rawTokenLogprobs[generation] = logprobs.released;
    return generation;
  }

  /// Starts an eager raw-text task without applying a chat template.
  ///
  /// Parameters and media handling match [generate]. Observation is optional;
  /// cancelling `task.events` does not cancel generation. Use `task.cancel()`
  /// and await `task.done`. The task never disposes this engine.
  TextGenerationTask generateTask(
    String prompt, {
    GenerationParams params = const GenerationParams(),
    List<LlamaContentPart>? parts,
  }) {
    late GenerationRequest taskRequest;
    late Stream<String> generation;
    final snapshot = parts == null
        ? null
        : List<LlamaContentPart>.unmodifiable(parts);
    final source = _generationCancellation.request((request) {
      taskRequest = request;
      generation = _generationCancellation.inherit(
        request,
        () => generate(prompt, params: params, parts: snapshot),
      );
      return generation;
    });
    return startTextGenerationTask(
      source,
      taskRequest.isCancelled,
      usage: () => rawGenerationUsage(generation),
    );
  }

  LlamaOperationResult _generationResult(
    GenerationRequest request,
    String? finishReason,
    LlamaGenerationUsage? usage,
  ) => request.isCancelled()
      ? LlamaOperationResult(cancelled: true, usage: usage)
      : LlamaOperationResult(finishReason: finishReason, usage: usage);

  int _activeVideoTurns = 0;

  /// With [chatMediaMarker], [prompt] is one a chat template rendered with
  /// that marker, for a backend that takes it apart from a caller's prompt.
  Stream<String> _generate(
    String? prompt, {
    List<int>? tokenIds,
    _InfillRequest? infill,
    GenerationParams params = const GenerationParams(),
    List<LlamaContentPart>? parts,
    String? chatMediaMarker,
    bool excludePromptFromPenalties = false,
    bool includePromptInPenalties = false,
    void Function(BackendGenerationLimit limit)? onLimit,
    void Function(LlamaGenerationUsage usage)? onUsage,
    void Function(LiteRtLmNpuPlacementReport placement)? onNpuPlacement,
    TokenLogprobCollector? logprobs,
    required GenerationRequest request,
    void Function()? onEnter,
  }) async* {
    _ensureReady();
    onEnter?.call();
    final requestContext = _contextHandle!;
    final requestEpoch = _modelEpoch;
    var reachedBackend = false;
    final hasVideo = parts?.any((part) => part is LlamaVideoContent) ?? false;
    if (hasVideo) _activeVideoTurns++;
    try {
      // Before the capability requests below.
      rejectDeferredToolsOnRuntime(runtime, null, const [], parts: parts);
      final decisionModel = await _decisionOnlyModelRequirements();
      if (request.isCancelled()) return;
      _ensureDecisionProbeEpoch(requestEpoch);
      decisionModel?.rejectAutoregressiveDecoding(
        infill != null
            ? 'Infill generation'
            : tokenIds != null
            ? 'Exact-token generation'
            : 'Text generation',
      );
      final candidate = backend;
      if (infill != null) {
        final supported =
            candidate is BackendInfillGeneration &&
            (await _generationCapabilities()).infill;
        if (request.isCancelled()) return;
        if (_modelEpoch != requestEpoch) {
          throw LlamaStateException(
            'The model changed during generation setup.',
          );
        }
        if (!supported) {
          throw LlamaUnsupportedException(
            '${await _backendNameOf(candidate)} does not support '
            'fill-in-the-middle (infill) completion. Built-in support '
            'requires native llama.cpp with a decoder-only FIM model.',
          );
        }
        if (params.isSpeculativeDecodingEnabled) {
          throw LlamaUnsupportedException(
            'Fill-in-the-middle (infill) completion does not support '
            'speculative decoding. Disable it in GenerationParams.',
          );
        }
        if (params.mirostat != 0) {
          throw LlamaUnsupportedException(
            'Fill-in-the-middle (infill) completion does not support '
            'Mirostat sampling. Set GenerationParams.mirostat to 0.',
          );
        }
        if (params.grammar?.isNotEmpty ?? false) {
          throw LlamaUnsupportedException(
            'Fill-in-the-middle (infill) completion does not support '
            'grammar-constrained decoding (GenerationParams.grammar, including '
            'lazy grammars and grammars wrapped by thinkingBudget): '
            'llama_sampler_init_infill can force an EOT/EOS token that a '
            'grammar rejects. Remove GenerationParams.grammar or use '
            'LlamaEngine.generate without the infill sampler.',
          );
        }
      } else if (tokenIds != null) {
        final supported =
            candidate is BackendTokenPromptGeneration &&
            (await _generationCapabilities()).tokenPromptGeneration;
        if (request.isCancelled()) return;
        if (_modelEpoch != requestEpoch) {
          throw LlamaStateException(
            'The model changed during generation setup.',
          );
        }
        if (!supported) {
          throw LlamaUnsupportedException(
            '${await _backendNameOf(candidate)} does not support token prompt '
            'generation. Built-in support requires native llama.cpp with a '
            'decoder-only model.',
          );
        }
        if (params.isSpeculativeDecodingEnabled) {
          throw LlamaUnsupportedException(
            'Token prompt generation does not support speculative decoding. '
            'Disable it in GenerationParams.',
          );
        }
      } else {
        await _rejectUnsupportedVideoInput(parts ?? const <LlamaContentPart>[]);
      }
      if (request.isCancelled()) return;
      final draftParams = tokenIds == null && infill == null
          ? await _resolveDraftModel(params, request)
          : params;
      if (draftParams == null) return;
      final resolvedParams = _snapshotLogitBias(draftParams);
      final samplerControls = requestedSamplerControls(resolvedParams);
      if (samplerControls.isNotEmpty) {
        await _checkSamplerControls(
          resolvedParams,
          samplerControls,
          requestEpoch,
        );
        if (request.isCancelled()) return;
      }
      if (resolvedParams.topLogprobs != null) {
        await _checkTokenLogprobs(resolvedParams, requestEpoch);
        if (request.isCancelled()) return;
      }
      if (resolvedParams.contextShift != null) {
        await _checkContextShift(resolvedParams, requestEpoch);
        if (request.isCancelled()) return;
      }
      if (excludePromptFromPenalties) {
        markPromptExcludedFromPenalties(resolvedParams);
      }
      _ensureReady();

      Stream<List<int>>? stream;
      try {
        reachedBackend = true;
        _beginContextCall(requestContext, requestEpoch);
        if (includePromptInPenalties &&
            (candidate is! BackendPromptPenaltyGeneration ||
                !(candidate as BackendPromptPenaltyGeneration)
                    .supportsPromptPenaltiesWithGrammar)) {
          throw LlamaUnsupportedException(
            'The loaded runtime no longer supports grammar with prompt penalties.',
          );
        }
        stream = infill != null
            ? (candidate as BackendInfillGeneration).generateInfill(
                requestContext,
                prefix: infill.prefix,
                suffix: infill.suffix,
                extraContext: infill.extraContext,
                repositoryName: infill.repositoryName,
                filename: infill.filename,
                pattern: infill.pattern,
                params: resolvedParams,
              )
            : tokenIds != null
            ? (candidate as BackendTokenPromptGeneration).generateFromTokens(
                requestContext,
                tokenIds,
                resolvedParams,
              )
            : includePromptInPenalties
            ? (candidate as BackendPromptPenaltyGeneration)
                  .generateWithPromptPenalties(
                    _contextHandle!,
                    prompt!,
                    resolvedParams,
                    mediaMarker: chatMediaMarker,
                    parts: parts,
                  )
            : chatMediaMarker != null &&
                  candidate is BackendChatPromptGeneration
            ? (candidate as BackendChatPromptGeneration).generateChatPrompt(
                _contextHandle!,
                prompt!,
                resolvedParams,
                mediaMarker: chatMediaMarker,
                parts: parts,
              )
            : backend.generate(
                _contextHandle!,
                prompt!,
                resolvedParams,
                parts: parts,
              );

        if (logprobs != null) {
          if (candidate is! BackendTokenLogprobsReporting) {
            throw LlamaUnsupportedException(
              'The loaded runtime no longer reports token log-probabilities.',
            );
          }
          logprobs.bind(candidate as BackendTokenLogprobsReporting, stream);
        }
        var backendCompleted = false;
        await for (final token in _cancellableText(
          stream,
          request,
          'Generation',
          onBytes: logprobs?.onBytes,
          onBackendDone: () => backendCompleted = true,
        )) {
          yield token;
        }
        logprobs?.finish();
        _reportGenerationOutcome(
          stream,
          onLimit,
          backendCompleted ? onUsage : null,
          backendCompleted ? onNpuPlacement : null,
        );
      } catch (error, stackTrace) {
        if (stream != null) _reportNpuPlacement(stream, onNpuPlacement);
        // Wrap raw backend failures so callers catching LlamaException (the
        // documented error contract) don't see unexpected error types escape,
        // while preserving the original backend stack trace.
        Error.throwWithStackTrace(
          _generationFailure('Generation', error),
          stackTrace,
        );
      }
    } finally {
      if (hasVideo) _activeVideoTurns--;
      _endContextRequest(
        requestContext,
        requestEpoch,
        reachedBackend: reachedBackend,
      );
    }
  }

  Stream<String> _generateNativeChat(
    Object nativeBackend,
    List<LlamaChatMessage> messages, {
    required GenerationParams params,
    Map<String, dynamic>? jsonSchema,
    List<ToolDefinition>? tools,
    required ToolChoice toolChoice,
    required bool parallelToolCalls,
    required bool enableThinking,
    Map<String, dynamic>? chatTemplateKwargs,
    DateTime? templateNow,
    void Function(BackendGenerationLimit limit)? onLimit,
    void Function(LlamaGenerationUsage usage)? onUsage,
    void Function(LiteRtLmNpuPlacementReport placement)? onNpuPlacement,
    void Function(List<LlamaCompletionChunkToolCall> calls)? onToolCalls,
    required GenerationRequest request,
    void Function()? onEnter,
  }) async* {
    _ensureReady();
    onEnter?.call();
    final requestContext = _contextHandle!;
    final requestEpoch = _modelEpoch;
    var reachedBackend = false;
    try {
      if (request.isCancelled()) return;
      final decisionModel = await _decisionOnlyModelRequirements();
      if (request.isCancelled()) return;
      _ensureDecisionProbeEpoch(requestEpoch);
      decisionModel?.rejectAutoregressiveDecoding('Chat generation');
      final draftParams = await _resolveDraftModel(params, request);
      if (draftParams == null) return;
      final resolvedParams = _snapshotLogitBias(draftParams);
      final samplerControls = requestedSamplerControls(resolvedParams);
      if (samplerControls.isNotEmpty) {
        await _checkSamplerControls(
          resolvedParams,
          samplerControls,
          requestEpoch,
        );
        if (request.isCancelled()) return;
      }
      if (resolvedParams.topLogprobs != null) {
        await _checkTokenLogprobs(resolvedParams, requestEpoch);
        if (request.isCancelled()) return;
        throw LlamaUnsupportedException(
          '${await _backendNameOf(backend)} generates chat natively and '
          'does not report GenerationParams.topLogprobs.',
        );
      }
      if (resolvedParams.contextShift != null) {
        await _checkContextShift(resolvedParams, requestEpoch);
        if (request.isCancelled()) return;
      }
      _ensureReady();
      // In the step that hands the request to the backend: the caller can
      // change the messages and tools during the awaits above.
      rejectDeferredTools(
        runtime == LlamaRuntime.liteRtLm
            ? 'LiteRT-LM'
            : 'backends that take chat messages natively',
        tools,
        messages,
      );

      Stream<List<int>>? stream;
      try {
        reachedBackend = true;
        _beginContextCall(requestContext, requestEpoch);
        stream = jsonSchema != null && enableThinking
            ? (nativeBackend as BackendJsonSchemaThinkingChatGeneration)
                  .generateChatWithJsonSchemaAndThinking(
                    _contextHandle!,
                    messages,
                    resolvedParams,
                    jsonSchema: jsonSchema,
                    chatTemplateKwargs: chatTemplateKwargs,
                    templateNow: templateNow,
                  )
            : jsonSchema != null
            ? (nativeBackend as BackendJsonSchemaChatGeneration)
                  .generateChatWithJsonSchema(
                    _contextHandle!,
                    messages,
                    resolvedParams,
                    jsonSchema: jsonSchema,
                    chatTemplateKwargs: chatTemplateKwargs,
                    templateNow: templateNow,
                  )
            : (nativeBackend as BackendNativeChatGeneration).generateChat(
                _contextHandle!,
                messages,
                resolvedParams,
                tools: tools,
                toolChoice: toolChoice,
                parallelToolCalls: parallelToolCalls,
                enableThinking: enableThinking,
                chatTemplateKwargs: chatTemplateKwargs,
                templateNow: templateNow,
              );

        var backendCompleted = false;
        await for (final token in _cancellableText(
          stream,
          request,
          'Native chat generation',
          onBackendDone: () => backendCompleted = true,
        )) {
          yield token;
        }
        _reportGenerationOutcome(
          stream,
          onLimit,
          backendCompleted ? onUsage : null,
          backendCompleted ? onNpuPlacement : null,
        );
        final calls = runtimeToolCallReporterOf(
          backend,
        )?.runtimeToolCallsOf(stream);
        if (calls != null && calls.isNotEmpty) onToolCalls?.call(calls);
      } catch (error, stackTrace) {
        if (stream != null) _reportNpuPlacement(stream, onNpuPlacement);
        Error.throwWithStackTrace(
          _generationFailure('Native chat generation', error),
          stackTrace,
        );
      }
    } finally {
      _endContextRequest(
        requestContext,
        requestEpoch,
        reachedBackend: reachedBackend,
      );
    }
  }

  /// Generation dispatch replaces the previous request's counters at entry.
  void _beginContextCall(int contextHandle, int epoch) {
    final key = (contextHandle, epoch);
    _generationsInFlight.update(key, (count) => count + 1, ifAbsent: () => 1);
    _stalePerformanceContext = null;
    _staleNpuPlacementContext = null;
  }

  /// Records the end of a request: one that called [_beginContextCall] when
  /// [reachedBackend] is true, otherwise one that ended before reaching the
  /// backend.
  void _endContextRequest(
    int contextHandle,
    int epoch, {
    required bool reachedBackend,
  }) {
    final key = (contextHandle, epoch);
    final remaining = (_generationsInFlight[key] ?? 0) - 1;
    if (reachedBackend) {
      if (remaining == 0) {
        _generationsInFlight.remove(key);
      } else {
        _generationsInFlight[key] = remaining;
      }
    } else if (!_generationsInFlight.containsKey(key) && epoch == _modelEpoch) {
      _stalePerformanceContext = contextHandle;
      _staleNpuPlacementContext = contextHandle;
    }
  }

  /// Runs [call], a backend call on the context, such as embeddings.
  Future<T> _contextCall<T>(Future<T> Function() call) async {
    final requestEpoch = _modelEpoch;
    // Admission alone cannot prove that a non-generation call replaced old
    // counters: it may still fail before reaching the worker.
    final result = await call();
    if (requestEpoch == _modelEpoch) _stalePerformanceContext = null;
    return result;
  }

  /// Returns the [LlamaException] a generation reports for a backend
  /// [error] raised during [operation].
  LlamaException _generationFailure(String operation, Object error) =>
      switch (error) {
        LlamaException() => error,
        UnsupportedError() => _unsupportedBackendOperation(operation, error),
        _ => LlamaInferenceException('$operation failed', error),
      };

  /// Decodes [tokens] into a stream that also ends, cancelling [tokens], as
  /// soon as the subscription of [request] or of an ancestor is cancelled.
  ///
  /// That subscription cancel fails with the [LlamaException] for
  /// [operation] if cancelling [tokens] fails.
  Stream<String> _cancellableText(
    Stream<List<int>> tokens,
    GenerationRequest request,
    String operation, {
    List<int> Function(List<int> bytes)? onBytes,
    void Function()? onBackendDone,
  }) {
    final text = StreamController<String>(sync: true);
    final subscription = (onBytes == null ? tokens : tokens.map(onBytes))
        .transform(const Utf8Decoder(allowMalformed: true))
        .listen(
          text.add,
          onError: text.addError,
          onDone: () {
            // A subscription cancel can close text without ending tokens.
            onBackendDone?.call();
            text.close();
          },
        );
    // Hand out the cancel future of [tokens] once. The stop below returns it;
    // the cancel that closing [text] triggers would drop it, leaving a
    // backend error in it unhandled.
    Future<void>? tokensCancelled;
    Future<void>? cancelTokens() => tokensCancelled == null
        ? tokensCancelled = subscription.cancel()
        : null;
    text
      ..onPause = subscription.pause
      ..onResume = subscription.resume
      ..onCancel = cancelTokens;
    request.onSubscriptionCancel(() {
      final cancelled = cancelTokens();
      unawaited(text.close());
      return (cancelled ?? Future<void>.value()).catchError(
        (Object error, StackTrace stackTrace) => Error.throwWithStackTrace(
          _generationFailure(operation, error),
          stackTrace,
        ),
      );
    });
    return text.stream;
  }

  void _reportGenerationOutcome(
    Stream<List<int>> generation,
    void Function(BackendGenerationLimit limit)? onLimit,
    void Function(LlamaGenerationUsage usage)? onUsage,
    void Function(LiteRtLmNpuPlacementReport placement)? onNpuPlacement,
  ) {
    final reporting = backend;
    final limitReporter = generationLimitReporterOf(reporting);
    if (onLimit != null && limitReporter != null) {
      final limit = limitReporter.generationLimitOf(generation);
      if (limit != null) {
        onLimit(limit);
      }
    }
    if (onUsage != null && reporting is BackendGenerationUsageReporting) {
      final usage = (reporting as BackendGenerationUsageReporting)
          .generationUsageOf(generation);
      if (usage != null) {
        onUsage(usage);
      }
    }
    _reportNpuPlacement(generation, onNpuPlacement);
  }

  void _reportNpuPlacement(
    Stream<List<int>> generation,
    void Function(LiteRtLmNpuPlacementReport placement)? onNpuPlacement,
  ) {
    final reporting = backend;
    if (onNpuPlacement != null &&
        reporting is BackendLiteRtLmNpuPlacementReporting) {
      final placement = (reporting as BackendLiteRtLmNpuPlacementReporting)
          .generationNpuPlacementOf(generation);
      if (placement != null) onNpuPlacement(placement);
    }
  }

  /// Cancels active text generation, including [create], [generate] and
  /// [generateDiffusion] streams that have been listened to.
  ///
  /// A stream that has not reached the backend yet ends without generating.
  /// A stream listened to after this call is not affected.
  ///
  /// Also cancels active [embedContent] and [embedContentBatch] calls, including
  /// capability preflight, with [LlamaInferenceException]. Await their futures
  /// before reuse. Calls started after this cancel are independent.
  ///
  /// Does nothing after [dispose].
  void cancelGeneration() {
    if (isDisposed) return;
    _embeddingCancelEpoch++;
    _generationCancellation.cancel();
    backend.cancelGeneration();
  }

  // ============================================================
  // TOKENIZATION
  // ============================================================

  /// Whether the active backend accepts `parseSpecial: false` in [tokenize].
  bool get supportsLiteralTokenization {
    final candidate = backend;
    return candidate is BackendLiteralTokenization &&
        (candidate as BackendLiteralTokenization).supportsLiteralTokenization;
  }

  /// Encodes the given [text] into a list of token IDs.
  ///
  /// [addSpecial] adds the tokens the model's tokenizer puts around a prompt,
  /// such as BOS. With [parseSpecial], text that spells a special token
  /// becomes that token's ID. Set it to false for untrusted or quoted text, so
  /// that a control token such as an end-of-turn marker is tokenized as the
  /// characters it is written with. Tokens the model declares as user-defined,
  /// not control, are still matched.
  ///
  /// `parseSpecial: false` needs native llama.cpp. Throws
  /// [LlamaUnsupportedException] when [supportsLiteralTokenization] is false.
  Future<List<int>> tokenize(
    String text, {
    bool addSpecial = true,
    bool parseSpecial = true,
  }) async {
    _ensureReady(requireContext: false);
    try {
      if (parseSpecial) {
        return await backend.tokenize(
          _modelHandle!,
          text,
          addSpecial: addSpecial,
        );
      }
      final candidate = backend;
      if (!supportsLiteralTokenization) {
        throw LlamaUnsupportedException(
          'The active backend does not support literal tokenization '
          '(tokenize with parseSpecial: false). Built-in support requires '
          'native llama.cpp.',
        );
      }
      return await (candidate as BackendLiteralTokenization).tokenizeLiteral(
        _modelHandle!,
        text,
        addSpecial: addSpecial,
      );
    } on UnsupportedError catch (error) {
      throw _unsupportedBackendOperation('Tokenization', error);
    }
  }

  /// Decodes a list of [tokens] back into a human-readable string.
  Future<String> detokenize(List<int> tokens, {bool special = false}) async {
    _ensureReady(requireContext: false);
    try {
      return await backend.detokenize(_modelHandle!, tokens, special: special);
    } on UnsupportedError catch (error) {
      throw _unsupportedBackendOperation('Detokenization', error);
    }
  }

  /// Utility to count the number of tokens in [text] without running inference.
  Future<int> getTokenCount(String text) async {
    final tokens = await tokenize(text, addSpecial: false);
    return tokens.length;
  }

  // ============================================================
  // EMBEDDINGS
  // ============================================================

  /// Probes embedding modalities after loading a model and any projector.
  ///
  /// Backends without [BackendMultimodalEmbeddings] expose their legacy text
  /// support with image/audio disabled. Implementations of that SPI probe media
  /// independently of generation's vision/audio capabilities. Legacy text
  /// support retains its existing model-specific restrictions.
  Future<LlamaEmbeddingCapabilities> get embeddingCapabilities async {
    _ensureReady();
    try {
      return await backend.probeEmbeddingCapabilities(_contextHandle!);
    } on UnsupportedError catch (error) {
      throw _unsupportedBackendOperation('Embedding capabilities', error);
    }
  }

  /// Embeds one ordered text/image/audio [input].
  ///
  /// Check [embeddingCapabilities] first. Unsupported modalities throw
  /// [LlamaUnsupportedException] before inference. Adjacent text parts form one
  /// verbatim-concatenated text segment on every backend, without separators
  /// or templates, including when interleaved with media.
  /// [normalize] has the same L2 semantics as [embed]. Video is unavailable.
  /// Native llama.cpp input overflow throws [LlamaEmbeddingInputTooLongException]
  /// with token/expanded-row counts, as does a text input over one micro-batch
  /// on Web bridge assets v0.1.73+; other runtimes may report an inference
  /// error.
  ///
  /// Cancellation is requested through [cancelGeneration], including while
  /// capability checks are pending; cancellation throws [LlamaInferenceException].
  /// Completion and cleanup follow the backend's embedding cancellation policy.
  /// Observer operations record only part kinds/counts, including for text.
  Future<List<double>> embedContent(
    LlamaEmbeddingInput input, {
    bool normalize = true,
  }) async => (await embedContentBatch([input], normalize: normalize)).single;

  /// Embeds [inputs] in order, producing one vector per input.
  ///
  /// All modality probes are checked before any batch inference. Empty batches
  /// return an empty list after checking engine readiness. Empty batches and
  /// modality-preflight failures do not refresh inference counters. Clef
  /// decision-only models require at least two tokens per input. Runtimes reject
  /// oversized inputs rather than silently truncate them. A backend returning
  /// the wrong vector count throws [LlamaInferenceException]. See [embedContent].
  Future<List<List<double>>> embedContentBatch(
    List<LlamaEmbeddingInput> inputs, {
    bool normalize = true,
  }) {
    final snapshot = List<LlamaEmbeddingInput>.unmodifiable(inputs);
    final cancelEpoch = _embeddingCancelEpoch;
    if (observers.isEmpty) {
      return _embedContentBatch(
        snapshot,
        normalize: normalize,
        cancelEpoch: cancelEpoch,
      );
    }
    return observeFuture(
      () => _embedContentBatch(
        snapshot,
        normalize: normalize,
        cancelEpoch: cancelEpoch,
      ),
      observers: observers,
      operation: LlamaEmbeddingsOperation(
        model: _observedModel,
        runtime: _observedRuntime,
        inputs: const [],
        inputPartKinds: [for (final input in snapshot) input.partKinds],
        normalize: normalize,
      ),
    );
  }

  Future<List<List<double>>> _embedContentBatch(
    List<LlamaEmbeddingInput> inputs, {
    required bool normalize,
    required int cancelEpoch,
  }) async {
    _ensureReady();
    try {
      final context = _contextHandle!;
      final epoch = _modelEpoch;
      if (inputs.isNotEmpty) {
        await _checkDecisionEmbeddingText(
          'Content embeddings',
          inputs
              .where(
                (input) =>
                    input.parts.every((part) => part is LlamaTextContent),
              )
              .map(
                (input) => input.parts
                    .cast<LlamaTextContent>()
                    .map((part) => part.text)
                    .join(),
              ),
        );
        _ensureDecisionProbeEpoch(epoch);
      }
      final vectors = await backend.embedContentWithFallback(
        context,
        inputs,
        normalize: normalize,
        onCompute: (compute) {
          // The backend cannot cancel work that is still in engine preflight.
          if (cancelEpoch != _embeddingCancelEpoch) {
            throw LlamaInferenceException(
              'Content embedding cancelled before dispatch.',
            );
          }
          _ensureDecisionProbeEpoch(epoch);
          return _contextCall(compute);
        },
      );
      if (vectors.length != inputs.length) {
        throw LlamaInferenceException(
          'Content embeddings returned ${vectors.length} vectors; '
          'expected ${inputs.length} (one per input).',
        );
      }
      return vectors;
    } on UnsupportedError catch (error) {
      throw _unsupportedBackendOperation('Content embeddings', error);
    }
  }

  /// Whether the active backend reports [embed] and [embedBatch] support.
  ///
  /// Native llama.cpp and WebGPU backends report true. Native LiteRT-LM
  /// reports true for a loaded embedding engine; conversation and Web engines
  /// report false and throw [LlamaUnsupportedException]. Routing
  /// backends such as [LlamaBackend] pick their runtime when a model loads,
  /// so check this after loading. A true value is not a model check: a
  /// rank-pooled or encoder-decoder model, or WebGPU bridge assets older than
  /// `v0.1.7`, still throw [LlamaUnsupportedException].
  bool get supportsEmbeddings {
    final candidate = backend;
    if (candidate is BackendEmbeddingsSupport) {
      return (candidate as BackendEmbeddingsSupport).supportsEmbeddings;
    }
    return candidate is BackendEmbeddings;
  }

  /// Generates a single embedding vector for [text].
  ///
  /// When [normalize] is true, the returned vector is L2-normalized.
  ///
  /// Throws [LlamaUnsupportedException] when [supportsEmbeddings] is false
  /// or the loaded model cannot embed, and [LlamaInferenceException] when
  /// native inference fails. Native llama.cpp overflow, and on Web bridge
  /// assets v0.1.73+ input over one micro-batch, throws
  /// [LlamaEmbeddingInputTooLongException] (an inference exception) with its
  /// effective capacity and input count, without truncation. Clef decision-only
  /// models require at least two tokens with the embedding tokenizer.
  Future<List<double>> embed(String text, {bool normalize = true}) =>
      _observeEmbeddings(
        <String>[text],
        normalize,
        () => _embed(text, normalize: normalize),
      );

  Future<List<double>> _embed(String text, {required bool normalize}) async {
    _ensureReady();
    try {
      final embeddingBackend = _resolveEmbeddingBackend();
      final context = _contextHandle!;
      final epoch = _modelEpoch;
      await _checkDecisionEmbeddingText('Embeddings', [text]);
      _ensureDecisionProbeEpoch(epoch);
      return await _contextCall(
        () => embeddingBackend.embed(context, text, normalize: normalize),
      );
    } on UnsupportedError catch (error) {
      throw _unsupportedBackendOperation('Embeddings', error);
    }
  }

  /// Generates embedding vectors for all [texts] in order.
  ///
  /// When [normalize] is true, each returned vector is L2-normalized. Throws
  /// the same exceptions as [embed]. For Clef decision-only models, every
  /// input must meet the two-token minimum before the batch is dispatched.
  Future<List<List<double>>> embedBatch(
    List<String> texts, {
    bool normalize = true,
  }) {
    final snapshot = List<String>.unmodifiable(texts);
    return _observeEmbeddings(
      snapshot,
      normalize,
      () => _embedBatch(snapshot, normalize: normalize),
    );
  }

  Future<T> _observeEmbeddings<T>(
    List<String> inputs,
    bool normalize,
    Future<T> Function() embed,
  ) {
    if (observers.isEmpty) return embed();
    return observeFuture(
      embed,
      observers: observers,
      operation: LlamaEmbeddingsOperation(
        model: _observedModel,
        runtime: _observedRuntime,
        inputs: inputs,
        normalize: normalize,
      ),
    );
  }

  Future<List<List<double>>> _embedBatch(
    List<String> texts, {
    required bool normalize,
  }) async {
    _ensureReady();
    if (texts.isEmpty) {
      return const <List<double>>[];
    }

    final embeddingBackend = _resolveEmbeddingBackend();
    final context = _contextHandle!;
    final epoch = _modelEpoch;
    try {
      await _checkDecisionEmbeddingText('Batch embeddings', texts);
      _ensureDecisionProbeEpoch(epoch);
      return await _contextCall(() async {
        if (embeddingBackend is BackendBatchEmbeddings) {
          return embeddingBackend.embedBatch(
            context,
            texts,
            normalize: normalize,
          );
        }

        final vectors = <List<double>>[];
        for (final text in texts) {
          final vector = await embeddingBackend.embed(
            context,
            text,
            normalize: normalize,
          );
          vectors.add(vector);
        }
        return vectors;
      });
    } on UnsupportedError catch (error) {
      throw _unsupportedBackendOperation('Embeddings', error);
    }
  }

  BackendLoraSupport _loraBackend() {
    final candidate = backend;
    if (candidate is BackendLoraSupport) return candidate as BackendLoraSupport;
    throw _missingBackendCapability('LoRA adapters', 'BackendLoraSupport');
  }

  BackendMultimodalSupport _requireMultimodalBackend() {
    final candidate = backend;
    if (candidate is BackendMultimodalSupport) {
      return candidate as BackendMultimodalSupport;
    }
    throw _missingBackendCapability(
      'Multimodal projectors',
      'BackendMultimodalSupport',
    );
  }

  BackendMultimodalImageTokenBudgetSupport
  _requireMultimodalImageTokenBudgetBackend() {
    final candidate = backend;
    if (candidate is BackendMultimodalImageTokenBudgetSupport) {
      return candidate as BackendMultimodalImageTokenBudgetSupport;
    }
    throw LlamaUnsupportedException(
      'The active backend does not support GGUF projector image-token '
      'budgets. imageMinTokens and imageMaxTokens are available with native '
      'llama.cpp and llamadart-native v1.1.1-4 or later.',
    );
  }

  static LlamaUnsupportedException _missingBackendCapability(
    String operation,
    String capability,
  ) => LlamaUnsupportedException(
    '$operation are not supported by the active backend: it does not '
    'implement $capability.',
  );

  LlamaUnsupportedException _unsupportedBackendOperation(
    String operation,
    UnsupportedError error,
  ) {
    final message = error.message;
    final detail = message == null ? '' : message.toString();
    if (detail.isEmpty) {
      return LlamaUnsupportedException(
        '$operation is not supported by the active backend.',
      );
    }
    return LlamaUnsupportedException(
      '$operation is not supported by the active backend: $detail',
    );
  }

  BackendEmbeddings _resolveEmbeddingBackend() {
    final candidate = backend;
    if (!supportsEmbeddings) {
      throw LlamaUnsupportedException(
        'Embeddings are not supported by the active backend.',
      );
    }
    if (candidate is BackendEmbeddings) {
      return candidate as BackendEmbeddings;
    }

    throw LlamaUnsupportedException(
      'Embeddings are not supported by the active backend.',
    );
  }

  // ============================================================
  // NEXT-TOKEN SCORING
  // ============================================================

  /// Whether the active backend reports [scoreNextToken] support.
  ///
  /// Native llama.cpp backends support it, as do WebGPU bridge assets
  /// `v0.1.52+`. LiteRT-LM backends and older bridge assets report false,
  /// and calls throw [LlamaUnsupportedException].
  bool get supportsNextTokenScoring {
    final candidate = backend;
    if (candidate is BackendNextTokenScoringSupport) {
      return (candidate as BackendNextTokenScoringSupport)
          .supportsNextTokenScoring;
    }
    return candidate is BackendNextTokenScoring;
  }

  /// Evaluates [prompt] and returns the log-probabilities of the token that
  /// would follow it.
  ///
  /// The result holds one entry per id in [candidates], in the same order,
  /// and the [topK] most probable tokens. Values are a softmax over the raw
  /// logits; sampling settings do not apply. Reading the probabilities of
  /// answer-letter tokens after a multiple-choice prompt turns an LLM into a
  /// classifier.
  ///
  /// [prompt] is tokenized like a [generate] prompt: special-token text is
  /// parsed and the model's BOS token is added unless the prompt starts with
  /// it. Apply the chat template first for an instruction-tuned model. When
  /// [reusePromptPrefix] is true, a prefix shared with the previous prompt on
  /// this context is not evaluated again.
  ///
  /// A call made while a generation runs waits for it to finish.
  ///
  /// Throws [ArgumentError] for an empty [prompt], a negative token id or
  /// [topK], or when both [candidates] and [topK] ask for nothing;
  /// [RangeError] for a token id or [topK] beyond the vocabulary; and
  /// [LlamaUnsupportedException] when [supportsNextTokenScoring] is false
  /// or the loaded model has a Clef decision head.
  Future<LlamaNextTokenScores> scoreNextToken(
    String prompt, {
    List<int> candidates = const [],
    int topK = 0,
    bool reusePromptPrefix = GenerationParams.defaultReusePromptPrefix,
  }) async {
    _ensureReady();
    if (prompt.isEmpty) {
      throw ArgumentError.value(prompt, 'prompt', 'must not be empty');
    }
    _checkScoringRequest(candidates, topK);
    final candidate = backend;
    final context = _contextHandle!;
    final epoch = _modelEpoch;
    final snapshot = List<int>.of(candidates);
    try {
      final decisionModel = await _decisionOnlyModelRequirements();
      _ensureDecisionProbeEpoch(epoch);
      decisionModel?.rejectAutoregressiveDecoding('Next-token scoring');
      if (!supportsNextTokenScoring) {
        throw LlamaUnsupportedException(
          'Next-token scoring is not supported by the active backend.',
        );
      }
      return await _contextCall(
        () => (candidate as BackendNextTokenScoring).scoreNextToken(
          context,
          prompt,
          candidates: snapshot,
          topK: topK,
          reusePromptPrefix: reusePromptPrefix,
        ),
      );
    } on UnsupportedError catch (error) {
      throw _unsupportedBackendOperation('Next-token scoring', error);
    }
  }

  /// Whether the active backend reports [scoreNextTokenFromTokens] support.
  ///
  /// Only native llama.cpp supports it among the built-in backends.
  bool get supportsTokenPromptScoring {
    final candidate = backend;
    return candidate is BackendTokenPromptScoring &&
        (candidate as BackendTokenPromptScoring).supportsTokenPromptScoring;
  }

  /// Scores like [scoreNextToken], but evaluates exactly [promptTokens].
  ///
  /// The IDs are copied when called and must belong to the loaded model's
  /// vocabulary. Supply any BOS or other special IDs the prompt needs: none is
  /// added, and no text is tokenized. [candidates], [topK] and
  /// [reusePromptPrefix] work as in [scoreNextToken]; a reused prefix is
  /// matched by ID.
  ///
  /// Throws [LlamaArgumentException] for empty [promptTokens] or an ID outside
  /// the vocabulary, [LlamaContextException] when the prompt exceeds the
  /// context, the [scoreNextToken] errors for [candidates] and [topK], and
  /// [LlamaUnsupportedException] when [supportsTokenPromptScoring] is false,
  /// the model is not a decoder-only model, or it has a Clef decision head.
  Future<LlamaNextTokenScores> scoreNextTokenFromTokens(
    List<int> promptTokens, {
    List<int> candidates = const [],
    int topK = 0,
    bool reusePromptPrefix = GenerationParams.defaultReusePromptPrefix,
  }) async {
    _ensureReady();
    if (promptTokens.isEmpty) {
      throw LlamaArgumentException(
        'The token prompt must contain at least one ID.',
        name: 'promptTokens',
      );
    }
    _checkScoringRequest(candidates, topK);
    final candidate = backend;
    final context = _contextHandle!;
    final epoch = _modelEpoch;
    final prompt = List<int>.of(promptTokens);
    final snapshot = List<int>.of(candidates);
    try {
      final decisionModel = await _decisionOnlyModelRequirements();
      _ensureDecisionProbeEpoch(epoch);
      decisionModel?.rejectAutoregressiveDecoding('Next-token scoring');
      if (!supportsTokenPromptScoring) {
        throw LlamaUnsupportedException(
          'The active backend does not support token prompt scoring '
          '(scoreNextTokenFromTokens). Built-in support requires native '
          'llama.cpp with a decoder-only model.',
        );
      }
      return await _contextCall(
        () => (candidate as BackendTokenPromptScoring).scoreNextTokenFromTokens(
          context,
          prompt,
          candidates: snapshot,
          topK: topK,
          reusePromptPrefix: reusePromptPrefix,
        ),
      );
    } on UnsupportedError catch (error) {
      throw _unsupportedBackendOperation('Token prompt scoring', error);
    }
  }

  void _checkScoringRequest(List<int> candidates, int topK) {
    for (final token in candidates) {
      if (token < 0) {
        throw ArgumentError.value(token, 'candidates', 'must not be negative');
      }
    }
    if (topK < 0) {
      throw ArgumentError.value(topK, 'topK', 'must not be negative');
    }
    if (candidates.isEmpty && topK == 0) {
      throw ArgumentError('Pass candidates, a positive topK, or both.');
    }
  }

  // ============================================================
  // STATE PERSISTENCE
  // ============================================================

  /// Whether the active backend reports state save/load support.
  ///
  /// Supported native llama.cpp backends persist to disk. WebGPU backends report
  /// support only after the active JavaScript bridge exposes the `stateSaveFile`
  /// and `stateLoadFile` APIs introduced in bridge assets `v0.1.15`; older or
  /// custom bridge assets report false and calls throw
  /// [LlamaUnsupportedException] before reaching the bridge.
  bool get supportsStatePersistence {
    final candidate = backend;
    if (candidate is BackendStatePersistenceSupport) {
      return (candidate as BackendStatePersistenceSupport)
          .supportsStatePersistence;
    }
    return candidate is BackendStatePersistence;
  }

  /// Persists the KV-cache state of the loaded model to [path] together
  /// with [tokens] — the token sequence the current state was produced
  /// from. A later [stateLoadFile] call restores the KV cache so native
  /// text inference can reuse a matching prompt prefix.
  ///
  /// This API does not guarantee an exact generation checkpoint. On native
  /// llama.cpp, live logits and sampler/RNG state are not saved. This backend
  /// re-evaluates the final token when
  /// resuming the exact saved prompt with prefix reuse enabled. Scores and
  /// continuation may differ from evaluating the full prompt because the
  /// evaluation batch shape changes.
  ///
  /// With automatic prompt batching, restore is equal within numerical
  /// tolerance, not bit-exact: next-token probabilities may differ slightly
  /// and greedy continuations can change, as with any llama.cpp batch-shape
  /// change.
  ///
  /// File format is whatever llama.cpp emits — opaque, not portable
  /// across builds, and tied to the same model used at save time.
  ///
  /// Native llama.cpp throws [LlamaStateException] for non-empty [tokens]
  /// after a context shift or a state load without tokens. A full memory
  /// clear or loading a state with tokens allows token metadata again.
  ///
  /// Returns true on success.
  Future<bool> stateSaveFile(String path, {required List<int> tokens}) async {
    _ensureReady();
    final persistence = await _resolveStatePersistence();
    try {
      return await persistence.stateSaveFile(_contextHandle!, path, tokens);
    } on UnsupportedError catch (error) {
      throw _unsupportedBackendOperation('State persistence', error);
    }
  }

  /// Restores a previously saved state from [path]. [tokenCapacity]
  /// caps how many tokens to read back; passing the loaded model's
  /// `n_ctx` is a safe default.
  /// For a ready, idle native llama.cpp context, a capacity outside
  /// 1..context size throws [LlamaArgumentException] without invalidating it.
  ///
  /// Returns the token sequence the saved state was originally produced
  /// from. This API restores the native KV cache only — callers that use
  /// [ChatSession] must persist and reconstruct the chat message history
  /// separately (e.g. on disk), since [ChatSession.addMessage] takes
  /// [LlamaChatMessage] objects, not raw token ids. The returned token
  /// list is exposed mainly for diagnostics and for callers driving the
  /// engine at the raw prompt level. The saved token list must correspond to
  /// the evaluated state. Native llama.cpp does not restore live logits or
  /// sampler/RNG state.
  ///
  /// On native llama.cpp, set `reusePromptPrefix: false` on the subsequent
  /// [scoreNextToken] or [GenerationParams] to explicitly evaluate the full
  /// prompt instead of reusing restored KV. This pays the prompt-evaluation
  /// cost again and is not an exact sampler-resume guarantee.
  Future<StateLoadResult> stateLoadFile(
    String path, {
    required int tokenCapacity,
  }) async {
    _ensureReady();
    final persistence = await _resolveStatePersistence();
    try {
      return await persistence.stateLoadFile(
        _contextHandle!,
        path,
        tokenCapacity,
      );
    } on UnsupportedError catch (error) {
      throw _unsupportedBackendOperation('State persistence', error);
    }
  }

  /// Whether the active backend provides [stateSaveBytes] and [stateLoadBytes].
  ///
  /// Supported by native llama.cpp and Web bridges with both byte methods
  /// (assets v0.1.15+). Web support is reported after a model loads. Use
  /// assets v0.1.69+ for truncation checks and v0.1.103+ for [stateIdentity].
  bool get supportsStateBytesPersistence {
    final candidate = backend;
    return candidate is BackendStateBytesPersistence &&
        (candidate as BackendStateBytesPersistence)
            .supportsStateBytesPersistence;
  }

  /// Exports the loaded model's KV cache as opaque llama.cpp session bytes.
  /// The format matches [stateSaveFile].
  ///
  /// A call during text generation waits and saves the resulting state. A call
  /// made before the first token can run ahead of that generation, so normally
  /// call when idle. [tokens] must be exactly the evaluated token
  /// sequence represented by the cache. Mismatched metadata can produce wrong
  /// output on resume without a runtime error.
  ///
  /// These bytes contain the conversation and are unencrypted. Persist them
  /// only with opt-in. Native uses private temporary storage. An interrupted
  /// process can leave the file behind. Use [stateSaveFile] to choose its path.
  ///
  /// Throws [LlamaUnsupportedException] if the runtime lacks byte support,
  /// [LlamaContextException] if no model is loaded, or [LlamaStateException]
  /// if the engine is disposed or cannot save the state.
  Future<Uint8List> stateSaveBytes({required List<int> tokens}) async {
    _ensureReady();
    final persistence = _stateBytesPersistence;
    if (persistence == null) throw await _stateBytesUnsupported();
    final epoch = _modelEpoch;
    final context = _contextHandle!;
    try {
      final result = await persistence.stateSaveBytes(context, List.of(tokens));
      _checkStateBytesContext(epoch, context);
      return result;
    } on UnsupportedError catch (error) {
      throw _unsupportedBackendOperation('State byte persistence', error);
    }
  }

  /// Restores the KV cache from a previous [stateSaveBytes] or [stateSaveFile].
  ///
  /// A call during text generation waits, then replaces the resulting state. A
  /// call made before the first token can run ahead of that generation, so
  /// normally call when idle.
  ///
  /// [tokenCapacity] defaults to the live context size. Empty [bytes] or
  /// capacity outside 1..context size throws [LlamaArgumentException].
  /// The caller keeps ownership of [bytes].
  ///
  /// Before loading a stored snapshot, compare its [stateIdentity] and a
  /// digest of the model, adapters and projector with the active ones.
  /// llama.cpp does not detect corrupted bytes inside the payload. Verify
  /// the snapshot's integrity in the application before loading it.
  ///
  /// Restore [ChatSession] messages separately. The bytes do not restore
  /// logits or sampler state. Backend and context errors match
  /// [stateSaveBytes]. If restoration fails, evaluate the prompt again.
  Future<StateLoadResult> stateLoadBytes(
    Uint8List bytes, {
    int? tokenCapacity,
  }) async {
    _ensureReady();
    if (bytes.isEmpty) {
      throw LlamaArgumentException(
        'State bytes must not be empty.',
        name: 'bytes',
      );
    }
    if (tokenCapacity != null && tokenCapacity <= 0) {
      throw LlamaArgumentException(
        'tokenCapacity must be positive.',
        name: 'tokenCapacity',
        invalidValue: tokenCapacity,
      );
    }
    final persistence = _stateBytesPersistence;
    if (persistence == null) throw await _stateBytesUnsupported();
    final epoch = _modelEpoch;
    final context = _contextHandle!;
    try {
      final result = await persistence.stateLoadBytes(
        context,
        bytes,
        tokenCapacity,
      );
      _checkStateBytesContext(epoch, context);
      return result;
    } on UnsupportedError catch (error) {
      throw _unsupportedBackendOperation('State byte persistence', error);
    }
  }

  BackendStateBytesPersistence? get _stateBytesPersistence =>
      supportsStateBytesPersistence
      ? backend as BackendStateBytesPersistence
      : null;

  void _checkStateBytesContext(int epoch, int context) {
    _throwIfDisposed();
    if (_modelEpoch != epoch || _contextHandle != context) {
      throw LlamaStateException(
        'Model changed while state persistence was in progress.',
      );
    }
  }

  Future<LlamaUnsupportedException> _stateBytesUnsupported() async {
    final loadedRuntime = runtime;
    final webBridge =
        const bool.fromEnvironment('dart.library.js_interop') &&
        loadedRuntime == LlamaRuntime.llamaCpp;
    var name = '';
    try {
      name = (await backend.getBackendName()).toLowerCase();
    } catch (_) {}
    final guidance = switch (name) {
      _
          when loadedRuntime == LlamaRuntime.liteRtLm ||
              name.contains('litert-lm') =>
        ' LiteRT-LM does not expose KV-cache save/load.',
      _ when webBridge || name.contains('webgpu') || name.contains('web gpu') =>
        ' WebGPU needs stateSaveBytes/stateLoadBytes (bridge assets v0.1.15+). '
            'Run dart run llamadart:web_setup.',
      _ => '',
    };
    return LlamaUnsupportedException(
      'State byte persistence is not supported by the active backend.$guidance',
    );
  }

  /// The identity of the state [stateSaveFile] writes and [stateLoadFile]
  /// reads on the loaded model's context.
  ///
  /// [stateLoadFile] checks the file's llama.cpp magic, session version and
  /// KV cache layout, but not the runtime build that wrote it or its RoPE
  /// settings. Store this identity with a state file, and before loading a
  /// file that another process saved, check that the stored identity
  /// [LlamaStateIdentity.matches] the loading engine's. Store a digest of the
  /// model file, its adapters and projector with it too: the identity does
  /// not name the model. A matching file can still fail to load, for
  /// example when flash attention `auto` resolves differently on another
  /// device; handle [LlamaStateException] by evaluating the prompt again.
  ///
  /// Supported by native llama.cpp with `llamadart-native` `v0.7.0-3` or newer
  /// and by the WebGPU bridge with `llama-web-bridge-assets` `v0.1.103+`. A Web
  /// identity identifies the Wasm core and compares with other Web identities.
  /// Throws [LlamaUnsupportedException] for LiteRT-LM,
  /// custom backends without [BackendStateIdentity], and older or custom
  /// runtimes that lack state persistence or a build identity.
  Future<LlamaStateIdentity> stateIdentity() async {
    _ensureReady();
    await _resolveStatePersistence();
    final candidate = backend;
    if (candidate is! BackendStateIdentity) {
      throw LlamaUnsupportedException(_stateIdentityUnsupportedMessage);
    }
    try {
      return await (candidate as BackendStateIdentity).stateIdentity(
        _contextHandle!,
      );
    } on UnsupportedError catch (error) {
      throw _unsupportedBackendOperation('State identity', error);
    }
  }

  static const String _stateIdentityUnsupportedMessage =
      'State identity is not supported by the active backend: it needs a '
      'runtime that reports its own build. Use native llama.cpp with '
      'llamadart-native v0.7.0-3 or newer, the WebGPU bridge with '
      'llama-web-bridge-assets v0.1.103+, or a custom backend '
      'that implements BackendStateIdentity.';

  Future<BackendStatePersistence> _resolveStatePersistence() async {
    final candidate = backend;
    if (candidate is BackendStatePersistenceSupport &&
        !(candidate as BackendStatePersistenceSupport)
            .supportsStatePersistence) {
      throw LlamaUnsupportedException(
        await _statePersistenceUnsupportedMessage(),
      );
    }
    if (candidate is BackendStatePersistence) {
      return candidate as BackendStatePersistence;
    }
    throw LlamaUnsupportedException(
      'State persistence is not supported by the active backend.',
    );
  }

  Future<String> _statePersistenceUnsupportedMessage() async {
    String backendName = '';
    try {
      backendName = await backend.getBackendName();
    } catch (_) {
      // Fall back to the generic message when backend diagnostics are not
      // available on the active runtime.
    }

    final normalizedBackendName = backendName.toLowerCase();
    if (normalizedBackendName.contains('litert-lm')) {
      return 'State persistence is not supported by the active LiteRT-LM '
          'backend because the LiteRT-LM APIs exposed through llamadart do not '
          'provide KV-cache save/load yet.';
    }
    if (normalizedBackendName.contains('webgpu') ||
        normalizedBackendName.contains('web gpu')) {
      return 'State persistence is not supported by the active backend. '
          'For WebGPU, use bridge assets that expose '
          'stateSaveFile/stateLoadFile (v0.1.15 or newer).';
    }
    return 'State persistence is not supported by the active backend.';
  }

  // ============================================================
  // MODEL INTROSPECTION
  // ============================================================

  /// Retrieves all available metadata from the loaded model.
  ///
  /// On native llama.cpp and on the Web with bridge assets v0.1.95+,
  /// `tokenizer.ggml.bos_token` and `tokenizer.ggml.eos_token` hold the
  /// vocabulary's BOS and EOS token text as llama.cpp resolves it for a chat
  /// template (including its default ids for a vocabulary that sets none),
  /// empty when the id is negative or has no piece text. On the Web,
  /// `tokenizer.ggml.add_bos_token` (`"true"` or `"false"`) is the effective
  /// add-BOS setting. Older assets omit the BOS and EOS keys and report
  /// `add_bos_token` only when the GGUF stores it.
  ///
  /// On native LiteRT-LM, `tokenizer.chat_template` is the template the
  /// runtime renders for text-only chats: the bundle's embedded template, or
  /// the built-in or [ModelParams.chatTemplate] template for Qwen3 text
  /// bundles. When llamadart detects the chat format and parses output with
  /// another template, that one is `llamadart.chat_template.parsing`; read it
  /// first to detect the format the way [create] does. A bundle whose family
  /// has no built-in template, loaded without [ModelParams.chatTemplate],
  /// reports no template.
  Future<Map<String, String>> getMetadata() async {
    if (!_isReady || _modelHandle == null) {
      return <String, String>{};
    }
    final epoch = _modelEpoch;
    final metadata = await backend.modelMetadata(_modelHandle!);
    if (epoch == _modelEpoch) {
      _cachedModelMetadata = Map<String, String>.from(metadata);
    }
    return metadata;
  }

  /// Returns the actual context size being used by the current session.
  Future<int> getContextSize() async {
    if (_isReady && _contextHandle != null) {
      final size = await backend.getContextSize(_contextHandle!);
      if (size > 0) return size;
    }
    final meta = await getMetadata();
    // Try common context length keys in metadata
    final ctx =
        meta['llm.context_length'] ??
        meta['llama.context_length'] ??
        meta['model.context_length'] ??
        meta['n_ctx'] ??
        "0";
    return int.tryParse(ctx) ?? 0;
  }

  /// Whether a multimodal projector is loaded.
  bool get hasMultimodalProjector => _mmContextHandle != null;

  /// Whether the loaded model takes image input, as
  /// [LlamaEngineCapabilities.supportsVision] of [capabilities] reports it.
  ///
  /// False when no model is loaded, after [dispose], and when the model
  /// loads or unloads during the probe. Throws
  /// [LlamaBackendInitializationException] if the default desktop LiteRT-LM
  /// runtime is missing.
  Future<bool> get supportsVision async => (await _loadedMediaSupport()).vision;

  /// Whether the loaded model takes audio input, as
  /// [LlamaEngineCapabilities.supportsAudio] of [capabilities] reports it.
  ///
  /// False when no model is loaded, after [dispose], and when the model
  /// loads or unloads during the probe. Throws
  /// [LlamaBackendInitializationException] if the default desktop LiteRT-LM
  /// runtime is missing.
  Future<bool> get supportsAudio async => (await _loadedMediaSupport()).audio;

  Future<({bool vision, bool audio})> _loadedMediaSupport() async {
    const none = (vision: false, audio: false);
    final epoch = _modelEpoch;
    if (!_isLoadedAt(epoch)) return none;
    try {
      final media = await _mediaSupport();
      return _isLoadedAt(epoch) ? media : none;
    } catch (_) {
      if (!_isLoadedAt(epoch)) return none;
      rethrow;
    }
  }

  /// Whether the active backend reports video support for the loaded model
  /// and multimodal projector via [BackendVideoRuntimeSupport].
  ///
  /// The built-in desktop llama.cpp probe checks the runtime, projector and
  /// whether `ffmpeg` and `ffprobe` are on PATH. It does not launch either
  /// tool, so permission errors can still occur at generation time.
  Future<bool> get supportsVideo async {
    final epoch = _modelEpoch;
    final mmHandle = _mmContextHandle;
    final candidate = backend;
    if (!_isLoadedAt(epoch) ||
        mmHandle == null ||
        runtime == LlamaRuntime.liteRtLm ||
        candidate is! BackendVideoRuntimeSupport) {
      return false;
    }
    try {
      final supported = await (candidate as BackendVideoRuntimeSupport)
          .supportsVideoRuntime(mmHandle);
      return supported == true &&
          _isLoadedAt(epoch) &&
          _mmContextHandle == mmHandle;
    } catch (_) {
      return false;
    }
  }

  Future<void> _rejectUnsupportedVideoInput(
    Iterable<LlamaContentPart> parts,
  ) async {
    if (!parts.any((part) => part is LlamaVideoContent)) return;

    if (runtime == LlamaRuntime.liteRtLm) {
      throw LlamaUnsupportedException(
        const bool.fromEnvironment('dart.library.js_interop')
            ? 'LiteRT-LM Web does not accept video parts. '
                  'For video, use desktop llama.cpp with a vision projector '
                  'and FFmpeg. To stay on Web, use the llama.cpp WebGPU bridge '
                  'with a vision projector and send extracted image frames.'
            : 'LiteRT-LM video input is not supported through llamadart. '
                  'Extract image frames and send them in a chat message with '
                  'a vision-capable LiteRT-LM bundle.',
      );
    }
    final candidate = backend;
    if (candidate is! BackendVideoRuntimeSupport) {
      throw LlamaUnsupportedException(
        'Video input is not supported by the active backend. '
        'Use desktop llama.cpp with a vision projector, or extract and send '
        'image frames on a backend with image support.',
      );
    }
    final mmHandle = _mmContextHandle;
    if (mmHandle == null) {
      throw LlamaUnsupportedException(
        'Video input requires a loaded multimodal projector.',
      );
    }
    bool? supported;
    try {
      supported = await (candidate as BackendVideoRuntimeSupport)
          .supportsVideoRuntime(mmHandle);
    } on LlamaUnsupportedException {
      rethrow;
    } catch (_) {
      // Third-party backends can fail an optional capability query.
    }
    if (supported != true) {
      throw LlamaUnsupportedException(
        'The active backend could not confirm video input support for the '
        'loaded projector. For example, built-in desktop llama.cpp requires '
        'a vision projector and ffmpeg and ffprobe on PATH.',
      );
    }
  }

  /// Returns the optional [GenerationParams] controls that the loaded model's
  /// runtime applies.
  ///
  /// Native llama.cpp reports thinking-budget control only when its runtime
  /// exports the reasoning-budget API. Its MTP strategy supports an external
  /// draft model; in-file MTP requires a model with an MTP head and
  /// [ModelParams.loadMtp]. Other draft strategies require a draft model.
  /// LiteRT-LM supports speculative decoding for
  /// [SpeculativeDecodingStrategy.backendDefault] and
  /// [SpeculativeDecodingStrategy.mtp] on a drafter-bearing bundle. LiteRT-LM
  /// WebGPU requires [ModelParams.loadMtp] at load and a passing drafter probe.
  /// Web llama.cpp applies the controls its bridge assets
  /// report. Each of these runtimes rejects a non-default value of a control
  /// it does not apply with [LlamaUnsupportedException]. Every control is
  /// `false`, and no speculative strategy is reported, before a model loads
  /// and on a backend that does not implement
  /// [BackendGenerationCapabilitiesSupport].
  ///
  /// Since `capabilities` was added, native LiteRT-LM reports
  /// [BackendGenerationCapabilities.streamBatching] as true and no
  /// speculative strategy for a bundle that declares no speculative drafter.
  @Deprecated('Use capabilities, which reports these controls and the rest.')
  Future<BackendGenerationCapabilities> get backendGenerationCapabilities =>
      _generationCapabilities();

  Future<BackendGenerationCapabilities> _generationCapabilities() async {
    final candidate = backend;
    if (!_isReady ||
        _modelHandle == null ||
        candidate is! BackendGenerationCapabilitiesSupport) {
      return const BackendGenerationCapabilities(
        presencePenalty: false,
        minP: false,
        thinkingBudget: false,
      );
    }
    return (candidate as BackendGenerationCapabilitiesSupport)
        .generationCapabilities();
  }

  LlamaCompletionChunk _withTokenLogprobs(
    LlamaCompletionChunk chunk,
    List<LlamaGeneratedTokenLogprobs> logprobs,
  ) {
    if (logprobs.isEmpty || chunk.choices.isEmpty) return chunk;
    final choice = chunk.choices.first;
    return LlamaCompletionChunk(
      id: chunk.id,
      object: chunk.object,
      created: chunk.created,
      model: chunk.model,
      choices: [
        LlamaCompletionChunkChoice(
          index: choice.index,
          delta: choice.delta,
          finishReason: choice.finishReason,
          logprobs: logprobs,
        ),
        ...chunk.choices.skip(1),
      ],
      usage: chunk.usage,
    );
  }

  GenerationParams _snapshotLogitBias(GenerationParams params) =>
      params.logitBias.isEmpty
      ? params
      : params.copyWith(logitBias: Map.unmodifiable(params.logitBias));

  Future<void> _checkSamplerControls(
    GenerationParams params,
    Set<SamplerControl> requested,
    int requestEpoch,
  ) async {
    final candidate = backend;
    final capabilities = await _generationCapabilities();
    if (_modelEpoch != requestEpoch) {
      throw LlamaStateException('The model changed during generation setup.');
    }
    final missing = requested.difference(capabilities.samplerControls);
    if (missing.isEmpty) return;
    final backendName = await _backendNameOf(candidate);
    throw LlamaUnsupportedException(
      unsupportedSamplerControlsMessage(
        params,
        backendName,
        missing,
        requirement: capabilities.samplerControlsRequirement,
      ),
    );
  }

  Future<String> _backendNameOf(LlamaBackend candidate) async {
    try {
      return await candidate.getBackendName();
    } catch (_) {
      return candidate.runtimeType.toString();
    }
  }

  /// Rejects an out-of-range [GenerationParams.topLogprobs], or one the
  /// loaded runtime does not report, before the request reaches the backend.
  Future<void> _checkTokenLogprobs(
    GenerationParams params,
    int requestEpoch,
  ) async {
    final top = params.topLogprobs;
    if (top == null) return;
    if (top < 0 || top > GenerationParams.maxTopLogprobs) {
      throw LlamaArgumentException(
        'GenerationParams.topLogprobs must be between 0 and '
        '${GenerationParams.maxTopLogprobs}.',
        name: 'topLogprobs',
        invalidValue: top,
      );
    }
    final candidate = backend;
    final capabilities = await _generationCapabilities();
    if (_modelEpoch != requestEpoch) {
      throw LlamaStateException('The model changed during generation setup.');
    }
    if (capabilities.tokenLogprobs &&
        candidate is BackendTokenLogprobsReporting) {
      return;
    }
    final requirement =
        capabilities.tokenLogprobsRequirement ??
        'Token log-probabilities are available on native llama.cpp and '
            'compatible WebGPU bridge assets v0.1.112+.';
    throw LlamaUnsupportedException(
      '${await _backendNameOf(candidate)} does not support '
      'GenerationParams.topLogprobs. $requirement',
    );
  }

  Future<void> _checkContextShift(
    GenerationParams params,
    int requestEpoch,
  ) async {
    final candidate = backend;
    final supported = (await _generationCapabilities()).contextShift;
    if (_modelEpoch != requestEpoch) {
      throw LlamaStateException('The model changed during generation setup.');
    }
    if (!supported) {
      rejectUnsupportedContextShift(params, await _backendNameOf(candidate));
    }
  }

  BackendDecision _decisionBackend() {
    final candidate = backend;
    if (candidate is! BackendDecision) {
      throw LlamaUnsupportedException(
        'The active backend does not expose decision models.',
      );
    }
    return candidate as BackendDecision;
  }

  // ============================================================
  // LORA MANAGEMENT
  // ============================================================

  /// Dynamically loads or updates a LoRA adapter's scale.
  ///
  /// [path] is a local file, or a URL on WebGPU, that the backend loads as
  /// written.
  @Deprecated(
    'Use setLoraSource with ModelSource.path(path), or another ModelSource '
    'to download the adapter. This method will be removed in a future '
    'release.',
  )
  Future<void> setLora(String path, {double scale = 1.0}) async {
    _ensureReady();
    final lora = _loraBackend();
    try {
      await lora.setLoraAdapter(_contextHandle!, path, scale);
    } on UnsupportedError catch (error) {
      throw _unsupportedBackendOperation('LoRA adapters', error);
    }
  }

  /// Applies the LoRA adapter at [source] with [scale], or changes the scale
  /// of an adapter already applied from [source].
  ///
  /// [source] resolves as in [setModel]: [modelResolver] resolves it, and on
  /// file-backed backends [modelDownloadManager] checks a local file, or
  /// downloads a remote one with [download] into the model cache, resuming
  /// an interrupted download and reusing a cached file, reporting to
  /// [onProgress]. [download]'s cancel token stops the download. On
  /// URL-loading backends (WebGPU) the runtime fetches [source] itself, a
  /// local path as a URL relative to the document or a `blob:` URL, and
  /// options that need the package-managed download manager throw
  /// [LlamaUnsupportedException], as for [loadMultimodalProjectorSource].
  ///
  /// Remove the adapter with [removeLoraSource] and the same [source].
  /// Setting [source] again with options that resolve it to another file,
  /// such as another cache directory, replaces the adapter applied from it.
  ///
  /// Throws [LlamaContextException] when no model is loaded,
  /// [LlamaUnsupportedException] when the backend has no runtime LoRA API or
  /// cannot load [source] as described above, [LlamaStateException] when
  /// [download]'s cancel token cancels the download or the model is
  /// unloaded before the adapter applies (unloading also stops the
  /// download), and what the download manager throws for a missing file or
  /// a failed download.
  Future<void> setLoraSource(
    ModelSource source, {
    double scale = 1.0,
    ModelLoadOptions download = ModelLoadOptions.defaults,
    ModelDownloadProgressCallback? onProgress,
  }) async {
    _ensureReady();
    if (runtime == LlamaRuntime.liteRtLm) {
      throw LlamaUnsupportedException(
        'LiteRT-LM has no runtime LoRA adapter API, so the adapter is not '
        'downloaded.',
      );
    }
    final lora = _loraBackend();
    final epoch = _modelEpoch;
    bool unloaded() => _modelEpoch != epoch;
    var options = download;
    if (!backend.supportsUrlLoading) {
      final callerToken = download.cancelToken;
      options = _withCancelToken(
        download,
        _LinkedCancelToken([
          unloaded,
          if (callerToken != null) () => callerToken.isCancelled,
        ]),
      );
    }
    final String location;
    try {
      location = await _resolveAuxiliarySource(
        source,
        options: options,
        onProgress: onProgress,
        assetType: 'LoRA adapter',
      );
    } on Object {
      if (unloaded()) throw _loraModelChanged();
      rethrow;
    }
    if (download.cancelToken?.isCancelled ?? false) {
      throw LlamaStateException('LoRA adapter loading was cancelled.');
    }
    if (unloaded()) throw _loraModelChanged();
    _ensureReady();
    final previous = _loraLocations[_loraKey(source)];
    // Another spelling of the applied file only changes its scale; backends
    // key adapters by their own spelling and would apply or drop it twice.
    final sameFile =
        previous != null &&
        _normalizeLoraPath(previous) == _normalizeLoraPath(location);
    final target = sameFile ? previous : location;
    try {
      await lora.setLoraAdapter(_contextHandle!, target, scale);
      _loraLocations[_loraKey(source)] = target;
      if (previous != null && previous != target) {
        await lora.removeLoraAdapter(_contextHandle!, previous);
      }
    } on UnsupportedError catch (error) {
      throw _unsupportedBackendOperation('LoRA adapters', error);
    }
  }

  static final RegExp _windowsPath = RegExp(r'^([A-Za-z]:[\\/]|\\\\)');

  // Aliases of one file (`/a/./b`, `/a//b`, `/c/../a/b`) must share a key.
  static String _loraKey(ModelSource source) {
    final path = source.path;
    if (source.kind != ModelSourceKind.path || path == null) {
      return source.canonicalKey;
    }
    return 'path:${_normalizeLoraPath(path)}';
  }

  static String _normalizeLoraPath(String path) =>
      (_windowsPath.hasMatch(path) ? p.windows : p.posix).normalize(path);

  static LlamaStateException _loraModelChanged() => LlamaStateException(
    'The model was unloaded while its LoRA adapter loaded, so the adapter '
    'was not applied.',
  );

  /// Removes a specific LoRA adapter from the active session.
  @Deprecated(
    'Use removeLoraSource with the ModelSource the adapter was set from. '
    'This method will be removed in a future release.',
  )
  Future<void> removeLora(String path) async {
    _ensureReady();
    final lora = _loraBackend();
    try {
      await lora.removeLoraAdapter(_contextHandle!, path);
    } on UnsupportedError catch (error) {
      throw _unsupportedBackendOperation('LoRA adapters', error);
    }
  }

  /// Removes the LoRA adapter applied from [source], by [setLoraSource] or
  /// [ModelParams.loras]. Does nothing when no adapter from [source] is
  /// applied.
  Future<void> removeLoraSource(ModelSource source) async {
    _ensureReady();
    final applied = _loraLocations[_loraKey(source)];
    final location = applied ?? source.path;
    if (location == null) return;
    // Only the deprecated setLora applies an untracked path, and a backend
    // without a runtime LoRA API rejects it.
    final candidate = backend;
    if (candidate is! BackendLoraSupport) {
      if (applied == null) return;
      throw _missingBackendCapability('LoRA adapters', 'BackendLoraSupport');
    }
    try {
      await (candidate as BackendLoraSupport).removeLoraAdapter(
        _contextHandle!,
        location,
      );
    } on UnsupportedError catch (error) {
      if (applied == null) return;
      throw _unsupportedBackendOperation('LoRA adapters', error);
    } on LlamaUnsupportedException {
      if (applied == null) return;
      rethrow;
    }
    _loraLocations.remove(_loraKey(source));
  }

  /// [params] with every [LoraAdapterConfig.source] of [ModelParams.loras]
  /// resolved as [setLoraSource] resolves it, with the adapter's own
  /// [LoraAdapterConfig.download], or else only the non-secret parts of the
  /// model load's [options]. Records where each adapter resolved in
  /// [locations], keyed by [_loraKey] of its source (a path configuration
  /// under its [ModelSource.path]), which the caller keeps once the model
  /// loads.
  ///
  /// Throws [LlamaUnsupportedException] before any adapter resolves when the
  /// backend can load the [model] file or URL, declared as [format], only
  /// in LiteRT-LM, and LiteRT-LM cannot take the adapters.
  Future<ModelParams> _resolveLoraSources(
    ModelParams params,
    ModelLoadOptions options,
    Map<String, String> locations, {
    required String model,
    required ModelFormat? format,
  }) async {
    await _checkLiteRtLmLoras(params, model, format);
    final resolved = <LoraAdapterConfig>[];
    for (final lora in params.loras) {
      final source = lora.source;
      if (source == null) {
        if (lora.path.isNotEmpty) {
          locations[_loraKey(ModelSource.path(lora.path))] = lora.path;
        }
        resolved.add(lora);
        continue;
      }
      final location = await _resolveAuxiliarySource(
        source,
        options: _loraDownloadOptions(source, lora.download, options),
        assetType: 'LoRA adapter',
      );
      locations[_loraKey(source)] = location;
      resolved.add(resolvedLoraAdapterConfig(location, lora.scale));
    }
    if (params.loras.every((lora) => lora.source == null)) return params;
    return params.copyWith(loras: resolved);
  }

  // Mirrors the LiteRT-LM load checks, so an adapter that load would reject
  // is not downloaded or resolved first.
  Future<void> _checkLiteRtLmLoras(
    ModelParams params,
    String model,
    ModelFormat? format,
  ) async {
    final loras = params.loras;
    if (loras.every((lora) => lora.source == null)) return;
    final String? problem = _liteRtLmLoraProblem(params);
    if (problem == null) return;
    if (!await _loadsOnlyInLiteRtLm(model, format)) return;
    throw LlamaUnsupportedException(problem);
  }

  /// Why LiteRT-LM on this backend cannot take the adapters of [params], or
  /// null when it can.
  String? _liteRtLmLoraProblem(ModelParams params) {
    final loras = params.loras;
    if (backend.supportsUrlLoading) {
      return 'LiteRT-LM on the Web takes no LoRA adapter, but '
          'ModelParams.loras has ${loras.length}, so no adapter was resolved. '
          'Load a GGUF model in llama.cpp to apply adapters.';
    }
    if (params.liteRtLmEmbeddingEngine) {
      return 'LiteRT-LM embedding mode takes no LoRA adapter, so no adapter '
          'was downloaded. Leave loras empty with '
          '${liteRtLmOptionName(params, 'liteRtLmEmbeddingEngine')}.';
    }
    final scales = {
      for (final lora in loras)
        if (lora.scale != 1.0) lora.scale,
    };
    if (loras.length <= 1 && scales.isEmpty) return null;
    final problems = [
      if (loras.length > 1) 'has ${loras.length} adapters',
      if (scales.isNotEmpty) 'sets scale ${scales.join(', ')}',
    ];
    return 'LiteRT-LM takes one LoRA adapter at scale 1.0, but '
        'ModelParams.loras ${problems.join(' and ')}, so no adapter was '
        'downloaded. Pass a single adapter with scale 1.0, or load a GGUF '
        'model in llama.cpp to stack adapters or set their scale.';
  }

  /// Whether the backend can load the [model] file or URL, declared as
  /// [format], only in LiteRT-LM. A backend that routes by model format
  /// loads it in LiteRT-LM, or fails, when [format] or the extension of
  /// [model] names a LiteRT-LM bundle, or when neither names a format and
  /// the backend detects a LiteRT-LM bundle in the file.
  Future<bool> _loadsOnlyInLiteRtLm(String model, ModelFormat? format) async {
    final candidate = backend;
    if (candidate is BackendModelFormatRouting) {
      final named = format ?? ModelFormat.fromPath(model);
      if (named != null) return named == ModelFormat.liteRtLm;
      if (candidate is! BackendModelFormatDetection) return false;
      final detector = candidate as BackendModelFormatDetection;
      return await detector.detectModelFormat(model) == ModelFormat.liteRtLm;
    }
    return candidate is BackendRuntimeIdentity &&
        (candidate as BackendRuntimeIdentity).runtime == LlamaRuntime.liteRtLm;
  }

  /// The download options of the [ModelParams.loras] adapter at [source]:
  /// its own [download] with the model load's cancel token linked, or
  /// without them only the cache policy and directory, resume, retries and
  /// cancel token of [load]. The model load's bearer token, headers and
  /// checksum belong to the model's host and file, never an adapter's.
  static ModelLoadOptions _loraDownloadOptions(
    ModelSource source,
    ModelLoadOptions? download,
    ModelLoadOptions load,
  ) {
    final loadToken = load.cancelToken;
    if (download != null) {
      final ownToken = download.cancelToken;
      if (loadToken == null || identical(ownToken, loadToken)) return download;
      return _withCancelToken(
        download,
        ownToken == null
            ? loadToken
            : _LinkedCancelToken([
                () => ownToken.isCancelled,
                () => loadToken.isCancelled,
              ]),
      );
    }
    if (source.isLocal) return ModelLoadOptions(cancelToken: loadToken);
    return ModelLoadOptions(
      cachePolicy: load.cachePolicy,
      cacheDirectory: load.cacheDirectory,
      cancelToken: loadToken,
      resume: load.resume,
      maxRetries: load.maxRetries,
    );
  }

  /// [params] with its [SpeculativeDecodingConfig.draftModel] resolved as
  /// [setLoraSource] resolves a source, or null when [request] is cancelled
  /// meanwhile. A model change during resolution throws [LlamaStateException].
  ///
  /// A draft model resolves once per loaded model, source, cache directory
  /// and checksum; later generations reuse its file.
  Future<GenerationParams?> _resolveDraftModel(
    GenerationParams params,
    GenerationRequest request,
  ) async {
    final config = params.speculativeDecodingConfig;
    if (config == null) return params;
    final source = config.draftModel;
    if (source == null) {
      // Download options apply only to the engine's own download; they can
      // hold credentials and a cancel token that must not reach a backend
      // or its worker isolate.
      return identical(config.draftModelDownload, ModelLoadOptions.defaults)
          ? params
          : params.copyWith(
              speculativeDecodingConfig: config.withDraftModelDownload(
                ModelLoadOptions.defaults,
              ),
            );
    }
    final download = config.draftModelDownload;
    if (source is WebModelSource) {
      _requireWebModelSourceBackend();
      if (runtime == LlamaRuntime.liteRtLm) {
        throw LlamaUnsupportedException(
          'A caller-held draft needs a llama.cpp GGUF target on the Web and '
          'matching bridge assets v0.1.106+. LiteRT-LM does not '
          'load external draft models.',
        );
      }
      _requireSingleWebFile(source, 'speculative draft model');
      rejectUnsupportedUrlBackendOptions(
        download,
        assetType: 'caller-held speculative draft model',
      );
      return params.copyWith(
        speculativeDecodingConfig: config.withDraftModel(source),
      );
    }
    final policy = download.cachePolicy;
    if (policy == ModelCachePolicy.noCache ||
        policy == ModelCachePolicy.refresh) {
      throw LlamaUnsupportedException(
        'SpeculativeDecodingConfig.draftModelDownload cannot use '
        'ModelCachePolicy.${policy.name}: a draft model resolves once per '
        'loaded model and generations reuse it. Use preferCached or '
        'cacheOnly.',
      );
    }
    final key = [
      source.canonicalKey,
      download.cachePolicy.name,
      download.cacheDirectory ?? '',
      download.sha256 ?? '',
    ].join('\n');
    var location = _draftLocations[key];
    if (location == null) {
      final epoch = _modelEpoch;
      void checkModelEpoch() {
        if (_modelEpoch != epoch) {
          throw LlamaStateException(
            'The model changed while resolving the speculative draft model. Retry the request with the loaded model.',
          );
        }
      }

      await _rejectUnsupportedDraftModel(config);
      checkModelEpoch();
      bool abandoned() => _modelEpoch != epoch || request.isCancelled();
      var options = download;
      if (!backend.supportsUrlLoading) {
        final callerToken = download.cancelToken;
        options = _withCancelToken(
          download,
          _LinkedCancelToken([
            abandoned,
            if (callerToken != null) () => callerToken.isCancelled,
          ]),
        );
      }
      try {
        location = await _resolveAuxiliarySource(
          source,
          options: options,
          assetType: 'speculative draft model',
        );
      } on Object {
        checkModelEpoch();
        if (request.isCancelled()) return null;
        rethrow;
      }
      checkModelEpoch();
      if (request.isCancelled()) return null;
      _draftLocations[key] = location;
    }
    // A URL-loading backend reads a local path as a URL relative to the
    // document, or a `blob:` URL, which only a path source can carry.
    final remote = backend.supportsUrlLoading ? Uri.tryParse(location) : null;
    final resolved =
        remote != null && (remote.isScheme('http') || remote.isScheme('https'))
        ? ModelSource.url(remote, fileName: source.fileName)
        : ModelSource.path(location);
    // The resolved file needs no download options, and the caller's bearer
    // token, headers and cancel token must not reach the backend or its
    // worker isolate.
    return params.copyWith(
      speculativeDecodingConfig: config.withDraftModel(resolved),
    );
  }

  /// Throws [LlamaUnsupportedException] before a draft model downloads when
  /// the active runtime could not use it: LiteRT-LM, which loads no external
  /// draft model, or a backend that does not report every strategy of
  /// [config].
  Future<void> _rejectUnsupportedDraftModel(
    SpeculativeDecodingConfig config,
  ) async {
    final candidate = backend;
    if (candidate is BackendRuntimeIdentity &&
        (candidate as BackendRuntimeIdentity).runtime ==
            LlamaRuntime.liteRtLm) {
      throw LlamaUnsupportedException(
        'LiteRT-LM cannot load an external speculative draft model, so '
        'SpeculativeDecodingConfig.draftModel is not downloaded. Leave it '
        'null.',
      );
    }
    if (candidate is! BackendGenerationCapabilitiesSupport) return;
    final supported =
        (await _generationCapabilities()).speculativeDecodingStrategies;
    final missing = [
      for (final strategy in config.effectiveStrategies)
        if (!supported.contains(strategy)) strategy.name,
    ];
    if (missing.isNotEmpty) {
      throw LlamaUnsupportedException(
        'The active backend does not support speculative strategy '
        '${missing.join(', ')}, so SpeculativeDecodingConfig.draftModel is '
        'not downloaded.',
      );
    }
  }

  /// Removes all active LoRA adapters from the current context.
  Future<void> clearLoras() async {
    _ensureReady();
    final lora = _loraBackend();
    try {
      await lora.clearLoraAdapters(_contextHandle!);
    } on UnsupportedError catch (error) {
      throw _unsupportedBackendOperation('LoRA adapters', error);
    }
    _loraLocations.clear();
  }

  // ============================================================
  // CONTROL VECTORS
  // ============================================================

  /// Steers the loaded context with [vectors], on native llama.cpp from
  /// llamadart-native `v1.1.1-4`.
  ///
  /// Each call replaces the active set with the sum of the files, each scaled
  /// by its strength, so pass vectors to combine in one list; an empty list
  /// removes them, as [clearControlVectors] does. [layerStart] and [layerEnd]
  /// are 1-based, inclusive, in `1..2147483647` and default to all layers;
  /// llama.cpp steers layers 1 to `n - 1` of an `n`-layer model.
  ///
  /// The vectors apply to every later generation, score and embedding on the
  /// loaded context, not to a speculative draft model, and are lost when the
  /// model is unloaded. Saved states do not record them.
  ///
  /// Sources resolve as in [setLoraSource], with [download] and [onProgress]
  /// covering all files together. Credentials go to one host only and
  /// [ModelLoadOptions.sha256] needs a single file.
  ///
  /// A call made while text generation runs waits for it and applies before
  /// later generations. Once the files are resolved and the call reaches the
  /// backend it is not cancellable: it completes or fails as a whole, and an
  /// unload started afterwards frees the context after it. Disposing the
  /// backend instead fails an update that is still queued.
  ///
  /// Throws [LlamaContextException] when no model is loaded or the runtime
  /// left the context unusable, [LlamaArgumentException] for a strength that
  /// is non-finite after conversion to float32, bad bounds or bounds with an
  /// empty list,
  /// [LlamaUnsupportedException] on another runtime or an older native
  /// library, [LlamaModelException] when a file or the range does not fit the
  /// model (the earlier set stays active), and [LlamaStateException] while
  /// text-to-speech or live speech recognition holds the context, or when the
  /// engine is disposed or the model unloaded before the call reaches the
  /// backend.
  Future<void> setControlVectors(
    List<ControlVectorConfig> vectors, {
    int? layerStart,
    int? layerEnd,
    ModelLoadOptions download = ModelLoadOptions.defaults,
    ModelDownloadProgressCallback? onProgress,
  }) async {
    _ensureReady();
    final requested = List<ControlVectorConfig>.of(vectors);
    checkControlVectorArguments(
      requested.map((vector) => vector.strength),
      layerStart: layerStart,
      layerEnd: layerEnd,
    );
    if (runtime == LlamaRuntime.liteRtLm) {
      throw LlamaUnsupportedException(
        'LiteRT-LM has no control-vector API, so the files are not '
        'downloaded.',
      );
    }
    // No await before the submission when nothing resolves, so an unload
    // started right after this call cannot overtake it.
    final candidate = backend;
    if (candidate is! BackendControlVectorSupport) {
      throw LlamaUnsupportedException(
        '${await _backendNameOf(candidate)} does not support control vectors '
        '(LlamaEngine.setControlVectors). Control vectors need native '
        'llama.cpp from llamadart-native v1.1.1-4.',
      );
    }
    final controlVectors = candidate as BackendControlVectorSupport;
    final epoch = _modelEpoch;
    bool unloaded() => isDisposed || _modelEpoch != epoch;
    var locations = const <String>[];
    if (requested.isNotEmpty) {
      final sources = [for (final vector in requested) vector.source];
      try {
        locations = await _unlessDisposed(
          _resolveControlVectors(sources, download, onProgress, unloaded),
        );
      } on Object {
        if (unloaded()) throw _controlVectorsModelChanged();
        rethrow;
      }
      if (unloaded()) throw _controlVectorsModelChanged();
      _ensureReady();
    }
    try {
      await controlVectors.setControlVectors(
        _contextHandle!,
        [
          for (final (index, location) in locations.indexed)
            (path: location, strength: requested[index].strength),
        ],
        layerStart: layerStart,
        layerEnd: layerEnd,
      );
    } on UnsupportedError catch (error) {
      throw _unsupportedBackendOperation('Control vectors', error);
    }
  }

  /// Removes the control vectors of the loaded context.
  ///
  /// Throws as [setControlVectors] does.
  Future<void> clearControlVectors() => setControlVectors(const []);

  Future<List<String>> _resolveControlVectors(
    List<ModelSource> sources,
    ModelLoadOptions download,
    ModelDownloadProgressCallback? onProgress,
    bool Function() unloaded,
  ) {
    const assetType = 'control vector';
    if (backend.supportsUrlLoading) {
      return resolveModelSourceUrls(
        sources,
        resolver: modelResolver,
        download: download,
        assetType: assetType,
      );
    }
    final callerToken = download.cancelToken;
    return resolveModelSourceFiles(
      sources,
      store: ModelFileStore(
        resolver: modelResolver,
        downloadManager: modelDownloadManager,
      ),
      download: _withCancelToken(
        download,
        _LinkedCancelToken([
          unloaded,
          if (callerToken != null) () => callerToken.isCancelled,
        ]),
      ),
      operation: 'Control vector loading',
      onProgress: onProgress,
      assetType: assetType,
    );
  }

  LlamaStateException _controlVectorsModelChanged() => LlamaStateException(
    isDisposed
        ? _disposedDuringLoadMessage
        : 'The model was unloaded while its control vectors resolved, so they '
              'were not applied.',
  );

  // ============================================================
  // BACKEND UTILITIES
  // ============================================================

  /// Returns the name of the active GPU backend.
  ///
  /// Throws [LlamaStateException] after [dispose].
  Future<String> getBackendName() async {
    _throwIfDisposed();
    return backend.getBackendName();
  }

  /// Returns backend options available for user selection.
  ///
  /// Throws [LlamaStateException] after [dispose].
  Future<String> getAvailableBackends() async {
    _throwIfDisposed();
    final candidate = backend;
    if (candidate is BackendAvailability) {
      return (candidate as BackendAvailability).getAvailableBackends();
    }
    return candidate.getBackendName();
  }

  String _modelLoadedMessage(String modelName, String source) {
    final candidate = backend;
    if (candidate is BackendDeferredEngineCreation &&
        (candidate as BackendDeferredEngineCreation).defersEngineCreation) {
      return 'Model $modelName loaded from $source; native engine creation is '
          'deferred until the first generation or tokenizer call';
    }
    return 'Model $modelName loaded successfully from $source';
  }

  /// Returns resolved GPU layers for the active model load when available.
  ///
  /// Throws [LlamaStateException] after [dispose].
  Future<int?> getResolvedGpuLayers() async {
    _throwIfDisposed();
    final candidate = backend;
    if (candidate is BackendRuntimeDiagnostics) {
      return (candidate as BackendRuntimeDiagnostics).getResolvedGpuLayers();
    }
    return null;
  }

  /// Returns the configuration selected for the loaded model and context.
  ///
  /// Returns null when no model is loaded or the backend does not report its
  /// load configuration. A deferred backend may return a provisional report.
  /// Throws [LlamaStateException] after [dispose].
  Future<LlamaLoadReport?> getLoadReport() async {
    _throwIfDisposed();
    final context = _contextHandle;
    final candidate = backend;
    if (!_isReady || context == null || candidate is! BackendLoadReporting) {
      return null;
    }
    final report = await (candidate as BackendLoadReporting).getLoadReport(
      context,
    );
    return report != null && context == _staleNpuPlacementContext
        ? withoutNpuTurnPlacement(report)
        : report;
  }

  /// Returns what [ModelParams.gpuMemoryFit] did to the active model load, or
  /// null when the load asked for no fit or the backend cannot fit one.
  ///
  /// Throws [LlamaStateException] after [dispose].
  Future<GpuMemoryFitReport?> getGpuMemoryFitReport() async {
    _throwIfDisposed();
    final candidate = backend;
    if (candidate is BackendGpuMemoryFitReporting) {
      return (candidate as BackendGpuMemoryFitReporting)
          .getGpuMemoryFitReport();
    }
    return null;
  }

  /// Returns model file type or quantization metadata when available.
  ///
  /// llama.cpp/GGUF backends expose this via the native `llama_model_ftype` and
  /// `llama_ftype_name` APIs. Backends that do not expose equivalent metadata,
  /// such as LiteRT-LM or older web bridge assets, return null.
  Future<ModelFileType?> getModelFileType() {
    final modelHandle = _modelHandle;
    if (!_isReady || modelHandle == null) {
      return Future<ModelFileType?>.value(null);
    }

    final candidate = backend;
    if (candidate is BackendModelFileTypeDiagnostics) {
      return (candidate as BackendModelFileTypeDiagnostics).getModelFileType(
        modelHandle,
      );
    }
    return Future<ModelFileType?>.value(null);
  }

  /// Returns backend perf timings for the active context when available.
  ///
  /// Returns null after a generation that ended before reaching the backend,
  /// such as one cancelled right after it was listened to, instead of the
  /// counters of the request before it. On native llama.cpp, generation,
  /// embedding (including a whole batch), next-token scoring and text-to-speech
  /// reset counters before native execution, so available counters describe
  /// only that request's work (embedding and scoring report `0` ms). Request
  /// validation failures in the native worker leave diagnostics unavailable;
  /// argument checks that fail before dispatch leave them unchanged. Requests
  /// rejected because text-to-speech is active preserve the synthesis request's
  /// counters. Native token counters retain llama.cpp's floors. After an early
  /// cancellation, pending or failed embedding, scoring and speech calls keep
  /// diagnostics unavailable, including calls started before cancellation.
  /// Generation dispatch restores availability immediately; embedding, scoring
  /// and speech restore it only on success, using the backend's semantics.
  /// Web backends currently return null even after successful generation.
  /// Other backends retain their own counter availability and timing semantics.
  /// A generation that ends before dispatch while a dispatched generation is
  /// running on the context leaves that generation's counters. Requests from an
  /// unloaded model cannot change a reloaded context's counter availability.
  Future<BackendPerfContextData?> getPerformanceContext() {
    final candidate = backend;
    final contextHandle = _contextHandle;
    if (contextHandle == null || contextHandle == _stalePerformanceContext) {
      return Future<BackendPerfContextData?>.value(null);
    }
    if (candidate is BackendPerformanceDiagnostics) {
      return (candidate as BackendPerformanceDiagnostics).getPerformanceContext(
        contextHandle,
      );
    }
    return Future<BackendPerfContextData?>.value(null);
  }

  /// Returns true if the current hardware and backend support GPU acceleration.
  ///
  /// Throws [LlamaStateException] after [dispose].
  Future<bool> isGpuSupported() async {
    _throwIfDisposed();
    return backend.isGpuSupported();
  }

  /// Returns total and free local VRAM in bytes, excluding RPC devices.
  ///
  /// Throws [LlamaStateException] after [dispose].
  Future<({int total, int free})> getVramInfo() async {
    _throwIfDisposed();
    return backend.getVramInfo();
  }

  /// Lists GPU-class devices when the active backend supports enumeration,
  /// otherwise an empty list. With an empty [probeBackends] only
  /// already-registered backends are inspected (no backend module is loaded);
  /// pass backends to opt into loading just those before enumerating.
  ///
  /// Throws [LlamaStateException] after [dispose].
  ///
  /// Native llama.cpp reports zero memory bytes for RPC devices until
  /// [probeBackends] includes [GpuBackend.rpc]. That probe contacts every
  /// registered worker and can block or terminate the app on worker failure.
  Future<List<GpuDeviceInfo>> listGpuDevices({
    List<GpuBackend> probeBackends = const [],
  }) async {
    _throwIfDisposed();
    final candidate = backend;
    if (candidate is BackendGpuEnumeration) {
      return (candidate as BackendGpuEnumeration).listGpuDevices(
        probeBackends: probeBackends,
      );
    }
    return const [];
  }

  // ============================================================
  // INTERNAL HELPERS
  // ============================================================

  Future<Map<String, String>> _getCachedMetadata() async {
    if (_cachedModelMetadata != null) {
      return Map<String, String>.from(_cachedModelMetadata!);
    }

    return getMetadata();
  }

  void _ensureDecisionProbeEpoch(int epoch) {
    if (epoch != _modelEpoch) {
      throw LlamaStateException('The model changed during inference setup.');
    }
  }

  Future<DecisionOnlyModelRequirements?>
  _decisionOnlyModelRequirements() async {
    if (_decisionProbe case final probe?) return probe.requirements;
    final epoch = _modelEpoch;
    DecisionOnlyModelRequirements? requirements;
    try {
      final metadata = await _getCachedMetadata();
      requirements = inspectDecisionOnlyModel((key) => metadata[key]);
    } on Object catch (error) {
      // Some custom backends supported inference without implementing metadata.
      if (error is! UnsupportedError &&
          error is! UnimplementedError &&
          error is! NoSuchMethodError) {
        rethrow;
      }
    }
    _ensureDecisionProbeEpoch(epoch);
    _decisionProbe = (requirements: requirements);
    return requirements;
  }

  Future<void> _checkDecisionEmbeddingText(
    String capability,
    Iterable<String> texts,
  ) async {
    if (texts.isEmpty) return;
    final epoch = _modelEpoch;
    final requirements = await _decisionOnlyModelRequirements();
    _ensureDecisionProbeEpoch(epoch);
    if (requirements == null) return;
    final model = _modelHandle!;
    final candidate = backend;
    for (final text in texts) {
      final count = candidate is BackendEmbeddingTextTokenization
          ? await (candidate as BackendEmbeddingTextTokenization)
                .countEmbeddingTextTokens(model, text)
          : (await tokenize(text)).length;
      _ensureDecisionProbeEpoch(epoch);
      requirements.checkEmbeddingTokens(capability, count);
    }
  }

  Future<void> _withModelLifecycle(
    String operation,
    Future<void> Function() action, {
    bool whileDisposing = false,
  }) async {
    if (!whileDisposing) _throwIfDisposed();
    if (_modelLifecycleOperation != null) {
      throw LlamaStateException(
        'Cannot $operation while another model lifecycle operation is in progress.',
      );
    }
    // Disposal must be able to join this operation even if it is first called
    // by a synchronous hook inside action. Preserve action's synchronous prefix.
    final lifecycle = Completer<void>();
    final lifecycleOperation = lifecycle.future;
    _modelLifecycleOperation = lifecycleOperation;
    Future<void> run() async {
      try {
        await action();
      } finally {
        if (identical(_modelLifecycleOperation, lifecycleOperation)) {
          _modelLifecycleOperation = null;
        }
      }
    }

    // Joiners resume only after the slot is released, including joiners that
    // subscribed from action's synchronous prefix before this caller could.
    lifecycle.complete(run());
    await lifecycleOperation;
  }

  Future<void> _cleanupFailedLoadState() async {
    _loraLocations.clear();
    _draftLocations.clear();
    if (_contextHandle != null) {
      try {
        await backend.contextFree(_contextHandle!);
      } catch (_) {}
      _contextHandle = null;
    }
    if (_modelHandle != null) {
      try {
        await backend.modelFree(_modelHandle!);
      } catch (_) {}
      _modelHandle = null;
    }
    _completionModel = null;
    _cachedModelMetadata = null;
    _modelChatTemplate = null;
    _isReady = false;
  }

  static ModelLoadOptions _withCancelToken(
    ModelLoadOptions options,
    ModelDownloadCancelToken cancelToken,
  ) => ModelLoadOptions(
    cachePolicy: options.cachePolicy,
    cacheDirectory: options.cacheDirectory,
    sha256: options.sha256,
    bearerToken: options.bearerToken,
    headers: options.headers,
    cancelToken: cancelToken,
    resume: options.resume,
    maxRetries: options.maxRetries,
  );

  void _throwIfSourceLoadCancelled(ModelLoadOptions options) {
    if (options.cancelToken?.isCancelled ?? false) {
      throw LlamaStateException('Model source loading was cancelled.');
    }
  }

  /// The model name of [source], or else the last segment of [source] with
  /// its URL secrets redacted, or `llama_model` when that segment still
  /// repeats a userinfo credential.
  String _displayNameForSource(String source) {
    final (:name, :credentials) = _sourceName(source);
    if (name != null) return name;
    final redacted = _redactedSource(source);
    final lastSegment = redacted.replaceAll('\\', '/').split('/').last;
    final display = lastSegment.isNotEmpty ? lastSegment : redacted;
    return _repeatsCredential(display, credentials) ? 'llama_model' : display;
  }

  static String _redactedSource(String source) =>
      redactUrlSecrets(source, sourceUrls: <String>[source]);

  // Dart error prefixes repeat when a worker isolate re-wraps an error's
  // `toString` text, e.g. `Exception: LlamaException: ...`.
  static final RegExp _errorTypePrefix = RegExp(
    r'^(?:LlamaException|Exception|Bad state|Unsupported operation|'
    r'Invalid argument\(s\)): ',
  );

  static String _redactedErrorDetails(Object error, String source) {
    var cause = switch (error) {
      LlamaException(:final message, details: null) => message,
      LlamaException(:final message, :final details) => '$message ($details)',
      _ => error.toString(),
    };
    while (_errorTypePrefix.hasMatch(cause)) {
      cause = cause.replaceFirst(_errorTypePrefix, '');
    }
    return redactUrlSecrets(cause, sourceUrls: <String>[source]);
  }

  /// Validates engine is ready for inference.
  void _ensureReady({bool requireContext = true}) {
    _throwIfDisposed();
    if (!_isReady) {
      throw LlamaContextException(
        'Engine not ready: no model is loaded. Call LlamaEngine.load or '
        'setModel first.',
      );
    }
    if (requireContext && _contextHandle == null) {
      throw LlamaContextException("Context not initialized.");
    }
  }

  static const String _disposedMessage =
      'The LlamaEngine is disposed. Create a new LlamaEngine.';

  void _throwIfDisposed() {
    if (isDisposed) throw LlamaStateException(_disposedMessage);
  }

  /// Throws when [dispose] was called while a load ran; [dispose] then
  /// unloads what it loaded.
  void _throwIfDisposedDuringLoad() {
    if (isDisposed) throw LlamaStateException(_disposedDuringLoadMessage);
  }

  static const String _disposedDuringLoadMessage =
      'The LlamaEngine was disposed while loading, so the load was undone.';

  /// Ensures the engine is NOT currently loaded.
  void _ensureNotReady() {
    if (_isReady) {
      throw LlamaStateException(
        'Model is already loaded. Call unloadModel() first.',
      );
    }
  }
}

final Expando<BackendGenerationLimit> _completionGenerationLimits =
    Expando<BackendGenerationLimit>();

final Expando<BackendGenerationLimit> _rawGenerationLimits =
    Expando<BackendGenerationLimit>();

final Expando<LlamaGenerationUsage> _rawGenerationUsages =
    Expando<LlamaGenerationUsage>();

final Expando<LiteRtLmNpuPlacementReport> _generationNpuPlacements =
    Expando<LiteRtLmNpuPlacementReport>();

final Expando<List<LlamaGeneratedTokenLogprobs>> _rawTokenLogprobs =
    Expando<List<LlamaGeneratedTokenLogprobs>>();

/// The runtime-reported limit of a completed [LlamaEngine.generate],
/// [LlamaEngine.generateFromTokens], or [LlamaEngine.generateInfill] stream.
///
/// Inspect the original stream after it closes. Null means no reliable limit
/// was reported; cancellation and errors never publish a limit here.
BackendGenerationLimit? rawGenerationLimit(Stream<String> generation) =>
    _rawGenerationLimits[generation];

/// Backend-reported usage for the original stream returned by
/// [LlamaEngine.generate], [LlamaEngine.generateFromTokens], or
/// [LlamaEngine.generateInfill].
///
/// Read this after the stream ends. Usage is null before the backend ends
/// cleanly, after a failure, or when the backend provides no usage. Cancelling
/// the subscription before the backend ends leaves usage null.
/// [LlamaEngine.cancelGeneration] can preserve partial usage if the backend
/// ends cleanly and reports it.
LlamaGenerationUsage? rawGenerationUsage(Stream<String> generation) =>
    _rawGenerationUsages[generation];

/// LiteRT-LM NPU placement for the original stream from [LlamaEngine.create],
/// [LlamaEngine.generate], [LlamaEngine.generateFromTokens],
/// [LlamaEngine.generateInfill], or [ChatSession.create].
///
/// Read after the stream ends. The snapshot belongs to that generation even
/// if a queued restart has started. A settled NPU request that made no native
/// send can report [LiteRtLmNpuTurnPlacement.none] with a null turn ID.
///
/// Returns null when no snapshot is available. This includes streams still
/// running, requests that ended before reaching the backend, subscriptions
/// cancelled before settlement, unsettled errors, non-NPU loads, unsupported
/// backends such as Web, and streams other than the original.
LiteRtLmNpuPlacementReport? generationLiteRtLmNpuPlacement(
  Stream<Object?> generation,
) => _generationNpuPlacements[generation];

/// Forwards a backend snapshot to the original app-facing generation stream.
void recordGenerationLiteRtLmNpuPlacement(
  Stream<Object?> generation,
  LiteRtLmNpuPlacementReport placement,
) {
  _generationNpuPlacements[generation] = placement;
}

/// The token log-probabilities of a [LlamaEngine.generate],
/// [LlamaEngine.generateFromTokens], or [LlamaEngine.generateInfill] stream
/// that set `GenerationParams.topLogprobs`, or null for any other stream.
///
/// Read the original stream's list while it runs: it grows as bytes arrive,
/// in generation order, and holds every generated token once the stream is
/// done. A token appears no later than the text event that completes it,
/// and can appear before the event that completes a character it holds part
/// of.
List<LlamaGeneratedTokenLogprobs>? rawTokenLogprobs(
  Stream<String> generation,
) => _rawTokenLogprobs[generation];

/// The token limit behind [chunk]'s `length` finish reason, when the backend
/// reported one to [LlamaEngine.create].
BackendGenerationLimit? completionGenerationLimit(LlamaCompletionChunk chunk) =>
    _completionGenerationLimits[chunk];

/// How many unloads [engine] has started, counting each attempt.
///
/// [LlamaEngine.unloadModel] adds one as it starts, unless nothing is loaded,
/// so a failed unload that is retried adds two. A model loaded after a read
/// taken while another model was loaded sees a greater value, even under the
/// same backend handle.
int modelUnloadEpoch(LlamaEngine engine) => engine._decisionHeadEpoch;

/// One-shot completions for [LlamaEngine].
extension LlamaEngineCompletionExtension on LlamaEngine {
  /// Generates a reply to [messages] and returns it once it is complete.
  ///
  /// This is [LlamaEngine.create] collected with `collect()`; every argument
  /// has the same meaning there. Append [LlamaCompletion.message] to
  /// [messages] to continue the conversation. Use [LlamaEngine.create] to
  /// stream the reply as it is generated.
  Future<LlamaCompletion> complete(
    List<LlamaChatMessage> messages, {
    GenerationParams? params,
    List<ToolDefinition>? tools,
    ToolChoice? toolChoice,
    bool parallelToolCalls = false,
    bool enableThinking = true,
    Map<String, dynamic>? responseFormat,
    Map<String, dynamic>? chatTemplateKwargs,
    DateTime? templateNow,
  }) {
    return create(
      messages,
      params: params,
      tools: tools,
      toolChoice: toolChoice,
      parallelToolCalls: parallelToolCalls,
      enableThinking: enableThinking,
      responseFormat: responseFormat,
      chatTemplateKwargs: chatTemplateKwargs,
      templateNow: templateNow,
    ).collect();
  }
}

/// A multimodal projector loaded on a [LlamaEngine]. Each load makes a new
/// instance, so what a caller reads from the file can be cached by identity.
final class LoadedMultimodalProjector {
  /// Where it came from: a local path, or on a URL-loading backend what the
  /// backend fetched.
  final String location;

  LoadedMultimodalProjector._(this.location);
}

/// The multimodal projector loaded on [engine], or null when none is.
LoadedMultimodalProjector? loadedMultimodalProjector(LlamaEngine engine) =>
    engine._mmContextHandle == null ? null : engine._mmProjector;

/// [LlamaEngine.load] for the engines built on a [LlamaEngine].
///
/// [operation] names the load, and [assetType] its files, in errors.
/// [companions] are further files of the model. They resolve after the
/// model's own and under the same rules: one combined progress, one cancel
/// token, and credentials for one origin only. Returns the engine and where
/// each companion resolved, in order: a local path, or on a URL-loading
/// backend what the backend fetches.
Future<(LlamaEngine, List<String>)> loadLlamaEngine(
  LlamaModel model, {
  required ModelParams params,
  required ModelLoadOptions download,
  required ModelDownloadProgressCallback? onProgress,
  required ModelFileStore? store,
  required LlamaBackend? backend,
  Iterable<LlamaEngineObserver> observers = const <LlamaEngineObserver>[],
  String operation = 'Model loading',
  String assetType = 'model',
  List<ModelSource> companions = const <ModelSource>[],
  bool ggufDecision = false,
}) async {
  final engine = LlamaEngine(
    backend ?? LlamaBackend(),
    modelResolver: store?.resolver,
    modelDownloadManager: store?.downloadManager,
    observers: observers,
  );
  try {
    final locations = await engine._setModel(
      model,
      params,
      download,
      onProgress,
      operation: operation,
      assetType: assetType,
      companions: companions,
      ggufDecision: ggufDecision,
    );
    return (engine, locations);
  } catch (_) {
    try {
      await engine.dispose();
    } catch (_) {
      // The load failure is the error the caller needs.
    }
    rethrow;
  }
}

/// Internal reranker integration, deliberately excluded from public exports.
extension LlamaRerankingEngineAccess on LlamaEngine {
  /// Replaces the initial context only while the owning reranker is preparing.
  Future<void> initializeRerankingContext(ModelParams params) async {
    _ensureReady();
    final candidate = backend;
    if (candidate is! BackendReranking) {
      throw LlamaUnsupportedException(
        'Native reranker loading is unavailable on this backend.',
      );
    }
    final epoch = _modelEpoch;
    final previous = _contextHandle!;
    final next = await (candidate as BackendReranking).createRerankingContext(
      _modelHandle!,
      params,
    );
    try {
      if (epoch != _modelEpoch || isDisposed) {
        throw LlamaStateException(
          'The reranker model changed during initialization.',
        );
      }
      await backend.contextFree(previous);
    } catch (_) {
      await backend.contextFree(next);
      rethrow;
    }
    _contextHandle = next;
    _stalePerformanceContext = null;
    _staleNpuPlacementContext = null;
  }

  /// Loaded-context probe used by `LlamaReranker` without extending engine SPI.
  Future<LlamaRerankingCapabilities> get backendRerankingCapabilities async {
    if (isDisposed || !_isReady || _contextHandle == null) {
      return LlamaRerankingCapabilities(
        isSupported: false,
        unsupportedReason: isDisposed
            ? LlamaEngine._disposedMessage
            : 'Load a reranker model first.',
      );
    }
    final candidate = backend;
    if (candidate is! BackendReranking) {
      return LlamaRerankingCapabilities(
        isSupported: false,
        unsupportedReason:
            'The active backend has no native reranking capability; use llama.cpp with a rank-pooled GGUF model.',
      );
    }
    return (candidate as BackendReranking).getRerankingCapabilities(
      _contextHandle!,
    );
  }

  /// Low-level reranking dispatch; applications use `LlamaReranker`.
  Future<BackendRerankingOutput> rerankBackend(
    String query,
    List<String> documents,
    int scoreIndex,
  ) async {
    _ensureReady();
    final epoch = _modelEpoch;
    final cancelEpoch = _embeddingCancelEpoch;
    final context = _contextHandle!;
    final support = await backendRerankingCapabilities;
    if (epoch != _modelEpoch || context != _contextHandle || isDisposed) {
      throw LlamaStateException(
        'The model changed during reranking; retry on the loaded model.',
      );
    }
    if (cancelEpoch != _embeddingCancelEpoch) {
      throw LlamaInferenceException('Reranking cancelled before dispatch.');
    }
    if (!support.isSupported) {
      throw LlamaUnsupportedException(
        support.unsupportedReason ??
            'Native reranking is unavailable for this model/runtime.',
      );
    }
    if (scoreIndex < 0 || scoreIndex >= support.classifierLabels.length) {
      throw LlamaArgumentException(
        'Reranking scoreIndex must identify an available classifier output.',
      );
    }
    if (documents.isEmpty) {
      return BackendRerankingOutput(
        scores: const [],
        classifierLabels: support.classifierLabels,
      );
    }
    final result = await _contextCall(
      () => (backend as BackendReranking).rerank(context, query, documents),
    );
    if (epoch != _modelEpoch || context != _contextHandle || isDisposed) {
      throw LlamaStateException(
        'The model changed during reranking; discard these scores and retry.',
      );
    }
    if (cancelEpoch != _embeddingCancelEpoch) {
      throw LlamaInferenceException('Reranking cancelled.');
    }
    return result;
  }
}

/// Low-level hooks that `TextToSpeechEngine`, `DecisionEngine` and backend
/// integrations use on a [LlamaEngine].
///
/// Applications should use those engines instead. These are extension
/// members, not instance members, so a subclass of [LlamaEngine] cannot
/// override them: fake a backend that implements the matching `Backend*`
/// interface instead. They resolve at compile time, so a call through
/// `dynamic` throws `NoSuchMethodError`.
extension LlamaEngineBackendHooks on LlamaEngine {
  /// Internal model handle.
  int? get modelHandle => _modelHandle;

  /// Internal context handle.
  int? get contextHandle => _contextHandle;

  /// Returns backend-native text-to-speech capabilities for the loaded model.
  ///
  /// This is the low-level integration hook used by `TextToSpeechEngine`.
  /// Applications should prefer that typed API instead of calling this method
  /// directly.
  ///
  /// Throws [LlamaStateException] when the context, model or projector is
  /// unusable, as synthesis does. `TextToSpeechEngine.capabilities` reports
  /// such failures as unsupported, except [LlamaModelUnloadedException] (for
  /// example after a Web model retirement), which it rethrows.
  Future<BackendTextToSpeechCapabilities>
  get backendTextToSpeechCapabilities async {
    if (isDisposed) {
      return const BackendTextToSpeechCapabilities(
        isSupported: false,
        unsupportedReason: LlamaEngine._disposedMessage,
      );
    }
    if (!_isReady || _contextHandle == null || _mmContextHandle == null) {
      return const BackendTextToSpeechCapabilities(
        isSupported: false,
        unsupportedReason:
            'Load a model and its text-to-speech projector first.',
      );
    }
    final candidate = backend;
    if (candidate is! BackendTextToSpeech) {
      return const BackendTextToSpeechCapabilities(
        isSupported: false,
        unsupportedReason:
            'The active backend does not expose dedicated text-to-speech.',
      );
    }
    final textToSpeechBackend = candidate as BackendTextToSpeech;
    return textToSpeechBackend.textToSpeechCapabilities(
      _contextHandle!,
      _mmContextHandle!,
    );
  }

  /// Runs backend-native text-to-speech for `TextToSpeechEngine`.
  ///
  /// Applications should prefer `TextToSpeechEngine.synthesize`, which adds
  /// validation, task ownership, cancellation, and typed completion handling.
  Future<BackendTextToSpeechResult> synthesizeTextToSpeechBackend(
    BackendTextToSpeechRequest request, {
    void Function(BackendTextToSpeechProgress progress)? onProgress,
  }) {
    _ensureReady();
    final mmContextHandle = _mmContextHandle;
    if (mmContextHandle == null) {
      throw LlamaStateException(
        'Load a text-to-speech multimodal projector first.',
      );
    }
    final candidate = backend;
    if (candidate is! BackendTextToSpeech) {
      throw LlamaUnsupportedException(
        'The active backend does not expose dedicated text-to-speech.',
      );
    }
    final textToSpeechBackend = candidate as BackendTextToSpeech;
    return _contextCall(
      () => textToSpeechBackend.synthesizeTextToSpeech(
        _contextHandle!,
        mmContextHandle,
        request,
        onProgress: onProgress,
      ),
    );
  }

  /// Cancels backend-native synthesis started by `TextToSpeechEngine`.
  void cancelTextToSpeechBackend() {
    final candidate = backend;
    if (candidate is BackendTextToSpeech) {
      (candidate as BackendTextToSpeech).cancelTextToSpeech();
    }
  }

  /// Probes whether the loaded model and projector support native live
  /// speech-to-text streaming.
  ///
  /// This is the low-level integration hook used by `SpeechToTextEngine`.
  /// Applications should prefer `SpeechToTextEngine.capabilities`.
  Future<String?> get backendStreamingSpeechToTextUnsupportedReason async {
    if (isDisposed) {
      return LlamaEngine._disposedMessage;
    }
    if (!_isReady || _contextHandle == null || _mmContextHandle == null) {
      return 'Load a model and its audio-capable multimodal projector first.';
    }
    final candidate = backend;
    if (candidate is! BackendStreamingSpeechToText) {
      return 'The active backend does not expose native live speech '
          'recognition (requires BackendStreamingSpeechToText and llama.cpp '
          'ASR stream API v1).';
    }
    return (candidate as BackendStreamingSpeechToText)
        .streamingSpeechToTextUnsupportedReason(
          _contextHandle!,
          _mmContextHandle!,
        );
  }

  /// Starts a backend-native live speech-to-text session for
  /// `SpeechToTextEngine`.
  ///
  /// Applications should prefer `SpeechToTextEngine.startStream`.
  Future<BackendStreamingSpeechToTextSession>
  startStreamingSpeechToTextBackend() {
    _ensureReady();
    final mmContextHandle = _mmContextHandle;
    if (mmContextHandle == null) {
      throw LlamaStateException(
        'Load an audio-capable multimodal projector first.',
      );
    }
    final candidate = backend;
    if (candidate is! BackendStreamingSpeechToText) {
      throw LlamaUnsupportedException(
        'The active backend does not expose native live speech recognition '
        '(requires BackendStreamingSpeechToText and llama.cpp ASR stream '
        'API v1).',
      );
    }
    final streamingBackend = candidate as BackendStreamingSpeechToText;
    return _contextCall(
      () => streamingBackend.startStreamingSpeechToText(
        _contextHandle!,
        mmContextHandle,
      ),
    );
  }

  /// Reports single-GGUF decision support on the loaded context.
  Future<BackendDecisionLogitsInfo> decisionLogitsInfoBackend() {
    final decision = _decisionLogitsBackend();
    return _contextCall(() => decision.decisionLogitsInfo(_contextHandle!));
  }

  /// Evaluates one prompt and returns the last-position logits of the labels.
  Future<Float32List> runDecisionLogitsBackend(
    Int32List promptTokens,
    Int32List labelTokens,
  ) {
    final decision = _decisionLogitsBackend();
    return _contextCall(
      () => decision.decisionLogits(_contextHandle!, promptTokens, labelTokens),
    );
  }

  /// Evaluates Clef option spans on the currently loaded decision context.
  Future<Float32List> runDecisionPoolSpanScoresBackend(
    Int32List promptTokens,
    Int32List tokenSpans,
    Int32List spanTypes,
  ) {
    final candidate = backend;
    if (candidate is! BackendDecisionPoolSpans) {
      throw LlamaUnsupportedException(
        'The loaded backend does not support Clef decision pool spans.',
      );
    }
    return _contextCall(
      () => (candidate as BackendDecisionPoolSpans).decisionPoolSpanScores(
        _contextHandle!,
        promptTokens,
        tokenSpans,
        spanTypes,
      ),
    );
  }

  BackendDecisionLogits _decisionLogitsBackend() {
    _ensureReady(requireContext: true);
    final candidate = backend;
    if (candidate is! BackendDecisionLogits) {
      throw LlamaUnsupportedException(
        'The active backend does not support single-GGUF decision logits.',
      );
    }
    return candidate as BackendDecisionLogits;
  }

  /// Returns decision-model support for the loaded model.
  ///
  /// This is the low-level integration hook used by `DecisionEngine`.
  /// Applications should prefer `DecisionEngine.capabilitiesFor`.
  Future<BackendDecisionCapabilities> get backendDecisionCapabilities async {
    if (isDisposed) {
      return const BackendDecisionCapabilities(
        isSupported: false,
        unsupportedReason: LlamaEngine._disposedMessage,
      );
    }
    final candidate = backend;
    if (candidate is! BackendDecision) {
      return const BackendDecisionCapabilities(
        isSupported: false,
        unsupportedReason:
            'The active backend does not expose decision models.',
      );
    }
    final modelHandle = _modelHandle;
    if (!_isReady || modelHandle == null) {
      return const BackendDecisionCapabilities(
        isSupported: false,
        unsupportedReason: 'Load a model first.',
      );
    }
    return (candidate as BackendDecision).decisionCapabilities(modelHandle);
  }

  /// Loads the decision head at [headPath] for the loaded model.
  ///
  /// This is the low-level integration hook used by `DecisionEngine`.
  /// [configPath] names a JSON config for head files without `laya.config`
  /// metadata. The returned [BackendDecisionHeadInfo.handle] is an engine
  /// handle that this engine never reuses, not the backend's own handle; pass
  /// it to [runDecisionBackend] and [freeDecisionHeadBackend]. The head stays
  /// usable until it is freed or the model is unloaded; on Web, a bridge that
  /// restarts its runtime frees it too.
  Future<BackendDecisionHeadInfo> loadDecisionHeadBackend(
    String headPath, {
    String? configPath,
  }) async {
    _throwIfDisposed();
    final decisionBackend = _decisionBackend();
    _ensureReady(requireContext: false);
    final epoch = _decisionHeadEpoch;
    final head = await decisionBackend.decisionHeadLoad(
      _modelHandle!,
      headPath,
      configPath: configPath,
    );
    if (epoch != _decisionHeadEpoch) {
      await decisionBackend
          .decisionHeadFree(head.handle)
          .catchError((Object _) {});
      throw LlamaStateException(
        'The model was unloaded while its decision head was loading. Load '
        'the model and the DecisionEngine again.',
      );
    }
    final handle = _nextDecisionHeadHandle++;
    _decisionHeadHandles[handle] = head.handle;
    return BackendDecisionHeadInfo(
      handle: handle,
      hiddenSize: head.hiddenSize,
      clsToken: head.clsToken,
      sepToken: head.sepToken,
      maskToken: head.maskToken,
      maskText: head.maskText,
      configJson: head.configJson,
      deviceName: head.deviceName,
    );
  }

  /// Runs [sequences] through the decision head [headHandle].
  ///
  /// This is the low-level integration hook used by `DecisionEngine`, which
  /// builds the sequences and decodes the outputs. [headHandle] is a handle
  /// returned by [loadDecisionHeadBackend]. Throws [LlamaStateException] when
  /// it is not loaded on this engine, such as after it was freed or its model
  /// was unloaded, and on Web when a bridge runtime restart freed it.
  Future<List<BackendDecisionOutput>> runDecisionBackend(
    int headHandle,
    List<BackendDecisionSequence> sequences,
  ) async {
    final backendHandle = _decisionHeadHandles[headHandle];
    if (backendHandle == null) {
      throw LlamaStateException(
        'Decision head $headHandle is not loaded on this engine; it was '
        'freed, its model was unloaded, or it was never loaded. Load the '
        'DecisionEngine again.',
      );
    }
    return _decisionBackend().decisionRun(backendHandle, sequences);
  }

  /// Frees the decision head [headHandle].
  ///
  /// This is the low-level integration hook used by `DecisionEngine`.
  /// [headHandle] is a handle returned by [loadDecisionHeadBackend]. Does
  /// nothing when it is not loaded on this engine, such as after it was freed
  /// or its model was unloaded.
  Future<void> freeDecisionHeadBackend(int headHandle) async {
    final backendHandle = _decisionHeadHandles.remove(headHandle);
    if (backendHandle == null) return;
    await _decisionBackend().decisionHeadFree(backendHandle);
  }
}

/// Cancelled by its own [cancel] or when any of [_checks] reports
/// cancellation, so the engine can stop a download for its own reasons
/// without cancelling a caller's token.
class _LinkedCancelToken extends ModelDownloadCancelToken {
  final List<bool Function()> _checks;

  _LinkedCancelToken(this._checks);

  @override
  bool get isCancelled => super.isCancelled || _checks.any((check) => check());
}

final class _InfillRequest {
  const _InfillRequest({
    required this.prefix,
    required this.suffix,
    required this.extraContext,
    required this.repositoryName,
    required this.filename,
    required this.pattern,
  });

  final String prefix;
  final String suffix;
  final List<LlamaInfillContextChunk> extraContext;
  final String? repositoryName;
  final String? filename;
  final LlamaInfillPattern pattern;
}
