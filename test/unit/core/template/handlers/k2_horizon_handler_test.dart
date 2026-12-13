@TestOn('vm')
library;

import 'dart:io';

import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/core/template/chat_format.dart';
import 'package:llamadart/src/core/template/chat_template_engine.dart';
import 'package:llamadart/src/core/template/handlers/k2_horizon_handler.dart';
import 'package:llamadart/src/core/template/resolved_thinking_budget.dart';
import 'package:llamadart/src/core/template/template_internal_metadata.dart';
import 'package:llamadart/src/core/template/tool_call_grammar_utils.dart';
import 'package:test/test.dart';

const _think = '</ifm|think>';
const _fast = '</ifm|think_fast>';
const _faster = '</ifm|think_faster>';
const _open = '<ifm|tool_calls>';
const _close = '</ifm|tool_calls>';

final _fixture = File(
  'test/fixtures/llama_cpp_templates/IFM-K2-Horizon.jinja',
).readAsStringSync();

const _schema = {
  'type': 'json_schema',
  'json_schema': {
    'schema': {
      'type': 'object',
      'properties': {
        'answer': {'type': 'integer'},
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
  test('detects K2 Horizon only when both markers are present', () {
    expect(detectChatFormat(_fixture), ChatFormat.k2Horizon);
    expect(detectChatFormat('<|ifm|im_start|>'), ChatFormat.contentOnly);
    expect(detectChatFormat('<ifm|tool_calls>'), ChatFormat.contentOnly);
  });

  group('render', () {
    test('prompt-opened thought, stops and preserved tokens', () {
      for (final (kwargs, tag) in [
        (null, 'ifm|think'),
        ({'reasoning_effort': 'high'}, 'ifm|think'),
        ({'reasoning_effort': 'medium'}, 'ifm|think_fast'),
        ({'reasoning_effort': 'low'}, 'ifm|think_faster'),
      ]) {
        for (final rendered in [
          _render(kwargs: kwargs),
          _render(kwargs: kwargs, tools: [_special]),
          _render(
            kwargs: kwargs,
            tools: [_special],
            toolChoice: ToolChoice.required,
          ),
          _render(kwargs: kwargs, responseFormat: _schema),
        ]) {
          expect(rendered.format, ChatFormat.k2Horizon.index);
          expect(
            rendered.prompt,
            endsWith('<|ifm|im_start|>assistant\n<$tag>\n'),
          );
          expect(rendered.thinkingForcedOpen, isTrue, reason: tag);
          expect(rendered.additionalStops, ['<|ifm|im_end|>']);
          expect(rendered.preservedTokens, [
            '</$tag>',
            if (tag != 'ifm|think') _think,
            '<$tag>',
            _open,
            _close,
            '<ifm|tool_call>',
            '</ifm|tool_call>',
            '<ifm|arg_key>',
            '</ifm|arg_key>',
            '<ifm|arg_type>',
            '</ifm|arg_type>',
            '<ifm|arg_value>',
            '</ifm|arg_value>',
          ]);
          expect(
            rendered.preservedTokens.toSet().intersection(
              rendered.additionalStops.toSet(),
            ),
            isEmpty,
          );
        }
      }
      expect(_render().grammar, isNull);
    });

    test('auto is lazy on the section opening, required is eager', () {
      final auto = _render(tools: [_special]);
      expect(auto.grammarLazy, isTrue);
      expect(auto.grammarTriggers.map((t) => (t.type, t.value)), [(0, _open)]);
      expect(auto.grammar, startsWith('root ::= k2-section\n'));
      final required = _render(
        tools: [_special],
        toolChoice: ToolChoice.required,
      );
      expect(required.grammarLazy, isFalse);
      expect(required.grammarTriggers, isEmpty);
      expect(singleToolCallOf(auto), isFalse);
      // The handler itself, before the engine normalizes a required call.
      final direct = K2HorizonHandler().render(
        templateSource: _fixture,
        messages: const [
          LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'Hi'),
        ],
        metadata: {internalToolChoiceMetadataKey: ToolChoice.required.name},
        tools: [_special],
      );
      expect(direct.grammarLazy, isFalse);
      expect(direct.grammarTriggers, isEmpty);
      expect(direct.grammar, startsWith('root ::= think-body '));
    });

    test('thinking off closes the thought with an empty <ifm|think> block '
        'at every effort', () {
      for (final kwargs in [
        null,
        {'reasoning_effort': 'medium'},
        {'reasoning_effort': 'low'},
      ]) {
        final rendered = _render(enableThinking: false, kwargs: kwargs);
        expect(
          rendered.prompt,
          endsWith('<|ifm|im_start|>assistant\n<ifm|think>$_think'),
        );
        expect(rendered.thinkingForcedOpen, isFalse);
        expect(rendered.preservedTokens.take(2), [_think, '<ifm|think>']);
      }
      // The enable_thinking kwarg is what the engine resolves.
      expect(
        _render(kwargs: {'enable_thinking': false}).thinkingForcedOpen,
        isFalse,
      );
    });

    test('an unsupported effort or call format is the template error', () {
      for (final kwargs in [
        {'reasoning_effort': 'none'},
        {'tool_call_format': 'yaml'},
      ]) {
        expect(
          () => _render(kwargs: kwargs),
          throwsA(isA<LlamaInferenceException>()),
        );
      }
    });

    test('history without a thinking field renders, with and without '
        'reasoning and calls', () {
      final rendered = _render(
        tools: [_special],
        messages: [
          const LlamaChatMessage.fromText(
            role: LlamaChatRole.user,
            text: 'Run it',
          ),
          const LlamaChatMessage.fromText(
            role: LlamaChatRole.assistant,
            text: 'On it.',
          ),
          LlamaChatMessage.withContent(
            role: LlamaChatRole.assistant,
            content: const [
              LlamaThinkingContent('Need the tool.'),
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
                result: 'done',
              ),
            ],
          ),
        ],
      );
      expect(
        rendered.prompt,
        contains(
          '<|ifm|im_start|>assistant\n<ifm|think>\n$_think'
          'On it.<|ifm|im_end|>',
        ),
      );
      expect(
        rendered.prompt,
        contains(
          '<ifm|think>\nNeed the tool.$_think$_open\n'
          '<ifm|tool_call>special_function\n'
          '<ifm|arg_key>arg1</ifm|arg_key>\n'
          '<ifm|arg_value>1</ifm|arg_value>\n'
          '</ifm|tool_call>\n$_close<|ifm|im_end|>'
          '<|ifm|im_start|>tool\ndone<|ifm|im_end|>',
        ),
      );
    });

    test('XML name delimiters are refused and JSON accepts them', () {
      final lineBreak = ToolDefinition(
        name: 'a\nb',
        description: 'x',
        parameters: const [],
      );
      final brace = ToolDefinition(
        name: ' {a',
        description: 'x',
        parameters: const [],
      );
      final key = ToolDefinition(
        name: 'k',
        description: 'x',
        parameters: [ToolParam.string('a</ifm|arg_key>b')],
      );
      for (final tool in [lineBreak, brace, key]) {
        for (final kwargs in [
          null,
          {'tool_call_format': 'xml_typed'},
        ]) {
          expect(
            () => _render(tools: [tool], kwargs: kwargs),
            throwsA(isA<LlamaUnsupportedException>()),
            reason: tool.name,
          );
        }
      }
      expect(
        _render(
          tools: [lineBreak, brace, key],
          kwargs: {'tool_call_format': 'json'},
        ).grammar,
        isNotNull,
      );
      expect(
        () => _render(tools: [_special, _special]),
        throwsA(isA<LlamaUnsupportedException>()),
      );
    });

    test('a format-default thinking budget also ends at the tool section', () {
      final budget = resolveTemplateThinkingBudget(
        ChatFormat.k2Horizon.index,
        const ThinkingBudget(maxTokens: 8),
        rendersPrompt: true,
      );
      expect(budget.startTag, '<ifm|think>');
      expect(budget.endTag, _think);
      expect((budget as ResolvedThinkingBudget).naturalEndTags, [
        _think,
        _open,
      ]);
    });

    test('every eager grammar after a prompt-opened thought keeps applied '
        'through it', () {
      for (final (kwargs, closer) in [
        (null, '"$_think"'),
        ({'reasoning_effort': 'medium'}, '("$_fast" | "$_think")'),
        ({'reasoning_effort': 'low'}, '("$_faster" | "$_think")'),
      ]) {
        for (final rendered in [
          _render(
            kwargs: kwargs,
            tools: [_special],
            toolChoice: ToolChoice.required,
          ),
          _render(kwargs: kwargs, responseFormat: _schema),
        ]) {
          expect(rendered.grammarLazy, isFalse);
          expect(
            ToolCallGrammarUtils.keepsAppliedThroughThought(rendered.grammar!),
            isTrue,
          );
          expect(
            rendered.grammar,
            startsWith('root ::= think-body $closer think-space ('),
          );
        }
      }
      for (final rendered in [
        _render(enableThinking: false, tools: [_special]),
        _render(
          enableThinking: false,
          tools: [_special],
          toolChoice: ToolChoice.required,
        ),
        _render(enableThinking: false, responseFormat: _schema),
        _render(tools: [_special]),
      ]) {
        expect(rendered.grammar, isNot(contains('think-body')));
      }
    });
  });
}
