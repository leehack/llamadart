@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:llamadart/backend.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/backend.dart'
    show RegisterMultimodalCountCancel, registerMultimodalPromptTokenCounter;
import 'package:test/test.dart';

import '../../../support/qwen3_vl_tool_media_fixture.dart';
import '../../../support/tool_audio_fixture.dart';
import 'engine_test.dart' show MockLlamaBackend, NativeChatMockBackend;

Future<LlamaEngine> _loaded(
  LlamaBackend backend, {
  String? template,
  bool projector = true,
}) async {
  final engine = LlamaEngine(backend);
  addTearDown(engine.dispose);
  await engine.loadModel(
    'model.gguf',
    modelParams: ModelParams(
      chatTemplate: template ?? Qwen3VlToolMediaFixture.template,
    ),
  );
  if (projector) await engine.loadMultimodalProjector('mmproj.gguf');
  return engine;
}

LlamaChatMessage _toolWith(List<LlamaContentPart> content) =>
    LlamaChatMessage.withContent(
      role: LlamaChatRole.tool,
      content: [
        LlamaToolResultContent(
          id: 'call_0',
          name: 'take_photo',
          result: null,
          content: content,
        ),
      ],
    );

Matcher _unsupported(Object fragment) => throwsA(
  isA<LlamaUnsupportedException>().having(
    (error) => error.message,
    'message',
    fragment is Matcher ? fragment : contains(fragment),
  ),
);

void main() {
  final upstream = Qwen3VlToolMediaFixture.load();
  final qwenXml = File(
    'test/fixtures/templates/Qwen3_5-0_8B.jinja',
  ).readAsStringSync();

  group('ChatSession projected token budget', () {
    final template = File(
      'test/fixtures/templates/gemma-4-E2B-it.jinja',
    ).readAsStringSync();
    const params = GenerationParams(maxTokens: 1);
    final image = LlamaImageContent(bytes: Uint8List.fromList([1]));
    final audio = LlamaAudioContent(bytes: Uint8List.fromList([2]));
    for (final (name, part) in [('image', image), ('audio', audio)]) {
      for (final toolResult in [false, true]) {
        test(
          'counts $name in ${toolResult ? 'tool result' : 'user input'}',
          () async {
            final backend = _ProjectedTokenBackend();
            final engine = await _loaded(backend, template: template);
            final session = ChatSession(engine, maxContextTokens: 1024);
            if (toolResult) {
              session.addMessage(
                LlamaChatMessage.fromText(
                  role: LlamaChatRole.user,
                  text: 'Use the recorder or camera.',
                ),
              );
              session.addMessage(
                LlamaChatMessage.withContent(
                  role: LlamaChatRole.assistant,
                  content: [
                    const LlamaToolCallContent(
                      id: 'call_0',
                      name: 'take_photo',
                      arguments: {},
                      rawJson: '{}',
                    ),
                  ],
                ),
              );
              session.addMessage(_toolWith([part]));
            }
            await session
                .create(
                  toolResult
                      ? const []
                      : [const LlamaTextContent('Describe it.'), part],
                  params: params,
                )
                .toList();
            expect(session.lastRequestFitContext, isFalse);
            expect(backend.countedPrompt, backend.chatPrompt);
            expect(backend.countedMarker, backend.marker);
            expect(backend.countedMedia, orderedEquals([same(part)]));
            expect(
              backend.parts!.where((value) => identical(value, part)),
              orderedEquals(backend.countedMedia!),
            );
          },
        );
      }
    }

    test('reports unsupported video before counting mixed media', () async {
      final backend = _ProjectedTokenBackend(
        countError: Exception('mtmd_tokenize failed: 2'),
      );
      final engine = await _loaded(backend, template: template);
      final session = ChatSession(engine, maxContextTokens: 1024);
      await expectLater(
        session.create([
          image,
          audio,
          LlamaVideoContent(bytes: Uint8List.fromList([3])),
        ], params: params).drain<void>(),
        _unsupported('Video input is not supported by the active backend'),
      );
      expect(backend.countedPrompt, isNull);
      expect(backend.chatPrompt, isNull);
      expect(session.history, isEmpty);
    });

    test('fits when the projected count equals the prompt budget', () async {
      final backend = _ProjectedTokenBackend(projectedTokens: 896);
      final engine = await _loaded(backend, template: template);
      final session = ChatSession(engine, maxContextTokens: 1024);
      await session.create([image], params: params).drain<void>();
      expect(backend.countedPrompt, backend.chatPrompt);
      expect(backend.countedPrompt, isNotNull);
      expect(session.lastRequestFitContext, isTrue);
    });

    test('reports an unavailable count before dispatching', () async {
      final backend = _ProjectedTokenBackend(
        countError: LlamaUnsupportedException(
          'Test projector token count unavailable',
        ),
      );
      final engine = await _loaded(backend, template: template);
      final session = ChatSession(engine, maxContextTokens: 1024);
      await expectLater(
        session.create([image], params: params).drain<void>(),
        _unsupported('projector token count unavailable'),
      );
      expect(backend.chatPrompt, isNull);
      expect(session.history, isEmpty);
    });

    test('keeps text-only requests on the text tokenizer', () async {
      final backend = _ProjectedTokenBackend();
      final engine = await _loaded(backend);
      final session = ChatSession(engine, maxContextTokens: 1024);
      await session.send('Hello.', params: params);
      expect(session.lastRequestFitContext, isTrue);
      expect(backend.tokenizeCalls, greaterThan(0));
      expect(backend.countedPrompt, isNull);
    });
  });

  group('capabilities.toolResultMedia', () {
    test('reports images for native llama.cpp, a vision projector and a '
        'Hermes template', () async {
      final engine = await _loaded(_ToolMediaBackend());
      expect((await engine.capabilities).toolResultMedia, {
        LlamaToolResultMedia.image,
      });
    });

    test('is empty without a projector', () async {
      final engine = await _loaded(_ToolMediaBackend(), projector: false);
      expect((await engine.capabilities).toolResultMedia, isEmpty);
    });

    test('reports images for Qwen3.5 XML with a vision projector', () async {
      final engine = await _loaded(_ToolMediaBackend(), template: qwenXml);
      expect((await engine.capabilities).toolResultMedia, {
        LlamaToolResultMedia.image,
      });
    });

    test('is empty when the backend places no tool-result media', () async {
      final engine = await _loaded(_CaptureBackend());
      expect((await engine.capabilities).supportsVision, isTrue);
      expect((await engine.capabilities).toolResultMedia, isEmpty);
    });

    test('is empty for a template format not qualified for it', () async {
      final engine = await _loaded(
        _ToolMediaBackend(),
        template: '{% for m in messages %}{{ m.content }}{% endfor %}',
      );
      expect((await engine.capabilities).toolResultMedia, isEmpty);
    });

    for (final audio in [false, true]) {
      test('reports audio only when the projector takes audio '
          '(projector audio: $audio)', () async {
        final engine = await _loaded(_AudioToolMediaBackend(audio: audio));
        expect((await engine.capabilities).toolResultMedia, {
          LlamaToolResultMedia.image,
          if (audio) LlamaToolResultMedia.audio,
        });
      });
    }

    test('omits audio the backend does not place, whatever the projector '
        'takes', () async {
      final engine = await _loaded(_ImageOnlyAudioProjectorBackend());
      expect((await engine.capabilities).supportsAudio, isTrue);
      expect((await engine.capabilities).toolResultMedia, {
        LlamaToolResultMedia.image,
      });
    });

    for (final (parsing, runtime, reported) in [
      (Qwen3VlToolMediaFixture.template, '{{ messages }}', true),
      ('{{ messages }}', Qwen3VlToolMediaFixture.template, false),
    ]) {
      test('follows the parsing template, not the runtime one '
          '(reported: $reported)', () async {
        final engine = LlamaEngine(
          _MetadataToolMediaBackend({
            'tokenizer.chat_template': runtime,
            'llamadart.chat_template.parsing': parsing,
          }),
        );
        addTearDown(engine.dispose);
        await engine.loadModel('model.gguf');
        await engine.loadMultimodalProjector('mmproj.gguf');
        expect(
          (await engine.capabilities).toolResultMedia,
          reported ? {LlamaToolResultMedia.image} : isEmpty,
        );
      });
    }

    test('is empty before a model loads', () async {
      final engine = LlamaEngine(_ToolMediaBackend());
      addTearDown(engine.dispose);
      expect((await engine.capabilities).toolResultMedia, isEmpty);
    });
  });

  for (final (name, messages, media) in [
    (
      'two_results',
      Qwen3VlToolMediaFixture.twoResults(),
      [Qwen3VlToolMediaFixture.red, Qwen3VlToolMediaFixture.blue],
    ),
    (
      'user_image_then_tool_image',
      Qwen3VlToolMediaFixture.userImageThenToolImage(),
      [Qwen3VlToolMediaFixture.blue, Qwen3VlToolMediaFixture.red],
    ),
  ]) {
    test('chatTemplate renders $name as llama-server does', () async {
      final engine = await _loaded(_ToolMediaBackend());
      final rendered = await engine.chatTemplate(messages);
      expect(rendered.prompt, upstream.prompt(name));
    });

    test('create sends $name media in prompt order at their markers', () async {
      final backend = _ToolMediaBackend();
      final engine = await _loaded(backend);

      await engine.create(messages).drain<void>();

      expect(
        backend.chatPrompt,
        upstream.prompt(name).replaceAll('<__media__>', backend.marker!),
      );
      final sent = backend.parts!.whereType<LlamaImageContent>().toList();
      expect(sent, hasLength(media.length));
      for (final (index, part) in media.indexed) {
        expect(sent[index], same(part), reason: 'media $index');
      }
    });
  }

  group('create sends audio in prompt order', () {
    final cases = toolAudioCases();
    final prompts = toolAudioReferencePrompts();
    for (final entry in toolAudioTemplateFormats.entries) {
      final template = File('test/fixtures/${entry.key}').readAsStringSync();
      for (final audioCase in cases.entries) {
        test('${entry.value.name}: ${audioCase.key}', () async {
          final backend = _AudioToolMediaBackend(audio: true);
          final engine = await _loaded(backend, template: template);
          final messages = audioCase.value;
          final parts =
              [
                for (final message in messages)
                  for (final part in message.parts)
                    if (part is LlamaToolResultContent)
                      ...part.content
                    else
                      part,
              ].where(
                (part) =>
                    part is LlamaImageContent || part is LlamaAudioContent,
              );

          await engine.create(messages).drain<void>();

          expect(
            backend.parts!.where(
              (part) => part is LlamaImageContent || part is LlamaAudioContent,
            ),
            orderedEquals(parts.map(same)),
          );
          final bos = entry.value == ChatFormat.gemma4 ? '<bos>' : '';
          final prompt = prompts[entry.key]![audioCase.key]!;
          expect(
            backend.chatPrompt,
            bos + prompt.replaceAll('<__media__>', backend.marker!),
          );
        });
      }
    }
  });

  group('Gemma 4 streaming after an audio tool result', () {
    final template = File(
      'test/fixtures/templates/gemma-4-E2B-it.jinja',
    ).readAsStringSync();
    final messages = toolAudioCases()['single_audio_result']!;
    final inspector = ToolDefinition(
      name: 'inspect',
      description: 'Inspect the recording.',
      parameters: [
        ToolParam.integer('count', required: true),
        ToolParam.boolean('active', required: true),
        ToolParam.nullType('empty', required: true),
        ToolParam.object('options', properties: [], required: true),
        ToolParam.array(
          'items',
          itemType: ToolParam.string('item'),
          required: true,
        ),
      ],
    );
    const thinking = '<|channel>thought\nInspect the recording.<channel|>';
    const envelope =
        '<|tool_call>call:inspect{count:7,active:true,empty:null,'
        'options:{},items:[]}<tool_call|>';

    for (final choice in ToolChoice.values) {
      test('tool-choice streaming preserves typed arguments after audio '
          '(${choice.name})', () async {
        final backend = _ScriptedBackend(
          ['$thinking$envelope'],
          audio: true,
          chunked: true,
        );
        final engine = await _loaded(backend, template: template);

        final chunks = await engine
            .create(
              messages,
              tools: [inspector],
              toolChoice: choice,
              enableThinking: true,
            )
            .toList();

        expect(backend.media.single.single, isA<LlamaAudioContent>());
        expect(backend.marker, isNotNull);
        expect(backend.prompts.single, contains(backend.marker!));
        expect(
          chunks.map((chunk) => chunk.thinking).join(),
          'Inspect the recording.',
        );
        final calls = chunks
            .expand((chunk) => chunk.choices.single.delta.toolCalls ?? const [])
            .toList();
        if (choice == ToolChoice.none) {
          expect(calls, isEmpty);
          expect(chunks.last.choices.single.finishReason, 'stop');
        } else {
          expect(chunks.map((chunk) => chunk.text).join(), isEmpty);
          expect(calls.single.function?.name, 'inspect');
          expect(jsonDecode(calls.single.function!.arguments!), {
            'count': 7,
            'active': true,
            'empty': null,
            'options': {},
            'items': [],
          });
          expect(chunks.last.choices.single.finishReason, 'tool_calls');
        }
      });
    }

    test(
      'a malformed final tool envelope stays uncalled after audio',
      () async {
        const malformed = '<|tool_call>call:inspect{count:<tool_call|>';
        final backend = _ScriptedBackend(
          ['$thinking$malformed'],
          audio: true,
          chunked: true,
        );
        final engine = await _loaded(backend, template: template);

        final chunks = await engine
            .create(messages, tools: [inspector], enableThinking: true)
            .toList();

        expect(backend.media.single.single, isA<LlamaAudioContent>());
        expect(backend.marker, isNotNull);
        expect(
          chunks.map((chunk) => chunk.thinking).join(),
          'Inspect the recording.',
        );
        expect(
          chunks.take(chunks.length - 1).map((chunk) => chunk.text).join(),
          isEmpty,
        );
        expect(
          chunks.expand(
            (chunk) => chunk.choices.single.delta.toolCalls ?? const [],
          ),
          isEmpty,
        );
        expect(chunks.last.choices.single.finishReason, 'stop');
      },
    );
  });

  group('Gemma 4 image tool results', () {
    final template = File(
      'test/fixtures/templates/gemma-4-E2B-it.jinja',
    ).readAsStringSync();

    test('capabilities and create expose and send a tool image', () async {
      final backend = _ToolMediaBackend();
      final engine = await _loaded(backend, template: template);
      final image = Qwen3VlToolMediaFixture.red;

      expect((await engine.capabilities).toolResultMedia, {
        LlamaToolResultMedia.image,
      });
      await engine
          .create(
            Qwen3VlToolMediaFixture.singleResult(result: null, parts: [image]),
          )
          .drain<void>();

      expect(
        backend.chatPrompt,
        contains(
          '<|tool_response>response:take_photo{value:<|"|>'
          '${backend.marker}<|"|>}<tool_response|>',
        ),
      );
      expect(backend.parts!.whereType<LlamaImageContent>().single, same(image));
    });

    test('sendWithTools dispatches a handler photo on the next turn', () async {
      final backend = _ScriptedBackend([
        '<|tool_call>call:take_photo{}<tool_call|>',
        'Red.',
      ]);
      final engine = await _loaded(backend, template: template);
      final session = ChatSession(engine, maxContextTokens: 0);
      final image = Qwen3VlToolMediaFixture.red;

      final result = await session.sendWithTools(
        'Take a photo.',
        tools: [
          ToolDefinition(
            name: 'take_photo',
            description: 'Takes a photo.',
            parameters: const [],
            handler: (_) async =>
                LlamaToolOutput(output: const {'ok': true}, content: [image]),
          ),
        ],
        toolChoice: ToolChoice.required,
        enableThinking: false,
      );

      expect(result.stopReason, LlamaToolLoopStopReason.completed);
      expect(result.completion.text, 'Red.');
      expect(backend.prompts, hasLength(2));
      expect(
        backend.prompts.last,
        contains(
          '<|tool_response>response:take_photo{value:<|"|>{"ok":true}'
          '${backend.marker}<|"|>}<tool_response|>',
        ),
      );
      expect(backend.media.last, [same(image)]);
    });
  });

  test('create sends a Qwen3.5 XML tool image at its marker', () async {
    final backend = _ToolMediaBackend();
    final engine = await _loaded(backend, template: qwenXml);
    final image = Qwen3VlToolMediaFixture.red;

    await engine
        .create(
          Qwen3VlToolMediaFixture.singleResult(result: null, parts: [image]),
        )
        .drain<void>();

    expect(
      backend.chatPrompt,
      contains('<tool_response>\n${backend.marker}\n</tool_response>'),
    );
    expect(backend.parts!.whereType<LlamaImageContent>().single, same(image));
  });

  group('create and chatTemplate refuse before rendering', () {
    for (final renderOnly in [false, true]) {
      final call = renderOnly ? 'chatTemplate' : 'create';
      Future<void> run(LlamaEngine engine, List<LlamaChatMessage> messages) =>
          renderOnly
          ? engine.chatTemplate(messages)
          : engine.create(messages).drain<void>();

      Future<void> expectRefused(
        LlamaBackend backend,
        List<LlamaChatMessage> messages,
        Matcher matcher, {
        bool projector = true,
      }) async {
        final engine = await _loaded(backend, projector: projector);
        final mock = backend as MockLlamaBackend;
        final metadataBefore = mock.modelMetadataCalls;
        final tokensBefore = mock.tokenizeCalls;
        await expectLater(run(engine, messages), matcher);
        expect(mock.modelMetadataCalls, metadataBefore);
        expect(mock.tokenizeCalls, tokensBefore);
        if (backend is _CaptureBackend) expect(backend.chatPrompt, isNull);
        expect(mock.lastGenerationPrompt, isNull);
      }

      test('$call: an image on a backend that places none', () async {
        await expectRefused(
          _CaptureBackend(),
          Qwen3VlToolMediaFixture.twoResults(),
          _unsupported('Tool-result image'),
        );
      });

      test('$call: an image without a vision projector', () async {
        await expectRefused(
          _ToolMediaBackend(),
          Qwen3VlToolMediaFixture.twoResults(),
          _unsupported('loaded multimodal projector'),
          projector: false,
        );
      });

      test('$call: audio on an image-only backend', () async {
        await expectRefused(_ToolMediaBackend(), [
          _toolWith(const [LlamaAudioContent(path: '/a.wav')]),
        ], _unsupported('Tool-result audio'));
      });

      test('$call: audio the projector does not take', () async {
        await expectRefused(
          _AudioToolMediaBackend(audio: false),
          [
            _toolWith(const [LlamaAudioContent(path: '/a.wav')]),
          ],
          _unsupported(
            allOf(
              contains('Tool-result audio'),
              contains(
                'loaded multimodal projector with audio on native llama.cpp',
              ),
              contains('LlamaEngineCapabilities.toolResultMedia'),
            ),
          ),
        );
      });

      test('$call: audio without a source', () async {
        await expectRefused(_AudioToolMediaBackend(audio: true), [
          _toolWith(const [LlamaAudioContent()]),
        ], throwsA(isA<LlamaArgumentException>()));
      });

      test('$call: a URL-only image, without echoing the URL', () async {
        await expectRefused(
          _ToolMediaBackend(),
          [
            _toolWith(const [
              LlamaImageContent(url: 'https://x.test/p.png?sig=secret'),
            ]),
          ],
          _unsupported(
            allOf(contains('path or bytes'), isNot(contains('secret'))),
          ),
        );
      });

      test('$call: a nested thinking part', () async {
        await expectRefused(_ToolMediaBackend(), [
          _toolWith(const [LlamaThinkingContent('hidden')]),
        ], throwsA(isA<LlamaArgumentException>()));
      });

      test('$call: media beside a typed result still throws', () async {
        await expectRefused(_ToolMediaBackend(), [
          LlamaChatMessage.withContent(
            role: LlamaChatRole.tool,
            content: [
              const LlamaToolResultContent(name: 't', result: 'r'),
              Qwen3VlToolMediaFixture.red,
            ],
          ),
        ], _unsupported('Tool-role image/audio'));
      });
    }
  });

  test('a template that is not qualified refuses after metadata', () async {
    final backend = _ToolMediaBackend();
    final engine = await _loaded(
      backend,
      template: '{% for m in messages %}{{ m.content }}{% endfor %}',
    );
    await expectLater(
      engine.create(Qwen3VlToolMediaFixture.twoResults()).drain<void>(),
      _unsupported('not qualified'),
    );
    expect(backend.chatPrompt, isNull);
  });

  test(
    'an unqualified template refuses audio with an audio projector',
    () async {
      final backend = _AudioToolMediaBackend(audio: true);
      final engine = await _loaded(
        backend,
        template: '{% for m in messages %}{{ m.content }}{% endfor %}',
      );
      expect((await engine.capabilities).toolResultMedia, isEmpty);

      await expectLater(
        engine.create([
          _toolWith(const [LlamaAudioContent(path: '/a.wav')]),
        ]).drain<void>(),
        _unsupported('not qualified'),
      );
      expect(backend.chatPrompt, isNull);
    },
  );

  test('backends that take chat natively refuse text content', () async {
    final backend = NativeChatMockBackend();
    final engine = LlamaEngine(backend);
    addTearDown(engine.dispose);
    await engine.loadModel(
      'model.gguf',
      modelParams: ModelParams(chatTemplate: Qwen3VlToolMediaFixture.template),
    );

    await expectLater(
      engine.create([
        const LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'q'),
        _toolWith(const [LlamaTextContent('caption')]),
      ]).drain<void>(),
      _unsupported('take chat messages natively'),
    );
    expect(backend.nativeGenerateChatCalls, 0);
  });

  test('text-only content renders on a backend without media', () async {
    final backend = _CaptureBackend();
    final engine = await _loaded(backend, projector: false);
    final messages = [
      const LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'q'),
      _toolWith(const [LlamaTextContent('caption')]),
    ];

    await engine.create(messages).drain<void>();

    expect(
      backend.lastGenerationPrompt,
      contains('<tool_response>\ncaption\n</tool_response>'),
    );
  });

  group('tool loop', () {
    final photos = {
      'front': Qwen3VlToolMediaFixture.red,
      'back': Qwen3VlToolMediaFixture.blue,
    };
    Future<Object?> takePhoto(ToolParams params) async {
      final side = params.getRequiredString('camera');
      return LlamaToolOutput(
        output: const {'ok': true},
        content: [LlamaTextContent('$side camera'), photos[side]!],
      );
    }

    ToolDefinition camera([ToolHandler? handler]) => ToolDefinition(
      name: 'take_photo',
      description: 'Takes a photo.',
      parameters: [ToolParam.string('camera')],
      handler: handler,
    );
    String call(String side) =>
        '<tool_call>\n{"name": "take_photo", "arguments": '
        '{"camera": "$side"}}\n</tool_call>';

    test('a handler output reaches the next Qwen3.5 XML turn', () async {
      final backend = _ScriptedBackend([
        '<tool_call>\n<function=take_photo>\n<parameter=camera>\n'
            'front\n</parameter>\n</function>\n</tool_call>',
        'Red.',
      ]);
      final engine = await _loaded(backend, template: qwenXml);
      final session = ChatSession(engine, maxContextTokens: 0);

      final result = await session.sendWithTools(
        'Take a photo.',
        tools: [camera(takePhoto)],
        enableThinking: false,
      );

      expect(result.stopReason, LlamaToolLoopStopReason.completed);
      expect(result.completion.text, 'Red.');
      expect(backend.prompts, hasLength(2));
      expect(
        backend.prompts.last,
        contains(
          '<tool_response>\n{"ok":true}\nfront camera${backend.marker}\n'
          '</tool_response>',
        ),
      );
      expect(backend.media.last, [same(photos['front'])]);
    });

    test('a handler output reaches the next turn with its media', () async {
      final backend = _ScriptedBackend([
        '${call('front')}\n${call('back')}',
        'Red, then blue.',
      ]);
      final engine = await _loaded(backend);
      final session = ChatSession(engine, maxContextTokens: 0);

      final result = await session.sendWithTools(
        'Take a photo with each camera.',
        tools: [camera(takePhoto)],
        parallelToolCalls: true,
      );

      expect(result.stopReason, LlamaToolLoopStopReason.completed);
      expect(result.completion.text, 'Red, then blue.');
      final results = [
        for (final message in session.history)
          ...message.parts.whereType<LlamaToolResultContent>(),
      ];
      expect(
        [for (final r in results) r.result],
        [
          {'ok': true},
          {'ok': true},
        ],
      );
      expect(results.first.content.last, same(photos['front']));
      expect(results.last.content.last, same(photos['back']));
      final m = backend.marker!;
      expect(
        backend.prompts.last,
        contains(
          '<tool_response>\n{"ok":true}\nfront camera$m\n</tool_response>\n'
          '<tool_response>\n{"ok":true}\nback camera$m\n</tool_response>',
        ),
      );
      expect(backend.media.last, [same(photos['front']), same(photos['back'])]);
    });

    test('app results resume an interrupted turn with their media', () async {
      final backend = _ScriptedBackend([call('front'), 'It is red.']);
      final engine = await _loaded(backend);
      final session = ChatSession(engine, maxContextTokens: 0);
      final tool = camera();

      final interrupted = await session.sendWithTools(
        'Take a photo.',
        tools: [tool],
      );
      expect(
        interrupted.stopReason,
        LlamaToolLoopStopReason.unhandledToolCalls,
      );
      final pending = interrupted.pendingToolCalls.single;
      session.addMessage(
        LlamaChatMessage.withContent(
          role: LlamaChatRole.tool,
          content: [
            LlamaToolResultContent(
              id: pending.id,
              name: pending.name,
              result: null,
              content: [photos['front']!],
            ),
          ],
        ),
      );

      final resumed = await session.completeWithTools(const [], tools: [tool]);

      expect(resumed.completion.text, 'It is red.');
      expect(
        backend.prompts.last,
        contains('<tool_response>\n${backend.marker}\n</tool_response>'),
      );
      expect(backend.media.last, [same(photos['front'])]);
    });

    test('an onToolCall output is stored with its content', () async {
      final backend = _ScriptedBackend([call('back'), 'Blue.']);
      final engine = await _loaded(backend);
      final session = ChatSession(engine, maxContextTokens: 0);

      await session.sendWithTools(
        'Take a photo.',
        tools: [camera()],
        onToolCall: (call) =>
            LlamaToolOutput(output: 'saved', content: [photos['back']!]),
      );

      final stored = session.history
          .expand((message) => message.parts)
          .whereType<LlamaToolResultContent>()
          .single;
      expect(stored.result, 'saved');
      expect(stored.content.single, same(photos['back']));
      expect(backend.media.last, [same(photos['back'])]);
    });

    test(
      'cancelling the media follow-up rolls back the turn and allows reuse',
      () async {
        late final LlamaEngine engine;
        final backend = _ScriptedBackend(
          [call('front'), 'Ready.'],
          followUp: () {
            engine.cancelGeneration();
            return const Stream.empty();
          },
        );
        engine = await _loaded(backend);
        final session = ChatSession(engine, maxContextTokens: 0);

        final result = await session.sendWithTools(
          'Take a photo.',
          tools: [camera(takePhoto)],
        );

        expect(backend.media.last, [same(photos['front'])]);
        expect(result.stopReason, LlamaToolLoopStopReason.cancelled);
        expect(result.rolledBack, isTrue);
        expect(session.history, isEmpty);
        final rolledBack = result.messages
            .expand((message) => message.parts)
            .whereType<LlamaToolResultContent>()
            .single;
        expect(rolledBack.result, {'ok': true});
        expect(rolledBack.content.last, same(photos['front']));

        final next = await session.sendWithTools(
          'Are you ready?',
          tools: [camera(takePhoto)],
        );

        expect(next.stopReason, LlamaToolLoopStopReason.completed);
        expect(next.text, 'Ready.');
        expect(backend.media.last, isEmpty);
      },
    );

    test(
      'a generation error on the media follow-up rolls back the turn',
      () async {
        final backend = _ScriptedBackend(
          [call('front')],
          followUp: () => Stream.error(LlamaModelException('context overflow')),
        );
        final engine = await _loaded(backend);
        final session = ChatSession(engine, maxContextTokens: 0);

        await expectLater(
          session.sendWithTools('Take a photo.', tools: [camera(takePhoto)]),
          throwsA(
            isA<LlamaModelException>().having(
              (error) => error.message,
              'message',
              'context overflow',
            ),
          ),
        );

        expect(backend.media.last, [same(photos['front'])]);
        expect(session.history, isEmpty);
      },
    );

    test(
      'onToolError redacts handler errors in the prompt and history',
      () async {
        const secret = 'https://camera.example.test/photo?sig=test-secret';
        final backend = _ScriptedBackend([
          call('front'),
          'Camera unavailable.',
        ]);
        final engine = await _loaded(backend);
        final session = ChatSession(engine, maxContextTokens: 0);

        final result = await session.sendWithTools(
          'Take a photo.',
          tools: [
            camera((_) async => throw StateError('Camera error at $secret')),
          ],
          onToolError: (_, _, _) => const {'error': 'camera unavailable'},
        );

        expect(result.stopReason, LlamaToolLoopStopReason.completed);
        expect(backend.prompts.last, isNot(contains(secret)));
        expect(
          backend.prompts.last,
          contains('{"error":"camera unavailable"}'),
        );
        final history = session.history.map((message) => message.toJson());
        expect(jsonEncode(history.toList()), isNot(contains(secret)));
        final stored = session.history
            .expand((message) => message.parts)
            .whereType<LlamaToolResultContent>()
            .single;
        expect(stored.result, {'error': 'camera unavailable'});
      },
    );

    test('audio reaches the next round and invalid audio rolls back', () async {
      final backend = _ScriptedBackend([
        call('front'),
        'The recording is clear.',
        call('back'),
      ], audio: true);
      final engine = await _loaded(backend);
      final session = ChatSession(engine, maxContextTokens: 4096);
      final tool = camera();
      const audio = LlamaAudioContent(path: '/front.wav');
      late int tokensBeforeAudio;

      final completed = await session.sendWithTools(
        'Record the front channel.',
        tools: [tool],
        onToolCall: (_) {
          tokensBeforeAudio = backend.tokenizeCalls;
          return const LlamaToolOutput(output: 'recorded', content: [audio]);
        },
      );

      expect(completed.stopReason, LlamaToolLoopStopReason.completed);
      expect(session.lastRequestFitContext, isTrue);
      expect(backend.tokenizeCalls, greaterThan(tokensBeforeAudio));
      expect(backend.media.last, [same(audio)]);
      expect(backend.prompts.last, contains('recorded${backend.marker}'));

      final history = session.history.toList();
      final dispatches = backend.prompts.length;
      late int tokensBeforeInvalid;
      await expectLater(
        session.sendWithTools(
          'Record the back channel.',
          tools: [tool],
          onToolCall: (_) {
            tokensBeforeInvalid = backend.tokenizeCalls;
            return const LlamaToolOutput(
              output: 'recorded',
              content: [LlamaAudioContent()],
            );
          },
        ),
        throwsA(isA<LlamaArgumentException>()),
      );
      expect(backend.tokenizeCalls, tokensBeforeInvalid);
      expect(backend.prompts, hasLength(dispatches + 1));
      expect(session.history, orderedEquals(history));
    });

    test('a finite context budget handles local images and refuses URL-only '
        'tool results before dispatch', () async {
      final backend = _ScriptedBackend([
        call('front'),
        'It is red.',
        call('back'),
        'It is blue.',
      ]);
      final engine = await _loaded(backend);
      final session = ChatSession(engine, maxContextTokens: 4096);
      final tool = camera();
      late int tokensBeforeImage;

      final result = await session.sendWithTools(
        'Take a photo.',
        tools: [tool],
        onToolCall: (_) {
          tokensBeforeImage = backend.tokenizeCalls;
          return LlamaToolOutput(
            output: {'ok': true},
            content: [photos['front']!],
          );
        },
      );

      expect(result.stopReason, LlamaToolLoopStopReason.completed);
      expect(session.lastRequestFitContext, isTrue);
      expect(backend.tokenizeCalls, greaterThan(tokensBeforeImage));
      expect(backend.media.last, [same(photos['front'])]);
      final history = session.history.toList();
      final dispatches = backend.prompts.length;
      late int tokensBeforeUrl;

      await expectLater(
        session.sendWithTools(
          'Take another photo.',
          tools: [tool],
          onToolCall: (_) {
            tokensBeforeUrl = backend.tokenizeCalls;
            return const LlamaToolOutput(
              output: {'ok': true},
              content: [
                LlamaImageContent(url: 'https://camera.example.test/photo'),
              ],
            );
          },
        ),
        _unsupported('path or bytes'),
      );

      expect(backend.tokenizeCalls, tokensBeforeUrl);
      expect(backend.prompts, hasLength(dispatches + 1));
      expect(session.history, orderedEquals(history));
    });
  });
}

class _CaptureBackend extends MockLlamaBackend
    implements BackendChatPromptGeneration {
  String? chatPrompt;
  String? marker;
  List<LlamaContentPart>? parts;

  @override
  Stream<List<int>> generateChatPrompt(
    int contextHandle,
    String prompt,
    GenerationParams params, {
    required String mediaMarker,
    List<LlamaContentPart>? parts,
  }) async* {
    chatPrompt = prompt;
    marker = mediaMarker;
    this.parts = parts;
    yield utf8.encode('response');
  }
}

class _ToolMediaBackend extends _CaptureBackend
    implements BackendToolResultMedia {
  @override
  Set<LlamaToolResultMedia> get toolResultMedia => const {
    LlamaToolResultMedia.image,
  };
}

class _MetadataToolMediaBackend extends _ToolMediaBackend {
  _MetadataToolMediaBackend(this.metadata);

  final Map<String, String> metadata;

  @override
  Future<Map<String, String>> modelMetadata(int modelHandle) async => metadata;
}

class _AudioToolMediaBackend extends _CaptureBackend
    implements BackendToolResultMedia {
  _AudioToolMediaBackend({required this.audio});

  final bool audio;

  @override
  Set<LlamaToolResultMedia> get toolResultMedia => const {
    LlamaToolResultMedia.image,
    LlamaToolResultMedia.audio,
  };

  @override
  Future<bool> supportsAudio(int mmContextHandle) async => audio;
}

class _ProjectedTokenBackend extends _AudioToolMediaBackend {
  _ProjectedTokenBackend({this.projectedTokens = 897, this.countError})
    : super(audio: true) {
    registerMultimodalPromptTokenCounter(
      this,
      () => countMultimodalPromptTokens,
    );
  }

  final int projectedTokens;
  final Object? countError;
  String? countedPrompt;
  String? countedMarker;
  List<LlamaContentPart>? countedMedia;

  Future<int> countMultimodalPromptTokens(
    int modelHandle,
    String prompt,
    String mediaMarker,
    List<LlamaContentPart> media, {
    RegisterMultimodalCountCancel? onSubscriptionCancel,
  }) async {
    countedPrompt = prompt;
    countedMarker = mediaMarker;
    countedMedia = media;
    if (countError case final error?) throw error;
    return projectedTokens;
  }
}

class _ImageOnlyAudioProjectorBackend extends _ToolMediaBackend {
  @override
  Future<bool> supportsAudio(int mmContextHandle) async => true;
}

/// Replies with [replies] in order, recording each prompt and its media.
class _ScriptedBackend extends _ToolMediaBackend {
  _ScriptedBackend(
    this.replies, {
    this.followUp,
    this.audio = false,
    this.chunked = false,
  });

  final bool audio;
  final bool chunked;

  @override
  Future<bool> supportsAudio(int mmContextHandle) async => audio;

  @override
  Set<LlamaToolResultMedia> get toolResultMedia => {
    ...super.toolResultMedia,
    if (audio) LlamaToolResultMedia.audio,
  };

  final List<String> replies;
  final Stream<List<int>> Function()? followUp;
  final List<String> prompts = [];
  final List<List<LlamaContentPart>> media = [];

  Stream<List<int>> _reply(String prompt, List<LlamaContentPart>? parts) {
    prompts.add(prompt);
    media.add([
      for (final part in parts ?? const <LlamaContentPart>[])
        if (part is LlamaImageContent || part is LlamaAudioContent) part,
    ]);
    if (prompts.length == 2 && followUp != null) return followUp!();
    final reply = replies.removeAt(0);
    if (chunked) {
      return Stream.fromIterable(
        reply.runes.map((rune) => utf8.encode(String.fromCharCode(rune))),
      );
    }
    return Stream.value(utf8.encode(reply));
  }

  @override
  Stream<List<int>> generate(
    int contextHandle,
    String prompt,
    GenerationParams params, {
    List<LlamaContentPart>? parts,
  }) => _reply(prompt, parts);

  @override
  Stream<List<int>> generateChatPrompt(
    int contextHandle,
    String prompt,
    GenerationParams params, {
    required String mediaMarker,
    List<LlamaContentPart>? parts,
  }) {
    marker = mediaMarker;
    return _reply(prompt, parts);
  }
}
