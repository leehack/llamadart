@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:llamadart/llamadart.dart';
import 'package:test/test.dart';

import '../../../support/framed_json_response.dart';
import '../../../support/gbnf_recognizer.dart';

final String _template = File(
  'test/fixtures/llama_cpp_templates/llm-jp-llm-jp-4.1-8b-thinking.jinja',
).readAsStringSync();

final Map<String, dynamic> _upstream =
    (jsonDecode(
              File(
                'test/fixtures/llm_jp_harmony_upstream.json',
              ).readAsStringSync(),
            )
            as Map<String, dynamic>)['scenarios']
        as Map<String, dynamic>;

final ToolDefinition _weather = ToolDefinition(
  name: 'get_weather',
  description: 'Get the current weather for a city.',
  parameters: [
    ToolParam.string('city', description: 'City name', required: true),
  ],
);

String _raw(String name) =>
    (_upstream[name] as Map<String, dynamic>)['raw'] as String;

String _grammarOf(String name) =>
    (_upstream[name] as Map<String, dynamic>)['grammar'] as String;

GbnfRecognizer _dart({
  ToolChoice choice = ToolChoice.auto,
  bool parallel = false,
}) => GbnfRecognizer(
  ChatTemplateEngine.render(
    templateSource: _template,
    metadata: const {},
    tools: [_weather],
    toolChoice: choice,
    parallelToolCalls: parallel,
    messages: const [
      LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'Hi'),
    ],
  ).grammar!,
);

const String _role =
    ' to=functions.get_weather<|channel|> commentary <|constrain|>  json'
    '<|message|> {"city": "Tokyo"}';
const String _next =
    '<|end|><|start|> assistant to=functions.get_weather<|channel|> '
    'commentary <|constrain|>  json<|message|> {"city": "Osaka"}';
const String _channel =
    '<|channel|> commentary to=functions.get_weather<|message|> '
    '{"city": "Tokyo"}';

void main() {
  test(
    'response schema accepts spaced llama-server reasoning and final JSON',
    () async {
      final rendered = ChatTemplateEngine.render(
        templateSource: _template,
        metadata: const {},
        messages: const [
          LlamaChatMessage.fromText(
            role: LlamaChatRole.user,
            text: 'Give me an invoice with amount 123.45 dated 2025-12-03.',
          ),
        ],
        responseFormat: const {
          'type': 'json_schema',
          'json_schema': {
            'schema': {
              'type': 'object',
              'properties': {
                'amount': {'type': 'number'},
                'date': {'type': 'string'},
              },
              'required': ['amount', 'date'],
            },
          },
        },
      );
      final expected =
          (_upstream['schema'] as Map<String, dynamic>)['message']
              as Map<String, dynamic>;
      final content = expected['content'] as String;
      expect(jsonDecode(content), {'amount': 123.45, 'date': '2025-12-03'});
      await expectFramedReplyRoundTrip(
        rendered,
        _raw('schema'),
        content: content,
        reasoning: expected['reasoning_content'] as String,
      );

      final grammar = GbnfRecognizer(rendered.grammar!);
      const finalHeader = '<|channel|> final <|constrain|>  json<|message|>';
      expect(grammar.accepts('$finalHeader $content'), isTrue);
      expect(grammar.accepts('$finalHeader  $content'), isFalse);
      expect(
        grammar.accepts('$finalHeader {"amount":"123.45","date":"2025-12-03"}'),
        isFalse,
      );
      expect(grammar.accepts(content), isFalse);
    },
  );

  test('lazy grammar takes llama-server emissions from the trigger', () {
    final autoRaw = _raw('auto');
    final parallelRaw = _raw('parallel');
    // The `<|start|> assistant` trigger feeds the grammar from its capture.
    final autoCall = autoRaw.substring(autoRaw.indexOf(' to=functions.'));
    final parallelCall = parallelRaw.substring(
      parallelRaw.indexOf(' to=functions.'),
    );
    expect(autoCall, _role);
    expect(parallelCall, '$_role$_next');
    for (final parallel in [false, true]) {
      final grammar = _dart(parallel: parallel);
      expect(grammar.accepts(autoCall), isTrue);
      expect(grammar.accepts(parallelCall), parallel);
      expect(grammar.accepts(_channel), isTrue);
      expect(grammar.accepts('$_channel$_next'), parallel);
      expect(grammar.accepts('<|channel|> final<|message|> Hello'), isFalse);
    }
  });

  test('required grammar takes llama-server emissions whole', () {
    for (final parallel in [false, true]) {
      final grammar = _dart(choice: ToolChoice.required, parallel: parallel);
      expect(grammar.accepts(_raw('required')), isTrue);
      expect(grammar.accepts(_raw('parallel')), parallel);
      expect(grammar.accepts(_raw('auto_nocall')), isFalse);
    }
  });

  test('Dart grammars decide like llama-server grammars', () {
    final upLazy = GbnfRecognizer(_grammarOf('auto'));
    final upRequired = GbnfRecognizer(_grammarOf('required'));
    final dartLazy = _dart(parallel: true);
    final dartRequired = _dart(choice: ToolChoice.required, parallel: true);
    final samples = [
      _role,
      _channel,
      '$_role$_next',
      '$_channel$_next',
      '$_role$_next$_next',
      ' to=functions.get_weather<|channel|>commentary json<|message|>'
          '{"city":"Tokyo"}',
      ' to=functions.get_weather<|channel|>   analysis<|message|>'
          '{"city":"Tokyo"}',
      ' to=functions.get_weather<|channel|> commentary\n\njson<|message|>'
          '{"city":"Tokyo"}',
      ' to=functions.get_weather<|channel|> commentary <|constrain|>json'
          '<|message|>{ "city" : "T" }',
      ' to=functions.other<|channel|> commentary<|message|> {"city": "Tokyo"}',
      ' to=functions.get_weather<|channel|> final<|message|> '
          '{"city": "Tokyo"}',
      ' to=functions.get_weather<|channel|> commentary<|message|>  '
          '{"city": "Tokyo"}',
      '  to=functions.get_weather<|channel|> commentary<|message|> '
          '{"city": "Tokyo"}',
      '$_role<|end|>',
      '<|channel|> final<|message|> Hello',
      '$_role<|end|><|start|>\nassistant$_role',
      '$_role<|end|><|start|>   assistant$_role',
      ' to=functions.get_weather<|channel|> commentary<|message|> '
          '{"city": 1}',
      ' to=functions.get_weather<|channel|> commentary<|message|> {}',
      _raw('auto'),
      _raw('required'),
      _raw('parallel'),
      _raw('auto_nocall'),
      '<|channel|> commentary<|message|> Checking.<|end|>'
          '<|start|> assistant$_role',
      '<|channel|> analysis<|message|> a<|end|>$_role',
      '<|channel|> final<|message|> a<|end|><|start|> assistant$_role',
      '<|channel|> analysis<|message|> a <|en d|> b<|end|>'
          '<|start|>  assistant$_channel',
      '<|channel|> analysis<|message|><|end|><|start|> assistant$_role$_next',
    ];
    var accepted = 0;
    for (final sample in samples) {
      final lazy = upLazy.accepts(sample);
      // llama.cpp primes a non-lazy grammar with the generation prompt.
      final required = upRequired.accepts('<|start|>assistant$sample');
      expect(dartLazy.accepts(sample), lazy, reason: 'lazy: $sample');
      expect(
        dartRequired.accepts(sample),
        required,
        reason: 'required: $sample',
      );
      accepted += (lazy ? 1 : 0) + (required ? 1 : 0);
    }
    expect(accepted, greaterThan(0));
    expect(accepted, lessThan(samples.length * 2));
  });
}
