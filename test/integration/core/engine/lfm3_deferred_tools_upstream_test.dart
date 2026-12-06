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
import 'package:test/test.dart';

import '../../../support/gbnf_recognizer.dart';

/// Deferred tools and tool references on LFM3 against llama.cpp 1579b025;
/// see test/fixtures/lfm3_deferred_tools_upstream.md.
void main() {
  final fixture =
      jsonDecode(
            File(
              'test/fixtures/lfm3_deferred_tools_upstream.json',
            ).readAsStringSync(),
          )
          as Map<String, dynamic>;
  final templateBytes = File(fixture['template'] as String).readAsBytesSync();
  final source = utf8.decode(templateBytes);
  final audioSource = File(
    'test/fixtures/lfm3_audio_2b_gguf.jinja',
  ).readAsStringSync();
  const metadata = {'tokenizer.ggml.bos_token': ''};

  test('the fixture pins the vendored LFM3 template', () {
    expect(
      sha256.convert(templateBytes).toString(),
      fixture['template_sha256'],
    );
  });

  for (final row
      in (fixture['deferred_tools'] as List).cast<Map<String, dynamic>>()) {
    final name = row['name'] as String;
    final tools = [
      for (final tool in (row['tools'] as List? ?? const []))
        _toolFrom(tool as Map<String, dynamic>),
    ];
    final messages = [
      for (final message in row['messages'] as List)
        _messageFrom(message as Map<String, dynamic>),
    ];
    final choice = switch (row['tool_choice'] as String?) {
      'required' => ToolChoice.required,
      'none' => ToolChoice.none,
      _ => ToolChoice.auto,
    };
    final thinking = row['thinking'] as bool? ?? false;

    group('LFM3 $name', () {
      test('declares the upstream tools', () {
        expect([
          for (final tool in tools) tool.toJson(),
        ], row['tools'] ?? const []);
      });

      ({String prompt, String? grammar, bool lazy, int format}) render() {
        final rendered = ChatTemplateEngine.render(
          templateSource: source,
          messages: messages,
          metadata: metadata,
          tools: tools.isEmpty ? null : tools,
          toolChoice: choice,
          enableThinking: thinking,
        );
        return (
          prompt: rendered.prompt,
          grammar: rendered.grammar,
          lazy: rendered.grammarLazy,
          format: rendered.format,
        );
      }

      final error = row['error'] as String?;
      if (error != null) {
        test('raises the template error', () {
          const prefix = 'Error: Jinja Exception: ';
          expect(
            render,
            throwsA(
              isA<LlamaInferenceException>().having(
                (e) => e.message,
                'message',
                endsWith(error.substring(prefix.length)),
              ),
            ),
          );
        });
        return;
      }

      test('renders the upstream prompt and grammar mode', () {
        final rendered = render();
        expect(rendered.prompt, row['prompt']);
        expect(rendered.format, ChatFormat.qwen3CoderXml.index);
        expect(rendered.grammar != null, row['has_grammar']);
        expect(rendered.lazy, row['grammar_lazy']);
      });

      for (final (index, reply)
          in (row['replies'] as List? ?? const []).indexed) {
        reply as Map<String, dynamic>;
        final output = reply['reply'] as String;
        final expectedCalls = [
          for (final call in reply['tool_calls'] as List)
            {'name': (call as Map)['name'], 'arguments': call['arguments']},
        ];

        test('reply $index: grammar verdict and parsed calls', () async {
          final rendered = ChatTemplateEngine.render(
            templateSource: source,
            messages: messages,
            metadata: metadata,
            tools: tools,
            toolChoice: choice,
            enableThinking: thinking,
          );
          expect(
            GbnfRecognizer(rendered.grammar!).accepts(output),
            reply['grammar_accepts'],
          );

          final parsed = ChatTemplateEngine.parseRendered(
            rendered,
            output,
            parseToolCalls: true,
            tools: tools,
          );
          expect([
            for (final call in parsed.toolCalls)
              {
                'name': call.function!.name,
                'arguments': jsonDecode(call.function!.arguments!),
              },
          ], expectedCalls);
          expect(parsed.content, reply['content']);
          expect(parsed.reasoningContent ?? '', reply['reasoning']);

          final chunks = await ChatCompletionStreamParser.parse(
            tokenStream: Stream.fromIterable(output.split('')),
            templateResult: rendered,
            parseToolCallsEnabled: true,
            enableThinking: thinking,
            modelName: 'LFM3',
            completionId: 'lfm3-deferred',
            tools: tools,
          ).toList();
          final streamed = [
            for (final chunk in chunks)
              ...?chunk.choices.single.delta.toolCalls,
          ];
          expect([
            for (final call in streamed)
              {
                'name': call.function!.name,
                'arguments': jsonDecode(call.function!.arguments!),
              },
          ], expectedCalls);
        });
      }
    });
  }

  group('deferred tool gate', () {
    const search = ToolDefinition(
      name: 'tool_search',
      description: 'Search for tools',
      parameters: [],
    );
    const buy = ToolDefinition(
      name: 'buy',
      description: 'Buy an item',
      parameters: [],
      deferLoading: true,
    );
    const user = LlamaChatMessage.fromText(
      role: LlamaChatRole.user,
      text: 'Buy the blue one',
    );
    const referencing = [
      user,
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
    final templates = <String, String?>{
      'Qwen3.5': File(
        'test/fixtures/templates/Qwen3_5-0_8B.jinja',
      ).readAsStringSync(),
      'Hermes': File(
        'test/fixtures/llama_cpp_templates/'
        'NousResearch-Hermes-2-Pro-Llama-3-8B-tool_use.jinja',
      ).readAsStringSync(),
      'no template': null,
      // Honours defer_loading but predates tool_reference.
      'LFM3-Audio': audioSource,
    };

    for (final MapEntry(key: label, value: template) in templates.entries) {
      for (final (kind, tools, messages) in [
        ('a deferred tool', [search, buy], const [user]),
        ('a tool reference', [search], referencing),
      ]) {
        test('$label refuses $kind', () {
          expect(
            () => ChatTemplateEngine.render(
              templateSource: template,
              messages: messages,
              metadata: metadata,
              tools: tools,
              enableThinking: false,
            ),
            throwsA(
              isA<LlamaUnsupportedException>().having(
                (e) => e.message,
                'message',
                contains('Deferred tools'),
              ),
            ),
          );
        });
      }
    }

    test('LFM3-Audio renders the same tools without deferLoading', () {
      final rendered = ChatTemplateEngine.render(
        templateSource: audioSource,
        messages: const [user],
        metadata: metadata,
        tools: const [search],
        enableThinking: false,
      );
      expect(rendered.format, ChatFormat.qwen3CoderXml.index);
    });

    test('LFM3 takes a deferred tool and a reference', () {
      final rendered = ChatTemplateEngine.render(
        templateSource: source,
        messages: referencing,
        metadata: metadata,
        tools: const [search, buy],
        enableThinking: false,
      );
      expect(
        rendered.prompt,
        contains('<additional_tools>\n{"name": "buy", "description": '),
      );
    });
  });
}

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
    if (parts != null &&
        !parts.every((part) => part['type'] == 'tool_reference')) {
      throw ArgumentError('Only tool_reference parts are expressible.');
    }
    return LlamaChatMessage.withContent(
      role: role,
      content: [
        LlamaToolResultContent(
          id: json['tool_call_id'] as String,
          name: json['name'] as String,
          result: parts == null ? content : null,
          toolReferences: [
            for (final part in parts ?? const <Map<String, dynamic>>[])
              part['name'] as String,
          ],
        ),
      ],
    );
  }
  return LlamaChatMessage.fromText(role: role, text: content as String);
}
