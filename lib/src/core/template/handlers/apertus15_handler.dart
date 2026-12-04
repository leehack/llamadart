import 'package:dinja/dinja.dart';

import '../../grammar/json_schema_converter.dart';
import '../../models/chat/chat_message.dart';
import '../../models/chat/chat_template_result.dart';
import '../../models/inference/tool_choice.dart';
import '../../models/tools/tool_definition.dart';
import '../chat_format.dart';
import '../chat_parse_result.dart';
import '../chat_template_handler.dart';
import '../peg_chat_parser.dart';
import '../peg_parser_builder.dart';
import '../response_format.dart';
import '../template_internal_metadata.dart';
import '../tool_call_grammar_utils.dart';

/// Handles Apertus v1.5 assistant history, reasoning, and single-key tool calls.
class Apertus15Handler extends ChatTemplateHandler
    implements ToolSchemaAwareChatTemplateHandler {
  static const _thoughtStart = '<|inner_prefix|>';
  static const _thoughtEnd = '<|inner_suffix|>';
  static const _callStart = '<|tools_prefix|>';
  static const _callEnd = '<|tools_suffix|>';

  static final _textParser = _buildParser(const [], required: false);
  static final _unrestrictedParser = _buildParser(null, required: false);

  @override
  ChatFormat get format => ChatFormat.apertus15;

  @override
  String get thinkingStartTag => _thoughtStart;

  @override
  String get thinkingEndTag => _thoughtEnd;

  @override
  List<String> get additionalStops => const [];

  @override
  List<String> get preservedTokens => const [
    _thoughtStart,
    _thoughtEnd,
    _callStart,
    _callEnd,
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
    final usesBlocks = detectChatFormat(templateSource) == format;
    final serialized = templateMessages(
      messages,
      templateSource: templateSource,
      typedContent: !usesBlocks,
    );
    final prompt = renderTemplate(
      Template(templateSource),
      metadata: metadata,
      context: {
        'messages': usesBlocks ? _adjustMessages(serialized) : serialized,
        'add_generation_prompt': addAssistant,
        'tools': tools?.map((tool) => tool.toJson()).toList(growable: false),
        'enable_thinking': enableThinking,
        'bos_token': metadata['tokenizer.ggml.bos_token'] ?? '',
        'eos_token': metadata['tokenizer.ggml.eos_token'] ?? '',
      },
    );

    final choice = metadata[internalToolChoiceMetadataKey];
    final hasTools =
        choice != ToolChoice.none.name && tools != null && tools.isNotEmpty;
    final required = hasTools && choice == ToolChoice.required.name;
    final parallel = metadata[internalParallelToolCallsMetadataKey] == 'true';
    final lazy = hasTools && !required;
    return LlamaChatTemplateResult(
      prompt: prompt,
      format: format.index,
      grammar: hasTools
          ? _callGrammar(tools, parallel: parallel, required: !lazy)
          : null,
      grammarLazy: lazy,
      grammarTriggers: lazy
          ? const [GrammarTrigger(type: 0, value: _callStart)]
          : const [],
      preservedTokens: preservedTokens,
      parser: hasTools
          ? _buildParser(tools, required: required, parallel: parallel)
          : _textParser,
    );
  }

  // The upstream template rejects a history mixing string and block assistant turns.
  static List<Map<String, dynamic>> _adjustMessages(
    List<Map<String, dynamic>> messages,
  ) {
    for (final message in messages) {
      if (message['role'] != 'assistant') continue;
      final reasoning = message.remove('reasoning_content');
      final content = message['content'];
      final calls = message.remove('tool_calls');
      message['content'] = {
        'blocks': [
          if (reasoning is String && reasoning.isNotEmpty)
            {'type': 'thoughts', 'text': reasoning},
          if (content is String && content.isNotEmpty)
            {'type': 'response', 'text': content},
          if (calls is List && calls.isNotEmpty)
            {'type': 'tool_calls', 'calls': calls},
        ],
      };
    }
    return messages;
  }

  @override
  String? buildGrammar(List<ToolDefinition>? tools) =>
      tools == null || tools.isEmpty
      ? null
      : _callGrammar(tools, parallel: true, required: false);

  static String _callGrammar(
    List<ToolDefinition> tools, {
    required bool parallel,
    required bool required,
  }) {
    final variants = [
      for (final tool in tools)
        <String, dynamic>{
          'type': 'object',
          'properties': {tool.name: tool.toJsonSchema()},
          'required': [tool.name],
          'additionalProperties': false,
        },
    ];
    final grammar = JsonSchemaConverter.convert({
      'type': 'array',
      'items': variants.length == 1 ? variants.single : {'anyOf': variants},
      'minItems': 1,
      if (!parallel) 'maxItems': 1,
    });
    return [
      _replaceRoot(grammar, (root) {
        final section =
            '"$_callStart" apertus-space ($root) apertus-space "$_callEnd"?';
        return required
            ? 'apertus-thought? apertus-prelude $section .*'
            : section;
      }),
      r'apertus-space ::= [ \t\r\n]*',
      if (required) ..._thoughtRules,
      if (required)
        ...ToolCallGrammarUtils.excludingRules('apertus-prelude', [_callStart]),
    ].join('\n');
  }

  @override
  String buildResponseFormatGrammar(
    Map<String, dynamic> responseSchema, {
    required bool enableThinking,
    required bool thinkingForcedOpen,
    required String prompt,
  }) => [
    _replaceRoot(
      responseFormatGrammar(responseSchema),
      (root) => 'apertus-thought? ($root)',
    ),
    ..._thoughtRules,
  ].join('\n');

  static List<String> get _thoughtRules => [
    'apertus-thought ::= "$_thoughtStart" apertus-thought-body "$_thoughtEnd"',
    ...ToolCallGrammarUtils.excludingRules('apertus-thought-body', [
      _thoughtEnd,
    ]),
  ];

  static String _replaceRoot(
    String grammar,
    String Function(String) expression,
  ) => grammar.trimRight().replaceFirstMapped(
    RegExp(r'^root ::= (.+)$', multiLine: true),
    (match) => 'root ::= ${expression(match[1]!)}',
  );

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
    String? parser,
  }) => PegChatParser.parse(
    parser: !parseToolCalls
        ? _textParser
        : parser ??
              (tools == null
                  ? _unrestrictedParser
                  : _buildParser(tools, required: false)),
    format: ChatFormat.pegNative,
    output: output,
    isPartial: isPartial,
    parseToolCalls: parseToolCalls,
    accumulateContent: true,
    emptyPartialArguments: '{',
  );

  static String _buildParser(
    List<ToolDefinition>? tools, {
    required bool required,
    bool parallel = true,
  }) {
    final p = ChatPegNativeBuilder();
    final thought = p.optional(
      p.literal(_thoughtStart) +
          p.reasoning(p.until(_thoughtEnd)) +
          p.literal(_thoughtEnd),
    );
    if (tools != null && tools.isEmpty) {
      p.setRoot(thought + p.content(p.rest()) + p.end());
      return p.save();
    }

    PegParser call(PegParser name) {
      // The full key is atomic so a partial parse cannot expose a tool name
      // before the colon, even if one declared name prefixes another.
      final key = p.atomic(
        p.toolOpen(p.literal('{')) +
            p.space() +
            p.literal('"') +
            p.toolName(name) +
            p.literal('"') +
            p.space() +
            p.literal(':'),
      );
      return p.tool(
        key +
            p.space() +
            p.toolArgs(p.json()) +
            p.space() +
            p.toolClose(p.literal('}')),
      );
    }

    final choice = tools == null
        ? call(p.jsonStringContent())
        : p.choice([for (final tool in tools) call(p.literal(tool.name))]);
    final calls = parallel
        ? choice + p.zeroOrMore(p.space() + p.literal(',') + p.space() + choice)
        : choice;
    final section =
        p.literal(_callStart) +
        p.space() +
        p.literal('[') +
        p.space() +
        calls +
        p.space() +
        p.literal(']') +
        p.space() +
        p.optional(p.literal(_callEnd));
    p.setRoot(
      thought +
          p.content(p.until(_callStart)) +
          (required ? section : p.optional(section)) +
          p.content(p.rest()) +
          p.end(),
    );
    return p.save();
  }
}
