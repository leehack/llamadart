@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:llamadart/src/core/models/chat/chat_message.dart';
import 'package:llamadart/src/core/models/inference/tool_choice.dart';
import 'package:llamadart/src/core/models/tools/tool_definition.dart';
import 'package:llamadart/src/core/template/chat_format.dart';
import 'package:llamadart/src/core/template/chat_template_engine.dart';
import 'package:test/test.dart';

import '../../../support/lfm3_deferred_tools_fixture.dart';

/// Tools under `ToolChoice.none` on Qwen XML templates against llama-server
/// `1579b025`; see test/fixtures/qwen_xml_none_tools_upstream.md.
void main() {
  final fixture =
      jsonDecode(
            File(
              'test/fixtures/qwen_xml_none_tools_upstream.json',
            ).readAsStringSync(),
          )
          as Map<String, dynamic>;
  final templates = (fixture['templates'] as Map<String, dynamic>)
      .cast<String, Map<String, dynamic>>();

  List<Map<String, dynamic>> rowsOf(Map<String, dynamic> pinned) =>
      (pinned['rows'] as List).cast<Map<String, dynamic>>();

  List<LlamaChatMessage> messagesOf(Map<String, dynamic> row) =>
      lfm3DeferredToolRequest({...row, 'tools': const []}).messages;

  List<ToolDefinition> toolsOf(Map<String, dynamic> row) {
    final json = row['tools'] as List?;
    if (json == null) return const [];
    if (row['tool_form'] != 'schema') {
      return lfm3DeferredToolRequest(row).tools;
    }
    return [
      for (final tool in json.cast<Map<String, dynamic>>())
        ToolDefinition.fromJsonSchema(
          name: tool['function']['name'] as String,
          description: tool['function']['description'] as String,
          schema: (tool['function']['parameters'] as Map)
              .cast<String, dynamic>(),
        ),
    ];
  }

  for (final MapEntry(key: name, value: pinned) in templates.entries) {
    group('$name under ToolChoice.none', () {
      final bytes = File(pinned['template'] as String).readAsBytesSync();
      final source = utf8.decode(bytes);
      const metadata = {
        'tokenizer.ggml.bos_token': '<|startoftext|>',
        'tokenizer.ggml.eos_token': '<|im_end|>',
      };

      test('the fixture pins the vendored template', () {
        expect(sha256.convert(bytes).toString(), pinned['template_sha256']);
      });

      for (final row in rowsOf(pinned)) {
        final rowName = row['name'] as String;
        test('$rowName renders the llama-server prompt, with no grammar', () {
          final tools = toolsOf(row);
          expect(
            [for (final tool in tools) tool.toJson()],
            row['tools'] ?? const [],
            reason: 'the declaration the request sends',
          );
          final rendered = ChatTemplateEngine.render(
            templateSource: source,
            messages: messagesOf(row),
            metadata: metadata,
            tools: tools,
            toolChoice: ToolChoice.none,
            enableThinking: row['thinking'] as bool,
          );
          expect(rendered.prompt, row['prompt']);
          expect(rendered.grammar, isNull);
          expect(rendered.format, ChatFormat.qwen3CoderXml.index);
        });
      }
    });
  }

  test('the factory completes only the two open shapes it is given', () {
    final completed = [
      for (final row in rowsOf(templates['LFM3']!))
        if (row.containsKey('upstream_tools')) row,
    ];
    expect(completed.map((row) => row['name']), [
      'n-s06-open-default-none',
      'n-s15-empty-open-none',
    ]);
    for (final row in completed) {
      final upstream = ToolDefinition.fromJsonSchema(
        name: 't',
        description: 'T',
        schema: (row['upstream_tools'][0]['function']['parameters'] as Map)
            .cast<String, dynamic>(),
      );
      expect(upstream.toJson(), row['tools'][0], reason: row['name']);
      expect(upstream.toJson(), isNot(row['upstream_tools'][0]));
      expect(row['upstream_prompt'], isNot(row['prompt']), reason: row['name']);
    }
  });

  group('LFM3 as tokenizer.chat_template.tool_use', () {
    final variant = fixture['tool_use_variant'] as Map<String, dynamic>;
    final toolUse = File(
      variant['tool_use_template'] as String,
    ).readAsStringSync();

    for (final row in rowsOf(variant)) {
      test('${row['name']} renders the llama-server prompt', () {
        final rendered = ChatTemplateEngine.render(
          templateSource: variant['chat_template'] as String,
          messages: messagesOf(row),
          metadata: {
            'tokenizer.ggml.bos_token': variant['bos_token'] as String,
            'tokenizer.chat_template.tool_use': toolUse,
          },
          tools: toolsOf(row),
          toolChoice: ToolChoice.none,
          enableThinking: row['thinking'] as bool,
        );
        expect(rendered.prompt, row['prompt']);
        expect(rendered.grammar, isNull);
      });
    }
  });
}
