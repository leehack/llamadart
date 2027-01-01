import 'dart:typed_data';

import 'package:llamadart/backend.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/core/decision/decision_family.dart';
import 'package:llamadart/src/core/decision/nemotron_decision.dart';
import 'package:llamadart/src/core/decision/letter_code_decision.dart';
import 'package:test/test.dart';

const _template =
    "{% if decision_part != 'question' %}<B>{% endif %}"
    "{{ decision_content }}{% if decision_part != 'state' %}<M>{% endif %}";

DecisionFamily _family({
  int? stateEnd = 21,
  String template = _template,
  bool scoreBias = false,
}) => DecisionFamily.fromMetadata({
  'general.architecture': 'mistral3',
  'mistral3.decision.type': 'nvidia-nemotron-decision',
  if (stateEnd != null) 'mistral3.decision.state_end_token_id': '$stateEnd',
  'tokenizer.chat_template.systemone': template,
  if (scoreBias) 'mistral3.decision.score_bias.2.0': '0.5',
});

BackendDecisionLogitsInfo _info({
  List<String> labels = const [
    'A',
    'B',
    'C',
    'D',
    'E',
    'F',
    'G',
    'H',
    'I',
    'J',
    'K',
    'L',
  ],
  int? mask = 33,
  int limit = 32,
}) => BackendDecisionLogitsInfo(
  isSupported: true,
  supportsDecisionLabels: true,
  decisionLabels: labels,
  maskTokenId: mask,
  vocabSize: 128,
  maxTrainContextTokens: limit,
  maxPromptTokens: 64,
  controlOrUnknownTokenTexts: {21: '<S>', 33: '<M>', 34: '<U>'},
);

Future<List<int>> _label(String text, {required bool parseSpecial}) async {
  expect(parseSpecial, isFalse);
  return text.codeUnits;
}

void main() {
  test(
    'preserves prompt boundaries, strips private markers and re-encodes only input control tokens',
    () async {
      final builder = await NemotronDecisionPromptBuilder.load(
        _family(),
        _info(),
        _label,
      );
      final prompt = builder.build('q', {
        'z': '<S>\u{F0000}<M>\u{F0001}<U>',
        'a': 1e-5,
      }, NoulQuestion('Ready?'));
      final calls = <(String, bool)>[];
      final tokens = await builder.tokenize(prompt, (
        text, {
        required parseSpecial,
      }) async {
        calls.add((text, parseSpecial));
        if (!parseSpecial) return [42];
        if (text == '<B>') return [22];
        if (text == '<M>') return [33];
        if (text.startsWith('{"state"')) return [7, 21, 33, 34, 8];
        return [9];
      });
      expect(calls, [
        ('<B>', true),
        ('{"state": {"z": "<S><M><U>", "a": 1e-05}', true),
        ('<S>', false),
        ('<M>', false),
        ('<U>', false),
        (
          ', "question": "Ready?", "options": [{"code": "A", "label": "false", "meaning": "No, the condition does not hold."}, {"code": "B", "label": "true", "meaning": "Yes, the condition holds."}]}',
          true,
        ),
        ('<M>', true),
      ]);
      expect(tokens, [22, 7, 42, 42, 42, 8, 21, 9, 33]);
      expect(prompt.labelTokens, [65, 66]);
    },
  );

  test(
    'allows 12 score levels and renders the optional single full part',
    () async {
      final builder = await NemotronDecisionPromptBuilder.load(
        _family(stateEnd: null),
        _info(),
        _label,
      );
      final prompt = builder.build(
        'q',
        null,
        ScoreQuestion('Rate', levels: List.filled(12, 'x')),
      );
      final parts = <String>[];
      final tokens = await builder.tokenize(prompt, (
        text, {
        required parseSpecial,
      }) async {
        parts.add(text);
        return text == '<M>' ? [33] : [42];
      });
      expect(parts, hasLength(3));
      expect(parts[1], startsWith('{"state": null, "question": "Rate",'));
      expect(
        parts[1],
        contains('{"code": "L", "label": "11", "meaning": "x"}'),
      );
      expect(tokens, [42, 42, 33]);
      expect(prompt.labelTokens, 'ABCDEFGHIJKL'.codeUnits);
    },
  );

  test('rejects invalid model labels and framing', () async {
    for (final (family, info) in [
      (_family(), _info(labels: ['A'])),
      (_family(), _info(labels: ['A', 'A'])),
      (_family(), _info(labels: ['A', 'AA'])),
      (_family(), _info(mask: null)),
      (_family(), _info(mask: 128)),
      (_family(stateEnd: 33), _info()),
      (_family(stateEnd: 128), _info()),
    ]) {
      await expectLater(
        NemotronDecisionPromptBuilder.load(family, info, _label),
        throwsA(isA<LlamaModelException>()),
      );
    }
  });

  test(
    'rejects unsupported input and uses the smaller context limit',
    () async {
      final builder = await NemotronDecisionPromptBuilder.load(
        _family(),
        _info(limit: 9),
        _label,
      );
      expect(builder.maxInputTokens, 9);
      for (final (state, question) in [
        ({'bad': double.infinity}, NoulQuestion('?')),
        ('\u0000', NoulQuestion('?')),
        ('ok', NoulQuestion({'type': 'input_audio'})),
        ('ok', ChoiceQuestion('?', criteria: {'only': null})),
        ('ok', ChoiceQuestion('?', criteria: {'': null, 'other': null})),
      ]) {
        expect(
          () => builder.build('q', state, question),
          throwsA(
            anyOf(
              isA<LlamaDecisionException>(),
              isA<LlamaUnsupportedException>(),
            ),
          ),
        );
      }
      final prompt = builder.build('q', null, NoulQuestion('?'));
      await expectLater(
        builder.tokenize(
          prompt,
          (text, {required parseSpecial}) async =>
              text == '<M>' ? [33] : [1, 2, 3],
        ),
        throwsA(isA<LlamaContextException>()),
      );
    },
  );

  test(
    'rejects extra state-end tokens and missing, duplicate or misplaced masks',
    () async {
      final builder = await NemotronDecisionPromptBuilder.load(
        _family(),
        _info(),
        _label,
      );
      final prompt = builder.build('q', null, NoulQuestion('?'));
      for (final (prefix, suffix, message) in [
        ([21], [33], 'state-end'),
        ([22], <int>[], 'trailing mask'),
        ([22], [33, 33], 'trailing mask'),
        ([22], [33, 42], 'trailing mask'),
      ]) {
        await expectLater(
          builder.tokenize(prompt, (text, {required parseSpecial}) async {
            if (text == '<B>') return prefix;
            if (text == '<M>') return suffix;
            return [42];
          }),
          throwsA(
            isA<LlamaModelException>().having(
              (error) => error.message,
              'message',
              contains(message),
            ),
          ),
        );
      }
    },
  );

  test('rejects more choices than the label count', () async {
    final builder = await NemotronDecisionPromptBuilder.load(
      _family(),
      _info(labels: ['A', 'B']),
      _label,
    );
    final question = ChoiceQuestion(
      'Pick?',
      criteria: {'a': null, 'b': null, 'c': null},
    );
    expect(
      () => builder.build('q', null, question),
      throwsA(
        isA<LlamaDecisionException>().having(
          (error) => error.message,
          'message',
          contains('2 to 2'),
        ),
      ),
    );
  });

  test('rejects scores requiring a bias table but accepts choice', () async {
    final builder = await NemotronDecisionPromptBuilder.load(
      _family(scoreBias: true),
      _info(),
      _label,
    );
    expect(
      () => builder.build(
        'q',
        null,
        ScoreQuestion('Rate?', levels: ['low', 'high']),
      ),
      throwsA(
        isA<LlamaUnsupportedException>().having(
          (error) => error.message,
          'message',
          contains('score_bias'),
        ),
      ),
    );
    expect(
      builder
          .build(
            'q',
            null,
            ChoiceQuestion('Pick?', criteria: {'a': null, 'b': null}),
          )
          .labelTokens,
      [65, 66],
    );
  });

  test('explains whether a longer Nemotron prompt can fit', () async {
    for (final (trainingLimit, message) in [
      (32, 'trained context length of 32'),
      (64, 'trained context length of 64'),
      (128, 'Increase DecisionModelParams.maxInputTokens'),
    ]) {
      final builder = await NemotronDecisionPromptBuilder.load(
        _family(),
        _info(limit: trainingLimit),
        _label,
      );
      final prompt = builder.build('q', null, NoulQuestion('?'));
      await expectLater(
        builder.tokenize(
          prompt,
          (text, {required parseSpecial}) async =>
              text == '<M>' ? [33] : List.filled(32, 42),
        ),
        throwsA(
          isA<LlamaContextException>().having(
            (error) => error.message,
            'message',
            contains(message),
          ),
        ),
      );
    }
  });

  test('uses TypeSafe confidence for Nemotron choices and scores', () {
    final family = _family();
    final logits = Float32List.fromList([
      0,
      1.3862943611198906,
      0.6931471805599453,
    ]);
    final choice =
        decodeLetterCodeAnswer(
              family,
              ChoiceQuestion(
                'Pick?',
                criteria: {'a': null, 'b': null, 'c': null},
              ),
              logits,
            )
            as ChoiceAnswer;
    final score =
        decodeLetterCodeAnswer(
              family,
              ScoreQuestion('Rate?', levels: ['a', 'b', 'c']),
              logits,
            )
            as ScoreAnswer;
    expect(choice.choice, 'b');
    expect(choice.confidence, closeTo(5 / 14, 1e-7));
    expect(score.score, closeTo(8 / 7, 1e-7));
    expect(score.confidence, closeTo(5 / 14, 1e-7));
    final noul = decodeLetterCodeAnswer(
      family,
      NoulQuestion('Ready?'),
      Float32List.fromList([1.3862943611198906, 0]),
    );
    expect(noul.confidence, closeTo(0.8, 1e-7));
  });
}
