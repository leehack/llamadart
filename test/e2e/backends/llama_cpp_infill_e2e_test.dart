@TestOn('vm')
@Tags(['local-only', 'e2e'])
@Timeout(Duration(minutes: 5))
library;

import 'dart:io';

import 'package:llamadart/llamadart.dart';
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
}
