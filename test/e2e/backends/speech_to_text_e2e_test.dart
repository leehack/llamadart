@TestOn('vm')
@Tags(<String>['local-only', 'e2e'])
@Timeout(Duration(minutes: 10))
library;

import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:ffi/ffi.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/llama_cpp/llama_cpp_service.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../../support/speech_to_text_smoke_helpers.dart';
import '../../test_helper.dart';

const _modelPathKey = 'LLAMADART_STT_MODEL_PATH';
const _mmprojPathKey = 'LLAMADART_STT_MMPROJ_PATH';
const _ttsMmprojPathKey = 'LLAMADART_TTS_MMPROJ_PATH';
const _audioPathKey = 'LLAMADART_STT_AUDIO_PATH';
const _expectedTextKey = 'LLAMADART_STT_EXPECTED_TEXT';
const _mediaMarker = '<__media__>';
const _asrPrompt =
    '<|im_start|>user\n${_mediaMarker}Transcribe this audio accurately.'
    '<|im_end|>\n<|im_start|>assistant\n';
const _overflowContextSize = 256;

void main() {
  for (final useBytes in [false, true]) {
    test(
      'transcribes a complete known audio fixture through the public API (bytes: $useBytes)',
      () async {
        final modelPath = _requiredFile(_modelPathKey);
        final mmprojPath = _requiredFile(_mmprojPathKey);
        if (modelPath == null || mmprojPath == null) {
          return;
        }
        final (audioPath: audioPath, expectedText: expectedText) =
            _speechFixture();

        final engine = LlamaEngine(LlamaBackend());
        try {
          await engine.loadModel(
            modelPath,
            modelParams: const ModelParams(
              contextSize: 4096,
              preferredBackend: GpuBackend.cpu,
              gpuLayers: 0,
              numberOfThreads: 2,
              numberOfThreadsBatch: 2,
            ),
          );
          await engine.loadMultimodalProjector(mmprojPath);

          final recognizer = SpeechToTextEngine.attach(
            engine,
            adapter: const Qwen3AsrAdapter(),
          );
          final capabilities = await recognizer.capabilities;
          expect(
            capabilities.isSupported,
            isTrue,
            reason: capabilities.unsupportedReason,
          );

          final bytes = await File(audioPath).readAsBytes();
          final extension = p.extension(audioPath).replaceFirst('.', '');
          final audio = useBytes
              ? SpeechAudioBytesInput(
                  bytes,
                  format: SpeechAudioFormat(
                    encoding: extension.isEmpty ? null : extension,
                  ),
                )
              : SpeechAudioFileInput(audioPath);
          final request = SpeechToTextRequest(
            audio: audio,
            maxOutputTokens: 512,
          );
          final prompt = await engine.chatTemplate([
            LlamaChatMessage.withContent(
              role: LlamaChatRole.user,
              content: [
                const LlamaTextContent('Transcribe this audio accurately.'),
                useBytes
                    ? LlamaAudioContent(bytes: bytes)
                    : LlamaAudioContent(path: audioPath),
              ],
            ),
          ], enableThinking: false);
          // Tokenize only the rendered text to catch inlined audio bytes (#523).
          final textTokens = await engine.tokenize(
            prompt.prompt,
            addSpecial: false,
          );
          expect(textTokens.length, lessThan(128));
          expect(prompt.prompt, contains(_mediaMarker));
          expect(prompt.prompt, isNot(contains('input_audio')));

          String? firstTranscript;
          Future<void> verifyTranscript() async {
            final task = await recognizer.transcribe(request);
            final events = await task.events.toList();
            final completion = await task.done;
            expect(completion.state, SpeechToTextCompletionState.completed);
            expect(events.whereType<SpeechToTextFinalEvent>(), hasLength(1));
            final result = completion.result!;
            expect(
              normalizeSpeechTranscript(result.text),
              normalizeSpeechTranscript(expectedText),
            );
            firstTranscript ??= result.text;
            expect(result.text, firstTranscript);
            expect(result.text, isNot(contains('<asr_text>')));
            expect(result.text, isNot(startsWith('language ')));
            expect(
              await engine.tokenize(result.text),
              hasLength(lessThanOrEqualTo(512)),
            );
          }

          await verifyTranscript();
          final cancelled = await recognizer.transcribe(request);
          cancelled.cancel();
          final cancellationEvents = await cancelled.events.toList();
          expect(
            (await cancelled.done).state,
            SpeechToTextCompletionState.cancelled,
          );
          expect(
            cancellationEvents.whereType<SpeechToTextFinalEvent>(),
            isEmpty,
          );
          await verifyTranscript();
          if (useBytes) {
            final invalid = await recognizer.transcribe(
              SpeechToTextRequest(
                audio: SpeechAudioBytesInput(
                  Uint8List.fromList([0, 1, 2, 3]),
                  format: const SpeechAudioFormat(encoding: 'wav'),
                ),
                maxOutputTokens: 512,
              ),
            );
            final invalidEvents = await invalid.events.toList();
            expect(
              (await invalid.done).state,
              SpeechToTextCompletionState.failed,
            );
            await expectLater(invalid.result, throwsA(isA<LlamaException>()));
            expect(invalidEvents.whereType<SpeechToTextFinalEvent>(), isEmpty);
            await verifyTranscript();
          }
        } finally {
          await engine.dispose();
        }
      },
    );
  }

  test('loads the model from sources and owns it until dispose', () async {
    final modelPath = _requiredFile(_modelPathKey);
    final mmprojPath = _requiredFile(_mmprojPathKey);
    if (modelPath == null || mmprojPath == null) {
      return;
    }
    final (audioPath: audioPath, expectedText: expectedText) = _speechFixture();

    final backend = LlamaBackend();
    final recognizer = await SpeechToTextEngine.load(
      SpeechToTextModel(
        ModelSource.path(modelPath),
        projector: ModelSource.path(mmprojPath),
        adapter: const Qwen3AsrAdapter(),
      ),
      params: const ModelParams(
        contextSize: 4096,
        preferredBackend: GpuBackend.cpu,
        gpuLayers: 0,
        numberOfThreads: 2,
        numberOfThreadsBatch: 2,
      ),
      backend: backend,
    );
    expect(backend.isReady, isTrue);
    try {
      final result = await recognizer.transcribeOnce(
        SpeechToTextRequest(
          audio: SpeechAudioFileInput(audioPath),
          maxOutputTokens: 512,
        ),
      );
      expect(
        normalizeSpeechTranscript(result.text),
        normalizeSpeechTranscript(expectedText),
      );
    } finally {
      await recognizer.dispose();
    }
    expect(recognizer.isDisposed, isTrue);
    expect(backend.isReady, isFalse);
    final disposed = await recognizer.capabilities;
    expect(disposed.isSupported, isFalse);
    expect(disposed.unsupportedReason, 'The SpeechToTextEngine is disposed.');
  });

  test('load disposes a model it cannot use and its backend', () async {
    final modelPath = _requiredFile(_modelPathKey);
    if (modelPath == null) {
      return;
    }

    final backend = LlamaBackend();
    await expectLater(
      SpeechToTextEngine.load(
        SpeechToTextModel(
          ModelSource.path(modelPath),
          adapter: const Qwen3AsrAdapter(),
        ),
        params: const ModelParams(
          contextSize: 4096,
          preferredBackend: GpuBackend.cpu,
          gpuLayers: 0,
          numberOfThreads: 2,
          numberOfThreadsBatch: 2,
        ),
        backend: backend,
      ),
      throwsA(isA<LlamaUnsupportedException>()),
    );
    expect(backend.isReady, isFalse);
  });

  test('rejects a projector made for another model family', () async {
    final modelPath = _requiredFile(_modelPathKey);
    final mmprojPath = _requiredFile(_mmprojPathKey);
    final ttsMmprojPath = _requiredFile(_ttsMmprojPathKey);
    if (modelPath == null || mmprojPath == null || ttsMmprojPath == null) {
      return;
    }
    final textModel = await TestHelper.getTestModel();

    for (final (model, projector) in [
      (modelPath, ttsMmprojPath),
      (textModel.path, mmprojPath),
    ]) {
      final engine = LlamaEngine(LlamaBackend());
      try {
        await engine.loadModel(
          model,
          modelParams: const ModelParams(
            contextSize: 512,
            preferredBackend: GpuBackend.cpu,
            gpuLayers: 0,
            numberOfThreads: 2,
            numberOfThreadsBatch: 2,
          ),
        );
        await expectLater(
          engine.loadMultimodalProjector(projector),
          throwsA(
            isA<LlamaModelException>().having(
              (error) => error.message,
              'message',
              startsWith(
                'The native runtime could not load the multimodal projector',
              ),
            ),
          ),
        );
        final capabilities = await SpeechToTextEngine.attach(
          engine,
          adapter: const Qwen3AsrAdapter(),
        ).capabilities;
        expect(
          capabilities.unsupportedReason,
          startsWith('No multimodal projector is loaded.'),
        );
      } finally {
        await engine.dispose();
      }
    }
  });

  for (final (route, chunkEval) in [
    ('primary mtmd', null),
    ('wrapper mtmd fallback', true),
    ('wrapper mtmd fallback without chunk-level functions', false),
  ]) {
    test(
      'an audio generate whose cancel is already set yields nothing ($route)',
      () async {
        await _withSpeechContext(chunkEval, 4096, (
          service,
          _,
          context,
          audioPath,
          expectedText,
        ) async {
          final cancelToken = calloc<Int8>();
          try {
            Future<(String, int)> generate({required bool cancelled}) async {
              cancelToken.value = cancelled ? 1 : 0;
              final bytes = <int>[];
              await for (final piece in service.generate(
                context,
                _asrPrompt,
                const GenerationParams(
                  maxTokens: 64,
                  temp: 0,
                  topK: 1,
                  seed: 1,
                ),
                cancelToken.address,
                parts: [LlamaAudioContent(path: audioPath)],
              )) {
                bytes.addAll(piece);
              }
              return (
                utf8.decode(bytes),
                service.getPerformanceContext(context)!.promptEvalTokens,
              );
            }

            final (transcript, promptTokens) = await generate(cancelled: false);
            final parsed = const Qwen3AsrAdapter().parseTranscript(transcript);
            expect(
              normalizeSpeechTranscript(parsed.text),
              normalizeSpeechTranscript(expectedText),
            );
            expect(promptTokens, greaterThan(1));

            final (cancelledOutput, cancelledPromptTokens) = await generate(
              cancelled: true,
            );
            expect(cancelledOutput, isEmpty);
            expect(
              cancelledPromptTokens,
              chunkEval == false ? promptTokens : lessThanOrEqualTo(1),
            );

            expect(await generate(cancelled: false), (
              transcript,
              promptTokens,
            ));
          } finally {
            calloc.free(cancelToken);
          }
        });
      },
    );

    test(
      'an audio prompt larger than the context reports overflow ($route)',
      () async {
        await _withSpeechContext(chunkEval, _overflowContextSize, (
          service,
          model,
          context,
          audioPath,
          _,
        ) async {
          final cancelToken = calloc<Int8>();
          try {
            final overflow = audioContextOverflowMatcher(
              chunkEval: chunkEval != false,
            );
            final audio = LlamaAudioContent(path: audioPath);
            final baseTextTokens = service
                .tokenize(
                  model,
                  _asrPrompt.replaceFirst(_mediaMarker, ''),
                  true,
                )
                .length;
            int singlePromptTokens;
            try {
              await service
                  .generate(
                    context,
                    _asrPrompt,
                    const GenerationParams(maxTokens: 1, temp: 0, topK: 1),
                    cancelToken.address,
                    parts: [audio],
                  )
                  .drain<void>();
              singlePromptTokens = service
                  .getPerformanceContext(context)!
                  .promptEvalTokens;
            } on Exception catch (error) {
              expect(error.toString(), overflow);
              singlePromptTokens = _overflowContextSize + 1;
            }
            final copies = audioOverflowCopyCount(
              singlePromptTokens: singlePromptTokens,
              baseTextTokens: baseTextTokens,
              contextSize: _overflowContextSize,
            );
            await expectLater(
              service
                  .generate(
                    context,
                    _asrPrompt.replaceFirst(
                      _mediaMarker,
                      _mediaMarker * copies,
                    ),
                    const GenerationParams(maxTokens: 8, temp: 0, topK: 1),
                    cancelToken.address,
                    parts: List.filled(copies, audio),
                  )
                  .drain<void>(),
              throwsA(
                isA<Exception>().having(
                  (error) => '$error',
                  'message',
                  overflow,
                ),
              ),
            );
          } finally {
            calloc.free(cancelToken);
          }
        });
      },
    );
  }
}

Future<void> _withSpeechContext(
  bool? chunkEval,
  int contextSize,
  Future<void> Function(
    LlamaCppService service,
    int model,
    int context,
    String audioPath,
    String expectedText,
  )
  body,
) async {
  final modelPath = _requiredFile(_modelPathKey);
  final mmprojPath = _requiredFile(_mmprojPathKey);
  if (modelPath == null || mmprojPath == null) {
    return;
  }
  final (audioPath: audioPath, expectedText: expectedText) = _speechFixture();

  final service = LlamaCppService()..setLogLevel(LlamaLogLevel.none);
  try {
    service.initializeBackend();
    if (chunkEval != null) {
      expect(
        service.debugUseWrapperMtmdFallbackForTesting(chunkEval: chunkEval),
        isTrue,
      );
    }
    final modelParams = ModelParams(
      contextSize: contextSize,
      preferredBackend: GpuBackend.cpu,
      gpuLayers: 0,
      numberOfThreads: 2,
      numberOfThreadsBatch: 2,
    );
    final model = service.loadModel(modelPath, modelParams);
    final context = service.createContext(model, modelParams);
    service.createMultimodalContext(model, mmprojPath);
    await body(service, model, context, audioPath, expectedText);
  } finally {
    service.dispose();
  }
}

({String audioPath, String expectedText}) _speechFixture() {
  final fixture = resolveSpeechSmokeFixture(
    audioPath: Platform.environment[_audioPathKey],
    expectedText: Platform.environment[_expectedTextKey],
  );
  final audio = File(fixture.audioPath);
  expect(
    audio.existsSync(),
    isTrue,
    reason: 'Missing fixture at ${audio.path}',
  );
  final expectedSha256 =
      fixture.sha256 ??
      (p.equals(p.absolute(audio.path), p.absolute(defaultSpeechSmokeAudioPath))
          ? defaultSpeechSmokeAudioSha256
          : null);
  if (expectedSha256 != null) {
    expect(sha256.convert(audio.readAsBytesSync()).toString(), expectedSha256);
  }
  return (audioPath: fixture.audioPath, expectedText: fixture.expectedText);
}

String? _requiredFile(String environmentKey) {
  final value = Platform.environment[environmentKey];
  if (value == null || value.isEmpty) {
    markTestSkipped('Set $environmentKey to run the speech-to-text E2E.');
    return null;
  }
  if (!File(value).existsSync()) {
    throw StateError('$environmentKey does not exist: $value');
  }
  return value;
}
