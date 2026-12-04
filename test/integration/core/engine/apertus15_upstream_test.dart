@TestOn('vm')
library;

import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/core/engine/chat_completion_stream_parser.dart';
import 'package:llamadart/src/core/models/chat/chat_template_result.dart';
import 'package:llamadart/src/core/template/chat_template_engine.dart';
import 'package:test/test.dart';

import '../../../support/apertus15_fixture.dart';

Iterable<String> _atSize(String value, int size) sync* {
  for (var i = 0; i < value.length; i += size) {
    final end = i + size;
    yield value.substring(i, end < value.length ? end : value.length);
  }
}

List<Map<String, String?>> _calls(
  Iterable<LlamaCompletionChunkToolCall> calls,
) => [
  for (final call in calls)
    {'name': call.function?.name, 'arguments': call.function?.arguments},
];

void main() {
  for (final MapEntry(key: label, value: request)
      in apertus15Requests.entries) {
    group(label, () {
      late LlamaChatTemplateResult rendered;
      final parseTools = apertus15UsesTools(label);
      final thinking = apertus15ThinkingEnabled(label);
      setUpAll(() => rendered = renderApertus15(label));

      test('renders the upstream prompt and grammar configuration', () {
        expect(rendered.prompt, request['prompt']);
        expect(rendered.grammarLazy, request['grammar_lazy']);
        expect(rendered.preservedTokens, request['preserved_tokens']);
        final triggers = (request['grammar_triggers'] as List)
            .cast<Map<String, dynamic>>();
        // llama.cpp's enum and Dart's wire enum assign different values to WORD.
        expect(triggers.map((trigger) => trigger['type']), everyElement(1));
        expect(
          rendered.grammarTriggers.map(
            (t) => (GrammarTriggerType.fromWireValue(t.type), t.value),
          ),
          [
            for (final trigger in triggers)
              (GrammarTriggerType.word, trigger['value']),
          ],
        );
      });

      for (final MapEntry(key: name, value: sample)
          in (request['parses'] as Map<String, dynamic>).entries) {
        test(name, () async {
          final output = sample['output'] as String;
          final partial = sample['partial'] as bool;
          final ChatParseResult Function() parse = () =>
              ChatTemplateEngine.parseRendered(
                rendered,
                output,
                isPartial: partial,
                parseToolCalls: parseTools,
                tools: parseTools ? apertus15Tools : null,
              );
          if (sample['rejected'] == true) {
            expect(parse, throwsA(isA<LlamaInferenceException>()));
            return;
          }
          final parsed = parse();
          expect(parsed.content, sample['content']);
          expect(parsed.reasoningContent ?? '', sample['reasoning']);
          expect(_calls(parsed.toolCalls), sample['calls']);
          if (partial) return;

          for (final size in [1, 2, 3, 7, output.length]) {
            final chunks = await ChatCompletionStreamParser.parse(
              tokenStream: Stream.fromIterable(_atSize(output, size)),
              templateResult: rendered,
              parseToolCallsEnabled: parseTools,
              enableThinking: thinking,
              modelName: 'synthetic',
              completionId: 'apertus15-test',
              tools: parseTools ? apertus15Tools : null,
            ).toList();
            final deltas = chunks.map((chunk) => chunk.choices.single.delta);
            expect(
              deltas.map((delta) => delta.content ?? '').join(),
              sample['content'],
              reason: 'chunk size $size',
            );
            expect(
              deltas.map((delta) => delta.thinking ?? '').join(),
              thinking ? sample['reasoning'] : '',
              reason: 'chunk size $size',
            );
            expect(
              _calls(deltas.expand((delta) => delta.toolCalls ?? const [])),
              sample['calls'],
              reason: 'chunk size $size',
            );
          }
        });
      }
    });
  }
}
