@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:llamadart/src/core/models/chat/chat_message.dart';
import 'package:llamadart/src/core/models/chat/chat_role.dart';
import 'package:llamadart/src/core/models/chat/content_part.dart';
import 'package:llamadart/src/core/template/chat_format.dart';
import 'package:llamadart/src/core/models/tools/tool_definition.dart';
import 'package:llamadart/src/core/models/tools/tool_param.dart';
import 'package:llamadart/src/core/template/chat_template_engine.dart';
import 'package:test/test.dart';

void main() {
  group('FunctionGemmaHandler', () {
    test('parses a LiteRT-LM JSON tool envelope', () {
      const output =
          '{"tool_calls":[{"type":"function","function":'
          '{"name":"get_weather","arguments":{"location":"Seoul"}}}]}';
      final parsed = ChatTemplateEngine.parse(
        ChatFormat.functionGemma.index,
        output,
      );

      expect(parsed.content, isEmpty);
      final function = parsed.toolCalls.single.function!;
      expect(function.name, 'get_weather');
      expect(jsonDecode(function.arguments!), {'location': 'Seoul'});
    });

    group('with declared tools', () {
      final tools = [
        ToolDefinition(
          name: 'weather',
          description: 'Weather',
          parameters: [ToolParam.string('city', required: true)],
          handler: (_) async => null,
        ),
      ];

      test('keeps a JSON envelope for an undeclared tool as content', () {
        const output =
            '{"tool_call":{"name":"foo","arguments":{"city":"Paris"}}}';
        final parsed = ChatTemplateEngine.parse(
          ChatFormat.functionGemma.index,
          output,
          tools: tools,
        );

        expect(parsed.toolCalls, isEmpty);
        expect(parsed.content, output);
      });

      test('parses a JSON envelope for a declared tool', () {
        final parsed = ChatTemplateEngine.parse(
          ChatFormat.functionGemma.index,
          '{"tool_call":{"name":"weather","arguments":{"city":"Paris"}}}',
          tools: tools,
        );

        expect(parsed.content, isEmpty);
        expect(parsed.toolCalls.single.function!.name, 'weather');
      });

      for (final name in ['foo', 'weather']) {
        test('keeps a bare $name(...) reply as content', () {
          final output = '$name(city="Paris")';
          final parsed = ChatTemplateEngine.parse(
            ChatFormat.functionGemma.index,
            output,
            tools: tools,
          );

          expect(parsed.toolCalls, isEmpty);
          expect(parsed.content, output);
        });
      }
    });

    test('holds an incomplete LiteRT-LM JSON tool envelope', () {
      final parsed = ChatTemplateEngine.parse(
        ChatFormat.functionGemma.index,
        '{"tool_calls":[{"type":"function","function":{"name":"get_weather"',
        isPartial: true,
      );

      expect(parsed.content, isEmpty);
      expect(parsed.toolCalls, isEmpty);
    });

    test('preserves prose with braces when tools are enabled', () {
      const output = 'Use {city} or {"city":"Seoul"} in the example.';
      final parsed = ChatTemplateEngine.parse(
        ChatFormat.functionGemma.index,
        output,
      );

      expect(parsed.content, output);
      expect(parsed.toolCalls, isEmpty);
    });

    test('parses pseudo-json arguments into valid json object', () {
      const output =
          '<start_function_call>call:get_current_weather{location:<escape>San Francisco, CA<escape>}<end_function_call>';

      final parsed = ChatTemplateEngine.parse(
        ChatFormat.functionGemma.index,
        output,
      );

      expect(parsed.toolCalls, hasLength(1));
      expect(
        parsed.toolCalls.first.function?.name,
        equals('get_current_weather'),
      );
      expect(
        jsonDecode(parsed.toolCalls.first.function!.arguments!),
        equals({'location': 'San Francisco, CA'}),
      );
    });

    test('parses tool calls when call prefix uses whitespace', () {
      const output =
          '<start_function_call>call getWeather{city:<escape>London<escape>}<end_function_call>';

      final parsed = ChatTemplateEngine.parse(
        ChatFormat.functionGemma.index,
        output,
      );

      expect(parsed.toolCalls, hasLength(1));
      expect(parsed.toolCalls.first.function?.name, equals('getWeather'));
      expect(
        jsonDecode(parsed.toolCalls.first.function!.arguments!),
        equals({'city': 'London'}),
      );
    });

    test('renders an image as the given marker and leaves a placeholder the '
        'message quotes as text', () {
      final source = File(
        'test/fixtures/templates/functiongemma-270m-it.jinja',
      ).readAsStringSync();

      final result = ChatTemplateEngine.render(
        templateSource: source,
        messages: const [
          LlamaChatMessage.withContent(
            role: LlamaChatRole.user,
            content: [
              LlamaImageContent(path: '/tmp/page.png'),
              LlamaTextContent('What is <start_of_image>?'),
            ],
          ),
        ],
        metadata: const {},
        mediaMarker: '<__media_x__>',
      );

      expect(result.format, ChatFormat.functionGemma.index);
      expect(result.prompt, contains('<__media_x__>What is <start_of_image>?'));
    });

    test('renders template with FunctionGemma routing', () {
      final source = File(
        'test/fixtures/templates/functiongemma-270m-it.jinja',
      ).readAsStringSync();

      final result = ChatTemplateEngine.render(
        templateSource: source,
        messages: const [
          LlamaChatMessage(role: 'user', content: 'time'),
          LlamaChatMessage.withContent(
            role: LlamaChatRole.assistant,
            content: [
              LlamaToolCallContent(
                id: 'call_0',
                name: 'get_current_time',
                arguments: {},
                rawJson: '{}',
              ),
            ],
          ),
          LlamaChatMessage.withContent(
            role: LlamaChatRole.tool,
            content: [
              LlamaToolResultContent(
                id: 'call_0',
                name: 'get_current_time',
                result: '2026-02-12T14:47:00',
              ),
            ],
          ),
        ],
        metadata: const {
          'tokenizer.ggml.bos_token': '<bos>',
          'tokenizer.ggml.eos_token': '<eos>',
        },
        addAssistant: true,
      );

      expect(result.format, equals(ChatFormat.functionGemma.index));
      expect(result.grammar, isNull);
      expect(
        result.prompt,
        contains('<start_function_response>response:get_current_time{'),
      );
      expect(result.prompt, contains('<end_function_response>'));
    });

    test('gives a tool-call-only assistant turn empty content', () {
      final result = ChatTemplateEngine.handlerFor(ChatFormat.functionGemma)
          .render(
            templateSource:
                '{%- for message in messages -%}'
                '{{ message.role }}:{{ message.content is string }}'
                '={{ message.content }};'
                '{%- endfor -%}',
            messages: const [
              LlamaChatMessage.withContent(
                role: LlamaChatRole.assistant,
                content: [
                  LlamaToolCallContent(
                    id: 'call_0',
                    name: 'get_current_time',
                    arguments: {},
                    rawJson: '{}',
                  ),
                ],
              ),
            ],
            metadata: const {},
            addAssistant: false,
          );

      expect(result.prompt, 'assistant:True=;');
    });

    test('normalizes JSON-string tool responses when rendering', () {
      final source = File(
        'test/fixtures/templates/functiongemma-270m-it.jinja',
      ).readAsStringSync();

      final result = ChatTemplateEngine.render(
        templateSource: source,
        messages: const [
          LlamaChatMessage.withContent(
            role: LlamaChatRole.tool,
            content: [
              LlamaToolResultContent(
                id: 'call_0',
                name: 'get_current_time',
                result: '{"timestamp":"2026-02-12T14:47:00"}',
              ),
            ],
          ),
        ],
        metadata: const {
          'tokenizer.ggml.bos_token': '<bos>',
          'tokenizer.ggml.eos_token': '<eos>',
        },
        addAssistant: false,
      );

      expect(
        result.prompt,
        contains('timestamp:<escape>2026-02-12T14:47:00<escape>'),
      );
    });
  });
}
