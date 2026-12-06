import 'package:flutter_test/flutter_test.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart_chat_example/services/assistant_output_service.dart';

void main() {
  const service = AssistantOutputService();

  group('AssistantOutputService', () {
    test('normalizes think-tagged output into text and thinking', () {
      final normalized = service.normalizeAssistantOutput(
        streamedContent: '<think>plan first</think>Final answer.',
        streamedThinking: '',
        toolsEnabled: false,
        detectedChatFormat: ChatFormat.generic,
        cleanResponse: (response) => response.trim(),
      );

      expect(normalized.text, 'Final answer.');
      expect(normalized.thinking, 'plan first');
    });

    test('parses function-gemma tool-call text for display', () {
      final calls = service.parseToolCallsForDisplay(
        streamedContent:
            '<start_function_call>call getWeather{city:<escape>London<escape>}<end_function_call>',
        detectedChatFormat: ChatFormat.functionGemma,
      );

      expect(calls, hasLength(1));
      expect(calls.first.name, 'getWeather');
      expect(calls.first.arguments, <String, dynamic>{'city': 'London'});
    });

    group('single-call recovery', () {
      final weatherTool = ToolDefinition(
        name: 'getWeather',
        description: 'Gets the weather.',
        parameters: [ToolParam.string('city', required: true)],
      );

      LlamaChatTemplateResult render(
        String templateSource, {
        required bool parallel,
      }) => ChatTemplateEngine.render(
        templateSource: templateSource,
        messages: const [
          LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'Weather?'),
        ],
        metadata: const {},
        tools: [weatherTool],
        parallelToolCalls: parallel,
      );

      List<String?> recoveredCities({
        required ChatFormat format,
        required String templateSource,
        required String output,
        required bool parallel,
      }) {
        final rendered = render(templateSource, parallel: parallel);
        expect(rendered.format, format.index);
        return service
            .parseToolCallsForDisplay(
              streamedContent: output,
              detectedChatFormat: format,
              rendered: rendered,
              tools: [weatherTool],
            )
            .map((call) => call.arguments['city'] as String?)
            .toList();
      }

      const inklingTemplate =
          '<|message_user|><|content_image|>{{ messages[0]["content"] }}';
      const twoInklingCalls =
          '<|message_model|>getWeather<|content_invoke_tool_json|>'
          '{"name":"getWeather","args":{"city":"London"}}<|end_message|>'
          '<|message_model|>getWeather<|content_invoke_tool_json|>'
          '{"name":"getWeather","args":{"city":"Paris"}}<|end_message|>';

      test('keeps the first Inkling call unless parallel calls are on', () {
        for (final (parallel, cities) in [
          (false, ['London']),
          (true, ['London', 'Paris']),
        ]) {
          expect(
            recoveredCities(
              format: ChatFormat.inkling,
              templateSource: inklingTemplate,
              output: twoInklingCalls,
              parallel: parallel,
            ),
            cities,
            reason: 'parallel: $parallel',
          );
        }
      });

      const qwen3CoderTemplate =
          '<tool_call><function><function=x><parameters><parameter=y>'
          '{{ messages[0]["content"] }}';
      String qwen3CoderCall(String city) =>
          '<tool_call>\n<function=getWeather>\n'
          '<parameter=city>\n$city\n</parameter>\n</function>\n</tool_call>';

      test('keeps the first Qwen3-Coder call unless parallel calls are on', () {
        for (final (parallel, cities) in [
          (false, ['London']),
          (true, ['London', 'Paris']),
        ]) {
          expect(
            recoveredCities(
              format: ChatFormat.qwen3CoderXml,
              templateSource: qwen3CoderTemplate,
              output: '${qwen3CoderCall('London')}\n${qwen3CoderCall('Paris')}',
              parallel: parallel,
            ),
            cities,
            reason: 'parallel: $parallel',
          );
        }
      });

      const ling3Template =
          '<role>ASSISTANT</role><arg_key>{{ messages[0]["content"] }}';
      String ling3Call(String city) =>
          '<tool_call>getWeather\n<arg_key>city</arg_key>\n'
          '<arg_value>$city</arg_value>\n</tool_call>';

      test('recovers one Ling 3 call, or two when parallel calls are on', () {
        for (final (parallel, cities) in [
          (false, ['London']),
          (true, ['London', 'Paris']),
        ]) {
          expect(
            recoveredCities(
              format: ChatFormat.ling3,
              templateSource: ling3Template,
              output: '${ling3Call('London')}${ling3Call('Paris')}',
              parallel: parallel,
            ),
            cities,
            reason: 'parallel: $parallel',
          );
        }
      });

      test('gives Ling 3 the declared tools when there is no render', () {
        final output = '${ling3Call('London')}${ling3Call('Paris')}';
        List<String?> recover({List<ToolDefinition>? tools}) => service
            .parseToolCallsForDisplay(
              streamedContent: output,
              detectedChatFormat: ChatFormat.ling3,
              tools: tools,
            )
            .map((call) => call.arguments['city'] as String?)
            .toList();

        expect(recover(), isEmpty);
        expect(recover(tools: [weatherTool]), ['London', 'Paris']);
      });

      test('keeps one Ministral 3 call without parallel calls', () {
        String call(String city) =>
            '[TOOL_CALLS]getWeather[ARGS]{"city":"$city"}';
        for (final (parallel, cities) in [
          (false, ['London']),
          (true, ['London', 'Paris']),
        ]) {
          expect(
            recoveredCities(
              format: ChatFormat.ministral,
              templateSource:
                  '[SYSTEM_PROMPT][TOOL_CALLS][ARGS]{{ messages[0]["content"] }}',
              output: '${call('London')}${call('Paris')}',
              parallel: parallel,
            ),
            cities,
            reason: 'parallel: $parallel',
          );
        }
      });

      test('keeps both Kimi K3 calls without parallel calls', () {
        String call(int index, String city) =>
            '<|open|>call tool="getWeather" index="$index"<|sep|>'
            '<|open|>argument key="city" type="string"<|sep|>'
            '$city<|close|>argument<|sep|><|close|>call<|sep|>';

        expect(
          recoveredCities(
            format: ChatFormat.kimiK3,
            templateSource:
                '<|open|><|close|><|end_of_msg|>{{ messages[0]["content"] }}',
            output:
                '<|open|>response<|sep|><|close|>response<|sep|>'
                '<|open|>tools<|sep|>${call(1, 'London')}${call(2, 'Paris')}'
                '<|close|>tools<|sep|><|close|>message<|sep|>',
            parallel: false,
          ),
          ['London', 'Paris'],
        );
      });
    });

    test('keeps both Kimi K3 calls without parallel tool calls', () {
      String weatherCall(int index, String city) =>
          '<|open|>call tool="getWeather" index="$index"<|sep|>'
          '<|open|>argument key="city" type="string"<|sep|>'
          '$city<|close|>argument<|sep|><|close|>call<|sep|>';

      final calls = service.parseToolCallsForDisplay(
        streamedContent:
            '<|open|>response<|sep|><|close|>response<|sep|>'
            '<|open|>tools<|sep|>${weatherCall(1, 'London')}'
            '${weatherCall(2, 'Paris')}<|close|>tools<|sep|>'
            '<|close|>message<|sep|>',
        detectedChatFormat: ChatFormat.kimiK3,
      );

      expect(calls.map((call) => call.arguments), [
        {'city': 'London'},
        {'city': 'Paris'},
      ]);
    });

    test('normalizes Gemma 4 channel reasoning into text and thinking', () {
      final normalized = service.normalizeAssistantOutput(
        streamedContent: '<|channel>thought\nplan first<channel|>Final answer.',
        streamedThinking: '',
        toolsEnabled: false,
        detectedChatFormat: ChatFormat.gemma4,
        cleanResponse: (response) => response.trim(),
      );

      expect(normalized.text, 'Final answer.');
      expect(normalized.thinking, 'plan first');
    });

    test('builds debug badges from normalized output state', () {
      final badges = service.buildAssistantDebugBadges(
        detectedChatFormat: ChatFormat.generic,
        hadRawThinkingTags: true,
        hadThinkingStream: false,
        finalThinking: 'reasoning',
        finalText: '{}',
      );

      expect(
        badges,
        containsAll(<String>['fmt:generic', 'think:tag-parse', 'content:json']),
      );
    });
  });
}
