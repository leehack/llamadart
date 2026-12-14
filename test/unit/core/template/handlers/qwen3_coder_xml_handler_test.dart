import 'dart:convert';
import 'dart:io';

import 'package:llamadart/src/core/engine/chat_completion_stream_parser.dart';
import 'package:llamadart/src/core/exceptions.dart';
import 'package:llamadart/src/core/models/chat/chat_message.dart';
import 'package:llamadart/src/core/models/chat/chat_role.dart';
import 'package:llamadart/src/core/models/chat/chat_template_result.dart';
import 'package:llamadart/src/core/models/chat/content_part.dart';
import 'package:llamadart/src/core/models/inference/generation_params.dart';
import 'package:llamadart/src/core/models/inference/tool_choice.dart';
import 'package:llamadart/src/core/models/tools/tool_definition.dart';
import 'package:llamadart/src/core/models/tools/tool_param.dart';
import 'package:llamadart/src/core/template/chat_format.dart';
import 'package:llamadart/src/core/template/chat_parse_result.dart';
import 'package:llamadart/src/core/template/chat_template_engine.dart';
import 'package:llamadart/src/core/template/handlers/qwen3_coder_xml_handler.dart';
import 'package:llamadart/src/core/template/resolved_thinking_budget.dart';
import 'package:llamadart/src/core/template/template_internal_metadata.dart';
import 'package:llamadart/src/core/template/thinking_utils.dart';
import 'package:test/test.dart';

import '../../../../support/gbnf_recognizer.dart';

void main() {
  _requiredArgumentOrderTests();
  _enumGrammarTests();
  _stringOrIntegerValueTests();
  _valueEndCollisionTests();
  _deferredToolTests();
  _qwen4Tests();

  test('keeps a template-closed thought with no trailing newline', () {
    final rendered = Qwen3CoderXmlHandler().render(
      templateSource: '<|im_start|>assistant\n<think></think>',
      messages: const [],
      metadata: const {},
      enableThinking: false,
    );
    expect(rendered.prompt, '<|im_start|>assistant\n<think></think>');
    expect(rendered.thinkingForcedOpen, isFalse);
    expect(thinkingForcedClosedOf(rendered), isTrue);
    final parsed = ChatTemplateEngine.parseRendered(
      rendered,
      '<think>Literal tags</think>',
    );
    expect(parsed.content, '<think>Literal tags</think>');
    expect(parsed.reasoningContent, isNull);
  });

  test('Qwen3CoderXmlHandler parses qwen XML tool calls', () {
    final handler = Qwen3CoderXmlHandler();
    final tools = [
      ToolDefinition(
        name: 'get_weather',
        description: 'Get weather',
        parameters: [ToolParam.string('city', required: true)],
        handler: _noop,
      ),
    ];

    final rendered = handler.render(
      templateSource: '{{ messages[0]["content"] }}',
      messages: const [
        LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'hello'),
      ],
      metadata: const {},
      tools: tools,
    );
    expect(rendered.grammarLazy, isFalse);
    expect(rendered.grammarTriggers, isEmpty);
    expect(rendered.additionalStops, contains('<|im_end|>'));

    final parsed = handler.parse(
      '<tool_call>\n'
      '<function=get_weather>\n'
      '<parameter=city>\n"Seoul"\n</parameter>\n'
      '</function>\n'
      '</tool_call>',
    );
    expect(parsed.toolCalls, hasLength(1));
    expect(parsed.toolCalls.first.function?.name, equals('get_weather'));
    expect(
      jsonDecode(parsed.toolCalls.first.function!.arguments!),
      containsPair('city', 'Seoul'),
    );

    final noTool = handler.parse('plain', parseToolCalls: false);
    expect(noTool.content, equals('plain'));
  });

  // llama.cpp (`cd959bae9`) holds back the start of a `<tool_call>` a
  // partial reply may still complete, and keeps it once the reply ends.
  test('a partial reply holds back the start of a tool-call scope', () {
    final handler = Qwen3CoderXmlHandler();
    final tools = [
      ToolDefinition(
        name: 'get_weather',
        description: 'Get weather',
        parameters: [ToolParam.string('city', required: true)],
        handler: _noop,
      ),
    ];
    for (final (output, partial) in [
      ('See <tool_', 'See'),
      ('Use 3 <', 'Use 3'),
      ('See <tool_call', 'See'),
      ('See <tool', 'See'),
      ('a < b', 'a < b'),
    ]) {
      expect(
        handler.parseWithTools(output, tools: tools, isPartial: true).content,
        partial,
        reason: output,
      );
      expect(handler.parseWithTools(output, tools: tools).content, output);
    }
  });

  test('Qwen3CoderXmlHandler drops a malformed XML tool scope', () {
    final handler = Qwen3CoderXmlHandler();
    const input =
        'Checking.\n<tool_call>\n<function=get_weather>\n<parameter=city>\n"Seoul"\n</tool_call>';

    final parsed = handler.parse(input);

    expect(parsed.toolCalls, isEmpty);
    expect(parsed.content, 'Checking.');
  });

  // llama.cpp (`cd959bae9`) parses Nemotron-3-Nano with its Qwen3-Coder
  // parser.
  test('Qwen3CoderXmlHandler parses Nemotron v3 as Qwen3-Coder XML', () {
    final handler = Qwen3CoderXmlHandler();
    final tools = [
      ToolDefinition(
        name: 'python',
        description: 'Run Python',
        parameters: [ToolParam.string('code', required: true)],
        handler: _noop,
      ),
    ];

    final rendered = handler.render(
      templateSource:
          '{% set truncate_history_thinking = true %}'
          '<tool_call><function><function=python><parameters><parameter=code>'
          '<think>',
      messages: const [
        LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'hello'),
      ],
      metadata: const {},
      tools: tools,
      enableThinking: true,
    );

    expect(rendered.format, equals(ChatFormat.qwen3CoderXml.index));
    expect(rendered.thinkingForcedOpen, isTrue);
    expect(rendered.parser, isNull);
    expect(rendered.grammarLazy, isFalse);
    expect(rendered.grammarTriggers, isEmpty);
    expect(rendered.preservedTokens, contains('<think>'));
    expect(rendered.preservedTokens, contains('</think>'));

    ChatParseResult parse(String output) =>
        ChatTemplateEngine.parseRendered(rendered, output, tools: tools);
    const code =
        'def hello():\n'
        '    print("Hello, world!")\n'
        '\n'
        'hello()';
    final parsed = parse(
      'I am thinking\n'
      '</think>\n'
      '<tool_call>\n'
      '<function=python>\n'
      '<parameter=code>\n'
      '$code\n'
      '</parameter>\n'
      '</function>\n'
      '</tool_call>',
    );
    expect(parsed.reasoningContent, equals('I am thinking'));
    expect(parsed.toolCalls, hasLength(1));
    expect(parsed.toolCalls.first.function?.name, equals('python'));
    expect(
      jsonDecode(parsed.toolCalls.first.function!.arguments!),
      equals({'code': code}),
    );

    // llama.cpp returns a call without `</parameter>` with unterminated JSON
    // arguments.
    expect(
      parse(
        'plan\n</think>\n<tool_call>\n<function=python>\n<parameter=code>\n'
        'print("hi")\n</function>\n</tool_call>',
      ).toolCalls,
      isEmpty,
    );
  });

  test('Qwen3/Nemotron preserved tokens are retained without tools', () {
    final handler = Qwen3CoderXmlHandler();

    final qwen = handler.render(
      templateSource:
          '<tool_call><function><function=x><parameters><parameter=x>',
      messages: const [
        LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'hello'),
      ],
      metadata: const {},
      tools: null,
    );
    expect(qwen.preservedTokens, contains('<tool_call>'));
    expect(qwen.preservedTokens, contains('<function='));

    final nemotron = handler.render(
      templateSource:
          '{% set truncate_history_thinking = true %}'
          '<tool_call><function><function=x><parameters><parameter=x><think>',
      messages: const [
        LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'hello'),
      ],
      metadata: const {},
      tools: null,
    );
    expect(nemotron.preservedTokens, contains('<think>'));
    expect(nemotron.preservedTokens, contains('</think>'));
    expect(nemotron.format, equals(ChatFormat.qwen3CoderXml.index));
    expect(nemotron.parser, isNull);
  });

  test('Qwen3.6 renders its thinking control without Nemotron parsing', () {
    const template = '''
{%- if add_generation_prompt %}
{{- '<|im_start|>assistant\\n' }}
{%- if enable_thinking is defined and enable_thinking is false %}
{{- '<think>\\n\\n</think>\\n\\n' }}
{%- else %}
{{- '<think>\\n' }}
{%- endif %}
{%- endif %}
''';
    final handler = Qwen3CoderXmlHandler();
    const messages = <LlamaChatMessage>[
      LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'hello'),
    ];

    final thinking = handler.render(
      templateSource: template,
      messages: messages,
      metadata: const {},
      enableThinking: true,
    );

    expect(thinking.format, equals(ChatFormat.qwen3CoderXml.index));
    expect(thinking.parser, isNull);
    expect(thinking.thinkingForcedOpen, isTrue);
    expect(thinking.preservedTokens, contains('</think>'));

    final parsed = ChatTemplateEngine.parse(
      thinking.format,
      'unfinished reasoning',
      thinkingForcedOpen: thinking.thinkingForcedOpen,
    );
    expect(parsed.reasoningContent, equals('unfinished reasoning'));
    expect(parsed.content, isEmpty);

    final nonThinking = handler.render(
      templateSource: template,
      messages: messages,
      metadata: const {},
      enableThinking: false,
    );
    expect(nonThinking.format, equals(ChatFormat.qwen3CoderXml.index));
    expect(nonThinking.parser, isNull);
    expect(nonThinking.thinkingForcedOpen, isFalse);
    expect(nonThinking.prompt, contains('<think>\n\n</think>'));
  });

  test('grammar root repeats tool-call scopes only with parallel tool '
      'calls', () {
    final handler = Qwen3CoderXmlHandler();
    final tools = [
      ToolDefinition(
        name: 'search',
        description: 'Search docs',
        parameters: [ToolParam.string('query', required: true)],
        handler: _noop,
      ),
    ];
    const qwenTemplate = '{{ messages[0]["content"] }}';
    const nemotronTemplate =
        '{% set truncate_history_thinking = true %}'
        '<tool_call><function><parameters><think>';
    String rootOf(String grammar) {
      return grammar
          .split('\n')
          .singleWhere((line) => line.startsWith('root ::='));
    }

    String rootFor(String templateSource, Map<String, String> metadata) {
      final rendered = handler.render(
        templateSource: templateSource,
        messages: const [
          LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'hello'),
        ],
        metadata: metadata,
        tools: tools,
      );
      return rootOf(rendered.grammar!);
    }

    const single = 'root ::= text-before-calls (tool-call)?';
    const repeated = 'root ::= text-before-calls (tool-call tool-call*)?';
    const parallelOff = {internalParallelToolCallsMetadataKey: 'false'};
    const parallelOn = {internalParallelToolCallsMetadataKey: 'true'};
    expect(rootFor(nemotronTemplate, const {}), equals(single));
    expect(rootFor(nemotronTemplate, parallelOff), equals(single));
    expect(rootFor(nemotronTemplate, parallelOn), equals(repeated));
    expect(rootFor(qwenTemplate, const {}), equals(single));
    expect(rootFor(qwenTemplate, parallelOff), equals(single));
    expect(rootFor(qwenTemplate, parallelOn), equals(repeated));
    expect(
      rootOf(handler.buildGrammar(tools)!),
      equals('root ::= tool-call tool-call*'),
    );
  });
}

void _qwen4Tests() {
  group(
    'Qwen4 template',
    onPlatform: {'browser': Skip('Reads a fixture file')},
    () {
      late String template;
      const user = LlamaChatMessage.fromText(
        role: LlamaChatRole.user,
        text: 'Weather in Paris?',
      );
      final tools = [
        ToolDefinition(
          name: 'get_weather',
          description: 'Get the weather',
          parameters: [ToolParam.string('city', required: true)],
        ),
      ];

      setUpAll(() {
        template = File(
          'test/fixtures/llama_cpp_templates/Qwen4-35B-A3B.jinja',
        ).readAsStringSync();
      });

      LlamaChatTemplateResult render({
        List<LlamaChatMessage> messages = const [user],
        List<ToolDefinition>? tools,
        ToolChoice choice = ToolChoice.auto,
        bool thinking = true,
        String? effort,
        bool parallel = false,
      }) => ChatTemplateEngine.render(
        templateSource: template,
        messages: messages,
        metadata: const {},
        tools: tools,
        toolChoice: choice,
        enableThinking: thinking,
        chatTemplateKwargs: {'reasoning_effort': ?effort},
        parallelToolCalls: parallel,
      );

      String call(String city) =>
          '<tool_call>\n<function=get_weather>\n'
          '<parameter=city>\n$city\n</parameter>\n</function>\n</tool_call>';

      for (final (thinking, effort, renderedEffort) in [
        (true, null, 'high'),
        (true, 'low', 'low'),
        (true, 'high', 'high'),
        (true, 'xhigh', 'xhigh'),
        (false, null, 'off'),
        (false, 'off', 'off'),
      ]) {
        test('renders thinking=$thinking with reasoning_effort=$effort', () {
          final result = render(thinking: thinking, effort: effort);
          expect(result.format, ChatFormat.qwen3CoderXml.index);
          expect(
            result.prompt,
            '<|im_start|>system\nReasoning effort is set to $renderedEffort.'
            '<|im_end|>\n<|im_start|>user\nWeather in Paris?<|im_end|>\n'
            '<|im_start|>assistant\n<think>${thinking ? '' : '</think>'}',
          );
          expect(result.thinkingForcedOpen, thinking);
          expect(thinkingForcedClosedOf(result), !thinking);
        });
      }

      test('rejects an effort that conflicts with enableThinking', () {
        for (final (thinking, effort) in [(true, 'off'), (false, 'low')]) {
          expect(
            () => render(thinking: thinking, effort: effort),
            throwsA(
              isA<LlamaException>().having(
                (error) => error.message,
                'message',
                contains(
                  'Conflicting thinking settings: '
                  'enable_thinking=$thinking with reasoning_effort=$effort.',
                ),
              ),
            ),
          );
        }
      });

      test('keeps tool definitions for auto, required, and none', () {
        final auto = render(tools: tools);
        expect(auto.prompt, contains('<tools>\n'));
        expect(auto.prompt, contains('"name": "get_weather"'));
        expect(
          auto.prompt,
          contains(
            '<tool_call>\n<function={function-name}>\n'
            '<parameter={parameter-name}>',
          ),
        );
        expect(
          render(tools: tools, choice: ToolChoice.required).prompt,
          auto.prompt,
        );
        final none = render(tools: tools, choice: ToolChoice.none);
        expect(none.prompt, auto.prompt);
        expect(none.grammar, isNull);
        expect(none.grammarTriggers, isEmpty);
      });

      test('writes prior XML calls and tool results in their own turns', () {
        final result = render(
          messages: const [
            user,
            LlamaChatMessage.withContent(
              role: LlamaChatRole.assistant,
              content: [
                LlamaThinkingContent('Check the weather'),
                LlamaToolCallContent(
                  name: 'get_weather',
                  arguments: {'city': 'Paris'},
                  rawJson: '{"city":"Paris"}',
                  id: 'call_0',
                ),
              ],
            ),
            LlamaChatMessage.withContent(
              role: LlamaChatRole.tool,
              content: [
                LlamaToolResultContent(
                  name: 'get_weather',
                  result: 'Sunny',
                  id: 'call_0',
                ),
              ],
            ),
          ],
        );
        expect(
          result.prompt,
          '<|im_start|>system\nReasoning effort is set to high.<|im_end|>\n'
          '<|im_start|>user\nWeather in Paris?<|im_end|>\n'
          '<|im_start|>assistant\n<think>Check the weather</think>'
          '${call('Paris')}<|im_end|>\n'
          '<|im_start|>tool\nSunny\n<|im_end|>\n'
          '<|im_start|>assistant\n<think>',
        );
      });

      test('renders an image marker in user-turn order', () {
        final result = render(
          messages: const [
            LlamaChatMessage.withContent(
              role: LlamaChatRole.user,
              content: [
                LlamaTextContent('Describe '),
                LlamaImageContent(path: 'fixture.png'),
                LlamaTextContent(' please.'),
              ],
            ),
          ],
        );
        expect(
          result.prompt,
          '<|im_start|>system\nReasoning effort is set to high.<|im_end|>\n'
          '<|im_start|>user\nDescribe <__media__> please.<|im_end|>\n'
          '<|im_start|>assistant\n<think>',
        );
      });

      test('resolves the compact thought budget even with request effort', () {
        final result = render(effort: 'xhigh', tools: tools);
        expect(compactThoughtOf(result), isTrue);
        final budget =
            resolveTemplateThinkingBudget(
                  result.format,
                  const ThinkingBudget(maxTokens: 2),
                  rendersPrompt: true,
                  compactThought: compactThoughtOf(result),
                )
                as ResolvedThinkingBudget;
        expect(budget.endTag, '</think>');
        expect(budget.forcedMessage, isNull);
        expect(budget.naturalEndTags, ['</think>', '<tool_call>']);
      });

      for (final choice in [ToolChoice.auto, ToolChoice.required]) {
        test('${choice.name} uses an eager XML grammar', () {
          final result = render(tools: tools, choice: choice, parallel: true);
          expect(result.grammarLazy, isFalse);
          expect(result.grammarTriggers, isEmpty);
          final grammar = GbnfRecognizer(result.grammar!);
          final paris = call('Paris');
          for (final output in [
            'Plan.</think>$paris',
            'Plan.</think>Checking.\n$paris${call('Rome')}',
          ]) {
            expect(grammar.accepts(output), isTrue, reason: output);
          }
          expect(
            grammar.accepts('Plan.</think>Sunny.'),
            choice == ToolChoice.auto,
          );
          for (final output in [
            'Plan.</think>${paris.replaceFirst('get_weather', 'unknown')}',
            'Plan.</think>${paris.replaceFirst('<parameter=city>', '<parameter=unknown>')}',
            'Plan.</think><tool_call>{"name":"get_weather",'
                '"arguments":{"city":"Paris"}}</tool_call>',
          ]) {
            expect(grammar.accepts(output), isFalse, reason: output);
          }
        });
      }

      for (final (name, output, thinking, thought, content, cities) in [
        (
          'thought and text',
          'Plan.</think>Sunny.',
          true,
          'Plan.',
          'Sunny.',
          <String>[],
        ),
        (
          'thought, text and call',
          'Plan.</think>Checking.\n${call('Paris')}',
          true,
          'Plan.',
          'Checking.',
          ['Paris'],
        ),
        (
          'adjacent calls',
          'Plan.</think>${call('Paris')}${call('Rome')}',
          true,
          'Plan.',
          '',
          ['Paris', 'Rome'],
        ),
        (
          'thinking off',
          '<think>Literal</think>Checking.\n${call('Paris')}',
          false,
          null,
          '<think>Literal</think>Checking.',
          ['Paris'],
        ),
        (
          'tool call closes an open thought',
          'Plan.${call('Paris')}',
          true,
          'Plan.',
          '',
          ['Paris'],
        ),
      ]) {
        test('parses and streams $name', () async {
          final result = render(
            thinking: thinking,
            tools: tools,
            parallel: true,
          );
          final parsed = ChatTemplateEngine.parseRendered(
            result,
            output,
            tools: tools,
          );
          expect(parsed.reasoningContent, thought);
          expect(parsed.content, content);
          expect(parsed.toolCalls.map((call) => call.function?.name), [
            for (final _ in cities) 'get_weather',
          ]);
          expect(
            parsed.toolCalls.map(
              (call) => jsonDecode(call.function!.arguments!),
            ),
            [
              for (final city in cities) {'city': city},
            ],
          );

          for (final tokenSize in [output.length, 3]) {
            final stream = ChatCompletionStreamParser.parse(
              tokenStream: Stream.fromIterable([
                for (var start = 0; start < output.length; start += tokenSize)
                  output.substring(
                    start,
                    (start + tokenSize).clamp(0, output.length),
                  ),
              ]),
              templateResult: result,
              parseToolCallsEnabled: true,
              enableThinking: thinking,
              modelName: 'qwen4',
              completionId: 'qwen4-stream',
              tools: tools,
            );
            final choices = (await stream.toList()).map(
              (chunk) => chunk.choices.single,
            );
            expect(
              choices.map((choice) => choice.delta.thinking ?? '').join(),
              thought ?? '',
            );
            expect(
              choices.map((choice) => choice.delta.content ?? '').join(),
              content,
            );
            expect(
              choices.last.finishReason,
              cities.isEmpty ? 'stop' : 'tool_calls',
            );
            final calls = choices.last.delta.toolCalls ?? [];
            expect(
              calls.map((call) => call.function?.name),
              parsed.toolCalls.map((call) => call.function?.name),
            );
            expect(calls.map((call) => jsonDecode(call.function!.arguments!)), [
              for (final city in cities) {'city': city},
            ]);
          }
        });
      }
    },
  );
}

// llama.cpp (`cd959bae9`) reads a value that may be a string as JSON only
// when it is a JSON value of another type the schema allows.
void _stringOrIntegerValueTests() {
  test('a string-or-integer value is JSON only as an integer', () {
    final tools = [
      ToolDefinition.fromJsonSchema(
        name: 'f',
        description: 'f',
        schema: {
          'type': 'object',
          'properties': {
            'v': {
              'type': ['string', 'integer'],
            },
          },
          'required': ['v'],
        },
      ),
    ];
    for (final (raw, value) in [
      ('"Paris"', '"Paris"'),
      ('3', 3),
      ('Paris', 'Paris'),
      ('[1]', '[1]'),
      ('true', 'true'),
      ('null', 'null'),
      (' 3', ' 3'),
    ]) {
      final parsed = Qwen3CoderXmlHandler().parseWithTools(
        '<tool_call>\n<function=f>\n<parameter=v>\n$raw\n</parameter>\n'
        '</function>\n</tool_call>',
        tools: tools,
      );
      expect(jsonDecode(parsed.toolCalls.single.function!.arguments!), {
        'v': value,
      }, reason: raw);
    }
  });
}

// llama.cpp (`cd959bae9`) takes up to six required arguments in any order,
// and more only in declaration order, in its parser and its grammar. A
// repeated required argument drops the call.
void _requiredArgumentOrderTests() {
  ToolDefinition requiredStrings(String name, int count) => ToolDefinition(
    name: name,
    description: name,
    parameters: [
      for (var i = 0; i < count; i++) ToolParam.string('p$i', required: true),
    ],
    handler: _noop,
  );
  String call(String name, List<int> order) =>
      '<tool_call>\n<function=$name>\n'
      '${order.map((i) => '<parameter=p$i>\nv$i\n</parameter>\n').join()}'
      '</function>\n</tool_call>';
  final tools = [requiredStrings('two', 2), requiredStrings('seven', 7)];

  test('required arguments come in any order up to six of them', () {
    final rendered = Qwen3CoderXmlHandler().render(
      templateSource: '{{ messages[0]["content"] }}',
      messages: const [
        LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'hello'),
      ],
      metadata: const {},
      tools: tools,
    );
    final grammar = GbnfRecognizer(rendered.grammar!);
    for (final (output, valid) in [
      (call('two', [1, 0]), true),
      (call('two', [0, 1]), true),
      (call('two', [0, 0, 1]), false),
      (call('two', [0, 1, 0]), false),
      (call('two', [1, 0, 0]), false),
      (call('seven', [0, 1, 2, 3, 4, 5, 6]), true),
      (call('seven', [1, 0, 2, 3, 4, 5, 6]), false),
      (call('seven', [6, 5, 4, 3, 2, 1, 0]), false),
    ]) {
      final parsed = ChatTemplateEngine.parseRendered(
        rendered,
        output,
        tools: tools,
      );
      expect(parsed.toolCalls, hasLength(valid ? 1 : 0), reason: output);
      expect(grammar.accepts(output), valid, reason: output);
    }
  });
}

// llama.cpp (`cd959bae9`) takes a string-typed value, enum or not, as any text
// in its grammar; an enum is enforced here (#3168).
void _enumGrammarTests() {
  test('grammar takes only the values of a string enum', () {
    final tools = [
      ToolDefinition(
        name: 'set_unit',
        description: 'set_unit',
        parameters: [
          ToolParam.enumType(
            'unit',
            values: const ['celsius', 'fahrenheit'],
            required: true,
          ),
        ],
        handler: _noop,
      ),
    ];
    final rendered = Qwen3CoderXmlHandler().render(
      templateSource: '{{ messages[0]["content"] }}',
      messages: const [
        LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'hello'),
      ],
      metadata: const {},
      tools: tools,
    );
    final grammar = GbnfRecognizer(rendered.grammar!);
    String call(String value) =>
        '<tool_call>\n<function=set_unit>\n'
        '<parameter=unit>\n$value\n</parameter>\n</function>\n</tool_call>';
    expect(grammar.accepts(call('celsius')), isTrue);
    expect(grammar.accepts(call('kelvin')), isFalse);
  });
}

void _valueEndCollisionTests() {
  test(
    'grammar accepts a call whose nested property is named at-value-end',
    () {
      final tools = [
        ToolDefinition.fromJsonSchema(
          name: 'configure',
          description: 'configure',
          schema: {
            'type': 'object',
            'properties': {
              'plain': {
                'type': 'object',
                'properties': {
                  'at-value-end': {
                    'type': 'object',
                    'properties': {
                      'n': {'type': 'integer'},
                    },
                    'required': ['n'],
                  },
                },
                'required': ['at-value-end'],
              },
              'opts': {
                'anyOf': [
                  {'type': 'integer'},
                  {
                    'type': 'object',
                    'properties': {
                      'at-value-end': {
                        'type': 'object',
                        'properties': {
                          'n': {'type': 'integer'},
                        },
                        'required': ['n'],
                      },
                    },
                    'required': ['at-value-end'],
                  },
                ],
              },
            },
            'required': ['plain', 'opts'],
          },
          handler: _noop,
        ),
      ];
      final rendered = Qwen3CoderXmlHandler().render(
        templateSource: '{{ messages[0]["content"] }}',
        messages: const [
          LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'hello'),
        ],
        metadata: const {},
        tools: tools,
      );
      const output =
          '<tool_call>\n<function=configure>\n'
          '<parameter=plain>\n{"at-value-end": {"n": 1}}\n</parameter>\n'
          '<parameter=opts>\n{"at-value-end": {"n": 1}}\n</parameter>\n'
          '</function>\n</tool_call>';
      expect(GbnfRecognizer(rendered.grammar!).accepts(output), isTrue);
    },
  );
}

Future<Object?> _noop(_) async {
  return 'ok';
}

/// A Qwen XML template with LFM3's deferred-tool rendering, small enough to
/// run on every platform; the LFM3 file itself is tested against llama.cpp
/// in test/integration/core/engine/lfm3_deferred_tools_upstream_test.dart.
const _deferringTemplate = r"""
{#- <tool_call> <function=name> <parameter=name> -#}
{%- macro definition(fn) -%}
  {{- {"name": fn.name, "description": fn.description, "parameters": fn.parameters} | tojson -}}
{%- endmacro -%}
{%- set ns = namespace(listed=[]) -%}
{%- for tool in tools or [] -%}
  {%- if not tool.function.defer_loading -%}
    {%- set ns.listed = ns.listed + [definition(tool.function)] -%}
  {%- endif -%}
{%- endfor -%}
{%- if ns.listed -%}<|im_start|>system<tools>{{ ns.listed | join(',') }}</tools><|im_end|>{%- endif -%}
{%- for message in messages -%}
  <|im_start|>{{ message.role }}
  {%- if message.role == 'tool' -%}
    <tool_response>
    {%- if message.content is string -%}{{ message.content }}
    {%- else -%}
      {%- for item in message.content -%}
        {%- if item.type == 'tool_reference' -%}
          <additional_tools>
          {%- for tool in tools or [] -%}
            {%- if tool.function.name == item.name -%}{{ definition(tool.function) }}{%- endif -%}
          {%- endfor -%}
          </additional_tools>
        {%- else -%}{{ item.text }}
        {%- endif -%}
      {%- endfor -%}
    {%- endif -%}
    </tool_response>
  {%- elif message.tool_calls -%}
    {%- for call in message.tool_calls -%}
      <tool_call><function={{ call.function.name }}></function></tool_call>
    {%- endfor -%}
  {%- else -%}:{{ message.content }}
  {%- endif -%}
  <|im_end|>
{%- endfor -%}
{%- if add_generation_prompt -%}<|im_start|>assistant
{% endif -%}
""";

void _deferredToolTests() {
  group('deferred tools', () {
    const search = ToolDefinition(
      name: 'tool_search',
      description: 'Search',
      parameters: [],
    );
    const buy = ToolDefinition(
      name: 'buy',
      description: 'Buy',
      parameters: [],
      deferLoading: true,
    );
    const user = LlamaChatMessage.fromText(
      role: LlamaChatRole.user,
      text: 'Buy',
    );
    const referencing = [
      user,
      LlamaChatMessage.withContent(
        role: LlamaChatRole.assistant,
        content: [
          LlamaToolCallContent(
            id: 'c0',
            name: 'tool_search',
            arguments: {},
            rawJson: '{}',
          ),
        ],
      ),
      LlamaChatMessage.withContent(
        role: LlamaChatRole.tool,
        content: [
          LlamaToolResultContent(
            id: 'c0',
            name: 'tool_search',
            result: 'Found',
            toolReferences: ['buy'],
          ),
        ],
      ),
    ];

    test('the probe admits a template that renders references', () {
      final handler = Qwen3CoderXmlHandler();
      expect(handler.rendersDeferredTools(_deferringTemplate, const {}), true);
      expect(
        handler.rendersDeferredTools('{{ raise_exception("no") }}', const {}),
        isFalse,
      );
      expect(handler.rendersDeferredTools('{% if %}', const {}), isFalse);
    });

    const match = 'tool.function.name == item.name';
    const reveal = '{{ definition(tool.function) }}';
    const reference = "item.type == 'tool_reference' -%}";
    const listed = 'not tool.function.defer_loading';
    const others =
        '{%- for other in tools -%}{%- if other.function.defer_loading and '
        'other.function.name != item.name -%}';
    for (final (fault, from, to) in [
      ('lists deferred tools with the others', listed, 'true'),
      ('lists no tool', listed, 'false'),
      (
        'lists deferred tools until a tool turn',
        listed,
        '$listed or messages | length == 1',
      ),
      (
        'lists the listed tool only before a tool turn',
        listed,
        '$listed and messages | length == 1',
      ),
      (
        'lists a tool once a result references one',
        listed,
        '$listed or messages | length > 1',
      ),
      ('does not read references', "item.type == 'tool_reference'", 'false'),
      ('also writes the part type', reference, '$reference{{ item.type }}'),
      (
        'writes defer_loading',
        '{{- {"name": fn.name,',
        '{{- {"defer_loading": true, "name": fn.name,',
      ),
      ('reveals every deferred tool', match, 'tool.function.defer_loading'),
      (
        'reveals the last deferred tool',
        '$match -%}',
        'tool.function.defer_loading and loop.last -%}',
      ),
      (
        'also reveals the tool at a fixed position',
        match,
        '$match or loop.index0 == 3',
      ),
      (
        'reveals only the description',
        reveal,
        '{{ tool.function.description }}',
      ),
      ('reveals only the name', reveal, '{{ tool.function.name }}'),
      (
        'reveals no parameters',
        reveal,
        '{{ {"name": tool.function.name, "description": tool.function.description} | tojson }}',
      ),
      ('reveals a tool twice', reveal, '$reveal$reveal'),
      (
        'also names the unreferenced tools',
        '$reveal{%- endif -%}',
        '$reveal{%- endif -%}$others{{ other.function.name }}{%- endif -%}{%- endfor -%}',
      ),
      (
        'also writes the unreferenced schemas',
        '$reveal{%- endif -%}',
        '$reveal{%- endif -%}$others{{ other.function.parameters | tojson }}{%- endif -%}{%- endfor -%}',
      ),
      (
        'reveals only the first of adjacent references',
        reference,
        "item.type == 'tool_reference' and (loop.first or loop.previtem.type != 'tool_reference') -%}",
      ),
      (
        'reveals only the last of adjacent references',
        reference,
        "item.type == 'tool_reference' and (loop.last or loop.nextitem.type != 'tool_reference') -%}",
      ),
      (
        'reveals only without result text',
        reference,
        "item.type == 'tool_reference' and loop.first -%}",
      ),
      (
        'reveals only in the last message',
        "message.role == 'tool' -%}",
        "message.role == 'tool' and loop.last -%}",
      ),
      (
        'writes references before the result text',
        'for item in message.content -%}',
        'for item in message.content | reverse -%}',
      ),
      (
        'reveals tools after the tool turn closes',
        '<additional_tools>',
        '</tool_response><|im_end|><|im_start|>assistant<additional_tools>',
      ),
      (
        'reveals tools after closing the tool turn',
        '<additional_tools>',
        '<|im_end|><additional_tools>',
      ),
      (
        'reveals tools in another turn',
        '<additional_tools>',
        '<|im_start|>assistant<additional_tools>',
      ),
      (
        'reveals tools after closing a tool turn with result text',
        '<additional_tools>',
        '{%- if not loop.first -%}<|im_end|>{%- endif -%}<additional_tools>',
      ),
      (
        'reveals tools after closing a tool turn without result text',
        '<additional_tools>',
        '{%- if loop.first -%}<|im_end|>{%- endif -%}<additional_tools>',
      ),
      (
        'lists only the description of a listed tool',
        'ns.listed + [definition(tool.function)]',
        'ns.listed + [tool.function.description]',
      ),
      (
        'lists a listed tool without its name',
        'ns.listed + [definition(tool.function)]',
        'ns.listed + [{"description": tool.function.description, '
            '"parameters": tool.function.parameters} | tojson]',
      ),
      (
        'lists a listed tool without its parameters',
        'ns.listed + [definition(tool.function)]',
        'ns.listed + [{"name": tool.function.name, '
            '"description": tool.function.description} | tojson]',
      ),
    ]) {
      test('the probe refuses a template that $fault', () {
        expect(_deferringTemplate, contains(from));
        expect(
          Qwen3CoderXmlHandler().rendersDeferredTools(
            _deferringTemplate.replaceFirst(from, to),
            const {},
          ),
          isFalse,
        );
      });
    }

    test('a deferred tool is callable but left out of the prompt', () {
      final rendered = ChatTemplateEngine.render(
        templateSource: _deferringTemplate,
        messages: const [user],
        metadata: const {},
        tools: const [search, buy],
        enableThinking: false,
      );
      expect(rendered.format, ChatFormat.qwen3CoderXml.index);
      expect(
        rendered.prompt,
        startsWith(
          '<|im_start|>system<tools>{"name": "tool_search", '
          '"description": "Search", "parameters": {"type": "object", '
          '"properties": {}}}</tools><|im_end|><|im_start|>user:',
        ),
      );
      expect(rendered.prompt, isNot(contains('"buy"')));
      expect(
        GbnfRecognizer(
          rendered.grammar!,
        ).accepts('<tool_call>\n<function=buy>\n</function>\n</tool_call>'),
        isTrue,
      );
    });

    for (final choice in ToolChoice.values) {
      test('a reference renders after the result under ${choice.name}', () {
        final rendered = ChatTemplateEngine.render(
          templateSource: _deferringTemplate,
          messages: referencing,
          metadata: const {},
          tools: const [search, buy],
          toolChoice: choice,
          enableThinking: false,
        );
        expect(
          rendered.prompt,
          contains(
            '<tool_response>Found<additional_tools>{"name": "buy", '
            '"description": "Buy", "parameters": {"type": "object", '
            '"properties": {}}}</additional_tools></tool_response>',
          ),
        );
        expect(rendered.grammar == null, choice == ToolChoice.none);
      });
    }

    test('a template without the probe refuses both', () {
      final unsupported = _deferringTemplate.replaceFirst(
        "item.type == 'tool_reference'",
        'false',
      );
      for (final (tools, messages) in [
        (const [search, buy], const [user]),
        (const [search], referencing),
      ]) {
        expect(
          () => ChatTemplateEngine.render(
            templateSource: unsupported,
            messages: messages,
            metadata: const {},
            tools: tools,
            enableThinking: false,
          ),
          throwsA(isA<LlamaUnsupportedException>()),
        );
      }
    });
  });
}
