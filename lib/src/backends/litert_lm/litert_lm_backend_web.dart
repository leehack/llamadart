@JS()
library;

import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:web/web.dart';

import '../../core/engine/chat_template_renderer.dart';
import '../../core/engine/engine_observer.dart';
import '../../core/models/chat/content_part.dart';
import '../../core/models/chat/chat_message.dart';
import '../../core/models/chat/completion_chunk.dart';
import '../../core/models/chat/tool_result_parts.dart';
import '../../core/models/inference/tool_choice.dart';
import '../../core/models/tools/tool_definition.dart';
import '../../core/cache_policy.dart';
import '../../core/exceptions.dart';
import '../../core/models/config/compute_device.dart';
import '../../core/models/config/gpu_backend.dart';
import '../../core/models/config/log_level.dart';
import '../../core/models/inference/generation_params.dart';
import '../../core/models/inference/gpu_layer_count.dart';
import '../../core/models/inference/model_params.dart';
import '../../core/models/inference/model_params_runtime_support.dart';
import '../../core/models/model_format.dart';
import '../../core/url_redaction.dart';
import '../backend.dart';
import '../web/webgpu_adapter_probe.dart';
import 'litert_lm_deferred_tools.dart';
import 'litert_lm_sampler_params.dart';
import 'litert_lm_speculative_options.dart';
import 'litert_lm_templates.dart';

/// Global used to scope engine readiness and preloads.
const liteRtLmWebEngineGlobal = 'LiteRtLmEngine';

/// Global enum used with a preloaded engine.
const liteRtLmWebBackendGlobal = 'LiteRtLmBackendEnum';

/// Loaded module namespace used when its Engine still matches the global.
const liteRtLmWebModuleGlobal = '__llamadartLiteRtLmModule';

/// Optional module URL global consulted before waiting for a preload.
const liteRtLmWebModuleUrlGlobal = '__llamadartLiteRtLmModuleUrl';

/// Web LiteRT-LM backend for `.litertlm` models.
///
/// This backend wraps the official `@litert-lm/core` browser API. Apps can
/// preload the package and expose `window.LiteRtLmEngine = module.Engine`
/// and `window.LiteRtLmBackendEnum = module.Backend`, or set
/// `window.__llamadartLiteRtLmModuleUrl` to a module URL such as
/// `https://cdn.jsdelivr.net/npm/@litert-lm/core@0.21.0/+esm`.
///
/// [LiteRtLmBackend.withTextHistory] opts into ordered system/user/assistant
/// text and manual tool calling through a probed conversation preface. The
/// original constructor retains single-user-text dispatch and existing
/// subclass generation overrides. Image and audio input are opt-in on WebGPU.
/// Raw [generate] sends one user text.
/// An empty turn that reports zero processed tokens throws
/// [LlamaInferenceException]. Use `@litert-lm/core@0.21.0` or later to see
/// message errors that `0.20.0` can drop.
class LiteRtLmBackend
    implements
        BackendRuntimeIdentity,
        BackendModelFormatRouting,
        LlamaBackend,
        BackendAvailability,
        BackendChatScope,
        BackendDirectMediaInput,
        BackendGenerationLimitSupport,
        BackendGenerationCapabilitiesSupport,
        BackendGrammarConstraintsSupport,
        BackendEmbeddings,
        BackendEmbeddingsSupport,
        BackendStatePersistence,
        BackendStatePersistenceSupport {
  static const Duration _engineReadyTimeout = Duration(seconds: 12);
  static const Duration _enginePollInterval = Duration(milliseconds: 100);
  static const String _defaultModelCacheName =
      'llamadart-webgpu-model-cache-v1';
  // Supplies parser metadata; the opted-in private subtype sends the original
  // messages through a preface. Raw generation remains one user turn.
  static const String _passthroughLatestMessageTemplate =
      '{% for message in messages %}'
      '{% if loop.last %}{{ message["content"] }}{% endif %}'
      '{% endfor %}';

  final String? _moduleUrl;
  final Duration _readyTimeout;
  final String? _preferredBackend;

  _LiteRtLmWebEngine? _engine;
  _LiteRtLmWebConversation? _activeConversation;
  Future<_LiteRtLmWebConversation>? _pendingConversation;
  _LiteRtLmWebRun? _activeRun;
  _LiteRtLmWebRun? _queuedRun;
  final Expando<Future<void>> _conversationDeletes = Expando<Future<void>>();
  final _LiteRtLmWebRuntimeToolCalls _runtimeToolCalls =
      _LiteRtLmWebRuntimeToolCalls();
  final _LiteRtLmWebGenerationLimits _generationLimits =
      _LiteRtLmWebGenerationLimits();
  LlamaLogLevel _logLevel = LlamaLogLevel.warn;
  bool _isReady = false;
  bool _supportsTextHistory = false;
  bool _supportsVision = false;
  bool _supportsAudio = false;
  bool _supportsThinkingOff = false;
  bool _supportsToolDeclarations = false;
  // The context size the loaded engine's executor enforces, once the load
  // probe showed its runtime reports per-turn decode and context token counts.
  int? _reportedContextTokens;
  bool _hasContext = false;
  bool _cancelRequested = false;
  int _nextModelHandle = 1;
  int _nextContextHandle = 1;
  int? _modelHandle;
  int? _contextHandle;
  ModelParams? _modelParams;
  String? _modelUrl;
  String? _modelSource;
  String? _modelCacheState;
  String? _activeBackend;
  int? _engineBackendValue;
  ({int on, int off})? _speculativeModes;
  String? _chatTemplate;

  /// Creates a web LiteRT-LM backend.
  ///
  /// [initialSendPort] is accepted for API compatibility with the native
  /// backend and ignored on web. [preferredBackend] (`cpu` or `gpu`) is
  /// deprecated: set `ModelParams.device` instead. A load whose
  /// `ModelParams.device` is not auto throws `LlamaUnsupportedException` when
  /// [preferredBackend] is set.
  LiteRtLmBackend({
    Object? initialSendPort,
    @Deprecated('Use ModelParams.device. This will be removed in 1.0.')
    String? preferredBackend,
    String? moduleUrl,
    Duration? readyTimeout,
  }) : _moduleUrl = moduleUrl,
       _readyTimeout = readyTimeout ?? _engineReadyTimeout,
       _preferredBackend = _normalizeBackendOverride(preferredBackend) {
    registerRuntimeToolCallReporter(this, _runtimeToolCalls);
    registerGenerationLimitReporter(this, _generationLimits);
  }

  /// Creates a backend with ordered system/user/assistant text history.
  ///
  /// Requires the loaded runtime to consume `preface` and expose `getHistory`.
  /// The final message must be user text or tool results. Tools are declared
  /// through `preface.tools` when the loaded runtime reads it, which
  /// `supportsToolCalling` reports; the model's calls come back as
  /// [LlamaToolCallContent]. A load probe checks that the runtime reports
  /// each turn's decode and context token counts; a reply that reaches
  /// `maxTokens` or fills the context then ends with finish reason `length`,
  /// and automatic tool loops run. A reply whose end-of-turn token is its
  /// `maxTokens`-th token also ends with `length`: the runtime does not say
  /// which of the two ended it. `ToolChoice.required`, parallel tool calls,
  /// video, template overrides and thinking budgets throw
  /// [LlamaUnsupportedException]. Set [LiteRtLmModelParams.enableVision] or
  /// [LiteRtLmModelParams.enableAudio] with a compatible WebGPU bundle on
  /// `@litert-lm/core@0.21.0` or later to send encoded media in user messages.
  /// Chat can pass `enableThinking: false` to
  /// `@litert-lm/core@0.21.0` when the runtime reads its thinking config.
  /// The bundle template determines the effect. Omitting the option or
  /// passing true preserves the model default. The original constructor's
  /// subclass dispatch contract remains unchanged. Session budgets use a
  /// full-transcript UTF-8 estimate that excludes encoded media tokens.
  /// The runtime enforces the actual context limit.
  factory LiteRtLmBackend.withTextHistory({
    Object? initialSendPort,
    @Deprecated('Use ModelParams.device. This will be removed in 1.0.')
    String? preferredBackend,
    String? moduleUrl,
    Duration? readyTimeout,
  }) => _TextHistoryLiteRtLmBackend(
    initialSendPort: initialSendPort,
    preferredBackend: preferredBackend,
    moduleUrl: moduleUrl,
    readyTimeout: readyTimeout,
  );

  bool get _textHistoryEnabled => false;

  /// Null once a [LiteRtLmBackend.withTextHistory] load has shown that its
  /// runtime reports each turn's decode and context token counts; otherwise,
  /// and before a load, why automatic tool loops cannot run.
  @override
  String? get generationLimitUnsupportedReason => !_textHistoryEnabled
      ? 'LiteRT-LM Web reports token-limit truncation only through '
            'LlamaBackend.withTextHistory() or LiteRtLmBackend.withTextHistory(). '
            'Use ChatSession.create or LlamaEngine.create for manual completion.'
      : _isReady && _reportedContextTokens != null
      ? null
      : 'The loaded LiteRT-LM Web runtime did not report the decode and '
            'context token counts of a turn (benchmarkEnabled, '
            'getBenchmarkInfo and getTokenCount) and the context size its '
            'executor enforces, so a reply cut off at maxTokens or the '
            'context size cannot be told from a finished one. '
            '@litert-lm/core@0.21.0 reports them. Use ChatSession.create or '
            'LlamaEngine.create for manual completion.';

  @override
  bool get isReady => _isReady;

  @override
  bool get supportsUrlLoading => true;

  @override
  Future<({bool vision, bool audio})> directMediaInput() async =>
      (vision: _isReady && _supportsVision, audio: _isReady && _supportsAudio);

  @override
  bool get supportsEmbeddings => false;

  @override
  bool get supportsStatePersistence => false;

  @override
  Future<BackendGenerationCapabilities> generationCapabilities() async =>
      BackendGenerationCapabilities(
        presencePenalty: false,
        minP: false,
        thinkingBudget: false,
        speculativeDecodingStrategies: _isReady && _speculativeModes != null
            ? const {
                SpeculativeDecodingStrategy.backendDefault,
                SpeculativeDecodingStrategy.mtp,
              }
            : const {},
      );

  @override
  bool get supportsGrammarConstraints => false;

  /// False for this legacy single-user-text constructor.
  /// [LiteRtLmBackend.withTextHistory] probes the loaded runtime's preface and
  /// history API before reporting system/user/assistant text support.
  @override
  bool get supportsMultiTurnChat => false;

  /// False for this legacy single-user-text constructor.
  /// [LiteRtLmBackend.withTextHistory] probes whether the loaded runtime reads
  /// `preface.tools`.
  @override
  bool get supportsToolCalling => false;

  @override
  Future<int> modelLoad(String path, ModelParams params) {
    return modelLoadFromUrl(path, params);
  }

  @override
  Future<int> modelLoadFromUrl(
    String url,
    ModelParams params, {
    void Function(double progress)? onProgress,
  }) async {
    _validateLiteRtLmSource(url);
    return _load(url, params, onProgress: onProgress);
  }

  @override
  Future<int> modelLoadAs(String path, ModelParams params, ModelFormat format) {
    return modelLoadFromUrlAs(path, params, format);
  }

  /// Loads [url] without requiring a `.litertlm` extension, for a URL the
  /// caller declared a LiteRT-LM bundle.
  @override
  Future<int> modelLoadFromUrlAs(
    String url,
    ModelParams params,
    ModelFormat format, {
    void Function(double progress)? onProgress,
  }) async {
    if (format != ModelFormat.liteRtLm) {
      throw LlamaUnsupportedException(
        'The Web LiteRT-LM backend cannot load ModelFormat.${format.name}. '
        'Use LlamaBackend(), which picks the runtime per model.',
      );
    }
    return _load(url, params, onProgress: onProgress);
  }

  Future<int> _load(
    String url,
    ModelParams params, {
    void Function(double progress)? onProgress,
  }) async {
    liteRtLmWebCheckLoad(params, preferredBackend: _preferredBackend);
    _validateModelParams(params);
    final media =
        params is LiteRtLmModelParams &&
            (params.enableVision || params.enableAudio)
        ? params
        : null;
    final modality = media?.enableAudio == true ? 'audio' : 'vision';
    final backend = _resolveBackendName(params);
    if (media != null) {
      if (!_textHistoryEnabled) {
        throw LlamaUnsupportedException(
          'LiteRT-LM Web $modality needs LlamaBackend.withTextHistory() or '
          'LiteRtLmBackend.withTextHistory().',
        );
      }
      if (!await webGpuAdapterAvailable()) {
        throw LlamaUnsupportedException(
          'LiteRT-LM Web $modality needs WebGPU, but this browser grants no '
          'WebGPU adapter.',
        );
      }
    }
    if (params.loadMtp && !await webGpuAdapterAvailable()) {
      throw LlamaUnsupportedException(
        'LiteRT-LM Web MTP (loadMtp) needs WebGPU, but this browser grants no '
        'WebGPU adapter. Use a browser with WebGPU enabled or omit loadMtp.',
      );
    }
    if (media == null &&
        !params.loadMtp &&
        params.device == ComputeDevice.gpu &&
        !await webGpuAdapterAvailable()) {
      throw LlamaUnsupportedException(
        'ComputeDevice.gpu needs WebGPU for LiteRT-LM on the Web, but this '
        'browser grants no WebGPU adapter. Use ComputeDevice.auto or cpu, or '
        'a browser with WebGPU enabled.',
      );
    }

    onProgress?.call(0);
    final constructor = await _ensureEngineConstructor();
    final speculativeModes = params.loadMtp
        ? _readSpeculativeModes(constructor)
        : null;
    final backendValue = _backendValueFromEnum(constructor, backend);
    final backendEnum = media == null
        ? null
        : liteRtLmWebBackendEnum(constructor);
    final gpu = backendEnum == null
        ? null
        : liteRtLmWebBackendId(backendEnum, 'GPU');
    if (media != null && gpu == null) {
      throw LlamaUnsupportedException(
        'LiteRT-LM Web $modality needs Backend.GPU from @litert-lm/core. '
        'When preloading Engine, set window.LiteRtLmBackendEnum = '
        'module.Backend from the same module.',
      );
    }
    final visionBackend = media?.enableVision == true ? gpu : null;
    final audioBackend = media?.enableAudio == true ? gpu : null;
    if (backend == 'cpu' && backendValue == null) {
      throw LlamaUnsupportedException(
        'CPU inference with LiteRT-LM on the Web requires a numeric CPU '
        'backend from the loaded @litert-lm/core module. When preloading '
        'Engine, set window.LiteRtLmBackendEnum = module.Backend from the '
        'same module, or load the runtime through the module URL.',
      );
    }
    final cachedModelBlob = await _cachedModelBlobFor(url);
    final modelValue = cachedModelBlob ?? url.toJS;
    final settings = _createEngineSettings(
      constructor: constructor,
      model: modelValue,
      params: params,
      cpuBackend: backend == 'cpu' ? backendValue : null,
      speculativeMode: speculativeModes?.on,
      visionBackend: visionBackend,
      audioBackend: audioBackend,
      maxNumImages: media?.maxNumImages,
      maxVisionTokensPerImage: media?.maxVisionTokensPerImage,
    );

    await _disposeEngine();
    _modelUrl = url;
    _modelSource = cachedModelBlob == null ? 'network' : 'cache';
    _modelCacheState = cachedModelBlob == null ? 'miss' : 'hit';
    _modelParams = params;
    _chatTemplate = params.chatTemplate;
    _activeBackend = backend;
    _hasContext = false;
    _speculativeModes = speculativeModes;

    _setLiteRtLmConsoleLogLevel();
    final consoleGuard = _installScopedConsoleGuard();
    try {
      try {
        _engine = await constructor.create(settings).toDart;
      } catch (error) {
        if (params.loadMtp) {
          final diagnostic = error.toString();
          if (diagnostic.contains(
            'Model buffer not found for type: tf_lite_mtp_drafter',
          )) {
            throw LlamaUnsupportedException(
              'LiteRT-LM Web MTP (loadMtp) requires a bundle with an MTP '
              'drafter. This bundle has no MTP drafter. Load without loadMtp.',
            );
          }
          if (diagnostic.contains('SpeculativeDecodingMode::kOn') &&
              diagnostic.contains(
                'does not support MTP speculative decoding',
              )) {
            throw LlamaUnsupportedException(
              'The loaded LiteRT-LM Web runtime cannot enable MTP '
              '(loadMtp) for this model or WebGPU configuration. MTP requires '
              'a compatible MTP drafter. Load without loadMtp or use a '
              'supported bundle and WebGPU configuration.',
            );
          }
        }
        if (media != null) {
          final diagnostic = error.toString();
          if (audioBackend != null &&
              diagnostic.contains('Audio backend constraint mismatch')) {
            throw LlamaUnsupportedException(
              'This LiteRT-LM bundle cannot run its audio encoder on WebGPU. '
              'Use a bundle with a WebGPU audio encoder.',
            );
          }
          if (visionBackend != null &&
              diagnostic.contains('Vision backend constraint mismatch')) {
            throw _mediaUnavailable('vision');
          }
          if (RegExp(
            r'Streaming \w+ (?:models|section) is not supported yet\.',
          ).hasMatch(diagnostic)) {
            throw _mediaUnavailable(modality);
          }
        }
        throw StateError('LiteRT-LM web engine creation failed: $error');
      }
      if (visionBackend != null &&
          !_resolvedWebGpuVision(_engine!, visionBackend, media!)) {
        throw _mediaUnavailable('vision');
      }
      if (audioBackend != null &&
          !_resolvedWebGpuAudio(_engine!, audioBackend)) {
        throw _mediaUnavailable('audio');
      }
      _engineBackendValue = _reportedBackendValue(_engine!) ?? backendValue;
      _supportsTextHistory =
          _textHistoryEnabled && await _probeTextHistory(_engine!);
      if (media != null && !_supportsTextHistory) {
        throw _mediaUnavailable(modality);
      }
      _supportsVision = visionBackend != null;
      _supportsAudio = audioBackend != null;
      _supportsToolDeclarations =
          _supportsTextHistory && await _probeToolDeclarations(_engine!);
      final resolvedContext = _supportsTextHistory
          ? _resolvedContextTokens(_engine!)
          : null;
      final probe = resolvedContext != null || speculativeModes != null
          ? await _probeOneTokenTurn(
              _engine!,
              speculative: speculativeModes != null,
            )
          : null;
      if (speculativeModes != null) {
        if (probe?.ranMtp != true) {
          throw LlamaUnsupportedException(
            'LiteRT-LM Web MTP (loadMtp) requires a bundle and runtime that '
            'run a speculative round. The loaded engine reported none. '
            'Artisan Web bundles carry no MTP drafter. Load without loadMtp '
            'or use a drafter-bearing bundle with @litert-lm/core 0.20.0 or later.',
          );
        }
        final gpu = liteRtLmWebBackendEnum(constructor);
        final gpuValue = gpu == null ? null : liteRtLmWebBackendId(gpu, 'GPU');
        if (gpuValue == null || _reportedBackendValue(_engine!) != gpuValue) {
          throw LlamaUnsupportedException(
            'LiteRT-LM Web MTP (loadMtp) requires the runtime to resolve '
            'Backend.GPU. Preload its Backend enum as window.LiteRtLmBackendEnum '
            'and use a WebGPU bundle with an MTP drafter, or omit loadMtp.',
          );
        }
      }
      final total = probe?.total;
      _reportedContextTokens = resolvedContext != null && total != null
          ? await _probeGenerationLimits(_engine!, resolvedContext, total)
          : null;
      _modelHandle = _nextModelHandle++;
      _isReady = true;
      onProgress?.call(1);
      return _modelHandle!;
    } catch (_) {
      try {
        await _disposeEngine();
      } catch (_) {
        // Preserve the primary error if deleting the failed engine rejects.
      }
      rethrow;
    } finally {
      consoleGuard?.restore();
    }
  }

  @override
  Future<void> modelFree(int modelHandle) async {
    _requireModelHandle(modelHandle);
    await _disposeEngine();
  }

  @override
  Future<int> contextCreate(int modelHandle, ModelParams params) async {
    _requireModelHandle(modelHandle);
    _validateModelParams(params);
    _validateContextParams(params);
    _contextHandle = _nextContextHandle++;
    _hasContext = true;
    return _contextHandle!;
  }

  @override
  Future<void> contextFree(int contextHandle) async {
    _requireContextHandle(contextHandle);
    _cancelActiveRun();
    _hasContext = false;
    _contextHandle = null;
    _closeQueuedRun();
    final conversation = _activeConversation;
    _activeConversation = null;
    if (conversation != null) {
      await _deleteConversation(conversation);
    }
  }

  @override
  Future<int> getContextSize(int contextHandle) async {
    _requireContextHandle(contextHandle);
    return _reportedContextTokens ?? _modelParams?.contextSize ?? 0;
  }

  @override
  Stream<List<int>> generate(
    int contextHandle,
    String prompt,
    GenerationParams params, {
    List<LlamaContentPart>? parts,
  }) => _generateWithHistory(contextHandle, prompt.toJS, params, parts: parts);

  /// Streams one reply to [message], a user text string or a `Message`
  /// object, after the [history] and [tools] preface.
  Stream<List<int>> _generateWithHistory(
    int contextHandle,
    JSAny message,
    GenerationParams params, {
    List<LlamaContentPart>? parts,
    List<Map<String, Object?>> history = const [],
    List<Map<String, dynamic>> tools = const [],
    bool enableThinking = true,
  }) {
    // Calls to declared tools go to the engine beside the text; any other
    // runtime call stays literal JSON text.
    final run = _LiteRtLmWebRun(reportsToolCalls: tools.isNotEmpty);
    late final StreamController<List<int>> controller;
    // The engine looks calls up by the identity of the stream it was given.
    late final Stream<List<int>> stream = controller.stream;
    StreamSubscription<List<int>>? subscription;
    controller = StreamController<List<int>>(
      onListen: () {
        if (_activeRun == null) {
          _startRun(run);
        } else if (_cancelRequested && _queuedRun == null) {
          _queuedRun = run;
        } else {
          controller
            ..addError(
              LlamaStateException(
                'LiteRT-LM web generation is already in progress. Cancel it '
                'or wait for its stream to end before starting another.',
              ),
            )
            ..close();
          return;
        }
        subscription =
            _generateRun(
              run,
              contextHandle,
              message,
              params,
              parts,
              history,
              tools,
              enableThinking: enableThinking,
            ).listen(
              controller.add,
              onError: controller.addError,
              onDone: () {
                if (run.toolCalls.isNotEmpty) {
                  _runtimeToolCalls.calls[stream] = List.unmodifiable(
                    run.toolCalls,
                  );
                }
                _generationLimits.limits[stream] = run.limit;
                _finishRun(run);
                unawaited(controller.close());
              },
            );
      },
      onPause: () => subscription?.pause(),
      onResume: () => subscription?.resume(),
      onCancel: () {
        if (identical(_queuedRun, run)) {
          _closeQueuedRun();
        } else if (identical(_activeRun, run)) {
          // Cancels only this run, so a generation queued behind it still
          // starts once it ends.
          _cancelActiveRun();
        }
        // Nobody listens any more, so an error the cancelled run ends with
        // has no caller to reach.
        return subscription
            ?.cancel()
            .catchError((Object _) {})
            .whenComplete(() => _finishRun(run));
      },
    );
    return stream;
  }

  /// Runs one generation for [generate].
  ///
  /// A queued [run] waits until the cancelled run ahead of it ends.
  Stream<List<int>> _generateRun(
    _LiteRtLmWebRun run,
    int contextHandle,
    JSAny message,
    GenerationParams params,
    List<LlamaContentPart>? parts,
    List<Map<String, Object?>> history,
    List<Map<String, dynamic>> tools, {
    required bool enableThinking,
  }) async* {
    final engine = _requireContextHandle(contextHandle);
    rejectDeferredTools('LiteRT-LM Web', null, const [], parts: parts);
    if (parts?.any((part) => part is LlamaVideoContent) ?? false) {
      _throwChatUnsupported(
        'LiteRT-LM Web does not accept video parts. '
        'For video, use desktop llama.cpp with a vision projector and FFmpeg. '
        'To stay on Web, use the llama.cpp WebGPU bridge with a vision '
        'projector and send extracted image frames.',
      );
    }
    if (_hasMediaParts(parts)) {
      _throwChatUnsupported(
        'LiteRtLmBackend web does not support media parts.',
      );
    }
    _validateGenerationParams(params);
    if (params.maxTokens <= 0) {
      return;
    }
    if (!identical(_activeRun, run) && !await run.admission.future) {
      return;
    }

    rejectLiteRtLmDeferredToolJson(
      tools: tools,
      messages: history,
      runtime: 'LiteRT-LM Web',
    );
    final config = _createConversationConfig(
      params,
      history: history,
      tools: tools,
    );
    var readThinkingConfig = false;
    if (!enableThinking) {
      _configureThinkingOff(config, () => readThinkingConfig = true);
    }
    final pending = _pendingConversation = engine
        .createConversation(config)
        .toDart;
    final _LiteRtLmWebConversation conversation;
    try {
      conversation = await pending;
    } finally {
      _pendingConversation = null;
    }
    _activeConversation = conversation;

    final stopSequences = params.stopSequences
        .where((sequence) => sequence.isNotEmpty)
        .toList(growable: false);
    try {
      if (_cancelRequested ||
          !identical(engine, _engine) ||
          contextHandle != _contextHandle ||
          !_hasContext) {
        return;
      }
      if (!enableThinking && !readThinkingConfig) {
        throw LlamaUnsupportedException(
          'LiteRT-LM Web cannot apply enableThinking: false: the loaded '
          'runtime did not read thinkingConfig.enableThinking. '
          'Load @litert-lm/core@0.21.0 or later.',
        );
      }
      final stream = _withScopedConsoleGuardedStream(
        _streamConversation(conversation, message, run),
      );
      await for (final chunk in _applyStopSequences(
        stream,
        stopSequences,
        onStop: _cancelActiveRun,
      )) {
        if (_cancelRequested) {
          break;
        }
        yield chunk;
      }
      if (!_cancelRequested && !run.sawTurnOutput) {
        final cancelled = run.progressCheckCancelled = Completer<bool>();
        final zeroProgress = await Future.any([
          _processedZeroTokens(conversation),
          cancelled.future,
        ]);
        run.progressCheckCancelled = null;
        if (!_cancelRequested && zeroProgress) {
          throw LlamaInferenceException(
            'LiteRT-LM Web ended the turn without processing any tokens. '
            'Version 0.20.0 of @litert-lm/core can drop message errors. '
            'If you use that version, upgrade to @litert-lm/core@0.21.0 '
            'or later to see the runtime error.',
          );
        }
      }
      final contextTokens = _reportedContextTokens;
      if (!_cancelRequested && contextTokens != null) {
        final limit = await _generationLimitOf(
          conversation,
          maxTokens: params.maxTokens,
          contextTokens: contextTokens,
          reportedContextLimit: run.reportedContextLimit,
        );
        // A cancel or stop sequence wins over a limit reached meanwhile.
        if (!_cancelRequested) run.limit = limit;
      }
    } finally {
      if (identical(_activeConversation, conversation)) {
        _activeConversation = null;
      }
      await _deleteConversation(conversation);
    }
  }

  void _startRun(_LiteRtLmWebRun run) {
    _activeRun = run;
    _cancelRequested = false;
  }

  /// Ends [run] and starts the generation queued behind it.
  void _finishRun(_LiteRtLmWebRun run) {
    if (identical(_queuedRun, run)) {
      _queuedRun = null;
    }
    if (!identical(_activeRun, run)) {
      return;
    }
    _activeRun = null;
    final queued = _queuedRun;
    if (queued == null) {
      return;
    }
    _queuedRun = null;
    _startRun(queued);
    queued.admission.complete(true);
  }

  /// Ends the generation waiting for a cancelled run without starting it.
  void _closeQueuedRun() {
    final queued = _queuedRun;
    _queuedRun = null;
    queued?.admission.complete(false);
  }

  void _cancelActiveRun() {
    _cancelRequested = true;
    final progressCheck = _activeRun?.progressCheckCancelled;
    if (progressCheck != null && !progressCheck.isCompleted) {
      progressCheck.complete(false);
    }
    try {
      _activeConversation?.cancel();
    } catch (_) {
      // Preserve the caller-visible generation error, if any.
    }
  }

  @override
  void cancelGeneration() {
    _cancelActiveRun();
    _closeQueuedRun();
  }

  @override
  Future<List<int>> tokenize(
    int modelHandle,
    String text, {
    bool addSpecial = true,
  }) async {
    _requireModelHandle(modelHandle);
    throw UnsupportedError(
      'LiteRtLmBackend web does not expose tokenizer operations yet.',
    );
  }

  @override
  Future<String> detokenize(
    int modelHandle,
    List<int> tokens, {
    bool special = false,
  }) async {
    _requireModelHandle(modelHandle);
    throw UnsupportedError(
      'LiteRtLmBackend web does not expose tokenizer operations yet.',
    );
  }

  @override
  Future<Map<String, String>> modelMetadata(int modelHandle) async {
    _requireModelHandle(modelHandle);
    final modelUrl = _modelUrl;
    final metadata = <String, String>{
      'general.architecture': 'litert-lm',
      'general.file_type': 'litertlm',
      'llamadart.backend': 'LiteRT-LM web',
      'llamadart.litert_lm_web.chat_scope': supportsMultiTurnChat
          ? 'system-user-assistant-text'
          : 'single-turn-text',
      'llamadart.litert_lm_web.structured_chat': '$supportsMultiTurnChat',
      'llamadart.litert_lm_web.thinking_off': '$_supportsThinkingOff',
      'llamadart.litert_lm_web.vision': '$_supportsVision',
      'llamadart.litert_lm_web.audio': '$_supportsAudio',
      'tokenizer.chat_template':
          _chatTemplate ?? _passthroughLatestMessageTemplate,
    };
    if (modelUrl != null) {
      if (_modelUrlName(modelUrl) case final modelName?) {
        metadata['general.name'] = modelName;
      }
      metadata['litert_lm.model_url'] = _modelUrlDisplay(modelUrl);
    }
    if (_modelParams case final params?) {
      metadata['llm.context_length'] = params.contextSize.toString();
    }
    if (_modelSource case final source?) {
      metadata['llamadart.litert_lm_web.model_source'] = source;
    }
    if (_modelCacheState case final state?) {
      metadata['llamadart.litert_lm_web.model_cache_state'] = state;
    }
    final activeBackend = _activeBackend;
    if (activeBackend != null) {
      metadata['litert_lm.backend'] = activeBackend;
    }
    return metadata;
  }

  @override
  LlamaRuntime get runtime => LlamaRuntime.liteRtLm;

  @override
  Future<String> getBackendName() async {
    final backend = _activeBackend ?? _preferredBackend ?? 'auto';
    return 'LiteRT-LM web $backend';
  }

  @override
  Future<String> getAvailableBackends() async => 'cpu, gpu';

  @override
  Future<bool> isGpuSupported() async {
    final navigator = globalContext.getProperty('navigator'.toJS);
    if (navigator == null || !navigator.isA<JSObject>()) {
      return false;
    }
    return (navigator as JSObject).getProperty('gpu'.toJS) != null;
  }

  @override
  Future<void> setLogLevel(LlamaLogLevel level) async {
    _logLevel = level;
    _setLiteRtLmConsoleLogLevel();
  }

  @override
  Future<void> dispose() async {
    await _disposeEngine();
  }

  @override
  Future<({int total, int free})> getVramInfo() async {
    return (total: 0, free: 0);
  }

  @override
  Future<String> applyChatTemplate(
    int modelHandle,
    List<Map<String, dynamic>> messages, {
    String? customTemplate,
    bool addAssistant = true,
  }) async {
    _requireModelHandle(modelHandle);
    rejectLiteRtLmDeferredToolJson(
      messages: messages,
      runtime: 'LiteRT-LM Web',
    );
    if (customTemplate != null &&
        (_textHistoryEnabled || customTemplate.isNotEmpty)) {
      _throwChatUnsupported(
        'LiteRtLmBackend web does not apply custom chat templates directly.',
      );
    }

    if (messages.isEmpty) {
      return '';
    }
    if (_textHistoryEnabled &&
        (messages.length != 1 || messages.single['role'] != 'user')) {
      throw LlamaUnsupportedException(
        'LiteRT-LM Web applyChatTemplate cannot represent structured history '
        'as a prompt string. Use LlamaEngine.create or ChatSession.create '
        'with system/user/assistant text messages.',
      );
    }
    return _contentTextFromTemplateMap(messages.last['content']);
  }

  @override
  Future<List<double>> embed(
    int contextHandle,
    String text, {
    bool normalize = true,
  }) async {
    _requireContextHandle(contextHandle);
    throw UnsupportedError('LiteRtLmBackend web does not support embeddings.');
  }

  @override
  Future<bool> stateSaveFile(int contextHandle, String path, List<int> tokens) {
    _requireContextHandle(contextHandle);
    throw UnsupportedError(
      'LiteRtLmBackend web does not support state persistence.',
    );
  }

  @override
  Future<StateLoadResult> stateLoadFile(
    int contextHandle,
    String path,
    int tokenCapacity,
  ) {
    _requireContextHandle(contextHandle);
    throw UnsupportedError(
      'LiteRtLmBackend web does not support state persistence.',
    );
  }

  Future<_LiteRtLmEngineConstructor> _ensureEngineConstructor() async {
    if (!globalContext.has(liteRtLmWebEngineGlobal)) {
      final moduleUrl =
          _moduleUrl ?? _getGlobalString(liteRtLmWebModuleUrlGlobal);
      if (moduleUrl != null && moduleUrl.isNotEmpty) {
        await _loadModuleScript(moduleUrl);
      } else {
        await _waitForPreloadedEngine();
      }
    }

    final raw = globalContext.getProperty(liteRtLmWebEngineGlobal.toJS);
    if (raw != null && raw.isA<JSObject>()) {
      return _LiteRtLmEngineConstructor._(raw as JSObject);
    }

    throw LlamaBackendInitializationException(
      'LiteRT-LM web runtime is not loaded. Preload @litert-lm/core and set '
      'window.LiteRtLmEngine = module.Engine and '
      'window.LiteRtLmBackendEnum = module.Backend, or set '
      'window.__llamadartLiteRtLmModuleUrl to the @litert-lm/core module URL.',
    );
  }

  Future<void> _loadModuleScript(String moduleUrl) async {
    if (globalContext.has(liteRtLmWebEngineGlobal)) {
      return;
    }

    final completer = Completer<void>();
    const callbackName = '__llamadart_litert_lm_init';
    globalContext.setProperty(
      callbackName.toJS,
      (JSAny? err) {
        if (err != null) {
          if (!completer.isCompleted) {
            completer.completeError(
              LlamaBackendInitializationException(
                'LiteRT-LM web module load failed: $err',
              ),
            );
          }
          return;
        }

        if (!completer.isCompleted) {
          completer.complete();
        }
      }.toJS,
    );

    final script = HTMLScriptElement();
    script.type = 'module';
    script.text =
        '''
      import(${jsonEncode(moduleUrl)}).then(mod => {
        if (mod?.Engine) {
          window.$liteRtLmWebEngineGlobal = mod.Engine;
        }
        window.$liteRtLmWebModuleGlobal = mod;
        if (window.$callbackName) {
          window.$callbackName(null);
        }
      }).catch(e => {
        if (window.$callbackName) {
          window.$callbackName(e);
        }
      });
    ''';

    script.addEventListener(
      'error',
      ((Event _) {
        if (!completer.isCompleted) {
          completer.completeError(
            LlamaBackendInitializationException(
              'Failed to load LiteRT-LM web module script',
            ),
          );
        }
      }).toJS,
    );

    document.head?.append(script);
    try {
      await completer.future.timeout(_readyTimeout);
    } finally {
      globalContext.delete(callbackName.toJS);
    }
  }

  Future<void> _waitForPreloadedEngine() async {
    final deadline = DateTime.now().add(_readyTimeout);
    while (DateTime.now().isBefore(deadline)) {
      if (globalContext.has(liteRtLmWebEngineGlobal)) {
        return;
      }
      await Future<void>.delayed(_enginePollInterval);
    }
  }

  JSObject _createEngineSettings({
    required _LiteRtLmEngineConstructor constructor,
    required JSAny model,
    required ModelParams params,
    required int? cpuBackend,
    required int? speculativeMode,
    required int? visionBackend,
    required int? audioBackend,
    required int? maxNumImages,
    required int? maxVisionTokensPerImage,
  }) {
    final settings = JSObject();
    settings.setProperty('model'.toJS, model);
    // The runtime cache uses raw model URLs as keys, including credentials.
    settings.setProperty('modelCache'.toJS, false.toJS);
    // GPU loads keep the runtime's default backend. @litert-lm/core@0.21.0
    // resolves it to GPU_ARTISAN for Web bundles and GPU for other bundles;
    // 0.18.0, which apps may still preload, defaults to GPU_ARTISAN and fails
    // Web bundles on GPU. No single explicit value loads on both.
    if (cpuBackend != null) {
      settings.setProperty('backend'.toJS, cpuBackend.toJS);
    }

    final module = _liteRtLmWebRuntimeModule(constructor);
    final usesFlatConfig =
        module != null &&
        _hasMethod(module, 'fillWasmEngineSettingsFromEngineConfig');
    final usesNestedConfig =
        module != null &&
        _hasMethod(module, 'fillWasmEngineSettingsFromEngineSettings');
    // Bare preloads may wrap either API. Each runtime reads its own field.
    final contextSize = params.contextSize.toJS;
    if (usesFlatConfig || !usesNestedConfig) {
      settings.setProperty('maxNumTokens'.toJS, contextSize);
    }
    if (!usesFlatConfig) {
      settings.setProperty(
        'mainExecutorSettings'.toJS,
        JSObject()..setProperty('maxNumTokens'.toJS, contextSize),
      );
    }
    if (visionBackend != null) {
      settings.setProperty('visionBackend'.toJS, visionBackend.toJS);
      if (maxNumImages != null) {
        settings.setProperty('maxNumImages'.toJS, maxNumImages.toJS);
      }
      if (maxVisionTokensPerImage != null) {
        settings.setProperty(
          'maxVisionTokensPerImage'.toJS,
          maxVisionTokensPerImage.toJS,
        );
      }
    }
    if (audioBackend != null) {
      settings.setProperty('audioBackend'.toJS, audioBackend.toJS);
    }
    if (speculativeMode != null) {
      _setSpeculativeMode(settings, speculativeMode);
    }
    // Generation-limit and MTP probes read the benchmark record.
    if (_textHistoryEnabled || speculativeMode != null) {
      settings.setProperty('benchmarkEnabled'.toJS, true.toJS);
    }
    return settings;
  }

  JSObject _createConversationConfig(
    GenerationParams params, {
    List<Map<String, Object?>> history = const [],
    List<Map<String, dynamic>> tools = const [],
  }) {
    final samplerParams = JSObject();
    samplerParams.setProperty(
      'k'.toJS,
      liteRtLmEffectiveTopK(temperature: params.temp, topK: params.topK).toJS,
    );
    samplerParams.setProperty('p'.toJS, params.topP.toJS);
    samplerParams.setProperty('temperature'.toJS, params.temp.toJS);
    samplerParams.setProperty(
      'seed'.toJS,
      (params.seed ?? _defaultSamplerSeed()).toJS,
    );

    final sessionConfig = JSObject();
    final modes = _speculativeModes;
    if (modes != null) {
      _setSpeculativeMode(
        sessionConfig,
        params.isSpeculativeDecodingEnabled ? modes.on : modes.off,
      );
    }
    sessionConfig.setProperty('maxOutputTokens'.toJS, params.maxTokens.toJS);
    sessionConfig.setProperty('samplerParams'.toJS, samplerParams);
    final samplerBackend = _engineBackendValue;
    if (samplerBackend != null) {
      sessionConfig.setProperty('samplerBackend'.toJS, samplerBackend.toJS);
    }

    final config = JSObject();
    config.setProperty('sessionConfig'.toJS, sessionConfig);
    // This conversation is deleted after the turn. Rewinding its cache would
    // hide the post-decode token count used to detect truncation.
    config.setProperty('filterChannelContentFromKvCache'.toJS, false.toJS);
    if (history.isNotEmpty || tools.isNotEmpty) {
      config.setProperty(
        'preface'.toJS,
        {
          if (history.isNotEmpty) 'messages': history,
          if (tools.isNotEmpty) 'tools': tools,
        }.jsify(),
      );
    }
    return config;
  }

  // A runtime can accept conversation configs while ignoring this option.
  void _configureThinkingOff(JSObject config, void Function() onRead) {
    final thinkingConfig = JSObject();
    final descriptor = JSObject()
      ..setProperty(
        'get'.toJS,
        (() {
          onRead();
          return false.toJS;
        }).toJS,
      );
    globalContext
        .getProperty<JSObject>('Object'.toJS)
        .callMethod<JSAny?>(
          'defineProperty'.toJS,
          thinkingConfig,
          'enableThinking'.toJS,
          descriptor,
        );
    config.setProperty('thinkingConfig'.toJS, thinkingConfig);
  }

  Future<bool> _probeTextHistory(
    _LiteRtLmWebEngine engine, {
    bool probeThinkingOff = true,
  }) async {
    _LiteRtLmWebConversation? conversation;
    var consumedPreface = false;
    var consumedThinking = false;
    // getHistory omits the preface. Observe option consumption separately so
    // legacy runtimes cannot silently accept and ignore the history option.
    try {
      final preface = <String, Object>{'messages': <Object>[]}.jsify();
      final config = _createConversationConfig(const GenerationParams());
      final descriptor = JSObject()
        ..setProperty(
          'get'.toJS,
          (() {
            consumedPreface = true;
            return preface;
          }).toJS,
        );
      globalContext
          .getProperty<JSObject>('Object'.toJS)
          .callMethod<JSAny?>(
            'defineProperty'.toJS,
            config,
            'preface'.toJS,
            descriptor,
          );
      if (probeThinkingOff) {
        _configureThinkingOff(config, () => consumedThinking = true);
      }
      conversation = await engine.createConversation(config).toDart;
      final history = await conversation
          .callMethod<JSPromise<JSAny?>>('getHistory'.toJS)
          .toDart;
      final supportsHistory =
          consumedPreface && history != null && history.isA<JSArray>();
      _supportsThinkingOff = supportsHistory && consumedThinking;
      return supportsHistory;
    } catch (_) {
      if (probeThinkingOff && conversation == null) {
        // A preload can reject thinkingConfig and still accept a history preface.
        return _probeTextHistory(engine, probeThinkingOff: false);
      }
      return false;
    } finally {
      if (conversation != null) await _deleteConversation(conversation);
    }
  }

  /// Whether creating a conversation reads `preface.tools`, so tool
  /// declarations reach the runtime rather than being dropped.
  Future<bool> _probeToolDeclarations(_LiteRtLmWebEngine engine) async {
    _LiteRtLmWebConversation? conversation;
    var consumedTools = false;
    try {
      final tools = <Object>[
        <String, Object>{
          'type': 'function',
          'function': <String, Object>{
            'name': 'llamadart_probe',
            'description': '',
            'parameters': <String, Object>{
              'type': 'object',
              'properties': <String, Object>{},
            },
          },
        },
      ].jsify();
      final preface = <String, Object>{'messages': <Object>[]}.jsify()!;
      // Enumerable, so a runtime that serializes the preface reads it.
      final descriptor = JSObject()
        ..setProperty('enumerable'.toJS, true.toJS)
        ..setProperty(
          'get'.toJS,
          (() {
            consumedTools = true;
            return tools;
          }).toJS,
        );
      globalContext
          .getProperty<JSObject>('Object'.toJS)
          .callMethod<JSAny?>(
            'defineProperty'.toJS,
            preface,
            'tools'.toJS,
            descriptor,
          );
      final config = _createConversationConfig(const GenerationParams())
        ..setProperty('preface'.toJS, preface);
      conversation = await engine.createConversation(config).toDart;
      return consumedTools;
    } catch (_) {
      return false;
    } finally {
      if (conversation != null) await _deleteConversation(conversation);
    }
  }

  /// The context size [engine]'s executor enforces, when its runtime reports
  /// the decode and context token counts of a turn and names that size; else
  /// null.
  Future<int?> _probeGenerationLimits(
    _LiteRtLmWebEngine engine,
    int resolved,
    int total,
  ) async {
    final contextTokens = await _probeExecutorContextTokens(engine, resolved);
    return contextTokens != null && total < contextTokens
        ? contextTokens
        : null;
  }

  /// Counts the tokens left by a one-token turn and observes whether the
  /// drafter actually ran. Artisan can accept the setting and silently ignore it.
  Future<({int? total, bool ranMtp})?> _probeOneTokenTurn(
    _LiteRtLmWebEngine engine, {
    required bool speculative,
  }) async {
    _LiteRtLmWebConversation? conversation;
    try {
      conversation = await engine
          .createConversation(
            _createConversationConfig(
              GenerationParams(maxTokens: 1, speculativeDecoding: speculative),
            ),
          )
          .toDart;
      final reportsContext = conversation.has('getTokenCount');
      if (!conversation.has('getBenchmarkInfo') ||
          (!speculative && !reportsContext)) {
        return null;
      }
      final reader = conversation.streamMessage('Hi'.toJS).getReader();
      while (!(await reader.read().toDart).done) {}
      final info = await conversation.getBenchmarkInfo().toDart;
      int? total;
      if (reportsContext &&
          _benchmarkCount(info, 'lastDecodeTokenCount') == 1) {
        try {
          final count = _positiveInt(await conversation.getTokenCount().toDart);
          if (count != null && count > 1) total = count;
        } catch (_) {
          // A missing context count only disables the generation-limit probe.
        }
      }
      return (total: total, ranMtp: _benchmarkCount(info, 'mtpRounds') != null);
    } catch (_) {
      return null;
    } finally {
      if (conversation != null) await _deleteConversation(conversation);
    }
  }

  static final RegExp _inputTooLong = RegExp(
    r'^Input token ids are too long\. Exceeding the maximum number of '
    r'tokens allowed: (\d+) >= (\d+)$',
  );

  /// The `maxNumTokens` [engine]'s executor enforces, from its rejection of a
  /// prompt longer than [resolved] tokens, or null.
  ///
  /// `engine.settings` repeats the requested size, but an executor with a
  /// fixed KV cache clamps its own copy to the cache, and decoding stops at
  /// that copy. Prefill rejects an input of at least that many tokens before
  /// running the model and names the limit. Tokenizers give digits a token
  /// each or per three (Gemma, Qwen, Llama 3); one that merges more lets the
  /// prompt through, which costs a long prefill and fails the probe.
  Future<int?> _probeExecutorContextTokens(
    _LiteRtLmWebEngine engine,
    int resolved,
  ) async {
    _LiteRtLmWebConversation? conversation;
    try {
      conversation = await engine
          .createConversation(
            _createConversationConfig(const GenerationParams(maxTokens: 1)),
          )
          .toDart;
      // Varied digits, which tokenizers merge least.
      final digits = StringBuffer();
      var seed = 1;
      for (var i = 0; i < resolved * 4 + 64; i++) {
        seed = (seed * 1103515245 + 12345) & 0x7fffffff;
        digits.write(seed % 10);
      }
      final reader = conversation
          .streamMessage(digits.toString().toJS)
          .getReader();
      try {
        while (!(await reader.read().toDart).done) {}
      } catch (error) {
        final match = _inputTooLong.firstMatch(_errorMessage(error) ?? '');
        if (match == null) return null;
        final input = int.parse(match[1]!);
        final limit = int.parse(match[2]!);
        return limit > 1 && input >= limit ? limit : null;
      }
      return null;
    } catch (_) {
      return null;
    } finally {
      if (conversation != null) await _deleteConversation(conversation);
    }
  }

  static String? _errorMessage(Object error) {
    try {
      final message = (error as JSObject).getProperty<JSAny?>('message'.toJS);
      return message.isA<JSString>() ? (message as JSString).toDart : null;
    } catch (_) {
      return null;
    }
  }

  /// The `maxNumTokens` [engine] resolved at creation: the requested size,
  /// which bounds the executor's.
  int? _resolvedContextTokens(_LiteRtLmWebEngine engine) {
    try {
      final settings = engine.getProperty<JSAny?>('settings'.toJS);
      if (settings == null || !settings.isA<JSObject>()) return null;
      final engineSettings = settings as JSObject;
      final flatLimit = _positiveInt(
        engineSettings.getProperty<JSAny?>('maxNumTokens'.toJS),
      );
      if (flatLimit != null) return flatLimit;
      final executor = engineSettings.getProperty<JSAny?>(
        'mainExecutorSettings'.toJS,
      );
      if (executor == null || !executor.isA<JSObject>()) return null;
      return _positiveInt(
        (executor as JSObject).getProperty<JSAny?>('maxNumTokens'.toJS),
      );
    } catch (_) {
      return null;
    }
  }

  /// `@litert-lm/core@0.21.0` reports `max_tokens` when the context fills.
  /// `stop` includes both stop tokens and `maxOutputTokens`, so token counts
  /// still determine output truncation and cover preloads with no reason.
  Future<BackendGenerationLimit?> _generationLimitOf(
    _LiteRtLmWebConversation conversation, {
    required int maxTokens,
    required int contextTokens,
    required bool reportedContextLimit,
  }) async {
    final counts = await _tokenCounts(conversation);
    if (reportedContextLimit ||
        (counts != null && counts.total >= contextTokens)) {
      return BackendGenerationLimit.contextSize;
    }
    return counts == null
        ? BackendGenerationLimit.runtime
        : counts.decoded >= maxTokens
        ? BackendGenerationLimit.maxTokens
        : null;
  }

  /// The tokens [conversation]'s last turn decoded and the tokens it holds,
  /// or null when the runtime does not report them consistently.
  Future<({int decoded, int total})?> _tokenCounts(
    _LiteRtLmWebConversation conversation,
  ) async {
    try {
      final info = await conversation.getBenchmarkInfo().toDart;
      if (_cancelRequested) return null;
      final decoded = _benchmarkCount(info, 'lastDecodeTokenCount');
      final total = _positiveInt(await conversation.getTokenCount().toDart);
      // A turn prefills at least one token before it decodes.
      if (decoded == null || total == null || total <= decoded) return null;
      return (decoded: decoded, total: total);
    } catch (_) {
      return null;
    }
  }

  Future<bool> _processedZeroTokens(
    _LiteRtLmWebConversation conversation,
  ) async {
    try {
      if (_hasMethod(conversation, 'getTokenCount')) {
        return _isZero(await conversation.getTokenCount().toDart);
      }
      if ((_textHistoryEnabled || _speculativeModes != null) &&
          _hasMethod(conversation, 'getBenchmarkInfo')) {
        final info = await conversation.getBenchmarkInfo().toDart;
        if (info != null && info.isA<JSObject>()) {
          final stats = info as JSObject;
          return _isZero(stats.getProperty('lastPrefillTokenCount'.toJS)) &&
              _isZero(stats.getProperty('lastDecodeTokenCount'.toJS));
        }
      }
    } catch (_) {
      // Unavailable counts cannot establish that the runtime dropped a turn.
    }
    return false;
  }

  static bool _isZero(JSAny? value) =>
      value.isA<JSNumber>() && (value as JSNumber).toDartDouble == 0;

  static int? _benchmarkCount(JSAny? info, String key) =>
      info != null && info.isA<JSObject>()
      ? _positiveInt((info as JSObject).getProperty<JSAny?>(key.toJS))
      : null;

  static int? _positiveInt(JSAny? value) {
    if (value == null || !value.isA<JSNumber>()) return null;
    final number = (value as JSNumber).toDartDouble;
    return number.isFinite && number >= 1 && number == number.truncate()
        ? number.toInt()
        : null;
  }

  _LiteRtLmWebEngine _requireEngine() {
    final engine = _engine;
    if (engine == null || !_isReady) {
      throw StateError('No LiteRT-LM web model is loaded.');
    }
    return engine;
  }

  _LiteRtLmWebEngine _requireModelHandle(int modelHandle) {
    final engine = _requireEngine();
    if (modelHandle != _modelHandle) {
      throw StateError('Invalid LiteRT-LM web model handle: $modelHandle');
    }
    return engine;
  }

  _LiteRtLmWebEngine _requireContextHandle(int contextHandle) {
    final engine = _requireEngine();
    if (contextHandle != _contextHandle || !_hasContext) {
      throw StateError('Invalid LiteRT-LM web context handle: $contextHandle');
    }
    return engine;
  }

  Stream<String> _streamConversation(
    _LiteRtLmWebConversation conversation,
    JSAny message,
    _LiteRtLmWebRun run,
  ) async* {
    final reader = conversation.streamMessage(message).getReader();
    try {
      while (!_cancelRequested) {
        final _LiteRtLmStreamReadResult result;
        try {
          result = await reader.read().toDart;
        } catch (error) {
          // Other failures racing cancellation must still surface.
          if (_cancelRequested && _isCancellationError(error)) break;
          rethrow;
        }
        if (result.done) {
          break;
        }

        final text = _extractTextChunk(result.value, run);
        if (text.isNotEmpty) {
          run.sawTurnOutput = true;
          yield text;
        }
      }
    } finally {
      if (_cancelRequested) {
        try {
          final cancel = reader.cancel();
          if (cancel != null) {
            await cancel.toDart;
          }
        } catch (_) {
          // The conversation cancel path above is the authoritative signal.
        }
      }
      try {
        reader.releaseLock();
      } catch (_) {
        // Some stream implementations auto-release after completion/cancel.
      }
    }
  }

  bool _isCancellationError(Object error) {
    try {
      final jsError = error as JSObject;
      final code = jsError.getProperty<JSAny?>('code'.toJS);
      if (code.isA<JSString>() && (code as JSString).toDart == 'CANCELLED') {
        return true;
      }
      final message = jsError.getProperty<JSAny?>('message'.toJS);
      return message.isA<JSString>() &&
          (message as JSString).toDart == 'Task cancelled';
    } catch (_) {
      return false;
    }
  }

  Stream<List<int>> _applyStopSequences(
    Stream<String> source,
    List<String> stopSequences, {
    required void Function() onStop,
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
        stopSequences.map((sequence) => sequence.length).reduce(math.max) - 1;
    var pending = '';
    var stopped = false;

    await for (final chunk in source) {
      pending += chunk;
      final stopIndex = _firstStopIndex(pending, stopSequences);
      if (stopIndex >= 0) {
        final allowed = pending.substring(0, stopIndex);
        if (allowed.isNotEmpty) {
          yield utf8.encode(allowed);
        }
        stopped = true;
        onStop();
        break;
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

  /// The text of the streamed message [value]. Its runtime-parsed tool calls
  /// go to [run] when it reports them, otherwise into the text as JSON.
  String _extractTextChunk(JSAny? value, _LiteRtLmWebRun run) {
    if (value == null) {
      return '';
    }
    if (value.isA<JSString>()) {
      return (value as JSString).toDart;
    }
    if (!value.isA<JSObject>()) {
      return '';
    }

    final obj = value as JSObject;
    final finishReason = obj.getProperty<JSAny?>('finish_reason'.toJS);
    if (finishReason.isA<JSString>()) {
      final reason = (finishReason as JSString).toDart;
      if (reason.isNotEmpty) run.sawTurnOutput = true;
      if (reason == 'max_tokens') run.reportedContextLimit = true;
    }
    final toolCalls = obj.getProperty<JSAny?>('tool_calls'.toJS);
    final hasToolCalls =
        toolCalls.isA<JSArray>() && (toolCalls as JSArray).toDart.isNotEmpty;
    if (!run.sawTurnOutput) {
      run.sawTurnOutput = hasToolCalls || _hasChannelOutput(obj);
    }
    final directText = obj.getProperty('text'.toJS);
    if (directText != null && directText.isA<JSString>()) {
      return (directText as JSString).toDart;
    }

    final buffer = StringBuffer();
    final content = obj.getProperty('content'.toJS);
    if (content != null && content.isA<JSArray>()) {
      final items = content as JSArray;
      for (var i = 0; i < items.length; i += 1) {
        final item = items.getProperty(i.toJS);
        if (item == null || !item.isA<JSObject>()) {
          continue;
        }
        final text = (item as JSObject).getProperty('text'.toJS);
        if (text != null && text.isA<JSString>()) {
          buffer.write((text as JSString).toDart);
        }
      }
    }
    if (hasToolCalls) {
      final calls = toolCalls.dartify()! as List<Object?>;
      if (run.reportsToolCalls) {
        for (final call in calls) {
          run.toolCalls.add(_runtimeToolCall(call, run.toolCalls.length));
        }
      } else {
        buffer.write(jsonEncode({'tool_calls': calls}));
      }
    }
    return buffer.toString();
  }

  static bool _hasChannelOutput(JSObject chunk) {
    final channels = chunk.getProperty<JSAny?>('channels'.toJS);
    if (!channels.isA<JSObject>()) return false;
    final values = globalContext
        .getProperty<JSObject>('Object'.toJS)
        .callMethod<JSArray<JSAny?>>('values'.toJS, channels);
    return values.toDart.any(
      (value) => value.isA<JSString>() && (value as JSString).toDart.isNotEmpty,
    );
  }

  /// [call], a runtime `ToolCall`, as the [index]th call of a reply.
  LlamaCompletionChunkToolCall _runtimeToolCall(Object? call, int index) {
    final map = call is Map ? call : const {};
    final function = map['function'] is Map ? map['function'] as Map : const {};
    final arguments = function['arguments'];
    return LlamaCompletionChunkToolCall(
      index: index,
      id: map['id'] is String ? map['id'] as String : null,
      type: 'function',
      function: LlamaCompletionChunkFunction(
        name: function['name'] is String ? function['name'] as String : null,
        arguments: arguments is String
            ? arguments
            : jsonEncode(arguments ?? const {}),
      ),
    );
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

  String _contentTextFromTemplateMap(Object? content) {
    if (content == null) {
      return '';
    }
    if (content is String) {
      return content;
    }
    if (content is Map) {
      if (_isUnsupportedTemplateContentPart(content)) {
        _throwChatUnsupported(
          'LiteRtLmBackend web does not support multimodal chat-template '
          'content.',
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
            _throwChatUnsupported(
              'LiteRtLmBackend web does not support multimodal chat-template '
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

  Future<void> _disposeEngine() async {
    _cancelActiveRun();
    _closeQueuedRun();
    final pending = _pendingConversation;
    var conversation = _activeConversation;
    _activeConversation = null;
    final engine = _engine;
    _engine = null;
    _isReady = false;
    _supportsTextHistory = false;
    _supportsVision = false;
    _supportsAudio = false;
    _supportsThinkingOff = false;
    _supportsToolDeclarations = false;
    _reportedContextTokens = null;
    _hasContext = false;
    _modelHandle = null;
    _contextHandle = null;
    _modelUrl = null;
    _modelSource = null;
    _modelCacheState = null;
    _modelParams = null;
    _chatTemplate = null;
    _activeBackend = null;
    _engineBackendValue = null;
    _speculativeModes = null;
    if (pending != null) {
      // A conversation being created can still own resources from this
      // engine after cancellation. Close it before releasing the engine.
      try {
        conversation = await pending;
      } catch (_) {
        // The run reports its conversation creation error.
      }
    }
    if (conversation != null) {
      await _deleteConversation(conversation);
    }
    if (engine != null) {
      await _closeRuntimeObject(engine);
    }
  }

  Future<void> _deleteConversation(_LiteRtLmWebConversation conversation) =>
      _conversationDeletes[conversation] ??= _deleteConversationOnce(
        conversation,
      );

  Future<void> _deleteConversationOnce(
    _LiteRtLmWebConversation conversation,
  ) async {
    try {
      await _closeRuntimeObject(conversation);
    } catch (_) {
      // Best-effort cleanup; callers should see the primary load/generate error.
    }
  }

  void _validateLiteRtLmSource(String source) {
    final path = _sourcePath(source).toLowerCase();
    if (!path.endsWith('.litertlm')) {
      throw ArgumentError(
        'LiteRtLmBackend web expects a .litertlm model URL/path; got $source',
      );
    }
  }

  Future<Blob?> _cachedModelBlobFor(String sourceUrl) async {
    final uri = Uri.tryParse(sourceUrl);
    if (uri == null ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty) {
      return null;
    }
    if (hasPersistentCacheSensitiveUrlParts(sourceUrl)) {
      return null;
    }

    try {
      final caches = globalContext.getProperty<JSAny?>('caches'.toJS);
      if (caches == null || !caches.isA<JSObject>()) {
        return null;
      }

      final cache = await window.caches.open(_defaultModelCacheName).toDart;
      final cachedResponse = await cache.match(sourceUrl.toJS).toDart;
      if (cachedResponse == null) {
        return null;
      }

      return await cachedResponse.blob().toDart;
    } catch (_) {
      return null;
    }
  }

  Stream<String> _withScopedConsoleGuardedStream(Stream<String> source) async* {
    _setLiteRtLmConsoleLogLevel();
    final consoleGuard = _installScopedConsoleGuard();
    try {
      await for (final chunk in source) {
        yield chunk;
      }
    } finally {
      consoleGuard?.restore();
    }
  }

  void _setLiteRtLmConsoleLogLevel() {
    globalContext.setProperty(
      '__llamadartLiteRtLmLogLevel'.toJS,
      _logLevel.index.toJS,
    );
  }

  _LiteRtLmConsoleGuard? _installScopedConsoleGuard() {
    _ensureConsoleGuardInstaller();
    final rawInstaller = globalContext.getProperty<JSAny?>(
      '__llamadartInstallLiteRtLmConsoleGuard'.toJS,
    );
    if (rawInstaller == null || !rawInstaller.isA<JSFunction>()) {
      return null;
    }

    try {
      final rawGuard = (rawInstaller as JSFunction).callAsFunction(null);
      if (rawGuard != null && rawGuard.isA<JSObject>()) {
        return _LiteRtLmConsoleGuard._(rawGuard as JSObject);
      }
    } catch (_) {
      return null;
    }
    return null;
  }

  void _ensureConsoleGuardInstaller() {
    if (globalContext.has('__llamadartInstallLiteRtLmConsoleGuard')) {
      return;
    }

    final script = HTMLScriptElement();
    script.text = r'''
(() => {
  if (window.__llamadartInstallLiteRtLmConsoleGuard) {
    return;
  }

  window.__llamadartLiteRtLmLogLevel =
    Number.isFinite(Number(window.__llamadartLiteRtLmLogLevel))
      ? Number(window.__llamadartLiteRtLmLogLevel)
      : 0;

  const methods = ['debug', 'log', 'info', 'warn', 'error'];
  const methodLevels = { debug: 1, log: 2, info: 2, warn: 3, error: 4 };

  window.__llamadartInstallLiteRtLmConsoleGuard = function () {
    if (typeof console === 'undefined') {
      return { restore() {} };
    }

    const originals = {};
    const wrappers = {};
    for (const method of methods) {
      originals[method] = console[method];
    }

    function targetFor(method) {
      const candidate =
        originals[method] ||
        (method === 'info' ? originals.log : undefined) ||
        originals.log ||
        originals.error ||
        originals.warn ||
        originals.debug;
      return typeof candidate === 'function' ? candidate : null;
    }

    for (const method of methods) {
      const original = originals[method];
      if (typeof original !== 'function') {
        continue;
      }
      wrappers[method] = function (...args) {
        const configured = Number(window.__llamadartLiteRtLmLogLevel ?? 0);
        const threshold = Number.isFinite(configured) ? configured : 0;
        if (threshold === 0 || threshold > methodLevels[method]) {
          return;
        }
        const target = targetFor(method);
        if (target) {
          target.apply(console, args);
        }
      };
      console[method] = wrappers[method];
    }

    return {
      restore() {
        for (const method of methods) {
          if (wrappers[method] && console[method] === wrappers[method]) {
            console[method] = originals[method];
          }
        }
      },
    };
  };
})();
''';
    document.head?.append(script);
    script.remove();
  }

  String _sourcePath(String source) {
    final uri = Uri.tryParse(source);
    if (uri != null && uri.path.isNotEmpty) {
      return uri.path;
    }
    final queryIndex = source.indexOf('?');
    return queryIndex < 0 ? source : source.substring(0, queryIndex);
  }

  void _validateModelParams(ModelParams params) {
    if (params.chatTemplate?.trimLeft().startsWith(
          liteRtLmQwen3ChatTemplate.trim(),
        ) ??
        false) {
      throw LlamaUnsupportedException(
        'Qwen3 chatTemplate overrides require a conversation-template setter, '
        'which LiteRT-LM Web @litert-lm/core@0.21.0 does not expose. '
        'Use native LiteRT-LM with liteRtLmQwen3ChatTemplate to control '
        'enableThinking on renamed Qwen3 text bundles.',
      );
    }

    if (_textHistoryEnabled && params.chatTemplate != null) {
      throw LlamaUnsupportedException(
        'LiteRT-LM Web @litert-lm/core@0.21.0 has no custom chat-template '
        'setter. Use the model-provided template or native LiteRT-LM.',
      );
    }
    params.validate();
    checkModelParamsSupportedBy(params, LlamaRuntime.liteRtLm, web: true);
  }

  void _validateContextParams(ModelParams params) {
    final requested = _explicitBackendName(params);
    if (requested == 'npu') {
      throw _liteRtLmWebNpuPreferenceUnsupported();
    }
    if (requested != null && requested != _activeBackend) {
      throw ArgumentError(
        'LiteRtLmBackend web contextCreate cannot change the loaded backend '
        'from $_activeBackend to $requested.',
      );
    }
  }

  Never _throwChatUnsupported(String message) {
    if (_textHistoryEnabled) throw LlamaUnsupportedException(message);
    throw UnsupportedError(message);
  }

  void _validateGenerationParams(GenerationParams params) {
    rejectUnsupportedSamplerControls(params, 'LiteRT-LM Web');
    rejectUnsupportedTokenLogprobs(params, 'LiteRT-LM Web');
    rejectUnsupportedContextShift(params, 'LiteRT-LM Web');
    final budget = params.thinkingBudget;
    if (budget != null) {
      validateLiteRtLmThinkingBudget(budget);
      throw LlamaUnsupportedException(
        'LiteRT-LM Web cannot apply GenerationParams.thinkingBudget: '
        '@litert-lm/core@0.21.0 cannot verify the loaded bundle declares '
        'usable thinking channel markers. To turn thinking off, pass '
        'enableThinking: false to chat with LlamaBackend.withTextHistory() '
        'or LiteRtLmBackend.withTextHistory(). For a budget, use native '
        'LiteRT-LM with a bundle that declares a thinking channel.',
      );
    }
    const defaults = GenerationParams();
    final unsupported = <String>[];
    if (params.minP != defaults.minP) {
      unsupported.add('minP');
    }
    if (params.penalty != defaults.penalty) {
      unsupported.add('penalty');
    }
    if (params.presencePenalty != defaults.presencePenalty) {
      unsupported.add('presencePenalty');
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
    if (params.streamBatchTokenThreshold !=
        defaults.streamBatchTokenThreshold) {
      unsupported.add('streamBatchTokenThreshold');
    }
    if (params.streamBatchByteThreshold != defaults.streamBatchByteThreshold) {
      unsupported.add('streamBatchByteThreshold');
    }

    if (params.isSpeculativeDecodingEnabled) {
      final speculative = liteRtLmUnsupportedSpeculativeOptions(params);
      if (speculative.isNotEmpty) {
        throw LlamaUnsupportedException(
          'LiteRT-LM Web MTP does not apply these speculative settings: '
          '${speculative.join(', ')}. Use backendDefault or mtp without tuning '
          'fields or an external draftModel.',
        );
      }
      if (_speculativeModes == null) {
        throw LlamaUnsupportedException(
          'LiteRT-LM Web speculativeDecoding needs a loaded MTP drafter. '
          'Reload a drafter-bearing bundle on WebGPU with loadMtp: true.',
        );
      }
    }

    if (unsupported.isEmpty) {
      return;
    }
    _throwChatUnsupported(
      'LiteRtLmBackend web does not support llama.cpp-specific '
      'GenerationParams: ${unsupported.join(', ')}. Supported LiteRT-LM web '
      'generation options are maxTokens, temp, topK, topP, seed, and '
      'stopSequences, plus speculative decoding on a WebGPU load with loadMtp.',
    );
  }

  String _resolveBackendName(ModelParams params) =>
      liteRtLmWebBackendName(params, preferredBackend: _preferredBackend);

  /// The backend an explicit [ModelParams.device] requires, or null for
  /// [ComputeDevice.auto].
  String? _deviceBackendName(ModelParams params) =>
      _liteRtLmWebDeviceBackendName(params, _preferredBackend);

  String? _explicitBackendName(ModelParams params) {
    final device = _deviceBackendName(params);
    if (device != null) {
      return device;
    }
    final explicit = params.liteRtLmBackend.nativeName;
    if (explicit != null) {
      return explicit;
    }
    if (resolveGpuLayerCount(params.gpuLayers) == 0) {
      return 'cpu';
    }
    if (params.preferredBackend != GpuBackend.auto) {
      return _backendNameForGpuPreference(params.preferredBackend);
    }
    return null;
  }

  String _backendNameForGpuPreference(GpuBackend backend) =>
      _liteRtLmWebBackendForGpuPreference(backend);

  /// The backend [engine] runs on, as its `settings.backend` reports it once
  /// the runtime has resolved its default.
  int? _reportedBackendValue(_LiteRtLmWebEngine engine) {
    try {
      final settings = engine.getProperty<JSAny?>('settings'.toJS);
      if (settings == null || !settings.isA<JSObject>()) return null;
      return liteRtLmWebBackendId(settings as JSObject, 'backend');
    } catch (_) {
      return null;
    }
  }

  LlamaUnsupportedException _mediaUnavailable(String modality) =>
      LlamaUnsupportedException(
        'LiteRT-LM Web could not verify the WebGPU $modality encoder and '
        'requested settings. Use @litert-lm/core@0.21.0 or later and a '
        '$modality-capable WebGPU bundle with a text-history backend.',
      );

  bool _resolvedWebGpuAudio(_LiteRtLmWebEngine engine, int gpu) {
    try {
      final settings = engine.getProperty<JSObject?>('settings'.toJS);
      // The audio executor can omit its activation type. The audio-only
      // config never sends maxNumImages, which 0.20.0 reports only nested.
      return settings != null &&
          liteRtLmWebBackendId(settings, 'audioBackend') == gpu &&
          _liteRtLmWebEnumValue(settings, 'maxNumImages') != null;
    } catch (_) {
      return false;
    }
  }

  bool _resolvedWebGpuVision(
    _LiteRtLmWebEngine engine,
    int gpu,
    LiteRtLmModelParams params,
  ) {
    try {
      final settings = engine.getProperty<JSObject?>('settings'.toJS);
      if (settings == null ||
          liteRtLmWebBackendId(settings, 'visionBackend') != gpu) {
        return false;
      }
      // Engine.create can copy the input config. This field comes from the
      // resolved vision executor settings and is never in our input config.
      if (_liteRtLmWebEnumValue(settings, 'visionActivationDataType') == null) {
        return false;
      }
      // 0.20.0 reports capacity only under mainExecutorSettings and can
      // silently drop an image decode failure from its streaming result.
      final capacity = _liteRtLmWebEnumValue(settings, 'maxNumImages');
      return capacity != null &&
          capacity > 0 &&
          (params.maxNumImages == null || capacity == params.maxNumImages) &&
          (params.maxVisionTokensPerImage == null ||
              _liteRtLmWebEnumValue(settings, 'maxVisionTokensPerImage') ==
                  params.maxVisionTokensPerImage);
    } catch (_) {
      return false;
    }
  }

  int? _backendValueFromEnum(
    _LiteRtLmEngineConstructor constructor,
    String backend,
  ) {
    final backendEnum = liteRtLmWebBackendEnum(constructor);
    if (backendEnum == null) return null;
    return backend == 'cpu'
        ? liteRtLmWebBackendId(backendEnum, 'CPU')
        : liteRtLmWebBackendId(backendEnum, 'GPU_ARTISAN') ??
              liteRtLmWebBackendId(backendEnum, 'GPU');
  }

  ({int on, int off}) _readSpeculativeModes(
    _LiteRtLmEngineConstructor constructor,
  ) {
    final modes = _liteRtLmWebRuntimeEnum(
      constructor,
      'SpeculativeDecodingMode',
      'LiteRtLmSpeculativeDecodingMode',
    );
    final on = modes == null ? null : _liteRtLmWebEnumValue(modes, 'ON');
    final off = modes == null ? null : _liteRtLmWebEnumValue(modes, 'OFF');
    if (on == null || off == null || on == off) {
      throw LlamaUnsupportedException(
        'LiteRT-LM Web MTP (loadMtp) requires SpeculativeDecodingMode from '
        '@litert-lm/core 0.20.0 or later. When preloading Engine, set '
        'window.LiteRtLmSpeculativeDecodingMode = module.SpeculativeDecodingMode '
        'from the same module, or load the runtime through the module URL.',
      );
    }
    return (on: on, off: off);
  }

  static void _setSpeculativeMode(JSObject settings, int mode) {
    settings.setProperty(
      'speculativeDecodingConfig'.toJS,
      JSObject()..setProperty('mode'.toJS, mode.toJS),
    );
  }

  int _defaultSamplerSeed() {
    return DateTime.now().microsecondsSinceEpoch & 0x7fffffff;
  }

  String? _getGlobalString(String propertyName) {
    final raw = globalContext.getProperty(propertyName.toJS);
    if (raw != null && raw.isA<JSString>()) {
      final value = (raw as JSString).toDart.trim();
      return value.isEmpty ? null : value;
    }
    return null;
  }

  static String? _normalizeBackendOverride(String? backend) {
    if (backend == null) {
      return null;
    }
    final normalized = backend.trim().toLowerCase();
    if (normalized.isEmpty) {
      return null;
    }
    if (normalized == 'cpu' || normalized == 'gpu' || normalized == 'npu') {
      return normalized;
    }
    throw ArgumentError(
      'LiteRtLmBackend backend must be cpu, gpu, or npu; got $backend',
    );
  }
}

// Only the additive factory creates this SPI subtype. Existing subclasses of
// the public generative constructor keep dispatch through their public hooks.
final class _TextHistoryLiteRtLmBackend extends LiteRtLmBackend
    implements BackendNativeChatGeneration, BackendChatMessageValidation {
  _TextHistoryLiteRtLmBackend({
    super.initialSendPort,
    super.preferredBackend,
    super.moduleUrl,
    super.readyTimeout,
  });

  // The runtime owns its tokenizer/template. Dart's budget fallback must see
  // every turn, while generation still receives the original structured input.
  // The engine parses with the text-only form and counts the session budget
  // from the plain render of the full form, which adds what the preface
  // carries for tools: their declarations and each assistant call.
  static const String _accountingTemplate =
      '[{% for message in messages %}'
      '{"role":{{ message["role"] | tojson }},'
      '"content":{{ (message["content"] or "") | tojson }}}'
      '{% if not loop.last %},{% endif %}'
      '{% endfor %}]';
  static const String _toolAccountingTemplate =
      '[{% if tools %}{"tools":{{ tools | tojson }}},{% endif %}'
      '{% for message in messages %}'
      '{"role":{{ message["role"] | tojson }},'
      '"content":{{ (message["content"] or "") | tojson }}'
      '{% if message["tool_calls"] %}'
      '{% if message["reasoning_content"] %}'
      ',"reasoning_content":{{ message["reasoning_content"] | tojson }}'
      '{% endif %}'
      ',"tool_calls":{{ message["tool_calls"] | tojson }}'
      '{% endif %}'
      '{% if message["name"] %},"name":{{ message["name"] | tojson }}{% endif %}'
      '}'
      '{% if not loop.last %},{% endif %}'
      '{% endfor %}]';

  @override
  Future<Map<String, String>> modelMetadata(int modelHandle) async {
    final metadata = await super.modelMetadata(modelHandle);
    metadata[parsingChatTemplateMetadataKey] = _accountingTemplate;
    metadata['tokenizer.chat_template'] = _toolAccountingTemplate;
    if (_supportsVision || _supportsAudio || supportsToolCalling) {
      metadata['llamadart.litert_lm_web.chat_scope'] =
          'system-user-assistant-text'
          '${supportsToolCalling ? '-and-tools' : ''}'
          '${_supportsVision ? '-and-user-images' : ''}'
          '${_supportsAudio ? '-and-user-audio' : ''}';
    }
    metadata['llamadart.litert_lm_web.prompt_accounting'] =
        'utf8-byte-estimate';
    return metadata;
  }

  @override
  bool get _textHistoryEnabled => true;

  @override
  bool get supportsMultiTurnChat => _isReady && _supportsTextHistory;

  @override
  bool get supportsNativeChatGeneration => isReady;

  /// True once the loaded runtime has passed the history probe and reads
  /// `preface.tools` when it creates a conversation.
  @override
  bool get supportsToolCalling => _isReady && _supportsToolDeclarations;

  @override
  bool get requiresStructuredChatInput => true;

  @override
  void validateChatMessages(List<LlamaChatMessage> messages) {
    _wireMessages(messages);
  }

  static const String _runtime = 'LiteRT-LM Web @litert-lm/core@0.21.0';

  /// [messages] as `@litert-lm/core@0.21.0` `Message` objects, in the shape
  /// native LiteRT-LM sends: assistant calls in `tool_calls`, results as
  /// `tool_response` parts of one `tool` message.
  List<Map<String, Object?>> _wireMessages(
    List<LlamaChatMessage> messages, {
    bool encodeHistory = false,
  }) {
    if (messages.isEmpty) {
      throw LlamaUnsupportedException(
        '$_runtime needs a final user text or tool result message.',
      );
    }
    rejectDeferredTools(_runtime, null, messages);
    final wire = <Map<String, Object?>>[];
    var carriesTools = false;
    for (final message in messages) {
      final role = message.roleEnum?.name ?? message.roleString;
      bool allowed(LlamaContentPart part) => switch (role) {
        'system' => part is LlamaTextContent,
        'user' => part is LlamaTextContent || _isUserMedia(part),
        'assistant' =>
          part is LlamaTextContent ||
              part is LlamaThinkingContent ||
              part is LlamaToolCallContent,
        'tool' => part is LlamaToolResultContent,
        _ => false,
      };
      if (!const ['system', 'user', 'assistant', 'tool'].contains(role) ||
          !message.parts.every(allowed)) {
        throw LlamaUnsupportedException(
          '$_runtime supports system/user/assistant text, assistant tool '
          'calls and tool results. Images and audio are supported only in '
          'user messages. Video, user/system thinking and tool text are '
          'unavailable.',
        );
      }
      if (role == 'user' && message.parts.any(_isUserMedia)) {
        for (final part in message.parts) {
          switch (part) {
            case LlamaImageContent():
              _validateImage(part);
            case LlamaAudioContent():
              _validateAudio(part);
            default:
              break;
          }
        }
        if (encodeHistory && wire.length < messages.length - 1) {
          // createConversation stringifies preface without the binary
          // conversion that sendMessageStream does for the active turn.
          wire.add({
            'role': 'user',
            'content': [
              for (final part in message.parts) _historyContentPart(part),
            ],
          });
          continue;
        }
      }
      final calls = message.parts.whereType<LlamaToolCallContent>();
      if (role == 'tool') {
        final results = message.parts.cast<LlamaToolResultContent>();
        if (results.isEmpty) {
          throw LlamaUnsupportedException(
            '$_runtime needs a LlamaToolResultContent in a tool message.',
          );
        }
        if (results.any((result) => result.content.isNotEmpty)) {
          throw LlamaUnsupportedException(
            '$_runtime does not take LlamaToolResultContent.content. Return '
            'the tool output as its result.',
          );
        }
        carriesTools = true;
        wire.add({
          'role': 'tool',
          'content': [
            for (final result in results)
              {
                'type': 'tool_response',
                'name': result.name,
                'response': result.result,
              },
          ],
        });
      } else if (calls.isNotEmpty) {
        carriesTools = true;
        final thinking = message.parts.whereType<LlamaThinkingContent>();
        wire.add({
          'role': 'assistant',
          // Text only: `content` would repeat each call's raw JSON.
          'content': message.parts
              .whereType<LlamaTextContent>()
              .map((part) => part.text)
              .join(),
          if (thinking.isNotEmpty)
            'reasoning_content': thinking
                .map((part) => part.thinking)
                .join('\n'),
          'tool_calls': [
            for (final call in calls)
              {
                'type': 'function',
                'function': {'name': call.name, 'arguments': call.arguments},
              },
          ],
        });
      } else {
        wire.add({'role': role, 'content': message.content});
      }
    }
    if (!const ['user', 'tool'].contains(wire.last['role'])) {
      throw LlamaUnsupportedException(
        '$_runtime chat needs a final user or tool result message; assistant '
        'continuation and system-only generation are unavailable.',
      );
    }
    if (wire.length > 1 && !supportsMultiTurnChat) {
      throw LlamaUnsupportedException(
        'The loaded LiteRT-LM Web runtime did not consume preface.messages '
        'or expose getHistory. Text history and system prompts require '
        'the conversation APIs in @litert-lm/core@0.21.0 or later.',
      );
    }
    if (carriesTools && !supportsToolCalling) throw _toolsUnavailable();
    return wire;
  }

  void _validateImage(LlamaImageContent image) {
    if (!_supportsVision) {
      throw LlamaUnsupportedException(
        'LiteRT-LM Web images need a vision-capable WebGPU bundle loaded '
        'with LiteRtLmModelParams(enableVision: true) through '
        'LlamaBackend.withTextHistory() or LiteRtLmBackend.withTextHistory().',
      );
    }
    if (image.path != null ||
        image.url != null ||
        image.width != null ||
        image.height != null) {
      throw LlamaUnsupportedException(
        'LiteRT-LM Web images need encoded bytes such as PNG or JPEG.',
      );
    }
    if (image.bytes?.isNotEmpty != true) {
      throw LlamaArgumentException(
        'LiteRT-LM Web image bytes must be nonempty.',
      );
    }
  }

  void _validateAudio(LlamaAudioContent audio) {
    if (!_supportsAudio) {
      throw LlamaUnsupportedException(
        'LiteRT-LM Web audio needs an audio-capable WebGPU bundle loaded '
        'with LiteRtLmModelParams(enableAudio: true) through '
        'LlamaBackend.withTextHistory() or LiteRtLmBackend.withTextHistory().',
      );
    }
    if (audio.path != null || audio.samples != null) {
      throw LlamaUnsupportedException(
        'LiteRT-LM Web audio needs encoded WAV, MP3 or FLAC bytes.',
      );
    }
    if (audio.bytes?.isNotEmpty != true) {
      throw LlamaArgumentException(
        'LiteRT-LM Web audio bytes must be nonempty.',
      );
    }
  }

  static bool _isUserMedia(LlamaContentPart part) =>
      part is LlamaAudioContent || part is LlamaImageContent;

  static (String, Uint8List) _mediaPayload(LlamaContentPart part) =>
      switch (part) {
        LlamaImageContent(:final bytes) => ('image', bytes!),
        LlamaAudioContent(:final bytes) => ('audio', bytes!),
        _ => throw StateError('Expected a validated image or audio part.'),
      };

  Map<String, Object> _historyContentPart(LlamaContentPart part) {
    if (part is LlamaTextContent) return {'type': 'text', 'text': part.text};
    final (type, bytes) = _mediaPayload(part);
    return {'type': type, 'blob': base64Encode(bytes)};
  }

  JSObject _activeMediaTurn(List<LlamaContentPart> parts) {
    final content = <JSObject>[];
    for (final part in parts) {
      final item = JSObject();
      if (part is LlamaTextContent) {
        item
          ..setProperty('type'.toJS, 'text'.toJS)
          ..setProperty('text'.toJS, part.text.toJS);
      } else {
        final (type, bytes) = _mediaPayload(part);
        item
          ..setProperty('type'.toJS, type.toJS)
          ..setProperty('data'.toJS, bytes.toJS);
      }
      content.add(item);
    }
    return JSObject()
      ..setProperty('role'.toJS, 'user'.toJS)
      ..setProperty('content'.toJS, content.toJS);
  }

  LlamaUnsupportedException _toolsUnavailable() => LlamaUnsupportedException(
    'The loaded LiteRT-LM Web runtime did not read preface.tools when it '
    'created a conversation, so tool calling is unavailable. It requires '
    'the conversation tools in @litert-lm/core@0.21.0 or later.',
  );

  @override
  Stream<List<int>> generateChat(
    int contextHandle,
    List<LlamaChatMessage> messages,
    GenerationParams params, {
    List<ToolDefinition>? tools,
    ToolChoice toolChoice = ToolChoice.auto,
    bool parallelToolCalls = false,
    bool enableThinking = true,
    Map<String, dynamic>? chatTemplateKwargs,
    String? sourceLangCode,
    String? targetLangCode,
    DateTime? templateNow,
  }) {
    final List<Map<String, Object?>> wire;
    final List<Map<String, dynamic>> declarations;
    try {
      rejectDeferredTools(_runtime, tools, messages);
      if (toolChoice == ToolChoice.required || parallelToolCalls) {
        throw LlamaUnsupportedException(
          '$_runtime exposes neither ToolChoice.required enforcement nor a '
          'parallel tool-call switch. Use ToolChoice.auto with '
          'parallelToolCalls false, or a grammar-capable runtime such as '
          'llama.cpp.',
        );
      }
      if ((chatTemplateKwargs?.isNotEmpty ?? false) ||
          sourceLangCode != null ||
          targetLangCode != null ||
          templateNow != null) {
        throw LlamaUnsupportedException(
          '$_runtime chat does not expose template kwargs, '
          'language or template-clock controls. Use the model defaults.',
        );
      }
      // As on native LiteRT-LM, ToolChoice.none declares no tools.
      declarations = toolChoice == ToolChoice.none
          ? const []
          : liteRtLmToolDeclarations(
              tools ?? const <ToolDefinition>[],
              runtime: _runtime,
            );
      if (declarations.isNotEmpty && !supportsToolCalling) {
        throw _toolsUnavailable();
      }
      wire = _wireMessages(messages, encodeHistory: true);
    } on LlamaException catch (error, stackTrace) {
      return Stream.error(error, stackTrace);
    }
    final last = wire.last;
    return _generateWithHistory(
      contextHandle,
      last['role'] != 'user'
          ? last.jsify()!
          : messages.last.parts.any(_isUserMedia)
          ? _activeMediaTurn(messages.last.parts)
          : (last['content'] as String).toJS,
      params,
      history: wire.sublist(0, wire.length - 1),
      tools: declarations,
      enableThinking: enableThinking,
    );
  }
}

/// One [LiteRtLmBackend.generate] call.
final class _LiteRtLmWebRun {
  _LiteRtLmWebRun({this.reportsToolCalls = false});

  /// Whether runtime-parsed tool calls go to [toolCalls] rather than into the
  /// text.
  final bool reportsToolCalls;

  /// The runtime-parsed tool calls so far, in order.
  final List<LlamaCompletionChunkToolCall> toolCalls = [];

  bool reportedContextLimit = false;
  bool sawTurnOutput = false;
  Completer<bool>? progressCheckCancelled;

  /// The budget that ended this run, or null when it finished, was cancelled
  /// or stopped at a stop sequence.
  BackendGenerationLimit? limit;

  /// Completes with true when a queued run may start, or false when it ends
  /// without starting.
  final Completer<bool> admission = Completer<bool>();
}

/// The runtime-parsed tool calls of each finished generation stream.
final class _LiteRtLmWebRuntimeToolCalls implements BackendRuntimeToolCalls {
  final Expando<List<LlamaCompletionChunkToolCall>> calls =
      Expando<List<LlamaCompletionChunkToolCall>>();

  @override
  List<LlamaCompletionChunkToolCall>? runtimeToolCallsOf(
    Stream<List<int>> generation,
  ) => calls[generation];
}

/// The token budget that ended each finished generation stream.
final class _LiteRtLmWebGenerationLimits
    implements BackendGenerationLimitReporting {
  final Expando<BackendGenerationLimit> limits =
      Expando<BackendGenerationLimit>();

  @override
  BackendGenerationLimit? generationLimitOf(Stream<List<int>> generation) =>
      limits[generation];
}

@JS()
extension type _LiteRtLmConsoleGuard._(JSObject _) implements JSObject {
  external void restore();
}

@JS()
extension type _LiteRtLmEngineConstructor._(JSObject _) implements JSObject {
  external JSPromise<_LiteRtLmWebEngine> create(JSObject settings);
}

/// Returns the Backend enum the runtime uses for this exact constructor.
JSObject? liteRtLmWebBackendEnum(JSObject constructor) =>
    _liteRtLmWebRuntimeEnum(constructor, 'Backend', liteRtLmWebBackendGlobal);

JSObject? _liteRtLmWebRuntimeEnum(
  JSObject constructor,
  String export,
  String global,
) {
  final module = _liteRtLmWebRuntimeModule(constructor);
  final raw = module != null
      ? module.getProperty<JSAny?>(export.toJS)
      : globalContext.getProperty<JSAny?>(global.toJS);
  return raw != null && raw.isA<JSObject>() ? raw as JSObject : null;
}

JSObject? _liteRtLmWebRuntimeModule(JSObject constructor) {
  final module = globalContext.getProperty(liteRtLmWebModuleGlobal.toJS);
  if (module == null || !module.isA<JSObject>()) return null;
  final loadedModule = module as JSObject;
  // The module namespace can outlive its Engine global if an app replaces it.
  return constructor
          .strictEquals(loadedModule.getProperty('Engine'.toJS))
          .toDart
      ? loadedModule
      : null;
}

/// Reads a nonzero Backend enum ID the runtime accepts.
int? liteRtLmWebBackendId(JSObject object, String key) {
  final id = _liteRtLmWebEnumValue(object, key);
  return id == 0 ? null : id;
}

int? _liteRtLmWebEnumValue(JSObject object, String key) {
  final value = object.getProperty<JSAny?>(key.toJS);
  if (value == null || !value.isA<JSNumber>()) return null;
  final number = (value as JSNumber).toDartDouble;
  if (!(number >= 0 && number <= 0x7fffffff) ||
      number != number.truncateToDouble()) {
    return null;
  }
  return number.toInt();
}

bool _hasMethod(JSObject object, String name) =>
    object.getProperty<JSAny?>(name.toJS).isA<JSFunction>();

Future<void> _closeRuntimeObject(JSObject object) async {
  final method = _hasMethod(object, 'close') ? 'close' : 'delete';
  final result = object.callMethod<JSPromise<JSAny?>?>(method.toJS);
  if (result != null) await result.toDart;
}

@JS()
extension type _LiteRtLmWebEngine._(JSObject _) implements JSObject {
  external JSPromise<_LiteRtLmWebConversation> createConversation([
    JSObject? config,
  ]);
}

@JS()
extension type _LiteRtLmWebConversation._(JSObject _) implements JSObject {
  _LiteRtLmReadableStream streamMessage(JSAny message) =>
      callMethod<_LiteRtLmReadableStream>(
        (_hasMethod(this, 'sendMessageStream')
                ? 'sendMessageStream'
                : 'sendMessageStreaming')
            .toJS,
        message,
      );

  external void cancel();

  external JSPromise<JSAny?> getBenchmarkInfo();

  external JSPromise<JSAny?> getTokenCount();
}

@JS()
extension type _LiteRtLmReadableStream._(JSObject _) implements JSObject {
  external _LiteRtLmReadableStreamReader getReader();
}

@JS()
extension type _LiteRtLmReadableStreamReader._(JSObject _) implements JSObject {
  external JSPromise<_LiteRtLmStreamReadResult> read();

  external JSPromise<JSAny?>? cancel();

  external void releaseLock();
}

@JS()
extension type _LiteRtLmStreamReadResult._(JSObject _) implements JSObject {
  external bool get done;

  external JSAny? get value;
}

/// Throws [LlamaUnsupportedException] for what a LiteRT-LM Web load rejects
/// from [params] alone, before it fetches the model: an NPU, MTP on CPU, and the
/// unqualified `@litert-lm/core@0.21.0` embedding engine.
/// [preferredBackend] is the backend's deprecated preferred backend.
void liteRtLmWebCheckLoad(ModelParams params, {String? preferredBackend}) {
  if (params.liteRtLmEmbeddingEngine) {
    final device =
        liteRtLmWebBackendName(params, preferredBackend: preferredBackend) ==
            'cpu'
        ? 'Web CPU'
        : 'WebGPU';
    throw LlamaUnsupportedException(
      'LiteRT-LM $device embeddings are unavailable in @litert-lm/core@0.21.0: '
      'Web EmbeddingGemma-2 is unqualified (0.20.0 missed native CPU parity: '
      'cosine >= 0.9998 and relative L2 < 2%). A qualified runtime is required.',
    );
  }
  if (params is LiteRtLmModelParams &&
      (params.enableVision || params.enableAudio)) {
    final modality = params.enableAudio ? 'audio' : 'vision';
    if (liteRtLmWebBackendName(params, preferredBackend: preferredBackend) ==
        'cpu') {
      throw LlamaUnsupportedException(
        'LiteRT-LM $modality is unavailable on Web CPU. Use WebGPU.',
      );
    }
    if (params.loadMtp) {
      throw LlamaUnsupportedException(
        'LiteRT-LM Web $modality cannot be combined with loadMtp.',
      );
    }
  }
  if (params.loadMtp &&
      liteRtLmWebBackendName(params, preferredBackend: preferredBackend) ==
          'cpu') {
    throw LlamaUnsupportedException(
      'LiteRT-LM MTP (loadMtp) is unqualified on Web CPU. Use WebGPU with a '
      'bundle containing an MTP drafter, or load without loadMtp.',
    );
  }
  _liteRtLmWebDeviceBackendName(params, preferredBackend);
}

LlamaUnsupportedException _liteRtLmWebNpuPreferenceUnsupported() =>
    LlamaUnsupportedException(
      'LiteRtLmBackendPreference.npu is not available for LiteRT-LM on the '
      'Web, which runs on the CPU or WebGPU; only LiteRT-LM on Android has '
      'an NPU backend. Use ModelParams.device auto, cpu or gpu.',
    );

/// The LiteRT-LM Web backend, `cpu` or `gpu`, that [params] selects on a
/// backend with the deprecated [preferredBackend].
String liteRtLmWebBackendName(ModelParams params, {String? preferredBackend}) {
  final device = _liteRtLmWebDeviceBackendName(params, preferredBackend);
  if (device != null) {
    return device;
  }
  final explicit = preferredBackend ?? params.liteRtLmBackend.nativeName;
  if (explicit != null) {
    if (explicit == 'npu') {
      throw _liteRtLmWebNpuPreferenceUnsupported();
    }
    return explicit;
  }
  if (resolveGpuLayerCount(params.gpuLayers) == 0) {
    return 'cpu';
  }
  return _liteRtLmWebBackendForGpuPreference(params.preferredBackend);
}

/// The LiteRT-LM Web backend an explicit [ModelParams.device] of [params]
/// requires, or null for [ComputeDevice.auto]; throws for an NPU, or a
/// device combined with the deprecated [preferredBackend].
String? _liteRtLmWebDeviceBackendName(
  ModelParams params,
  String? preferredBackend,
) {
  final device = params.device;
  if (device == ComputeDevice.auto) {
    return null;
  }
  if (preferredBackend != null) {
    throw LlamaUnsupportedException(
      'ModelParams.device ${device.name} cannot be combined with the '
      'deprecated LiteRtLmBackend(preferredBackend: $preferredBackend). '
      'Set only ModelParams.device.',
    );
  }
  return switch (device) {
    ComputeDevice.cpu => 'cpu',
    ComputeDevice.gpu => 'gpu',
    ComputeDevice.npu => throw LlamaUnsupportedException(
      'ComputeDevice.npu is not available for LiteRT-LM on the Web, which '
      'runs on the CPU or WebGPU; only LiteRT-LM on Android has an NPU '
      'backend. Use ComputeDevice.auto, cpu or gpu.',
    ),
    ComputeDevice.auto => null,
  };
}

/// The LiteRT-LM Web backend a [ModelParams.preferredBackend] selects.
String _liteRtLmWebBackendForGpuPreference(GpuBackend backend) {
  return switch (backend) {
    GpuBackend.cpu || GpuBackend.blas => 'cpu',
    GpuBackend.auto ||
    GpuBackend.vulkan ||
    GpuBackend.metal ||
    GpuBackend.cuda ||
    GpuBackend.opencl ||
    GpuBackend.hip => 'gpu',
    GpuBackend.rpc => throw LlamaUnsupportedException(
      rpcBackendNativeOnlyMessage,
    ),
  };
}

/// The percent-decoded last path segment of [url], or null when it is empty
/// or not valid UTF-8 once decoded, contains URL delimiters, or repeats a
/// userinfo credential of [url].
String? _modelUrlName(String url) {
  final String? name;
  try {
    name = Uri.tryParse(url)?.pathSegments.lastOrNull;
  } on FormatException {
    return null;
  }
  if (name == null || name.isEmpty || RegExp(r'[/\\?#@;&=]').hasMatch(name)) {
    return null;
  }
  return _urlCredentials(url).any(name.contains) ? null : name;
}

/// The userinfo and password of [url] as the browser parses it, as written
/// and percent-decoded. A protocol-relative [url] is read with an `https:`
/// scheme.
Set<String> _urlCredentials(String url) {
  final parsed = _parsedUrl(url.startsWith('//') ? 'https:$url' : url);
  if (parsed == null) return const <String>{};
  final password = parsed.password;
  return <String>{
    for (final secret in <String>[
      password.isEmpty ? parsed.username : '${parsed.username}:$password',
      password,
    ])
      if (secret.isNotEmpty) ...<String>{
        secret,
        ?_percentDecodedOrNull(secret),
      },
  };
}

// `URL.parse` is missing from Safari before 18.
URL? _parsedUrl(String url) {
  try {
    return URL(url);
  } catch (_) {
    return null;
  }
}

String? _percentDecodedOrNull(String text) {
  try {
    return Uri.decodeComponent(text);
  } on ArgumentError {
    return null;
  } on FormatException {
    return null;
  }
}

/// [url] without userinfo, query or fragment.
///
/// An absolute [url] is shown as the browser parses it, which also strips the
/// userinfo of forms such as `https:user:pass@host/m` that have no `//`
/// before the authority, and without its host and path when they repeat a
/// userinfo credential. An opaque URL such as `blob:` or `data:` shows only
/// its scheme, since its path can hold a whole URL. A relative [url] is shown
/// as given, not resolved against the page.
String _modelUrlDisplay(String url) {
  final parsed = _parsedUrl(url);
  if (parsed == null) return sourceUrlDisplay(url);
  final protocol = parsed.protocol;
  if (!parsed.href.startsWith('$protocol//')) return protocol;
  final credentials = _urlCredentials(url);
  parsed
    ..username = ''
    ..password = ''
    ..search = ''
    ..hash = '';
  final display = parsed.href;
  return credentials.any(display.contains) ? '$protocol//' : display;
}
