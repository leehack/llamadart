@TestOn('vm')
library;

import 'dart:io';

import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/core/template/chat_format.dart';
import 'package:llamadart/src/core/template/chat_template_engine.dart';
import 'package:llamadart/src/core/template/resolved_thinking_budget.dart';
import 'package:llamadart/src/core/template/tool_call_grammar_utils.dart';
import 'package:test/test.dart';

const _end = '<|channel_end|>';
const _analysisHeader = '<|channel_start|>analysis<|content|>';
const _finalHeader = '<|channel_start|>final<|content|>';
const _toolsHeader = '<|channel_start|>tools<|content|>';

final _fixture = File(
  'test/fixtures/llama_cpp_templates/OVHaiLLM-Olala-v1.0-mini.jinja',
).readAsStringSync();

const _schema = {
  'type': 'json_schema',
  'json_schema': {
    'schema': {
      'type': 'object',
      'properties': {
        'answer': {'type': 'string'},
      },
      'required': ['answer'],
      'additionalProperties': false,
    },
  },
};

final _special = ToolDefinition(
  name: 'special_function',
  description: 'Handle an integer.',
  parameters: [ToolParam.integer('arg1', required: true)],
);
String _call(String id, String name, String arguments) =>
    '<call id="$id"><name>$name</name><arguments>$arguments</arguments></call>';

String _tools(List<String> calls) =>
    '$_toolsHeader<toolcalls>${calls.join()}</toolcalls>$_end';

LlamaChatTemplateResult _render({
  bool enableThinking = true,
  List<ToolDefinition>? tools,
  ToolChoice toolChoice = ToolChoice.auto,
  Map<String, dynamic>? responseFormat,
  Map<String, dynamic>? kwargs,
  List<LlamaChatMessage>? messages,
}) => ChatTemplateEngine.render(
  templateSource: _fixture,
  messages:
      messages ??
      const [LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'Hi')],
  metadata: const {},
  tools: tools,
  toolChoice: toolChoice,
  enableThinking: enableThinking,
  responseFormat: responseFormat,
  chatTemplateKwargs: kwargs,
);

void main() {
  test('detects Olala only when both markers are present', () {
    expect(detectChatFormat(_fixture), ChatFormat.olala);
    expect(detectChatFormat('<|channel_start|>'), ChatFormat.contentOnly);
    expect(detectChatFormat('<toolcalls>'), ChatFormat.contentOnly);
  });

  group('render', () {
    test('prompt-opened analysis, stops and preserved tokens', () {
      for (final rendered in [
        _render(),
        _render(tools: [_special]),
        _render(tools: [_special], toolChoice: ToolChoice.required),
        _render(responseFormat: _schema),
      ]) {
        expect(rendered.format, ChatFormat.olala.index);
        expect(
          rendered.prompt,
          endsWith('<|im_start|>assistant$_analysisHeader'),
        );
        expect(rendered.thinkingForcedOpen, isTrue);
        expect(rendered.additionalStops, isEmpty);
        expect(rendered.preservedTokens, [
          '<|im_start|>',
          '<|im_end|>',
          '<|channel_start|>',
          _end,
          '<|content|>',
        ]);
        expect(rendered.grammarLazy, isFalse);
        expect(rendered.grammarTriggers, isEmpty);
      }
      expect(_render().grammar, isNull);
    });

    test('thinking off closes the analysis channel in the template', () {
      for (final rendered in [
        _render(enableThinking: false),
        _render(kwargs: {'reasoning_effort': 'none'}),
        _render(kwargs: {'reasoning_effort': 'Disabled'}),
      ]) {
        expect(rendered.prompt, endsWith('$_analysisHeader$_end'));
        expect(rendered.prompt, contains('Reasoning effort: '));
        expect(rendered.thinkingForcedOpen, isFalse);
      }
      expect(
        _render(enableThinking: false).prompt,
        contains('Reasoning effort: none\n'),
      );
      final explicit = _render(
        enableThinking: false,
        kwargs: {'reasoning_effort': 'high'},
      );
      expect(explicit.prompt, contains('Reasoning effort: high\n'));
      expect(explicit.prompt, endsWith(_analysisHeader));
      expect(explicit.thinkingForcedOpen, isTrue);
      expect(_render().prompt, contains('Reasoning effort: medium\n'));
    });

    test('tool history renders name and id in the metadata channel', () {
      final rendered = _render(
        tools: [_special],
        messages: [
          const LlamaChatMessage.fromText(
            role: LlamaChatRole.user,
            text: 'Run it',
          ),
          LlamaChatMessage.withContent(
            role: LlamaChatRole.assistant,
            content: const [
              LlamaToolCallContent(
                id: 'call_7',
                name: 'special_function',
                arguments: {'arg1': 1},
                rawJson: '{"arg1":1}',
              ),
            ],
          ),
          LlamaChatMessage.withContent(
            role: LlamaChatRole.tool,
            content: const [
              LlamaToolResultContent(
                id: 'call_7',
                name: 'special_function',
                result: {'ok': true},
              ),
            ],
          ),
        ],
      );
      expect(
        rendered.prompt,
        contains(
          '<call id="call_7"><name>special_function</name>'
          '<arguments>{"arg1": 1}</arguments></call>',
        ),
      );
      expect(
        rendered.prompt,
        contains(
          '<|im_start|>tool<|channel_start|>metadata<|content|>'
          '{"name": "special_function", "id": "call_7"}$_end',
        ),
      );
    });

    test('a tool name that holds the name terminator is refused', () {
      expect(
        () => _render(
          tools: [
            ToolDefinition(
              name: 'a</name>b',
              description: 'x',
              parameters: const [],
            ),
          ],
        ),
        throwsA(isA<LlamaUnsupportedException>()),
      );
    });

    test('a thinking budget ends at the handler end tag alone', () {
      final budget = resolveTemplateThinkingBudget(
        ChatFormat.olala.index,
        const ThinkingBudget(maxTokens: 8),
        rendersPrompt: true,
      );
      expect(budget.startTag, _analysisHeader);
      expect(budget.endTag, _end);
      expect(budget, isNot(isA<ResolvedThinkingBudget>()));
    });

    test('every grammar after a prompt-opened analysis keeps applied through '
        'the thought', () {
      for (final rendered in [
        _render(tools: [_special]),
        _render(tools: [_special], toolChoice: ToolChoice.required),
        _render(responseFormat: _schema),
      ]) {
        expect(
          ToolCallGrammarUtils.keepsAppliedThroughThought(rendered.grammar!),
          isTrue,
        );
        expect(
          rendered.grammar,
          startsWith('root ::= think-body "$_end" think-space ('),
        );
      }
      for (final rendered in [
        _render(enableThinking: false, tools: [_special]),
        _render(
          enableThinking: false,
          tools: [_special],
          toolChoice: ToolChoice.required,
        ),
        _render(enableThinking: false, responseFormat: _schema),
      ]) {
        expect(rendered.grammar, isNot(contains('think-body')));
      }
    });
  });

  group('parse', () {
    const thought = "I'm\nthinking";
    const answer = "Hello, world!\nWhat's up?";

    test('extracts reasoning and the answer from a prompt-opened reply', () {
      final parsed = ChatTemplateEngine.parseRendered(
        _render(),
        '$thought$_end$_finalHeader$answer$_end',
      );
      expect(parsed.reasoningContent, thought);
      expect(parsed.content, answer);
      expect(parsed.toolCalls, isEmpty);
    });

    test('extracts a declared call and preserves its id', () {
      final parsed = ChatTemplateEngine.parseRendered(
        _render(tools: [_special]),
        '$thought$_end$_finalHeader$_end'
        '${_tools([_call('call_0', 'special_function', '{"arg1": 1}')])}',
        tools: [_special],
      );
      expect(parsed.reasoningContent, thought);
      expect(parsed.content, isEmpty);
      final call = parsed.toolCalls.single;
      expect(call.id, 'call_0');
      expect(call.function?.name, 'special_function');
      expect(call.function?.arguments, '{"arg1":1}');
    });

    test('keeps quoted tool markup in the answer', () {
      const content = 'Call it like <toolcalls></toolcalls>';
      final parsed = ChatTemplateEngine.parseRendered(
        _render(tools: [_special]),
        '$_end$_finalHeader$content$_end',
        tools: [_special],
      );
      expect(parsed.content, content);
      expect(parsed.toolCalls, isEmpty);
    });

    test('holds an unfinished call during partial parsing', () {
      const channel = '$_toolsHeader<toolcalls><call id="call_0"><name>spe';
      final rendered = _render(tools: [_special]);
      final output =
          '$thought$_end'
          '$_finalHeader'
          'Working.$_end$channel';
      final partial = ChatTemplateEngine.parseRendered(
        rendered,
        output,
        isPartial: true,
        tools: [_special],
      );
      final finalReply = ChatTemplateEngine.parseRendered(
        rendered,
        output,
        tools: [_special],
      );
      expect(partial.content, 'Working.');
      expect(finalReply.content, 'Working.$channel');
      expect(partial.reasoningContent, thought);
      expect(finalReply.reasoningContent, thought);
      expect(partial.toolCalls, isEmpty);
      expect(finalReply.toolCalls, isEmpty);
    });

    test(
      'parses well-formed calls without declarations and honors calls off',
      () {
        final reply = _tools([_call('call_0', 'unknown', '{"arg1": 1}')]);
        final output = '$_end$reply';
        final parsed = ChatTemplateEngine.parse(
          ChatFormat.olala.index,
          output,
          thinkingForcedOpen: true,
        );
        expect(parsed.content, isEmpty);
        expect(parsed.toolCalls.single.function?.name, 'unknown');
        final text = ChatTemplateEngine.parseRendered(
          _render(tools: [_special]),
          output,
          parseToolCalls: false,
          tools: [_special],
        );
        expect(text.toolCalls, isEmpty);
        expect(text.content, reply);
      },
    );
  });
}
