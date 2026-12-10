@TestOn('vm')
library;

import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/llama_cpp/bindings.dart';
import 'package:llamadart/src/backends/llama_cpp/exit_teardown_api.dart';
import 'package:llamadart/src/backends/llama_cpp/llama_cpp_service.dart';
import 'package:test/test.dart';

import '../../../support/synthetic_embedding_gguf.dart';

const _base = LlamaCppModelParams(
  gpuLayers: 0,
  contextSize: 64,
  numberOfThreads: 2,
  numberOfThreadsBatch: 2,
);

void main() {
  late Directory dir;
  late String plainModel;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('llamadart_rope_overrides_');
    addTearDown(() => dir.deleteSync(recursive: true));
    plainModel = writeSyntheticLlamaGguf('${dir.path}/plain.gguf').path;
  });

  List<double> scores(String path, ModelParams params) {
    final service = LlamaCppService()..initializeBackend();
    try {
      final model = service.loadModel(path, params);
      final context = service.createContext(model, params);
      final result = service.scoreNextToken(
        context,
        'abcdefghijkl',
        candidates: const [100, 101, 102, 103, 104, 105, 106, 107],
        topK: 1,
        reusePromptPrefix: false,
      );
      return [for (final c in result.candidates) c.logprob];
    } finally {
      service.dispose();
    }
  }

  test('repeated contexts with the same parameters have identical scores', () {
    expect(
      scores(plainModel, _base.copyWith()),
      scores(plainModel, _base.copyWith()),
    );
  });

  test('an explicit attention factor at zero extrapolation changes scores', () {
    expect(
      scores(plainModel, _base.copyWith(yarnExtFactor: 0, yarnAttnFactor: 4)),
      isNot(equals(scores(plainModel, _base.copyWith()))),
    );
  });

  final scaled = _base.copyWith(ropeFrequencyScale: 0.25);
  final extrapolated = scaled.copyWith(yarnExtFactor: 1);

  test('two different positive extrapolation factors change scores', () {
    final original = scores(plainModel, scaled);
    final full = scores(plainModel, extrapolated);
    final partial = scores(plainModel, scaled.copyWith(yarnExtFactor: 0.5));
    expect(full, isNot(equals(original)));
    expect(partial, isNot(equals(original)));
    expect(partial, isNot(equals(full)));
  });

  for (final (field, params) in [
    ('yarnBetaFast', extrapolated.copyWith(yarnBetaFast: 2)),
    ('yarnBetaSlow', extrapolated.copyWith(yarnBetaSlow: 8)),
    ('yarnOrigCtx', extrapolated.copyWith(yarnOrigCtx: 8)),
  ]) {
    test('$field changes the extrapolated scores', () {
      expect(
        scores(plainModel, params),
        isNot(equals(scores(plainModel, extrapolated))),
      );
    });
  }

  for (final (trainedType, types) in [
    ('linear', [RopeScalingType.none, RopeScalingType.yarn]),
    ('yarn', [RopeScalingType.linear, RopeScalingType.none]),
  ]) {
    for (final type in types) {
      test('${type.name} changes scores for a $trainedType-trained model', () {
        final path = writeSyntheticLlamaGguf(
          '${dir.path}/scaled.gguf',
          float32Metadata: const {'llama.rope.scaling.factor': 4.0},
          stringMetadata: {
            if (trainedType == 'yarn') 'llama.rope.scaling.type': trainedType,
          },
        ).path;
        expect(
          scores(path, _base.copyWith(ropeScalingType: type)),
          isNot(equals(scores(path, _base.copyWith()))),
        );
      });
    }
  }

  // If a runtime bump honors this factor, revisit the Dart validation rule.
  test(
    'the pinned runtime ignores attention overrides while extrapolating',
    () {
      final service = LlamaCppService()..initializeBackend();
      addTearDown(service.dispose);
      final calls = LlamaCppObjectCalls.upstream;
      final model = using(
        (arena) => calls.loadModel(
          plainModel.toNativeUtf8(allocator: arena).cast(),
          llama_model_default_params()..n_gpu_layers = 0,
        ),
      );
      expect(model, isNot(nullptr));
      addTearDown(() => calls.freeModel(model));

      List<double> logits(double? attentionFactor) {
        final contextParams = llama_context_default_params()
          ..n_ctx = 64
          ..n_threads = 2
          ..n_threads_batch = 2
          ..rope_freq_scale = 0.25
          ..yarn_ext_factor = 1;
        if (attentionFactor != null) {
          contextParams.yarn_attn_factor = attentionFactor;
        }
        final context = calls.createContext(model, contextParams);
        expect(context, isNot(nullptr));
        addTearDown(() => calls.freeContext(context));
        final batch = llama_batch_init(12, 0, 1)..n_tokens = 12;
        try {
          for (var i = 0; i < batch.n_tokens; i++) {
            batch.token[i] = 100 + i;
            batch.pos[i] = i;
            batch.n_seq_id[i] = 1;
            batch.seq_id[i][0] = 0;
            batch.logits[i] = i == batch.n_tokens - 1 ? 1 : 0;
          }
          expect(calls.decode(context, batch), 0);
          final values = llama_get_logits_ith(context, -1);
          expect(values, isNot(nullptr));
          final vocabSize = llama_vocab_n_tokens(llama_model_get_vocab(model));
          return List<double>.of(values.asTypedList(vocabSize));
        } finally {
          llama_batch_free(batch);
        }
      }

      expect(logits(4), logits(null));
    },
  );
}
