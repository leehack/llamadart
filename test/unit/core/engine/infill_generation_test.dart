import 'dart:convert';

import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/backend.dart';
import 'package:llamadart/src/core/engine/engine.dart' show rawGenerationLimit;
import 'package:llamadart/src/core/template/resolved_thinking_budget.dart';
import 'package:test/test.dart';

import 'engine_test.dart' show MockLlamaBackend;

void main() {
  test(
    'snapshots extraContext, reports capabilities, and observes infill',
    () async {
      final backend = _InfillBackend();
      final observer = _Observer();
      final engine = LlamaEngine(backend, observers: [observer]);
      addTearDown(engine.dispose);

      expect((await engine.capabilities).supportsInfill, isFalse);
      await engine.loadModel('fim.gguf');
      expect((await engine.capabilities).supportsInfill, isTrue);

      final extra = <LlamaInfillContextChunk>[
        const LlamaInfillContextChunk(
          text: 'int helper() => 1;',
          filename: 'helper.dart',
        ),
      ];
      const params = GenerationParams(
        maxTokens: 4,
        temp: 0.2,
        topLogprobs: 1,
        reusePromptPrefix: false,
      );
      final generation = engine.generateInfill(
        prefix: 'int main() {\n  return ',
        suffix: ';\n}\n',
        extraContext: extra,
        repositoryName: 'repo',
        filename: 'main.dart',
        pattern: LlamaInfillPattern.suffixPrefixMiddle,
        params: params,
      );
      extra
        ..clear()
        ..add(const LlamaInfillContextChunk(text: 'mutated'));

      expect(await generation.join(), 'helper()');
      expect(backend.receivedPrefix, 'int main() {\n  return ');
      expect(backend.receivedSuffix, ';\n}\n');
      expect(backend.receivedExtraContext, const [
        LlamaInfillContextChunk(
          text: 'int helper() => 1;',
          filename: 'helper.dart',
        ),
      ]);
      expect(backend.receivedRepositoryName, 'repo');
      expect(backend.receivedFilename, 'main.dart');
      expect(backend.receivedPattern, LlamaInfillPattern.suffixPrefixMiddle);
      expect(backend.lastGenerationPrompt, isNull);
      expect(backend.tokenizeCalls, 0);

      expect(rawGenerationLimit(generation), BackendGenerationLimit.maxTokens);
      final logprobs = rawTokenLogprobs(generation);
      expect(logprobs, hasLength(1));
      expect(logprobs!.single.sampled.token, 42);

      final operation = observer.operation as LlamaInfillOperation;
      expect(operation.extraContextCount, 1);
      expect(operation.pattern, LlamaInfillPattern.suffixPrefixMiddle);
      expect(operation.params, same(params));
      expect(observer.text.join(), 'helper()');
      expect(observer.results.single.finishReason, 'length');
      expect(observer.results.single.usage?.completionTokens, 1);

      await engine.unloadModel();
      expect((await engine.capabilities).supportsInfill, isFalse);
    },
  );

  for (final backend in [
    MockLlamaBackend(),
    _InfillBackend(supported: false),
  ]) {
    test(
      'rejects backend without loaded infill capability (${backend.runtimeType})',
      () async {
        final engine = LlamaEngine(backend);
        addTearDown(engine.dispose);
        await engine.loadModel('model.gguf');
        expect((await engine.capabilities).supportsInfill, isFalse);

        await expectLater(
          engine.generateInfill(prefix: 'a', suffix: 'b'),
          emitsError(isA<LlamaUnsupportedException>()),
        );
        expect(backend.lastGenerationPrompt, isNull);
        expect(backend.tokenizeCalls, 0);
        if (backend is _InfillBackend) {
          expect(backend.receivedPrefix, isNull);
        }
      },
    );
  }

  test('rejects speculative decoding before dispatch or draft load', () async {
    final backend = _InfillBackend();
    final engine = LlamaEngine(backend);
    addTearDown(engine.dispose);
    await engine.loadModel('fim.gguf');

    await expectLater(
      engine.generateInfill(
        prefix: 'a',
        suffix: 'b',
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
    expect(backend.receivedPrefix, isNull);
  });

  for (final mirostat in [1, 2]) {
    test('rejects mirostat=$mirostat before backend dispatch', () async {
      final backend = _InfillBackend();
      final engine = LlamaEngine(backend);
      addTearDown(engine.dispose);
      await engine.loadModel('fim.gguf');

      await expectLater(
        engine.generateInfill(
          prefix: 'a',
          suffix: 'b',
          params: GenerationParams(mirostat: mirostat),
        ),
        emitsError(
          isA<LlamaUnsupportedException>().having(
            (e) => e.message,
            'message',
            contains('Mirostat'),
          ),
        ),
      );
      expect(backend.receivedPrefix, isNull);
    });
  }

  for (final (label, params) in <(String, GenerationParams)>[
    (
      'strict grammar (temp 0.8)',
      const GenerationParams(grammar: 'root ::= "a"', temp: 0.8),
    ),
    (
      'strict grammar (temp 0)',
      const GenerationParams(grammar: 'root ::= "a"', temp: 0),
    ),
    (
      'strict grammar (maxTokens 0)',
      const GenerationParams(grammar: 'root ::= "a"', maxTokens: 0),
    ),
    (
      'lazy grammar',
      const GenerationParams(
        grammar: 'root ::= "a"',
        grammarLazy: true,
        grammarTriggers: [
          GenerationGrammarTrigger.typed(
            type: GrammarTriggerType.word,
            value: 'a',
          ),
        ],
        temp: 0.8,
      ),
    ),
    (
      'thinkingBudget with grammar',
      const GenerationParams(
        grammar: 'root ::= "a"',
        thinkingBudget: ThinkingBudget(
          maxTokens: 16,
          startTag: '<think>',
          endTag: '</think>',
        ),
        temp: 0.8,
      ),
    ),
    (
      'ResolvedThinkingBudget with grammar',
      GenerationParams(
        grammar: 'root ::= "a"',
        thinkingBudget: ResolvedThinkingBudget(
          maxTokens: 16,
          startTag: '<think>',
          endTag: '</think>',
          forcedMessage: '',
          originalForcedMessage: null,
          naturalEndTags: const ['</think>'],
          grammarBinding: (
            grammar: 'root ::= "a"',
            root: 'root',
            lazy: false,
            replay: false,
          ),
        ),
        temp: 0.8,
      ),
    ),
  ]) {
    test('rejects $label before backend dispatch', () async {
      final backend = _InfillBackend();
      final engine = LlamaEngine(backend);
      addTearDown(engine.dispose);
      await engine.loadModel('fim.gguf');

      await expectLater(
        engine.generateInfill(prefix: 'a', suffix: 'b', params: params),
        emitsError(
          isA<LlamaUnsupportedException>().having(
            (e) => e.message,
            'message',
            allOf(contains('infill'), contains('grammar'), contains('EOT')),
          ),
        ),
      );
      expect(backend.receivedPrefix, isNull);
      expect(backend.lastGenerationPrompt, isNull);
      expect(backend.tokenizeCalls, 0);
    });
  }

  test('treats empty grammar as none and dispatches normally', () async {
    final backend = _InfillBackend();
    final engine = LlamaEngine(backend);
    addTearDown(engine.dispose);
    await engine.loadModel('fim.gguf');

    expect(
      await engine
          .generateInfill(
            prefix: 'a',
            suffix: 'b',
            params: const GenerationParams(grammar: ''),
          )
          .join(),
      'helper()',
    );
    expect(backend.receivedPrefix, 'a');
  });
}

class _InfillBackend extends MockLlamaBackend
    implements
        BackendInfillGeneration,
        BackendGenerationCapabilitiesSupport,
        BackendGenerationLimitReporting,
        BackendGenerationUsageReporting,
        BackendTokenLogprobsReporting {
  _InfillBackend({this.supported = true});

  final bool supported;
  String? receivedPrefix;
  String? receivedSuffix;
  List<LlamaInfillContextChunk>? receivedExtraContext;
  String? receivedRepositoryName;
  String? receivedFilename;
  LlamaInfillPattern? receivedPattern;

  final Expando<BackendGenerationLimit> _limits = Expando();
  final Expando<LlamaGenerationUsage> _usages = Expando();
  final Expando<List<LlamaGeneratedTokenLogprobs>> _logprobs = Expando();

  @override
  Future<BackendGenerationCapabilities> generationCapabilities() async =>
      BackendGenerationCapabilities(
        presencePenalty: false,
        minP: false,
        thinkingBudget: false,
        tokenLogprobs: true,
        infill: supported,
      );

  @override
  Stream<List<int>> generateInfill(
    int contextHandle, {
    required String prefix,
    required String suffix,
    List<LlamaInfillContextChunk> extraContext =
        const <LlamaInfillContextChunk>[],
    String? repositoryName,
    String? filename,
    LlamaInfillPattern pattern = LlamaInfillPattern.prefixSuffixMiddle,
    required GenerationParams params,
  }) {
    receivedPrefix = prefix;
    receivedSuffix = suffix;
    receivedExtraContext = extraContext;
    receivedRepositoryName = repositoryName;
    receivedFilename = filename;
    receivedPattern = pattern;

    late final Stream<List<int>> stream;
    Stream<List<int>> emit() async* {
      final bytes = utf8.encode('helper()');
      _logprobs[stream] = [
        LlamaGeneratedTokenLogprobs(
          sampled: LlamaTokenLogprob(token: 42, bytes: bytes, logprob: -0.1),
          top: [LlamaTokenLogprob(token: 42, bytes: bytes, logprob: -0.1)],
        ),
      ];
      yield bytes;
      _limits[stream] = BackendGenerationLimit.maxTokens;
      _usages[stream] = const LlamaGenerationUsage(
        promptTokens: 5,
        completionTokens: 1,
      );
    }

    stream = emit();
    return stream;
  }

  @override
  BackendGenerationLimit? generationLimitOf(Stream<List<int>> generation) =>
      _limits[generation];

  @override
  LlamaGenerationUsage? generationUsageOf(Stream<List<int>> generation) =>
      _usages[generation];

  @override
  List<LlamaGeneratedTokenLogprobs> takeTokenLogprobs(
    Stream<List<int>> generation,
  ) {
    final entries = _logprobs[generation];
    _logprobs[generation] = null;
    return entries ?? const [];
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
