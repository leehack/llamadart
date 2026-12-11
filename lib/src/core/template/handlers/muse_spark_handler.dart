import 'package:dinja/dinja.dart';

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
import '../tool_call_grammar_utils.dart';
import '../tool_call_parsing_utils.dart';
import '../tool_schema_utils.dart';
import 'muse_glimmer_handler.dart';
import 'specialized_handler_utils.dart';

/// Handles Muse Spark recipient frames and ATEM tool calls.
class MuseSparkHandler extends DirectJinjaHandler
    implements ToolSchemaAwareChatTemplateHandler {
  static const _start = '<|start|>assistant';
  static const _message = '<|message|>';
  static const _eom = '<|eom|>';
  static const _eot = '<|eot|>';
  static const _to = ' to=';
  static const _scopeStart = '<atem:function_calls>';
  static const _scopeEnd = '</atem:function_calls>';
  static const _reserved = {'self', 'commentary', 'user'};

  @override
  ChatFormat get format => ChatFormat.museSpark;

  @override
  bool get parsesThoughtBeforeEndTag => false;

  @override
  List<String> get additionalStops => const [];

  @override
  List<String> get preservedTokens => const [
    '<|start|>',
    _message,
    _eom,
    _eot,
    _scopeStart,
    '<atem:invoke',
    '<atem:parameter',
    '</atem:parameter>',
    '</atem:invoke>',
    _scopeEnd,
  ];

  @override
  LlamaChatTemplateResult render({
    required String templateSource,
    required List<LlamaChatMessage> messages,
    required Map<String, String> metadata,
    bool addAssistant = true,
    List<ToolDefinition>? tools,
    bool enableThinking = true,
  }) {
    final prompt = renderTemplate(
      Template(templateSource),
      metadata: metadata,
      context: <String, dynamic>{
        'messages': templateMessages(messages, templateSource: templateSource),
        'add_generation_prompt': addAssistant,
        'tools': tools?.map((tool) => tool.toJson()).toList(),
        'bos_token': metadata['tokenizer.ggml.bos_token'] ?? defaultBosToken,
        'eos_token': metadata['tokenizer.ggml.eos_token'] ?? defaultEosToken,
        'enable_thinking': enableThinking,
        'thinking': enableThinking,
        'current_date': resolveTemplateNow(
          metadata,
        ).toIso8601String().substring(0, 10),
      },
      defaults: {'disable_reasoning': !enableThinking},
    );
    final hasTools = tools != null && tools.isNotEmpty;
    final required =
        metadata[internalToolChoiceMetadataKey] == ToolChoice.required.name;
    final parallel = metadata[internalParallelToolCallsMetadataKey] == 'true';
    return LlamaChatTemplateResult(
      prompt: prompt,
      format: format.index,
      grammar: _toolGrammar(tools, required: required, parallel: parallel),
      grammarLazy: hasTools && !required,
      additionalStops: additionalStops,
      preservedTokens: preservedTokens,
      grammarTriggers: hasTools
          ? const [GrammarTrigger(type: 0, value: _scopeStart)]
          : const [],
    );
  }

  @override
  String? buildGrammar(List<ToolDefinition>? tools) =>
      _toolGrammar(tools, required: false, parallel: false);

  @override
  String? buildRequiredGrammar(List<ToolDefinition>? tools) =>
      _toolGrammar(tools, required: true, parallel: false);

  static List<String> _textRules() => ToolCallGrammarUtils.excludingRules(
    'muse-spark-text',
    const [_eom, _eot],
  );

  static String? _toolGrammar(
    List<ToolDefinition>? tools, {
    required bool required,
    required bool parallel,
  }) {
    if (tools == null || tools.isEmpty) return null;
    final literal = ToolCallGrammarUtils.literal;
    final builder = MuseAtemGrammarBuilder(
      tools,
      format: 'Muse Spark',
      reservedRecipients: _reserved,
    );
    final toolRules = builder.addToolRules();
    final more = parallel
        ? ' (${literal('$_eom$_start')} muse-spark-call)*'
        : '';
    return builder.finish([
      required
          ? 'root ::= (${literal(_start)})? '
                '(muse-spark-aside ${literal(_start)})* muse-spark-call$more'
          : 'root ::= muse-spark-block$more',
      'muse-spark-block ::= '
          '${[for (var i = 0; i < tools.length; i++) 'muse-spark-block-$i'].join(' | ')}',
      'muse-spark-call ::= '
          '${[for (var i = 0; i < tools.length; i++) 'muse-spark-call-$i'].join(' | ')}',
      for (var i = 0; i < tools.length; i++) ...[
        'muse-spark-block-$i ::= ${literal(_scopeStart)} muse-space '
            '${toolRules[i]} ${literal(_scopeEnd)}',
        'muse-spark-call-$i ::= ${literal(_to)} '
            '(${literal('tool')} | ${literal(tools[i].name)}) '
            '${literal(_message)} muse-spark-block-$i',
      ],
      if (required) ...[
        'muse-spark-aside ::= (${literal('${_to}self$_message')} | '
            '${literal('${_to}commentary$_message')}) muse-spark-text '
            '${literal(_eom)}',
        ..._textRules(),
      ],
    ]);
  }

  @override
  String buildResponseFormatGrammar(
    Map<String, dynamic> responseSchema, {
    required bool enableThinking,
    required bool thinkingForcedOpen,
    required String prompt,
  }) {
    final literal = ToolCallGrammarUtils.literal;
    return [
      'root ::= (${literal(_start)})? '
          '(muse-spark-analysis ${literal(_start)})* '
          '(${literal('${_to}user')})? ${literal(_message)} muse-spark-schema',
      'muse-spark-analysis ::= ${literal('${_to}self$_message')} '
          'muse-spark-text ${literal(_eom)}',
      ..._textRules(),
      responseFormatGrammar(responseSchema)
          .replaceFirst(
            RegExp(r'^root ::= ', multiLine: true),
            'muse-spark-schema ::= ',
          )
          .trimRight(),
      '',
    ].join('\n');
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
  );

  /// Parses frames using [tools] to reconstruct arguments and [jsonResponse]
  /// to keep frame markers inside a constrained JSON string as content.
  @override
  ChatParseResult parseWithTools(
    String output, {
    List<ToolDefinition>? tools,
    bool isPartial = false,
    bool parseToolCalls = true,
    bool thinkingForcedOpen = false,
    bool jsonResponse = false,
  }) {
    final schemas = parseToolCalls
        ? toolSchemas(tools)
        : const <String, Map<String, dynamic>>{};
    final content = StringBuffer();
    final reasoning = StringBuffer();
    final calls = <LlamaCompletionChunkToolCall>[];
    var i = 0;
    var atStart = true;
    while (i < output.length) {
      if (!atStart) {
        final next = output.indexOf(_start, i);
        if (next < 0) {
          final stray = output.substring(i);
          content.write(
            isPartial
                ? stray.substring(
                    0,
                    _visibleLength(stray, const [_start, _eom, _eot]),
                  )
                : stray,
          );
          break;
        }
        content.write(output.substring(i, next));
        i = next;
      }
      final header = _header(output, i, requireStart: !atStart);
      final wasStart = atStart;
      atStart = false;
      if (header == null) {
        if (!wasStart) {
          content.write(_start);
          i += _start.length;
        }
        continue;
      }
      if (header.bodyStart < 0) {
        if (!isPartial) content.write(output.substring(i));
        break;
      }
      final recipient = header.recipient;
      final isText =
          recipient == null || _reserved.contains(recipient) || !parseToolCalls;
      if (!isText) {
        final block = _parseAtem(
          output,
          header.bodyStart,
          schemas,
          calls.length,
        );
        final call = block.call;
        if (call != null) {
          calls.add(call);
          i = _afterTerminator(output, block.end);
          continue;
        }
        if (block.incomplete && isPartial) break;
      }
      final from = jsonResponse && (recipient == null || recipient == 'user')
          ? JsonValueScanner().consume(output, header.bodyStart)
          : header.bodyStart;
      final eom = output.indexOf(_eom, from);
      final eot = output.indexOf(_eot, from);
      final end = eom < 0
          ? eot
          : eot < 0
          ? eom
          : (eom < eot ? eom : eot);
      var bodyEnd = end < 0 ? output.length : end;
      if (end < 0 && isPartial) {
        final tail = output.substring(from);
        bodyEnd = from + _visibleLength(tail, const [_eom, _eot]);
      }
      final text = output.substring(isText ? header.bodyStart : i, bodyEnd);
      (recipient == 'self' ? reasoning : content).write(text);
      if (end < 0) break;
      i = end + (end == eom ? _eom.length : _eot.length);
    }
    return ChatParseResult(
      content: content.toString().trim(),
      reasoningContent: nullIfEmpty(reasoning.toString()),
      toolCalls: calls,
    );
  }

  static int _visibleLength(String text, List<String> markers) => markers
      .map((marker) => hideIncompleteProtocolSuffix(text, marker).length)
      .reduce((a, b) => a < b ? a : b);

  static int _afterTerminator(String output, int from) {
    var i = from;
    while (i < output.length && isProtocolWhitespace(output.codeUnitAt(i))) {
      i++;
    }
    if (output.startsWith(_eom, i)) return i + _eom.length;
    if (output.startsWith(_eot, i)) return i + _eot.length;
    return i == output.length ? i : from;
  }

  /// The header at [at]: null when there is none, and a negative body start
  /// when the output ends inside what may become one.
  static ({String? recipient, int bodyStart})? _header(
    String output,
    int at, {
    required bool requireStart,
  }) {
    const pending = (recipient: null, bodyStart: -1);
    var i = at;
    if (output.startsWith(_start, i)) {
      i += _start.length;
    } else if (requireStart) {
      return null;
    } else if (i < output.length && _start.startsWith(output.substring(i))) {
      return pending;
    }
    final rest = output.substring(i);
    if (rest.startsWith(_message)) {
      return (recipient: null, bodyStart: i + _message.length);
    }
    if (rest.startsWith(_to)) {
      final open = output.indexOf('<', i + _to.length);
      if (open < 0) return pending;
      if (output.startsWith(_message, open)) {
        return (
          recipient: output.substring(i + _to.length, open),
          bodyStart: open + _message.length,
        );
      }
      return _message.startsWith(output.substring(open)) ? pending : null;
    }
    if ((rest.isNotEmpty || i > at) &&
        (_to.startsWith(rest) || _message.startsWith(rest))) {
      return pending;
    }
    return null;
  }

  static ({LlamaCompletionChunkToolCall? call, int end, bool incomplete})
  _parseAtem(
    String s,
    int from,
    Map<String, Map<String, dynamic>> schemas,
    int index,
  ) {
    var i = from;
    var incomplete = false;
    ({LlamaCompletionChunkToolCall? call, int end, bool incomplete}) fail() =>
        (call: null, end: i, incomplete: incomplete);
    void space() {
      while (i < s.length && isProtocolWhitespace(s.codeUnitAt(i))) {
        i++;
      }
    }

    bool take(String literal) {
      if (s.startsWith(literal, i)) {
        i += literal.length;
        return true;
      }
      incomplete = incomplete || literal.startsWith(s.substring(i));
      return false;
    }

    String? until(String literal) {
      final at = s.indexOf(literal, i);
      if (at < 0) {
        incomplete = true;
        return null;
      }
      final value = s.substring(i, at);
      i = at + literal.length;
      return value;
    }

    space();
    if (!take(_scopeStart)) return fail();
    space();
    if (!take('<atem:invoke name="')) return fail();
    final rawName = until('">');
    if (rawName == null) return fail();
    final name = decodeCanonicalAttribute(rawName);
    if (name == null || name.isEmpty || rawName.contains('"')) return fail();
    final schema = schemas[name];
    if (schemas.isNotEmpty && schema == null) return fail();
    final properties = schema == null ? null : schemaProperties(schema);
    final arguments = <String, dynamic>{};
    while (true) {
      space();
      if (take('</atem:invoke>')) break;
      if (!take('<atem:parameter name="')) return fail();
      final rawKey = until('">');
      if (rawKey == null) return fail();
      final key = decodeCanonicalAttribute(rawKey);
      if (key == null ||
          key.isEmpty ||
          rawKey.contains('"') ||
          arguments.containsKey(key)) {
        return fail();
      }
      final property = properties?[key];
      if (properties != null && property == null) return fail();
      final valueStart = i;
      if (property != null && !schemaResolvesToString(property)) {
        final scanner = JsonValueScanner();
        i = scanner.consume(s, i);
        if (!scanner.isComplete) {
          incomplete = true;
          return fail();
        }
      }
      if (until('</atem:parameter>') == null) return fail();
      final raw = s.substring(valueStart, i - '</atem:parameter>'.length);
      if (property == null) {
        arguments[key] = ToolCallParsingUtils.decodeJsonValueOrString(raw);
      } else {
        final decoded = decodeToolSchemaText(raw, property);
        if (!decoded.valid) return fail();
        arguments[key] = decoded.value;
      }
    }
    space();
    if (!take(_scopeEnd)) return fail();
    if (schema != null &&
        !arguments.keys.toSet().containsAll(schemaRequired(schema))) {
      return fail();
    }
    return (
      call: ToolCallParsingUtils.createFunctionToolCall(
        index: index,
        name: name,
        arguments: arguments,
      ),
      end: i,
      incomplete: false,
    );
  }
}
