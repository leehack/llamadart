@TestOn('vm')
library;

import 'dart:convert';
import 'dart:math';

import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/core/engine/chat_completion_stream_parser.dart';
import 'package:llamadart/src/core/engine/chat_template_renderer.dart';
import 'package:llamadart/src/core/template/media_placeholders.dart';
import 'package:test/test.dart';

import '../../../support/inkling_upstream.dart';

const _image = LlamaImageContent(path: 'fixture.png');
const _user = '<|message_user|>';
const _end = '<|end_message|>';
const _text = '<|content_text|>';

void main() {
  for (final MapEntry(key: version, value: record)
      in inklingUpstreamVersions.entries) {
    final source = inklingTemplate(version);
    group('Inkling $version', () {
      final modes = record['modes'] as Map<String, dynamic>;
      for (final MapEntry(key: mode, value: expectedMode) in modes.entries) {
        if (mode == 'reasoningNone') continue;
        test('$mode matches upstream prompts and streamed replies', () async {
          final rendered = renderInkling(source, mode);
          expect(ChatFormat.values[rendered.format], ChatFormat.inkling);
          expect(rendered.prompt, expectedMode['prompt']);
          expect(rendered.grammarLazy, expectedMode['grammarLazy']);
          expect(rendered.grammarTriggers, isEmpty);
          expect(rendered.preservedTokens, expectedMode['preservedTokens']);

          final hasTools =
              mode.startsWith('auto') || mode.startsWith('required');
          for (final reply in expectedMode['replies'] as List<dynamic>) {
            final input = reply['input'] as String;
            final expected = reply['expected'] as Map<String, dynamic>;
            final parsed = ChatTemplateEngine.parseRendered(
              rendered,
              input,
              parseToolCalls: hasTools,
            );
            expect(
              parsed.content,
              expected['content'],
              reason: reply['case'] as String,
            );
            expect(parsed.reasoningContent ?? '', expected['reasoning']);
            expect(_calls(parsed.toolCalls), expected['calls']);
            for (final size in [1, 2, 3, 7, input.length]) {
              final chunks = await ChatCompletionStreamParser.parse(
                tokenStream: Stream.fromIterable([
                  for (var i = 0; i < input.length; i += size)
                    input.substring(i, min(i + size, input.length)),
                ]),
                templateResult: rendered,
                parseToolCallsEnabled: hasTools,
                enableThinking: true,
                modelName: 'inkling-fixture',
                completionId: 'inkling-fixture',
                tools: hasTools ? inklingTools : null,
              ).toList();
              final deltas = chunks.map((chunk) => chunk.choices.single.delta);
              final reason = '${reply['case']} at chunk size $size';
              expect(
                deltas.map((delta) => delta.content ?? '').join(),
                expected['content'],
                reason: reason,
              );
              expect(
                deltas.map((delta) => delta.thinking ?? '').join(),
                expected['reasoning'],
                reason: reason,
              );
              expect(
                _calls(deltas.expand((delta) => delta.toolCalls ?? [])),
                expected['calls'],
                reason: reason,
              );
            }
          }
        });
      }

      for (final row in record['media'] as List<dynamic>) {
        final parts = (row['parts'] as List<dynamic>).cast<String>();
        test('matches upstream media block order $parts', () {
          final rendered = ChatTemplateEngine.render(
            templateSource: source,
            messages: [
              LlamaChatMessage.withContent(
                role: LlamaChatRole.user,
                content: [
                  for (final part in parts)
                    part == '@image' ? _image : LlamaTextContent(part),
                ],
              ),
            ],
            metadata: const {},
          );
          expect(rendered.prompt, row['prompt']);
        });
      }

      for (final row in record['typedText'] as List<dynamic>) {
        test('matches upstream typed text parts ${row['case']}', () {
          final rendered = ChatTemplateEngine.render(
            templateSource: source,
            messages: [
              for (final message in row['messages'] as List<dynamic>)
                _message(message as Map<String, dynamic>),
            ],
            metadata: const {},
          );
          expect(rendered.prompt, row['prompt']);
        });
      }

      test('matches upstream conversation history', () {
        final history = ChatTemplateEngine.render(
          templateSource: source,
          messages: const [
            LlamaChatMessage.fromText(
              role: LlamaChatRole.system,
              text: 'Be concise.',
            ),
            LlamaChatMessage.fromText(
              role: LlamaChatRole.user,
              text: 'Weather?',
            ),
            LlamaChatMessage.withContent(
              role: LlamaChatRole.assistant,
              content: [
                LlamaThinkingContent('Check it.'),
                LlamaTextContent('On it.'),
                LlamaToolCallContent(
                  id: 'call_0',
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
                  id: 'call_0',
                  name: 'special_function',
                  result: 'Sunny.',
                ),
              ],
            ),
            LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'Thanks'),
          ],
          metadata: const {},
        );
        expect(history.prompt, record['history']);
      });

      test(
        'preserves literal media in text-only and mixed user blocks',
        () async {
          const literal = 'literal <__media__> and <__media_example__> $_end';
          for (final hasMedia in [false, true]) {
            final messages = [
              LlamaChatMessage.withContent(
                role: LlamaChatRole.user,
                content: [
                  const LlamaTextContent(literal),
                  if (hasMedia) ...[_image, const LlamaTextContent('After')],
                ],
              ),
            ];
            Future<LlamaChatTemplateResult> render(bool keepChatMarker) =>
                ChatTemplateRenderer.render(
                  loadMetadata: () async => {'tokenizer.chat_template': source},
                  tokenize: (_, {bool addSpecial = false}) async => [],
                  messages: messages,
                  includeTokenCount: false,
                  keepChatMarker: keepChatMarker,
                );
            final chat = await render(true);
            expect(chat.prompt, contains('$_user$_text$literal$_end'));
            expect(
              chatPromptMediaMarker.allMatches(chat.prompt),
              hasLength(hasMedia ? 1 : 0),
            );
            if (hasMedia) {
              expect(
                chat.prompt,
                contains('$_user$chatPromptMediaMarker$_end'),
              );
              expect(chat.prompt, contains('$_user${_text}After$_end'));
            }
            final caller = await render(false);
            expect(
              caller.prompt,
              contains(hasMedia ? '<\u200B__media__>' : '<__media__>'),
            );
            expect(mtmdMediaMarker.allMatches(caller.prompt), hasLength(1));
          }
        },
      );

      test(
        'matches upstream reasoning effort and the server thinking-off prompt',
        () {
          LlamaChatTemplateResult render({
            bool enableThinking = true,
            Object? effort,
          }) => ChatTemplateEngine.render(
            templateSource: source,
            messages: const [
              LlamaChatMessage.fromText(
                role: LlamaChatRole.user,
                text: 'Hello',
              ),
            ],
            metadata: const {},
            enableThinking: enableThinking,
            chatTemplateKwargs: effort == null
                ? null
                : {'reasoning_effort': effort},
          );
          final server = record['serverApplyTemplate'] as Map<String, dynamic>;
          expect(render().prompt, server['default']);
          expect(render(enableThinking: false).prompt, server['thinkingOff']);
          for (final MapEntry(key: effort, value: expected)
              in (record['effort'] as Map<String, dynamic>).entries) {
            final value = double.tryParse(effort) ?? effort;
            if (expected == null) {
              expect(
                () => render(effort: value),
                throwsA(isA<LlamaException>()),
              );
            } else {
              expect(render(effort: value).prompt, expected, reason: effort);
            }
          }
        },
      );

      test('refuses audio and structured tool-result media', () {
        for (final (role, part) in const <(LlamaChatRole, LlamaContentPart)>[
          (LlamaChatRole.user, LlamaAudioContent(path: 'fixture.wav')),
          (
            LlamaChatRole.tool,
            LlamaToolResultContent(
              name: 'special_function',
              result: 'Sunny.',
              content: [_image],
            ),
          ),
        ]) {
          expect(
            () => ChatTemplateEngine.render(
              templateSource: source,
              messages: [
                LlamaChatMessage.withContent(role: role, content: [part]),
              ],
              metadata: const {},
            ),
            throwsA(isA<LlamaUnsupportedException>()),
          );
        }
      });
    });
  }
}

LlamaChatMessage _message(Map<String, dynamic> json) {
  final role = LlamaChatRole.values.byName(json['role'] as String);
  final content = json['content'];
  final calls = json['tool_calls'] as List<dynamic>?;
  if (role == LlamaChatRole.tool) {
    return LlamaChatMessage.withContent(
      role: role,
      content: [
        LlamaToolResultContent(
          id: json['tool_call_id'] as String,
          name: 'special_function',
          result: content as String,
        ),
      ],
    );
  }
  if (content is String && calls == null) {
    return LlamaChatMessage.fromText(role: role, text: content);
  }
  return LlamaChatMessage.withContent(
    role: role,
    content: [
      if (content is List<dynamic>)
        for (final part in content) LlamaTextContent(part['text'] as String),
      for (final call in calls ?? const <dynamic>[])
        LlamaToolCallContent(
          id: call['id'] as String,
          name: call['function']['name'] as String,
          arguments: jsonDecode(call['function']['arguments'] as String),
          rawJson: call['function']['arguments'] as String,
        ),
    ],
  );
}

List<Map<String, String?>> _calls(
  Iterable<LlamaCompletionChunkToolCall> calls,
) => [
  for (final call in calls)
    {'name': call.function?.name, 'arguments': call.function?.arguments},
];
