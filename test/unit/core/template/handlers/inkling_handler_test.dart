@TestOn('vm')
library;

import 'dart:io';

import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/core/engine/chat_completion_stream_parser.dart';
import 'package:llamadart/src/core/template/handlers/inkling_handler.dart';
import 'package:llamadart/src/core/template/template_internal_metadata.dart';
import 'package:test/test.dart';

import '../../../../support/inkling_upstream.dart';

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

  test('Inkling 2 renders the upstream multimodal effort-zero prompt', () {
    final template = inklingTemplate('2');
    LlamaChatTemplateResult render({
      required bool enableThinking,
      Map<String, dynamic>? kwargs,
    }) => ChatTemplateEngine.render(
      templateSource: template,
      messages: const [
        LlamaChatMessage.withContent(
          role: LlamaChatRole.user,
          content: [
            LlamaImageContent(path: 'fixture.png'),
            LlamaTextContent('What is the headline?'),
          ],
        ),
      ],
      metadata: const {},
      enableThinking: enableThinking,
      chatTemplateKwargs: kwargs,
    );

    final thinkingOff = render(enableThinking: false);
    final effortNone = render(
      enableThinking: true,
      kwargs: {'reasoning_effort': 'none'},
    );
    const upstreamPrompt =
        '<|message_system|>${_text}Thinking effort level: 0$_end'
        '<|message_user|><__media__>$_end'
        '<|message_user|>${_text}What is the headline?$_end';
    for (final result in [thinkingOff, effortNone]) {
      expect(result.prompt, upstreamPrompt);
      expect(result.stopSequences, ['<|content_model_end_sampling|>']);
      expect(result.preservedTokens, [_model, _think, _text, _tool, _end]);
    }
  });

  group('Inkling calls after the first', () {
    String call(String name, String args, {bool header = true}) =>
        '${header ? _model : ''}$name$_tool'
        '{"name":"$name","args":$args}$_end';

    final output =
        '${call('special_function', '{"arg1":1}', header: false)}'
        '${call('second', '{}')}'
        '$_model${_text}done$_end';

    for (final version in ['1', '2']) {
      final source = inklingTemplate(version);
      final prefix = version == '1' ? '' : _model;

      test('$version drops the second call and keeps text after it', () {
        final single = ChatTemplateEngine.parseRendered(
          renderInkling(source, 'auto'),
          '$prefix$output',
        );
        expect(single.toolCalls.map((call) => call.function!.name), [
          'special_function',
        ]);
        expect(single.content, 'done');

        final parallel = ChatTemplateEngine.parseRendered(
          renderInkling(source, 'autoParallel'),
          '$prefix$output',
        );
        expect(parallel.toolCalls.map((call) => call.function!.name), [
          'special_function',
          'second',
        ]);
        expect(parallel.content, 'done');
      });

      test('$version marks only renders that allow one call', () {
        expect(singleToolCallOf(renderInkling(source, 'auto')), isTrue);
        expect(singleToolCallOf(renderInkling(source, 'required')), isTrue);
        expect(
          singleToolCallOf(renderInkling(source, 'autoParallel')),
          isFalse,
        );
        expect(
          singleToolCallOf(renderInkling(source, 'requiredParallel')),
          isFalse,
        );
        expect(singleToolCallOf(renderInkling(source, 'plain')), isFalse);
      });

      for (final size in [1, 5, 1000]) {
        test('$version streams the same result at chunk size $size', () async {
          final input = '$prefix$output';
          for (final (mode, names) in [
            ('auto', ['special_function']),
            ('autoParallel', ['special_function', 'second']),
          ]) {
            final chunks = await ChatCompletionStreamParser.parse(
              tokenStream: Stream.fromIterable([
                for (var i = 0; i < input.length; i += size)
                  input.substring(
                    i,
                    i + size > input.length ? input.length : i + size,
                  ),
              ]),
              templateResult: renderInkling(source, mode),
              parseToolCallsEnabled: true,
              enableThinking: true,
              modelName: 'inkling-fixture',
              completionId: 'inkling-fixture',
              tools: inklingTools,
            ).toList();
            final deltas = chunks.map((chunk) => chunk.choices.single.delta);
            expect(deltas.map((delta) => delta.content ?? '').join(), 'done');
            expect(
              deltas
                  .expand((delta) => delta.toolCalls ?? const [])
                  .map((call) => call.function!.name),
              names,
              reason: mode,
            );
          }
        });
      }
    }

    test('the handler takes only the first call when asked', () {
      final handler = InklingHandler();
      expect(
        handler
            .parse(
              '${call('special_function', '{}', header: false)}'
              '${call('second', '{}')}',
            )
            .toolCalls,
        hasLength(2),
      );
      expect(
        handler
            .parse(
              '${call('special_function', '{}', header: false)}'
              '${call('second', '{}')}',
              singleToolCall: true,
            )
            .toolCalls,
        hasLength(1),
      );
    });
  });

  group('Inkling arguments that are not an object', () {
    for (final args in ['"str"', '[1,2]', '5', 'null', 'true']) {
      test('$args becomes an empty object', () {
        final result = InklingHandler().parse(
          'special_function$_tool{"name":"special_function","args":$args}$_end',
        );
        expect(result.toolCalls.single.function!.name, 'special_function');
        expect(result.toolCalls.single.function!.arguments, '{}');
      });
    }

    test('an object keeps its text', () {
      final result = InklingHandler().parse(
        'special_function$_tool'
        '{"name":"special_function","args": {"a": [1]} }$_end',
      );
      expect(result.toolCalls.single.function!.arguments, '{"a": [1]}');
    });
  });

  test('Inkling drops output outside the blocks', () {
    for (final output in [
      'plain prose',
      'Hello ${_text}x$_end',
      '$_model'
          'plain prose',
    ]) {
      final result = InklingHandler().parse(output);
      expect(result.content, isEmpty, reason: output);
      expect(result.toolCalls, isEmpty, reason: output);
    }
  });
}
