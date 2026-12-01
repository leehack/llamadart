import 'dart:convert';

import 'package:llamadart/backend.dart';
import 'package:llamadart/llamadart.dart';
import 'package:test/test.dart';

import 'engine_test.dart' show MockLlamaBackend;

void main() {
  test(
    'snapshots exact IDs at call time and observes a token prompt',
    () async {
      final backend = _TokenBackend();
      final observer = _Observer();
      final engine = LlamaEngine(backend, observers: [observer]);
      addTearDown(engine.dispose);
      expect(
        (await engine.capabilities).supportsTokenPromptGeneration,
        isFalse,
      );
      await engine.loadModel('model.gguf');
      expect((await engine.capabilities).supportsTokenPromptGeneration, isTrue);

      final mutable = [0, 19, 19, 1];
      const params = GenerationParams(maxTokens: 1, reusePromptPrefix: false);
      final generation = engine.generateFromTokens(mutable, params: params);
      mutable
        ..clear()
        ..add(32);
      expect(await generation.join(), 'result');
      expect(backend.received, [0, 19, 19, 1]);
      expect(backend.lastGenerationPrompt, isNull);
      expect(backend.tokenizeCalls, 0);
      final operation = observer.operation as LlamaTokenCompletionOperation;
      expect(operation.promptTokenCount, 4);
      expect(operation.params, same(params));
      expect(observer.text.join(), 'result');
      expect(observer.results.single.finishReason, 'stop');

      await engine.unloadModel();
      expect(
        (await engine.capabilities).supportsTokenPromptGeneration,
        isFalse,
      );
    },
  );

  for (final backend in [MockLlamaBackend(), _TokenBackend(supported: false)]) {
    test(
      'rejects a backend without the loaded capability (${backend.runtimeType})',
      () async {
        final engine = LlamaEngine(backend);
        addTearDown(engine.dispose);
        await engine.loadModel('model.gguf');
        expect(
          (await engine.capabilities).supportsTokenPromptGeneration,
          isFalse,
        );
        await expectLater(
          engine.generateFromTokens([0]),
          emitsError(isA<LlamaUnsupportedException>()),
        );
        expect(backend.lastGenerationPrompt, isNull);
        expect(backend.tokenizeCalls, 0);
        if (backend is _TokenBackend) expect(backend.received, isNull);
      },
    );
  }

  test('rejects speculation before dispatching or resolving a draft', () async {
    final backend = _TokenBackend();
    final engine = LlamaEngine(backend);
    addTearDown(engine.dispose);
    await engine.loadModel('model.gguf');
    await expectLater(
      engine.generateFromTokens(
        [0],
        params: GenerationParams(
          speculativeDecodingConfig: SpeculativeDecodingConfig.mtp(
            draftModel: ModelSource.path('missing-draft.gguf'),
          ),
        ),
      ),
      emitsError(
        isA<LlamaUnsupportedException>().having(
          (e) => e.message,
          'message',
          contains('speculative'),
        ),
      ),
    );
    expect(backend.received, isNull);
  });
}

class _TokenBackend extends MockLlamaBackend
    implements
        BackendTokenPromptGeneration,
        BackendGenerationCapabilitiesSupport {
  _TokenBackend({this.supported = true});

  final bool supported;
  List<int>? received;

  @override
  Future<BackendGenerationCapabilities> generationCapabilities() async =>
      BackendGenerationCapabilities(
        presencePenalty: false,
        minP: false,
        thinkingBudget: false,
        tokenPromptGeneration: supported,
      );

  @override
  Stream<List<int>> generateFromTokens(
    int contextHandle,
    List<int> tokenIds,
    GenerationParams params,
  ) async* {
    received = tokenIds;
    yield utf8.encode('result');
  }
}

final class _Observer extends LlamaEngineObserver {
  LlamaOperation? operation;
  final text = <String>[];
  final results = <LlamaOperationResult>[];

  @override
  LlamaOperationObserver? onStart(LlamaOperation request) {
    if (request is LlamaModelLoadOperation) return null;
    operation = request;
    return _OperationObserver(text, results);
  }
}

final class _OperationObserver extends LlamaOperationObserver {
  _OperationObserver(this.text, this.results);

  final List<String> text;
  final List<LlamaOperationResult> results;

  @override
  void onText(String piece) => text.add(piece);

  @override
  void onEnd(LlamaOperationResult result) => results.add(result);
}
