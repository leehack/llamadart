@TestOn('vm')
library;

import 'dart:io';

import 'package:llamadart/llamadart.dart';
import 'package:test/test.dart';

void main() {
  final source = File(
    'test/fixtures/llama_cpp_templates/swiss-ai-Apertus-v1.5.jinja',
  ).readAsStringSync();

  test('recognizes the v1.5 template ahead of Apertus v1', () {
    expect(ChatTemplateEngine.detectFormat(source).name, 'apertus15');
    expect(
      ChatTemplateEngine.detectFormat(
        File(
          'test/fixtures/llama_cpp_templates/Apertus-8B-Instruct.jinja',
        ).readAsStringSync(),
      ),
      ChatFormat.apertus,
    );
  });

  test('preserves v1.5 tokens on a request without tools', () {
    final result = ChatTemplateEngine.render(
      templateSource: source,
      messages: [
        LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'Hi'),
      ],
      metadata: const {},
    );
    expect(result.preservedTokens, [
      '<|inner_prefix|>',
      '<|inner_suffix|>',
      '<|tools_prefix|>',
      '<|tools_suffix|>',
    ]);
  });

  test('parses a single-key envelope without its EOM token', () {
    final format = ChatTemplateEngine.detectFormat(source);
    const output = '<|tools_prefix|>[{"weather":{"city":"Paris"}}]';
    expect(
      ChatTemplateEngine.parse(
        format.index,
        output,
      ).toolCalls.single.function?.name,
      'weather',
    );
  });

  test('keeps thought and incomplete tool markers out of visible text', () {
    final format = ChatTemplateEngine.detectFormat(source);
    const thought = '<|inner_prefix|>Check the forecast.<|inner_suffix|>';
    for (final partial in ['<|tools_pre', '<|tools_prefix|>[{"weather"']) {
      final parsed = ChatTemplateEngine.parse(
        format.index,
        '$thought$partial',
        isPartial: true,
      );
      expect(parsed.reasoningContent, 'Check the forecast.');
      expect(parsed.content, isEmpty);
      expect(parsed.toolCalls, isEmpty);
    }
    final parsed = ChatTemplateEngine.parse(
      format.index,
      '$thought<|tools_prefix|>[{"weather":{"city":"Paris"}}]<|tools_suffix|>',
    );
    expect(parsed.reasoningContent, 'Check the forecast.');
    expect(parsed.content, isEmpty);
    final call = parsed.toolCalls.single.function!;
    expect(call.name, 'weather');
    expect(call.arguments, '{"city":"Paris"}');
  });

  test('parses with the declared tools when no parser is given', () {
    final format = ChatTemplateEngine.detectFormat(source);
    final tools = [
      ToolDefinition(
        name: 'weather',
        description: 'Find weather',
        parameters: [ToolParam.string('city', required: true)],
      ),
    ];
    final rendered = ChatTemplateEngine.render(
      templateSource: source,
      messages: [
        LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'Hi'),
      ],
      metadata: const {},
      tools: tools,
    );
    ChatParseResult parse(String output, {String? parser}) =>
        ChatTemplateEngine.parse(
          format.index,
          output,
          tools: tools,
          parser: parser,
        );

    const declared = '<|tools_prefix|>[{"weather":{"city":"Paris"}}]';
    const undeclared = '<|tools_prefix|>[{"clock":{"city":"Paris"}}]';
    expect(parse(declared).toolCalls.single.function?.name, 'weather');
    expect(
      ChatTemplateEngine.parse(
        format.index,
        undeclared,
      ).toolCalls.single.function?.name,
      'clock',
    );
    final withoutParser = parse(undeclared);
    final withParser = parse(undeclared, parser: rendered.parser);
    expect(withoutParser.toolCalls, isEmpty);
    expect(withoutParser.content, withParser.content);
    expect(withParser.toolCalls, isEmpty);
  });
}
