@TestOn('vm')
@Tags(['local-only', 'e2e'])
@Timeout(Duration(minutes: 10))
library;

import 'dart:convert';
import 'dart:io';

import 'package:llamadart/llamadart.dart';
import 'package:test/test.dart';

import '../../support/suite_system_temp.dart';

/// LFM3-1.7B with tools under `ToolChoice.none` and `auto` against
/// llama-server 1579b025: the same prompt and the same greedy reply; see
/// test/fixtures/qwen_xml_none_tools_upstream.md.
void main() {
  useSuiteSystemTemp();
  const variable = 'LLAMADART_LFM3_MODEL';
  final path = Platform.environment[variable];
  final fixture =
      jsonDecode(
            File(
              'test/fixtures/qwen_xml_none_tools_real_model_upstream.json',
            ).readAsStringSync(),
          )
          as Map<String, dynamic>;
  final tools = [
    ToolDefinition(
      name: 'tool_search',
      description: 'Search for tools',
      parameters: [ToolParam.string('query', required: true)],
    ),
    ToolDefinition(
      name: 'buy',
      description: 'Buy an item',
      parameters: [
        ToolParam.string('id', required: true),
        ToolParam.integer('qty', required: true),
      ],
    ),
  ];

  test('declares the upstream tools', () {
    expect([for (final tool in tools) tool.toJson()], fixture['tools']);
  });

  test('matches llama-server prompts and greedy replies', () async {
    if (path == null || !File(path).existsSync()) {
      markTestSkipped(
        'Set $variable to ${(fixture['model'] as Map)['file']}; no download.',
      );
      return;
    }
    final engine = LlamaEngine(LlamaBackend());
    addTearDown(engine.dispose);
    await engine.loadModel(
      path,
      modelParams: const ModelParams(
        contextSize: 4096,
        gpuLayers: 0,
        numberOfThreads: 2,
        numberOfThreadsBatch: 2,
      ),
    );
    final sampling = fixture['sampling'] as Map<String, dynamic>;
    for (final step
        in (fixture['steps'] as List).cast<Map<String, dynamic>>()) {
      final reason = step['name'] as String;
      final choice = ToolChoice.values.byName(step['tool_choice'] as String);
      final messages = [
        LlamaChatMessage.fromText(
          role: LlamaChatRole.user,
          text: (step['messages'] as List).first['content'] as String,
        ),
      ];
      final rendered = await engine.chatTemplate(
        messages,
        tools: tools,
        toolChoice: choice,
        enableThinking: false,
      );
      expect(rendered.prompt, step['prompt'], reason: reason);

      final chunks = await engine
          .create(
            messages,
            tools: tools,
            toolChoice: choice,
            enableThinking: false,
            params: GenerationParams(
              temp: 0,
              seed: sampling['seed'] as int,
              maxTokens: sampling['max_tokens'] as int,
            ),
          )
          .toList();
      expect(
        [
          for (final chunk in chunks)
            for (final call in chunk.choices.single.delta.toolCalls ?? const [])
              {
                'name': call.function!.name,
                'arguments': jsonDecode(call.function!.arguments!),
              },
        ],
        step['tool_calls'],
        reason: reason,
      );
      expect(
        chunks.map((chunk) => chunk.choices.single.delta.content ?? '').join(),
        step['content'],
        reason: reason,
      );
    }
  });
}
