import 'dart:typed_data';

import 'package:llamadart/llamadart.dart';

const lfm3AudioFixtureDirectory = 'build/web_lfm3_audio';
const lfm3AudioModelFilename = 'LFM3-Audio-2B-Q4_K_M.gguf';
const lfm3AudioProjectorFilename = 'mmproj-LFM3-Audio-2B-Q8_0.gguf';

const lfm3AudioModelBytes = 1099626016;
const lfm3AudioProjectorBytes = 303811840;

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
