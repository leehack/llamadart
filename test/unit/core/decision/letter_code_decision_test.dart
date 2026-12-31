@TestOn('vm')
library;

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/core/decision/decision_family.dart';
import 'package:llamadart/src/core/decision/letter_code_decision.dart';
import 'package:test/test.dart';

Future<List<int>> _tokenize(String code) async => [
  code.codeUnits.fold(0, (id, unit) => id * 128 + unit),
];

void main() {
  late LetterCodeVocabulary vocabulary;
  setUp(() async => vocabulary = await LetterCodeVocabulary.load(_tokenize));

  test('keeps single-token labels in order, with a limit of 255', () async {
    final labels = await LetterCodeVocabulary.load(
      (code) async => code == 'B' || code == 'AA' ? [1, 2] : _tokenize(code),
    );
    expect(labels.codes.take(28), [
      'A',
      for (var c = 67; c <= 90; c++) String.fromCharCode(c),
      'AB',
      'AC',
      'AD',
    ]);
    expect(labels.tokenIds, hasLength(255));
    expect(labels.tokenIds[1], 67);
    expect(labels.codes, hasLength(255));
    await expectLater(
      LetterCodeVocabulary.load((code) async => code == 'A' ? [1] : []),
      throwsA(isA<LlamaModelException>()),
    );
  });

  for (final (type, template) in [
    ('vllm-d3', 'vllm_d3_systemone'),
    ('pplx-decider', 'pplx_decider_v1_systemone'),
    ('pplx-decider', 'pplx_decider_v13_systemone'),
  ]) {
    group(template, () {
      late DecisionFamily family;
      late LetterCodePromptBuilder builder;
      setUp(() {
        family = DecisionFamily.fromMetadata({
          'general.architecture': 'qwen35',
          'qwen35.decision.type': type,
          'tokenizer.chat_template.systemone': File(
            'test/fixtures/decision/$template.jinja',
          ).readAsStringSync(),
        });
        builder = LetterCodePromptBuilder(family, vocabulary);
      });

      test(
        'renders noul false first and checks truthiness before JSON encoding',
        () {
          for (final value in [null, false, 0, '', [], {}]) {
            final prompt = builder.build(
              'q',
              'state',
              NoulQuestion('Ready?', whenFalse: value, whenTrue: value),
            );
            expect(prompt.text, contains('A: No / false\nB: Yes / true'));
            expect(prompt.labelTokens, [65, 66]);
          }
          final described = builder.build(
            'q',
            'state',
            NoulQuestion(
              'Ready?',
              whenFalse: 'negative',
              whenTrue: {'explicit': true},
            ),
          );
          expect(
            described.text,
            contains('A: negative\nB: {"explicit": true}'),
          );
        },
      );

      test(
        'keeps choice order and distinguishes null, empty, zero and object',
        () {
          final prompt = builder.build(
            'q',
            'state',
            ChoiceQuestion(
              'Route?',
              criteria: {
                'z': null,
                'a': '',
                'zero': 0,
                'obj': {'x': 'été'},
                for (var i = 4; i < 30; i++) 'option_$i': null,
              },
            ),
          );
          expect(
            prompt.text,
            contains('A: z\nB: a: \nC: zero: 0\nD: obj: {"x": "été"}'),
          );
          expect(prompt.text, contains('Z: option_25\nAA: option_26'));
          expect(prompt.text, contains('AD: option_29'));
          expect(
            prompt.labelTokens.last,
            'A'.codeUnitAt(0) * 128 + 'D'.codeUnitAt(0),
          );
        },
      );

      test('renders finite JSON and supports two to ten score levels', () {
        for (final count in [2, 10]) {
          final prompt = builder.build(
            'q',
            {
              'été': [
                1.0,
                ['中'],
              ],
            },
            ScoreQuestion(
              'Rate?',
              levels: [
                {'b': 2, 'a': 1},
                null,
                ...List.filled(count - 2, 'extra'),
              ],
            ),
          );
          expect(prompt.text, contains('{"été": [1.0, ["中"]]}'));
          expect(prompt.text, contains('A: {"b": 2, "a": 1}\nB: null'));
          expect(prompt.labelTokens, hasLength(count));
        }
      });

      test('renders raw object instructions as Unicode JSON', () {
        final value = <String, Object?>{'question': '¿Se cobró dos veces?'};
        final fromJson = DecisionQuestion.fromJson({
          'type': 'noul',
          'instructions': value,
        });
        final fromConstructor = NoulQuestion(value);
        value['question'] = 'changed';
        for (final question in [fromJson, fromConstructor]) {
          expect(
            builder.build('q', 'state', question).text,
            contains('{"question": "¿Se cobró dos veces?"}'),
          );
        }
      });

      for (final (name, makeQuestion)
          in <(String, DecisionQuestion Function(Map<String, Object?>))>[
            (
              'choice constructor',
              (instructions) => ChoiceQuestion(
                instructions,
                criteria: {'first': null, 'second': null},
              ),
            ),
            (
              'choice fromJson',
              (instructions) => DecisionQuestion.fromJson({
                'type': 'choice',
                'instructions': instructions,
                'criteria': ['first', 'second'],
              }),
            ),
            (
              'score constructor',
              (instructions) =>
                  ScoreQuestion(instructions, levels: ['low', 'high']),
            ),
            (
              'score fromJson',
              (instructions) => DecisionQuestion.fromJson({
                'type': 'score',
                'instructions': instructions,
                'criteria': ['low', 'high'],
              }),
            ),
          ]) {
        test('renders raw instructions from $name', () {
          final question = makeQuestion({'question': '¿Está listo?'});
          expect(
            builder.build('q', 'state', question).text,
            contains('{"question": "¿Está listo?"}'),
          );
        });
      }

      test('copies caller-owned choice instructions before rendering', () {
        final values = ['original'];
        final instructions = <String, Object?>{'question': values};
        final question = ChoiceQuestion(
          instructions,
          criteria: {'first': null, 'second': null},
        );
        values[0] = 'changed';
        instructions['extra'] = 'changed';

        expect(
          builder.build('q', 'state', question).text,
          contains('{"question": ["original"]}'),
        );
      });

      test('uses the default question for empty JSON instructions', () {
        for (final value in [[], {}, false, 0]) {
          final question = DecisionQuestion.fromJson({
            'type': 'noul',
            'instructions': value,
          });
          expect(
            builder.build('q', 'state', question).text,
            contains('Choose the best matching option.'),
          );
        }
      });

      test('applies the family null-instructions rule', () {
        final question = DecisionQuestion.fromJson({
          'type': 'noul',
          'instructions': null,
        });
        if (type == 'vllm-d3') {
          expect(
            builder.build('q', 'state', question).text,
            contains('Choose the best matching option.'),
          );
        } else {
          expect(
            () => builder.build('q', 'state', question),
            throwsA(
              isA<LlamaDecisionException>().having(
                (e) => e.message,
                'message',
                contains('instructions'),
              ),
            ),
          );
        }
      });

      test('rejects audio instruction objects before rendering', () {
        for (final instructions in [
          {'type': 'input_audio'},
          {
            'type': 'input_audio',
            'input_audio': {'data': 'AAAA'},
          },
        ]) {
          expect(
            () => builder.build('q', 'state', NoulQuestion(instructions)),
            throwsA(
              isA<LlamaUnsupportedException>().having(
                (e) => e.message,
                'message',
                allOf(contains(type), contains('audio instructions')),
              ),
            ),
          );
        }
        expect(
          builder.build('q', 'state', NoulQuestion('input_audio')).text,
          contains('input_audio'),
        );
      });

      for (final (name, instructions, expected) in <(String, Object, String)>[
        ('another type', {'type': 'input_text'}, '{"type": "input_text"}'),
        (
          'audio nested in an object',
          {
            'payload': {'type': 'input_audio'},
          },
          '{"payload": {"type": "input_audio"}}',
        ),
        (
          'audio inside a list',
          [
            {'type': 'input_audio'},
          ],
          '[{"type": "input_audio"}]',
        ),
      ]) {
        test('accepts instructions with $name', () {
          final question = NoulQuestion(instructions);
          expect(
            builder.build('q', 'state', question).text,
            contains(expected),
          );
        });
      }

      test('validates raw instruction JSON before rendering', () {
        for (final value in [double.infinity, 'text\u0000suffix']) {
          final question = NoulQuestion({
            'question': [value],
          });
          expect(
            () => builder.build('q', 'state', question),
            throwsA(
              isA<LlamaDecisionException>().having(
                (e) => e.message,
                'message',
                contains('instructions'),
              ),
            ),
          );
        }
      });

      test('validates state before rendering', () {
        if (type == 'vllm-d3') {
          expect(
            builder.build('q', null, NoulQuestion('Ready?')).text,
            contains('(empty)'),
          );
        } else {
          expect(
            () => builder.build('q', null, NoulQuestion('Ready?')),
            throwsA(
              isA<LlamaDecisionException>().having(
                (e) => e.message,
                'message',
                contains('state'),
              ),
            ),
          );
        }
        for (final value in [
          double.nan,
          double.infinity,
          double.negativeInfinity,
          '\u0000',
        ]) {
          expect(
            () => builder.build('q', {
              'nested': [value],
            }, NoulQuestion('Ready?')),
            throwsA(isA<LlamaDecisionException>()),
          );
        }
      });

      test('rejects questions above label or score limits', () async {
        final twoCodes = await LetterCodeVocabulary.load(
          (code) async => code == 'A' || code == 'B' ? _tokenize(code) : [],
        );
        final limited = LetterCodePromptBuilder(family, twoCodes);
        for (final (target, question) in [
          (builder, ScoreQuestion('Rate?', levels: ['only'])),
          (builder, ScoreQuestion('Rate?', levels: List.filled(11, 'level'))),
          (limited, ScoreQuestion('Rate?', levels: ['low', 'mid', 'high'])),
          (
            limited,
            ChoiceQuestion(
              'Route?',
              criteria: {'x': null, 'y': null, 'z': null},
            ),
          ),
        ]) {
          expect(
            () => target.build('q', 'state', question),
            throwsA(isA<LlamaDecisionException>()),
          );
        }
      });
    });
  }

  DecisionFamily family(
    String type, [
    Map<String, String> temperatures = const {},
  ]) => DecisionFamily.fromMetadata({
    'general.architecture': 'qwen35',
    'qwen35.decision.type': type,
    'tokenizer.chat_template.systemone': '{{ state }}',
    for (final MapEntry(:key, :value) in temperatures.entries)
      'qwen35.decision.temperature.$key': value,
  });

  final d3 = family('vllm-d3');
  final pplx = family('pplx-decider');
  DecisionAnswer decode(
    DecisionFamily family,
    DecisionQuestion question,
    List<double> logits,
  ) => decodeLetterCodeAnswer(family, question, Float32List.fromList(logits));

  test(
    'noul reads P(true) and omits confidence and action from the wire answer',
    () {
      final answer = decode(d3, NoulQuestion('Ready?'), [0, 1]) as NoulAnswer;
      expect(answer.noul, closeTo(0.7310585786300049, 1e-15));
      expect(answer.confidence, answer.noul);
      expect(answer.actProbability, isNull);
      expect(answer.toJson(), {'type': 'noul', 'noul': answer.noul});
    },
  );

  test('choice keeps the first argmax and uses family-specific confidence', () {
    final question = ChoiceQuestion(
      'Route?',
      criteria: {'z': null, 'a': null, 'b': null},
    );
    final first = decode(d3, question, [1, 1, 0]) as ChoiceAnswer;
    final second = decode(pplx, question, [1, 1, 0]) as ChoiceAnswer;
    expect(first.choice, 'z');
    expect(second.choice, 'z');
    expect(first.probabilities, second.probabilities);
    expect(first.confidence, closeTo(0.07396156219170236, 1e-12));
    expect(second.confidence, closeTo(0.13347819737727729, 1e-12));
    for (final type in [d3, pplx]) {
      final answer =
          decode(type, ChoiceQuestion('Pick', criteria: {'only': null}), [4])
              as ChoiceAnswer;
      expect(answer.choice, 'only');
      expect(answer.confidence, 1.0);
    }
  });

  test(
    'score is a mean; confidence and object legend depend on the family',
    () {
      final question = ScoreQuestion(
        'Rate?',
        levels: [
          {
            'b': [
              {'z': 0, 'a': 1},
            ],
            'a': 1,
          },
          'mid',
          'high',
        ],
      );
      final first = decode(d3, question, [2, 0, 0]) as ScoreAnswer;
      final second = decode(pplx, question, [2, 0, 0]) as ScoreAnswer;
      final tail = 1 / (math.exp(2) + 2);
      expect(first.score, closeTo(3 * tail, 1e-15));
      expect(second.score, first.score);
      expect(first.confidence, closeTo(0.3941696367645886, 1e-12));
      expect(second.confidence, closeTo(1 - 4.5 * tail, 1e-15));
      expect(first.legend['0'], '{"a":1,"b":[{"a":1,"z":0}]}');
      expect(second.legend['0'], question.levels.first);
      expect(decode(pplx, question, [0, 0, 0]).confidence, 0.0);
    },
  );

  test('sorts vLLM d3 legend keys by Unicode code point at every depth', () {
    const bmp = '\uE000';
    const supplementary = '\u{10000}';
    final question = ScoreQuestion(
      'Rate?',
      levels: [
        {
          supplementary: true,
          bmp: [
            {supplementary: 2, bmp: 1},
          ],
        },
        'high',
      ],
    );
    final answer = decode(d3, question, [0, 1]) as ScoreAnswer;
    expect(
      answer.legend['0'],
      '{"$bmp":[{"$bmp":1,"$supplementary":2}],"$supplementary":true}',
    );
  });

  test('vLLM d3 legend numbers use the upstream exponent spelling', () {
    final question = ScoreQuestion(
      'Rate?',
      levels: [
        [1e20, 1e-7, 1e16, 1e15, 1e14, 1e-4],
        'high',
      ],
    );
    final answer = decode(d3, question, [0, 1]) as ScoreAnswer;
    expect(
      answer.legend['0'],
      '[1e+20,1e-07,1e+16,1e+15,100000000000000.0,0.0001]',
    );
  });

  test(
    'selects temperature by option-count bucket before the type default',
    () {
      final calibrated = family('vllm-d3', {
        'choice.2': '1.33029604',
        'choice.3_5': '2',
        'choice.6_10': '3',
        'choice.11': '4',
        'noul': '2',
      });
      for (final (count, temp) in [
        (2, 1.3302960395812988),
        (3, 2.0),
        (6, 3.0),
        (11, 4.0),
      ]) {
        final answer =
            decode(
                  calibrated,
                  ChoiceQuestion(
                    'Pick',
                    criteria: {for (var i = 0; i < count; i++) '$i': null},
                  ),
                  [1, ...List.filled(count - 1, 0.0)],
                )
                as ChoiceAnswer;
        final weight = math.exp(-1 / temp);
        expect(
          answer.probabilities['0'],
          closeTo(1 / (1 + (count - 1) * weight), 1e-15),
        );
      }
      expect(
        (decode(calibrated, NoulQuestion('Ready?'), [0, 1]) as NoulAnswer).noul,
        closeTo(1 / (1 + math.exp(-0.5)), 1e-15),
      );
      expect(
        (decode(d3, NoulQuestion('Ready?'), [0, 1]) as NoulAnswer).noul,
        closeTo(1 / (1 + math.exp(-1)), 1e-15),
      );
    },
  );

  test('rejects invalid logits and accepts a single negative infinity', () {
    final question = NoulQuestion('Ready?');
    for (final logits in <List<double>>[
      [0],
      [double.nan, 1],
      [double.infinity, 1],
      [double.negativeInfinity, double.negativeInfinity],
    ]) {
      expect(
        () => decode(pplx, question, logits),
        throwsA(isA<LlamaInferenceException>()),
      );
    }
    expect(
      (decode(pplx, question, [double.negativeInfinity, 0]) as NoulAnswer).noul,
      1.0,
    );
  });
}
