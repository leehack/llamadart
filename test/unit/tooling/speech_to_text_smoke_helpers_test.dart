@TestOn('vm')
library;

import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:test/test.dart';

import '../../support/speech_to_text_smoke_helpers.dart';

void main() {
  test('the default audio matches the pinned fixture digest', () async {
    final audio = File(defaultSpeechSmokeAudioPath);
    expect(audio.existsSync(), isTrue);
    expect(
      (await sha256.bind(audio.openRead()).first).toString(),
      defaultSpeechSmokeAudioSha256,
    );
  });

  test('omitting both overrides selects the pinned fixture', () {
    expect(resolveSpeechSmokeFixture(audioPath: '', expectedText: ''), (
      audioPath: defaultSpeechSmokeAudioPath,
      expectedText: defaultSpeechSmokeExpectedText,
      sha256: defaultSpeechSmokeAudioSha256,
    ));
  });

  test('accepts a custom audio and transcript together', () {
    expect(
      resolveSpeechSmokeFixture(audioPath: 'sample.wav', expectedText: 'Text.'),
      (audioPath: 'sample.wav', expectedText: 'Text.', sha256: null),
    );
  });

  test('rejects incomplete fixture overrides', () {
    expect(
      () => resolveSpeechSmokeFixture(
        audioPath: 'sample.wav',
        expectedText: '   ',
      ),
      throwsArgumentError,
    );
    expect(
      () => resolveSpeechSmokeFixture(audioPath: '', expectedText: 'Text.'),
      throwsArgumentError,
    );
  });

  test(
    'normalizes case, punctuation and whitespace while preserving words',
    () {
      expect(
        normalizeSpeechTranscript('  Mr. Quilter;\nWELCOME — Élodie 42!  '),
        'mr quilter welcome élodie 42',
      );
      expect(normalizeSpeechTranscript('a;word'), 'a word');
    },
  );

  test('uses enough copies to overflow at different prompt lengths', () {
    const baseTextTokens = 14;
    const contextSize = 256;
    for (final (singlePromptTokens, expectedCopies) in [
      (92, 4),
      (123, 3),
      (159, 2),
    ]) {
      expect(
        audioOverflowCopyCount(
          singlePromptTokens: singlePromptTokens,
          baseTextTokens: baseTextTokens,
          contextSize: contextSize,
        ),
        expectedCopies,
      );
    }
    expect(
      audioOverflowCopyCount(
        singlePromptTokens: 300,
        baseTextTokens: 280,
        contextSize: contextSize,
      ),
      2,
    );
    expect(
      () => audioOverflowCopyCount(
        singlePromptTokens: baseTextTokens,
        baseTextTokens: baseTextTokens,
        contextSize: contextSize,
      ),
      throwsArgumentError,
    );
  });

  test('requires a positive audio chunk number on chunk-level routes', () {
    final matcher = audioContextOverflowMatcher(chunkEval: true);
    const failure = 'Multimodal prompt evaluation failed: 1';
    for (final chunk in [1, 5, 7]) {
      expect(
        '$failure (failed to decode audio chunk $chunk). Details.',
        matcher,
      );
    }
    for (final detail in [
      'failed to decode audio chunk 0',
      'failed to eval audio chunk 5',
      'failed to decode image chunk 5',
    ]) {
      expect('$failure ($detail). Details.', isNot(matcher));
    }
    expect('$failure. Details.', isNot(matcher));
    expect('$failure. Details.', audioContextOverflowMatcher(chunkEval: false));
  });
}
