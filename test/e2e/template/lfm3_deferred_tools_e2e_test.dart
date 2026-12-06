@TestOn('vm')
@Tags(['local-only', 'e2e'])
@Timeout(Duration(minutes: 10))
library;

import 'dart:convert';
import 'dart:io';

import 'package:llamadart/llamadart.dart';
import 'package:test/test.dart';

import '../../support/suite_system_temp.dart';

/// LFM3-1.7B with a deferred tool against llama-server 1579b025: the same
/// prompt and the same greedy reply. The model does not call the revealed
/// tool at temperature 0 on either runtime; see
/// test/fixtures/lfm3_deferred_tools_upstream.md.
void main() {
  useSuiteSystemTemp();
  const variable = 'LLAMADART_LFM3_MODEL';
  final path = Platform.environment[variable];
  final fixture =
      jsonDecode(
            File(
              'test/fixtures/lfm3_deferred_tools_real_model_upstream.json',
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
      deferLoading: true,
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
    final steps = (fixture['steps'] as List).cast<Map<String, dynamic>>();
    final user = LlamaChatMessage.fromText(
      role: LlamaChatRole.user,
      text: (steps.first['messages'] as List).first['content'] as String,
    );
    var messages = [user];
    for (final step in steps) {
      final rendered = await engine.chatTemplate(
        messages,
        tools: tools,
        enableThinking: false,
      );
      expect(rendered.prompt, step['prompt'], reason: step['name'] as String);

      final chunks = await engine
          .create(
            messages,
            tools: tools,
            enableThinking: false,
            params: GenerationParams(
              temp: 0,
              seed: sampling['seed'] as int,
              maxTokens: sampling['max_tokens'] as int,
            ),
          )
          .toList();
      final calls = [
        for (final chunk in chunks) ...?chunk.choices.single.delta.toolCalls,
      ];
      expect(
        [
          for (final call in calls)
            {
              'name': call.function!.name,
              'arguments': jsonDecode(call.function!.arguments!),
            },
        ],
        step['tool_calls'],
        reason: step['name'] as String,
      );
      expect(
        chunks.map((chunk) => chunk.choices.single.delta.content ?? '').join(),
        step['content'],
      );

      final call = calls.single;
      messages = [
        user,
        LlamaChatMessage.withContent(
          role: LlamaChatRole.assistant,
          content: [
            LlamaToolCallContent(
              id: 'c0',
              name: call.function!.name!,
              arguments:
                  jsonDecode(call.function!.arguments!) as Map<String, dynamic>,
              rawJson: call.function!.arguments!,
            ),
          ],
        ),
        const LlamaChatMessage.withContent(
          role: LlamaChatRole.tool,
          content: [
            LlamaToolResultContent(
              id: 'c0',
              name: 'tool_search',
              result: null,
              toolReferences: ['buy'],
            ),
          ],
        ),
      ];
    }
  });
}
