@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:llamadart/llamadart.dart';
import 'package:test/test.dart';

import '../../../../support/gbnf_recognizer.dart';

const _toolPrefix = '<|message_sep|>\n\nfunction call<|role_sep|>\n';
const _call =
    '$_toolPrefix{"name": "special_function", "arguments": {"arg1": 1}}';
const _answer = "Hello, world!\nWhat's up?";
const _messages = [
  LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'Hello'),
];

void main() {
  final fixture = File(
    'test/fixtures/llama_cpp_templates/GigaChat3-10B-A1.8B.jinja',
  ).readAsStringSync();
  final tool = ToolDefinition(
    name: 'special_function',
    description: 'Handle an integer.',
    parameters: [ToolParam.integer('arg1', required: true)],
  );

  LlamaChatTemplateResult render(
    ToolChoice choice, {
    List<LlamaChatMessage> messages = _messages,
    List<ToolDefinition>? tools,
  }) => ChatTemplateEngine.render(
    templateSource: fixture,
    messages: messages,
    metadata: const {},
    tools: tools ?? [tool],
    toolChoice: choice,
    parallelToolCalls: true,
  );

  test('detects V3 and excludes V3.1 and incomplete signatures', () {
    expect(ChatTemplateEngine.detectFormat(fixture).name, 'gigachatV3');
    expect(
      ChatTemplateEngine.detectFormat(
        '<|role_sep|><|message_sep|><|function_call|>',
      ),
      ChatFormat.contentOnly,
    );
    for (final marker in ['<|role_sep|>', '<|message_sep|>']) {
      expect(ChatTemplateEngine.detectFormat(marker), ChatFormat.contentOnly);
    }
  });

  test('parses the pinned upstream answer and single-call cases', () {
    final rendered = render(ToolChoice.auto);
    final answer = ChatTemplateEngine.parseRendered(rendered, _answer);
    expect(answer.content, _answer);
    expect(answer.reasoningContent, isNull);
    expect(answer.toolCalls, isEmpty);

    for (final prefix in ['', _answer]) {
      final parsed = ChatTemplateEngine.parseRendered(
        rendered,
        '$prefix$_call',
      );
      expect(parsed.content, prefix);
      expect(parsed.reasoningContent, isNull);
      final function = parsed.toolCalls.single.function!;
      expect(function.name, 'special_function');
      expect(jsonDecode(function.arguments!), {'arg1': 1});
    }
  });

  test('disabled parsing keeps the full tool protocol as content', () {
    final rendered = render(ToolChoice.none);
    final parsed = ChatTemplateEngine.parseRendered(
      rendered,
      '$_answer$_call',
      parseToolCalls: false,
    );
    expect(parsed.content, '$_answer$_call');
    expect(parsed.toolCalls, isEmpty);
  });

  test('requires name before arguments, like the tool grammar', () {
    const reversed =
        '$_toolPrefix{"arguments":{"arg1":1},"name":"special_function"}';
    const output = '$_answer$reversed';
    for (final choice in [ToolChoice.auto, ToolChoice.required]) {
      final rendered = render(choice);
      final grammar = GbnfRecognizer(rendered.grammar!);
      expect(grammar.accepts(_call), isTrue);
      expect(grammar.accepts(reversed), isFalse);
      for (final isPartial in [false, true]) {
        final parsed = ChatTemplateEngine.parseRendered(
          rendered,
          output,
          tools: [tool],
          isPartial: isPartial,
        );
        expect(parsed.toolCalls, isEmpty);
        expect(parsed.content, isPartial ? _answer : output);
      }
    }
  });

  for (final (reason, payload) in [
    ('an undeclared name', '{"name":"unknown","arguments":{"arg1":1}}'),
    ('a missing argument', '{"name":"special_function","arguments":{}}'),
    (
      'a wrong argument type',
      '{"name":"special_function","arguments":{"arg1":"1"}}',
    ),
  ]) {
    test('rejects $reason with declared tools', () {
      final rendered = render(ToolChoice.auto);
      final output = '$_answer$_toolPrefix$payload';
      for (final isPartial in [true, false]) {
        final parsed = ChatTemplateEngine.parseRendered(
          rendered,
          output,
          tools: [tool],
          isPartial: isPartial,
        );
        expect(parsed.toolCalls, isEmpty);
        expect(parsed.content, isPartial ? _answer : output);
      }
    });
  }

  test('normalizes leading whitespace while retaining final trailing text', () {
    final rendered = render(ToolChoice.auto);
    final plain = ChatTemplateEngine.parseRendered(
      rendered,
      ' \n Hi there. \n ',
    );
    expect(plain.content, 'Hi there. \n ');
    final call = ChatTemplateEngine.parseRendered(rendered, '  Hi  $_call');
    expect(call.content, 'Hi');
    expect(call.toolCalls, hasLength(1));
    final whitespace = ChatTemplateEngine.parseRendered(rendered, ' \n ');
    expect(whitespace.content, isEmpty);

    final partial = ChatTemplateEngine.parseRendered(
      rendered,
      '  Hi  <|message_',
      isPartial: true,
    );
    expect(partial.content, 'Hi');

    final malformed = '$_toolPrefix{"name":';
    final restored = ChatTemplateEngine.parseRendered(rendered, '  $malformed');
    expect(restored.content, malformed);
    expect(restored.toolCalls, isEmpty);

    final literal = ChatTemplateEngine.parseRendered(
      rendered,
      '  $_call',
      parseToolCalls: false,
    );
    expect(literal.content, _call);
    expect(literal.toolCalls, isEmpty);
  });

  test('withholds partial calls and restores malformed final output', () {
    final rendered = render(ToolChoice.auto);
    for (var length = 1; length < _call.length; length++) {
      final output = _answer + _call.substring(0, length);
      final parsed = ChatTemplateEngine.parseRendered(
        rendered,
        output,
        isPartial: true,
      );
      expect(parsed.content, _answer, reason: output);
      expect(parsed.toolCalls, isEmpty, reason: output);
    }
    for (final payload in [
      '{"name":"special_function","arguments":',
      '{"name":"special_function","arguments":[]}',
      '{"name":"special_function","arguments":{"arg1":1,"arg1":2}}',
      '{"name":"special_function","name":"different","arguments":{"arg1":1}}',
      '{"arguments":{"arg1":1}}',
      '[{"name":"special_function","arguments":{"arg1":1}}]',
      '{"name":"special_function","arguments":{"arg1":1},"extra":true}',
      '{"name":"","arguments":{"arg1":1}}',
      _call.substring(_toolPrefix.length) * 2,
      _call.substring(_toolPrefix.length) + _call,
    ]) {
      final output = '$_answer$_toolPrefix$payload';
      final parsed = ChatTemplateEngine.parseRendered(rendered, output);
      expect(parsed.content, output, reason: payload);
      expect(parsed.toolCalls, isEmpty, reason: payload);
    }
  });

  test('rejects duplicate tool names before building the grammar', () {
    for (final choice in [ToolChoice.auto, ToolChoice.required]) {
      expect(
        () => render(choice, tools: [tool, tool]),
        throwsA(
          isA<LlamaUnsupportedException>().having(
            (error) => error.toString(),
            'message',
            contains('GigaChat V3 cannot bind duplicate tool name'),
          ),
        ),
      );
    }
  });

  test('auto uses the full prefix as its lazy word trigger', () {
    final result = render(ToolChoice.auto);
    expect(result.grammarLazy, isTrue);
    expect(result.grammarTriggers.single.type, 0);
    expect(result.grammarTriggers.single.value, _toolPrefix);
    final grammar = GbnfRecognizer(result.grammar!);
    expect(grammar.accepts(_call), isTrue);
    expect(grammar.accepts('$_answer$_call'), isFalse);
    expect(grammar.accepts(''), isFalse);
  });

  test('required allows prose and constrains exactly one declared call', () {
    final result = render(ToolChoice.required);
    expect(result.grammarLazy, isFalse);
    final grammar = GbnfRecognizer(result.grammar!);
    for (final output in [_call, '$_answer$_call']) {
      expect(grammar.accepts(output), isTrue, reason: output);
    }
    for (final output in [
      _answer,
      '$_call$_call',
      _call.replaceFirst('special_function', 'unknown'),
      _call.replaceFirst('{"arg1": 1}', '{}'),
      _call.replaceFirst('"arg1": 1', '"arg1": "1"'),
      _call.replaceFirst('"arg1": 1', '"arg1": 1, "arg1": 2'),
      _call.substring(0, _call.length - 1),
    ]) {
      expect(grammar.accepts(output), isFalse, reason: output);
    }
  });

  test(
    'renders tool history and preserves separators without tool grammar',
    () {
      final result = render(
        ToolChoice.none,
        messages: [
          ..._messages,
          const LlamaChatMessage.withContent(
            role: LlamaChatRole.assistant,
            content: [
              LlamaTextContent('I will check.'),
              LlamaToolCallContent(
                id: 'call_0',
                name: 'special_function',
                arguments: {'arg1': 1},
                rawJson: '{"arg1":1}',
              ),
            ],
          ),
          const LlamaChatMessage.fromText(
            role: LlamaChatRole.tool,
            text: 'Result: 42',
          ),
        ],
      );
      expect(result.prompt, contains('assistant<|role_sep|>\nI will check.'));
      expect(result.prompt, contains(_toolPrefix));
      expect(result.prompt, contains('"special_function"'));
      expect(
        result.prompt,
        contains('function result<|role_sep|>\nResult: 42'),
      );
      expect(result.prompt, endsWith('assistant<|role_sep|>\n'));
      expect(result.grammar, isNull);
      expect(result.grammarLazy, isFalse);
      expect(result.grammarTriggers, isEmpty);
      expect(result.additionalStops, isEmpty);
      expect(result.preservedTokens, ['<|message_sep|>\n\n', '<|role_sep|>\n']);
    },
  );
}
