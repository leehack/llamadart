import 'dart:convert';

import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/core/grammar/json_schema_converter.dart';
import 'package:llamadart/src/core/grammar/llama_cpp_grammar_limits.dart';
import 'package:llamadart/src/core/template/chat_template_handler.dart';
import 'package:llamadart/src/core/template/handlers/apriel15_handler.dart';
import 'package:llamadart/src/core/template/handlers/inkling_handler.dart';
import 'package:llamadart/src/core/template/handlers/kimi_k2_handler.dart';
import 'package:llamadart/src/core/template/handlers/minicpm5_handler.dart';
import 'package:llamadart/src/core/template/handlers/minimax_m2_handler.dart';
import 'package:llamadart/src/core/template/handlers/seed_oss_handler.dart';
import 'package:llamadart/src/core/template/handlers/xiaomi_mimo_handler.dart';
import 'package:test/test.dart';

import '../../../support/gbnf_recognizer.dart';

typedef _Format = ({
  String name,
  ChatTemplateHandler handler,
  bool json,
  String Function(String tool, Map<String, String> arguments) reply,
});

String _object(Map<String, String> arguments) => [
  for (final MapEntry(:key, :value) in arguments.entries) '"$key": $value',
].join(', ');

final _formats = <_Format>[
  (
    name: 'MiniMax M2',
    handler: MinimaxM2Handler(),
    json: false,
    reply: (tool, arguments) => [
      '<minimax:tool_call>\n<invoke name="$tool">\n',
      for (final MapEntry(:key, :value) in arguments.entries)
        '<parameter name="$key">$value</parameter>\n',
      '</invoke>\n</minimax:tool_call>',
    ].join(),
  ),
  (
    name: 'MiniCPM5',
    handler: MiniCpm5Handler(),
    json: false,
    reply: (tool, arguments) => [
      '<function name="$tool">',
      for (final MapEntry(:key, :value) in arguments.entries)
        '<param name="$key">$value</param>',
      '</function>',
    ].join(),
  ),
  (
    name: 'Seed OSS',
    handler: SeedOssHandler(),
    json: false,
    reply: (tool, arguments) => [
      '<seed:tool_call>\n<function=$tool>\n',
      for (final MapEntry(:key, :value) in arguments.entries)
        '<parameter=$key>$value</parameter>\n',
      '</function>\n</seed:tool_call>\n',
    ].join(),
  ),
  (
    name: 'Apriel 1.5',
    handler: Apriel15Handler(),
    json: true,
    reply: (tool, arguments) =>
        '<tool_calls>[{"name": "$tool", "arguments": {${_object(arguments)}}}]'
        '</tool_calls>',
  ),
  (
    name: 'Xiaomi MiMo',
    handler: XiaomiMimoHandler(),
    json: true,
    reply: (tool, arguments) =>
        '<tool_call>\n{"name": "$tool", "arguments": {${_object(arguments)}}'
        '\n</tool_call>',
  ),
  (
    name: 'Kimi K2',
    handler: KimiK2Handler(),
    json: true,
    reply: (tool, arguments) =>
        '<|tool_calls_section_begin|><|tool_call_begin|>functions.$tool:0'
        '<|tool_call_argument_begin|>{${_object(arguments)}}'
        '<|tool_call_end|><|tool_calls_section_end|>',
  ),
  (
    name: 'Inkling',
    handler: InklingHandler(),
    json: true,
    reply: (tool, arguments) =>
        '<|content_invoke_tool_json|>{"name": "$tool", "args": '
        '{${_object(arguments)}}}<|end_message|>',
  ),
];

ToolDefinition _tool(String name, List<ToolParam> parameters) => ToolDefinition(
  name: name,
  description: name,
  parameters: parameters,
  handler: (_) async => null,
);

ToolDefinition _schemaTool(Map<String, dynamic> properties) =>
    ToolDefinition.fromJsonSchema(
      name: 'probe',
      description: 'Probe.',
      schema: {
        'type': 'object',
        'properties': properties,
        'required': properties.keys.toList(),
        'additionalProperties': false,
      },
      handler: (_) async => null,
    );

/// A subclass can declare schemas that [ToolDefinition.fromJsonSchema]
/// refuses.
final class _CustomSchemaTool extends ToolDefinition {
  _CustomSchemaTool(this.property)
    : super(name: 'probe', description: 'Probe.', parameters: const []);

  final Map<String, dynamic> property;

  @override
  Map<String, dynamic> toJsonSchema() => {
    'type': 'object',
    'properties': {'v': property},
    'required': ['v'],
  };
}

final _tools = [
  _tool('probe', [
    ToolParam.string('s', required: true),
    ToolParam.integer('n', required: true),
    ToolParam.enumType('e', values: ['on', 'off'], required: true),
    ToolParam.boolean('b'),
  ]),
  _tool('other', [ToolParam.number('z', required: true)]),
];

Map<String, String> _arguments(
  _Format format, {
  String s = 'hi',
  String n = '4',
  String e = 'on',
  String? b,
}) => {
  's': format.json ? '"$s"' : s,
  'n': n,
  'e': format.json ? '"$e"' : e,
  'b': ?b,
};

List<Map<String, dynamic>> _calls(
  ChatTemplateHandler handler,
  List<ToolDefinition> tools,
  String reply,
) {
  final parsed = handler is ToolSchemaAwareChatTemplateHandler
      ? (handler as ToolSchemaAwareChatTemplateHandler).parseWithTools(
          reply,
          tools: tools,
        )
      : handler.parse(reply);
  return [
    for (final call in parsed.toolCalls)
      {
        'name': call.function!.name,
        'arguments': jsonDecode(call.function!.arguments!),
      },
  ];
}

GbnfRecognizer _grammar(
  ChatTemplateHandler handler,
  List<ToolDefinition> tools,
) {
  final source = handler.buildGrammar(tools)!;
  expect(llamaCppRepetitionRejection(source), isNull);
  return GbnfRecognizer(source);
}

void main() {
  for (final format in _formats) {
    group('${format.name} argument schemas', () {
      late final grammar = _grammar(format.handler, _tools);

      test('accepts typed arguments and the parser returns them', () {
        for (final b in [null, 'true']) {
          final reply = format.reply('probe', _arguments(format, b: b));

          expect(grammar.accepts(reply), isTrue, reason: reply);
          expect(_calls(format.handler, _tools, reply), [
            {
              'name': 'probe',
              'arguments': {
                's': 'hi',
                'n': 4,
                'e': 'on',
                if (b != null) 'b': true,
              },
            },
          ]);
        }
      });

      test('rejects values outside the argument type', () {
        for (final arguments in [
          _arguments(format, n: 'four'),
          _arguments(format, n: '4.5'),
          _arguments(format, n: '"4"'),
          _arguments(format, e: 'maybe'),
          _arguments(format, b: 'yes'),
        ]) {
          final reply = format.reply('probe', arguments);
          expect(grammar.accepts(reply), isFalse, reason: reply);
        }
      });

      test('keeps the arguments of one tool out of another', () {
        final reply = format.reply('other', _arguments(format));
        // Inkling's upstream grammar takes any name before the arguments.
        expect(grammar.accepts(reply), isFalse, reason: reply);
        expect(grammar.accepts(format.reply('other', {'z': '1.5'})), isTrue);
      });

      test('keeps a free string free', () {
        for (final s in ['', 'two words', 'a, b}']) {
          final reply = format.reply('probe', _arguments(format, s: s));
          expect(grammar.accepts(reply), isTrue, reason: reply);
        }
      });

      test('keeps a mixed schema open', () {
        final tools = [
          _schemaTool({
            'v': {
              'anyOf': [
                {'type': 'string'},
                {'type': 'integer'},
              ],
            },
          }),
        ];
        final open = _grammar(format.handler, tools);
        for (final value in [format.json ? '"x"' : 'x', '7']) {
          final reply = format.reply('probe', {'v': value});
          expect(open.accepts(reply), isTrue, reason: reply);
        }
      });

      test('takes a tool without parameters', () {
        final tools = [_tool('probe', [])];
        final reply = format.reply('probe', {});

        expect(_grammar(format.handler, tools).accepts(reply), isTrue);
        expect(_calls(format.handler, tools, reply), [
          {'name': 'probe', 'arguments': <String, dynamic>{}},
        ]);
      });

      test('leaves a schema it cannot enforce unconstrained', () {
        for (final property in <Map<String, dynamic>>[
          {
            'type': 'array',
            'items': {'type': 'string', 'minLength': 5000},
          },
          {r'$ref': r'#/$defs/missing', 'type': 'integer'},
        ]) {
          final open = _grammar(format.handler, [_CustomSchemaTool(property)]);
          final reply = format.reply('probe', {'v': '7'});

          expect(open.accepts(reply), isTrue, reason: '$property');
        }
      });

      test('loads many arguments, enum values and large bounds', () {
        final tools = [
          _schemaTool({
            for (var i = 0; i < 60; i++)
              'a$i': {
                'type': 'string',
                'enum': [for (var j = 0; j < 40; j++) 'value$j'],
              },
            'long': {
              'type': 'array',
              'items': {'type': 'string', 'maxLength': 2000},
              'maxItems': 2000,
            },
          }),
        ];

        _grammar(format.handler, tools);
      });
    });
  }

  for (final format in _formats.where((f) => !f.json)) {
    test('${format.name} enum strings that look like JSON stay strings', () {
      const values = ['1', 'true', 'null', '"q"', 'a<b'];
      final tools = [
        _tool('probe', [
          ToolParam.enumType('e', values: values, required: true),
        ]),
      ];
      final grammar = _grammar(format.handler, tools);

      for (final value in values) {
        final spellings = [value, jsonEncode(value)]
            .map((spelling) => format.reply('probe', {'e': spelling}))
            .where(grammar.accepts)
            .toList();
        expect(spellings, hasLength(1), reason: value);
        expect(
          _calls(format.handler, tools, spellings.single).single['arguments'],
          {'e': value},
          reason: spellings.single,
        );
      }
    });
  }

  test('MiniCPM5 admits an enum value in CDATA', () {
    final handler = MiniCpm5Handler();
    final tools = [
      _tool('probe', [
        ToolParam.enumType('e', values: ['a<b'], required: true),
      ]),
    ];
    const reply =
        '<function name="probe"><param name="e"><![CDATA[a<b]]></param>'
        '</function>';

    expect(_grammar(handler, tools).accepts(reply), isTrue);
    expect(_calls(handler, tools, reply).single['arguments'], {'e': 'a<b'});
  });

  test('parallel calls bind arguments per call', () {
    final apriel = _grammar(Apriel15Handler(), _tools);
    final kimi = _grammar(KimiK2Handler(), _tools);
    String kimiCall(String tool, String arguments) =>
        '<|tool_call_begin|>functions.$tool:0<|tool_call_argument_begin|>'
        '$arguments<|tool_call_end|>';

    expect(
      apriel.accepts(
        '<tool_calls>[{"name": "other", "arguments": {"z": 1}}, '
        '{"name": "probe", "arguments": {"n": 2}}]</tool_calls>',
      ),
      isTrue,
    );
    expect(
      kimi.accepts(
        '<|tool_calls_section_begin|>${kimiCall('other', '{"z": 1}')}'
        '${kimiCall('probe', '{"s": "a", "n": 2, "e": "off"}')}'
        '<|tool_calls_section_end|>',
      ),
      isTrue,
    );
  });

  test('required Inkling calls bind arguments to the tool', () {
    final rendered = ChatTemplateEngine.render(
      templateSource:
          '<|message_user|>{# <|content_image|> #}<|message_model|>',
      messages: const [
        LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'go'),
      ],
      metadata: const {},
      tools: _tools,
      toolChoice: ToolChoice.required,
    );
    final grammar = GbnfRecognizer(rendered.grammar!);
    String call(String arguments) =>
        '<|content_invoke_tool_json|>{"name": "other", "args": $arguments}'
        '<|end_message|>';

    expect(grammar.accepts(call('{"z": 2}')), isTrue);
    expect(grammar.accepts(call('{"z": "two"}')), isFalse);
  });

  final orderCases =
      <
        ({
          String name,
          ChatTemplateHandler handler,
          List<GbnfRecognizer> Function(List<ToolDefinition>) grammars,
          String Function(String) call,
        })
      >[
        (
          name: 'Inkling',
          handler: InklingHandler(),
          // Required and auto calls bind arguments separately.
          grammars: (tools) => [
            _grammar(InklingHandler(), tools),
            GbnfRecognizer(
              ChatTemplateEngine.render(
                templateSource:
                    '<|message_user|>{# <|content_image|> #}<|message_model|>',
                messages: const [
                  LlamaChatMessage.fromText(
                    role: LlamaChatRole.user,
                    text: 'go',
                  ),
                ],
                metadata: const {},
                tools: tools,
                toolChoice: ToolChoice.required,
              ).grammar!,
            ),
          ],
          call: (arguments) =>
              '<|content_invoke_tool_json|>'
              '{"name": "probe", "args": $arguments}<|end_message|>',
        ),
        (
          name: 'Kimi K2',
          handler: KimiK2Handler(),
          grammars: (tools) => [_grammar(KimiK2Handler(), tools)],
          call: (arguments) =>
              '<|tool_calls_section_begin|><|tool_call_begin|>functions.probe:0'
              '<|tool_call_argument_begin|>$arguments'
              '<|tool_call_end|><|tool_calls_section_end|>',
        ),
      ];

  for (final (:name, :handler, :grammars, :call) in orderCases) {
    group('$name argument order', () {
      void check(
        List<ToolDefinition> tools, {
        List<String> accepted = const [],
        List<String> rejected = const [],
      }) {
        for (final grammar in grammars(tools)) {
          for (final arguments in accepted) {
            expect(grammar.accepts(call(arguments)), isTrue, reason: arguments);
          }
          for (final arguments in rejected) {
            expect(
              grammar.accepts(call(arguments)),
              isFalse,
              reason: arguments,
            );
          }
        }
      }

      test('takes declared order with an optional argument in between', () {
        check(
          [
            _tool('probe', [
              ToolParam.string('query', required: true),
              ToolParam.boolean('flag'),
              ToolParam.integer('limit', required: true),
            ]),
          ],
          accepted: [
            '{"query":"x","flag":true,"limit":5}',
            '{"query":"x","limit":5,"flag":true}',
            '{"query":"x","limit":5}',
          ],
          rejected: ['{"query":"x","flag":true}'],
        );
      });

      test('takes the sorted order its template shows', () {
        check(
          [
            _tool('probe', [
              ToolParam.string('query', required: true),
              ToolParam.integer('limit', required: true),
            ]),
          ],
          accepted: ['{"limit":5,"query":"x"}', '{"query":"x","limit":5}'],
          rejected: [
            '{}',
            '{"limit":5}',
            '{"query":"x"}',
            '{"limit":"5","query":"x"}',
            '{"limit":5,"query":"x","other":1}',
            '{"limit":5,"query":"x",}',
          ],
        );
      });

      test('takes optional arguments between required ones', () {
        check(
          [
            _tool('probe', [
              ToolParam.string('c', required: true),
              ToolParam.integer('a', required: true),
              ToolParam.boolean('b'),
              ToolParam.boolean('d'),
            ]),
          ],
          accepted: [
            '{"a":1,"b":true,"c":"x","d":false}',
            '{"d":false,"c":"x","b":true,"a":1}',
            '{"a": 1, "c": "x"}',
          ],
          rejected: ['{"a":1,"b":true,"d":false}', '{"a":1,"b":1,"c":"x"}'],
        );
      });

      test('takes nested object properties in any order', () {
        final point = [
          ToolParam.integer('y', required: true),
          ToolParam.integer('x', required: true),
          ToolParam.string('label'),
        ];
        check(
          [
            _tool('probe', [
              ToolParam.object('point', properties: point, required: true),
              ToolParam.array(
                'points',
                itemType: ToolParam.object('item', properties: point),
                required: true,
              ),
            ]),
          ],
          accepted: [
            '{"point":{"label":"a","x":1,"y":2},"points":[{"x":1,"y":2}]}',
            '{"points":[],"point":{"y":2,"x":1}}',
          ],
          rejected: [
            '{"point":{"label":"a","x":1},"points":[]}',
            '{"point":{"x":1,"y":2},"points":[{"x":"1","y":2}]}',
          ],
        );
      });

      test('drops requiredness, not order, beyond six required arguments', () {
        final tools = [
          _tool('probe', [
            for (var i = 0; i < 60; i++)
              ToolParam.integer('a$i', required: true),
          ]),
        ];
        final source = handler.buildGrammar(tools)!;

        expect(source.length, lessThan(20000));
        check(
          tools,
          accepted: ['{"a59":1,"a0":2}', '{}'],
          rejected: ['{"a0":"1"}', '{"z":1}'],
        );
      });

      test('bounds the states of six required arguments', () {
        final tools = [
          _tool('probe', [
            for (var i = 0; i < 6; i++)
              ToolParam.integer('r$i', required: true),
            for (var i = 0; i < 60; i++) ToolParam.integer('o$i'),
          ]),
        ];
        final grammar = _grammar(handler, tools);

        expect(handler.buildGrammar(tools)!.length, lessThan(40000));
        final all = [for (var i = 5; i >= 0; i--) '"r$i":1'].join(',');
        expect(grammar.accepts(call('{"o59":1,$all,"o0":1}')), isTrue);
        expect(grammar.accepts(call('{"r0":1}')), isFalse);
      });
    });
  }

  test('any-order objects keep typed additional properties', () {
    final converter = JsonSchemaConverter(anyPropertyOrder: true)
      ..visit({
        'type': 'object',
        'properties': {
          'b': {'type': 'string'},
        },
        'required': ['b'],
        'additionalProperties': {'type': 'integer'},
      }, 'root');
    final grammar = GbnfRecognizer(converter.formatGrammar());

    expect(grammar.accepts('{"a":1,"b":"x","c":2}'), isTrue);
    expect(grammar.accepts('{"a":"1","b":"x"}'), isFalse);
    expect(grammar.accepts('{"a":1}'), isFalse);
  });

  test('auto Inkling keeps unknown tool names, as upstream does', () {
    final grammar = _grammar(InklingHandler(), _tools);

    expect(
      grammar.accepts(
        '<|content_invoke_tool_json|>{"name": "unknown", "args": {"q": 1}}'
        '<|end_message|>',
      ),
      isTrue,
    );
  });
}
