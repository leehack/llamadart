@TestOn('vm')
@Tags(['local-only', 'e2e'])
@Timeout(Duration(minutes: 10))
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:llamadart/llamadart.dart';
import 'package:test/test.dart';

import '../../support/suite_system_temp.dart';

const _modelParams = ModelParams(
  contextSize: 4096,
  gpuLayers: 0,
  preferredBackend: GpuBackend.cpu,
  numberOfThreads: 2,
  numberOfThreadsBatch: 2,
);
const _greedy = GenerationParams(temp: 0, penalty: 1, seed: 1, maxTokens: 256);

void main() {
  useSuiteSystemTemp();
  final env = Platform.environment;
  const modelVariable = 'LLAMADART_LFM3_MODEL';
  final model = env[modelVariable];

  group(
    'LFM3-1.7B',
    () {
      late LlamaEngine engine;

      setUpAll(() async {
        expect(model, isNotNull, reason: 'Set $modelVariable.');
        await _expectSha256(
          model!,
          '3793e1e6e2266919d6e015287221b41100175a98eddaba92e111aed3b05c93c4',
        );
        engine = await LlamaEngine.load(
          LlamaModel(ModelSource.path(model)),
          params: _modelParams,
        );
        addTearDown(engine.dispose);
        expect(await engine.getBackendName(), 'CPU');
      });

      test('answers with thinking on by default and off on request', () async {
        final arithmetic = _user('What is 17 + 25? Give only the number.');
        final defaultPrompt = await engine.chatTemplate(arithmetic);
        expect(defaultPrompt.prompt.trimRight(), endsWith('<think>'));
        final thought = await engine.complete(arithmetic, params: _greedy);
        expect(thought.thinking.trim(), isNotEmpty);
        expect(thought.text.trim(), '42');
        expect(thought.finishReason, LlamaFinishReason.stop);

        final geography = _user(
          'What is the capital of France? Give only the city name.',
        );
        final noThinkingPrompt = await engine.chatTemplate(
          geography,
          enableThinking: false,
        );
        expect(
          noThinkingPrompt.prompt.trimRight(),
          endsWith('<think></think>'),
        );
        final answer = await engine.complete(
          geography,
          params: _greedy,
          enableThinking: false,
        );
        expect(answer.thinking, isEmpty);
        // llama-server preserves the unmatched close tag in visible content.
        expect(answer.text, 'Paris</think>Paris');
        expect(answer.finishReason, LlamaFinishReason.stop);
      });

      test('parses the generated XML weather call with both parsers', () async {
        final messages = _user(
          'Use get_weather to check the weather in Paris.',
        );
        final tools = [
          ToolDefinition(
            name: 'get_weather',
            description: 'Get the current weather in a city.',
            parameters: [ToolParam.string('city', required: true)],
          ),
        ];
        final rendered = await engine.chatTemplate(
          messages,
          tools: tools,
          enableThinking: false,
        );
        final streamed = await engine
            .create(
              messages,
              tools: tools,
              enableThinking: false,
              params: _greedy.copyWith(topLogprobs: 0),
            )
            .collect();
        expect(streamed.finishReason, LlamaFinishReason.toolCalls);
        expect(streamed.text, isEmpty);
        expect(streamed.toolCalls.single.name, 'get_weather');
        expect(streamed.toolCalls.single.arguments, {'city': 'Paris'});

        final raw = utf8.decode([
          for (final token in streamed.logprobs!) ...token.sampled.bytes,
        ]);
        expect(raw, contains('<tool_call>'));
        final parsed = ChatTemplateEngine.parseRendered(
          rendered,
          raw,
          tools: tools,
        );
        final call = parsed.toolCalls.single.function!;
        expect(call.name, streamed.toolCalls.single.name);
        expect(
          jsonDecode(call.arguments!),
          streamed.toolCalls.single.arguments,
        );
      });

      test('generates a schema-constrained object', () async {
        final answer = await engine.complete(
          _user('What is the capital of France? Return the city in JSON.'),
          enableThinking: false,
          params: _greedy,
          responseFormat: const {
            'type': 'json_schema',
            'json_schema': {
              'schema': {
                'type': 'object',
                'properties': {
                  'capital': {'type': 'string'},
                },
                'required': ['capital'],
                'additionalProperties': false,
              },
            },
          },
        );
        expect(answer.finishReason, LlamaFinishReason.stop);
        expect(jsonDecode(answer.text), {'capital': 'Paris'});
      });
    },
    skip: model == null
        ? 'Set $modelVariable to the pinned Q4_K_M GGUF.'
        : false,
  );

  const visionModelVariable = 'LLAMADART_LFM3_VL_MODEL';
  const projectorVariable = 'LLAMADART_LFM3_VL_MMPROJ';
  const imageVariable = 'LLAMADART_LFM3_VL_IMAGE';
  final visionModel = env[visionModelVariable];
  final projector = env[projectorVariable];
  final image = env[imageVariable];
  test(
    'LFM3-VL-2B reads the newspaper headline with its CPU projector',
    () async {
      expect(visionModel, isNotNull, reason: 'Set $visionModelVariable.');
      expect(projector, isNotNull, reason: 'Set $projectorVariable.');
      expect(image, isNotNull, reason: 'Set $imageVariable.');
      await _expectSha256(
        visionModel!,
        '56dac2e192ff0d9ab8507f4f1aeb4aed0463449bbbefaac79497f041c95f21eb',
      );
      await _expectSha256(
        projector!,
        'c5c5b58d544a18da919172d2d0368090ea1a4a351b6feb7f8a326a264a5918ab',
      );
      await _expectSha256(
        image!,
        '2dff664c0c8aaea18aff8cbe7e868845b775e90cdd7a0bac98df709b131deaa3',
      );
      final engine = await LlamaEngine.load(
        LlamaModel(
          ModelSource.path(visionModel),
          projector: ModelSource.path(projector),
        ),
        params: _modelParams,
      );
      addTearDown(engine.dispose);
      expect(await engine.getBackendName(), 'CPU');
      expect(await engine.supportsVision, isTrue);
      final messages = [
        LlamaChatMessage.withContent(
          role: LlamaChatRole.user,
          content: [
            LlamaImageContent(bytes: await File(image).readAsBytes()),
            const LlamaTextContent('What is the headline of this newspaper?'),
          ],
        ),
      ];
      final defaultPrompt = await engine.chatTemplate(messages);
      expect(defaultPrompt.prompt.trimRight(), endsWith('<think>'));
      final thought = await engine.complete(messages, params: _greedy);
      expect(thought.thinking.trim(), isNotEmpty);
      expect(thought.text, isEmpty);
      expect(thought.finishReason, LlamaFinishReason.length);

      final answer = await engine.complete(
        messages,
        params: _greedy,
        enableThinking: false,
      );
      expect(answer.thinking, isEmpty);
      expect(answer.text, 'The headline reads "MEN WALK ON MOON".');
      expect(answer.finishReason, LlamaFinishReason.stop);

      await engine.unloadMultimodalProjector();
      expect(await engine.supportsVision, isFalse);
      await expectLater(
        engine.complete(messages, params: _greedy),
        throwsA(isA<LlamaUnsupportedException>()),
      );
    },
    skip: visionModel == null && projector == null && image == null
        ? 'Set $visionModelVariable, $projectorVariable and $imageVariable.'
        : false,
  );
}

List<LlamaChatMessage> _user(String text) => [
  LlamaChatMessage.fromText(role: LlamaChatRole.user, text: text),
];

Future<void> _expectSha256(String path, String expected) async {
  final file = File(path);
  final digest = await sha256.bind(file.openRead()).first;
  expect(digest.toString(), expected, reason: file.uri.pathSegments.last);
}
