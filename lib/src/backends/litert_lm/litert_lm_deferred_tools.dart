import 'dart:convert';

import '../../core/models/chat/tool_result_parts.dart';
import '../../core/models/tools/tool_definition.dart';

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

/// Owned JSON copies of the `toJson()` of [tools], refused as
/// [rejectLiteRtLmDeferredToolJson] refuses them.
///
/// `ToolDefinition.toJson` can be overridden to return a map the tool keeps
/// and changes later. The copies are what is checked and what the runtime
/// gets, so a later change to that map reaches neither.
List<Map<String, dynamic>> liteRtLmToolDeclarations(
  Iterable<ToolDefinition> tools, {
  String runtime = 'LiteRT-LM',
}) {
  final declarations = [
    for (final tool in tools)
      jsonDecode(jsonEncode(tool.toJson())) as Map<String, dynamic>,
  ];
  rejectLiteRtLmDeferredToolJson(tools: declarations, runtime: runtime);
  return List.unmodifiable(declarations);
}

/// As [rejectLiteRtLmDeferredToolJson] for one encoded message.
///
/// The decoded message is checked, so every JSON spelling of a part type,
/// `\u` escapes included, is refused as the runtime would read it.
void rejectLiteRtLmDeferredToolMessageJson(String messageJson) {
  final Object? message;
  try {
    message = jsonDecode(messageJson);
  } on FormatException {
    // The runtime reports malformed JSON.
    return;
  }
  rejectLiteRtLmDeferredToolJson(messages: [message]);
}
