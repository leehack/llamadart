@TestOn('vm')
library;

import 'dart:io';

import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/core/engine/chat_completion_stream_parser.dart';
import 'package:llamadart/src/core/template/chat_format.dart';
import 'package:test/test.dart';

import '../../../../support/gbnf_recognizer.dart';

const String _fixture = 'test/fixtures/templates/Beam-1_0-501B-A23B.jinja';
const String _gptOssFixture =
    'test/fixtures/llama_cpp_templates/openai-gpt-oss-120b.jinja';

const String _reply =
    '<|channel|>analysis<|message|>think<|end|>'
    '<|start|>assistant<|channel|>final<|message|>Hello';

final ToolDefinition _weather = ToolDefinition(
  name: 'get_weather',
  description: 'Weather.',
  parameters: [ToolParam.string('location', required: true)],
);

LlamaChatTemplateResult _render({
  List<ToolDefinition>? tools,
  ToolChoice toolChoice = ToolChoice.auto,
  List<LlamaChatMessage>? messages,
  Map<String, dynamic>? responseFormat,
}) => ChatTemplateEngine.render(
  templateSource: File(_fixture).readAsStringSync(),
  metadata: const {},
  tools: tools,
  toolChoice: toolChoice,
  responseFormat: responseFormat,
  messages:
      messages ??
      const [LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'Hi')],
);

void main() {
  test('Harmony XML final JSON accepts an optional end marker', () {
    final rendered = _render(responseFormat: const {'type': 'json_object'});
    final grammar = GbnfRecognizer(rendered.grammar!);
    const json = '{"amount":123.45,"date":"2025-12-03"}';
    const finalFrame = '<|channel|>final<|message|>$json';
    const analysis =
        '<|channel|>analysis<|message|>think<|end|><|start|>assistant';
    expect(rendered.grammarLazy, isFalse);
    expect(rendered.grammarTriggers, isEmpty);
    expect(grammar.accepts(finalFrame), isTrue);
    expect(grammar.accepts('$analysis$finalFrame<|end|>'), isTrue);
    expect(grammar.accepts(analysis), isFalse);
    expect(grammar.accepts(json), isFalse);
    expect(grammar.accepts('<|channel|>final<|message|>[]'), isFalse);
  });

  test('Beam is detected as Harmony XML and GPT-OSS stays GPT-OSS', () {
    expect(
      detectChatFormat(File(_fixture).readAsStringSync()),
      ChatFormat.harmonyXml,
    );
    expect(
      detectChatFormat(File(_gptOssFixture).readAsStringSync()),
      ChatFormat.gptOss,
    );
    for (final partial in [
      '<|channel|><|constrain|>xml',
      '<|channel|> rfl:parameter',
      '<|constrain|>xml rfl:parameter',
    ]) {
      expect(
        detectChatFormat(partial).name,
        partial.contains('<|channel|>') ? 'gptOss' : 'contentOnly',
        reason: 'all three upstream markers are required: $partial',
      );
    }
  });

  test(
    'tool calling is refused with the capability and the tracking issue',
    () {
      final unsupportedReason = ChatTemplateEngine.toolCallsUnsupportedReason(
        ChatFormat.harmonyXml,
      );
      expect(
        unsupportedReason,
        allOf(contains('Harmony XML'), contains('1165')),
      );
      for (final choice in [ToolChoice.auto, ToolChoice.required]) {
        expect(
          () => _render(tools: [_weather], toolChoice: choice),
          throwsA(
            isA<LlamaUnsupportedException>().having(
              (e) => e.message,
              'message',
              unsupportedReason,
            ),
          ),
          reason: choice.name,
        );
      }
      final none = _render(tools: [_weather], toolChoice: ToolChoice.none);
      expect(none.format, ChatFormat.harmonyXml.index);
      expect(none.grammar, isNull);
    },
  );

  test('plain chat renders and parses reasoning and content', () {
    final result = _render();
    expect(result.format, ChatFormat.harmonyXml.index);
    expect(result.grammar, isNull);
    expect(result.prompt.trimRight(), endsWith('<|start|>assistant'));

    final parsed = ChatTemplateEngine.parse(result.format, _reply);
    expect(parsed.reasoningContent, 'think');
    expect(parsed.content, 'Hello');
    expect(parsed.toolCalls, isEmpty);
  });

  test('assistant reasoning history renders as an analysis frame', () {
    final result = _render(
      messages: const [
        LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'hi'),
        LlamaChatMessage.withContent(
          role: LlamaChatRole.assistant,
          content: [LlamaThinkingContent('pondering'), LlamaTextContent('yo')],
        ),
        LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'again'),
      ],
    );
    expect(
      result.prompt,
      contains('<|channel|>analysis<|message|>pondering<|end|>'),
    );
  });

  // Derived from llama.cpp's harmony-xml parser rules (`unsolicited`), not an
  // upstream emission: upstream ships no Harmony XML sample.
  test(
    'an unsolicited recipient frame yields no content, reasoning or call',
    () {
      const call =
          ' to=get_weather<|channel|>analysis <|constrain|>xml<|message|>'
          '<rfl:parameter name="location">\nSeoul\n</rfl:parameter><|call|>';
      for (final output in [call, '<|start|>assistant$call']) {
        final parsed = ChatTemplateEngine.parse(
          ChatFormat.harmonyXml.index,
          output,
        );
        expect(parsed.content, isEmpty, reason: output);
        expect(parsed.reasoningContent, isNull, reason: output);
        expect(parsed.toolCalls, isEmpty, reason: output);
      }
      final afterReasoning = ChatTemplateEngine.parse(
        ChatFormat.harmonyXml.index,
        '<|channel|>analysis<|message|>think<|end|><|start|>assistant'
        '${call.replaceFirst('<|call|>', '<|end|>')}',
      );
      expect(afterReasoning.reasoningContent, 'think');
      expect(afterReasoning.content, isEmpty);
      expect(afterReasoning.toolCalls, isEmpty);
    },
  );

  test(
    'the rendered Beam result streams reasoning and content deltas',
    () async {
      final result = _render();
      final chunks = await ChatCompletionStreamParser.parse(
        tokenStream: Stream.fromIterable(_reply.split('')),
        templateResult: result,
        parseToolCallsEnabled: false,
        enableThinking: true,
        modelName: 'beam',
        completionId: 'beam-stream',
      ).toList();
      final deltas = chunks.map((c) => c.choices.single.delta).toList();
      expect(deltas.map((d) => d.thinking ?? '').join(), 'think');
      expect(deltas.map((d) => d.content ?? '').join(), 'Hello');
    },
  );
}
