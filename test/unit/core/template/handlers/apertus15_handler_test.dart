@TestOn('vm')
library;

import 'dart:io';

import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/core/template/chat_template_engine.dart';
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
}
