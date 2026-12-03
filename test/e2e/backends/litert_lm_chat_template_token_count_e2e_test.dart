@TestOn('vm')
@Tags(<String>['local-only', 'e2e'])
@Timeout(Duration(minutes: 10))
library;

import 'dart:io';

import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/litert_lm/litert_lm_bundle_template.dart';
import 'package:test/test.dart';

import '../../support/suite_system_temp.dart';

/// Checks `chatTemplate().tokenCount` against the input the native runtime
/// prefills, on an existing `.litertlm` bundle such as Gemma 4, Qwen3.5 or
/// Qwen3; never downloads weights.
void main() {
  final systemTemp = useSuiteSystemTemp();
  final modelPath = Platform.environment['LITERT_LM_MODEL'];
  final skip = modelPath == null || !File(modelPath).existsSync()
      ? 'Set LITERT_LM_MODEL to an existing .litertlm model.'
      : false;

  late LlamaEngine engine;

  setUpAll(() async {
    if (skip != false) return;
    engine = LlamaEngine(LlamaBackend());
    await engine.loadModel(
      modelPath!,
      modelParams: ModelParams(
        contextSize: 1024,
        liteRtLmBackend: LiteRtLmBackendPreference.cpu,
        liteRtLmCacheDir: '${systemTemp().path}/cache',
        numberOfThreads: 2,
      ),
    );
  });

  tearDownAll(() async {
    if (skip != false) return;
    await engine.dispose();
  });

  const requests = {
    'user': [LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'hi')],
    'system and user': [
      LlamaChatMessage.fromText(
        role: LlamaChatRole.system,
        text: 'You are helpful.',
      ),
      LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'hi'),
    ],
  };

  for (final MapEntry(key: name, value: messages) in requests.entries) {
    for (final thinking in [true, false]) {
      test('counts the $name prompt the runtime prefills, '
          'thinking ${thinking ? 'on' : 'off'}', () async {
        final shown = await engine.chatTemplate(
          messages,
          enableThinking: thinking,
        );
        await engine
            .create(
              messages,
              enableThinking: thinking,
              params: const GenerationParams(maxTokens: 1, temp: 0, seed: 1),
            )
            .drain<void>();
        final prefilled =
            (await engine.getPerformanceContext())?.promptEvalTokens;

        expect(prefilled, isNotNull);
        expect(shown.tokenCount, prefilled, reason: shown.prompt);
      }, skip: skip);
    }
  }

  test(
    'counts a Gemma 4 tool response once in the prefill prompt',
    () async {
      const messages = [
        LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'Weather?'),
        LlamaChatMessage.withContent(
          role: LlamaChatRole.assistant,
          content: [
            LlamaToolCallContent(
              name: 'get_weather',
              arguments: {'city': 'Montréal'},
              rawJson: '{"city":"Montréal"}',
            ),
          ],
        ),
        LlamaChatMessage.withContent(
          role: LlamaChatRole.tool,
          content: [
            LlamaToolResultContent(
              name: 'get_weather',
              result: {'temperature_celsius': 17},
            ),
          ],
        ),
      ];
      final shown = await engine.chatTemplate(messages, enableThinking: false);
      expect('<|tool_response>'.allMatches(shown.prompt), hasLength(1));
      await engine
          .create(
            messages,
            enableThinking: false,
            params: const GenerationParams(maxTokens: 1, temp: 0, seed: 1),
          )
          .drain<void>();
      final prefilled =
          (await engine.getPerformanceContext())?.promptEvalTokens;
      expect(prefilled, isNotNull);
      expect(shown.tokenCount, prefilled, reason: shown.prompt);
    },
    skip: skip != false
        ? skip
        : RegExp(
                r'gemma[-_]?4',
                caseSensitive: false,
              ).hasMatch(modelPath!.split(Platform.pathSeparator).last) ||
              readLiteRtLmBundleMetadata(modelPath)?.isGemma4 == true
        ? false
        : 'The tool-response case requires a Gemma 4 bundle.',
  );
}
