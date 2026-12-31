@TestOn('vm')
library;

import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:ffi/ffi.dart';
import 'package:llamadart/src/backends/backend.dart';
import 'package:llamadart/src/backends/isolate_shutdown_releases.dart';
import 'package:llamadart/src/backends/llama_cpp/bindings.dart';
import 'package:llamadart/src/backends/llama_cpp/exit_teardown_api.dart';
import 'package:llamadart/src/backends/llama_cpp/llama_cpp_hexagon_resolver.dart';
import 'package:llamadart/src/backends/llama_cpp/llama_cpp_service.dart';
import 'package:llamadart/src/backends/llama_cpp/load_device_selection.dart';
import 'package:llamadart/src/backends/llama_cpp/native_barrier_api.dart';
import 'package:llamadart/src/core/decision/decision_question.dart';
import 'package:llamadart/src/core/exceptions.dart';
import 'package:llamadart/src/core/models/chat/content_part.dart';
import 'package:llamadart/src/core/models/config/compute_device.dart';
import 'package:llamadart/src/core/models/inference/generation_params.dart';
import 'package:llamadart/src/core/models/inference/model_params.dart';
import 'package:test/test.dart';

import '../../../support/fake_mtmd.dart';
import '../../../support/fake_native_barrier.dart';
import '../../../support/recording_allocator.dart';
import '../../../support/recording_exit_teardown.dart';
import '../../../support/safetensors_writer.dart';
import '../../../support/synthetic_decision_head.dart';
import '../../../support/synthetic_embedding_gguf.dart';

const _params = ModelParams(
  numberOfThreads: 2,
  numberOfThreadsBatch: 2,
  gpuLayers: 0,
  contextSize: 64,
);
const _pooled = ModelParams(
  numberOfThreads: 2,
  numberOfThreadsBatch: 2,
  gpuLayers: 0,
  contextSize: 64,
  maxParallelSequences: 2,
);
const _greedy = GenerationParams(maxTokens: 4, temp: 0, topK: 1, seed: 1);
const _meanPooling = 1;

const _load = 'llama_dart_model_load_from_file';
const _create = 'llama_dart_init_from_model';
const _decode = 'llama_dart_decode';
const _encode = 'llama_dart_encode';
const _sample = 'llama_dart_sampler_sample';
const _synchronize = 'llama_dart_synchronize';
const _track = 'llama_dart_exit_track';
const _free = 'llama_dart_exit_free';

final _lfm2Model = Platform.environment['LLAMADART_LFM2_MODEL'];
final _metal =
    Platform.isMacOS && Platform.environment['GGML_METAL_DEVICES'] != '0';

// Runs the real llama.cpp runtime on the CPU. A service on the tracked calls
// has to make every call that exit teardown waits for through its
// ExitTeardownApi, so each test compares the whole recorded sequence: one
// upstream call in its place leaves a gap.
void main() {
  late Directory dir;
  late RecordingAllocator batches;
  late RecordingExitTeardown recorder;
  late LlamaCppService service;
  late int model;
  late int context;
  // The fake libmtmd whose media prompt the recorder's eval functions run.
  FakeMtmd? mtmd;
  int? mediaEvalStatus;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('llamadart_exit_calls_');
    writeSyntheticLlamaGguf('${dir.path}/model.gguf');
    mtmd = null;
    mediaEvalStatus = null;
    batches = RecordingAllocator();
    recorder = RecordingExitTeardown(
      ExitTeardownApi.tryResolve(isWindows: Platform.isWindows)!,
      evalMedia: (context, nPast, nBatch, newNPast) =>
          mediaEvalStatus ?? mtmd!.evalMedia(context, nPast, nBatch, newNPast),
    );
    service = LlamaCppService(
      isMacosX64: false,
      objectCalls: LlamaCppObjectCalls.tracked(recorder.api),
      batchAllocator: batches,
    )..initializeBackend();
    model = service.loadModel('${dir.path}/model.gguf', _params);
    context = service.createContext(model, _params);
  });

  tearDown(() {
    service.dispose();
    final unfreed = recorder.unfreed;
    // An object freed upstream is still tracked: untrack it, or exit teardown
    // frees it again when the test process ends.
    for (final address in unfreed) {
      recorder.real.untrack(Pointer.fromAddress(address));
    }
    dir.deleteSync(recursive: true);
    expect(
      unfreed,
      isEmpty,
      reason: 'everything created through the exit API is freed through it',
    );
  });

  int loadModel(String name, File Function(String path) write) {
    write('${dir.path}/$name.gguf');
    return service.loadModel('${dir.path}/$name.gguf', _params);
  }

  for (final hasExport in [false, true]) {
    test(
      'GPU null returns and CPU recovery with loss export $hasExport',
      () async {
        final barrier = FakeNativeBarrier(
          real: NativeBarrierApi.tryResolve(isWindows: Platform.isWindows),
          hasGpuDeviceLost: hasExport,
        );
        addTearDown(barrier.dispose);
        final fakeGpu = Pointer<ggml_backend_device>.fromAddress(0x1207);
        final callsForRuntime = LlamaCppObjectCalls.tracked(
          recorder.api,
          barrier: barrier.api,
          isWindows: Platform.isWindows,
        );
        final runtime = LlamaCppService(
          isMacosX64: false,
          isAndroid: false,
          objectCalls: callsForRuntime,
          registeredDevices: () => [
            GgmlDeviceEntry(
              name: 'Vulkan0',
              registry: 'Vulkan',
              type: ggml_backend_dev_type.GGML_BACKEND_DEVICE_TYPE_GPU.value,
              device: fakeGpu,
            ),
          ],
        )..initializeBackend();
        addTearDown(runtime.dispose);
        final gpu = _params.copyWith(gpuLayers: 1);
        final modelPath = '${dir.path}/model.gguf';
        final projectorPath = '${dir.path}/mmproj.gguf';
        File(projectorPath).writeAsStringSync('GGUF');
        final media = FakeMtmd.install(runtime, tokens: const []);
        addTearDown(media.dispose);
        recorder.modelLoad = (path, params) {
          if (params.n_gpu_layers != 0) {
            params.devices = nullptr;
            params.n_gpu_layers = 0;
          }
          return recorder.real.modelLoadFromFile(path, params);
        };
        final gpuModel = runtime.loadModel(modelPath, gpu);
        final mtp = gpu.copyWith(loadMtp: true);
        final draftModel = runtime.loadModel(modelPath, mtp);
        final draftContext = runtime.createContext(draftModel, mtp);
        final projectorModel = runtime.loadModel(modelPath, gpu);
        final gpuContext = runtime.createContext(gpuModel, gpu);
        final contextModel = runtime.loadModel(modelPath, gpu);
        final invalidCtxModel = runtime.loadModel(modelPath, gpu);
        final invalidProjModel = runtime.loadModel(modelPath, gpu);
        const createProjector = 'llama_dart_mtmd_init_from_file';
        const badAllocation = 'insufficient device memory';
        String? nativeError;

        recorder.onCall = (name) {
          if (name != _load && name != _create && name != createProjector) {
            return;
          }
          barrier.clear();
          if (nativeError case final message?) barrier.catchException(message);
        };

        final calls = <(String, void Function(), void Function())>[
          (
            _load,
            () => runtime.loadModel(modelPath, gpu),
            () => runtime.loadModel(modelPath, gpu),
          ),
          (
            _create,
            () => runtime.createContext(contextModel, gpu),
            () => runtime.createContext(invalidCtxModel, gpu),
          ),
          (
            createProjector,
            () =>
                runtime.createMultimodalContext(projectorModel, projectorPath),
            () => runtime.createMultimodalContext(
              invalidProjModel,
              projectorPath,
            ),
          ),
        ];
        for (final (symbol, fail, unrelatedFailure) in calls) {
          recorder.fail = (name) => name == symbol;
          barrier.gpuDeviceLost = false;
          expect(fail, throwsA(isNot(isA<LlamaGpuDeviceLostException>())));
          barrier.gpuDeviceLost = true;
          expect(
            fail,
            throwsA(
              hasExport
                  ? isA<LlamaGpuDeviceLostException>()
                  : isNot(isA<LlamaGpuDeviceLostException>()),
            ),
          );
          nativeError = badAllocation;
          expect(
            unrelatedFailure,
            throwsA(
              isA<LlamaException>().having(
                (error) => error.details,
                'details',
                badAllocation,
              ),
            ),
          );
          nativeError = null;
        }

        recorder.fail = (name) => name == _load;
        expect(
          () => runtime.loadModel(
            modelPath,
            _params.copyWith(device: ComputeDevice.cpu),
          ),
          throwsA(isNot(isA<LlamaGpuDeviceLostException>())),
        );
        recorder.fail = null;
        final cpu = _params.copyWith(device: ComputeDevice.cpu);
        final cpuModel = runtime.loadModel(modelPath, cpu);
        recorder.fail = (name) => name == _create;
        expect(
          () => runtime.createContext(cpuModel, cpu),
          throwsA(isNot(isA<LlamaGpuDeviceLostException>())),
        );
        recorder.fail = null;
        final cpuContext = runtime.createContext(cpuModel, cpu);
        expect(
          await _generate(runtime, cpuContext, 'ab', _greedy),
          BackendGenerationLimit.maxTokens,
        );

        // Without MTP layers, native draft context creation returns null
        // without setting llama_dart_last_error.
        final mtpGeneration = _greedy.copyWith(
          speculativeDecodingConfig: const SpeculativeDecodingConfig.mtp(),
        );
        barrier.gpuDeviceLost = false;
        await expectLater(
          _generate(runtime, draftContext, 'ab', mtpGeneration),
          throwsA(isA<LlamaSpeculativeDecodingUnsupportedException>()),
        );
        barrier.gpuDeviceLost = true;
        await expectLater(
          _generate(runtime, draftContext, 'ab', mtpGeneration),
          throwsA(
            hasExport
                ? isA<LlamaGpuDeviceLostException>()
                : isA<LlamaSpeculativeDecodingUnsupportedException>(),
          ),
        );

        final projectorHandle = runtime.createMultimodalContext(
          gpuModel,
          projectorPath,
        );
        mediaEvalStatus = 1;
        await expectLater(
          _generate(
            runtime,
            gpuContext,
            '<__media__>',
            _greedy,
            parts: media.parts,
          ),
          throwsA(
            hasExport
                ? isA<LlamaGpuDeviceLostException>()
                : isNot(isA<LlamaGpuDeviceLostException>()),
          ),
        );
        expect(
          callsForRuntime.failures.usesVulkan(RecordingExitTeardown.projector),
          hasExport,
        );
        runtime.freeMultimodalContext(projectorHandle);
        expect(
          callsForRuntime.failures.usesVulkan(RecordingExitTeardown.projector),
          isFalse,
        );
        runtime.freeContext(cpuContext);
        runtime.freeModel(cpuModel);
      },
    );
  }

  for (final registry in ['Vulkan', 'CUDA', 'Metal', 'OpenCL', 'RPC']) {
    test(
      '$registry zero-layer automatic context only attributes Vulkan loss',
      () {
        final barrier = FakeNativeBarrier(hasGpuDeviceLost: true);
        addTearDown(barrier.dispose);
        final runtime = LlamaCppService(
          isAndroid: false,
          isMacosX64: false,
          registeredDevices: () => [
            GgmlDeviceEntry(
              name: '${registry}0',
              registry: registry,
              type: ggml_backend_dev_type.GGML_BACKEND_DEVICE_TYPE_GPU.value,
            ),
          ],
          objectCalls: LlamaCppObjectCalls.tracked(
            recorder.api,
            barrier: barrier.api,
          ),
        )..initializeBackend();
        addTearDown(runtime.dispose);
        final model = runtime.loadModel('${dir.path}/model.gguf', _params);
        barrier.gpuDeviceLost = true;
        recorder.fail = (name) => name == _create;
        expect(
          () => runtime.createContext(model, _params),
          throwsA(
            registry == 'Vulkan'
                ? isA<LlamaGpuDeviceLostException>()
                : isNot(isA<LlamaGpuDeviceLostException>()),
          ),
        );
      },
    );
  }

  for (final gpuLayers in [0, 1]) {
    test(
      'media failure after Vulkan loss with $gpuLayers offloaded layers',
      () async {
        final barrier = FakeNativeBarrier(hasGpuDeviceLost: true);
        addTearDown(barrier.dispose);
        final calls = LlamaCppObjectCalls.tracked(
          recorder.api,
          barrier: barrier.api,
        );
        final runtime = LlamaCppService(
          isAndroid: false,
          isMacosX64: false,
          registeredDevices: () => [
            GgmlDeviceEntry(
              name: 'Vulkan0',
              registry: 'Vulkan',
              type: ggml_backend_dev_type.GGML_BACKEND_DEVICE_TYPE_GPU.value,
            ),
          ],
          objectCalls: calls,
        )..initializeBackend();
        addTearDown(runtime.dispose);
        final media = FakeMtmd.install(runtime, tokens: const []);
        addTearDown(media.dispose);
        recorder.modelLoad = (path, params) {
          params.devices = nullptr;
          params.n_gpu_layers = 0;
          return recorder.real.modelLoadFromFile(path, params);
        };
        final params = _params.copyWith(gpuLayers: gpuLayers);
        final model = runtime.loadModel('${dir.path}/model.gguf', params);
        final context = runtime.createContext(model, params);
        final projectorPath = '${dir.path}/mmproj.gguf';
        File(projectorPath).writeAsStringSync('GGUF');
        runtime.createMultimodalContext(model, projectorPath);
        // Leaves only the context to attribute the failure, as with a CPU projector.
        calls.failures.forget(RecordingExitTeardown.projector);
        mediaEvalStatus = 1;
        barrier.gpuDeviceLost = true;

        await expectLater(
          _generate(
            runtime,
            context,
            '<__media__>',
            _greedy,
            parts: media.parts,
          ),
          throwsA(
            gpuLayers > 0
                ? isA<LlamaGpuDeviceLostException>()
                : isA<Exception>().having(
                    (error) => '$error',
                    'message',
                    contains('Multimodal prompt evaluation failed: 1'),
                  ),
          ),
        );
        if (gpuLayers == 0) {
          expect(
            runtime.stateSaveFile(context, '${dir.path}/valid.bin', []),
            isTrue,
          );
        }
      },
    );
  }

  for (final gpuLayers in [0, 1]) {
    for (final loadState in [true, false]) {
      final operation = loadState ? 'state load' : 'LoRA load';
      test('$operation after Vulkan loss with $gpuLayers offloaded layers', () {
        final barrier = FakeNativeBarrier(hasGpuDeviceLost: true);
        addTearDown(barrier.dispose);
        final runtime = LlamaCppService(
          isAndroid: false,
          isMacosX64: false,
          registeredDevices: () => [
            GgmlDeviceEntry(
              name: 'Vulkan0',
              registry: 'Vulkan',
              type: ggml_backend_dev_type.GGML_BACKEND_DEVICE_TYPE_GPU.value,
            ),
          ],
          objectCalls: LlamaCppObjectCalls.tracked(
            recorder.api,
            barrier: barrier.api,
          ),
        )..initializeBackend();
        addTearDown(runtime.dispose);
        recorder.modelLoad = (path, params) {
          params.devices = nullptr;
          params.n_gpu_layers = 0;
          return recorder.real.modelLoadFromFile(path, params);
        };
        final params = _params.copyWith(gpuLayers: gpuLayers);
        final model = runtime.loadModel('${dir.path}/model.gguf', params);
        final context = runtime.createContext(model, params);
        final path = '${dir.path}/invalid.bin';
        barrier.gpuDeviceLost = true;
        final failedCall = loadState
            ? 'llama_dart_state_load_file'
            : 'llama_dart_adapter_lora_init';
        recorder.fail = (name) => name == failedCall;

        expect(
          () => loadState
              ? runtime.stateLoadFile(context, path, 8)
              : runtime.handleLora(context, path, 1, 'set'),
          throwsA(
            gpuLayers > 0
                ? isA<LlamaGpuDeviceLostException>()
                : loadState
                ? isA<LlamaStateException>().having(
                    (error) => error.message,
                    'message',
                    contains('llama_state_load_file failed'),
                  )
                : isA<LlamaModelException>().having(
                    (error) => error.message,
                    'message',
                    contains('Failed to load LoRA'),
                  ),
          ),
        );
        if (gpuLayers == 0) {
          expect(
            runtime.stateSaveFile(context, '${dir.path}/valid.bin', []),
            isTrue,
          );
          runtime.freeContext(runtime.createContext(model, params));
        }
      });
    }
  }

  test('Vulkan state and LoRA sentinels consult the latch only on failure', () {
    final barrier = FakeNativeBarrier(hasGpuDeviceLost: true);
    addTearDown(barrier.dispose);
    final calls = LlamaCppObjectCalls.tracked(
      recorder.api,
      barrier: barrier.api,
    );
    final context = Pointer<llama_context>.fromAddress(0x7100);
    final model = Pointer<llama_model>.fromAddress(0x7200);
    for (final (symbol, call, sentinel)
        in <(String, Object? Function(), Object?)>[
          (
            'llama_dart_state_save_file',
            () => calls.stateSaveFile(context, nullptr, nullptr, 0),
            false,
          ),
          (
            'llama_dart_state_load_file',
            () => calls.stateLoadFile(context, nullptr, nullptr, 0, nullptr),
            false,
          ),
          (
            'llama_dart_state_seq_get_size_ext',
            () => calls.stateSeqGetSizeExt(context, 0, 0),
            0,
          ),
          (
            'llama_dart_state_seq_get_data_ext',
            () => calls.stateSeqGetDataExt(context, nullptr, 0, 0, 0),
            0,
          ),
          (
            'llama_dart_state_seq_set_data_ext',
            () => calls.stateSeqSetDataExt(context, nullptr, 0, 0, 0),
            0,
          ),
          (
            'llama_dart_adapter_lora_init',
            () => calls.adapterLoraInit(model, nullptr),
            nullptr,
          ),
        ]) {
      calls.failures.trackVulkan(context, offloadsLayers: true);
      calls.failures.trackVulkan(model, offloadsLayers: true);
      recorder.fail = (name) => name == symbol;
      barrier.gpuDeviceLost = false;
      expect(call(), sentinel, reason: symbol);
      barrier.gpuDeviceLost = true;
      expect(
        call,
        throwsA(
          isA<LlamaGpuDeviceLostException>().having(
            (error) => error.message,
            'message',
            contains('failed after a Vulkan GPU device was lost'),
          ),
        ),
        reason: symbol,
      );
      calls.failures.trackVulkan(context);
      calls.failures.trackVulkan(model);
      expect(call(), sentinel, reason: '$symbol with CPU tensors');
    }
    calls.failures.forget(context);
    recorder.fail = (name) => name == 'llama_dart_state_save_file';
    expect(calls.stateSaveFile(context, nullptr, nullptr, 0), false);
  });

  test('byte state operations keep the Vulkan loss from native file I/O', () {
    final barrier = FakeNativeBarrier(hasGpuDeviceLost: true);
    addTearDown(barrier.dispose);
    final calls = LlamaCppObjectCalls.tracked(
      recorder.api,
      barrier: barrier.api,
    );
    final runtime = LlamaCppService(objectCalls: calls)..initializeBackend();
    addTearDown(runtime.dispose);
    final model = runtime.loadModel('${dir.path}/model.gguf', _params);
    for (final save in [true, false]) {
      final context = runtime.createContext(model, _params);
      final pointer = Pointer<llama_context>.fromAddress(recorder.owned.last);
      calls.failures.trackVulkan(pointer, offloadsLayers: true);
      recorder.fail = (name) =>
          name ==
          (save ? 'llama_dart_state_save_file' : 'llama_dart_state_load_file');
      barrier.gpuDeviceLost = false;
      Object call() => save
          ? runtime.stateSaveBytes(context, [])
          : runtime.stateLoadBytes(context, Uint8List.fromList([1]), 8);
      expect(call, throwsA(isA<LlamaStateException>()));
      barrier.gpuDeviceLost = true;
      expect(call, throwsA(isA<LlamaGpuDeviceLostException>()));
      runtime.freeContext(context);
      expect(calls.failures.usesVulkan(pointer), isFalse);
    }
  });

  for (final call in [_decode, 'llama_dart_state_load_file']) {
    test('preserves device loss from $call and frees the context', () async {
      final barrier = FakeNativeBarrier(
        real: NativeBarrierApi.tryResolve(isWindows: Platform.isWindows),
        hasGpuDeviceLost: true,
      );
      addTearDown(barrier.dispose);
      final runtime = LlamaCppService(
        objectCalls: LlamaCppObjectCalls.tracked(
          recorder.api,
          barrier: barrier.api,
        ),
      )..initializeBackend();
      addTearDown(runtime.dispose);
      final runModel = runtime.loadModel('${dir.path}/model.gguf', _params);
      final runContext = runtime.createContext(runModel, _params);
      final contextAddress = recorder.owned.last;
      recorder.fail = (name) => name == call;
      const diagnostic = 'vk::Device::getFenceStatus: ErrorDeviceLost';
      recorder.onCall = (name) {
        if (name == call) barrier.catchException(diagnostic);
      };

      final failure = throwsA(
        isA<LlamaGpuDeviceLostException>()
            .having((e) => e.details, 'details', diagnostic)
            .having((e) => e.message, 'message', contains('disposed safely')),
      );
      if (call == _decode) {
        await expectLater(
          _generate(runtime, runContext, 'ab', _greedy),
          failure,
        );
      } else {
        expect(
          () => runtime.stateLoadFile(runContext, '${dir.path}/state.bin', 8),
          failure,
        );
      }
      expect(
        () => runtime.stateLoadFile(runContext, '${dir.path}/state.bin', 8),
        throwsA(isA<LlamaStateException>()),
      );
      runtime.freeContext(runContext);
      expect(recorder.freed, contains(contextAddress));
    });
  }

  test('creates and frees models and contexts through it', () {
    expect(recorder.calls, [_load, _create]);

    service.freeContext(context);
    service.freeModel(model);

    expect(recorder.freed, recorder.owned.reversed);
  });

  for (final (name, free) in <(String, void Function())>[
    ('dispose', () => service.dispose()),
    ('freeModel', () => service.freeModel(model)),
  ]) {
    test('$name frees a context, then the projector, then their model', () {
      final projectorPath = '${dir.path}/mmproj.gguf';
      File(projectorPath).writeAsStringSync('GGUF');
      final fake = FakeMtmd.install(service, tokens: const []);
      addTearDown(fake.dispose);
      service.createMultimodalContext(model, projectorPath);
      final [modelAddress, contextAddress, projectorAddress] = recorder.owned;

      free();

      // A projector points at its model, and the model is the last object
      // freed: an exit that catches the last free in flight then finds one
      // object left, not the many buffers of a projector.
      expect(recorder.freed, [contextAddress, projectorAddress, modelAddress]);
    });
  }

  test('generates through its synchronize, decode and sample', () async {
    recorder.clearCalls();

    final limit = await _generate(service, context, 'ab', _greedy);

    expect(limit, BackendGenerationLimit.maxTokens);
    expect(recorder.calls, [
      _synchronize,
      _decode,
      for (var token = 0; token < _greedy.maxTokens; token++) ...[
        _sample,
        _decode,
      ],
      // The sample that tells a length limit from an end of generation.
      _sample,
    ]);
  });

  test('drafts from n-grams through its sample, decode and sequence '
      'state', () async {
    recorder.clearCalls();

    await _generate(
      service,
      context,
      'ab',
      _greedy.copyWith(
        maxTokens: 24,
        penalty: 1,
        speculativeDecodingConfig: const SpeculativeDecodingConfig.ngramSimple(
          ngramSizeN: 1,
          ngramSizeM: 4,
          ngramMinHits: 1,
        ),
      ),
    );

    // After the prompt, each sampled token is decoded alone (d) or with a
    // draft, which is checkpointed, decoded and synchronized (YGHDY); a draft
    // leaves the next token already sampled.
    expect(recorder.shorthand, matches(RegExp(r'^YD(S(d|(YGHDY)+d?))*S?$')));
    expect(recorder.shorthand, contains('Sd'));
    expect(recorder.shorthand, contains('SYGHDY'));
  });

  test('drafts from a draft model it loaded and holds through it', () async {
    recorder.clearCalls();

    await _generate(
      service,
      context,
      'abababab',
      _greedy.copyWith(
        maxTokens: 12,
        penalty: 1,
        speculativeDecodingConfig: SpeculativeDecodingConfig.draftSimple(
          // ignore: deprecated_member_use_from_same_package
          draftModelPath: '${dir.path}/model.gguf',
          draftTokenMax: 4,
        ),
      ),
    );

    expect(recorder.calls.sublist(0, 2), [_synchronize, _load]);
    recorder.calls.removeAt(1);
    // With a draft context nothing is checkpointed: a draft is decoded and
    // synchronized (DY).
    expect(recorder.shorthand, matches(RegExp(r'^YD(S(d|(DY)+d?))*S?$')));
    expect(recorder.shorthand, contains('Sd'));
    expect(recorder.shorthand, contains('SDY'));
    expect(
      [
        for (final (:free, :stage)
            in IsolateShutdownReleases.current.debugHeldForTesting)
          if (stage == ShutdownStage.model) free,
      ],
      [recorder.real.freeAddress, recorder.real.freeAddress],
    );
  });

  test('embeds one text through its decode, or its encode for an '
      'encoder', () {
    recorder.clearCalls();
    final decoderBatches = batches.live.toSet();
    expect(service.embed(context, 'exit teardown'), isNotEmpty);
    expect(recorder.calls, [_synchronize, _decode]);
    expect(batches.live, decoderBatches);

    final encoder = service.createContext(
      loadModel('t5', writeSyntheticT5EncoderGguf),
      _params,
    );
    recorder.clearCalls();
    final encoderBatches = batches.live.toSet();
    expect(service.embed(encoder, 'exit teardown'), isNotEmpty);
    expect(recorder.calls, [_synchronize, _encode]);
    expect(batches.live, encoderBatches);
  });

  test('embeds a batch in one pass through its decode, or its encode for an '
      'encoder', () {
    final decoder = service.createContext(
      loadModel(
        'mean',
        (path) => writeSyntheticLlamaGguf(path, poolingType: _meanPooling),
      ),
      _pooled,
    );
    recorder.clearCalls();
    final decoderBatches = batches.live.toSet();
    expect(service.embedBatch(decoder, ['exit', 'teardown']), hasLength(2));
    expect(recorder.calls, [_synchronize, _decode]);
    expect(batches.live, decoderBatches);

    final encoder = service.createContext(
      loadModel(
        't5',
        (path) => writeSyntheticT5EncoderGguf(path, poolingType: _meanPooling),
      ),
      _pooled,
    );
    recorder.clearCalls();
    final encoderBatches = batches.live.toSet();
    expect(service.embedBatch(encoder, ['exit', 'teardown']), hasLength(2));
    expect(recorder.calls, [_synchronize, _encode]);
    expect(batches.live, encoderBatches);
  });

  test('saves and loads state through it', () {
    final path = '${dir.path}/state.bin';
    recorder.clearCalls();

    expect(service.stateSaveFile(context, path, [1, 2]), isTrue);
    expect(service.stateLoadFile(context, path, 8), [1, 2]);

    expect(recorder.calls, [
      _synchronize,
      'llama_dart_state_save_file',
      _synchronize,
      'llama_dart_state_load_file',
    ]);
  });

  test('loads a LoRA adapter through it', () {
    final path = '${dir.path}/adapter.gguf';
    File(path).writeAsStringSync('not an adapter');
    recorder.clearCalls();

    expect(
      () => service.handleLora(context, path, 1, 'set'),
      throwsA(isA<LlamaModelException>()),
    );

    expect(recorder.calls, ['llama_dart_adapter_lora_init']);
  });

  test('tracks, runs and frees a decision head through it', () {
    final encoder = loadModel(
      'encoder',
      (path) => writeSyntheticModernBertGguf(path, decisionTokens: true),
    );
    SyntheticDecisionHead(
      d: 16,
      layers: 1,
      seed: 1,
    ).write('${dir.path}/head.safetensors');
    File(
      '${dir.path}/config.json',
    ).writeAsStringSync('{"max_len": 64, "head_layers": 1}');
    recorder.clearCalls();
    final ownedBefore = recorder.owned.length;

    final head = service
        .loadDecisionHead(
          encoder,
          '${dir.path}/head.safetensors',
          '${dir.path}/config.json',
        )
        .handle;
    // The encoder context, then the CPU backend, the weights buffer and the
    // scheduler.
    expect(recorder.calls, [_create, _track, _track, _track]);

    recorder.clearCalls();
    final liveBatches = batches.live.toSet();
    service.runDecision(head, [
      BackendDecisionSequence(
        tokens: Int32List.fromList([1, 5, 0, 6, 0, 2]),
        markers: Int32List.fromList([2, 4]),
        questionType: DecisionQuestionType.choice,
      ),
    ]);
    expect(recorder.calls, [
      _encode,
      'llama_dart_ggml_backend_sched_graph_compute',
    ]);
    expect(batches.live, liveBatches);

    recorder.freed.clear();
    recorder.clearCalls();
    service.freeDecisionHead(head);
    expect(recorder.calls, [_free, _free, _free, _free]);
    expect(recorder.freed, unorderedEquals(recorder.owned.skip(ownedBefore)));
  });

  test('frees the encoder context of a decision head it could not '
      'create', () {
    final encoder = loadModel(
      'encoder',
      (path) => writeSyntheticModernBertGguf(path, decisionTokens: true),
    );
    // The head's shapes are right, so the service creates the context, but
    // one tensor cannot be uploaded as F32.
    final tensors = SyntheticDecisionHead(d: 16, layers: 1, seed: 1).tensors;
    writeSafetensors('${dir.path}/head.safetensors', {
      for (final MapEntry(key: name, value: tensor) in tensors.entries)
        name: name == 'scorer.0.weight'
            ? TestTensor('I32', tensor.shape, Uint8List(4 * tensor.shape[0]))
            : TestTensor.f32(tensor.shape, tensor.values),
    });
    File(
      '${dir.path}/config.json',
    ).writeAsStringSync('{"max_len": 64, "head_layers": 1}');
    recorder.clearCalls();
    recorder.freed.clear();
    final ownedBefore = recorder.owned.length;

    expect(
      () => service.loadDecisionHead(
        encoder,
        '${dir.path}/head.safetensors',
        '${dir.path}/config.json',
      ),
      throwsA(isA<LlamaModelException>()),
    );

    expect(recorder.calls.first, _create);
    expect(recorder.freed, unorderedEquals(recorder.owned.skip(ownedBefore)));
  });

  test(
    'tracks and frees the device backend of a decision head on a GPU',
    skip: _metal ? null : 'Needs a Mac with Metal devices enabled.',
    () {
      writeSyntheticModernBertGguf(
        '${dir.path}/encoder.gguf',
        decisionTokens: true,
      );
      final encoder = service.loadModel(
        '${dir.path}/encoder.gguf',
        const ModelParams(
          numberOfThreads: 2,
          numberOfThreadsBatch: 2,
          gpuLayers: 99,
          contextSize: 64,
        ),
      );
      SyntheticDecisionHead(
        d: 16,
        layers: 1,
        seed: 1,
      ).write('${dir.path}/head.safetensors');
      File(
        '${dir.path}/config.json',
      ).writeAsStringSync('{"max_len": 64, "head_layers": 1}');
      recorder.clearCalls();

      final head = service.loadDecisionHead(
        encoder,
        '${dir.path}/head.safetensors',
        '${dir.path}/config.json',
      );
      expect(head.deviceName, isNot('CPU'));
      // The encoder context, the CPU and device backends, the weights buffer
      // and the scheduler.
      expect(recorder.calls, [_create, _track, _track, _track, _track]);

      recorder.clearCalls();
      service.freeDecisionHead(head.handle);
      expect(recorder.calls, [_free, _free, _free, _free, _free]);
    },
  );

  test(
    'restores and replays a rejected draft through it on a model whose '
    'memory cannot drop a tail',
    skip: _lfm2Model == null
        ? 'Set LLAMADART_LFM2_MODEL to an LFM2 GGUF.'
        : null,
    () async {
      final hybrid = service.loadModel(_lfm2Model!, _params);
      final hybridContext = service.createContext(hybrid, _params);
      recorder.clearCalls();

      await _generate(
        service,
        hybridContext,
        'One two three. One two four. One two five. One two',
        _greedy.copyWith(
          maxTokens: 32,
          penalty: 1,
          speculativeDecodingConfig:
              const SpeculativeDecodingConfig.ngramSimple(
                ngramSizeN: 1,
                ngramSizeM: 4,
                ngramMinHits: 1,
              ),
        ),
      );

      // A rejected draft is rolled back by writing the checkpoint (X), then
      // the accepted tokens are decoded again and synchronized.
      expect(
        recorder.shorthand,
        matches(RegExp(r'^Y[dD]+(S(d|(YGHDY(X[dD]Y)?)+d?))*S?$')),
      );
      expect(recorder.shorthand, contains('X'));
    },
  );

  test('rejects a non-causal image above a micro-batch below the batch after '
      'the tokenize, before any evaluating call', () async {
    final projectorPath = '${dir.path}/mmproj.gguf';
    File(projectorPath).writeAsStringSync('GGUF');
    final small = service.createContext(
      model,
      const ModelParams(
        numberOfThreads: 2,
        numberOfThreadsBatch: 2,
        gpuLayers: 0,
        contextSize: 64,
        batchSize: 16,
        microBatchSize: 8,
      ),
    );
    final fake = mtmd = FakeMtmd.install(
      service,
      tokens: service.tokenize(model, 'abcdefgh', true),
      chunkEval: true,
      chunk: FakeMtmdChunk.nonCausalImage,
      decode: recorder.api.decode,
    );
    addTearDown(fake.dispose);
    service.createMultimodalContext(model, projectorPath);
    recorder.clearCalls();

    await expectLater(
      _generate(service, small, '<__media__>', _greedy, parts: fake.parts),
      throwsA(isA<LlamaInferenceException>()),
    );

    expect(recorder.calls, [_synchronize, 'llama_dart_mtmd_tokenize']);
    expect(fake.calls, isEmpty);
  });

  for (final chunkEval in [true, false]) {
    final evalCall = chunkEval
        ? 'mtmd_helper_eval_chunk_single'
        : 'mtmd_helper_eval_chunks';

    test('creates, evaluates and frees a projector through it '
        '(chunk-level eval: $chunkEval)', () async {
      final projectorPath = '${dir.path}/mmproj.gguf';
      File(projectorPath).writeAsStringSync('GGUF');
      final fake = mtmd = FakeMtmd.install(
        service,
        tokens: service.tokenize(model, 'ab', true),
        chunkEval: chunkEval,
        decode: recorder.api.decode,
      );
      addTearDown(fake.dispose);
      recorder.clearCalls();
      recorder.freed.clear();

      final projector = service.createMultimodalContext(model, projectorPath);
      final limit = await _generate(
        service,
        context,
        '<__media__>',
        _greedy,
        parts: fake.parts,
      );
      service.freeMultimodalContext(projector);

      expect(limit, BackendGenerationLimit.maxTokens);
      expect(recorder.calls, [
        'llama_dart_mtmd_init_from_file',
        _synchronize,
        'llama_dart_mtmd_tokenize',
        'llama_dart_$evalCall',
        // The fake media evaluation decodes its tokens.
        _decode,
        for (var token = 0; token < _greedy.maxTokens; token++) ...[
          _sample,
          _decode,
        ],
        _sample,
        _free,
      ]);
      expect(recorder.freed, [RecordingExitTeardown.projector.address]);
      expect(fake.calls, isEmpty);
    });

    test('creates, evaluates and frees a projector through libmtmd on the '
        'upstream calls (chunk-level eval: $chunkEval)', () async {
      final projectorPath = '${dir.path}/mmproj.gguf';
      File(projectorPath).writeAsStringSync('GGUF');
      final upstream = LlamaCppService(
        objectCalls: LlamaCppObjectCalls.upstream,
      )..initializeBackend();
      addTearDown(upstream.dispose);
      final fake = FakeMtmd.install(
        upstream,
        tokens: service.tokenize(model, 'ab', true),
        chunkEval: chunkEval,
      );
      addTearDown(fake.dispose);
      final upstreamModel = upstream.loadModel(
        '${dir.path}/model.gguf',
        _params,
      );
      final upstreamContext = upstream.createContext(upstreamModel, _params);

      final projector = upstream.createMultimodalContext(
        upstreamModel,
        projectorPath,
      );
      await _generate(
        upstream,
        upstreamContext,
        '<__media__>',
        _greedy,
        parts: fake.parts,
      );
      upstream.freeMultimodalContext(projector);

      expect(fake.calls, [
        'mtmd_init_from_file',
        'mtmd_tokenize',
        evalCall,
        'mtmd_free',
      ]);
    });
  }

  test('Hexagon session probe and ComputeDevice.npu load route through '
      'ExitTeardownApi and NativeBarrierApi', () {
    resetLlamaCppHexagonRegistrationLatchForTesting();
    addTearDown(resetLlamaCppHexagonRegistrationLatchForTesting);

    final hexDir = Directory.systemTemp.createTempSync('hexagon-teardown-')
      ..deleteSync(recursive: true)
      ..createSync(recursive: true);
    addTearDown(() => hexDir.deleteSync(recursive: true));

    final hostBytes = utf8.encode('fake-hexagon-host');
    final primaryBytes = utf8.encode('fake-llamadart');
    final noticesBytes = utf8.encode('Notices');
    final v79Bytes = Uint8List.fromList([0x7f, 0x45, 0x4c, 0x46, 79]);
    final hostFile = File('${hexDir.path}/libggml-hexagon.so')
      ..writeAsBytesSync(hostBytes);
    final primaryFile = File('${hexDir.path}/libllamadart.so')
      ..writeAsBytesSync(primaryBytes);
    File('${hexDir.path}/HEXAGON-NOTICES.txt').writeAsBytesSync(noticesBytes);
    File('${hexDir.path}/libggml-htp-v79.so').writeAsBytesSync(v79Bytes);
    File('${hexDir.path}/hexagon-assets.json').writeAsStringSync(
      jsonEncode({
        'owner_build_identity': ['llamadart-native-build/1;llama.cpp=abc'],
        'toolchain_image': 'ghcr.io/snapdragon-toolchain/arm64-android',
        'android_ndk': '28.2.13676358',
        'hexagon_sdk': '6.7.0.0',
        'files': {
          'HEXAGON-NOTICES.txt': sha256.convert(noticesBytes).toString(),
          'assets/hexagon/libggml-htp-v79.so': sha256
              .convert(v79Bytes)
              .toString(),
          'libggml-hexagon.so': sha256.convert(hostBytes).toString(),
          'libllamadart.so': sha256.convert(primaryBytes).toString(),
        },
      }),
    );

    final probeEvents = <String>[];
    final fakeHtp0 = Pointer<ggml_backend_device>.fromAddress(0xF00D);
    final fakeSession = Pointer<ggml_backend>.fromAddress(0xF010);
    final fakeFree =
        Pointer<NativeFunction<Void Function(Pointer<Void>)>>.fromAddress(
          0xF020,
        );
    final barrier = NativeBarrierApi(
      lastError: () => nullptr,
      clearLastError: () => probeEvents.add('clearLastError'),
      samplerAccept: (_, _) => false,
      samplerInitGrammarLazyPatterns: (_, _, _, _, _, _, _) => nullptr,
      tokenize: (_, _, _, _, _, _, _) => 0,
      tokenToPiece: (_, _, _, _, _, _) => 0,
      memoryClear: (_, _) => false,
      mtmdBitmapInitFromAudio: (_, _) => nullptr,
      mtmdBitmapInitFromBuf: (_, _, _) => nullptr,
      mtmdBitmapInitFromFile: (_, _) => nullptr,
      ggmlBackendDevInit: (_, _) {
        probeEvents.add('llama_dart_ggml_backend_dev_init');
        return fakeSession;
      },
      ggmlBackendDevMemory: (_, _, _) => false,
      ggmlBackendDevGetProps: (_, _) => false,
      ggmlBackendAllocCtxTensors: (_, _) => nullptr,
      ggmlBackendTensorSet: (_, _, _, _) => false,
      ggmlBackendTensorGet: (_, _, _, _) => false,
      ggmlBackendSchedAllocGraph: (_, _) => false,
      ggmlBackendSchedSynchronize: (_) => false,
    );
    final teardownSpy = ExitTeardownApi(
      track: (obj, _, stage) {
        probeEvents.add('llama_dart_exit_track:$stage:${obj.address}');
        return true;
      },
      untrack: (_) => true,
      free: (obj) => probeEvents.add('llama_dart_exit_free:${obj.address}'),
      freeAddress: fakeFree,
      modelLoadFromFile: (_, _) => nullptr,
      initFromModel: (_, _) => nullptr,
      mtmdInitFromFile: (_, _, _) => nullptr,
      decode: (_, _) => 0,
      encode: (_, _) => 0,
      synchronize: (_) {},
      samplerSample: (_, _, _) => 0,
      stateSaveFile: (_, _, _, _) => false,
      stateLoadFile: (_, _, _, _, _) => false,
      stateSeqGetSizeExt: (_, _, _) => 0,
      stateSeqGetDataExt: (_, _, _, _, _) => 0,
      stateSeqSetDataExt: (_, _, _, _, _) => 0,
      adapterLoraInit: (_, _) => nullptr,
      mtmdTokenize: (_, _, _, _, _) => 0,
      mtmdEncodeChunk: (_, _) => 0,
      mtmdHelperEvalChunks: (_, _, _, _, _, _, _, _) => 0,
      mtmdHelperEvalChunkSingle: (_, _, _, _, _, _, _, _) => 0,
      mtmdHelperDecodeImageChunk: (_, _, _, _, _, _, _, _, _, _) => 0,
      schedGraphCompute: (_, _) => 0,
    );

    final resolver = LlamaCppHexagonResolver(
      isAndroid: () => true,
      currentAbi: () => Abi.androidArm64,
      inspectRuntime: () => (
        libraryLoaded: true,
        admitted: true,
        buildIdentity: 'llamadart-native-build/1;llama.cpp=abc',
        primaryLibraryPath: primaryFile.path,
        barrier: barrier,
        exitTeardown: teardownSpy,
        ggmlBackendFreeAddress: fakeFree,
        close: () {},
      ),
      locateHostModule: () => (present: true, filePath: hostFile.path),
      openFastRpc: () => (opened: true, close: () {}),
      setEnv: (_, _, _) => 0,
      getEnv: (_) => null,
      loadBackendModule: (_) => true,
      findHtp0Device: () => fakeHtp0,
      isHtp0Registered: () => false,
    );

    final androidRecorder = RecordingExitTeardown(
      ExitTeardownApi.tryResolve(isWindows: Platform.isWindows)!,
    );
    androidRecorder.modelLoad = (modelPath, params) {
      params.devices = nullptr;
      params.n_gpu_layers = 0;
      return androidRecorder.real.modelLoadFromFile(modelPath, params);
    };
    final npuService = LlamaCppService(
      isAndroid: true,
      abi: Abi.androidArm64,
      isMacosX64: false,
      linuxVulkanProbe: () => null,
      hexagonResolver: resolver,
      objectCalls: LlamaCppObjectCalls.tracked(androidRecorder.api),
    )..initializeBackend();
    addTearDown(npuService.dispose);

    final npuModel = npuService.loadModel(
      '${dir.path}/model.gguf',
      ModelParams(
        device: ComputeDevice.npu,
        hexagonAssetsDir: hexDir.path,
        numberOfThreads: 2,
        numberOfThreadsBatch: 2,
      ),
    );
    final npuCtx = npuService.createContext(
      npuModel,
      const ModelParams(
        contextSize: 64,
        numberOfThreads: 2,
        numberOfThreadsBatch: 2,
      ),
    );
    npuService.freeContext(npuCtx);
    npuService.freeModel(npuModel);

    expect(probeEvents, [
      'clearLastError',
      'llama_dart_ggml_backend_dev_init',
      'llama_dart_exit_track:${exitStageValue(ShutdownStage.backend)}:${fakeSession.address}',
      'llama_dart_exit_free:${fakeSession.address}',
    ]);
    expect(androidRecorder.calls, [_load, _create, _free, _free]);
    expect(androidRecorder.freed, androidRecorder.owned.reversed);
    expect(androidRecorder.loadDevices.single, [fakeHtp0.address]);
  });
}

/// Generates to the end and returns the limit that ended it, if one did.
Future<BackendGenerationLimit?> _generate(
  LlamaCppService service,
  int context,
  String prompt,
  GenerationParams params, {
  List<LlamaContentPart>? parts,
}) async {
  final cancel = calloc<Int8>();
  BackendGenerationLimit? limit;
  try {
    await service
        .generate(
          context,
          prompt,
          params,
          cancel.address,
          parts: parts,
          onLimit: (reached) => limit = reached,
        )
        .drain<void>();
    return limit;
  } finally {
    calloc.free(cancel);
  }
}
