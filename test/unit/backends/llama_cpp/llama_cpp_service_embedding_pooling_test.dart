@TestOn('vm')
library;

import 'dart:ffi';
import 'dart:io';
import 'dart:mirrors';

import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/llama_cpp/bindings.dart';
import 'package:llamadart/src/backends/llama_cpp/llama_cpp_service.dart';
import 'package:test/test.dart';

import '../../../support/synthetic_embedding_gguf.dart';

const _base = LlamaCppModelParams(
  gpuLayers: 0,
  contextSize: 64,
  numberOfThreads: 2,
  numberOfThreadsBatch: 2,
);

Object? _private(Object receiver, String name) {
  final owner = reflectClass(LlamaCppService).owner as LibraryMirror;
  return reflect(
    receiver,
  ).getField(MirrorSystem.getSymbol(name, owner)).reflectee;
}

void main() {
  final nativeTypes = {
    EmbeddingPoolingType.none: llama_pooling_type.LLAMA_POOLING_TYPE_NONE,
    EmbeddingPoolingType.mean: llama_pooling_type.LLAMA_POOLING_TYPE_MEAN,
    EmbeddingPoolingType.cls: llama_pooling_type.LLAMA_POOLING_TYPE_CLS,
    EmbeddingPoolingType.last: llama_pooling_type.LLAMA_POOLING_TYPE_LAST,
  };
  late Directory dir;
  late LlamaCppService service;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('llamadart_pooling_override_');
    addTearDown(() => dir.deleteSync(recursive: true));
    service = LlamaCppService()..initializeBackend();
    addTearDown(service.dispose);
  });

  (llama_pooling_type, List<double>) embed(
    int model,
    EmbeddingPoolingType? type,
  ) {
    final params = _base.copyWith(poolingType: type);
    final context = service.createContext(model, params);
    try {
      final contexts = _private(service, '_contexts') as Map;
      final pointer =
          _private(contexts[context] as Object, 'pointer')
              as Pointer<llama_context>;
      final pooling = llama_pooling_type$1(pointer);
      final vector = service.embed(context, 'abcd', normalize: false);
      expect(vector, isNotEmpty);
      return (pooling, vector);
    } finally {
      service.freeContext(context);
    }
  }

  test('the runtime applies every explicit pooling override', () {
    final file = writeSyntheticLlamaGguf('${dir.path}/model.gguf');
    final model = service.loadModel(file.path, _base);
    final (defaultPooling, defaultVector) = embed(model, null);
    expect(defaultPooling, llama_pooling_type.LLAMA_POOLING_TYPE_NONE);
    final vectors = <EmbeddingPoolingType, List<double>>{};
    for (final MapEntry(:key, :value) in nativeTypes.entries) {
      final (pooling, vector) = embed(model, key);
      expect(pooling, value, reason: key.name);
      vectors[key] = vector;
    }

    final mean = vectors[EmbeddingPoolingType.mean]!;
    final cls = vectors[EmbeddingPoolingType.cls]!;
    final last = vectors[EmbeddingPoolingType.last]!;
    expect(mean, isNot(equals(defaultVector)));
    expect(mean, isNot(equals(cls)));
    expect(mean, isNot(equals(last)));
    expect(cls, isNot(equals(last)));
    expect(vectors[EmbeddingPoolingType.none], last);
  });

  test('explicit pooling overrides the pooling declared by the model', () {
    final file = writeSyntheticLlamaGguf(
      '${dir.path}/mean.gguf',
      poolingType: 1,
    );
    final model = service.loadModel(file.path, _base);
    final (defaultPooling, defaultVector) = embed(model, null);
    expect(defaultPooling, llama_pooling_type.LLAMA_POOLING_TYPE_MEAN);

    for (final type in [EmbeddingPoolingType.cls, EmbeddingPoolingType.none]) {
      final (pooling, vector) = embed(model, type);
      expect(pooling, nativeTypes[type], reason: type.name);
      expect(vector, isNot(equals(defaultVector)), reason: type.name);
    }
  });

  test('reranking rejects an explicit pooling override', () {
    final file = writeSyntheticLlamaGguf('${dir.path}/model.gguf');
    final model = service.loadModel(file.path, _base);
    expect(
      () => service.createContext(
        model,
        _base.copyWith(poolingType: EmbeddingPoolingType.mean),
        reranking: true,
      ),
      throwsA(
        isA<LlamaArgumentException>()
            .having((e) => e.name, 'name', 'poolingType')
            .having((e) => e.invalidValue, 'value', EmbeddingPoolingType.mean),
      ),
    );
  });
}
