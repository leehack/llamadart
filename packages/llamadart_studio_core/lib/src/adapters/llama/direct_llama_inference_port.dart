import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:llamadart/llamadart.dart';
import 'package:meta/meta.dart';
import 'package:synchronized/synchronized.dart';

import '../../domain/studio_android_npu.dart';
import '../../domain/studio_message.dart';
import '../../domain/studio_model_descriptor.dart';
import '../../domain/studio_runtime_snapshot.dart';
import '../../domain/studio_settings.dart';
import '../../domain/studio_tool_execution_exception.dart';
import '../../ports/engine_lease_port.dart';
import '../../ports/inference_port.dart';
import '../../ports/model_storage_port.dart';
import '../../reactive/state_store.dart';
import '../../services/discovery/system_memory_reader.dart';
import '../../services/mcp/mcp_tool_schema_adapter.dart';
import '../../services/studio_tool_registry.dart';

part 'direct_llama_inference_helpers.dart';

/// Production [StudioInferencePort] powered directly by `llamadart`'s
/// [LlamaEngine], [ChatSession], [LlamaStructuredOutput], and tool loop.
class DirectLlamaInferencePort
    implements StudioChatPrefixPreparation, SharedLlamaEngineProvider {
  /// Creates a [DirectLlamaInferencePort].
  DirectLlamaInferencePort({
    LlamaBackend? backend,
    ModelDownloadManager? downloadManager,
    StudioToolCatalog? toolCatalog,
    SystemMemoryReader systemMemoryReader = readSystemMemory,
    StudioAndroidNpu androidNpu = const StudioAndroidNpu.unavailable(),
  }) : _androidNpu = androidNpu,
       _systemMemoryReader = systemMemoryReader,
       _engine = LlamaEngine(
         backend ?? LlamaBackend.withTextHistory(),
         modelDownloadManager: downloadManager,
       ),
       _toolCatalog = toolCatalog ?? StudioToolRegistry();

  final SystemMemoryReader _systemMemoryReader;
  final StudioAndroidNpu _androidNpu;
  final LlamaEngine _engine;
  final StudioToolCatalog _toolCatalog;
  final StateStore<StudioRuntimeSnapshot> _runtimeStore =
      StateStore<StudioRuntimeSnapshot>(const StudioRuntimeSnapshot());
  final Lock _lifecycleLock = Lock();

  bool _isDisposed = false;
  bool _cancelRequested = false;
  String? _activeOperationLabel;
  Completer<void>? _activeOperationDone;
  bool _canPrepareChatPrefix = false;
  bool _liteRtNpuLoaded = false;
  List<SpeculativeDecodingStrategy>? _unsupportedSpeculativeStrategies;
  int _prefixEpoch = 0;
  TextGenerationTask? _prefixTask;

  /// Underlying `llamadart` [LlamaEngine] (exposed for lifecycle diagnostics;
  /// shared callers should coordinate access via [SharedLlamaEngineProvider]).
  LlamaEngine get engine => _engine;

  @override
  bool get isEngineReady => !_isDisposed && _engine.isReady;

  /// Whether a turn, benchmark, or shared-engine embedding pass is currently
  /// executing on [_engine].
  bool get isBusy => _activeOperationLabel != null;

  /// Human-readable label of the currently executing operation, if any.
  String? get activeOperationLabel => _activeOperationLabel;

  /// Runs [action] exclusively on the shared [LlamaEngine], failing fast with
  /// an actionable [LlamaStateException] if another workspace is already using
  /// the engine.
  @override
  Future<T> runExclusiveOnEngine<T>(
    String label,
    Future<T> Function(LlamaEngine engine) action,
  ) async {
    _acquireBusySlot(label);
    try {
      await _cancelChatPrefix();
      return await action(_engine);
    } finally {
      await _finishEngineOperation(_refreshLoadReport());
    }
  }

  Future<void> _finishEngineOperation(
    Future<LlamaLoadReport?> loadReport,
  ) async {
    try {
      await loadReport;
    } finally {
      _releaseBusySlot();
    }
  }

  Future<LlamaLoadReport?> _refreshLoadReport() async {
    if (!isEngineReady || !_runtimeStore.state.isReady) return null;

    // LiteRT-LM can settle on a different device during its first generation.
    final loadReport = await _safeLoadReport();
    if (loadReport == null || !isEngineReady || !_runtimeStore.state.isReady) {
      return null;
    }
    _runtimeStore.update(
      (StudioRuntimeSnapshot s) => s.copyWith(loadReport: loadReport),
    );
    return loadReport;
  }

  void _acquireBusySlot(String label) {
    if (_isDisposed) {
      throw LlamaStateException('Inference engine has been disposed.');
    }
    final active = _activeOperationLabel;
    if (active != null) {
      throw LlamaStateException(
        'The active model is currently busy ($active). '
        'Stop the running generation or wait for it to finish.',
      );
    }
    _activeOperationLabel = label;
    _activeOperationDone = Completer<void>();
  }

  void _releaseBusySlot() {
    final done = _activeOperationDone;
    _activeOperationLabel = null;
    _activeOperationDone = null;
    if (done != null && !done.isCompleted) {
      done.complete();
    }
  }

  Future<void> _cancelAndDrainActiveOperation() async {
    await _cancelChatPrefix();
    final done = _activeOperationDone;
    if (done == null) {
      return;
    }
    cancelGeneration();
    try {
      await done.future.timeout(const Duration(seconds: 5));
    } catch (_) {}
  }

  @override
  bool get supportsChatPrefixPreparation =>
      _canPrepareChatPrefix && isEngineReady;

  @override
  bool get speculativeFallbackActive =>
      _unsupportedSpeculativeStrategies != null;

  @override
  void prepareChatPrefix(String? systemPrompt, {bool enableThinking = false}) {
    final epoch = ++_prefixEpoch;
    final previous = _prefixTask;
    previous?.cancel();
    if (systemPrompt == null || !_isIdleForPrefix) return;
    unawaited(
      _prepareChatPrefix(systemPrompt, enableThinking, epoch, previous),
    );
  }

  bool get _isIdleForPrefix =>
      supportsChatPrefixPreparation && !isBusy && !_lifecycleLock.locked;

  Future<void> _prepareChatPrefix(
    String systemPrompt,
    bool enableThinking,
    int epoch,
    TextGenerationTask? previous,
  ) async {
    if (previous != null) await previous.done;
    if (epoch != _prefixEpoch || !_isIdleForPrefix) return;
    const marker = 'Studio prefix preparation placeholder 8642';
    try {
      // Some templates require a user turn or put the system text inside it.
      // Keep only the text before the placeholder, and let llama.cpp match IDs.
      final rendered = await _engine.chatTemplate(
        [
          LlamaChatMessage.fromText(
            role: LlamaChatRole.system,
            text: systemPrompt,
          ),
          const LlamaChatMessage.fromText(
            role: LlamaChatRole.user,
            text: marker,
          ),
        ],
        enableThinking: enableThinking,
        addAssistant: false,
        includeTokenCount: false,
      );
      if (epoch != _prefixEpoch || !_isIdleForPrefix) return;
      final systemStart = rendered.prompt.indexOf(systemPrompt);
      if (systemStart < 0) return;
      final boundary = rendered.prompt.indexOf(
        marker,
        systemStart + systemPrompt.length,
      );
      if (boundary < 0) return;
      final task = _engine.generateTask(
        rendered.prompt.substring(0, boundary),
        params: const GenerationParams(maxTokens: 0),
      );
      _prefixTask = task;
      await task.done;
      if (identical(_prefixTask, task)) _prefixTask = null;
    } catch (_) {
      // Unsupported templates must leave ordinary generation available.
    }
  }

  Future<void> _cancelChatPrefix() async {
    _prefixEpoch++;
    final task = _prefixTask;
    if (task == null) return;
    task.cancel();
    await task.done;
  }

  @override
  ReadOnlyStore<StudioRuntimeSnapshot> get runtimeStore => _runtimeStore;

  @override
  Future<void> refreshHardwareDiagnostics() async {
    if (_isDisposed) {
      return;
    }
    final ram = _safeSystemMemory();
    _runtimeStore.update(
      (StudioRuntimeSnapshot s) => s.copyWith(
        systemRamTotalBytes: ram.totalBytes,
        systemRamAvailableBytes: ram.availableBytes,
      ),
    );
    try {
      final devices = await _engine.listGpuDevices();
      final vram = await _engine.getVramInfo();
      final backends = await _engine.getAvailableBackends();
      _runtimeStore.update(
        (StudioRuntimeSnapshot s) => s.copyWith(
          gpuDevices: devices,
          vramTotalBytes: vram.total,
          vramFreeBytes: vram.free,
          availableBackends: backends,
        ),
      );
    } catch (_) {
      // Some platforms/stubs only report devices once initialized.
    }
  }

  @override
  Future<void> loadModel({
    required ResolvedModelAssets assets,
    required StudioSettings settings,
    required bool isWeb,
    int? autoTunedFromContextSize,
  }) async {
    final projectorSource = assets.companionSources['projector'];
    await _loadInternal(
      descriptor: assets.descriptor,
      model: LlamaModel(assets.primarySource, projector: projectorSource),
      settings: settings,
      isWeb: isWeb,
      autoTunedFromContextSize: autoTunedFromContextSize,
      verifiedPrimarySha256: assets.verifiedPrimarySha256,
    );
  }

  @override
  Future<void> loadCustomSource({
    required StudioModelDescriptor descriptor,
    required StudioSettings settings,
    required bool isWeb,
  }) async {
    final primary = descriptor.primarySource(isWeb: isWeb);
    final projector = descriptor.projectorCompanion?.toModelSource(
      isWeb: isWeb,
    );
    await _loadInternal(
      descriptor: descriptor,
      model: LlamaModel(primary, projector: projector),
      settings: settings,
      isWeb: isWeb,
    );
  }

  Future<void> _loadInternal({
    required StudioModelDescriptor descriptor,
    required LlamaModel model,
    required StudioSettings settings,
    required bool isWeb,
    int? autoTunedFromContextSize,
    String? verifiedPrimarySha256,
  }) {
    return _lifecycleLock.synchronized(() async {
      _canPrepareChatPrefix = false;
      _unsupportedSpeculativeStrategies = null;
      await _cancelAndDrainActiveOperation();

      _runtimeStore.update(
        (StudioRuntimeSnapshot s) => s.copyWith(
          phase: StudioEnginePhase.loading,
          activeDescriptor: descriptor,
          activeModelLabel: descriptor.name,
          clearLoadReport: true,
          clearAutoTunedFromContextSize: true,
          clearLoadProgress: true,
          statusMessage: 'Initializing ${descriptor.name}...',
          clearErrorMessage: true,
        ),
      );

      try {
        await LlamaLogging.configure(
          level: settings.logLevel,
          nativeLevel: settings.nativeLogLevel,
        );

        final effectiveBytes = descriptor.effectiveSizeBytes(isWeb: isWeb);
        final tunedSettings = settings.copyWith(
          modelBytesHint: effectiveBytes > 0
              ? effectiveBytes
              : settings.modelBytesHint,
        );
        if (StudioAndroidNpu.isMediaTekModel(descriptor) &&
            !model.source.isLocal) {
          throw LlamaUnsupportedException(
            'Import the MediaTek MT6989 model from a verified local file.',
          );
        }
        final format = descriptor.format;
        final liteRtNpuParams = format == ModelFormat.liteRtLm
            ? _androidNpu.modelParams(
                descriptor: descriptor,
                settings: tunedSettings,
                isWeb: isWeb,
                verifiedPrimarySha256: verifiedPrimarySha256,
              )
            : null;
        final hexagonParams = format == ModelFormat.gguf
            ? _androidNpu.hexagonModelParams(
                descriptor: descriptor,
                settings: tunedSettings,
                isWeb: isWeb,
              )
            : null;
        final params =
            liteRtNpuParams ??
            hexagonParams ??
            tunedSettings.toModelParams(format: format, isWeb: isWeb);

        final check = await _engine.checkLoad(model, params: params);
        if (check.status == LlamaLoadCheckStatus.unsupported) {
          throw LlamaUnsupportedException(
            check.reason ??
                check.error?.toString() ??
                'This model configuration is unsupported on the current runtime.',
          );
        }

        await _engine.setModel(
          model,
          params: params,
          onProgress: (ModelDownloadProgress progress) {
            _runtimeStore.update(
              (StudioRuntimeSnapshot s) => s.copyWith(
                loadProgressFraction: progress.fraction,
                clearLoadProgress:
                    progress.fraction == null || progress.fraction! >= 1,
                statusMessage:
                    progress.fraction != null && progress.fraction! >= 1
                    ? 'Initializing runtime weights...'
                    : 'Downloading runtime model files...',
              ),
            );
          },
        );

        _liteRtNpuLoaded = liteRtNpuParams != null;
        final runtimeCapabilities = await _engine.capabilities;
        final capabilities = _liteRtNpuLoaded
            ? StudioAndroidNpu.chatCapabilities(descriptor, runtimeCapabilities)
            : runtimeCapabilities;
        final backendName = await _safeString(_engine.getBackendName, 'Auto');
        final availableBackends = await _safeString(
          _engine.getAvailableBackends,
          '',
        );
        final resolvedCtx = await _safeInt(_engine.getContextSize);
        final resolvedLayers = await _safeNullableInt(
          _engine.getResolvedGpuLayers,
        );
        final vram = await _safeVram();
        final ram = _safeSystemMemory();
        final devices = await _safeDevices();
        final metadata = await _safeMetadata();
        final perf = await _safePerf();
        final loadReport = await _safeLoadReport();

        // Only admit a model architecture qualified for native prefix reuse.
        _canPrepareChatPrefix =
            !isWeb &&
            capabilities.runtime == LlamaRuntime.llamaCpp &&
            metadata['general.architecture'] == 'gemma4';

        _runtimeStore.set(
          StudioRuntimeSnapshot(
            phase: StudioEnginePhase.ready,
            activeDescriptor: descriptor,
            activeModelLabel: descriptor.name,
            backendName: backendName,
            availableBackends: availableBackends,
            capabilities: capabilities,
            resolvedContextSize: resolvedCtx,
            resolvedGpuLayers: resolvedLayers,
            loadReport: loadReport,
            autoTunedFromContextSize: autoTunedFromContextSize,
            loadedEngineSignature: tunedSettings.engineLoadSignature(
              isWeb: isWeb,
            ),
            vramTotalBytes: vram.total,
            vramFreeBytes: vram.free,
            systemRamTotalBytes: ram.totalBytes,
            systemRamAvailableBytes: ram.availableBytes,
            gpuDevices: devices,
            metadata: _selectDisplayMetadataHelper(metadata),
            perfContext: perf,
          ),
        );
      } catch (error) {
        _runtimeStore.update(
          (StudioRuntimeSnapshot s) => s.copyWith(
            phase: StudioEnginePhase.error,
            clearLoadProgress: true,
            clearStatusMessage: true,
            errorMessage: error.toString(),
          ),
        );
        rethrow;
      }
    });
  }

  @override
  Future<void> unloadModel() {
    return _lifecycleLock.synchronized(() async {
      _canPrepareChatPrefix = false;
      _unsupportedSpeculativeStrategies = null;
      await _cancelAndDrainActiveOperation();
      if (!_engine.isReady) {
        _runtimeStore.update(
          (StudioRuntimeSnapshot s) => s.copyWith(
            phase: StudioEnginePhase.unloaded,
            clearActiveDescriptor: true,
            clearActiveModelLabel: true,
            clearCapabilities: true,
            clearLoadReport: true,
            clearAutoTunedFromContextSize: true,
            clearLoadedEngineSignature: true,
            clearPerfContext: true,
            clearErrorMessage: true,
          ),
        );
        return;
      }
      _runtimeStore.update(
        (StudioRuntimeSnapshot s) => s.copyWith(
          phase: StudioEnginePhase.unloading,
          statusMessage: 'Releasing model buffers...',
        ),
      );
      await _engine.unloadModel();
      final vram = await _safeVram();
      final ram = _safeSystemMemory();
      _runtimeStore.update(
        (StudioRuntimeSnapshot s) => StudioRuntimeSnapshot(
          phase: StudioEnginePhase.unloaded,
          availableBackends: s.availableBackends,
          gpuDevices: s.gpuDevices,
          vramTotalBytes: vram.total,
          vramFreeBytes: vram.free,
          systemRamTotalBytes: ram.totalBytes,
          systemRamAvailableBytes: ram.availableBytes,
        ),
      );
    });
  }

  @override
  Stream<StudioTurnEvent> streamTurn(StudioTurnRequest request) async* {
    if (!_engine.isReady) {
      throw LlamaStateException(
        'Load a model in Model Hub before sending a message.',
      );
    }
    if (request.history.isEmpty) {
      throw LlamaArgumentException('Turn history cannot be empty.');
    }

    _acquireBusySlot('Chat / Agent generation');
    _cancelRequested = false;
    // Share the report between the completion event and cleanup on every exit.
    late final loadReport = _refreshLoadReport();
    try {
      await _cancelChatPrefix();
      if (_cancelRequested) return;
      yield* _streamTurnBody(request, () => loadReport);
    } finally {
      await _finishEngineOperation(loadReport);
    }
  }

  Stream<StudioTurnEvent> _streamTurnBody(
    StudioTurnRequest request,
    Future<LlamaLoadReport?> Function() captureLoadReport,
  ) async* {
    final snapshot = _runtimeStore.state;
    final requiredToolName = request.requiredToolName;
    final toolChoice = requiredToolName == null
        ? request.toolChoice
        : ToolChoice.required;
    // Required tool choice routes LiteRT-LM through rendered-prompt generation.
    if (_liteRtNpuLoaded && toolChoice == ToolChoice.required) {
      throw LlamaUnsupportedException(
        'ToolChoice.required is unavailable on Android LiteRT-LM NPU. '
        'Use automatic tool calling on a supported model or choose a compatible CPU or GPU model.',
      );
    }
    final capabilities = snapshot.capabilities ?? await _engine.capabilities;
    final tensorNpuThinking =
        _liteRtNpuLoaded &&
        StudioAndroidNpu.isTensorModel(snapshot.activeDescriptor) &&
        request.settings.thinkingEnabled;
    final settings = _liteRtNpuLoaded
        ? request.settings.copyWith(
            thinkingEnabled: tensorNpuThinking,
            thinkingBudgetTokens: 0,
          )
        : request.settings;
    final requestedGenParams = settings.toGenerationParams(
      capabilities: capabilities,
    );
    // llama.cpp clears the KV cache before a speculative attempt fails, which
    // would wipe the prewarmed prefix on every later turn.
    final baseGenParams = speculativeFallbackActive
        ? requestedGenParams.copyWith(
            speculativeDecoding: false,
            clearSpeculativeDecodingConfig: true,
          )
        : requestedGenParams;

    final systemPromptText = StudioTurnRequest.joinSystemPrompt(
      request.systemPrompt,
      request.extraSystemContext,
    );
    final effectiveMaxContext =
        snapshot.resolvedContextSize ?? request.settings.contextSize;

    final session = ChatSession(
      _engine,
      maxContextTokens: effectiveMaxContext,
      systemPrompt: systemPromptText,
    );

    // Seed prior messages up to (but excluding) the trailing user turn.
    final priorMessages = request.history.sublist(
      0,
      request.history.length - 1,
    );
    for (final msg in _toLlamaHistoryHelper(priorMessages)) {
      session.addMessage(msg);
    }

    final latestTurn = request.history.last;
    final latestParts = _toUserPartsHelper(latestTurn);
    final hasMediaParts = request.history.any(
      (StudioMessage m) => !m.isError && m.attachments.isNotEmpty,
    );

    // Prepare optional structured output grammar.
    LlamaStructuredOutput<Object?>? structuredOutput;
    Map<String, dynamic>? responseFormat;
    final rawSchema = request.jsonSchema?.trim();
    if (rawSchema != null && rawSchema.isNotEmpty) {
      if (!capabilities.supportsStructuredOutput) {
        throw LlamaUnsupportedException(
          'The loaded runtime does not support strict JSON Schema output. '
          'Choose a runtime with grammar constraints or clear the schema.',
        );
      }
      final decodedSchema = jsonDecode(rawSchema);
      if (decodedSchema is! Map) {
        throw LlamaArgumentException('The JSON Schema must be an object.');
      }
      structuredOutput = LlamaStructuredOutput<Object?>.jsonValueSchema(
        schema: Map<String, dynamic>.from(decodedSchema),
        decoder: (Object? value) => value,
      );
      responseFormat = structuredOutput.responseFormat;
    }

    // Prepare active tools when supported and no strict JSON schema overrides.
    final effectiveToolsEnabled =
        request.toolsEnabledOverride ?? request.settings.toolsEnabled;
    final requestedTools = effectiveToolsEnabled && responseFormat == null
        ? _mergeToolDefinitionsHelper(
            request.includeBuiltInTools
                ? _toolCatalog.resolveTools(
                    enabledNames: request.settings.enabledBuiltInTools,
                    customDeclarationsJson:
                        request.settings.customToolDeclarationsJson,
                  )
                : const <ToolDefinition>[],
            request.extraTools,
          )
        : const <ToolDefinition>[];
    var rawTools = capabilities.supportsToolCalling
        ? requestedTools
        : const <ToolDefinition>[];
    final availabilityNotices = <StudioToolAvailabilityNotice>[];
    void recordNotices(List<StudioToolAvailabilityNotice> notices) {
      final byName = <String, StudioToolAvailabilityNotice>{
        for (final notice in availabilityNotices) notice.toolName: notice,
        for (final notice in notices) notice.toolName: notice,
      };
      availabilityNotices
        ..clear()
        ..addAll(byName.values);
      final unavailable = availabilityNotices.where(
        (notice) => notice.isUnavailable,
      );
      if (unavailable.isNotEmpty) {
        session.systemPrompt = <String>[
          ?systemPromptText,
          'Unavailable tools for this turn: ${unavailable.map((notice) => '${notice.toolName}: ${notice.reason}').join('; ')}',
          'Do not claim to call unavailable tools. Use an available tool or explain the limitation.',
        ].join('\n\n');
      }
    }

    if (!capabilities.supportsToolCalling &&
        toolChoice != ToolChoice.none &&
        requestedTools.isNotEmpty) {
      if (toolChoice == ToolChoice.required) {
        throw LlamaUnsupportedException(
          'The loaded runtime does not support tool calling for this required-tool turn. '
          'Choose a runtime/model with tool support.',
        );
      }
      recordNotices([
        for (final tool in requestedTools)
          StudioToolAvailabilityNotice(
            toolName: tool.name,
            reason:
                _liteRtNpuLoaded &&
                    StudioAndroidNpu.isMediaTekModel(snapshot.activeDescriptor)
                ? StudioAndroidNpu.textChatOnlyReason
                : 'The loaded runtime does not support tool calling. Choose a compatible model/runtime or disable this tool.',
          ),
      ]);
      yield StudioToolAvailabilityEvent(List.unmodifiable(availabilityNotices));
    }
    if (toolChoice == ToolChoice.none) {
      rawTools = const <ToolDefinition>[];
    } else if (requiredToolName != null) {
      rawTools = rawTools
          .where((tool) => tool.name == requiredToolName)
          .toList();
      if (rawTools.isEmpty) {
        throw LlamaUnsupportedException(
          'Required tool "$requiredToolName" is not enabled or available.',
        );
      }
    }
    if (toolChoice == ToolChoice.required && rawTools.isEmpty) {
      throw LlamaUnsupportedException(
        'No enabled tools are available for this required-tool turn.',
      );
    }

    final int? effectiveBudgetTokens = settings.thinkingEnabled
        ? (settings.thinkingBudgetTokens > 0
              ? settings.thinkingBudgetTokens
              : _liteRtNpuLoaded
              ? null
              : (baseGenParams.maxTokens * 0.55).round().clamp(32, 1536))
        : null;
    final nativeBudgetEligible =
        effectiveBudgetTokens != null &&
        capabilities.supportsThinkingBudget &&
        !hasMediaParts &&
        responseFormat == null;
    GenerationParams resolveParams(GenerationParams params) =>
        resolveTurnGenerationParams(
          baseGenParams: params,
          capabilities: capabilities,
          hasMediaParts: hasMediaParts,
          hasResponseFormat: responseFormat != null,
          effectiveBudgetTokens: effectiveBudgetTokens,
          explicitThinkingBudgetTokens: settings.thinkingBudgetTokens,
        );
    var genParams = resolveParams(baseGenParams);

    final speculativeMode = request.settings.speculativeMode;
    StudioSpeculativeFallbackEvent mtpFallbackEvent() {
      final gemma4Gguf =
          snapshot.activeDescriptor?.format == ModelFormat.gguf &&
          snapshot.metadata['general.architecture'] == 'gemma4';
      return StudioSpeculativeFallbackEvent(
        speculativeMode,
        hint: speculativeMode == StudioSpeculativeMode.mtp && gemma4Gguf
            ? 'Standard Gemma 4 target GGUFs lack embedded MTP layers and '
                  'need a compatible external drafter, such as '
                  'unsloth/gemma-4-E2B-it-GGUF/mtp-gemma-4-E2B-it.gguf for E2B. '
                  'On Pixel 9 Pro, Gemma 4 E2B measured 15.7 tok/s with '
                  'plain decoding and 10.5–13.2 tok/s with MTP.'
            : null,
      );
    }

    final unsupportedMtp =
        _unsupportedSpeculativeStrategies?.contains(
          SpeculativeDecodingStrategy.mtp,
        ) ??
        false;
    if (!_cancelRequested &&
        unsupportedMtp &&
        speculativeMode == StudioSpeculativeMode.mtp &&
        resolveParams(requestedGenParams).isSpeculativeDecodingEnabled) {
      yield mtpFallbackEvent();
    }

    final stopwatch = Stopwatch()..start();
    int? firstTokenMs;
    int? thinkingStartMs;
    int? thinkingEndMs;
    var generatedTokens = 0;
    int? promptTokens;
    var hasReportedCompletionTokens = false;
    var reachedTokenLimit = false;
    final textBuffer = StringBuffer();
    final thinkingBuffer = StringBuffer();
    final invocations = <StudioToolInvocation>[];
    final dispatchValidators = <ToolDefinition, ToolDefinition>{};
    final transcript = <StudioTurnTranscriptEntry>[];
    void recordMessage(LlamaChatMessage message) {
      if (message.role == LlamaChatRole.assistant ||
          message.role == LlamaChatRole.tool) {
        transcript.add(_toStudioTranscriptEntryHelper(message));
      }
    }

    final usedToolCallIds = <String>{};

    final templateKwargs =
        _liteRtNpuLoaded &&
            settings.thinkingEnabled &&
            effectiveBudgetTokens == null
        ? <String, dynamic>{'enable_thinking': settings.thinkingEnabled}
        : _buildThinkingTemplateKwargsHelper(
            settings: settings,
            capabilities: capabilities,
            effectiveBudgetTokens: effectiveBudgetTokens,
          );

    var currentParts = latestParts;
    var round = 0;

    while (!_cancelRequested) {
      final roundToolCalls = <LlamaCompletionChunkToolCall>[];
      final roundText = StringBuffer();

      Stream<LlamaCompletionChunk> openRoundStream() => session.create(
        currentParts,
        params: genParams,
        tools: rawTools.isEmpty ? null : rawTools,
        toolChoice: rawTools.isEmpty
            ? null
            : (round == 0 ? toolChoice : ToolChoice.auto),
        enableThinking: settings.thinkingEnabled,
        chatTemplateKwargs: templateKwargs,
        responseFormat: responseFormat,
        onMessageAdded: recordMessage,
      );

      var retriedWithoutSpeculative = false;
      var retriedWithoutNativeBudget = false;
      var retriedWithLegacyTools = false;
      while (!_cancelRequested) {
        var roundGeneratedTokens = 0;
        try {
          await for (final chunk in openRoundStream()) {
            if (_cancelRequested) {
              break;
            }
            final thinkingDelta = chunk.thinking;
            if (thinkingDelta.isNotEmpty) {
              firstTokenMs ??= stopwatch.elapsedMilliseconds;
              thinkingStartMs ??= stopwatch.elapsedMilliseconds;
              thinkingEndMs = stopwatch.elapsedMilliseconds;
              generatedTokens++;
              roundGeneratedTokens++;
              thinkingBuffer.write(thinkingDelta);
              yield StudioThinkingDeltaEvent(thinkingDelta);
              if (_cancelRequested) {
                break;
              }
            }

            final textDelta = chunk.text;
            if (textDelta.isNotEmpty) {
              firstTokenMs ??= stopwatch.elapsedMilliseconds;
              generatedTokens++;
              roundGeneratedTokens++;
              roundText.write(textDelta);
              textBuffer.write(textDelta);
              yield StudioTextDeltaEvent(textDelta);
              if (_cancelRequested) {
                break;
              }
            }

            if (chunk.toolCalls.isNotEmpty) {
              roundToolCalls.addAll(chunk.toolCalls);
            }

            if (chunk.finishReason == LlamaFinishReason.length) {
              reachedTokenLimit = true;
            }
            final usage = chunk.usage;
            if (usage != null) {
              promptTokens = usage.promptTokens;
              if (usage.completionTokens > 0) {
                generatedTokens = usage.completionTokens;
                hasReportedCompletionTokens = true;
              }
            }
          }
          break;
        } on LlamaUnsupportedException catch (error) {
          if (_cancelRequested) {
            break;
          }
          if (roundGeneratedTokens == 0 &&
              roundToolCalls.isEmpty &&
              !retriedWithoutSpeculative &&
              (genParams.speculativeDecoding ||
                  genParams.speculativeDecodingConfig != null)) {
            retriedWithoutSpeculative = true;
            if (error is LlamaSpeculativeDecodingUnsupportedException) {
              _unsupportedSpeculativeStrategies = error.strategies;
            }
            genParams = genParams.copyWith(
              speculativeDecoding: false,
              clearSpeculativeDecodingConfig: true,
              thinkingBudget:
                  nativeBudgetEligible && !retriedWithoutNativeBudget
                  ? ThinkingBudget(maxTokens: effectiveBudgetTokens)
                  : null,
            );
            if (error is LlamaSpeculativeDecodingUnsupportedException &&
                error.strategies.contains(SpeculativeDecodingStrategy.mtp)) {
              yield mtpFallbackEvent();
            }
            continue;
          }
          if (roundGeneratedTokens == 0 &&
              roundToolCalls.isEmpty &&
              !retriedWithoutNativeBudget &&
              genParams.thinkingBudget != null) {
            retriedWithoutNativeBudget = true;
            genParams = genParams.copyWith(clearThinkingBudget: true);
            continue;
          }
          if (roundGeneratedTokens == 0 &&
              roundToolCalls.isEmpty &&
              !retriedWithLegacyTools &&
              rawTools.isNotEmpty &&
              error.message.contains('Canonical JSON Schema')) {
            retriedWithLegacyTools = true;
            final adapted = <ToolDefinition>[];
            final notices = <StudioToolAvailabilityNotice>[];
            for (final tool in rawTools) {
              try {
                adapted.add(
                  McpToolSchemaAdapter.coerceToLegacyToolDefinition(
                    tool,
                    allowClosedObjectSubset: true,
                    onRestriction: (reason) => notices.add(
                      StudioToolAvailabilityNotice(
                        toolName: tool.name,
                        reason: reason,
                        isUnavailable: false,
                      ),
                    ),
                  ),
                );
              } on LlamaUnsupportedException catch (compatibilityError) {
                if (requiredToolName != null) {
                  throw LlamaUnsupportedException(
                    '${compatibilityError.message} ${error.message}',
                  );
                }
                notices.add(
                  StudioToolAvailabilityNotice(
                    toolName: tool.name,
                    reason:
                        'This model cannot safely preserve this tool\'s input constraints. '
                        'Choose a compatible model/runtime or disable this tool.',
                  ),
                );
              }
            }
            rawTools = adapted;
            if (notices.isNotEmpty) {
              recordNotices(notices);
              yield StudioToolAvailabilityEvent(
                List.unmodifiable(availabilityNotices),
              );
            }
            if (toolChoice == ToolChoice.required && rawTools.isEmpty) {
              throw LlamaUnsupportedException(
                'None of the required tools supports the loaded model input format. '
                'Choose a compatible model/runtime or enable a supported tool.',
              );
            }
            continue;
          }
          rethrow;
        } on LlamaException catch (error) {
          if (_cancelRequested) {
            break;
          }
          if (roundGeneratedTokens == 0 &&
              roundToolCalls.isEmpty &&
              rawTools.isNotEmpty &&
              error.toString().contains('prompt too long')) {
            final nextCount = rawTools.length > 5
                ? math.max(5, rawTools.length ~/ 2)
                : (rawTools.length > 1 ? rawTools.length ~/ 2 : 0);
            if (nextCount == 0 &&
                round == 0 &&
                toolChoice == ToolChoice.required) {
              throw LlamaUnsupportedException(
                requiredToolName == null
                    ? 'No required tool fits the current model context. Shorten the conversation, disable unneeded tools or increase the context size.'
                    : 'Required tool "$requiredToolName" does not fit the current model context. Shorten the conversation or increase the context size.',
              );
            }
            recordNotices([
              for (final tool in rawTools.skip(nextCount))
                StudioToolAvailabilityNotice(
                  toolName: tool.name,
                  reason:
                      'This tool was omitted because the conversation and tools exceed the model context limit. Shorten the conversation or increase the context size.',
                ),
            ]);
            yield StudioToolAvailabilityEvent(
              List.unmodifiable(availabilityNotices),
            );
            rawTools = nextCount == 0
                ? const <ToolDefinition>[]
                : rawTools.sublist(0, nextCount);
            continue;
          }
          rethrow;
        }
      }

      if (_cancelRequested || roundToolCalls.isEmpty || rawTools.isEmpty) {
        break;
      }
      if (round >= request.maxToolRounds) {
        throw LlamaInferenceException(
          'The model reached the tool round limit (${request.maxToolRounds}) '
          'before finishing. Review the tool results, simplify the prompt, '
          'or choose another model and retry.',
        );
      }

      round++;
      final reservedIds = roundToolCalls
          .map((call) => call.id)
          .whereType<String>()
          .toSet();
      final callIds = <String>[];
      var renamedCalls = false;
      for (var i = 0; i < roundToolCalls.length; i++) {
        final originalId = roundToolCalls[i].id;
        var callId = originalId ?? '';
        if (callId.isEmpty || usedToolCallIds.contains(callId)) {
          final base = 'call_${round}_$i';
          callId = base;
          var suffix = 1;
          while (usedToolCallIds.contains(callId) ||
              reservedIds.contains(callId)) {
            callId = '${base}_${suffix++}';
          }
        }
        usedToolCallIds.add(callId);
        callIds.add(callId);
        renamedCalls |= callId != originalId;
      }
      if (renamedCalls) {
        // Engine fallback IDs restart at call_0 each round. Keep the live
        // records and both sides of the model's tool history in agreement.
        final history = session.history;
        var callIndex = 0;
        final assistant = history.last.copyWith(
          parts: <LlamaContentPart>[
            for (final part in history.last.parts)
              if (part is LlamaToolCallContent)
                LlamaToolCallContent(
                  id: callIds[callIndex++],
                  name: part.name,
                  arguments: part.arguments,
                  rawJson: part.rawJson,
                )
              else
                part,
          ],
        );
        session.reset();
        for (final message in history.take(history.length - 1)) {
          session.addMessage(message);
        }
        session.addMessage(assistant);
        transcript[transcript.length - 1] = _toStudioTranscriptEntryHelper(
          assistant,
        );
      }
      for (var i = 0; i < roundToolCalls.length && !_cancelRequested; i++) {
        final call = roundToolCalls[i];
        final callName = call.function?.name ?? 'tool';
        final rawArgsText = call.function?.arguments ?? '{}';
        final parsedArgs = _decodeToolArgumentsHelper(rawArgsText);
        final callId = callIds[i];
        final argsPretty = _prettyJsonHelper(parsedArgs);
        var record = StudioToolInvocation(
          id: callId,
          name: callName,
          argumentsJson: argsPretty,
          isRunning: true,
        );
        invocations.add(record);
        yield StudioToolInvocationEvent(record);
        // Yielding lets the consumer stop before this handler is dispatched.
        if (_cancelRequested) {
          record = record.copyWith(
            isRunning: false,
            isError: true,
            resultJson:
                '{"error":"Tool invocation cancelled before execution."}',
          );
          invocations[invocations.length - 1] = record;
          yield StudioToolInvocationEvent(record);
          break;
        }

        final callWatch = Stopwatch()..start();
        Object? toolResult;
        var isError = false;
        try {
          final matching = _findToolHelper(rawTools, callName);
          if (matching == null) {
            isError = true;
            toolResult = <String, Object?>{
              'error': 'Tool "$callName" is not enabled.',
            };
          } else {
            final validator = dispatchValidators.putIfAbsent(
              matching,
              () => _toolDispatchValidatorHelper(matching),
            );
            toolResult = await validator.invoke(parsedArgs);
          }
        } on StudioToolExecutionException catch (error) {
          isError = true;
          toolResult = error.result;
        } catch (error) {
          isError = true;
          toolResult = <String, Object?>{'error': error.toString()};
        }
        callWatch.stop();

        final resultEncoded = _encodeToolOutputHelper(toolResult);
        record = record.copyWith(
          resultJson: resultEncoded,
          durationMs: callWatch.elapsedMilliseconds,
          isRunning: false,
          isError: isError,
        );
        invocations[invocations.length - 1] = record;
        yield StudioToolInvocationEvent(record);

        final resultMessage = LlamaChatMessage.withContent(
          role: LlamaChatRole.tool,
          content: <LlamaContentPart>[
            LlamaToolResultContent(
              id: callId,
              name: callName,
              result: toolResult,
            ),
          ],
        );
        session.addMessage(resultMessage);
        recordMessage(resultMessage);
      }

      // Continue the assistant turn with tool results now in session history.
      currentParts = const <LlamaContentPart>[];
    }

    final reasoningOnly =
        !_cancelRequested &&
        thinkingBuffer.isNotEmpty &&
        textBuffer.toString().trim().isEmpty &&
        invocations.isEmpty;
    // The recovery request would exceed the Tensor user's completion limit.
    final preserveLimitedReasoning =
        tensorNpuThinking && reachedTokenLimit && reasoningOnly;
    final needsReasoningRecovery = reasoningOnly && !preserveLimitedReasoning;
    if (needsReasoningRecovery) {
      reachedTokenLimit = false;
      final recoverySession = ChatSession(
        _engine,
        maxContextTokens: effectiveMaxContext,
        systemPrompt: systemPromptText,
      );
      for (final msg in _toLlamaHistoryHelper(priorMessages)) {
        recoverySession.addMessage(msg);
      }
      final recoveryParams = genParams.copyWith(
        clearThinkingBudget: true,
        maxTokens: math.max(512, genParams.maxTokens),
      );
      var recoveryTokens = 0;
      await for (final chunk in recoverySession.create(
        latestParts,
        params: recoveryParams,
        enableThinking: false,
        chatTemplateKwargs: const <String, dynamic>{
          'enable_thinking': false,
          'thinking': false,
          'reasoning': false,
        },
        responseFormat: responseFormat,
        onMessageAdded: recordMessage,
      )) {
        if (_cancelRequested) {
          break;
        }
        final textDelta = chunk.text;
        if (textDelta.isNotEmpty) {
          firstTokenMs ??= stopwatch.elapsedMilliseconds;
          recoveryTokens++;
          textBuffer.write(textDelta);
          yield StudioTextDeltaEvent(textDelta);
        }
        if (chunk.finishReason == LlamaFinishReason.length) {
          reachedTokenLimit = true;
        }
        final usage = chunk.usage;
        if (usage != null && usage.completionTokens > 0) {
          recoveryTokens = usage.completionTokens;
        }
      }
      generatedTokens += recoveryTokens;
    }

    // A Stop during diagnostics cannot cancel generation that already ended.
    final cancelled = _cancelRequested;
    stopwatch.stop();
    final perf = await _safePerf();
    if (perf != null) {
      _runtimeStore.update(
        (StudioRuntimeSnapshot s) =>
            s.isReady ? s.copyWith(perfContext: perf) : s,
      );
    }

    final finalText = textBuffer.toString();
    if (!cancelled && !preserveLimitedReasoning && finalText.trim().isEmpty) {
      throw LlamaInferenceException(
        reachedTokenLimit
            ? 'The model reached a generation limit before producing a visible '
                  'answer. Increase the output token limit or context size '
                  'and retry.'
            : 'The model returned no visible answer. Review any tool results, '
                  'simplify the prompt, or choose another model and retry.',
      );
    }
    bool? jsonValid;
    String? jsonError;
    if (structuredOutput != null) {
      try {
        structuredOutput.parse(finalText);
        jsonValid = true;
      } catch (error) {
        jsonValid = false;
        jsonError = error.toString();
      }
    }

    // Millisecond-resolution timers can finish at zero before metrics are built.
    final totalMs = math.max(1, stopwatch.elapsedMilliseconds);
    var decodeMs = firstTokenMs != null
        ? (totalMs - firstTokenMs).clamp(1, totalMs)
        : totalMs;
    // LiteRT-LM reports only the latest generation, so a multi-pass turn
    // cannot use this sample for its turn-wide metrics.
    final completedSinglePass =
        !cancelled && round == 0 && !needsReasoningRecovery;
    var hasRuntimeTokenCount =
        completedSinglePass && hasReportedCompletionTokens;
    if (completedSinglePass &&
        capabilities.runtime == LlamaRuntime.liteRtLm &&
        promptTokens == null &&
        perf != null &&
        perf.evalTokens > 0 &&
        perf.evalMs.isFinite &&
        perf.evalMs > 0) {
      generatedTokens = perf.evalTokens;
      hasRuntimeTokenCount = true;
      decodeMs = math.max(1, perf.evalMs.round());
    }
    final thinkingDuration = (thinkingStartMs != null && thinkingEndMs != null)
        ? (thinkingEndMs - thinkingStartMs).clamp(0, totalMs)
        : null;

    final loadReport = await captureLoadReport();
    yield StudioTurnCompletedEvent(
      StudioTurnResult(
        text: finalText,
        thinkingText: thinkingBuffer.isEmpty ? null : thinkingBuffer.toString(),
        thinkingDurationMs: thinkingDuration,
        toolInvocations: List<StudioToolInvocation>.unmodifiable(invocations),
        transcript: cancelled
            ? const <StudioTurnTranscriptEntry>[]
            : List<StudioTurnTranscriptEntry>.unmodifiable(transcript),
        structuredJsonValid: jsonValid,
        structuredJsonError: jsonError,
        metrics: StudioTurnMetrics(
          generatedTokens: generatedTokens,
          hasRuntimeTokenCount: hasRuntimeTokenCount,
          elapsedMs: totalMs,
          decodeElapsedMs: decodeMs,
          promptTokens: promptTokens,
          firstTokenLatencyMs: firstTokenMs,
          reachedTokenLimit: reachedTokenLimit,
          modelName: snapshot.activeModelLabel,
          backendLabel: snapshot.backendName,
          requestedComputeDevice: loadReport?.requestedDevice,
          appliedComputeDevice: loadReport?.device,
          npuPlacementSummary: cancelled
              ? null
              : loadReport?.liteRtLmNpuPlacement,
        ),
      ),
    );
  }

  @override
  void cancelGeneration() {
    _cancelRequested = true;
    _engine.cancelGeneration();
  }

  @override
  Future<void> dispose() async {
    if (_isDisposed) {
      return;
    }
    _isDisposed = true;
    await _cancelAndDrainActiveOperation();
    await _engine.dispose();
    await _runtimeStore.dispose();
  }

  /// Resolves per-turn [GenerationParams] while enforcing backend compatibility
  /// rules for speculative decoding and native thinking budgets.
  @visibleForTesting
  static GenerationParams resolveTurnGenerationParams({
    required GenerationParams baseGenParams,
    required LlamaEngineCapabilities capabilities,
    required bool hasMediaParts,
    required bool hasResponseFormat,
    required int? effectiveBudgetTokens,
    required int explicitThinkingBudgetTokens,
  }) {
    final speculativeRequested =
        baseGenParams.speculativeDecoding ||
        baseGenParams.speculativeDecodingConfig != null;
    final nativeBudgetEligible =
        effectiveBudgetTokens != null &&
        capabilities.supportsThinkingBudget &&
        !hasMediaParts &&
        !hasResponseFormat;
    final hasExplicitThinkingCap =
        nativeBudgetEligible && explicitThinkingBudgetTokens > 0;
    final canApplySpeculative =
        speculativeRequested &&
        !hasMediaParts &&
        !hasResponseFormat &&
        baseGenParams.grammar == null &&
        !hasExplicitThinkingCap;
    final applyNativeBudget = nativeBudgetEligible && !canApplySpeculative;

    return baseGenParams.copyWith(
      thinkingBudget: applyNativeBudget
          ? ThinkingBudget(maxTokens: effectiveBudgetTokens)
          : null,
      clearThinkingBudget: !applyNativeBudget,
      speculativeDecoding: canApplySpeculative,
      clearSpeculativeDecodingConfig: !canApplySpeculative,
    );
  }
}
