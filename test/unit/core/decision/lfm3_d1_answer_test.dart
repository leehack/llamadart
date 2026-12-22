import 'dart:math' as math;
import 'dart:typed_data';

import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/core/decision/lfm3_d1_answer.dart';
import 'package:test/test.dart';

void main() {
  test('uses bucket, type and unit temperatures in order', () {
    const temperatures = {
      'choice.2': 1.3373984,
      'choice.3_5': 2.0,
      'choice.6_10': 3.0,
      'choice.11': 4.0,
      'choice': 5.0,
    };
    for (final (count, expected) in [
      (1, 5.0),
      (2, 1.3373984098434448),
      (3, 2.0),
      (5, 2.0),
      (6, 3.0),
      (10, 3.0),
      (11, 4.0),
      (30, 4.0),
    ]) {
      final question = DecisionQuestion.choice(
        'Choose',
        criteria: {for (var i = 0; i < count; i++) '$i': null},
      );
      expect(lfm3D1Temperature(question, temperatures), expected);
    }
    expect(lfm3D1Temperature(DecisionQuestion.noul('Ready?'), temperatures), 1);
  });

  test(
    'softmax takes the largest logit per group, with calibrated temperature',
    () {
      final answer =
          decodeLfm3D1Answer(
                DecisionQuestion.choice(
                  'Choose',
                  criteria: {'a': null, 'b': null},
                ),
                [
                  [1, 2],
                  [3, 4],
                ],
                Float32List.fromList([-5, 2, 0, -3]),
                {'choice': 2},
              )
              as ChoiceAnswer;
      expect(answer.choice, 'a');
      expect(answer.confidence, closeTo(1 / (1 + math.exp(-1)), 1e-12));
      expect(answer.probabilities['b'], closeTo(1 - answer.confidence, 1e-12));
      expect(answer.actProbability, isNull);
    },
  );

  test('uses a median score and maximum-probability confidence', () {
    final answer =
        decodeLfm3D1Answer(
              DecisionQuestion.score('Rate', levels: ['low', 'middle', 'high']),
              [
                [0],
                [1],
                [2],
              ],
              Float32List.fromList([0, -1, -2]),
              {},
            )
            as ScoreAnswer;
    expect(answer.score, 0);
    expect(answer.legend, {'0': 'low', '1': 'middle', '2': 'high'});
    expect(answer.confidence, answer.probabilities['0']);
    expect(lfm3D1Median([0.125, 0.375, 0.5]), 1);
    expect(lfm3D1Median([0.1, 0.1, 0.1]), 2);
  });

  test('noul uses the true-first group and reports Dart confidence', () {
    final answer =
        decodeLfm3D1Answer(
              DecisionQuestion.noul('Ready?'),
              [
                [3, 4],
                [1],
              ],
              Float32List.fromList([-1, -2, 1]),
              {},
            )
            as NoulAnswer;
    expect(answer.noul, closeTo(1 / (1 + math.exp(2)), 1e-12));
    expect(answer.confidence, 1 - answer.noul);
    expect(answer.actProbability, isNull);
  });

  test('rejects invalid logits and accepts a masked label', () {
    DecisionAnswer decode(List<double> logits) => decodeLfm3D1Answer(
      DecisionQuestion.noul('Ready?'),
      [
        [0],
        [1],
      ],
      Float32List.fromList(logits),
      {},
    );
    for (final invalid in [
      [double.nan, 0.0],
      [0.0, double.infinity],
      [double.negativeInfinity, double.negativeInfinity],
      [0.0],
    ]) {
      expect(() => decode(invalid), throwsA(isA<LlamaInferenceException>()));
    }
    expect((decode([0, double.negativeInfinity]) as NoulAnswer).noul, 1);
  });
}
