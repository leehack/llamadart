import 'package:dinja/dinja.dart';

import '../../grammar/json_schema_converter.dart';

import '../../models/chat/chat_message.dart';
import '../../models/chat/chat_role.dart';
import '../../models/chat/chat_template_result.dart';
import '../../models/chat/content_part.dart';
import '../../models/inference/tool_choice.dart';
import '../../models/tools/tool_definition.dart';
import '../../models/tools/tool_param.dart';
import '../chat_format.dart';
import '../chat_parse_result.dart';
import '../chat_template_handler.dart';
import '../tool_call_grammar_utils.dart';
import 'specialized_handler_utils.dart';
import 'xml_argument_grammar.dart';
import '../template_internal_metadata.dart';
import '../thinking_utils.dart';
import '../tool_schema_utils.dart';
import '../xml_tool_call_format.dart';

/// Handler for Qwen Coder and Qwen3.6 XML tool-call formats.
///
/// Uses `<tool_call><function=...><parameter=...>` envelopes.
class Qwen3CoderXmlHandler extends ChatTemplateHandler
    implements ToolSchemaAwareChatTemplateHandler {
  static const List<String> _qwenPreservedTokens = <String>[
    '<think>',
    '</think>',
    '<tool_call>',
    '</tool_call>',
    '<function=',
    '</function>',
    '<parameter=',
    '</parameter>',
  ];

  @override
  ChatFormat get format => ChatFormat.qwen3CoderXml;

  @override
  TemplateToolCallSerialization get toolCallSerialization =>
      TemplateToolCallSerialization.normalizeOnly;

  @override
  List<String> get additionalStops => ['<|im_end|>', '</s>'];

  @override
  List<String> get preservedTokens => _qwenPreservedTokens;

  @override
  LlamaChatTemplateResult render({
    required String templateSource,
    required List<LlamaChatMessage> messages,
    required Map<String, String> metadata,
    bool addAssistant = true,
    List<ToolDefinition>? tools,
    bool enableThinking = true,
  }) {
    final template = Template(templateSource);
    var prompt = renderTemplate(
      template,
      metadata: metadata,
      context: {
        'messages': templateMessages(messages, templateSource: templateSource),
        'add_generation_prompt': addAssistant,
        'tools': tools?.map((t) => t.toJson()).toList(),
        'enable_thinking': enableThinking,
        'bos_token': metadata['tokenizer.ggml.bos_token'] ?? '<|im_start|>',
        'eos_token': metadata['tokenizer.ggml.eos_token'] ?? '<|im_end|>',
      },
    );

    final toolChoice = metadata[internalToolChoiceMetadataKey];
    final parallelToolCalls =
        metadata[internalParallelToolCallsMetadataKey] == 'true';
    final toolChoiceRequired = toolChoice == ToolChoice.required.name;
    // Under ToolChoice.none the template gets the tools only to render tool
    // references; as in llama.cpp, no call is allowed.
    if (toolChoice == ToolChoice.none.name) tools = null;
    // llama.cpp takes no thought from a reply to a template without one, and
    // its first call may then leave out `<tool_call>`, as Qwen3-Coder does.
    // llamadart takes such a call only for a required call, so that another
    // reply may write a declared `<function=name>` as text: llama.cpp ends the
    // content there and its lazy grammar starts there.
    final templateHasThought = templateSource.contains('<think>');
    final thinkingForcedClosed =
        isThinkingForcedClosed(prompt) || !templateHasThought;
    var thinkingForcedOpen = false;
    var thoughtClosed = false;
    if (isThinkingForcedOpen(prompt, startTag: '<think>')) {
      if (!enableThinking) {
        prompt = '${prompt.trimRight()}</think>\n';
        thoughtClosed = true;
      } else {
        thinkingForcedOpen = true;
      }
    }

    final hasTools = tools != null && tools.isNotEmpty;
    final bareFirstCall = hasTools && toolChoiceRequired && !templateHasThought;
    final rendered = LlamaChatTemplateResult(
      prompt: prompt,
      format: format.index,
      grammar: _callGrammar(
        tools,
        parallelToolCalls: parallelToolCalls,
        textBeforeCalls: true,
        callsOptional: !toolChoiceRequired,
        bareFirstCall: bareFirstCall,
      ),
      grammarLazy: false,
      thinkingForcedOpen: thinkingForcedOpen,
      additionalStops: getStops(
        hasTools: hasTools,
        enableThinking: enableThinking,
      ),
      preservedTokens: preservedTokens,
    );
    return withCompactThought(
      withBareFirstCall(
        withSingleToolCall(
          withThoughtClosedForThinkingOff(
            withThinkingForcedClosed(rendered, closed: thinkingForcedClosed),
            closed: thoughtClosed,
          ),
          single: hasTools && !parallelToolCalls,
        ),
        bare: bareFirstCall,
      ),
      compact: _closesThoughtCompactly(template, templateSource, metadata),
    );
  }

  /// Whether the template closes a thought, with thinking off, as
  /// `<think></think>`.
  ///
  /// llama.cpp (`1579b025`, `common/parsers/qwen3-coder.cpp:25-46`) then ends
  /// a budgeted thought with `</think>` rather than `\n</think>`. It probes
  /// only what the generation prompt adds, the tail of a render with one short
  /// user message that a render without the generation prompt lacks, so a
  /// thought the template writes into the turn itself does not count. A
  /// template that cannot render that message, or fails arithmetic on it, keeps
  /// the line break. Like llama.cpp, the probe uses the default clock and
  /// omits the request's `chat_template_kwargs`.
  bool _closesThoughtCompactly(
    Template template,
    String templateSource,
    Map<String, String> metadata,
  ) {
    if (!templateSource.contains('<think>')) return false;
    final probeMetadata = {...metadata}
      ..remove(internalChatTemplateKwargsMetadataKey)
      ..remove(internalTemplateNowMetadataKey);
    String probe({required bool generationPrompt}) => renderTemplate(
      template,
      metadata: probeMetadata,
      context: {
        'messages': templateMessages(const [
          LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'x'),
        ], templateSource: templateSource),
        'add_generation_prompt': generationPrompt,
        'enable_thinking': false,
        'bos_token': metadata['tokenizer.ggml.bos_token'] ?? '<|im_start|>',
        'eos_token': metadata['tokenizer.ggml.eos_token'] ?? '<|im_end|>',
      },
    );
    try {
      final without = probe(generationPrompt: false);
      final withPrompt = probe(generationPrompt: true);
      final limit = without.length < withPrompt.length
          ? without.length
          : withPrompt.length;
      var shared = 0;
      while (shared < limit &&
          without.codeUnitAt(shared) == withPrompt.codeUnitAt(shared)) {
        shared++;
      }
      return withPrompt.substring(shared).endsWith('<think></think>');
    } on Object {
      // dinja reports some template faults as Errors, such as `//` by zero or
      // an empty list index, where llama.cpp's probe catches the template
      // error and keeps the line break.
      return false;
    }
  }

  /// Whether [templateSource] renders deferred tools as LFM3 does.
  ///
  /// The probe declares a listed tool and four deferred ones, each with a
  /// name, description and parameter found nowhere else in it. Without
  /// references the prompt must hold the name, description and parameter of
  /// the first tool once and nothing of the others. With one tool result that
  /// has text and references two of them, out of declaration order, and a
  /// later result that references a third, the prompt must hold the name,
  /// description and parameter of each referenced tool once, in that order
  /// after the result text and inside its tool turn, nothing of the fourth,
  /// the listed tool once, and neither `tool_reference` nor `defer_loading`.
  /// A definition is inside its tool turn when neither the end of a turn
  /// nor the start of another comes between the turn's start and the
  /// definition; the probe reads both from how the template renders the
  /// user turn and the tool turn.
  ///
  /// It is a probe of this one request, not a proof: for any other request
  /// the template decides what the prompt holds, as it does in llama.cpp.
  /// Like [_closesThoughtCompactly], it uses the default clock and omits the
  /// request's `chat_template_kwargs`; a template that fails to render the
  /// probe does not render deferred tools.
  bool rendersDeferredTools(
    String templateSource,
    Map<String, String> metadata,
  ) {
    String marker(String tool, String field) =>
        'llamadart_probe_${tool}_$field';
    List<String> markers(String tool) => [
      for (final field in const ['name', 'description', 'parameter'])
        marker(tool, field),
    ];
    ToolDefinition tool(String id, {bool deferLoading = true}) =>
        ToolDefinition(
          name: marker(id, 'name'),
          description: marker(id, 'description'),
          parameters: [ToolParam.string(marker(id, 'parameter'))],
          deferLoading: deferLoading,
        );
    final tools = [
      tool('listed', deferLoading: false),
      for (final id in const ['b', 'c', 'd', 'e']) tool(id),
    ];
    final firstUser = marker('user', '1');
    final secondUser = marker('user', '2');
    final resultText = marker('result', '1');
    List<LlamaChatMessage> toolTurn(
      String id,
      Object? result,
      List<String> references,
    ) => [
      LlamaChatMessage.withContent(
        role: LlamaChatRole.assistant,
        content: [
          LlamaToolCallContent(
            id: id,
            name: marker('listed', 'name'),
            arguments: const {},
            rawJson: '{}',
          ),
        ],
      ),
      LlamaChatMessage.withContent(
        role: LlamaChatRole.tool,
        content: [
          LlamaToolResultContent(
            id: id,
            name: marker('listed', 'name'),
            result: result,
            toolReferences: [
              for (final tool in references) marker(tool, 'name'),
            ],
          ),
        ],
      ),
    ];
    final probeMetadata = {...metadata}
      ..remove(internalChatTemplateKwargsMetadataKey)
      ..remove(internalTemplateNowMetadataKey);
    String probe(Template template, {required bool references}) =>
        renderTemplate(
          template,
          metadata: probeMetadata,
          context: {
            'messages': templateMessages([
              LlamaChatMessage.fromText(
                role: LlamaChatRole.user,
                text: firstUser,
              ),
              if (references) ...[
                ...toolTurn('c0', resultText, const ['c', 'b']),
                const LlamaChatMessage.fromText(
                  role: LlamaChatRole.assistant,
                  text: 'x',
                ),
                LlamaChatMessage.fromText(
                  role: LlamaChatRole.user,
                  text: secondUser,
                ),
                ...toolTurn('c1', null, const ['e']),
              ],
            ], templateSource: templateSource),
            'tools': tools.map((tool) => tool.toJson()).toList(),
            'add_generation_prompt': false,
            'enable_thinking': false,
            'bos_token': metadata['tokenizer.ggml.bos_token'] ?? '<|im_start|>',
            'eos_token': metadata['tokenizer.ggml.eos_token'] ?? '<|im_end|>',
          },
        );
    // The offset of [text] where [prompt] holds it once, otherwise null.
    int? once(String prompt, String text) {
      final first = prompt.indexOf(text);
      return first < 0 || prompt.indexOf(text, first + 1) >= 0 ? null : first;
    }

    bool absent(String prompt, Iterable<String> tools) =>
        !tools.expand(markers).any(prompt.contains);
    try {
      final template = Template(templateSource);
      final listed = markers('listed');
      final unreferenced = probe(template, references: false);
      if (listed.any((text) => once(unreferenced, text) == null) ||
          !absent(unreferenced, const ['b', 'c', 'd', 'e']) ||
          unreferenced.contains('defer_loading')) {
        return false;
      }
      final revealed = probe(template, references: true);
      // The calls also name the listed tool.
      if (listed.skip(1).any((text) => once(revealed, text) == null) ||
          !absent(revealed, const ['d']) ||
          revealed.contains('defer_loading') ||
          revealed.contains('tool_reference')) {
        return false;
      }
      // Ascending offsets put every definition after the result text and in
      // reference order.
      final starts = <String, int>{};
      final ends = <String, int>{};
      var last = -1;
      for (final (name, group) in [
        ('user 1', [firstUser]),
        ('result', [resultText]),
        ('c', markers('c')),
        ('b', markers('b')),
        ('user 2', [secondUser]),
        ('e', markers('e')),
      ]) {
        final offsets = [for (final text in group) once(revealed, text)];
        if (offsets.contains(null)) return false;
        final sorted = offsets.cast<int>().toList()..sort();
        if (sorted.first <= last) return false;
        starts[name] = sorted.first;
        last = sorted.last;
        ends[name] = last;
      }

      // The end of the user turn, and the start shared by the user and tool
      // turns.
      final userAt = unreferenced.indexOf(firstUser);
      final turnEnd = unreferenced.substring(userAt + firstUser.length).trim();
      if (turnEnd.isEmpty) return false;
      String opening(String prompt, int at) {
        final previousEnd = prompt.lastIndexOf(turnEnd, at);
        return prompt.substring(
          previousEnd < 0 ? 0 : previousEnd + turnEnd.length,
          at,
        );
      }

      final resultAt = starts['result']!;
      final toolOpening = opening(revealed, resultAt).trim();
      final userOpening = opening(unreferenced, userAt).trim();
      var shared = 0;
      while (shared < toolOpening.length &&
          shared < userOpening.length &&
          toolOpening[shared] == userOpening[shared]) {
        shared++;
      }
      final turnStart = toolOpening.substring(0, shared).trim();
      if (turnStart.isEmpty) return false;
      bool inTurn(int from, int to) {
        final between = revealed.substring(from, to);
        return !between.contains(turnEnd) && !between.contains(turnStart);
      }

      final secondTool = revealed.lastIndexOf(toolOpening, starts['e']);
      return inTurn(resultAt + resultText.length, ends['b']!) &&
          inTurn(secondTool + toolOpening.length, ends['e']!);
    } on Object {
      return false;
    }
  }

  /// llama.cpp's Qwen3-Coder call grammar for [tools].
  ///
  /// Each call is in its own `<tool_call>` scope, only one without
  /// [parallelToolCalls], and framed by line breaks as the parser reads it:
  /// the required arguments first, in any order up to six of them, then the
  /// optional ones, in any order and possibly repeated. A string `enum` or
  /// `const` is one of its values, unlike llama.cpp; any other value that may
  /// be a string is any text up to the first `\n</parameter>\n`; any other is
  /// JSON for its schema. With [textBeforeCalls], text without a call opening
  /// precedes the calls, as llama.cpp's grammar scans for the first
  /// `<tool_call>` itself rather than waiting for a trigger. With
  /// [callsOptional], as for `ToolChoice.auto`, the reply may have no call.
  /// With [bareFirstCall], the first call may leave out `<tool_call>\n` and a
  /// declared tool's `<function=…>` is a call opening.
  static String? _callGrammar(
    List<ToolDefinition>? tools, {
    required bool parallelToolCalls,
    bool textBeforeCalls = false,
    bool callsOptional = false,
    bool bareFirstCall = false,
  }) {
    if (tools == null || tools.isEmpty) {
      return null;
    }
    const format = XmlToolCallFormat.qwen3Coder;
    const valueEnd = '\n</parameter>\n';
    final literal = ToolCallGrammarUtils.literal;
    final converter = JsonSchemaConverter();
    final rules = <String>[];
    final valueEnds = ValueEndRules(converter);
    String? stringValue;
    final toolRules = <String>[];
    for (var toolIndex = 0; toolIndex < tools.length; toolIndex++) {
      final tool = tools[toolIndex];
      final schema = tool.toJsonSchema();
      converter.resolveRefs(schema, schema);
      final requiredNames = schemaRequired(schema);
      final requiredRules = <String>[];
      final optionalRules = <String>[];
      var argumentIndex = 0;
      for (final MapEntry(:key, :value) in schemaProperties(schema).entries) {
        final argumentRule = 'tool-$toolIndex-arg-${argumentIndex++}';
        final choices = stringChoicesRule(value, end: valueEnd);
        final valueRule = choices != null
            ? '$choices ${literal(valueEnd)}'
            : mayBeString(value)
            ? stringValue ??= addThroughRules(rules, 'xml-arg-string', valueEnd)
            : '${valueEnds.visit(value, '$argumentRule-schema')} '
                  '${literal(valueEnd)}';
        rules.add(
          '$argumentRule ::= ${literal('<parameter=$key>\n')} $valueRule',
        );
        (requiredNames.contains(key) ? requiredRules : optionalRules).add(
          argumentRule,
        );
      }
      final arguments = [
        if (requiredRules.isNotEmpty)
          permutedArguments(rules, 'tool-$toolIndex-args', requiredRules),
        if (optionalRules.isNotEmpty) '(${optionalRules.join(' | ')})*',
      ];
      final toolRule = 'tool-$toolIndex';
      rules.add(
        '$toolRule ::= ${literal('<function=${tool.name}>\n')} '
        '${arguments.isEmpty ? '' : '${arguments.join(' ')} '}'
        '${literal('</function>\n')}',
      );
      toolRules.add(toolRule);
    }

    final body =
        '(${toolRules.join(' | ')}) ${literal(format.scopeEnd)} tool-call-space';
    final scopeStart = literal('${format.scopeStart}\n');
    final firstCall = bareFirstCall ? 'tool-call-first' : 'tool-call';
    final calls = '$firstCall${parallelToolCalls ? ' tool-call*' : ''}';
    final buffer = StringBuffer()
      ..writeln(
        'root ::= ${textBeforeCalls ? 'text-before-calls ' : ''}'
        '${callsOptional ? '($calls)?' : calls}',
      )
      ..writeln('tool-call ::= $scopeStart $body');
    if (bareFirstCall) {
      buffer.writeln('tool-call-first ::= $scopeStart? $body');
    }
    if (textBeforeCalls) {
      ToolCallGrammarUtils.excludingRules('text-before-calls', [
        format.scopeStart,
        if (bareFirstCall)
          for (final tool in tools) format.bareCallOpening(tool.name),
      ]).forEach(buffer.writeln);
    }
    buffer.writeln(r'tool-call-space ::= | " " | "\n"{1,2} [ \t]{0,20}');
    rules.forEach(buffer.writeln);
    valueEnds.writeTo(buffer);
    return buffer.toString();
  }

  @override
  ChatParseResult parse(
    String output, {
    bool isPartial = false,
    bool parseToolCalls = true,
    bool thinkingForcedOpen = false,
  }) {
    return parseWithTools(
      output,
      isPartial: isPartial,
      parseToolCalls: parseToolCalls,
      thinkingForcedOpen: thinkingForcedOpen,
    );
  }

  /// Parses Qwen XML using declared tool schemas when [tools] is supplied.
  ///
  /// As in llama.cpp, the content ends at the first `<tool_call>`, the calls
  /// are those of the valid scopes that follow it, only the first with
  /// [singleToolCall], and the rest of the reply is dropped, so an invalid
  /// call never becomes an executable tool delta. With [thoughtTagsAreText],
  /// all of [output] is content and tool calls. With [bareFirstCall], a
  /// declared tool's `<function=…>` also ends the content and starts the
  /// first call, as `<tool_call>` would.
  @override
  ChatParseResult parseWithTools(
    String output, {
    List<ToolDefinition>? tools,
    bool isPartial = false,
    bool parseToolCalls = true,
    bool thinkingForcedOpen = false,
    bool thoughtTagsAreText = false,
    bool singleToolCall = false,
    bool bareFirstCall = false,
  }) {
    final result = parseXmlToolCalls(
      bareFirstCall && parseToolCalls && tools != null
          ? _withFirstScopeStart(output, tools)
          : output,
      XmlToolCallFormat.qwen3Coder,
      schemas: tools == null ? null : toolSchemas(tools),
      isPartial: isPartial,
      parseToolCalls: parseToolCalls,
      thinkingForcedOpen: thinkingForcedOpen,
      extractsThought: !thoughtTagsAreText,
      // llama.cpp (`7fe450e1`) keeps escapes in Qwen3.5 reasoning, and
      // (`620d2225`) a forced-open thought as generated.
      unescapeReasoning: false,
      verbatimForcedThought: true,
      endsAtLastCall: true,
      maxToolCalls: singleToolCall ? 1 : null,
    );
    return ChatParseResult(
      content: result.content.trim(),
      reasoningContent: result.reasoningContent,
      toolCalls: result.toolCalls,
    );
  }

  /// [output] with `<tool_call>\n` before its first call opening when that is
  /// a declared tool's `<function=…>`.
  static String _withFirstScopeStart(
    String output,
    List<ToolDefinition> tools,
  ) {
    const format = XmlToolCallFormat.qwen3Coder;
    var first = output.indexOf(format.scopeStart);
    var bare = false;
    for (final tool in tools) {
      final index = output.indexOf(format.bareCallOpening(tool.name));
      if (index >= 0 && (first < 0 || index < first)) {
        first = index;
        bare = true;
      }
    }
    return bare
        ? '${output.substring(0, first)}${format.scopeStart}\n'
              '${output.substring(first)}'
        : output;
  }

  @override
  String? buildGrammar(List<ToolDefinition>? tools) {
    return _callGrammar(tools, parallelToolCalls: true);
  }
}
