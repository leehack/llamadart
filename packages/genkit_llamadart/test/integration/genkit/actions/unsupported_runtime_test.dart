import 'package:genkit/genkit.dart' as genkit;
import 'package:genkit_llamadart/genkit_llamadart.dart';
import 'package:llamadart/llamadart.dart' as llama;
import 'package:test/test.dart';

import '../../../core/runtime/test_support/fake_embedding_runtime.dart';
import '../../../core/runtime/test_support/fake_runtime.dart';
import 'test_support/action_harness.dart';

const _hint =
    'Read LlamaDartErrorCause.exception on GenkitException.cause for the original error.';

void main() {
  for (final streaming in [false, true]) {
    for (final unsupported in [false, true]) {
      test(
        'generation preserves status and diagnostics (streaming: $streaming, unsupported: $unsupported)',
        () async {
          final error = unsupported
              ? _Unsupported(
                  'Unsupported adapter /private/models/adapter.gguf?token=fixture-token.',
                )
              : llama.LlamaInferenceException(
                  'Inference failed.',
                  'Runtime diagnostic detail.',
                );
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
            unsupported ? 'UNIMPLEMENTED' : 'UNKNOWN',
          );
          final failure = result.cause! as genkit.GenkitException;
          expect(failure.cause, _causeOf(error));
          expect(failure.details, isNull);
          final expectedType = unsupported
              ? isA<llama.LlamaUnsupportedException>()
              : isA<llama.LlamaInferenceException>();
          expect(result.cause, expectedType);
          expect(failure.toString(), endsWith(_hint));
          for (final summary in [failure.message, failure.cause.toString()]) {
            expect(summary, isNot(contains(_hint)));
          }
          for (final formatted in [
            result.error!.message,
            failure.message,
            failure.cause.toString(),
            failure.toString(),
          ]) {
            expect(formatted, isNot(contains(error.message)));
            expect(formatted, isNot(contains('Runtime diagnostic detail.')));
          }
        },
      );
    }
  }

  test('original stack is in-process only', () async {
    final original = _Unsupported('Unsupported runtime.');
    const stackText = 'private stack marker';
    final originalStack = StackTrace.fromString(stackText);
    final runtime = _RefusingRuntime(original, originalStack);
    final action = testModelAction(runtime: runtime);
    try {
      await action(
        genkit.ModelRequest(
          messages: [
            genkit.Message(
              role: genkit.Role.user,
              content: [genkit.TextPart(text: 'hello')],
            ),
          ],
        ),
      );
      fail('Expected an unsupported runtime error.');
    } on genkit.GenkitException catch (error, thrownStack) {
      expect(error.stackTrace, same(originalStack));
      expect(thrownStack.toString(), isNot(contains(stackText)));
      expect(error.toString(), isNot(contains(stackText)));
    }
  });

  final embedding = genkit.EmbedRequest(
    input: [
      genkit.DocumentData(content: [genkit.TextPart(text: 'hello')]),
    ],
  );
  for (final typed in [false, true]) {
    test('embedding preserves diagnostics (typed provider: $typed)', () async {
      final runtime = typed ? FakeEmbeddingRuntime() : FakeRuntime();
      final plugin = LlamaDartPlugin(
        models: [testModelDefinition()],
        runtimeFactory: () => runtime,
      );
      final ai = genkit.Genkit(plugins: [plugin], isDevEnv: false);
      addTearDown(() async {
        await plugin.dispose();
        await ai.shutdown();
      });
      final error = _Unsupported(
        'Embedding refused /private/models/adapter.gguf.',
      );
      runtime.embedError = error;
      Future<List<genkit.Embedding>> embed() => ai.embed(
        embedder: llamaDart.embedder('local'),
        document: embedding.input.single,
      );

      try {
        await embed();
        fail('Expected a typed unsupported exception from ai.embed.');
      } on llama.LlamaUnsupportedException catch (caught) {
        final failure = caught as genkit.GenkitException;
        expect(failure.status, genkit.StatusCode.unimplemented);
        expect(
          failure.message,
          isNot(contains('/private/models/adapter.gguf')),
        );
        expect(failure.cause, _causeOf(error));
      }

      final inferenceError = llama.LlamaInferenceException('Decode failed.');
      runtime.embedError = inferenceError;
      await expectLater(
        embed(),
        throwsA(
          isA<llama.LlamaInferenceException>().having(
            (error) => (error as genkit.GenkitException).cause,
            'cause',
            _causeOf(inferenceError),
          ),
        ),
      );
    });
  }

  for (final (modalityProbe, message) in [
    (false, 'LlamaRuntimeCapabilityProvider'),
    (true, 'Unable to verify embedding modalities.'),
  ]) {
    test(
      'sanitized state probe retains its diagnostic (modality: $modalityProbe)',
      () async {
        final runtime = FakeEmbeddingRuntime();
        final error = StateError('/private/model?token=SECRET');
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
                  (failure) => failure.status,
                  'status',
                  genkit.StatusCode.unknown,
                )
                .having(
                  (failure) => failure.message,
                  'safe diagnostic',
                  contains(message),
                )
                .having((failure) => failure.cause, 'cause', isNull)
                .having(
                  (failure) => failure.toString(),
                  'redaction and no hint without a cause',
                  allOf(isNot(contains('SECRET')), isNot(contains(_hint))),
                ),
          ),
        );
      },
    );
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

Matcher _causeOf(llama.LlamaException expected) => isA<LlamaDartErrorCause>()
    .having((cause) => cause.exception, 'exception', same(expected))
    .having(
      (cause) => cause.toString(),
      'safe text',
      isNot(contains(expected.message)),
    );

class _Unsupported extends llama.LlamaUnsupportedException {
  _Unsupported(super.message);
}

class _RefusingRuntime extends FakeRuntime {
  _RefusingRuntime(this.error, this.stack);
  final Object error;
  final StackTrace stack;

  @override
  Future<void> initialize(LlamaModelDefinition definition) =>
      Future<void>.error(error, stack);
}
