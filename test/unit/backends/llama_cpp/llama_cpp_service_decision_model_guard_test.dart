@TestOn('vm')
library;

import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/llama_cpp/bindings.dart';
import 'package:llamadart/src/backends/llama_cpp/exit_teardown_api.dart';
import 'package:llamadart/src/backends/llama_cpp/llama_cpp_backend.dart';
import 'package:llamadart/src/backends/llama_cpp/llama_cpp_service.dart';
import 'package:test/test.dart';

import '../../../support/synthetic_embedding_gguf.dart';

const _params = ModelParams(
  contextSize: 64,
  batchSize: 8,
  microBatchSize: 8,
  gpuLayers: 0,
  preferredBackend: GpuBackend.cpu,
  numberOfThreads: 2,
  numberOfThreadsBatch: 2,
);
const _zero = '';
const _one = '<s>';
const _two = '<s></s>';

Matcher _refusal({int? count}) => isA<LlamaUnsupportedException>().having(
  (e) => e.message,
  'diagnostic',
  allOf([
    contains('general.architecture=llama'),
    contains('2 tokens'),
    if (count != null) contains('got $count'),
  ]),
);

LlamaEmbeddingInput _text(String text) =>
    LlamaEmbeddingInput([LlamaTextContent(text)]);

void main() {
  late Directory directory;

  setUp(() {
    directory = Directory.systemTemp.createTempSync('decision_model_guard_');
    addTearDown(() => directory.deleteSync(recursive: true));
  });

  File writeModel({bool decision = true, bool addEos = false}) =>
      writeSyntheticLlamaGguf(
        '${directory.path}/fixture.gguf',
        uint32Metadata: {
          if (decision) ...{
            'llama.decision.routing_block_count': 2,
            'llama.decision.block_count': 4,
            'llama.decision.head_count': 16,
          },
          'tokenizer.ggml.fim_pre_token_id': 243,
          'tokenizer.ggml.fim_suf_token_id': 244,
          'tokenizer.ggml.fim_mid_token_id': 245,
        },
        boolMetadata: {
          'tokenizer.ggml.add_bos_token': false,
          'tokenizer.ggml.add_eos_token': addEos,
        },
      );

  group('native service', () {
    late LlamaCppService service;
    late int forwardPasses;

    setUp(() {
      forwardPasses = 0;
      service = LlamaCppService(
        objectCalls: LlamaCppObjectCalls.untracked(
          decode: (ctx, batch) {
            forwardPasses++;
            return llama_decode(ctx, batch);
          },
          encode: (ctx, batch) {
            forwardPasses++;
            return llama_encode(ctx, batch);
          },
        ),
      )..initializeBackend();
      addTearDown(service.dispose);
    });

    test('checks zero, one and two tokens before any batch forward pass', () {
      final model = service.loadModel(writeModel().path, _params);
      final context = service.createContext(model, _params);
      for (final (text, count) in [(_zero, 0), (_one, 1)]) {
        expect(service.tokenize(model, text, true), hasLength(count));
        expect(
          () => service.embed(context, text),
          throwsA(_refusal(count: count)),
        );
        expect(
          () => service.embedBatch(context, [_two, text]),
          throwsA(_refusal(count: count)),
        );
        expect(
          () => service.embedContentBatch(context, [_text(_two), _text(text)]),
          throwsA(_refusal(count: count)),
        );
      }
      expect(forwardPasses, 0);
      expect(service.tokenize(model, _two, true), hasLength(2));
      expect(service.embed(context, _two), hasLength(16));
      expect(forwardPasses, 1);
    });

    test('respects automatically added EOS and explicit BOS', () {
      final model = service.loadModel(writeModel(addEos: true).path, _params);
      final context = service.createContext(model, _params);
      expect(service.tokenize(model, _zero, true), hasLength(1));
      expect(() => service.embed(context, _zero), throwsA(_refusal(count: 1)));
      expect(() => service.embed(context, _one), throwsA(_refusal(count: 1)));
      expect(forwardPasses, 0);
      expect(service.embed(context, _two), hasLength(16));
    });

    test('ordinary zero-token inputs retain the tokenization error', () {
      final model = service.loadModel(
        writeModel(decision: false).path,
        _params,
      );
      final context = service.createContext(model, _params);
      expect(
        () => service.embed(context, _zero),
        throwsA(
          isA<LlamaInferenceException>().having(
            (e) => e.message,
            'diagnostic',
            contains('produced no tokens'),
          ),
        ),
      );
      expect(service.embed(context, _one), hasLength(16));
    });

    test('disables decoding and scoring before forwarding', () async {
      final model = service.loadModel(writeModel().path, _params);
      final context = service.createContext(model, _params);
      final capabilities = service.generationCapabilities(model);
      expect(capabilities.contextShift, isFalse);
      expect(capabilities.tokenPromptGeneration, isFalse);
      expect(capabilities.infill, isFalse);
      final cancel = calloc<Int8>();
      addTearDown(() => calloc.free(cancel));
      await expectLater(
        service.generate(
          context,
          _two,
          const GenerationParams(maxTokens: 1),
          cancel.address,
        ),
        emitsInOrder([emitsError(_refusal()), emitsDone]),
      );
      expect(
        () => service.scoreNextToken(
          context,
          _one,
          candidates: const [],
          topK: 1,
          reusePromptPrefix: true,
        ),
        throwsA(_refusal()),
      );
      expect(forwardPasses, 0);
    });
  });

  test(
    'worker preserves the unsupported error for direct backend callers',
    () async {
      final backend = NativeLlamaBackend();
      addTearDown(backend.dispose);
      final model = await backend.modelLoad(writeModel().path, _params);
      final context = await backend.contextCreate(model, _params);
      await expectLater(
        backend.embed(context, _zero),
        throwsA(_refusal(count: 0)),
      );
      await expectLater(
        backend.embed(context, _one),
        throwsA(_refusal(count: 1)),
      );
      await expectLater(
        backend.scoreNextToken(
          context,
          _one,
          candidates: const [],
          topK: 1,
          reusePromptPrefix: true,
        ),
        throwsA(_refusal()),
      );
      expect(await backend.embed(context, _two), hasLength(16));
    },
  );
}
