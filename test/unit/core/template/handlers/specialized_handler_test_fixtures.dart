import 'dart:convert';

import 'package:llamadart/src/core/models/tools/tool_definition.dart';
import 'package:llamadart/src/core/models/tools/tool_param.dart';
import 'package:llamadart/src/core/template/chat_template_handler.dart';
import 'package:test/test.dart';

final weatherTool = ToolDefinition(
  name: 'weather',
  description: 'Weather',
  parameters: const [],
  handler: (_) async => null,
);

final weatherWithCityTool = ToolDefinition(
  name: 'weather',
  description: 'Weather',
  parameters: [ToolParam.string('city', required: true)],
  handler: (_) async => null,
);

final weatherNestedTool = ToolDefinition(
  name: 'weather',
  description: 'Weather with options',
  parameters: [
    ToolParam.string('city', required: true),
    ToolParam.object(
      'options',
      properties: [ToolParam.string('units', required: true)],
      required: true,
    ),
  ],
  handler: (_) async => null,
);

final attributeTool = ToolDefinition(
  name: 'weather&"alerts',
  description: 'Weather alerts',
  parameters: const [],
  handler: (_) async => null,
);

final escapedSchemaTool = ToolDefinition(
  name: 'weather',
  description: 'Weather',
  parameters: [ToolParam.string('city&"zone', required: true)],
  handler: (_) async => null,
);

final escapedAttributeSchemaTool = ToolDefinition(
  name: 'weather&"alerts',
  description: 'Weather alerts',
  parameters: [ToolParam.string('city&"zone', required: true)],
  handler: (_) async => null,
);

final zeroArgTool = ToolDefinition(
  name: 'ping',
  description: 'Ping',
  parameters: const [],
  handler: (_) async => null,
);

final schemaTool = ToolDefinition(
  name: 'inspect',
  description: 'Inspect typed values',
  parameters: [
    ToolParam.string('code', required: true),
    ToolParam.object('options', properties: const [], required: true),
    ToolParam.array(
      'items',
      itemType: ToolParam.string('item'),
      required: true,
    ),
    ToolParam.integer('count', required: true),
    ToolParam.boolean('active', required: true),
    ToolParam.nullType('empty', required: true),
  ],
  handler: (_) async => null,
);

Map<String, dynamic> arguments(dynamic parsed) {
  return jsonDecode(parsed.toolCalls.first.function!.arguments!)
      as Map<String, dynamic>;
}

void expectForcedOpenThoughtParse(
  ChatTemplateHandler Function() createHandler, {
  required String call,
  required String endTag,
  String thoughtOnly = 'Plan.',
}) {
  for (final (output, reasoning, calls) in [
    (thoughtOnly, thoughtOnly, 0),
    ('Plan. $call', 'Plan. $call', 0),
    ('Plan.$endTag\n$call', 'Plan.', 1),
  ]) {
    final parsed = createHandler().parse(output, thinkingForcedOpen: true);
    expect(parsed.content, isEmpty, reason: output);
    expect(parsed.reasoningContent, reasoning, reason: output);
    expect(parsed.toolCalls, hasLength(calls), reason: output);
  }
}

void expectToolCallOpenings(
  int Function(String) toolCallOpening,
  ChatTemplateHandler Function() createHandler, {
  required String callBody,
}) {
  const openings = [
    '<｜tool▁calls▁begin｜>',
    '<｜tool_calls_begin｜>',
    '<｜tool calls begin｜>',
    r'<｜tool\_calls\_begin｜>',
    '<｜tool▁calls｜>',
  ];

  test('toolCallOpening finds each whole or partial opening', () {
    for (final opening in openings) {
      expect(toolCallOpening('Hi $opening'), 3, reason: opening);
      expect(
        toolCallOpening('Hi ${opening.substring(0, 5)}'),
        3,
        reason: opening,
      );
    }
    expect(toolCallOpening('Use <x> or <｜y｜>.'), 17);
  });

  test('parse extracts a call after each opening', () {
    for (final opening in openings) {
      final parsed = createHandler().parse(
        'Hi $opening<｜tool▁call▁begin｜>'
        '$callBody<｜tool▁call▁end｜><｜tool▁calls▁end｜>',
      );
      expect(parsed.content, 'Hi', reason: opening);
      expect(parsed.toolCalls.single.function?.name, 'weather');
    }
  });
}
