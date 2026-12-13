@TestOn('vm')
library;

import 'dart:io';

import 'package:llamadart/backend.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/core/engine/chat_completion_request_planner.dart';
import 'package:llamadart/src/core/template/resolved_thinking_budget.dart';
import 'package:test/test.dart';

const _messages = [
  LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'hello'),
];
final _tool = ToolDefinition(
  name: 'get_weather',
  description: 'Weather',
  parameters: [ToolParam.string('location', required: true)],
);
const _schema = {
  'type': 'json_schema',
  'json_schema': {
    'schema': {
      'type': 'object',
      'properties': {
        'answer': {'type': 'integer'},
      },
      'required': ['answer'],
    },
  },
};

class _PromptBackend
    implements
        LlamaBackend,
        BackendGrammarConstraintsSupport,
        BackendLazyGrammarSupport {
  @override
  bool get supportsGrammarConstraints => true;
  @override
  bool get supportsLazyGrammar => true;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

GenerationParams _plan(
  String template, {
  String? effort,
  List<ToolDefinition>? tools,
  ToolChoice choice = ToolChoice.auto,
  Map<String, dynamic>? schema,
  bool thinking = true,
  ThinkingBudget budget = const ThinkingBudget(
    maxTokens: 4,
    forcedMessage: 'Done.',
  ),
}) {
  final result = ChatTemplateEngine.render(
    templateSource: File(
      'test/fixtures/llama_cpp_templates/$template',
    ).readAsStringSync(),
    messages: _messages,
    metadata: const {},
    tools: tools,
    toolChoice: choice,
    responseFormat: schema,
    enableThinking: thinking,
    chatTemplateKwargs: effort == null ? null : {'reasoning_effort': effort},
  );
  return ChatCompletionRequestPlanner.build(
    backend: _PromptBackend(),
    templateResult: result,
    messages: _messages,
    params: GenerationParams(thinkingBudget: budget),
    tools: tools,
    responseFormat: schema,
    toolChoice: choice,
    parallelToolCalls: false,
  ).generationParams;
}

List<String> _ends(ThinkingBudget budget) =>
    budget is ResolvedThinkingBudget ? budget.naturalEndTags : [budget.endTag!];

int? _replay(GenerationParams params) {
  final budget = params.thinkingBudget;
  return budget is ResolvedThinkingBudget
      ? budget.replayEndIndexFor(params)
      : null;
}

void main() {
  group('K2 Horizon thinking budget', () {
    const k2 = 'IFM-K2-Horizon.jinja';
    const section = '<ifm|tool_calls>';
    // llama.cpp 1579b025 common/parsers/k2-horizon.cpp: thinking_end_tags.
    for (final (effort, tag) in [
      (null, 'ifm|think'),
      ('high', 'ifm|think'),
      ('medium', 'ifm|think_fast'),
      ('low', 'ifm|think_faster'),
    ]) {
      final closers = ['</$tag>', if (tag != 'ifm|think') '</ifm|think>'];
      test('$effort: follows the prompt-opened thought and its ends', () {
        for (final tools in [
          null,
          [_tool],
        ]) {
          final params = _plan(k2, effort: effort, tools: tools);
          final budget = params.thinkingBudget!;
          expect(budget.startTag, '<$tag>');
          expect(budget.endTag, '</$tag>');
          expect(budget.forcedMessage, 'Done.');
          expect(_ends(budget), [...closers, section]);
          expect(
            _replay(params),
            tools == null ? isNull : closers.length,
            reason: 'tools: ${tools != null}',
          );
        }
      });

      test('$effort: an eager grammar that takes the thought leaves the '
          'section opening out', () {
        for (final params in [
          _plan(
            k2,
            effort: effort,
            tools: [_tool],
            choice: ToolChoice.required,
          ),
          _plan(k2, effort: effort, schema: _schema),
        ]) {
          final budget = params.thinkingBudget!;
          expect(budget.startTag, '<$tag>');
          expect(budget.endTag, '</$tag>');
          expect(_ends(budget), closers);
          expect(budget is ResolvedThinkingBudget, closers.length > 1);
          expect(_replay(params), isNull);
        }
      });

      test('$effort: thinking off and an explicit end stay single', () {
        final off = _plan(k2, effort: effort, tools: [_tool], thinking: false);
        expect(off.thinkingBudget, isNot(isA<ResolvedThinkingBudget>()));
        expect(off.thinkingBudget!.startTag, '<ifm|think>');
        expect(off.thinkingBudget!.endTag, '</ifm|think>');

        final explicit = _plan(
          k2,
          effort: effort,
          tools: [_tool],
          budget: const ThinkingBudget(maxTokens: 4, endTag: '</ifm|think>'),
        ).thinkingBudget!;
        expect(explicit, isNot(isA<ResolvedThinkingBudget>()));
        expect(explicit.startTag, '<$tag>');
        expect(explicit.endTag, '</ifm|think>');
      });
    }

    test('the format-only helper selects the high effort ends', () {
      final budget =
          ChatTemplateEngine.resolveThinkingBudget(
                ChatFormat.k2Horizon.index,
                const ThinkingBudget(maxTokens: 4),
              )
              as ResolvedThinkingBudget;
      expect(budget.startTag, '<ifm|think>');
      expect(budget.endTag, '</ifm|think>');
      expect(budget.naturalEndTags, ['</ifm|think>', section]);
      GenerationParams raw(String trigger) => GenerationParams(
        thinkingBudget: budget,
        grammar: 'root ::= "$section"',
        grammarLazy: true,
        grammarTriggers: [
          GenerationGrammarTrigger.typed(
            type: GrammarTriggerType.word,
            value: trigger,
          ),
        ],
      );
      expect(budget.replayEndIndexFor(raw(section)), 1);
      expect(budget.replayEndIndexFor(raw('<tool_call>')), isNull);
      expect(budget.replayEndIndexFor(raw('</ifm|think>')), isNull);
    });
  });

  group('Ling 3 thinking budget', () {
    const ling = 'inclusionai-ling-3.0-flash.jinja';
    test('a tool call ends the thought and reaches the paused grammar', () {
      final none = _plan(ling);
      expect(_ends(none.thinkingBudget!), ['</think>', '<tool_call>']);
      expect(_replay(none), isNull);

      for (final choice in [ToolChoice.auto, ToolChoice.required]) {
        final params = _plan(ling, tools: [_tool], choice: choice);
        expect(params.grammarLazy, choice == ToolChoice.auto);
        expect(_ends(params.thinkingBudget!), ['</think>', '<tool_call>']);
        expect(params.thinkingBudget!.forcedMessage, 'Done.');
        expect(_replay(params), 1, reason: '$choice');
        if (choice == ToolChoice.required) {
          expect(_replay(params.copyWith(grammar: 'root ::= "{}"')), isNull);
          expect(_replay(params.copyWith(grammarRoot: 'answer')), isNull);
        } else {
          expect(_replay(params.copyWith(grammarTriggers: const [])), isNull);
        }
      }
    });

    test('a response schema, a closed thought and an explicit end stay '
        'single', () {
      for (final params in [
        _plan(ling, schema: _schema),
        _plan(ling, tools: [_tool], schema: _schema),
        _plan(ling, tools: [_tool], thinking: false),
        _plan(
          ling,
          tools: [_tool],
          budget: const ThinkingBudget(maxTokens: 4, endTag: '</think>'),
        ),
      ]) {
        expect(params.thinkingBudget, isNot(isA<ResolvedThinkingBudget>()));
        expect(params.thinkingBudget!.startTag, '<think>');
        expect(params.thinkingBudget!.endTag, '</think>');
      }
    });
  });

  test('Qwen3-Coder XML still counts to <tool_call> under a response '
      'schema', () {
    for (final schema in [null, _schema]) {
      final params = _plan('LFM3.jinja', schema: schema);
      expect(_ends(params.thinkingBudget!), ['</think>', '<tool_call>']);
    }
  });

  test('a paused caller grammar keeps the tool opening as an end', () {
    for (final template in [
      'IFM-K2-Horizon.jinja',
      'inclusionai-ling-3.0-flash.jinja',
    ]) {
      final result = ChatTemplateEngine.render(
        templateSource: File(
          'test/fixtures/llama_cpp_templates/$template',
        ).readAsStringSync(),
        messages: _messages,
        metadata: const {},
      );
      List<String> ends({required bool lazy}) => _ends(
        ChatCompletionRequestPlanner.build(
          backend: _PromptBackend(),
          templateResult: result,
          messages: _messages,
          params: GenerationParams(
            thinkingBudget: const ThinkingBudget(maxTokens: 4),
            grammar: 'root ::= think-body "x"\nthink-body ::= "y"\n',
            grammarLazy: lazy,
            grammarTriggers: [
              if (lazy)
                const GenerationGrammarTrigger.typed(
                  type: GrammarTriggerType.word,
                  value: 'y',
                ),
            ],
          ),
          toolChoice: ToolChoice.auto,
          parallelToolCalls: false,
        ).generationParams.thinkingBudget!,
      );
      expect(ends(lazy: true), hasLength(2), reason: template);
      expect(ends(lazy: false), hasLength(1), reason: template);
    }
  });
}
