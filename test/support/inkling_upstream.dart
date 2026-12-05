import 'dart:convert';
import 'dart:io';

import 'package:llamadart/llamadart.dart';

final inklingUpstreamVersions =
    (jsonDecode(File('test/fixtures/inkling_upstream.json').readAsStringSync())
            as Map<String, dynamic>)['versions']
        as Map<String, dynamic>;

List<ToolDefinition> get inklingTools => [
  ToolDefinition(
    name: 'special_function',
    description: '',
    parameters: [ToolParam.integer('arg1', required: true)],
  ),
  ToolDefinition(name: 'second', description: '', parameters: []),
];

const inklingResponseFormat = {
  'type': 'json_schema',
  'json_schema': {
    'schema': {
      'type': 'object',
      'properties': {
        'amount': {'type': 'integer'},
      },
      'required': ['amount'],
      'additionalProperties': false,
    },
  },
};

String inklingTemplate(String version) {
  final suffix = version == '1' ? '' : '-2-Small';
  return File(
    'test/fixtures/llama_cpp_templates/thinkingmachines-Inkling$suffix.jinja',
  ).readAsStringSync();
}

LlamaChatTemplateResult renderInkling(String source, String mode) {
  final required = mode.startsWith('required');
  final hasTools = required || mode.startsWith('auto');
  return ChatTemplateEngine.render(
    templateSource: source,
    messages: const [
      LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'Hello'),
    ],
    metadata: const {},
    tools: hasTools ? inklingTools : null,
    toolChoice: required ? ToolChoice.required : ToolChoice.auto,
    parallelToolCalls: mode.endsWith('Parallel'),
    responseFormat: mode == 'schema' ? inklingResponseFormat : null,
  );
}
