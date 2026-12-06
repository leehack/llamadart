@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:llamadart/src/backends/backend.dart';
import 'package:llamadart/src/core/engine/chat_completion_request_planner.dart';
import 'package:llamadart/src/core/models/chat/chat_message.dart';
import 'package:llamadart/src/core/models/chat/chat_role.dart';
import 'package:llamadart/src/core/models/chat/chat_template_result.dart';
import 'package:llamadart/src/core/models/inference/generation_params.dart';
import 'package:llamadart/src/core/models/inference/tool_choice.dart';
import 'package:llamadart/src/core/models/tools/tool_definition.dart';
import 'package:llamadart/src/core/models/tools/tool_param.dart';
import 'package:llamadart/src/core/template/chat_format.dart';
import 'package:llamadart/src/core/template/chat_template_engine.dart';
import 'package:llamadart/src/core/template/resolved_thinking_budget.dart';
import 'package:test/test.dart';

void main() {
  final fixture =
      jsonDecode(
            File(
              'test/fixtures/thinking_budget_close_upstream.json',
            ).readAsStringSync(),
          )
          as Map<String, dynamic>;

  for (final entry in (fixture['templates'] as List).cast<Map>()) {
    final path = entry['template'] as String;
    test('closes the thought of $path as llama.cpp does', () {
      final result = ChatTemplateEngine.render(
        templateSource: File(path).readAsStringSync(),
        messages: _messages,
        metadata: const {'general.name': 'Generic test model'},
      );
      final budget = _planBudget(result);

      expect(_naturalEnds(budget), entry['thinking_end_tags']);
      expect(
        '${budget.forcedMessage ?? ''}${budget.endTag}',
        (entry['thinking_end_tags'] as List).first,
      );
      expect(budget.startTag, entry['thinking_start_tag']);
    });
  }
  for (final entry
      in (fixture['generation_prompt_variants'] as List).cast<Map>()) {
    test('${entry['name']} as llama.cpp does', () {
      final source = File(entry['base_template'] as String).readAsStringSync();
      final tailStart = source.lastIndexOf('{%- if add_generation_prompt -%}');
      final result = ChatTemplateEngine.render(
        templateSource: '${source.substring(0, tailStart)}${entry['tail']}',
        messages: _messages,
        metadata: const {},
      );
      expect(result.format, ChatFormat.qwen3CoderXml.index);
      final budget = _planBudget(result);

      expect(_naturalEnds(budget), entry['thinking_end_tags']);
      expect(
        '${budget.forcedMessage ?? ''}${budget.endTag}',
        (entry['thinking_end_tags'] as List).first,
      );
      expect(budget.startTag, entry['thinking_start_tag']);
    });
  }

  test('the actual plain Qwen3-Coder template retains one end', () {
    final result = ChatTemplateEngine.render(
      templateSource: File(
        'test/fixtures/llama_cpp_templates/Qwen3-Coder.jinja',
      ).readAsStringSync(),
      messages: _messages,
      metadata: const {'general.name': 'Qwen3.5'},
    );
    expect(result.format, ChatFormat.qwen3CoderXml.index);
    expect(result.thinkingForcedOpen, isFalse);
    final budget = _planBudget(result);
    expect(_naturalEnds(budget), ['</think>']);
    expect(budget.forcedMessage, '\n');
  });

  // llama.cpp 1579b025, common/parsers/qwen3-coder.cpp: the close is compact
  // when the template, rendered with thinking off, ends `<think></think>`.
  const tags = '{# <additional_tools><tool_call><function=<parameter= #}';
  const turns =
      "{% for m in messages %}<|im_start|>{{ m['role'] }}\n"
      "{{ m['content'] }}<|im_end|>\n{% endfor %}";
  test('a tool request keeps the compact close', () {
    final source = File(
      'test/fixtures/llama_cpp_templates/LFM3.jinja',
    ).readAsStringSync();
    final tool = ToolDefinition(
      name: 'special_function',
      description: 'A function',
      parameters: [ToolParam.integer('arg1', required: true)],
    );
    for (final choice in [ToolChoice.auto, ToolChoice.required]) {
      final result = ChatTemplateEngine.render(
        templateSource: source,
        messages: _messages,
        metadata: const {},
        tools: [tool],
        toolChoice: choice,
      );
      final budget = _planBudget(result);

      expect(_naturalEnds(budget), [
        '</think>',
        '<tool_call>',
      ], reason: '$choice');
      expect('${budget.forcedMessage ?? ''}${budget.endTag}', '</think>');
    }
  });

  test('request kwargs do not change the probe of the stock LFM3 template', () {
    final source = File(
      'test/fixtures/llama_cpp_templates/LFM3.jinja',
    ).readAsStringSync();
    final withKwargs = ChatTemplateEngine.render(
      templateSource: source,
      messages: _messages,
      metadata: const {},
      chatTemplateKwargs: const {
        'tools': [
          {'type': 'function', 'function': null},
        ],
      },
    );
    final budget = _planBudget(withKwargs);

    expect(_naturalEnds(budget), ['</think>', '<tool_call>']);
    expect('${budget.forcedMessage ?? ''}${budget.endTag}', '</think>');
    expect(
      withKwargs.prompt,
      '<|im_start|><|im_start|>user\nhello<|im_end|>\n'
      '<|im_start|>assistant\n<think>',
    );
  });

  test('the request clock does not change the compact-close probe', () {
    final source = File(
      'test/fixtures/llama_cpp_templates/LFM3.jinja',
    ).readAsStringSync();
    final template = source.replaceFirst(
      '{{- "<think></think>" -}}',
      r'{{- "<think></think>" if strftime_now("%Y") != "2001" else "<think>\n</think>" -}}',
      source.lastIndexOf('{%- if add_generation_prompt -%}'),
    );
    LlamaChatTemplateResult render({DateTime? now, bool thinking = true}) =>
        ChatTemplateEngine.render(
          templateSource: template,
          messages: _messages,
          metadata: const {},
          now: now,
          enableThinking: thinking,
        );

    final defaultClock = render();
    final requestClock = DateTime.utc(2001);
    final withClock = render(now: requestClock);
    final defaultBudget = _planBudget(defaultClock);
    final budget = _planBudget(withClock);

    expect(withClock.prompt, defaultClock.prompt);
    expect(
      render(now: requestClock, thinking: false).prompt,
      endsWith('<think>\n</think>'),
    );
    expect(_naturalEnds(defaultBudget), ['</think>', '<tool_call>']);
    expect(
      '${budget.forcedMessage ?? ''}${budget.endTag}',
      '${defaultBudget.forcedMessage ?? ''}${defaultBudget.endTag}',
    );
    expect(_naturalEnds(budget), _naturalEnds(defaultBudget));
  });

  group('compact close of a synthetic Qwen XML template', () {
    ThinkingBudget closeOf(String template, {bool thinking = true}) {
      final result = ChatTemplateEngine.render(
        templateSource: template,
        messages: _messages,
        metadata: const {},
        enableThinking: thinking,
      );
      expect(result.format, ChatFormat.qwen3CoderXml.index);
      return _planBudget(result);
    }

    test('a thought the template leaves empty is closed without a break', () {
      final budget = closeOf(
        '$tags$turns{% if add_generation_prompt %}<|im_start|>assistant\n'
        '<think>{% if not enable_thinking %}</think>{% endif %}{% endif %}',
      );

      expect(_naturalEnds(budget), ['</think>', '<tool_call>']);
      expect('${budget.forcedMessage ?? ''}${budget.endTag}', '</think>');
    });

    test('a thought that is not compact keeps the line break', () {
      final budget = closeOf(
        '$tags$turns{% if add_generation_prompt %}<|im_start|>assistant\n'
        '<think>\n{% if not enable_thinking %}\n</think>\n\n{% endif %}'
        '{% endif %}',
      );

      expect(_naturalEnds(budget), ['\n</think>', '</think>', '<tool_call>']);
      expect('${budget.forcedMessage ?? ''}${budget.endTag}', '\n</think>');
    });

    test('a template without a thought tag keeps the line break', () {
      final budget = closeOf(
        "$tags$turns{% if add_generation_prompt %}<|im_start|>assistant\n"
        "{{ '<' ~ 'think></think>' }}{% endif %}",
      );

      expect(budget.forcedMessage, '\n');
    });

    test('a template that never opens a thought keeps the line break', () {
      final budget = closeOf(
        '$tags$turns{% if add_generation_prompt %}<|im_start|>assistant\n'
        '{% endif %}{# <think> #}',
      );

      expect(_naturalEnds(budget), ['\n</think>', '</think>', '<tool_call>']);
    });

    test('a template that cannot render with thinking off keeps the break', () {
      final budget = closeOf(
        "$tags$turns{% if not enable_thinking %}{{ raise_exception('x') }}"
        '{% endif %}{% if add_generation_prompt %}<|im_start|>assistant\n'
        '<think>{% endif %}',
      );

      expect(_naturalEnds(budget), ['\n</think>', '</think>', '<tool_call>']);
    });

    // Each probe expression fails in the Dart template engine with an error
    // that is not an Exception, where llama.cpp's probe catches the template
    // error and keeps the line break, and never runs in the actual render.
    const probeFailures = {
      'an empty list index': '{{ messages[1:].pop() }}',
      'a list operation on a keys view':
          '{% set keys = messages[0].keys() %}{% set unused = keys.append(1) %}'
          "{{ raise_exception('probe cannot infer the close') }}",
    };
    for (final MapEntry(:key, :value) in probeFailures.entries) {
      test('$key in the probe keeps the line break', () {
        final budget = closeOf(
          '$tags$turns{% if add_generation_prompt %}<|im_start|>assistant\n'
          '<think>{% else %}$value<think></think>{% endif %}',
        );

        expect(_naturalEnds(budget), ['\n</think>', '</think>', '<tool_call>']);
      });
    }
  });
}

const _messages = [
  LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'hello'),
];

ThinkingBudget _planBudget(LlamaChatTemplateResult result) =>
    ChatCompletionRequestPlanner.build(
      backend: _PromptBackend(),
      templateResult: result,
      messages: _messages,
      params: const GenerationParams(
        thinkingBudget: ThinkingBudget(maxTokens: 4),
      ),
      toolChoice: ToolChoice.auto,
      parallelToolCalls: false,
    ).generationParams.thinkingBudget!;

List<String> _naturalEnds(ThinkingBudget budget) =>
    budget is ResolvedThinkingBudget ? budget.naturalEndTags : [budget.endTag!];

class _PromptBackend implements LlamaBackend, BackendGrammarConstraintsSupport {
  @override
  bool get supportsGrammarConstraints => true;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
