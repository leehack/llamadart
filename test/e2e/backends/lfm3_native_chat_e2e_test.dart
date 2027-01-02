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

const _greedy = GenerationParams(
  temp: 0,
  topK: 1,
  topP: 1,
  penalty: 1,
  seed: 1,
  maxTokens: 256,
);
const _headline = 'MEN WALK ON MOON';
const _transcript =
    'And so, my fellow Americans, ask not what your country can do for you. '
    'Ask what you can do for your country.';
const _imageSha =
    '2dff664c0c8aaea18aff8cbe7e868845b775e90cdd7a0bac98df709b131deaa3';

void main() {
  useSuiteSystemTemp();
  final env = Platform.environment;
  const modelVariable = 'LLAMADART_LFM3_MODEL';
  final model = env[modelVariable];
  final backend = env['LLAMADART_LFM3_BACKEND'] ?? 'cpu';

  Future<LlamaEngine> load(String model, {String? projector}) async {
    final metal = switch (backend) {
      'cpu' => false,
      'metal' => true,
      _ => throw ArgumentError.value(backend, 'backend', 'Use cpu or metal.'),
    };
    final engine = await LlamaEngine.load(
      LlamaModel(
        ModelSource.path(model),
        projector: projector == null ? null : ModelSource.path(projector),
      ),
      params: ModelParams(
        contextSize: 4096,
        gpuLayers: metal ? 99 : 0,
        preferredBackend: metal ? GpuBackend.metal : GpuBackend.cpu,
        numberOfThreads: 2,
        numberOfThreadsBatch: 2,
      ),
    );
    addTearDown(engine.dispose);
    expect(await engine.getBackendName(), metal ? 'Metal' : 'CPU');
    expect(await engine.getResolvedGpuLayers(), metal ? greaterThan(0) : 0);
    return engine;
  }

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
        engine = await load(model);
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

      test('parses the generated XML weather call with both parsers', () {
        return _expectXmlWeatherCall(engine);
      });

      test('generates a schema-constrained object', () {
        return _expectCapitalJson(engine);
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
  const omniModelVariable = 'LLAMADART_LFM3_OMNI_MODEL';
  const omniProjectorVariable = 'LLAMADART_LFM3_OMNI_MMPROJ';
  const omniAudioVariable = 'LLAMADART_LFM3_OMNI_AUDIO';
  final omniModel = env[omniModelVariable];
  final omniProjector = env[omniProjectorVariable];
  final omniAudio = env[omniAudioVariable];
  test(
    'LFM3-VL-2B reads the newspaper headline with its projector',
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
      await _expectSha256(image!, _imageSha);
      final engine = await load(visionModel, projector: projector);
      expect(await engine.supportsVision, isTrue);
      final messages = await _imagePrompt(image);
      final defaultPrompt = await engine.chatTemplate(messages);
      expect(defaultPrompt.prompt.trimRight(), endsWith('<think>'));
      final thought = await engine.complete(messages, params: _greedy);
      expect(thought.thinking.trim(), isNotEmpty);
      expect(thought.finishReason, LlamaFinishReason.length);
      expect(thought.text.toUpperCase(), isNot(contains(_headline)));

      final answer = await engine.complete(
        messages,
        params: _greedy,
        enableThinking: false,
      );
      expect(answer.thinking, isEmpty);
      expect(answer.text, 'The headline reads "MEN WALK ON MOON".');
      expect(answer.finishReason, LlamaFinishReason.stop);

      await _expectXmlWeatherCall(engine);
      await _expectCapitalJson(engine);

      await engine.unloadMultimodalProjector();
      expect(await engine.supportsVision, isFalse);
      await expectLater(
        engine.complete(messages, params: _greedy),
        throwsA(isA<LlamaUnsupportedException>()),
      );
    },
    skip: visionModel == null && projector == null
        ? 'Set $visionModelVariable, $projectorVariable and $imageVariable.'
        : false,
  );

  group(
    'LFM3-Omni-2B',
    () {
      late LlamaEngine engine;
      late List<LlamaChatMessage> imageMessages;
      late List<LlamaChatMessage> audioMessages;

      setUpAll(() async {
        expect(omniModel, isNotNull, reason: 'Set $omniModelVariable.');
        expect(omniProjector, isNotNull, reason: 'Set $omniProjectorVariable.');
        expect(image, isNotNull, reason: 'Set $imageVariable.');
        expect(omniAudio, isNotNull, reason: 'Set $omniAudioVariable.');
        await _expectSha256(
          omniModel!,
          '9f8d30e9d4fd7a9349d586e077988229b3ca0a0e4ad730897563d1eccc9893e2',
        );
        await _expectSha256(
          omniProjector!,
          '8a25f9d1931244429de404fccacfb7fb933970a36aa5688d2f5069f29c6b27b1',
        );
        await _expectSha256(image!, _imageSha);
        await _expectSha256(
          omniAudio!,
          '59dfb9a4acb36fe2a2affc14bacbee2920ff435cb13cc314a08c13f66ba7860e',
        );
        engine = await load(omniModel, projector: omniProjector);
        expect(await engine.supportsVision, isTrue);
        expect(await engine.supportsAudio, isTrue);
        imageMessages = await _imagePrompt(image);
        audioMessages = [
          LlamaChatMessage.withContent(
            role: LlamaChatRole.user,
            content: [
              LlamaAudioContent(bytes: await File(omniAudio).readAsBytes()),
              const LlamaTextContent('Perform ASR in English.'),
            ],
          ),
        ];
      });

      test('answers with either thinking setting', () async {
        final arithmetic = _user('What is 17 + 25? Give only the number.');
        final defaultPrompt = await engine.chatTemplate(arithmetic);
        expect(defaultPrompt.prompt.trimRight(), endsWith('<think>'));
        final defaultAnswer = await engine.complete(
          arithmetic,
          params: _greedy,
        );
        expect(defaultAnswer.thinking, isEmpty);
        expect(defaultAnswer.text, '42');
        expect(defaultAnswer.finishReason, LlamaFinishReason.stop);

        final noThinkingPrompt = await engine.chatTemplate(
          arithmetic,
          enableThinking: false,
        );
        expect(
          noThinkingPrompt.prompt.trimRight(),
          endsWith('<think></think>'),
        );
        final answer = await engine.complete(
          arithmetic,
          params: _greedy,
          enableThinking: false,
        );
        expect(answer.thinking, isEmpty);
        expect(answer.text, '42');
        expect(answer.finishReason, LlamaFinishReason.stop);

        final geography = await engine.complete(
          _user('What is the capital of France? Give only the city name.'),
          params: _greedy,
          enableThinking: false,
        );
        expect(geography.text, 'Paris');
        expect(geography.finishReason, LlamaFinishReason.stop);
      });

      test('parses the generated XML weather call with both parsers', () {
        return _expectXmlWeatherCall(engine);
      });

      test('generates a schema-constrained object', () {
        return _expectCapitalJson(engine);
      });

      test(
        'reads images and audio and refuses both after projector unload',
        () async {
          for (final enableThinking in [true, false]) {
            final ocr = await engine.complete(
              imageMessages,
              params: _greedy,
              enableThinking: enableThinking,
            );
            expect(ocr.text, contains(_headline));
            expect(ocr.thinking, isEmpty);
            expect(ocr.finishReason, LlamaFinishReason.stop);

            final asr = await engine.complete(
              audioMessages,
              params: _greedy,
              enableThinking: enableThinking,
            );
            expect(
              asr.text,
              anyOf(
                _transcript,
                _transcript.replaceFirst('. Ask what', ', ask what'),
              ),
            );
            expect(asr.thinking, isEmpty);
            expect(asr.finishReason, LlamaFinishReason.stop);
          }
          await engine.unloadMultimodalProjector();
          expect(await engine.supportsVision, isFalse);
          expect(await engine.supportsAudio, isFalse);
          for (final messages in [imageMessages, audioMessages]) {
            await expectLater(
              engine.complete(messages, params: _greedy),
              throwsA(isA<LlamaUnsupportedException>()),
            );
          }
        },
      );
    },
    skip: omniModel == null && omniProjector == null && omniAudio == null
        ? 'Set $omniModelVariable, $omniProjectorVariable, $imageVariable '
              'and $omniAudioVariable.'
        : false,
  );
}

List<LlamaChatMessage> _user(String text) => [
  LlamaChatMessage.fromText(role: LlamaChatRole.user, text: text),
];

Future<List<LlamaChatMessage>> _imagePrompt(String image) async => [
  LlamaChatMessage.withContent(
    role: LlamaChatRole.user,
    content: [
      LlamaImageContent(bytes: await File(image).readAsBytes()),
      const LlamaTextContent('What is the headline of this newspaper?'),
    ],
  ),
];

Future<void> _expectXmlWeatherCall(LlamaEngine engine) async {
  final messages = _user('Use get_weather to check the weather in Paris.');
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
  final parsed = ChatTemplateEngine.parseRendered(rendered, raw, tools: tools);
  final call = parsed.toolCalls.single.function!;
  expect(call.name, streamed.toolCalls.single.name);
  expect(jsonDecode(call.arguments!), streamed.toolCalls.single.arguments);
}

Future<void> _expectCapitalJson(LlamaEngine engine) async {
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
}

Future<void> _expectSha256(String path, String expected) async {
  final file = File(path);
  final digest = await sha256.bind(file.openRead()).first;
  expect(digest.toString(), expected, reason: file.uri.pathSegments.last);
}
