import 'dart:async';
import 'dart:typed_data';

import '../core/decision/decision_question.dart';
import '../core/engine/engine_capabilities.dart';
import '../core/engine/engine_observer.dart';
import '../core/engine/litert_lm_npu_placement_report.dart';
import '../core/engine/load_report.dart';
import '../core/exceptions.dart';
import '../core/models/inference/embedding.dart';
import '../core/models/inference/reranking.dart';
import '../core/models/inference/model_params.dart';
import '../core/models/inference/diffusion_generation.dart';
import '../core/models/inference/generation_params.dart';
import '../core/models/inference/generation_usage.dart';
import '../core/models/inference/infill_request.dart';
import '../core/models/inference/next_token_scores.dart';
import '../core/models/inference/state_identity.dart';
import '../core/models/inference/tool_choice.dart';
import '../core/models/chat/chat_message.dart';
import '../core/models/chat/completion_chunk.dart';
import '../core/models/chat/content_part.dart';
import '../core/models/config/gpu_backend.dart';
import '../core/models/config/gpu_device_info.dart';
import '../core/models/config/log_level.dart';
import '../core/models/diagnostics/model_file_type.dart';
import '../core/models/model_format.dart';
import '../core/models/model_load_options.dart';
import '../core/models/model_source.dart';
import '../core/models/tools/tool_definition.dart';

import 'web/web_backend.dart' if (dart.library.io) 'native/native_backend.dart';

/// Platform-agnostic interface for local model inference.
abstract class LlamaBackend {
  /// Factory to create the appropriate backend for the current platform.
  factory LlamaBackend() => createBackend();

  /// Opts into ordered LiteRT-LM Web text history, system prompts and tool
  /// calling.
  ///
  /// Web requires a runtime with the published conversation/preface APIs;
  /// tools need one that reads `preface.tools`, which
  /// `LlamaEngineCapabilities.supportsToolCalling` reports. Automatic tool
  /// loops also need the load-time token-count probes to succeed; otherwise
  /// they throw. On Web, chat can pass `enableThinking: false` to
  /// `@litert-lm/core@0.21.0` or later when the runtime reads its thinking
  /// config. The bundle template determines the effect. Omitted or true uses
  /// the model default. With [LiteRtLmModelParams.enableVision] or
  /// [LiteRtLmModelParams.enableAudio], a compatible WebGPU bundle and
  /// `@litert-lm/core@0.21.0` or later, user messages can carry encoded media.
  /// Thinking budgets, video and template overrides throw on Web
  /// LiteRT-LM.
  /// Native selection and behavior are the same as [LlamaBackend.new].
  /// The original default factory retains its existing Web behavior.
  factory LlamaBackend.withTextHistory() => createTextHistoryBackend();

  /// Whether the backend is currently initialized and ready for inference.
  bool get isReady;

  /// Initializes the model from a local file [path].
  Future<int> modelLoad(String path, ModelParams params);

  /// Initializes the model from a remote [url].
  ///
  /// [onProgress] receives load fractions as notifications. Its return value
  /// is ignored; it cannot cancel loading.
  Future<int> modelLoadFromUrl(
    String url,
    ModelParams params, {
    void Function(double progress)? onProgress,
  });

  /// Releases the allocated [modelHandle].
  Future<void> modelFree(int modelHandle);

  /// Creates a new inference context for the given [modelHandle].
  Future<int> contextCreate(int modelHandle, ModelParams params);

  /// Releases the allocated [contextHandle].
  Future<void> contextFree(int contextHandle);

  /// Returns the actual context size used by the given [contextHandle].
  Future<int> getContextSize(int contextHandle);

  /// Generates a stream of token bytes for a given prompt and context.
  Stream<List<int>> generate(
    int contextHandle,
    String prompt,
    GenerationParams params, {
    List<LlamaContentPart>? parts,
  });

  /// Immediately cancels the current generation.
  void cancelGeneration();

  /// Encodes the given [text] into a list of token IDs.
  Future<List<int>> tokenize(
    int modelHandle,
    String text, {
    bool addSpecial = true,
  });

  /// Decodes a list of [tokens] back into a human-readable string.
  Future<String> detokenize(
    int modelHandle,
    List<int> tokens, {
    bool special = false,
  });

  /// Retrieves all available metadata from the loaded model.
  Future<Map<String, String>> modelMetadata(int modelHandle);

  /// Returns the name of the active runtime backend.
  Future<String> getBackendName();

  /// Whether this backend supports loading from URLs directly (e.g. WASM).
  ///
  /// Backends that support this (like Web) will handle URL-based model loading
  /// natively, while others may require the engine to download the file first.
  bool get supportsUrlLoading;

  /// Returns true if the hardware and backend support GPU acceleration.
  Future<bool> isGpuSupported();

  /// Updates the minimum log level for the backend.
  Future<void> setLogLevel(LlamaLogLevel level);

  /// Releases all allocated backend resources.
  Future<void> dispose();

  /// Returns the total and free VRAM in bytes.
  Future<({int total, int free})> getVramInfo();

  /// Applies the model's chat template to the given [messages].
  ///
  /// If [customTemplate] is provided, even empty, it will be used instead of
  /// the model's default template; otherwise [ModelParams.chatTemplate] from
  /// the load is used when non-empty on llama.cpp, and even when empty on
  /// native LiteRT-LM.
  ///
  /// The WebGPU backend cannot render either and throws
  /// `LlamaUnsupportedException`. LiteRT-LM Web's original constructor returns
  /// the last message's text, ignores its load template and an empty custom
  /// override, and rejects a non-empty override with `UnsupportedError`.
  /// Its explicit text-history factory accepts one user text message here and
  /// rejects overrides with `LlamaUnsupportedException`; use high-level chat
  /// for ordered structured history on that path.
  /// `LlamaEngine.chatTemplate` renders both on every backend.
  ///
  /// Returns the formatted prompt string.
  Future<String> applyChatTemplate(
    int modelHandle,
    List<Map<String, dynamic>> messages, {
    String? customTemplate,
    bool addAssistant = true,
  });
}

/// Optional backend capability for runtime LoRA adapters.
///
/// `LlamaEngine` LoRA calls throw [LlamaUnsupportedException] on a backend
/// without it. A backend whose support depends on its runtime, such as the
/// loaded bridge assets or a routed delegate, implements it and throws
/// [LlamaUnsupportedException] or [UnsupportedError] from a call that runtime
/// cannot run.
abstract class BackendLoraSupport {
  /// Applies the LoRA adapter at [path] with [scale], or changes the scale of
  /// one already applied from [path].
  Future<void> setLoraAdapter(int contextHandle, String path, double scale);

  /// Stops applying the LoRA adapter at [path].
  Future<void> removeLoraAdapter(int contextHandle, String path);

  /// Stops applying every LoRA adapter of [contextHandle].
  Future<void> clearLoraAdapters(int contextHandle);
}

/// Optional backend capability: control vectors on a context.
///
/// `LlamaEngine` control-vector calls throw [LlamaUnsupportedException] on a
/// backend without it. A backend whose support depends on its runtime
/// implements it and throws [LlamaUnsupportedException] or [UnsupportedError]
/// from a call that runtime cannot run.
abstract class BackendControlVectorSupport {
  /// Replaces the control vectors of [contextHandle] with [vectors]; an empty
  /// list removes them. [layerStart] and [layerEnd] are 1-based and
  /// inclusive, and null means all layers.
  Future<void> setControlVectors(
    int contextHandle,
    List<({String path, double strength})> vectors, {
    int? layerStart,
    int? layerEnd,
  });
}

/// Optional backend capability for multimodal projectors.
///
/// `LlamaEngine` projector loads throw [LlamaUnsupportedException] on a
/// backend without it, and the engine reports vision and audio input from
/// [BackendDirectMediaInput] alone. A backend whose support depends on its
/// runtime implements it and throws [LlamaUnsupportedException] or
/// [UnsupportedError] from a call that runtime cannot run.
abstract class BackendMultimodalSupport {
  /// Loads the multimodal projector at [mmProjPath] for [modelHandle] and
  /// returns its handle.
  Future<int?> multimodalContextCreate(int modelHandle, String mmProjPath);

  /// Frees the projector [mmContextHandle].
  Future<void> multimodalContextFree(int mmContextHandle);

  /// Whether the projector [mmContextHandle] takes image input.
  ///
  /// Throws [LlamaUnsupportedException] when the runtime cannot run the probe,
  /// as for a native llama.cpp runtime without the mtmd functions.
  Future<bool> supportsVision(int mmContextHandle);

  /// Whether the projector [mmContextHandle] takes audio input.
  ///
  /// Throws [LlamaUnsupportedException] when the runtime cannot run the probe,
  /// as for a native llama.cpp runtime without the mtmd functions.
  Future<bool> supportsAudio(int mmContextHandle);
}

/// Optional support for resize budgets on GGUF vision projectors.
///
/// Implement this alongside [BackendMultimodalSupport]. Projectors that do
/// not apply the requested bounds must throw [LlamaUnsupportedException].
abstract class BackendMultimodalImageTokenBudgetSupport {
  /// Loads the projector and returns its handle.
  ///
  /// An omitted bound keeps the projector's default. Supplied bounds are in
  /// 1..2147483647, and a supplied minimum must not exceed a supplied maximum.
  /// Throws [LlamaArgumentException] for invalid bounds and
  /// [LlamaModelException] when the projector cannot be read or loaded.
  Future<int?> multimodalContextCreateWithImageTokenBudget(
    int modelHandle,
    String mmProjPath, {
    int? imageMinTokens,
    int? imageMaxTokens,
  });
}

/// Checks bounds before passing them to a backend or narrowing them to int32.
void validateProjectorImageTokenBudget(
  int? min,
  int? max, {
  String minName = 'imageMinTokens',
  String maxName = 'imageMaxTokens',
}) {
  const maxInt32 = 0x7fffffff;
  if (min != null && (min < 1 || min > maxInt32)) {
    throw LlamaArgumentException(
      '$minName must be in 1..$maxInt32.',
      name: minName,
      invalidValue: min,
    );
  }
  if (max != null && (max < 1 || max > maxInt32)) {
    throw LlamaArgumentException(
      '$maxName must be in 1..$maxInt32.',
      name: maxName,
      invalidValue: max,
    );
  }
  if (min != null && max != null && min > max) {
    throw LlamaArgumentException(
      '$minName must not exceed $maxName.',
      name: minName,
      invalidValue: min,
    );
  }
}

/// Optional backend capability for exposing selectable backend options.
abstract class BackendAvailability {
  /// Returns backend options available for user selection.
  Future<String> getAvailableBackends();
}

/// Optional backend capability for reporting grammar-constrained decoding.
///
/// Backends that do not support llama.cpp-style GBNF grammar constraints can
/// implement this so high-level chat rendering keeps prompt/parser behavior
/// while avoiding unsupported grammar parameters.
abstract class BackendGrammarConstraintsSupport {
  /// Whether [GenerationParams.grammar] and related grammar fields are supported.
  bool get supportsGrammarConstraints;
}

/// Optional backend capability for reporting lazy grammar activation.
///
/// A grammar-capable backend that implements this with `false` applies
/// [GenerationParams.grammar] from the first token and rejects
/// [GenerationParams.grammarLazy]. `LlamaEngine.create` then skips a lazy
/// template grammar for [ToolChoice.auto] and parses tool calls best-effort,
/// and throws `LlamaUnsupportedException` when a request needs that grammar.
abstract class BackendLazyGrammarSupport {
  /// Whether [GenerationParams.grammarLazy] and its triggers are supported.
  bool get supportsLazyGrammar;
}

/// Optional generation route that preserves prompt penalties under a grammar.
///
/// New LFM2 Python-auto grammars use this route to retain the sampling behavior
/// of the previously unconstrained prompt. Ordinary explicit grammars retain
/// [LlamaBackend.generate] semantics. A routed/runtime-dependent backend must
/// report its actual loaded delegate's support rather than interface presence.
/// High-level LFM2 auto uses this rendered route even when native chat is also
/// available; a backend requiring structured chat cannot admit that combination.
abstract class BackendPromptPenaltyGeneration {
  /// Whether [generateWithPromptPenalties] retains prompt tokens in the
  /// repetition/presence window, even with an attached grammar.
  bool get supportsPromptPenaltiesWithGrammar;

  /// Generates with prompt penalties without feeding the prompt to a grammar.
  ///
  /// [mediaMarker], when supplied, has [BackendChatPromptGeneration] semantics.
  /// An unsupported runtime throws [LlamaUnsupportedException] before inference.
  Stream<List<int>> generateWithPromptPenalties(
    int contextHandle,
    String prompt,
    GenerationParams params, {
    String? mediaMarker,
    List<LlamaContentPart>? parts,
  });
}

final Expando<bool> _promptExcludedFromPenalties = Expando<bool>(
  'llamadart.promptExcludedFromPenalties',
);

/// Marks [params] of a request whose lazy grammar the engine dropped because
/// the backend cannot apply one.
///
/// llama.cpp keeps the prompt out of the repetition and presence penalty
/// window while a lazy grammar is set. A backend that would otherwise count
/// the prompt keeps it out for marked params, so its output matches native for
/// the same seed. Internal engine plumbing, not part of the backend SPI.
void markPromptExcludedFromPenalties(GenerationParams params) {
  _promptExcludedFromPenalties[params] = true;
}

/// Whether [markPromptExcludedFromPenalties] marked [params].
bool isPromptExcludedFromPenalties(GenerationParams params) =>
    _promptExcludedFromPenalties[params] ?? false;

/// Optional, bounded JSON-Schema text-chat capability, separate from GBNF.
///
/// Admission may initialize the loaded model and must construct its provider;
/// symbol presence alone is not model support. The route accepts the JSON
/// Schema subset that both the llama.cpp GBNF converter and the native
/// provider enforce, and refuses anything else before generation. Tools,
/// media, caller stops and speculative decoding are excluded; thinking is
/// excluded unless the backend also implements
/// [BackendJsonSchemaThinkingChatGeneration] and admits it for the model.
abstract class BackendJsonSchemaChatGeneration {
  /// True only after successful provider admission for the loaded model.
  bool get supportsJsonSchemaChatGeneration;

  /// Admits the loaded model or throws a typed unsupported/runtime error.
  Future<void> prepareJsonSchemaChat();

  /// Streams schema-constrained text chat with thinking explicitly disabled.
  Stream<List<int>> generateChatWithJsonSchema(
    int contextHandle,
    List<LlamaChatMessage> messages,
    GenerationParams params, {
    required Map<String, dynamic> jsonSchema,
    Map<String, dynamic>? chatTemplateKwargs,
    DateTime? templateNow,
  });
}

/// Optional [BackendJsonSchemaChatGeneration] extension for models qualified
/// to reason before their schema-constrained reply.
///
/// The constraint applies after the reasoning channel closes. A model whose
/// family is not qualified keeps [supportsJsonSchemaChatThinking] false, and
/// a request with thinking is refused before generation.
abstract class BackendJsonSchemaThinkingChatGeneration
    implements BackendJsonSchemaChatGeneration {
  /// True only after [prepareJsonSchemaChat] admitted a model qualified to
  /// reason before its schema-constrained reply.
  bool get supportsJsonSchemaChatThinking;

  /// Streams the model's reasoning, then its schema-constrained reply.
  Stream<List<int>> generateChatWithJsonSchemaAndThinking(
    int contextHandle,
    List<LlamaChatMessage> messages,
    GenerationParams params, {
    required Map<String, dynamic> jsonSchema,
    Map<String, dynamic>? chatTemplateKwargs,
    DateTime? templateNow,
  });
}

/// Optional backend capability for native structured chat generation.
///
/// Backends that implement this can receive chat messages and tools directly
/// instead of only receiving the already-rendered prompt string. Callers should
/// check [supportsNativeChatGeneration] before invoking [generateChat].
abstract class BackendNativeChatGeneration {
  /// Whether the active backend/runtime can use native structured chat input.
  bool get supportsNativeChatGeneration;

  /// Generates from structured chat state.
  ///
  /// The deprecated `sourceLangCode` and `targetLangCode` set the
  /// `source_lang_code` and `target_lang_code` keys of [chatTemplateKwargs].
  Stream<List<int>> generateChat(
    int contextHandle,
    List<LlamaChatMessage> messages,
    GenerationParams params, {
    List<ToolDefinition>? tools,
    ToolChoice toolChoice = ToolChoice.auto,
    bool parallelToolCalls = false,
    bool enableThinking = true,
    Map<String, dynamic>? chatTemplateKwargs,
    @Deprecated("Use chatTemplateKwargs: {'source_lang_code': ...} instead.")
    String? sourceLangCode,
    @Deprecated("Use chatTemplateKwargs: {'target_lang_code': ...} instead.")
    String? targetLangCode,
    DateTime? templateNow,
  });
}

/// Optional native chat capability for probing whether the loaded model
/// enforces native tool-call constraints for a specific tool set and choice.
abstract class BackendNativeToolConstraintGeneration
    implements BackendNativeChatGeneration {
  /// Returns whether native constrained tool calling compiles for [tools]
  /// and [toolChoice] on the currently loaded model.
  Future<bool> supportsNativeToolCallConstraints({
    required List<ToolDefinition> tools,
    required ToolChoice toolChoice,
  });
}

/// A turn-aware tool-constraint probe was cancelled before chat dispatch.
final class NativeToolConstraintProbeCancelled implements Exception {
  /// Creates the cancellation signal.
  const NativeToolConstraintProbeCancelled();
}

/// The input of a chat turn being considered for native tool constraints.
typedef BackendToolConstraintTurn = ({
  List<LlamaChatMessage> messages,
  GenerationParams params,
  bool Function() isCancelled,
  void Function(Future<void> Function()) onSubscriptionCancel,
});

/// Internal probe that can select the engine for a specific chat turn.
typedef NativeToolConstraintTurnProbe =
    Future<bool> Function({
      required List<ToolDefinition> tools,
      required ToolChoice toolChoice,
      required BackendToolConstraintTurn turn,
    });

final _nativeToolConstraintTurnProbes =
    Expando<NativeToolConstraintTurnProbe>();

/// Registers turn-aware probing without changing the public backend SPI.
void registerNativeToolConstraintTurnProbe(
  BackendNativeToolConstraintGeneration backend,
  NativeToolConstraintTurnProbe probe,
) {
  _nativeToolConstraintTurnProbes[backend] = probe;
}

/// Probes on the turn's engine when the backend supports selecting it.
Future<bool> probeNativeToolCallConstraints(
  BackendNativeToolConstraintGeneration backend, {
  required List<ToolDefinition> tools,
  required ToolChoice toolChoice,
  BackendToolConstraintTurn? turn,
}) {
  final probe = _nativeToolConstraintTurnProbes[backend];
  if (probe != null && turn != null) {
    return probe(tools: tools, toolChoice: toolChoice, turn: turn);
  }
  return backend.supportsNativeToolCallConstraints(
    tools: tools,
    toolChoice: toolChoice,
  );
}

/// Internal validation before Dart template rendering reads message roles.
abstract class BackendChatMessageValidation {
  /// Whether this runtime must validate chat rather than fall back to a string.
  bool get requiresStructuredChatInput;

  /// Rejects messages the structured runtime cannot represent.
  void validateChatMessages(List<LlamaChatMessage> messages);
}

/// Optional backend capability for backends whose worker isolate keeps its
/// own Dart logger and forwards its records to the main isolate.
abstract class BackendDartLogLevel {
  /// Sets the level the worker's Dart logger forwards from.
  ///
  /// Does nothing while no worker is running; a worker takes the main
  /// isolate's logger level when it starts.
  Future<void> setDartLogLevel(LlamaLogLevel level);
}

/// Optional backend capability for exposing resolved runtime diagnostics.
abstract class BackendRuntimeDiagnostics {
  /// Returns resolved GPU layers used for the active model load.
  ///
  /// Meaning is backend-specific. For llama.cpp this is the final layer count
  /// after device selection and fallback, including 0 for forced CPU fallback;
  /// mainGpu and per-device layer allocation determine where offload occurs.
  /// LiteRT-LM reports 0 for CPU and the requested maximum for other backends,
  /// rather than a measured per-device allocation.
  Future<int?> getResolvedGpuLayers();
}

/// Optional backend capability for reporting what `ModelParams.gpuMemoryFit`
/// did to the active model load.
abstract class BackendGpuMemoryFitReporting {
  /// The fit of the active model load, or null when it asked for none or the
  /// backend cannot fit.
  Future<GpuMemoryFitReport?> getGpuMemoryFitReport();
}

/// Optional reporting of the selected model and context configuration.
abstract class BackendLoadReporting {
  /// Returns the current report, or null if [contextHandle] cannot be reported.
  Future<LlamaLoadReport?> getLoadReport(int contextHandle);
}

/// Optional backend capability for reporting deferred native engine creation.
///
/// A backend that defers creation returns from [LlamaBackend.modelLoad] and
/// [LlamaBackend.contextCreate] before the native engine exists and creates it
/// on the first operation that needs it, so engine creation failures surface
/// there instead of during load.
abstract class BackendDeferredEngineCreation {
  /// Whether native engine creation happens after model load and context
  /// creation.
  bool get defersEngineCreation;
}

/// Optional backend capability for prompt-adapted speech recognition.
///
/// Web runtimes use this explicit opt-in to distinguish a bridge release that
/// has passed the speech-to-text cancellation and audio-ingestion contract
/// from an older bridge that merely reports generic audio support.
abstract class BackendPromptSpeechToTextSupport {
  /// Whether the active runtime is validated for prompt-adapted speech-to-text.
  bool get supportsPromptSpeechToText;

  /// Actionable reason when [supportsPromptSpeechToText] is false.
  String? get promptSpeechToTextUnsupportedReason;
}

/// Optional video support for a backend that loads a multimodal projector.
///
/// The video part keeps its original [LlamaVideoContent.fps] and
/// [LlamaVideoContent.maxFrames]. It arrives in `parts` for
/// [LlamaBackend.generate] and [BackendChatPromptGeneration.generateChatPrompt],
/// or inside `messages` for [BackendNativeChatGeneration.generateChat].
/// Stop decoding when the generation stream subscription is cancelled or
/// [LlamaBackend.cancelGeneration] is called, as for other generation work.
///
/// For custom backends, `ChatSession` budgets and `LlamaEngine.chatTemplate`
/// counts use only the rendered prompt with media placeholders. The backend
/// must enforce its context limit with the projected image, audio and video
/// tokens.
abstract class BackendVideoRuntimeSupport {
  /// Probes whether the loaded projector [mmContextHandle] and runtime can
  /// accept video. Return `true` to admit video, `false` for known lack of
  /// support, or `null` when support cannot be determined.
  ///
  /// Throw [LlamaUnsupportedException] to explain a missing prerequisite.
  /// The engine's capability query reports `false` and a generation request
  /// surfaces the exception to the caller.
  Future<bool?> supportsVideoRuntime(int mmContextHandle);
}

/// Token limit that a backend reports when generation ends early.
enum BackendGenerationLimit {
  /// The generation produced [GenerationParams.maxTokens] tokens.
  maxTokens,

  /// The prompt and generated tokens filled the context.
  contextSize,

  /// The runtime reported a limit without distinguishing its cause.
  ///
  /// This may be an output-token, context, or runtime-specific media limit.
  runtime,
}

/// Optional declaration that a runtime cannot reliably report generation limits.
///
/// Automatic tool loops reject runtimes that declare an unsupported reason,
/// because truncation must not execute an incomplete set of tool calls.
abstract class BackendGenerationLimitSupport {
  /// Why the active runtime cannot distinguish normal completion from a limit.
  ///
  /// Null means no unsupported declaration. Backends without this optional
  /// interface retain their existing behavior; absence does not prove support.
  String? get generationLimitUnsupportedReason;
}

final _generationLimitSupportProbes = Expando<FutureOr<String?> Function()>();

/// Registers an internal probe for a runtime that admits tool loops lazily.
void registerGenerationLimitSupportProbe(
  Object backend,
  FutureOr<String?> Function() probe,
) {
  _generationLimitSupportProbes[backend] = probe;
}

/// Resolves generation-limit support for automatic tool loops.
FutureOr<String?> probeGenerationLimitSupport(Object? backend) {
  if (backend == null) return null;
  final probe = _generationLimitSupportProbes[backend];
  if (probe != null) return probe();
  return backend is BackendGenerationLimitSupport
      ? backend.generationLimitUnsupportedReason
      : null;
}

/// Optional SPI for backends that distinguish truncation from a normal stop.
abstract class BackendGenerationLimitReporting {
  /// The limit that ended this backend's original [generation] stream.
  ///
  /// Implement this for the backend's supported generation entrypoints,
  /// including text, chat, token prompt and infill. Report a limit only after
  /// the stream ends cleanly because of that limit. Return null while it is
  /// open, on a normal stop, cancellation or failure, or when the backend
  /// cannot determine the reason.
  BackendGenerationLimit? generationLimitOf(Stream<List<int>> generation);
}

final Expando<BackendGenerationLimitReporting> _generationLimitReporters =
    Expando<BackendGenerationLimitReporting>();

/// Makes [reporter] report the generation limits of [backend].
///
/// For an exported backend class, which must not expose the internal
/// [BackendGenerationLimitReporting] in its type.
void registerGenerationLimitReporter(
  Object backend,
  BackendGenerationLimitReporting reporter,
) {
  _generationLimitReporters[backend] = reporter;
}

/// The generation-limit reporter of [backend]: the backend itself when it
/// implements [BackendGenerationLimitReporting], otherwise one registered
/// with [registerGenerationLimitReporter], or null.
BackendGenerationLimitReporting? generationLimitReporterOf(Object? backend) =>
    backend == null
    ? null
    : backend is BackendGenerationLimitReporting
    ? backend
    : _generationLimitReporters[backend];

/// Internal backend probe for tool calls a runtime parsed itself.
///
/// The calls reach the engine beside the stream rather than as text, so the
/// reply text around them stays content and no output parser can drop them.
abstract class BackendRuntimeToolCalls {
  /// The calls the runtime parsed while it produced [generation], a stream
  /// this backend returned from `generateChat`, in order.
  ///
  /// Null while [generation] is open, or when the runtime parsed none.
  List<LlamaCompletionChunkToolCall>? runtimeToolCallsOf(
    Stream<List<int>> generation,
  );
}

final Expando<BackendRuntimeToolCalls> _runtimeToolCallReporters =
    Expando<BackendRuntimeToolCalls>();

/// Makes [reporter] report the runtime-parsed tool calls of [backend].
///
/// For an exported backend class, which must not expose the internal
/// [BackendRuntimeToolCalls] in its type.
void registerRuntimeToolCallReporter(
  Object backend,
  BackendRuntimeToolCalls reporter,
) {
  _runtimeToolCallReporters[backend] = reporter;
}

/// The runtime tool-call reporter of [backend]: the backend itself when it
/// implements [BackendRuntimeToolCalls], otherwise one registered with
/// [registerRuntimeToolCallReporter], or null.
BackendRuntimeToolCalls? runtimeToolCallReporterOf(Object? backend) =>
    backend == null
    ? null
    : backend is BackendRuntimeToolCalls
    ? backend
    : _runtimeToolCallReporters[backend];

/// Registers a stop for a subscription and returns its unregister callback.
typedef RegisterMultimodalCountCancel =
    void Function() Function(Future<void> Function() stop);

/// Counts all prompt tokens, including the projected media, or throws if
/// the loaded runtime cannot count them.
typedef MultimodalPromptTokenCounter =
    Future<int> Function(
      int modelHandle,
      String prompt,
      String mediaMarker,
      List<LlamaContentPart> media, {
      RegisterMultimodalCountCancel? onSubscriptionCancel,
    });

final _multimodalPromptTokenCounters =
    Expando<MultimodalPromptTokenCounter? Function()>();

/// Registers the internal counter without exposing it on the backend class.
void registerMultimodalPromptTokenCounter(
  Object backend,
  MultimodalPromptTokenCounter? Function() counterOf,
) {
  _multimodalPromptTokenCounters[backend] = counterOf;
}

/// Returns the internal multimodal prompt counter, if registered.
MultimodalPromptTokenCounter? multimodalPromptTokenCounterOf(Object? backend) =>
    backend == null ? null : _multimodalPromptTokenCounters[backend]?.call();

/// Internal backend probe for the tokens a runtime prefills for a prompt it
/// renders from its own chat template.
abstract class BackendRuntimePromptTokenization {
  /// The tokens the runtime prefills for [prompt]. Unlike
  /// `tokenize(prompt, addSpecial: false)`, a start token the runtime adds
  /// before every prompt is counted once, also when [prompt] begins with its
  /// text.
  Future<List<int>> tokenizeRuntimePrompt(int modelHandle, String prompt);
}

final Expando<BackendRuntimePromptTokenization> _runtimePromptTokenizers =
    Expando<BackendRuntimePromptTokenization>();

/// Makes [tokenizer] tokenize the runtime prompts of [backend].
///
/// For an exported backend class, which must not expose the internal
/// [BackendRuntimePromptTokenization] in its type.
void registerRuntimePromptTokenizer(
  Object backend,
  BackendRuntimePromptTokenization tokenizer,
) {
  _runtimePromptTokenizers[backend] = tokenizer;
}

/// The runtime prompt tokenizer of [backend]: the backend itself when it
/// implements [BackendRuntimePromptTokenization], otherwise one registered
/// with [registerRuntimePromptTokenizer], or null.
BackendRuntimePromptTokenization? runtimePromptTokenizerOf(Object? backend) =>
    backend == null
    ? null
    : backend is BackendRuntimePromptTokenization
    ? backend
    : _runtimePromptTokenizers[backend];

/// Optional backend capability for naming the runtime that runs the loaded
/// model.
///
/// `LlamaEngine.runtime` reports [runtime], and the engine applies that
/// runtime's rules: a backend that reports [LlamaRuntime.liteRtLm] is held to
/// LiteRT-LM limits such as having no external speculative draft model. A
/// backend without this interface reports no runtime.
abstract class BackendRuntimeIdentity {
  /// The runtime that runs this backend's model, or null when the backend
  /// cannot tell, as for an auto backend with no model loaded.
  LlamaRuntime? get runtime;
}

/// Optional backend capability for a prompt that `LlamaEngine.create`
/// rendered from chat messages with media parts, as opposed to a prompt the
/// caller of `LlamaEngine.generate` wrote.
///
/// A backend that reads media placeholders in the prompt of
/// [LlamaBackend.generate] (`<__media__>`, `<image>`, `<img>` and the like)
/// would also read one that a chat message only quotes. With this interface
/// the engine hands such a backend the rendered prompt apart from a caller's.
/// Without it the engine passes the prompt to [LlamaBackend.generate] with
/// `<__media__>` where each part was and a zero-width space (U+200B) after
/// the first character of every other placeholder string.
abstract class BackendChatPromptGeneration {
  /// Generates like [LlamaBackend.generate] from the chat-rendered [prompt].
  ///
  /// [mediaMarker] stands in [prompt] once for each image, audio or video part of
  /// [parts], in order, where that part was in its message. It is a random
  /// string, drawn once for the isolate, that message text does not hold.
  /// Everything else in [prompt] is template or message text: the backend
  /// must not rewrite a placeholder in it or read it as media.
  Stream<List<int>> generateChatPrompt(
    int contextHandle,
    String prompt,
    GenerationParams params, {
    required String mediaMarker,
    List<LlamaContentPart>? parts,
  });
}

/// Optional backend capability for media the loaded model takes directly,
/// without a multimodal projector.
///
/// `LlamaEngine.capabilities` reports vision or audio support when either
/// this interface or the loaded projector does.
abstract class BackendDirectMediaInput {
  /// Whether the loaded model takes image and audio content parts directly.
  ///
  /// Both are false when no model is loaded or the backend cannot tell.
  Future<({bool vision, bool audio})> directMediaInput();
}

/// Optional backend capability for media in `LlamaToolResultContent.content`.
///
/// The backend takes each such part at its marker in the prompt that
/// `LlamaEngine.create` renders, in the order the parts were passed, through
/// [BackendChatPromptGeneration] or [LlamaBackend.generate]. The engine
/// reports a type in `LlamaEngineCapabilities.toolResultMedia`, and accepts
/// a request carrying it, only when [toolResultMedia] has it and the loaded
/// projector takes that media. Without this interface, tool-result media
/// throw [LlamaUnsupportedException].
abstract class BackendToolResultMedia {
  /// The media types the backend places at a tool result's markers; empty
  /// when it places none, as when no model is loaded.
  Set<LlamaToolResultMedia> get toolResultMedia;
}

/// Optional backend capability for how much of a chat request the loaded
/// runtime passes to the model. A backend that does not implement this passes
/// all of it.
///
/// `LlamaEngine.capabilities` reports these values.
abstract class BackendChatScope {
  /// Whether the model sees the whole conversation, not only the latest
  /// message.
  bool get supportsMultiTurnChat;

  /// Whether the model sees the request's tools.
  bool get supportsToolCalling;
}

/// Optional backend capability for loading a model in an explicitly chosen
/// [ModelFormat] instead of the format the backend would detect.
///
/// The engine calls these methods to load a source whose `ModelSource.format`
/// is set. A backend without this interface loads only the format of the
/// runtime that [BackendRuntimeIdentity] reports; any other format throws
/// [LlamaUnsupportedException].
abstract class BackendModelFormatRouting {
  /// Loads the local model at [path] as [format].
  Future<int> modelLoadAs(String path, ModelParams params, ModelFormat format);

  /// Loads the model at [url] as [format].
  Future<int> modelLoadFromUrlAs(
    String url,
    ModelParams params,
    ModelFormat format, {
    void Function(double progress)? onProgress,
  });
}

/// Optional support for cancelling the runtime-owned transfer of a URL model.
abstract class BackendUrlModelLoadCancellation {
  /// Whether the runtime selected by [url] and [format] accepts cancellation.
  /// This is a routing check and must not start the runtime or fetch the URL.
  bool supportsUrlModelLoadCancellation(String url, ModelFormat? format);

  /// Loads the model, applying an explicitly specified [format] if present.
  /// On cancellation, releases any partial load, makes no further attempts and
  /// throws [LlamaStateException]. [onProgress] is a notification callback.
  Future<int> modelLoadFromUrlWithCancellation(
    String url,
    ModelParams params, {
    required ModelDownloadCancelToken cancelToken,
    ModelFormat? format,
    void Function(double progress)? onProgress,
  });
}

/// Internal backend probe for the format a [BackendModelFormatRouting]
/// backend detects in a local model file, where the file rather than its
/// name or a declared format picks the runtime.
abstract class BackendModelFormatDetection {
  /// The format read from the local model file at [path], or null when the
  /// file cannot be read or matches no [ModelFormat].
  Future<ModelFormat?> detectModelFormat(String path);
}

/// Optional backend capability that checks a model load before any model
/// file resolves or downloads.
///
/// `LlamaEngine.setModel` throws what [checkLoad] throws before it resolves
/// a file, and `LlamaEngine.checkLoad` reports the same outcome without
/// loading. For a backend without this interface, `LlamaEngine.checkLoad`
/// reports `LlamaLoadCheckStatus.unknown` once it knows the format.
abstract class BackendLoadCheck {
  /// Throws [LlamaUnsupportedException] when loading a model in [format] with
  /// [params] would ignore an explicitly set field, or needs a runtime or
  /// device this platform lacks; the message names the missing capability
  /// and the platform or runtime condition.
  ///
  /// [format] is null when only the model file can tell it; the backend then
  /// checks again when it loads the file, and the engine ignores the result.
  /// Otherwise returns null when the backend checked the load, or why it
  /// cannot tell before loading, such as a runtime it did not build. Must not
  /// start a runtime or read a file.
  String? checkLoad(ModelParams params, ModelFormat? format);
}

/// Optional SPI for backends that report per-request generation usage.
abstract class BackendGenerationUsageReporting {
  /// The usage of this backend's original [generation] stream.
  ///
  /// Implement this for the backend's supported generation entrypoints,
  /// including text, chat, token prompt and infill. Report usage after the
  /// stream ends cleanly. It may be partial if the engine requested
  /// cancellation and the backend ended the stream cleanly. Return null
  /// while it is open, on failure, or when usage is unavailable.
  LlamaGenerationUsage? generationUsageOf(Stream<List<int>> generation);
}

/// Optional SPI for reporting per-generation LiteRT-LM NPU placement.
abstract class BackendLiteRtLmNpuPlacementReporting {
  /// Placement captured when this backend's original [generation] settled.
  ///
  /// Read after the stream ends. A settled NPU request that made no native
  /// send can report [LiteRtLmNpuTurnPlacement.none] with a null turn ID.
  /// Returns null when no snapshot is available, including before settlement,
  /// after subscription cancellation before settlement, on an unsettled
  /// error, on unsupported or non-NPU loads, or for an unrelated stream.
  LiteRtLmNpuPlacementReport? generationNpuPlacementOf(
    Stream<List<int>> generation,
  );
}

/// Optional support for completing a prompt supplied as exact token IDs.
abstract interface class BackendTokenPromptGeneration {
  /// Streams UTF-8 output from [tokenIds] in [contextHandle].
  ///
  /// Use each ID as supplied, without tokenization or inserting special
  /// tokens. Validate the IDs and context capacity before modifying KV state.
  /// Apply [GenerationParams.reusePromptPrefix] as in text generation.
  /// With [GenerationParams.maxTokens] set to zero, prefill without using a
  /// sampler or reporting a generation limit. Speculative decoding is
  /// unsupported. Report availability as
  /// [BackendGenerationCapabilities.tokenPromptGeneration].
  Stream<List<int>> generateFromTokens(
    int contextHandle,
    List<int> tokenIds,
    GenerationParams params,
  );
}

/// Optional support for diffusion language model generation.
abstract interface class BackendDiffusionGeneration {
  /// Whether the runtime and the model on [contextHandle] can denoise text.
  Future<bool> supportsDiffusionGeneration(int contextHandle);

  /// Streams replacement text snapshots as [prompt] is completed.
  ///
  /// An unsupported context, runtime or model reports a typed unsupported
  /// error. Cancelling the subscription or backend generation stops the run.
  Stream<DiffusionGenerationUpdate> generateDiffusion(
    int contextHandle,
    String prompt,
    DiffusionGenerationParams params,
  );
}

/// Optional support for native fill-in-the-middle (infill) completion.
abstract interface class BackendInfillGeneration {
  /// Streams UTF-8 infill output between [prefix] and [suffix] in
  /// [contextHandle].
  ///
  /// Tokenizes [prefix], [suffix], [repositoryName], [filename], and
  /// [extraContext] literally without parsing special-token text, frames the
  /// prompt according to [pattern], and applies the infill sampler. Validate
  /// model support, sampling options, and context capacity before mutating KV
  /// state. Speculative decoding, Mirostat, and grammar-constrained decoding
  /// ([GenerationParams.grammar], including lazy and `thinkingBudget`-wrapped
  /// grammars) are unsupported and must throw [LlamaUnsupportedException]
  /// before mutating KV state. Report availability as
  /// [BackendGenerationCapabilities.infill].
  Stream<List<int>> generateInfill(
    int contextHandle, {
    required String prefix,
    required String suffix,
    List<LlamaInfillContextChunk> extraContext =
        const <LlamaInfillContextChunk>[],
    String? repositoryName,
    String? filename,
    LlamaInfillPattern pattern = LlamaInfillPattern.prefixSuffixMiddle,
    required GenerationParams params,
  });
}

/// Backend probe for the token log-probabilities of a generation stream.
///
/// A backend that implements it reports `tokenLogprobs` in its
/// [BackendGenerationCapabilities]. The engine reads entries only for
/// [LlamaBackend.generate], [BackendTokenPromptGeneration.generateFromTokens],
/// and [BackendInfillGeneration.generateInfill] streams; a request with
/// `topLogprobs` on a backend that generates chat natively throws
/// `LlamaUnsupportedException`.
abstract class BackendTokenLogprobsReporting {
  /// Returns the entries of [generation], a stream this backend returned
  /// from a generation call that set [GenerationParams.topLogprobs], that
  /// earlier calls did not return, in generation order, and forgets them.
  ///
  /// An entry is available no later than the first byte of its token reaches
  /// [generation]. Entries are the tokens whose bytes the stream carries, in
  /// order, so the bytes of the entries taken so far, concatenated, start
  /// with the bytes the stream delivered (a token that a stop sequence
  /// partly removes keeps its full bytes). Returns an empty list when
  /// [generation] is unknown or reports none.
  List<LlamaGeneratedTokenLogprobs> takeTokenLogprobs(
    Stream<List<int>> generation,
  );
}

/// Model family reported by a backend text-to-speech implementation.
enum BackendTextToSpeechModel {
  /// Qwen3-TTS audio generation through llama.cpp mtmd.
  qwen3Tts,

  /// LFM3-Audio and LFM3-Omni speech output through llama.cpp mtmd.
  lfm3Audio,

  /// Soprano speech output through llama.cpp mtmd.
  soprano,

  /// Chatterbox Turbo and Chatterbox Multilingual through llama.cpp mtmd.
  chatterbox,

  /// Pocket TTS through llama.cpp mtmd.
  pocketTts,

  /// Kokoro through llama.cpp mtmd.
  kokoro,

  /// VoxCPM2 through llama.cpp mtmd.
  voxCpm2,
}

/// Phase reported while a backend synthesizes speech.
enum BackendTextToSpeechPhase {
  /// The backend is processing the text and optional speaker prompt.
  processingPrompt,

  /// The backend is generating audio-codec frames.
  generating,
}

/// Runtime capabilities for an optional backend text-to-speech path.
class BackendTextToSpeechCapabilities {
  /// Whether synthesis is available for the loaded model and projector.
  final bool isSupported;

  /// Actionable reason when [isSupported] is false.
  final String? unsupportedReason;

  /// Model family recognized by the backend.
  final BackendTextToSpeechModel? model;

  /// Output sample rate in Hertz.
  final int? sampleRateHz;

  /// Number of interleaved output channels.
  final int? channelCount;

  /// Whether a language hint can be supplied.
  final bool supportsLanguage;

  /// Whether encoded reference-speaker audio can be supplied.
  final bool supportsSpeakerReference;

  /// Whether an active synthesis can be cancelled cooperatively.
  final bool supportsCancellation;

  /// Whether a predefined voice can be selected by name.
  final bool supportsVoice;

  /// The predefined voices, in the model's order; the first one speaks when
  /// a request names none.
  ///
  /// Empty when the model has no voices or the backend cannot list them.
  final List<String> voices;

  /// Whether a request with [BackendTextToSpeechRequest.streamAudio] reports
  /// PCM through [BackendTextToSpeechProgress.audio] while it generates.
  final bool supportsIncrementalAudio;

  /// Actionable reason when [supportsIncrementalAudio] is false.
  final String? incrementalAudioUnsupportedReason;

  /// Creates a backend capability snapshot.
  const BackendTextToSpeechCapabilities({
    required this.isSupported,
    this.unsupportedReason,
    this.model,
    this.sampleRateHz,
    this.channelCount,
    this.supportsLanguage = false,
    this.supportsSpeakerReference = false,
    this.supportsCancellation = false,
    this.supportsVoice = false,
    this.voices = const <String>[],
    this.supportsIncrementalAudio = false,
    this.incrementalAudioUnsupportedReason,
  });
}

/// Sampling and input values passed to a backend TTS implementation.
class BackendTextToSpeechRequest {
  /// Text to synthesize.
  final String text;

  /// Optional language name or code accepted by the loaded model.
  final String? language;

  /// Optional local encoded reference-audio path.
  final String? speakerAudioPath;

  /// Optional encoded reference-audio bytes.
  final Uint8List? speakerAudioBytes;

  /// Optional predefined voice name, or null for the model's default.
  final String? voice;

  /// Maximum number of audio-codec frames to generate.
  final int maxFrames;

  /// Prompt evaluation batch size.
  final int promptBatchSize;

  /// Top-k sampling cutoff.
  final int topK;

  /// Top-p sampling cutoff.
  final double topP;

  /// Minimum probability sampling cutoff.
  final double minP;

  /// Sampling temperature.
  final double temperature;

  /// Random seed.
  final int seed;

  /// Whether to report PCM through [BackendTextToSpeechProgress.audio] while
  /// generating. Sent only to backends that report incremental audio.
  final bool streamAudio;

  /// Creates a backend synthesis request.
  const BackendTextToSpeechRequest({
    required this.text,
    this.language,
    this.speakerAudioPath,
    this.speakerAudioBytes,
    this.voice,
    this.maxFrames = 512,
    this.promptBatchSize = 512,
    this.topK = 40,
    this.topP = 0.95,
    this.minP = 0.0,
    this.temperature = 0.8,
    this.seed = 0xffffffff,
    this.streamAudio = false,
  });
}

/// Progress reported by a backend TTS implementation.
class BackendTextToSpeechProgress {
  /// Current synthesis phase.
  final BackendTextToSpeechPhase phase;

  /// Prompt tokens that have not yet been evaluated.
  final int promptTokensRemaining;

  /// Audio-codec frames generated so far.
  final int framesGenerated;

  /// Whether generation reached the requested frame limit.
  final bool truncated;

  /// PCM produced since the previous progress report of a streamed request,
  /// or null.
  final Float32List? audio;

  /// Sample rate in Hertz of [audio]. Null falls back to backend capabilities.
  final int? sampleRateHz;

  /// Interleaved channel count of [audio]. Null falls back to backend capabilities.
  final int? channelCount;

  /// Creates a progress snapshot.
  const BackendTextToSpeechProgress({
    required this.phase,
    required this.promptTokensRemaining,
    required this.framesGenerated,
    required this.truncated,
    this.audio,
    this.sampleRateHz,
    this.channelCount,
  });
}

/// Complete PCM output returned by a backend TTS implementation.
class BackendTextToSpeechResult {
  /// Interleaved normalized float32 PCM samples.
  final Float32List samples;

  /// Output sample rate in Hertz.
  final int sampleRateHz;

  /// Number of interleaved output channels.
  final int channelCount;

  /// Number of audio-codec frames generated.
  final int framesGenerated;

  /// Whether generation reached the requested frame limit.
  final bool truncated;

  /// Creates a backend synthesis result.
  const BackendTextToSpeechResult({
    required this.samples,
    required this.sampleRateHz,
    required this.channelCount,
    required this.framesGenerated,
    required this.truncated,
  });
}

/// Optional backend probe for the text-to-speech models its runtime drives,
/// answered before a model loads.
///
/// `TextToSpeechEngine.load` asks it for the models its adapter accepts and
/// refuses the load when the runtime drives none of them, before downloading
/// or loading any file.
abstract class BackendTextToSpeechModelSupport {
  /// Why the runtime cannot drive [model], or null when it can or cannot tell
  /// without a loaded model. Must not load a model.
  Future<String?> textToSpeechModelUnsupportedReason(
    BackendTextToSpeechModel model,
  );
}

/// Optional backend capability for dedicated text-to-speech synthesis.
abstract class BackendTextToSpeech {
  /// Discovers support for the loaded context and multimodal projector.
  ///
  /// May throw [LlamaStateException] when the context, model or projector is
  /// unusable, as synthesis does.
  Future<BackendTextToSpeechCapabilities> textToSpeechCapabilities(
    int contextHandle,
    int mmContextHandle,
  );

  /// Synthesizes one complete utterance.
  ///
  /// Current implementations return PCM only after generation has completed.
  /// [onProgress] does not imply incremental audio output.
  Future<BackendTextToSpeechResult> synthesizeTextToSpeech(
    int contextHandle,
    int mmContextHandle,
    BackendTextToSpeechRequest request, {
    void Function(BackendTextToSpeechProgress progress)? onProgress,
  });

  /// Cooperatively cancels the active synthesis, if any.
  void cancelTextToSpeech();
}

/// A cumulative transcript update emitted by a
/// [BackendStreamingSpeechToTextSession].
class BackendStreamingSpeechToTextUpdate {
  /// Cumulative confirmed transcript text produced so far.
  final String confirmedText;

  /// Cumulative mono 16 kHz PCM samples accepted by the session.
  final int acceptedSamples;

  /// Creates a streaming speech-to-text update.
  const BackendStreamingSpeechToTextUpdate({
    required this.confirmedText,
    required this.acceptedSamples,
  });
}

/// An active backend session for incremental live PCM speech recognition.
///
/// Callers must subscribe to [updates] before pushing audio so partial updates
/// and fatal idle-state errors are observed. Callers must await each
/// [pushAudio] call; overlapping pushes are rejected. [finish] joins any
/// admitted push, flushes remaining audio, releases native resources, and
/// returns the final cumulative transcript. [cancel] interrupts any active
/// work and releases native resources.
///
/// Implementations must terminate the session and release all native resources
/// if [pushAudio] or [finish] throws, or when emitting an error on [updates].
/// [cancel] may still be called after a failed push or finish and must be
/// idempotent.
abstract class BackendStreamingSpeechToTextSession {
  /// Cumulative confirmed transcript updates and accepted sample counts.
  ///
  /// Fatal worker failures emit an error on this stream even while idle, wake
  /// pending operations, and must terminate the session and release native
  /// resources before or alongside emitting the error.
  Stream<BackendStreamingSpeechToTextUpdate> get updates;

  /// Pushes mono 16 kHz normalized float32 [samples] and returns the cumulative
  /// accepted sample count.
  ///
  /// A failed push must terminate the session and release native resources.
  Future<int> pushAudio(Float32List samples);

  /// Joins any admitted push, flushes remaining audio, releases native
  /// resources, and returns the final cumulative transcript.
  ///
  /// A failed finish must still terminate the session and release native
  /// resources.
  Future<String> finish();

  /// Cooperatively cancels the session and releases native resources.
  Future<void> cancel();
}

/// Optional backend capability for native incremental live speech recognition.
///
/// Distinct from [BackendPromptSpeechToTextSupport], which gates
/// prompt-adapted multimodal chat transcription.
abstract class BackendStreamingSpeechToText {
  /// Probes whether [contextHandle] and [mmContextHandle] support streaming
  /// speech recognition.
  ///
  /// Returns `null` when the loaded pair passes the probe, or an actionable
  /// reason when unsupported.
  Future<String?> streamingSpeechToTextUnsupportedReason(
    int contextHandle,
    int mmContextHandle,
  );

  /// Rechecks [contextHandle] and [mmContextHandle] and starts a streaming
  /// speech-to-text session.
  Future<BackendStreamingSpeechToTextSession> startStreamingSpeechToText(
    int contextHandle,
    int mmContextHandle,
  );
}

/// Optional [GenerationParams] controls that the loaded model's runtime
/// applies.
///
/// Through `LlamaEngine`, the built-in runtimes reject a non-default value of
/// a control they report `false`, except [streamBatching], whose thresholds
/// WebGPU ignores.
class BackendGenerationCapabilities {
  /// Whether a [GenerationParams.penalty] other than its default is applied.
  ///
  /// Defaults to `false` so a backend that predates this field does not
  /// claim it.
  final bool penalty;

  /// Whether a non-zero [GenerationParams.presencePenalty] is applied.
  final bool presencePenalty;

  /// Whether a non-zero [GenerationParams.minP] is applied.
  final bool minP;

  /// Whether [GenerationParams.thinkingBudget] is applied.
  ///
  /// A runtime that applies it can still reject it for generation with media
  /// parts or speculative decoding.
  final bool thinkingBudget;

  /// The strategies that [GenerationParams.speculativeDecodingConfig] can use.
  ///
  /// [SpeculativeDecodingStrategy.backendDefault] also stands for the
  /// [GenerationParams.speculativeDecoding] flag. Speculative decoding with a
  /// strategy outside this set is rejected. A runtime can still reject a
  /// request that uses only these strategies, such as one that combines
  /// strategies, sets a tuning field or draft model the runtime does not take,
  /// names a draft model that does not fit the strategy, or has media parts, a
  /// grammar or a thinking budget.
  final Set<SpeculativeDecodingStrategy> speculativeDecodingStrategies;

  /// Whether [GenerationParams.streamBatchTokenThreshold] and
  /// [GenerationParams.streamBatchByteThreshold] are applied.
  ///
  /// Defaults to `false` so a backend that predates this field does not
  /// claim it.
  final bool streamBatching;

  /// Whether [GenerationParams.ignoreEos] is applied.
  ///
  /// Defaults to `false` so a backend that predates this field does not
  /// claim it.
  final bool ignoreEos;

  /// The sampler controls this runtime applies when requested.
  final Set<SamplerControl> samplerControls;

  /// Additional requirements to report when a sampler control is unavailable.
  final String? samplerControlsRequirement;

  /// Whether [GenerationParams.topLogprobs] is applied, reported through
  /// [BackendTokenLogprobsReporting].
  ///
  /// Defaults to `false` so a backend that predates this field does not
  /// claim it. A runtime that applies it can still reject it for a request
  /// such as one with speculative decoding.
  final bool tokenLogprobs;

  /// Additional requirements to report when token logprobs are unavailable.
  final String? tokenLogprobsRequirement;

  /// Whether this runtime applies [GenerationParams.contextShift].
  /// Native llama.cpp can still refuse it for a particular model or request.
  final bool contextShift;

  /// Whether the loaded model accepts [BackendTokenPromptGeneration] requests.
  final bool tokenPromptGeneration;

  /// Whether the loaded model accepts [BackendInfillGeneration] requests.
  final bool infill;

  /// Whether the runtime runs several generations at once on one context
  /// when the load sets `ModelParams.maxParallelGenerations` above 1.
  ///
  /// Defaults to `false` so a backend that predates this field does not
  /// claim it.
  final bool parallelGeneration;

  /// Creates a capability snapshot.
  const BackendGenerationCapabilities({
    required this.presencePenalty,
    required this.minP,
    required this.thinkingBudget,
    this.speculativeDecodingStrategies = const <SpeculativeDecodingStrategy>{},
    this.penalty = false,
    this.streamBatching = false,
    this.ignoreEos = false,
    this.samplerControls = const {},
    this.samplerControlsRequirement,
    this.tokenLogprobs = false,
    this.tokenLogprobsRequirement,
    this.contextShift = false,
    this.tokenPromptGeneration = false,
    this.infill = false,
    this.parallelGeneration = false,
  });
}

/// Sampler controls explicitly requested by [params].
Set<SamplerControl> requestedSamplerControls(GenerationParams params) {
  const defaults = GenerationParams();
  return {
    if (params.frequencyPenalty != defaults.frequencyPenalty)
      SamplerControl.frequencyPenalty,
    if (params.penaltyLastN != defaults.penaltyLastN)
      SamplerControl.penaltyLastN,
    if (params.logitBias.isNotEmpty) SamplerControl.logitBias,
    if (params.typicalP != defaults.typicalP) SamplerControl.typicalP,
    if (params.topNSigma != defaults.topNSigma) SamplerControl.topNSigma,
    if (params.xtcProbability != defaults.xtcProbability ||
        params.xtcThreshold != defaults.xtcThreshold)
      SamplerControl.xtc,
    if (params.dynatempRange != defaults.dynatempRange ||
        params.dynatempExponent != defaults.dynatempExponent)
      SamplerControl.dynamicTemperature,
    if (params.mirostat != defaults.mirostat ||
        params.mirostatTau != defaults.mirostatTau ||
        params.mirostatEta != defaults.mirostatEta)
      SamplerControl.mirostat,
    if (params.adaptiveTarget != defaults.adaptiveTarget ||
        params.adaptiveDecay != defaults.adaptiveDecay)
      SamplerControl.adaptiveP,
    if (params.dryMultiplier != defaults.dryMultiplier) SamplerControl.dry,
  };
}

/// Rejects requested sampler controls that [backendName] does not apply.
void rejectUnsupportedSamplerControls(
  GenerationParams params,
  String backendName,
) {
  final controls = requestedSamplerControls(params);
  if (controls.isEmpty) return;
  throw LlamaUnsupportedException(
    '${unsupportedSamplerControlsMessage(params, backendName, controls)} '
    'These controls are available on native llama.cpp.',
  );
}

/// Describes unsupported [controls] and any inactive settings to reset.
String unsupportedSamplerControlsMessage(
  GenerationParams params,
  String backendName,
  Set<SamplerControl> controls, {
  String? requirement,
}) {
  const defaults = GenerationParams();
  final leftoverFields = <String>[
    if (controls.contains(SamplerControl.xtc) &&
        params.xtcProbability == defaults.xtcProbability &&
        params.xtcThreshold != defaults.xtcThreshold)
      'xtcThreshold',
    if (controls.contains(SamplerControl.dynamicTemperature) &&
        params.dynatempRange == defaults.dynatempRange &&
        params.dynatempExponent != defaults.dynatempExponent)
      'dynatempExponent',
    if (controls.contains(SamplerControl.mirostat) &&
        params.mirostat == defaults.mirostat) ...[
      if (params.mirostatTau != defaults.mirostatTau) 'mirostatTau',
      if (params.mirostatEta != defaults.mirostatEta) 'mirostatEta',
    ],
    if (controls.contains(SamplerControl.adaptiveP) &&
        params.adaptiveTarget == defaults.adaptiveTarget &&
        params.adaptiveDecay != defaults.adaptiveDecay)
      'adaptiveDecay',
  ];
  final message =
      '$backendName does not support GenerationParams sampler controls: '
      '${controls.map((control) => control.name).join(', ')}.';
  return [
    message,
    if (leftoverFields.isNotEmpty)
      'To disable these controls, reset ${leftoverFields.join(', ')} to their defaults.',
    ?requirement,
  ].join(' ');
}

/// Rejects [GenerationParams.topLogprobs] on a runtime that does not report
/// token log-probabilities.
void rejectUnsupportedTokenLogprobs(
  GenerationParams params,
  String backendName,
) {
  if (params.topLogprobs == null) return;
  throw LlamaUnsupportedException(
    '$backendName does not support GenerationParams.topLogprobs. '
    'Token log-probabilities are available on native llama.cpp.',
  );
}

/// Rejects [GenerationParams.contextShift] on a runtime that cannot apply it.
void rejectUnsupportedContextShift(
  GenerationParams params,
  String backendName,
) {
  if (params.contextShift == null) return;
  throw LlamaUnsupportedException(
    '$backendName does not support GenerationParams.contextShift. '
    'Context shift is available on native llama.cpp.',
  );
}

/// Optional backend capability reporting [BackendGenerationCapabilities].
///
/// `LlamaEngine.backendGenerationCapabilities` reports no control as applied
/// for a backend that does not implement this.
abstract class BackendGenerationCapabilitiesSupport {
  /// Reports the controls that the loaded model's runtime applies.
  Future<BackendGenerationCapabilities> generationCapabilities();
}

/// Allocated context and vocabulary information for a one-pass decision.
class BackendDecisionLogitsInfo {
  /// Reports this context's support and limits.
  const BackendDecisionLogitsInfo({
    required this.isSupported,
    this.unsupportedReason,
    this.maxPromptTokens = 0,
    this.hiddenSize = 0,
    this.deviceName = '',
    this.controlTokenTexts = const <Uint8List>[],
    this.hasMemory = false,
    this.isCausal = false,
    this.supportsDecisionLabels = false,
    this.maxSpans = 0,
    this.supportsPoolSpans = false,
    this.decisionLabels = const [],
    this.maskTokenId,
    this.vocabSize = 0,
    this.maxTrainContextTokens = 0,
    this.controlOrUnknownTokenTexts = const {},
  });

  /// Whether the context and runtime support decision logits.
  final bool isSupported;

  /// Actionable reason when [isSupported] is false.
  final String? unsupportedReason;

  /// The smaller of the context, batch and micro-batch token limits.
  final int maxPromptTokens;

  /// The model's hidden size.
  final int hiddenSize;

  /// The device the model's layers run on.
  final String deviceName;

  /// UTF-8 control spellings of two or more bytes, in vocabulary order.
  final List<Uint8List> controlTokenTexts;

  /// Whether the context retains attention or recurrent state between passes.
  final bool hasMemory;

  /// Whether the context uses causal attention.
  final bool isCausal;

  /// Whether the runtime exports guarded pool-span scoring.
  final bool supportsPoolSpans;

  /// Maximum joint question and option spans per microbatch.
  final int maxSpans;

  /// Whether the loaded family can use guarded decision-label reads.
  final bool supportsDecisionLabels;

  /// Decision label spellings in GGUF order.
  final List<String> decisionLabels;

  /// Model vocabulary's mask token for the decision prompt.
  final int? maskTokenId;

  /// Vocabulary size for validating decision prompt framing tokens.
  final int vocabSize;

  /// Maximum trained context length of the decision model.
  final int maxTrainContextTokens;

  /// Vocabulary spellings whose ids have CONTROL or UNKNOWN attributes.
  /// For Clef this also includes USER_DEFINED tokens.
  final Map<int, String> controlOrUnknownTokenTexts;
}

/// Optional backend capability for single-GGUF decision models.
abstract class BackendDecisionLogits {
  /// Reports support on the loaded [contextHandle].
  Future<BackendDecisionLogitsInfo> decisionLogitsInfo(int contextHandle);

  /// Runs [promptTokens] in one batch and returns last-position logits for
  /// [labelTokens], in order. Each pass starts with empty context memory.
  Future<Float32List> decisionLogits(
    int contextHandle,
    Int32List promptTokens,
    Int32List labelTokens,
  );
}

/// Internal native backend support for joint single-GGUF decisions.
abstract interface class BackendDecisionPoolSpans {
  /// Creates a context for the loaded single-GGUF decision model.
  Future<int> createGgufDecisionContext(int modelHandle, ModelParams params);

  /// Scores the option spans of one sequence in a single microbatch.
  Future<Float32List> decisionPoolSpanScores(
    int contextHandle,
    Int32List promptTokens,
    Int32List tokenSpans,
    Int32List spanTypes,
  );
}

/// Runtime support for an optional backend decision-model path.
class BackendDecisionCapabilities {
  /// Whether decision heads can run on the loaded model.
  final bool isSupported;

  /// Actionable reason when [isSupported] is false.
  final String? unsupportedReason;

  /// Creates a backend capability snapshot.
  const BackendDecisionCapabilities({
    required this.isSupported,
    this.unsupportedReason,
  });
}

/// A decision head loaded by a backend.
class BackendDecisionHeadInfo {
  /// Handle of the head, valid with the API that returned it.
  final int handle;

  /// Hidden size shared by the encoder and the head.
  final int hiddenSize;

  /// Token that starts every sequence.
  final int clsToken;

  /// Token that separates sequence parts.
  final int sepToken;

  /// Token placed before each option.
  final int maskToken;

  /// Text of [maskToken].
  final String maskText;

  /// The head's configuration as JSON text (Laya `rl_agent_config.json`).
  final String configJson;

  /// Name of the device the head runs on.
  final String deviceName;

  /// Creates a head description.
  const BackendDecisionHeadInfo({
    required this.handle,
    required this.hiddenSize,
    required this.clsToken,
    required this.sepToken,
    required this.maskToken,
    required this.maskText,
    required this.configJson,
    required this.deviceName,
  });
}

/// Encoder input for one question.
class BackendDecisionSequence {
  /// Token ids.
  final Int32List tokens;

  /// Position in [tokens] of each option's mask token.
  final Int32List markers;

  /// Type of the question the sequence asks.
  final DecisionQuestionType questionType;

  /// Creates an encoder input.
  const BackendDecisionSequence({
    required this.tokens,
    required this.markers,
    required this.questionType,
  });
}

/// Raw head outputs for one sequence.
class BackendDecisionOutput {
  /// One logit per marker, before temperature scaling.
  final Float32List logits;

  /// Action-head logits.
  final Float32List actLogits;

  /// Creates head outputs.
  const BackendDecisionOutput({required this.logits, required this.actLogits});
}

/// Optional backend capability for encoder-plus-head decision models.
abstract class BackendDecision {
  /// Reports whether the model [modelHandle] can run decision heads.
  Future<BackendDecisionCapabilities> decisionCapabilities(int modelHandle);

  /// Loads the head at [headPath] for the model [modelHandle].
  ///
  /// [configPath] names a JSON config for head files without `laya.config`
  /// metadata.
  Future<BackendDecisionHeadInfo> decisionHeadLoad(
    int modelHandle,
    String headPath, {
    String? configPath,
  });

  /// Runs [sequences] through the encoder and head, in order.
  Future<List<BackendDecisionOutput>> decisionRun(
    int headHandle,
    List<BackendDecisionSequence> sequences,
  );

  /// Frees the head [headHandle]; unknown handles are ignored.
  Future<void> decisionHeadFree(int headHandle);
}

/// Optional backend capability for exposing loaded model file type metadata.
///
/// Backends that can identify the loaded model's native file type or
/// quantization format return a [ModelFileType]. Backends that do not expose
/// this data should omit this capability so high-level APIs return null.
abstract class BackendModelFileTypeDiagnostics {
  /// Returns file type metadata for [modelHandle], or null when unavailable.
  Future<ModelFileType?> getModelFileType(int modelHandle);
}

/// Optional backend capability for loading a model from a file descriptor the
/// caller opened.
///
/// Backends without it, and runtimes that lack the loader, make
/// `LlamaEngine.setModelFromFileDescriptor` throw `LlamaUnsupportedException`.
abstract class BackendFileDescriptorModelLoad {
  /// Loads a single-file GGUF from [fileDescriptor], an open, readable,
  /// seekable regular file at offset 0, and returns the model handle.
  ///
  /// The runtime duplicates [fileDescriptor] and closes only its duplicate:
  /// the caller keeps its descriptor, may close it once this completes, and
  /// must not use it meanwhile. [size] is the length the caller expects, or
  /// `null` to skip the check.
  ///
  /// Throws `LlamaUnsupportedException` when the platform or the loaded
  /// runtime has no descriptor loader, `LlamaArgumentException` for a
  /// descriptor that is negative, above 2147483647 (the runtime takes a
  /// 32-bit descriptor), or not a regular readable file, or for a wrong
  /// [size], and `LlamaModelException` when llama.cpp refuses the file.
  Future<int> modelLoadFromFileDescriptor(
    int fileDescriptor,
    ModelParams params, {
    int? size,
  });
}

/// Optional backend capability for GGUF files already held by a browser app.
abstract class BackendWebModelSourceLoad {
  /// Loads [source] through the selected Web runtime, checking the bridge
  /// capability for its file count and any caller-held projector.
  Future<int> modelLoadFromWebSource(
    WebModelSource source,
    ModelParams params, {
    required bool hasWebProjector,
    required ModelDownloadCancelToken cancelToken,
    void Function(double progress)? onProgress,
  });

  /// Checks whether the active Web runtime can read a caller-held projector.
  Future<void> checkWebProjectorSource(WebModelSource source);

  /// Loads a caller-held projector after [checkWebProjectorSource].
  Future<int?> multimodalContextCreateFromWebSource(
    int modelHandle,
    WebModelSource source,
  );
}

/// Optional backend capability for enumerating GPU-class devices for offload
/// selection (e.g. pinning to the discrete GPU on a laptop, or surfacing which
/// device is in use).
abstract class BackendGpuEnumeration {
  /// Lists the GPU-class devices the backend exposes.
  ///
  /// With an empty [probeBackends] only already-registered backends are
  /// inspected — no backend module is loaded, so an unsupported GPU runtime
  /// cannot crash the process during enumeration. Pass specific backends in
  /// [probeBackends] to opt into loading just those modules (each guarded)
  /// before enumerating. Backends with no offload devices (and web/WebGPU)
  /// return an empty list.
  ///
  /// Native llama.cpp lists registered RPC devices with zero memory bytes
  /// unless [probeBackends] includes [GpuBackend.rpc]. Opting in contacts
  /// every registered RPC worker and can block or terminate the app if a
  /// worker stalls or drops.
  Future<List<GpuDeviceInfo>> listGpuDevices({
    List<GpuBackend> probeBackends = const [],
  });
}

/// Native performance timings reported by the backend for the active context.
class BackendPerfContextData {
  /// Runtime-reported load time in milliseconds.
  ///
  /// LiteRT-LM C API 1.1 reports engine creation time, or zero when unavailable.
  /// Earlier LiteRT-LM runtimes report the sum of recorded initialization phases.
  final double loadMs;

  /// Time spent evaluating prompt tokens in ms.
  final double promptEvalMs;

  /// Time spent generating tokens in ms.
  final double evalMs;

  /// Time spent sampling generated tokens in ms.
  final double sampleMs;

  /// Time spent decoding generated tokens in ms, excluding prompt ingestion.
  ///
  /// Backends that do not expose a separate decode-only measurement leave this
  /// null. For llama.cpp, this is the Dart-side `llama_decode` time measured
  /// during generation.
  final double? decodeMs;

  /// Number of prompt tokens evaluated.
  final int promptEvalTokens;

  /// Number of generated tokens evaluated.
  final int evalTokens;

  /// Number of sampler steps recorded.
  final int sampleCount;

  /// Number of times compute graphs were reused.
  final int reusedGraphs;

  /// Number of speculative draft tokens proposed by the backend.
  final int? speculativeDraftTokens;

  /// Number of speculative draft tokens accepted by the backend.
  final int? speculativeAcceptedDraftTokens;

  /// Number of speculative draft attempts made by the backend.
  final int? speculativeDraftAttempts;

  /// Number of target-model tokens decoded to verify speculative drafts.
  final int? speculativeVerifyTokens;

  /// Number of target-model tokens decoded to replay accepted speculative work.
  final int? speculativeReplayTokens;

  /// Time spent generating speculative draft tokens in ms.
  final double? speculativeDraftMs;

  /// Time spent verifying speculative draft tokens in ms.
  final double? speculativeVerifyMs;

  /// Accepted speculative draft-token ratio, when available.
  double? get speculativeAcceptanceRate {
    final draftTokens = speculativeDraftTokens;
    final acceptedDraftTokens = speculativeAcceptedDraftTokens;
    if (draftTokens == null ||
        acceptedDraftTokens == null ||
        draftTokens <= 0) {
      return null;
    }
    return acceptedDraftTokens / draftTokens;
  }

  /// Creates a new [BackendPerfContextData].
  const BackendPerfContextData({
    required this.loadMs,
    required this.promptEvalMs,
    required this.evalMs,
    required this.sampleMs,
    this.decodeMs,
    required this.promptEvalTokens,
    required this.evalTokens,
    required this.sampleCount,
    required this.reusedGraphs,
    this.speculativeDraftTokens,
    this.speculativeAcceptedDraftTokens,
    this.speculativeDraftAttempts,
    this.speculativeVerifyTokens,
    this.speculativeReplayTokens,
    this.speculativeDraftMs,
    this.speculativeVerifyMs,
  });
}

/// Optional backend capability for exposing llama.cpp perf timings.
abstract class BackendPerformanceDiagnostics {
  /// Returns current native perf timings for [contextHandle] when available.
  Future<BackendPerfContextData?> getPerformanceContext(int contextHandle);
}

/// Optional backend capability for generating text embeddings.
abstract class BackendEmbeddings {
  /// Generates a single embedding vector for [text].
  ///
  /// When [normalize] is true, the backend returns an L2-normalized vector.
  Future<List<double>> embed(
    int contextHandle,
    String text, {
    bool normalize = true,
  });
}

/// Optional backend capability for reporting whether [BackendEmbeddings] is
/// actually available for the active runtime.
///
/// This is useful for delegating/router backends where the wrapper may expose
/// embedding methods but support depends on the selected concrete backend.
/// Backends that do not implement this interface fall back to the structural
/// `is BackendEmbeddings` check used by older versions.
abstract class BackendEmbeddingsSupport {
  /// Whether embedding calls are expected to be supported by this backend.
  bool get supportsEmbeddings;
}

/// Optional backend contract for ordered multimodal embeddings.
///
/// Implementations probe the loaded context explicitly. Merely implementing
/// this interface does not imply media support.
abstract class BackendMultimodalEmbeddings {
  /// Probes model, projector/processors and runtime support for this context.
  ///
  /// Unloaded contexts return all-false without I/O.
  /// Unknown or absent ABI/features must report false, or throw a typed
  /// unsupported exception. Generation's vision/audio flags are not evidence.
  Future<LlamaEmbeddingCapabilities> getEmbeddingCapabilities(
    int contextHandle,
  );

  /// Embeds ordered inputs, returning one vector per input in the same order.
  ///
  /// Preserve part order and media; never flatten a mixed request to text.
  /// Adjacent text parts form one verbatim-concatenated text segment on every
  /// backend, including within mixed inputs. LiteRT-LM adapters must merge
  /// adjacent text before building runtime inputs; no separators or templates are added.
  /// Validate modalities, part shapes and media sources/decoding across the
  /// entire batch before inference. Check expanded-token limits before inference
  /// when the runtime exposes counts (required for llama.cpp). Runtimes without
  /// a token-count API, such as LiteRT-LM, may detect overflow during the batch,
  /// but must fail the whole call with `LlamaInferenceException` and no vectors.
  /// Earlier items may consume wasted compute; never truncate or return partial results.
  /// Empty batches return no vectors. With [normalize], L2-normalize
  /// each pooled output. Otherwise return the full raw pooled vector.
  ///
  /// Cancellation uses [LlamaBackend.cancelGeneration], as for text embeddings.
  /// Keep native buffers alive until in-flight work settles, even on cancel.
  /// Unsupported combinations throw `LlamaUnsupportedException`; input/context
  /// capacity and execution failures throw `LlamaInferenceException`.
  Future<List<List<double>>> embedContentBatch(
    int contextHandle,
    List<LlamaEmbeddingInput> inputs, {
    bool normalize = true,
  });
}

/// Internal compatibility dispatch shared by the engine and runtime routers.
///
/// The public optional SPI is [BackendMultimodalEmbeddings]. Existing text
/// backends retain their historical support test, with media disabled.
extension BackendEmbeddingDispatch on LlamaBackend {
  /// Probes the active context or provides the legacy text-only default.
  Future<LlamaEmbeddingCapabilities> probeEmbeddingCapabilities(
    int contextHandle,
  ) async {
    final candidate = this;
    if (candidate is BackendMultimodalEmbeddings) {
      return (candidate as BackendMultimodalEmbeddings)
          .getEmbeddingCapabilities(contextHandle);
    }
    final text = candidate is BackendEmbeddingsSupport
        ? (candidate as BackendEmbeddingsSupport).supportsEmbeddings
        : candidate is BackendEmbeddings;
    return LlamaEmbeddingCapabilities(text: text);
  }

  /// Dispatches content without allowing a legacy backend to discard media.
  ///
  /// [onCompute] records context work only after preflight succeeds, so empty
  /// or unsupported requests cannot revive stale performance counters.
  Future<List<List<double>>> embedContentWithFallback(
    int contextHandle,
    List<LlamaEmbeddingInput> inputs, {
    bool normalize = true,
    Future<List<List<double>>> Function(
      Future<List<List<double>>> Function() compute,
    )?
    onCompute,
  }) async {
    if (inputs.isEmpty) return const <List<double>>[];
    final capabilities = await probeEmbeddingCapabilities(contextHandle);
    for (final input in inputs) {
      for (final kind in input.partKinds) {
        if (!capabilities.supports(kind)) {
          final runtime = this is BackendRuntimeIdentity
              ? (this as BackendRuntimeIdentity).runtime
              : null;
          if (kind != LlamaEmbeddingModality.text &&
              capabilities.mediaUnsupportedReason != null) {
            throw LlamaUnsupportedException(
              '${kind.name} embeddings are unavailable: ${capabilities.mediaUnsupportedReason!}',
            );
          }
          throw LlamaUnsupportedException(
            '${kind.name} embeddings are unavailable for the loaded model/runtime '
            '(${runtime?.name ?? 'unknown'}); the embedding capability probe '
            'did not enable ${kind.name}.',
          );
        }
      }
    }
    Future<List<List<double>>> compute() async {
      final candidate = this;
      if (candidate is BackendMultimodalEmbeddings) {
        return (candidate as BackendMultimodalEmbeddings).embedContentBatch(
          contextHandle,
          inputs,
          normalize: normalize,
        );
      }
      final texts = [
        for (final input in inputs)
          input.parts.cast<LlamaTextContent>().map((part) => part.text).join(),
      ];
      if (candidate is BackendBatchEmbeddings) {
        return (candidate as BackendBatchEmbeddings).embedBatch(
          contextHandle,
          texts,
          normalize: normalize,
        );
      }
      if (candidate is BackendEmbeddings) {
        return [
          for (final text in texts)
            await (candidate as BackendEmbeddings).embed(
              contextHandle,
              text,
              normalize: normalize,
            ),
        ];
      }
      throw LlamaUnsupportedException(
        'Text embeddings are unavailable: the loaded backend has no embedding implementation.',
      );
    }

    return onCompute == null ? compute() : onCompute(compute);
  }
}

/// Internal hook for runtimes whose text embedding and prompt tokenizers differ.
abstract interface class BackendEmbeddingTextTokenization {
  /// Counts tokens with the text embedding runtime's tokenization policy.
  Future<int> countEmbeddingTextTokens(int modelHandle, String text);
}

/// Optional backend capability for batching text embedding requests.
abstract class BackendBatchEmbeddings extends BackendEmbeddings {
  /// Generates embedding vectors for all [texts] in order.
  ///
  /// When [normalize] is true, each returned vector is L2-normalized.
  Future<List<List<double>>> embedBatch(
    int contextHandle,
    List<String> texts, {
    bool normalize = true,
  });
}

/// Optional backend capability for scoring the token that would follow a
/// prompt, without sampling.
abstract class BackendNextTokenScoring {
  /// Evaluates [prompt] on [contextHandle] as generation would, then returns
  /// the log-probabilities of [candidates] and of the [topK] most probable
  /// tokens at the next position. [reusePromptPrefix] reuses a matching
  /// prompt prefix already in the context, as
  /// [GenerationParams.reusePromptPrefix] does.
  Future<LlamaNextTokenScores> scoreNextToken(
    int contextHandle,
    String prompt, {
    required List<int> candidates,
    required int topK,
    required bool reusePromptPrefix,
  });
}

/// Optional backend capability for reporting whether
/// [BackendNextTokenScoring] is actually available for the active runtime.
///
/// Delegating backends implement the scoring method whatever they delegate
/// to; this reports what the selected concrete backend supports.
abstract class BackendNextTokenScoringSupport {
  /// Whether next-token scoring calls are expected to be supported.
  bool get supportsNextTokenScoring;
}

/// Optional backend capability for [BackendNextTokenScoring] on a prompt
/// supplied as exact token IDs.
abstract interface class BackendTokenPromptScoring {
  /// Whether [scoreNextTokenFromTokens] works on the active runtime.
  bool get supportsTokenPromptScoring;

  /// Scores like [BackendNextTokenScoring.scoreNextToken], using each of
  /// [promptTokens] as supplied, without tokenization or inserting special
  /// tokens. Validate the IDs and context capacity before modifying KV state.
  Future<LlamaNextTokenScores> scoreNextTokenFromTokens(
    int contextHandle,
    List<int> promptTokens, {
    required List<int> candidates,
    required int topK,
    required bool reusePromptPrefix,
  });
}

/// Optional backend capability for tokenizing control-token text literally.
abstract interface class BackendLiteralTokenization {
  /// Whether [tokenizeLiteral] works on the active runtime.
  bool get supportsLiteralTokenization;

  /// Tokenizes [text] like [LlamaBackend.tokenize], but does not parse the
  /// text of a control token as that token.
  Future<List<int>> tokenizeLiteral(
    int modelHandle,
    String text, {
    required bool addSpecial,
  });
}

/// Optional support for exporting and restoring llama.cpp session bytes.
abstract interface class BackendStateBytesPersistence {
  /// Whether the active runtime provides both byte operations.
  bool get supportsStateBytesPersistence;

  /// Exports the resulting state of [contextHandle] after active text generation.
  ///
  /// [tokens] must match the sequence evaluated into that state exactly.
  Future<Uint8List> stateSaveBytes(int contextHandle, List<int> tokens);

  /// Replaces the resulting state after active text generation using [bytes].
  ///
  /// The caller keeps ownership of the byte buffer.
  ///
  /// A null [tokenCapacity] uses the live context size. Explicit capacities
  /// must be positive and at most that size.
  Future<StateLoadResult> stateLoadBytes(
    int contextHandle,
    Uint8List bytes,
    int? tokenCapacity,
  );
}

/// Token metadata from restoring a llama.cpp session file or byte snapshot.
///
/// Loading restores the KV cache. Callers using higher-level
/// chat abstractions must persist and reconstruct their chat message
/// history separately; these raw token IDs are exposed mainly for
/// diagnostics and raw-prompt callers.
class StateLoadResult {
  /// The token IDs that the saved state was produced from.
  final List<int> tokens;

  /// Creates a new [StateLoadResult].
  const StateLoadResult({required this.tokens});
}

/// Optional backend capability for persisting the KV cache to disk and
/// restoring it later, mirroring `llama_state_save_file` /
/// `llama_state_load_file` in llama.cpp. Saving captures the native
/// runtime state of [contextHandle] together with the token sequence
/// that produced it. Loading restores the native KV cache and returns
/// the saved token sequence; subsequent inference can skip prompt
/// evaluation when callers re-issue a prompt with the restored token
/// prefix and prompt-prefix reuse enabled. This API does not guarantee an
/// exact logits, continuation or sampler/RNG checkpoint. Native
/// llama.cpp re-evaluates the final token for an exact saved-prompt match;
/// that batch shape can produce different scores from full-prompt evaluation.
abstract class BackendStatePersistence {
  /// Writes the KV cache state of [contextHandle] together with the
  /// token sequence in [tokens] to [path]. The file format is the one
  /// llama.cpp emits — opaque, version-tied, and not portable across
  /// llama.cpp builds.
  ///
  /// Returns true on success.
  Future<bool> stateSaveFile(int contextHandle, String path, List<int> tokens);

  /// Restores the KV cache of [contextHandle] from a file previously
  /// written by [stateSaveFile]. [tokenCapacity] caps how many tokens
  /// the caller is willing to receive — typically the context size of
  /// the loaded model. Throws if the file is corrupt or was produced
  /// by a different llama.cpp build.
  Future<StateLoadResult> stateLoadFile(
    int contextHandle,
    String path,
    int tokenCapacity,
  );
}

/// Optional backend capability for reporting whether
/// [BackendStatePersistence] is actually available for the active runtime.
///
/// This is useful for delegating/router backends where the wrapper may expose
/// the persistence methods but support depends on the selected concrete
/// backend. Backends that do not implement this interface fall back to the
/// structural `is BackendStatePersistence` check used by older versions.
abstract class BackendStatePersistenceSupport {
  /// Whether state save/load calls are expected to be supported by this backend.
  bool get supportsStatePersistence;
}

/// Optional backend capability for reporting the [LlamaStateIdentity] of the
/// state [BackendStatePersistence.stateSaveFile] writes.
///
/// Implement it only when the runtime can name its own build: an identity
/// without one cannot tell two runtimes apart. Throw [UnsupportedError] (or
/// [LlamaUnsupportedException]) when the active runtime cannot report one.
abstract class BackendStateIdentity {
  /// The identity of the state [contextHandle] saves and loads.
  Future<LlamaStateIdentity> stateIdentity(int contextHandle);
}

/// Optional cross-encoder capability for native or Web llama.cpp. Existing backends need not implement it.
abstract class BackendReranking {
  /// Creates a fresh explicit RANK context for the owning reranker loader.
  ///
  /// Verify a real classifier head and its output count first. Ordinary model
  /// loads retain their context configuration. A single-context runtime may
  /// replace the existing context in place. The caller releases the previous
  /// handle with [LlamaBackend.contextFree].
  Future<int> createRerankingContext(int modelHandle, ModelParams params);

  /// Probes the actual loaded context; interface presence is not evidence of support.
  Future<LlamaRerankingCapabilities> getRerankingCapabilities(
    int contextHandle,
  );

  /// Scores complete query/document pairs in input order, preserving all classes.
  ///
  /// Preflight the entire batch before inference, never truncate or return
  /// partial results, and use [LlamaBackend.cancelGeneration] for cancellation.
  /// Unsupported combinations throw [LlamaUnsupportedException]; overflow,
  /// cancellation and execution failures throw [LlamaInferenceException].
  Future<BackendRerankingOutput> rerank(
    int contextHandle,
    String query,
    List<String> documents,
  );
}

/// Classifier outputs for one complete reranking request.
final class BackendRerankingOutput {
  /// Snapshots scores and labels; every row has one value per label.
  BackendRerankingOutput({
    required List<List<double>> scores,
    required List<String?> classifierLabels,
  }) : scores = List<List<double>>.unmodifiable(
         scores.map((row) => List<double>.unmodifiable(row)),
       ),
       classifierLabels = List<String?>.unmodifiable(classifierLabels);

  /// One complete classifier vector per input document, in input order.
  final List<List<double>> scores;

  /// Classifier labels in model order, null where absent.
  final List<String?> classifierLabels;
}
