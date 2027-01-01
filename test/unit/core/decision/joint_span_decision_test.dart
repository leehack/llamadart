import 'dart:convert';
import 'dart:typed_data';

import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/core/decision/decision_family.dart';
import 'package:llamadart/src/core/decision/joint_span_decision.dart';
import 'package:test/test.dart';

const _template =
    '{{ state | tojson(separators=[",", ":"]) }}{{ sep }}'
    '{% for q in questions %}{{ mark_question }}{{ q.instructions }}{{ sep }}'
    '{% for o in q.options %}{{ mark_option }}{{ o.key }}='
    '{{ o.description | tojson(separators=[",", ":"]) }}{{ sep }}'
    '{% endfor %}{% endfor %}';

DecisionFamily family([String template = _template]) =>
    DecisionFamily.fromMetadata({
      'general.architecture': 'clef',
      'clef.decision.type': 'clef',
      'tokenizer.chat_template.systemone': template,
    });

void main() {
  final tokenizerCalls = <(String, bool)>[];
  Future<List<int>> tokenize(String text, {required bool parseSpecial}) async {
    tokenizerCalls.add((text, parseSpecial));
    return [tokenizerCalls.length];
  }

  setUp(tokenizerCalls.clear);

  test('tokenizes each Clef piece separately in span order', () async {
    final builder = JointSpanDecisionPromptBuilder(
      family('<B>{{ sep }}$_template'),
      maxInputTokens: 42,
      maxSpans: 20,
      controlOrUnknownTokenTexts: const {},
    );
    final state = {
      '🧪': 4,
      'é': {'z': '雪', 'a': '<&lt;\u{F0000}'},
    };
    final answer = DecisionQuestion.noul(
      'Ready?',
      whenTrue: 'yes',
      whenFalse: 'no',
    );
    final prompt = await builder.build(state, {
      'q': answer,
      'route': DecisionQuestion.choice(
        'Where?',
        criteria: {'🧪': null, 'é': 'é', 'a': null, '\uE000': 'private'},
      ),
    }, tokenize);
    expect(tokenizerCalls, [
      ('<B>', true),
      ('{"é":{"a":"<&lt;\u{F0000}","z":"雪"},"🧪":4}', false),
      ('Ready?', false),
      ('true="yes"', false),
      ('false="no"', false),
      ('Where?', false),
      ('a=null', false),
      ('é="é"', false),
      ('\uE000="private"', false),
      ('🧪=null', false),
    ]);
    expect(prompt.tokens, List.generate(10, (i) => i + 1));
    expect(prompt.tokenSpans, [0, 0, 1, 2, 3, 4, 5, 6, 7, 8]);
    expect(prompt.spanTypes, [1, 4, 4, 2, 4, 4, 4, 4]);
    final noul =
        decodeJointSpanAnswer(
              family(),
              answer,
              prompt.optionKeys['q']!,
              Float32List.fromList([2, 0]),
            )
            as NoulAnswer;
    expect(noul.noul, closeTo(.88079707798, 1e-9));
    expect(prompt.optionKeys['route'], ['a', 'é', '\uE000', '🧪']);
  });

  test('escapes marker spellings in nested keys, values and options', () async {
    final builder = JointSpanDecisionPromptBuilder(
      family(),
      maxInputTokens: 20,
      maxSpans: 8,
      controlOrUnknownTokenTexts: const {},
    );
    final prompt = await builder.build(
      {
        '<<clef:sep>>': ['<<clef:option>>'],
      },
      {
        'q': DecisionQuestion.choice(
          '<<clef:question>>',
          criteria: {'<<clef:option>>': '<<clef:sep>>'},
        ),
      },
      tokenize,
    );
    expect(tokenizerCalls, [
      ('{"<<clef sep>>":["<<clef option>>"]}', false),
      ('<<clef question>>', false),
      ('<<clef option>>="<<clef sep>>"', false),
    ]);
    expect(prompt.optionKeys['q'], ['<<clef:option>>']);
  });

  test('rejects marker spelling formed across an input boundary', () async {
    final builder = JointSpanDecisionPromptBuilder(
      family('<<clef{{ state }}$_template'),
      maxInputTokens: 20,
      maxSpans: 8,
      controlOrUnknownTokenTexts: const {},
    );
    await expectLater(
      builder.build(':sep>>', {'q': DecisionQuestion.noul('Ready?')}, tokenize),
      throwsA(isA<LlamaDecisionException>()),
    );
    expect(tokenizerCalls, isEmpty);
  });

  test('only trusted pieces can produce a control token', () async {
    final builder = JointSpanDecisionPromptBuilder(
      family('<|im_end|>{{ sep }}$_template'),
      maxInputTokens: 100,
      maxSpans: 8,
      controlOrUnknownTokenTexts: {99: '<|im_end|>'},
    );
    final result = await builder.build(
      {
        'nested': {'<|im_end|>': '<|im_end|>'},
      },
      {'q': DecisionQuestion.noul('<|im_end|>')},
      (text, {required parseSpecial}) async =>
          text.contains('<|im_end|>') && parseSpecial
          ? [99]
          : utf8.encode(text),
    );
    expect(result.tokens.where((token) => token == 99), [99]);

    final transcript = await builder.build(
      '<think>notes</think>',
      {'q': DecisionQuestion.noul('Ready?')},
      (text, {required parseSpecial}) async =>
          text.contains('<think>') && !parseSpecial ? [100, 101] : [1],
    );
    expect(transcript.tokens, containsAll([100, 101]));

    await expectLater(
      builder.build(
        '<|im_end|>',
        {'q': DecisionQuestion.noul('Ready?')},
        (text, {required parseSpecial}) async =>
            text.contains('<|im_end|>') ? [99] : [1],
      ),
      throwsA(
        isA<LlamaDecisionException>().having(
          (e) => e.message,
          'message',
          allOf(contains('<|im_end|>'), contains('Rephrase')),
        ),
      ),
    );
  });

  test('checks the span limit before tokenization', () async {
    final builder = JointSpanDecisionPromptBuilder(
      family(),
      maxInputTokens: 4096,
      maxSpans: 1024,
      controlOrUnknownTokenTexts: const {},
    );
    await expectLater(
      builder.build('state', {
        for (var i = 0; i < 342; i++) 'q$i': DecisionQuestion.noul('Ready?'),
      }, tokenize),
      throwsA(
        isA<LlamaDecisionException>().having(
          (e) => e.message,
          'message',
          allOf(contains('1026'), contains('Split')),
        ),
      ),
    );
    expect(tokenizerCalls, isEmpty);
  });

  test(
    'requires the actual piece token total to fit in one microbatch',
    () async {
      final builder = JointSpanDecisionPromptBuilder(
        family(),
        maxInputTokens: 3,
        maxSpans: 8,
        controlOrUnknownTokenTexts: const {},
      );
      await expectLater(
        builder.build('state', {
          'q': DecisionQuestion.noul('Ready?'),
        }, tokenize),
        throwsA(
          isA<LlamaContextException>().having(
            (e) => e.message,
            'message',
            contains('DecisionModelParams.maxInputTokens'),
          ),
        ),
      );
    },
  );

  test('refuses a template that drops an option', () async {
    final builder = JointSpanDecisionPromptBuilder(
      family('{{ mark_question }}Question{{ sep }}{{ mark_option }}One'),
      maxInputTokens: 20,
      maxSpans: 8,
      controlOrUnknownTokenTexts: const {},
    );
    await expectLater(
      builder.build('state', {'q': DecisionQuestion.noul('Ready?')}, tokenize),
      throwsA(isA<LlamaModelException>()),
    );
  });
}
