import 'dart:convert';

import 'package:dinja/dinja.dart';

import '../../exceptions.dart';
import '../../grammar/json_schema_converter.dart';
import '../../models/chat/chat_message.dart';
import '../../models/chat/chat_template_result.dart';
import '../../models/chat/completion_chunk.dart';
import '../../models/inference/tool_choice.dart';
import '../../models/tools/tool_definition.dart';
import '../chat_format.dart';
import '../chat_parse_result.dart';
import '../chat_template_handler.dart';
import '../json_value_scanner.dart';
import '../response_format.dart';
import '../template_internal_metadata.dart';
import '../thinking_utils.dart';
import '../tool_call_grammar_utils.dart';
import '../tool_call_parsing_utils.dart';
import '../tool_schema_utils.dart';
import 'specialized_handler_utils.dart';
import 'xml_argument_grammar.dart';

/// Handler for K2 Horizon `<|ifm|im_start|>` templates.
///
/// The prompt opens a thought with `<ifm|think>`, `<ifm|think_fast>` or
/// `<ifm|think_faster>`, by the `reasoning_effort` template kwarg, and the
/// reply continues it: the thought ends at any of the three closing tags or
/// at `<ifm|tool_calls>`. One `<ifm|tool_calls>` section holds the calls, each
/// `<ifm|tool_call>name`, a line break and `<ifm|arg_key>`/`<ifm|arg_value>`
/// pairs, or with the `tool_call_format` kwarg `json` a
/// `{"name": …, "arguments": {…}}` object. A section is returned as calls only
/// when every call in it is a complete call of a declared tool; otherwise it
/// stays content.
class K2HorizonHandler extends DirectJinjaHandler
    implements ToolSchemaAwareChatTemplateHandler {
  static const _sectionStart = '<ifm|tool_calls>';
  static const _sectionEnd = '</ifm|tool_calls>';
  static const _callStart = '<ifm|tool_call>';
  static const _callEnd = '</ifm|tool_call>';
  static const _keyStart = '<ifm|arg_key>';
  static const _keyEnd = '</ifm|arg_key>';
  static const _typeStart = '<ifm|arg_type>';
  static const _typeEnd = '</ifm|arg_type>';
  static const _valueStart = '<ifm|arg_value>';
  static const _valueEnd = '</ifm|arg_value>';
  static const _turnEnd = '<|ifm|im_end|>';
  static const _thinkTags = ['ifm|think', 'ifm|think_fast', 'ifm|think_faster'];
  static const _thoughtEnds = [
    '</ifm|think>',
    '</ifm|think_fast>',
    '</ifm|think_faster>',
    _sectionStart,
  ];

  @override
  ChatFormat get format => ChatFormat.k2Horizon;

  @override
  String get thinkingStartTag => '<ifm|think>';

  @override
  String get thinkingEndTag => '</ifm|think>';

  @override
  List<String> get additionalStops => const [_turnEnd];

  @override
  List<String> get preservedTokens => _preserved(_thinkTags.first);

  static List<String> _closers(String tag) => [
    '</$tag>',
    if (tag != _thinkTags.first) '</${_thinkTags.first}>',
  ];

  static List<String> _preserved(String tag) => [
    ..._closers(tag),
    '<$tag>',
    _sectionStart,
    _sectionEnd,
    _callStart,
    _callEnd,
    _keyStart,
    _keyEnd,
    _typeStart,
    _typeEnd,
    _valueStart,
    _valueEnd,
  ];

  /// The think tag [prompt] ends with, after optional whitespace.
  static String? _openTag(String prompt) {
    final trimmed = prompt.trimRight();
    for (final tag in _thinkTags) {
      if (trimmed.endsWith('<$tag>')) return tag;
    }
    return null;
  }

  @override
  LlamaChatTemplateResult render({
    required String templateSource,
    required List<LlamaChatMessage> messages,
    required Map<String, String> metadata,
    bool addAssistant = true,
    List<ToolDefinition>? tools,
    bool enableThinking = true,
  }) {
    final history = templateMessages(messages, templateSource: templateSource);
    for (final message in history) {
      // The template raises for an assistant turn without a thinking field.
      if (message['role'] == 'assistant') message['reasoning_content'] ??= '';
    }
    var prompt = renderTemplate(
      Template(templateSource),
      metadata: metadata,
      context: <String, dynamic>{
        'messages': history,
        'add_generation_prompt': addAssistant,
        'tools': tools?.map((tool) => tool.toJson()).toList(),
        'bos_token': metadata['tokenizer.ggml.bos_token'] ?? '',
      },
    );
    var tag = _openTag(prompt);
    if (tag != null && !enableThinking) {
      // The template has no enable_thinking: close the thought as the vendor
      // templates that have it do, with an empty <ifm|think> block.
      final trimmed = prompt.trimRight();
      tag = _thinkTags.first;
      prompt =
          '${trimmed.substring(0, trimmed.lastIndexOf('<'))}'
          '<$tag></$tag>';
    }
    final thinkingForcedOpen = tag != null && enableThinking;
    final hasTools = tools != null && tools.isNotEmpty;
    final required =
        metadata[internalToolChoiceMetadataKey] == ToolChoice.required.name;
    final section = _sectionGrammar(
      tools,
      callFormat: chatTemplateKwargsFromMetadata(metadata)['tool_call_format'],
      parallel: metadata[internalParallelToolCallsMetadataKey] == 'true',
    );
    final lazy = hasTools && !required;
    final open = thinkingForcedOpen ? tag : _thinkTags.first;
    return withThinkingBudgetTags(
      LlamaChatTemplateResult(
        prompt: prompt,
        format: format.index,
        grammar: section != null && required && thinkingForcedOpen
            ? _afterThought(section, tag)
            : section,
        grammarLazy: lazy,
        thinkingForcedOpen: thinkingForcedOpen,
        additionalStops: additionalStops,
        preservedTokens: _preserved(tag ?? _thinkTags.first),
        grammarTriggers: lazy
            ? const [GrammarTrigger(type: 0, value: _sectionStart)]
            : const [],
      ),
      (
        startTag: '<$open>',
        endTag: '</$open>',
        naturalEnds: thinkingForcedOpen
            ? [..._closers(open), _sectionStart]
            : const [],
      ),
    );
  }

  /// [grammar] after the thought the prompt opened with [tag], in the shape
  /// of [ToolCallGrammarUtils.afterForcedOpenThought]. The body takes none of
  /// the markers that end the thought in the parse.
  static String _afterThought(String grammar, String tag) {
    final literal = ToolCallGrammarUtils.literal;
    final closers = _closers(tag).map(literal).toList();
    final closer = closers.length == 1
        ? closers.single
        : '(${closers.join(' | ')})';
    return [
      for (final line in grammar.trimRight().split('\n'))
        line.startsWith('root ::= ')
            ? 'root ::= think-body $closer think-space '
                  '(${line.substring('root ::= '.length)})'
            : line,
      ...ToolCallGrammarUtils.excludingRules('think-body', _thoughtEnds),
      r'think-space ::= | " " | "\n"{1,2} [ \t]{0,20}',
      '',
    ].join('\n');
  }

  @override
  String? buildGrammar(List<ToolDefinition>? tools) =>
      _sectionGrammar(tools, callFormat: null, parallel: false);

  /// The tool section: one call, or with [parallel] one or more.
  static String? _sectionGrammar(
    List<ToolDefinition>? tools, {
    required Object? callFormat,
    required bool parallel,
  }) {
    if (tools == null || tools.isEmpty) return null;
    requireUniqueToolNames(tools, format: 'K2 Horizon');
    final literal = ToolCallGrammarUtils.literal;
    final converter = JsonSchemaConverter();
    final valueEnds = ValueEndRules(converter);
    final rules = <String>[];
    final toolRules = <String>[];
    final schemas = toolSchemas(tools);
    final stringValue = callFormat == 'json'
        ? ''
        : addThroughRules(rules, 'k2-arg-string', _valueEnd);
    if (callFormat == 'xml_typed') {
      rules.add(
        'k2-arg-type ::= ${literal(_typeStart)} k2-arg-type-text '
        '${literal(_typeEnd)} space',
      );
      rules.addAll(
        ToolCallGrammarUtils.excludingRules('k2-arg-type-text', [_typeEnd]),
      );
    }
    for (var i = 0; i < tools.length; i++) {
      final name = tools[i].name;
      final schema = schemas[name]!;
      converter.resolveRefs(schema, schema);
      final toolRule = 'k2-tool-$i';
      toolRules.add(toolRule);
      if (callFormat == 'json') {
        final arguments = converter.visit(schema, '$toolRule-arguments');
        rules.add(
          '$toolRule ::= ${literal(_callStart)} space "{" space '
          '${literal('"name"')} space ":" space ${literal(jsonEncode(name))} '
          'space "," space ${literal('"arguments"')} space ":" space '
          '$arguments "}" space ${literal(_callEnd)}',
        );
        continue;
      }
      _requireXmlName(name);
      final requiredNames = schemaRequired(schema);
      final requiredRules = <String>[];
      final optionalRules = <String>[];
      var j = 0;
      for (final MapEntry(:key, :value) in schemaProperties(schema).entries) {
        if (key.contains(_keyEnd)) {
          throw LlamaUnsupportedException(
            'K2 Horizon cannot represent parameter "$key" of tool "$name" in '
            'an XML tool call: the name ends at the first $_keyEnd. Rename '
            'it, or set the tool_call_format template kwarg to "json".',
          );
        }
        final argumentRule = 'k2-arg-$i-${j++}';
        final choices = stringChoicesRule(value, end: _valueEnd);
        final valueRule = choices != null
            ? '$choices ${literal(_valueEnd)}'
            : mayBeString(value)
            ? stringValue
            : '${valueEnds.visit(value, '$argumentRule-schema')} '
                  '${literal(_valueEnd)}';
        rules.add(
          '$argumentRule ::= space ${literal('$_keyStart$key$_keyEnd')} space '
          '${callFormat == 'xml_typed' ? 'k2-arg-type? ' : ''}'
          '${literal(_valueStart)} $valueRule',
        );
        (requiredNames.contains(key) ? requiredRules : optionalRules).add(
          argumentRule,
        );
      }
      final arguments = [
        if (requiredRules.isNotEmpty)
          permutedArguments(rules, 'k2-$i-args', requiredRules),
        if (optionalRules.isNotEmpty) '(${optionalRules.join(' | ')})*',
      ];
      rules.add(
        '$toolRule ::= ${literal('$_callStart$name\n')} '
        '${arguments.isEmpty ? '' : '${arguments.join(' ')} '}'
        'space ${literal(_callEnd)}',
      );
    }
    final call = '(${toolRules.join(' | ')})';
    final buffer = StringBuffer()
      ..writeln('root ::= k2-section')
      ..writeln(
        'k2-section ::= ${literal(_sectionStart)} space $call'
        '${parallel ? ' (space $call)*' : ''} space ${literal(_sectionEnd)}',
      );
    rules.forEach(buffer.writeln);
    valueEnds.writeTo(buffer);
    return buffer.toString();
  }

  /// Throws when the parse could not tell [name] from the text around it in
  /// an XML call, where the name runs to the line break and a `{` starts a
  /// JSON call.
  static void _requireXmlName(String name) {
    if (name.contains('\n') || name.trimLeft().startsWith('{')) {
      throw LlamaUnsupportedException(
        'K2 Horizon cannot represent tool name ${jsonEncode(name)} in an XML '
        'tool call: the name ends at the first line break and must not '
        'start with "{". Rename the tool, or set the tool_call_format '
        'template kwarg to "json".',
      );
    }
  }

  @override
  String? buildResponseFormatGrammar(
    Map<String, dynamic> responseSchema, {
    required bool enableThinking,
    required bool thinkingForcedOpen,
    required String prompt,
  }) {
    final tag = _openTag(prompt);
    return thinkingForcedOpen && tag != null
        ? _afterThought(responseFormatGrammar(responseSchema), tag)
        : null;
  }

  @override
  ChatParseResult parse(
    String output, {
    bool isPartial = false,
    bool parseToolCalls = true,
    bool thinkingForcedOpen = false,
  }) => parseWithTools(
    output,
    isPartial: isPartial,
    parseToolCalls: parseToolCalls,
    thinkingForcedOpen: thinkingForcedOpen,
  );

  @override
  ChatParseResult parseWithTools(
    String output, {
    List<ToolDefinition>? tools,
    bool isPartial = false,
    bool parseToolCalls = true,
    bool thinkingForcedOpen = false,
  }) {
    var position = 0;
    String? reasoning;
    if (thinkingForcedOpen) {
      // The reply continues the thought the prompt opened.
      final end = _firstOf(output, _thoughtEnds);
      if (end < 0) {
        return ChatParseResult(
          content: '',
          reasoningContent: nullIfEmpty(
            isPartial ? withoutTrailingTagPrefix(output, _thoughtEnds) : output,
          ),
        );
      }
      reasoning = output.substring(0, end);
      position = end;
      for (final closer in _thoughtEnds.take(3)) {
        if (output.startsWith(closer, position)) {
          position += closer.length;
          break;
        }
      }
    }

    final schemas = parseToolCalls
        ? toolSchemas(tools)
        : const <String, Map<String, dynamic>>{};
    final content = StringBuffer();
    var calls = const <LlamaCompletionChunkToolCall>[];
    final open = schemas.isEmpty ? -1 : output.indexOf(_sectionStart, position);
    if (open < 0) {
      final text = output.substring(position);
      content.write(
        isPartial && schemas.isNotEmpty
            ? withoutTrailingTagPrefix(text, const [_sectionStart])
            : text,
      );
    } else {
      content.write(output.substring(position, open));
      final section = _parseSection(output, open, schemas);
      if (section.status == _Status.matched) {
        calls = section.calls;
        content.write(output.substring(section.end));
      } else if (section.status == _Status.failed || !isPartial) {
        content.write(output.substring(open));
      }
    }
    return ChatParseResult(
      content: content.toString().trim(),
      reasoningContent: nullIfEmpty(reasoning),
      toolCalls: calls,
    );
  }

  static int _firstOf(String text, List<String> markers) {
    var first = -1;
    for (final marker in markers) {
      final index = text.indexOf(marker);
      if (index >= 0 && (first < 0 || index < first)) first = index;
    }
    return first;
  }

  static int _skipSpace(String text, int from) {
    var index = from;
    while (index < text.length &&
        isProtocolWhitespace(text.codeUnitAt(index))) {
      index++;
    }
    return index;
  }

  /// Whether [literal] is at [position] of [text], is the start of what [text]
  /// ends with there, or is not there at all.
  static _Status _literal(String text, int position, String literal) {
    if (text.startsWith(literal, position)) return _Status.matched;
    return literal.startsWith(text.substring(position))
        ? _Status.incomplete
        : _Status.failed;
  }

  static _Status _either(_Status a, _Status b) =>
      a == _Status.incomplete || b == _Status.incomplete
      ? _Status.incomplete
      : _Status.failed;

  /// The whole section that opens at [start]: one or more calls of declared
  /// tools, or none of it.
  static ({_Status status, List<LlamaCompletionChunkToolCall> calls, int end})
  _parseSection(
    String output,
    int start,
    Map<String, Map<String, dynamic>> schemas,
  ) {
    ({_Status status, List<LlamaCompletionChunkToolCall> calls, int end}) not(
      _Status status,
    ) => (status: status, calls: const [], end: -1);

    final calls = <LlamaCompletionChunkToolCall>[];
    var position = _skipSpace(output, start + _sectionStart.length);
    while (true) {
      final closed = calls.isEmpty
          ? _Status.failed
          : _literal(output, position, _sectionEnd);
      if (closed == _Status.matched) {
        return (
          status: _Status.matched,
          calls: calls,
          end: position + _sectionEnd.length,
        );
      }
      final opened = _literal(output, position, _callStart);
      if (opened != _Status.matched) return not(_either(closed, opened));
      final body = position + _callStart.length;
      final first = _skipSpace(output, body);
      // Whitespace may come before a JSON call, so it decides nothing yet.
      if (first == output.length) return not(_Status.incomplete);
      final call = output.codeUnitAt(first) == 0x7B
          ? _parseJsonCall(output, body, schemas)
          : _parseXmlCall(output, body, schemas);
      if (call.status != _Status.matched) return not(call.status);
      calls.add(
        ToolCallParsingUtils.createFunctionToolCall(
          index: calls.length,
          name: call.name!,
          arguments: call.arguments,
        ),
      );
      position = _skipSpace(output, call.end);
    }
  }

  static _Call _parseJsonCall(
    String output,
    int start,
    Map<String, Map<String, dynamic>> schemas,
  ) {
    final scanner = JsonValueScanner();
    final end = scanner.consume(output, start);
    if (!scanner.isComplete) return _Call.incomplete;
    final raw = output.substring(start, end);
    final decoded = ToolCallParsingUtils.decodeJsonValue(raw);
    if (decoded is! Map<String, dynamic> ||
        decoded.length != 2 ||
        !ToolCallParsingUtils.hasUniqueJsonObjectKeys(raw)) {
      return _Call.failed;
    }
    final name = decoded['name'];
    final schema = schemas[name];
    if (name is! String || schema == null) return _Call.failed;
    final arguments = validateToolSchemaValue(decoded['arguments'], schema);
    if (!arguments.valid || arguments.value is! Map<String, dynamic>) {
      return _Call.failed;
    }
    final position = _skipSpace(output, end);
    final closed = _literal(output, position, _callEnd);
    return closed == _Status.matched
        ? _Call(
            name,
            arguments.value! as Map<String, dynamic>,
            position + _callEnd.length,
          )
        : _Call.of(closed);
  }

  static _Call _parseXmlCall(
    String output,
    int start,
    Map<String, Map<String, dynamic>> schemas,
  ) {
    final lineEnd = output.indexOf('\n', start);
    if (lineEnd < 0) {
      final rest = output.substring(start);
      return schemas.keys.any((name) => name.startsWith(rest))
          ? _Call.incomplete
          : _Call.failed;
    }
    final name = output.substring(start, lineEnd);
    final schema = schemas[name];
    if (schema == null) return _Call.failed;
    var position = lineEnd + 1;

    final properties = schemaProperties(schema);
    final requiredNames = schemaRequired(schema);
    final pending = [
      for (final key in properties.keys)
        if (requiredNames.contains(key)) key,
    ];
    final optional = [
      for (final key in properties.keys)
        if (!requiredNames.contains(key)) key,
    ];
    final arguments = <String, dynamic>{};
    final requiresDeclaredOrder = pending.length > 6;
    while (pending.isNotEmpty) {
      final argument = _parseArgument(
        output,
        position,
        properties,
        requiresDeclaredOrder ? pending.sublist(0, 1) : pending,
      );
      if (argument.status != _Status.matched) return _Call.of(argument.status);
      arguments[argument.name!] = argument.value;
      pending.remove(argument.name);
      position = argument.end;
    }
    while (optional.isNotEmpty) {
      final argument = _parseArgument(output, position, properties, optional);
      if (argument.status == _Status.incomplete) return _Call.incomplete;
      if (argument.status != _Status.matched) break;
      arguments[argument.name!] = argument.value;
      position = argument.end;
    }
    position = _skipSpace(output, position);
    final closed = _literal(output, position, _callEnd);
    return closed == _Status.matched
        ? _Call(name, arguments, position + _callEnd.length)
        : _Call.of(closed);
  }

  static _Argument _parseArgument(
    String output,
    int start,
    Map<String, Map<String, dynamic>> properties,
    List<String> allowed,
  ) {
    var position = _skipSpace(output, start);
    final opened = _literal(output, position, _keyStart);
    if (opened != _Status.matched) return _Argument.of(opened);
    position += _keyStart.length;
    String? name;
    var incomplete = false;
    for (final candidate in allowed) {
      final status = _literal(output, position, '$candidate$_keyEnd');
      if (status == _Status.matched) {
        name = candidate;
        break;
      }
      incomplete |= status == _Status.incomplete;
    }
    if (name == null) {
      return incomplete ? _Argument.incomplete : _Argument.failed;
    }
    position = _skipSpace(output, position + name.length + _keyEnd.length);
    final typed = _literal(output, position, _typeStart);
    if (typed == _Status.matched) {
      final typeEnd = output.indexOf(_typeEnd, position);
      if (typeEnd < 0) return _Argument.incomplete;
      position = _skipSpace(output, typeEnd + _typeEnd.length);
    }
    final valued = _literal(output, position, _valueStart);
    if (valued != _Status.matched) return _Argument.of(_either(typed, valued));
    position += _valueStart.length;

    final schema = properties[name]!;
    if (mayBeString(schema)) {
      final close = output.indexOf(_valueEnd, position);
      if (close < 0) return _Argument.incomplete;
      final text = output.substring(position, close);
      final value = validateToolSchemaValue(_textValue(text, schema), schema);
      return value.valid
          ? _Argument(name, value.value, close + _valueEnd.length)
          : _Argument.failed;
    }
    final scanner = JsonValueScanner();
    final jsonEnd = scanner.consume(output, position);
    if (!scanner.isComplete) return _Argument.incomplete;
    final close = output.indexOf(_valueEnd, jsonEnd);
    if (close < 0) return _Argument.incomplete;
    final raw = output.substring(position, close);
    final decoded = ToolCallParsingUtils.decodeJsonValue(raw);
    if (decoded == null && raw.trim() != 'null') return _Argument.failed;
    final value = validateToolSchemaValue(decoded, schema);
    return value.valid
        ? _Argument(name, value.value, close + _valueEnd.length)
        : _Argument.failed;
  }

  /// [text] as the value of a parameter that may be a string: the JSON value
  /// it spells when [schema] also allows that value's type, else the text.
  static Object? _textValue(String text, Map<String, dynamic> schema) {
    if (text.trim() != text) return text;
    final decoded = ToolCallParsingUtils.decodeJsonValue(text);
    if (decoded is String || (decoded == null && text != 'null')) return text;
    final value = validateToolSchemaValue(decoded, schema);
    return value.valid ? value.value : text;
  }
}

enum _Status { matched, incomplete, failed }

final class _Call {
  const _Call(String this.name, Map<String, dynamic> this.arguments, this.end)
    : status = _Status.matched;
  const _Call.of(this.status) : name = null, arguments = null, end = -1;

  static const incomplete = _Call.of(_Status.incomplete);
  static const failed = _Call.of(_Status.failed);

  final _Status status;
  final String? name;
  final Map<String, dynamic>? arguments;
  final int end;
}

final class _Argument {
  const _Argument(this.name, this.value, this.end) : status = _Status.matched;
  const _Argument.of(this.status) : name = null, value = null, end = -1;

  static const incomplete = _Argument.of(_Status.incomplete);
  static const failed = _Argument.of(_Status.failed);

  final _Status status;
  final String? name;
  final Object? value;
  final int end;
}
