@TestOn('vm')
library;

import 'dart:ffi';
import 'dart:io';
import 'dart:mirrors';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:llamadart/backend.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/llama_cpp/bindings.dart';
import 'package:llamadart/src/backends/llama_cpp/exit_teardown_api.dart';
import 'package:llamadart/src/backends/llama_cpp/llama_cpp_service.dart';
import 'package:llamadart/src/backends/llama_cpp/native_barrier_api.dart';
import 'package:test/test.dart';

import '../../support/fake_native_barrier.dart';
import '../../support/synthetic_embedding_gguf.dart';

const _params = ModelParams(
  numberOfThreads: 2,
  numberOfThreadsBatch: 2,
  device: ComputeDevice.cpu,
  gpuLayers: 0,
  contextSize: 64,
);
const _qwen3 = 1;
const _lfm3 = 2;
const _soprano = 3;
const _chatterbox = 4;
const _pocketTts = 5;
const _kokoro = 6;
const _voxCpm2 = 7;
const _speakerReferenceCapability = 2;
const _voiceCapability = 4;
const _languageCapability = 1;
const _streamingCapability = 8;

void main() {
  late _Harness h;
  setUp(() => h = _Harness());
  tearDown(() => h.dispose());

  group('a runtime with the model-type opt-in', () {
    test('accepts the types this core drives and the runtime builds', () {
      h.runtimeTypes = 0x3e;
      h.reportedType = _soprano;

      final capabilities = h.capabilities();

      expect(capabilities.isSupported, isTrue);
      expect(capabilities.model, BackendTextToSpeechModel.soprano);
      expect(h.acceptedMasks.toSet(), {0x3e});
      expect(capabilities.supportsVoice, isFalse);
      expect(capabilities.voices, isEmpty);
      expect(h.legacyInfoCalls, 0);
    });

    test('lists predefined voices in order', () {
      h.reportedType = _lfm3;
      h.model = h.ttsModel;
      h.reportedCapabilities = _voiceCapability | _languageCapability;
      h.voices = ['female', 'male'];

      final capabilities = h.capabilities();

      expect(capabilities.isSupported, isTrue, reason: capabilities.reason);
      expect(capabilities.model, BackendTextToSpeechModel.lfm3Audio);
      expect(capabilities.supportsLanguage, isTrue);
      expect(capabilities.supportsVoice, isTrue);
      expect(capabilities.voices, ['female', 'male']);
      expect(() => capabilities.voices.add('x'), throwsUnsupportedError);
    });

    test('reports voice selection without listing on a runtime before the '
        'voice API', () {
      h.reportedType = _lfm3;
      h.model = h.ttsModel;
      h.reportedCapabilities = _voiceCapability;
      h.voices = null;

      final capabilities = h.capabilities();

      expect(capabilities.supportsVoice, isTrue);
      expect(capabilities.voices, isEmpty);
    });

    test('refuses LFM3-Audio on a model without a tts chat template', () {
      h.reportedType = _lfm3;

      final capabilities = h.capabilities();

      expect(capabilities.isSupported, isFalse);
      expect(capabilities.reason, contains('no `tts` chat template'));
    });

    test('names the generators a runtime cannot drive with the release '
        'that adds them', () {
      h.runtimeTypes = 0xe;
      h.reportedType = 0;
      h.infoStatus =
          llama_dart_tts_status.LLAMA_DART_TTS_STATUS_UNSUPPORTED.value;

      final capabilities = h.capabilities();

      expect(capabilities.isSupported, isFalse);
      expect(h.acceptedMasks.toSet(), {0xe});
      expect(
        capabilities.reason,
        contains(
          'cannot drive Chatterbox (llamadart-native v0.9.0), '
          'Pocket TTS (llamadart-native v0.9.0)',
        ),
      );
    });

    test('refuses Chatterbox Multilingual on a one-sequence context', () {
      h.reportedType = _chatterbox;
      h.reportedCapabilities = _languageCapability | _voiceCapability;
      h.voices = ['default'];

      final capabilities = h.capabilities();

      expect(capabilities.isSupported, isFalse);
      expect(
        capabilities.reason,
        allOf(
          contains('maxParallelSequences of at least 2'),
          contains('this context has 1'),
        ),
      );
    });

    test('does not name Multilingual when a stricter wrapper refuses Turbo '
        'on one sequence', () {
      h.reportedType = _chatterbox;
      h.reportedCapabilities = _voiceCapability;
      h.nativeRefusesSingleSequenceChatterbox = true;

      final capabilities = h.capabilities();

      expect(capabilities.isSupported, isFalse);
      expect(
        capabilities.reason,
        allOf(
          contains('refused Chatterbox speech output'),
          contains('this context has 1'),
          isNot(contains('Multilingual decodes')),
        ),
      );
      expect(h.projectorInfoCalls, 0);
    });

    test('accepts Chatterbox Multilingual with its guidance sequence', () {
      h.reportedType = _chatterbox;
      h.reportedCapabilities = _languageCapability | _voiceCapability;
      h.voices = ['default'];
      h.sequences = 2;

      final capabilities = h.capabilities();

      expect(capabilities.isSupported, isTrue, reason: capabilities.reason);
      expect(capabilities.model, BackendTextToSpeechModel.chatterbox);
      expect(capabilities.supportsLanguage, isTrue);
      expect(capabilities.voices, ['default']);
    });

    test('accepts Chatterbox Turbo and Pocket TTS on one sequence', () {
      h.reportedType = _chatterbox;
      h.reportedCapabilities = _voiceCapability;
      expect(h.capabilities().isSupported, isTrue);

      h.reportedType = _pocketTts;
      final pocket = h.capabilities();
      expect(pocket.isSupported, isTrue);
      expect(pocket.model, BackendTextToSpeechModel.pocketTts);
    });

    test(
      'reports the Gradium Phonon projector through the Pocket TTS adapter',
      () {
        h.runtimeTypes = 0xfe;
        h.reportedType = _pocketTts;
        h.reportedCapabilities = _voiceCapability | _streamingCapability;
        h.voices = ['default'];

        final capabilities = h.capabilities();

        expect(capabilities.isSupported, isTrue, reason: capabilities.reason);
        expect(
          const PocketTtsAdapter().supportsModel(capabilities.model),
          isTrue,
        );
        expect(capabilities.sampleRateHz, 24000);
        expect(capabilities.channelCount, 1);
        expect(capabilities.supportsVoice, isTrue);
        expect(capabilities.voices, ['default']);
        expect(capabilities.supportsSpeakerReference, isFalse);
        expect(capabilities.supportsLanguage, isFalse);
        expect(capabilities.supportsIncrementalAudio, isTrue);
      },
    );

    test('accepts Kokoro with its language and voices', () {
      h.runtimeTypes = 0xfe;
      h.reportedType = _kokoro;
      h.reportedCapabilities = _languageCapability | _voiceCapability;
      h.voices = ['af_heart', 'bf_emma'];

      final capabilities = h.capabilities();

      expect(capabilities.isSupported, isTrue, reason: capabilities.reason);
      expect(capabilities.model, BackendTextToSpeechModel.kokoro);
      expect(capabilities.supportsLanguage, isTrue);
      expect(capabilities.supportsVoice, isTrue);
      expect(capabilities.voices, ['af_heart', 'bf_emma']);
      expect(h.acceptedMasks.toSet(), {0xfe});
      expect(capabilities.supportsIncrementalAudio, isFalse);
      expect(
        capabilities.incrementalAudioUnsupportedReason,
        contains('Kokoro decodes its audio only when synthesis ends'),
      );
    });

    test('accepts VoxCPM2 with a speaker encoder and no voices', () {
      h.runtimeTypes = 0xfe;
      h.reportedType = _voxCpm2;
      h.reportedCapabilities = _speakerReferenceCapability;
      h.voices = [];

      final capabilities = h.capabilities();

      expect(capabilities.isSupported, isTrue, reason: capabilities.reason);
      expect(capabilities.model, BackendTextToSpeechModel.voxCpm2);
      expect(capabilities.supportsSpeakerReference, isTrue);
      expect(capabilities.supportsVoice, isFalse);
      expect(capabilities.supportsLanguage, isFalse);
      expect(capabilities.supportsIncrementalAudio, isFalse);
      expect(
        capabilities.incrementalAudioUnsupportedReason,
        allOf(contains('VoxCPM2 streaming is disabled'), contains('#300')),
      );
      expect(h.acceptedMasks.toSet(), {0xfe});
    });

    test('maps the two newest model types apart', () {
      h.runtimeTypes = 0xfe;
      h.reportedType = _kokoro;
      expect(h.capabilities().model, BackendTextToSpeechModel.kokoro);
      h.reportedType = _voxCpm2;
      expect(h.capabilities().model, BackendTextToSpeechModel.voxCpm2);
    });

    test('accepts Kokoro when the runtime reports a higher unknown bit', () {
      h.runtimeTypes = 0x1fe;
      h.reportedType = _kokoro;

      expect(h.capabilities().isSupported, isTrue);
      expect(h.acceptedMasks.toSet(), {0xfe});
    });

    test('refuses Kokoro on a runtime without its model type', () {
      h.runtimeTypes = 0x3e;
      h.reportedType = 0;
      h.infoStatus =
          llama_dart_tts_status.LLAMA_DART_TTS_STATUS_UNSUPPORTED.value;

      final capabilities = h.capabilities();

      expect(capabilities.isSupported, isFalse);
      expect(
        capabilities.reason,
        contains(
          'Kokoro (llamadart-native v1.1.1-2), '
          'VoxCPM2 (llamadart-native v1.1.1-2)',
        ),
      );
      expect(
        h.service.textToSpeechModelUnsupportedReason(
          BackendTextToSpeechModel.kokoro,
        ),
        allOf(
          contains('cannot drive Kokoro speech output'),
          contains('llamadart-native v1.1.1-2'),
        ),
      );
      expect(
        h.service.textToSpeechModelUnsupportedReason(
          BackendTextToSpeechModel.voxCpm2,
        ),
        allOf(
          contains('cannot drive VoxCPM2 speech output'),
          contains('llamadart-native v1.1.1-2'),
        ),
      );
    });

    test('tells which models it drives without a loaded model', () {
      h.runtimeTypes = 0x6;
      h.capabilities();

      String? reason(BackendTextToSpeechModel model) =>
          h.service.textToSpeechModelUnsupportedReason(model);
      expect(reason(BackendTextToSpeechModel.qwen3Tts), isNull);
      expect(reason(BackendTextToSpeechModel.lfm3Audio), isNull);
      expect(
        reason(BackendTextToSpeechModel.soprano),
        allOf(
          contains('cannot drive Soprano speech output'),
          contains('llamadart-native v0.8.0'),
        ),
      );
      expect(
        reason(BackendTextToSpeechModel.chatterbox),
        allOf(
          contains('cannot drive Chatterbox speech output'),
          contains('llamadart-native v0.9.0'),
        ),
      );
      expect(
        reason(BackendTextToSpeechModel.pocketTts),
        contains('llamadart-native v0.9.0'),
      );
    });

    test('passes the mask to init and the voice to start', () async {
      h.reportedType = _lfm3;
      h.model = h.ttsModel;

      await h.synthesize(voice: 'male');

      expect(h.initMasks, [0x3e]);
      expect(h.startedVoices, ['male']);
      expect(h.legacyInitCalls, 0);
      expect(h.legacyStartCalls, 0);
    });

    test('starts without a voice through the plain start', () async {
      await h.synthesize();

      expect(h.initMasks, [0x3e]);
      expect(h.legacyStartCalls, 1);
      expect(h.startedVoices, isEmpty);
    });
  });

  group('the context-aware capability probe', () {
    test('probes the loaded context with the accepted mask', () {
      h.runtimeTypes = 0x3e;
      h.reportedType = _soprano;

      final capabilities = h.capabilities();

      expect(capabilities.isSupported, isTrue, reason: capabilities.reason);
      expect(h.contextProbes, hasLength(1));
      expect(h.contextProbes.single.mask, 0x3e);
      expect(h.contextProbes.single.llama, isNot(0));
      expect(h.projectorInfoCalls, 0);
      expect(h.legacyInfoCalls, 0);
    });

    test('accepts LFM3-Audio with its tts template', () {
      h.reportedType = _lfm3;
      h.model = h.ttsModel;

      final capabilities = h.capabilities();

      expect(capabilities.isSupported, isTrue, reason: capabilities.reason);
      expect(capabilities.model, BackendTextToSpeechModel.lfm3Audio);
      expect(h.projectorInfoCalls, 0);
    });

    test('explains a missing tts template the native probe refused', () {
      h.reportedType = _lfm3;

      final capabilities = h.capabilities();

      expect(capabilities.isSupported, isFalse);
      expect(capabilities.reason, contains('no `tts` chat template'));
      expect(h.contextProbes, hasLength(1));
      expect(h.projectorInfoCalls, 0);
    });

    for (final sequences in [1, 2]) {
      test('agrees with Chatterbox Multilingual on $sequences sequence(s)', () {
        h.reportedType = _chatterbox;
        h.reportedCapabilities = _languageCapability;
        h.sequences = sequences;

        final capabilities = h.capabilities();

        expect(h.contextProbes, hasLength(1));
        expect(h.projectorInfoCalls, 0);
        expect(capabilities.isSupported, sequences == 2);
        if (sequences == 1) {
          expect(
            capabilities.reason,
            allOf(
              contains('maxParallelSequences of at least 2'),
              contains('this context has 1'),
            ),
          );
        }
      });
    }

    test('reports a refusal the Dart checks cannot attribute', () {
      h.reportedType = _soprano;
      h.nativeRefusesAnyContext = true;

      final capabilities = h.capabilities();

      expect(capabilities.isSupported, isFalse);
      expect(
        capabilities.reason,
        contains('refused Soprano speech output for this context'),
      );
      expect(h.projectorInfoCalls, 0);
    });

    test('refuses a context an earlier exception left free-only without '
        'probing it', () {
      h.reportedType = _soprano;
      h.barrier.catchException('decode boom');
      expect(
        () => h.failures.throwIfCaught(
          'llama_decode',
          LlamaInferenceException.new,
          freeOnly: [h.contextPointer()],
        ),
        throwsA(isA<LlamaInferenceException>()),
      );
      h.barrier.clear();

      expect(h.capabilities, throwsA(isA<LlamaStateException>()));
      expect(h.contextProbes, isEmpty);
      expect(h.projectorInfoCalls, 0);
    });

    for (final windowsRule in [false, true]) {
      test('a probe that catches an exception leaves its objects free-only '
          '(Windows rule: $windowsRule)', () {
        h.dispose();
        h = _Harness(windowsRule: windowsRule);
        h.reportedType = _soprano;
        h.contextProbeThrows = true;

        expect(
          h.capabilities,
          throwsA(
            isA<LlamaTextToSpeechException>().having(
              (e) => e.details,
              'details',
              'probe boom',
            ),
          ),
        );
        h.barrier.clear();
        h.contextProbeThrows = false;

        expect(h.capabilities, throwsA(isA<LlamaStateException>()));
        expect(h.contextProbes, hasLength(1));
        expect(h.projectorInfoCalls, 0);
        final unusable = throwsA(isA<LlamaStateException>());
        expect(
          () => h.failures.ensureUsable(h.contextPointer(), 'context'),
          unusable,
        );
        expect(
          () => h.failures.ensureUsable(h.projectorPointer, 'projector'),
          unusable,
        );
        if (windowsRule) {
          expect(
            () => h.failures.ensureUsable(h.modelPointer(), 'model'),
            unusable,
          );
        } else {
          h.failures.ensureUsable(h.modelPointer(), 'model');
        }
      });
    }

    test('a failure without a caught exception leaves the context usable', () {
      h.reportedType = _soprano;
      h.infoStatus =
          llama_dart_tts_status.LLAMA_DART_TTS_STATUS_UPSTREAM_ERROR.value;

      expect(h.capabilities, throwsA(isA<LlamaTextToSpeechException>()));

      h.infoStatus = 0;
      final capabilities = h.capabilities();
      expect(capabilities.isSupported, isTrue, reason: capabilities.reason);
      expect(h.contextProbes, hasLength(2));
    });

    test('keeps the projector message for an unsupported projector', () {
      h.reportedType = 0;
      h.infoStatus =
          llama_dart_tts_status.LLAMA_DART_TTS_STATUS_UNSUPPORTED.value;

      final capabilities = h.capabilities();

      expect(capabilities.isSupported, isFalse);
      expect(
        capabilities.reason,
        contains('does not expose supported audio generation'),
      );
    });

    group('on a wrapper without the export', () {
      setUp(() => h.withoutContextProbe = true);

      test('probes the projector only', () {
        h.reportedType = _soprano;

        final capabilities = h.capabilities();

        expect(capabilities.isSupported, isTrue, reason: capabilities.reason);
        expect(h.contextProbes, isEmpty);
        expect(h.projectorInfoCalls, 1);
        expect(h.legacyInfoCalls, 0);
      });

      test('still checks the tts template itself', () {
        h.reportedType = _lfm3;

        final capabilities = h.capabilities();

        expect(capabilities.isSupported, isFalse);
        expect(capabilities.reason, contains('no `tts` chat template'));
        expect(h.projectorInfoCalls, 1);
      });

      test('still checks the Chatterbox Multilingual sequences itself', () {
        h.reportedType = _chatterbox;
        h.reportedCapabilities = _languageCapability;

        final capabilities = h.capabilities();

        expect(capabilities.isSupported, isFalse);
        expect(capabilities.reason, contains('this context has 1'));
      });
    });
  });

  group('a runtime without the model-type opt-in', () {
    setUp(() => h.withoutOptIn = true);

    test('drives Qwen3-TTS through the legacy calls', () async {
      final capabilities = h.capabilities();
      expect(capabilities.isSupported, isTrue);
      expect(capabilities.model, BackendTextToSpeechModel.qwen3Tts);
      expect(capabilities.supportsVoice, isFalse);
      expect(h.legacyInfoCalls, 1);

      await h.synthesize();
      expect(h.legacyInitCalls, 1);
      expect(h.initMasks, isEmpty);
    });

    test('refuses other projectors naming the required runtime', () {
      h.reportedType = 0;
      h.infoStatus =
          llama_dart_tts_status.LLAMA_DART_TTS_STATUS_UNSUPPORTED.value;

      final capabilities = h.capabilities();

      expect(capabilities.isSupported, isFalse);
      expect(
        capabilities.reason,
        allOf(
          contains('Qwen3-TTS only'),
          contains('llama_dart_tts_init_ext'),
          contains('llamadart-native v0.8.0'),
          contains('Chatterbox and Pocket TTS: v0.9.0'),
        ),
      );
    });

    test('refuses other models without a loaded model', () {
      h.capabilities();

      expect(
        h.service.textToSpeechModelUnsupportedReason(
          BackendTextToSpeechModel.qwen3Tts,
        ),
        isNull,
      );
      expect(
        h.service.textToSpeechModelUnsupportedReason(
          BackendTextToSpeechModel.lfm3Audio,
        ),
        allOf(
          contains('LFM3-Audio speech output needs'),
          contains('llama_dart_tts_init_ext'),
          contains('llamadart-native v0.8.0'),
        ),
      );
    });

    test('refuses a voice before creating a task', () async {
      await expectLater(
        h.synthesize(voice: 'male'),
        throwsA(
          isA<LlamaUnsupportedException>().having(
            (error) => error.message,
            'message',
            contains('llama_dart_tts_start_with_voice'),
          ),
        ),
      );
      expect(h.legacyInitCalls, 0);
    });
  });

  group('streamed PCM', () {
    test(
      'starts through the streaming export and reports PCM increments',
      () async {
        h.reportedCapabilities = _streamingCapability | _voiceCapability;
        h.sampleTotals = [0, 2, 2, 5];
        expect(h.capabilities().supportsIncrementalAudio, isTrue);

        final progress = <BackendTextToSpeechProgress>[];
        final result = await h.synthesize(
          voice: 'male',
          streamAudio: true,
          onProgress: progress.add,
        );

        expect(h.streamingStarts, ['male']);
        expect(h.legacyStartCalls, 0);
        expect(h.startedVoices, isEmpty);
        expect(progress.map((p) => p.audio).whereType<Float32List>().toList(), [
          Float32List.fromList([0, 0.1]),
          Float32List.fromList([0.2, 0.3, 0.4]),
        ]);
        final chunks = progress.where((p) => p.audio != null);
        expect(chunks.map((p) => p.sampleRateHz), [24000, 24000]);
        expect(chunks.map((p) => p.channelCount), [1, 1]);
        expect(result.samples, Float32List.fromList([0, 0.1, 0.2, 0.3, 0.4]));
        expect(h.reads, [(2, 0), (4, 2), (4, 0)]);
      },
    );

    test('starts without a voice through the streaming export', () async {
      h.reportedCapabilities = _streamingCapability;
      h.sampleTotals = [1];

      await h.synthesize(streamAudio: true);

      expect(h.streamingStarts, [null]);
    });

    test(
      'reports a runtime without the export and refuses before init',
      () async {
        h.reportedCapabilities = _streamingCapability;
        h.withoutStreamingExport = true;

        final capabilities = h.capabilities();
        expect(capabilities.supportsIncrementalAudio, isFalse);
        expect(
          capabilities.incrementalAudioUnsupportedReason,
          allOf(
            contains('llama_dart_tts_start_streaming'),
            contains('v1.0.0-1'),
          ),
        );
        await expectLater(
          h.synthesize(streamAudio: true),
          throwsA(
            isA<LlamaUnsupportedException>().having(
              (error) => error.message,
              'message',
              contains('llama_dart_tts_start_streaming'),
            ),
          ),
        );
        expect(h.initMasks, isEmpty);
        expect(h.legacyInitCalls, 0);
      },
    );

    test('names a model whose runtime lacks the capability bit', () {
      h.reportedType = _soprano;
      h.reportedCapabilities = 0;

      final capabilities = h.capabilities();

      expect(capabilities.isSupported, isTrue);
      expect(capabilities.supportsIncrementalAudio, isFalse);
      expect(
        capabilities.incrementalAudioUnsupportedReason,
        contains('Soprano'),
      );
    });

    test(
      'a request without streamAudio reads PCM only after completion',
      () async {
        h.reportedCapabilities = _streamingCapability;
        h.sampleTotals = [0, 2, 5];

        final result = await h.synthesize();

        expect(h.streamingStarts, isEmpty);
        expect(h.legacyStartCalls, 1);
        expect(h.reads, [(3, 0)]);
        expect(result.samples, hasLength(5));
      },
    );
  });
}

extension on BackendTextToSpeechCapabilities {
  String? get reason => unsupportedReason;
}

class _Harness {
  final directory = Directory.systemTemp.createTempSync('tts_model_types_');
  final FakeNativeBarrier barrier;
  final LlamaCppService service;
  final flag = calloc<Int8>();
  late final int plainModel;
  late final int ttsModel;
  late int model;
  final Map<int, int> contexts = {};
  late final InstanceMirror mirror;
  late final LibraryMirror library;
  late final Map projectors;
  late final Map modelProjectors;

  bool withoutOptIn = false;
  bool withoutStreamingExport = false;
  bool withoutContextProbe = false;
  bool nativeRefusesAnyContext = false;
  bool nativeRefusesSingleSequenceChatterbox = false;
  bool contextProbeThrows = false;
  List<int>? sampleTotals;
  int stepIndex = 0;
  final streamingStarts = <String?>[];
  final reads = <(int, int)>[];
  int runtimeTypes = 0x3f;
  int sequences = 1;
  int reportedType = _qwen3;
  int reportedCapabilities = 0;
  int infoStatus = 0;
  List<String>? voices = const [];
  int legacyInfoCalls = 0;
  int projectorInfoCalls = 0;
  final contextProbes = <({int llama, int mask})>[];
  int legacyInitCalls = 0;
  int legacyStartCalls = 0;
  final acceptedMasks = <int>[];
  final initMasks = <int>[];
  final startedVoices = <String>[];

  Symbol symbol(String name) => MirrorSystem.getSymbol(name, library);

  _Harness({bool windowsRule = false})
    : this._(
        FakeNativeBarrier(
          real: NativeBarrierApi.tryResolve(isWindows: Platform.isWindows),
        ),
        windowsRule,
      );

  _Harness._(this.barrier, bool windowsRule)
    : service = LlamaCppService(
        objectCalls: LlamaCppObjectCalls.tracked(
          ExitTeardownApi.tryResolve(isWindows: Platform.isWindows)!,
          barrier: barrier.api,
          isWindows: windowsRule,
        ),
      )..initializeBackend() {
    final plainPath = '${directory.path}/model.gguf';
    writeSyntheticLlamaGguf(plainPath);
    plainModel = service.loadModel(plainPath, _params);
    final ttsPath = '${directory.path}/tts-model.gguf';
    writeSyntheticLlamaGguf(
      ttsPath,
      stringMetadata: const {'tokenizer.chat_template.tts': '{{ text }}'},
    );
    ttsModel = service.loadModel(ttsPath, _params);
    model = plainModel;
    library = reflectClass(LlamaCppService).owner as LibraryMirror;
    mirror = reflect(service);
    projectors = mirror.getField(symbol('_mtmdContexts')).reflectee as Map;
    modelProjectors = mirror.getField(symbol('_modelToMtmd')).reflectee as Map;
  }

  int _context() => contexts.putIfAbsent(model, () {
    final context = service.createContext(
      model,
      _params.copyWith(maxParallelSequences: sequences),
    );
    projectors[900 + model] = Pointer<mtmd_context>.fromAddress(1);
    modelProjectors[model] = 900 + model;
    return context;
  });

  void _installApi() {
    mirror.setField(symbol('_ttsApi'), null);
    mirror.setField(symbol('_ttsApiLookupAttempted'), false);
    final original = mirror.invoke(symbol('_resolveTtsApi'), []);
    final fields = <Symbol, dynamic>{
      for (final field
          in original.type.declarations.values.whereType<VariableMirror>())
        if (!field.isStatic)
          field.simpleName: original.getField(field.simpleName).reflectee,
    };
    int fillInfo(Pointer<llama_dart_tts_info> info) {
      info.ref.model_type = reportedType;
      info.ref.capabilities = reportedCapabilities;
      info.ref.sample_rate = 24000;
      info.ref.channels = 1;
      return infoStatus;
    }

    fields[#getInfo] =
        (Pointer<mtmd_context> mtmd, Pointer<llama_dart_tts_info> info) {
          legacyInfoCalls++;
          return fillInfo(info);
        };
    fields[#init] =
        (Pointer<llama_context> c, Pointer<mtmd_context> m, Pointer<Int32> s) {
          legacyInitCalls++;
          return Pointer<llama_dart_tts>.fromAddress(123);
        };
    fields[#start] =
        (Pointer<llama_dart_tts> task, Pointer<llama_dart_tts_request> r) {
          legacyStartCalls++;
          return 0;
        };
    fields[#step] =
        (Pointer<llama_dart_tts> task, Pointer<llama_dart_tts_progress> p) {
          final totals = sampleTotals;
          final completed = totals == null || stepIndex == totals.length - 1;
          stepIndex++;
          p.ref.state = completed
              ? llama_dart_tts_state.LLAMA_DART_TTS_STATE_COMPLETED.value
              : llama_dart_tts_state.LLAMA_DART_TTS_STATE_GENERATING.value;
          p.ref.frames_generated = 2;
          return 0;
        };
    fields[#getOutputInfo] =
        (Pointer<llama_dart_tts> task, Pointer<llama_dart_tts_output_info> i) {
          final totals = sampleTotals;
          i.ref.sample_count = totals == null ? 1 : totals[stepIndex - 1];
          i.ref.sample_rate = 24000;
          i.ref.channels = 1;
          return 0;
        };
    fields[#readPcm] =
        (
          Pointer<llama_dart_tts> task,
          int offset,
          Pointer<Float> pcm,
          int capacity,
          Pointer<Size> count,
        ) {
          if (sampleTotals == null) {
            pcm[0] = 0.25;
            count.value = 1;
          } else {
            reads.add((stepIndex, offset));
            for (var i = 0; i < capacity; i++) {
              pcm[i] = (offset + i) / 10;
            }
            count.value = capacity;
          }
          return 0;
        };
    fields[#reset] = (Pointer<llama_dart_tts> task) => 0;
    fields[#free] = (Pointer<llama_dart_tts> task) {};
    fields[#cancel] = (Pointer<llama_dart_tts> task) {};
    fields[#setCancelFlag] = null;
    if (withoutOptIn) {
      for (final name in [
        #supportedModelTypes,
        #getInfoExt,
        #initExt,
        #startWithVoice,
        #getInfoForContext,
        #getVoiceCount,
        #getVoiceName,
      ]) {
        fields[name] = null;
      }
      fields[#startStreaming] = null;
    } else {
      fields[#startStreaming] = withoutStreamingExport
          ? null
          : (
              Pointer<llama_dart_tts> task,
              Pointer<llama_dart_tts_request> r,
              Pointer<Char> voice,
            ) {
              streamingStarts.add(
                voice == nullptr ? null : voice.cast<Utf8>().toDartString(),
              );
              return 0;
            };
      fields[#supportedModelTypes] = () => runtimeTypes;
      fields[#getInfoExt] =
          (
            Pointer<mtmd_context> mtmd,
            int mask,
            Pointer<llama_dart_tts_info> info,
          ) {
            projectorInfoCalls++;
            acceptedMasks.add(mask);
            return fillInfo(info);
          };
      fields[#getInfoForContext] = withoutContextProbe
          ? null
          : (
              Pointer<llama_context> llama,
              Pointer<mtmd_context> mtmd,
              int mask,
              Pointer<llama_dart_tts_info> info,
            ) {
              contextProbes.add((llama: llama.address, mask: mask));
              acceptedMasks.add(mask);
              if (contextProbeThrows) {
                barrier.catchException('probe boom');
                return llama_dart_tts_status
                    .LLAMA_DART_TTS_STATUS_UPSTREAM_ERROR
                    .value;
              }
              final status = fillInfo(info);
              final unsupported =
                  llama_dart_tts_status.LLAMA_DART_TTS_STATUS_UNSUPPORTED.value;
              final multilingual =
                  reportedCapabilities & _languageCapability != 0;
              final refused =
                  nativeRefusesAnyContext ||
                  (reportedType == _lfm3 && model != ttsModel) ||
                  (reportedType == _chatterbox &&
                      (multilingual || nativeRefusesSingleSequenceChatterbox) &&
                      sequences < 2);
              if (status != 0 || !refused) return status;
              // The native probe keeps the type of a refused context and
              // zeroes the rest.
              info.ref.capabilities = 0;
              info.ref.sample_rate = 0;
              info.ref.channels = 0;
              return unsupported;
            };
      fields[#initExt] =
          (
            Pointer<llama_context> c,
            Pointer<mtmd_context> m,
            int mask,
            Pointer<Int32> s,
          ) {
            initMasks.add(mask);
            return Pointer<llama_dart_tts>.fromAddress(123);
          };
      fields[#startWithVoice] =
          (
            Pointer<llama_dart_tts> task,
            Pointer<llama_dart_tts_request> r,
            Pointer<Char> voice,
          ) {
            startedVoices.add(voice.cast<Utf8>().toDartString());
            return 0;
          };
      final listed = voices;
      fields[#getVoiceCount] = listed == null
          ? null
          : (Pointer<mtmd_context> m, int mask, Pointer<Int32> count) {
              acceptedMasks.add(mask);
              count.value = listed.length;
              return 0;
            };
      fields[#getVoiceName] = listed == null
          ? null
          : (
              Pointer<mtmd_context> m,
              int mask,
              int index,
              Pointer<Char> name,
              int capacity,
              Pointer<Size> length,
            ) {
              final bytes = listed[index].codeUnits;
              length.value = bytes.length;
              if (name == nullptr) return 0;
              if (capacity <= bytes.length) {
                return llama_dart_tts_status
                    .LLAMA_DART_TTS_STATUS_INVALID_ARGUMENT
                    .value;
              }
              final out = name.cast<Uint8>();
              for (var i = 0; i < bytes.length; i++) {
                out[i] = bytes[i];
              }
              out[bytes.length] = 0;
              return 0;
            };
    }
    mirror.setField(
      symbol('_ttsApi'),
      original.type.newInstance(Symbol.empty, [], fields).reflectee,
    );
  }

  NativeCallFailures get failures =>
      (mirror.getField(symbol('_calls')).reflectee as LlamaCppObjectCalls)
          .failures;

  Pointer<llama_context> contextPointer() {
    final wrappers = mirror.getField(symbol('_contexts')).reflectee as Map;
    return (wrappers[_context()] as dynamic).pointer as Pointer<llama_context>;
  }

  Pointer<llama_model> modelPointer() {
    final wrappers = mirror.getField(symbol('_models')).reflectee as Map;
    return (wrappers[model] as dynamic).pointer as Pointer<llama_model>;
  }

  Pointer<mtmd_context> get projectorPointer =>
      projectors[900 + model] as Pointer<mtmd_context>;

  BackendTextToSpeechCapabilities capabilities() {
    final context = _context();
    _installApi();
    return service.textToSpeechCapabilities(context, 900 + model);
  }

  Future<BackendTextToSpeechResult> synthesize({
    String? voice,
    bool streamAudio = false,
    void Function(BackendTextToSpeechProgress progress)? onProgress,
  }) {
    final context = _context();
    _installApi();
    return service.synthesizeTextToSpeech(
      context,
      900 + model,
      BackendTextToSpeechRequest(
        text: 'hello',
        voice: voice,
        streamAudio: streamAudio,
      ),
      flag.address,
      onProgress: onProgress,
    );
  }

  void dispose() {
    for (final model in contexts.keys) {
      projectors.remove(900 + model);
      modelProjectors.remove(model);
    }
    service.dispose();
    barrier.dispose();
    calloc.free(flag);
    directory.deleteSync(recursive: true);
  }
}
