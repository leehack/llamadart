import 'dart:async';

import 'package:llamadart/backend.dart';
import 'package:llamadart/llamadart.dart';
import 'package:test/test.dart';

import 'engine_test.dart';

Map<String, String> _clefMetadata(String arch) => {
  'general.architecture': arch,
  'general.name': 'Fixture',
  '$arch.decision.routing_block_count': '2',
  '$arch.decision.block_count': '4',
  '$arch.decision.head_count': '16',
  'tokenizer.ggml.add_bos_token': 'false',
};

LlamaEmbeddingInput _text(String text) =>
    LlamaEmbeddingInput([LlamaTextContent(text)]);

Matcher _refusal(String arch, {int? count}) =>
    isA<LlamaUnsupportedException>().having(
      (error) => error.message,
      'diagnostic',
      allOf([
        contains('general.architecture=$arch'),
        contains('2 tokens'),
        if (count != null) contains('got $count'),
      ]),
    );

void main() {
  late _DecisionBackend backend;
  late LlamaEngine engine;

  setUp(() {
    backend = _DecisionBackend();
    engine = LlamaEngine(backend);
    addTearDown(engine.dispose);
  });

  for (final arch in ['clef', 'clef2', 'clef-omni', 'future-head']) {
    test('$arch refuses zero and one token and accepts two', () async {
      backend.metadata = _clefMetadata(arch);
      await engine.loadModel('fixture.gguf');
      expect(backend.modelMetadataCalls, 0);
      for (final (text, count) in [('', 0), ('a', 1)]) {
        await expectLater(
          engine.embed(text),
          throwsA(_refusal(arch, count: count)),
        );
        await expectLater(
          engine.embedContent(_text(text)),
          throwsA(_refusal(arch, count: count)),
        );
      }
      expect(backend.embedCalls, 0);
      expect(backend.contentCalls, 0);
      expect(await engine.embed('a b'), isNotEmpty);
      expect(await engine.embedContent(_text('a b')), isNotEmpty);
      expect(backend.modelMetadataCalls, 1);
    });
  }

  test('preflights every text input before dispatching a batch', () async {
    backend.metadata = {'general.architecture': 'clef'};
    await engine.loadModel('fixture.gguf');
    await expectLater(
      engine.embedBatch(['a b', 'a']),
      throwsA(_refusal('clef', count: 1)),
    );
    await expectLater(
      engine.embedContentBatch([_text('a b'), _text('')]),
      throwsA(_refusal('clef', count: 0)),
    );
    expect(backend.embedCalls, 0);
    expect(backend.embedBatchCalls, 0);
    expect(backend.contentCalls, 0);
    expect(await engine.embedBatch(['a b', 'c d']), hasLength(2));
  });

  test(
    'uses the embedding tokenizer even when automatic BOS is disabled',
    () async {
      backend.metadata = {
        ..._clefMetadata('clef'),
        'tokenizer.ggml.add_eos_token': 'true',
      };
      await engine.loadModel('fixture.gguf');
      await expectLater(engine.embed(''), throwsA(_refusal('clef', count: 1)));
      expect(await engine.embed('a'), isNotEmpty);
      await expectLater(
        engine.embed('<bos>'),
        throwsA(_refusal('clef', count: 1)),
      );
    },
  );

  test('rejects autoregressive decoding even with long inputs', () async {
    backend.metadata = _clefMetadata('clef');
    await engine.loadModel('fixture.gguf');
    final matcher = throwsA(_refusal('clef'));
    await expectLater(engine.generate('a b c').toList(), matcher);
    await expectLater(
      engine.create([
        const LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'a b'),
      ]).toList(),
      matcher,
    );
    await expectLater(engine.generateFromTokens([1, 2, 3]).toList(), matcher);
    await expectLater(
      engine.generateInfill(prefix: 'a', suffix: 'b').toList(),
      matcher,
    );
    await expectLater(
      engine.scoreNextToken('a', topK: 1, reusePromptPrefix: true),
      matcher,
    );
    expect(backend.lastGenerationPrompt, isNull);
    expect(backend.tokenGenerationCalls, 0);
    expect(backend.scoringCalls, 0);
  });

  test(
    'a reload during preflight blocks dispatch on the replacement model',
    () async {
      backend.metadata = _clefMetadata('clef');
      final entered = backend.enteredTokenization = Completer<void>();
      final gate = backend.unblockTokenization = Completer<void>();
      await engine.loadModel('fixture.gguf');
      final request = engine.embed('a b');
      final refused = expectLater(request, throwsA(isA<LlamaStateException>()));
      await entered.future;
      await engine.unloadModel();
      backend.metadata = {'general.architecture': 'llama'};
      await engine.loadModel('ordinary.gguf');
      gate.complete();
      await refused;
      expect(backend.embedCalls, 0);
      expect(await engine.embed('a'), isNotEmpty);
    },
  );

  test(
    'model reload clears a positive probe and ignores the model name',
    () async {
      backend.metadata = _clefMetadata('clef');
      await engine.loadModel('fixture.gguf');
      await expectLater(engine.embed('a'), throwsA(_refusal('clef', count: 1)));
      final tokenizations = backend.tokenizeCalls;
      await engine.unloadModel();
      backend.metadata = {
        'general.architecture': 'llama',
        'general.name': 'Clef-Flash',
      };
      await engine.loadModel('ordinary.gguf');
      expect(await engine.embed('a'), isNotEmpty);
      expect(backend.tokenizeCalls, tokenizations);
    },
  );

  test('inference works when the backend has no model metadata', () async {
    backend.metadataError = UnsupportedError('model metadata unavailable');
    await engine.loadModel('fixture.gguf');
    expect(await engine.generate('a').join(), 'response');
    expect(await engine.embed('a'), isNotEmpty);
    expect(backend.modelMetadataCalls, 1);
    expect(backend.tokenizeCalls, 0);
  });

  test(
    'ModernBERT with or without a decision block still embeds one token',
    () async {
      for (final metadata in [
        {'general.architecture': 'modern-bert'},
        {
          'general.architecture': 'modern-bert',
          'modern-bert.decision.block_count': '4',
        },
      ]) {
        backend.metadata = metadata;
        await engine.loadModel('fixture.gguf');
        expect(await engine.embed('a'), isNotEmpty);
        await engine.unloadModel();
      }
      expect(backend.tokenizeCalls, 0);
    },
  );
}

final class _DecisionBackend extends MockBatchEmbeddingBackend
    implements
        BackendMultimodalEmbeddings,
        BackendTokenPromptGeneration,
        BackendNextTokenScoring {
  Map<String, String> metadata = {};
  Object? metadataError;
  int contentCalls = 0;
  int scoringCalls = 0;
  int tokenGenerationCalls = 0;
  Completer<void>? enteredTokenization;
  Completer<void>? unblockTokenization;

  @override
  Future<Map<String, String>> modelMetadata(int modelHandle) async {
    modelMetadataCalls++;
    if (metadataError case final error?) throw error;
    return Map.of(metadata);
  }

  @override
  Future<List<int>> tokenize(
    int modelHandle,
    String text, {
    bool addSpecial = true,
  }) async {
    tokenizeCalls++;
    enteredTokenization?.complete();
    await unblockTokenization?.future;
    return [
      if (text.isNotEmpty)
        for (final _ in text.split(' ')) 42,
      if (addSpecial &&
          !text.startsWith('<bos>') &&
          metadata['tokenizer.ggml.add_eos_token'] == 'true')
        2,
    ];
  }

  @override
  Future<LlamaEmbeddingCapabilities> getEmbeddingCapabilities(
    int contextHandle,
  ) async => const LlamaEmbeddingCapabilities(text: true);

  @override
  Future<List<List<double>>> embedContentBatch(
    int contextHandle,
    List<LlamaEmbeddingInput> inputs, {
    bool normalize = true,
  }) async {
    contentCalls++;
    return [
      for (final _ in inputs) [1.0],
    ];
  }

  @override
  Stream<List<int>> generateFromTokens(
    int contextHandle,
    List<int> tokenIds,
    GenerationParams params,
  ) async* {
    tokenGenerationCalls++;
    yield [97];
  }

  @override
  Future<LlamaNextTokenScores> scoreNextToken(
    int contextHandle,
    String prompt, {
    required List<int> candidates,
    required int topK,
    required bool reusePromptPrefix,
  }) async {
    scoringCalls++;
    return LlamaNextTokenScores(candidates: [], top: [], promptTokens: 1);
  }
}
