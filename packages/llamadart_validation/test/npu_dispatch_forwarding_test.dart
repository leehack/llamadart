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
    'placement generation uses the latest load report without probing',
    () async {
      final profile = ValidationProfile.fromJson(
        jsonDecode(
              File('assets/profiles/npu-tensor-g6.json').readAsStringSync(),
            )
            as Map<String, dynamic>,
      );
      final engine = _PlacementEngine();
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
      engine.report = null;
      final noReport = await adapter.generate('hello', profile, raw: true);
      expect(noReport['npu_placement'], containsPair('turn', 'none'));
      expect(noReport['npu_placement'], containsPair('verified', false));
    },
  );
}

class _PlacementHost extends _Monitor {
  @override
  List<int> snapshot() =>
      throw StateError('Placement generation opened the probe');
}

class _PlacementEngine extends _ParamsCapturingEngine {
  bool _completed = false;
  LlamaLoadReport? report = const LlamaLoadReport(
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
      turn: LiteRtLmNpuTurnPlacement.participated,
    ),
  );

  @override
  Stream<String> generate(
    String prompt, {
    GenerationParams params = const GenerationParams(),
    List<LlamaContentPart>? parts,
  }) async* {
    _completed = false;
    yield 'hello';
    _completed = true;
  }

  @override
  Future<LlamaLoadReport?> getLoadReport() async {
    expect(_completed, isTrue);
    return report;
  }
}
