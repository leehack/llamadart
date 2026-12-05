import 'dart:convert';

import 'package:llamadart/llamadart.dart';
import 'package:test/test.dart';

import '../../../support/mock_llama_backend.dart';

void main() {
  late MockLlamaBackend backend;
  late LlamaEngine engine;
  late List<ToolDefinition> tools;

  setUp(() async {
    backend = MockLlamaBackend();
    engine = LlamaEngine(backend);
    await engine.loadModel('qwen-test.gguf');

    tools = [
      ToolDefinition(
        name: 'get_weather',
        description: 'Get weather',
        parameters: [
          ToolParam.string(
            'location',
            description: 'City name',
            required: true,
          ),
        ],
        handler: (params) async =>
            'Sunny in ${params.getRequiredString("location")}',
      ),
    ];
  });

  group('ChatSession with Tools', () {
    test('tools are passed to engine.create', () async {
      final session = ChatSession(engine);

      backend.queueResponse(['Checking the weather for you']);

      await session.create([
        const LlamaTextContent('What is the weather?'),
      ], tools: tools).drain();

      // Verify tool definitions were injected into prompt
      expect(backend.prompts.first, contains('get_weather'));
      expect(backend.prompts.first, contains('Get weather'));
      expect(backend.prompts.first, contains('<|im_start|>system'));
      // Check for the tools JSON injection
      expect(backend.prompts.first, contains('"name": "get_weather"'));
    });

    test('response with tool call can be parsed by caller', () async {
      final session = ChatSession(engine);

      backend.queueResponse([
        '<tool_call>{"name": "get_weather", "arguments": {"location": "London"}}</tool_call>',
      ]);

      final responseChunks = await session.create([
        const LlamaTextContent('Weather?'),
      ], tools: tools).toList();

      final toolCalls = responseChunks
          .expand((c) => c.choices.first.delta.toolCalls ?? [])
          .toList();
      final assistantText = responseChunks
          .map((c) => c.choices.first.delta.content ?? '')
          .join();

      String? name;
      Map<String, dynamic> params;
      if (toolCalls.isNotEmpty) {
        name = toolCalls.first.function?.name;
        final argumentsStr = toolCalls.first.function?.arguments ?? '{}';
        params = jsonDecode(argumentsStr) as Map<String, dynamic>;
      } else {
        final match = RegExp(
          r'<tool_call>\s*(\{[\s\S]*?\})\s*</tool_call>',
        ).firstMatch(assistantText);
        expect(match, isNotNull);
        final payload = jsonDecode(match!.group(1)!) as Map<String, dynamic>;
        name = payload['name'] as String?;
        final arguments = payload['arguments'];
        if (arguments is String) {
          params = jsonDecode(arguments) as Map<String, dynamic>;
        } else if (arguments is Map<String, dynamic>) {
          params = arguments;
        } else {
          params = <String, dynamic>{};
        }
      }

      expect(name, 'get_weather');
      expect(params, containsPair('location', 'London'));
      final toolName = name!;
      final tool = tools.firstWhere((t) => t.name == toolName);
      final toolResult = await tool.invoke(params);
      expect(toolResult, contains('London'));

      // Caller adds tool result and continues
      session.addMessage(
        LlamaChatMessage.withContent(
          role: LlamaChatRole.tool,
          content: [LlamaToolResultContent(name: toolName, result: toolResult)],
        ),
      );

      backend.queueResponse(['The weather in London is sunny.']);
      final finalResponse = await session
          .create([])
          .map((c) => c.choices.first.delta.content ?? '')
          .join();
      expect(finalResponse, contains('sunny'));
    });
  });
}
