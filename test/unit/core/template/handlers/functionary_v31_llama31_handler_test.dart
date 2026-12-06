import 'dart:convert';

import 'package:llamadart/src/core/template/chat_format.dart';
import 'package:llamadart/src/core/template/chat_template_engine.dart';
import 'package:llamadart/src/core/template/handlers/functionary_v31_llama31_handler.dart';
import 'package:test/test.dart';

void main() {
  group('FunctionaryV31Llama31Handler', () {
    test('parses function tag tool calls', () {
      const output = '<function=special_function>{"arg1":1}</function>';

      final parsed = ChatTemplateEngine.parse(
        ChatFormat.functionaryV31Llama31.index,
        output,
      );

      expect(parsed.content, isEmpty);
      expect(parsed.toolCalls, hasLength(1));
      expect(parsed.toolCalls.first.function?.name, equals('special_function'));
      expect(
        jsonDecode(parsed.toolCalls.first.function!.arguments!),
        equals({'arg1': 1}),
      );
    });

    test('parses python tag fallback body', () {
      const output = '<|python_tag|>print("hello")';

      final parsed = ChatTemplateEngine.parse(
        ChatFormat.functionaryV31Llama31.index,
        output,
      );

      expect(parsed.content, isEmpty);
      expect(parsed.toolCalls, hasLength(1));
      expect(parsed.toolCalls.first.function?.name, equals('python'));
      expect(
        jsonDecode(parsed.toolCalls.first.function!.arguments!),
        equals({'code': 'print("hello")'}),
      );
    });

    test('parses function tags and python fallback', () {
      final handler = FunctionaryV31Llama31Handler();
      final parsed = handler.parse(
        '<function=weather>{"city":"Seoul"}</function><|python_tag|>print("hi")',
      );

      expect(parsed.toolCalls, hasLength(2));
      expect(parsed.toolCalls.first.function?.name, 'weather');
      expect(
        jsonDecode(parsed.toolCalls.first.function!.arguments!),
        containsPair('city', 'Seoul'),
      );
      expect(parsed.toolCalls.last.function?.name, 'python');
      expect(
        jsonDecode(parsed.toolCalls.last.function!.arguments!),
        containsPair('code', 'print("hi")'),
      );
      expect(parsed.content, isEmpty);
    });
  });
}
