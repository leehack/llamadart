@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/core/engine/chat_completion_stream_parser.dart';
import 'package:test/test.dart';

import '../../../support/framed_json_response.dart';
import '../../../support/gbnf_recognizer.dart';

const _end = '<|channel_end|>';
const _analysisHeader = '<|channel_start|>analysis<|content|>';
const _finalHeader = '<|channel_start|>final<|content|>';
const _toolsHeader = '<|channel_start|>tools<|content|>';
const _json = '{"answer":"ok"}';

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
final _note = ToolDefinition(
  name: 'save_note',
  description: 'Save a note.',
  parameters: [ToolParam.string('text', required: true)],
);

String _call(String id, String name, String arguments) =>
    '<call id="$id"><name>$name</name><arguments>$arguments</arguments></call>';

String _tools(List<String> calls) =>
    '$_toolsHeader<toolcalls>${calls.join()}</toolcalls>$_end';

LlamaChatTemplateResult _render({
  bool enableThinking = true,
  List<ToolDefinition>? tools,
  ToolChoice toolChoice = ToolChoice.auto,
  bool parallel = false,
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
  parallelToolCalls: parallel,
  enableThinking: enableThinking,
  responseFormat: responseFormat,
  chatTemplateKwargs: kwargs,
);

/// Every proper prefix parses to a prefix of the final result.
void _expectPrefixMonotonic(
  LlamaChatTemplateResult rendered,
  String output, {
  List<ToolDefinition>? tools,
}) {
  final parsed = ChatTemplateEngine.parseRendered(
    rendered,
    output,
    parseToolCalls: tools != null,
    tools: tools,
  );
  for (var at = 0; at < output.length; at++) {
    final partial = ChatTemplateEngine.parseRendered(
      rendered,
      output.substring(0, at),
      isPartial: true,
      parseToolCalls: tools != null,
      tools: tools,
    );
    expect(
      parsed.content.startsWith(partial.content.trimRight()),
      isTrue,
      reason: 'content at $at: "${partial.content}" vs "${parsed.content}"',
    );
    expect(
      (parsed.reasoningContent ?? '').startsWith(
        (partial.reasoningContent ?? '').trimRight(),
      ),
      isTrue,
      reason: 'reasoning at $at: "${partial.reasoningContent}"',
    );
    expect(
      partial.toolCalls.length,
      lessThanOrEqualTo(parsed.toolCalls.length),
      reason: 'calls at $at',
    );
  }
}

void main() {
  group('response schema', () {
    test('a final header inside prompt-opened analysis '
        'is reasoning', () async {
      final rendered = _render(responseFormat: _schema);
      const reasoning = '${_finalHeader}Checking.';
      await expectFramedReplyRoundTrip(
        rendered,
        '$reasoning$_end$_finalHeader$_json$_end',
        content: _json,
        reasoning: reasoning,
      );
    });

    test('controls', () async {
      final open = _render(responseFormat: _schema);
      await expectFramedReplyRoundTrip(
        open,
        'Checking.$_end$_finalHeader$_json$_end',
        content: _json,
        reasoning: 'Checking.',
      );
      await expectFramedReplyRoundTrip(
        open,
        '$_end$_finalHeader$_json$_end',
        content: _json,
      );
      // think-space between the channels.
      await expectFramedReplyRoundTrip(
        open,
        'Checking.$_end\n\n  $_finalHeader$_json$_end',
        content: _json,
        reasoning: 'Checking.',
      );
      final closed = _render(enableThinking: false, responseFormat: _schema);
      expect(closed.thinkingForcedOpen, isFalse);
      await expectFramedReplyRoundTrip(
        closed,
        '$_finalHeader$_json$_end',
        content: _json,
      );
      // No analysis is acceptable once the prompt closed it.
      expect(
        GbnfRecognizer(
          closed.grammar!,
        ).accepts('Checking.$_end$_finalHeader$_json$_end'),
        isFalse,
      );
      // Open analysis must close before the answer.
      expect(
        GbnfRecognizer(open.grammar!).accepts('$_finalHeader$_json$_end'),
        isFalse,
      );
    });

    test('analysis bodies that open with or hold any header', () async {
      final rendered = _render(responseFormat: _schema);
      for (final reasoning in [
        '${_analysisHeader}Again.',
        '$_toolsHeader<toolcalls></toolcalls>',
        '$_finalHeader$_json',
        'Plan $_finalHeader$_json and $_toolsHeader more',
        '<|channel_start|>',
        '<|channel_start|>fin',
        '<|channel_e',
      ]) {
        await expectFramedReplyRoundTrip(
          rendered,
          '$reasoning$_end$_finalHeader$_json$_end',
          content: _json,
          reasoning: reasoning,
        );
      }
    });

    test('markers inside the JSON answer', () async {
      for (final thinking in [true, false]) {
        for (final rootString in [true, false]) {
          final rendered = _render(
            enableThinking: thinking,
            responseFormat: rootString
                ? {
                    'type': 'json_schema',
                    'json_schema': {
                      'schema': {'type': 'string'},
                    },
                  }
                : _schema,
          );
          final lead = thinking ? 'Plan.$_end' : '';
          for (final value in [
            'a'
                '$_end'
                'b',
            '$_end'
                '$_toolsHeader<toolcalls>',
            r'\"'
                '$_end',
            '$_finalHeader x',
          ]) {
            final json = jsonEncode(rootString ? value : {'answer': value});
            await expectFramedReplyRoundTrip(
              rendered,
              '$lead$_finalHeader$json$_end',
              content: json,
              reasoning: thinking ? 'Plan.' : '',
            );
          }
        }
      }
    });

    test(
      'only a framed response scans past markers inside a JSON value',
      () async {
        final json = '{"answer":"$_end"}';
        final output = 'Plan.$_end$_finalHeader$json$_end';
        await expectFramedReplyRoundTrip(
          _render(responseFormat: _schema),
          output,
          content: json,
          reasoning: 'Plan.',
        );
        final unmarked = ChatTemplateEngine.parseRendered(_render(), output);
        expect(unmarked.content, '{"answer":""}$_end');
        expect(unmarked.reasoningContent, 'Plan.');
      },
    );
  });

  group('tools', () {
    test('auto: answers, calls, and both', () async {
      for (final thinking in [true, false]) {
        final rendered = _render(enableThinking: thinking, tools: [_special]);
        final lead = thinking ? "I'm\nthinking$_end" : '';
        final reasoning = thinking ? "I'm\nthinking" : '';
        final call = _tools([
          _call('call_0', 'special_function', '{"arg1": 1}'),
        ]);
        await expectFramedReplyRoundTrip(
          rendered,
          '$lead${_finalHeader}Hello, world!\nWhat\'s up?$_end',
          content: 'Hello, world!\nWhat\'s up?',
          reasoning: reasoning,
          tools: [_special],
        );
        if (thinking) {
          // think-space between the analysis and the next channel.
          await expectFramedReplyRoundTrip(
            rendered,
            "I'm\nthinking$_end\n\n  ${_finalHeader}Working.$_end$call",
            content: 'Working.',
            reasoning: reasoning,
            tools: [_special],
            calls: ['special_function {"arg1":1}'],
          );
          await expectFramedReplyRoundTrip(
            rendered,
            "I'm\nthinking$_end\n$call",
            content: '',
            reasoning: reasoning,
            tools: [_special],
            calls: ['special_function {"arg1":1}'],
          );
        }
        await expectFramedReplyRoundTrip(
          rendered,
          '$lead$_finalHeader$_end$call',
          content: '',
          reasoning: reasoning,
          tools: [_special],
          calls: ['special_function {"arg1":1}'],
        );
        await expectFramedReplyRoundTrip(
          rendered,
          '$lead$call',
          content: '',
          reasoning: reasoning,
          tools: [_special],
          calls: ['special_function {"arg1":1}'],
        );
        await expectFramedReplyRoundTrip(
          rendered,
          '$lead${_finalHeader}Working.$_end$call',
          content: 'Working.',
          reasoning: reasoning,
          tools: [_special],
          calls: ['special_function {"arg1":1}'],
        );
        await expectFramedReplyRoundTrip(
          rendered,
          '$lead${_finalHeader}Call it like <toolcalls></toolcalls>$_end',
          content: 'Call it like <toolcalls></toolcalls>',
          reasoning: reasoning,
          tools: [_special],
        );
        // A tools header inside the answer is text up to the end marker.
        await expectFramedReplyRoundTrip(
          rendered,
          '$lead${_finalHeader}See $_toolsHeader<toolcalls>'
          '${_call('x', 'special_function', '{"arg1": 1}')}</toolcalls>$_end',
          content:
              'See $_toolsHeader<toolcalls>'
              '${_call('x', 'special_function', '{"arg1": 1}')}</toolcalls>',
          reasoning: reasoning,
          tools: [_special],
        );
        final grammar = GbnfRecognizer(rendered.grammar!);
        // Unknown tool, two calls without parallel, bare JSON, no channel.
        expect(
          grammar.accepts(
            '$lead${_tools([_call('a', 'unknown', '{"arg1": 1}')])}',
          ),
          isFalse,
        );
        expect(
          grammar.accepts(
            '$lead${_tools([_call('a', 'special_function', '{"arg1": 1}'), _call('b', 'special_function', '{"arg1": 2}')])}',
          ),
          isFalse,
        );
        expect(grammar.accepts('$lead{"arg1": 1}'), isFalse);
        // The answer ends at the first end marker, as the parse reads it.
        expect(grammar.accepts('$lead${_finalHeader}a${_end}b$_end'), isFalse);
        expect(
          grammar.accepts('$lead${_finalHeader}a$_end${_finalHeader}b$_end'),
          isFalse,
        );
        expect(grammar.accepts('${lead}Hello'), isFalse);
        expect(
          grammar.accepts(
            '$lead${_tools([_call('a', 'special_function', '{"arg1": "x"}')])}',
          ),
          isFalse,
        );
        // An empty call list is accepted without required.
        expect(
          grammar.accepts('$lead$_toolsHeader<toolcalls></toolcalls>$_end'),
          isTrue,
        );
      }
    });

    test(
      'tool markup inside the prompt-opened analysis is reasoning',
      () async {
        for (final choice in [ToolChoice.auto, ToolChoice.required]) {
          final rendered = _render(tools: [_special], toolChoice: choice);
          final call = _tools([
            _call('call_0', 'special_function', '{"arg1": 1}'),
          ]);
          final inner =
              '$_toolsHeader<toolcalls>'
              '${_call('in', 'special_function', '{"arg1": 9}')}</toolcalls>';
          for (final reasoning in [
            inner,
            'I could use $inner here',
            '${_finalHeader}Draft',
            '${_analysisHeader}Again',
          ]) {
            await expectFramedReplyRoundTrip(
              rendered,
              '$reasoning$_end$call',
              content: '',
              reasoning: reasoning,
              tools: [_special],
              calls: ['special_function {"arg1":1}'],
            );
          }
        }
      },
    );

    test('required and parallel, arguments that hold every closer', () async {
      for (final thinking in [true, false]) {
        final rendered = _render(
          enableThinking: thinking,
          tools: [_special, _note],
          toolChoice: ToolChoice.required,
          parallel: true,
        );
        final lead = thinking ? 'Plan.$_end' : '';
        final reasoning = thinking ? 'Plan.' : '';
        const text = 'x</arguments></call></toolcalls><|channel_end|>y';
        final spaced =
            '$_toolsHeader<toolcalls>\n'
            '    <call id="call_1">\n        <name>special_function</name>\n'
            '        <arguments>{"arg1": 1}</arguments>\n    </call>\n'
            '    <call id="call_2">\n        <name>save_note</name>\n'
            '        <arguments>{"text": "$text"}</arguments>\n    </call>\n'
            '</toolcalls>$_end';
        for (final before in ['', '${_finalHeader}Working.$_end']) {
          await expectFramedReplyRoundTrip(
            rendered,
            '$lead$before$spaced',
            content: before.isEmpty ? '' : 'Working.',
            reasoning: reasoning,
            tools: [_special, _note],
            calls: [
              'special_function {"arg1":1}',
              'save_note {"text":"$text"}',
            ],
          );
        }
        final grammar = GbnfRecognizer(rendered.grammar!);
        expect(grammar.accepts('$lead${_finalHeader}Only text.$_end'), isFalse);
        expect(
          grammar.accepts('$lead$_toolsHeader<toolcalls></toolcalls>$_end'),
          isFalse,
        );
      }
      final single = _render(
        tools: [_special],
        toolChoice: ToolChoice.required,
      );
      expect(
        GbnfRecognizer(single.grammar!).accepts(
          'p$_end${_tools([_call('a', 'special_function', '{"arg1": 1}'), _call('b', 'special_function', '{"arg1": 2}')])}',
        ),
        isFalse,
      );
    });

    test('ids are kept through parse and stream', () async {
      final rendered = _render(tools: [_special, _note], parallel: true);
      final output =
          'p$_end${_tools([_call('call_1', 'special_function', '{"arg1": 1}'), _call('call_2', 'save_note', '{"text": "t"}')])}';
      final parsed = ChatTemplateEngine.parseRendered(
        rendered,
        output,
        tools: [_special, _note],
      );
      expect(parsed.toolCalls.map((call) => call.id), ['call_1', 'call_2']);
      final streamed = await ChatCompletionStreamParser.parse(
        tokenStream: Stream.fromIterable(output.split('')),
        templateResult: rendered,
        parseToolCallsEnabled: true,
        tools: [_special, _note],
        enableThinking: true,
        modelName: 'm',
        completionId: 'c',
      ).collect();
      expect(streamed.toolCalls.map((call) => call.id), ['call_1', 'call_2']);
    });

    test('undeclared and schema-invalid calls stay content', () async {
      final rendered = _render(tools: [_special]);
      const lead = "I'm\nthinking$_end${_finalHeader}Working.$_end";
      for (final calls in [
        [_call('call_0', 'unknown', '{"arg1": 1}')],
        [
          _call('call_0', 'special_function', '{"arg1": 1}'),
          _call('call_1', 'unknown', '{"arg1": 1}'),
        ],
        [_call('call_0', 'special_function', '{"arg1": "one"}')],
        [_call('call_0', 'special_function', '{}')],
        [_call('call_0', 'special_function', '{"arg1": 1, "x": 2}')],
        [_call('call_0', 'special_function', '[1]')],
        [_call('call_0', 'special_function', '"x"')],
        [_call('call_0', 'special_function', '{"arg1": 1, "arg1": 2}')],
      ]) {
        final channel = _tools(calls);
        await expectFramedReplyRoundTrip(
          rendered,
          '$lead$channel',
          content:
              'Working.${channel.substring(0, channel.length - _end.length)}',
          reasoning: "I'm\nthinking",
          tools: [_special],
          acceptedByGrammar: false,
        );
        _expectPrefixMonotonic(rendered, '$lead$channel', tools: [_special]);
      }
      // Undeclared, then an answer.
      final channel = _tools([_call('call_0', 'unknown', '{"arg1": 1}')]);
      await expectFramedReplyRoundTrip(
        rendered,
        "I'm\nthinking$_end$channel${_finalHeader}Done.$_end",
        content: '${channel.substring(0, channel.length - _end.length)}Done.',
        reasoning: "I'm\nthinking",
        tools: [_special],
        acceptedByGrammar: false,
      );
    });

    test('prefix-monotonic partial parses', () {
      final rendered = _render(tools: [_special, _note], parallel: true);
      final call = _tools([
        _call('call_0', 'special_function', '{"arg1": 1}'),
        _call('call_1', 'save_note', '{"text": "a${_end}b</toolcalls>"}'),
      ]);
      for (final output in [
        "I'm\nthinking$_end${_finalHeader}Working.$_end$call",
        '${_finalHeader}Draft$_end$call',
        '$_toolsHeader<toolcalls></toolcalls>$_end$call',
        'p$_end$_end$_end${_finalHeader}x$_end',
      ]) {
        _expectPrefixMonotonic(rendered, output, tools: [_special, _note]);
      }
    });
  });

  test(
    'a tools channel header inside analysis does not satisfy the eager grammar',
    () {
      final rendered = _render(tools: [_special]);
      final tail = _tools([_call('in', 'special_function', '{"arg1": 9}')]);
      final output = 'I could use $tail';
      expect(
        GbnfRecognizer(rendered.grammar!).accepts(tail, rule: 'olala-tools'),
        isTrue,
      );
      final parsed = ChatTemplateEngine.parseRendered(
        rendered,
        output,
        tools: [_special],
      );
      expect(parsed.toolCalls, isEmpty);
      expect(parsed.content, '');
      expect(
        parsed.reasoningContent,
        output.substring(0, output.length - _end.length),
      );
      // The whole reply grammar requires a channel after the analysis closes.
      expect(GbnfRecognizer(rendered.grammar!).accepts(output), isFalse);
    },
  );

  group('plain chat', () {
    test(
      'prompt-opened and prompt-closed replies stream as they parse',
      () async {
        final open = _render();
        for (final (output, content, reasoning) in [
          (
            "I'm\nthinking$_end${_finalHeader}Hello, world!\nWhat's up?$_end",
            "Hello, world!\nWhat's up?",
            "I'm\nthinking",
          ),
          ('$_end${_finalHeader}Hi$_end', 'Hi', ''),
          (
            '${_finalHeader}Draft$_end${_finalHeader}Hi$_end',
            'Hi',
            '${_finalHeader}Draft',
          ),
          (
            '${_analysisHeader}Again$_end${_finalHeader}Hi$_end',
            'Hi',
            '${_analysisHeader}Again',
          ),
          ('Unclosed thought', '', 'Unclosed thought'),
          ('${_finalHeader}Unclosed', '', '${_finalHeader}Unclosed'),
          ('plan$_end{"answer": 4}', '{"answer": 4}', 'plan'),
        ]) {
          await _expectStream(
            open,
            output,
            content: content,
            reasoning: reasoning,
          );
          _expectPrefixMonotonic(open, output);
        }
        final closed = _render(enableThinking: false);
        for (final (output, content, reasoning) in [
          ('${_finalHeader}Hi$_end', 'Hi', ''),
          ('${_analysisHeader}Hm$_end${_finalHeader}Hi$_end', 'Hi', 'Hm'),
          ('Hi', 'Hi', ''),
          ('${_finalHeader}Unclosed', 'Unclosed', ''),
        ]) {
          await _expectStream(
            closed,
            output,
            content: content,
            reasoning: reasoning,
          );
          _expectPrefixMonotonic(closed, output);
        }
      },
    );
  });
}

Future<void> _expectStream(
  LlamaChatTemplateResult rendered,
  String output, {
  required String content,
  required String reasoning,
}) async {
  final parsed = ChatTemplateEngine.parseRendered(
    rendered,
    output,
    parseToolCalls: false,
  );
  expect(parsed.content, content, reason: output);
  expect(parsed.reasoningContent ?? '', reasoning, reason: output);
  for (final tokens in [
    output.split(''),
    for (var i = 0; i <= output.length; i++)
      [output.substring(0, i), output.substring(i)],
  ]) {
    final streamed = await ChatCompletionStreamParser.parse(
      tokenStream: Stream.fromIterable(tokens),
      templateResult: rendered,
      parseToolCallsEnabled: false,
      enableThinking: true,
      modelName: 'm',
      completionId: 'c',
    ).collect();
    expect(streamed.text, content, reason: '$tokens');
    expect(streamed.thinking, reasoning, reason: '$tokens');
  }
}
