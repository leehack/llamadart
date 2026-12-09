import 'dart:convert';
import 'dart:io';

import 'package:llamadart/llamadart.dart';
import 'package:llamadart_validation/llamadart_validation.dart';
import 'package:test/test.dart';

class _ParamsCapturingEngine implements LlamaEngine {
  ModelParams? params;

  @override
  bool get isReady => true;

  @override
  Future<void> setModel(
    LlamaModel model, {
    ModelParams params = const ModelParams(),
    ModelLoadOptions download = ModelLoadOptions.defaults,
    ModelDownloadProgressCallback? onProgress,
  }) async {
    this.params = params;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Monitor implements NpuExecutionMonitor {
  @override
  String get dispatchDirectory => '/data/app/native-libs';

  @override
  Map<String, dynamic> get identity => const {};

  @override
  List<int> snapshot() => const [1, 0, 0, 0, 0, 0, 0];
}

void main() {
  test(
    'the NPU host hands its dispatch directory to the public load',
    () async {
      final profile = ValidationProfile.fromJson(
        jsonDecode(
              File(
                'assets/profiles/npu-qualcomm-sm8650.json',
              ).readAsStringSync(),
            )
            as Map<String, dynamic>,
      );
      final engine = _ParamsCapturingEngine();
      final adapter = PublicValidationEngine(
        engineFactory: () => engine,
        npu: _Monitor(),
      );

      await adapter.load('model.litertlm', profile);

      final params = engine.params;
      expect(params, isA<LiteRtLmModelParams>());
      expect(
        (params! as LiteRtLmModelParams).dispatchLibDir,
        '/data/app/native-libs',
      );
    },
  );

  test(
    'placement generation uses the current context report without probing',
    () async {
      final profile = ValidationProfile.fromJson(
        jsonDecode(
              File('assets/profiles/npu-tensor-g6.json').readAsStringSync(),
            )
            as Map<String, dynamic>,
      );
      final engine = _PlacementEngine();
      engine.resolvedSettings = const LiteRtLmNpuResolvedSettings.unavailable();
      final adapter = PublicValidationEngine(
        engineFactory: () => engine,
        npu: _PlacementHost(),
      );

      await adapter.load('model.litertlm', profile);
      expect(
        (engine.params! as LiteRtLmModelParams).dispatchLibDir,
        '/data/app/native-libs',
      );

      final generation = await adapter.generate('hello', profile, raw: true);
      expect(generation.containsKey('npu_execution'), isFalse);
      expect(generation['npu_placement'], containsPair('turn', 'participated'));
      expect(generation['npu_placement'], containsPair('verified', true));
      expect(generation['npu_placement'], containsPair('turn_id', 1));
      expect(
        generation['npu_resolved_settings'],
        containsPair('available', false),
      );

      engine.resolvedSettings = null;
      engine.reuseReport = true;
      final stale = await adapter.generate('hello', profile, raw: true);
      expect(stale.containsKey('npu_resolved_settings'), isFalse);
      expect(stale['npu_placement'], containsPair('previous_turn_id', 1));
      expect(stale['npu_placement'], containsPair('consistent', false));

      engine.reuseReport = false;
      engine.omitTurnId = true;
      final noId = await adapter.generate('hello', profile, raw: true);
      expect(noId['npu_placement'], containsPair('turn', 'participated'));
      expect(noId['npu_placement'], containsPair('consistent', false));

      engine.omitTurnId = false;
      final cancelled = await adapter.generate(
        'hello',
        profile,
        raw: true,
        cancelOnListen: true,
      );
      expect(cancelled['npu_placement'], containsPair('turn', 'none'));
      expect(cancelled['npu_placement'], containsPair('turn_id', null));
      expect(cancelled['npu_placement'], containsPair('verified', false));
      expect(cancelled['npu_placement'], containsPair('consistent', true));

      final control = await adapter.generate('hello', profile, raw: true);
      expect(control['npu_placement'], containsPair('turn_id', 2));
      expect(control['npu_placement'], containsPair('previous_turn_id', 1));
      expect(control['npu_placement'], containsPair('verified', true));

      await adapter.load('reloaded.litertlm', profile);
      final afterReload = await adapter.generate('hello', profile, raw: true);
      expect(
        afterReload['npu_placement'],
        containsPair('previous_turn_id', null),
      );
      expect(afterReload['npu_placement'], containsPair('turn_id', 1));
      expect(afterReload['npu_placement'], containsPair('verified', true));
    },
  );

  test('an empty chat stop chunk does not require a native NPU send', () async {
    final profile = ValidationProfile.fromJson(
      jsonDecode(File('assets/profiles/npu-tensor-g6.json').readAsStringSync())
          as Map<String, dynamic>,
    );
    final engine = _PlacementEngine();
    final adapter = PublicValidationEngine(
      engineFactory: () => engine,
      npu: _PlacementHost(),
    );
    await adapter.load('model.litertlm', profile);

    final cancelled = await adapter.generate(
      'hello',
      profile,
      cancelOnListen: true,
    );
    expect(cancelled['chunks'], 1);
    expect(cancelled['content'], '');
    expect(cancelled['finish_reasons'], ['stop']);
    expect(cancelled['npu_placement'], containsPair('turn', 'none'));
    expect(cancelled['npu_placement'], containsPair('turn_id', null));
    expect(cancelled['npu_placement'], containsPair('verified', false));
    expect(cancelled['npu_placement'], containsPair('consistent', true));

    engine.cancelledChatContent = 'generated';
    final withOutput = await adapter.generate(
      'hello',
      profile,
      cancelOnListen: true,
    );
    expect(withOutput['chunks'], 1);
    expect(withOutput['content'], 'generated');
    expect(withOutput['npu_placement'], containsPair('consistent', false));
  });
}

class _PlacementHost extends _Monitor {
  @override
  List<int> snapshot() =>
      throw StateError('Placement generation opened the probe');
}

class _PlacementEngine extends _ParamsCapturingEngine {
  LiteRtLmNpuResolvedSettings? resolvedSettings;
  String cancelledChatContent = '';
  bool reuseReport = false;
  bool omitTurnId = false;
  bool _cancelled = false;
  int _lastId = 0;
  LiteRtLmNpuTurnPlacement _turn = LiteRtLmNpuTurnPlacement.none;
  int? _id;

  @override
  Future<void> setModel(
    LlamaModel model, {
    ModelParams params = const ModelParams(),
    ModelLoadOptions download = ModelLoadOptions.defaults,
    ModelDownloadProgressCallback? onProgress,
  }) async {
    await super.setModel(
      model,
      params: params,
      download: download,
      onProgress: onProgress,
    );
    _lastId = 0;
    _turn = LiteRtLmNpuTurnPlacement.none;
    _id = null;
  }

  @override
  void cancelGeneration() => _cancelled = true;

  @override
  Stream<LlamaCompletionChunk> create(
    List<LlamaChatMessage> messages, {
    GenerationParams? params,
    List<ToolDefinition>? tools,
    ToolChoice? toolChoice,
    bool parallelToolCalls = false,
    bool enableThinking = true,
    Map<String, dynamic>? responseFormat,
    String? sourceLangCode,
    String? targetLangCode,
    Map<String, dynamic>? chatTemplateKwargs,
    DateTime? templateNow,
  }) {
    _cancelled = false;
    return _cancelledChat();
  }

  Stream<LlamaCompletionChunk> _cancelledChat() async* {
    expect(_cancelled, isTrue);
    _turn = LiteRtLmNpuTurnPlacement.none;
    _id = null;
    yield LlamaCompletionChunk(
      id: 'test',
      object: 'chat.completion.chunk',
      created: 0,
      model: 'model',
      choices: [
        LlamaCompletionChunkChoice(
          index: 0,
          delta: LlamaCompletionChunkDelta(content: cancelledChatContent),
          finishReason: 'stop',
        ),
      ],
    );
  }

  @override
  Stream<String> generate(
    String prompt, {
    GenerationParams params = const GenerationParams(),
    List<LlamaContentPart>? parts,
  }) {
    _cancelled = false;
    return _generate();
  }

  Stream<String> _generate() async* {
    if (_cancelled) {
      _turn = LiteRtLmNpuTurnPlacement.none;
      _id = null;
      return;
    }
    yield 'hello';
    if (!reuseReport) {
      _turn = LiteRtLmNpuTurnPlacement.participated;
      _id = omitTurnId ? null : ++_lastId;
    }
  }

  @override
  Future<LlamaLoadReport?> getLoadReport() async => LlamaLoadReport(
    runtime: null,
    requestedDevice: ComputeDevice.npu,
    device: ComputeDevice.npu,
    backendName: 'LiteRT-LM',
    gpuLayers: 0,
    contextSize: 4096,
    threads: 4,
    threadsBatch: null,
    liteRtLmNpuPlacement: LiteRtLmNpuPlacementReport(
      compatibility: LiteRtLmNpuCompatibility.compatible,
      engine: LiteRtLmNpuEnginePlacement.admitted,
      turn: _turn,
      turnId: _id,
      resolvedSettings: resolvedSettings,
    ),
  );
}
