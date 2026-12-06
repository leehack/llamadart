@TestOn('vm')
@Timeout(Duration(minutes: 5))
library;

import 'package:llamadart/llamadart.dart';
import 'package:test/test.dart';

import '../test_helper.dart';

void main() {
  for (final (unified, capacity) in [(false, 256), (true, 1024)]) {
    test(
      'generation fills the native context capacity (kvUnified: $unified)',
      () async {
        final engine = LlamaEngine(LlamaBackend());
        addTearDown(engine.dispose);
        final file = await TestHelper.getTestModel();
        await engine.loadModel(
          file.path,
          modelParams: ModelParams(
            contextSize: 1024,
            gpuLayers: 0,
            preferredBackend: GpuBackend.cpu,
            numberOfThreads: 2,
            numberOfThreadsBatch: 2,
            maxParallelSequences: 4,
            kvUnified: unified,
          ),
        );

        final result = await engine.create(
          const [
            LlamaChatMessage.fromText(
              role: LlamaChatRole.user,
              text: 'Once upon a time',
            ),
          ],
          params: const GenerationParams(
            maxTokens: 2000,
            temp: 0,
            ignoreEos: true,
          ),
        ).collect();

        expect(result.usage!.promptTokens, greaterThan(0));
        expect(
          (
            contextSize: await engine.getContextSize(),
            loadReportContextSize: (await engine.getLoadReport())?.contextSize,
            finishReason: result.finishReason,
            totalTokens: result.usage!.totalTokens,
          ),
          (
            contextSize: capacity,
            loadReportContextSize: capacity,
            finishReason: LlamaFinishReason.length,
            totalTokens: capacity,
          ),
        );
      },
    );
  }
}
