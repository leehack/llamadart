import 'package:llamadart/backend.dart';
import 'package:llamadart/llamadart.dart';
import 'package:test/test.dart';

import 'engine_test.dart' show MockLlamaBackend;

void main() {
  Future<LlamaEngine> load(LlamaBackend backend) async {
    final engine = LlamaEngine(backend);
    addTearDown(engine.dispose);
    await engine.loadModel('model.gguf');
    return engine;
  }

  test('scores a snapshot of the exact IDs without tokenizing', () async {
    final backend = _ScoringBackend();
    final engine = await load(backend);
    final capabilities = await engine.capabilities;
    expect(capabilities.supportsTokenPromptScoring, isTrue);
    expect(capabilities.supportsLiteralTokenization, isTrue);

    final prompt = [1, 19, 19];
    final candidates = [4];
    final scoring = engine.scoreNextTokenFromTokens(
      prompt,
      candidates: candidates,
      topK: 2,
      reusePromptPrefix: false,
    );
    prompt.clear();
    candidates.clear();
    await scoring;

    final scored = backend.scored!;
    expect(scored.prompt, [1, 19, 19]);
    expect(scored.candidates, [4]);
    expect(scored.topK, 2);
    expect(scored.reuse, isFalse);
    expect(backend.tokenizeCalls, 0);
  });

  test('forwards parseSpecial false to literal tokenization', () async {
    final backend = _ScoringBackend();
    final engine = await load(backend);

    expect(await engine.tokenize('<s>', parseSpecial: false), [7]);
    expect(backend.literal, (text: '<s>', addSpecial: true));
    expect(backend.tokenizeCalls, 0);

    await engine.tokenize('<s>', addSpecial: false, parseSpecial: false);
    expect(backend.literal, (text: '<s>', addSpecial: false));

    backend.literal = null;
    await engine.tokenize('<s>');
    expect(backend.literal, isNull);
    expect(backend.tokenizeCalls, 1);
  });

  for (final backend in [
    MockLlamaBackend(),
    _ScoringBackend(supported: false),
  ]) {
    test('refuses without the capability (${backend.runtimeType})', () async {
      final engine = await load(backend);
      expect(engine.supportsTokenPromptScoring, isFalse);
      expect(engine.supportsLiteralTokenization, isFalse);

      await expectLater(
        engine.scoreNextTokenFromTokens([1], topK: 1),
        throwsA(
          isA<LlamaUnsupportedException>().having(
            (e) => e.message,
            'message',
            contains('scoreNextTokenFromTokens'),
          ),
        ),
      );
      await expectLater(
        engine.tokenize('<s>', parseSpecial: false),
        throwsA(
          isA<LlamaUnsupportedException>().having(
            (e) => e.message,
            'message',
            contains('parseSpecial: false'),
          ),
        ),
      );
      expect(backend.tokenizeCalls, 0);
      if (backend is _ScoringBackend) {
        expect(backend.scored, isNull);
        expect(backend.literal, isNull);
      }

      await engine.tokenize('<s>');
      expect(backend.tokenizeCalls, 1);
    });
  }

  test('rejects invalid requests before dispatch', () async {
    final backend = _ScoringBackend();
    final engine = await load(backend);

    await expectLater(
      engine.scoreNextTokenFromTokens(const [], topK: 1),
      throwsA(isA<LlamaArgumentException>()),
    );
    await expectLater(
      engine.scoreNextTokenFromTokens([1]),
      throwsArgumentError,
    );
    await expectLater(
      engine.scoreNextTokenFromTokens([1], candidates: [-1]),
      throwsArgumentError,
    );
    await expectLater(
      engine.scoreNextTokenFromTokens([1], topK: -1),
      throwsArgumentError,
    );
    expect(backend.scored, isNull);
  });
}

class _ScoringBackend extends MockLlamaBackend
    implements BackendTokenPromptScoring, BackendLiteralTokenization {
  _ScoringBackend({this.supported = true});

  final bool supported;
  ({List<int> prompt, List<int> candidates, int topK, bool reuse})? scored;
  ({String text, bool addSpecial})? literal;

  @override
  bool get supportsTokenPromptScoring => supported;

  @override
  bool get supportsLiteralTokenization => supported;

  @override
  Future<LlamaNextTokenScores> scoreNextTokenFromTokens(
    int contextHandle,
    List<int> promptTokens, {
    required List<int> candidates,
    required int topK,
    required bool reusePromptPrefix,
  }) async {
    scored = (
      prompt: promptTokens,
      candidates: candidates,
      topK: topK,
      reuse: reusePromptPrefix,
    );
    return LlamaNextTokenScores(
      candidates: const [],
      top: const [],
      promptTokens: promptTokens.length,
    );
  }

  @override
  Future<List<int>> tokenizeLiteral(
    int modelHandle,
    String text, {
    required bool addSpecial,
  }) async {
    literal = (text: text, addSpecial: addSpecial);
    return [7];
  }
}
