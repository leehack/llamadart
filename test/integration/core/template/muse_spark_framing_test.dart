@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:llamadart/llamadart.dart';
import 'package:test/test.dart';

import '../../../support/framed_json_response.dart';
import '../../../support/gbnf_recognizer.dart';

const _start = '<|start|>assistant';
const _commentary = ' to=commentary<|message|>On it.<|eom|>';
const _toolHeader = ' to=tool<|message|>';
const _finalHeader = ' to=user<|message|>';
const _rawText = 'a<|eom|>b<|eot|>$_start$_finalHeader</atem:function_calls>';
const _nested = 'x</atem:parameter><|eom|>y';
const _atem =
    '<atem:function_calls>\n<atem:invoke name="save_note">\n'
    '<atem:parameter name="text">$_rawText</atem:parameter>\n'
    '<atem:parameter name="meta">{"k":"$_nested"}</atem:parameter>\n'
    '</atem:invoke>\n</atem:function_calls>';
const _noteSchema = <String, dynamic>{
  'type': 'object',
  'properties': {
    'note': {'type': 'string'},
  },
  'required': ['note'],
  'additionalProperties': false,
};
final _note = ToolDefinition(
  name: 'save_note',
  description: 'Save a note.',
  parameters: [
    ToolParam.string('text', required: true),
    ToolParam.object('meta', properties: [ToolParam.string('k')]),
  ],
);

void main() {
  final fixture = File(
    'test/fixtures/llama_cpp_templates/muse-spark.jinja',
  ).readAsStringSync();

  LlamaChatTemplateResult render({
    List<ToolDefinition>? tools,
    ToolChoice choice = ToolChoice.auto,
    Map<String, dynamic>? schema,
    bool parallel = false,
    bool addAssistant = true,
  }) => ChatTemplateEngine.render(
    templateSource: fixture,
    messages: const [
      LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'Hello'),
    ],
    metadata: const {},
    tools: tools,
    toolChoice: choice,
    parallelToolCalls: parallel,
    addAssistant: addAssistant,
    responseFormat: schema == null
        ? null
        : {
            'type': 'json_schema',
            'json_schema': {'schema': schema},
          },
  );

  test(
    'response grammar and parsing agree across JSON frame marker splits',
    () async {
      for (final schema in [
        _noteSchema,
        {'type': 'string'},
      ]) {
        final result = render(schema: schema);
        expect(result.grammarLazy, isFalse);
        expect(result.grammarTriggers, isEmpty);
        for (final text in [
          'before<|eom|>after',
          '<|eot|>',
          'quote " <|eom|>$_start$_finalHeader'
              'x',
          'plain',
        ]) {
          final value = schema['type'] == 'string' ? text : {'note': text};
          final json = jsonEncode(value);
          for (final (prefix, reasoning) in const [
            (_finalHeader, ''),
            ('<|message|>', ''),
            (
              ' to=self<|message|>I need JSON<|eom|>$_start$_finalHeader',
              'I need JSON',
            ),
          ]) {
            await expectFramedReplyRoundTrip(
              result,
              '$prefix$json',
              content: json,
              reasoning: reasoning,
            );
          }
          final parsed = ChatTemplateEngine.parseRendered(
            result,
            '$_finalHeader$json',
          );
          expect(jsonDecode(parsed.content), value);
          final grammar = GbnfRecognizer(result.grammar!);
          expect(grammar.accepts(json), isFalse);
          expect(grammar.accepts('$_finalHeader```json\n$json\n```'), isFalse);
        }
      }
      final noPrefill = render(schema: _noteSchema, addAssistant: false);
      await expectFramedReplyRoundTrip(
        noPrefill,
        '$_start$_finalHeader{"note":"x"}',
        content: '{"note":"x"}',
      );
    },
  );

  test(
    'only the response-format request scans past JSON frame markers',
    () async {
      final json = jsonEncode({
        'note':
            'a<|eom|>$_start$_finalHeader'
            'b',
      });
      final output = '$_finalHeader$json<|eot|>';
      await expectFramedReplyRoundTrip(
        render(schema: _noteSchema),
        output,
        content: json,
        acceptedByGrammar: false,
      );
      await expectFramedReplyRoundTrip(
        render(),
        output,
        content: '{"note":"ab"}',
        acceptedByGrammar: false,
      );
    },
  );

  test(
    'required and lazy grammars admit marker text inside typed ATEM values',
    () async {
      final result = render(
        tools: [_note],
        choice: ToolChoice.required,
        parallel: true,
      );
      expect(result.grammarLazy, isFalse);
      final call =
          'save_note ${jsonEncode({
            'text': _rawText,
            'meta': {'k': _nested},
          })}';
      for (final (output, content, calls) in [
        ('$_toolHeader$_atem', '', [call]),
        ('$_commentary$_start$_toolHeader$_atem', 'On it.', [call]),
        (
          '$_toolHeader$_atem<|eom|>$_start$_toolHeader$_atem',
          '',
          [call, call],
        ),
      ]) {
        await expectFramedReplyRoundTrip(
          result,
          output,
          tools: [_note],
          content: content,
          calls: calls,
        );
      }

      final lazy = render(tools: [_note], parallel: true);
      expect(lazy.grammarLazy, isTrue);
      expect(lazy.grammarTriggers.single.value, '<atem:function_calls>');
      const two = '$_atem<|eom|>$_start$_toolHeader$_atem';
      expect(GbnfRecognizer(lazy.grammar!).accepts(_atem), isTrue);
      expect(GbnfRecognizer(lazy.grammar!).accepts(two), isTrue);
      expect(
        GbnfRecognizer(render(tools: [_note]).grammar!).accepts(two),
        isFalse,
      );
    },
  );

  test('holds incomplete tool frames and restores malformed input', () async {
    final result = render(tools: [_note]);
    const bad =
        '$_start$_toolHeader<atem:function_calls>'
        '<atem:invoke name="unknown"></atem:invoke></atem:function_calls>';
    await expectFramedReplyRoundTrip(
      result,
      '$_commentary$bad',
      tools: [_note],
      content: 'On it.$bad',
      acceptedByGrammar: false,
    );
    const cut =
        '$_start$_toolHeader<atem:function_calls>'
        '<atem:invoke name="save_note"><atem:parameter name="text">';
    final partial = ChatTemplateEngine.parseRendered(
      result,
      '$_commentary$cut',
      isPartial: true,
      tools: [_note],
    );
    expect(partial.content, 'On it.');
    expect(partial.toolCalls, isEmpty);
    await expectFramedReplyRoundTrip(
      result,
      '$_commentary$cut',
      tools: [_note],
      content: 'On it.$cut',
      acceptedByGrammar: false,
    );
  });
}
