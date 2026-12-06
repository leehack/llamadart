@TestOn('vm')
library;

import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/backend.dart';
import 'package:llamadart/src/backends/llama_cpp/bindings.dart';
import 'package:llamadart/src/backends/llama_cpp/exit_teardown_api.dart';
import 'package:llamadart/src/backends/llama_cpp/llama_cpp_service.dart';
import 'package:test/test.dart';

import '../../../support/synthetic_embedding_gguf.dart';

const _modelParams = ModelParams(
  contextSize: 64,
  batchSize: 8,
  microBatchSize: 4,
  gpuLayers: 0,
  numberOfThreads: 2,
  numberOfThreadsBatch: 2,
);
const _prefill = GenerationParams(maxTokens: 0, reusePromptPrefix: false);
const _reuse = GenerationParams(maxTokens: 0, reusePromptPrefix: true);
// Includes an unknown token, a repeated byte, an incomplete UTF-8 sequence,
// EOS and an explicit BOS in the middle of the prompt. The round trip through a Dart string loses these literal IDs.
const _ids = [0, 100, 100, 198, 2, 1, 102];

void main() {
  late LlamaCppService service;
  late Directory directory;
  late int model;
  late int context;
  late Pointer<Int8> cancel;
  late List<List<({int id, int position, int logits})>> batches;
  late List<BackendGenerationLimit> limits;
  late int samples;
  late bool cancelAfterDecode;

  setUp(() {
    directory = Directory.systemTemp.createTempSync('token_prompt_');
    addTearDown(() => directory.deleteSync(recursive: true));
    cancel = calloc<Int8>();
    addTearDown(() => calloc.free(cancel));
    batches = [];
    limits = [];
    samples = 0;
    cancelAfterDecode = false;
    service = LlamaCppService(
      objectCalls: LlamaCppObjectCalls.untracked(
        decode: (ctx, batch) {
          batches.add([
            for (var i = 0; i < batch.n_tokens; i++)
              (
                id: batch.token[i],
                position: batch.pos[i],
                logits: batch.logits[i],
              ),
          ]);
          final status = llama_decode(ctx, batch);
          if (cancelAfterDecode) cancel.value = 1;
          return status;
        },
        samplerSample: (sampler, ctx, index) {
          samples++;
          return llama_sampler_sample(sampler, ctx, index);
        },
      ),
    )..initializeBackend();
    addTearDown(service.dispose);
    final file = writeSyntheticLlamaGguf('${directory.path}/model.gguf');
    model = service.loadModel(file.path, _modelParams);
    context = service.createContext(model, _modelParams);
  });

  Stream<List<int>> generate(
    List<int> ids, [
    GenerationParams params = _prefill,
  ]) => service.generateFromTokens(
    context,
    ids,
    params,
    cancel.address,
    onLimit: limits.add,
  );

  void expectPrefill(List<int> ids, {int offset = 0}) {
    expect(batches.expand((batch) => batch), [
      for (final (i, id) in ids.indexed)
        (id: id, position: i + offset, logits: i == ids.length - 1 ? 1 : 0),
    ]);
    final counts = service.lastGenerationTokenCounts(context)!;
    expect(counts.promptTokens, ids.length + offset);
    expect(counts.cachedPromptTokens, offset);
    expect(counts.completionTokens, 0);
    final perf = service.getPerformanceContext(context)!;
    expect(perf.promptEvalTokens, ids.length);
    expect(perf.evalTokens, 0);
    expect(perf.sampleCount, 0);
    expect(samples, 0);
    expect(limits, isEmpty);
  }

  test('prefills exact positions and special IDs without sampling', () async {
    expect(service.generationCapabilities(model).tokenPromptGeneration, isTrue);
    final text = service.detokenize(model, _ids, false);
    expect(service.tokenize(model, text, false), isNot(_ids));

    expect(await generate(_ids).toList(), isEmpty);
    expect(batches, hasLength(2));
    expectPrefill(_ids);

    batches.clear();
    expect(await generate(_ids).toList(), isEmpty);
    expectPrefill(_ids);
  });

  test(
    'uses only the shared leading IDs and counts the decoded suffix',
    () async {
      await generate(_ids).drain<void>();
      batches.clear();
      const suffix = [104];
      await generate([..._ids.take(5), ...suffix], _reuse).drain<void>();
      expectPrefill(suffix, offset: 5);

      batches.clear();
      const differentPrefix = [1, 104];
      await generate(differentPrefix, _reuse).drain<void>();
      expectPrefill(differentPrefix);
    },
  );

  test('refuses encoder-only runtimes before decode', () async {
    final file = writeSyntheticT5EncoderGguf('${directory.path}/encoder.gguf');
    final encoder = service.loadModel(file.path, _modelParams);
    context = service.createContext(encoder, _modelParams);
    expect(
      service.generationCapabilities(encoder).tokenPromptGeneration,
      isFalse,
    );
    await expectLater(
      generate(_ids),
      emitsError(isA<LlamaUnsupportedException>()),
    );
    expect(batches, isEmpty);
  });

  test(
    'only the first exact reuse after a state load skips the prefix',
    () async {
      await generate(_ids).drain<void>();
      final state = '${directory.path}/prompt.state';
      expect(service.stateSaveFile(context, state, _ids), isTrue);
      final fresh = service.createContext(model, _modelParams);
      expect(service.stateLoadFile(fresh, state, _ids.length), _ids);
      context = fresh;
      batches.clear();

      expect(await generate(_ids, _reuse).toList(), isEmpty);
      expectPrefill([_ids.last], offset: _ids.length - 1);

      batches.clear();
      expect(await generate(_ids, _reuse).toList(), isEmpty);
      expectPrefill(_ids);
    },
  );

  test('invalid IDs and overflow leave an existing KV prefix intact', () async {
    await generate(_ids).drain<void>();
    batches.clear();
    for (final ids in [
      <int>[],
      [100, -1],
      [100, 259],
      [100, 0x100000064],
    ]) {
      await expectLater(
        generate(ids),
        emitsError(isA<LlamaArgumentException>()),
      );
    }
    final capacity = service.getContextSize(context);
    await expectLater(
      generate(List.filled(capacity + 1, 100)),
      emitsError(isA<LlamaContextException>()),
    );
    await expectLater(
      generate(_ids, const GenerationParams(speculativeDecoding: true)),
      emitsError(isA<LlamaUnsupportedException>()),
    );
    expect(batches, isEmpty);

    await generate([..._ids, 103], _reuse).drain<void>();
    expectPrefill([103], offset: _ids.length);
  });

  test(
    'a full context prefills successfully and leaves no decode room',
    () async {
      final ids = List.filled(service.getContextSize(context), 100);
      expect(await generate(ids).toList(), isEmpty);
      expectPrefill(ids);

      batches.clear();
      expect(
        await generate(
          ids,
          const GenerationParams(maxTokens: 1, temp: 0, ignoreEos: true),
        ).toList(),
        isEmpty,
      );
      expect(limits, [BackendGenerationLimit.contextSize]);
      expect(service.lastGenerationTokenCounts(context)!.completionTokens, 0);
    },
  );

  test(
    'cancel mid-prefill skips sampling and the next generation works',
    () async {
      cancelAfterDecode = true;
      expect(
        await generate(_ids, const GenerationParams(maxTokens: 1)).toList(),
        isEmpty,
      );
      expect(batches, hasLength(1));
      final decoded = batches.single.length;
      expect(decoded, lessThan(_ids.length));
      expect(service.lastGenerationTokenCounts(context)!.promptTokens, decoded);
      expect(samples, 0);
      expect(limits, isEmpty);

      cancel.value = 0;
      cancelAfterDecode = false;
      batches.clear();
      await generate(_ids, _reuse).drain<void>();
      expectPrefill(_ids.sublist(decoded), offset: decoded);
    },
  );
}
