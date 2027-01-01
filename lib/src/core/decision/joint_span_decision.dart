import 'dart:typed_data';

import 'package:dinja/dinja.dart';

import '../exceptions.dart';
import 'decision_family.dart';
import 'decision_question_impl.dart';
import 'decision_result.dart';
import 'letter_code_decision.dart';

const _sep = '<<clef:sep>>';
const _question = '<<clef:question>>';
const _option = '<<clef:option>>';

// Wire values of llama_dart_pool_span_type.
const _noulSpan = 1;
const _choiceSpan = 2;
const _scoreSpan = 3;
const _optionSpan = 4;

/// A complete Clef sequence, with one positive span per question and option.
typedef JointSpanPrompt = ({
  Int32List tokens,
  Int32List tokenSpans,
  Int32List spanTypes,
  Map<String, List<String>> optionKeys,
});

/// Renders and tokenizes the pieces of a single Clef System One request.
final class JointSpanDecisionPromptBuilder {
  /// Compiles the GGUF's System One template.
  JointSpanDecisionPromptBuilder(
    this._family, {
    required this.maxInputTokens,
    required this.maxSpans,
    required this.controlOrUnknownTokenTexts,
  }) : _template = _compile(_family.template);

  final DecisionFamily _family;
  final Template _template;

  /// Maximum tokens in one context, batch and microbatch.
  final int maxInputTokens;

  /// Maximum number of question and option spans in one microbatch.
  final int maxSpans;

  /// Spellings that literal input must not emit as control or unknown IDs.
  final Map<int, String> controlOrUnknownTokenTexts;

  static Template _compile(String source) {
    try {
      return Template(source);
    } catch (error) {
      throw LlamaModelException('Invalid Clef System One template.', error);
    }
  }

  /// Validates and prepares the single sequence that evaluates all questions.
  Future<JointSpanPrompt> build(
    Object? state,
    Map<String, DecisionQuestion> questions,
    Future<List<int>> Function(String, {required bool parseSpecial}) tokenize,
  ) async {
    if (state == null) {
      throw LlamaDecisionException('Clef requires a non-null state.');
    }
    validateDecisionJson(state, 'state');
    final spanCount = questions.values.fold(
      0,
      (count, question) => count + 1 + question.optionCount,
    );
    if (spanCount > maxSpans) {
      throw LlamaDecisionException(
        'Clef needs $spanCount question and option spans in one microbatch, '
        'which accepts $maxSpans. Split the questions into separate requests.',
      );
    }
    final prepared = <Map<String, Object?>>[];
    final spanTypes = <int>[];
    final optionKeys = <String, List<String>>{};
    for (final MapEntry(key: id, value: question) in questions.entries) {
      _family.checkQuestion(question);
      final instructions = decisionInstructionValue(question);
      if (instructions == null) {
        throw LlamaDecisionException('Clef requires non-null instructions.');
      }
      if (instructions is Map && instructions['type'] == 'input_audio') {
        throw LlamaUnsupportedException(
          'Clef-Flash accepts text or JSON instructions.',
        );
      }
      validateDecisionJson(id, 'question id');
      validateDecisionJson(instructions, 'instructions');
      final Map<String, Object?> criteria;
      final int role;
      switch (question) {
        case ChoiceQuestion(:final criteria):
          if (criteria.isEmpty || criteria.length > 255) {
            throw LlamaDecisionException(
              'Clef choice questions need 1 to 255 options.',
            );
          }
          final keys = criteria.keys.toList()..sort(compareDecisionCodePoints);
          prepared.add(
            _questionInput(id, question, instructions, {
              for (final key in keys) key: criteria[key],
            }),
          );
          optionKeys[id] = keys;
          spanTypes
            ..add(_choiceSpan)
            ..addAll(List.filled(keys.length, _optionSpan));
          continue;
        case ScoreQuestion(:final levels):
          if (levels.length < 2 || levels.length > 10) {
            throw LlamaDecisionException(
              'Clef score questions need 2 to 10 levels.',
            );
          }
          criteria = {for (final (i, level) in levels.indexed) '$i': level};
          role = _scoreSpan;
        case NoulQuestion(:final whenTrue, :final whenFalse):
          criteria = {'true': whenTrue, 'false': whenFalse};
          role = _noulSpan;
      }
      prepared.add(_questionInput(id, question, instructions, criteria));
      optionKeys[id] = criteria.keys.toList();
      spanTypes
        ..add(role)
        ..addAll(List.filled(criteria.length, _optionSpan));
    }
    final rendered = _render(state, prepared);
    final inputRanges = <(int, int)>[];
    final plain = StringBuffer();
    var offset = 0;
    for (final part in rendered.parts) {
      final value = part.isInput ? _restoreInput(part.val) : part.val;
      plain.write(value);
      final end = offset + value.length;
      if (part.isInput && end > offset) inputRanges.add((offset, end));
      offset = end;
    }
    bool hasInput(int start, int end) {
      var low = 0;
      var high = inputRanges.length;
      while (low < high) {
        final middle = (low + high) ~/ 2;
        if (inputRanges[middle].$2 <= start) {
          low = middle + 1;
        } else {
          high = middle;
        }
      }
      return low < inputRanges.length && inputRanges[low].$1 < end;
    }

    final text = plain.toString();
    for (final match in RegExp(r'<<clef:').allMatches(text)) {
      final marker = [
        _sep,
        _question,
        _option,
      ].where((marker) => text.startsWith(marker, match.start)).firstOrNull;
      if (marker == null ||
          hasInput(match.start, match.start + marker.length)) {
        final spelling = marker ?? match[0];
        throw LlamaDecisionException(
          'Clef input formed prompt marker "$spelling". Write "<<clef " '
          'in place of "<<clef:" to include it as plain text.',
        );
      }
    }
    final tokens = <int>[];
    final tokenSpans = <int>[];
    var span = 0;
    offset = 0;
    for (var piece in text.split(_sep)) {
      final end = offset + piece.length;
      final isQuestion = piece.startsWith(_question);
      final isOption = piece.startsWith(_option);
      if (isQuestion || isOption) {
        if (span >= spanTypes.length ||
            (spanTypes[span] == _optionSpan) != isOption) {
          throw _invalidLayout();
        }
        span++;
        piece = piece.substring(isQuestion ? _question.length : _option.length);
      }
      final parseSpecial = !hasInput(end - piece.length, end);
      final ids = piece.isEmpty
          ? const <int>[]
          : await tokenize(piece, parseSpecial: parseSpecial);
      if (!parseSpecial) {
        for (final id in ids) {
          final spelling = controlOrUnknownTokenTexts[id];
          if (spelling != null) {
            throw LlamaDecisionException(
              'Clef input produced reserved token "$spelling". '
              'Rephrase the input or replace the unsupported spelling with plain text.',
            );
          }
        }
      }
      if ((isQuestion || isOption) && ids.isEmpty) {
        throw LlamaDecisionException(
          'Clef instructions and options must not be empty.',
        );
      }
      tokens.addAll(ids);
      tokenSpans.addAll(
        List.filled(ids.length, isQuestion || isOption ? span : 0),
      );
      if (tokens.length > maxInputTokens) {
        throw LlamaContextException(
          'Clef needs more than $maxInputTokens tokens in one microbatch. '
          'Shorten the state or questions, split the request, or increase '
          'DecisionModelParams.maxInputTokens.',
        );
      }
      offset = end + _sep.length;
    }
    if (span != spanTypes.length) throw _invalidLayout();
    if (tokens.length < 2) {
      throw LlamaDecisionException('A Clef batch requires at least 2 tokens.');
    }
    return (
      tokens: Int32List.fromList(tokens),
      tokenSpans: Int32List.fromList(tokenSpans),
      spanTypes: Int32List.fromList(spanTypes),
      optionKeys: optionKeys,
    );
  }

  Map<String, Object?> _questionInput(
    String id,
    DecisionQuestion question,
    Object instructions,
    Map<String, Object?> criteria,
  ) => {
    'id': _inputText(id),
    'type': question.type.name,
    'instructions': _input(instructions),
    'options': [
      for (final MapEntry(:key, :value) in criteria.entries)
        {'key': _inputText(key), 'description': _input(value)},
    ],
  };

  JinjaString _render(Object state, List<Map<String, Object?>> questions) {
    try {
      return _template.renderJinjaResult({
        'state': _input(state),
        'questions': questions,
        'images': const [],
        'sep': _sep,
        'mark_question': _question,
        'mark_option': _option,
      });
    } catch (error) {
      throw LlamaModelException(
        'Could not render the Clef System One template.',
        error,
      );
    }
  }

  LlamaModelException _invalidLayout() => LlamaModelException(
    'Unexpected question or option layout in the Clef System One template.',
  );
}

// Dinja may HTML-escape marked input when joining nested output. Protect
// literal ampersands so restoring its escapes cannot decode user entities.
const _ampEscape = '\u{F0000}';
final _inputEscapes = RegExp('(?:&(?:lt|gt|amp|quot|#39);|$_ampEscape[ad])');

JinjaString _inputText(String text) => JinjaString.user(
  text
      .replaceAll('<<clef:', '<<clef ')
      .replaceAll(_ampEscape, '${_ampEscape}d')
      .replaceAll('&', '${_ampEscape}a'),
);

String _restoreInput(String text) => text.replaceAllMapped(
  _inputEscapes,
  (match) => switch (match[0]) {
    '&lt;' => '<',
    '&gt;' => '>',
    '&quot;' => '"',
    '&#39;' => "'",
    '&amp;' || '${_ampEscape}a' => '&',
    _ => _ampEscape,
  },
);

Object? _input(Object? value) => switch (value) {
  String() => _inputText(value),
  List() => [for (final item in value) _input(item)],
  Map() => {
    for (final key
        in value.keys.cast<String>().toList()..sort(compareDecisionCodePoints))
      _inputText(key): _input(value[key]),
  },
  _ => value,
};

/// Decodes the scores in the same option order used to render the prompt.
DecisionAnswer decodeJointSpanAnswer(
  DecisionFamily family,
  DecisionQuestion question,
  List<String> optionKeys,
  Float32List scores,
) => decodeLetterCodeAnswer(
  family,
  question,
  scores,
  choiceKeys: optionKeys,
  trueIndex: question is NoulQuestion ? optionKeys.indexOf('true') : 1,
);
