@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:llamadart/src/core/engine/chat_completion_stream_parser.dart';
import 'package:llamadart/src/core/exceptions.dart';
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

typedef ParsedReply = (String content, String reasoning);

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
      // llama.cpp 1579b025, common/parsers/qwen3-coder.cpp:201-206: an eager
      // grammar with no triggers in both modes; for auto it scans for
      // `<tool_call>` itself.
      expect(rendered.grammarLazy, isFalse);
      expect(rendered.grammarTriggers, isEmpty);
      final grammar = GbnfRecognizer(rendered.grammar!);
      expect(grammar.accepts(xmlCall), isTrue);
      expect(grammar.accepts('Sure.\n$xmlCall'), isTrue);
      expect(grammar.accepts(answer), choice == ToolChoice.auto);
      expect(grammar.accepts(''), choice == ToolChoice.auto);
      expect(grammar.accepts('Sure.\n<tool_call>'), isFalse);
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

  // The LFM3-Audio GGUF template does not open a thought in the prompt.
  // llama.cpp 1579b025 (common/parsers/qwen3-coder.cpp:98-103) fails a reply
  // that its response-format parser does not match, and its grammar
  // (`test-gbnf-validator`) cannot produce a thought without `<think>`:
  // llamadart's Qwen XML parse never fails, so it keeps that reply as content.
  group('LFM3-Audio template with a response schema', () {
    final audioSource = source.replaceFirst(
      '    {%- if enable_thinking -%}\n'
          '        {{- "<think>" -}}\n'
          '    {%- else -%}\n'
          '        {{- "<think></think>" -}}\n'
          '    {%- endif -%}\n',
      '',
    );
    const reply = '{"answer":42}';
    const responseFormat = {
      'type': 'json_schema',
      'json_schema': {
        'schema': {
          'type': 'object',
          'properties': {
            'answer': {'type': 'integer'},
          },
          'required': ['answer'],
        },
      },
    };

    Future<(ParsedReply, ParsedReply)> parseBoth(String output) async {
      final rendered = ChatTemplateEngine.render(
        templateSource: audioSource,
        messages: const [user],
        metadata: metadata,
        enableThinking: true,
        responseFormat: responseFormat,
      );
      expect(audioSource, isNot(source));
      expect(rendered.prompt, endsWith('<|im_start|>assistant\n'));
      expect(rendered.thinkingForcedOpen, isFalse);
      final parsed = ChatTemplateEngine.parseRendered(rendered, output);
      final chunks = await ChatCompletionStreamParser.parse(
        tokenStream: Stream.fromIterable(output.split('')),
        templateResult: rendered,
        parseToolCallsEnabled: false,
        enableThinking: true,
        modelName: 'LFM3-Audio',
        completionId: 'lfm3-audio',
      ).toList();
      final deltas = chunks.map((chunk) => chunk.choices.single.delta);
      return (
        (parsed.content, parsed.reasoningContent ?? ''),
        (
          deltas.map((delta) => delta.content ?? '').join(),
          deltas.map((delta) => delta.thinking ?? '').join(),
        ),
      );
    }

    test(
      'takes a thought that starts with <think>, as llama.cpp does',
      () async {
        final (direct, streamed) = await parseBoth(
          "<think>I'm\nthinking</think>$reply",
        );

        expect(direct, (reply, "I'm\nthinking"));
        expect(streamed, direct);
      },
    );

    test(
      'keeps a thought without <think> as content, which llama.cpp rejects',
      () async {
        const output = "I'm\nthinking</think>$reply";
        final (direct, streamed) = await parseBoth(output);

        expect(direct, (output, ''));
        expect(streamed, direct);
      },
    );

    test(
      'keeps text before the reply as content, which llama.cpp rejects',
      () async {
        const output = 'Sure. $reply';
        final (direct, streamed) = await parseBoth(output);

        expect(direct, (output, ''));
        expect(streamed, direct);
      },
    );
  });

  group('JSON Schema tools', () {
    final fixture =
        jsonDecode(File('test/fixtures/lfm3_upstream.json').readAsStringSync())
            as Map<String, dynamic>;
    final rows = (fixture['schema_tools'] as List).cast<Map<String, dynamic>>();

    // The factory subset excludes these keywords on every format.
    const factoryKeywords = {
      's08-ref': r'$defs',
      's09-pattern': 'pattern',
      's10-numeric-bounds': 'minimum',
      's11-oneof': 'oneOf',
      's12-allof': 'allOf',
    };

    Map<String, dynamic> function(Map<String, dynamic> row) =>
        ((row['tools'] as List).single as Map<String, dynamic>)['function']
            as Map<String, dynamic>;

    ToolDefinition schemaTool(Map<String, dynamic> row) {
      final fn = function(row);
      return ToolDefinition.fromJsonSchema(
        name: fn['name'] as String,
        description: fn['description'] as String,
        schema: (fn['parameters'] as Map).cast<String, dynamic>(),
      );
    }

    ToolChoice choiceOf(Map<String, dynamic> row) =>
        ToolChoice.values.byName(row['tool_choice'] as String);

    // llama.cpp 1579b025 admits all 30 rows with an eager grammar; llamadart
    // refuses every Qwen XML JSON Schema tool before generation on purpose:
    // canonical tools fail the turn on a malformed or schema-violating call,
    // which llama.cpp's Qwen XML parser accepts.
    // Pins the exact matrix, so dropping a row, relabelling a tool choice or
    // swapping one shape's schema for another's fails here.
    const expectedShapes = {
      's01-closed-scalars': 'ce9bbc7dd2f7a5b9',
      's02-nested': 'caf7c090ee8f9c98',
      's03-enums': '89f1c4e5ecf2a528',
      's04-anyof': '8f941d4ea4dbd0d8',
      's05-open-object': '6ea341b59747aeb0',
      's06-open-default': '83f1e0cce01cbac9',
      's07-bounds': '66ffab37d5c18186',
      's08-ref': '45589d48dd505daf',
      's09-pattern': 'd0a18d15606f9743',
      's10-numeric-bounds': '880f3f3513c32584',
      's11-oneof': '65f4970cd782d7d9',
      's12-allof': 'bf7a83f7d90ac832',
      's13-required-undeclared': '4ce922d2c333a4bb',
      's14-no-properties': '32062bdb9024160d',
      's15-empty-open': 'a2c799262a3ce3c1',
    };

    test('the fixture records each of 15 shapes in auto and required', () {
      expect(rows.map((row) => row['name']).toList(), [
        for (final shape in expectedShapes.keys) ...[
          '$shape-auto',
          '$shape-required',
        ],
      ]);
      for (final row in rows) {
        final name = row['name'] as String;
        expect(
          row['tool_choice'],
          name.endsWith('-required') ? 'required' : 'auto',
          reason: name,
        );
        final shape = name.substring(0, name.lastIndexOf('-'));
        final digest = sha256
            .convert(utf8.encode(jsonEncode(function(row)['parameters'])))
            .toString()
            .substring(0, 16);
        expect(digest, expectedShapes[shape], reason: name);
        expect(row['has_grammar'], isTrue, reason: name);
        expect(row['grammar_lazy'], isFalse, reason: name);
      }
    });

    for (final row in rows) {
      final name = row['name'] as String;
      final keyword = factoryKeywords.entries
          .where((entry) => name.startsWith(entry.key))
          .map((entry) => entry.value)
          .singleOrNull;
      test('refuses $name before generation', () {
        expect(
          () => ChatTemplateEngine.render(
            templateSource: source,
            messages: const [user],
            metadata: metadata,
            tools: [schemaTool(row)],
            toolChoice: choiceOf(row),
            enableThinking: false,
          ),
          throwsA(
            isA<LlamaUnsupportedException>().having(
              (e) => e.toString(),
              'message',
              contains(
                keyword == null
                    ? 'not qualified for ChatFormat.qwen3CoderXml'
                    : 'keyword "$keyword"',
              ),
            ),
          ),
        );
      });
    }

    final factoryValidAutoRows = rows.where(
      (row) =>
          (row['name'] as String).endsWith('-auto') &&
          !factoryKeywords.keys.any(
            (key) => (row['name'] as String).startsWith(key),
          ),
    );

    test('ToolChoice.none renders every factory-valid shape', () {
      expect(factoryValidAutoRows, hasLength(10));
      final withoutTools = ChatTemplateEngine.render(
        templateSource: source,
        messages: const [user],
        metadata: metadata,
        toolChoice: ToolChoice.none,
        enableThinking: false,
      );
      for (final row in factoryValidAutoRows) {
        final name = row['name'] as String;
        final rendered = ChatTemplateEngine.render(
          templateSource: source,
          messages: const [user],
          metadata: metadata,
          tools: [schemaTool(row)],
          toolChoice: ToolChoice.none,
          enableThinking: false,
        );
        expect(rendered.grammar, isNull, reason: name);
        expect(rendered.format, ChatFormat.qwen3CoderXml.index, reason: name);
        expect(rendered.prompt, withoutTools.prompt, reason: name);
      }
    });

    for (final row in rows.where(
      (row) => (row['name'] as String).startsWith('s01-'),
    )) {
      final choice = choiceOf(row);
      test('ToolParam form of s01 follows llama.cpp in ${choice.name}', () {
        final replies = (row['replies'] as List).cast<Map<String, dynamic>>();
        final toolParam = ToolDefinition(
          name: 't',
          description: 'T',
          parameters: [
            ToolParam.string('city', required: true),
            ToolParam.integer('days'),
            ToolParam.boolean('metric'),
          ],
        );
        final rendered = ChatTemplateEngine.render(
          templateSource: source,
          messages: const [user],
          metadata: metadata,
          tools: [toolParam],
          toolChoice: choice,
          enableThinking: false,
        );
        expect(rendered.grammarLazy, row['grammar_lazy']);
        final grammar = GbnfRecognizer(rendered.grammar!);
        for (final reply in replies) {
          final text = reply['reply'] as String;
          expect(grammar.accepts(text), reply['grammar_accepts'], reason: text);
        }

        final accepted = replies.firstWhere(
          (reply) => reply['grammar_accepts'] == true,
        );
        final parsed = ChatTemplateEngine.parseRendered(
          rendered,
          accepted['reply'] as String,
          parseToolCalls: true,
          tools: [toolParam],
        );
        final recorded = (accepted['tool_calls'] as List).cast<Map>().single;
        final call = parsed.toolCalls.single.function!;
        expect(call.name, recorded['name']);
        expect(jsonDecode(call.arguments!), recorded['arguments']);
      });
    }
  });
}
