import '../../core/engine/litert_lm_npu_placement_report.dart';
import '../../core/exceptions.dart';
import '../../core/models/inference/model_params.dart';
import 'litert_lm_embedding.dart';
import 'litert_lm_runtime.dart';
import 'litert_lm_runtime_client_contract.dart';

/// Keeps signature selection on the internal path through ABI-aware discovery.
typedef LiteRtLmServiceInitializer =
    Future<void> Function({
      required String modelPath,
      required String backend,
      required String? visionBackend,
      required String? audioBackend,
      required int maxTokens,
      required int outputTokens,
      required int? prefillTokens,
      required int? maxNumImages,
      required String? cacheDir,
      required bool speculativeDecoding,
      required int minLogLevel,
      required LiteRtLmActivationDataType? activationDataType,
      required int? prefillChunkSize,
      required bool? parallelFileSectionLoading,
      required String? dispatchLibDir,
      required int? numberOfThreads,
      required List<String> selectedSignatures,
    });

/// Creates a conversation with optional tool-call constraints on the internal
/// ABI-aware service boundary.
typedef LiteRtLmServiceConversationCreator =
    void Function({
      String? systemMessage,
      String? promptTemplate,
      List<Map<String, dynamic>>? messages,
      List<Map<String, dynamic>>? tools,
      Map<String, dynamic>? extraContext,
      double temperature,
      int topK,
      double topP,
      int seed,
      bool npuBackend,
      String? loraPath,
      bool jsonSchemaConstraints,
      bool toolCallConstraints,
    });

/// Streams a structured message with optional per-turn `toolChoiceJson` on the
/// internal ABI-aware service boundary.
typedef LiteRtLmServiceMessageGenerator =
    Stream<String> Function(
      String messageJson, {
      Map<String, dynamic>? extraContext,
      int? visualTokenBudget,
      int? maxOutputTokens,
      double? repetitionPenalty,
      double? presencePenalty,
      int? thinkingTokenBudget,
      String? jsonSchema,
      String? toolChoiceJson,
    });

/// Keeps the public legacy client and its extension dispatch unchanged while
/// adapting the worker service to a version-specific runtime boundary.
final class LiteRtLmLegacyServiceClient
    implements LiteRtLmRuntimeClientContract, LiteRtLmNpuPlacementClient {
  /// Wraps the exact client selected by the existing service factory.
  LiteRtLmLegacyServiceClient(
    this._client, {
    int? Function(int)? resolveVisualTokenBudget,
    String? Function()? probeTextLora,
    bool Function(bool Function(LiteRtLmRuntimeClientContract))?
    probeRuntimeCapability,
    LiteRtLmTurnUsage? Function()? readLastTurnUsage,
    String? Function()? readNpuResolvedSettingsAbiUnsupportedReason,
    void Function()? clearNpuTurnPlacement,
    void Function(int)? seedNpuTurnIdFloor,
    LiteRtLmServiceInitializer? initializeWithSelectedSignatures,
    bool Function()? supportsToolCallConstraintProbe,
    LiteRtLmToolConstraintProbeResult Function(
      String toolsJson, {
      String? toolChoiceJson,
    })?
    probeToolCallConstraint,
    LiteRtLmServiceConversationCreator? createConversationWithToolConstraints,
    LiteRtLmServiceMessageGenerator? generateMessageJsonWithToolChoice,
  }) : _resolveVisualTokenBudget = resolveVisualTokenBudget,
       _probeTextLora = probeTextLora,
       _probeRuntimeCapability = probeRuntimeCapability,
       _readLastTurnUsage = readLastTurnUsage,
       _readNpuResolvedSettingsAbiUnsupportedReason =
           readNpuResolvedSettingsAbiUnsupportedReason,
       _clearNpuTurnPlacement = clearNpuTurnPlacement,
       _seedNpuTurnIdFloor = seedNpuTurnIdFloor,
       _initializeWithSelectedSignatures = initializeWithSelectedSignatures,
       _supportsToolCallConstraintProbe = supportsToolCallConstraintProbe,
       _probeToolCallConstraint = probeToolCallConstraint,
       _createConversationWithToolConstraints =
           createConversationWithToolConstraints,
       _generateMessageJsonWithToolChoice = generateMessageJsonWithToolChoice;

  final LiteRtLmRuntimeClient _client;
  final bool Function(bool Function(LiteRtLmRuntimeClientContract))?
  _probeRuntimeCapability;
  final int? Function(int)? _resolveVisualTokenBudget;
  final String? Function()? _probeTextLora;
  final LiteRtLmTurnUsage? Function()? _readLastTurnUsage;
  final String? Function()? _readNpuResolvedSettingsAbiUnsupportedReason;
  final void Function()? _clearNpuTurnPlacement;
  final void Function(int)? _seedNpuTurnIdFloor;
  final LiteRtLmServiceInitializer? _initializeWithSelectedSignatures;
  final bool Function()? _supportsToolCallConstraintProbe;
  final LiteRtLmToolConstraintProbeResult Function(
    String toolsJson, {
    String? toolChoiceJson,
  })?
  _probeToolCallConstraint;
  final LiteRtLmServiceConversationCreator?
  _createConversationWithToolConstraints;
  final LiteRtLmServiceMessageGenerator? _generateMessageJsonWithToolChoice;

  @override
  void configureResponseThinkingTags({
    required String startTag,
    required String endTag,
  }) =>
      _client.configureResponseThinkingTags(startTag: startTag, endTag: endTag);
  @override
  bool get supportsAsrBridge => _client.supportsAsrBridge;
  @override
  bool get supportsSamplingPenalties =>
      _probeRuntimeCapability?.call(
        (runtime) => runtime.supportsSamplingPenalties,
      ) ??
      _client.supportsSamplingPenalties;
  @override
  bool get supportsThinkingBudget =>
      _probeRuntimeCapability?.call(
        (runtime) => runtime.supportsThinkingBudget,
      ) ??
      _client.supportsThinkingBudget;
  @override
  bool get supportsFinishReasons =>
      _probeRuntimeCapability?.call(
        (runtime) => runtime.supportsFinishReasons,
      ) ??
      _client.supportsFinishReasons;
  @override
  bool get supportsJsonSchemaConstraints =>
      _client.supportsJsonSchemaConstraints;
  @override
  bool get supportsJsonSchemaThinking => _client.supportsJsonSchemaThinking;
  @override
  bool get supportsToolCallConstraintProbe =>
      _supportsToolCallConstraintProbe?.call() ?? false;
  @override
  LiteRtLmToolConstraintProbeResult probeToolCallConstraint(
    String toolsJson, {
    String? toolChoiceJson,
  }) =>
      _probeToolCallConstraint?.call(
        toolsJson,
        toolChoiceJson: toolChoiceJson,
      ) ??
      LiteRtLmToolConstraintProbeResult.rejected;
  @override
  bool get supportsMessageRendering => _client.supportsMessageRendering;
  @override
  String? get textLoraUnsupportedReason => _probeTextLora == null
      ? 'uses the legacy C API without a text LoRA capability probe'
      : _probeTextLora();
  @override
  int? resolveDefaultVisualTokenBudget(int preferredBudget) =>
      _resolveVisualTokenBudget == null
      ? preferredBudget
      : _resolveVisualTokenBudget(preferredBudget);
  @override
  LiteRtLmFinishReason? get lastFinishReason => _client.lastFinishReason;
  @override
  LiteRtLmTurnUsage? get lastTurnUsage => _readLastTurnUsage?.call();
  @override
  LiteRtLmNpuPlacementReport? get npuPlacement => _client.npuPlacement;

  @override
  String? get npuResolvedSettingsAbiUnsupportedReason =>
      _readNpuResolvedSettingsAbiUnsupportedReason?.call();
  @override
  void clearNpuTurnPlacement() => _clearNpuTurnPlacement?.call();
  @override
  void seedNpuTurnIdFloor(int lastTurnId) =>
      _seedNpuTurnIdFloor?.call(lastTurnId);
  @override
  LiteRtLmNativeSettlement get nativeSettlement => _client.nativeSettlement;
  @override
  ({bool vision, bool audio, bool speculativeDecoding})? bundleCapabilities(
    String modelPath,
  ) => _client.bundleCapabilities(modelPath);
  @override
  LiteRtLmAsrRuntimeSession createAsrSession(LiteRtLmAsrRuntimeConfig config) =>
      _client.createAsrSession(config);
  @override
  Future<LiteRtLmEmbeddingRuntimeSession> createEmbeddingSession({
    required String modelPath,
    required String backend,
    required String cacheDir,
    required int maxInputLength,
    required int numberOfThreads,
  }) => _client.createEmbeddingSession(
    modelPath: modelPath,
    backend: backend,
    cacheDir: cacheDir,
    maxInputLength: maxInputLength,
    numberOfThreads: numberOfThreads,
  );
  @override
  Future<void> initialize({
    required String modelPath,
    String backend = 'gpu',
    String? visionBackend,
    String? audioBackend,
    int maxTokens = 4096,
    int outputTokens = 256,
    int? prefillTokens,
    int? maxNumImages,
    String? cacheDir,
    bool speculativeDecoding = true,
    int minLogLevel = 3,
    LiteRtLmActivationDataType? activationDataType,
    int? prefillChunkSize,
    bool? parallelFileSectionLoading,
    String? dispatchLibDir,
    int? numberOfThreads,
    List<String>? selectedSignatures,
  }) {
    if (selectedSignatures != null) {
      final initialize = _initializeWithSelectedSignatures;
      if (initialize == null) throw liteRtLmSelectedSignaturesUnsupported();
      return initialize(
        modelPath: modelPath,
        backend: backend,
        visionBackend: visionBackend,
        audioBackend: audioBackend,
        maxTokens: maxTokens,
        outputTokens: outputTokens,
        prefillTokens: prefillTokens,
        maxNumImages: maxNumImages,
        cacheDir: cacheDir,
        speculativeDecoding: speculativeDecoding,
        minLogLevel: minLogLevel,
        activationDataType: activationDataType,
        prefillChunkSize: prefillChunkSize,
        parallelFileSectionLoading: parallelFileSectionLoading,
        dispatchLibDir: dispatchLibDir,
        numberOfThreads: numberOfThreads,
        selectedSignatures: selectedSignatures,
      );
    }
    return _client.initialize(
      modelPath: modelPath,
      backend: backend,
      visionBackend: visionBackend,
      audioBackend: audioBackend,
      maxTokens: maxTokens,
      outputTokens: outputTokens,
      prefillTokens: prefillTokens,
      maxNumImages: maxNumImages,
      cacheDir: cacheDir,
      speculativeDecoding: speculativeDecoding,
      minLogLevel: minLogLevel,
      activationDataType: activationDataType,
      prefillChunkSize: prefillChunkSize,
      parallelFileSectionLoading: parallelFileSectionLoading,
      dispatchLibDir: dispatchLibDir,
      numberOfThreads: numberOfThreads,
    );
  }

  @override
  void createConversation({
    String? systemMessage,
    String? promptTemplate,
    List<Map<String, dynamic>>? messages,
    List<Map<String, dynamic>>? tools,
    Map<String, dynamic>? extraContext,
    double temperature = 0.8,
    int topK = 40,
    double topP = 0.95,
    int seed = 1,
    bool npuBackend = false,
    String? loraPath,
    bool jsonSchemaConstraints = false,
    bool toolCallConstraints = false,
  }) {
    final creator = _createConversationWithToolConstraints;
    if (creator != null) {
      creator(
        systemMessage: systemMessage,
        promptTemplate: promptTemplate,
        messages: messages,
        tools: tools,
        extraContext: extraContext,
        temperature: temperature,
        topK: topK,
        topP: topP,
        seed: seed,
        npuBackend: npuBackend,
        loraPath: loraPath,
        jsonSchemaConstraints: jsonSchemaConstraints,
        toolCallConstraints: toolCallConstraints,
      );
      return;
    }
    if (toolCallConstraints) {
      throw LlamaUnsupportedException(
        'LiteRT-LM native tool-call constraints require a runtime exporting '
        'tool-call constraint probe ABI 1 and optional_args_set_tool_choice.',
      );
    }
    _client.createConversation(
      systemMessage: systemMessage,
      promptTemplate: promptTemplate,
      messages: messages,
      tools: tools,
      extraContext: extraContext,
      temperature: temperature,
      topK: topK,
      topP: topP,
      seed: seed,
      npuBackend: npuBackend,
      loraPath: loraPath,
      jsonSchemaConstraints: jsonSchemaConstraints,
    );
  }

  @override
  void setMinLogLevel(int level) => _client.setMinLogLevel(level);
  @override
  List<int> tokenize(String text, {bool addSpecial = true}) =>
      _client.tokenize(text, addSpecial: addSpecial);
  @override
  String detokenize(List<int> tokens) => _client.detokenize(tokens);
  @override
  String renderMessageToString(Map<String, dynamic> message) =>
      _client.renderMessageToString(message);
  @override
  Stream<String> generate(
    String prompt, {
    int? maxOutputTokens,
    double? repetitionPenalty,
    double? presencePenalty,
  }) => _client.generate(
    prompt,
    maxOutputTokens: maxOutputTokens,
    repetitionPenalty: repetitionPenalty,
    presencePenalty: presencePenalty,
  );
  @override
  Stream<String> generateMessageJson(
    String messageJson, {
    Map<String, dynamic>? extraContext,
    int? visualTokenBudget,
    int? maxOutputTokens,
    double? repetitionPenalty,
    double? presencePenalty,
    int? thinkingTokenBudget,
    String? jsonSchema,
    String? toolChoiceJson,
  }) {
    final generator = _generateMessageJsonWithToolChoice;
    if (generator != null) {
      return generator(
        messageJson,
        extraContext: extraContext,
        visualTokenBudget: visualTokenBudget,
        maxOutputTokens: maxOutputTokens,
        repetitionPenalty: repetitionPenalty,
        presencePenalty: presencePenalty,
        thinkingTokenBudget: thinkingTokenBudget,
        jsonSchema: jsonSchema,
        toolChoiceJson: toolChoiceJson,
      );
    }
    if (toolChoiceJson != null) {
      throw LlamaUnsupportedException(
        'LiteRT-LM per-turn toolChoiceJson requires a runtime exporting '
        'litert_lm_conversation_optional_args_set_tool_choice.',
      );
    }
    return _client.generateMessageJson(
      messageJson,
      extraContext: extraContext,
      visualTokenBudget: visualTokenBudget,
      maxOutputTokens: maxOutputTokens,
      repetitionPenalty: repetitionPenalty,
      presencePenalty: presencePenalty,
      thinkingTokenBudget: thinkingTokenBudget,
      jsonSchema: jsonSchema,
    );
  }

  @override
  Future<LiteRtLmRuntimeResult> run({
    required String prompt,
    int warmupRuns = 1,
    int measuredRuns = 3,
  }) => _client.run(
    prompt: prompt,
    warmupRuns: warmupRuns,
    measuredRuns: measuredRuns,
  );
  @override
  LiteRtLmRuntimeMetrics readMetrics({required int wallMilliseconds}) =>
      _client.readMetrics(wallMilliseconds: wallMilliseconds);
  @override
  void cancel() => _client.cancel();
  @override
  void dispose() => _client.dispose();
}
