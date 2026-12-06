import 'dart:convert';

import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/litert_lm/litert_lm_deferred_tools.dart';
import 'package:test/test.dart';

void main() {
  Matcher refusedBy(String runtime) => throwsA(
    isA<LlamaUnsupportedException>().having(
      (e) => e.message,
      'message',
      allOf(
        contains('ToolDefinition.deferLoading'),
        contains('LlamaToolResultContent.toolReferences'),
        contains('unsupported by $runtime,'),
      ),
    ),
  );
  final refused = refusedBy('LiteRT-LM');
  Map<String, dynamic> tool({
    Map<String, Object?> inFunction = const {},
    Map<String, Object?> besideType = const {},
  }) => {
    'type': 'function',
    'function': {
      'name': 'buy',
      'description': 'Buy',
      'parameters': {
        'type': 'object',
        'properties': {
          'defer_loading': {'type': 'boolean'},
        },
      },
      ...inFunction,
    },
    ...besideType,
  };
  final reference = const LlamaChatMessage.withContent(
    role: LlamaChatRole.tool,
    content: [
      LlamaToolResultContent(
        id: 'c0',
        name: 'search',
        result: 'found',
        toolReferences: ['buy'],
      ),
    ],
  ).toJson();
  const mention = {'role': 'user', 'content': 'What is a tool_reference?'};

  test('refuses a defer_loading key whatever its value', () {
    for (final value in [true, false, null, 'yes']) {
      for (final declared in [
        tool(inFunction: {'defer_loading': value}),
        tool(besideType: {'defer_loading': value}),
      ]) {
        expect(
          () => rejectLiteRtLmDeferredToolJson(tools: [tool(), declared]),
          refused,
          reason: '$declared',
        );
      }
    }
    expect(
      () => rejectLiteRtLmDeferredToolJson(
        tools: [
          const ToolDefinition(
            name: 'buy',
            description: 'Buy',
            parameters: [],
            deferLoading: true,
          ).toJson(),
        ],
      ),
      refused,
    );
  });

  test('refuses a tool_reference content part', () {
    expect(reference['content'], [
      {'type': 'text', 'text': 'found'},
      {'type': 'tool_reference', 'name': 'buy'},
    ]);
    for (final message in [
      reference,
      {
        'role': 'tool',
        'content': {'type': 'tool_reference', 'name': 'buy'},
      },
    ]) {
      expect(
        () => rejectLiteRtLmDeferredToolJson(messages: [mention, message]),
        refused,
      );
      expect(
        () => rejectLiteRtLmDeferredToolMessageJson(jsonEncode(message)),
        refused,
      );
      final escaped = jsonEncode(
        message,
      ).replaceFirst('tool_reference', r'tool\u005freference');
      expect(jsonDecode(escaped), message);
      expect(() => rejectLiteRtLmDeferredToolMessageJson(escaped), refused);
    }
    expect(
      () => rejectLiteRtLmDeferredToolJson(
        messages: [reference],
        runtime: 'LiteRT-LM Web',
      ),
      refusedBy('LiteRT-LM Web'),
    );
  });

  test('copies declarations before checking them', () {
    final retained = _RetainedDeclaration();
    final declarations = liteRtLmToolDeclarations([retained]);
    expect(declarations, [retained.toJson()]);
    retained.markDeferred();
    expect(declarations.single['function'], isNot(contains('defer_loading')));
    expect(() => liteRtLmToolDeclarations([retained]), refused);
    expect(
      () => liteRtLmToolDeclarations([
        _RetainedDeclaration()..encoded['defer_loading'] = false,
      ], runtime: 'LiteRT-LM Web'),
      refusedBy('LiteRT-LM Web'),
    );
  });

  test('takes requests without deferred tools', () {
    rejectLiteRtLmDeferredToolJson();
    rejectLiteRtLmDeferredToolJson(
      tools: [tool(), 'not a tool'],
      messages: [
        mention,
        {
          'role': 'tool',
          'content': [
            {'type': 'tool_response', 'name': 'search', 'response': 'x'},
          ],
        },
        {'role': 'assistant', 'content': null},
        'not a message',
      ],
    );
    rejectLiteRtLmDeferredToolMessageJson(jsonEncode(mention));
    rejectLiteRtLmDeferredToolMessageJson('{"content": "tool_reference"');
  });
}

/// A tool that keeps the map its [toJson] returns, as an override may.
final class _RetainedDeclaration extends ToolDefinition {
  _RetainedDeclaration()
    : super(name: 'buy', description: 'Buy', parameters: const []);

  late final Map<String, dynamic> encoded = super.toJson();

  void markDeferred() =>
      (encoded['function'] as Map<String, dynamic>)['defer_loading'] = true;

  @override
  Map<String, dynamic> toJson() => encoded;
}
