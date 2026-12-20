import 'dart:async';

import 'package:llamadart/llamadart.dart';
import 'package:llamadart_studio/llamadart_studio.dart';
import 'package:llamadart_studio_core/llamadart_studio_core.dart';

import 'chat_diagnostics.dart' show chatProfileSettings;

const gemma4TtftPrompt = 'Write 100 words about a lighthouse in a storm.';
const _skillId = 'builtin:dart-flutter-engineer';

class _SendTiming {
  final clock = Stopwatch()..start();
  double? streamMs;
  double? textMs;
  double? renderMs;
  double? completeMs;
  StudioTurnRequest? request;
  StudioTurnResult? result;
  int prefillDispatches = 0;

  double get elapsedMs => clock.elapsedMicroseconds / 1000;
}

typedef _Prewarm = ({int tokens, double ms, double promptEvalMs});

/// Observes Studio's optional prefill dispatch and the actual Chat stream.
class Gemma4TtftObserver implements StudioChatPrefixPreparation {
  Gemma4TtftObserver(this.delegate, {required this.readPerf});

  final StudioChatPrefixPreparation delegate;
  final Future<BackendPerfContextData?> Function() readPerf;
  int _prefixDispatches = 0;
  Stopwatch? _prefixClock;
  _SendTiming? _send;

  @override
  bool get supportsChatPrefixPreparation =>
      delegate.supportsChatPrefixPreparation;

  @override
  bool get speculativeFallbackActive => delegate.speculativeFallbackActive;

  @override
  void prepareChatPrefix(String? systemPrompt, {bool enableThinking = false}) {
    if (systemPrompt != null) {
      _prefixDispatches++;
      _prefixClock = Stopwatch()..start();
      if (_send case final send?) send.prefillDispatches++;
    }
    delegate.prepareChatPrefix(systemPrompt, enableThinking: enableThinking);
  }

  Future<_Prewarm?> _waitForPrewarm({
    required int afterDispatch,
    required int minTokens,
    required Duration timeout,
  }) async {
    final deadline = Stopwatch()..start();
    final priorTurn = runtimeStore.state.perfContext;
    while (deadline.elapsed < timeout) {
      if (_prefixDispatches > afterDispatch) {
        final dispatch = _prefixDispatches;
        final perf = await readPerf().timeout(timeout - deadline.elapsed);
        // llama.cpp floors its decode-token counter. A prefix-only request has
        // no decode work. A preceding turn can already exceed minTokens.
        if (perf != null &&
            dispatch == _prefixDispatches &&
            perf.promptEvalTokens >= minTokens &&
            perf.evalTokens <= 1 &&
            perf.promptEvalMs > 0 &&
            (priorTurn == null ||
                perf.promptEvalTokens != priorTurn.promptEvalTokens ||
                perf.promptEvalMs != priorTurn.promptEvalMs ||
                perf.evalTokens != priorTurn.evalTokens)) {
          return (
            tokens: perf.promptEvalTokens,
            ms: _prefixClock!.elapsedMicroseconds / 1000,
            promptEvalMs: perf.promptEvalMs,
          );
        }
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    return null;
  }

  void _startSend() {
    if (_send != null) throw StateError('Send is already being measured');
    _send = _SendTiming();
  }

  void markRendered() {
    final send = _send;
    if (send != null && send.textMs != null) send.renderMs ??= send.elapsedMs;
  }

  @override
  Stream<StudioTurnEvent> streamTurn(StudioTurnRequest request) {
    final source = delegate.streamTurn(request);
    return Stream<StudioTurnEvent>.eventTransformed(source, (sink) {
      final send = _send;
      if (send == null) return sink;
      send.streamMs = send.elapsedMs;
      send.request = request;
      return _TurnSink(sink, send);
    });
  }

  @override
  ReadOnlyStore<StudioRuntimeSnapshot> get runtimeStore =>
      delegate.runtimeStore;

  @override
  Future<void> refreshHardwareDiagnostics() =>
      delegate.refreshHardwareDiagnostics();

  @override
  Future<void> loadModel({
    required ResolvedModelAssets assets,
    required StudioSettings settings,
    required bool isWeb,
    int? autoTunedFromContextSize,
  }) => delegate.loadModel(
    assets: assets,
    settings: settings,
    isWeb: isWeb,
    autoTunedFromContextSize: autoTunedFromContextSize,
  );

  @override
  Future<void> loadCustomSource({
    required StudioModelDescriptor descriptor,
    required StudioSettings settings,
    required bool isWeb,
  }) => delegate.loadCustomSource(
    descriptor: descriptor,
    settings: settings,
    isWeb: isWeb,
  );

  @override
  Future<void> unloadModel() => delegate.unloadModel();

  @override
  void cancelGeneration() => delegate.cancelGeneration();

  @override
  Future<void> dispose() => delegate.dispose();
}

class _TurnSink implements EventSink<StudioTurnEvent> {
  _TurnSink(this._sink, this._send);
  final EventSink<StudioTurnEvent> _sink;
  final _SendTiming _send;

  @override
  void add(StudioTurnEvent event) {
    if (event is StudioTextDeltaEvent && event.delta.trim().isNotEmpty) {
      _send.textMs ??= _send.elapsedMs;
    }
    if (event is StudioTurnCompletedEvent) {
      _send.completeMs = _send.elapsedMs;
      _send.result = event.result;
    }
    _sink.add(event);
  }

  @override
  void addError(Object error, [StackTrace? stackTrace]) =>
      _sink.addError(error, stackTrace);

  @override
  void close() => _sink.close();
}

Future<void> runGemma4TtftBenchmark({
  required StudioDependencies deps,
  required Gemma4TtftObserver inference,
  required StudioModelDescriptor model,
  required Future<void> Function(String prompt, void Function() start) send,
  required void Function(Map<String, Object?> event) record,
  Duration prewarmTimeout = const Duration(seconds: 30),
}) async {
  final chat = deps.chatController;

  Future<void> configure(
    bool skill,
    StudioSpeculativeMode speculativeMode,
  ) async {
    await deps.skillRegistry.setSkillEnabled(_skillId, skill);
    await deps.shellController.updateSettings(
      (settings) => settings.copyWith(
        computeDevice: ComputeDevice.cpu,
        preferredBackend: GpuBackend.cpu,
        gpuLayers: 0,
        autoTuneHardware: false,
        contextSize: 8192,
        requestedContextSize: 8192,
        numberOfThreads: 4,
        numberOfThreadsBatch: 4,
        maxTokens: 128,
        temperature: 0,
        thinkingEnabled: false,
        toolsEnabled: false,
        enableMcpInChat: false,
        includeWorkspaceContextInChat: false,
        speculativeMode: speculativeMode,
      ),
    );
  }

  Future<void> explicitLoad() => deps.modelHubController.activateChatModel(
    model,
    applyModelPreset: false,
    userInitiated: true,
  );

  Future<void> measure(
    String arm,
    int trial, {
    required _Prewarm? prewarm,
    bool checkFallback = false,
    bool coldFallback = false,
  }) async {
    final runtime = inference.runtimeStore.state;
    final report = runtime.loadReport;
    if (!runtime.isReady ||
        report == null ||
        report.runtime != LlamaRuntime.llamaCpp ||
        report.device != ComputeDevice.cpu ||
        report.gpuLayers != 0 ||
        report.threads != 4 ||
        report.threadsBatch != 4) {
      throw StateError(
        'Expected llama.cpp CPU with zero GPU layers and 4/4 threads',
      );
    }

    try {
      await send(gemma4TtftPrompt, inference._startSend);
      final timing = inference._send;
      final perf = inference.runtimeStore.state.perfContext;
      final metrics = timing?.result?.metrics;
      final last = chat.state.activeConversation?.activeBranch.lastOrNull;
      final settings = timing?.request?.settings;
      final fallbackNotice = last?.speculativeFallbackNotice;
      record({
        'type': 'turn',
        'arm': arm,
        'trial': trial,
        'send_to_stream_ms': timing?.streamMs,
        'send_to_first_text_ms': timing?.textMs,
        'send_to_first_render_ms': timing?.renderMs,
        'send_to_complete_ms': timing?.completeMs,
        'turn_metrics': metrics == null
            ? null
            : {...metrics.toJson(), 'tokensPerSecond': metrics.tokensPerSecond},
        'perf_context': perf == null
            ? null
            : {
                'promptEvalTokens': perf.promptEvalTokens,
                'promptEvalMs': perf.promptEvalMs,
                'evalTokens': perf.evalTokens,
                'evalMs': perf.evalMs,
              },
        'prewarm_ms': prewarm?.ms,
        'prewarm_tokens': prewarm?.tokens,
        'prewarm_prompt_eval_ms': prewarm?.promptEvalMs,
        'prefill_dispatches_during_send': timing?.prefillDispatches,
        'speculative_fallback_active': inference.speculativeFallbackActive,
        'speculative_fallback_notice': fallbackNotice,
        'active_skill_ids': [
          for (final skill in deps.skillRegistry.state.activeSkills) skill.id,
        ],
        'load_report': {
          'device': report.device.name,
          'backend': report.backendName,
          'threads': report.threads,
          'batch_threads': report.threadsBatch,
          'gpu_layers': report.gpuLayers,
          'context': report.contextSize,
          'adjustments': [
            for (final adjustment in report.adjustments)
              {'kind': adjustment.kind.name, 'message': adjustment.message},
          ],
        },
        'effective_settings': settings == null
            ? null
            : {
                ...chatProfileSettings(settings),
                'preferred_backend': settings.preferredBackend.name,
                'speculative_mode': settings.speculativeMode.name,
                'mcp_in_chat': settings.enableMcpInChat,
                'workspace_context_in_chat':
                    settings.includeWorkspaceContextInChat,
              },
      });
      if (last == null ||
          last.isError ||
          metrics == null ||
          perf == null ||
          timing?.streamMs == null ||
          timing?.textMs == null ||
          timing?.renderMs == null ||
          timing?.completeMs == null) {
        throw StateError(
          '$arm trial $trial did not complete with render and native metrics',
        );
      }
      if (checkFallback &&
          (timing!.prefillDispatches != 0 ||
              !inference.speculativeFallbackActive ||
              fallbackNotice == null ||
              (coldFallback && perf.promptEvalTokens != 263))) {
        throw StateError(
          '$arm trial $trial failed its MTP fallback or in-Send prefill check',
        );
      }
    } finally {
      inference._send = null;
    }
  }

  for (final skill in [true, false]) {
    final arm = skill
        ? 'default_off_skill_on_warm'
        : 'default_off_skill_off_warm';
    await configure(skill, StudioSpeculativeMode.off);
    for (var trial = 1; trial <= 3; trial++) {
      await chat.createConversation();
      final afterDispatch = inference._prefixDispatches;
      await explicitLoad();
      final prewarm = await inference._waitForPrewarm(
        afterDispatch: afterDispatch,
        minTokens: skill ? 240 : 30,
        timeout: prewarmTimeout,
      );
      if (prewarm == null) {
        throw StateError('$arm trial $trial did not confirm prewarm');
      }
      await measure(arm, trial, prewarm: prewarm);
    }
  }

  for (var trial = 1; trial <= 6; trial++) {
    await configure(trial.isOdd, StudioSpeculativeMode.off);
    await chat.createConversation();
    await inference.loadCustomSource(
      descriptor: model,
      settings: deps.shellController.currentSettings,
      isWeb: false,
    );
    await measure('cold_immediate', trial, prewarm: null);
  }

  const arm = 'mtp_fallback_skill_on';
  await configure(true, StudioSpeculativeMode.mtp);
  await chat.createConversation();
  await explicitLoad();
  await measure(arm, 1, prewarm: null, checkFallback: true, coldFallback: true);
  for (var trial = 2; trial <= 4; trial++) {
    var afterDispatch = inference._prefixDispatches;
    await chat.createConversation();
    var prewarm = await inference._waitForPrewarm(
      afterDispatch: afterDispatch,
      minTokens: 240,
      timeout: prewarmTimeout,
    );
    if (prewarm == null &&
        trial > 2 &&
        inference._prefixDispatches == afterDispatch) {
      record({
        'type': 'post_fallback_prewarm_not_dispatched',
        'arm': arm,
        'trial': trial,
      });
      await explicitLoad();
      await measure(
        arm,
        trial,
        prewarm: null,
        checkFallback: true,
        coldFallback: true,
      );
      afterDispatch = inference._prefixDispatches;
      await chat.createConversation();
      prewarm = await inference._waitForPrewarm(
        afterDispatch: afterDispatch,
        minTokens: 240,
        timeout: prewarmTimeout,
      );
    }
    if (prewarm == null) {
      throw StateError('$arm trial $trial did not confirm prewarm');
    }
    await measure(arm, trial, prewarm: prewarm, checkFallback: true);
  }
}
