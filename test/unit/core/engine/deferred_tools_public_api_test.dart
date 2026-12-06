@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:llamadart/llamadart.dart';
import 'package:test/test.dart';

import 'engine_test.dart' show MockLlamaBackend, NativeChatMockBackend;

final String _lfm3 = File(
  'test/fixtures/llama_cpp_templates/LFM3.jinja',
).readAsStringSync();

const _buy = ToolDefinition(
  name: 'buy',
  description: 'Buy an item',
  parameters: [],
  deferLoading: true,
);

const _referencing = [
  LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'Buy it'),
  LlamaChatMessage.withContent(
    role: LlamaChatRole.assistant,
    content: [
      LlamaToolCallContent(
        id: 'c0',
        name: 'tool_search',
        arguments: {},
        rawJson: '{}',
      ),
    ],
  ),
  LlamaChatMessage.withContent(
    role: LlamaChatRole.tool,
    content: [
      LlamaToolResultContent(
        id: 'c0',
        name: 'tool_search',
        result: null,
        toolReferences: ['buy'],
      ),
    ],
  ),
];

ToolDefinition _search([ToolHandler? handler]) => ToolDefinition(
  name: 'tool_search',
  description: 'Search for tools',
  parameters: [ToolParam.string('query')],
  handler: handler,
);

Future<LlamaEngine> _loaded(LlamaBackend backend) async {
  final engine = LlamaEngine(backend);
  addTearDown(engine.dispose);
  await engine.loadModel(
    'model.gguf',
    modelParams: ModelParams(chatTemplate: _lfm3),
  );
  return engine;
}

void main() {
  group('backends that take chat natively refuse', () {
    for (final (kind, tools, messages) in [
      (
        'a deferred tool',
        [_search(), _buy],
        const [
          LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'Buy it'),
        ],
      ),
      (
        'a tool reference',
        [
          _search(),
          const ToolDefinition(
            name: 'buy',
            description: 'Buy an item',
            parameters: [],
          ),
        ],
        _referencing,
      ),
    ]) {
      test(kind, () async {
        final backend = NativeChatMockBackend();
        final engine = await _loaded(backend);

        await expectLater(
          engine.create(messages, tools: tools).drain<void>(),
          throwsA(
            isA<LlamaUnsupportedException>().having(
              (e) => e.message,
              'message',
              allOf(
                contains('Deferred tools'),
                contains('take chat messages natively'),
              ),
            ),
          ),
        );
        expect(backend.nativeGenerateChatCalls, 0);
      });
    }
  });

  test('a prompt backend renders the reference', () async {
    final backend = _ScriptedBackend(['Done.']);
    final engine = await _loaded(backend);

    await engine
        .create(_referencing, tools: [_search(), _buy], enableThinking: false)
        .drain<void>();

    expect(
      backend.prompts.single,
      contains(
        '<tool_response>\n<additional_tools>\n{"name": "buy", '
        '"description": "Buy an item", "parameters": {"type": "object", '
        '"properties": {}}}\n</additional_tools>\n</tool_response>',
      ),
    );
  });

  test('a handler reveals a deferred tool to the next turn', () async {
    final backend = _ScriptedBackend([
      '<tool_call>\n<function=tool_search>\n<parameter=query>\nbuy\n'
          '</parameter>\n</function>\n</tool_call>',
      'Done.',
    ]);
    final engine = await _loaded(backend);
    final session = ChatSession(engine, maxContextTokens: 0);

    final result = await session.sendWithTools(
      'Buy the blue one',
      tools: [
        _search(
          (params) async => const LlamaToolOutput(toolReferences: ['buy']),
        ),
        _buy,
      ],
      enableThinking: false,
    );

    expect(result.stopReason, LlamaToolLoopStopReason.completed);
    expect(result.completion.text, 'Done.');
    expect(backend.prompts, hasLength(2));
    expect(backend.prompts.first, isNot(contains('Buy an item')));
    expect(
      backend.prompts.last,
      contains('<tool_response>\n<additional_tools>\n{"name": "buy", '),
    );
    final stored = session.history
        .expand((message) => message.parts)
        .whereType<LlamaToolResultContent>()
        .single;
    expect(stored.toolReferences, ['buy']);
  });
}

class _ScriptedBackend extends MockLlamaBackend {
  _ScriptedBackend(this.replies);

  final List<String> replies;
  final List<String> prompts = [];

  @override
  Stream<List<int>> generate(
    int contextHandle,
    String prompt,
    GenerationParams params, {
    List<LlamaContentPart>? parts,
  }) {
    prompts.add(prompt);
    return Stream.value(utf8.encode(replies.removeAt(0)));
  }
}
