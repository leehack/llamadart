import 'dart:math' as math;

import 'package:dinja/dinja.dart';

import '../../backends/backend.dart';
import '../exceptions.dart';
import 'decision_family.dart';
import 'decision_question_impl.dart';
import 'python_json.dart';

/// Tokenizes a prompt segment without adding boundary tokens.
typedef NemotronDecisionTokenizer =
    Future<List<int>> Function(String text, {required bool parseSpecial});

/// A Nemotron prompt before tokenization, with input provenance preserved.
typedef NemotronDecisionPrompt = ({
  JinjaString first,
  JinjaString? question,
  List<int> labelTokens,
});

/// Renders Nemotron's JSON prompt and keeps its trained token boundaries.
final class NemotronDecisionPromptBuilder {
  NemotronDecisionPromptBuilder._(
    this._family,
    this._template,
    this._labels,
    this._labelTokens,
    this._maskTokenId,
    this.maxInputTokens,
    this._limitedByTraining,
    this._controlOrUnknownTokenTexts,
  );

  /// Maximum number of tokens that can be evaluated in one decision pass.
  final int maxInputTokens;
  final bool _limitedByTraining;
  final DecisionFamily _family;
  final Template _template;
  final List<String> _labels;
  final List<int> _labelTokens;
  final int _maskTokenId;
  final Map<int, String> _controlOrUnknownTokenTexts;

  /// Validates framing and tokenizes the model's decision labels once.
  static Future<NemotronDecisionPromptBuilder> load(
    DecisionFamily family,
    BackendDecisionLogitsInfo info,
    NemotronDecisionTokenizer tokenize,
  ) async {
    final mask = info.maskTokenId;
    if (mask == null || mask < 0 || mask >= info.vocabSize) {
      throw LlamaModelException(
        'The Nemotron decision GGUF needs a mask token.',
      );
    }
    final stateEnd = family.stateEndTokenId;
    if (stateEnd != null &&
        (stateEnd < 0 || stateEnd >= info.vocabSize || stateEnd == mask)) {
      throw LlamaModelException(
        'The Nemotron decision GGUF has an invalid state-end token.',
      );
    }
    if (info.decisionLabels.length < 2) {
      throw LlamaModelException(
        'The Nemotron decision GGUF needs at least two labels.',
      );
    }
    final ids = <int>{};
    for (final label in info.decisionLabels) {
      final tokens = await tokenize(label, parseSpecial: false);
      if (tokens.length != 1 || !ids.add(tokens.single)) {
        throw LlamaModelException(
          'Nemotron decision labels must be distinct single tokens.',
        );
      }
    }
    final maxInputTokens = math.min(
      info.maxTrainContextTokens,
      info.maxPromptTokens,
    );
    if (maxInputTokens <= 0) {
      throw LlamaModelException(
        'The Nemotron decision GGUF has no usable context length.',
      );
    }
    final Template template;
    try {
      template = Template(family.template);
    } catch (error) {
      throw LlamaModelException('Invalid Nemotron System One template.', error);
    }
    return NemotronDecisionPromptBuilder._(
      family,
      template,
      List.unmodifiable(info.decisionLabels),
      List.unmodifiable(ids),
      mask,
      maxInputTokens,
      info.maxTrainContextTokens <= info.maxPromptTokens,
      Map.unmodifiable(info.controlOrUnknownTokenTexts),
    );
  }

  /// Validates the question and renders its prompt in one or two parts.
  NemotronDecisionPrompt build(
    String id,
    Object? state,
    DecisionQuestion question,
  ) {
    _family.checkQuestion(question);
    final instructions = decisionInstructionValue(question);
    if (instructions is Map && instructions['type'] == 'input_audio') {
      throw LlamaUnsupportedException(
        'Nemotron decision models accept text or JSON instructions.',
      );
    }
    if (id.isEmpty) {
      throw LlamaDecisionException('Decision question ids must be non-empty.');
    }
    validateDecisionJson(state, 'state');
    validateDecisionJson(instructions, 'instructions');
    final count = question.optionCount;
    if (count < 2 || count > _labels.length) {
      throw LlamaDecisionException(
        'Nemotron ${question.type.name} questions need 2 to ${_labels.length} options (got $count).',
      );
    }
    final criteria = switch (question) {
      ChoiceQuestion(:final criteria) => criteria,
      ScoreQuestion(:final levels) => {
        for (final (index, level) in levels.indexed) '$index': level,
      },
      NoulQuestion(:final whenTrue, :final whenFalse) => {
        'false': whenFalse ?? 'No, the condition does not hold.',
        'true': whenTrue ?? 'Yes, the condition holds.',
      },
    };
    final options = <Map<String, Object?>>[];
    for (final (index, MapEntry(:key, :value)) in criteria.entries.indexed) {
      if (key.isEmpty) {
        throw LlamaDecisionException(
          'Nemotron decision option keys must be non-empty.',
        );
      }
      validateDecisionJson(key, 'option key');
      validateDecisionJson(value, 'option description');
      options.add({'code': _labels[index], 'label': key, 'meaning': value});
    }
    final stateJson = pythonJsonDumps({'state': state});
    final suffixJson = pythonJsonDumps({
      'question': instructions,
      'options': options,
    });
    final prefix = stateJson.substring(0, stateJson.length - 1);
    final suffix = ', ${suffixJson.substring(1)}';
    final split = _family.stateEndTokenId != null;
    return (
      first: split
          ? _render('state', prefix)
          : _render('full', prefix + suffix),
      question: split ? _render('question', suffix) : null,
      labelTokens: _labelTokens.sublist(0, count),
    );
  }

  JinjaString _render(String part, String content) {
    try {
      return _template.renderJinjaResult({
        // The input is already JSON-escaped. Keep its provenance for tokenization.
        'decision_content': JinjaString.user(
          content.replaceAll('\u{F0000}', '').replaceAll('\u{F0001}', ''),
        ).markSafe(),
        'decision_part': part,
      });
    } catch (error) {
      throw LlamaModelException(
        'Could not render the Nemotron System One template.',
        error,
      );
    }
  }

  /// Tokenizes template segments and re-encodes control spellings in input.
  Future<List<int>> tokenize(
    NemotronDecisionPrompt prompt,
    NemotronDecisionTokenizer tokenize,
  ) async {
    final tokens = <int>[];
    Future<void> append(JinjaString rendered) async {
      for (final part in rendered.parts) {
        if (part.val.isEmpty) continue;
        final ids = await tokenize(part.val, parseSpecial: true);
        for (final id in ids) {
          final spelling = part.isInput
              ? _controlOrUnknownTokenTexts[id]
              : null;
          if (spelling == null) {
            tokens.add(id);
          } else {
            tokens.addAll(await tokenize(spelling, parseSpecial: false));
          }
        }
      }
    }

    await append(prompt.first);
    final stateEnd = _family.stateEndTokenId;
    if (stateEnd != null) {
      tokens.add(stateEnd);
      await append(prompt.question!);
      if (tokens.where((token) => token == stateEnd).length != 1) {
        throw LlamaModelException(
          'A Nemotron prompt requires exactly one state-end token.',
        );
      }
    }
    if (tokens.isEmpty ||
        tokens.last != _maskTokenId ||
        tokens.where((token) => token == _maskTokenId).length != 1) {
      throw LlamaModelException(
        'A Nemotron prompt requires exactly one trailing mask token.',
      );
    }
    if (tokens.length > maxInputTokens) {
      final limit = _limitedByTraining
          ? 'This exceeds the model’s trained context length of $maxInputTokens tokens.'
          : 'The context accepts $maxInputTokens tokens. '
                'Increase DecisionModelParams.maxInputTokens.';
      throw LlamaContextException(
        'Nemotron needs ${tokens.length} prompt tokens in one batch. $limit',
      );
    }
    return tokens;
  }
}
