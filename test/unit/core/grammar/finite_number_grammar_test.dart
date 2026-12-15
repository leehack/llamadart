import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/core/grammar/json_schema_converter.dart';
import 'package:llamadart/src/core/template/handlers/command_r7b_handler.dart';
import 'package:llamadart/src/core/template/handlers/glm45_handler.dart';
import 'package:llamadart/src/core/template/handlers/hermes_handler.dart';
import 'package:llamadart/src/core/template/handlers/hunyuan_v3_handler.dart';
import 'package:llamadart/src/core/template/handlers/kimi_k2_handler.dart';
import 'package:llamadart/src/core/template/handlers/lfm2_auto_grammar.dart';
import 'package:llamadart/src/core/template/handlers/minimax_m2_handler.dart';
import 'package:test/test.dart';

import '../../../support/gbnf_recognizer.dart';

final _tools = [
  ToolDefinition(
    name: 'probe',
    description: 'Probe.',
    parameters: [
      ToolParam.integer('i', required: true),
      ToolParam.number('n', required: true),
    ],
    handler: (_) async => null,
  ),
];

String _handler(ChatTemplateHandler handler) => handler.buildGrammar(_tools)!;

void main() {
  final grammars = {
    'JSON schema converter': JsonSchemaConverter.convert({
      'type': 'object',
      'properties': {
        'i': {'type': 'integer'},
        'n': {'type': 'number'},
      },
    }),
    'Hermes': _handler(HermesHandler()),
    'Command R7B': _handler(CommandR7BHandler()),
    'GLM 4.5': _handler(Glm45Handler()),
    'Hunyuan V3': _handler(HunyuanV3Handler()),
    'LFM2 auto': buildLfm2AutoGrammar(_tools, parallelToolCalls: false)!,
    'Kimi K2': _handler(KimiK2Handler()),
    'MiniMax M2': _handler(MinimaxM2Handler()),
  };

  for (final MapEntry(key: name, value: source) in grammars.entries) {
    test('$name numbers are finite', () {
      final grammar = GbnfRecognizer(source);
      final rules = [
        for (final rule in ['number', 'integer'])
          if (source.contains('\n$rule ::= ') || source.startsWith('$rule ::='))
            rule,
      ];
      expect(rules, isNotEmpty);

      for (final rule in rules) {
        // The converter already holds integer parts to 16 digits.
        final digits = source.contains('integral-part') ? 16 : 200;
        final longest = '-${'9' * digits}';
        expect(grammar.accepts(longest, rule: rule), isTrue, reason: rule);
        expect(
          grammar.accepts('${longest}9', rule: rule),
          isFalse,
          reason: rule,
        );
      }
      if (!rules.contains('number')) return;
      for (final value in ['0', '1.5', '-2e-7', '1E+99', '9.5e99']) {
        expect(grammar.accepts(value, rule: 'number'), isTrue, reason: value);
        expect(double.parse(value).isFinite, isTrue);
      }
      for (final value in ['1e100', '1e309', '2E+400']) {
        expect(grammar.accepts(value, rule: 'number'), isFalse, reason: value);
      }
    });
  }

  test('integer bounds still hold', () {
    final grammar = GbnfRecognizer(
      JsonSchemaConverter.convert({
        'type': 'integer',
        'minimum': -5,
        'maximum': 1234,
      }),
    );

    for (final value in ['-5', '0', '1234']) {
      expect(grammar.accepts(value), isTrue, reason: value);
    }
    for (final value in ['-6', '1235', '1e3']) {
      expect(grammar.accepts(value), isFalse, reason: value);
    }
  });
}
