import 'dart:convert';
import 'dart:io';

import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/backend.dart';
import 'package:llamadart_studio_core/llamadart_studio_core.dart';
import 'package:test/test.dart';

import 'studio_test_fakes.dart';

const _settings = StudioSettings(thinkingEnabled: false, toolsEnabled: true);
const _answer = ['The first batch. ', 'The second batch.'];

void main() {
  Future<(DirectLlamaInferencePort, ResolvedModelAssets)> createPort(
    _MetricsBackend backend,
  ) async {
    final directory = await Directory.systemTemp.createTemp('studio_metrics_');
    addTearDown(() => directory.delete(recursive: true));
    final filename = backend.runtime == LlamaRuntime.liteRtLm
        ? 'model.litertlm'
        : 'model.gguf';
    final file = await File(
      '${directory.path}/$filename',
    ).writeAsString('GGUF');
    final port = DirectLlamaInferencePort(backend: backend);
    addTearDown(port.dispose);
    final assets = ResolvedModelAssets(
      descriptor: StudioModelDescriptor(
        id: 'test',
        name: 'Test',
        description: 'Scripted metrics model',
        category: StudioModelCategory.chat,
        filename: filename,
        sourceUri: file.path,
      ),
      primarySource: ModelSource.path(file.path),
    );
    return (port, assets);
  }

  Future<List<StudioTurnEvent>> runTurn(
    _MetricsBackend backend, {
    StudioSettings settings = _settings,
    ToolDefinition? tool,
    void Function(StudioRuntimeSnapshot)? onLoaded,
    void Function(StudioRuntimeSnapshot)? onCompleted,
    void Function(DirectLlamaInferencePort)? beforeTurn,
  }) async {
    final (port, assets) = await createPort(backend);
    await port.loadModel(assets: assets, settings: settings, isWeb: false);
    beforeTurn?.call(port);
    expect(port.engine.runtime, backend.runtime);
    onLoaded?.call(port.runtimeStore.state);
    final events = await port
        .streamTurn(
          StudioTurnRequest(
            history: [
              StudioMessage(
                id: 'user',
                role: StudioRole.user,
                text: 'Respond to the user.',
                createdAt: DateTime.utc(2026),
              ),
            ],
            settings: settings,
            includeBuiltInTools: false,
            extraTools: [?tool],
          ),
        )
        .toList();
    onCompleted?.call(port.runtimeStore.state);
    return events;
  }

  test('clears the previous report at the start of a failing reload', () async {
    final backend = _LoadReportingBackend();
    final (port, assets) = await createPort(backend);
    await port.loadModel(assets: assets, settings: _settings, isWeb: false);
    expect(port.runtimeStore.state.loadReport, isNotNull);
    final loading = port.runtimeStore.stream.firstWhere(
      (snapshot) => snapshot.phase == StudioEnginePhase.loading,
    );
    backend.failLoad = true;
    await expectLater(
      port.loadModel(assets: assets, settings: _settings, isWeb: false),
      throwsA(isA<LlamaException>()),
    );
    expect((await loading).loadReport, isNull);
    expect(port.runtimeStore.state.phase, StudioEnginePhase.error);
    expect(port.runtimeStore.state.loadReport, isNull);
  });

  test(
    'unload clears the report and Auto-Tune if the engine is already unloaded',
    () async {
      final (port, assets) = await createPort(_LoadReportingBackend());
      await port.loadModel(
        assets: assets,
        settings: _settings,
        isWeb: false,
        autoTunedFromContextSize: 8192,
      );
      await port.engine.unloadModel();
      expect(port.isEngineReady, isFalse);
      expect(port.runtimeStore.state.loadReport, isNotNull);
      expect(port.runtimeStore.state.autoTunedFromContextSize, 8192);

      await port.unloadModel();

      expect(port.runtimeStore.state.phase, StudioEnginePhase.unloaded);
      expect(port.runtimeStore.state.loadReport, isNull);
      expect(port.runtimeStore.state.autoTunedFromContextSize, isNull);
    },
  );

  test(
    'post-turn probe cannot publish a report to a non-ready snapshot',
    () async {
      final backend = _LoadReportingBackend();
      await runTurn(
        backend,
        beforeTurn: (port) {
          backend.onPostTurnProbe = () {
            // Studio lifecycle operations drain the turn before publishing a
            // new phase. Inject the interleaving at the report-probe boundary.
            final store =
                port.runtimeStore as StateStore<StudioRuntimeSnapshot>;
            store.set(
              const StudioRuntimeSnapshot(phase: StudioEnginePhase.unloaded),
            );
          };
        },
        onCompleted: (snapshot) {
          expect(snapshot.isReady, isFalse);
          expect(snapshot.loadReport, isNull);
        },
      );
      expect(backend.probes, 2);
    },
  );

  test(
    'refreshes the provisional load report when the first turn settles',
    () async {
      await runTurn(
        _LoadReportingBackend(),
        onLoaded: (snapshot) {
          expect(snapshot.loadReport?.isProvisional, isTrue);
          expect(snapshot.loadReport?.device, ComputeDevice.gpu);
        },
        onCompleted: (snapshot) {
          expect(snapshot.loadReport?.isProvisional, isFalse);
          expect(snapshot.loadReport?.device, ComputeDevice.cpu);
          expect(
            snapshot.loadReport?.adjustments.single.kind,
            LlamaLoadAdjustmentKind.gpuEngineFallback,
          );
        },
      );
    },
  );

  test(
    'a failed load-report probe leaves load and generation usable',
    () async {
      final backend = _LoadReportingBackend(failProbe: true);
      final events = await runTurn(
        backend,
        onLoaded: (snapshot) {
          expect(snapshot.isReady, isTrue);
          expect(snapshot.loadReport, isNull);
        },
        onCompleted: (snapshot) => expect(snapshot.loadReport, isNull),
      );
      expect(events.whereType<StudioTurnCompletedEvent>(), hasLength(1));
      expect(backend.probes, 2);
    },
  );

  test(
    'LiteRT-LM uses evaluated tokens and decode time without usage',
    () async {
      final events = await runTurn(_MetricsBackend());
      expect(events.whereType<StudioTextDeltaEvent>(), hasLength(2));
      final metrics = _metrics(events);
      expect(metrics.generatedTokens, 24);
      expect(metrics.decodeElapsedMs, 800);
      expect(metrics.tokensPerSecond, 30);
    },
  );

  test(
    'reported generation usage takes precedence over LiteRT-LM perf',
    () async {
      final events = await runTurn(
        _MetricsBackend(
          usage: const LlamaGenerationUsage(
            promptTokens: 9,
            completionTokens: 7,
          ),
        ),
      );
      final metrics = _metrics(events);
      expect(metrics.promptTokens, 9);
      expect(metrics.generatedTokens, 7);
      expect(metrics.decodeElapsedMs, inInclusiveRange(1, metrics.elapsedMs));
    },
  );

  test('llama.cpp keeps chunk counts and wall-clock decode time', () async {
    final events = await runTurn(
      _MetricsBackend(runtime: LlamaRuntime.llamaCpp),
    );
    _expectChunkMetrics(events, 2);
  });

  for (final evalMs in <double?>[null, 0]) {
    test(
      'LiteRT-LM keeps chunk metrics with ${evalMs == null ? 'missing' : 'zero'} decode time',
      () async {
        final events = await runTurn(_MetricsBackend(evalMs: evalMs));
        _expectChunkMetrics(events, 2);
      },
    );
  }

  test('LiteRT-LM keeps chunk metrics across tool rounds', () async {
    final backend = _MetricsBackend(
      outputs: [
        ['Inspecting files. ', '<|tool_call>call:read{}<tool_call|>'],
        _answer,
      ],
    );
    final events = await runTurn(
      backend,
      tool: ToolDefinition(
        name: 'read',
        description: 'Reads a fixture',
        parameters: const [],
        handler: (_) async => 'fixture',
      ),
    );
    expect(backend.runs, 2);
    expect(events.whereType<StudioToolInvocationEvent>(), hasLength(2));
    _expectChunkMetrics(events, 4);
  });

  test('LiteRT-LM keeps chunk metrics across reasoning recovery', () async {
    final backend = _MetricsBackend(
      outputs: [
        ['<|channel>thought\nConsidering the answer.<channel|>'],
        _answer,
      ],
    );
    final events = await runTurn(
      backend,
      settings: _settings.copyWith(thinkingEnabled: true),
    );
    expect(backend.runs, 2);
    expect(events.whereType<StudioThinkingDeltaEvent>(), hasLength(1));
    _expectChunkMetrics(events, 3);
  });
}

class _LoadReportingBackend extends _MetricsBackend
    implements BackendLoadReporting {
  _LoadReportingBackend({this.failProbe = false}) : super(evalMs: null);

  final bool failProbe;
  int probes = 0;
  bool failLoad = false;
  void Function()? onPostTurnProbe;

  @override
  Future<int> modelLoad(String path, ModelParams params) {
    if (failLoad) throw StateError('Scripted model load failure');
    return super.modelLoad(path, params);
  }

  @override
  Future<LlamaLoadReport?> getLoadReport(int contextHandle) async {
    probes++;
    if (failProbe) throw StateError('Load-report probe unavailable');
    final provisional = runs == 0;
    if (!provisional) onPostTurnProbe?.call();
    return LlamaLoadReport(
      runtime: runtime,
      requestedDevice: ComputeDevice.auto,
      device: provisional ? ComputeDevice.gpu : ComputeDevice.cpu,
      backendName: provisional ? 'GPU' : 'CPU',
      gpuLayers: provisional ? ModelParams.maxGpuLayers : 0,
      contextSize: 4096,
      threads: provisional ? null : 4,
      threadsBatch: null,
      isProvisional: provisional,
      adjustments: [
        if (!provisional)
          const LlamaLoadAdjustment(
            kind: LlamaLoadAdjustmentKind.gpuEngineFallback,
            message: 'GPU initialization failed. The CPU retry succeeded.',
          ),
      ],
    );
  }
}

StudioTurnMetrics _metrics(List<StudioTurnEvent> events) =>
    events.whereType<StudioTurnCompletedEvent>().single.result.metrics;

void _expectChunkMetrics(List<StudioTurnEvent> events, int expectedCount) {
  final metrics = _metrics(events);
  expect(metrics.generatedTokens, expectedCount);
  expect(metrics.decodeElapsedMs, inInclusiveRange(1, metrics.elapsedMs));
}

class _MetricsBackend extends FakeSpeculativeFallbackBackend
    implements
        BackendRuntimeIdentity,
        BackendPerformanceDiagnostics,
        BackendGenerationUsageReporting {
  _MetricsBackend({
    this.runtime = LlamaRuntime.liteRtLm,
    this.usage,
    this.outputs = const [_answer],
    this.evalMs = 800,
  });

  @override
  final LlamaRuntime runtime;
  final LlamaGenerationUsage? usage;
  final List<List<String>> outputs;
  final double? evalMs;
  int runs = 0;

  @override
  Future<Map<String, String>> modelMetadata(int modelHandle) async => {
    'general.architecture': 'gemma4',
    'tokenizer.chat_template':
        '<|turn>user\n{{ messages[0]["content"] }}<turn|>{% if add_generation_prompt %}<|turn>model\n{% endif %}',
  };

  @override
  Stream<List<int>> generate(
    int contextHandle,
    String prompt,
    GenerationParams params, {
    List<LlamaContentPart>? parts,
  }) async* {
    for (final batch in outputs[runs++]) {
      yield utf8.encode(batch);
    }
  }

  @override
  Future<BackendPerfContextData?> getPerformanceContext(
    int contextHandle,
  ) async {
    final duration = evalMs;
    if (runs == 0 || duration == null) return null;
    return BackendPerfContextData(
      loadMs: 0,
      promptEvalMs: 100,
      evalMs: duration,
      sampleMs: 0,
      promptEvalTokens: 11,
      evalTokens: 24,
      sampleCount: 24,
      reusedGraphs: 0,
    );
  }

  @override
  LlamaGenerationUsage? generationUsageOf(Stream<List<int>> generation) =>
      usage;
}
