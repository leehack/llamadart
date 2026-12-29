import 'dart:math' as math;

import 'package:llamadart/src/core/exceptions.dart';
import 'package:llamadart/src/core/models/config/compute_device.dart';
import 'package:llamadart/src/core/models/config/embedding_pooling_type.dart';
import 'package:llamadart/src/core/models/config/flash_attention.dart';
import 'package:llamadart/src/core/models/config/gpu_backend.dart';
import 'package:llamadart/src/core/models/config/kv_cache_type.dart';
import 'package:llamadart/src/core/models/config/lora_config.dart';
import 'package:llamadart/src/core/models/config/rope_scaling_type.dart';
import 'package:llamadart/src/core/models/inference/model_params.dart';
import 'package:test/test.dart';

void main() {
  test(
    'LiteRT-LM Web audio is an independent opt-in preserved by copyWith',
    () {
      const params = LiteRtLmModelParams();
      expect(params.enableAudio, isFalse);
      final audio = params.copyWith(enableAudio: true);
      expect(audio.enableAudio, isTrue);
      expect(audio.enableVision, isFalse);
      expect(audio.copyWith(contextSize: 512).enableAudio, isTrue);
      expect(audio.copyWith(enableAudio: false).enableAudio, isFalse);
    },
  );

  test('LiteRT-LM Web vision options copy, clear and validate', () {
    const params = LiteRtLmModelParams(
      enableVision: true,
      maxNumImages: 2,
      maxVisionTokensPerImage: 70,
    );
    params.validate();
    final copy = params.copyWith(contextSize: 512);
    expect(copy.enableVision, isTrue);
    expect(copy.maxNumImages, 2);
    expect(copy.maxVisionTokensPerImage, 70);
    final cleared = copy.copyWith(
      enableVision: false,
      clearMaxNumImages: true,
      clearMaxVisionTokensPerImage: true,
    );
    expect(cleared.enableVision, isFalse);
    expect(cleared.maxNumImages, isNull);
    expect(cleared.maxVisionTokensPerImage, isNull);
    cleared.validate();
    for (final value in [0, -1, 0x80000000]) {
      expect(
        () => params.copyWith(maxNumImages: value).validate(),
        throwsA(isA<LlamaArgumentException>()),
      );
      expect(
        () => params.copyWith(maxVisionTokensPerImage: value).validate(),
        throwsA(isA<LlamaArgumentException>()),
      );
    }
    expect(
      () => params.copyWith(enableVision: false).validate(),
      throwsA(isA<LlamaArgumentException>()),
    );
  });

  test(
    'RPC params allow explicit placement and require a GPU device choice',
    () {
      const params = ModelParams(
        preferredBackend: GpuBackend.rpc,
        gpuDevices: [0, 1],
        tensorSplit: [0.25, 0.75],
      );
      params.validate();
      params.copyWith(device: ComputeDevice.gpu).validate();
      for (final device in [ComputeDevice.cpu, ComputeDevice.npu]) {
        expect(
          () => ModelParams(
            device: device,
            preferredBackend: GpuBackend.rpc,
          ).validate(),
          throwsA(isA<LlamaArgumentException>()),
        );
      }
    },
  );

  test('ModelParams preserves all three JS-backed staging settings', () {
    const params = ModelParams();
    expect(params.jsBackedModelStaging, isNull);
    final enabled = params.copyWith(jsBackedModelStaging: true);
    expect(enabled.jsBackedModelStaging, isTrue);
    expect(enabled.copyWith(contextSize: 512).jsBackedModelStaging, isTrue);
    final disabled = enabled.copyWith(jsBackedModelStaging: false);
    expect(disabled.jsBackedModelStaging, isFalse);
    expect(disabled.copyWith().jsBackedModelStaging, isFalse);
    expect(
      disabled.copyWith(clearJsBackedModelStaging: true).jsBackedModelStaging,
      isNull,
    );
  });

  group('ModelParams mem64 fields', () {
    test('default to null', () {
      const params = ModelParams();
      expect(params.preferMemory64, isNull);
      expect(params.modelBytesHint, isNull);
    });

    test('copyWith sets and preserves the fields', () {
      const params = ModelParams();
      final updated = params.copyWith(
        preferMemory64: true,
        modelBytesHint: 1234,
      );
      expect(updated.preferMemory64, isTrue);
      expect(updated.modelBytesHint, 1234);

      // Omitting the fields preserves them.
      final preserved = updated.copyWith(contextSize: 2048);
      expect(preserved.preferMemory64, isTrue);
      expect(preserved.modelBytesHint, 1234);
    });

    test('copyWith clear sentinels reset the fields to null', () {
      final params = const ModelParams().copyWith(
        preferMemory64: false,
        modelBytesHint: 99,
      );
      final cleared = params.copyWith(
        clearPreferMemory64: true,
        clearModelBytesHint: true,
      );
      expect(cleared.preferMemory64, isNull);
      expect(cleared.modelBytesHint, isNull);
    });
  });

  test('OpenVINO cache is NPU-only, exclusive and retained across copies', () {
    const npu = LlamaCppModelParams(
      device: ComputeDevice.npu,
      openVinoCacheDir: '/cache',
    );
    expect(npu.validate, returnsNormally);
    expect(npu.copyWith(contextSize: 64).openVinoCacheDir, '/cache');
    expect(npu.copyWith(clearOpenVinoCacheDir: true).openVinoCacheDir, isNull);
    expect(
      const ModelParams(openVinoCacheDir: '/cache').validate,
      throwsA(isA<LlamaArgumentException>()),
    );
    expect(
      npu.copyWith(openVinoCacheDir: ' ').validate,
      throwsA(isA<LlamaArgumentException>()),
    );
    expect(
      npu.copyWith(hexagonAssetsDir: '/hexagon').validate,
      throwsA(isA<LlamaArgumentException>()),
    );
    expect(
      () => const LiteRtLmModelParams().copyWith(openVinoCacheDir: '/cache'),
      throwsA(isA<LlamaArgumentException>()),
    );
  });

  test('cudaRuntimeDir needs a backend and device that can use CUDA', () {
    const params = LlamaCppModelParams(cudaRuntimeDir: r'C:\cuda');
    for (final accepted in [
      params,
      params.copyWith(preferredBackend: GpuBackend.cuda),
      params.copyWith(device: ComputeDevice.gpu),
    ]) {
      expect(accepted.validate, returnsNormally);
      expect(accepted.copyWith(contextSize: 64).cudaRuntimeDir, r'C:\cuda');
    }
    for (final rejected in [
      params.copyWith(cudaRuntimeDir: ' '),
      params.copyWith(cudaRuntimeDir: 'runtimes/cuda'),
      params.copyWith(cudaRuntimeDir: r'runtimes\cuda'),
      params.copyWith(preferredBackend: GpuBackend.cpu),
      params.copyWith(preferredBackend: GpuBackend.vulkan),
      params.copyWith(device: ComputeDevice.cpu),
      params.copyWith(device: ComputeDevice.npu),
    ]) {
      expect(
        rejected.validate,
        throwsA(
          isA<LlamaArgumentException>().having(
            (e) => e.name,
            'name',
            'cudaRuntimeDir',
          ),
        ),
        reason: '${rejected.preferredBackend} ${rejected.device}',
      );
    }
    for (final absolute in [r'\\server\share\cuda', '/opt/cuda']) {
      expect(
        params.copyWith(cudaRuntimeDir: absolute).validate,
        returnsNormally,
      );
    }
    expect(const ModelParams().cudaRuntimeDir, isNull);
    expect(params.copyWith(clearCudaRuntimeDir: true).cudaRuntimeDir, isNull);
    final ModelParams base = const ModelParams(cudaRuntimeDir: r'C:\cuda');
    expect(base.copyWith(mainGpu: 0).cudaRuntimeDir, r'C:\cuda');
    expect(
      () => const LiteRtLmModelParams().copyWith(cudaRuntimeDir: r'C:\cuda'),
      throwsA(isA<LlamaArgumentException>()),
    );
  });

  test('LiteRtLmModelParams requires an explicit Tensor NPU retry opt-in', () {
    const defaultParams = LiteRtLmModelParams(device: ComputeDevice.npu);
    expect(defaultParams.retryUnfinishedNpuAttempt, isFalse);
    final retry = defaultParams.copyWith(retryUnfinishedNpuAttempt: true);
    final ModelParams baseTyped = retry;
    expect(
      (baseTyped.copyWith(contextSize: 1280) as LiteRtLmModelParams)
          .retryUnfinishedNpuAttempt,
      isTrue,
    );
    expect(
      retry
          .copyWith(retryUnfinishedNpuAttempt: false)
          .retryUnfinishedNpuAttempt,
      isFalse,
    );
  });

  test('LlamaCppModelParams copies and clears JS-backed staging', () {
    const params = LlamaCppModelParams(jsBackedModelStaging: true);
    expect(params.copyWith().jsBackedModelStaging, isTrue);
    final disabled = params.copyWith(jsBackedModelStaging: false);
    expect(disabled.jsBackedModelStaging, isFalse);
    expect(
      disabled.copyWith(clearJsBackedModelStaging: true).jsBackedModelStaging,
      isNull,
    );
  });

  test('LiteRtLmModelParams rejects JS-backed staging copy arguments', () {
    const params = LiteRtLmModelParams();
    final invalid = throwsA(
      isA<LlamaArgumentException>().having(
        (error) => error.message,
        'message',
        contains('JsBackedModelStaging'),
      ),
    );
    for (final value in [true, false]) {
      expect(
        () => params.copyWith(jsBackedModelStaging: value),
        throwsA(isA<LlamaArgumentException>()),
      );
    }
    expect(() => params.copyWith(clearJsBackedModelStaging: true), invalid);
  });

  test(
    'embedding-only loading is explicit and survives model parameter copies',
    () {
      expect(const ModelParams().liteRtLmEmbeddingEngine, isFalse);
      final params = const ModelParams(liteRtLmEmbeddingEngine: true);
      expect(params.copyWith(contextSize: 256).liteRtLmEmbeddingEngine, isTrue);
      expect(
        params.copyWith(liteRtLmEmbeddingEngine: false).liteRtLmEmbeddingEngine,
        isFalse,
      );
      expect(
        const ModelParams()
            .copyWith(liteRtLmEmbeddingEngine: true)
            .liteRtLmEmbeddingEngine,
        isTrue,
      );
    },
  );

  test('ModelParams defaults use automatic context batching', () {
    const params = ModelParams();

    expect(params.contextSize, 4096);
    expect(params.device, ComputeDevice.auto);
    expect(params.gpuLayers, ModelParams.maxGpuLayers);
    expect(params.preferredBackend, GpuBackend.auto);
    expect(params.liteRtLmBackend, LiteRtLmBackendPreference.auto);
    expect(params.liteRtLmActivationDataType, isNull);
    expect(params.liteRtLmPrefillChunkSize, isNull);
    expect(params.liteRtLmParallelFileSectionLoading, isNull);
    expect(params.liteRtLmDispatchLibDir, isNull);
    expect(params.splitMode, ModelSplitMode.layer);
    expect(params.mainGpu, 0);
    expect(params.chatTemplate, isNull);
    expect(params.numberOfThreads, 0);
    expect(params.numberOfThreadsBatch, 0);
    expect(params.batchSize, 0);
    expect(params.microBatchSize, 0);
    expect(ModelParams.defaultBatchSize, 2048);
    expect(ModelParams.defaultMicroBatchSize, 512);
    expect(params.maxParallelSequences, 1);
    expect(params.maxParallelGenerations, 1);
    expect(params.speculativeRollbackTokenMax, 0);
    expect(params.useMmap, isTrue);
    expect(params.useMlock, isFalse);
    expect(params.loadMtp, isFalse);
    expect(params.flashAttention, FlashAttention.auto);
    expect(params.cacheTypeK, KvCacheType.f16);
    expect(params.cacheTypeV, KvCacheType.f16);
    expect(params.kvUnified, isNull);
    expect(params.ropeFrequencyBase, isNull);
    expect(params.ropeFrequencyScale, isNull);
    expect(params.ropeScalingType, isNull);
    expect(params.yarnExtFactor, isNull);
    expect(params.yarnAttnFactor, isNull);
    expect(params.yarnBetaFast, isNull);
    expect(params.yarnBetaSlow, isNull);
    expect(params.yarnOrigCtx, isNull);
    expect(params.poolingType, isNull);
    expect(params.hexagonAssetsDir, isNull);
    expect(ModelParams.maxGpuLayers, 999);
  });

  group('resolveModelContextBatchSizes', () {
    test('uses standard defaults for a generative context', () {
      final resolved = resolveModelContextBatchSizes(
        const ModelParams(contextSize: 8192),
        8192,
      );

      expect(resolved.batchSize, ModelParams.defaultBatchSize);
      expect(resolved.microBatchSize, ModelParams.defaultMicroBatchSize);
    });

    test('supports the encoder-only full-context compatibility policy', () {
      final resolved = resolveModelContextBatchSizes(
        const ModelParams(contextSize: 8192),
        8192,
        useFullContextDefaults: true,
      );

      expect(resolved.batchSize, 8192);
      expect(resolved.microBatchSize, 8192);
    });

    test('explicit values override the encoder-only compatibility policy', () {
      final resolved = resolveModelContextBatchSizes(
        const ModelParams(
          contextSize: 8192,
          batchSize: 1024,
          microBatchSize: 256,
        ),
        8192,
        useFullContextDefaults: true,
      );

      expect(resolved.batchSize, 1024);
      expect(resolved.microBatchSize, 256);
    });
  });

  test('ModelParams copyWith updates selected fields', () {
    const params = ModelParams(contextSize: 1024);
    final updated = params.copyWith(
      device: ComputeDevice.gpu,
      gpuLayers: 2,
      preferredBackend: GpuBackend.metal,
      liteRtLmBackend: LiteRtLmBackendPreference.npu,
      liteRtLmActivationDataType: LiteRtLmActivationDataType.int8,
      liteRtLmPrefillChunkSize: 64,
      liteRtLmParallelFileSectionLoading: false,
      liteRtLmDispatchLibDir: '/tmp/dispatch',
      splitMode: ModelSplitMode.none,
      mainGpu: 1,
      batchSize: 256,
      microBatchSize: 64,
      maxParallelSequences: 8,
      maxParallelGenerations: 5,
      speculativeRollbackTokenMax: 3,
    );

    expect(updated.contextSize, 1024);
    expect(updated.device, ComputeDevice.gpu);
    expect(updated.gpuLayers, 2);
    expect(updated.preferredBackend, GpuBackend.metal);
    expect(updated.liteRtLmBackend, LiteRtLmBackendPreference.npu);
    expect(updated.liteRtLmActivationDataType, LiteRtLmActivationDataType.int8);
    expect(updated.liteRtLmPrefillChunkSize, 64);
    expect(updated.liteRtLmParallelFileSectionLoading, isFalse);
    expect(updated.liteRtLmDispatchLibDir, '/tmp/dispatch');
    expect(updated.splitMode, ModelSplitMode.none);
    expect(updated.mainGpu, 1);
    expect(updated.batchSize, 256);
    expect(updated.microBatchSize, 64);
    expect(updated.maxParallelSequences, 8);
    expect(updated.maxParallelGenerations, 5);
    expect(updated.speculativeRollbackTokenMax, 3);
  });

  test('ModelParams copyWith updates load-time tuning knobs', () {
    const params = ModelParams();
    final updated = params.copyWith(
      useMmap: false,
      useMlock: true,
      loadMtp: true,
      flashAttention: FlashAttention.enabled,
      cacheTypeK: KvCacheType.q4_0,
      cacheTypeV: KvCacheType.q8_0,
      kvUnified: false,
      ropeFrequencyBase: 500000.0,
      ropeFrequencyScale: 0.25,
    );

    expect(updated.useMmap, isFalse);
    expect(updated.useMlock, isTrue);
    expect(updated.loadMtp, isTrue);
    expect(updated.flashAttention, FlashAttention.enabled);
    expect(updated.cacheTypeK, KvCacheType.q4_0);
    expect(updated.cacheTypeV, KvCacheType.q8_0);
    expect(updated.kvUnified, isFalse);
    expect(updated.ropeFrequencyBase, 500000.0);
    expect(updated.ropeFrequencyScale, 0.25);
  });

  test('ModelParams copyWith preserves unspecified fields', () {
    const original = ModelParams(
      contextSize: 3072,
      device: ComputeDevice.cpu,
      gpuLayers: 8,
      preferredBackend: GpuBackend.cuda,
      liteRtLmBackend: LiteRtLmBackendPreference.gpu,
      liteRtLmActivationDataType: LiteRtLmActivationDataType.float16,
      liteRtLmPrefillChunkSize: 128,
      liteRtLmParallelFileSectionLoading: true,
      liteRtLmDispatchLibDir: '/opt/litert',
      splitMode: ModelSplitMode.row,
      mainGpu: 2,
      chatTemplate: 'custom-template',
      numberOfThreads: 6,
      numberOfThreadsBatch: 4,
      batchSize: 512,
      microBatchSize: 128,
      maxParallelSequences: 4,
      maxParallelGenerations: 3,
      speculativeRollbackTokenMax: 3,
      useMmap: false,
      useMlock: true,
      loadMtp: true,
      flashAttention: FlashAttention.enabled,
      cacheTypeK: KvCacheType.q8_0,
      cacheTypeV: KvCacheType.q8_0,
      kvUnified: true,
      ropeFrequencyBase: 1000000.0,
      ropeFrequencyScale: 0.5,
      ropeScalingType: RopeScalingType.yarn,
      yarnExtFactor: 1.0,
      yarnAttnFactor: 1.2,
      yarnBetaFast: 2.0,
      yarnBetaSlow: 8.0,
      yarnOrigCtx: 4096,
      poolingType: EmbeddingPoolingType.mean,
    );

    final updated = original.copyWith(gpuLayers: 12);

    expect(updated.contextSize, 3072);
    expect(updated.device, ComputeDevice.cpu);
    expect(updated.gpuLayers, 12);
    expect(updated.preferredBackend, GpuBackend.cuda);
    expect(updated.liteRtLmBackend, LiteRtLmBackendPreference.gpu);
    expect(
      updated.liteRtLmActivationDataType,
      LiteRtLmActivationDataType.float16,
    );
    expect(updated.liteRtLmPrefillChunkSize, 128);
    expect(updated.liteRtLmParallelFileSectionLoading, isTrue);
    expect(updated.liteRtLmDispatchLibDir, '/opt/litert');
    expect(updated.splitMode, ModelSplitMode.row);
    expect(updated.mainGpu, 2);
    expect(updated.chatTemplate, 'custom-template');
    expect(updated.numberOfThreads, 6);
    expect(updated.numberOfThreadsBatch, 4);
    expect(updated.batchSize, 512);
    expect(updated.microBatchSize, 128);
    expect(updated.maxParallelSequences, 4);
    expect(updated.maxParallelGenerations, 3);
    expect(updated.speculativeRollbackTokenMax, 3);
    expect(updated.useMmap, isFalse);
    expect(updated.useMlock, isTrue);
    expect(updated.loadMtp, isTrue);
    expect(updated.flashAttention, FlashAttention.enabled);
    expect(updated.cacheTypeK, KvCacheType.q8_0);
    expect(updated.cacheTypeV, KvCacheType.q8_0);
    expect(updated.kvUnified, isTrue);
    expect(updated.ropeFrequencyBase, 1000000.0);
    expect(updated.ropeFrequencyScale, 0.5);
  });

  group('validate(): parallel generations', () {
    test('rejects fewer than one generation', () {
      for (final value in [0, -1]) {
        expect(
          ModelParams(maxParallelGenerations: value).validate,
          throwsA(
            isA<LlamaArgumentException>()
                .having((e) => e.name, 'name', 'maxParallelGenerations')
                .having((e) => e.invalidValue, 'invalidValue', value)
                .having(
                  (e) => e.message,
                  'message',
                  'ModelParams.maxParallelGenerations must be at least 1 '
                      '(got $value).',
                ),
          ),
        );
      }
      const ModelParams(maxParallelGenerations: 1).validate();
      const ModelParams(maxParallelGenerations: 8).validate();
    });

    test('rejects an explicit context smaller than the slot count', () {
      const params = ModelParams(contextSize: 2, maxParallelGenerations: 3);
      expect(
        params.validate,
        throwsA(
          isA<LlamaArgumentException>()
              .having((e) => e.name, 'name', 'contextSize')
              .having((e) => e.invalidValue, 'invalidValue', 2)
              .having(
                (e) => e.message,
                'message',
                'ModelParams.contextSize must be at least '
                    'maxParallelGenerations=3 (got 2).',
              ),
        ),
      );
    });

    test(
      'accepts automatic context sizing and a context equal to the slots',
      () {
        for (final contextSize in [0, 3]) {
          ModelParams(
            contextSize: contextSize,
            maxParallelGenerations: 3,
          ).validate();
        }
      },
    );
  });

  group('validate(): speculative rollback settings', () {
    test('negative speculativeRollbackTokenMax throws '
        'LlamaArgumentException', () {
      const p = ModelParams(speculativeRollbackTokenMax: -1);
      expect(
        p.validate,
        throwsA(
          isA<LlamaArgumentException>()
              .having((e) => e.name, 'name', 'speculativeRollbackTokenMax')
              .having((e) => e.invalidValue, 'invalidValue', -1)
              .having(
                (e) => e.message,
                'message',
                'ModelParams.speculativeRollbackTokenMax must be '
                    'non-negative (got -1).',
              ),
        ),
      );
    });
  });

  group('validate(): GPU devices and tensor split', () {
    void rejects(ModelParams params, String name, String requirement) {
      expect(
        params.validate,
        throwsA(
          isA<LlamaArgumentException>()
              .having((e) => e.name, 'name', name)
              .having((e) => e.message, 'message', contains(requirement)),
        ),
        reason: requirement,
      );
    }

    test('rejects malformed device lists', () {
      rejects(const ModelParams(gpuDevices: []), 'gpuDevices', 'at least one');
      rejects(
        const ModelParams(gpuDevices: [0, -1]),
        'gpuDevices',
        'non-negative',
      );
      rejects(const ModelParams(gpuDevices: [1, 1]), 'gpuDevices', 'repeat');
    });

    test('rejects splits that are not finite, non-negative proportions', () {
      rejects(const ModelParams(tensorSplit: []), 'tensorSplit', 'at least');
      for (final bad in [-1.0, double.nan, double.infinity]) {
        rejects(
          ModelParams(tensorSplit: [1, bad]),
          'tensorSplit',
          'finite, non-negative',
        );
      }
      rejects(
        const ModelParams(tensorSplit: [0, 0]),
        'tensorSplit',
        'positive sum',
      );
    });

    test('rejects splits llama.cpp cannot hold as float32', () {
      const float32Max = 3.4028234663852886e38;
      for (final bad in [1e39, float32Max * 1.0000001]) {
        rejects(ModelParams(tensorSplit: [1, bad]), 'tensorSplit', 'float32');
      }
      // float32 rounds 2^-150, half the smallest subnormal, to 0 (ties to
      // even) and anything above it to the smallest subnormal.
      final halfSubnormal = math.pow(2.0, -150).toDouble();
      for (final bad in [1e-46, halfSubnormal]) {
        rejects(
          ModelParams(tensorSplit: [1, bad]),
          'tensorSplit',
          'nonzero proportion of at most 2^-150 '
              '(7.006492321624085e-46), which float32 rounds to 0',
        );
      }
      ModelParams(tensorSplit: [1, halfSubnormal * (1 + 1e-15)]).validate();
      const ModelParams(tensorSplit: [1, 1e-45]).validate();
      rejects(
        const ModelParams(tensorSplit: [float32Max, float32Max]),
        'tensorSplit',
        'sum',
      );
      // Rounded to float32, as llama.cpp stores it, this value is 2^103: half
      // an ulp of float32Max, so the float32 sum rounds to infinity.
      final roundsToHalfUlp = math.pow(2.0, 103) - math.pow(2.0, 77);
      rejects(
        ModelParams(tensorSplit: [float32Max, roundsToHalfUlp.toDouble()]),
        'tensorSplit',
        'sum',
      );
      const ModelParams(tensorSplit: [float32Max, 0]).validate();
      // The sum exceeds float32Max but rounds back to it in float32: below
      // half an ulp (2^103), so llama.cpp's float32 sum stays finite.
      ModelParams(
        tensorSplit: [float32Max, math.pow(2.0, 102).toDouble()],
      ).validate();
      const ModelParams(tensorSplit: [1, 1.5e-45]).validate();
    });

    test('rejects a split of another length than the device list', () {
      rejects(
        const ModelParams(gpuDevices: [0, 1], tensorSplit: [1]),
        'tensorSplit',
        'one proportion per gpuDevices entry (2)',
      );
    });

    test('rejects single-device and CPU loads', () {
      rejects(
        const ModelParams(gpuDevices: [0], splitMode: ModelSplitMode.none),
        'gpuDevices',
        'set mainGpu instead',
      );
      rejects(
        const ModelParams(tensorSplit: [1], splitMode: ModelSplitMode.none),
        'tensorSplit',
        'set mainGpu instead',
      );
      for (final params in [
        const ModelParams(gpuDevices: [0], gpuLayers: 0),
        const ModelParams(gpuDevices: [0], device: ComputeDevice.cpu),
        const ModelParams(gpuDevices: [0], preferredBackend: GpuBackend.cpu),
        const ModelParams(tensorSplit: [1], preferredBackend: GpuBackend.blas),
      ]) {
        rejects(
          params,
          params.gpuDevices != null ? 'gpuDevices' : 'tensorSplit',
          'offloads none',
        );
      }
    });

    test('copyWith clears both lists back to null', () {
      const params = ModelParams(gpuDevices: [1], tensorSplit: [1]);
      final cleared = params.copyWith(
        clearGpuDevices: true,
        clearTensorSplit: true,
      );
      expect(cleared.gpuDevices, isNull);
      expect(cleared.tensorSplit, isNull);
      final kept = params.copyWith(tensorSplit: [2]);
      expect(kept.gpuDevices, [1]);
      expect(kept.tensorSplit, [2]);
    });

    test('accepts lists for every multi-GPU split mode', () {
      for (final mode in [
        ModelSplitMode.layer,
        ModelSplitMode.row,
        ModelSplitMode.tensor,
      ]) {
        ModelParams(
          splitMode: mode,
          gpuDevices: const [2, 0],
          tensorSplit: const [3, 0],
        ).validate();
      }
      const ModelParams(tensorSplit: [1, 2, 0]).validate();
    });
  });

  group('validate(): MoE expert cache', () {
    test('a negative moeCacheBytes throws LlamaArgumentException', () {
      const p = LlamaCppModelParams(cpuMoeLayers: -1, moeCacheBytes: -1);
      expect(
        p.validate,
        throwsA(
          isA<LlamaArgumentException>()
              .having((e) => e.name, 'name', 'moeCacheBytes')
              .having((e) => e.invalidValue, 'invalidValue', -1)
              .having(
                (e) => e.message,
                'message',
                'LlamaCppModelParams.moeCacheBytes must be non-negative '
                    '(got -1).',
              ),
        ),
      );
    });

    test('a budget without host experts throws LlamaArgumentException', () {
      const p = ModelParams(moeCacheBytes: 1 << 20);
      expect(
        p.validate,
        throwsA(
          isA<LlamaArgumentException>()
              .having((e) => e.name, 'name', 'moeCacheBytes')
              .having(
                (e) => e.message,
                'message',
                contains('needs a nonzero cpuMoeLayers'),
              ),
        ),
      );
    });

    test('a budget with host experts, and host experts alone, pass', () {
      const ModelParams(cpuMoeLayers: -1, moeCacheBytes: 1 << 20).validate();
      const ModelParams(cpuMoeLayers: 3, moeCacheBytes: 1).validate();
      const ModelParams(cpuMoeLayers: 3).validate();
      const ModelParams().validate();
    });
  });

  group('validate(): GPU memory fit', () {
    void expectInvalid(ModelParams params, String name, Pattern message) {
      expect(
        params.validate,
        throwsA(
          isA<LlamaArgumentException>()
              .having((e) => e.name, 'name', name)
              .having((e) => e.message, 'message', contains(message)),
        ),
      );
    }

    test('a default fit and an automatic context pass', () {
      const ModelParams(gpuMemoryFit: GpuMemoryFit()).validate();
      const ModelParams(
        contextSize: 0,
        gpuMemoryFit: GpuMemoryFit(minContextSize: 4096),
      ).validate();
      const ModelParams(
        gpuLayers: ModelParams.maxGpuLayers,
        gpuMemoryFit: GpuMemoryFit(marginBytes: 0),
        gpuDevices: [0, 1],
      ).validate();
      const ModelParams(gpuLayers: -1, gpuMemoryFit: GpuMemoryFit()).validate();
    });

    test('a negative margin and a minimum context are rejected', () {
      expectInvalid(
        const ModelParams(gpuMemoryFit: GpuMemoryFit(marginBytes: -1)),
        'gpuMemoryFit.marginBytes',
        'non-negative',
      );
      expectInvalid(
        const ModelParams(
          contextSize: 0,
          gpuMemoryFit: GpuMemoryFit(minContextSize: 0),
        ),
        'gpuMemoryFit.minContextSize',
        'positive',
      );
      expectInvalid(
        const ModelParams(
          contextSize: 4096,
          gpuMemoryFit: GpuMemoryFit(minContextSize: 1024),
        ),
        'gpuMemoryFit.minContextSize',
        'automatic context',
      );
    });

    test('a load that offloads nothing is rejected', () {
      expectInvalid(
        const ModelParams(
          device: ComputeDevice.cpu,
          gpuMemoryFit: GpuMemoryFit(),
        ),
        'gpuMemoryFit',
        'offloads none',
      );
      for (final backend in [GpuBackend.cpu, GpuBackend.blas]) {
        expectInvalid(
          ModelParams(
            preferredBackend: backend,
            gpuMemoryFit: const GpuMemoryFit(),
          ),
          'gpuMemoryFit',
          backend.name,
        );
      }
    });

    test('a layer count the fit would override is rejected', () {
      for (final layers in [0, 12]) {
        expectInvalid(
          ModelParams(gpuLayers: layers, gpuMemoryFit: const GpuMemoryFit()),
          'gpuLayers',
          'gpuMemoryFit',
        );
      }
    });

    test('fields that own the split or the overrides are rejected', () {
      for (final params in [
        const ModelParams(tensorSplit: [1, 1], gpuMemoryFit: GpuMemoryFit()),
        const ModelParams(
          splitMode: ModelSplitMode.row,
          gpuMemoryFit: GpuMemoryFit(),
        ),
        const ModelParams(
          splitMode: ModelSplitMode.tensor,
          gpuMemoryFit: GpuMemoryFit(),
        ),
        const ModelParams(cpuMoeLayers: -1, gpuMemoryFit: GpuMemoryFit()),
      ]) {
        expectInvalid(params, 'gpuMemoryFit', 'tensor split');
      }
    });

    test('GpuMemoryFit compares by value', () {
      expect(const GpuMemoryFit(), const GpuMemoryFit());
      expect(
        const GpuMemoryFit().hashCode,
        const GpuMemoryFit(
          marginBytes: GpuMemoryFit.defaultMarginBytes,
        ).hashCode,
      );
      expect(
        const GpuMemoryFit(minContextSize: 1),
        isNot(const GpuMemoryFit()),
      );
      expect(const GpuMemoryFit().toString(), contains('marginBytes'));
    });

    test('copyWith sets and clears the fit', () {
      const fit = GpuMemoryFit(marginBytes: 7);
      expect(const ModelParams().copyWith(gpuMemoryFit: fit).gpuMemoryFit, fit);
      expect(
        const ModelParams(
          gpuMemoryFit: fit,
        ).copyWith(clearGpuMemoryFit: true).gpuMemoryFit,
        isNull,
      );
      expect(
        const LlamaCppModelParams(
          gpuMemoryFit: fit,
        ).copyWith(contextSize: 1).gpuMemoryFit,
        fit,
      );
      expect(
        const LlamaCppModelParams(
          gpuMemoryFit: fit,
        ).copyWith(clearGpuMemoryFit: true).gpuMemoryFit,
        isNull,
      );
    });
  });

  group('validate(): device', () {
    Matcher rejects(String name, Object? value, String text) => throwsA(
      isA<LlamaArgumentException>()
          .having((e) => e.name, 'name', name)
          .having((e) => e.invalidValue, 'invalidValue', value)
          .having((e) => e.message, 'message', contains(text)),
    );

    test('auto accepts every llama.cpp and LiteRT-LM hint', () {
      for (final backend in GpuBackend.values) {
        for (final liteRtLm in LiteRtLmBackendPreference.values) {
          expect(
            ModelParams(
              preferredBackend: backend,
              gpuLayers: 0,
              liteRtLmBackend: liteRtLm,
            ).validate,
            returnsNormally,
          );
        }
      }
    });

    test('an explicit device rejects the deprecated liteRtLmBackend', () {
      for (final device in [
        ComputeDevice.cpu,
        ComputeDevice.gpu,
        ComputeDevice.npu,
      ]) {
        for (final liteRtLm in [
          LiteRtLmBackendPreference.cpu,
          LiteRtLmBackendPreference.gpu,
          LiteRtLmBackendPreference.npu,
        ]) {
          expect(
            ModelParams(device: device, liteRtLmBackend: liteRtLm).validate,
            rejects('liteRtLmBackend', liteRtLm.name, 'Set only device'),
            reason: '$device with $liteRtLm',
          );
        }
      }
    });

    test('cpu rejects a GPU preferredBackend', () {
      for (final backend in [
        GpuBackend.vulkan,
        GpuBackend.metal,
        GpuBackend.cuda,
        GpuBackend.opencl,
        GpuBackend.hip,
      ]) {
        expect(
          ModelParams(
            device: ComputeDevice.cpu,
            preferredBackend: backend,
          ).validate,
          rejects('preferredBackend', backend.name, 'device cpu'),
        );
      }
      for (final backend in [
        GpuBackend.auto,
        GpuBackend.cpu,
        GpuBackend.blas,
      ]) {
        expect(
          ModelParams(
            device: ComputeDevice.cpu,
            preferredBackend: backend,
          ).validate,
          returnsNormally,
        );
      }
      expect(
        const ModelParams(device: ComputeDevice.cpu, gpuLayers: 33).validate,
        returnsNormally,
      );
    });

    test('gpu rejects a CPU preferredBackend or 0 GPU layers', () {
      for (final backend in [GpuBackend.cpu, GpuBackend.blas]) {
        expect(
          ModelParams(
            device: ComputeDevice.gpu,
            preferredBackend: backend,
          ).validate,
          rejects('preferredBackend', backend.name, 'runs on the CPU'),
        );
      }
      expect(
        const ModelParams(device: ComputeDevice.gpu, gpuLayers: 0).validate,
        rejects('gpuLayers', 0, 'gpuLayers 0'),
      );
      expect(
        const ModelParams(
          device: ComputeDevice.gpu,
          preferredBackend: GpuBackend.metal,
          gpuLayers: 20,
        ).validate,
        returnsNormally,
      );
    });

    test('npu rejects any explicit preferredBackend, 0 GPU layers, and invalid '
        'hexagonAssetsDir combinations', () {
      for (final backend in GpuBackend.values.where(
        (b) => b != GpuBackend.auto,
      )) {
        expect(
          ModelParams(
            device: ComputeDevice.npu,
            preferredBackend: backend,
          ).validate,
          rejects('preferredBackend', backend.name, 'GpuBackend.auto'),
          reason: backend.name,
        );
      }
      expect(
        const ModelParams(device: ComputeDevice.npu, gpuLayers: 0).validate,
        rejects('gpuLayers', 0, 'gpuLayers 0'),
      );
      expect(
        const ModelParams(
          device: ComputeDevice.npu,
          hexagonAssetsDir: '/data/local/hexagon',
        ).validate,
        returnsNormally,
      );
      expect(
        const LlamaCppModelParams(
          device: ComputeDevice.npu,
          hexagonAssetsDir: '/data/local/hexagon',
        ).validate,
        returnsNormally,
      );
      for (final blank in ['', '   ']) {
        expect(
          ModelParams(
            device: ComputeDevice.npu,
            hexagonAssetsDir: blank,
          ).validate,
          rejects('hexagonAssetsDir', blank, 'non-empty'),
        );
      }
      for (final otherDevice in [
        ComputeDevice.auto,
        ComputeDevice.cpu,
        ComputeDevice.gpu,
      ]) {
        expect(
          ModelParams(
            device: otherDevice,
            hexagonAssetsDir: '/data/local/hexagon',
          ).validate,
          rejects(
            'hexagonAssetsDir',
            '/data/local/hexagon',
            'ComputeDevice.npu',
          ),
          reason: otherDevice.name,
        );
      }
    });

    test('every device accepts negative gpuLayers, meaning all layers', () {
      for (final device in ComputeDevice.values) {
        for (final gpuLayers in [-1, -2]) {
          expect(
            ModelParams(device: device, gpuLayers: gpuLayers).validate,
            returnsNormally,
            reason: '$device with gpuLayers $gpuLayers',
          );
        }
      }
    });

    test('negative mainGpu with splitMode none uses platform semantics', () {
      for (final device in [ComputeDevice.gpu, ComputeDevice.npu]) {
        for (final mainGpu in [-1, -2]) {
          expect(
            ModelParams(
              device: device,
              splitMode: ModelSplitMode.none,
              mainGpu: mainGpu,
            ).validate,
            const bool.fromEnvironment('dart.library.js_interop')
                ? returnsNormally
                : rejects('mainGpu', mainGpu, 'splitMode none and mainGpu'),
            reason: '$device with mainGpu $mainGpu',
          );
        }
        expect(
          ModelParams(
            device: device,
            splitMode: ModelSplitMode.none,
            mainGpu: 0,
          ).validate,
          returnsNormally,
        );
        // llama.cpp reads main_gpu only under split_mode NONE.
        for (final splitMode in [ModelSplitMode.layer, ModelSplitMode.row]) {
          expect(
            ModelParams(
              device: device,
              splitMode: splitMode,
              mainGpu: -1,
            ).validate,
            returnsNormally,
          );
        }
      }
      for (final device in [ComputeDevice.auto, ComputeDevice.cpu]) {
        expect(
          ModelParams(
            device: device,
            splitMode: ModelSplitMode.none,
            mainGpu: -1,
          ).validate,
          returnsNormally,
        );
      }
    });
  });

  group('validate(): non-F16 KV requires flash attention', () {
    test('q8_0 K + flashAttention disabled throws LlamaArgumentException', () {
      const p = ModelParams(
        cacheTypeK: KvCacheType.q8_0,
        flashAttention: FlashAttention.disabled,
      );
      expect(
        p.validate,
        throwsA(
          isA<LlamaArgumentException>()
              .having((e) => e.name, 'name', isNull)
              .having((e) => e.message, 'message', contains('flashAttention')),
        ),
      );
    });

    test('q4_0 V + flashAttention disabled throws LlamaArgumentException', () {
      const p = ModelParams(
        cacheTypeV: KvCacheType.q4_0,
        flashAttention: FlashAttention.disabled,
      );
      expect(p.validate, throwsA(isA<LlamaArgumentException>()));
    });

    test('q8_0 K/V + flashAttention auto is allowed', () {
      const p = ModelParams(
        cacheTypeK: KvCacheType.q8_0,
        cacheTypeV: KvCacheType.q8_0,
        flashAttention: FlashAttention.auto,
      );
      expect(p.validate, returnsNormally);
    });

    test('q8_0 K/V + flashAttention enabled is allowed', () {
      const p = ModelParams(
        cacheTypeK: KvCacheType.q8_0,
        cacheTypeV: KvCacheType.q8_0,
        flashAttention: FlashAttention.enabled,
      );
      expect(p.validate, returnsNormally);
    });

    test('F16 K/V + flashAttention disabled is allowed', () {
      const p = ModelParams(flashAttention: FlashAttention.disabled);
      expect(p.validate, returnsNormally);
    });
  });

  group('validate(): LiteRT-LM runtime tuning fields', () {
    test('activation data type exposes upstream native values', () {
      expect(LiteRtLmActivationDataType.float32.nativeValue, 0);
      expect(LiteRtLmActivationDataType.float16.nativeValue, 1);
      expect(LiteRtLmActivationDataType.int16.nativeValue, 2);
      expect(LiteRtLmActivationDataType.int8.nativeValue, 3);
      expect(LiteRtLmActivationDataType.float16.optionName, 'float16');
    });

    test('positive prefill chunk size and dispatch dir are allowed', () {
      const p = ModelParams(
        liteRtLmPrefillChunkSize: 1,
        liteRtLmDispatchLibDir: '/vendor/litert',
      );
      expect(p.validate, returnsNormally);
    });

    test('non-positive prefill chunk size throws LlamaArgumentException', () {
      const p = ModelParams(liteRtLmPrefillChunkSize: 0);
      expect(
        p.validate,
        throwsA(
          isA<LlamaArgumentException>().having(
            (error) => error.name,
            'name',
            'liteRtLmPrefillChunkSize',
          ),
        ),
      );
    });

    test('LiteRT-LM cache options default to null', () {
      const p = ModelParams();
      expect(p.liteRtLmCacheDir, isNull);
      expect(p.liteRtLmMaxProgramCacheBytes, isNull);
      expect(p.validate, returnsNormally);
    });

    test('blank cache dir throws LlamaArgumentException', () {
      const p = ModelParams(liteRtLmCacheDir: ' ');
      expect(
        p.validate,
        throwsA(
          isA<LlamaArgumentException>().having(
            (error) => error.name,
            'name',
            'liteRtLmCacheDir',
          ),
        ),
      );
    });

    test('program cache cap below -1 throws LlamaArgumentException', () {
      const p = ModelParams(liteRtLmMaxProgramCacheBytes: -2);
      expect(
        p.validate,
        throwsA(
          isA<LlamaArgumentException>()
              .having(
                (error) => error.name,
                'name',
                'liteRtLmMaxProgramCacheBytes',
              )
              .having(
                (error) => error.message,
                'message',
                contains('unlimitedLiteRtLmProgramCacheBytes (-1)'),
              ),
        ),
      );
    });

    test('unlimited program cache cap is -1 and valid', () {
      expect(ModelParams.unlimitedLiteRtLmProgramCacheBytes, -1);
      const p = ModelParams(
        liteRtLmMaxProgramCacheBytes:
            ModelParams.unlimitedLiteRtLmProgramCacheBytes,
      );
      expect(p.validate, returnsNormally);
    });

    test('default program cache cap is 1 GiB', () {
      expect(
        ModelParams.defaultLiteRtLmMaxProgramCacheBytes,
        1024 * 1024 * 1024,
      );
    });

    test('zero program cache cap is valid', () {
      const p = ModelParams(liteRtLmMaxProgramCacheBytes: 0);
      expect(p.validate, returnsNormally);
    });

    test('blank dispatch dir throws LlamaArgumentException', () {
      const p = ModelParams(liteRtLmDispatchLibDir: '  ');
      expect(
        p.validate,
        throwsA(
          isA<LlamaArgumentException>().having(
            (error) => error.name,
            'name',
            'liteRtLmDispatchLibDir',
          ),
        ),
      );
    });
  });

  group('RoPE scaling and YaRN validation', () {
    void expectInvalid(ModelParams params, String name) {
      expect(
        params.validate,
        throwsA(
          isA<LlamaArgumentException>().having((e) => e.name, 'name', name),
        ),
      );
    }

    test('accepts explicit combinations the native runtime applies', () {
      for (final params in [
        const ModelParams(),
        for (final type in RopeScalingType.values)
          ModelParams(ropeScalingType: type),
        const ModelParams(yarnExtFactor: 0),
        const ModelParams(yarnExtFactor: 0, yarnAttnFactor: 1.2),
        const ModelParams(
          yarnExtFactor: 1,
          yarnBetaFast: 2,
          yarnBetaSlow: 8,
          yarnOrigCtx: 4096,
        ),
        const ModelParams(
          ropeScalingType: RopeScalingType.yarn,
          ropeFrequencyScale: 0.25,
          yarnExtFactor: 1,
          yarnOrigCtx: 4096,
        ),
        const ModelParams(
          ropeScalingType: RopeScalingType.none,
          yarnExtFactor: 0,
          yarnAttnFactor: 2,
        ),
      ]) {
        expect(params.validate, returnsNormally);
      }
    });

    test('attention needs explicitly disabled extrapolation', () {
      for (final params in [
        const ModelParams(yarnAttnFactor: 1.2),
        const ModelParams(yarnExtFactor: 1, yarnAttnFactor: 1.2),
        const ModelParams(
          ropeScalingType: RopeScalingType.yarn,
          yarnAttnFactor: 1.2,
        ),
      ]) {
        expectInvalid(params, 'yarnAttnFactor');
      }
    });

    test(
      'YaRN correction bounds and original context need explicit extrapolation',
      () {
        for (final params in [
          const ModelParams(),
          const ModelParams(yarnExtFactor: 0),
          const ModelParams(ropeScalingType: RopeScalingType.yarn),
        ]) {
          expectInvalid(params.copyWith(yarnBetaFast: 2), 'yarnBetaFast');
          expectInvalid(params.copyWith(yarnBetaSlow: 8), 'yarnBetaSlow');
          expectInvalid(params.copyWith(yarnOrigCtx: 4096), 'yarnOrigCtx');
        }
      },
    );

    test('no scaling rejects scale or extrapolation overrides', () {
      const none = ModelParams(ropeScalingType: RopeScalingType.none);
      expectInvalid(
        none.copyWith(ropeFrequencyScale: 0.5),
        'ropeFrequencyScale',
      );
      expectInvalid(none.copyWith(yarnExtFactor: 1), 'yarnExtFactor');
    });

    test('YaRN floats must be nonnegative and representable as float32', () {
      for (final value in [double.nan, double.infinity, -1.0, 1e39, 1e-46]) {
        expectInvalid(ModelParams(yarnExtFactor: value), 'yarnExtFactor');
        expectInvalid(
          ModelParams(yarnExtFactor: 0, yarnAttnFactor: value),
          'yarnAttnFactor',
        );
        expectInvalid(
          ModelParams(yarnExtFactor: 1, yarnBetaFast: value),
          'yarnBetaFast',
        );
        expectInvalid(
          ModelParams(yarnExtFactor: 1, yarnBetaSlow: value),
          'yarnBetaSlow',
        );
      }
      expect(
        const ModelParams(
          yarnExtFactor: 1e-45,
          yarnOrigCtx: 0x7FFFFFFF,
        ).validate,
        returnsNormally,
      );
    });

    test(
      'checks an explicit YaRN training length using native float32 math',
      () {
        const yarn = ModelParams(
          ropeScalingType: RopeScalingType.yarn,
          yarnExtFactor: 1,
          ropeFrequencyScale: 0.5,
        );
        expect(
          yarn.copyWith(yarnOrigCtx: 0x3FFFFFDF).validate,
          returnsNormally,
        );
        for (final original in [0x3FFFFFFF, 0x40000000]) {
          expectInvalid(yarn.copyWith(yarnOrigCtx: original), 'yarnOrigCtx');
        }
        for (final scale in [1e-39, double.infinity, double.nan, -1.0, 9.0]) {
          expectInvalid(
            yarn.copyWith(yarnOrigCtx: 8, ropeFrequencyScale: scale),
            'yarnOrigCtx',
          );
        }
        for (final scale in [0.0, 8.0]) {
          expect(
            yarn.copyWith(yarnOrigCtx: 8, ropeFrequencyScale: scale).validate,
            returnsNormally,
          );
        }
      },
    );

    test('original context must be a positive int32', () {
      for (final value in [0, -1, 0x80000000, 0xFFFFFFFF, 0x100000000]) {
        expectInvalid(
          ModelParams(yarnExtFactor: 1, yarnOrigCtx: value),
          'yarnOrigCtx',
        );
      }
    });
  });

  group('copyWith can clear nullable fields back to null', () {
    const populated = ModelParams(
      chatTemplate: 'custom-template',
      liteRtLmActivationDataType: LiteRtLmActivationDataType.float16,
      liteRtLmPrefillChunkSize: 128,
      liteRtLmParallelFileSectionLoading: false,
      liteRtLmDispatchLibDir: '/opt/litert',
      kvUnified: true,
      ropeFrequencyBase: 1000000.0,
      ropeFrequencyScale: 0.5,
    );

    test('clears only the field named by each flag', () {
      Map<String, Object?> fields(ModelParams params) => {
        'chatTemplate': params.chatTemplate,
        'liteRtLmActivationDataType': params.liteRtLmActivationDataType,
        'liteRtLmPrefillChunkSize': params.liteRtLmPrefillChunkSize,
        'liteRtLmParallelFileSectionLoading':
            params.liteRtLmParallelFileSectionLoading,
        'liteRtLmDispatchLibDir': params.liteRtLmDispatchLibDir,
        'kvUnified': params.kvUnified,
        'ropeFrequencyBase': params.ropeFrequencyBase,
        'ropeFrequencyScale': params.ropeFrequencyScale,
        'ropeScalingType': params.ropeScalingType,
        'yarnExtFactor': params.yarnExtFactor,
        'yarnAttnFactor': params.yarnAttnFactor,
        'yarnBetaFast': params.yarnBetaFast,
        'yarnBetaSlow': params.yarnBetaSlow,
        'yarnOrigCtx': params.yarnOrigCtx,
        'poolingType': params.poolingType,
      };

      final original = fields(populated);
      for (final (field, cleared) in [
        ('chatTemplate', populated.copyWith(clearChatTemplate: true)),
        (
          'liteRtLmActivationDataType',
          populated.copyWith(clearLiteRtLmActivationDataType: true),
        ),
        (
          'liteRtLmPrefillChunkSize',
          populated.copyWith(clearLiteRtLmPrefillChunkSize: true),
        ),
        (
          'liteRtLmParallelFileSectionLoading',
          populated.copyWith(clearLiteRtLmParallelFileSectionLoading: true),
        ),
        (
          'liteRtLmDispatchLibDir',
          populated.copyWith(clearLiteRtLmDispatchLibDir: true),
        ),
        ('kvUnified', populated.copyWith(clearKvUnified: true)),
        ('ropeFrequencyBase', populated.copyWith(clearRopeFrequencyBase: true)),
        (
          'ropeFrequencyScale',
          populated.copyWith(clearRopeFrequencyScale: true),
        ),
        ('ropeScalingType', populated.copyWith(clearRopeScalingType: true)),
        ('yarnExtFactor', populated.copyWith(clearYarnExtFactor: true)),
        ('yarnAttnFactor', populated.copyWith(clearYarnAttnFactor: true)),
        ('yarnBetaFast', populated.copyWith(clearYarnBetaFast: true)),
        ('yarnBetaSlow', populated.copyWith(clearYarnBetaSlow: true)),
        ('yarnOrigCtx', populated.copyWith(clearYarnOrigCtx: true)),
        ('poolingType', populated.copyWith(clearPoolingType: true)),
      ]) {
        expect(fields(cleared), {...original, field: null}, reason: field);
      }
    });

    test('copyWith sets, keeps, and clears LiteRT-LM cache options', () {
      final updated = populated.copyWith(
        liteRtLmCacheDir: '/data/litert-cache',
        liteRtLmMaxProgramCacheBytes: 1024,
      );
      expect(updated.liteRtLmCacheDir, '/data/litert-cache');
      expect(updated.liteRtLmMaxProgramCacheBytes, 1024);

      final kept = updated.copyWith(contextSize: 128);
      expect(kept.liteRtLmCacheDir, '/data/litert-cache');
      expect(kept.liteRtLmMaxProgramCacheBytes, 1024);

      final clearedDir = updated.copyWith(clearLiteRtLmCacheDir: true);
      expect(clearedDir.liteRtLmCacheDir, isNull);
      expect(clearedDir.liteRtLmMaxProgramCacheBytes, 1024);

      final clearedCap = updated.copyWith(
        clearLiteRtLmMaxProgramCacheBytes: true,
      );
      expect(clearedCap.liteRtLmCacheDir, '/data/litert-cache');
      expect(clearedCap.liteRtLmMaxProgramCacheBytes, isNull);
    });

    test('clear* flags can be combined with new value setters', () {
      final updated = populated.copyWith(
        clearKvUnified: true,
        ropeFrequencyBase: 2000000.0,
        clearRopeFrequencyScale: true,
      );
      expect(updated.kvUnified, isNull);
      expect(updated.ropeFrequencyBase, 2000000.0);
      expect(updated.ropeFrequencyScale, isNull);
    });

    test(
      'without clear flag, passing null does NOT clear (legacy behavior)',
      () {
        // This documents the pre-fix behavior: null means "argument omitted".
        final unchanged = populated.copyWith(kvUnified: null);
        expect(unchanged.kvUnified, isTrue);
      },
    );
  });

  group('runtime-specific subtypes', () {
    test('LlamaCppModelParams sets llama.cpp fields only', () {
      const params = LlamaCppModelParams(
        contextSize: 8192,
        batchSize: 512,
        loadMtp: true,
        cacheTypeK: KvCacheType.q8_0,
        preferMemory64: true,
      );
      expect(params.contextSize, 8192);
      expect(params.batchSize, 512);
      expect(params.loadMtp, isTrue);
      expect(params.cacheTypeK, KvCacheType.q8_0);
      expect(params.preferMemory64, isTrue);
      expect(params.liteRtLmEmbeddingEngine, isFalse);
      expect(params.liteRtLmCacheDir, isNull);
      expect(params.gpuLayers, ModelParams.maxGpuLayers);
    });

    test('LiteRtLmModelParams maps unprefixed options to liteRtLm* fields', () {
      const params = LiteRtLmModelParams(
        contextSize: 2048,
        device: ComputeDevice.cpu,
        numberOfThreads: 4,
        embeddingEngine: true,
        activationDataType: LiteRtLmActivationDataType.float16,
        prefillChunkSize: 128,
        parallelFileSectionLoading: false,
        dispatchLibDir: '/vendor/litert',
        cacheDir: '/data/cache',
        maxProgramCacheBytes: 1024,
      );
      expect(params.liteRtLmEmbeddingEngine, isTrue);
      expect(
        params.liteRtLmActivationDataType,
        LiteRtLmActivationDataType.float16,
      );
      expect(params.liteRtLmPrefillChunkSize, 128);
      expect(params.liteRtLmParallelFileSectionLoading, isFalse);
      expect(params.liteRtLmDispatchLibDir, '/vendor/litert');
      expect(params.liteRtLmCacheDir, '/data/cache');
      expect(params.liteRtLmMaxProgramCacheBytes, 1024);
      expect(params.cacheDir, '/data/cache');
      expect(params.embeddingEngine, isTrue);
      expect(params.numberOfThreads, 4);
      expect(params.batchSize, 0);
      expect(params.useMmap, isTrue);
    });

    test('copyWith keeps the subtype, also through a ModelParams type', () {
      const ModelParams llamaCpp = LlamaCppModelParams(batchSize: 256);
      final copied = llamaCpp.copyWith(contextSize: 1024, kvUnified: true);
      expect(copied, isA<LlamaCppModelParams>());
      expect(copied.contextSize, 1024);
      expect(copied.batchSize, 256);
      expect(copied.kvUnified, isTrue);
      final LlamaCppModelParams cleared = (copied as LlamaCppModelParams)
          .copyWith(clearKvUnified: true);
      expect(cleared.kvUnified, isNull);

      const ModelParams liteRtLm = LiteRtLmModelParams(cacheDir: '/cache');
      final copiedLiteRtLm = liteRtLm.copyWith(contextSize: 1024);
      expect(copiedLiteRtLm, isA<LiteRtLmModelParams>());
      expect(copiedLiteRtLm.contextSize, 1024);
      expect(copiedLiteRtLm.liteRtLmCacheDir, '/cache');
    });

    test('LiteRtLmModelParams.copyWith sets and clears unprefixed options', () {
      const params = LiteRtLmModelParams(
        cacheDir: '/cache',
        prefillChunkSize: 64,
      );
      final updated = params.copyWith(
        cacheDir: '/other',
        clearPrefillChunkSize: true,
        dispatchLibDir: '/vendor',
        embeddingEngine: true,
      );
      expect(updated.cacheDir, '/other');
      expect(updated.prefillChunkSize, isNull);
      expect(updated.dispatchLibDir, '/vendor');
      expect(updated.embeddingEngine, isTrue);
      expect(updated.copyWith(clearCacheDir: true).cacheDir, isNull);
    });

    test('deprecated liteRtLm* arguments keep working', () {
      const base = ModelParams(liteRtLmCacheDir: '/cache');
      expect(
        base.copyWith(liteRtLmPrefillChunkSize: 32).liteRtLmCacheDir,
        '/cache',
      );
      expect(
        base.copyWith(clearLiteRtLmCacheDir: true).liteRtLmCacheDir,
        isNull,
      );

      const params = LiteRtLmModelParams(cacheDir: '/cache');
      final aliased = params.copyWith(
        liteRtLmDispatchLibDir: '/vendor',
        clearLiteRtLmCacheDir: true,
      );
      expect(aliased, isA<LiteRtLmModelParams>());
      expect(aliased.dispatchLibDir, '/vendor');
      expect(aliased.cacheDir, isNull);
      expect(
        params.copyWith(cacheDir: '/new', liteRtLmCacheDir: '/old').cacheDir,
        '/new',
      );
    });

    test('LiteRtLmModelParams.copyWith prefers the unprefixed embedding '
        'option and forwards the deprecated backend', () {
      const params = LiteRtLmModelParams();
      expect(
        params
            .copyWith(embeddingEngine: true, liteRtLmEmbeddingEngine: false)
            .embeddingEngine,
        isTrue,
      );
      expect(
        params
            .copyWith(embeddingEngine: false, liteRtLmEmbeddingEngine: true)
            .embeddingEngine,
        isFalse,
      );
      final updated = params.copyWith(
        liteRtLmBackend: LiteRtLmBackendPreference.gpu,
      );
      expect(updated, isA<LiteRtLmModelParams>());
      expect(updated.liteRtLmBackend, LiteRtLmBackendPreference.gpu);
    });
  });

  group('runtime-specific subtypes keep every field', () {
    Map<String, Object?> fieldsOf(ModelParams p) => {
      'liteRtLmEmbeddingEngine': p.liteRtLmEmbeddingEngine,
      'contextSize': p.contextSize,
      'device': p.device,
      'gpuLayers': p.gpuLayers,
      'preferredBackend': p.preferredBackend,
      'liteRtLmBackend': p.liteRtLmBackend,
      'liteRtLmActivationDataType': p.liteRtLmActivationDataType,
      'liteRtLmPrefillChunkSize': p.liteRtLmPrefillChunkSize,
      'liteRtLmParallelFileSectionLoading':
          p.liteRtLmParallelFileSectionLoading,
      'liteRtLmDispatchLibDir': p.liteRtLmDispatchLibDir,
      'liteRtLmCacheDir': p.liteRtLmCacheDir,
      'liteRtLmMaxProgramCacheBytes': p.liteRtLmMaxProgramCacheBytes,
      'splitMode': p.splitMode,
      'mainGpu': p.mainGpu,
      'gpuDevices': p.gpuDevices,
      'tensorSplit': p.tensorSplit,
      'loras': p.loras.map((lora) => lora.path).toList(),
      'chatTemplate': p.chatTemplate,
      'numberOfThreads': p.numberOfThreads,
      'numberOfThreadsBatch': p.numberOfThreadsBatch,
      'batchSize': p.batchSize,
      'microBatchSize': p.microBatchSize,
      'maxParallelSequences': p.maxParallelSequences,
      'maxParallelGenerations': p.maxParallelGenerations,
      'speculativeRollbackTokenMax': p.speculativeRollbackTokenMax,
      'useMmap': p.useMmap,
      'useMlock': p.useMlock,
      'loadMtp': p.loadMtp,
      'flashAttention': p.flashAttention,
      'cacheTypeK': p.cacheTypeK,
      'cacheTypeV': p.cacheTypeV,
      'kvUnified': p.kvUnified,
      'ropeFrequencyBase': p.ropeFrequencyBase,
      'ropeFrequencyScale': p.ropeFrequencyScale,
      'ropeScalingType': p.ropeScalingType,
      'yarnExtFactor': p.yarnExtFactor,
      'yarnAttnFactor': p.yarnAttnFactor,
      'yarnBetaFast': p.yarnBetaFast,
      'yarnBetaSlow': p.yarnBetaSlow,
      'yarnOrigCtx': p.yarnOrigCtx,
      'poolingType': p.poolingType,
      'cpuMoeLayers': p.cpuMoeLayers,
      'moeCacheBytes': p.moeCacheBytes,
      'gpuMemoryFit': p.gpuMemoryFit,
      'hexagonAssetsDir': p.hexagonAssetsDir,
      'preferMemory64': p.preferMemory64,
      'modelBytesHint': p.modelBytesHint,
    };

    const llamaCpp = LlamaCppModelParams(
      contextSize: 1001,
      device: ComputeDevice.gpu,
      gpuLayers: 12,
      preferredBackend: GpuBackend.vulkan,
      splitMode: ModelSplitMode.row,
      mainGpu: 1,
      gpuDevices: [1, 0],
      tensorSplit: [0.75, 0.25],
      loras: [LoraAdapterConfig(path: '/a.gguf')],
      chatTemplate: 'template',
      numberOfThreads: 3,
      numberOfThreadsBatch: 4,
      batchSize: 256,
      microBatchSize: 64,
      maxParallelSequences: 2,
      maxParallelGenerations: 4,
      speculativeRollbackTokenMax: 5,
      useMmap: false,
      useMlock: true,
      loadMtp: true,
      flashAttention: FlashAttention.enabled,
      cacheTypeK: KvCacheType.q8_0,
      cacheTypeV: KvCacheType.q4_0,
      kvUnified: true,
      ropeFrequencyBase: 10000,
      ropeFrequencyScale: 0.5,
      ropeScalingType: RopeScalingType.yarn,
      yarnExtFactor: 1.0,
      yarnAttnFactor: 1.2,
      yarnBetaFast: 2.0,
      yarnBetaSlow: 8.0,
      yarnOrigCtx: 4096,
      poolingType: EmbeddingPoolingType.mean,
      cpuMoeLayers: -1,
      moeCacheBytes: 1 << 30,
      gpuMemoryFit: GpuMemoryFit(marginBytes: 1 << 29, minContextSize: 2048),
      hexagonAssetsDir: '/data/hexagon',
      preferMemory64: true,
      modelBytesHint: 123,
    );

    const liteRtLm = LiteRtLmModelParams(
      loadMtp: true,
      contextSize: 2002,
      device: ComputeDevice.cpu,
      gpuLayers: 0,
      preferredBackend: GpuBackend.cpu,
      loras: [LoraAdapterConfig(path: '/a.bin')],
      chatTemplate: 'template',
      numberOfThreads: 3,
      embeddingEngine: true,
      activationDataType: LiteRtLmActivationDataType.int8,
      prefillChunkSize: 64,
      parallelFileSectionLoading: true,
      dispatchLibDir: '/dispatch',
      cacheDir: '/cache',
      maxProgramCacheBytes: 77,
    );

    test('copyWith() copies every field', () {
      expect(fieldsOf(llamaCpp.copyWith()), fieldsOf(llamaCpp));
      expect(fieldsOf(liteRtLm.copyWith()), fieldsOf(liteRtLm));
    });

    test('LiteRtLmModelParams getters read their own fields', () {
      expect(liteRtLm.embeddingEngine, isTrue);
      expect(liteRtLm.loadMtp, isTrue);
      expect(liteRtLm.activationDataType, LiteRtLmActivationDataType.int8);
      expect(liteRtLm.prefillChunkSize, 64);
      expect(liteRtLm.parallelFileSectionLoading, isTrue);
      expect(liteRtLm.dispatchLibDir, '/dispatch');
      expect(liteRtLm.cacheDir, '/cache');
      expect(liteRtLm.maxProgramCacheBytes, 77);
    });

    test('LlamaCppModelParams.copyWith replaces each field it takes', () {
      final replaced = llamaCpp.copyWith(
        contextSize: 2,
        device: ComputeDevice.cpu,
        gpuLayers: 0,
        preferredBackend: GpuBackend.cpu,
        splitMode: ModelSplitMode.layer,
        mainGpu: 0,
        gpuDevices: const [2],
        tensorSplit: const [1],
        loras: const [LoraAdapterConfig(path: '/b.gguf')],
        chatTemplate: 'other',
        numberOfThreads: 6,
        numberOfThreadsBatch: 7,
        batchSize: 128,
        microBatchSize: 32,
        maxParallelSequences: 3,
        maxParallelGenerations: 6,
        speculativeRollbackTokenMax: 8,
        useMmap: true,
        useMlock: false,
        loadMtp: false,
        flashAttention: FlashAttention.disabled,
        cacheTypeK: KvCacheType.f16,
        cacheTypeV: KvCacheType.f16,
        kvUnified: false,
        ropeFrequencyBase: 20000,
        ropeFrequencyScale: 0.25,
        ropeScalingType: RopeScalingType.linear,
        yarnExtFactor: 0.5,
        yarnAttnFactor: 1.5,
        yarnBetaFast: 3.0,
        yarnBetaSlow: 9.0,
        yarnOrigCtx: 8192,
        poolingType: EmbeddingPoolingType.cls,
        cpuMoeLayers: 4,
        moeCacheBytes: 1 << 20,
        gpuMemoryFit: const GpuMemoryFit(),
        clearHexagonAssetsDir: true,
        preferMemory64: false,
        modelBytesHint: 456,
      );
      expect(fieldsOf(replaced), {
        ...fieldsOf(const ModelParams()),
        'contextSize': 2,
        'device': ComputeDevice.cpu,
        'gpuLayers': 0,
        'preferredBackend': GpuBackend.cpu,
        'gpuDevices': [2],
        'tensorSplit': [1.0],
        'loras': ['/b.gguf'],
        'chatTemplate': 'other',
        'numberOfThreads': 6,
        'numberOfThreadsBatch': 7,
        'batchSize': 128,
        'microBatchSize': 32,
        'maxParallelSequences': 3,
        'maxParallelGenerations': 6,
        'speculativeRollbackTokenMax': 8,
        'flashAttention': FlashAttention.disabled,
        'kvUnified': false,
        'ropeFrequencyBase': 20000.0,
        'ropeFrequencyScale': 0.25,
        'ropeScalingType': RopeScalingType.linear,
        'yarnExtFactor': 0.5,
        'yarnAttnFactor': 1.5,
        'yarnBetaFast': 3.0,
        'yarnBetaSlow': 9.0,
        'yarnOrigCtx': 8192,
        'poolingType': EmbeddingPoolingType.cls,
        'cpuMoeLayers': 4,
        'moeCacheBytes': 1 << 20,
        'gpuMemoryFit': const GpuMemoryFit(),
        'hexagonAssetsDir': null,
        'preferMemory64': false,
        'modelBytesHint': 456,
      });
      expect(
        llamaCpp.copyWith(hexagonAssetsDir: '/data/hexagon2').hexagonAssetsDir,
        '/data/hexagon2',
      );
    });

    test('LiteRtLmModelParams.copyWith replaces each field it takes', () {
      final replaced = liteRtLm.copyWith(
        contextSize: 3,
        device: ComputeDevice.gpu,
        gpuLayers: ModelParams.maxGpuLayers,
        preferredBackend: GpuBackend.auto,
        loras: const [LoraAdapterConfig(path: '/b.bin')],
        chatTemplate: 'other',
        numberOfThreads: 6,
        loadMtp: false,
        embeddingEngine: false,
        activationDataType: LiteRtLmActivationDataType.float32,
        prefillChunkSize: 32,
        parallelFileSectionLoading: false,
        dispatchLibDir: '/dispatch2',
        cacheDir: '/cache2',
        maxProgramCacheBytes: 88,
      );
      expect(fieldsOf(replaced), {
        ...fieldsOf(const ModelParams()),
        'contextSize': 3,
        'device': ComputeDevice.gpu,
        'loras': ['/b.bin'],
        'chatTemplate': 'other',
        'numberOfThreads': 6,
        'liteRtLmActivationDataType': LiteRtLmActivationDataType.float32,
        'liteRtLmPrefillChunkSize': 32,
        'liteRtLmParallelFileSectionLoading': false,
        'liteRtLmDispatchLibDir': '/dispatch2',
        'liteRtLmCacheDir': '/cache2',
        'liteRtLmMaxProgramCacheBytes': 88,
      });
    });

    test('copyWith rejects each argument and clear flag of the other '
        'runtime', () {
      Matcher rejectsArgument(ModelParams params, String name) =>
          isA<LlamaArgumentException>()
              .having((error) => error.name, 'name', name)
              .having(
                (error) => error.message,
                'message',
                contains('${params.runtimeType}.copyWith does not take $name'),
              );

      const llamaCppOnly = <Symbol, Object>{
        #numberOfThreadsBatch: 1,
        #batchSize: 1,
        #microBatchSize: 1,
        #maxParallelSequences: 1,
        #maxParallelGenerations: 1,
        #speculativeRollbackTokenMax: 0,
        #splitMode: ModelSplitMode.layer,
        #mainGpu: 0,
        #gpuDevices: <int>[0],
        #clearGpuDevices: true,
        #tensorSplit: <double>[1],
        #clearTensorSplit: true,
        #useMmap: true,
        #useMlock: false,
        #flashAttention: FlashAttention.auto,
        #cacheTypeK: KvCacheType.f16,
        #cacheTypeV: KvCacheType.f16,
        #kvUnified: true,
        #clearKvUnified: true,
        #ropeFrequencyBase: 1.0,
        #clearRopeFrequencyBase: true,
        #ropeFrequencyScale: 1.0,
        #clearRopeFrequencyScale: true,
        #ropeScalingType: RopeScalingType.yarn,
        #clearRopeScalingType: true,
        #yarnExtFactor: 1.0,
        #clearYarnExtFactor: true,
        #yarnAttnFactor: 1.2,
        #clearYarnAttnFactor: true,
        #yarnBetaFast: 2.0,
        #clearYarnBetaFast: true,
        #yarnBetaSlow: 8.0,
        #clearYarnBetaSlow: true,
        #yarnOrigCtx: 4096,
        #clearYarnOrigCtx: true,
        #poolingType: EmbeddingPoolingType.mean,
        #clearPoolingType: true,
        #cpuMoeLayers: -1,
        #moeCacheBytes: 1,
        #gpuMemoryFit: GpuMemoryFit(),
        #clearGpuMemoryFit: true,
        #hexagonAssetsDir: '/hexagon',
        #clearHexagonAssetsDir: true,
        #preferMemory64: true,
        #clearPreferMemory64: true,
        #modelBytesHint: 1,
        #clearModelBytesHint: true,
      };
      const liteRtLmOnly = <Symbol, Object>{
        #liteRtLmEmbeddingEngine: false,
        #liteRtLmBackend: LiteRtLmBackendPreference.auto,
        #liteRtLmActivationDataType: LiteRtLmActivationDataType.int8,
        #clearLiteRtLmActivationDataType: true,
        #liteRtLmPrefillChunkSize: 1,
        #clearLiteRtLmPrefillChunkSize: true,
        #liteRtLmParallelFileSectionLoading: true,
        #clearLiteRtLmParallelFileSectionLoading: true,
        #liteRtLmDispatchLibDir: '/d',
        #clearLiteRtLmDispatchLibDir: true,
        #liteRtLmCacheDir: '/c',
        #clearLiteRtLmCacheDir: true,
        #liteRtLmMaxProgramCacheBytes: 1,
        #clearLiteRtLmMaxProgramCacheBytes: true,
      };
      for (final (ModelParams params, arguments) in [
        (liteRtLm, llamaCppOnly),
        (llamaCpp, liteRtLmOnly),
      ]) {
        for (final MapEntry(key: argument, :value) in arguments.entries) {
          final name = argument.toString().split('"')[1];
          expect(
            () => Function.apply(params.copyWith, const [], {argument: value}),
            throwsA(rejectsArgument(params, name)),
            reason: '${params.runtimeType}.copyWith($name)',
          );
        }
      }
      const ModelParams combined = LiteRtLmModelParams();
      expect(
        () => combined.copyWith(batchSize: 256, loadMtp: false),
        throwsA(rejectsArgument(combined, 'batchSize')),
      );
      expect(
        fieldsOf(llamaCpp.copyWith(clearKvUnified: false)),
        fieldsOf(llamaCpp),
      );
    });

    test('a clear flag of either spelling wins over a value for its field', () {
      expect(
        liteRtLm.copyWith(cacheDir: '/x', clearCacheDir: true).cacheDir,
        isNull,
      );
      expect(
        liteRtLm.copyWith(cacheDir: '/x', clearLiteRtLmCacheDir: true).cacheDir,
        isNull,
      );
      expect(
        liteRtLm.copyWith(liteRtLmCacheDir: '/x', clearCacheDir: true).cacheDir,
        isNull,
      );
      expect(
        liteRtLm
            .copyWith(activationDataType: LiteRtLmActivationDataType.float16)
            .activationDataType,
        LiteRtLmActivationDataType.float16,
      );
    });

    test('validation names a LiteRT-LM option as the type spells it', () {
      expect(
        () => const LiteRtLmModelParams(prefillChunkSize: 0).validate(),
        throwsA(
          isA<LlamaArgumentException>()
              .having((e) => e.name, 'name', 'prefillChunkSize')
              .having(
                (e) => e.message,
                'message',
                startsWith('LiteRtLmModelParams.prefillChunkSize must be'),
              ),
        ),
      );
      expect(
        () => const ModelParams(liteRtLmPrefillChunkSize: 0).validate(),
        throwsA(
          isA<LlamaArgumentException>()
              .having((e) => e.name, 'name', 'liteRtLmPrefillChunkSize')
              .having(
                (e) => e.message,
                'message',
                startsWith('ModelParams.liteRtLmPrefillChunkSize must be'),
              ),
        ),
      );
    });
  });
}
