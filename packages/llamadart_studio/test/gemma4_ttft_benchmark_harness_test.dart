import 'package:flutter_test/flutter_test.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart_studio/llamadart_studio.dart';
import 'package:llamadart_studio_core/llamadart_studio_core.dart';

import '../integration_test/support/gemma4_ttft_harness.dart';
import 'studio_widget_test_helpers.dart';

void main() {
  test(
    'runs the four arms through Studio with per-trial prefix evidence',
    () async {
      final fake = _PrefixInference();
      final observer = Gemma4TtftObserver(
        fake,
        readPerf: () async => fake.perf,
      );
      expect(observer, isA<StudioChatPrefixPreparation>());
      final kv = InMemoryKeyValueStore();
      final deps = await StudioDependencies.fromPorts(
        keyValueStore: kv,
        conversationStore: KeyValueConversationStore(kv),
        storagePort: FakeStoragePort(),
        inferencePort: observer,
        speechPort: FakeSpeechPort(),
        imagePort: FakeImagePort(),
        playgroundPort: FakePlaygroundPort(),
        isMobile: true,
      );
      addTearDown(deps.dispose);

      final events = <Map<String, Object?>>[];
      final chats = <String>{};
      await runGemma4TtftBenchmark(
        deps: deps,
        inference: observer,
        model: const StudioModelDescriptor(
          id: 'gemma-4-e2b-it-q4-k-s',
          name: 'Gemma 4',
          description: 'Model-free fixture',
          category: StudioModelCategory.chat,
          filename: 'gemma-4-E2B-it-Q4_K_S.gguf',
          sourceUri: '/tmp/fake.gguf',
        ),
        record: events.add,
        send: (prompt, start) async {
          final chat = deps.chatController;
          expect(chats.add(chat.state.activeConversation!.id), isTrue);
          expect(chat.state.activeConversation!.activeBranch, isEmpty);
          start();
          final subscription = chat.activeStreamStore.stream.listen((state) {
            if (state.text.trim().isNotEmpty) observer.markRendered();
          });
          try {
            await chat.sendMessage(prompt);
          } finally {
            await subscription.cancel();
          }
        },
      );

      final turns = events.where((event) => event['type'] == 'turn').toList();
      expect(chats, hasLength(16));
      expect(fake.loads, 13);
      expect(turns.map((event) => event['arm']), [
        ...List.filled(3, 'default_off_skill_on_warm'),
        ...List.filled(3, 'default_off_skill_off_warm'),
        ...List.filled(6, 'cold_immediate'),
        ...List.filled(4, 'mtp_fallback_skill_on'),
      ]);
      expect(turns.map((event) => event['prewarm_tokens']), [
        245,
        245,
        245,
        37,
        37,
        37,
        null,
        null,
        null,
        null,
        null,
        null,
        null,
        245,
        245,
        245,
      ]);
      expect(
        turns.map(
          (event) => (event['perf_context'] as Map)['promptEvalTokens'],
        ),
        [18, 18, 18, 18, 18, 18, 263, 55, 263, 55, 263, 55, 263, 18, 18, 18],
      );
      for (final event in turns) {
        expect(event['send_to_stream_ms'], isA<num>());
        expect(event['send_to_first_text_ms'], isA<num>());
        expect(event['send_to_first_render_ms'], isA<num>());
        expect(event['send_to_complete_ms'], isA<num>());
        expect(event['turn_metrics'], containsPair('generatedTokens', 8));
        expect(event['load_report'], containsPair('threads', 4));
        expect(event['effective_settings'], containsPair('context', 8192));
      }
      for (final event in turns.skip(12)) {
        expect(event['prefill_dispatches_during_send'], 0);
        expect(event['speculative_fallback_active'], isTrue);
        expect(event['active_skill_ids'], ['builtin:dart-flutter-engineer']);
      }
    },
  );
}

class _PrefixInference extends FakeInferencePort
    implements StudioChatPrefixPreparation {
  final _state = StateStore(const StudioRuntimeSnapshot());
  int loads = 0;
  BackendPerfContextData? perf;
  bool _warm = false;
  bool _fallback = false;

  @override
  ReadOnlyStore<StudioRuntimeSnapshot> get runtimeStore => _state;

  @override
  bool get supportsChatPrefixPreparation => _state.state.isReady;

  @override
  bool get speculativeFallbackActive => _fallback;

  @override
  void prepareChatPrefix(String? systemPrompt, {bool enableThinking = false}) {
    if (systemPrompt == null) return;
    _warm = true;
    perf = _perf(_usesSkill(systemPrompt) ? 245 : 37);
  }

  bool _usesSkill(String prompt) => prompt.contains('dart-flutter-engineer');

  @override
  Future<void> loadModel({
    required ResolvedModelAssets assets,
    required StudioSettings settings,
    required bool isWeb,
    int? autoTunedFromContextSize,
  }) => loadCustomSource(
    descriptor: assets.descriptor,
    settings: settings,
    isWeb: isWeb,
  );

  @override
  Future<void> loadCustomSource({
    required StudioModelDescriptor descriptor,
    required StudioSettings settings,
    required bool isWeb,
  }) async {
    loads++;
    _warm = false;
    _fallback = false;
    perf = null;
    _state.set(const StudioRuntimeSnapshot(phase: StudioEnginePhase.loading));
    await Future<void>.delayed(Duration.zero);
    _state.set(
      StudioRuntimeSnapshot(
        phase: StudioEnginePhase.ready,
        activeDescriptor: descriptor,
        loadedEngineSignature: settings.engineLoadSignature(isWeb: false),
        loadReport: const LlamaLoadReport(
          runtime: LlamaRuntime.llamaCpp,
          requestedDevice: ComputeDevice.cpu,
          device: ComputeDevice.cpu,
          backendName: 'CPU',
          threads: 4,
          threadsBatch: 4,
          gpuLayers: 0,
          contextSize: 8192,
        ),
      ),
    );
  }

  @override
  Stream<StudioTurnEvent> streamTurn(StudioTurnRequest request) async* {
    final mtp = request.settings.speculativeMode == StudioSpeculativeMode.mtp;
    final cached = _warm;
    _warm = false;
    if (mtp) {
      _fallback = true;
      yield const StudioSpeculativeFallbackEvent(StudioSpeculativeMode.mtp);
    }
    expect(request.history.last.text, gemma4TtftPrompt);
    const text = 'The lighthouse stood firm.';
    yield const StudioTextDeltaEvent(text);
    perf = _perf(
      cached ? 18 : (_usesSkill(request.extraSystemContext) ? 263 : 55),
      decoded: 8,
    );
    _state.set(_state.state.copyWith(perfContext: perf));
    yield const StudioTurnCompletedEvent(
      StudioTurnResult(
        text: text,
        metrics: StudioTurnMetrics(
          generatedTokens: 8,
          elapsedMs: 20,
          decodeElapsedMs: 16,
          firstTokenLatencyMs: 4,
        ),
      ),
    );
  }

  BackendPerfContextData _perf(int tokens, {int decoded = 0}) =>
      BackendPerfContextData(
        loadMs: 0,
        promptEvalMs: 3,
        evalMs: decoded.toDouble(),
        sampleMs: 0,
        promptEvalTokens: tokens,
        evalTokens: decoded,
        sampleCount: decoded,
        reusedGraphs: 0,
      );

  @override
  Future<void> dispose() async {
    await _state.dispose();
    await super.dispose();
  }
}
