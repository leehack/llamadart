@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/core/template/template_internal_metadata.dart';
import 'package:test/test.dart';

import '../../../support/framed_json_response.dart';
import '../../../support/gbnf_recognizer.dart';

const _templates = {
  ChatFormat.gptOss:
      'test/fixtures/llama_cpp_templates/openai-gpt-oss-120b.jinja',
  ChatFormat.harmonyXml: 'test/fixtures/templates/Beam-1_0-501B-A23B.jinja',
  ChatFormat.llmJpHarmony:
      'test/fixtures/llama_cpp_templates/llm-jp-llm-jp-4.1-8b-thinking.jinja',
};
const _objectSchema = {
  'type': 'object',
  'properties': {
    'note': {'type': 'string'},
    'tags': {
      'type': 'array',
      'items': {'type': 'string'},
    },
  },
  'required': ['note'],
  'additionalProperties': false,
};
const _stringValues = [
  'before<|end|>after',
  '<|end|>',
  r'quote \" then <|end|><|start|>assistant<|channel|>final<|message|>x',
  'backslash\\',
  '} and ] in a string',
  'plain',
];
const _head = '<|channel|>final<|message|>';
const _payload = '{"marker":"<|end|>"}';
const _withTerminatorAndNextFrame =
    '$_head$_payload<|end|><|start|>assistant'
    '<|channel|>analysis<|message|>late<|end|>';

LlamaChatTemplateResult _render(
  ChatFormat format, {
  Map<String, dynamic>? schema,
}) => ChatTemplateEngine.render(
  templateSource: File(_templates[format]!).readAsStringSync(),
  messages: const [
    LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'Hi'),
  ],
  metadata: const {},
  responseFormat: schema == null
      ? null
      : {
          'type': 'json_schema',
          'json_schema': {'schema': schema},
        },
);

void main() {
  test('ChatML response grammar leaves the framed JSON mark unset', () {
    final rendered = ChatTemplateEngine.render(
      templateSource:
          '{% for message in messages %}<|im_start|>{{ message.role }}\n'
          '{{ message.content }}<|im_end|>\n{% endfor %}'
          '{% if add_generation_prompt %}<|im_start|>assistant\n{% endif %}',
      messages: const [
        LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'Hi'),
      ],
      metadata: const {},
      responseFormat: const {'type': 'json_object'},
    );
    expect(rendered.grammar, isNotNull);
    expect(framedJsonResponseOf(rendered), isFalse);
  });

  for (final format in _templates.keys) {
    for (final (schema, values) in [
      (
        _objectSchema,
        [
          for (final value in _stringValues)
            {
              'note': value,
              'tags': ['<|end|>', '}', ']'],
            },
        ],
      ),
      (const {'type': 'string'}, _stringValues),
    ]) {
      test(
        '${format.name} preserves protocol text in ${schema['type']} JSON',
        () async {
          final rendered = _render(format, schema: schema);
          expect(rendered.format, format.index);
          expect(framedJsonResponseOf(rendered), isTrue);
          expect(rendered.grammarLazy, isFalse);
          expect(rendered.grammarTriggers, isEmpty);
          expect(
            GbnfRecognizer(rendered.grammar!).accepts(jsonEncode(values.first)),
            isFalse,
          );

          final spaced = format == ChatFormat.llmJpHarmony;
          final gap = spaced ? ' ' : '';
          final analysis =
              '<|channel|>${gap}analysis<|message|>${gap}think<|end|>';
          final prefix =
              '$analysis<|start|>${gap}assistant<|channel|>${gap}final '
              '<|constrain|>${spaced ? '  ' : ''}json<|message|>$gap';
          for (final value in values) {
            final content = jsonEncode(value);
            await expectFramedReplyRoundTrip(
              rendered,
              '$_head$content',
              content: content,
            );
            await expectFramedReplyRoundTrip(
              rendered,
              '$prefix$content',
              content: content,
              reasoning: 'think',
            );
            if (format == ChatFormat.harmonyXml) {
              await expectFramedReplyRoundTrip(
                rendered,
                '$_head$content<|end|>',
                content: content,
              );
            }
          }
        },
      );
    }

    test(
      '${format.name} consumes the real frame terminator after JSON',
      () async {
        final rendered = _render(format, schema: const {'type': 'object'});
        await expectFramedReplyRoundTrip(
          rendered,
          _withTerminatorAndNextFrame,
          content: _payload,
          reasoning: 'late',
          acceptedByGrammar: false,
        );
      },
    );

    test('${format.name} keeps unmarked frame parsing', () async {
      final rendered = _render(format);
      expect(framedJsonResponseOf(rendered), isFalse);
      await expectFramedReplyRoundTrip(
        rendered,
        _withTerminatorAndNextFrame,
        content: '{"marker":"\n"}<|end|>',
        reasoning: 'late',
        acceptedByGrammar: false,
      );
      await expectFramedReplyRoundTrip(
        rendered,
        _payload,
        content: _payload,
        acceptedByGrammar: false,
      );
    });
  }
}
