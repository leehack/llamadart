import 'package:llamadart/llamadart.dart';

import '../../../../shared/openai_http_exception.dart';
import 'tool_parameter_schema_parser.dart';

List<ToolDefinition>? parseToolDefinitions(Object? rawTools) {
  if (rawTools == null) {
    return null;
  }

  if (rawTools is! List) {
    throw OpenAiHttpException.invalidRequest(
      '`tools` must be an array.',
      param: 'tools',
    );
  }

  if (rawTools.isEmpty) {
    return null;
  }

  final tools = <ToolDefinition>[];

  for (final raw in rawTools) {
    if (raw is! Map) {
      throw OpenAiHttpException.invalidRequest(
        'Each tool must be an object.',
        param: 'tools',
      );
    }

    final tool = Map<String, dynamic>.from(raw);
    final type = tool['type'];
    if (type != 'function') {
      throw OpenAiHttpException.invalidRequest(
        'Only `type = "function"` tools are supported.',
        param: 'tools.type',
      );
    }

    final function = tool['function'];
    if (function is! Map) {
      throw OpenAiHttpException.invalidRequest(
        'Tool requires a `function` object.',
        param: 'tools.function',
      );
    }

    final functionMap = Map<String, dynamic>.from(function);

    final name = functionMap['name'];
    if (name is! String || name.isEmpty) {
      throw OpenAiHttpException.invalidRequest(
        'Tool function name must be a non-empty string.',
        param: 'tools.function.name',
      );
    }

    final description = functionMap['description'];
    if (description != null && description is! String) {
      throw OpenAiHttpException.invalidRequest(
        'Tool function description must be a string.',
        param: 'tools.function.description',
      );
    }

    // Both are validated before either is used; as in llama.cpp's server,
    // the one in `function` wins.
    final functionDefers = _readDeferLoading(
      functionMap,
      'tools.function.defer_loading',
    );
    final toolDefers = _readDeferLoading(tool, 'tools.defer_loading');

    tools.add(
      ToolDefinition(
        name: name,
        description: description as String? ?? '',
        parameters: parseToolParameters(functionMap['parameters']),
        handler: _clientManagedToolHandler,
        deferLoading: functionDefers ?? toolDefers ?? false,
      ),
    );
  }

  return tools;
}

/// The `defer_loading` of [map], or null without the key. llama.cpp's server
/// reads it inside `function` or beside `type` and takes only a boolean, so
/// an explicit `null` is refused too.
bool? _readDeferLoading(Map<String, dynamic> map, String param) {
  if (!map.containsKey('defer_loading')) {
    return null;
  }
  final value = map['defer_loading'];
  if (value is! bool) {
    throw OpenAiHttpException.invalidRequest(
      '`defer_loading` must be a boolean.',
      param: param,
    );
  }
  return value;
}

Future<Object?> _clientManagedToolHandler(ToolParams _) {
  return Future<Object?>.error(
    LlamaUnsupportedException(
      'Tool execution is handled by the API client. Submit the tool result in '
      'a follow-up chat completion request.',
    ),
  );
}
