import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:dinja/dinja.dart';

import '../exceptions.dart';
import 'decision_family.dart';
import 'decision_question_impl.dart';
import 'decision_result.dart';
import 'python_json.dart';

/// The model's available single-token letter codes, in label order.
final class LetterCodeVocabulary {
  LetterCodeVocabulary._(this.codes, this.tokenIds);

  /// Prompt spellings assigned to the options.
  final List<String> codes;

  /// Vocabulary token IDs corresponding to [codes].
  final List<int> tokenIds;

  /// Tokenizes A..Z and AA..ZZ, keeping the first 255 single-token codes.
  static Future<LetterCodeVocabulary> load(
    Future<List<int>> Function(String code) tokenize,
  ) async {
    final letters = [
      for (var code = 65; code <= 90; code++) String.fromCharCode(code),
    ];
    final codes = <String>[];
    final tokenIds = <int>[];
    for (final code in [
      ...letters,
      for (final first in letters)
        for (final second in letters) '$first$second',
    ]) {
      final tokens = await tokenize(code);
      if (tokens.length != 1) continue;
      codes.add(code);
      tokenIds.add(tokens.single);
      if (codes.length == 255) break;
    }
    if (codes.length < 2) {
      throw LlamaModelException(
        'The decision GGUF vocabulary needs at least two single-token letter codes.',
      );
    }
    return LetterCodeVocabulary._(
      List.unmodifiable(codes),
      List.unmodifiable(tokenIds),
    );
  }
}

/// A rendered decision prompt and the option logits to read.
typedef LetterCodePrompt = ({String text, List<int> labelTokens});

/// Renders one independent question using the model's System One template.
final class LetterCodePromptBuilder {
  /// Compiles the GGUF template once for this vocabulary.
  LetterCodePromptBuilder(this._family, this._vocabulary)
    : _template = _compile(_family);

  final DecisionFamily _family;
  final LetterCodeVocabulary _vocabulary;
  final Template _template;

  static Template _compile(DecisionFamily family) {
    try {
      return Template(family.template);
    } catch (error) {
      throw LlamaModelException(
        'Invalid ${family.type} System One template.',
        error,
      );
    }
  }

  /// Validates and renders the question and assigns its option codes.
  LetterCodePrompt build(String id, Object? state, DecisionQuestion question) {
    _family.checkQuestion(question);
    final type = _family.type;
    final instructions = decisionInstructionValue(question);
    if (state == null && type == DecisionFamily.pplxDecider) {
      throw LlamaDecisionException(
        'pplx-decider requires a non-null state. Supply text or JSON.',
      );
    }
    if (instructions == null && type == DecisionFamily.pplxDecider) {
      throw LlamaDecisionException(
        'pplx-decider requires non-null instructions. Supply a question.',
      );
    }
    if (instructions is Map && instructions['type'] == 'input_audio') {
      throw LlamaUnsupportedException(
        '$type does not support audio instructions. Supply text or JSON.',
      );
    }
    _validateJson(instructions, 'instructions');
    final count = question.optionCount;
    final available = _vocabulary.codes.length;
    if (question is ScoreQuestion) {
      final maxLevels = math.min(10, available);
      if (count < 2 || count > maxLevels) {
        throw LlamaDecisionException(
          '$type score questions need 2 to $maxLevels levels (got $count).',
        );
      }
    } else if (count > available) {
      throw LlamaDecisionException(
        '$type supports at most $available options (got $count).',
      );
    }

    final criteria = switch (question) {
      ChoiceQuestion(:final criteria) => criteria,
      ScoreQuestion(:final levels) => {
        for (final (index, level) in levels.indexed) '$index': level,
      },
      NoulQuestion(:final whenTrue, :final whenFalse) => {
        'false': whenFalse,
        'true': whenTrue,
      },
    };
    final options = [
      for (final (index, MapEntry(:key, :value)) in criteria.entries.indexed)
        {
          'key': _templateText(key, 'criteria key'),
          'label': _vocabulary.codes[index],
          'description': _description(value, question.type),
        },
    ];
    final inputs = {
      'id': _templateText(id, 'question id'),
      'type': question.type.name,
      'state': _templateText(state, 'state'),
      'instructions': instructions,
      'options': options,
      'images': <String>[],
    };
    final String text;
    try {
      text = _template.render(inputs);
    } catch (error) {
      throw LlamaModelException(
        'Could not render the $type System One template.',
        error,
      );
    }
    return (text: text, labelTokens: _vocabulary.tokenIds.sublist(0, count));
  }
}

Object? _description(Object? value, DecisionQuestionType type) {
  // Test Jinja truthiness on the JSON value before converting it to text.
  if (type == DecisionQuestionType.noul && !_isJinjaTruthy(value)) return null;
  return _templateText(value, 'option description');
}

bool _isJinjaTruthy(Object? value) => switch (value) {
  null || false || 0 || '' => false,
  List() => value.isNotEmpty,
  Map() => value.isNotEmpty,
  _ => true,
};

Object? _templateText(Object? value, String field) {
  _validateJson(value, field);
  // Older dinja versions use different float spelling in the tojson filter.
  return switch (value) {
    null || String() => value,
    _ => pythonJsonDumps(value),
  };
}

void _validateJson(Object? value, String field) {
  switch (value) {
    case String() when value.contains('\u0000'):
      throw LlamaDecisionException('Decision $field cannot contain U+0000.');
    case num() when !value.isFinite:
      throw LlamaDecisionException(
        'Decision $field must contain only finite numbers.',
      );
    case List():
      for (final item in value) {
        _validateJson(item, field);
      }
    case Map():
      for (final MapEntry(:key, :value) in value.entries) {
        _validateJson(key, field);
        _validateJson(value, field);
      }
  }
}

/// Interprets the single-token option logits in prompt order.
DecisionAnswer decodeLetterCodeAnswer(
  DecisionFamily family,
  DecisionQuestion question,
  Float32List logits,
) {
  if (logits.length != question.optionCount || logits.isEmpty) {
    throw LlamaInferenceException(
      '${family.type} backend returned the wrong number of logits.',
    );
  }
  if (logits.any((logit) => logit.isNaN || logit == double.infinity)) {
    throw LlamaInferenceException(
      '${family.type} label logit is NaN or positive infinity.',
    );
  }
  final maxLogit = logits.reduce(math.max);
  if (maxLogit == double.negativeInfinity) {
    throw LlamaInferenceException(
      '${family.type} returned no finite label logits.',
    );
  }
  final temperature = decisionFamilyTemperature(
    question.type,
    math.max(2, question.optionCount),
    family.temperatures,
    family.type,
  );
  final weights = [
    for (final logit in logits) math.exp((logit - maxLogit) / temperature),
  ];
  final total = weights.fold(0.0, (sum, weight) => sum + weight);
  final probabilities = [for (final weight in weights) weight / total];
  if (question is NoulQuestion) {
    final noul = probabilities[1];
    return NoulAnswer(
      noul: noul,
      confidence: math.max(noul, 1 - noul),
      actProbability: null,
    );
  }

  final vllmD3 = family.type == DecisionFamily.vllmD3;
  final mode = probabilities.indexOf(probabilities.reduce(math.max));
  final count = probabilities.length;
  if (question is ChoiceQuestion) {
    final uniform = 1 / count;
    final confidence = vllmD3
        ? _entropyConfidence(probabilities)
        : count == 1
        ? 1.0
        : math.max(0.0, (probabilities[mode] - uniform) / (1 - uniform));
    return ChoiceAnswer(
      choice: question.criteria.keys.elementAt(mode),
      probabilities: Map.fromIterables(question.criteria.keys, probabilities),
      confidence: confidence,
      actProbability: null,
    );
  }

  final levels = (question as ScoreQuestion).levels;
  var expected = 0.0;
  var distance = 0.0;
  var uniformDistance = 0.0;
  final center = (count - 1) / 2;
  for (final (i, probability) in probabilities.indexed) {
    expected += i * probability;
    distance += (i - mode).abs() * probability;
    uniformDistance += (i - center).abs() / count;
  }
  return ScoreAnswer(
    score: expected,
    legend: {
      for (final (i, level) in levels.indexed)
        '$i': vllmD3 && level is! String ? _compactSortedJson(level) : level,
    },
    probabilities: {
      for (final (i, probability) in probabilities.indexed) '$i': probability,
    },
    confidence: vllmD3
        ? _entropyConfidence(probabilities)
        : math.max(0.0, 1 - distance / uniformDistance),
    actProbability: null,
  );
}

double _entropyConfidence(List<double> probabilities) {
  if (probabilities.length < 2) return 1.0;
  var entropy = 0.0;
  for (final p in probabilities) {
    if (p > 0) entropy -= p * math.log(p);
  }
  return (1 - entropy / math.log(probabilities.length)).clamp(0.0, 1.0);
}

String _compactSortedJson(Object? value) {
  switch (value) {
    case Map():
      final keys = value.keys.cast<String>().toList()..sort(_compareCodePoints);
      final entries = [
        for (final key in keys)
          '${jsonEncode(key)}:${_compactSortedJson(value[key])}',
      ];
      return '{${entries.join(',')}}';
    case List():
      return '[${value.map(_compactSortedJson).join(',')}]';
    // llama.cpp's JSON serializer uses at most 15 digits before the decimal.
    case double() when value.abs() >= 1e15:
      return value.toStringAsExponential();
    case double():
      return pythonJsonDumps(value);
    default:
      return jsonEncode(value);
  }
}

int _compareCodePoints(String first, String second) {
  final a = first.runes.iterator;
  final b = second.runes.iterator;
  while (a.moveNext()) {
    if (!b.moveNext()) return 1;
    final order = a.current.compareTo(b.current);
    if (order != 0) return order;
  }
  return b.moveNext() ? -1 : 0;
}
