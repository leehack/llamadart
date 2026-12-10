@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/core/engine/chat_completion_stream_parser.dart';
import 'package:llamadart/src/core/template/chat_format.dart';
import 'package:test/test.dart';

final String _template = File(
  'test/fixtures/llama_cpp_templates/llm-jp-llm-jp-4.1-8b-thinking.jinja',
).readAsStringSync();
const String _gptOssFixture =
    'test/fixtures/llama_cpp_templates/openai-gpt-oss-120b.jinja';

final ToolDefinition _special = ToolDefinition(
  name: 'special_function',
  description: "I'm special",
  parameters: [ToolParam.integer('arg1', required: true)],
);

const String _thoughts = "<|channel|> analysis<|message|> I'm\nthinking<|end|>";
const String _call =
    '<|start|> assistant to=functions.special_function<|channel|> commentary '
    '<|constrain|>  json<|message|> ';

LlamaChatTemplateResult _render({
  List<ToolDefinition>? tools,
  ToolChoice toolChoice = ToolChoice.auto,
  bool parallelToolCalls = false,
  List<LlamaChatMessage>? messages,
  String? template,
}) => ChatTemplateEngine.render(
  templateSource: template ?? _template,
  metadata: const {},
  tools: tools,
  toolChoice: toolChoice,
  parallelToolCalls: parallelToolCalls,
  messages:
      messages ??
      const [LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'Hi')],
);

ChatParseResult _parse(String output, {bool tools = false}) =>
    ChatTemplateEngine.parse(
      ChatFormat.llmJpHarmony.index,
      output,
      parseToolCalls: tools,
    );

void main() {
  test('parses llama-server emissions like llama-server', () {
    final upstream =
        jsonDecode(
              File(
                'test/fixtures/llm_jp_harmony_upstream.json',
              ).readAsStringSync(),
            )
            as Map<String, dynamic>;
    final scenarios = upstream['scenarios'] as Map<String, dynamic>;
    for (final name in [
      'plain',
      'auto',
      'auto_nocall',
      'parallel',
      'required',
      'schema',
    ]) {
      final scenario = scenarios[name] as Map<String, dynamic>;
      final expected = scenario['message'] as Map<String, dynamic>;
      final parsed = _parse(scenario['raw'] as String, tools: true);
      expect(parsed.content, expected['content'] ?? '', reason: name);
      expect(
        parsed.reasoningContent,
        expected['reasoning_content'],
        reason: name,
      );
      final calls = (expected['tool_calls'] as List<dynamic>? ?? const [])
          .cast<Map<String, dynamic>>();
      expect(
        parsed.toolCalls.map((c) => c.function?.name),
        calls.map((c) => (c['function'] as Map)['name']),
        reason: name,
      );
      expect(
        parsed.toolCalls.map((c) => jsonDecode(c.function!.arguments!)),
        calls.map(
          (c) => jsonDecode((c['function'] as Map)['arguments'] as String),
        ),
        reason: name,
      );
    }
  });

  test('the marker is detected before the other Harmony formats', () {
    expect(detectChatFormat(_template), ChatFormat.llmJpHarmony);
    expect(
      detectChatFormat(File(_gptOssFixture).readAsStringSync()),
      ChatFormat.gptOss,
    );
    expect(
      detectChatFormat(
        '{#- chat_format=llm-jp-harmony-v1 -#}<|channel|><|constrain|>xml rfl:parameter',
      ),
      ChatFormat.llmJpHarmony,
    );
    expect(
      detectChatFormat('chat_format=llm-jp-harmony-v2 <|channel|>'),
      ChatFormat.gptOss,
    );
  });

  group('llama.cpp test-chat.cpp samples', () {
    test('final channel', () {
      final parsed = _parse(
        "<|channel|> final<|message|> Hello, world!\nWhat's up?",
      );
      expect(parsed.content, "Hello, world!\nWhat's up?");
      expect(parsed.reasoningContent, isNull);
    });
    // llama.cpp strips exactly one space; every Dart Harmony frame trims.
    test('body is trimmed like every Harmony frame', () {
      expect(_parse('<|channel|> final<|message|>  padded').content, 'padded');
    });
    test('reasoning and content', () {
      final parsed = _parse(
        "$_thoughts<|start|> assistant<|channel|> final<|message|> Hello, world!\nWhat's up?",
      );
      expect(parsed.reasoningContent, "I'm\nthinking");
      expect(parsed.content, "Hello, world!\nWhat's up?");
    });
    test('partial reasoning', () {
      final parsed = ChatTemplateEngine.parse(
        ChatFormat.llmJpHarmony.index,
        "<|channel|> analysis<|message|> I'm\nthinking",
        isPartial: true,
      );
      expect(parsed.reasoningContent, "I'm\nthinking");
      expect(parsed.content, isEmpty);
    });
    test('call with the recipient in the role header', () {
      final parsed = _parse('$_thoughts$_call{"arg1": 1}', tools: true);
      expect(parsed.reasoningContent, "I'm\nthinking");
      expect(parsed.content, isEmpty);
      expect(parsed.toolCalls.single.function?.name, 'special_function');
      expect(parsed.toolCalls.single.function?.arguments, '{"arg1":1}');
    });
    test('call with the recipient in the channel header', () {
      final parsed = _parse(
        '<|channel|> commentary to=functions.special_function<|message|> {"arg1": 1}',
        tools: true,
      );
      expect(parsed.toolCalls.single.function?.arguments, '{"arg1":1}');
      expect(parsed.content, isEmpty);
    });
    test('parallel calls separated by <|end|>', () {
      final parsed = _parse(
        '$_thoughts$_call{"arg1": 1}<|end|>$_call{"arg1": 2}',
        tools: true,
      );
      expect(parsed.reasoningContent, "I'm\nthinking");
      expect(parsed.toolCalls.map((c) => c.function?.arguments), [
        '{"arg1":1}',
        '{"arg1":2}',
      ]);
      expect(parsed.toolCalls.map((c) => c.index), [0, 1]);
    });
    test('structured output with a constraint', () {
      final parsed = _parse(
        '<|channel|> analysis<|message|> I need JSON<|end|>'
        '<|start|> assistant<|channel|> final <|constrain|>  json<|message|> '
        '{"amount": 123.45, "date": "2025-12-03"}',
      );
      expect(parsed.reasoningContent, 'I need JSON');
      expect(parsed.content, '{"amount": 123.45, "date": "2025-12-03"}');
    });
  });

  test('GPT-OSS keeps a spaced frame as text', () {
    final parsed = ChatTemplateEngine.parse(
      ChatFormat.gptOss.index,
      '<|channel|>final<|message|>a<|end|><|start|> assistant<|channel|> analysis<|message|> b',
    );
    expect(parsed.reasoningContent, isNull);
    expect(parsed.content, contains('<|start|> assistant'));
  });

  test('tools render a lazy grammar with llama.cpp triggers', () {
    final result = _render(tools: [_special], parallelToolCalls: true);
    expect(result.format, ChatFormat.llmJpHarmony.index);
    expect(result.grammarLazy, isTrue);
    expect(result.prompt, endsWith('<|start|>assistant'));
    expect(result.grammarTriggers.map((t) => (t.type, t.value)), [
      (2, r'^\s+to$'),
      (2, r'^<\|channel\|>\s*(?:commentary|analysis)\s+to=functions$'),
      (2, r'<\|start\|>\s*assistant(\s+to)'),
      (
        2,
        r'<\|start\|>\s*assistant(<\|channel\|>\s*(?:commentary|analysis)\s+to)',
      ),
    ]);
    final rules = {
      for (final line in result.grammar!.split('\n'))
        line.substring(0, line.indexOf(' ::= ')): line.substring(
          line.indexOf(' ::= ') + 5,
        ),
    };
    expect(rules['root'], 'tool-call');
    expect(rules['tool-call'], 'tool-choice (end start tool-choice)*');
    expect(rules['start'], '"<|start|>" [ ]* "assistant"');
    expect(rules['channel'], '"<|channel|>" [ ]* ("commentary" | "analysis")');
    expect(
      rules['constraint'],
      '(space ("<|constrain|>" [ ]*)? [A-Za-z0-9_-]+)?',
    );
    expect(rules['message'], '"<|message|>" " "?');
    expect(
      rules['tool-0'],
      '" to=functions.special_function" channel constraint message tool-0-args | '
      'channel " to=functions.special_function" constraint message tool-0-args',
    );
    final single = _render(tools: [_special]);
    expect(single.grammar, contains('\ntool-call ::= tool-choice\n'));
  });

  test('required allows analysis before the call and is not lazy', () {
    final result = _render(tools: [_special], toolChoice: ToolChoice.required);
    expect(result.grammarLazy, isFalse);
    expect(result.grammarTriggers, isEmpty);
    expect(result.grammar, contains('root ::= (any start)* tool-call\n'));
    expect(
      result.grammar,
      contains('\nany ::= channel message message-content end\n'),
    );
  });

  test('none renders without grammar', () {
    final result = _render(tools: [_special], toolChoice: ToolChoice.none);
    expect(result.grammar, isNull);
    expect(result.format, ChatFormat.llmJpHarmony.index);
  });

  test('a call message with reasoning and content renders', () {
    for (final template in [
      _template,
      File(_gptOssFixture).readAsStringSync(),
    ]) {
      final result = _render(
        template: template,
        tools: [_special],
        messages: [
          const LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'Hi'),
          const LlamaChatMessage.withContent(
            role: LlamaChatRole.assistant,
            content: [
              LlamaThinkingContent('pondering'),
              LlamaTextContent('preamble'),
              LlamaToolCallContent(
                id: 'c1',
                name: 'special_function',
                arguments: {'arg1': 1},
                rawJson: '{"arg1":1}',
              ),
            ],
          ),
          const LlamaChatMessage.withContent(
            role: LlamaChatRole.tool,
            content: [
              LlamaToolResultContent(
                id: 'c1',
                name: 'special_function',
                result: 'ok',
              ),
            ],
          ),
        ],
      );
      expect(
        result.prompt,
        contains('to=functions.special_function<|channel|>commentary'),
      );
      expect(result.prompt, isNot(contains('preamble')));
    }
  });

  test('a GPT-OSS call message with empty reasoning keeps its text', () {
    {
      final result = _render(
        template: File(_gptOssFixture).readAsStringSync(),
        tools: [_special],
        messages: [
          const LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'Hi'),
          const LlamaChatMessage.withContent(
            role: LlamaChatRole.assistant,
            content: [
              LlamaThinkingContent(''),
              LlamaTextContent('note'),
              LlamaToolCallContent(
                id: 'c1',
                name: 'special_function',
                arguments: {'arg1': 1},
                rawJson: '{"arg1":1}',
              ),
            ],
          ),
          const LlamaChatMessage.withContent(
            role: LlamaChatRole.tool,
            content: [
              LlamaToolResultContent(
                id: 'c1',
                name: 'special_function',
                result: 'ok',
              ),
            ],
          ),
        ],
      );
      expect(result.prompt, contains('note'));
    }
  });

  test('the rendered result streams like the parse', () async {
    final result = _render(tools: [_special], parallelToolCalls: true);
    final output = '$_thoughts$_call{"arg1": 1}<|end|>$_call{"arg1": 2}';
    final chunks = await ChatCompletionStreamParser.parse(
      tokenStream: Stream.fromIterable(output.split('')),
      templateResult: result,
      parseToolCallsEnabled: true,
      enableThinking: true,
      modelName: 'llm-jp',
      completionId: 'llm-jp-stream',
      tools: [_special],
    ).toList();
    final deltas = chunks.map((c) => c.choices.single.delta).toList();
    expect(deltas.map((d) => d.thinking ?? '').join(), "I'm\nthinking");
    expect(deltas.map((d) => d.content ?? '').join(), isEmpty);
    expect(
      deltas
          .expand((d) => d.toolCalls ?? const <LlamaCompletionChunkToolCall>[])
          .map((c) => c.function?.arguments),
      ['{"arg1":1}', '{"arg1":2}'],
    );
  });
}
