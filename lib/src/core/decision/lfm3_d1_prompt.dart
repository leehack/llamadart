import 'dart:convert';
import 'dart:typed_data';

import 'package:dinja/dinja.dart';

import '../exceptions.dart';
import 'decision_question.dart';

/// Tokenizes a label without adding or interpreting special tokens.
typedef Lfm3D1TokenizeLabel = Future<List<int>> Function(String);

/// The rendered input and ordered token group of each option.
final class Lfm3D1Prompt {
  /// A rendered prompt with one logit group per option.
  const Lfm3D1Prompt(this.text, this.labelGroups);

  /// Complete prompt, including the model template’s special tokens.
  final String text;

  /// Token IDs that represent each option.
  final List<List<int>> labelGroups;
}

/// Prepares one question according to the GGUF's System One template.
final class Lfm3D1PromptBuilder {
  /// Compiles the template and orders the control spellings.
  Lfm3D1PromptBuilder(String template, List<Uint8List> controlTokenTexts)
    : _template = _compileTemplate(template),
      _spellings = [
        for (final (_, spelling)
            in (controlTokenTexts.indexed.toList()..sort((a, b) {
              final length = b.$2.length.compareTo(a.$2.length);
              return length != 0 ? length : a.$1.compareTo(b.$1);
            })))
          if (spelling.length >= 2) spelling,
      ];

  final Template _template;
  final List<Uint8List> _spellings;

  static Template _compileTemplate(String source) {
    try {
      return Template(source);
    } catch (error) {
      throw LlamaModelException('Invalid LFM3 d1 System One template.', error);
    }
  }

  /// Assigns labels and renders a question as a standalone prompt.
  Future<Lfm3D1Prompt> build(
    String id,
    Object? state,
    DecisionQuestion question,
    Lfm3D1TokenizeLabel tokenizeLabel,
  ) async {
    final tokenCache = <String, Future<List<int>>>{};
    Future<List<int>> tokenize(String label) =>
        tokenCache.putIfAbsent(label, () => tokenizeLabel(label));
    if (question case ScoreQuestion(
      :final levels,
    ) when levels.length < 2 || levels.length > 10) {
      throw LlamaDecisionException('LFM3 d1 scores need 2 to 10 levels.');
    }
    if (question.optionCount > 255) {
      throw LlamaDecisionException('LFM3 d1 supports at most 255 options.');
    }
    final criteria = switch (question) {
      ChoiceQuestion(:final criteria) => criteria,
      ScoreQuestion(:final levels) => {
        for (final (index, level) in levels.indexed) '$index': level,
      },
      NoulQuestion(:final whenTrue, :final whenFalse) => {
        'true': whenTrue,
        'false': whenFalse,
      },
    };
    final inputs = {
      'id': id,
      'type': question.type.name,
      'instructions': question.instructions,
      'state': state,
      'options': [
        for (final MapEntry(:key, :value) in criteria.entries)
          {'key': key, 'description': value},
      ],
    };
    final escaped = _escape(inputs) as Map<String, Object?>;
    final options = escaped['options'] as List<Object?>;

    final groups = <List<int>>[];
    final used = <int>{};
    final choice = question is ChoiceQuestion;
    final keys = criteria.keys.toList();
    final useKeys = keys.every(_asciiLetter.hasMatch);
    for (final (index, key) in keys.indexed) {
      final option = options[index] as Map<String, Object?>;
      if (choice) {
        var code = useKeys ? key : _choiceCode(index);
        int? token = await _unusedLabel(code, used, tokenize);
        if (token == null) {
          for (final fallback in _fallbackCodes()) {
            token = await _unusedLabel(fallback, used, tokenize);
            if (token != null) {
              code = fallback;
              break;
            }
          }
        }
        if (token == null) {
          throw LlamaDecisionException(
            'No single-token label left for ${keys.length} LFM3 d1 options.',
          );
        }
        used.add(token);
        groups.add(
          {
            token,
            ...await _singleTokens([' $code'], tokenize),
          }.toList(),
        );
        option['label'] = _break(code);
      } else {
        final forms = switch (question) {
          NoulQuestion() =>
            key == 'true' ? ['yes', 'Yes', 'YES'] : ['no', 'No', 'NO'],
          _ => [key],
        };
        final tokens = await _singleTokens(forms, tokenize);
        if (tokens.isEmpty) {
          throw LlamaDecisionException(
            'LFM3 d1 label $key is not a single token.',
          );
        }
        groups.add(tokens);
        option['label'] = option['key'];
      }
    }
    try {
      return Lfm3D1Prompt(
        _template.render({...escaped, 'images': <String>[]}),
        groups,
      );
    } catch (error) {
      throw LlamaModelException(
        'Could not render the LFM3 d1 System One template.',
        error,
      );
    }
  }

  static final _asciiLetter = RegExp(r'^[A-Za-z]$');

  static String _choiceCode(int index) {
    if (index < 26) return String.fromCharCode(65 + index);
    return String.fromCharCodes([
      65 + (index - 26) ~/ 26,
      65 + (index - 26) % 26,
    ]);
  }

  static Iterable<String> _fallbackCodes() sync* {
    for (var i = 0; i < 26; i++) {
      yield _choiceCode(i);
    }
    for (var i = 0; i < 100; i++) {
      yield '$i'.padLeft(2, '0');
    }
    for (var i = 0; i < 26; i++) {
      yield String.fromCharCode(97 + i);
    }
    for (var i = 0; i < 200; i++) {
      yield '#$i';
    }
    for (var i = 26; i < 702; i++) {
      yield _choiceCode(i);
    }
  }

  Future<List<int>> _singleTokens(
    List<String> forms,
    Lfm3D1TokenizeLabel tokenize,
  ) async {
    final result = <int>{};
    for (final form in forms) {
      final tokens = await tokenize(form);
      if (tokens.length == 1) result.add(tokens.single);
    }
    return result.toList();
  }

  Future<int?> _unusedLabel(
    String code,
    Set<int> used,
    Lfm3D1TokenizeLabel tokenize,
  ) async {
    final tokens = await _singleTokens([code], tokenize);
    return tokens.isEmpty || used.contains(tokens.single)
        ? null
        : tokens.single;
  }

  Object? _escape(Object? value) => switch (value) {
    String text => _break(text),
    List<Object?> list => [for (final item in list) _escape(item)],
    Map<String, Object?> map => {
      for (final MapEntry(:key, :value) in map.entries)
        _break(key): _escape(value),
    },
    _ => value,
  };

  String _break(String text) {
    if (text.contains('\u0000')) {
      throw LlamaDecisionException('LFM3 d1 decision text contains U+0000.');
    }
    return d1Break(text, _spellings);
  }
}

/// Breaks exact control-token spellings, ordered longest first.
String d1Break(String text, List<Uint8List> spellings) {
  if (spellings.isEmpty) return text;
  var bytes = utf8.encode(text);
  final byFirstByte = <int, List<Uint8List>>{};
  for (final spelling in spellings) {
    (byFirstByte[spelling.first] ??= []).add(spelling);
  }
  while (true) {
    final output = BytesBuilder(copy: false);
    var changed = false;
    for (var i = 0; i < bytes.length;) {
      Uint8List? hit;
      for (final candidate in byFirstByte[bytes[i]] ?? const <Uint8List>[]) {
        if (i + candidate.length > bytes.length) continue;
        var j = 0;
        while (j < candidate.length && bytes[i + j] == candidate[j]) {
          j++;
        }
        if (j == candidate.length) {
          hit = candidate;
          break;
        }
      }
      if (hit == null) {
        output.addByte(bytes[i++]);
        continue;
      }
      final first = hit.first;
      final width = first < 0x80
          ? 1
          : first < 0xE0
          ? 2
          : first < 0xF0
          ? 3
          : 4;
      if (width >= hit.length) {
        throw LlamaDecisionException(
          'Cannot break a single-character control token.',
        );
      }
      output.add(Uint8List.sublistView(hit, 0, width));
      output.add(const [0xE2, 0x80, 0x8B]);
      output.add(Uint8List.sublistView(hit, width));
      i += hit.length;
      changed = true;
    }
    if (!changed) return utf8.decode(bytes);
    bytes = output.takeBytes();
  }
}
