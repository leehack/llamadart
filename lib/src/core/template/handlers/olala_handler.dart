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

/// Handles Olala's analysis, final, and tools channels.
class OlalaHandler extends DirectJinjaHandler
    implements ToolSchemaAwareChatTemplateHandler {
  static const _channelStart = '<|channel_start|>';
  static const _channelEnd = '<|channel_end|>';
  static const _content = '<|content|>';
  static const _finalHeader = '${_channelStart}final$_content';
  static const _toolsHeader = '${_channelStart}tools$_content';
  static const _nameEnd = '</name>';

  @override
  ChatFormat get format => ChatFormat.olala;

  @override
  String get thinkingStartTag => '${_channelStart}analysis$_content';

  @override
  String get thinkingEndTag => _channelEnd;

  @override
  List<String> get additionalStops => const [];

  @override
  List<String> get preservedTokens => const [
    '<|im_start|>',
    '<|im_end|>',
    _channelStart,
    _channelEnd,
    _content,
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
    final history = templateMessages(messages, templateSource: templateSource);
    for (final message in history) {
      if (message['role'] != 'tool' || message['metadata'] != null) continue;
      final name = message['name'];
      final id = message['tool_call_id'];
      final toolMetadata = {
        if (name is String && name.isNotEmpty) 'name': name,
        if (id is String && id.isNotEmpty) 'id': id,
      };
      if (toolMetadata.isNotEmpty) message['metadata'] = toolMetadata;
    }
    final prompt = renderTemplate(
      Template(templateSource),
      metadata: metadata,
      context: <String, dynamic>{
        'messages': history,
        'add_generation_prompt': addAssistant,
        'tools': tools?.map((tool) => tool.toJson()).toList(),
      },
      defaults: {if (!enableThinking) 'reasoning_effort': 'none'},
    );
    final thinkingForcedOpen = isThinkingForcedOpen(
      prompt,
      startTag: thinkingStartTag,
    );
    final grammar = _toolGrammar(
      tools,
      required:
          metadata[internalToolChoiceMetadataKey] == ToolChoice.required.name,
      parallel: metadata[internalParallelToolCallsMetadataKey] == 'true',
    );
    return LlamaChatTemplateResult(
      prompt: prompt,
      format: format.index,
      grammar: grammar == null || !thinkingForcedOpen
          ? grammar
          : ToolCallGrammarUtils.afterForcedOpenThought(
              grammar,
              thinkingEndTag,
            ),
      thinkingForcedOpen: thinkingForcedOpen,
      additionalStops: additionalStops,
      preservedTokens: preservedTokens,
    );
  }

  @override
  String? buildGrammar(List<ToolDefinition>? tools) =>
      _toolGrammar(tools, required: false, parallel: false);

  @override
  String? buildRequiredGrammar(List<ToolDefinition>? tools) =>
      _toolGrammar(tools, required: true, parallel: false);

  static List<String> _textRules() =>
      ToolCallGrammarUtils.excludingRules('olala-text', const [_channelEnd]);

  /// The whole reply after the analysis channel, as the parse reads it.
  static String? _toolGrammar(
    List<ToolDefinition>? tools, {
    required bool required,
    required bool parallel,
  }) {
    if (tools == null || tools.isEmpty) return null;
    requireUniqueToolNames(tools, format: 'Olala');
    final literal = ToolCallGrammarUtils.literal;
    final converter = JsonSchemaConverter();
    final calls = <String>[];
    for (var i = 0; i < tools.length; i++) {
      final name = tools[i].name;
      if (name.contains(_nameEnd)) {
        throw LlamaUnsupportedException(
          'Olala cannot represent tool name "$name" in its <name> element, '
          'which ends at the first $_nameEnd.',
        );
      }
      final schema = tools[i].toJsonSchema();
      converter.resolveRefs(schema, schema);
      final arguments = converter.visit(schema, 'olala-call-$i-arguments');
      converter.rules['olala-call-$i'] =
          '${literal('<call id="')} [^"]+ ${literal('">')} space '
          '${literal('<name>$name$_nameEnd')} space '
          '${literal('<arguments>')} $arguments ${literal('</arguments>')} '
          'space ${literal('</call>')}';
      calls.add('olala-call-$i');
    }
    final call = '(olala-call space)';
    final repeated = required
        ? (parallel ? '$call+' : call)
        : (parallel ? '$call*' : '$call?');
    final buffer = StringBuffer()
      ..writeln(
        required
            ? 'root ::= olala-final? olala-tools'
            : 'root ::= olala-tools | olala-final olala-tools?',
      )
      ..writeln(
        'olala-final ::= ${literal(_finalHeader)} olala-text '
        '${literal(_channelEnd)}',
      )
      ..writeln(
        'olala-tools ::= ${literal(_toolsHeader)} space '
        '${literal('<toolcalls>')} space $repeated '
        '${literal('</toolcalls>')} space ${literal(_channelEnd)}',
      )
      ..writeln('olala-call ::= ${calls.join(' | ')}');
    _textRules().forEach(buffer.writeln);
    appendJsonRules(buffer, converter);
    return buffer.toString();
  }

  @override
  String buildResponseFormatGrammar(
    Map<String, dynamic> responseSchema, {
    required bool enableThinking,
    required bool thinkingForcedOpen,
    required String prompt,
  }) {
    final literal = ToolCallGrammarUtils.literal;
    final grammar = [
      'root ::= ${literal(_finalHeader)} olala-response-schema '
          '${literal(_channelEnd)}',
      responseFormatGrammar(responseSchema)
          .replaceFirst(
            RegExp(r'^root ::= ', multiLine: true),
            'olala-response-schema ::= ',
          )
          .trimRight(),
      '',
    ].join('\n');
    return thinkingForcedOpen
        ? ToolCallGrammarUtils.afterForcedOpenThought(grammar, thinkingEndTag)
        : grammar;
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
    bool jsonResponse = false,
  }) {
    final schemas = parseToolCalls
        ? toolSchemas(tools)
        : const <String, Map<String, dynamic>>{};
    final content = StringBuffer();
    final reasoning = StringBuffer();
    final calls = <LlamaCompletionChunkToolCall>[];
    var i = 0;
    // The reply continues the prompt: an analysis channel the prompt opened
    // runs to the first end marker, whatever the body starts with.
    var inPromptAnalysis = thinkingForcedOpen;
    while (i < output.length || inPromptAnalysis) {
      String? name;
      var headerStart = i;
      var bodyStart = i;
      if (inPromptAnalysis) {
        inPromptAnalysis = false;
        name = 'analysis';
      } else {
        final next = output.indexOf(_channelStart, i);
        if (next < 0) {
          final stray = output.substring(i);
          content.write(
            isPartial
                ? stray.substring(
                    0,
                    _visibleLength(stray, const [_channelStart, _channelEnd]),
                  )
                : stray,
          );
          break;
        }
        content.write(output.substring(i, next));
        headerStart = next;
        final rest = output.substring(next + _channelStart.length);
        var pending = false;
        for (final candidate in [
          'analysis',
          'final',
          if (parseToolCalls) 'tools',
        ]) {
          final header = '$candidate$_content';
          if (rest.startsWith(header)) {
            name = candidate;
            bodyStart = next + _channelStart.length + header.length;
            break;
          }
          if (rest.length < header.length && header.startsWith(rest)) {
            pending = true;
          }
        }
        if (name == null) {
          if (pending) {
            if (!isPartial) content.write(output.substring(next));
            break;
          }
          content.write(_channelStart);
          i = next + _channelStart.length;
          continue;
        }
      }

      var textStart = bodyStart;
      var from = bodyStart;
      var target = name == 'analysis' ? reasoning : content;
      if (name == 'tools') {
        final section = _parseTools(output, bodyStart, schemas, calls.length);
        final parsed = section.calls;
        if (parsed != null) {
          calls.addAll(parsed);
          i = section.end;
          continue;
        }
        if (section.incomplete && isPartial) break;
        textStart = headerStart;
        target = content;
      } else if (name == 'final' && jsonResponse) {
        from = JsonValueScanner().consume(output, bodyStart);
      }
      final end = output.indexOf(_channelEnd, from);
      var bodyEnd = end < 0 ? output.length : end;
      if (end < 0 && isPartial) {
        bodyEnd =
            from + _visibleLength(output.substring(from), const [_channelEnd]);
      }
      target.write(output.substring(textStart, bodyEnd));
      if (end < 0) break;
      i = end + _channelEnd.length;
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

  static ({List<LlamaCompletionChunkToolCall>? calls, int end, bool incomplete})
  _parseTools(
    String output,
    int bodyStart,
    Map<String, Map<String, dynamic>> schemas,
    int firstIndex,
  ) {
    const malformed = (calls: null, end: -1, incomplete: false);
    const incomplete = (calls: null, end: -1, incomplete: true);
    var i = bodyStart;
    var cut = false;

    void space() {
      while (i < output.length && isProtocolWhitespace(output.codeUnitAt(i))) {
        i++;
      }
    }

    bool literal(String value) {
      if (output.startsWith(value, i)) {
        i += value.length;
        return true;
      }
      cut = value.startsWith(output.substring(i));
      return false;
    }

    String? until(String close) {
      final end = output.indexOf(close, i);
      if (end < 0) {
        cut = true;
        return null;
      }
      final text = output.substring(i, end);
      i = end + close.length;
      return text;
    }

    ({List<LlamaCompletionChunkToolCall>? calls, int end, bool incomplete})
    fail() => cut ? incomplete : malformed;

    space();
    if (!literal('<toolcalls>')) return fail();
    space();
    final calls = <LlamaCompletionChunkToolCall>[];
    while (!output.startsWith('</toolcalls>', i)) {
      if (!literal('<call id="')) {
        cut = cut || '</toolcalls>'.startsWith(output.substring(i));
        return fail();
      }
      final id = until('"');
      if (id == null) return fail();
      if (!literal('>')) return fail();
      space();
      if (!literal('<name>')) return fail();
      final name = until(_nameEnd);
      if (name == null) return fail();
      final schema = schemas[name];
      if (name.isEmpty || (schemas.isNotEmpty && schema == null)) {
        return malformed;
      }
      space();
      if (!literal('<arguments>')) return fail();
      final scanner = JsonValueScanner();
      final jsonStart = i;
      i = scanner.consume(output, i);
      if (!scanner.isComplete) return incomplete;
      final raw = output.substring(jsonStart, i);
      Object? arguments = ToolCallParsingUtils.decodeJsonValue(raw);
      if (arguments is! Map<String, dynamic> ||
          !ToolCallParsingUtils.hasUniqueJsonObjectKeys(raw)) {
        return malformed;
      }
      if (schema != null) {
        final validated = validateToolSchemaValue(arguments, schema);
        if (!validated.valid) return malformed;
        arguments = validated.value;
      }
      space();
      if (!literal('</arguments>')) return fail();
      space();
      if (!literal('</call>')) return fail();
      space();
      calls.add(
        ToolCallParsingUtils.createFunctionToolCall(
          index: firstIndex + calls.length,
          id: id,
          name: name,
          arguments: arguments,
        ),
      );
    }
    i += '</toolcalls>'.length;
    final afterSection = i;
    space();
    if (output.startsWith(_channelEnd, i)) {
      return (calls: calls, end: i + _channelEnd.length, incomplete: false);
    }
    return (calls: calls, end: afterSection, incomplete: false);
  }
}
