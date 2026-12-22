import 'dart:convert';
import 'dart:typed_data';

import 'package:dinja/dinja.dart';
// Dinja has no public per-template filter registration.
// ignore: implementation_imports
import 'package:dinja/src/runtime/builtins.dart';

import '../exceptions.dart';
import 'decision_question.dart';
import 'python_json.dart';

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
      return Lfm3D1Prompt(_render({...escaped, 'images': <String>[]}), groups);
    } catch (error) {
      throw LlamaModelException(
        'Could not render the LFM3 d1 System One template.',
        error,
      );
    }
  }

  String _render(Map<String, Object?> inputs) {
    // Dinja 1.3.2 rounds to six digits. Limit the override to one synchronous
    // render so other templates in this isolate keep their installed filter.
    final previous = globalFilters['tojson']!;
    globalFilters['tojson'] = _toJson;
    try {
      return _template.render(inputs);
    } finally {
      globalFilters['tojson'] = previous;
    }
  }

  static JinjaValue _toJson(
    List<JinjaValue> args,
    Map<String, JinjaValue> kwargs,
  ) {
    JinjaValue? argument(String name, int position) =>
        kwargs[name] ?? (position < args.length ? args[position] : null);

    final indent = argument('indent', 2);
    final items = argument('separators', 3);
    final separators = items is JinjaList || items is JinjaTuple
        ? items!.asList
        : const <JinjaValue>[];
    final json = pythonJsonDumps(
      args.first.toDart(),
      ensureAscii: argument('ensure_ascii', 1)?.asBool ?? false,
      indent: indent is JinjaInteger ? indent.value : -1,
      itemSeparator: separators.isEmpty ? null : separators.first.toString(),
      keySeparator: separators.length < 2 ? ': ' : separators[1].toString(),
      sortKeys: argument('sort_keys', 4)?.asBool ?? false,
    );
    return JinjaStringValue(JinjaString.template(json).markSafe());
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

  Object? _escape(Object? value) {
    switch (value) {
      case String text:
        return _break(text);
      case List():
        return [for (final item in value) _escape(item)];
      case Map():
        final escaped = <String, Object?>{};
        for (final MapEntry(:key, value: item) in value.entries) {
          if (key is! String) {
            throw LlamaDecisionException(
              'LFM3 d1 decision JSON requires string keys.',
            );
          }
          escaped[_break(key)] = _escape(item);
        }
        return escaped;
      case null || bool() || int():
        return value;
      case double() when value.isFinite:
        return value;
      case double():
        throw LlamaDecisionException(
          'LFM3 d1 decision JSON requires finite numbers.',
        );
      default:
        throw LlamaDecisionException(
          'LFM3 d1 decision input must be JSON-like, got ${value.runtimeType}.',
        );
    }
  }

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
