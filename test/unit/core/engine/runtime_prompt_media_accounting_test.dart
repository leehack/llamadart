import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/core/engine/chat_template_renderer.dart';
import 'package:test/test.dart';

void main() {
  test('retains tool result media in the runtime accounting prompt', () async {
    final result = await ChatTemplateRenderer.render(
      loadMetadata: () async => const {
        'tokenizer.chat_template':
            '{% for m in messages %}RUNTIME:'
            '{% if m.content is string %}{{ m.content }}'
            '{% else %}{% for p in m.content %}{{ p.response }}'
            '{% endfor %}{% endif %}{% endfor %}',
        parsingChatTemplateMetadataKey:
            '{# <tool_call> #}{% for m in messages %}PARSE:{{ m.content }}'
            '{% endfor %}',
        runtimeToolPartsMetadataKey: 'true',
      },
      tokenize: (text, {bool addSpecial = true}) async =>
          List.filled(text.length, 0),
      messages: const [
        LlamaChatMessage.withContent(
          role: LlamaChatRole.tool,
          content: [
            LlamaToolResultContent(
              name: 'get_map',
              result: 'Paris map:',
              content: [
                LlamaImageContent(path: 'map.png'),
                LlamaAudioContent(path: 'directions.wav'),
              ],
            ),
          ],
        ),
      ],
      renderRuntimePrompt: true,
    );

    const prompt = 'RUNTIME:Paris map:<__media__><__media__>';
    expect(
      (prompt: result.prompt, tokenCount: result.tokenCount),
      (prompt: prompt, tokenCount: prompt.length),
    );
  });
}
