import 'dart:convert';
import 'dart:math';

import 'package:dinja/dinja.dart';

import '../../exceptions.dart';
import '../../models/chat/chat_message.dart';
import '../../models/chat/chat_role.dart';
import '../../models/chat/chat_template_result.dart';
import '../../models/chat/completion_chunk.dart';
import '../../models/chat/content_part.dart';
import '../../models/inference/tool_choice.dart';
import '../../models/tools/tool_definition.dart';
import '../chat_format.dart';
import '../chat_parse_result.dart';
import '../chat_template_handler.dart';
import '../media_placeholders.dart';
import '../response_format.dart';
import '../template_internal_metadata.dart';
import '../tool_call_grammar_utils.dart';
import '../tool_call_parsing_utils.dart';
import 'xml_argument_grammar.dart';

const _model = '<|message_model|>';
const _user = '<|message_user|>';
const _thinking = '<|content_thinking|>';
const _text = '<|content_text|>';
const _invoke = '<|content_invoke_tool_json|>';
const _end = '<|end_message|>';

/// Renders and parses the message blocks shared by Inkling 1 and Inkling 2.
class InklingHandler extends ChatTemplateHandler {
  static final _toolMembers = RegExp(
    r'\{[ \t\r\n]*"name"[ \t\r\n]*:[ \t\r\n]*'
    r'("(?:[^"\\\x00-\x1f]|\\(?:["\\/bfnrt]|u[0-9a-fA-F]{4}))*")'
    r'[ \t\r\n]*,[ \t\r\n]*"args"[ \t\r\n]*:[ \t\r\n]*',
  );
  static final _toolEnd = RegExp(r'[ \t\r\n]*\}<\|end_message\|>');

  @override
  ChatFormat get format => ChatFormat.inkling;

  @override
  bool get handlesMultimodalRendering => true;

  @override
  String get thinkingStartTag => _thinking;

  @override
  String get thinkingEndTag => _end;

  @override
  List<String> get additionalStops => const ['<|content_model_end_sampling|>'];

  @override
  List<String> get preservedTokens => const [
    _model,
    _thinking,
    _text,
    _invoke,
    _end,
  ];

  @override
  TemplateToolCallSerialization get toolCallSerialization =>
      TemplateToolCallSerialization.normalizeOnly;

  @override
  LlamaChatTemplateResult render({
    required String templateSource,
    required List<LlamaChatMessage> messages,
    required Map<String, String> metadata,
    bool addAssistant = true,
    List<ToolDefinition>? tools,
    bool enableThinking = true,
  }) => _render(
    templateSource: templateSource,
    messages: messages,
    metadata: metadata,
    addAssistant: addAssistant,
    tools: tools,
    enableThinking: enableThinking,
  );

  @override
  LlamaChatTemplateResult renderWithMultimodalContent({
    required String templateSource,
    required List<LlamaChatMessage> messages,
    required Map<String, String> metadata,
    bool addAssistant = true,
    List<ToolDefinition>? tools,
    bool enableThinking = true,
    String mediaMarker = mtmdMediaMarker,
  }) {
    final random = Random.secure();
    String sentinel;
    do {
      sentinel = List.generate(
        16,
        (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
      ).join();
    } while (messages.any((message) => message.content.contains(sentinel)));

    final substituted = [
      for (final message in messages)
        if (message.parts.any(_isMedia))
          _mediaMessage(message, sentinel)
        else
          message,
    ];
    return _render(
      templateSource: templateSource,
      messages: substituted,
      metadata: metadata,
      addAssistant: addAssistant,
      tools: tools,
      enableThinking: enableThinking,
      splitMedia: (prompt) {
        final split = inklingSplitMedia(prompt, sentinel, mediaMarker);
        if (split.contains(sentinel)) {
          throw LlamaUnsupportedException(
            'The Inkling template does not render image parts as user text blocks.',
          );
        }
        return split;
      },
    );
  }

  static bool _isMedia(LlamaContentPart part) =>
      part is LlamaImageContent ||
      part is LlamaAudioContent ||
      part is LlamaVideoContent;

  static LlamaChatMessage _mediaMessage(
    LlamaChatMessage message,
    String sentinel,
  ) {
    if (message.parts.any((part) => part is LlamaAudioContent)) {
      throw LlamaUnsupportedException(
        'Inkling chat templates support still images and do not accept audio input.',
      );
    }
    if (message.parts.any((part) => part is LlamaVideoContent)) {
      throw LlamaUnsupportedException(
        'Inkling chat templates support still images and do not accept video input.',
      );
    }
    if (message.role != LlamaChatRole.user) {
      throw LlamaUnsupportedException(
        'Inkling image content requires a user message.',
      );
    }
    final text = StringBuffer();
    var afterMedia = false;
    for (final part in message.parts) {
      if (part is LlamaImageContent) {
        text.write('<$sentinel-image>');
        afterMedia = true;
      } else if (part is LlamaTextContent) {
        if (!afterMedia && text.isNotEmpty) text.write('\n');
        text.write(part.text);
        afterMedia = false;
      }
    }
    return message.copyWith(
      parts: [
        LlamaTextContent('<$sentinel-start>$text<$sentinel-end>'),
        for (final part in message.parts)
          if (part is! LlamaImageContent && part is! LlamaTextContent) part,
      ],
    );
  }

  LlamaChatTemplateResult _render({
    required String templateSource,
    required List<LlamaChatMessage> messages,
    required Map<String, String> metadata,
    required bool addAssistant,
    required List<ToolDefinition>? tools,
    required bool enableThinking,
    String Function(String)? splitMedia,
  }) {
    var prompt = renderTemplate(
      Template(templateSource),
      metadata: metadata,
      defaults: {if (!enableThinking) 'reasoning_effort': 'none'},
      context: {
        'messages': templateMessages(
          messages,
          templateSource: templateSource,
          typedTextParts: true,
        ),
        'add_generation_prompt': addAssistant,
        'tools': tools?.map((tool) => tool.toJson()).toList(),
        'bos_token': metadata['tokenizer.ggml.bos_token'] ?? '',
        'eos_token': metadata['tokenizer.ggml.eos_token'] ?? '',
      },
    );
    if (splitMedia != null) prompt = splitMedia(prompt);
    final parallel = metadata[internalParallelToolCallsMetadataKey] == 'true';
    return withSingleToolCall(
      LlamaChatTemplateResult(
        prompt: prompt,
        format: format.index,
        grammar: _callGrammar(
          tools,
          required:
              metadata[internalToolChoiceMetadataKey] ==
              ToolChoice.required.name,
          parallel: parallel,
          prefilled: addAssistant && prompt.endsWith(_model),
        ),
        grammarLazy: false,
        additionalStops: additionalStops,
        preservedTokens: preservedTokens,
      ),
      single: tools != null && tools.isNotEmpty && !parallel,
    );
  }

  /// Parses [output] as llama.cpp's Inkling parser does, except that text
  /// blocks after a tool call stay content.
  ///
  /// With [singleToolCall], as for a request without parallel tool calls, only
  /// the first call is returned; later calls are dropped. A call whose `args`
  /// is not a JSON object keeps its name and takes `{}` as arguments. Output
  /// outside the blocks, such as prose without block markers, is dropped.
  @override
  ChatParseResult parse(
    String output, {
    bool isPartial = false,
    bool parseToolCalls = true,
    bool thinkingForcedOpen = false,
    bool singleToolCall = false,
  }) {
    final content = StringBuffer();
    final reasoning = StringBuffer();
    final calls = <LlamaCompletionChunkToolCall>[];
    var cursor = 0;
    while (cursor < output.length) {
      final hasHeader = output.startsWith(_model, cursor);
      if (hasHeader) {
        cursor += _model.length;
      } else if (cursor != 0) {
        break;
      }
      final inThought = output.startsWith(_thinking, cursor);
      final inText = output.startsWith(_text, cursor);
      if (inThought || inText) {
        cursor += inThought ? _thinking.length : _text.length;
        final end = output.indexOf(_end, cursor);
        final endOfBody = end < 0
            ? ToolCallParsingUtils.literalOpening(output, const [_end], cursor)
            : end;
        (inThought ? reasoning : content).write(
          output.substring(cursor, endOfBody),
        );
        if (end < 0) break;
        cursor = end + _end.length;
        continue;
      }

      if (parseToolCalls) {
        final invoke = output.indexOf(_invoke, cursor);
        final nextHeader = output.indexOf(_model, cursor);
        if (invoke >= 0 && (nextHeader < 0 || invoke < nextHeader)) {
          final tool = _readTool(output, invoke + _invoke.length, calls.length);
          if (tool != null) {
            if (!singleToolCall || calls.isEmpty) calls.add(tool.call);
            cursor = tool.end;
            continue;
          }
        }
      }
      break;
    }
    return ChatParseResult(
      content: content.toString(),
      reasoningContent: reasoning.isEmpty ? null : reasoning.toString(),
      toolCalls: calls,
    );
  }

  static ({LlamaCompletionChunkToolCall call, int end})? _readTool(
    String output,
    int start,
    int index,
  ) {
    final members = _toolMembers.matchAsPrefix(output, start);
    if (members == null) return null;
    final name = jsonDecode(members[1]!) as String;
    if (name.isEmpty) return null;
    final args = ToolCallParsingUtils.extractLeadingJsonValue(
      output,
      members.end,
    );
    if (args == null) return null;
    final end = _toolEnd.matchAsPrefix(output, args.end);
    if (end == null) return null;
    return (
      call: ToolCallParsingUtils.createFunctionToolCall(
        index: index,
        name: name,
        arguments: output.startsWith('{', members.end)
            ? output.substring(members.end, args.end)
            : '{}',
        assignFallbackId: false,
      ),
      end: end.end,
    );
  }

  @override
  String? buildGrammar(List<ToolDefinition>? tools) =>
      _callGrammar(tools, required: false, parallel: true, prefilled: false);

  @override
  String buildResponseFormatGrammar(
    Map<String, dynamic> responseSchema, {
    required bool enableThinking,
    required bool thinkingForcedOpen,
    required String prompt,
  }) {
    final schemaGrammar = responseFormatGrammar(responseSchema);
    final literal = ToolCallGrammarUtils.literal;
    return [
      'root ::= ${_beforeLastBlock('inkling-thought', prefilled: prompt.endsWith(_model))}'
          '${literal(_text)} inkling-schema ${literal(_end)}',
      'inkling-thought ::= ${literal(_thinking)} inkling-block-text ${literal(_end)}',
      ...ToolCallGrammarUtils.excludingRules('inkling-block-text', [_end]),
      schemaGrammar
          .replaceFirst('root ::= ', 'inkling-schema ::= ')
          .trimRight(),
      '',
    ].join('\n');
  }

  static String? _callGrammar(
    List<ToolDefinition>? tools, {
    required bool required,
    required bool parallel,
    required bool prefilled,
  }) {
    if (tools == null || tools.isEmpty) return null;
    final literal = ToolCallGrammarUtils.literal;
    final header = literal(_model);
    final invoke = literal(_invoke);
    final end = literal(_end);
    // The templates show specs and history with sorted keys.
    final values = ToolArgumentRules(anyPropertyOrder: true);
    final names = [for (final tool in tools) tool.name];
    final otherName = required
        ? null
        : values.converter.visitStringExcept(names, 'inkling-other-name');
    final argsRules = [
      for (final (index, tool) in tools.indexed)
        _argsRule(
          'inkling-args-$index',
          values.object(tool.toJsonSchema(), 'args-$index'),
        ),
    ];
    final body = otherName == null
        ? 'inkling-json-string inkling-args'
        : '(${[for (final (index, name) in names.indexed) '${literal(jsonEncode(name))} inkling-args-$index', '$otherName inkling-args'].join(' | ')})';
    final jsonRules = StringBuffer();
    final anyArguments = values.object(const {}, 'any');
    values.writeTo(jsonRules);
    final grammar = [
      if (required) ...[
        'root ::= ${_beforeLastBlock('inkling-block', prefilled: prefilled)}'
            'inkling-call${parallel ? ' ($header inkling-call)*' : ''}',
        'inkling-block ::= (${literal(_thinking)} | ${literal(_text)}) inkling-block-text $end',
        ...ToolCallGrammarUtils.excludingRules('inkling-block-text', [_end]),
        'inkling-call ::= ${List.generate(tools.length, (i) => 'inkling-tool-$i').join(' | ')}',
        for (final (index, tool) in tools.indexed)
          'inkling-tool-$index ::= ${literal(tool.name)}? $invoke inkling-name-key '
              '${literal(jsonEncode(tool.name))} inkling-args-$index $end',
      ] else ...[
        // The trigger is part of the eager grammar, so even free text cannot
        // bypass validation after it has emitted the tool token.
        'root ::= inkling-before-call ($invoke inkling-body'
            '${parallel ? ' ($header inkling-before-call $invoke inkling-body)*' : ''})?',
        'inkling-body ::= inkling-name-key $body $end',
        ...ToolCallGrammarUtils.excludingRules('inkling-before-call', [
          _invoke,
        ]),
        r'inkling-json-string ::= "\"" ([^"\\\x00-\x1f] | "\\" (["\\/bfnrt] | "u" [0-9a-fA-F]{4}))* "\""',
      ],
      r'inkling-ws ::= [ \t\r\n]*',
      r'inkling-name-key ::= "{" inkling-ws "\"name\"" inkling-ws ":" inkling-ws',
      if (!required) _argsRule('inkling-args', anyArguments),
      ...argsRules,
      jsonRules.toString().trimRight(),
      '',
    ];
    return grammar.join('\n');
  }

  static String _argsRule(String name, String json) =>
      '$name ::= inkling-ws "," inkling-ws "\\"args\\"" inkling-ws ":" '
      'inkling-ws $json inkling-ws "}"';

  static String _beforeLastBlock(String rule, {required bool prefilled}) {
    final header = ToolCallGrammarUtils.literal(_model);
    return prefilled
        ? '($rule ($header $rule)* $header)? '
        : '($header $rule)* $header ';
  }
}

/// Splits marked user text as llama.cpp does before handing it to mtmd,
/// which supplies Inkling's image opening token. Only the supplied sentinels
/// define boundaries, so literal media and message markers stay in the text.
String inklingSplitMedia(String prompt, String sentinel, String mediaMarker) {
  final block = RegExp(
    '${RegExp.escape('$_user$_text<$sentinel-start>')}(.*?)'
    '${RegExp.escape('<$sentinel-end>$_end')}',
    dotAll: true,
  );
  return prompt.replaceAllMapped(block, (match) {
    final text = match[1]!.split('<$sentinel-image>');
    return [
      for (final (index, part) in text.indexed) ...[
        if (index > 0) '$_user$mediaMarker$_end',
        if (part.isNotEmpty) '$_user$_text$part$_end',
      ],
    ].join();
  });
}
