@TestOn('vm')
library;

import 'dart:convert';

import 'package:llamadart/llamadart.dart';
import 'package:test/test.dart';

import '../../../tool/testing/gemma4_mtp_smoke.dart';

void main() {
  for (final args in [
    ['target.gguf'],
    ['target.gguf', '-'],
    ['target.gguf', 'draft.gguf'],
  ]) {
    test('runs plain and MTP turns with arguments $args', () async {
      final draft = args.length > 1 && args[1] != '-' ? args[1] : null;
      final engine = _SmokeEngine();
      final (code, report) = await _runSmoke(args, engine);

      expect(code, 0);
      expect(engine.modelParams.loadMtp, draft == null);
      expect(engine.turns, [
        isNull,
        isA<SpeculativeDecodingConfig>()
            .having(
              (config) => config.strategy,
              'strategy',
              SpeculativeDecodingStrategy.mtp,
            )
            .having((config) => config.draftModelPath, 'drafter', draft),
      ]);
      expect(report['mtp'], contains('perf'));
      expect(engine.disposed, isTrue);
    });
  }

  test('reports a typed MTP error and exits nonzero', () async {
    final engine = _SmokeEngine(failMtp: true);
    final (code, report) = await _runSmoke(['target.gguf'], engine);

    expect(code, 1);
    expect(report['baseline'], contains('perf'));
    expect(
      report['mtp'],
      containsPair('errorType', 'LlamaSpeculativeDecodingUnsupportedException'),
    );
    expect(
      report['mtp'],
      containsPair('error', contains('Missing MTP layers')),
    );
    expect(engine.disposed, isTrue);
  });
}

Future<(int, Map<String, dynamic>)> _runSmoke(
  List<String> args,
  _SmokeEngine engine,
) async {
  final output = <String>[];
  final code = await runGemma4MtpSmoke(
    args,
    createEngine: () => engine,
    writeOutput: output.add,
    writeError: fail,
  );
  return (code, jsonDecode(output.single) as Map<String, dynamic>);
}

class _SmokeEngine implements LlamaEngine {
  _SmokeEngine({this.failMtp = false});

  final bool failMtp;
  late ModelParams modelParams;
  final turns = <SpeculativeDecodingConfig?>[];
  bool disposed = false;

  @override
  Future<void> loadModel(
    String path, {
    ModelParams modelParams = const ModelParams(),
  }) async {
    this.modelParams = modelParams;
  }

  @override
  Future<String> getBackendName() async => 'test backend';

  @override
  Future<void> dispose() async {
    disposed = true;
  }

  @override
  Future<BackendPerfContextData?> getPerformanceContext() async => null;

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
    Map<String, dynamic>? chatTemplateKwargs,
    String? targetLangCode,
    DateTime? templateNow,
  }) async* {
    final config = params?.speculativeDecodingConfig;
    turns.add(config);
    if (failMtp && config != null) {
      throw LlamaSpeculativeDecodingUnsupportedException(
        'Missing MTP layers',
        strategies: [SpeculativeDecodingStrategy.mtp],
      );
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
