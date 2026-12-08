@TestOn('vm && !windows')
@Tags(<String>['local-only', 'e2e'])
@Timeout(Duration(minutes: 5))
library;

import 'dart:convert';
import 'dart:io';

import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/core/template/chat_format.dart';
import 'package:test/test.dart';

import '../../support/suite_system_temp.dart';

void main() {
  final suiteTemp = useSuiteSystemTemp();
  final modelPath = Platform.environment['LITERT_LM_MODEL'];
  final skip = modelPath == null || !File(modelPath).existsSync()
      ? 'Set LITERT_LM_MODEL to the FunctionGemma mobile-actions CPU bundle.'
      : false;
  final tools = [
    ToolDefinition(
      name: 'turn_on_flashlight',
      description: 'Turns the flashlight on.',
      parameters: const [],
      handler: (_) async => null,
    ),
    ToolDefinition(
      name: 'show_map',
      description: 'Shows a location on the map.',
      parameters: [
        ToolParam.string('query', description: 'The location to search for.'),
      ],
      handler: (_) async => null,
    ),
  ];

  for (final name in [
    'mobile-actions_q8_ekv1024.litertlm',
    'functiongemma-270m-ft-mobile-actions_Google_Tensor_G5.litertlm',
  ]) {
    test('$name uses FunctionGemma for tool and plain chat', () async {
      final temp = await suiteTemp().createTemp('functiongemma_');
      final link = await Link(
        '${temp.path}/$name',
      ).create(File(modelPath!).absolute.path);
      final engine = LlamaEngine(LlamaBackend());
      addTearDown(engine.dispose);
      await engine.loadModel(
        link.path,
        modelParams: ModelParams(
          contextSize: 1024,
          numberOfThreads: 2,
          device: ComputeDevice.cpu,
          liteRtLmCacheDir: '${temp.path}/cache',
        ),
      );

      final metadata = await engine.getMetadata();
      expect(
        detectChatFormat(metadata['tokenizer.chat_template']),
        ChatFormat.functionGemma,
      );

      for (final withTools in [true, false]) {
        final choices = await engine
            .create(
              const [
                LlamaChatMessage.fromText(
                  role: LlamaChatRole.user,
                  text: 'Show me Seoul on the map.',
                ),
              ],
              params: const GenerationParams(maxTokens: 64, temp: 0, seed: 1),
              tools: withTools ? tools : null,
            )
            .expand((chunk) => chunk.choices)
            .toList();
        final content = choices
            .map((choice) => choice.delta.content)
            .nonNulls
            .join();
        final calls = choices
            .expand((choice) => choice.delta.toolCalls ?? const [])
            .toList();
        if (withTools) {
          expect(content, isEmpty);
          expect(calls, hasLength(1));
          final function = calls.single.function!;
          expect(function.name, 'show_map');
          expect(jsonDecode(function.arguments!), {'query': 'Seoul'});
          expect(choices.last.finishReason, 'tool_calls');
        } else {
          expect(content.trim(), isNotEmpty);
          expect(calls, isEmpty);
        }
      }
    }, skip: skip);
  }
}
