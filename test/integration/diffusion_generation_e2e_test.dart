@Tags(['local-only'])
@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';

import 'package:llamadart/llamadart.dart';
import 'package:test/test.dart';

const _options = DiffusionGenerationParams(
  maxTokens: 64,
  steps: 32,
  temp: 0.7,
  topK: 40,
  seed: 42,
);

void main() {
  for (final backend in [GpuBackend.cpu, GpuBackend.metal]) {
    test(
      'LLaDA-MoE on ${backend.name} answers consistently and disposes during diffusion',
      () async {
        final model = Platform.environment['LLAMADART_DIFFUSION_MODEL']!;
        final engine = await LlamaEngine.load(
          LlamaModel(ModelSource.path(model)),
          params: ModelParams(
            contextSize: 128,
            batchSize: 128,
            microBatchSize: 128,
            preferredBackend: backend,
            numberOfThreads: 2,
            numberOfThreadsBatch: 2,
          ),
        );
        addTearDown(engine.dispose);
        final capabilities = await engine.capabilities;
        expect(capabilities.backendName?.toLowerCase(), contains(backend.name));
        expect(capabilities.supportsDiffusionGeneration, isTrue);
        final chat = await engine.chatTemplate(const [
          LlamaChatMessage.fromText(
            role: LlamaChatRole.user,
            text:
                'What is the capital of France? Answer in one short sentence.',
          ),
        ]);

        Future<String> answer() async {
          final finalUpdate = await engine
              .generateDiffusion(chat.prompt, params: _options)
              .last;
          expect(finalUpdate.isFinal, isTrue);
          return finalUpdate.text;
        }

        final first = await answer();
        expect(first.toLowerCase(), contains('paris'));
        expect(await answer(), first);

        final cancelled = await engine
            .generateDiffusion(chat.prompt, params: _options)
            .first;
        expect(cancelled.isFinal, isFalse);
        expect(await answer(), first);

        final progress = StreamIterator(
          engine.generateDiffusion(chat.prompt, params: _options),
        );
        try {
          expect(await progress.moveNext(), isTrue);
          expect(progress.current.isFinal, isFalse);
          await engine.dispose();
        } finally {
          await progress.cancel();
        }
      },
      skip:
          !Platform.isMacOS ||
              Platform.environment['LLAMADART_DIFFUSION_MODEL'] == null
          ? 'Set LLAMADART_DIFFUSION_MODEL to LLaDA-MoE-7B-A1B-Instruct Q2_K on macOS'
          : false,
      timeout: const Timeout(Duration(minutes: 3)),
    );
  }
}
