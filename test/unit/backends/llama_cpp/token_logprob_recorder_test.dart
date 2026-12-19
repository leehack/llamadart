@TestOn('vm')
library;

import 'dart:ffi';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:llamadart/src/backends/llama_cpp/bindings.dart';
import 'package:llamadart/src/backends/llama_cpp/exit_teardown_api.dart';
import 'package:llamadart/src/backends/llama_cpp/llama_cpp_service.dart';
import 'package:llamadart/src/backends/llama_cpp/token_batch.dart';
import 'package:llamadart/src/backends/llama_cpp/token_logprob_recorder.dart';
import 'package:test/test.dart';

import '../../../support/synthetic_embedding_gguf.dart';

void main() {
  test('reads the logits at the supplied batch index', () {
    final dir = Directory.systemTemp.createTempSync('llamadart_logits_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final service = LlamaCppService()..initializeBackend();
    addTearDown(service.dispose);
    final file = writeSyntheticLlamaGguf('${dir.path}/model.gguf');
    final calls = LlamaCppObjectCalls.upstream;
    final model = using(
      (arena) => calls.loadModel(
        file.path.toNativeUtf8(allocator: arena).cast(),
        llama_model_default_params()..n_gpu_layers = 0,
      ),
    );
    expect(model, isNot(nullptr));
    addTearDown(() => calls.freeModel(model));
    final context = calls.createContext(
      model,
      llama_context_default_params()
        ..n_ctx = 256
        ..n_threads = 2
        ..n_threads_batch = 2,
    );
    expect(context, isNot(nullptr));
    addTearDown(() => calls.freeContext(context));
    final ownedBatch = TokenBatch.allocate(2, 1);
    final batch = ownedBatch.batch;
    addTearDown(ownedBatch.free);
    batch.n_tokens = 2;
    for (var i = 0; i < 2; i++) {
      batch.token[i] = 100 + i;
      batch.pos[i] = i;
      batch.n_seq_id[i] = 1;
      batch.seq_id[i][0] = 0;
      batch.logits[i] = 1;
    }
    expect(calls.decode(context, batch), 0);

    final vocab = llama_model_get_vocab(model);
    final vocabSize = llama_vocab_n_tokens(vocab);
    final recorder = TokenLogprobRecorder(
      calls: calls,
      vocab: vocab,
      vocabSize: vocabSize,
      topK: 0,
    );
    addTearDown(recorder.dispose);
    const token = 100;
    final first = llama_get_logits_ith(context, 0).asTypedList(vocabSize);
    final last = llama_get_logits_ith(context, -1).asTypedList(vocabSize);
    final firstLogprob = first[token] - logSumExp(first);
    final lastLogprob = last[token] - logSumExp(last);
    expect(firstLogprob, isNot(closeTo(lastLogprob, 1e-6)));
    expect(
      recorder.read(context, token, const [], index: 0).sampled.logprob,
      closeTo(firstLogprob, 1e-9),
    );
  });

  group('topLogitTokens', () {
    test('returns the largest logits, largest first', () {
      final logits = Float32List.fromList([0.5, 3, -1, 2, 2.5]);
      expect(topLogitTokens(logits, 3), [1, 4, 3]);
    });

    test('keeps the lower id on a tie', () {
      final logits = Float32List.fromList([1, 2, 2, 2, 0]);
      expect(topLogitTokens(logits, 2), [1, 2]);
      expect(topLogitTokens(logits, 3), [1, 2, 3]);
    });

    test('returns every token for a k beyond the vocabulary', () {
      final logits = Float32List.fromList([1, 3, 2]);
      expect(topLogitTokens(logits, 10), [1, 2, 0]);
    });

    test('returns none for zero', () {
      expect(topLogitTokens(Float32List.fromList([1, 2]), 0), isEmpty);
    });

    test('agrees with a full sort over a larger vocabulary', () {
      final random = math.Random(3);
      final logits = Float32List.fromList([
        for (var i = 0; i < 5000; i++) random.nextDouble() * 20 - 10,
      ]);
      final expected = List<int>.generate(logits.length, (i) => i)
        ..sort((a, b) {
          final byLogit = logits[b].compareTo(logits[a]);
          return byLogit != 0 ? byLogit : a.compareTo(b);
        });
      expect(topLogitTokens(logits, 20), expected.take(20));
    });
  });

  group('logSumExp', () {
    test('normalizes a softmax', () {
      final logits = Float32List.fromList([1, 2, 3, -4]);
      final logSum = logSumExp(logits);
      final total = logits.fold<double>(
        0,
        (sum, logit) => sum + math.exp(logit - logSum),
      );
      expect(total, closeTo(1, 1e-9));
    });

    test('does not overflow on large logits', () {
      final logits = Float32List.fromList([1000, 1000]);
      expect(logSumExp(logits), closeTo(1000 + math.log(2), 1e-9));
    });
  });
}
