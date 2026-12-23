import 'package:genkit/genkit.dart';
import 'package:genkit_llamadart/genkit_llamadart.dart';
import 'package:llamadart/llamadart.dart' as llama;
import 'package:schemantic/schemantic.dart';
import 'package:test/test.dart';

import '../../../core/runtime/test_support/fake_runtime.dart';
import 'test_support/action_harness.dart';

void main() {
  for (final error in [
    llama.LlamaInferenceException('Inference failed.'),
    llama.LlamaArgumentException('Invalid runtime input.'),
    llama.LlamaModelException('Model failed to load.'),
    llama.LlamaStateException('Runtime is unavailable.'),
  ]) {
    for (final partial in [false, true]) {
      test(
        'default retry runs once on ${error.runtimeType} (partial: $partial)',
        () async {
          final runtime = FakeRuntime()
            ..createChunks = [if (partial) textChunk('Hello ')]
            ..createError = error;
          final ai = _genkit(runtime);
          final stream = ai.generateStream<Object?, LlamaDartGenerationConfig>(
            model: llamaDart.model('local'),
            prompt: 'Hello',
            use: [retry(initialDelay: Duration.zero, maxDelay: Duration.zero)],
          );

          final chunks = await stream.toList();
          final result = await stream.onResult;
          expect(
            chunks.map((chunk) => chunk.text),
            partial ? ['Hello '] : isEmpty,
          );
          expect(runtime.createCallCount, 1);
          expect(result.error?.status, 'UNKNOWN');
        },
      );
    }
  }

  test('default retry runs model initialization once', () async {
    final runtime = FakeRuntime()
      ..initializeError = llama.LlamaModelException('Model failed to load.');
    final ai = _genkit(runtime);
    final result = await ai.generate(
      model: llamaDart.model('local'),
      prompt: 'Hello',
      use: [retry(initialDelay: Duration.zero, maxDelay: Duration.zero)],
    );

    expect(runtime.initializeCount, 1);
    expect(runtime.createCallCount, 0);
    expect(result.error?.status, 'UNKNOWN');
  });

  test('retryTools runs a tool with a failing embedder once', () async {
    final runtime = FakeRuntime()
      ..createChunks = [
        toolCallChunk(
          id: 'lookup-1',
          name: 'lookup',
          arguments: '{"text":"hello"}',
        ),
      ]
      ..embedError = llama.LlamaInferenceException('Embedding failed.');
    final ai = _genkit(runtime);
    var toolCalls = 0;
    final tool = ai.defineTool<Map<String, dynamic>, String>(
      name: 'lookup',
      description: 'Look up text using the embedder.',
      inputSchema: SchemanticType.from(
        jsonSchema: {
          'type': 'object',
          'properties': {
            'text': {'type': 'string'},
          },
          'required': ['text'],
        },
        parse: (value) => (value as Map).cast<String, dynamic>(),
      ),
      outputSchema: SchemanticType.string(),
      fn: (input, _) async {
        toolCalls++;
        await ai.embed(
          embedder: llamaDart.embedder('local'),
          document: DocumentData(
            content: [TextPart(text: input['text'] as String)],
          ),
        );
        return ToolResult.response('result');
      },
    );
    final result = await ai.generate(
      model: llamaDart.model('local'),
      prompt: 'Hello',
      tools: [tool],
      use: [
        retry(
          retryTools: true,
          initialDelay: Duration.zero,
          maxDelay: Duration.zero,
        ),
      ],
    );

    expect(toolCalls, 1);
    expect(runtime.embedBatchCallCount, 1);
    expect(result.finishReason, FinishReason.failed);
    final toolFailure = result.cause! as GenkitException;
    expect(toolFailure.status, StatusCode.internal);
    expect((toolFailure.cause! as GenkitException).status, StatusCode.unknown);
  });

  test('retry can explicitly opt in to UNKNOWN', () async {
    final runtime = FakeRuntime()
      ..createError = llama.LlamaInferenceException('Inference failed.');
    final ai = _genkit(runtime);
    final result = await ai.generate(
      model: llamaDart.model('local'),
      prompt: 'Hello',
      use: [
        retry(
          statuses: [StatusCode.unknown],
          maxRetries: 2,
          initialDelay: Duration.zero,
          maxDelay: Duration.zero,
        ),
      ],
    );

    expect(runtime.createCallCount, 3);
    expect(result.error?.status, 'UNKNOWN');
  });
}

Genkit _genkit(FakeRuntime runtime) {
  final plugin = LlamaDartPlugin(
    models: [testModelDefinition()],
    runtimeFactory: () => runtime,
  );
  final ai = Genkit(plugins: [plugin], isDevEnv: false);
  addTearDown(() async {
    await plugin.dispose();
    await ai.shutdown();
  });
  return ai;
}
