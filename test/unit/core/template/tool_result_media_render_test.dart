@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:llamadart/llamadart.dart';
import 'package:test/test.dart';

import '../../../support/qwen3_vl_tool_media_fixture.dart';
import '../../../support/tool_audio_fixture.dart';

LlamaChatTemplateResult _render(
  List<LlamaChatMessage> messages, {
  String? template,
  List<ToolDefinition>? tools,
  Map<String, dynamic>? responseFormat,
}) => ChatTemplateEngine.render(
  templateSource: template ?? Qwen3VlToolMediaFixture.template,
  messages: messages,
  metadata: const {},
  tools: tools,
  responseFormat: responseFormat,
);

final _tool = ToolDefinition(
  name: 'take_photo',
  description: 'Takes a photo.',
  parameters: const [],
);

Matcher _unsupported(String fragment) => throwsA(
  isA<LlamaUnsupportedException>().having(
    (error) => error.message,
    'message',
    contains(fragment),
  ),
);

void main() {
  final upstream = Qwen3VlToolMediaFixture.load();
  final qwenXml =
      (jsonDecode(
                File(
                  'test/fixtures/qwen3_5_tool_media_upstream.json',
                ).readAsStringSync(),
              )
              as Map<String, dynamic>)['templates']
          as Map<String, dynamic>;

  test('the fixture template is the Hermes format', () {
    expect(
      ChatTemplateEngine.detectFormat(Qwen3VlToolMediaFixture.template),
      ChatFormat.hermes,
    );
  });

  final mediaCases = [
    ('two_results', Qwen3VlToolMediaFixture.twoResults()),
    (
      'user_image_then_tool_image',
      Qwen3VlToolMediaFixture.userImageThenToolImage(),
    ),
    (
      'image_empty_text',
      Qwen3VlToolMediaFixture.singleResult(
        result: null,
        parts: [
          Qwen3VlToolMediaFixture.red,
          const LlamaTextContent(''),
          const LlamaTextContent('x'),
        ],
      ),
    ),
    (
      'text_empty_image_empty_text',
      Qwen3VlToolMediaFixture.singleResult(
        result: 'a',
        parts: [
          const LlamaTextContent(''),
          Qwen3VlToolMediaFixture.red,
          const LlamaTextContent(''),
          const LlamaTextContent('b'),
        ],
      ),
    ),
  ];
  for (final (name, messages) in mediaCases) {
    test('Qwen3-VL renders $name as llama-server does', () {
      expect(_render(messages).prompt, upstream.prompt(name));
    });

    test('Qwen3-VL renders $name as llama-server does with tools', () {
      // Tools add only the system preamble; the turns stay the same.
      final prompt = _render(messages, tools: [_tool]).prompt;
      expect(prompt, endsWith(upstream.prompt(name)));
      expect(prompt, startsWith('<|im_start|>system\n# Tools'));
    });
  }

  test('tool-result media keep the Hermes lazy tool grammar', () {
    // Only top-level media take the typed-content render, which sets no
    // grammar triggers; tool-result media are already marker text.
    final rendered = _render(
      Qwen3VlToolMediaFixture.twoResults(),
      tools: [_tool],
    );
    expect(rendered.grammarLazy, isTrue);
    expect(rendered.grammarTriggers.map((trigger) => trigger.value), [
      '<tool_call>',
    ]);
    expect(rendered.preservedTokens, contains('<tool_call>'));
  });

  test('a custom marker takes each media position', () {
    final prompt = ChatTemplateEngine.render(
      templateSource: Qwen3VlToolMediaFixture.template,
      messages: Qwen3VlToolMediaFixture.twoResults(),
      metadata: const {},
      mediaMarker: '<__media_x__>',
    ).prompt;
    expect(
      prompt,
      upstream.prompt('two_results').replaceAll('<__media__>', '<__media_x__>'),
    );
  });

  final textCases = [
    ('typed_text_parts', Qwen3VlToolMediaFixture.textOnly()),
    ('string_only_text_parts', Qwen3VlToolMediaFixture.textOnly()),
    (
      'string_only_leading_empty_result',
      Qwen3VlToolMediaFixture.textOnly(result: '', parts: ['x']),
    ),
    (
      'string_only_null_result_leading_empty_part',
      Qwen3VlToolMediaFixture.textOnly(result: null, parts: ['', 'x']),
    ),
    (
      'string_only_empty_middle_part',
      Qwen3VlToolMediaFixture.textOnly(parts: ['', 'x']),
    ),
    (
      'string_only_whitespace_result',
      Qwen3VlToolMediaFixture.singleResult(
        result: ' ',
        parts: [const LlamaTextContent('x')],
      ),
    ),
    (
      'string_only_newline_part_first',
      Qwen3VlToolMediaFixture.singleResult(
        result: null,
        parts: [const LlamaTextContent('\n'), const LlamaTextContent('x')],
      ),
    ),
  ];
  for (final (name, messages) in textCases) {
    test('text-only content renders $name as llama-server does', () {
      final upstreamCase = upstream.textOnlyCase(name);
      final prompt = _render(
        messages,
        template: File(
          'test/fixtures/${upstreamCase['template']}',
        ).readAsStringSync(),
      ).prompt;
      expect(prompt, upstreamCase['prompt']);
    });
  }

  group('Gemma 4 tool-result content', () {
    final upstream =
        jsonDecode(
              File(
                'test/fixtures/gemma4_tool_media_upstream.json',
              ).readAsStringSync(),
            )
            as Map<String, dynamic>;
    final templates = upstream['templates'] as Map<String, dynamic>;

    List<LlamaChatMessage> photoResult({
      required Object? result,
      required List<LlamaContentPart> parts,
    }) => [
      const LlamaChatMessage.fromText(
        role: LlamaChatRole.user,
        text: 'Call take_photo now and tell me the main color in the photo.',
      ),
      const LlamaChatMessage.withContent(
        role: LlamaChatRole.assistant,
        content: [
          LlamaToolCallContent(
            id: 'call_0',
            name: 'take_photo',
            arguments: {},
            rawJson: '{}',
          ),
        ],
      ),
      LlamaChatMessage.withContent(
        role: LlamaChatRole.tool,
        content: [
          LlamaToolResultContent(
            id: 'call_0',
            name: 'take_photo',
            result: result,
            content: parts,
          ),
        ],
      ),
    ];

    for (final entry in templates.entries) {
      final template = File('test/fixtures/${entry.key}').readAsStringSync();
      final expected = entry.value['prompts'] as Map<String, dynamic>;
      for (final (name, messages) in [
        ...mediaCases,
        (
          'single_result',
          photoResult(
            result: const {'ok': true},
            parts: [Qwen3VlToolMediaFixture.red],
          ),
        ),
        (
          'typed_text_parts',
          photoResult(result: 'a', parts: const [LlamaTextContent('b')]),
        ),
      ]) {
        test('${entry.key} renders $name as pinned llama-server does', () {
          final rendered = _render(messages, template: template);
          expect(rendered.format, ChatFormat.gemma4.index);
          // llama-server adds BOS during tokenization.
          expect(rendered.prompt, '<bos>${expected[name]}');
        });
      }

      test('${entry.key} preserves custom tool-result markers', () {
        const marker = '<__media_x__>';
        final rendered = ChatTemplateEngine.render(
          templateSource: template,
          messages: Qwen3VlToolMediaFixture.twoResults(),
          metadata: const {},
          mediaMarker: marker,
        );
        expect(
          rendered.prompt,
          ('<bos>${expected['two_results']}').replaceAll('<__media__>', marker),
        );
      });
    }

    for (final copies in [0, 2]) {
      test('rejects rendering each tool turn $copies times', () {
        final template =
            '{#- OpenAI Chat Completions: #}'
            '<|turn>{% for m in messages %}{% if m.role == "tool" %}'
            '${List.filled(copies, '{{ m.content }}').join()}'
            '{% endif %}{% endfor %}<turn|>';
        expect(ChatTemplateEngine.detectFormat(template), ChatFormat.gemma4);
        expect(
          () =>
              _render(Qwen3VlToolMediaFixture.twoResults(), template: template),
          _unsupported(
            'rendered ${copies * 2} media markers for 2 media parts',
          ),
        );
      });
    }
  });

  group('audio tool-result content', () {
    final cases = toolAudioCases();
    final prompts = toolAudioReferencePrompts();
    for (final entry in toolAudioTemplateFormats.entries) {
      final template = File('test/fixtures/${entry.key}').readAsStringSync();
      for (final entryCase in cases.entries) {
        test(
          '${entry.key} renders ${entryCase.key} as pinned llama-server does',
          () {
            final rendered = _render(entryCase.value, template: template);
            expect(rendered.format, entry.value.index);
            final bos = entry.value == ChatFormat.gemma4 ? '<bos>' : '';
            expect(
              rendered.prompt,
              '$bos${prompts[entry.key]![entryCase.key]}',
            );
          },
        );
      }
    }

    for (final copies in [0, 2]) {
      test('rejects rendering each audio marker $copies times', () {
        final template =
            '{#- OpenAI Chat Completions: #}'
            '<|turn>{% for m in messages %}{% if m.role == "tool" %}'
            '${List.filled(copies, '{{ m.content }}').join()}'
            '{% endif %}{% endfor %}<turn|>';
        expect(
          () => _render(cases['two_audio_results']!, template: template),
          _unsupported(
            'rendered ${copies * 2} media markers for 2 media parts',
          ),
        );
      });
    }
  });

  for (final entry in qwenXml.entries) {
    final reference = entry.value as Map<String, dynamic>;
    final template = File(
      'test/fixtures/${reference['template']}',
    ).readAsStringSync();
    final prompts = reference['prompts'] as Map<String, dynamic>;

    test('${entry.key} uses the Qwen3 XML format', () {
      expect(
        ChatTemplateEngine.detectFormat(template),
        ChatFormat.qwen3CoderXml,
      );
    });

    for (final (name, messages) in [
      ...mediaCases,
      ...textCases,
      (
        'whitespace_trim',
        Qwen3VlToolMediaFixture.singleResult(
          result: ' ',
          parts: [
            const LlamaTextContent(''),
            Qwen3VlToolMediaFixture.red,
            const LlamaTextContent(''),
            const LlamaTextContent('  '),
          ],
        ),
      ),
    ]) {
      if (!prompts.containsKey(name)) continue;
      test('${entry.key} renders $name as llama-server does', () {
        expect(_render(messages, template: template).prompt, prompts[name]);
      });
    }

    test('${entry.key} keeps a custom marker in each tool result', () {
      const marker = '<__media_x__>';
      final prompt = ChatTemplateEngine.render(
        templateSource: template,
        messages: Qwen3VlToolMediaFixture.twoResults(),
        metadata: const {},
        mediaMarker: marker,
      ).prompt;
      expect(
        prompt,
        (prompts['two_results'] as String).replaceAll('<__media__>', marker),
      );
    });
  }

  for (final copies in [0, 2]) {
    test('Qwen3 XML rejects a template that renders each tool turn '
        '$copies times', () {
      final template =
          '{% for m in messages %}{% if m.role == "tool" %}'
          '${List.filled(copies, '{{ m.content }}').join()}'
          '{% endif %}{% endfor %}'
          '<tool_call><function=example><parameter=example>'
          'Function calls MUST follow the specified format</function></tool_call>';
      expect(
        ChatTemplateEngine.detectFormat(template),
        ChatFormat.qwen3CoderXml,
      );
      expect(
        () => _render(Qwen3VlToolMediaFixture.twoResults(), template: template),
        _unsupported('rendered ${copies * 2} media markers for 2 media parts'),
      );
    });
  }

  test('formats not qualified for tool-result content throw', () {
    for (final template in [
      'test/fixtures/templates/Llama-3_2-3B-Instruct.jinja',
    ]) {
      expect(
        () => _render(
          Qwen3VlToolMediaFixture.twoResults(),
          template: File(template).readAsStringSync(),
        ),
        _unsupported('not qualified'),
        reason: template,
      );
    }
  });

  test('text-only content needs a qualified format too', () {
    expect(
      () => _render(
        const [
          LlamaChatMessage.withContent(
            role: LlamaChatRole.tool,
            content: [
              LlamaToolResultContent(
                name: 'lookup',
                result: 1,
                content: [LlamaTextContent('a')],
              ),
            ],
          ),
        ],
        template: File(
          'test/fixtures/templates/Llama-3_2-3B-Instruct.jinja',
        ).readAsStringSync(),
      ),
      _unsupported('not qualified'),
    );
  });

  test('a response schema with tools routes to generic and throws', () {
    expect(
      () => _render(
        Qwen3VlToolMediaFixture.twoResults(),
        tools: [_tool],
        responseFormat: const {
          'type': 'json_schema',
          'json_schema': {
            'schema': {'type': 'object'},
          },
        },
      ),
      _unsupported('generic'),
    );
  });

  test('a Hermes template that drops tool turns throws', () {
    const dropsTools =
        '{% for m in messages %}{% if m.role != "tool" %}'
        '{{ m.content }}{% endif %}{% endfor %}<tool_call>';
    expect(
      () => _render(Qwen3VlToolMediaFixture.twoResults(), template: dropsTools),
      _unsupported('rendered 0 media markers for 2 media parts'),
    );
  });

  test('a Hermes template that repeats tool turns throws', () {
    const repeatsTools =
        '{% for m in messages %}{{ m.content }}{% if m.role == "tool" %}'
        '{{ m.content }}{% endif %}{% endfor %}<tool_call>';
    expect(
      () =>
          _render(Qwen3VlToolMediaFixture.twoResults(), template: repeatsTools),
      _unsupported('rendered 4 media markers for 2 media parts'),
    );
  });

  test('invalid nested parts throw before rendering', () {
    expect(
      () => _render([
        LlamaChatMessage.withContent(
          role: LlamaChatRole.tool,
          content: [
            LlamaToolResultContent(
              name: 'record',
              result: null,
              content: [LlamaVideoContent(path: '/v.mp4')],
            ),
          ],
        ),
      ]),
      _unsupported('Video'),
    );
  });
}
