import '../../models/chat/chat_message.dart';
import '../../models/chat/chat_template_result.dart';
import '../../models/tools/tool_definition.dart';
import '../chat_format.dart';
import '../chat_parse_result.dart';
import '../chat_template_handler.dart';
import '../thinking_utils.dart';
import '../tool_call_grammar_utils.dart';
import '../tool_call_parsing_utils.dart';
import '../tool_schema_utils.dart';
import 'specialized_handler_utils.dart';

/// GigaChat V3 renders a single JSON tool call as its own role.
class GigachatV3Handler extends DirectJinjaHandler
    implements ToolSchemaAwareChatTemplateHandler {
  static const _messageSeparator = '<|message_sep|>\n\n';
  static const _roleSeparator = '<|role_sep|>\n';
  static const _toolCallPrefix =
      '${_messageSeparator}function call$_roleSeparator';

  /// Holds back a potential call while its protocol markers are arriving.
  static int toolCallOpening(String text, [int from = 0]) =>
      ToolCallParsingUtils.literalOpening(text, const [
        '<|message_sep|>',
      ], from);

  @override
  ChatFormat get format => ChatFormat.gigachatV3;

  @override
  bool get parsesThoughtBeforeEndTag => false;

  @override
  List<String> get additionalStops => const [];

  @override
  List<String> get preservedTokens => const [_messageSeparator, _roleSeparator];

  @override
  List<String> get grammarTriggerValues => const [_toolCallPrefix];

  @override
  LlamaChatTemplateResult render({
    required String templateSource,
    required List<LlamaChatMessage> messages,
    required Map<String, String> metadata,
    bool addAssistant = true,
    List<ToolDefinition>? tools,
    bool enableThinking = true,
  }) {
    final rendered = super.render(
      templateSource: templateSource,
      messages: messages,
      metadata: metadata,
      addAssistant: addAssistant,
      tools: tools,
      enableThinking: enableThinking,
    );
    if (tools?.isNotEmpty ?? false) return rendered;
    return withThoughtMarksOf(
      LlamaChatTemplateResult(
        prompt: rendered.prompt,
        format: rendered.format,
        additionalStops: rendered.additionalStops,
        preservedTokens: preservedTokens,
        thinkingForcedOpen: rendered.thinkingForcedOpen,
      ),
      rendered,
    );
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
    if (!parseToolCalls) return ChatParseResult(content: output.trim());

    final opening = output.indexOf(_toolCallPrefix);
    if (opening < 0) {
      return ChatParseResult(
        content:
            (isPartial
                    ? hideIncompleteProtocolSuffix(output, _toolCallPrefix)
                    : output)
                .trim(),
      );
    }

    final content = output.substring(0, opening).trim();
    final payload = output.substring(opening + _toolCallPrefix.length).trim();
    final call = ToolCallParsingUtils.decodeJsonValue(payload);
    if (call is Map<String, dynamic> &&
        call.length == 2 &&
        call.keys.first == 'name') {
      final name = call['name'];
      final arguments = call['arguments'];
      final schemas = toolSchemas(tools);
      final schema = schemas[name];
      if (name is String &&
          name.isNotEmpty &&
          arguments is Map<String, dynamic> &&
          ToolCallParsingUtils.hasUniqueJsonObjectKeys(payload) &&
          (schemas.isEmpty ||
              schema != null &&
                  validateToolSchemaValue(arguments, schema).valid)) {
        return ChatParseResult(
          content: content,
          toolCalls: [
            ToolCallParsingUtils.createFunctionToolCall(
              index: 0,
              name: name,
              arguments: arguments,
              assignFallbackId: false,
            ),
          ],
        );
      }
    }
    return ChatParseResult(content: isPartial ? content : output.trim());
  }

  @override
  String? buildGrammar(List<ToolDefinition>? tools) {
    if (tools == null || tools.isEmpty) return null;
    requireUniqueToolNames(tools, format: 'GigaChat V3');
    return ToolCallGrammarUtils.buildWrappedObjectGrammar(
      tools: tools,
      prefix: _toolCallPrefix,
      suffix: '',
    );
  }

  @override
  String? buildRequiredGrammar(List<ToolDefinition>? tools) {
    final grammar = buildGrammar(tools);
    if (grammar == null) return null;
    return [
      'root ::= gigachat-content? gigachat-call',
      grammar.replaceFirst('root ::= ', 'gigachat-call ::= '),
      ...ToolCallGrammarUtils.excludingRules('gigachat-content', const [
        _messageSeparator,
      ]),
    ].join('\n');
  }
}
