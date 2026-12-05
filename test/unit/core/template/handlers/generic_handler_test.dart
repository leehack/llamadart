import 'package:llamadart/src/core/models/chat/chat_message.dart';
import 'package:llamadart/src/core/template/handlers/generic_handler.dart';
import 'package:test/test.dart';

void main() {
  group('GenericHandler', () {
    const metadata = <String, String>{
      'tokenizer.ggml.bos_token': '<s>',
      'tokenizer.ggml.eos_token': '</s>',
    };

    const messages = [LlamaChatMessage(role: 'user', content: 'hello')];

    test('adds the stop marker for each template style', () {
      const cases = [
        (
          '<|im_start|>user\n{{ messages[0]["content"] }}<|im_end|>',
          '<|im_end|>',
          '<|end|>',
        ),
        (
          '<|user|>{{ messages[0]["content"] }}<|end|><|assistant|>',
          '<|end|>',
          '<|im_end|>',
        ),
        (
          '<start_of_turn>user\n{{ messages[0]["content"] }}<end_of_turn>\n',
          '<end_of_turn>',
          '<|im_end|>',
        ),
      ];
      for (final (template, stop, otherStop) in cases) {
        final result = GenericHandler().render(
          templateSource: template,
          messages: messages,
          metadata: metadata,
        );
        expect(result.additionalStops, contains(stop), reason: template);
        expect(
          result.additionalStops,
          isNot(contains(otherStop)),
          reason: template,
        );
      }
    });

    test('parses generic tool_call envelope JSON', () {
      final handler = GenericHandler();

      final parsed = handler.parse(
        '{"tool_call":{"name":"get_weather","arguments":{"city":"Seoul"}}}',
      );
      expect(parsed.toolCalls, hasLength(1));
      expect(parsed.toolCalls.first.function?.name, equals('get_weather'));
    });

    test('keeps malformed generic tool_calls array as content', () {
      final handler = GenericHandler();

      final parsed = handler.parse(
        '{"tool_calls":[{"name":"get_weather","arguments":{"city":"Seoul"}},{"arguments":{"city":"Busan"}}]}',
      );

      expect(parsed.toolCalls, isEmpty);
      expect(
        parsed.content,
        equals(
          '{"tool_calls":[{"name":"get_weather","arguments":{"city":"Seoul"}},{"arguments":{"city":"Busan"}}]}',
        ),
      );
    });

    test('keeps malformed generic tool_call object as content', () {
      final handler = GenericHandler();

      final parsed = handler.parse(
        '{"tool_call":{"arguments":{"city":"Seoul"}}}',
      );

      expect(parsed.toolCalls, isEmpty);
      expect(
        parsed.content,
        equals('{"tool_call":{"arguments":{"city":"Seoul"}}}'),
      );
    });

    test('extracts calls from partial JSON without leaking envelope text', () {
      const cases = <(String, List<(String, String?)>)>[
        (
          '{ "tool_call" : { "name" : "special_function"',
          [('special_function', '')],
        ),
        ('{', []),
        (
          '{"tool_call":{"name":"puppeteer_screenshot","arguments":{"name":"servethehome_homepage",',
          [('puppeteer_screenshot', '{"name":"servethehome_homepage",')],
        ),
        ('{"tool_call":{"arguments":{"name":"inner"},"id":"x"', []),
        (
          '{"tool_call":{"metadata":{"name":"inner"},"name":"outer","arguments":{"city":"Se"',
          [('outer', '{"city":"Se"')],
        ),
        (
          '{"tool_calls":[{"name":"get_weather","arguments":{"city":"Seo',
          [('get_weather', '{"city":"Seo')],
        ),
        (
          '{"tool_calls":[{"name":"outer","arguments":{"name":"inner"}}',
          [('outer', null)],
        ),
        (
          r'{"tool_call":{"name":"get_weather","arguments":"{\"city\":\"Se"}}',
          [('get_weather', '{"city":"Se')],
        ),
        (
          '{"tool_calls":[{"name":"get_weather","arguments":{"city":"Seoul"}},{"name":"get_time","arguments":{"city":"Busan"}}',
          [('get_weather', null), ('get_time', null)],
        ),
      ];
      for (final (source, calls) in cases) {
        final parsed = GenericHandler().parse(source, isPartial: true);
        expect(parsed.content, isEmpty, reason: source);
        expect(parsed.toolCalls, hasLength(calls.length), reason: source);
        for (final (index, (name, args)) in calls.indexed) {
          final function = parsed.toolCalls[index].function;
          expect(function?.name, name, reason: source);
          if (args != null) {
            expect(function?.arguments, args, reason: source);
          }
        }
      }
    });

    test('keeps non-native tool_call shape as plain content', () {
      final handler = GenericHandler();

      final parsed = handler.parse(
        '{"tool_call":{"function":{"name":"get_weather","arguments":{"city":"Seoul"}}}}',
      );
      expect(parsed.toolCalls, isEmpty);
      expect(
        parsed.content,
        '{"tool_call":{"function":{"name":"get_weather","arguments":{"city":"Seoul"}}}}',
      );
    });

    test('parses generic response envelope JSON', () {
      final handler = GenericHandler();

      final parsed = handler.parse('{"response":"hello"}');
      expect(parsed.toolCalls, isEmpty);
      expect(parsed.content, equals('hello'));
    });

    test('decodes escaped partial generic response content', () {
      final handler = GenericHandler();

      final parsed = handler.parse(
        r'{"response":"line1\nline2\"quoted\"\u0041',
        isPartial: true,
      );

      expect(parsed.toolCalls, isEmpty);
      expect(parsed.content, equals('line1\nline2"quoted"A'));
    });

    test('stops partial response decoding on incomplete escape', () {
      final handler = GenericHandler();

      final parsed = handler.parse(r'''{"response":"hello\''', isPartial: true);

      expect(parsed.toolCalls, isEmpty);
      expect(parsed.content, equals('hello'));
    });

    test('keeps invalid JSON as plain content', () {
      final handler = GenericHandler();

      final parsed = handler.parse('weatherlookup');
      expect(parsed.toolCalls, isEmpty);
      expect(parsed.content, equals('weatherlookup'));
    });
  });
}
