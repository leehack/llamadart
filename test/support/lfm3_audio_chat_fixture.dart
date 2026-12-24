import 'dart:typed_data';

import 'package:llamadart/llamadart.dart';

export 'lfm3_audio_chat_assets.dart';

const lfm3AudioFixtureTranscript = 'The red bicycle is beside the blue door.';
const lfm3AudioGenerationParams = GenerationParams(
  maxTokens: 48,
  temp: 0,
  topK: 1,
  topP: 1,
  penalty: 1,
  seed: 7,
  streamBatchTokenThreshold: 1,
);

List<LlamaChatMessage> lfm3AudioMessages(Uint8List wav) => [
  const LlamaChatMessage.fromText(
    role: LlamaChatRole.system,
    text: 'Perform ASR in English.',
  ),
  LlamaChatMessage.withContent(
    role: LlamaChatRole.user,
    content: [LlamaAudioContent(bytes: wav)],
  ),
];
