import 'dart:math' as math;

import 'package:test/test.dart';

import 'speech_to_text_smoke_fixture.dart';

export 'speech_to_text_smoke_fixture.dart';

({String audioPath, String expectedText, String? sha256})
resolveSpeechSmokeFixture({String? audioPath, String? expectedText}) {
  final path = audioPath ?? '';
  final transcript = expectedText?.trim() ?? '';
  if (path.trim().isEmpty && transcript.isEmpty) {
    return (
      audioPath: defaultSpeechSmokeAudioPath,
      expectedText: defaultSpeechSmokeExpectedText,
      sha256: defaultSpeechSmokeAudioSha256,
    );
  }
  if (path.trim().isEmpty || transcript.isEmpty) {
    throw ArgumentError(
      'Provide both an audio path and a nonempty transcript.',
    );
  }
  return (audioPath: path, expectedText: transcript, sha256: null);
}

final _nonWordCharacters = RegExp(r'[^\p{L}\p{N}]+', unicode: true);

String normalizeSpeechTranscript(String text) =>
    text.toLowerCase().replaceAll(_nonWordCharacters, ' ').trim();

int audioOverflowCopyCount({
  required int singlePromptTokens,
  required int baseTextTokens,
  required int contextSize,
}) {
  if (singlePromptTokens > contextSize) return 2;
  final perCopy = singlePromptTokens - baseTextTokens;
  if (perCopy <= 0) {
    throw ArgumentError.value(perCopy, 'perCopy', 'Must be positive.');
  }
  return math.max(2, contextSize ~/ perCopy + 1);
}

Matcher audioContextOverflowMatcher({required bool chunkEval}) => chunkEval
    ? matches(
        RegExp(
          r'Multimodal prompt evaluation failed: 1 \(failed to decode audio chunk [1-9]\d*\)\. ',
        ),
      )
    : contains('Multimodal prompt evaluation failed: 1. ');
