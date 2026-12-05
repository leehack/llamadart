import 'dart:convert';

import 'package:llamadart/llamadart.dart';
import 'package:test/test.dart';

void main() {
  test(
    'GPT-OSS continuation calls keep JSON data and reject broken arguments',
    () {
      for (final city in [
        'Montréal',
        '<think>literal</think>',
        '<|start|>assistant',
      ]) {
        final result = ChatTemplateEngine.parse(
          ChatFormat.gptOss.index,
          '<|channel|>analysis to=functions.weather<|message|>${jsonEncode({'city': city})}<|end|>',
        );
        expect(result.content, '');
        expect(result.toolCalls.single.function?.name, 'weather');
        expect(jsonDecode(result.toolCalls.single.function!.arguments!), {
          'city': city,
        });
      }
      for (final arguments in ['{"city":', '{"city":"Paris","city":"Rome"}']) {
        final result = ChatTemplateEngine.parse(
          ChatFormat.gptOss.index,
          '<|channel|>analysis to=functions.weather<|message|>$arguments',
        );
        expect(result.content, '');
        expect(result.toolCalls, isEmpty);
      }
    },
  );

  test('GPT-OSS lazy grammar starts only at a function recipient', () {
    final result = ChatTemplateEngine.render(
      templateSource:
          '{# <|channel|> #}{{ messages[0].content }}<|start|>assistant',
      metadata: const {},
      messages: const [
        LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'Say hello.'),
      ],
      tools: [
        ToolDefinition(
          name: 'weather',
          description: 'Weather.',
          parameters: [ToolParam.string('city', required: true)],
        ),
      ],
    );
    expect(result.grammarLazy, true);
    expect(
      result.grammarTriggers.map((t) => t.value),
      containsAll([
        '<|channel|>commentary to=functions.',
        '<|channel|>analysis to=functions.',
        '<|start|>assistant to=functions.',
      ]),
    );
    expect(
      result.grammarTriggers
          .where((t) => t.type == 0)
          .every((t) => t.value.contains('to=functions.')),
      true,
    );
    final recipient = RegExp(
      result.grammarTriggers.singleWhere((t) => t.type == 3).value,
    );
    expect(
      recipient.hasMatch(' to=functions.weather<|channel|>commentary'),
      true,
    );
    expect(recipient.hasMatch('Mention to=functions.weather in prose.'), false);
    expect(
      recipient.hasMatch(
        '<|channel|>analysis<|message|>Quote to=functions.weather',
      ),
      false,
    );
  });

  group('GPT-OSS parsing', () {
    test('parses GPT-OSS analysis, tool call, and final content', () {
      const output =
          '<|start|>assistant<|channel|>analysis<|message|>plan<|end|>'
          '<|start|>assistant to=functions.weather<|channel|>commentary<|message|>{"city":"Seoul"}<|end|>'
          '<|start|>assistant<|channel|>final<|message|>done<|end|>';

      final result = ChatTemplateEngine.parse(ChatFormat.gptOss.index, output);

      expect(result.reasoningContent, equals('plan'));
      expect(result.content, equals('done'));
      expect(result.toolCalls, hasLength(1));
      expect(result.toolCalls.first.function?.name, equals('weather'));
      expect(
        jsonDecode(result.toolCalls.first.function!.arguments!),
        equals({'city': 'Seoul'}),
      );
    });
  });
}
