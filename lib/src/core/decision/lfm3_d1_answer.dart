import 'dart:math' as math;
import 'dart:typed_data';

import '../exceptions.dart';
import 'decision_question.dart';
import 'decision_result.dart';

/// Selects upstream's option-count bucket and rounds as GGUF's strtof does.
double lfm3D1Temperature(
  DecisionQuestion question,
  Map<String, double> temperatures,
) {
  final bucket = switch (question.optionCount) {
    2 => '2',
    >= 3 && <= 5 => '3_5',
    >= 6 && <= 10 => '6_10',
    >= 11 => '11',
    _ => null,
  };
  final type = question.type.name;
  final value = temperatures['$type.$bucket'] ?? temperatures[type] ?? 1.0;
  final rounded = Float32List.fromList([value]).single;
  if (!rounded.isFinite || rounded <= 0) {
    throw LlamaModelException(
      'LFM3 d1 $type temperature is outside the float32 range.',
    );
  }
  return rounded;
}

/// Decodes label logits returned in flattened group order.
DecisionAnswer decodeLfm3D1Answer(
  DecisionQuestion question,
  List<List<int>> labelGroups,
  Float32List logits,
  Map<String, double> temperatures,
) {
  if (logits.length !=
      labelGroups.fold(0, (count, group) => count + group.length)) {
    throw LlamaInferenceException(
      'LFM3 d1 backend returned the wrong number of logits.',
    );
  }
  var index = 0;
  final scores = <double>[];
  for (final group in labelGroups) {
    var maximum = double.negativeInfinity;
    for (var i = 0; i < group.length; i++) {
      final logit = logits[index++];
      if (logit.isNaN || logit == double.infinity) {
        throw LlamaInferenceException(
          'LFM3 d1 label logit is NaN or positive infinity.',
        );
      }
      maximum = math.max(maximum, logit);
    }
    scores.add(maximum);
  }
  final maximum = scores.reduce(math.max);
  if (maximum == double.negativeInfinity) {
    throw LlamaInferenceException('LFM3 d1 returned no finite label logits.');
  }
  final temperature = lfm3D1Temperature(question, temperatures);
  final weights = [
    for (final score in scores) math.exp((score - maximum) / temperature),
  ];
  final total = weights.fold(0.0, (sum, weight) => sum + weight);
  final probabilities = [for (final weight in weights) weight / total];
  final confidence = probabilities.reduce(math.max);
  return switch (question) {
    NoulQuestion() => NoulAnswer(
      noul: probabilities.first,
      confidence: math.max(probabilities.first, 1 - probabilities.first),
      actProbability: null,
    ),
    ChoiceQuestion(:final criteria) => ChoiceAnswer(
      choice: criteria.keys.elementAt(probabilities.indexOf(confidence)),
      probabilities: Map.fromIterables(criteria.keys, probabilities),
      confidence: confidence,
      actProbability: null,
    ),
    ScoreQuestion(:final levels) => ScoreAnswer(
      score: lfm3D1Median(probabilities).toDouble(),
      legend: {for (final (i, level) in levels.indexed) '$i': level},
      probabilities: {
        for (final (i, probability) in probabilities.indexed) '$i': probability,
      },
      confidence: confidence,
      actProbability: null,
    ),
  };
}

/// The first level whose cumulative probability reaches one half.
int lfm3D1Median(List<double> probabilities) {
  var cumulative = 0.0;
  for (final (level, probability) in probabilities.indexed) {
    cumulative += probability;
    if (cumulative >= 0.5) return level;
  }
  return probabilities.length - 1;
}
