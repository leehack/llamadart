import 'package:dinja/dinja.dart';
import 'package:meta/meta.dart';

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
import '../tool_call_grammar_utils.dart';
import '../tool_call_parsing_utils.dart';

/// Handler for GPT-OSS format.
///
/// GPT-OSS responses are structured in `<|start|>assistant` message frames with
/// channel headers (`analysis`, `commentary`, `final`) and optional
/// `to=functions.<name>` tool-routing headers.
class GptOssHandler extends ChatTemplateHandler {
  static const String _assistantStart = '<|start|>assistant';
  static final RegExp _spacedAssistantStart = RegExp(r'<\|start\|> *assistant');
  static final RegExp _channel = RegExp(r'<\|channel\|>([a-zA-Z0-9_-]+)');
  static final RegExp _spacedChannel = RegExp(
    r'<\|channel\|> *([a-zA-Z0-9_-]+)',
  );
  static const String _messageTag = '<|message|>';
  static const String _endTag = '<|end|>';
  static const List<String> _gptOssPreservedTokens = <String>[
    '<|channel|>',
    '<|constrain|>',
    '<|message|>',
    '<|start|>',
    '<|end|>',
  ];

  /// Finds a possible assistant frame.
  static int toolCallOpening(String text, [int from = 0]) =>
      ToolCallParsingUtils.literalOpening(text, const [
        _assistantStart,
        '<|channel|>',
        'to=functions.',
      ], from);

  /// The first assistant frame start in [text] at or after [from], or null.
  /// With [spaced], spaces may follow `<|start|>`.
  static Match? frameStart(String text, int from, {required bool spaced}) {
    final Pattern pattern = spaced ? _spacedAssistantStart : _assistantStart;
    for (final match in pattern.allMatches(text, from)) {
      return match;
    }
    return null;
  }

  /// The length of the end of [text] that may begin an assistant frame start.
  static int partialFrameStartLength(String text, {required bool spaced}) {
    if (spaced) {
      final at = text.lastIndexOf('<|start|>');
      if (at >= 0) {
        var rest = at + '<|start|>'.length;
        while (rest < text.length && text[rest] == ' ') {
          rest++;
        }
        if ('assistant'.startsWith(text.substring(rest))) {
          return text.length - at;
        }
      }
    }
    for (var length = _assistantStart.length - 1; length > 0; length--) {
      if (text.endsWith(_assistantStart.substring(0, length))) return length;
    }
    return 0;
  }

  /// The channel a frame [header] names, or null. With [spaced], spaces may
  /// follow `<|channel|>`.
  static String? channelOf(String header, {required bool spaced}) =>
      (spaced ? _spacedChannel : _channel).firstMatch(header)?.group(1);

  bool _holdsContent(String header, {required bool parseToolCalls}) =>
      !consumesFrameHeader(header) &&
      !(parseToolCalls && _extractFunctionRecipient(header) != null) &&
      channelOf(header, spaced: spacedSpecialTokens) != 'analysis';

  /// Whether the answer frame of a response schema may end with `<|end|>`.
  @protected
  bool get optionalResponseFormatEnd => false;

  @override
  String buildResponseFormatGrammar(
    Map<String, dynamic> responseSchema, {
    required bool enableThinking,
    required bool thinkingForcedOpen,
    required String prompt,
  }) {
    final literal = ToolCallGrammarUtils.literal;
    final schema = responseFormatGrammar(responseSchema)
        .replaceFirst(
          RegExp(r'^root ::= ', multiLine: true),
          'harmony-response-schema ::= ',
        )
        .trimRight();
    final spaced = spacedSpecialTokens;
    final gap = spaced ? ' [ ]* ' : ' ';
    final message = spaced ? 'harmony-message' : literal(_messageTag);
    return [
      prompt.trimRight().endsWith(_assistantStart)
          ? 'root ::= (harmony-analysis harmony-start)* harmony-response-format'
          : 'root ::= (harmony-start harmony-analysis)* harmony-start '
                'harmony-response-format',
      'harmony-start ::= ${literal('<|start|>')}$gap${literal('assistant')}',
      'harmony-end ::= ${literal(_endTag)}',
      'harmony-analysis ::= ${literal('<|channel|>')}$gap${literal('analysis')} '
          '$message harmony-analysis-content harmony-end',
      spaced
          ? 'harmony-constraint ::= '
                '(space (${literal('<|constrain|>')} [ ]*)? [A-Za-z0-9_-]+)?'
          : 'harmony-constraint ::= '
                '([ ]+ ${literal('<|constrain|>')}? [A-Za-z0-9_-]+)?',
      if (spaced) 'harmony-message ::= ${literal(_messageTag)} " "?',
      'harmony-response-format ::= ${literal('<|channel|>')}$gap'
          '${literal('final')} harmony-constraint $message '
          'harmony-response-schema'
          '${optionalResponseFormatEnd ? ' harmony-end?' : ''}',
      ...ToolCallGrammarUtils.excludingRules('harmony-analysis-content', [
        _endTag,
      ]),
      schema,
      '',
    ].join('\n');
  }

  @override
  ChatFormat get format => ChatFormat.gptOss;

  /// Whether the tokenizer puts spaces after special tokens, so a frame
  /// header takes them after `<|start|>` and `<|channel|>`.
  @protected
  bool get spacedSpecialTokens => false;

  /// The grammar for a call to one of [tools], or null without tools.
  @protected
  String? toolGrammar(
    List<ToolDefinition>? tools, {
    required bool required,
    required bool parallel,
  }) => _buildGrammarWithOptions(tools, toolCallsRequired: required);

  /// The triggers of a lazy [toolGrammar].
  @protected
  List<GrammarTrigger> get toolGrammarTriggers => const <GrammarTrigger>[
    GrammarTrigger(type: 0, value: '<|channel|>commentary to=functions.'),
    GrammarTrigger(type: 0, value: '<|channel|>analysis to=functions.'),
    GrammarTrigger(type: 0, value: '<|start|>assistant to=functions.'),
    GrammarTrigger(type: 3, value: r'^( to=functions\.)[\s\S]*'),
  ];

  /// Whether a frame header addresses a recipient that the handler consumes
  /// without content, reasoning or a call.
  @protected
  bool consumesFrameHeader(String header) => false;

  @override
  List<String> get additionalStops => [];

  @override
  LlamaChatTemplateResult render({
    required String templateSource,
    required List<LlamaChatMessage> messages,
    required Map<String, String> metadata,
    bool addAssistant = true,
    List<ToolDefinition>? tools,
    bool enableThinking = true,
  }) {
    final renderedMessages =
        templateMessages(messages, templateSource: templateSource).map((json) {
          final reasoning = json['reasoning_content'];
          final toolCalls = json['tool_calls'];
          if (reasoning is String &&
              reasoning.isNotEmpty &&
              toolCalls is List &&
              toolCalls.isNotEmpty) {
            json['thinking'] = reasoning;
            // The template rejects a call message with both, as llama.cpp
            // drops the content.
            json.remove('content');
          }
          return json;
        }).toList();

    final template = Template(templateSource);
    final prompt = renderTemplate(
      template,
      metadata: metadata,
      context: {
        'messages': renderedMessages,
        'add_generation_prompt': addAssistant,
        'tools': tools?.map((t) => t.toJson()).toList(),
        'bos_token': metadata['tokenizer.ggml.bos_token'] ?? '<s>',
        'eos_token': metadata['tokenizer.ggml.eos_token'] ?? '</s>',
      },
    );

    final hasTools = tools != null && tools.isNotEmpty;
    final toolChoice = metadata[internalToolChoiceMetadataKey];
    final toolChoiceRequired = toolChoice == ToolChoice.required.name;
    return LlamaChatTemplateResult(
      prompt: prompt,
      format: format.index,
      grammar: toolGrammar(
        tools,
        required: toolChoiceRequired,
        parallel: metadata[internalParallelToolCallsMetadataKey] == 'true',
      ),
      grammarLazy: hasTools && !toolChoiceRequired,
      additionalStops: getStops(
        hasTools: hasTools,
        enableThinking: enableThinking,
      ),
      preservedTokens: _gptOssPreservedTokens,
      grammarTriggers: hasTools
          ? toolGrammarTriggers
          : const <GrammarTrigger>[],
    );
  }

  @override
  ChatParseResult parse(
    String output, {
    bool isPartial = false,
    bool parseToolCalls = true,
    bool thinkingForcedOpen = false,
    bool jsonFinal = false,
  }) {
    // The model's generation prompt already ends with an assistant header.
    // Reconstruct only a protocol continuation, never ordinary answer text.
    final leading = output.trimLeft();
    if (leading.startsWith('<|channel|>')) {
      output = '$_assistantStart$leading';
    } else if (leading.startsWith('to=functions.')) {
      output = '$_assistantStart $leading';
    }
    final reasoningParts = <String>[];
    final contentParts = <String>[];
    final toolCalls = <LlamaCompletionChunkToolCall>[];

    var cursor = 0;
    while (cursor < output.length) {
      final frame = frameStart(output, cursor, spaced: spacedSpecialTokens);
      if (frame == null) {
        final trailing = output.substring(cursor).trim();
        if (trailing.isNotEmpty) {
          contentParts.add(trailing);
        }
        break;
      }

      if (frame.start > cursor) {
        final prelude = output.substring(cursor, frame.start).trim();
        if (prelude.isNotEmpty) {
          contentParts.add(prelude);
        }
      }

      final headerStart = frame.end;
      final messageIdx = output.indexOf(_messageTag, headerStart);
      if (messageIdx == -1) {
        break;
      }

      final header = output.substring(headerStart, messageIdx);
      final bodyStart = messageIdx + _messageTag.length;
      final endIdx = output.indexOf(
        _endTag,
        jsonFinal && _holdsContent(header, parseToolCalls: parseToolCalls)
            ? JsonValueScanner().consume(output, bodyStart)
            : bodyStart,
      );

      final body = endIdx == -1
          ? output.substring(bodyStart)
          : output.substring(bodyStart, endIdx);

      _consumeFrame(
        header: header,
        body: body,
        parseToolCalls: parseToolCalls,
        reasoningParts: reasoningParts,
        contentParts: contentParts,
        toolCalls: toolCalls,
      );

      if (endIdx == -1) {
        break;
      }
      cursor = endIdx + _endTag.length;
    }

    return ChatParseResult(
      content: contentParts.join('\n').trim(),
      reasoningContent: reasoningParts.isEmpty
          ? null
          : reasoningParts.join('\n'),
      toolCalls: toolCalls,
    );
  }

  void _consumeFrame({
    required String header,
    required String body,
    required bool parseToolCalls,
    required List<String> reasoningParts,
    required List<String> contentParts,
    required List<LlamaCompletionChunkToolCall> toolCalls,
  }) {
    final normalizedBody = body.trim();
    if (normalizedBody.isEmpty || consumesFrameHeader(header)) {
      return;
    }

    final channel = channelOf(header, spaced: spacedSpecialTokens);
    final functionName = _extractFunctionRecipient(header);

    if (functionName != null && parseToolCalls) {
      if (!ToolCallParsingUtils.hasUniqueJsonObjectKeys(normalizedBody)) {
        return;
      }
      toolCalls.add(
        ToolCallParsingUtils.createFunctionToolCall(
          index: toolCalls.length,
          name: functionName,
          arguments: _normalizeArguments(normalizedBody),
        ),
      );
      return;
    }

    if (channel == 'analysis') {
      reasoningParts.add(normalizedBody);
      return;
    }

    if (channel == 'final' || channel == 'commentary') {
      contentParts.add(normalizedBody);
      return;
    }

    contentParts.add(normalizedBody);
  }

  String? _extractFunctionRecipient(String header) {
    final match = RegExp(r'to=functions\.([^<\s]+)').firstMatch(header);
    return match?.group(1);
  }

  String _normalizeArguments(String rawBody) {
    return ToolCallParsingUtils.normalizeJsonArguments(
      rawBody,
      trimInput: true,
      wrapScalarsAsValue: true,
      emptyFallback: '{}',
    );
  }

  @override
  String? buildGrammar(List<ToolDefinition>? tools) {
    return toolGrammar(tools, required: false, parallel: true);
  }

  String? _buildGrammarWithOptions(
    List<ToolDefinition>? tools, {
    required bool toolCallsRequired,
  }) {
    if (tools == null || tools.isEmpty) {
      return null;
    }

    final converter = JsonSchemaConverter();
    final roleRules = <String>[];
    final channelRules = <String>[];
    final recipientRules = <String>[];

    converter.rules['channel'] =
        '${ToolCallGrammarUtils.literal('commentary')} | ${ToolCallGrammarUtils.literal('analysis')}';

    for (var i = 0; i < tools.length; i++) {
      final tool = tools[i];
      final schema = tool.toJsonSchema();
      converter.resolveRefs(schema, schema);
      final argsRule = converter.visit(schema, 'tool-$i-args');

      final roleRule = 'tool-$i-role-call';
      converter.rules[roleRule] =
          '${ToolCallGrammarUtils.literal('<|start|>assistant to=functions.${tool.name}<|channel|>')} channel ${ToolCallGrammarUtils.literal('<|message|>')} space $argsRule ${ToolCallGrammarUtils.literal('<|end|>')}';
      roleRules.add(roleRule);

      final channelRule = 'tool-$i-channel-call';
      converter.rules[channelRule] =
          '${ToolCallGrammarUtils.literal('<|channel|>')} channel ${ToolCallGrammarUtils.literal(' to=functions.${tool.name}<|message|>')} space $argsRule ${ToolCallGrammarUtils.literal('<|end|>')}';
      channelRules.add(channelRule);

      final recipientRule = 'tool-$i-recipient-call';
      converter.rules[recipientRule] =
          '${ToolCallGrammarUtils.literal(' to=functions.${tool.name}<|channel|>')} channel ${ToolCallGrammarUtils.literal('<|message|>')} space $argsRule ${ToolCallGrammarUtils.literal('<|end|>')}';
      recipientRules.add(recipientRule);
    }

    final buffer = StringBuffer()
      ..writeln('tool-call-role ::= ${roleRules.join(' | ')}')
      ..writeln('tool-call-channel ::= ${channelRules.join(' | ')}')
      ..writeln('tool-call-recipient ::= ${recipientRules.join(' | ')}');

    if (toolCallsRequired) {
      buffer.writeln(
        'root ::= tool-call-role | tool-call-channel | tool-call-recipient',
      );
    } else {
      buffer.writeln(
        'root ::= tool-call-role | tool-call-channel | tool-call-recipient',
      );
    }

    final otherRules = converter.rules.entries.toList(growable: false)
      ..sort((a, b) => a.key.compareTo(b.key));
    for (final entry in otherRules) {
      if (entry.key == 'root' ||
          entry.key == 'tool-call-role' ||
          entry.key == 'tool-call-channel' ||
          entry.key == 'tool-call-recipient') {
        continue;
      }
      buffer.writeln('${entry.key} ::= ${entry.value}');
    }

    return buffer.toString();
  }
}
