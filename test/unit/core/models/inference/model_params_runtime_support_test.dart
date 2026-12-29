import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/core/models/inference/model_params_runtime_support.dart';
import 'package:test/test.dart';

void main() {
  test('LiteRT-LM audio opt-in applies only on Web', () {
    const params = LiteRtLmModelParams(enableAudio: true);
    checkModelParamsSupportedBy(params, LlamaRuntime.liteRtLm, web: true);
    expect(
      () => checkModelParamsSupportedBy(
        params,
        LlamaRuntime.liteRtLm,
        web: false,
      ),
      throwsA(
        isA<LlamaUnsupportedException>().having(
          (error) => error.message,
          'message',
          contains('enableAudio'),
        ),
      ),
    );
    expect(
      () =>
          checkModelParamsSupportedBy(params, LlamaRuntime.llamaCpp, web: true),
      throwsA(isA<LlamaUnsupportedException>()),
    );
  });

  test('LiteRT-LM vision load options apply only to LiteRT-LM Web', () {
    const params = LiteRtLmModelParams(
      enableVision: true,
      maxNumImages: 2,
      maxVisionTokensPerImage: 70,
    );
    checkModelParamsSupportedBy(params, LlamaRuntime.liteRtLm, web: true);
    expect(
      () => checkModelParamsSupportedBy(
        params,
        LlamaRuntime.liteRtLm,
        web: false,
      ),
      throwsA(
        isA<LlamaUnsupportedException>().having(
          (error) => error.message,
          'message',
          allOf(
            contains('enableVision'),
            contains('maxNumImages'),
            contains('maxVisionTokensPerImage'),
            contains('automatically'),
          ),
        ),
      ),
    );
    expect(
      () =>
          checkModelParamsSupportedBy(params, LlamaRuntime.llamaCpp, web: true),
      throwsA(isA<LlamaUnsupportedException>()),
    );
  });

  for (final device in [ComputeDevice.auto, ComputeDevice.gpu]) {
    test(
      'RPC is unsupported outside native llama.cpp with device ${device.name}',
      () {
        final params = ModelParams(
          device: device,
          preferredBackend: GpuBackend.rpc,
        );
        checkModelParamsSupportedBy(params, LlamaRuntime.llamaCpp, web: false);
        for (final (runtime, web) in [
          (LlamaRuntime.llamaCpp, true),
          (LlamaRuntime.liteRtLm, true),
          (LlamaRuntime.liteRtLm, false),
        ]) {
          expect(
            () => checkModelParamsSupportedBy(params, runtime, web: web),
            throwsA(
              isA<LlamaUnsupportedException>().having(
                (error) => error.message,
                'message',
                contains('GpuBackend.rpc'),
              ),
            ),
          );
        }
      },
    );
  }

  const liteRtLmFields = ModelParams(
    liteRtLmBackend: LiteRtLmBackendPreference.cpu,
    liteRtLmActivationDataType: LiteRtLmActivationDataType.float16,
    liteRtLmPrefillChunkSize: 128,
    liteRtLmParallelFileSectionLoading: false,
    liteRtLmDispatchLibDir: '/vendor/litert',
    liteRtLmCacheDir: '/data/litert-cache',
    liteRtLmMaxProgramCacheBytes: 1024,
  );
  const liteRtLmFieldNames = [
    'liteRtLmBackend',
    'liteRtLmActivationDataType',
    'liteRtLmPrefillChunkSize',
    'liteRtLmParallelFileSectionLoading',
    'liteRtLmDispatchLibDir',
    'liteRtLmCacheDir',
    'liteRtLmMaxProgramCacheBytes',
  ];
  const webGpuHints = ModelParams(
    preferMemory64: true,
    modelBytesHint: 1 << 30,
  );
  const ropeFields = [
    'ropeScalingType',
    'yarnExtFactor',
    'yarnAttnFactor',
    'yarnBetaFast',
    'yarnBetaSlow',
    'yarnOrigCtx',
  ];
  const llamaCppFields = ModelParams(
    numberOfThreadsBatch: 2,
    batchSize: 256,
    microBatchSize: 64,
    maxParallelSequences: 2,
    maxParallelGenerations: 3,
    speculativeRollbackTokenMax: 4,
    useMmap: false,
    useMlock: true,
    loadMtp: true,
    flashAttention: FlashAttention.enabled,
    cacheTypeK: KvCacheType.q8_0,
    cacheTypeV: KvCacheType.q8_0,
    kvUnified: true,
    ropeFrequencyBase: 10000,
    ropeFrequencyScale: 1,
    ropeScalingType: RopeScalingType.yarn,
    yarnExtFactor: 1,
    yarnAttnFactor: 1.2,
    yarnBetaFast: 2,
    yarnBetaSlow: 8,
    yarnOrigCtx: 4096,
    cpuMoeLayers: -1,
    moeCacheBytes: 1 << 30,
    gpuMemoryFit: GpuMemoryFit(),
    hexagonAssetsDir: '/data/hexagon',
    splitMode: ModelSplitMode.none,
    mainGpu: 1,
    gpuDevices: [0, 1],
    tensorSplit: [1, 1],
    gpuLayers: 12,
  );

  List<String> unsupported(
    ModelParams params,
    LlamaRuntime runtime, {
    required bool web,
  }) => modelParamsUnsupportedBy(params, runtime, web: web);

  test('unsupported runtimes name every explicit RoPE and YaRN field', () {
    for (final (runtime, web) in [
      (LlamaRuntime.llamaCpp, true),
      (LlamaRuntime.liteRtLm, false),
      (LlamaRuntime.liteRtLm, true),
    ]) {
      expect(
        () => checkModelParamsSupportedBy(llamaCppFields, runtime, web: web),
        throwsA(
          isA<LlamaUnsupportedException>().having(
            (e) => e.message,
            'message',
            allOf([for (final field in ropeFields) contains(field)]),
          ),
        ),
        reason: '$runtime web=$web',
      );
    }
  });

  test('only native llama.cpp accepts an embedding pooling override', () {
    const params = ModelParams(poolingType: EmbeddingPoolingType.none);
    expect(unsupported(params, LlamaRuntime.llamaCpp, web: false), isEmpty);
    for (final (runtime, web) in [
      (LlamaRuntime.llamaCpp, true),
      (LlamaRuntime.liteRtLm, false),
      (LlamaRuntime.liteRtLm, true),
    ]) {
      expect(unsupported(params, runtime, web: web), ['poolingType']);
      expect(
        () => checkModelParamsSupportedBy(params, runtime, web: web),
        throwsA(
          isA<LlamaUnsupportedException>().having(
            (e) => e.message,
            'message',
            contains('poolingType'),
          ),
        ),
      );
    }
  });

  test('the CUDA runtime directory is only accepted by native llama.cpp', () {
    const params = ModelParams(cudaRuntimeDir: r'C:\cuda');
    expect(unsupported(params, LlamaRuntime.llamaCpp, web: false), isEmpty);
    for (final (runtime, web) in [
      (LlamaRuntime.llamaCpp, true),
      (LlamaRuntime.liteRtLm, false),
      (LlamaRuntime.liteRtLm, true),
    ]) {
      expect(unsupported(params, runtime, web: web), ['cudaRuntimeDir']);
    }
  });

  test('the OpenVINO cache is only accepted by native llama.cpp', () {
    const params = ModelParams(
      device: ComputeDevice.npu,
      openVinoCacheDir: '/cache',
    );
    expect(unsupported(params, LlamaRuntime.llamaCpp, web: false), isEmpty);
    for (final (runtime, web) in [
      (LlamaRuntime.llamaCpp, true),
      (LlamaRuntime.liteRtLm, false),
      (LlamaRuntime.liteRtLm, true),
    ]) {
      expect(
        unsupported(params, runtime, web: web),
        contains('openVinoCacheDir'),
      );
    }
  });

  test('only Web llama.cpp accepts explicit JS-backed staging', () {
    for (final value in [null, true, false]) {
      final params = ModelParams(jsBackedModelStaging: value);
      checkModelParamsSupportedBy(params, LlamaRuntime.llamaCpp, web: true);
      for (final (runtime, web) in [
        (LlamaRuntime.llamaCpp, false),
        (LlamaRuntime.liteRtLm, false),
        (LlamaRuntime.liteRtLm, true),
      ]) {
        if (value == null) {
          checkModelParamsSupportedBy(params, runtime, web: web);
        } else {
          expect(
            () => checkModelParamsSupportedBy(params, runtime, web: web),
            throwsA(
              isA<LlamaUnsupportedException>().having(
                (e) => e.message,
                'message',
                contains('jsBackedModelStaging'),
              ),
            ),
          );
        }
      }
    }
  });

  test('unsupported LiteRT options do not advertise unavailable LoRA', () {
    try {
      checkModelParamsSupportedBy(
        const ModelParams(batchSize: 128),
        LlamaRuntime.liteRtLm,
        web: false,
      );
      fail('llama.cpp-only batch size must be rejected');
    } on LlamaUnsupportedException catch (error) {
      expect(error.toString(), contains('batchSize'));
      expect(error.toString().toLowerCase(), isNot(contains('lora')));
    }
  });
  test('defaults apply on every runtime', () {
    for (final runtime in LlamaRuntime.values) {
      for (final web in [false, true]) {
        expect(
          unsupported(const ModelParams(), runtime, web: web),
          isEmpty,
          reason: '$runtime web=$web',
        );
      }
    }
  });

  group('native llama.cpp', () {
    test('rejects every liteRtLm* field and the WebGPU memory hints', () {
      expect(
        unsupported(liteRtLmFields, LlamaRuntime.llamaCpp, web: false),
        liteRtLmFieldNames,
      );
      expect(unsupported(webGpuHints, LlamaRuntime.llamaCpp, web: false), [
        'preferMemory64',
        'modelBytesHint',
      ]);
    });

    test('applies its own fields', () {
      expect(
        unsupported(llamaCppFields, LlamaRuntime.llamaCpp, web: false),
        isEmpty,
      );
    });
  });

  group('llama.cpp on the Web', () {
    test('rejects liteRtLm* fields, memory mapping and MoE expert '
        'options', () {
      expect(
        unsupported(liteRtLmFields, LlamaRuntime.llamaCpp, web: true),
        liteRtLmFieldNames,
      );
      expect(unsupported(llamaCppFields, LlamaRuntime.llamaCpp, web: true), [
        'gpuDevices',
        'tensorSplit',
        'hexagonAssetsDir',
        'useMmap=false',
        'useMlock',
        'cpuMoeLayers',
        'moeCacheBytes',
        'gpuMemoryFit',
        ...ropeFields,
        'maxParallelGenerations',
      ]);
      expect(
        unsupported(
          const ModelParams(hexagonAssetsDir: '/data/hexagon'),
          LlamaRuntime.liteRtLm,
          web: true,
        ),
        ['hexagonAssetsDir'],
      );
      expect(
        unsupported(
          const ModelParams(tensorSplit: [1]),
          LlamaRuntime.llamaCpp,
          web: true,
        ),
        ['tensorSplit'],
      );
      expect(
        unsupported(
          const ModelParams(cpuMoeLayers: 2),
          LlamaRuntime.llamaCpp,
          web: true,
        ),
        ['cpuMoeLayers'],
      );
    });

    test('applies the WebGPU memory hints', () {
      expect(unsupported(webGpuHints, LlamaRuntime.llamaCpp, web: true), []);
    });

    test('names maxParallelGenerations and why it stays 1', () {
      const params = ModelParams(maxParallelGenerations: 2);
      expect(unsupported(params, LlamaRuntime.llamaCpp, web: true), [
        'maxParallelGenerations',
      ]);
      expect(unsupported(params, LlamaRuntime.llamaCpp, web: false), isEmpty);
      expect(
        () => checkModelParamsSupportedBy(
          params,
          LlamaRuntime.llamaCpp,
          web: true,
        ),
        throwsA(
          isA<LlamaUnsupportedException>().having(
            (e) => e.message,
            'message',
            allOf(
              contains('maxParallelGenerations'),
              contains('one generation at a time'),
            ),
          ),
        ),
      );
    });
  });

  group('native LiteRT-LM', () {
    test('applies its own fields', () {
      expect(
        unsupported(liteRtLmFields, LlamaRuntime.liteRtLm, web: false),
        isEmpty,
      );
    });

    test('rejects llama.cpp fields and the WebGPU memory hints', () {
      expect(unsupported(llamaCppFields, LlamaRuntime.liteRtLm, web: false), [
        'gpuLayers=12',
        'splitMode',
        'mainGpu',
        'gpuDevices',
        'tensorSplit',
        'numberOfThreadsBatch',
        'batchSize',
        'microBatchSize',
        'maxParallelSequences',
        'maxParallelGenerations',
        'speculativeRollbackTokenMax',
        'useMmap=false',
        'useMlock',
        'loadMtp',
        'flashAttention',
        'cacheTypeK',
        'cacheTypeV',
        'kvUnified',
        'ropeFrequencyBase',
        'ropeFrequencyScale',
        ...ropeFields,
        'cpuMoeLayers',
        'moeCacheBytes',
        'gpuMemoryFit',
        'hexagonAssetsDir',
      ]);
      expect(
        unsupported(
          const ModelParams(hexagonAssetsDir: '/data/hexagon'),
          LlamaRuntime.liteRtLm,
          web: false,
        ),
        ['hexagonAssetsDir'],
      );
      expect(unsupported(webGpuHints, LlamaRuntime.liteRtLm, web: false), [
        'preferMemory64',
        'modelBytesHint',
      ]);
    });

    test('takes all-or-CPU gpuLayers hints', () {
      for (final gpuLayers in [0, -1, ModelParams.maxGpuLayers]) {
        expect(
          unsupported(
            ModelParams(gpuLayers: gpuLayers),
            LlamaRuntime.liteRtLm,
            web: false,
          ),
          isEmpty,
        );
      }
    });
  });

  group('LiteRT-LM on the Web', () {
    test('rejects native LiteRT-LM fields, threads and adapters', () {
      expect(
        unsupported(
          liteRtLmFields.copyWith(
            numberOfThreads: 4,
            loras: const [LoraAdapterConfig(path: 'adapter.bin')],
          ),
          LlamaRuntime.liteRtLm,
          web: true,
        ),
        ['loras', ...liteRtLmFieldNames.skip(1), 'numberOfThreads'],
      );
    });

    test('loadMtp is a Web-only LiteRT-LM load option', () {
      const params = ModelParams(loadMtp: true);
      expect(unsupported(params, LlamaRuntime.liteRtLm, web: true), isEmpty);
      expect(unsupported(params, LlamaRuntime.liteRtLm, web: false), [
        'loadMtp',
      ]);
    });

    test('takes the deprecated runtime selector', () {
      expect(
        unsupported(
          const ModelParams(liteRtLmBackend: LiteRtLmBackendPreference.gpu),
          LlamaRuntime.liteRtLm,
          web: true,
        ),
        isEmpty,
      );
    });

    test('rejects maxParallelGenerations on both LiteRT-LM targets', () {
      const params = ModelParams(maxParallelGenerations: 2);
      for (final web in [false, true]) {
        expect(unsupported(params, LlamaRuntime.liteRtLm, web: web), [
          'maxParallelGenerations',
        ]);
        expect(
          () => checkModelParamsSupportedBy(
            params,
            LlamaRuntime.liteRtLm,
            web: web,
          ),
          throwsA(
            isA<LlamaUnsupportedException>().having(
              (e) => e.message,
              'message',
              contains('maxParallelGenerations'),
            ),
          ),
        );
      }
    });
  });

  test('checkModelParamsSupportedBy names the runtime and every field', () {
    expect(
      () => checkModelParamsSupportedBy(
        const ModelParams(liteRtLmCacheDir: '/cache', modelBytesHint: 1),
        LlamaRuntime.llamaCpp,
        web: false,
      ),
      throwsA(
        isA<LlamaUnsupportedException>().having(
          (error) => error.message,
          'message',
          allOf(
            startsWith(
              'llama.cpp does not apply these ModelParams natively: '
              'liteRtLmCacheDir, modelBytesHint.',
            ),
            contains('only to LiteRT-LM (.litertlm) models'),
          ),
        ),
      ),
    );
    expect(
      () => checkModelParamsSupportedBy(
        const ModelParams(useMlock: true),
        LlamaRuntime.llamaCpp,
        web: true,
      ),
      throwsA(
        isA<LlamaUnsupportedException>().having(
          (error) => error.message,
          'message',
          startsWith(
            'llama.cpp on the Web does not apply these ModelParams: '
            'useMlock.',
          ),
        ),
      ),
    );
    checkModelParamsSupportedBy(
      const ModelParams(),
      LlamaRuntime.liteRtLm,
      web: true,
    );
  });

  test('a runtime-specific subtype is rejected by the other runtime', () {
    for (final web in [false, true]) {
      checkModelParamsSupportedBy(
        const LlamaCppModelParams(),
        LlamaRuntime.llamaCpp,
        web: web,
      );
      checkModelParamsSupportedBy(
        const LiteRtLmModelParams(),
        LlamaRuntime.liteRtLm,
        web: web,
      );
      expect(
        () => checkModelParamsSupportedBy(
          const LlamaCppModelParams(),
          LlamaRuntime.liteRtLm,
          web: web,
        ),
        throwsA(
          isA<LlamaUnsupportedException>().having(
            (e) => e.message,
            'message',
            'LlamaCppModelParams configures llama.cpp (GGUF) models, but this '
                'model runs on LiteRT-LM (.litertlm). Use LiteRtLmModelParams.',
          ),
        ),
      );
      expect(
        () => checkModelParamsSupportedBy(
          const LiteRtLmModelParams(),
          LlamaRuntime.llamaCpp,
          web: web,
        ),
        throwsA(
          isA<LlamaUnsupportedException>().having(
            (e) => e.message,
            'message',
            'LiteRtLmModelParams configures LiteRT-LM (.litertlm) models, but '
                'this model runs on llama.cpp (GGUF). Use LlamaCppModelParams.',
          ),
        ),
      );
    }
    checkModelParamsTypeFor(const ModelParams(), LlamaRuntime.llamaCpp);
    checkModelParamsTypeFor(const ModelParams(), LlamaRuntime.liteRtLm);
  });

  test('LiteRT-LM Web names options the way LiteRtLmModelParams spells '
      'them', () {
    expect(
      unsupported(
        const LiteRtLmModelParams(cacheDir: '/c', prefillChunkSize: 8),
        LlamaRuntime.liteRtLm,
        web: true,
      ),
      ['prefillChunkSize', 'cacheDir'],
    );
    expect(
      unsupported(
        const ModelParams(liteRtLmCacheDir: '/c'),
        LlamaRuntime.liteRtLm,
        web: true,
      ),
      ['liteRtLmCacheDir'],
    );
  });
}
