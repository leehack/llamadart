import 'package:genkit/genkit.dart' as genkit;
import 'package:genkit_llamadart/genkit_llamadart.dart';
import 'package:llamadart/llamadart.dart' as llama;
import 'package:test/test.dart';

import '../../../core/runtime/test_support/fake_embedding_runtime.dart';
import '../../../core/runtime/test_support/fake_runtime.dart';
import 'test_support/action_harness.dart';

void main() {
  for (final streaming in [false, true]) {
    for (final unsupported in [false, true]) {
      test(
        'generation preserves status and diagnostics (streaming: $streaming, unsupported: $unsupported)',
        () async {
          final error = unsupported
              ? _Unsupported(
                  'This runtime cannot enforce required tool choice.',
                )
              : llama.LlamaInferenceException('Inference failed.');
          final runtime = FakeRuntime()
            ..createChunks = [textChunk('partial')]
            ..createError = error;
          final plugin = LlamaDartPlugin(
            models: [testModelDefinition()],
            runtimeFactory: () => runtime,
          );
          final ai = genkit.Genkit(plugins: [plugin], isDevEnv: false);
          addTearDown(() async {
            await plugin.dispose();
            await ai.shutdown();
          });

          final genkit.GenerateResult<Object?> result;
          if (streaming) {
            final stream = ai
                .generateStream<Object?, LlamaDartGenerationConfig>(
                  model: llamaDart.model('local'),
                  prompt: 'Hello',
                );
            expect((await stream.toList()).map((chunk) => chunk.text), [
              'partial',
            ]);
            result = await stream.onResult;
          } else {
            result = await ai.generate<Object?, LlamaDartGenerationConfig>(
              model: llamaDart.model('local'),
              prompt: 'Hello',
            );
          }
          expect(result.finishReason, genkit.FinishReason.failed);
          expect(
            result.error?.status,
            unsupported ? 'UNIMPLEMENTED' : 'INTERNAL',
          );
          expect(result.error?.message, contains(error.message));
          expect(
            unsupported
                ? (result.cause as genkit.GenkitException).cause
                : result.cause,
            same(error),
          );
        },
      );
    }
  }

  final embedding = genkit.EmbedRequest(
    input: [
      genkit.DocumentData(content: [genkit.TextPart(text: 'hello')]),
    ],
  );
  for (final typed in [false, true]) {
    test('embedding preserves diagnostics (typed provider: $typed)', () async {
      final runtime = typed ? FakeEmbeddingRuntime() : FakeRuntime();
      final action = testEmbedderAction(runtime: runtime);
      final error = _Unsupported('Embedding is unavailable in this runtime.');
      runtime.embedError = error;
      await expectLater(
        action(embedding),
        throwsA(
          isA<genkit.GenkitException>()
              .having(
                (e) => e.status,
                'status',
                genkit.StatusCode.unimplemented,
              )
              .having((e) => e.message, 'message', error.message)
              .having((e) => e.cause, 'cause', same(error)),
        ),
      );

      final inferenceError = llama.LlamaInferenceException('Decode failed.');
      runtime.embedError = inferenceError;
      await expectLater(action(embedding), throwsA(same(inferenceError)));
    });
  }

  for (final modalityProbe in [false, true]) {
    test(
      'unsupported embedding probe is redacted (modality probe: $modalityProbe)',
      () async {
        final runtime = FakeEmbeddingRuntime();
        final error = _Unsupported('/private/model?token=SECRET');
        if (modalityProbe) {
          runtime.probeError = error;
        } else {
          runtime.capabilityError = error;
        }
        await expectLater(
          testEmbedderAction(runtime: runtime)(embedding),
          throwsA(
            isA<genkit.GenkitException>()
                .having(
                  (e) => e.status,
                  'status',
                  genkit.StatusCode.unimplemented,
                )
                .having(
                  (e) => e.toString(),
                  'message',
                  isNot(contains('SECRET')),
                ),
          ),
        );
      },
    );
  }
}

class _Unsupported extends llama.LlamaUnsupportedException {
  _Unsupported(super.message);
}
