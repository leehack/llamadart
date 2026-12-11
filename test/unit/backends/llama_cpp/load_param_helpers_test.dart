@TestOn('vm')
library;

import 'dart:ffi';

import 'package:ffi/ffi.dart';
import 'package:llamadart/src/backends/llama_cpp/bindings.dart';
import 'package:llamadart/src/backends/llama_cpp/load_param_helpers.dart';
import 'package:llamadart/src/core/models/config/embedding_pooling_type.dart';
import 'package:llamadart/src/core/models/config/flash_attention.dart';
import 'package:llamadart/src/core/models/config/kv_cache_type.dart';
import 'package:llamadart/src/core/models/config/rope_scaling_type.dart';
import 'package:llamadart/src/core/models/inference/model_params.dart';
import 'package:test/test.dart';

void main() {
  test('uses the requested pooling wire value and preserves the default', () {
    final context = calloc<llama_context_params>();
    addTearDown(() => calloc.free(context));
    for (final (type, value) in [
      (null, -1),
      (EmbeddingPoolingType.none, 0),
      (EmbeddingPoolingType.mean, 1),
      (EmbeddingPoolingType.cls, 2),
      (EmbeddingPoolingType.last, 3),
    ]) {
      context.ref = llama_context_default_params();
      applyContextParams(context.ref, ModelParams(poolingType: type));
      expect(context.ref.pooling_typeAsInt, value);
    }
  });

  group('RoPE and YaRN context parameters', () {
    llama_context_params nativeParams(ModelParams params) {
      final context = calloc<llama_context_params>();
      addTearDown(() => calloc.free(context));
      context.ref = llama_context_default_params();
      applyContextParams(context.ref, params);
      return context.ref;
    }

    test('maps each explicit scaling type to its llama.cpp wire value', () {
      for (final (type, value) in [
        (RopeScalingType.none, 0),
        (RopeScalingType.linear, 1),
        (RopeScalingType.yarn, 2),
      ]) {
        expect(
          nativeParams(
            ModelParams(ropeScalingType: type),
          ).rope_scaling_typeAsInt,
          value,
        );
      }
    });

    test('applies YaRN extrapolation parameters', () {
      final context = nativeParams(
        const ModelParams(
          yarnExtFactor: 1,
          yarnBetaFast: 2,
          yarnBetaSlow: 8,
          yarnOrigCtx: 4096,
        ),
      );
      expect(context.yarn_ext_factor, 1);
      expect(context.yarn_beta_fast, 2);
      expect(context.yarn_beta_slow, 8);
      expect(context.yarn_orig_ctx, 4096);
    });

    test('applies explicit attention magnitude with no extrapolation', () {
      final context = nativeParams(
        const ModelParams(yarnExtFactor: 0, yarnAttnFactor: 4),
      );
      expect(context.yarn_ext_factor, 0);
      expect(context.yarn_attn_factor, 4);
    });

    test('keeps native sentinels for unset fields', () {
      final context = nativeParams(const ModelParams());
      expect(context.rope_scaling_typeAsInt, -1);
      expect(context.yarn_ext_factor, -1);
      expect(context.yarn_attn_factor, -1);
      expect(context.yarn_beta_fast, -1);
      expect(context.yarn_beta_slow, -1);
      expect(context.yarn_orig_ctx, 0);
    });
  });

  group('withSpeculativeDraftBiases', () {
    test('appends in-range model suppressions after caller biases', () {
      final entries = withSpeculativeDraftBiases(
        {7: 1000.0, 3: double.negativeInfinity},
        [-1, 5, 7, 8],
        8,
        (entries, count) => [
          for (var i = 0; i < count; i++) (entries[i].token, entries[i].bias),
        ],
      );
      expect(entries, [
        (7, 1000.0),
        (3, double.negativeInfinity),
        (5, double.negativeInfinity),
        (7, double.negativeInfinity),
      ]);
    });

    test('passes a null array when no entries remain', () {
      for (final suppressed in [
        <int>[],
        [-1, 8],
      ]) {
        withSpeculativeDraftBiases<void>({}, suppressed, 8, (entries, count) {
          expect(entries, nullptr);
          expect(count, 0);
        });
      }
    });
  });

  test('ggmlTypeFor maps each supported KV cache type', () {
    const types = {
      KvCacheType.f16: ggml_type.GGML_TYPE_F16,
      KvCacheType.q8_0: ggml_type.GGML_TYPE_Q8_0,
      KvCacheType.q4_0: ggml_type.GGML_TYPE_Q4_0,
    };
    for (final MapEntry(:key, :value) in types.entries) {
      expect(ggmlTypeFor(key), value, reason: key.name);
    }
  });

  test('resolveFlashAttention promotes auto only for quantized KV', () {
    const f16 = KvCacheType.f16;
    const q8 = KvCacheType.q8_0;
    const q4 = KvCacheType.q4_0;
    const auto = FlashAttention.auto;
    const enabled = FlashAttention.enabled;
    const disabled = FlashAttention.disabled;
    for (final (mode, k, v, expected) in [
      (auto, f16, f16, auto),
      (auto, q8, f16, enabled),
      (auto, f16, q4, enabled),
      (auto, q8, q8, enabled),
      (disabled, f16, f16, disabled),
      for (final k in KvCacheType.values)
        for (final v in KvCacheType.values) (enabled, k, v, enabled),
    ]) {
      expect(
        resolveFlashAttention(requested: mode, cacheTypeK: k, cacheTypeV: v),
        expected,
        reason: '${mode.name} with K=${k.name}, V=${v.name}',
      );
    }
  });

  group('applyModelParams', () {
    test('maps mmap and mlock combinations to llama.cpp load modes', () {
      final cases = <({bool useMmap, bool useMlock, llama_load_mode expected})>[
        (
          useMmap: false,
          useMlock: false,
          expected: llama_load_mode.LLAMA_LOAD_MODE_NONE,
        ),
        (
          useMmap: true,
          useMlock: false,
          expected: llama_load_mode.LLAMA_LOAD_MODE_MMAP,
        ),
        (
          useMmap: false,
          useMlock: true,
          expected: llama_load_mode.LLAMA_LOAD_MODE_MLOCK,
        ),
        (
          useMmap: true,
          useMlock: true,
          expected: llama_load_mode.LLAMA_LOAD_MODE_MMAP_MLOCK,
        ),
      ];

      for (final testCase in cases) {
        final m = calloc<llama_model_params>();
        try {
          applyModelParams(
            m.ref,
            ModelParams(useMmap: testCase.useMmap, useMlock: testCase.useMlock),
          );
          expect(m.ref.load_mode, testCase.expected);
        } finally {
          calloc.free(m);
        }
      }
    });

    test('default ModelParams selects mmap load mode', () {
      final m = calloc<llama_model_params>();
      try {
        applyModelParams(m.ref, ModelParams());
        expect(m.ref.load_mode, llama_load_mode.LLAMA_LOAD_MODE_MMAP);
        expect(m.ref.load_mtp, isFalse);
      } finally {
        calloc.free(m);
      }
    });

    test('maps the bundled MTP loading opt-in', () {
      final m = calloc<llama_model_params>();
      try {
        applyModelParams(m.ref, const ModelParams(loadMtp: true));
        expect(m.ref.load_mtp, isTrue);
      } finally {
        calloc.free(m);
      }
    });
  });

  group('speculativeDraftContextParams', () {
    late Pointer<llama_context_params> target;
    late Pointer<llama_context_params> scratch;

    setUp(() {
      target = calloc<llama_context_params>();
      target.ref
        ..n_ctx = 2048
        ..n_batch = 512
        ..n_ubatch = 256
        ..n_seq_max = 1;
      scratch = calloc<llama_context_params>();
    });

    tearDown(() {
      calloc.free(target);
      calloc.free(scratch);
    });

    test('returns the target params unchanged when unset', () {
      final draft = speculativeDraftContextParams(target.ref, null, scratch);

      expect(draft.n_ubatch, 256);
      expect(draft.n_batch, 512);
      expect(scratch.ref.n_ubatch, 0, reason: 'nothing is copied');
    });

    test('copies the target params with the draft micro-batch size', () {
      final draft = speculativeDraftContextParams(target.ref, 32, scratch);

      expect(draft.n_ubatch, 32);
      expect(draft.n_batch, 512);
      expect(draft.n_ctx, 2048);
      expect(draft.n_seq_max, 1);
      expect(target.ref.n_ubatch, 256, reason: 'the target keeps its own');
    });
  });

  group('createLogitBiasSampler', () {
    test('returns nullptr for an empty bias map', () {
      expect(createLogitBiasSampler(4, const {}), nullptr);
    });

    test('adds finite biases and bans individual tokens', () {
      final sampler = createLogitBiasSampler(4, const {
        1: -2.5,
        3: double.negativeInfinity,
      });
      expect(sampler, isNot(nullptr));

      final candidates = calloc<llama_token_data>(4);
      final candidateArray = calloc<llama_token_data_array>();
      try {
        for (int i = 0; i < 4; i++) {
          candidates[i]
            ..id = i
            ..logit = i.toDouble()
            ..p = 0;
        }
        candidateArray.ref
          ..data = candidates
          ..size = 4
          ..selected = -1
          ..sorted = false;

        llama_sampler_apply(sampler, candidateArray);

        expect(candidates[0].logit, 0);
        expect(candidates[1].logit, -1.5);
        expect(candidates[2].logit, 2);
        expect(candidates[3].logit, double.negativeInfinity);
      } finally {
        calloc.free(candidateArray);
        calloc.free(candidates);
        llama_sampler_free(sampler);
      }
    });
  });

  group('readModelEndOfGenerationTokens', () {
    test('lists every token llama.cpp reports as end of generation', () {
      final asked = <int>[];
      final tokens = readModelEndOfGenerationTokens(
        nullptr,
        6,
        isEndOfGeneration: (_, token) {
          asked.add(token);
          return token == 2 || token == 5;
        },
      );

      expect(asked, const <int>[0, 1, 2, 3, 4, 5]);
      expect(tokens, const <int>[2, 5]);
      expect(() => tokens.add(1), throwsUnsupportedError);
    });
  });

  group('readModelSuppressTokens', () {
    test('copies metadata once into an immutable Dart list', () {
      final nativeTokens = calloc<llama_token>(2);
      addTearDown(() => calloc.free(nativeTokens));
      nativeTokens[0] = 1;
      nativeTokens[1] = 3;
      var calls = 0;

      final tokens = readModelSuppressTokens(
        nullptr,
        getSuppressTokens: (_, countPointer) {
          calls++;
          countPointer.value = 2;
          return nativeTokens;
        },
      );

      nativeTokens[0] = 2;
      expect(calls, 1);
      expect(tokens, const <int>[1, 3]);
      expect(() => tokens.add(4), throwsUnsupportedError);
    });

    test('returns the shared empty list when metadata is absent', () {
      final tokens = readModelSuppressTokens(
        nullptr,
        getSuppressTokens: (_, countPointer) {
          countPointer.value = 0;
          return nullptr;
        },
      );

      expect(tokens, isEmpty);
      expect(() => tokens.add(1), throwsUnsupportedError);
    });
  });

  group('applyContextParams', () {
    test('matches the native per-sequence output context ABI', () {
      final defaults = llama_context_default_params();

      expect(defaults.n_outputs_max, 0);
      expect(defaults.n_outputs_max_per_seq, 1);
    });

    test('writes the KV types and resolved flash attention mode', () {
      for (final (params, resolved, nativeFlash) in const [
        (
          ModelParams(
            cacheTypeK: KvCacheType.q8_0,
            cacheTypeV: KvCacheType.q4_0,
            flashAttention: FlashAttention.enabled,
          ),
          FlashAttention.enabled,
          llama_flash_attn_type.LLAMA_FLASH_ATTN_TYPE_ENABLED,
        ),
        (
          ModelParams(flashAttention: FlashAttention.enabled),
          FlashAttention.enabled,
          llama_flash_attn_type.LLAMA_FLASH_ATTN_TYPE_ENABLED,
        ),
        (
          ModelParams(flashAttention: FlashAttention.disabled),
          FlashAttention.disabled,
          llama_flash_attn_type.LLAMA_FLASH_ATTN_TYPE_DISABLED,
        ),
        (
          ModelParams(
            cacheTypeK: KvCacheType.q8_0,
            cacheTypeV: KvCacheType.q8_0,
          ),
          FlashAttention.enabled,
          llama_flash_attn_type.LLAMA_FLASH_ATTN_TYPE_ENABLED,
        ),
      ]) {
        final context = calloc<llama_context_params>();
        try {
          expect(applyContextParams(context.ref, params), resolved);
          expect(context.ref.flash_attn_typeAsInt, nativeFlash.value);
          expect(context.ref.type_kAsInt, ggmlTypeFor(params.cacheTypeK).value);
          expect(context.ref.type_vAsInt, ggmlTypeFor(params.cacheTypeV).value);
        } finally {
          calloc.free(context);
        }
      }
    });

    test('preserves or overwrites the optional native fields', () {
      for (final shouldOverride in [false, true]) {
        final context = calloc<llama_context_params>();
        try {
          context.ref
            ..kv_unified = false
            ..rope_freq_base = 12345.0
            ..rope_freq_scale = 0.5;
          applyContextParams(
            context.ref,
            shouldOverride
                ? const ModelParams(
                    kvUnified: true,
                    ropeFrequencyBase: 500000.0,
                    ropeFrequencyScale: 0.25,
                  )
                : const ModelParams(),
          );
          expect(context.ref.kv_unified, shouldOverride);
          expect(
            context.ref.rope_freq_base,
            shouldOverride ? 500000.0 : 12345.0,
          );
          expect(context.ref.rope_freq_scale, shouldOverride ? 0.25 : 0.5);
        } finally {
          calloc.free(context);
        }
      }
    });
  });

  group('applyDecisionContextParams', () {
    Pointer<llama_context_params> gpuDefaults() {
      final c = calloc<llama_context_params>();
      c.ref.offload_kqv = true;
      c.ref.op_offload = true;
      c.ref.flash_attn_typeAsInt =
          llama_flash_attn_type.LLAMA_FLASH_ATTN_TYPE_AUTO.value;
      c.ref.pooling_typeAsInt =
          llama_pooling_type.LLAMA_POOLING_TYPE_MEAN.value;
      c.ref.n_threads = 3;
      c.ref.n_threads_batch = 3;
      return c;
    }

    test('sizes one sequence per ubatch with unpooled embeddings', () {
      final c = gpuDefaults();
      try {
        applyDecisionContextParams(
          c.ref,
          const ModelParams(numberOfThreads: 2, numberOfThreadsBatch: 6),
          maxTokens: 512,
          runsOnCpu: false,
          availableCores: 16,
        );
        expect(
          [c.ref.n_ctx, c.ref.n_batch, c.ref.n_ubatch, c.ref.n_seq_max],
          [512, 512, 512, 1],
        );
        expect(c.ref.embeddings, isTrue);
        expect(
          c.ref.pooling_typeAsInt,
          llama_pooling_type.LLAMA_POOLING_TYPE_NONE.value,
        );
        expect([c.ref.n_threads, c.ref.n_threads_batch], [2, 6]);
      } finally {
        calloc.free(c);
      }
    });

    test('caps automatic threads at the available cores', () {
      final c = gpuDefaults();
      try {
        applyDecisionContextParams(
          c.ref,
          const ModelParams(numberOfThreads: 0, numberOfThreadsBatch: 0),
          maxTokens: 64,
          runsOnCpu: false,
          availableCores: 2,
        );
        expect([c.ref.n_threads, c.ref.n_threads_batch], [2, 2]);
      } finally {
        calloc.free(c);
      }
    });

    test('keeps offload on a GPU model', () {
      final c = gpuDefaults();
      try {
        applyDecisionContextParams(
          c.ref,
          const ModelParams(),
          maxTokens: 512,
          runsOnCpu: false,
          availableCores: 16,
        );
        expect(c.ref.offload_kqv, isTrue);
        expect(c.ref.op_offload, isTrue);
        expect(
          c.ref.flash_attn_typeAsInt,
          llama_flash_attn_type.LLAMA_FLASH_ATTN_TYPE_AUTO.value,
        );
      } finally {
        calloc.free(c);
      }
    });

    test('disables offload and flash attention on the CPU', () {
      final c = gpuDefaults();
      try {
        applyDecisionContextParams(
          c.ref,
          const ModelParams(),
          maxTokens: 512,
          runsOnCpu: true,
          availableCores: 16,
        );
        expect(c.ref.offload_kqv, isFalse);
        expect(c.ref.op_offload, isFalse);
        expect(
          c.ref.flash_attn_typeAsInt,
          llama_flash_attn_type.LLAMA_FLASH_ATTN_TYPE_DISABLED.value,
        );
      } finally {
        calloc.free(c);
      }
    });
  });

  group('stateContextConfigDigest', () {
    String digestWith(void Function(llama_context_params params) change) {
      final c = calloc<llama_context_params>();
      try {
        c.ref = llama_context_default_params();
        change(c.ref);
        return stateContextConfigDigest(c.ref);
      } finally {
        calloc.free(c);
      }
    }

    final base = digestWith((_) {});

    test('is a stable SHA-256 hex digest', () {
      expect(base, matches(RegExp(r'^[0-9a-f]{64}$')));
      expect(digestWith((_) {}), base);
    });

    test('changes with every state-layout setting', () {
      final changes = <String, void Function(llama_context_params)>{
        'type_k': (p) => p.type_k = ggml_type.GGML_TYPE_Q8_0,
        'type_v': (p) => p.type_v = ggml_type.GGML_TYPE_Q4_0,
        'flash_attn': (p) => p.flash_attn_type =
            p.flash_attn_type ==
                llama_flash_attn_type.LLAMA_FLASH_ATTN_TYPE_DISABLED
            ? llama_flash_attn_type.LLAMA_FLASH_ATTN_TYPE_ENABLED
            : llama_flash_attn_type.LLAMA_FLASH_ATTN_TYPE_DISABLED,
        'n_seq_max': (p) => p.n_seq_max = p.n_seq_max + 1,
        'kv_unified': (p) => p.kv_unified = !p.kv_unified,
        'swa_full': (p) => p.swa_full = !p.swa_full,
        'rope_freq_base': (p) => p.rope_freq_base = 1000,
        'rope_freq_scale': (p) => p.rope_freq_scale = 0.5,
        'rope_scaling_type': (p) => p.rope_scaling_type =
            llama_rope_scaling_type.LLAMA_ROPE_SCALING_TYPE_YARN,
        'yarn_ext_factor': (p) => p.yarn_ext_factor = 1,
        'yarn_attn_factor': (p) => p.yarn_attn_factor = 4,
        'yarn_beta_fast': (p) => p.yarn_beta_fast = 2,
        'yarn_beta_slow': (p) => p.yarn_beta_slow = 8,
        'yarn_orig_ctx': (p) => p.yarn_orig_ctx = 4096,
      };
      final digests = <String>{base};
      for (final MapEntry(:key, :value) in changes.entries) {
        final digest = digestWith(value);
        expect(digest, isNot(base), reason: key);
        digests.add(digest);
      }
      expect(digests, hasLength(changes.length + 1));
    });

    test('pins the version 3 encoding and its digest', () {
      final c = calloc<llama_context_params>();
      try {
        c.ref = llama_context_default_params();
        c.ref
          ..type_k = ggml_type.GGML_TYPE_F16
          ..type_v = ggml_type.GGML_TYPE_Q8_0
          ..flash_attn_type =
              llama_flash_attn_type.LLAMA_FLASH_ATTN_TYPE_ENABLED
          ..n_seq_max = 2
          ..kv_unified = true
          ..swa_full = false
          ..rope_freq_base = 10000
          ..rope_freq_scale = 0.25
          ..rope_scaling_type =
              llama_rope_scaling_type.LLAMA_ROPE_SCALING_TYPE_YARN
          ..yarn_ext_factor = 1
          ..yarn_beta_fast = 32
          ..yarn_beta_slow = 1
          ..yarn_orig_ctx = 4096;
        const encoding =
            'llamadart-state-context/3;type_k=GGML_TYPE_F16;'
            'type_v=GGML_TYPE_Q8_0;flash_attn=LLAMA_FLASH_ATTN_TYPE_ENABLED;'
            'n_seq_max=2;kv_unified=true;swa_full=false;'
            'rope_freq_base=10000.0;rope_freq_scale=0.25;'
            'rope_scaling_type=LLAMA_ROPE_SCALING_TYPE_YARN;'
            'yarn_ext_factor=1.0;yarn_attn_factor=-1.0;yarn_beta_fast=32.0;'
            'yarn_beta_slow=1.0;yarn_orig_ctx=4096';
        expect(stateContextConfigEncoding(c.ref), encoding);
        expect(
          stateContextConfigDigest(c.ref),
          '9609b8d6fe262e28e8c3871b9dd5204efc6bca36fd1363406fa3cfce71165b3c',
        );
      } finally {
        calloc.free(c);
      }
    });

    test('ignores context size, batch, threads and offload', () {
      expect(
        digestWith(
          (p) => p
            ..n_ctx = 4096
            ..n_batch = 7
            ..n_ubatch = 3
            ..n_threads = 5
            ..n_threads_batch = 6
            ..offload_kqv = !p.offload_kqv
            ..op_offload = !p.op_offload,
        ),
        base,
      );
    });
  });

  group('resolveCpuThreads', () {
    test('caps an automatic count at the available cores', () {
      for (final (cores, threads) in const [
        (1, 1),
        (2, 2),
        (3, 3),
        (4, 4),
        (5, 4),
        (128, 4),
      ]) {
        expect(
          resolveCpuThreads(0, availableCores: cores),
          threads,
          reason: '$cores cores',
        );
      }
    });

    test('treats a negative count as automatic, as ggml does', () {
      expect(resolveCpuThreads(-1, availableCores: 2), 2);
      expect(resolveCpuThreads(-1, availableCores: 16), 4);
    });

    test('never changes an explicit count', () {
      for (final cores in const [1, 2, 3, 4, 128]) {
        for (final threads in const [1, 2, 4, 5, 64]) {
          expect(resolveCpuThreads(threads, availableCores: cores), threads);
        }
      }
    });

    test('uses one thread when the core count is unavailable', () {
      expect(resolveCpuThreads(0, availableCores: -1), 1);
      expect(resolveCpuThreads(0, availableCores: 0), 1);
    });
  });

  group('applyContextThreads', () {
    test('resolves the generation and batch counts independently', () {
      final c = calloc<llama_context_params>();
      try {
        applyContextThreads(
          c.ref,
          const ModelParams(numberOfThreads: 6),
          availableCores: 2,
        );
        expect([c.ref.n_threads, c.ref.n_threads_batch], [6, 2]);

        applyContextThreads(
          c.ref,
          const ModelParams(numberOfThreadsBatch: 6),
          availableCores: 3,
        );
        expect([c.ref.n_threads, c.ref.n_threads_batch], [3, 6]);
      } finally {
        calloc.free(c);
      }
    });
  });
}
