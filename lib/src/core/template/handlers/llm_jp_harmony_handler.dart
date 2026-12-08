import '../../grammar/json_schema_converter.dart';
import '../../models/chat/chat_template_result.dart';
import '../../models/tools/tool_definition.dart';
import '../chat_format.dart';
import '../tool_call_grammar_utils.dart';
import 'gpt_oss_handler.dart';

/// Handler for LLM-jp Harmony v1 templates (`chat_format=llm-jp-harmony-v1`).
///
/// LLM-jp-4.1 writes GPT-OSS frames, but its tokenizer puts a space after
/// every special token, and it separates parallel calls with `<|end|>`.
class LlmJpHarmonyHandler extends GptOssHandler {
  @override
  ChatFormat get format => ChatFormat.llmJpHarmony;

  @override
  bool get spacedSpecialTokens => true;

  // llama.cpp's patterns: a recipient that starts the reply or follows an
  // assistant header, in the role or the channel header.
  @override
  List<GrammarTrigger> get toolGrammarTriggers => const <GrammarTrigger>[
    GrammarTrigger(type: 2, value: r'^\s+to$'),
    GrammarTrigger(
      type: 2,
      value: r'^<\|channel\|>\s*(?:commentary|analysis)\s+to=functions$',
    ),
    GrammarTrigger(type: 2, value: r'<\|start\|>\s*assistant(\s+to)'),
    GrammarTrigger(
      type: 2,
      value:
          r'<\|start\|>\s*assistant'
          r'(<\|channel\|>\s*(?:commentary|analysis)\s+to)',
    ),
  ];

  @override
  String? toolGrammar(
    List<ToolDefinition>? tools, {
    required bool required,
    required bool parallel,
  }) {
    if (tools == null || tools.isEmpty) {
      return null;
    }
    String literal(String value) => ToolCallGrammarUtils.literal(value);

    final converter = JsonSchemaConverter();
    final calls = <String>[];
    for (var i = 0; i < tools.length; i++) {
      final schema = tools[i].toJsonSchema();
      converter.resolveRefs(schema, schema);
      final args = converter.visit(schema, 'tool-$i-args');
      final recipient = literal(' to=functions.${tools[i].name}');
      calls.add('tool-$i');
      converter.rules['tool-$i'] =
          '$recipient channel constraint message $args | '
          'channel $recipient constraint message $args';
    }
    // The prompt ends with the assistant header, so a required call may
    // follow analysis and commentary messages without one before the first.
    final root = required ? '(any start)* tool-call' : 'tool-call';
    return [
      'root ::= $root',
      'tool-call ::= tool-choice${parallel ? ' (end start tool-choice)*' : ''}',
      'tool-choice ::= ${calls.join(' | ')}',
      'start ::= ${literal('<|start|>')} [ ]* ${literal('assistant')}',
      'end ::= ${literal('<|end|>')}',
      'channel ::= ${literal('<|channel|>')} [ ]* '
          '(${literal('commentary')} | ${literal('analysis')})',
      'constraint ::= '
          '(space (${literal('<|constrain|>')} [ ]*)? [A-Za-z0-9_-]+)?',
      // One space only: the rest of the body is the message.
      'message ::= ${literal('<|message|>')} " "?',
      if (required) ...[
        'any ::= channel message message-content end',
        ...ToolCallGrammarUtils.excludingRules('message-content', ['<|end|>']),
      ],
      for (final rule
          in converter.rules.entries.toList()
            ..sort((a, b) => a.key.compareTo(b.key)))
        '${rule.key} ::= ${rule.value}',
    ].join('\n');
  }
}
