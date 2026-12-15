import 'dart:convert';

import 'package:llamadart/src/core/template/chat_format.dart';
import 'package:llamadart/src/core/template/chat_template_engine.dart';
import 'package:llamadart/src/core/template/handlers/apriel15_handler.dart';
import 'package:llamadart/src/core/models/tools/tool_definition.dart';
import 'package:llamadart/src/core/models/tools/tool_param.dart';
import 'package:test/test.dart';

import 'specialized_handler_test_fixtures.dart';

void main() {
  test('parses Apriel 1.5 tool call arrays', () {
    const output =
        '<thinking>reasoning</thinking>'
        '<tool_calls>[{"name": "weather", "arguments": {"city": "Seoul"}}]</tool_calls>';

    final result = ChatTemplateEngine.parse(ChatFormat.apriel15.index, output);

    expect(result.reasoningContent, equals('reasoning'));
    expect(result.toolCalls, hasLength(1));
    expect(result.toolCalls.first.function?.name, equals('weather'));
  });

  test('Apriel15Handler emits xml-style grammar for tools', () {
    final handler = Apriel15Handler();
    final tools = [
      ToolDefinition(
        name: 'lookup',
        description: 'Lookup data',
        parameters: [ToolParam.string('query', required: true)],
        handler: _noop,
      ),
    ];

    final grammar = handler.buildGrammar(tools);
    expect(grammar, isNotNull);
    expect(grammar, contains('root ::='));
    expect(grammar, contains('"<tool_calls>["'));
    expect(grammar, contains('"]</tool_calls>"'));
    expect(grammar, contains('last-tool-call ::='));
    expect(grammar, contains('arguments-0 ::= (param-0 (", " param-0)*)? "}"'));
  });

  test('parses nested JSON values and multiple tool calls', () {
    final handler = Apriel15Handler();
    const output =
        '<thinking>checking</thinking>'
        '<tool_calls>['
        '{"name": "first", "arguments": {'
        '"payload": {"items": [1, 2], "label": "a, b"}, '
        '"enabled": true}}, '
        '{"name": "second", "arguments": {"nothing": null}}'
        ']</tool_calls>';

    final parsed = handler.parse(output);

    expect(parsed.reasoningContent, 'checking');
    expect(parsed.content, isEmpty);
    expect(parsed.toolCalls, hasLength(2));
    expect(jsonDecode(parsed.toolCalls[0].function!.arguments!), {
      'payload': {
        'items': [1, 2],
        'label': 'a, b',
      },
      'enabled': true,
    });
    expect(jsonDecode(parsed.toolCalls[1].function!.arguments!), {
      'nothing': null,
    });
  });

  test('keeps malformed or truncated legacy payloads as content', () {
    final handler = Apriel15Handler();
    const rawValue =
        '<tool_calls>['
        '{"name": "weather", "arguments": {"city": Seoul}}'
        ']</tool_calls>';
    const truncated =
        '<tool_calls>['
        '{"name": "weather", "arguments": {"city": "Seoul"}';

    final malformed = handler.parse(rawValue);
    final partial = handler.parse(truncated);

    expect(malformed.content, rawValue);
    expect(malformed.toolCalls, isEmpty);
    expect(partial.content, truncated);
    expect(partial.toolCalls, isEmpty);
  });

  test('Apriel15Handler returns a forced-open thought as reasoning', () {
    const call =
        '<tool_calls>[{"name": "weather", '
        '"arguments": {"city": "Paris"}}]</tool_calls>';
    expectForcedOpenThoughtParse(
      Apriel15Handler.new,
      call: call,
      endTag: '</thinking>',
    );
  });
}

Future<Object?> _noop(_) async {
  return 'ok';
}
