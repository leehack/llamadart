@TestOn('vm')
library;

import 'package:test/test.dart';
import 'package:llamadart/llamadart.dart';
import '../test_helper.dart';

void main() {
  group('Engine Reloading', () {
    late LlamaEngine engine;
    late String modelPath;

    setUp(() async {
      engine = LlamaEngine(LlamaBackend());
      final modelFile = await TestHelper.getTestModel();
      modelPath = modelFile.path;
    });

    tearDown(() async {
      await engine.dispose();
    });

    test('should be able to unload and reload a model', () async {
      // First load
      await engine.loadModel(
        modelPath,
        modelParams: const ModelParams(
          contextSize: 128,
          gpuLayers: 0,
          numberOfThreads: 2,
          numberOfThreadsBatch: 2,
        ),
      );
      expect(engine.isReady, isTrue);

      // Simple generation to ensure it works
      final response1 = await engine
          .create([
            LlamaChatMessage.fromText(
              role: LlamaChatRole.user,
              text: 'Hello, say hi!',
            ),
          ], params: const GenerationParams(maxTokens: 4))
          .map((chunk) => chunk.choices.first.delta.content ?? '')
          .join();
      expect(response1, isNotEmpty);

      // Unload
      await engine.unloadModel();
      expect(engine.isReady, isFalse);

      // Second load
      await engine.loadModel(
        modelPath,
        modelParams: const ModelParams(
          contextSize: 128,
          gpuLayers: 0,
          numberOfThreads: 2,
          numberOfThreadsBatch: 2,
        ),
      );
      expect(engine.isReady, isTrue);

      // Verify inference works again
      final response2 = await engine
          .create([
            LlamaChatMessage.fromText(
              role: LlamaChatRole.user,
              text: 'Say hello again!',
            ),
          ], params: const GenerationParams(maxTokens: 4))
          .map((chunk) => chunk.choices.first.delta.content ?? '')
          .join();
      expect(response2, isNotEmpty);
    }, timeout: const Timeout(Duration(minutes: 2)));
  });
}
