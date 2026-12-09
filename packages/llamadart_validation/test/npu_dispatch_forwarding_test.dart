import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:llamadart/backend.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart_validation/llamadart_validation.dart';
import 'package:test/test.dart';

import '../../../test/unit/core/engine/engine_test.dart' as engine_fixture;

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
  for (final hasSnapshot in [true, false]) {
    test(
      'cancel and restart reads only scoped placement (snapshot: $hasSnapshot)',
      () async {
        final profile = ValidationProfile.fromJson(
          jsonDecode(
                File('assets/profiles/npu-tensor-g6.json').readAsStringSync(),
              )
              as Map<String, dynamic>,
        );
        final backend = _RestartBackend(hasSnapshot: hasSnapshot);
        final adapter = PublicValidationEngine(
          engineFactory: () => LlamaEngine(backend),
          npu: _PlacementHost(),
        );
        addTearDown(adapter.dispose);
        final directory = await Directory.systemTemp.createTemp('npu-restart-');
        addTearDown(() => directory.delete(recursive: true));
        final model = await File(
          '${directory.path}/model.litertlm',
        ).writeAsString('fixture');
        await adapter.load(model.path, profile);
        final reportReads = backend.reportReads;
        final pair = await adapter.generateOverlapping(
          'long',
          'short',
          profile,
          raw: false,
          firstMaxTokens: 32,
          cancelFirst: true,
        );
        expect(pair['first_ended_before_second_issued'], false);
        final first = pair['first'] as Map;
        final second = pair['second'] as Map;
        expect(first['cancel_requested'], true);
        expect(second['cancel_requested'], false);
        expect(backend.reportReads, reportReads);
        expect(backend.turnAtFirstEnd?.turn, LiteRtLmNpuTurnPlacement.pending);
        expect(backend.turnAtFirstEnd?.turnId, 2);
        if (hasSnapshot) {
          expect(
            first['npu_placement'],
            allOf(
              containsPair('turn_id', 1),
              containsPair('turn', 'aborted'),
              containsPair('consistent', true),
            ),
          );
          expect(
            second['npu_placement'],
            allOf(
              containsPair('turn_id', 2),
              containsPair('turn', 'participated'),
              containsPair('verified', true),
            ),
          );
          backend.live = null;
          final next = await adapter.generate('control', profile, raw: false);
          expect(next['npu_placement'], containsPair('previous_turn_id', 2));
          expect(next['npu_placement'], containsPair('turn_id', 3));
        } else {
          expect(first['npu_placement'], containsPair('turn_id', null));
          expect(second['npu_placement'], containsPair('turn_id', null));
        }
      },
    );
  }
}

class _RestartBackend extends engine_fixture.NativeChatMockBackend
    implements BackendLoadReporting, BackendLiteRtLmNpuPlacementReporting {
  _RestartBackend({required this.hasSnapshot});

  final bool hasSnapshot;
  final _snapshots = Expando<LiteRtLmNpuPlacementReport>();
  final _cancel = Completer<void>();
  final _firstSettled = Completer<void>();
  LiteRtLmNpuPlacementReport? live;
  LiteRtLmNpuPlacementReport? turnAtFirstEnd;
  int reportReads = 0;
  int _turnId = 0;

  @override
  void cancelGeneration() {
    if (!_cancel.isCompleted) _cancel.complete();
  }

  LiteRtLmNpuPlacementReport _report(int id, LiteRtLmNpuTurnPlacement turn) =>
      LiteRtLmNpuPlacementReport(
        compatibility: LiteRtLmNpuCompatibility.compatible,
        engine: LiteRtLmNpuEnginePlacement.admitted,
        turn: turn,
        turnId: id,
      );

  @override
  Future<LlamaLoadReport?> getLoadReport(int contextHandle) async {
    reportReads++;
    return LlamaLoadReport(
      runtime: LlamaRuntime.liteRtLm,
      requestedDevice: ComputeDevice.npu,
      device: ComputeDevice.npu,
      backendName: 'LiteRT-LM npu',
      gpuLayers: 0,
      contextSize: 4096,
      threads: null,
      threadsBatch: null,
      liteRtLmNpuPlacement: live,
    );
  }

  @override
  LiteRtLmNpuPlacementReport? generationNpuPlacementOf(
    Stream<List<int>> generation,
  ) => _snapshots[generation];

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
    late final Stream<List<int>> stream;
    Stream<List<int>> run() async* {
      final id = ++_turnId;
      if (id == 2) await _firstSettled.future;
      live = _report(id, LiteRtLmNpuTurnPlacement.pending);
      yield utf8.encode('hello ');
      if (id == 1) await _cancel.future;
      final settled = _report(
        id,
        id == 1
            ? LiteRtLmNpuTurnPlacement.aborted
            : LiteRtLmNpuTurnPlacement.participated,
      );
      if (hasSnapshot) _snapshots[stream] = settled;
      live = settled;
      if (id == 1) {
        // The live query can see the queued turn before first-stream EOF
        // reaches the harness.
        live = turnAtFirstEnd = _report(2, LiteRtLmNpuTurnPlacement.pending);
        _firstSettled.complete();
      }
    }

    return stream = run();
  }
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
