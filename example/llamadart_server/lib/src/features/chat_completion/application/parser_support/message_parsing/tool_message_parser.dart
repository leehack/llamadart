import 'package:llamadart/llamadart.dart';

import '../../../../shared/openai_http_exception.dart';
import 'message_content_utils.dart';

LlamaChatMessage parseToolRoleMessage(
  Map<String, dynamic> message, {
  required Map<String, String> pendingToolNames,
}) {
  final toolCallId = message['tool_call_id'];
  if (toolCallId is! String || toolCallId.trim().isEmpty) {
    throw OpenAiHttpException.invalidRequest(
      '`tool_call_id` must be a non-empty string.',
      param: 'messages.tool_call_id',
    );
  }

  final name = pendingToolNames[toolCallId];
  if (name == null) {
    throw OpenAiHttpException.invalidRequest(
      '`tool_call_id` must reference an earlier assistant tool call.',
      param: 'messages.tool_call_id',
    );
  }

  if (!message.containsKey('content')) {
    throw OpenAiHttpException.invalidRequest(
      'Tool messages require `content`.',
      param: 'messages.content',
    );
  }

  final suppliedName = message['name'];
  if (suppliedName != null && suppliedName is! String) {
    throw OpenAiHttpException.invalidRequest(
      '`name` must be a string when provided on a tool message.',
      param: 'messages.name',
    );
  }
  if (suppliedName is String &&
      suppliedName.isNotEmpty &&
      suppliedName != name) {
    throw OpenAiHttpException.invalidRequest(
      'Tool message `name` must match the referenced assistant tool call.',
      param: 'messages.name',
    );
  }

  final rawContent = message['content'];
  final references = rawContent is List
      ? _toolReferencesIn(rawContent)
      : const <String>[];
  if (references.isNotEmpty) {
    return LlamaChatMessage.withContent(
      role: LlamaChatRole.tool,
      content: <LlamaContentPart>[
        LlamaToolResultContent(
          id: toolCallId,
          name: name,
          result: null,
          content: _textBeforeReferences(rawContent as List),
          toolReferences: references,
        ),
      ],
    );
  }

  final content = readContentAsString(rawContent);

  return LlamaChatMessage.withContent(
    role: LlamaChatRole.tool,
    content: <LlamaContentPart>[
      LlamaToolResultContent(id: toolCallId, name: name, result: content),
    ],
  );
}

List<String> _toolReferencesIn(List<Object?> parts) => [
  for (final part in parts)
    if (part is Map && part['type'] == 'tool_reference')
      switch (part['name']) {
        final String name when name.isNotEmpty => name,
        _ => throw OpenAiHttpException.invalidRequest(
          'A `tool_reference` part requires a non-empty `name`.',
          param: 'messages.content.name',
        ),
      },
];

/// `LlamaToolResultContent` renders its references after its text, so text
/// after a reference, and other part types, are refused.
List<LlamaContentPart> _textBeforeReferences(List<Object?> parts) {
  final text = <LlamaContentPart>[];
  var referenced = false;
  for (final part in parts) {
    if (part is Map && part['type'] == 'tool_reference') {
      referenced = true;
    } else if (!referenced &&
        part is Map &&
        part['type'] == 'text' &&
        part['text'] is String) {
      text.add(LlamaTextContent(part['text'] as String));
    } else {
      throw OpenAiHttpException.invalidRequest(
        'A tool message with `tool_reference` parts takes only `text` parts '
        'before them.',
        param: 'messages.content',
      );
    }
  }
  return text;
}
