@TestOn('vm')
library;

import 'dart:ffi';
import 'dart:io';
import 'dart:mirrors';

import 'package:ffi/ffi.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/llama_cpp/bindings.dart';
import 'package:llamadart/src/backends/llama_cpp/exit_teardown_api.dart';
import 'package:llamadart/src/backends/llama_cpp/llama_cpp_service.dart';
import 'package:llamadart/src/backends/llama_cpp/token_batch.dart';
import 'package:test/test.dart';

import '../../../support/synthetic_embedding_gguf.dart';

const _base = LlamaCppModelParams(
  gpuLayers: 0,
  contextSize: 64,
  numberOfThreads: 2,
  numberOfThreadsBatch: 2,
);

Object? _field(Object receiver, String name) {
  final owner = reflectClass(LlamaCppService).owner as LibraryMirror;
  return reflect(
    receiver,
  ).getField(MirrorSystem.getSymbol(name, owner)).reflectee;
}

int _trainingContext(LlamaCppService service, int handle) {
  final models = _field(service, '_models') as Map;
  final model =
      _field(models[handle] as Object, 'pointer') as Pointer<llama_model>;
  return llama_model_n_ctx_train(model);
}

Matcher _rejectsTrainingContext(String field) => throwsA(
  isA<LlamaArgumentException>()
      .having((e) => e.name, 'name', field)
      .having((e) => e.message, 'limit', contains('2147483647')),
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

  group('YaRN training context rewrite', () {
    LlamaCppService start() {
      final service = LlamaCppService()..initializeBackend();
      addTearDown(service.dispose);
      return service;
    }

    final scaledYarn = _base.copyWith(
      ropeScalingType: RopeScalingType.yarn,
      ropeFrequencyScale: 0.5,
      yarnExtFactor: 1,
    );

    test('checks the rounded float32 result before it becomes an int32', () {
      final service = start();
      final model = service.loadModel(plainModel, _base);
      const largestSafe = 0x3FFFFFDF;
      const largestDerived = 2147483520;
      expect(_trainingContext(service, model), 1024);

      for (final original in [0x3FFFFFFF, 0x40000000, 0xFFFFFFFF]) {
        expect(
          () => service.createContext(
            model,
            scaledYarn.copyWith(yarnOrigCtx: original),
          ),
          _rejectsTrainingContext('yarnOrigCtx'),
          reason: 'original length 0x${original.toRadixString(16)}',
        );
        expect(_trainingContext(service, model), 1024);
      }
      service.createContext(
        model,
        scaledYarn.copyWith(yarnOrigCtx: largestSafe),
      );
      expect(_trainingContext(service, model), largestDerived);
    });

    test('checks the GGUF original length and trained scaling type', () {
      final service = start();
      final path = writeSyntheticLlamaGguf(
        '${dir.path}/large-original.gguf',
        uint32Metadata: const {
          'llama.rope.scaling.original_context_length': 0x40000000,
        },
        stringMetadata: const {'llama.rope.scaling.type': 'yarn'},
        float32Metadata: const {'llama.rope.scale_linear': 4},
      ).path;
      final model = service.loadModel(path, _base);
      expect(
        () => service.createContext(
          model,
          _base.copyWith(ropeFrequencyScale: 0.5),
        ),
        _rejectsTrainingContext('ropeFrequencyScale'),
      );
      expect(_trainingContext(service, model), 1024);
      for (final scale in [null, 0.0, 0.25]) {
        final context = service.createContext(
          model,
          _base.copyWith(ropeFrequencyScale: scale),
        );
        expect(_trainingContext(service, model), 1024);
        service.freeContext(context);
      }
    });

    test(
      'falls back to the model training length and checks degenerate scales',
      () {
        final service = start();
        final model = service.loadModel(plainModel, _base);
        for (final scale in [
          1e-8,
          1e-39,
          -0.5,
          double.nan,
          double.infinity,
          2048.0,
        ]) {
          expect(
            () => service.createContext(
              model,
              scaledYarn.copyWith(ropeFrequencyScale: scale),
            ),
            _rejectsTrainingContext('ropeFrequencyScale'),
            reason: 'scale $scale',
          );
          expect(_trainingContext(service, model), 1024);
        }
        service.createContext(model, scaledYarn);
        expect(_trainingContext(service, model), 2048);
      },
    );

    test(
      'an omitted original length stays anchored to the GGUF after a rewrite',
      () {
        final service = start();
        final model = service.loadModel(plainModel, _base);
        service.createContext(model, scaledYarn);
        expect(_trainingContext(service, model), 2048);
        service.createContext(
          model,
          scaledYarn.copyWith(ropeFrequencyScale: 0.25),
        );
        expect(_trainingContext(service, model), 4096);
      },
    );

    // The worker isolate boundary keeps the message but not the argument name.
    final workerRejection = throwsA(
      isA<LlamaArgumentException>().having(
        (e) => e.message,
        'message',
        allOf(
          contains('ModelParams.ropeFrequencyScale'),
          contains('2147483647'),
        ),
      ),
    );

    Future<void> speculate(
      LlamaEngine engine,
      SpeculativeDecodingConfig config,
    ) => engine
        .generate(
          'abababab',
          params: GenerationParams(
            maxTokens: 4,
            speculativeDecodingConfig: config,
          ),
        )
        .drain<void>();

    test(
      'a speculative draft resolves its own training context defaults',
      () async {
        final engine = LlamaEngine(LlamaBackend());
        addTearDown(engine.dispose);
        await engine.loadModel(plainModel, modelParams: scaledYarn);
        for (final original in [0x3FFFFFFF, 0x40000000, 0xFFFFFFFF]) {
          final draft = writeSyntheticLlamaGguf(
            '${dir.path}/draft-$original.gguf',
            uint32Metadata: {
              'llama.rope.scaling.original_context_length': original,
            },
          );
          await expectLater(
            speculate(
              engine,
              SpeculativeDecodingConfig.draftSimple(
                draftModel: ModelSource.path(draft.path),
                draftTokenMax: 2,
              ),
            ),
            workerRejection,
            reason: 'original length 0x${original.toRadixString(16)}',
          );
        }
      },
    );

    test('bundled MTP rechecks the rewritten target model', () async {
      final engine = LlamaEngine(LlamaBackend());
      addTearDown(engine.dispose);
      final path = writeSyntheticLlamaGguf(
        '${dir.path}/mtp-zero-original.gguf',
        uint32Metadata: const {'llama.rope.scaling.original_context_length': 0},
      ).path;
      // The target context fits 1024 / 1e-5 tokens; a second rewrite does not.
      await engine.loadModel(
        path,
        modelParams: scaledYarn.copyWith(
          ropeFrequencyScale: 1e-5,
          loadMtp: true,
        ),
      );
      await expectLater(
        speculate(engine, const SpeculativeDecodingConfig.mtp()),
        workerRejection,
      );
    });

    test(
      'a zero original-length key falls back to the current training length',
      () {
        final service = start();
        final path = writeSyntheticLlamaGguf(
          '${dir.path}/zero-original.gguf',
          uint32Metadata: const {
            'llama.rope.scaling.original_context_length': 0,
          },
        ).path;
        final model = service.loadModel(path, _base);
        service.createContext(model, scaledYarn);
        expect(_trainingContext(service, model), 2048);
        expect(
          () => service.createContext(
            model,
            scaledYarn.copyWith(ropeFrequencyScale: 0.0000007),
          ),
          _rejectsTrainingContext('ropeFrequencyScale'),
        );
        expect(_trainingContext(service, model), 2048);
      },
    );
  });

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
        final ownedBatch = TokenBatch.allocate(12, 1);
        final batch = ownedBatch.batch..n_tokens = 12;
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
          ownedBatch.free();
        }
      }

      expect(logits(4), logits(null));
    },
  );
}
