import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:llamadart/llamadart.dart';

final toolAudioTemplateFormats = {
  'templates/gemma-4-E2B-it.jinja': ChatFormat.gemma4,
  'llama_cpp_templates/google-gemma-4-31B-it-interleaved.jinja':
      ChatFormat.gemma4,
  'templates/Qwen3-VL-2B-Instruct.jinja': ChatFormat.hermes,
  'templates/Qwen3_5-0_8B.jinja': ChatFormat.qwen3CoderXml,
};

Map<String, List<LlamaChatMessage>> toolAudioCases() {
  const request =
      'Call record_audio now and transcribe the recording verbatim.';
  const jfk = LlamaAudioContent(path: 'JFK_WAV');
  final bytes = LlamaAudioContent(bytes: Uint8List.fromList([1, 2]));
  final samples = LlamaAudioContent(samples: Float32List.fromList([0.5]));
  final red = LlamaImageContent(bytes: Uint8List.fromList([3]));

  LlamaChatMessage user(String text) =>
      LlamaChatMessage.fromText(role: LlamaChatRole.user, text: text);

  LlamaChatMessage calls(List<String> ids) => LlamaChatMessage.withContent(
    role: LlamaChatRole.assistant,
    content: [
      for (final id in ids)
        LlamaToolCallContent(
          id: id,
          name: 'record_audio',
          arguments: const {},
          rawJson: '{}',
        ),
    ],
  );

  LlamaChatMessage result(String id, List<LlamaContentPart> media) =>
      LlamaChatMessage.withContent(
        role: LlamaChatRole.tool,
        content: [
          LlamaToolResultContent(
            id: id,
            name: 'record_audio',
            result: const {'ok': true},
            content: media,
          ),
        ],
      );

  return {
    'single_audio_result': [
      user(request),
      calls(['call_0']),
      result('call_0', [jfk]),
    ],
    'two_audio_results': [
      user('Record both clips and transcribe each one.'),
      calls(['call_0', 'call_1']),
      result('call_0', [jfk]),
      result('call_1', [bytes]),
    ],
    'user_audio_then_tool_audio': [
      const LlamaChatMessage.withContent(
        role: LlamaChatRole.user,
        content: [jfk, LlamaTextContent('Compare this with a new recording.')],
      ),
      calls(['call_0']),
      result('call_0', [samples]),
    ],
    'mixed_image_and_audio_result': [
      user(request),
      calls(['call_0']),
      result('call_0', [red, bytes]),
    ],
  };
}

Map<String, Map<String, String>> toolAudioReferencePrompts() {
  final fixture =
      jsonDecode(
            File(
              'test/fixtures/gemma4_tool_audio_upstream.json',
            ).readAsStringSync(),
          )
          as Map<String, dynamic>;
  return {
    for (final entry in (fixture['templates'] as Map<String, dynamic>).entries)
      entry.key: (entry.value['prompts'] as Map<String, dynamic>)
          .cast<String, String>(),
  };
}
