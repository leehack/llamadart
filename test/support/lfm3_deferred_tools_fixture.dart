import 'dart:convert';
import 'dart:io';

import 'package:llamadart/src/core/models/chat/chat_message.dart';
import 'package:llamadart/src/core/models/chat/chat_role.dart';
import 'package:llamadart/src/core/models/chat/content_part.dart';
import 'package:llamadart/src/core/models/inference/tool_choice.dart';
import 'package:llamadart/src/core/models/tools/tool_definition.dart';
import 'package:llamadart/src/core/models/tools/tool_param.dart';

/// test/fixtures/lfm3_deferred_tools_upstream.json.
final Map<String, dynamic> lfm3DeferredToolsUpstream =
    jsonDecode(
          File(
            'test/fixtures/lfm3_deferred_tools_upstream.json',
          ).readAsStringSync(),
        )
        as Map<String, dynamic>;

/// The rows of [lfm3DeferredToolsUpstream].
List<Map<String, dynamic>> get lfm3DeferredToolRows =>
    (lfm3DeferredToolsUpstream['deferred_tools'] as List)
        .cast<Map<String, dynamic>>();

/// The `media_references` rows of [lfm3DeferredToolsUpstream].
List<Map<String, dynamic>> get lfm3MediaReferenceRows =>
    (lfm3DeferredToolsUpstream['media_references'] as List)
        .cast<Map<String, dynamic>>();

/// The Dart request of a fixture [row].
///
/// A `media_marker` part of a `tool` message is an image in the result's
/// `content`.
({
  List<ToolDefinition> tools,
  List<LlamaChatMessage> messages,
  ToolChoice toolChoice,
  bool thinking,
})
lfm3DeferredToolRequest(Map<String, dynamic> row) => (
  tools: [
    for (final tool in (row['tools'] as List? ?? const []))
      _toolFrom(tool as Map<String, dynamic>),
  ],
  messages: [
    for (final message in row['messages'] as List)
      _messageFrom(message as Map<String, dynamic>),
  ],
  toolChoice: switch (row['tool_choice'] as String?) {
    'required' => ToolChoice.required,
    'none' => ToolChoice.none,
    _ => ToolChoice.auto,
  },
  thinking: row['thinking'] as bool? ?? false,
);

ToolDefinition _toolFrom(Map<String, dynamic> json) {
  final function = json['function'] as Map<String, dynamic>;
  final parameters = function['parameters'] as Map<String, dynamic>;
  final required = (parameters['required'] as List? ?? const []).toSet();
  return ToolDefinition(
    name: function['name'] as String,
    description: function['description'] as String,
    parameters: [
      for (final MapEntry(:key, :value)
          in (parameters['properties'] as Map<String, dynamic>).entries)
        switch ((value as Map)['type']) {
          'string' => ToolParam.string(key, required: required.contains(key)),
          'integer' => ToolParam.integer(key, required: required.contains(key)),
          final type => throw ArgumentError('Unexpected type $type'),
        },
    ],
    deferLoading: function['defer_loading'] as bool? ?? false,
  );
}

LlamaChatMessage _messageFrom(Map<String, dynamic> json) {
  final role = LlamaChatRole.values.byName(json['role'] as String);
  final content = json['content'];
  final calls = json['tool_calls'] as List?;
  if (calls != null) {
    return LlamaChatMessage.withContent(
      role: role,
      content: [
        for (final call in calls.cast<Map<String, dynamic>>())
          LlamaToolCallContent(
            id: call['id'] as String,
            name: (call['function'] as Map)['name'] as String,
            arguments:
                jsonDecode((call['function'] as Map)['arguments'] as String)
                    as Map<String, dynamic>,
            rawJson: (call['function'] as Map)['arguments'] as String,
          ),
      ],
    );
  }
  if (role == LlamaChatRole.tool) {
    final parts = content is List ? content.cast<Map<String, dynamic>>() : null;
    if (parts == null) {
      return LlamaChatMessage.withContent(
        role: role,
        content: [
          LlamaToolResultContent(
            id: json['tool_call_id'] as String,
            name: json['name'] as String,
            result: content,
          ),
        ],
      );
    }
    // The result text, then its content, then its references.
    final references = parts.indexWhere(
      (part) => part['type'] == 'tool_reference',
    );
    final body = references < 0 ? parts : parts.sublist(0, references);
    final tail = references < 0 ? const [] : parts.sublist(references);
    if (tail.any((part) => part['type'] != 'tool_reference')) {
      throw ArgumentError(
        'Only trailing tool_reference parts are expressible.',
      );
    }
    final text = body.isNotEmpty && body.first['type'] == 'text';
    return LlamaChatMessage.withContent(
      role: role,
      content: [
        LlamaToolResultContent(
          id: json['tool_call_id'] as String,
          name: json['name'] as String,
          result: text ? body.first['text'] : null,
          content: [
            for (final part in body.skip(text ? 1 : 0))
              switch (part['type']) {
                'text' => LlamaTextContent(part['text'] as String),
                'media_marker' => const LlamaImageContent(path: 'image.png'),
                final type => throw ArgumentError('Unexpected part $type'),
              },
          ],
          toolReferences: [
            for (final part in tail) (part as Map)['name'] as String,
          ],
        ),
      ],
    );
  }
  return LlamaChatMessage.fromText(role: role, text: content as String);
}
