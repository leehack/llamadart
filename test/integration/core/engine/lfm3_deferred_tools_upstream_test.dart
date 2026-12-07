@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:llamadart/src/core/engine/chat_completion_stream_parser.dart';
import 'package:llamadart/src/core/exceptions.dart';
import 'package:llamadart/src/core/models/chat/chat_message.dart';
import 'package:llamadart/src/core/models/chat/chat_role.dart';
import 'package:llamadart/src/core/models/chat/chat_template_result.dart';
import 'package:llamadart/src/core/models/chat/content_part.dart';
import 'package:llamadart/src/core/models/inference/tool_choice.dart';
import 'package:llamadart/src/core/models/tools/tool_definition.dart';
import 'package:llamadart/src/core/template/chat_format.dart';
import 'package:llamadart/src/core/template/chat_template_engine.dart';
import 'package:llamadart/src/core/template/handlers/qwen3_coder_xml_handler.dart';
import 'package:test/test.dart';

import '../../../support/gbnf_recognizer.dart';
import '../../../support/lfm3_deferred_tools_fixture.dart';

/// Deferred tools and tool references on LFM3 against llama.cpp 1579b025;
/// see test/fixtures/lfm3_deferred_tools_upstream.md.
void main() {
  final fixture = lfm3DeferredToolsUpstream;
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

  for (final row in lfm3DeferredToolRows) {
    final name = row['name'] as String;
    final (:tools, :messages, toolChoice: choice, :thinking) =
        lfm3DeferredToolRequest(row);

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

  group('LFM3 tool results with media and references', () {
    for (final row in lfm3MediaReferenceRows) {
      test('${row['name']} renders the upstream prompt and grammar mode', () {
        final (:tools, :messages, toolChoice: choice, :thinking) =
            lfm3DeferredToolRequest(row);
        final rendered = ChatTemplateEngine.render(
          templateSource: source,
          messages: messages,
          metadata: metadata,
          tools: tools,
          toolChoice: choice,
          enableThinking: thinking,
          mediaMarker: '<__media__>',
        );
        expect(rendered.prompt, row['prompt']);
        expect(rendered.grammar != null, row['has_grammar']);
        expect(rendered.grammarLazy, row['grammar_lazy']);
      });
    }
  });

  group('LFM3 as tokenizer.chat_template.tool_use', () {
    final variant = fixture['tool_use_variant'] as Map<String, dynamic>;
    final defaultTemplate = variant['chat_template'] as String;
    final variantMetadata = {
      'tokenizer.ggml.bos_token': variant['bos_token'] as String,
      'tokenizer.chat_template.tool_use': source,
    };
    LlamaChatTemplateResult renderVariant(
      Map<String, dynamic> row,
      ToolChoice choice,
    ) {
      final (:tools, :messages, toolChoice: _, :thinking) =
          lfm3DeferredToolRequest(row);
      return ChatTemplateEngine.render(
        templateSource: defaultTemplate,
        messages: messages,
        metadata: variantMetadata,
        tools: tools,
        toolChoice: choice,
        enableThinking: thinking,
      );
    }

    for (final pinned
        in (variant['rows'] as List).cast<Map<String, dynamic>>()) {
      final choice = ToolChoice.values.byName(pinned['tool_choice'] as String);
      test('${pinned['row']} under $choice renders the upstream prompt', () {
        final rendered = renderVariant(
          lfm3DeferredToolRows.singleWhere(
            (row) => row['name'] == pinned['row'],
          ),
          choice,
        );
        expect(rendered.prompt, pinned['prompt']);
        expect(rendered.format, ChatFormat.qwen3CoderXml.index);
        expect(rendered.grammar != null, pinned['has_grammar']);
        expect(rendered.grammarLazy, pinned['grammar_lazy']);
      });
    }

    test('a deferred tool under ToolChoice.none selects it as LFM3 does', () {
      final row = lfm3DeferredToolRows.singleWhere(
        (row) => row['name'] == 'd01-initial',
      );
      final (:tools, :messages, toolChoice: _, :thinking) =
          lfm3DeferredToolRequest(row);
      expect(
        renderVariant(row, ToolChoice.none).prompt,
        ChatTemplateEngine.render(
          templateSource: source,
          messages: messages,
          metadata: {'tokenizer.ggml.bos_token': variant['bos_token']},
          tools: tools,
          toolChoice: ToolChoice.none,
          enableThinking: thinking,
        ).prompt,
      );
    });

    test('a variant of another format keeps the default template', () {
      final rendered = ChatTemplateEngine.render(
        templateSource: defaultTemplate,
        messages: const [
          LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'hi'),
        ],
        metadata: {
          'tokenizer.ggml.bos_token': variant['bos_token'] as String,
          'tokenizer.chat_template.tool_use': File(
            'test/fixtures/llama_cpp_templates/'
            'NousResearch-Hermes-2-Pro-Llama-3-8B-tool_use.jinja',
          ).readAsStringSync(),
        },
        tools: const [
          ToolDefinition(name: 'buy', description: 'Buy', parameters: []),
        ],
        toolChoice: ToolChoice.none,
        enableThinking: false,
      );
      expect(rendered.prompt, 'DEFAULT');
    });
  });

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

    group('an LFM3 copy is refused when it', () {
      const sell = ToolDefinition(
        name: 'sell',
        description: 'Sell an item',
        parameters: [],
        deferLoading: true,
      );
      const lookup = '{%- if fn.name == name -%}';
      const reveal = '{{- tool_to_json(_ns.found) -}}';
      const emit = '{{- referenced_tool_to_json(item.name) -}}';
      const others =
          '{%- for tool in tools -%}{%- if tool.function.defer_loading and '
          'tool.function.name != name -%}';
      LlamaChatTemplateResult render(String template) =>
          ChatTemplateEngine.render(
            templateSource: template,
            messages: referencing,
            metadata: metadata,
            tools: const [search, buy, sell],
            enableThinking: false,
          );

      test('control: stock LFM3 reveals only the referenced tool', () {
        expect(
          render(source).prompt,
          allOf(
            contains('<additional_tools>\n{"name": "buy", '),
            isNot(contains('"name": "sell"')),
          ),
        );
      });

      for (final (fault, from, to) in [
        (
          'reveals the last deferred tool',
          lookup,
          '{%- if fn.defer_loading -%}',
        ),
        (
          'reveals every deferred tool',
          reveal,
          '{%- for tool in tools -%}{%- if tool.function.defer_loading -%}'
              '{{- tool_to_json(tool.function) -}}{%- endif -%}{%- endfor -%}',
        ),
        (
          'also writes the name and schema of the other deferred tools',
          reveal,
          '$reveal$others{{- {"name": tool.function.name, "parameters": '
              'tool.function.parameters} | tojson -}}{%- endif -%}'
              '{%- endfor -%}',
        ),
        (
          'reveals only the first of adjacent references',
          emit,
          '{%- if loop.first or not is_tool_reference(loop.previtem) -%}'
              '$emit{%- endif -%}',
        ),
        (
          'reveals only the description',
          reveal,
          '{{- _ns.found.description -}}',
        ),
        (
          'writes defer_loading',
          '{%- if k != "defer_loading" -%}',
          '{%- if true -%}',
        ),
        (
          'lists deferred tools with the others',
          '{%- if not _dyn -%}',
          '{%- if true -%}',
        ),
        (
          'reveals tools after the tool turn closes',
          r'{{- "<additional_tools>\n" -}}',
          r'{{- "</tool_response><|im_end|>\n<|im_start|>assistant\n'
              r'<additional_tools>\n" -}}',
        ),
        (
          'lists only the description of an ordinary tool',
          '[tool_to_json(fn)]',
          '[fn.description]',
        ),
      ]) {
        test(fault, () {
          final copy = source.replaceFirst(from, to);
          expect(copy, isNot(source));
          expect(
            Qwen3CoderXmlHandler().rendersDeferredTools(copy, metadata),
            isFalse,
          );
          expect(
            () => render(copy),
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
