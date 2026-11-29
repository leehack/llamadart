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
  Future<List<StudioTurnEvent>> runTurn(
    _MetricsBackend backend, {
    StudioSettings settings = _settings,
    ToolDefinition? tool,
  }) async {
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
    await port.loadModel(
      assets: ResolvedModelAssets(
        descriptor: StudioModelDescriptor(
          id: 'test',
          name: 'Test',
          description: 'Scripted metrics model',
          category: StudioModelCategory.chat,
          filename: filename,
          sourceUri: file.path,
        ),
        primarySource: ModelSource.path(file.path),
      ),
      settings: settings,
      isWeb: false,
    );
    expect(port.engine.runtime, backend.runtime);
    return port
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
  }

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
