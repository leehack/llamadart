import 'dart:convert';

import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/core/template/chat_template_handler.dart';
import 'package:llamadart/src/core/template/handlers/command_r7b_handler.dart';
import 'package:llamadart/src/core/template/handlers/deepseek_dsml_handler.dart';
import 'package:llamadart/src/core/template/handlers/hermes_handler.dart';
import 'package:llamadart/src/core/template/handlers/hunyuan_v3_handler.dart';
import 'package:llamadart/src/core/template/handlers/k2_horizon_handler.dart';
import 'package:llamadart/src/core/template/handlers/kimi_k3_handler.dart';
import 'package:llamadart/src/core/template/handlers/ling3_handler.dart';
import 'package:llamadart/src/core/template/handlers/minimax_m1_m3_handler.dart';
import 'package:llamadart/src/core/template/handlers/muse_glimmer_handler.dart';
import 'package:llamadart/src/core/template/handlers/muse_spark_handler.dart';
import 'package:llamadart/src/core/template/handlers/qwen3_coder_xml_handler.dart';
import 'package:test/test.dart';

import '../../../support/gbnf_recognizer.dart';

typedef _Format = ({
  String name,
  ChatTemplateHandler handler,
  String Function(String value) reply,
  String close,
  bool rawSchema,
});

String _k2(String value) =>
    '<ifm|tool_calls><ifm|tool_call>weather\n<ifm|arg_key>u</ifm|arg_key>'
    '<ifm|arg_value>$value</ifm|arg_value></ifm|tool_call></ifm|tool_calls>';

String _atem(String value) =>
    '<atem:function_calls><atem:invoke name="weather">'
    '<atem:parameter name="u">$value</atem:parameter>'
    '</atem:invoke></atem:function_calls>';

String _dsml(String envelope, String value) =>
    '<｜DSML｜$envelope><｜DSML｜invoke name="weather">'
    '<｜DSML｜parameter name="u" string="true">$value</｜DSML｜parameter>'
    '</｜DSML｜invoke></｜DSML｜$envelope>';

const _m3 = ']<]minimax[>[';

final _formats = <_Format>[
  (
    name: 'K2 Horizon',
    handler: K2HorizonHandler(),
    reply: _k2,
    close: '</ifm|arg_value>',
    rawSchema: true,
  ),
  (
    name: 'Muse Glimmer',
    handler: MuseGlimmerHandler(),
    reply: _atem,
    close: '</atem:parameter>',
    rawSchema: true,
  ),
  (
    name: 'Muse Spark',
    handler: MuseSparkHandler(),
    reply: _atem,
    close: '</atem:parameter>',
    rawSchema: true,
  ),
  (
    name: 'DeepSeek V3.2',
    handler: DeepseekV32Handler(),
    reply: (value) => _dsml('function_calls', value),
    close: '</｜DSML｜parameter>',
    rawSchema: true,
  ),
  (
    name: 'DeepSeek V4',
    handler: DeepseekV4Handler(),
    reply: (value) => _dsml('tool_calls', value),
    close: '</｜DSML｜parameter>',
    rawSchema: true,
  ),
  (
    name: 'MiniMax M3',
    handler: MinimaxM3Handler(),
    reply: (value) =>
        '$_m3<tool_call>$_m3<invoke name="weather">$_m3<u>$value$_m3</u>'
        '$_m3</invoke>$_m3</tool_call>',
    close: '$_m3</u>',
    rawSchema: true,
  ),
  (
    name: 'Kimi K3',
    handler: KimiK3Handler(),
    reply: (value) =>
        '<|open|>tools<|sep|><|open|>call tool="weather"<|sep|>'
        '<|open|>argument key="u" type="string"<|sep|>$value'
        '<|close|>argument<|sep|><|close|>call<|sep|>'
        '<|close|>tools<|sep|><|close|>message<|sep|>',
    close: '<|close|>argument<|sep|>',
    rawSchema: true,
  ),
  (
    name: 'Qwen3-Coder',
    handler: Qwen3CoderXmlHandler(),
    reply: (value) =>
        '<tool_call>\n<function=weather>\n<parameter=u>\n$value\n'
        '</parameter>\n</function>\n</tool_call>',
    close: '\n</parameter>\n',
    rawSchema: true,
  ),
  (
    name: 'Ling 3',
    handler: Ling3Handler(),
    reply: (value) =>
        '<tool_call>weather<arg_key>u</arg_key><arg_value>$value</arg_value>'
        '</tool_call>',
    close: '</arg_value>',
    rawSchema: true,
  ),
  (
    name: 'Hunyuan V3',
    handler: HunyuanV3Handler(),
    reply: (value) =>
        '<tool_calls:opensource>\n<tool_call:opensource>weather'
        '<tool_sep:opensource>\n<arg_key:opensource>u</arg_key:opensource>\n'
        '<arg_value:opensource>$value</arg_value:opensource>\n'
        '</tool_call:opensource>\n</tool_calls:opensource>',
    close: '</arg_value:opensource>',
    rawSchema: false,
  ),
];

/// JSON-envelope grammars that are built from parameter types alone.
final _jsonFormats =
    <
      ({
        String name,
        ChatTemplateHandler handler,
        String Function(String value) reply,
      })
    >[
      (
        name: 'Hermes',
        handler: HermesHandler(),
        reply: (value) =>
            '<tool_call>{"name": "weather", "arguments": {"u": $value}}'
            '</tool_call>',
      ),
      (
        name: 'Command R7B',
        handler: CommandR7BHandler(),
        reply: (value) =>
            '<|START_ACTION|>[{"tool_name": "weather", "parameters": '
            '{"u": $value}}]<|END_ACTION|>',
      ),
    ];

ToolDefinition _enumTool(List<String> values) => ToolDefinition(
  name: 'weather',
  description: 'Weather.',
  parameters: [ToolParam.enumType('u', values: values, required: true)],
  handler: (_) async => null,
);

ToolDefinition _schemaTool(Map<String, dynamic> property) =>
    ToolDefinition.fromJsonSchema(
      name: 'weather',
      description: 'Weather.',
      schema: {
        'type': 'object',
        'properties': {'u': property},
        'required': ['u'],
        'additionalProperties': false,
      },
      handler: (_) async => null,
    );

GbnfRecognizer _grammar(ChatTemplateHandler handler, ToolDefinition tool) =>
    GbnfRecognizer(handler.buildGrammar([tool])!);

Object? _argument(
  ChatTemplateHandler handler,
  ToolDefinition tool,
  String reply,
) {
  final wrapped = handler is MuseGlimmerHandler || handler is MuseSparkHandler
      ? ' to=weather<|message|>$reply'
      : reply;
  final parsed = (handler as ToolSchemaAwareChatTemplateHandler).parseWithTools(
    wrapped,
    tools: [tool],
  );
  if (parsed.toolCalls.isEmpty) return null;
  return (jsonDecode(parsed.toolCalls.single.function!.arguments!) as Map)['u'];
}

void main() {
  const units = ['celsius', 'fahrenheit'];

  for (final format in _formats) {
    group('${format.name} string choices', () {
      test('admits only the enum values', () {
        final grammar = _grammar(format.handler, _enumTool(units));

        for (final unit in units) {
          expect(grammar.accepts(format.reply(unit)), isTrue, reason: unit);
        }
        for (final other in ['bogus', 'celsiusx', '"bogus"', '']) {
          expect(grammar.accepts(format.reply(other)), isFalse, reason: other);
        }
      });

      test('leaves a value free text when no enum value fits the closer', () {
        final grammar = _grammar(
          format.handler,
          _enumTool(['a${format.close}b']),
        );

        expect(grammar.accepts(format.reply('bogus')), isTrue);
      });

      test('omits enum values that contain the closer', () {
        final unreachable = 'a${format.close}b';
        final grammar = _grammar(
          format.handler,
          _enumTool(['celsius', unreachable]),
        );

        expect(grammar.accepts(format.reply('celsius')), isTrue);
        expect(grammar.accepts(format.reply(unreachable)), isFalse);
        expect(grammar.accepts(format.reply('bogus')), isFalse);
      });

      if (!format.rawSchema) return;

      test('admits only a string const and parses it back', () {
        for (final property in <Map<String, dynamic>>[
          {'type': 'string', 'const': 'celsius'},
          {'const': 'celsius'},
        ]) {
          final tool = _schemaTool(property);
          final grammar = _grammar(format.handler, tool);

          expect(grammar.accepts(format.reply('celsius')), isTrue);
          expect(grammar.accepts(format.reply('bogus')), isFalse);
          expect(
            _argument(format.handler, tool, format.reply('celsius')),
            'celsius',
            reason: '$property',
          );
        }
      });

      test('keeps a schema that allows any string free', () {
        for (final property in <Map<String, dynamic>>[
          {'type': 'string'},
          {
            'anyOf': [
              {'type': 'string'},
              {'type': 'null'},
            ],
          },
        ]) {
          final grammar = _grammar(format.handler, _schemaTool(property));

          final json = format
              .reply('"bogus"')
              .replaceFirst('string="true"', 'string="false"');
          expect(
            grammar.accepts(format.reply('bogus')) || grammar.accepts(json),
            isTrue,
            reason: '$property',
          );
        }
      });
    });
  }

  for (final format in _jsonFormats) {
    test('${format.name} admits only the enum values', () {
      final grammar = _grammar(format.handler, _enumTool(units));

      for (final unit in units) {
        expect(grammar.accepts(format.reply('"$unit"')), isTrue);
      }
      expect(grammar.accepts(format.reply('"bogus"')), isFalse);
    });
  }

  test('MiniMax M1 already admits only the enum values', () {
    final grammar = _grammar(MinimaxM1Handler(), _enumTool(units));
    String reply(String value) =>
        '<tool_calls>\n{"name": "weather", "arguments": {"u": "$value"}}\n'
        '</tool_calls>';

    expect(grammar.accepts(reply('celsius')), isTrue);
    expect(grammar.accepts(reply('bogus')), isFalse);
  });

  group('K2 Horizon string validation', () {
    final handler = K2HorizonHandler();

    test('keeps a call with a value outside the schema as content', () {
      for (final property in <Map<String, dynamic>>[
        {'type': 'string', 'enum': units},
        {'type': 'string', 'const': 'celsius'},
        {'type': 'string', 'maxLength': 3},
      ]) {
        final parsed = handler.parseWithTools(
          _k2('bogus'),
          tools: [_schemaTool(property)],
        );

        expect(parsed.toolCalls, isEmpty, reason: '$property');
        expect(parsed.content, _k2('bogus'));
      }
    });

    test('rejects it for every split of a partial reply', () {
      final tool = _enumTool(units);
      final reply = _k2('bogus');
      for (var end = 0; end <= reply.length; end++) {
        final parsed = handler.parseWithTools(
          reply.substring(0, end),
          tools: [tool],
          isPartial: true,
        );

        expect(parsed.toolCalls, isEmpty, reason: '$end');
      }
    });

    test('returns an allowed value only once its call is complete', () {
      final tool = _enumTool(units);
      final reply = _k2('celsius');
      for (var end = 0; end < reply.length; end++) {
        final parsed = handler.parseWithTools(
          reply.substring(0, end),
          tools: [tool],
          isPartial: true,
        );

        expect(parsed.toolCalls, isEmpty, reason: '$end');
        expect(parsed.content, isEmpty, reason: '$end');
      }
      expect(_argument(handler, tool, reply), 'celsius');
    });
  });
}
