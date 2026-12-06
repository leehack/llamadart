@TestOn('vm')
library;

import 'dart:io';

import 'package:llamadart/llamadart.dart';
import 'package:test/test.dart';

const _model = '<|message_model|>';
const _think = '<|content_thinking|>';
const _text = '<|content_text|>';
const _end = '<|end_message|>';
const _tool = '<|content_invoke_tool_json|>';

void main() {
  for (final (name, firstHeader) in [
    ('thinkingmachines-Inkling', ''),
    ('thinkingmachines-Inkling-2-Small', _model),
  ]) {
    final template = File(
      'test/fixtures/llama_cpp_templates/$name.jinja',
    ).readAsStringSync();
    LlamaChatTemplateResult render({
      bool enableThinking = true,
      Map<String, dynamic>? kwargs,
    }) => ChatTemplateEngine.render(
      templateSource: template,
      messages: const [
        LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'Hello'),
      ],
      metadata: const {},
      enableThinking: enableThinking,
      chatTemplateKwargs: kwargs,
    );

    test('$name detects Inkling and controls template effort', () {
      expect(ChatTemplateEngine.detectFormat(template).name, 'inkling');
      expect(render().prompt, contains('Thinking effort level: 0.9'));
      expect(
        render(enableThinking: false).prompt,
        contains('Thinking effort level: 0$_end'),
      );
      expect(
        render(
          enableThinking: false,
          kwargs: {'reasoning_effort': 'low'},
        ).prompt,
        contains('Thinking effort level: 0.2$_end'),
      );
      expect(
        () => render(kwargs: {'reasoning_effort': 'invalid'}),
        throwsA(isA<LlamaException>()),
      );
    });

    test('$name parses repeated and truncated channels', () {
      final rendered = render();
      final output =
          '$firstHeader${_think}a$_end$_model${_text}b'
          '$_end$_model${_think}c$_end$_model${_text}d';
      final parsed = ChatTemplateEngine.parseRendered(rendered, output);
      expect(parsed.content, 'bd');
      expect(parsed.reasoningContent, 'ac');
      final truncated = ChatTemplateEngine.parseRendered(
        rendered,
        '$output${_end.substring(0, _end.length - 1)}',
        isPartial: true,
      );
      expect(truncated.content, 'bd');
    });

    test('$name takes tool names from JSON and withholds framing', () {
      final rendered = render();
      for (final prefix in ['', 'special']) {
        final result = ChatTemplateEngine.parseRendered(
          rendered,
          '$firstHeader$prefix$_tool{"name": "special_function", "args": {"x": 1}}$_end',
        );
        expect(result.toolCalls.single.function!.name, 'special_function');
        expect(result.toolCalls.single.function!.arguments, '{"x": 1}');
      }
      for (var i = 0; i < _tool.length; i++) {
        final partial = ChatTemplateEngine.parseRendered(
          rendered,
          '${firstHeader}special${_tool.substring(0, i)}',
          isPartial: true,
        );
        expect(partial.content, isEmpty);
      }
    });

    test('$name logs that the handler renders the media', () {
      final logs = <String>[];
      LlamaLogger.instance.setLevel(LlamaLogLevel.debug);
      LlamaLogger.instance.setHandler((record) => logs.add(record.message));
      addTearDown(() {
        LlamaLogger.instance.setHandler(null);
        LlamaLogger.instance.setLevel(LlamaLogLevel.none);
      });
      ChatTemplateEngine.render(
        templateSource: template,
        messages: const [
          LlamaChatMessage.withContent(
            role: LlamaChatRole.user,
            content: [LlamaImageContent(path: 'fixture.png')],
          ),
        ],
        metadata: const {},
      );
      expect(
        logs,
        contains('ChatTemplateEngine: Using the handler multimodal rendering'),
      );
    });
  }
}
