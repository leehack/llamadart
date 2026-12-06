import 'dart:convert';

import '../../core/models/chat/tool_result_parts.dart';

/// Throws `LlamaUnsupportedException` when LiteRT-LM [tools] or [messages]
/// in their JSON form use deferred tools: a `defer_loading` key in a tool or
/// its `function`, or a `tool_reference` content part.
///
/// LiteRT-LM applies its own chat template, which renders neither. A raw
/// declaration is refused whatever the key's value, as the C API 1.0 client
/// already refuses the unknown key.
void rejectLiteRtLmDeferredToolJson({
  Iterable<Object?>? tools,
  Iterable<Object?>? messages,
  String runtime = 'LiteRT-LM',
}) {
  bool defers(Object? tool) =>
      tool is Map &&
      (tool.containsKey('defer_loading') ||
          switch (tool['function']) {
            final Map function => function.containsKey('defer_loading'),
            _ => false,
          });
  bool references(Object? message) {
    final content = message is Map ? message['content'] : null;
    final parts = content is Map ? [content] : content;
    return parts is List &&
        parts.any((part) => part is Map && part['type'] == 'tool_reference');
  }

  if ((tools?.any(defers) ?? false) || (messages?.any(references) ?? false)) {
    throw deferredToolsUnsupported(runtime);
  }
}

/// As [rejectLiteRtLmDeferredToolJson] for one encoded message.
void rejectLiteRtLmDeferredToolMessageJson(String messageJson) {
  if (!messageJson.contains('tool_reference')) return;
  final Object? message;
  try {
    message = jsonDecode(messageJson);
  } on FormatException {
    // The runtime reports malformed JSON.
    return;
  }
  rejectLiteRtLmDeferredToolJson(messages: [message]);
}
