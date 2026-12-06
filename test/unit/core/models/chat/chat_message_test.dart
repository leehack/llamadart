import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:llamadart/src/core/models/chat/chat_message.dart';
import 'package:llamadart/src/core/models/chat/chat_role.dart';
import 'package:llamadart/src/core/models/chat/content_part.dart';

void main() {
  group('LlamaChatMessage serialization', () {
    test('standard text message', () {
      for (final (role, wireName) in [
        (LlamaChatRole.user, 'user'),
        (LlamaChatRole.system, 'system'),
      ]) {
        final msg = LlamaChatMessage.fromText(role: role, text: 'Hello');
        expect(msg.toJson(), {'role': wireName, 'content': 'Hello'});
        expect(msg.continuesPreviousTurn, isFalse);
      }
    });

    test(
      'continuation marker survives copies without entering prompt JSON',
      () {
        final message = LlamaChatMessage.fromText(
          role: LlamaChatRole.user,
          text: 'tool result',
          continuesPreviousTurn: true,
        );

        final copied = message.copyWith(content: 'updated tool result');

        expect(message.continuesPreviousTurn, isTrue);
        expect(copied.continuesPreviousTurn, isTrue);
        expect(copied.toJson(), {
          'role': 'user',
          'content': 'updated tool result',
        });
      },
    );

    test('mixed text and image keeps both parts and exposes the text', () {
      final msg = LlamaChatMessage.withContent(
        role: LlamaChatRole.user,
        content: [
          const LlamaTextContent('Describe this image:'),
          const LlamaImageContent(path: 'test_image.jpg'),
        ],
      );

      expect(msg.role, LlamaChatRole.user);
      expect(msg.parts.length, 2);
      expect(msg.parts[0], isA<LlamaTextContent>());
      expect(msg.parts[1], isA<LlamaImageContent>());
      expect(msg.content, 'Describe this image:');
    });

    test('multimodal message with multiple text parts', () {
      final msg = LlamaChatMessage.withContent(
        role: LlamaChatRole.user,
        content: [LlamaTextContent('Part 1'), LlamaTextContent('Part 2')],
      );
      expect(msg.toJson(), {'role': 'user', 'content': 'Part 1Part 2'});
    });

    test('multimodal message with multiple text parts (multimodal format)', () {
      final msg = LlamaChatMessage.withContent(
        role: LlamaChatRole.user,
        content: [LlamaTextContent('Part 1'), LlamaTextContent('Part 2')],
      );
      expect(msg.toJsonMultimodal(), {
        'role': 'user',
        'content': [
          {'type': 'text', 'text': 'Part 1Part 2'},
        ],
      });
    });

    test('normalizes template-facing audio without changing wire JSON', () {
      final message = LlamaChatMessage.withContent(
        role: LlamaChatRole.user,
        content: <LlamaContentPart>[
          LlamaAudioContent(bytes: Uint8List.fromList(<int>[82, 73, 70, 70])),
          const LlamaTextContent('answer the recording'),
        ],
      );

      expect(message.toJson(), <String, dynamic>{
        'role': 'user',
        'content': <Map<String, dynamic>>[
          <String, dynamic>{
            'type': 'input_audio',
            'input_audio': <String, dynamic>{
              'data': 'UklGRg==',
              'format': 'audio',
            },
          },
          <String, dynamic>{'type': 'text', 'text': 'answer the recording'},
        ],
      });
      expect(message.toJsonMultimodal(), <String, dynamic>{
        'role': 'user',
        'content': <Map<String, dynamic>>[
          <String, dynamic>{'type': 'audio'},
          <String, dynamic>{'type': 'text', 'text': 'answer the recording'},
        ],
      });
    });

    test('thinking message (reasoning_content)', () {
      final msg = LlamaChatMessage.withContent(
        role: LlamaChatRole.assistant,
        content: [
          LlamaThinkingContent('Let me think...'),
          LlamaTextContent('The answer is 42.'),
        ],
      );
      expect(msg.content, 'The answer is 42.');
      expect(msg.reasoning, 'Let me think...');
      expect(msg.toJson(), {
        'role': 'assistant',
        'reasoning_content': 'Let me think...',
        'content': 'The answer is 42.',
      });
    });

    test('assistant message with thinking but no final content', () {
      final msg = LlamaChatMessage.withContent(
        role: LlamaChatRole.assistant,
        content: [LlamaThinkingContent('I am thinking...')],
      );
      expect(msg.toJson(), {
        'role': 'assistant',
        'reasoning_content': 'I am thinking...',
        'content': null,
      });
    });

    test('tool call message', () {
      final msg = LlamaChatMessage.withContent(
        role: LlamaChatRole.assistant,
        content: [
          LlamaToolCallContent(
            id: 'call_1',
            name: 'get_weather',
            arguments: {'city': 'London'},
            rawJson: '{"city": "London"}',
          ),
        ],
      );
      expect(msg.toJson(), {
        'role': 'assistant',
        'tool_calls': [
          {
            'type': 'function',
            'function': {
              'name': 'get_weather',
              'arguments': '{"city": "London"}',
            },
            'id': 'call_1',
          },
        ],
        'content': null,
      });
    });

    test('combined thinking and tool call', () {
      final msg = LlamaChatMessage.withContent(
        role: LlamaChatRole.assistant,
        content: [
          LlamaThinkingContent('I should check the weather.'),
          LlamaToolCallContent(
            id: 'call_1',
            name: 'get_weather',
            arguments: {'city': 'London'},
            rawJson: '{"city": "London"}',
          ),
        ],
      );
      expect(msg.toJson(), {
        'role': 'assistant',
        'reasoning_content': 'I should check the weather.',
        'tool_calls': [
          {
            'type': 'function',
            'function': {
              'name': 'get_weather',
              'arguments': '{"city": "London"}',
            },
            'id': 'call_1',
          },
        ],
        'content': null,
      });
    });

    test('tool result message', () {
      final msg = LlamaChatMessage.withContent(
        role: LlamaChatRole
            .tool, // role is ignored in constructor but used in toJson
        content: [
          LlamaToolResultContent(
            id: 'call_1',
            name: 'get_weather',
            result: 'Sunny, 20°C',
          ),
        ],
      );
      expect(msg.toJson(), {
        'role': 'tool',
        'tool_call_id': 'call_1',
        'name': 'get_weather',
        'content': 'Sunny, 20°C',
      });
    });

    test('tool result with content is llama-server array content', () {
      // The tool message of the upstream `two_results` request in
      // test/fixtures/qwen3_vl_tool_media_upstream.json, with a file image.
      const msg = LlamaChatMessage.withContent(
        role: LlamaChatRole.tool,
        content: [
          LlamaToolResultContent(
            id: 'call_0',
            name: 'take_photo',
            result: '{"ok":true}',
            content: [
              LlamaTextContent('front camera'),
              LlamaImageContent(path: '/red.png'),
            ],
          ),
        ],
      );
      expect(msg.toJson(), {
        'role': 'tool',
        'tool_call_id': 'call_0',
        'name': 'take_photo',
        'content': [
          {'type': 'text', 'text': '{"ok":true}'},
          {'type': 'text', 'text': 'front camera'},
          {
            'type': 'image_url',
            'image_url': {'url': 'file:///red.png'},
          },
        ],
      });
      expect(msg.content, '{"ok":true}front camera');
    });

    test('tool result with references is array content', () {
      const msg = LlamaChatMessage.withContent(
        role: LlamaChatRole.tool,
        content: [
          LlamaToolResultContent(
            id: 'c0',
            name: 'tool_search',
            result: 'Found',
            toolReferences: ['buy'],
          ),
        ],
      );
      expect(msg.toJson(), {
        'role': 'tool',
        'tool_call_id': 'c0',
        'name': 'tool_search',
        'content': [
          {'type': 'text', 'text': 'Found'},
          {'type': 'tool_reference', 'name': 'buy'},
        ],
      });
    });

    test('tool message with several results lists every result', () {
      const msg = LlamaChatMessage.withContent(
        role: LlamaChatRole.tool,
        content: [
          LlamaToolResultContent(
            id: 'call_1',
            name: 'get_weather',
            result: 'RESULT_ONE',
          ),
          LlamaToolResultContent(
            name: 'get_time',
            result: {'value': 'RESULT_TWO'},
          ),
        ],
      );
      expect(msg.toJson(), {
        'role': 'tool',
        'content': [
          {
            'tool_call_id': 'call_1',
            'name': 'get_weather',
            'content': 'RESULT_ONE',
          },
          {
            'tool_call_id': null,
            'name': 'get_time',
            'content': {'value': 'RESULT_TWO'},
          },
        ],
      });
    });
  });
}
