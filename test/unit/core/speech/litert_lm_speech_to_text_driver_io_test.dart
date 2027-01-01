@TestOn('vm')
library;

import 'dart:ffi';
import 'dart:typed_data';

import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/litert_lm/litert_lm_runtime.dart';
import 'package:llamadart/src/backends/litert_lm/litert_lm_runtime_client_contract.dart';
import 'package:llamadart/src/core/speech/litert_lm_speech_to_text_driver.dart';
import 'package:llamadart/src/core/speech/litert_lm_speech_to_text_driver_io.dart';
import 'package:test/test.dart';

void main() {
  test(
    'failed worker initialization settles without an update listener',
    () async {
      await expectLater(
        createLiteRtLmSpeechToTextDriver()
            .start(_missingConfig, libraryPath: _missingLibrary)
            .timeout(const Duration(seconds: 3)),
        throwsA(_startupFailure),
      );
    },
  );

  test(
    'public ASR startup failure releases the task slot for retries',
    () async {
      debugLiteRtLmSpeechToTextDriverOverride = _StartupFailureDriver();
      addTearDown(() => debugLiteRtLmSpeechToTextDriverOverride = null);
      final recognizer = SpeechToTextEngine.liteRtLm(_missingConfig);
      addTearDown(recognizer.dispose);

      for (var attempt = 0; attempt < 2; attempt++) {
        await expectLater(
          recognizer.startStream().timeout(const Duration(seconds: 3)),
          throwsA(_startupFailure),
        );
        await expectLater(
          recognizer
              .transcribeOnce(
                SpeechToTextRequest(
                  audio: SpeechAudioPcmInput(Float32List(160)),
                ),
              )
              .timeout(const Duration(seconds: 3)),
          throwsA(_startupFailure),
        );
      }
    },
  );

  group('probe on macOS x86_64', () {
    setUp(() => debugLiteRtLmAbiOverride = Abi.macosX64);
    tearDown(() => debugLiteRtLmAbiOverride = null);

    test('reports the typed unsupported reason', () async {
      final support = await createLiteRtLmSpeechToTextDriver().probeSupport();

      expect(support.isSupported, isFalse);
      expect(
        support.unsupportedReason,
        allOf(
          contains('LiteRT-LM is not available on macOS x86_64'),
          contains('leehack/litert-lm-native#72'),
        ),
      );
    });

    test('probes an explicit libraryPath', () async {
      final support = await createLiteRtLmSpeechToTextDriver().probeSupport(
        libraryPath: _missingLibrary,
      );

      expect(support.isSupported, isFalse);
      expect(
        support.unsupportedReason,
        isNot(contains('LiteRT-LM is not available on macOS x86_64')),
      );
    });
  });

  test('skips only LiteRT-LM incomplete BPE ASR windows', () {
    final session = _FakeAsrSession(<Object>[
      LlamaSpeechException(
        'LiteRT-LM ASR inference failed with native status 9.',
        'The set of token IDs passed to the tokenizer is part of a BPE '
            'sequence and needs more tokens to be decoded.',
      ),
      const LiteRtLmAsrProcessResult(
        state: LiteRtLmAsrProcessState.update,
        confirmedText: 'recovered',
      ),
    ]);

    expect(processLiteRtLmSpeechWindow(session), isNull);
    expect(processLiteRtLmSpeechWindow(session)?.confirmedText, 'recovered');
  });

  test('does not hide unrelated LiteRT-LM ASR failures', () {
    final error = LlamaSpeechException(
      'LiteRT-LM ASR inference failed with native status 9.',
      'Model invocation failed.',
    );
    final session = _FakeAsrSession(<Object>[error]);

    expect(() => processLiteRtLmSpeechWindow(session), throwsA(same(error)));
  });

  test(
    'propagates LlamaBackendInitializationException from worker startup',
    () async {
      final driver = createLiteRtLmSpeechToTextDriverWithRuntime(
        _throwingInitSpeechClient,
      );
      await expectLater(
        driver
            .start(_missingConfig, libraryPath: _missingLibrary)
            .timeout(const Duration(seconds: 3)),
        throwsA(
          isA<LlamaBackendInitializationException>().having(
            (error) => error.message,
            'message',
            _initFailureMessage,
          ),
        ),
      );
    },
  );

  test(
    'wraps real ASR worker startup errors as LlamaSpeechException',
    () async {
      final driver = createLiteRtLmSpeechToTextDriverWithRuntime(
        _throwingStateSpeechClient,
      );
      await expectLater(
        driver
            .start(_missingConfig, libraryPath: _missingLibrary)
            .timeout(const Duration(seconds: 3)),
        throwsA(
          isA<LlamaSpeechException>()
              .having(
                (error) => error.message,
                'message',
                'LiteRT-LM speech recognition failed.',
              )
              .having(
                (error) => error.details,
                'details',
                contains('real session failure'),
              ),
        ),
      );
    },
  );

  test('preserves the ASR GPU buffer-limit reason at startup', () async {
    final driver = createLiteRtLmSpeechToTextDriverWithRuntime(
      _gpuBufferLimitSpeechClient,
    );
    await expectLater(
      driver.start(
        const LiteRtLmAsrRuntimeConfig(
          modelPath: 'qwen3-asr.litertlm',
          tokenizerPath: 'tokenizer.json',
          modelPreset: LiteRtLmAsrModelPreset.qwen3Asr0_6b,
        ),
        libraryPath: _missingLibrary,
      ),
      throwsA(
        isA<LlamaSpeechException>().having(
          (error) => error.details,
          'details',
          allOf(
            contains(
              'LiteRT-LM ASR engine creation failed with native status 8.',
            ),
            contains(_asrGpuBufferLimitDetail),
            isNot(contains('cache directory')),
          ),
        ),
      ),
    );
  });
}

const _initFailureMessage =
    'LiteRT-LM runtime could not be loaded on macos-arm64 '
    '(ARTIFACT_MISSING): A declared shared library for macOS is missing.';

LiteRtLmRuntimeClientContract _throwingInitSpeechClient(String? _) =>
    throw LlamaBackendInitializationException(_initFailureMessage);

LiteRtLmRuntimeClientContract _throwingStateSpeechClient(String? _) =>
    throw StateError('real session failure');

LiteRtLmRuntimeClientContract _gpuBufferLimitSpeechClient(String? _) =>
    _GpuBufferLimitSpeechClient();

const _asrGpuBufferLimitDetail =
    'Buffer with size - 155582464 bytes can not be created. Max buffer size '
    'for this GPU - 134217728 bytes. Shape - {bhwdc, {1, 1, 1, 1, 155582464}}, '
    'data type - uint8.; INT8 weights tensor 2039 with shape [151936, 1, 1, '
    '1024] is not supported on this WebGPU device.';

class _GpuBufferLimitSpeechClient implements LiteRtLmRuntimeClientContract {
  @override
  bool get supportsAsrBridge => true;

  @override
  LiteRtLmAsrRuntimeSession createAsrSession(LiteRtLmAsrRuntimeConfig config) =>
      throw LlamaSpeechException(
        'LiteRT-LM ASR engine creation failed with native status 8.',
        _asrGpuBufferLimitDetail,
      );

  @override
  void dispose() {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final _startupFailure = isA<LlamaSpeechException>()
    .having(
      (error) => error.message,
      'message',
      'LiteRT-LM speech recognition failed.',
    )
    .having(
      (error) => error.details,
      'details',
      contains('Failed to load any LiteRT-LM library candidate'),
    );

const _missingLibrary = '/nonexistent/llamadart-asr-startup-test/library';
const _missingConfig = LiteRtLmAsrRuntimeConfig(
  modelPath: '/nonexistent/llamadart-asr-startup-test/model',
  tokenizerPath: '/nonexistent/llamadart-asr-startup-test/tokenizer',
  modelPreset: LiteRtLmAsrModelPreset.moonshineTiny,
);

class _StartupFailureDriver implements LiteRtLmSpeechToTextDriver {
  @override
  Future<LiteRtLmSpeechToTextSupport> probeSupport({
    String? libraryPath,
  }) async => const LiteRtLmSpeechToTextSupport(isSupported: true);

  @override
  Future<LiteRtLmSpeechToTextWorker> start(
    LiteRtLmAsrRuntimeConfig config, {
    String? libraryPath,
  }) => createLiteRtLmSpeechToTextDriver().start(
    config,
    libraryPath: _missingLibrary,
  );
}

class _FakeAsrSession implements LiteRtLmAsrRuntimeSession {
  _FakeAsrSession(this._results);

  final List<Object> _results;
  int _index = 0;

  @override
  LiteRtLmAsrProcessResult processNext() {
    final value = _results[_index++];
    if (value is Exception) {
      throw value;
    }
    return value as LiteRtLmAsrProcessResult;
  }

  @override
  void cancel() {}

  @override
  void dispose() {}

  @override
  void finishAudio() {}

  @override
  LiteRtLmAsrPushResult pushAudio(Float32List samples) =>
      LiteRtLmAsrPushResult(acceptedSamples: samples.length, wouldBlock: false);

  @override
  void reset() {}
}
