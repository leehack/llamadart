@TestOn('vm')
library;

import 'dart:ffi';
import 'dart:io';
import 'dart:mirrors';

import 'package:ffi/ffi.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/backend.dart';
import 'package:llamadart/src/backends/llama_cpp/bindings.dart';
import 'package:llamadart/src/backends/llama_cpp/exit_teardown_api.dart';
import 'package:llamadart/src/backends/llama_cpp/llama_cpp_service.dart';
import 'package:llamadart/src/backends/llama_cpp/native_barrier_api.dart';
import 'package:test/test.dart';

import '../../../support/fake_native_barrier.dart';
import '../../../support/synthetic_embedding_gguf.dart';

const _ok = llama_dart_tts_status.LLAMA_DART_TTS_STATUS_OK;
const _invalidState = llama_dart_tts_status.LLAMA_DART_TTS_STATUS_INVALID_STATE;
const _cancelled = llama_dart_tts_status.LLAMA_DART_TTS_STATUS_CANCELLED;
const _upstreamError =
    llama_dart_tts_status.LLAMA_DART_TTS_STATUS_UPSTREAM_ERROR;
const _processing = llama_dart_tts_state.LLAMA_DART_TTS_STATE_PROCESSING_PROMPT;
const _generating = llama_dart_tts_state.LLAMA_DART_TTS_STATE_GENERATING;
const _completed = llama_dart_tts_state.LLAMA_DART_TTS_STATE_COMPLETED;

LibraryMirror get _library =>
    reflectClass(LlamaCppService).owner as LibraryMirror;

Symbol _private(String name) => MirrorSystem.getSymbol(name, _library);

final _cancelError = isA<LlamaTextToSpeechException>().having(
  (error) => error.message,
  'message',
  'Text-to-speech synthesis was cancelled.',
);

class _Synthesis {
  final calls = <String>[];
  final flag = calloc<Int8>();
  final _request = calloc<llama_dart_tts_request>();
  final _error = 'fake prompt failure'.toNativeUtf8();
  late final FakeNativeBarrier barrier = FakeNativeBarrier(
    real: NativeBarrierApi.tryResolve(isWindows: Platform.isWindows),
    hasGpuDeviceLost: true,
  );
  late final LlamaCppObjectCalls objectCalls;
  late final LlamaCppService _service;
  late final int _context;
  late final int _model;
  late final Map<int, Pointer<mtmd_context>> _projectors;
  late final Map<int, int> _modelProjectors;
  static const _projector = 1;
  var _started = false;
  var _steps = 0;
  bool hasSetCancelFlag = true;
  bool hasAbortCallback = true;
  bool cancelOnAttach = false;
  bool clearThrows = false;
  void Function()? onPrompt;
  void Function()? onGenerate;
  llama_dart_tts_status idleAttachStatus = _ok;
  llama_dart_tts_status activeAttachStatus = _ok;
  llama_dart_tts_status startStatus = _ok;
  llama_dart_tts_status promptStatus = _ok;
  llama_dart_tts_status generationStatus = _ok;

  late final NativeCallable<Bool Function(Pointer<Void>)> _abort =
      NativeCallable<Bool Function(Pointer<Void>)>.isolateLocal(
        (Pointer<Void> data) => data.cast<Int8>().value != 0,
        exceptionalReturn: false,
      );

  _Synthesis(String modelPath) {
    final exit = ExitTeardownApi.tryResolve(isWindows: Platform.isWindows)!;
    objectCalls = LlamaCppObjectCalls.tracked(
      exit,
      barrier: barrier.api,
      setAbortCallback: setAbortCallback,
    );
    _service = LlamaCppService(objectCalls: objectCalls);
    const params = ModelParams(
      contextSize: 64,
      gpuLayers: 0,
      preferredBackend: GpuBackend.cpu,
      numberOfThreads: 2,
      numberOfThreadsBatch: 2,
    );
    _model = _service.loadModel(modelPath, params);
    _context = _service.createContext(_model, params);
    final service = reflect(_service);
    _projectors =
        service.getField(_private('_mtmdContexts')).reflectee
            as Map<int, Pointer<mtmd_context>>;
    _modelProjectors =
        service.getField(_private('_modelToMtmd')).reflectee as Map<int, int>;
    _projectors[_projector] = Pointer<mtmd_context>.fromAddress(_projector);
    _modelProjectors[_model] = _projector;
  }

  Pointer<llama_context> get contextPointer {
    final contexts =
        reflect(_service).getField(_private('_contexts')).reflectee as Map;
    return reflect(contexts[_context]).getField(#pointer).reflectee
        as Pointer<llama_context>;
  }

  void setAbortCallback(
    Pointer<llama_context> context,
    ggml_abort_callback callback,
    Pointer<Void> data,
  ) {
    expect(context, contextPointer);
    if (callback == nullptr) {
      expect(data, nullptr);
      calls.add('clear abort');
      if (clearThrows) throw StateError('fake clear failure');
    } else {
      expect(callback, _abort.nativeFunction);
      expect(data, flag.cast<Void>());
      calls.add('install abort');
    }
  }

  Future<BackendTextToSpeechResult> run() {
    final apiClass = _library.declarations[_private('_TtsApi')]! as ClassMirror;
    final arguments = <Symbol, Object?>{
      #apiVersion: () => 1,
      #requestDefault: () => _request.ref,
      #getInfo: (Pointer<mtmd_context> _, Pointer<llama_dart_tts_info> _) =>
          _ok.value,
      #init:
          (
            Pointer<llama_context> _,
            Pointer<mtmd_context> _,
            Pointer<Int32> _,
          ) {
            calls.add('init');
            return calloc<Uint8>().cast<llama_dart_tts>();
          },
      #free: (Pointer<llama_dart_tts> task) {
        calls.add('free');
        calloc.free(task);
      },
      #freeAddress: calloc.nativeFree.cast<NativeFinalizerFunction>(),
      #start: (Pointer<llama_dart_tts> _, Pointer<llama_dart_tts_request> _) {
        calls.add('start');
        _started = true;
        return startStatus.value;
      },
      #step:
          (
            Pointer<llama_dart_tts> _,
            Pointer<llama_dart_tts_progress> progress,
          ) {
            _steps++;
            if (_steps <= 2) {
              calls.add('prompt $_steps');
              onPrompt?.call();
              progress.ref.state =
                  (_steps == 1 ? _processing : _generating).value;
              return promptStatus.value;
            }
            calls.add('generate');
            onGenerate?.call();
            progress.ref.state = _completed.value;
            progress.ref.frames_generated = 1;
            return generationStatus.value;
          },
      #cancel: (Pointer<llama_dart_tts> _) {},
      #reset: (Pointer<llama_dart_tts> _) {
        calls.add('reset');
        return _ok.value;
      },
      #getOutputInfo:
          (
            Pointer<llama_dart_tts> _,
            Pointer<llama_dart_tts_output_info> info,
          ) {
            info.ref
              ..sample_count = 1
              ..sample_rate = 24000
              ..channels = 1;
            return _ok.value;
          },
      #readPcm:
          (
            Pointer<llama_dart_tts> _,
            int _,
            Pointer<Float> pcm,
            int _,
            Pointer<Size> count,
          ) {
            pcm.value = 0.5;
            count.value = 1;
            return _ok.value;
          },
      #lastError: (Pointer<llama_dart_tts> _) => _error.cast<Char>(),
      #setCancelFlag: hasSetCancelFlag
          ? (Pointer<llama_dart_tts> _, Pointer<Int8> flag) {
              expect(flag, this.flag);
              calls.add(_started ? 'attach active' : 'attach idle');
              if (cancelOnAttach) flag.value = 1;
              return (_started ? activeAttachStatus : idleAttachStatus).value;
            }
          : null,
      #abortCallback: hasAbortCallback
          ? _abort.nativeFunction
          : nullptr.cast<NativeFunction<ggml_abort_callbackFunction>>(),
      #evalCallback: nullptr
          .cast<NativeFunction<ggml_backend_sched_eval_callbackFunction>>(),
      #supportedModelTypes: null,
      #getInfoExt: null,
      #initExt: null,
      #startWithVoice: null,
      #getInfoForContext: null,
      #startStreaming: null,
      #getVoiceCount: null,
      #getVoiceName: null,
    };
    final api = apiClass.newInstance(const Symbol(''), [], arguments).reflectee;
    reflect(_service).setField(_private('_ttsApi'), api);
    return _service.synthesizeTextToSpeech(
      _context,
      _projector,
      const BackendTextToSpeechRequest(text: 'Test cancellation.'),
      flag.address,
    );
  }

  void close() {
    _projectors.remove(_projector);
    _modelProjectors.remove(_model);
    _service.dispose();
    barrier.dispose();
    _abort.close();
    calloc.free(flag);
    calloc.free(_request);
    malloc.free(_error);
  }
}

void main() {
  late _Synthesis synthesis;
  late String modelPath;

  setUpAll(() {
    final temp = Directory.systemTemp.createTempSync('tts-cancellation-');
    addTearDown(() => temp.deleteSync(recursive: true));
    modelPath = writeSyntheticLlamaGguf('${temp.path}/model.gguf').path;
  });

  setUp(() {
    synthesis = _Synthesis(modelPath);
    addTearDown(synthesis.close);
  });

  test(
    'attaches in IDLE and only installs the abort callback for prompt steps',
    () async {
      expect((await synthesis.run()).samples, [0.5]);
      expect(synthesis.calls, [
        'init',
        'attach idle',
        'start',
        'install abort',
        'prompt 1',
        'prompt 2',
        'clear abort',
        'generate',
        'reset',
        'free',
      ]);
    },
  );

  test('retries flag attachment after start on INVALID_STATE', () async {
    synthesis.idleAttachStatus = _invalidState;
    await synthesis.run();
    expect(synthesis.calls.take(5), [
      'init',
      'attach idle',
      'start',
      'attach active',
      'install abort',
    ]);
  });

  for (final afterStart in [false, true]) {
    test('reports flag attachment failure afterStart=$afterStart', () async {
      synthesis.idleAttachStatus = afterStart ? _invalidState : _upstreamError;
      synthesis.activeAttachStatus = _upstreamError;
      await expectLater(
        synthesis.run(),
        throwsA(
          isA<LlamaTextToSpeechException>().having(
            (error) => error.message,
            'message',
            'Text-to-speech cancel flag attachment failed.',
          ),
        ),
      );
      expect(synthesis.calls, [
        'init',
        'attach idle',
        if (afterStart) ...['start', 'attach active'],
        'reset',
        'free',
      ]);
    });
  }

  test('synthesizes without the optional set cancel flag export', () async {
    synthesis.hasSetCancelFlag = false;
    expect((await synthesis.run()).samples, [0.5]);
    expect(synthesis.calls, [
      'init',
      'start',
      'install abort',
      'prompt 1',
      'prompt 2',
      'clear abort',
      'generate',
      'reset',
      'free',
    ]);
  });

  test('reports CANCELLED from startup as normal cancellation', () async {
    synthesis.startStatus = _cancelled;
    await expectLater(synthesis.run(), throwsA(_cancelError));
    expect(synthesis.calls, ['init', 'attach idle', 'start', 'reset', 'free']);
  });

  test('checks the cancel byte again before start', () async {
    synthesis.cancelOnAttach = true;
    await expectLater(synthesis.run(), throwsA(_cancelError));
    expect(synthesis.calls, ['init', 'attach idle', 'reset', 'free']);
  });

  test(
    'keeps synthesis available without the optional abort callback',
    () async {
      synthesis.hasAbortCallback = false;
      expect((await synthesis.run()).samples, [0.5]);
      expect(synthesis.calls, [
        'init',
        'attach idle',
        'start',
        'prompt 1',
        'prompt 2',
        'generate',
        'reset',
        'free',
      ]);
    },
  );

  for (final status in [_cancelled, _upstreamError]) {
    test('treats $status with a raised byte as prompt cancellation', () async {
      final legacy = status == _upstreamError;
      if (legacy) synthesis.idleAttachStatus = _invalidState;
      synthesis.promptStatus = status;
      synthesis.onPrompt = () => synthesis.flag.value = 1;
      await expectLater(synthesis.run(), throwsA(_cancelError));
      expect(synthesis.calls, [
        'init',
        'attach idle',
        'start',
        if (legacy) 'attach active',
        'install abort',
        'prompt 1',
        'clear abort',
        'reset',
        'free',
      ]);
    });
  }

  test(
    'keeps legacy Vulkan prompt cancellation with the loss latch set',
    () async {
      synthesis.objectCalls.failures.trackVulkan(
        Pointer<mtmd_context>.fromAddress(_Synthesis._projector),
      );
      synthesis.idleAttachStatus = _invalidState;
      synthesis.promptStatus = _upstreamError;
      synthesis.onPrompt = () {
        synthesis.flag.value = 1;
        synthesis.barrier.clear();
        synthesis.barrier.gpuDeviceLost = true;
      };

      await expectLater(synthesis.run(), throwsA(_cancelError));
      expect(synthesis.calls, [
        'init',
        'attach idle',
        'start',
        'attach active',
        'install abort',
        'prompt 1',
        'clear abort',
        'reset',
        'free',
      ]);
    },
  );

  test(
    'keeps a prompt failure with a raised byte if no callback was installed',
    () async {
      synthesis.hasAbortCallback = false;
      synthesis.promptStatus = _upstreamError;
      synthesis.onPrompt = () => synthesis.flag.value = 1;
      await expectLater(
        synthesis.run(),
        throwsA(
          isA<LlamaTextToSpeechException>()
              .having(
                (error) => error.message,
                'message',
                'Text-to-speech generation failed.',
              )
              .having(
                (error) => error.details,
                'details',
                'fake prompt failure',
              ),
        ),
      );
      expect(synthesis.calls, [
        'init',
        'attach idle',
        'start',
        'prompt 1',
        'reset',
        'free',
      ]);
    },
  );

  test(
    'surfaces a genuine prompt failure and clears before releasing the task',
    () async {
      synthesis.promptStatus = _upstreamError;
      await expectLater(
        synthesis.run(),
        throwsA(
          isA<LlamaTextToSpeechException>()
              .having(
                (e) => e.message,
                'message',
                'Text-to-speech generation failed.',
              )
              .having((e) => e.details, 'details', 'fake prompt failure'),
        ),
      );
      expect(synthesis.calls.skip(3), [
        'install abort',
        'prompt 1',
        'clear abort',
        'reset',
        'free',
      ]);
    },
  );

  for (final clearThrows in [false, true]) {
    test(
      'clears after a thrown prompt step (clear throws: $clearThrows)',
      () async {
        final error = StateError('fake step failure');
        synthesis.onPrompt = () => throw error;
        synthesis.clearThrows = clearThrows;
        await expectLater(synthesis.run(), throwsA(same(error)));
        expect(synthesis.calls.skip(3), [
          'install abort',
          'prompt 1',
          'clear abort',
          'reset',
          'free',
        ]);
      },
    );
  }

  test(
    'preserves a generation failure after the prompt with a raised byte',
    () async {
      synthesis.generationStatus = _upstreamError;
      synthesis.onGenerate = () => synthesis.flag.value = 1;
      await expectLater(
        synthesis.run(),
        throwsA(
          isA<LlamaTextToSpeechException>().having(
            (e) => e.message,
            'message',
            'Text-to-speech generation failed.',
          ),
        ),
      );
      expect(synthesis.calls.skip(6), [
        'clear abort',
        'generate',
        'reset',
        'free',
      ]);
    },
  );

  for (final startup in [false, true]) {
    test(
      'Vulkan audio status-only loss during ${startup ? 'startup' : 'generation'}',
      () async {
        synthesis.objectCalls.failures.trackVulkan(
          Pointer<mtmd_context>.fromAddress(_Synthesis._projector),
        );
        if (startup) {
          synthesis.startStatus = _upstreamError;
          synthesis.barrier.clear();
          synthesis.barrier.gpuDeviceLost = true;
        } else {
          synthesis.generationStatus = _upstreamError;
          synthesis.onGenerate = () {
            synthesis.barrier.clear();
            synthesis.barrier.gpuDeviceLost = true;
          };
        }
        await expectLater(
          synthesis.run(),
          throwsA(
            isA<LlamaGpuDeviceLostException>().having(
              (error) => error.details,
              'details',
              isNull,
            ),
          ),
        );
      },
    );
  }

  for (final offloadsLayers in [false, true]) {
    test(
      'audio failure after Vulkan loss with offloaded layers $offloadsLayers',
      () async {
        synthesis.objectCalls.failures.trackVulkan(
          synthesis.contextPointer,
          offloadsLayers: offloadsLayers,
        );
        synthesis.generationStatus = _upstreamError;
        synthesis.onGenerate = () {
          synthesis.barrier.clear();
          synthesis.barrier.gpuDeviceLost = true;
        };
        await expectLater(
          synthesis.run(),
          throwsA(
            offloadsLayers
                ? isA<LlamaGpuDeviceLostException>()
                : isA<LlamaTextToSpeechException>(),
          ),
        );
      },
    );
  }

  test(
    'reports a caught C++ exception with a raised byte and skips free-only clear',
    () async {
      synthesis.promptStatus = _upstreamError;
      synthesis.onPrompt = () {
        synthesis.flag.value = 1;
        synthesis.barrier.catchException('caught C++ error');
      };
      await expectLater(
        synthesis.run(),
        throwsA(
          isA<LlamaTextToSpeechException>()
              .having(
                (e) => e.message,
                'message',
                contains('llama_dart_tts_step'),
              )
              .having((e) => e.details, 'details', 'caught C++ error'),
        ),
      );
      expect(synthesis.calls.skip(3), [
        'install abort',
        'prompt 1',
        'reset',
        'free',
      ]);
      expect(
        () => synthesis.objectCalls.setPromptAbortCallback(
          synthesis.contextPointer,
          synthesis._abort.nativeFunction,
          synthesis.flag,
        ),
        throwsA(isA<LlamaStateException>()),
      );
      expect(
        () => synthesis.objectCalls.setPromptAbortCallback(
          synthesis.contextPointer,
          nullptr,
          nullptr,
        ),
        returnsNormally,
      );
      expect(synthesis.calls, isNot(contains('clear abort')));
    },
  );
}
