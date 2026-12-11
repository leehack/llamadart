@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:llamadart/llamadart.dart';
import 'package:test/test.dart';

const _start = '<|start|>assistant';
const _call =
    '<atem:function_calls>\n<atem:invoke name="special_function">\n'
    '<atem:parameter name="arg1">1</atem:parameter>\n</atem:invoke>\n'
    '</atem:function_calls>';
const _preserved = [
  '<|start|>',
  '<|message|>',
  '<|eom|>',
  '<|eot|>',
  '<atem:function_calls>',
  '<atem:invoke',
  '<atem:parameter',
  '</atem:parameter>',
  '</atem:invoke>',
  '</atem:function_calls>',
];
const _messages = [
  LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'Hello'),
];
final _tool = ToolDefinition(
  name: 'special_function',
  description: 'Handle an integer.',
  parameters: [ToolParam.integer('arg1', required: true)],
);

void main() {
  final fixture = File(
    'test/fixtures/llama_cpp_templates/muse-spark.jinja',
  ).readAsStringSync();

  LlamaChatTemplateResult render({
    List<LlamaChatMessage> messages = _messages,
    List<ToolDefinition>? tools,
    bool enableThinking = true,
    Map<String, dynamic>? kwargs,
    Map<String, dynamic>? responseFormat,
    bool parallel = false,
  }) => ChatTemplateEngine.render(
    templateSource: fixture,
    messages: messages,
    metadata: const {},
    tools: tools,
    enableThinking: enableThinking,
    chatTemplateKwargs: kwargs,
    responseFormat: responseFormat,
    parallelToolCalls: parallel,
  );

  test('detects Spark before Glimmer and requires both Spark markers', () {
    const spark = 'to=commentary<|eom|>';
    const glimmer = '<atem:function_calls><|eom|>';
    for (final source in [fixture, spark, '$spark$glimmer', '$glimmer$spark']) {
      expect(ChatTemplateEngine.detectFormat(source).name, 'museSpark');
    }
    expect(ChatTemplateEngine.detectFormat(glimmer), ChatFormat.museGlimmer);
    expect(
      ChatTemplateEngine.detectFormat('to=commentary'),
      ChatFormat.contentOnly,
    );
    expect(ChatTemplateEngine.detectFormat('<|eom|>'), ChatFormat.contentOnly);
  });

  test('preserves the protocol on all requests and keeps EOG out of stops', () {
    final auto = render(tools: [_tool]);
    expect(auto.grammarLazy, isTrue);
    expect(auto.grammarTriggers.single.type, 0);
    expect(auto.grammarTriggers.single.value, '<atem:function_calls>');

    for (final result in [
      render(),
      auto,
      render(responseFormat: {'type': 'json_object'}),
    ]) {
      expect(result.prompt, endsWith(_start));
      expect(result.thinkingForcedOpen, isFalse);
      expect(result.preservedTokens, _preserved);
      expect(result.additionalStops, isEmpty);
    }
  });

  test(
    'defaults disable_reasoning from enableThinking and lets kwargs win',
    () {
      expect(render().prompt, contains('# Valid recipients: "self"'));
      expect(
        render(enableThinking: false).prompt,
        contains('# Valid recipients: "commentary"'),
      );
      expect(
        render(
          enableThinking: false,
          kwargs: {'disable_reasoning': false},
        ).prompt,
        contains('# Valid recipients: "self"'),
      );
    },
  );

  test('renders reasoning, commentary, an invoke, and its tool result', () {
    final result = render(
      tools: [_tool],
      messages: [
        ..._messages,
        const LlamaChatMessage.withContent(
          role: LlamaChatRole.assistant,
          content: [
            LlamaThinkingContent('Choose a tool.'),
            LlamaTextContent('Checking.'),
            LlamaToolCallContent(
              id: 'call_0',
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
              id: 'call_0',
              name: 'special_function',
              result: 'Returned value',
            ),
          ],
        ),
      ],
    );
    expect(
      result.prompt,
      contains('$_start to=self<|message|>Choose a tool.<|eom|>'),
    );
    expect(
      result.prompt,
      contains('$_start to=commentary<|message|>Checking.<|eom|>'),
    );
    expect(
      result.prompt,
      contains('$_start to=special_function<|message|>$_call'),
    );
    expect(
      result.prompt,
      contains(
        '<|start|>tool special_function<|message|>'
        '<tool_output name="special_function">\nReturned value\n</tool_output>',
      ),
    );
  });

  test('reports reserved recipients as unsupported tool names', () {
    for (final name in [
      'self',
      'commentary',
      'user',
      ' leading',
      'bad<route',
    ]) {
      expect(
        () => render(
          tools: [ToolDefinition(name: name, description: '', parameters: [])],
        ),
        throwsA(
          isA<LlamaUnsupportedException>().having(
            (e) => e.toString(),
            'message',
            contains('Muse Spark'),
          ),
        ),
      );
    }
  });

  test('concatenates commentary and final content and extracts self reasoning', () {
    final template = render();
    const answer = "Hello, world!\nWhat's up?";
    for (final (output, content, reasoning) in [
      (' to=user<|message|>$answer<|eot|>', answer, null),
      ('<|message|>Hi', 'Hi', null),
      (
        ' to=commentary<|message|>$answer<|eom|>$_start to=user<|message|>Done!<|eot|>',
        '${answer}Done!',
        null,
      ),
      (
        ' to=self<|message|>Thinking.<|eom|>$_start to=commentary<|message|>Working on it.<|eom|>$_start to=user<|message|>Hello!<|eot|>',
        'Working on it.Hello!',
        'Thinking.',
      ),
      (
        ' to=self<|message|>$_call<|eom|>$_start<|message|>Hello!',
        'Hello!',
        _call,
      ),
    ]) {
      final parsed = ChatTemplateEngine.parseRendered(template, output);
      expect(parsed.content, content, reason: output);
      expect(parsed.reasoningContent, reasoning, reason: output);
      expect(parsed.toolCalls, isEmpty, reason: output);
    }
  });

  test('uses the invoke name and keeps commentary around tool calls', () {
    final template = render(tools: [_tool], parallel: true);
    const prefix = ' to=commentary<|message|>Let me look that up.<|eom|>';
    for (final recipient in ['special_function', 'tool', 'functions.other']) {
      final output = '$prefix$_start to=$recipient<|message|>$_call<|eot|>';
      final parsed = ChatTemplateEngine.parseRendered(
        template,
        output,
        tools: [_tool],
      );
      expect(parsed.content, 'Let me look that up.');
      final call = parsed.toolCalls.single.function!;
      expect(call.name, 'special_function');
      expect(jsonDecode(call.arguments!), {'arg1': 1});
    }
    const parallel =
        ' to=tool<|message|>$_call<|eom|>$_start to=tool<|message|>$_call';
    final parsed = ChatTemplateEngine.parseRendered(
      template,
      parallel,
      tools: [_tool],
    );
    expect(parsed.toolCalls.map((call) => call.index), [0, 1]);

    final literal = ChatTemplateEngine.parseRendered(
      template,
      ' to=tool<|message|>$_call<|eot|>',
      parseToolCalls: false,
    );
    expect(literal.content, _call);
    expect(literal.toolCalls, isEmpty);
  });
}
