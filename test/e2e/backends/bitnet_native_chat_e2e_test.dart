@TestOn('vm')
@Tags(['local-only', 'e2e'])
@Timeout(Duration(minutes: 10))
library;

import 'dart:io';

import 'package:llamadart/llamadart.dart';
import 'package:test/test.dart';

import '../../support/suite_system_temp.dart';

const _capital = 'What is the capital of France? Give only the city name.';
const _math = 'What is 17 + 25? Give only the number.';
const _primes = [
  LlamaChatMessage.fromText(
    role: LlamaChatRole.system,
    text: 'You are a helpful, concise assistant.',
  ),
  LlamaChatMessage.fromText(
    role: LlamaChatRole.user,
    text: 'List the first five prime numbers separated by commas.',
  ),
];
const _sky = 'Explain in two short sentences why the sky appears blue.';
const _greedy = GenerationParams(
  temp: 0,
  topK: 1,
  topP: 1,
  penalty: 1,
  seed: 1,
  maxTokens: 32,
  topLogprobs: 0,
);

void main() {
  useSuiteSystemTemp();
  final env = Platform.environment;
  final model = env['LLAMADART_BITNET_MODEL'];
  final stale = env['LLAMADART_BITNET_STALE_MODEL'];
  final backend = env['LLAMADART_BITNET_BACKEND'] ?? 'cpu';

  Future<LlamaEngine> load(String path, {required String? activation}) async {
    final metal = switch (backend) {
      'cpu' => false,
      'metal' => true,
      _ => throw ArgumentError.value(backend, 'backend', 'Use cpu or metal.'),
    };
    final engine = await LlamaEngine.load(
      LlamaModel(ModelSource.path(path)),
      params: ModelParams(
        contextSize: 2048,
        gpuLayers: metal ? 99 : 0,
        preferredBackend: metal ? GpuBackend.metal : GpuBackend.cpu,
        numberOfThreads: 2,
        numberOfThreadsBatch: 2,
      ),
    );
    addTearDown(engine.dispose);
    expect(await engine.getBackendName(), metal ? 'Metal' : 'CPU');
    expect(await engine.getResolvedGpuLayers(), metal ? greaterThan(0) : 0);
    final metadata = await engine.getMetadata();
    expect(metadata['general.architecture'], 'bitnet');
    expect(metadata['bitnet.hidden_activation'], activation);
    return engine;
  }

  test(
    'BitNet 2B4T renders chat and ends greedy generation',
    () async {
      final engine = await load(model!, activation: 'relu2');
      final cases = [
        (
          _user(_capital),
          'User: $_capital<|eot_id|>Assistant: ',
          'Paris',
          [60704],
        ),
        (_user(_math), 'User: $_math<|eot_id|>Assistant: ', '42', [2983]),
        (
          _primes,
          'System: You are a helpful, concise assistant.<|eot_id|>'
              'User: List the first five prime numbers separated by commas.'
              '<|eot_id|>Assistant: ',
          '2, 3, 5, 7, 11',
          [17, 11, 220, 18, 11, 220, 20, 11, 220, 22, 11, 220, 806],
        ),
      ];
      for (final (messages, prompt, answer, tokenIds) in cases) {
        final rendered = await engine.chatTemplate(messages);
        expect(rendered.format, ChatFormat.contentOnly.index);
        expect(rendered.prompt, prompt);
        final response = await engine.complete(messages, params: _greedy);
        expect(response.text, answer);
        expect(response.finishReason, LlamaFinishReason.stop);
        expect(
          response.logprobs!.map((entry) => entry.sampled.token),
          tokenIds,
        );
      }

      final prose = await engine.complete(
        _user(_sky),
        params: _greedy.copyWith(maxTokens: 48),
      );
      expect(prose.text, contains('scatter sunlight'));
      expect(prose.finishReason, LlamaFinishReason.stop);
    },
    skip: model == null ? 'Set LLAMADART_BITNET_MODEL to a TQ2_0 GGUF.' : false,
  );

  test(
    'BitNet 2B4T without the activation metadata gives degraded answers',
    () async {
      final engine = await load(stale!, activation: null);
      final capital = await engine.complete(_user(_capital), params: _greedy);
      expect(capital.text, isNot('Paris'));
      expect(capital.finishReason, LlamaFinishReason.length);

      final primes = await engine.complete(_primes, params: _greedy);
      expect(primes.text, isNot('2, 3, 5, 7, 11'));

      final prose = await engine.complete(
        _user(_sky),
        params: _greedy.copyWith(maxTokens: 48),
      );
      expect(prose.finishReason, LlamaFinishReason.length);
    },
    skip: stale == null
        ? 'Set LLAMADART_BITNET_STALE_MODEL to the metadata-stripped GGUF.'
        : false,
  );
}

List<LlamaChatMessage> _user(String text) => [
  LlamaChatMessage.fromText(role: LlamaChatRole.user, text: text),
];
