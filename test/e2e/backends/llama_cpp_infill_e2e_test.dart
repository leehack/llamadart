@TestOn('vm')
@Tags(['local-only', 'e2e'])
@Timeout(Duration(minutes: 5))
library;

import 'dart:convert';
import 'dart:io';

import 'package:llamadart/backend.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/core/template/resolved_thinking_budget.dart';
import 'package:path/path.dart' as path;
import 'package:test/test.dart';

final class _InfillObserver extends LlamaEngineObserver {
  final List<LlamaOperation> started = <LlamaOperation>[];
  final List<String> texts = <String>[];
  final List<LlamaOperationResult> ended = <LlamaOperationResult>[];

  @override
  LlamaOperationObserver? onStart(LlamaOperation operation) {
    started.add(operation);
    return _InfillOperationObserver(this);
  }
}

final class _InfillOperationObserver extends LlamaOperationObserver {
  _InfillOperationObserver(this._parent);

  final _InfillObserver _parent;

  @override
  void onText(String text) => _parent.texts.add(text);

  @override
  void onEnd(LlamaOperationResult result) => _parent.ended.add(result);
}

void main() {
  test(
    'real FIM GGUF completes middle span with greedy and sampled paths',
    () async {
      final modelPath = Platform.environment['LLAMADART_FIM_MODEL_PATH'];
      if (modelPath == null || !File(modelPath).existsSync()) {
        markTestSkipped('Set LLAMADART_FIM_MODEL_PATH to a real FIM GGUF');
        return;
      }

      final observer = _InfillObserver();
      final engine = LlamaEngine(LlamaBackend(), observers: [observer]);
      addTearDown(engine.dispose);

      await engine.setModel(
        LlamaModel(ModelSource.path(modelPath)),
        params: const ModelParams(
          preferredBackend: GpuBackend.cpu,
          gpuLayers: 0,
          contextSize: 512,
          numberOfThreads: 2,
          numberOfThreadsBatch: 2,
        ),
      );

      final caps = await engine.capabilities;
      expect(caps.supportsInfill, isTrue);

      final greedy = await engine
          .generateInfill(
            prefix: 'int add(int a, int b) {\n  ',
            suffix: '\n}\n',
            params: const GenerationParams(maxTokens: 32, temp: 0),
          )
          .join();
      expect(greedy.trim(), isNotEmpty);
      expect(greedy, contains('return'));

      final sampled = await engine
          .generateInfill(
            prefix: 'int multiply(int a, int b) {\n  ',
            suffix: '\n}\n',
            extraContext: const [
              LlamaInfillContextChunk(
                filename: 'math_docs.dart',
                text: '/// Returns the product of a and b.\n',
              ),
            ],
            filename: 'math.dart',
            pattern: LlamaInfillPattern.prefixSuffixMiddle,
            params: const GenerationParams(maxTokens: 32, temp: 0.2, seed: 42),
          )
          .join();
      expect(sampled.trim(), isNotEmpty);
      expect(sampled, contains('return'));

      final infillOps = observer.started
          .whereType<LlamaInfillOperation>()
          .toList();
      expect(infillOps, hasLength(2));
      expect(infillOps[1].extraContextCount, 1);
      expect(infillOps[1].pattern, LlamaInfillPattern.prefixSuffixMiddle);
      expect(observer.texts.join(), isNotEmpty);
      expect(observer.ended.where((r) => r.error == null), hasLength(3));
    },
  );

  test(
    'real non-FIM GGUF reports supportsInfill=false and throws LlamaUnsupportedException',
    () async {
      final explicit = Platform.environment['LLAMADART_NON_FIM_MODEL_PATH'];
      final modelsDir = Platform.environment['LLAMADART_TEST_MODELS_DIR'];
      final file = File(
        explicit ?? path.join(modelsDir ?? 'models', 'stories15M.gguf'),
      );
      if (!file.existsSync()) {
        markTestSkipped(
          'Set LLAMADART_NON_FIM_MODEL_PATH or provide models/stories15M.gguf',
        );
        return;
      }

      final engine = LlamaEngine(LlamaBackend());
      addTearDown(engine.dispose);

      await engine.setModel(
        LlamaModel(ModelSource.path(file.path)),
        params: const ModelParams(
          preferredBackend: GpuBackend.cpu,
          gpuLayers: 0,
          contextSize: 512,
          numberOfThreads: 2,
          numberOfThreadsBatch: 2,
        ),
      );

      final caps = await engine.capabilities;
      expect(caps.supportsInfill, isFalse);

      await expectLater(
        engine.generateInfill(prefix: 'Once ', suffix: ' end').toList(),
        throwsA(isA<LlamaUnsupportedException>()),
      );
    },
  );

  test(
    'real FIM GGUF refuses grammar with generateInfill cleanly without aborting',
    () async {
      final modelPath = Platform.environment['LLAMADART_FIM_MODEL_PATH'];
      if (modelPath == null || !File(modelPath).existsSync()) {
        markTestSkipped('Set LLAMADART_FIM_MODEL_PATH to a real FIM GGUF');
        return;
      }

      const modelParams = ModelParams(
        preferredBackend: GpuBackend.cpu,
        gpuLayers: 0,
        contextSize: 512,
        numberOfThreads: 2,
        numberOfThreadsBatch: 2,
      );
      const auditPrefix = 'const commitSha = "3f9a';
      const auditSuffix = '\n}\n';
      const auditGrammar =
          'root ::= [0-9a-f] [0-9a-f] [0-9a-f] [0-9a-f] '
          '[0-9a-f] [0-9a-f] [0-9a-f] [0-9a-f] "\\""';

      final engine = LlamaEngine(LlamaBackend());
      addTearDown(engine.dispose);
      await engine.setModel(
        LlamaModel(ModelSource.path(modelPath)),
        params: modelParams,
      );

      for (final seed in [1, 2, 3]) {
        await expectLater(
          engine
              .generateInfill(
                prefix: auditPrefix,
                suffix: auditSuffix,
                params: GenerationParams(
                  maxTokens: 16,
                  temp: 0.8,
                  seed: seed,
                  grammar: auditGrammar,
                ),
              )
              .toList(),
          throwsA(
            isA<LlamaUnsupportedException>().having(
              (e) => e.message,
              'message',
              allOf(contains('infill'), contains('grammar'), contains('EOT')),
            ),
          ),
          reason: 'strict grammar seed=$seed',
        );
      }

      final extraGrammarCases = <(String, GenerationParams)>[
        (
          'lazy grammar',
          const GenerationParams(
            maxTokens: 16,
            temp: 0.8,
            seed: 1,
            grammar: auditGrammar,
            grammarLazy: true,
            grammarTriggers: [
              GenerationGrammarTrigger.typed(
                type: GrammarTriggerType.word,
                value: 'a',
              ),
            ],
          ),
        ),
        (
          'thinkingBudget with grammar',
          const GenerationParams(
            maxTokens: 16,
            temp: 0.8,
            seed: 1,
            grammar: auditGrammar,
            thinkingBudget: ThinkingBudget(
              maxTokens: 8,
              startTag: '<think>',
              endTag: '</think>',
            ),
          ),
        ),
        (
          'ResolvedThinkingBudget with grammar',
          GenerationParams(
            maxTokens: 16,
            temp: 0.8,
            seed: 1,
            grammar: auditGrammar,
            thinkingBudget: ResolvedThinkingBudget(
              maxTokens: 8,
              startTag: '<think>',
              endTag: '</think>',
              forcedMessage: '',
              originalForcedMessage: null,
              naturalEndTags: const ['</think>'],
              grammarBinding: (
                grammar: auditGrammar,
                root: 'root',
                lazy: false,
                replay: false,
              ),
            ),
          ),
        ),
      ];

      for (final (label, params) in extraGrammarCases) {
        await expectLater(
          engine
              .generateInfill(
                prefix: auditPrefix,
                suffix: auditSuffix,
                params: params,
              )
              .toList(),
          throwsA(
            isA<LlamaUnsupportedException>().having(
              (e) => e.message,
              'message',
              allOf(contains('infill'), contains('grammar'), contains('EOT')),
            ),
          ),
          reason: label,
        );
      }

      final completed = await engine
          .generateInfill(
            prefix: 'int add(int a, int b) {\n  ',
            suffix: '\n}\n',
            params: const GenerationParams(maxTokens: 16, temp: 0),
          )
          .join();
      expect(completed, contains('return'));

      // Direct backend SPI path must also refuse before entering native sampling.
      final directBackend = LlamaBackend();
      addTearDown(directBackend.dispose);
      final modelHandle = await directBackend.modelLoad(modelPath, modelParams);
      final contextHandle = await directBackend.contextCreate(
        modelHandle,
        modelParams,
      );
      final infillBackend = directBackend as BackendInfillGeneration;

      await expectLater(
        infillBackend
            .generateInfill(
              contextHandle,
              prefix: auditPrefix,
              suffix: auditSuffix,
              params: const GenerationParams(
                maxTokens: 16,
                temp: 0.8,
                seed: 1,
                grammar: auditGrammar,
              ),
            )
            .toList(),
        throwsA(
          isA<LlamaUnsupportedException>().having(
            (e) => e.message,
            'message',
            allOf(contains('infill'), contains('grammar'), contains('EOT')),
          ),
        ),
      );
      for (final (label, params) in extraGrammarCases) {
        await expectLater(
          infillBackend
              .generateInfill(
                contextHandle,
                prefix: auditPrefix,
                suffix: auditSuffix,
                params: params,
              )
              .toList(),
          throwsA(
            isA<LlamaUnsupportedException>().having(
              (e) => e.message,
              'message',
              allOf(contains('infill'), contains('grammar'), contains('EOT')),
            ),
          ),
          reason: 'direct SPI $label',
        );
      }

      final directBytes = await infillBackend
          .generateInfill(
            contextHandle,
            prefix: 'int add(int a, int b) {\n  ',
            suffix: '\n}\n',
            params: const GenerationParams(maxTokens: 16, temp: 0),
          )
          .expand((chunk) => chunk)
          .toList();
      expect(utf8.decode(directBytes), contains('return'));
    },
  );
}
