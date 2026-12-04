import 'dart:convert';
import 'dart:io';

import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/core/models/chat/chat_template_result.dart';
import 'package:llamadart/src/core/template/chat_template_engine.dart';

const apertus15TemplatePath =
    'test/fixtures/llama_cpp_templates/swiss-ai-Apertus-v1.5.jinja';

final apertus15Fixture =
    jsonDecode(File('test/fixtures/apertus15_upstream.json').readAsStringSync())
        as Map<String, dynamic>;
final apertus15Requests = apertus15Fixture['requests'] as Map<String, dynamic>;
final apertus15Tools = <ToolDefinition>[
  for (final tool in apertus15Fixture['tools'] as List)
    ToolDefinition(
      name: tool['function']['name'] as String,
      description: tool['function']['description'] as String,
      parameters: [ToolParam.string('city', required: true)],
    ),
];

List<LlamaChatMessage> _turns(bool history) => [
  for (final message
      in apertus15Fixture[history ? 'history' : 'messages'] as List)
    LlamaChatMessage.withContent(
      role: LlamaChatRole.values.byName(message['role'] as String),
      content: [
        if (message['role'] == 'tool')
          LlamaToolResultContent(
            name: message['name'] as String,
            id: message['tool_call_id'] as String,
            result: message['content'],
          )
        else ...[
          if (message['reasoning_content'] case final String reasoning)
            LlamaThinkingContent(reasoning),
          if (message['content'] case final String content)
            LlamaTextContent(content),
          for (final call in (message['tool_calls'] as List? ?? const []))
            LlamaToolCallContent(
              id: call['id'] as String,
              name: call['function']['name'] as String,
              rawJson: call['function']['arguments'] as String,
              arguments:
                  jsonDecode(call['function']['arguments'] as String)
                      as Map<String, dynamic>,
            ),
        ],
      ],
    ),
];

bool apertus15UsesTools(String label) =>
    label.startsWith('auto-') || label.startsWith('required');

bool apertus15ThinkingEnabled(String label) => !label.endsWith('-off');

LlamaChatTemplateResult renderApertus15(String label) =>
    ChatTemplateEngine.render(
      templateSource: File(apertus15TemplatePath).readAsStringSync(),
      messages: _turns(label == 'history'),
      metadata: const {},
      tools: apertus15UsesTools(label) || label == 'none' || label == 'history'
          ? apertus15Tools
          : null,
      toolChoice: label.startsWith('required')
          ? ToolChoice.required
          : label == 'none'
          ? ToolChoice.none
          : ToolChoice.auto,
      parallelToolCalls: label.endsWith('-parallel') || label == 'history',
      enableThinking: apertus15ThinkingEnabled(label),
      chatTemplateKwargs: label.startsWith('effort-')
          ? {'reasoning_effort': label.substring('effort-'.length)}
          : null,
      responseFormat: label.startsWith('response-')
          ? {
              'type': 'json_schema',
              'json_schema': {'schema': apertus15Fixture['response_schema']},
            }
          : null,
    );
