@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:llamadart/src/core/engine/chat_completion_stream_parser.dart';
import 'package:llamadart/src/core/models/chat/chat_message.dart';
import 'package:llamadart/src/core/models/chat/chat_role.dart';
import 'package:llamadart/src/core/models/chat/content_part.dart';
import 'package:llamadart/src/core/models/inference/tool_choice.dart';
import 'package:llamadart/src/core/models/tools/tool_definition.dart';
import 'package:llamadart/src/core/models/tools/tool_param.dart';
import 'package:llamadart/src/core/template/chat_format.dart';
import 'package:llamadart/src/core/template/chat_template_engine.dart';
import 'package:llamadart/src/core/template/thinking_utils.dart';
import 'package:test/test.dart';

import '../../../support/gbnf_recognizer.dart';

void main() {
  final source = File(
    'test/fixtures/llama_cpp_templates/LFM3.jinja',
  ).readAsStringSync();
  final tools = [
    ToolDefinition(
      name: 'special_function',
      description: 'A function',
      parameters: [ToolParam.integer('arg1', required: true)],
    ),
  ];
  const user = LlamaChatMessage.fromText(
    role: LlamaChatRole.user,
    text: 'Hello',
  );
  const metadata = {'tokenizer.ggml.bos_token': ''};
  const answer = "Hello, world!\nWhat's up?";
  const thought = "I'm\nthinking";
  const xmlCall =
      '<tool_call>\n<function=special_function>\n'
      '<parameter=arg1>\n1\n</parameter>\n</function>\n</tool_call>';

  // llama.cpp 1579b025, tests/test-chat.cpp, LFM3 PEG parser cases.
  for (final thinking in [false, true]) {
    for (final callsTool in [false, true]) {
      test(
        'LFM3 parses and streams with thinking=$thinking, tool=$callsTool',
        () async {
          final availableTools = callsTool ? tools : null;
          final rendered = ChatTemplateEngine.render(
            templateSource: source,
            messages: const [user],
            metadata: metadata,
            tools: availableTools,
            enableThinking: thinking,
          );
          final output =
              '${thinking ? '$thought</think>' : ''}'
              '${callsTool ? xmlCall : answer}';
          final parsed = ChatTemplateEngine.parseRendered(
            rendered,
            output,
            parseToolCalls: callsTool,
            tools: availableTools,
          );
          expect(parsed.content, callsTool ? '' : answer);
          expect(parsed.reasoningContent, thinking ? thought : null);
          expect(parsed.toolCalls, hasLength(callsTool ? 1 : 0));
          if (callsTool) {
            final function = parsed.toolCalls.single.function!;
            expect(function.name, 'special_function');
            expect(jsonDecode(function.arguments!), {'arg1': 1});
          }
          expect(rendered.format, ChatFormat.qwen3CoderXml.index);
          expect(rendered.thinkingForcedOpen, thinking);
          expect(thinkingForcedClosedOf(rendered), !thinking);
          expect(
            rendered.prompt,
            endsWith(
              '<|im_start|>assistant\n<think>${thinking ? '' : '</think>'}',
            ),
          );

          final chunks = await ChatCompletionStreamParser.parse(
            tokenStream: Stream.fromIterable(output.split('')),
            templateResult: rendered,
            parseToolCallsEnabled: callsTool,
            enableThinking: thinking,
            modelName: 'LFM3',
            completionId: 'lfm3-upstream',
            tools: availableTools,
          ).toList();
          final deltas = chunks.map((chunk) => chunk.choices.single.delta);
          expect(
            deltas.map((delta) => delta.content ?? '').join(),
            callsTool ? '' : answer,
          );
          expect(
            deltas.map((delta) => delta.thinking ?? '').join(),
            thinking ? thought : '',
          );
          final calls = [for (final delta in deltas) ...?delta.toolCalls];
          expect(calls, hasLength(callsTool ? 1 : 0));
          if (callsTool) {
            final call = calls.single;
            expect(call.function?.name, 'special_function');
            expect(jsonDecode(call.function!.arguments!), {'arg1': 1});
          }
        },
      );
    }
  }

  test('LFM3 replays an XML call and ordinary JSON tool result', () {
    final rendered = ChatTemplateEngine.render(
      templateSource: source,
      messages: const [
        user,
        LlamaChatMessage.withContent(
          role: LlamaChatRole.assistant,
          content: [
            LlamaToolCallContent(
              id: 'c0',
              name: 'special_function',
              arguments: {'arg1': 1},
              rawJson: '{"arg1":1}',
            ),
          ],
        ),
        LlamaChatMessage.withContent(
          role: LlamaChatRole.tool,
          content: [
            LlamaToolResultContent(
              id: 'c0',
              name: 'special_function',
              result: {'value': 2},
            ),
          ],
        ),
      ],
      metadata: metadata,
      tools: tools,
      enableThinking: false,
    );
    expect(rendered.format, ChatFormat.qwen3CoderXml.index);
    expect(
      rendered.prompt,
      endsWith(
        '<|im_start|>assistant\n<think></think>$xmlCall<|im_end|>\n'
        '<|im_start|>tool\n<tool_response>\n{"value":2}\n'
        '</tool_response><|im_end|>\n'
        '<|im_start|>assistant\n<think></think>',
      ),
    );
  });

  for (final choice in [ToolChoice.auto, ToolChoice.required]) {
    test('LFM3 ${choice.name} grammar accepts XML calls', () {
      final rendered = ChatTemplateEngine.render(
        templateSource: source,
        messages: const [user],
        metadata: metadata,
        tools: tools,
        toolChoice: choice,
        enableThinking: false,
      );
      expect(rendered.grammarLazy, choice == ToolChoice.auto);
      expect(
        rendered.grammarTriggers.map(
          (trigger) => (trigger.type, trigger.value),
        ),
        choice == ToolChoice.auto ? [(0, '<tool_call>')] : isEmpty,
      );
      final grammar = GbnfRecognizer(rendered.grammar!);
      expect(grammar.accepts(xmlCall), isTrue);
      expect(
        grammar.accepts(
          '<tool_call>{"name":"special_function","arguments":{"arg1":1}}</tool_call>',
        ),
        isFalse,
      );
      expect(
        grammar.accepts(xmlCall.replaceFirst('\n1\n', '\n"one"\n')),
        isFalse,
      );
    });
  }
}
